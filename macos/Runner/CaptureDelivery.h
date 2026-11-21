#import <ScreenCaptureKit/ScreenCaptureKit.h>

@class RTCVideoSource;

@interface CaptureDelivery : NSObject
@property(atomic, strong) SCStreamConfiguration *configuration;
@property(atomic) BOOL active;
- (instancetype)initWithSource:(RTCVideoSource *)source
                         queue:(dispatch_queue_t)queue
                detachSurfaces:(BOOL)detachSurfaces
                   diagnostics:(BOOL)diagnostics;
- (void)submitSample:(CMSampleBufferRef)sample;
@end
