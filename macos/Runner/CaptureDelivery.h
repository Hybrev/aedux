#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <WebRTC/RTCVideoCapturer.h>

@interface CaptureDelivery : NSObject
@property(atomic, strong) SCStreamConfiguration *configuration;
- (instancetype)initWithDelegate:(id<RTCVideoCapturerDelegate>)delegate
                           queue:(dispatch_queue_t)queue
                  detachSurfaces:(BOOL)detachSurfaces
                     diagnostics:(BOOL)diagnostics;
- (void)submitSample:(CMSampleBufferRef)sample;
- (void)deactivate;
@end
