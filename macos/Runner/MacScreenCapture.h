#import <FlutterMacOS/FlutterMacOS.h>

@interface MacScreenCapture : NSObject
- (void)startDisplay:(NSString *)displayID
              stream:(NSString *)streamID
          sourceSize:(CGSize)sourceSize
           resolution:(int)resolution
            frameRate:(int)frameRate
           diagnostics:(BOOL)diagnostics
              result:(FlutterResult)result;
- (void)setResolution:(int)resolution result:(FlutterResult)result;
- (void)stop:(FlutterResult)result;
@end
