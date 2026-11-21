#import <FlutterMacOS/FlutterMacOS.h>

@interface MacScreenCapture : NSObject
- (void)startDisplay:(NSString *)displayID
              stream:(NSString *)streamID
          outputSize:(CGSize)outputSize
            frameRate:(int)frameRate
           diagnostics:(BOOL)diagnostics
              result:(FlutterResult)result;
- (void)stop:(FlutterResult)result;
@end
