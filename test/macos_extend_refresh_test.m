#import "../macos/Runner/VirtualDisplay.h"
#include <assert.h>

@protocol TestVirtualDisplay
@property(nonatomic, readonly) CGDirectDisplayID displayID;
@end

@interface VirtualDisplay (RefreshVerification)
@property(nonatomic, readonly) id<TestVirtualDisplay> display;
- (void)tryWidth:(unsigned int)width height:(unsigned int)height
           rates:(NSArray<NSNumber *> *)rates index:(NSUInteger)index
     retrySerial:(unsigned int)retrySerial result:(FlutterResult)result;
- (void)verifyWidth:(unsigned int)width height:(unsigned int)height
               rate:(int)rate serial:(unsigned int)serial generation:(NSUInteger)generation
            retries:(int)retries result:(FlutterResult)result rejectMode:(void (^)(BOOL))rejectMode;
@end

@interface TestDisplay : VirtualDisplay
@property(nonatomic) int rejectedRate;
@property(nonatomic) BOOL rejectAlternate;
@property(nonatomic) BOOL wrongSize;
@property(nonatomic) BOOL cancelAlternate;
@property(nonatomic) CGDirectDisplayID rejectedDisplayID;
@property(nonatomic, strong) NSMutableArray<NSArray *> *attempts;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *serials;
@end

@implementation TestDisplay
- (void)tryWidth:(unsigned int)width height:(unsigned int)height
           rates:(NSArray<NSNumber *> *)rates index:(NSUInteger)index
     retrySerial:(unsigned int)retrySerial result:(FlutterResult)result {
  assert(self.display == nil);
  if (index < rates.count) {
    [self.attempts addObject:@[rates[index], @(retrySerial != 0), @(width), @(height)]];
  }
  [super tryWidth:width height:height rates:rates index:index
          retrySerial:retrySerial result:result];
}

- (void)verifyWidth:(unsigned int)width height:(unsigned int)height
               rate:(int)rate serial:(unsigned int)serial generation:(NSUInteger)generation
            retries:(int)retries result:(FlutterResult)result rejectMode:(void (^)(BOOL))rejectMode {
  if (retries == 20) [self.serials addObject:@(serial)];
  BOOL alternate = [self.attempts.lastObject[1] boolValue];
  if (alternate && self.cancelAlternate) [self remove];
  if (self.display != nil && rate == self.rejectedRate && (!alternate || self.rejectAlternate)) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
      self.rejectedDisplayID = self.display.displayID;
      rejectMode(self.wrongSize);
    });
    return;
  }
  [super verifyWidth:width height:height rate:rate serial:serial generation:generation
             retries:retries result:result rejectMode:rejectMode];
}
@end

static id StartDisplay(VirtualDisplay *display, NSNumber *width, NSNumber *height, NSArray *rates) {
  @autoreleasepool {
    __block id started = nil;
    [display createWithWidth:width height:height refreshRates:rates
                      result:^(id value) { started = value; }];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:8];
    while (started == nil && deadline.timeIntervalSinceNow > 0) {
      [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    return started;
  }
}

static void CheckAndRemove(VirtualDisplay *display, id started, CGSize expected) {
  assert([started isKindOfClass:NSString.class]);
  CGSize size = [display captureSizeForSource:started diagnostics:NO];
  assert(CGSizeEqualToSize(size, expected));
  [display remove];
  assert([display refreshRateForSource:started] == nil);
  [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
}

int main(void) {
  @autoreleasepool {
    [NSApplication sharedApplication];
    TestDisplay *display = [[TestDisplay alloc] init];
    display.attempts = [NSMutableArray array];
    display.serials = [NSMutableArray array];
    display.rejectedRate = 120;
    for (NSArray<NSNumber *> *viewport in @[@[@1179, @2556], @[@2160, @1856], @[@1179, @2556]]) {
      [display.attempts removeAllObjects];
      id started = StartDisplay(display, viewport[0], viewport[1], @[@120, @90]);
      int applied = [display refreshRateForSource:started].intValue;
      assert(applied == 60 || applied == 90);
      assert(([display.attempts[1] isEqual:@[@90, @NO, viewport[0], viewport[1]]]));
      CheckAndRemove(display, started, CGSizeMake(viewport[0].intValue, viewport[1].intValue));
    }

    CGSize portrait = CGSizeMake(1856, 2160);
    display.rejectedRate = 60;
    display.wrongSize = YES;
    NSNumber *lastSerial = @((1856u << 13) | 2160u);
    NSMutableSet<NSNumber *> *previousSerials = [NSMutableSet setWithObject:lastSerial];
    for (int connection = 0; connection < 3; connection++) {
      [display.attempts removeAllObjects];
      [display.serials removeAllObjects];
      id started = StartDisplay(display, @1856, @2160, @[]);
      assert(([display.attempts isEqual:@[@[@60, @NO, @1856, @2160], @[@60, @YES, @1856, @2160]]]));
      assert(display.serials.count == 2 && [display.serials[0] isEqual:lastSerial]);
      lastSerial = display.serials[1];
      assert((lastSerial.unsignedIntValue & (1u << 31)) != 0);
      assert(![previousSerials containsObject:lastSerial]);
      [previousSerials addObject:lastSerial];
      assert([display refreshRateForSource:started].intValue == 60);
      CGDirectDisplayID appliedDisplayID = (CGDirectDisplayID)[started longLongValue];
      NSDate *departureDeadline = [NSDate dateWithTimeIntervalSinceNow:1];
      while (display.rejectedDisplayID != appliedDisplayID &&
             CGDisplayIsActive(display.rejectedDisplayID) > 0 && departureDeadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
      }
      assert(display.rejectedDisplayID == appliedDisplayID || CGDisplayIsActive(display.rejectedDisplayID) <= 0);
      CheckAndRemove(display, started, portrait);
    }

    [display.attempts removeAllObjects];
    display.rejectedRate = 90;
    display.rejectAlternate = YES;
    id started = StartDisplay(display, @1856, @2160, @[@90]);
    assert(([display.attempts[0] isEqual:@[@90, @NO, @1856, @2160]]));
    assert(([display.attempts[1] isEqual:@[@90, @YES, @1856, @2160]]));
    assert(([display.attempts[2] isEqual:@[@60, @NO, @1856, @2160]]));
    assert([display refreshRateForSource:started].intValue == 60);
    CheckAndRemove(display, started, portrait);

    [display.attempts removeAllObjects];
    display.rejectedRate = 60;
    display.cancelAlternate = YES;
    id cancelled = StartDisplay(display, @1856, @2160, @[]);
    assert([cancelled isKindOfClass:FlutterError.class]);
    assert([((FlutterError *)cancelled).code isEqualToString:@"display_unavailable"]);
    assert(display.attempts.count == 2 && display.display == nil);

    [display.attempts removeAllObjects];
    display.cancelAlternate = NO;
    id rejected = StartDisplay(display, @1856, @2160, @[]);
    assert([rejected isKindOfClass:FlutterError.class]);
    assert([((FlutterError *)rejected).code isEqualToString:@"display_size"]);
    assert([((FlutterError *)rejected).message containsString:@"1856 × 2160"]);
    assert(display.attempts.count == 2 && display.display == nil);

    VirtualDisplay *native = [[VirtualDisplay alloc] init];
    for (int connection = 0; connection < 2; connection++) {
      started = StartDisplay(native, @1856, @2160, @[]);
      assert([native refreshRateForSource:started].intValue == 60);
      CheckAndRemove(native, started, portrait);
    }
  }
}
