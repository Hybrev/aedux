#import <CoreMedia/CoreMedia.h>
#import <Foundation/Foundation.h>

@interface CaptureTimings : NSObject
- (void)callbackAt:(CMTime)arrival status:(NSNumber *)status width:(size_t)width height:(size_t)height;
- (void)recordRepeatAt:(CMTime)handoff width:(size_t)width height:(size_t)height;
- (void)mismatchedFrame;
- (void)copiedFrom:(CMTime)start until:(CMTime)end;
- (void)acceptedFrame;
- (void)stalledOnPool;
- (void)replacedPendingFrame;
- (void)recordDisplayed:(CMTime)displayed arrival:(CMTime)arrival handoff:(CMTime)handoff;
@end
