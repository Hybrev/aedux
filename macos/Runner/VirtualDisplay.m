#import "VirtualDisplay.h"

#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#include <math.h>
#include <stdlib.h>

#import "../../native/stream_size.h"

// Resolve these private interfaces at runtime so a macOS update can disable
// Extend cleanly without preventing Mirror from starting.
@protocol AeduxDisplayDescriptor
@property(nonatomic) unsigned int vendorID;
@property(nonatomic) unsigned int productID;
@property(nonatomic) unsigned int serialNum;
@property(nonatomic, copy) NSString *name;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) unsigned int maxPixelsWide;
@property(nonatomic) unsigned int maxPixelsHigh;
@property(nonatomic) CGPoint redPrimary;
@property(nonatomic) CGPoint greenPrimary;
@property(nonatomic) CGPoint bluePrimary;
@property(nonatomic) CGPoint whitePoint;
@property(nonatomic, strong) dispatch_queue_t queue;
@end

@protocol AeduxDisplayMode
- (instancetype)initWithWidth:(unsigned int)width
                       height:(unsigned int)height
                  refreshRate:(double)refreshRate;
@end

@protocol AeduxDisplaySettings
@property(nonatomic, copy) NSArray *modes;
@property(nonatomic) unsigned int hiDPI;
@end

