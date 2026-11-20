#import <FlutterMacOS/FlutterMacOS.h>

@interface MacScreenCapture : NSObject
- (void)startDisplay:(NSString *)displayID
              stream:(NSString *)streamID
          outputSize:(CGSize)outputSize
              result:(FlutterResult)result;
- (void)stop:(FlutterResult)result;
@end
