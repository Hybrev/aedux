#import "MacScreenCapture.h"
#import "CaptureDelivery.h"
#import "../../native/stream_size.h"

#import <AppKit/AppKit.h>
#import <WebRTC/WebRTC.h>
#import <flutter_webrtc/FlutterWebRTCPlugin.h>
#import <flutter_webrtc/LocalVideoTrack.h>

@interface MacScreenCapture ()
@property(atomic, strong) SCStream *stream;
@property(nonatomic) NSUInteger captureGeneration;
@property(nonatomic) BOOL lookingUpDisplay;
@property(nonatomic) AeduxFrameSize sourceSize;
@property(nonatomic) BOOL capturingExtend;
@property(nonatomic) CGDirectDisplayID displayID;
@property(nonatomic) CGSize lastBackingSize;
@property(nonatomic, copy) NSString *streamID;
@property(nonatomic, strong) id displayObserver;
@property(nonatomic) int desiredResolution;
@property(nonatomic) int appliedResolution;
@property(nonatomic) BOOL updating;
@property(nonatomic, strong) SCStreamConfiguration *appliedConfiguration;
@property(nonatomic, copy) FlutterResult resolutionResult;
@property(atomic, strong) CaptureDelivery *delivery;
@property(nonatomic, strong) RTCVideoSource *source;
@end

static CGSize BackingSize(CGDirectDisplayID displayID) {
  CGDisplayModeRef mode = CGDisplayCopyDisplayMode(displayID);
  if (mode == NULL) return CGSizeZero;
  CGSize size = CGSizeMake(CGDisplayModeGetPixelWidth(mode), CGDisplayModeGetPixelHeight(mode));
  CGDisplayModeRelease(mode);
  CGSize bounds = CGDisplayBounds(displayID).size;
  if (bounds.width <= 0 || bounds.height <= 0) return CGSizeZero;
  if ((size.width < size.height && bounds.width > bounds.height) ||
      (size.width > size.height && bounds.width < bounds.height)) {
    return CGSizeMake(size.height, size.width);
  }
  return size;
}

static SCStreamConfiguration *CaptureConfiguration(
    AeduxFrameSize size, CMTime interval, BOOL showsCursor) {
  SCStreamConfiguration *configuration = [[SCStreamConfiguration alloc] init];
  configuration.width = (size_t)size.width;
  configuration.height = (size_t)size.height;
  configuration.minimumFrameInterval = interval;
  configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange;
  configuration.queueDepth = 3;
  configuration.showsCursor = showsCursor;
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
          showsCursor:(BOOL)showsCursor
     explicitInterval:(BOOL)explicitInterval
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
      CGSize backing = BackingSize(selected.displayID);
      if (CGSizeEqualToSize(sourceSize, CGSizeZero)) {
        CGSize size = CGSizeEqualToSize(backing, CGSizeZero)
            ? CGSizeMake(selected.width, selected.height) : backing;
        nativeSize = (AeduxFrameSize){(int)size.width, (int)size.height};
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
      // The virtual display supplies its negotiated cadence.
      CMTime interval = self.capturingExtend && frameRate != 30 && !explicitInterval
          ? kCMTimeZero : CMTimeMake(1, frameRate);
      SCStreamConfiguration *configuration = CaptureConfiguration(captureSize, interval, showsCursor);
      if (diagnostics) {
        NSLog(@"Aedux macOS capture setup display=%u frame_rate=%d min_interval_ms=%.2f cursor=%@",
              selected.displayID, frameRate, CMTimeGetSeconds(interval) * 1000,
              showsCursor ? @"shown" : @"hidden");
      }

      NSError *outputError = nil;
      dispatch_queue_attr_t queueAttributes = dispatch_queue_attr_make_with_autorelease_frequency(
          DISPATCH_QUEUE_SERIAL, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM);
      dispatch_queue_t queue = dispatch_queue_create("aedux.screen.capture", queueAttributes);
      CaptureDelivery *delivery = [[CaptureDelivery alloc]
          initWithDelegate:source queue:queue configuration:configuration
          frameRate:frameRate diagnostics:diagnostics];
      SCStream *stream = [[SCStream alloc] initWithFilter:filter
                                           configuration:configuration
                                                delegate:delivery];
      if (![stream addStreamOutput:delivery type:SCStreamOutputTypeScreen
           sampleHandlerQueue:queue error:&outputError]) {
        self.source = nil;
        result([FlutterError errorWithCode:@"capture_output"
                                   message:@"Could not initialize ScreenCaptureKit."
                                   details:nil]);
        return;
      }

      self.sourceSize = nativeSize;
      self.lastBackingSize = backing;
      self.displayID = selected.displayID;
      self.streamID = streamID;
      self.desiredResolution = self.appliedResolution = resolution;
      self.appliedConfiguration = configuration;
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
          __weak MacScreenCapture *weakSelf = self;
          self.displayObserver = [NSNotificationCenter.defaultCenter
              addObserverForName:NSApplicationDidChangeScreenParametersNotification
              object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
                [weakSelf refreshBackingForGeneration:generation];
              }];
          [self publishDimensions];
          [self refreshBackingForGeneration:generation];
          result(nil);
        });
      }];
    });
  }];
}

