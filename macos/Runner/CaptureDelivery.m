#import "CaptureDelivery.h"
#import "CaptureTimings.h"
#import "../../native/macos_capture_buffers.h"

#import <WebRTC/WebRTC.h>

static NSDictionary *SampleMetadata(CMSampleBufferRef sample) {
  NSArray *attachments = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
  return attachments.firstObject;
}

static CMTime SampleDisplayTime(NSDictionary *metadata, NSNumber *status) {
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
  CMTime _pendingDisplayTime;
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
  CMTime start = _timings ? CMClockGetTime(CMClockGetHostTimeClock()) : kCMTimeInvalid;
  status = AeduxCopyNV12(image, destination);
  if (_timings && status == kCVReturnSuccess) {
    [_timings copiedFrom:start until:CMClockGetTime(CMClockGetHostTimeClock())];
  }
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
  NSDictionary *metadata = valid ? SampleMetadata(sample) : nil;
  NSNumber *status = metadata[SCStreamFrameInfoStatus];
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
    [self discardPending];
    [_timings replacedPendingFrame];
  }
  CMTime displayed = _timings == nil ? kCMTimeInvalid : SampleDisplayTime(metadata, status);
  if (![self deliver:sample image:image displayed:displayed arrival:arrival]) {
    _pending = (CMSampleBufferRef)CFRetain(sample);
    _pendingArrival = arrival;
    _pendingDisplayTime = displayed;
  }
}

- (void)deliverPending {
  if (_pending == NULL) return;
  if (!self.active || [self deliver:_pending image:CMSampleBufferGetImageBuffer(_pending)
                          displayed:_pendingDisplayTime arrival:_pendingArrival]) {
    [self discardPending];
  }
}

// Only pool backpressure needs another delivery attempt.
- (BOOL)deliver:(CMSampleBufferRef)sample image:(CVPixelBufferRef)image
      displayed:(CMTime)displayed arrival:(CMTime)arrival {
  @autoreleasepool {
    CVPixelBufferRef copy = NULL;
    if (_detachSurfaces) {
      CVReturn status = [self copyImage:image into:&copy];
      if (status == kCVReturnWouldExceedAllocationThreshold) {
        [_timings stalledOnPool];
        return NO;
      }
      if (status != kCVReturnSuccess) return YES;
    }

    CMTime timestamp = CMSampleBufferGetPresentationTimeStamp(sample);
    RTCCVPixelBuffer *buffer = [[RTCCVPixelBuffer alloc] initWithPixelBuffer:copy ?: image];
    if (copy != NULL) CVPixelBufferRelease(copy);
    RTCVideoFrame *frame = [[RTCVideoFrame alloc] initWithBuffer:buffer
                                                       rotation:RTCVideoRotation_0
                                                    timeStampNs:CMTimeConvertScale(
                                                        timestamp, NSEC_PER_SEC,
                                                        kCMTimeRoundingMethod_Default).value];
    if (!self.active) return YES;
    [_capturer.delegate capturer:_capturer didCaptureVideoFrame:frame];
    if (_timings != nil) {
      [_timings recordDisplayed:displayed arrival:arrival
                        handoff:CMClockGetTime(CMClockGetHostTimeClock())];
    }
    return YES;
  }
}

@end
