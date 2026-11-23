#import "../macos/Runner/VirtualDisplay.h"
#include <assert.h>

@interface VirtualDisplay (RefreshVerification)
- (void)verifyWidth:(unsigned int)width height:(unsigned int)height scale:(unsigned int)scale
              sized:(BOOL)sized rate:(int)rate generation:(NSUInteger)generation
            retries:(int)retries result:(FlutterResult)result nextTier:(void (^)(void))nextTier;
@end

// Deterministically exercise rejection while using real displays for subsequent tiers.
@interface TestDisplay : VirtualDisplay
@property(nonatomic) int rejectedRate;
@property(nonatomic) BOOL sawRejectedRate;
@end

@implementation TestDisplay
- (void)verifyWidth:(unsigned int)width height:(unsigned int)height scale:(unsigned int)scale
              sized:(BOOL)sized rate:(int)rate generation:(NSUInteger)generation
            retries:(int)retries result:(FlutterResult)result nextTier:(void (^)(void))nextTier {
  if (rate == self.rejectedRate) {
    self.sawRejectedRate = YES;
    nextTier();
    return;
  }
  [super verifyWidth:width height:height scale:scale sized:sized rate:rate generation:generation
             retries:retries result:result nextTier:nextTier];
}
@end

int main(void) {
  @autoreleasepool {
    [NSApplication sharedApplication];
    TestDisplay *display = [[TestDisplay alloc] init];
    display.rejectedRate = 120;
    for (NSArray *rates in @[@[@120, @90], @[]]) {
      __block id started = nil;
      [display createWithWidth:@2160 height:@1856 refreshRates:rates trial:NO
                        result:^(id value) { started = value; }];
      NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:8];
      while (started == nil && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
      }
      assert([started isKindOfClass:NSString.class]);
      int applied = [display refreshRateForSource:started].intValue;
      assert(applied == 60 || (rates.count && applied == 90));
      assert(display.sawRejectedRate);
      CGSize size = [display captureSizeForSource:started diagnostics:NO];
      assert(size.width == 2160 && size.height == 1856);
      [display remove];
      assert([display refreshRateForSource:started] == nil);
      [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    }
  }
}
