#import "MacScreenCapture.h"
#import "CaptureDelivery.h"
#import "../../native/stream_size.h"

#import <WebRTC/WebRTC.h>
#import <flutter_webrtc/FlutterWebRTCPlugin.h>
#import <flutter_webrtc/LocalVideoTrack.h>

@interface MacScreenCapture () <SCStreamOutput>
@property(atomic, strong) SCStream *stream;
@property(nonatomic) NSUInteger captureGeneration;
@property(nonatomic) BOOL lookingUpDisplay;
@property(nonatomic) AeduxFrameSize sourceSize;
@property(nonatomic) BOOL capturingExtend;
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

static FlutterError *CaptureEnded(void) {
  return [FlutterError errorWithCode:@"capture_start"
                             message:@"The capture session ended before video started."
                             details:nil];
}

@implementation MacScreenCapture

- (void)startDisplay:(NSString *)displayID
              stream:(NSString *)streamID
          sourceSize:(CGSize)sourceSize
           resolution:(int)resolution
            frameRate:(int)frameRate
           diagnostics:(BOOL)diagnostics
              result:(FlutterResult)result {
  if (!AeduxValidResolution(resolution) &&
      !(resolution == AEDUX_NATIVE_RESOLUTION &&
        AeduxValidMonitorSize((int)sourceSize.width, (int)sourceSize.height))) {
    result(ResolutionError(@"The capture resolution is unsupported."));
    return;
  }
  FlutterWebRTCPlugin *plugin = [FlutterWebRTCPlugin sharedSingleton];
  RTCMediaStream *media = plugin.localStreams[streamID];
  if (self.stream != nil || self.lookingUpDisplay || media == nil) {
    result([FlutterError errorWithCode:@"capture_busy"
                               message:@"The video stream could not start."
                               details:nil]);
    return;
  }

  NSUInteger generation = ++self.captureGeneration;
  self.lookingUpDisplay = YES;
  [SCShareableContent getShareableContentWithCompletionHandler:^(
      SCShareableContent *content, NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (self.captureGeneration != generation) {
        result(CaptureEnded());
        return;
      }
      self.lookingUpDisplay = NO;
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
      self.capturingExtend = !CGSizeEqualToSize(sourceSize, CGSizeZero);
      // The virtual display already clocks updates at 60 Hz.
      CMTime interval = self.capturingExtend && frameRate == 60
          ? kCMTimeZero : CMTimeMake(1, frameRate);
      SCStreamConfiguration *configuration = CaptureConfiguration(captureSize, interval);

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
          initWithDelegate:source queue:queue
          detachSurfaces:self.capturingExtend
          diagnostics:diagnostics];
      delivery.configuration = configuration;
      self.delivery = delivery;
      self.stream = stream;
      [stream startCaptureWithCompletionHandler:^(NSError *startError) {
        dispatch_async(dispatch_get_main_queue(), ^{
          if (self.captureGeneration != generation || self.stream != stream) {
            result(CaptureEnded());
            return;
          }
          if (startError != nil) {
            self.stream = nil;
            [delivery deactivate];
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
      !(AeduxValidResolution(resolution) ||
        (self.capturingExtend && resolution == AEDUX_NATIVE_RESOLUTION))) {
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
  self.captureGeneration++;
  self.lookingUpDisplay = NO;
  SCStream *stream = self.stream;
  if (stream == nil) {
    result(nil);
    return;
  }

  [self.delivery deactivate];
  FlutterResult pending = self.resolutionResult;
  self.resolutionResult = nil;
  if (pending != nil) pending(ResolutionError(@"The capture session ended."));

  [stream stopCaptureWithCompletionHandler:^(__unused NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (self.stream == stream) {
        self.stream = nil;
        self.delivery = nil;
        self.source = nil;
      }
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
