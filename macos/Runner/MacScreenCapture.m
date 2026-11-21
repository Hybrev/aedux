#import "MacScreenCapture.h"
#import "../../native/stream_size.h"

#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <WebRTC/WebRTC.h>
#import <flutter_webrtc/FlutterWebRTCPlugin.h>
#import <flutter_webrtc/LocalVideoTrack.h>
#include <math.h>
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

@interface CaptureTimings : NSObject
- (void)recordSample:(CMSampleBufferRef)sample arrival:(CMTime)arrival handoff:(CMTime)handoff;
@end

@implementation CaptureTimings {
  CMTime _intervalStart;
  unsigned int _frameCount;
  CaptureTimingSamples _displayToCallback;
  CaptureTimingSamples _callbackToWebRTC;
}

- (instancetype)init {
  if ((self = [super init])) {
    _intervalStart = CMClockGetTime(CMClockGetHostTimeClock());
  }
  return self;
}

- (void)recordSample:(CMSampleBufferRef)sample arrival:(CMTime)arrival handoff:(CMTime)handoff {
  _frameCount++;
  NSArray *attachments = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
  NSDictionary *metadata = attachments.firstObject;
  NSNumber *status = metadata[SCStreamFrameInfoStatus];
  NSNumber *displayTime = metadata[SCStreamFrameInfoDisplayTime];
  if (status != nil && (status.integerValue == SCFrameStatusComplete ||
                        status.integerValue == SCFrameStatusStarted) &&
      displayTime.unsignedLongLongValue > 0) {
    CMTime displayed = CMClockMakeHostTimeFromSystemUnits(displayTime.unsignedLongLongValue);
    AddTiming(&_displayToCallback, displayed, arrival);
  }
  AddTiming(&_callbackToWebRTC, arrival, handoff);

  double elapsed = CMTimeGetSeconds(CMTimeSubtract(handoff, _intervalStart));
  if (elapsed >= 6) {
    CVPixelBufferRef image = CMSampleBufferGetImageBuffer(sample);
    NSMutableString *log = [NSMutableString stringWithFormat:
        @"Aedux macOS capture %zux%zu capture_fps=%.1f",
        CVPixelBufferGetWidth(image), CVPixelBufferGetHeight(image),
        _frameCount / elapsed];
    AppendTiming(log, @"display_to_callback", &_displayToCallback);
    AppendTiming(log, @"callback_to_webrtc", &_callbackToWebRTC);
    NSLog(@"%@", log);
    _intervalStart = handoff;
    _frameCount = 0;
  }
}

@end

@interface MacScreenCapture () <SCStreamOutput>
@property(atomic, strong) SCStream *stream;
@property(atomic, strong) SCStreamConfiguration *configuration;
@property(nonatomic) AeduxFrameSize sourceSize;
@property(nonatomic, copy) FlutterResult resolutionResult;
@property(atomic, strong) CaptureTimings *timings;
@property(nonatomic, strong) RTCVideoCapturer *capturer;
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
      self.capturer = [[RTCVideoCapturer alloc] initWithDelegate:source];
      SCStreamConfiguration *configuration = CaptureConfiguration(
          captureSize, CMTimeMake(1, frameRate));

      SCStream *stream = [[SCStream alloc] initWithFilter:filter
                                           configuration:configuration
                                                delegate:nil];
      NSError *outputError = nil;
      dispatch_queue_t queue = dispatch_queue_create("aedux.screen.capture", DISPATCH_QUEUE_SERIAL);
      if (![stream addStreamOutput:self type:SCStreamOutputTypeScreen
           sampleHandlerQueue:queue error:&outputError]) {
        self.source = nil;
        self.capturer = nil;
        result([FlutterError errorWithCode:@"capture_output"
                                   message:@"Could not initialize ScreenCaptureKit."
                                   details:nil]);
        return;
      }

      self.configuration = configuration;
      self.sourceSize = nativeSize;
      self.timings = diagnostics ? [[CaptureTimings alloc] init] : nil;
      self.stream = stream;
      [stream startCaptureWithCompletionHandler:^(NSError *startError) {
        dispatch_async(dispatch_get_main_queue(), ^{
          if (startError != nil) {
            self.stream = nil;
            self.configuration = nil;
            self.timings = nil;
            self.source = nil;
            self.capturer = nil;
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
  SCStreamConfiguration *current = self.configuration;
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
        self.configuration = next;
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

  FlutterResult pending = self.resolutionResult;
  self.resolutionResult = nil;
  if (pending != nil) pending(ResolutionError(@"The capture session ended."));

  [stream stopCaptureWithCompletionHandler:^(__unused NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      self.stream = nil;
      self.configuration = nil;
      self.timings = nil;
      self.capturer = nil;
      self.source = nil;
      result(nil);
    });
  }];
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample
        ofType:(SCStreamOutputType)type {
  CaptureTimings *timings = self.timings;
  CMClockRef clock = timings == nil ? NULL : CMClockGetHostTimeClock();
  CMTime arrival = clock == NULL ? kCMTimeInvalid : CMClockGetTime(clock);
  if (stream != self.stream || type != SCStreamOutputTypeScreen ||
      !CMSampleBufferIsValid(sample)) return;
  CVPixelBufferRef image = CMSampleBufferGetImageBuffer(sample);
  SCStreamConfiguration *configuration = self.configuration;
  if (image == nil || CVPixelBufferGetWidth(image) != configuration.width ||
      CVPixelBufferGetHeight(image) != configuration.height) return;
  CMTime timestamp = CMSampleBufferGetPresentationTimeStamp(sample);
  if (!CMTIME_IS_NUMERIC(timestamp)) return;
  RTCVideoCapturer *capturer = self.capturer;
  if (capturer == nil) return;

  RTCCVPixelBuffer *buffer = [[RTCCVPixelBuffer alloc] initWithPixelBuffer:image];
  RTCVideoFrame *frame = [[RTCVideoFrame alloc] initWithBuffer:buffer
                                                     rotation:RTCVideoRotation_0
                                                  timeStampNs:(int64_t)(CMTimeGetSeconds(timestamp) * 1e9)];
  [capturer.delegate capturer:capturer didCaptureVideoFrame:frame];
  if (clock != NULL) [timings recordSample:sample arrival:arrival handoff:CMClockGetTime(clock)];
}

@end
