#import "MacScreenCapture.h"
#import "../../native/stream_size.h"
#import "../../native/macos_capture_buffers.h"

#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <WebRTC/WebRTC.h>
#import <flutter_webrtc/FlutterWebRTCPlugin.h>
#import <flutter_webrtc/LocalVideoTrack.h>
#include <math.h>
#include <os/log.h>
#include <stdlib.h>

enum { kTimingSamples = 512 };

typedef struct {
  double values[kTimingSamples];
  size_t count;
} CaptureTimingSamples;

static void AddTiming(CaptureTimingSamples *samples, CMTime start, CMTime end) {
  if (samples->count >= kTimingSamples || !CMTIME_IS_NUMERIC(start)) return;
  double milliseconds = CMTimeGetSeconds(CMTimeSubtract(end, start)) * 1000;
  if (isfinite(milliseconds) && milliseconds >= 0) {
    samples->values[samples->count++] = milliseconds;
  }
}

static int CompareTiming(const void *left, const void *right) {
  double a = *(const double *)left;
  double b = *(const double *)right;
  return (a > b) - (a < b);
}

static void AppendTiming(NSMutableString *log, NSString *label, CaptureTimingSamples *samples) {
  size_t count = samples->count;
  if (count == 0) return;
  qsort(samples->values, count, sizeof(double), CompareTiming);
  double median = (samples->values[(count - 1) / 2] + samples->values[count / 2]) / 2;
  double p95 = samples->values[(count * 95 + 99) / 100 - 1];
  [log appendFormat:@" %@_p50_ms=%.2f %@_p95_ms=%.2f", label, median, label, p95];
  samples->count = 0;
}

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

@interface CaptureTimings : NSObject
- (void)replacedPendingFrame;
- (void)recordWidth:(size_t)width height:(size_t)height displayed:(CMTime)displayed
            arrival:(CMTime)arrival handoff:(CMTime)handoff;
@end

@implementation CaptureTimings {
  CMTime _intervalStart;
  unsigned int _frameCount;
  unsigned int _replacedCount;
  CaptureTimingSamples _displayToCallback;
  CaptureTimingSamples _callbackToWebRTC;
}

- (instancetype)init {
  if ((self = [super init])) {
    _intervalStart = CMClockGetTime(CMClockGetHostTimeClock());
  }
  return self;
}

- (void)replacedPendingFrame {
  _replacedCount++;
}

- (void)recordWidth:(size_t)width height:(size_t)height displayed:(CMTime)displayed
            arrival:(CMTime)arrival handoff:(CMTime)handoff {
  _frameCount++;
  AddTiming(&_displayToCallback, displayed, arrival);
  AddTiming(&_callbackToWebRTC, arrival, handoff);

  double elapsed = CMTimeGetSeconds(CMTimeSubtract(handoff, _intervalStart));
  if (elapsed >= 6) {
    NSMutableString *log = [NSMutableString stringWithFormat:
        @"Aedux macOS capture %zux%zu capture_fps=%.1f replaced_frames=%u",
        width, height, _frameCount / elapsed, _replacedCount];
    AppendTiming(log, @"display_to_callback", &_displayToCallback);
    AppendTiming(log, @"callback_to_webrtc", &_callbackToWebRTC);
    os_log(OS_LOG_DEFAULT, "%{public}@", log);
    _intervalStart = handoff;
    _frameCount = 0;
    _replacedCount = 0;
  }
}

@end

@interface CaptureDelivery : NSObject
@property(atomic, strong) SCStreamConfiguration *configuration;
@property(atomic) BOOL active;
- (instancetype)initWithSource:(RTCVideoSource *)source
                         queue:(dispatch_queue_t)queue
                detachSurfaces:(BOOL)detachSurfaces
                   diagnostics:(BOOL)diagnostics;
- (void)submitSample:(CMSampleBufferRef)sample;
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
  CMTime _pendingArrival;
  BOOL _retryScheduled;
}

