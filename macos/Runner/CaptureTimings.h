#import <CoreMedia/CoreMedia.h>
#import <Foundation/Foundation.h>

@interface CaptureTimings : NSObject
- (void)replacedPendingFrame;
- (void)recordWidth:(size_t)width height:(size_t)height displayed:(CMTime)displayed
            arrival:(CMTime)arrival handoff:(CMTime)handoff;
@end
