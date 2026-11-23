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
  SCStreamConfiguration *_configuration;
  SCStreamConfiguration *_expectedConfiguration;
  CMTime _pendingArrival;
  id _poolObserver;
}

- (instancetype)initWithDelegate:(id<RTCVideoCapturerDelegate>)delegate
                           queue:(dispatch_queue_t)queue
                   configuration:(SCStreamConfiguration *)configuration
                  detachSurfaces:(BOOL)detachSurfaces
                     diagnostics:(BOOL)diagnostics {
  if ((self = [super init])) {
    _capturer = [[RTCVideoCapturer alloc] initWithDelegate:delegate];
    _queue = queue;
    _configuration = configuration;
    _detachSurfaces = detachSurfaces;
    _timings = diagnostics ? [[CaptureTimings alloc] init] : nil;
    _poolLimit = @{(__bridge NSString *)kCVPixelBufferPoolAllocationThresholdKey: @4};
    _active = YES;
  }
  return self;
}

// Enqueue before asking ScreenCaptureKit to resize. Sample callbacks use this same queue.
- (void)expectConfiguration:(SCStreamConfiguration *)configuration {
  dispatch_async(_queue, ^{
    self->_expectedConfiguration = configuration;
  });
}

- (void)restoreConfiguration:(SCStreamConfiguration *)configuration {
  dispatch_async(_queue, ^{
    self->_expectedConfiguration = nil;
    if (self->_configuration != configuration) {
      [self discardPending];
      self->_configuration = configuration;
    }
  });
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
}

- (void)stopObservingPool {
  if (_poolObserver != nil) {
    [[NSNotificationCenter defaultCenter] removeObserver:_poolObserver];
    _poolObserver = nil;
  }
}

- (void)dealloc {
  [self stopObservingPool];
  if (_pending != NULL) CFRelease(_pending);
  if (_pool != NULL) CVPixelBufferPoolRelease(_pool);
}

- (CVReturn)copyImage:(CVPixelBufferRef)image into:(CVPixelBufferRef *)copy {
  size_t width = CVPixelBufferGetWidth(image);
  size_t height = CVPixelBufferGetHeight(image);
  if (_pool == NULL || _width != width || _height != height) {
    [self stopObservingPool];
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
    __weak CaptureDelivery *weakDelivery = self;
    dispatch_queue_t queue = _queue;
    _poolObserver = [[NSNotificationCenter defaultCenter]
        addObserverForName:(__bridge NSString *)kCVPixelBufferPoolFreeBufferNotification
        object:(__bridge id)_pool queue:nil usingBlock:^(__unused NSNotification *note) {
          dispatch_async(queue, ^{
            [weakDelivery deliverPending];
          });
        }];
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

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample
        ofType:(SCStreamOutputType)type {
  if (type == SCStreamOutputTypeScreen) [self submitSample:sample];
}

- (void)submitSample:(CMSampleBufferRef)sample {
  if (!self.active) return;
  BOOL valid = CMSampleBufferIsValid(sample);
  NSNumber *status = valid ? SampleMetadata(sample)[SCStreamFrameInfoStatus] : nil;
  CMTime arrival = kCMTimeInvalid;
  if (_timings != nil) {
    arrival = CMClockGetTime(CMClockGetHostTimeClock());
    [_timings callbackAt:arrival status:status width:_configuration.width height:_configuration.height];
  }
  if (!valid || !CMTIME_IS_NUMERIC(CMSampleBufferGetPresentationTimeStamp(sample))) return;
  CVPixelBufferRef image = CMSampleBufferGetImageBuffer(sample);
  if (image == NULL) return;

  if (status != nil && (status.integerValue == SCFrameStatusIdle ||
                        status.integerValue == SCFrameStatusSuspended ||
                        status.integerValue == SCFrameStatusStopped)) return;

  size_t width = CVPixelBufferGetWidth(image);
  size_t height = CVPixelBufferGetHeight(image);
  if (_expectedConfiguration != nil && width == _expectedConfiguration.width &&
      height == _expectedConfiguration.height) {
    [self discardPending];
    _configuration = _expectedConfiguration;
    _expectedConfiguration = nil;
  } else if (width != _configuration.width || height != _configuration.height) {
    [_timings mismatchedFrame];
    return;
  }
  [_timings acceptedFrame];
  if (_pending != NULL) {
    CFRelease(_pending);
    [_timings replacedPendingFrame];
  }
  _pending = (CMSampleBufferRef)CFRetain(sample);
  _pendingArrival = arrival;
  [self deliverPending];
}

- (void)deliverPending {
  @autoreleasepool {
    if (_pending == NULL) return;
    CMSampleBufferRef sample = _pending;
    CVPixelBufferRef image = CMSampleBufferGetImageBuffer(sample);
    if (!self.active) {
      [self discardPending];
      return;
    }
    CVPixelBufferRef copy = NULL;
    if (_detachSurfaces) {
      CVReturn status = [self copyImage:image into:&copy];
      if (status == kCVReturnWouldExceedAllocationThreshold) {
        [_timings stalledOnPool];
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
    RTCCVPixelBuffer *buffer = [[RTCCVPixelBuffer alloc] initWithPixelBuffer:frameImage];
    if (copy != NULL) CVPixelBufferRelease(copy);
    CMTime displayed = _timings == nil ? kCMTimeInvalid : SampleDisplayTime(sample);
    [self discardPending];
    RTCVideoFrame *frame = [[RTCVideoFrame alloc] initWithBuffer:buffer
                                                       rotation:RTCVideoRotation_0
                                                    timeStampNs:CMTimeConvertScale(
                                                        timestamp, NSEC_PER_SEC,
                                                        kCMTimeRoundingMethod_Default).value];
    if (!self.active) return;
    [_capturer.delegate capturer:_capturer didCaptureVideoFrame:frame];
    if (_timings != nil) {
      [_timings recordDisplayed:displayed arrival:_pendingArrival
                        handoff:CMClockGetTime(CMClockGetHostTimeClock())];
    }
  }
}

@end
