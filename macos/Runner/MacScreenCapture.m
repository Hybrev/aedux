#import "MacScreenCapture.h"

#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <WebRTC/WebRTC.h>
#import <flutter_webrtc/FlutterWebRTCPlugin.h>
#import <flutter_webrtc/LocalVideoTrack.h>

@interface MacScreenCapture () <SCStreamOutput>
@property(nonatomic, strong) SCStream *stream;
@property(nonatomic, strong) RTCVideoCapturer *capturer;
@property(nonatomic, strong) RTCVideoSource *source;
@end

@implementation MacScreenCapture

- (void)startDisplay:(NSString *)displayID
              stream:(NSString *)streamID
          outputSize:(CGSize)outputSize
              result:(FlutterResult)result {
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

      RTCVideoSource *source = [plugin.peerConnectionFactory videoSourceForScreenCast:YES];
      self.source = source;
      self.capturer = [[RTCVideoCapturer alloc] initWithDelegate:source];
      SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:selected
                                                        excludingWindows:@[]];
      SCStreamConfiguration *configuration = [[SCStreamConfiguration alloc] init];
      CGDisplayModeRef mode = CGDisplayCopyDisplayMode(selected.displayID);
      configuration.width = mode == NULL ? selected.width : CGDisplayModeGetPixelWidth(mode);
      configuration.height = mode == NULL ? selected.height : CGDisplayModeGetPixelHeight(mode);
      if (mode != NULL) CGDisplayModeRelease(mode);
      if (!CGSizeEqualToSize(outputSize, CGSizeZero)) {
        configuration.width = (size_t)outputSize.width;
        configuration.height = (size_t)outputSize.height;
      }
      configuration.minimumFrameInterval = CMTimeMake(1, 60);
      configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange;
      configuration.queueDepth = 3;
      configuration.showsCursor = YES;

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

      self.stream = stream;
      [stream startCaptureWithCompletionHandler:^(NSError *startError) {
        dispatch_async(dispatch_get_main_queue(), ^{
          if (startError != nil) {
            self.stream = nil;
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

- (void)stop:(FlutterResult)result {
  SCStream *stream = self.stream;
  if (stream == nil) {
    result(nil);
    return;
  }

  [stream stopCaptureWithCompletionHandler:^(__unused NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      self.stream = nil;
      self.capturer = nil;
      self.source = nil;
      result(nil);
    });
  }];
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample
        ofType:(SCStreamOutputType)type {
  if (type != SCStreamOutputTypeScreen || !CMSampleBufferIsValid(sample)) return;
  CVPixelBufferRef image = CMSampleBufferGetImageBuffer(sample);
  if (image == nil) return;
  CMTime timestamp = CMSampleBufferGetPresentationTimeStamp(sample);
  if (!CMTIME_IS_NUMERIC(timestamp)) return;
  RTCVideoCapturer *capturer = self.capturer;
  if (capturer == nil) return;

  RTCCVPixelBuffer *buffer = [[RTCCVPixelBuffer alloc] initWithPixelBuffer:image];
  RTCVideoFrame *frame = [[RTCVideoFrame alloc] initWithBuffer:buffer
                                                     rotation:RTCVideoRotation_0
                                                  timeStampNs:(int64_t)(CMTimeGetSeconds(timestamp) * 1e9)];
  [capturer.delegate capturer:capturer didCaptureVideoFrame:frame];
}

@end
