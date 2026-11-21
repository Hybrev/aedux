#import <AppKit/AppKit.h>
#import <FlutterMacOS/FlutterMacOS.h>

@interface VirtualDisplay : NSObject
- (BOOL)canExtend;
- (void)createWithTrial:(BOOL)trial result:(FlutterResult)result;
- (void)remove;
- (CGSize)captureSizeForSource:(NSString *)sourceID diagnostics:(BOOL)diagnostics;
@end