- (instancetype)initWithSource:(RTCVideoSource *)source
                         queue:(dispatch_queue_t)queue
                detachSurfaces:(BOOL)detachSurfaces
                   diagnostics:(BOOL)diagnostics {
  if ((self = [super init])) {
    _capturer = [[RTCVideoCapturer alloc] initWithDelegate:source];
    _queue = queue;
    _detachSurfaces = detachSurfaces;
    _timings = diagnostics ? [[CaptureTimings alloc] init] : nil;
    _poolLimit = @{(__bridge NSString *)kCVPixelBufferPoolAllocationThresholdKey: @4};
    _active = YES;
  }
  return self;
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

- (BOOL)matchesConfiguration:(CVPixelBufferRef)image {
  SCStreamConfiguration *configuration = self.configuration;
  return image != NULL && CVPixelBufferGetWidth(image) == configuration.width &&
      CVPixelBufferGetHeight(image) == configuration.height;
}

- (void)submitSample:(CMSampleBufferRef)sample {
  CMTime arrival = _timings == nil ? kCMTimeInvalid : CMClockGetTime(CMClockGetHostTimeClock());
  if (!self.active || !CMSampleBufferIsValid(sample) ||
      !CMTIME_IS_NUMERIC(CMSampleBufferGetPresentationTimeStamp(sample)) ||
      ![self matchesConfiguration:CMSampleBufferGetImageBuffer(sample)]) return;

  NSNumber *status = SampleMetadata(sample)[SCStreamFrameInfoStatus];
  if (status != nil && (status.integerValue == SCFrameStatusIdle ||
                        status.integerValue == SCFrameStatusSuspended ||
                        status.integerValue == SCFrameStatusStopped)) return;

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
    if (!self.active || ![self matchesConfiguration:image]) {
      _pending = NULL;
      CFRelease(sample);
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
        _pending = NULL;
        CFRelease(sample);
        return;
      }
    }

    // In Extend, WebRTC owns a copy and cannot hold onto a ScreenCaptureKit surface.
    _pending = NULL;
    CMTime timestamp = CMSampleBufferGetPresentationTimeStamp(sample);
    CVPixelBufferRef frameImage = copy != NULL ? copy : image;
    size_t width = CVPixelBufferGetWidth(frameImage);
    size_t height = CVPixelBufferGetHeight(frameImage);
    RTCCVPixelBuffer *buffer = [[RTCCVPixelBuffer alloc] initWithPixelBuffer:frameImage];
    if (copy != NULL) CVPixelBufferRelease(copy);
    CMTime displayed = _timings == nil ? kCMTimeInvalid : SampleDisplayTime(sample);
    CFRelease(sample);
    RTCVideoFrame *frame = [[RTCVideoFrame alloc] initWithBuffer:buffer
                                                       rotation:RTCVideoRotation_0
                                                    timeStampNs:CMTimeConvertScale(
                                                        timestamp, NSEC_PER_SEC,
                                                        kCMTimeRoundingMethod_Default).value];
    if (!self.active || ![self matchesConfiguration:frameImage]) return;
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

@interface MacScreenCapture () <SCStreamOutput>
@property(atomic, strong) SCStream *stream;
@property(nonatomic) AeduxFrameSize sourceSize;
@property(nonatomic, copy) FlutterResult resolutionResult;
@property(atomic, strong) CaptureDelivery *delivery;
@property(nonatomic, strong) RTCVideoSource *source;
@end

static SCStreamConfiguration *CaptureConfiguration(
    AeduxFrameSize size, CMTime interval) {
  SCStreamConfiguration *configuration = [[SCStreamConfiguration alloc] init];
  configuration.width = (size_t)size.width;
  configuration.height = (size_t)size.height;
  configuration.minimumFrameInterval = interval;
  configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange;
  configuration.queueDepth = 3;
  configuration.showsCursor = YES;
  return configuration;
}

static FlutterError *ResolutionError(NSString *message) {
  return [FlutterError errorWithCode:@"capture_resolution" message:message details:nil];
}

@implementation MacScreenCapture

- (void)startDisplay:(NSString *)displayID
              stream:(NSString *)streamID
          sourceSize:(CGSize)sourceSize
           resolution:(int)resolution
            frameRate:(int)frameRate
           diagnostics:(BOOL)diagnostics
              result:(FlutterResult)result {
  if (!AeduxValidResolution(resolution)) {
    result(ResolutionError(@"Choose 1080p, 720p, or 540p."));
    return;
  }
  FlutterWebRTCPlugin *plugin = [FlutterWebRTCPlugin sharedSingleton];
  RTCMediaStream *media = plugin.localStreams[streamID];
  if (self.stream != nil || media == nil) {
    result([FlutterError errorWithCode:@"capture_busy"
                               message:@"The video stream could not start."
                               details:nil]);
    return;
  }

  [SCShareableContent getShareableContentWithCompletionHandler:^(
      SCShareableContent *content, NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      SCDisplay *selected = nil;
      if (error == nil) {
        for (SCDisplay *screen in content.displays) {
          if ([[NSString stringWithFormat:@"%u", screen.displayID] isEqualToString:displayID]) {
            selected = screen;
            break;
          }
        }
      }
      if (selected == nil) {
        result([FlutterError errorWithCode:@"display_unavailable"
                                   message:@"The selected display is unavailable for screen capture."
                                   details:nil]);
        return;
      }

      SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:selected
                                                        excludingWindows:@[]];
      AeduxFrameSize nativeSize = {(int)sourceSize.width, (int)sourceSize.height};
      if (CGSizeEqualToSize(sourceSize, CGSizeZero)) {
        CGDisplayModeRef mode = CGDisplayCopyDisplayMode(selected.displayID);
        int width = mode == NULL ? (int)selected.width : (int)CGDisplayModeGetPixelWidth(mode);
        int height = mode == NULL ? (int)selected.height : (int)CGDisplayModeGetPixelHeight(mode);
        if (mode != NULL) CGDisplayModeRelease(mode);
        if ((width < height && selected.width > selected.height) ||
            (width > height && selected.width < selected.height)) {
          int unrotatedWidth = width;
          width = height;
          height = unrotatedWidth;
        }
        nativeSize = (AeduxFrameSize){width, height};
      }
      AeduxFrameSize captureSize = AeduxStreamSize(nativeSize.width, nativeSize.height, resolution);
      if (captureSize.width < 2 || captureSize.height < 2) {
        result([FlutterError errorWithCode:@"display_unavailable"
                                   message:@"The selected display has no usable capture size."
                                   details:nil]);
        return;
      }
      RTCVideoSource *source = [plugin.peerConnectionFactory videoSourceForScreenCast:YES];
      self.source = source;
      SCStreamConfiguration *configuration = CaptureConfiguration(
          captureSize, CMTimeMake(1, frameRate));

      SCStream *stream = [[SCStream alloc] initWithFilter:filter
                                           configuration:configuration
                                                delegate:nil];
      NSError *outputError = nil;
      dispatch_queue_attr_t queueAttributes = dispatch_queue_attr_make_with_autorelease_frequency(
          DISPATCH_QUEUE_SERIAL, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM);
      dispatch_queue_t queue = dispatch_queue_create("aedux.screen.capture", queueAttributes);
      if (![stream addStreamOutput:self type:SCStreamOutputTypeScreen
           sampleHandlerQueue:queue error:&outputError]) {
        self.source = nil;
        result([FlutterError errorWithCode:@"capture_output"
                                   message:@"Could not initialize ScreenCaptureKit."
                                   details:nil]);
        return;
      }

      self.sourceSize = nativeSize;
      CaptureDelivery *delivery = [[CaptureDelivery alloc]
          initWithSource:source queue:queue
          detachSurfaces:!CGSizeEqualToSize(sourceSize, CGSizeZero)
          diagnostics:diagnostics];
      delivery.configuration = configuration;
      self.delivery = delivery;
      self.stream = stream;
      [stream startCaptureWithCompletionHandler:^(NSError *startError) {
        dispatch_async(dispatch_get_main_queue(), ^{
          if (startError != nil) {
            self.stream = nil;
            delivery.active = NO;
            self.delivery = nil;
            self.source = nil;
            result([FlutterError errorWithCode:@"capture_start"
                                       message:@"Could not start ScreenCaptureKit."
                                       details:nil]);
            return;
          }
          NSString *trackID = NSUUID.UUID.UUIDString;
          RTCVideoTrack *track = [plugin.peerConnectionFactory videoTrackWithSource:source
                                                                           trackId:trackID];
          [media addVideoTrack:track];
          plugin.localTracks[trackID] = [[LocalVideoTrack alloc] initWithTrack:track];
          result(nil);
        });
      }];
    });
  }];
}

