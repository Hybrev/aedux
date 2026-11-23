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

static int64_t FrameTimeNs(CMTime time) {
  return CMTimeConvertScale(time, NSEC_PER_SEC, kCMTimeRoundingMethod_Default).value;
}

@interface CaptureDelivery ()
@property(atomic) BOOL active;
@end

@implementation CaptureDelivery {
  RTCVideoCapturer *_capturer;
  dispatch_queue_t _queue;
  CaptureTimings *_timings;
  RTCCVPixelBuffer *_lastImage;
  dispatch_source_t _repeatTimer;
  int64_t _frameInterval;
  int64_t _nextRepeat;
  int64_t _lastTimestamp;
  int64_t _lastHandoff;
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
                       frameRate:(int)frameRate
                     diagnostics:(BOOL)diagnostics {
  if ((self = [super init])) {
    _capturer = [[RTCVideoCapturer alloc] initWithDelegate:delegate];
    _queue = queue;
    _configuration = configuration;
    _timings = diagnostics ? [[CaptureTimings alloc] init] : nil;
    // Reserve one surface for the repeat cache in addition to the four sender surfaces.
    _poolLimit = @{(__bridge NSString *)kCVPixelBufferPoolAllocationThresholdKey: @5};
    _frameInterval = NSEC_PER_SEC / frameRate;
    _repeatTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT, queue);
    dispatch_source_set_timer(_repeatTimer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
    __weak CaptureDelivery *weakDelivery = self;
    dispatch_source_set_event_handler(_repeatTimer, ^{
      [weakDelivery repeatIfDue];
    });
    dispatch_activate(_repeatTimer);
    _active = YES;
  }
  return self;
}

// Enqueue before asking ScreenCaptureKit to resize. Sample callbacks use this same queue.
- (void)expectConfiguration:(SCStreamConfiguration *)configuration {
  dispatch_async(_queue, ^{
    if (!self.active) return;
    self->_expectedConfiguration = configuration;
    [self pauseRepeat];
  });
}

- (void)restoreConfiguration:(SCStreamConfiguration *)configuration {
  dispatch_async(_queue, ^{
    if (!self.active) return;
    self->_expectedConfiguration = nil;
    if (self->_configuration != configuration) {
      [self discardPending];
      [self discardRepeat];
      self->_configuration = configuration;
    } else if (self->_lastImage != nil) {
      [self scheduleRepeatAfter:FrameTimeNs(CMClockGetTime(CMClockGetHostTimeClock()))];
    }
  });
}

- (void)deactivate {
  if (!self.active) return;
  self.active = NO;
  dispatch_async(_queue, ^{
    [self discardPending];
    [self discardRepeat];
    dispatch_source_cancel(self->_repeatTimer);
  });
}

- (void)discardRepeat {
  _lastImage = nil;
  [self pauseRepeat];
}

- (void)pauseRepeat {
  dispatch_source_set_timer(_repeatTimer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
}

- (void)scheduleRepeatAfter:(int64_t)now {
  // Give a near-due fresh frame priority over a repeat at the sender's rate ceiling.
  _nextRepeat = now + _frameInterval + _frameInterval / 8;
  [self armRepeatFrom:FrameTimeNs(CMClockGetTime(CMClockGetHostTimeClock()))];
}

- (void)armRepeatFrom:(int64_t)now {
  dispatch_source_set_timer(_repeatTimer, dispatch_time(DISPATCH_TIME_NOW, MAX(0, _nextRepeat - now)),
                            DISPATCH_TIME_FOREVER, NSEC_PER_MSEC / 4);
}

- (void)sendImage:(RTCCVPixelBuffer *)buffer timestamp:(int64_t)timestamp at:(int64_t)now {
  // WebRTC converts capture timestamps to microseconds.
  if (_lastHandoff != 0) timestamp = MAX(timestamp, _lastTimestamp + NSEC_PER_USEC);
  _lastTimestamp = timestamp;
  _lastHandoff = now;
  RTCVideoFrame *frame = [[RTCVideoFrame alloc] initWithBuffer:buffer
                                                     rotation:RTCVideoRotation_0
                                                  timeStampNs:timestamp];
  [_capturer.delegate capturer:_capturer didCaptureVideoFrame:frame];
}

- (void)repeatIfDue {
  if (!self.active || _lastImage == nil || _expectedConfiguration != nil) return;
  CMTime time = CMClockGetTime(CMClockGetHostTimeClock());
  int64_t now = FrameTimeNs(time);
  if (now >= _nextRepeat) {
    if (_pending == NULL) {
      [self sendImage:_lastImage timestamp:_lastTimestamp + now - _lastHandoff at:now];
      [_timings recordRepeatAt:time width:_configuration.width height:_configuration.height];
    }
    _nextRepeat += _frameInterval;
    now = FrameTimeNs(CMClockGetTime(CMClockGetHostTimeClock()));
    if (_nextRepeat - now < _frameInterval / 2) _nextRepeat = now + _frameInterval;
  }
  [self armRepeatFrom:now];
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
  dispatch_source_cancel(_repeatTimer);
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

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
  [self deactivate];
  NSLog(@"Aedux macOS capture stopped (domain=%@ code=%ld)", error.domain, (long)error.code);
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
  switch (status.integerValue) {
    case SCFrameStatusStopped:
      [self deactivate];
      return;
    case SCFrameStatusBlank:
    case SCFrameStatusSuspended:
      [self discardPending];
      [self discardRepeat];
      return;
    case SCFrameStatusIdle:
      return;
    default:
      break;
  }
  if (!valid || !CMTIME_IS_NUMERIC(CMSampleBufferGetPresentationTimeStamp(sample))) return;
  CVPixelBufferRef image = CMSampleBufferGetImageBuffer(sample);
  if (image == NULL) return;

  size_t width = CVPixelBufferGetWidth(image);
  size_t height = CVPixelBufferGetHeight(image);
  if (_expectedConfiguration != nil && width == _expectedConfiguration.width &&
      height == _expectedConfiguration.height) {
    [self discardPending];
    [self discardRepeat];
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
    CVReturn status = [self copyImage:image into:&copy];
    if (status == kCVReturnWouldExceedAllocationThreshold) {
      [_timings stalledOnPool];
      return NO;
    }
    if (status != kCVReturnSuccess) return YES;

    CMTime timestamp = CMSampleBufferGetPresentationTimeStamp(sample);
    RTCCVPixelBuffer *buffer = [[RTCCVPixelBuffer alloc] initWithPixelBuffer:copy];
    CVPixelBufferRelease(copy);
    if (!self.active) return YES;
    int64_t now = FrameTimeNs(CMClockGetTime(CMClockGetHostTimeClock()));
    [self sendImage:buffer timestamp:FrameTimeNs(timestamp) at:now];
    _lastImage = buffer;
    if (_expectedConfiguration == nil) {
      [self scheduleRepeatAfter:now];
    }
    if (_timings != nil) {
      [_timings recordDisplayed:displayed arrival:arrival
                        handoff:CMClockGetTime(CMClockGetHostTimeClock())];
    }
    return YES;
  }
}

@end
