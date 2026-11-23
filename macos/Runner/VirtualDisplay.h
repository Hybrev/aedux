#import <AppKit/AppKit.h>
#import <FlutterMacOS/FlutterMacOS.h>

@interface VirtualDisplay : NSObject
- (BOOL)canExtend;
- (void)createWithWidth:(NSNumber *)width height:(NSNumber *)height
           refreshRates:(NSArray *)rates trial:(BOOL)trial result:(FlutterResult)result;
- (NSNumber *)refreshRateForSource:(NSString *)sourceID;
- (void)remove;
- (CGSize)captureSizeForSource:(NSString *)sourceID diagnostics:(BOOL)diagnostics;
@end
