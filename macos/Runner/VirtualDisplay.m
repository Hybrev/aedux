#import "VirtualDisplay.h"

#import <CoreGraphics/CoreGraphics.h>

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
} ExtendDisplaySize;

static ExtendDisplaySize ReadDisplaySize(CGDirectDisplayID displayID) {
  ExtendDisplaySize size = {0};
  if (CGDisplayIsActive(displayID)) {
    CGRect bounds = CGDisplayBounds(displayID);
    size.width = (size_t)CGRectGetWidth(bounds);
    size.height = (size_t)CGRectGetHeight(bounds);
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(displayID);
    size.backingWidth = mode != NULL ? CGDisplayModeGetPixelWidth(mode) : CGDisplayPixelsWide(displayID);
    size.backingHeight = mode != NULL ? CGDisplayModeGetPixelHeight(mode) : CGDisplayPixelsHigh(displayID);
    if (mode != NULL) CGDisplayModeRelease(mode);
  }
  return size;
}

static void LogDisplaySize(NSString *label, ExtendDisplaySize size) {
  NSLog(@"Aedux macOS %@ workspace=%zux%zu backing=%zux%zu",
        label, size.width, size.height, size.backingWidth, size.backingHeight);
}

static id<AeduxVirtualDisplay> CreateExtendDisplay(unsigned int width, unsigned int height,
                                                    unsigned int scale, BOOL sized) NS_RETURNS_RETAINED {
  @try {
    id<AeduxDisplayDescriptor> descriptor = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
    descriptor.vendorID = 0x4145;
    descriptor.productID = 1;
    // macOS remembers display modes by identity. Separate sized modes from legacy Extend.
    descriptor.serialNum = sized ? (width << 13) | height : (scale == 1 ? 20 : 1);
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
        initWithWidth:width height:height refreshRate:60];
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

- (void)createWithWidth:(NSNumber *)width height:(NSNumber *)height
                  trial:(BOOL)trial result:(FlutterResult)result {
  if (self.display != nil || ![self canExtend]) {
    result([FlutterError errorWithCode:@"display_unavailable"
                               message:@"Extend is unavailable on this Mac."
                               details:nil]);
    return;
  }

  if (width != nil || height != nil) {
    if (![width isKindOfClass:NSNumber.class] || ![height isKindOfClass:NSNumber.class] ||
        !AeduxValidMonitorSize(width.intValue, height.intValue) ||
        width.doubleValue != width.intValue || height.doubleValue != height.intValue) {
      result([FlutterError errorWithCode:@"display_size" message:@"Unsupported monitor size." details:nil]);
      return;
    }
    self.display = CreateExtendDisplay(width.unsignedIntValue, height.unsignedIntValue, 1, YES);
    if (self.display != nil) {
      [self verifyDisplay:self.display.displayID
                    width:width.unsignedIntValue height:height.unsignedIntValue
                    trial:NO retries:20 result:result];
      return;
    }
    result([FlutterError errorWithCode:@"display_size"
                               message:@"macOS could not create the requested monitor size."
                               details:nil]);
    return;
  }
  if (trial) {
    self.display = CreateExtendDisplay(kExtendWidth, kExtendHeight, 1, NO);
    if (self.display != nil) {
      [self verifyDisplay:self.display.displayID width:kExtendWidth height:kExtendHeight
                    trial:YES retries:20 result:result];
      return;
    }
    NSLog(@"Aedux macOS Extend 1x trial unavailable: creation failed, trying 2x");
  }
  [self createHiDPIDisplay:result];
}

- (void)verifyDisplay:(CGDirectDisplayID)displayID
                width:(unsigned int)width height:(unsigned int)height
                trial:(BOOL)trial retries:(int)retries result:(FlutterResult)result {
  if (self.display == nil || self.display.displayID != displayID) {
    result([FlutterError errorWithCode:@"display_unavailable"
                               message:@"The virtual display was removed."
                               details:nil]);
    return;
  }
  ExtendDisplaySize size = ReadDisplaySize(displayID);
  if (size.backingWidth == width && size.backingHeight == height &&
      (!trial || (size.width == width && size.height == height))) {
    self.sourceSize = CGSizeMake(width, height);
    LogDisplaySize(@"Extend size accepted", size);
    result([NSString stringWithFormat:@"%u", displayID]);
    return;
  }
  if (retries > 0) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
      [self verifyDisplay:displayID width:width height:height
                                trial:trial retries:retries - 1 result:result];
    });
    return;
  }

  LogDisplaySize(@"Extend size unavailable", size);
  [self remove];
  if (trial) {
    [self createHiDPIDisplay:result];
    return;
  }
  result([FlutterError errorWithCode:@"display_size"
                             message:@"macOS did not apply the requested monitor size."
                             details:nil]);
}

- (void)createHiDPIDisplay:(FlutterResult)result {
  self.display = CreateExtendDisplay(kExtendWidth, kExtendHeight, 2, NO);
  if (self.display != nil) {
    self.sourceSize = CGSizeMake(kExtendWidth, kExtendHeight);
    result([NSString stringWithFormat:@"%u", self.display.displayID]);
    return;
  }
  result([FlutterError errorWithCode:@"display_create_failed"
                             message:@"macOS could not create a virtual display."
                             details:nil]);
}

@end
