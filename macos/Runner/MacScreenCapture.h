#import <FlutterMacOS/FlutterMacOS.h>

@interface MacScreenCapture : NSObject
@property(nonatomic, copy) void (^dimensionsChanged)(NSDictionary *dimensions);
- (void)startDisplay:(NSString *)displayID
              stream:(NSString *)streamID
          sourceSize:(CGSize)sourceSize
           resolution:(int)resolution
            frameRate:(int)frameRate
          showsCursor:(BOOL)showsCursor
     explicitInterval:(BOOL)explicitInterval
           diagnostics:(BOOL)diagnostics
              result:(FlutterResult)result;
- (void)setResolution:(int)resolution result:(FlutterResult)result;
- (void)stop:(FlutterResult)result;
@end