- (void)setResolution:(int)resolution result:(FlutterResult)result {
  SCStream *stream = self.stream;
  CaptureDelivery *delivery = self.delivery;
  SCStreamConfiguration *current = delivery.configuration;
  if (stream == nil || current == nil || self.resolutionResult != nil ||
      !AeduxValidResolution(resolution)) {
    result(ResolutionError(@"The stream resolution could not be changed."));
    return;
  }
  AeduxFrameSize size = AeduxStreamSize(self.sourceSize.width, self.sourceSize.height, resolution);
  if (current.width == (size_t)size.width && current.height == (size_t)size.height) {
    result(nil);
    return;
  }

  SCStreamConfiguration *next = CaptureConfiguration(size, current.minimumFrameInterval);
  self.resolutionResult = result;
  [stream updateConfiguration:next completionHandler:^(NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (self.stream != stream || self.resolutionResult == nil) return;
      FlutterResult completion = self.resolutionResult;
      self.resolutionResult = nil;
      if (error != nil) {
        completion(ResolutionError(@"ScreenCaptureKit could not change the stream resolution."));
      } else {
        delivery.configuration = next;
        completion(nil);
      }
    });
  }];
}

- (void)stop:(FlutterResult)result {
  SCStream *stream = self.stream;
  if (stream == nil) {
    result(nil);
    return;
  }

  self.delivery.active = NO;
  FlutterResult pending = self.resolutionResult;
  self.resolutionResult = nil;
  if (pending != nil) pending(ResolutionError(@"The capture session ended."));

  [stream stopCaptureWithCompletionHandler:^(__unused NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      self.stream = nil;
      self.delivery = nil;
      self.source = nil;
      result(nil);
    });
  }];
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample
        ofType:(SCStreamOutputType)type {
  if (stream != self.stream || type != SCStreamOutputTypeScreen) return;
  [self.delivery submitSample:sample];
}

@end
