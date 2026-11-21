#import "CaptureDelivery.h"
#import "CaptureTimings.h"
#import "../../native/macos_capture_buffers.h"

#import <WebRTC/WebRTC.h>

static NSDictionary *SampleMetadata(CMSampleBufferRef sample) {
  NSArray *attachments = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
  return attachments.firstObject;
}

static CMTime SampleDisplayTime(CMSampleBufferRef sample) {
  NSDictionary *metadata = SampleMetadata(sample);
  NSNumber *status = metadata[SCStreamFrameInfoStatus];
  NSNumber *displayTime = metadata[SCStreamFrameInfoDisplayTime];
  if (status != nil && (status.integerValue == SCFrameStatusComplete ||
                        status.integerValue == SCFrameStatusStarted) &&
      displayTime.unsignedLongLongValue > 0) {
    return CMClockMakeHostTimeFromSystemUnits(displayTime.unsignedLongLongValue);
  }
  return kCMTimeInvalid;
}

@interface CaptureDelivery ()
@property(atomic) BOOL active;
@end

@implementation CaptureDelivery {
  RTCVideoCapturer *_capturer;
  dispatch_queue_t _queue;
  CaptureTimings *_timings;
  BOOL _detachSurfaces;
  CVPixelBufferPoolRef _pool;
  NSDictionary *_poolLimit;
  size_t _width;
  size_t _height;
  CMSampleBufferRef _pending;
  SCStreamConfiguration *_pendingConfiguration;
  CMTime _pendingArrival;
  BOOL _retryScheduled;
}

- (instancetype)initWithDelegate:(id<RTCVideoCapturerDelegate>)delegate
                           queue:(dispatch_queue_t)queue
                  detachSurfaces:(BOOL)detachSurfaces
                     diagnostics:(BOOL)diagnostics {
  if ((self = [super init])) {
    _capturer = [[RTCVideoCapturer alloc] initWithDelegate:delegate];
    _queue = queue;
    _detachSurfaces = detachSurfaces;
    _timings = diagnostics ? [[CaptureTimings alloc] init] : nil;
    _poolLimit = @{(__bridge NSString *)kCVPixelBufferPoolAllocationThresholdKey: @4};
    _active = YES;
  }
  return self;
}

- (void)deactivate {
  self.active = NO;
  dispatch_async(_queue, ^{
    [self discardPending];
  });
}

- (void)discardPending {
  if (_pending != NULL) CFRelease(_pending);
  _pending = NULL;
  _pendingConfiguration = nil;
}

- (void)dealloc {
  if (_pending != NULL) CFRelease(_pending);
  if (_pool != NULL) CVPixelBufferPoolRelease(_pool);
}

- (CVReturn)copyImage:(CVPixelBufferRef)image into:(CVPixelBufferRef *)copy {
  size_t width = CVPixelBufferGetWidth(image);
  size_t height = CVPixelBufferGetHeight(image);
  if (_pool == NULL || _width != width || _height != height) {
    if (_pool != NULL) CVPixelBufferPoolRelease(_pool);
    _pool = NULL;
    NSDictionary *attributes = @{
      (__bridge NSString *)kCVPixelBufferWidthKey: @(width),
      (__bridge NSString *)kCVPixelBufferHeightKey: @(height),
      (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange),
      (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{},
    };
    CVReturn status = CVPixelBufferPoolCreate(
        kCFAllocatorDefault, NULL, (__bridge CFDictionaryRef)attributes, &_pool);
    if (status != kCVReturnSuccess) return status;
    _width = width;
    _height = height;
  }
  CVPixelBufferRef destination = NULL;
  CVReturn status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
      kCFAllocatorDefault, _pool, (__bridge CFDictionaryRef)_poolLimit, &destination);
  if (status != kCVReturnSuccess) return status;
  status = AeduxCopyNV12(image, destination);
  if (status == kCVReturnSuccess) {
    *copy = destination;
  } else {
    CVPixelBufferRelease(destination);
  }
  return status;
}

