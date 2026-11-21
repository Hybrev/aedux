#import "VirtualDisplay.h"

#import <CoreGraphics/CoreGraphics.h>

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
} ExtendDisplaySize;

static ExtendDisplaySize ReadDisplaySize(CGDirectDisplayID displayID) {
  ExtendDisplaySize size = {0};
  CGDisplayModeRef mode = CGDisplayCopyDisplayMode(displayID);
  if (mode != NULL) {
    CGRect bounds = CGDisplayBounds(displayID);
    size.width = (size_t)CGRectGetWidth(bounds);
    size.height = (size_t)CGRectGetHeight(bounds);
    size.backingWidth = CGDisplayModeGetPixelWidth(mode);
    size.backingHeight = CGDisplayModeGetPixelHeight(mode);
    CGDisplayModeRelease(mode);
  }
  return size;
}

static void LogDisplaySize(NSString *label, ExtendDisplaySize size) {
  NSLog(@"Aedux macOS %@ workspace=%zux%zu backing=%zux%zu",
        label, size.width, size.height, size.backingWidth, size.backingHeight);
}

static id<AeduxVirtualDisplay> CreateExtendDisplay(unsigned int scale) {
  @try {
    id<AeduxDisplayDescriptor> descriptor = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
    descriptor.vendorID = 0x4145;
    descriptor.productID = 1;
    // Use a separate identity for the trial so macOS does not restore the HiDPI mode for it.
    descriptor.serialNum = scale == 1 ? 20 : 1;
    descriptor.name = @"Aedux";
    // The larger 1x screen steers macOS toward 1080p instead of its 960x540 default.
    descriptor.sizeInMillimeters = scale == 1 ? CGSizeMake(500, 282) : CGSizeMake(250, 141);
    descriptor.maxPixelsWide = kExtendWidth * scale;
    descriptor.maxPixelsHigh = kExtendHeight * scale;
    descriptor.queue = dispatch_get_main_queue();
    descriptor.redPrimary = CGPointMake(0.64, 0.33);
    descriptor.greenPrimary = CGPointMake(0.30, 0.60);
    descriptor.bluePrimary = CGPointMake(0.15, 0.06);
    descriptor.whitePoint = CGPointMake(0.3127, 0.3290);

    id<AeduxVirtualDisplay> display = [(id<AeduxVirtualDisplay>)[NSClassFromString(@"CGVirtualDisplay") alloc]
        initWithDescriptor:descriptor];
    id<AeduxDisplayMode> mode = [(id<AeduxDisplayMode>)[NSClassFromString(@"CGVirtualDisplayMode") alloc]
        initWithWidth:kExtendWidth height:kExtendHeight refreshRate:60];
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
@end

@implementation VirtualDisplay

- (BOOL)canExtend {
  return NSClassFromString(@"CGVirtualDisplay") != Nil &&
      NSClassFromString(@"CGVirtualDisplayDescriptor") != Nil &&
      NSClassFromString(@"CGVirtualDisplayMode") != Nil &&
      NSClassFromString(@"CGVirtualDisplaySettings") != Nil;
}

- (void)remove {
  self.display = nil;
}

- (CGSize)captureSizeForSource:(NSString *)sourceID diagnostics:(BOOL)diagnostics {
  if (_display == nil ||
      ![sourceID isEqualToString:[NSString stringWithFormat:@"%u", _display.displayID]]) {
    return CGSizeZero;
  }
  if (diagnostics) LogDisplaySize(@"Extend capture", ReadDisplaySize(_display.displayID));
  return CGSizeMake(kExtendWidth, kExtendHeight);
}

- (void)createWithTrial:(BOOL)trial result:(FlutterResult)result {
  if (self.display != nil || ![self canExtend]) {
    result([FlutterError errorWithCode:@"display_unavailable"
                               message:@"Extend is unavailable on this Mac."
                               details:nil]);
    return;
  }

  if (trial) {
    self.display = CreateExtendDisplay(1);
    if (self.display != nil) {
      [self verifyTrialDisplay:self.display.displayID retries:20 result:result];
      return;
    }
    NSLog(@"Aedux macOS Extend 1x trial unavailable: creation failed, trying 2x");
  }
  [self createHiDPIDisplay:result];
}

- (void)verifyTrialDisplay:(CGDirectDisplayID)displayID
                   retries:(int)retries
                    result:(FlutterResult)result {
  if (self.display == nil || self.display.displayID != displayID) {
    result([FlutterError errorWithCode:@"display_unavailable"
                               message:@"The virtual display was removed."
                               details:nil]);
    return;
  }
  ExtendDisplaySize size = ReadDisplaySize(displayID);
  if (size.width == kExtendWidth && size.height == kExtendHeight &&
      size.backingWidth == kExtendWidth && size.backingHeight == kExtendHeight) {
    LogDisplaySize(@"Extend 1x trial accepted", size);
    result([NSString stringWithFormat:@"%u", displayID]);
    return;
  }
  if (retries > 0) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
      [self verifyTrialDisplay:displayID retries:retries - 1 result:result];
    });
    return;
  }

  LogDisplaySize(@"Extend 1x trial unavailable, trying 2x", size);
  self.display = nil;
  [self createHiDPIDisplay:result];
}

- (void)createHiDPIDisplay:(FlutterResult)result {
  self.display = CreateExtendDisplay(2);
  if (self.display != nil) {
    result([NSString stringWithFormat:@"%u", self.display.displayID]);
    return;
  }
  result([FlutterError errorWithCode:@"display_create_failed"
                             message:@"macOS could not create a virtual display."
                             details:nil]);
}

@end
