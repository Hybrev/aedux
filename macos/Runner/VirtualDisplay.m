#import "VirtualDisplay.h"

#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#include <math.h>

#import "../../native/stream_size.h"

static const unsigned int kExtendWidth = 1920;
static const unsigned int kExtendHeight = 1080;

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
  if (CGDisplayIsActive(displayID)) {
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

static id<AeduxVirtualDisplay> CreateExtendDisplay(unsigned int width, unsigned int height,
                                                    unsigned int scale, BOOL sized, int rate) NS_RETURNS_RETAINED {
  @try {
    id<AeduxDisplayDescriptor> descriptor = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
    descriptor.vendorID = 0x4145;
    descriptor.productID = 1;
    // macOS remembers display modes by identity. Separate sized modes from legacy Extend.
    unsigned int identity = sized ? (width << 13) | height : (scale == 1 ? 20 : 1);
    descriptor.serialNum = identity | (rate == 120 ? 2u << 28 : rate == 90 ? 1u << 28 : 0);
    descriptor.name = @"Aedux";
    // A 96 DPI descriptor makes WindowServer prefer the requested 1x mode at creation.
    // Switching modes after creation can leave a virtual display attached after release.
    descriptor.sizeInMillimeters = sized
        ? CGSizeMake(25.4 * width / 96, 25.4 * height / 96)
        : (scale == 1 ? CGSizeMake(500, 282) : CGSizeMake(250, 141));
    descriptor.maxPixelsWide = width * scale;
    descriptor.maxPixelsHigh = height * scale;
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
      settings.hiDPI = scale == 2;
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
@end

@implementation VirtualDisplay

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
  if (diagnostics) LogDisplaySize(@"Extend capture", ReadDisplaySize(_display.displayID));
  return self.sourceSize;
}

- (NSNumber *)refreshRateForSource:(NSString *)sourceID {
  if (self.appliedRate == 0 || ![sourceID isEqualToString:
      [NSString stringWithFormat:@"%u", self.display.displayID]]) return nil;
  return @(self.appliedRate);
}

- (void)createWithWidth:(NSNumber *)width height:(NSNumber *)height
           refreshRates:(NSArray *)rates trial:(BOOL)trial result:(FlutterResult)result {
  if (self.display != nil || ![self canExtend]) {
    result([FlutterError errorWithCode:@"display_unavailable"
                               message:@"Extend is unavailable on this Mac."
                               details:nil]);
    return;
  }
  BOOL sized = width != nil || height != nil;
  if (sized && (![width isKindOfClass:NSNumber.class] || ![height isKindOfClass:NSNumber.class] ||
      !AeduxValidMonitorSize(width.intValue, height.intValue) ||
      width.doubleValue != width.intValue || height.doubleValue != height.intValue)) {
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
  [self tryWidth:sized ? width.unsignedIntValue : kExtendWidth
          height:sized ? height.unsignedIntValue : kExtendHeight
           scale:(sized || trial) ? 1 : 2 sized:sized rates:tiers index:0 result:result];
}

- (void)tryWidth:(unsigned int)width height:(unsigned int)height scale:(unsigned int)scale
           sized:(BOOL)sized rates:(NSArray<NSNumber *> *)rates index:(NSUInteger)index
          result:(FlutterResult)result {
  if (index == rates.count) {
    if (!sized && scale == 1) {
      [self tryWidth:width height:height scale:2 sized:NO rates:rates index:0 result:result];
    } else {
      result([FlutterError errorWithCode:sized ? @"display_size" : @"display_create_failed"
                                 message:@"macOS could not apply the requested virtual display mode."
                                 details:nil]);
    }
    return;
  }

  int rate = rates[index].intValue;
  self.display = CreateExtendDisplay(width, height, scale, sized, rate);
  NSUInteger generation = self.generation;
  void (^nextTier)(void) = ^{
    self.display = nil;
    [self tryWidth:width height:height scale:scale sized:sized rates:rates
             index:index + 1 result:result];
  };
  if (self.display == nil) {
    nextTier();
    return;
  }
  [self verifyWidth:width height:height scale:scale sized:sized rate:rate generation:generation
            retries:20 result:result nextTier:nextTier];
}

- (void)verifyWidth:(unsigned int)width height:(unsigned int)height scale:(unsigned int)scale
              sized:(BOOL)sized rate:(int)rate generation:(NSUInteger)generation
            retries:(int)retries result:(FlutterResult)result nextTier:(void (^)(void))nextTier {
  if (generation != self.generation || self.display == nil) {
    result([FlutterError errorWithCode:@"display_unavailable"
                               message:@"The virtual display was removed." details:nil]);
    return;
  }
  ExtendDisplaySize size = ReadDisplaySize(self.display.displayID);
  BOOL expectedBacking = size.backingWidth == width && size.backingHeight == height;
  if (scale == 2) {
    expectedBacking |= size.backingWidth == 2 * width && size.backingHeight == 2 * height;
  }
  BOOL expectedWorkspace = sized || scale == 2 || (size.width == width && size.height == height);
  // CoreGraphics can report zero for a virtual mode. Only the conservative tier accepts it.
  BOOL expectedRate = fabs(size.refreshRate - rate) < 0.5 || (rate == 60 && size.refreshRate == 0);
  if (expectedBacking && expectedWorkspace && expectedRate) {
    self.sourceSize = CGSizeMake(width, height);
    self.appliedRate = rate;
    LogDisplaySize(@"Extend size accepted", size);
    result([NSString stringWithFormat:@"%u", self.display.displayID]);
    return;
  }
  if (retries > 0) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
      [self verifyWidth:width height:height scale:scale sized:sized rate:rate generation:generation
                retries:retries - 1 result:result nextTier:nextTier];
    });
  } else {
    LogDisplaySize(@"Extend mode unavailable", size);
    nextTier();
  }
}

@end
