#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <WebRTC/RTCVideoCapturer.h>

@interface CaptureDelivery : NSObject <SCStreamOutput>
- (instancetype)initWithDelegate:(id<RTCVideoCapturerDelegate>)delegate
                           queue:(dispatch_queue_t)queue
                   configuration:(SCStreamConfiguration *)configuration
                  detachSurfaces:(BOOL)detachSurfaces
                     diagnostics:(BOOL)diagnostics;
- (void)expectConfiguration:(SCStreamConfiguration *)configuration;
- (void)restoreConfiguration:(SCStreamConfiguration *)configuration;
- (void)submitSample:(CMSampleBufferRef)sample;
- (void)deactivate;
@end
