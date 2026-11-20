#import <FlutterMacOS/FlutterMacOS.h>

@interface DisplayBridge : NSObject
+ (void)registerWithMessenger:(NSObject<FlutterBinaryMessenger> *)messenger
    NS_SWIFT_NAME(register(with:));
@end