@protocol AeduxVirtualDisplay
- (instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@property(nonatomic, readonly) CGDirectDisplayID displayID;
@end

typedef struct {
  size_t width;
  size_t height;
  size_t backingWidth;
  size_t backingHeight;
  double refreshRate;
} ExtendDisplaySize;

// CoreGraphics returns 0 Hz for some virtual displays. Their per-display link
// still exposes WindowServer's selected nominal period, including 90 and 120 Hz.
static double DisplayLinkRate(CGDirectDisplayID displayID) {
  CVDisplayLinkRef link = NULL;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  if (CVDisplayLinkCreateWithCGDisplay(displayID, &link) != kCVReturnSuccess) return 0;
  CVTime period = CVDisplayLinkGetNominalOutputVideoRefreshPeriod(link);
  CVDisplayLinkRelease(link);
#pragma clang diagnostic pop
  if ((period.flags & kCVTimeIsIndefinite) || period.timeValue <= 0 || period.timeScale <= 0) return 0;
  return (double)period.timeScale / period.timeValue;
}

static ExtendDisplaySize ReadDisplaySize(CGDirectDisplayID displayID) {
  ExtendDisplaySize size = {0};
  if (CGDisplayIsActive(displayID) > 0) {
    CGRect bounds = CGDisplayBounds(displayID);
    size.width = (size_t)CGRectGetWidth(bounds);
    size.height = (size_t)CGRectGetHeight(bounds);
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(displayID);
    size.backingWidth = mode != NULL ? CGDisplayModeGetPixelWidth(mode) : CGDisplayPixelsWide(displayID);
    size.backingHeight = mode != NULL ? CGDisplayModeGetPixelHeight(mode) : CGDisplayPixelsHigh(displayID);
    if (mode != NULL) {
      size.refreshRate = CGDisplayModeGetRefreshRate(mode);
      CGDisplayModeRelease(mode);
    }
    if (size.refreshRate == 0) size.refreshRate = DisplayLinkRate(displayID);
  }
  return size;
}

static void LogDisplaySize(NSString *label, ExtendDisplaySize size) {
  NSLog(@"Aedux macOS %@ workspace=%zux%zu backing=%zux%zu refresh=%.2f",
        label, size.width, size.height, size.backingWidth, size.backingHeight, size.refreshRate);
}

static BOOL MatchesSize(ExtendDisplaySize size, size_t width, size_t height) {
  return size.width == width && size.height == height &&
      size.backingWidth == width && size.backingHeight == height;
}

static const unsigned int kRecoverySerialBit = 1u << 31;

static unsigned int OriginalSerial(unsigned int width, unsigned int height, int rate) {
  unsigned int refreshIdentity = rate == 120 ? 2u << 28 : rate == 90 ? 1u << 28 : 0;
  return (width << 13) | height | refreshIdentity;
}

static id<AeduxVirtualDisplay> CreateExtendDisplay(unsigned int width, unsigned int height,
                                                    int rate, unsigned int serial) NS_RETURNS_RETAINED {
  @try {
    id<AeduxDisplayDescriptor> descriptor = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
    descriptor.vendorID = 0x4145;
    descriptor.productID = 1;
    descriptor.serialNum = serial;
    descriptor.name = @"Aedux";
    // A 96 DPI descriptor makes WindowServer prefer the requested 1x mode at creation.
    // Switching modes after creation can leave a virtual display attached after release.
    descriptor.sizeInMillimeters = CGSizeMake(25.4 * width / 96, 25.4 * height / 96);
    descriptor.maxPixelsWide = width;
    descriptor.maxPixelsHigh = height;
    descriptor.queue = dispatch_get_main_queue();
    descriptor.redPrimary = CGPointMake(0.64, 0.33);
    descriptor.greenPrimary = CGPointMake(0.30, 0.60);
    descriptor.bluePrimary = CGPointMake(0.15, 0.06);
    descriptor.whitePoint = CGPointMake(0.3127, 0.3290);

    id<AeduxVirtualDisplay> display = [(id<AeduxVirtualDisplay>)[NSClassFromString(@"CGVirtualDisplay") alloc]
        initWithDescriptor:descriptor];
    id<AeduxDisplayMode> mode = [(id<AeduxDisplayMode>)[NSClassFromString(@"CGVirtualDisplayMode") alloc]
        initWithWidth:width height:height refreshRate:rate];
    id<AeduxDisplaySettings> settings = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
    if (display != nil && mode != nil && settings != nil) {
      settings.hiDPI = 0;
      settings.modes = @[mode];
      if ([display applySettings:settings] && display.displayID != kCGNullDirectDisplay) {
        return display;
      }
    }
  } @catch (NSException *exception) {
    NSLog(@"Aedux virtual display failed: %@", exception.name);
  }
  return nil;
}

@interface VirtualDisplay ()
@property(nonatomic, strong) id<AeduxVirtualDisplay> display;
@property(nonatomic) CGSize sourceSize;
@property(nonatomic) int appliedRate;
@property(nonatomic) NSUInteger generation;
@property(nonatomic, strong) NSCache<NSNumber *, NSNumber *> *verifiedSerials;
@property(nonatomic) unsigned int recoveryOffset;
@end

@implementation VirtualDisplay

- (instancetype)init {
  self = [super init];
  if (self != nil) {
    _verifiedSerials = [[NSCache alloc] init];
    _verifiedSerials.countLimit = 32;
    _recoveryOffset = arc4random_uniform(kRecoverySerialBit);
  }
  return self;
}

- (BOOL)canExtend {
  return NSClassFromString(@"CGVirtualDisplay") != Nil &&
      NSClassFromString(@"CGVirtualDisplayDescriptor") != Nil &&
      NSClassFromString(@"CGVirtualDisplayMode") != Nil &&
      NSClassFromString(@"CGVirtualDisplaySettings") != Nil;
}

- (void)remove {
  self.generation++;
  self.appliedRate = 0;
  self.display = nil;
  self.sourceSize = CGSizeZero;
}

- (CGSize)captureSizeForSource:(NSString *)sourceID diagnostics:(BOOL)diagnostics {
  if (_display == nil ||
      ![sourceID isEqualToString:[NSString stringWithFormat:@"%u", _display.displayID]]) {
    return CGSizeZero;
  }
  ExtendDisplaySize size = ReadDisplaySize(_display.displayID);
  if (diagnostics) LogDisplaySize(@"Extend capture", size);
  return MatchesSize(size, (size_t)self.sourceSize.width, (size_t)self.sourceSize.height)
      ? self.sourceSize : CGSizeZero;
}

- (NSNumber *)refreshRateForSource:(NSString *)sourceID {
  if (self.appliedRate == 0 || ![sourceID isEqualToString:
      [NSString stringWithFormat:@"%u", self.display.displayID]]) return nil;
  return @(self.appliedRate);
}

- (void)createWithWidth:(NSNumber *)width height:(NSNumber *)height
           refreshRates:(NSArray *)rates result:(FlutterResult)result {
  if (self.display != nil || ![self canExtend]) {
    result([FlutterError errorWithCode:@"display_unavailable"
                               message:@"Extend is unavailable on this Mac."
                               details:nil]);
    return;
  }
  if (![width isKindOfClass:NSNumber.class] || ![height isKindOfClass:NSNumber.class] ||
      !AeduxValidMonitorSize(width.intValue, height.intValue) ||
      width.doubleValue != width.intValue || height.doubleValue != height.intValue) {
    result([FlutterError errorWithCode:@"display_size" message:@"Unsupported monitor size." details:nil]);
    return;
  }

  NSMutableArray *tiers = [NSMutableArray array];
  if ([rates isKindOfClass:NSArray.class]) {
    for (NSNumber *tier in @[@120, @90]) {
      if ([rates containsObject:tier]) [tiers addObject:tier];
    }
  }
  [tiers addObject:@60];
  self.generation++;
  [self tryWidth:width.unsignedIntValue height:height.unsignedIntValue
           rates:tiers index:0 retrySerial:0 result:result];
}

- (void)tryWidth:(unsigned int)width height:(unsigned int)height
           rates:(NSArray<NSNumber *> *)rates index:(NSUInteger)index
     retrySerial:(unsigned int)retrySerial result:(FlutterResult)result {
  if (index == rates.count) {
    NSString *message = [NSString stringWithFormat:
        @"macOS could not apply the %u × %u virtual display mode.", width, height];
    result([FlutterError errorWithCode:@"display_size" message:message details:nil]);
    return;
  }

  int rate = rates[index].intValue;
  unsigned int original = OriginalSerial(width, height, rate);
  NSNumber *verified = [self.verifiedSerials objectForKey:@(original)];
  unsigned int serial = retrySerial != 0 ? retrySerial : (verified ?: @(original)).unsignedIntValue;
  self.display = CreateExtendDisplay(width, height, rate, serial);
  NSUInteger generation = self.generation;
  void (^rejectMode)(BOOL) = ^(BOOL wrongSize) {
    self.display = nil;
    if (wrongSize && retrySerial == 0) {
      // WindowServer remembers modes by serial, including modes changed in Displays settings.
      unsigned int freshSerial = kRecoverySerialBit | self.recoveryOffset;
      self.recoveryOffset = (self.recoveryOffset + 1) % kRecoverySerialBit;
      NSLog(@"Aedux macOS retrying Extend at %ux%u %d Hz with a fresh display identity",
            width, height, rate);
      [self tryWidth:width height:height rates:rates index:index retrySerial:freshSerial result:result];
    } else {
      [self tryWidth:width height:height rates:rates index:index + 1 retrySerial:0 result:result];
    }
  };
  if (self.display == nil) {
    rejectMode(NO);
    return;
  }
  [self verifyWidth:width height:height rate:rate serial:serial generation:generation
            retries:20 result:result rejectMode:rejectMode];
}

- (void)verifyWidth:(unsigned int)width height:(unsigned int)height
               rate:(int)rate serial:(unsigned int)serial generation:(NSUInteger)generation
            retries:(int)retries result:(FlutterResult)result rejectMode:(void (^)(BOOL))rejectMode {
  if (generation != self.generation || self.display == nil) {
    result([FlutterError errorWithCode:@"display_unavailable"
                               message:@"The virtual display was removed." details:nil]);
    return;
  }
  ExtendDisplaySize size = ReadDisplaySize(self.display.displayID);
  BOOL expectedSize = MatchesSize(size, width, height);
  // CoreGraphics can report zero for a virtual mode. Only the conservative tier accepts it.
  BOOL expectedRate = fabs(size.refreshRate - rate) < 0.5 || (rate == 60 && size.refreshRate == 0);
  if (expectedSize && expectedRate) {
    [self.verifiedSerials setObject:@(serial) forKey:@(OriginalSerial(width, height, rate))];
    self.sourceSize = CGSizeMake(width, height);
    self.appliedRate = rate;
    LogDisplaySize(@"Extend size accepted", size);
    result([NSString stringWithFormat:@"%u", self.display.displayID]);
    return;
  }
  if (retries > 0) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
      [self verifyWidth:width height:height rate:rate serial:serial generation:generation
                retries:retries - 1 result:result rejectMode:rejectMode];
    });
  } else {
    LogDisplaySize(@"Extend mode unavailable", size);
    rejectMode(size.width > 0 && size.height > 0 && !expectedSize);
  }
}

@end