- (void)publishDimensions {
  if (self.dimensionsChanged == nil) return;
  self.dimensionsChanged(@{@"streamId": self.streamID,
                           @"monitorWidth": @(self.sourceSize.width),
                           @"monitorHeight": @(self.sourceSize.height),
                           @"videoWidth": @(self.appliedConfiguration.width),
                           @"videoHeight": @(self.appliedConfiguration.height)});
}

- (void)refreshBackingForGeneration:(NSUInteger)generation {
  if (generation != self.captureGeneration || self.stream == nil) return;
  CGSize size = BackingSize(self.displayID);
  if (size.width < 2 || size.height < 2 || CGSizeEqualToSize(size, self.lastBackingSize)) return;
  self.lastBackingSize = size;
  self.sourceSize = (AeduxFrameSize){(int)size.width, (int)size.height};
  [self applyDesiredSize];
}

- (void)setResolution:(int)resolution result:(FlutterResult)result {
  if (self.displayObserver == nil || !(AeduxValidResolution(resolution) ||
      (self.capturingExtend && resolution == AEDUX_NATIVE_RESOLUTION))) {
    result(ResolutionError(@"The stream resolution could not be changed."));
    return;
  }
  FlutterResult superseded = self.resolutionResult;
  self.resolutionResult = result;
  self.desiredResolution = resolution;
  if (superseded != nil) superseded(ResolutionError(@"A newer resolution was selected."));
  [self applyDesiredSize];
}

- (void)applyDesiredSize {
  if (self.updating) return;
  SCStreamConfiguration *current = self.appliedConfiguration;
  int preset = self.desiredResolution;
  AeduxFrameSize size = AeduxStreamSize(self.sourceSize.width, self.sourceSize.height, preset);
  if (current.width == (size_t)size.width && current.height == (size_t)size.height) {
    self.appliedResolution = preset;
    [self publishDimensions];
    FlutterResult completion = self.resolutionResult;
    self.resolutionResult = nil;
    if (completion != nil) completion(nil);
    return;
  }

  self.updating = YES;
  NSUInteger generation = self.captureGeneration;
  SCStreamConfiguration *next = CaptureConfiguration(size, current.minimumFrameInterval,
                                                      current.showsCursor);
  CaptureDelivery *delivery = self.delivery;
  [delivery expectConfiguration:next];
  [self.stream updateConfiguration:next completionHandler:^(NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (generation != self.captureGeneration) return;
      self.updating = NO;
      if (error == nil) {
        self.appliedConfiguration = next;
        self.appliedResolution = preset;
      } else {
        [delivery restoreConfiguration:current];
        AeduxFrameSize latest = AeduxStreamSize(self.sourceSize.width, self.sourceSize.height,
                                                self.desiredResolution);
        if (size.width == latest.width && size.height == latest.height) {
          self.desiredResolution = self.appliedResolution;
          FlutterResult completion = self.resolutionResult;
          self.resolutionResult = nil;
          if (completion != nil) {
            completion(ResolutionError(@"ScreenCaptureKit could not change the stream resolution."));
          } else {
            NSLog(@"Aedux could not resize display capture: %@", error.localizedDescription);
          }
          [self publishDimensions];
          return;
        }
      }
      [self applyDesiredSize];
    });
  }];
}

- (void)stop:(FlutterResult)result {
  self.captureGeneration++;
  if (self.displayObserver != nil) {
    [NSNotificationCenter.defaultCenter removeObserver:self.displayObserver];
    self.displayObserver = nil;
  }
  self.updating = NO;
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

@end