- (void)submitSample:(CMSampleBufferRef)sample {
  CMTime arrival = _timings == nil ? kCMTimeInvalid : CMClockGetTime(CMClockGetHostTimeClock());
  if (!self.active || !CMSampleBufferIsValid(sample) ||
      !CMTIME_IS_NUMERIC(CMSampleBufferGetPresentationTimeStamp(sample))) return;
  SCStreamConfiguration *configuration = self.configuration;
  CVPixelBufferRef image = CMSampleBufferGetImageBuffer(sample);
  if (image == NULL || CVPixelBufferGetWidth(image) != configuration.width ||
      CVPixelBufferGetHeight(image) != configuration.height) return;

  NSNumber *status = SampleMetadata(sample)[SCStreamFrameInfoStatus];
  if (status != nil && (status.integerValue == SCFrameStatusIdle ||
                        status.integerValue == SCFrameStatusSuspended ||
                        status.integerValue == SCFrameStatusStopped)) return;

  if (_pending != NULL) {
    CFRelease(_pending);
    [_timings replacedPendingFrame];
  }
  _pending = (CMSampleBufferRef)CFRetain(sample);
  _pendingConfiguration = configuration;
  _pendingArrival = arrival;
  [self deliverPending];
}

- (void)deliverPending {
  @autoreleasepool {
    if (_pending == NULL) return;
    CMSampleBufferRef sample = _pending;
    CVPixelBufferRef image = CMSampleBufferGetImageBuffer(sample);
    SCStreamConfiguration *configuration = _pendingConfiguration;
    if (!self.active || configuration != self.configuration) {
      [self discardPending];
      return;
    }
    CVPixelBufferRef copy = NULL;
    if (_detachSurfaces) {
      CVReturn status = [self copyImage:image into:&copy];
      if (status == kCVReturnWouldExceedAllocationThreshold) {
        [self retryPending];
        return;
      }
      if (status != kCVReturnSuccess) {
        [self discardPending];
        return;
      }
    }

    // In Extend, WebRTC owns a copy and cannot hold onto a ScreenCaptureKit surface.
    CMTime timestamp = CMSampleBufferGetPresentationTimeStamp(sample);
    CVPixelBufferRef frameImage = copy != NULL ? copy : image;
    size_t width = CVPixelBufferGetWidth(frameImage);
    size_t height = CVPixelBufferGetHeight(frameImage);
    RTCCVPixelBuffer *buffer = [[RTCCVPixelBuffer alloc] initWithPixelBuffer:frameImage];
    if (copy != NULL) CVPixelBufferRelease(copy);
    CMTime displayed = _timings == nil ? kCMTimeInvalid : SampleDisplayTime(sample);
    [self discardPending];
    RTCVideoFrame *frame = [[RTCVideoFrame alloc] initWithBuffer:buffer
                                                       rotation:RTCVideoRotation_0
                                                    timeStampNs:CMTimeConvertScale(
                                                        timestamp, NSEC_PER_SEC,
                                                        kCMTimeRoundingMethod_Default).value];
    if (!self.active || configuration != self.configuration) return;
    [_capturer.delegate capturer:_capturer didCaptureVideoFrame:frame];
    if (_timings != nil) {
      [_timings recordWidth:width
                     height:height
                  displayed:displayed
                    arrival:_pendingArrival
                    handoff:CMClockGetTime(CMClockGetHostTimeClock())];
    }
  }
}

- (void)retryPending {
  if (_retryScheduled) return;
  _retryScheduled = YES;
  __weak CaptureDelivery *weakDelivery = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 16 * NSEC_PER_MSEC), _queue, ^{
    CaptureDelivery *delivery = weakDelivery;
    if (delivery != nil) {
      delivery->_retryScheduled = NO;
      [delivery deliverPending];
    }
  });
}
@end
