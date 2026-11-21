#import "DisplayBridge.h"
#import "MacScreenCapture.h"

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <IOKit/IOBSD.h>
#import <IOKit/IOKitLib.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/if_types.h>

static NSString *UsbHardwarePath(const char *name) {
  io_service_t service = IOServiceGetMatchingService(
      kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, name));
  while (service != IO_OBJECT_NULL) {
    if (IOObjectConformsTo(service, "IOUSBHostDevice") ||
        IOObjectConformsTo(service, "IOUSBDevice")) {
      io_string_t path;
      kern_return_t status = IORegistryEntryGetPath(service, kIOServicePlane, path);
      IOObjectRelease(service);
      return status == KERN_SUCCESS ? [NSString stringWithUTF8String:path] : nil;
    }
    io_registry_entry_t parent = IO_OBJECT_NULL;
    IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent);
    IOObjectRelease(service);
    service = parent;
  }
  return nil;
}

static BOOL IsTetherAddress(struct in_addr address) {
  uint32_t ip = ntohl(address.s_addr);
  return (ip & 0xff000000) == 0x0a000000 ||
         (ip & 0xfff00000) == 0xac100000 ||
         (ip & 0xffff0000) == 0xc0a80000 ||
         (ip & 0xffff0000) == 0xa9fe0000;
}

static NSArray *UsbAdapters(void) {
  struct ifaddrs *interfaces = NULL;
  if (getifaddrs(&interfaces) != 0) return @[];
  NSMutableSet *ethernet = [NSMutableSet set];
  for (struct ifaddrs *item = interfaces; item != NULL; item = item->ifa_next) {
    if (item->ifa_addr != NULL && item->ifa_addr->sa_family == AF_LINK &&
        ((struct sockaddr_dl *)item->ifa_addr)->sdl_type == IFT_ETHER) {
      NSString *name = @(item->ifa_name);
      if (name != nil) [ethernet addObject:name];
    }
  }
  NSMutableArray *adapters = [NSMutableArray array];
  for (struct ifaddrs *item = interfaces; item != NULL; item = item->ifa_next) {
    if (item->ifa_addr == NULL || item->ifa_addr->sa_family != AF_INET ||
        (item->ifa_flags & (IFF_UP | IFF_RUNNING)) != (IFF_UP | IFF_RUNNING)) continue;
    NSString *name = @(item->ifa_name);
    if (![ethernet containsObject:name]) continue;
    struct in_addr address = ((struct sockaddr_in *)item->ifa_addr)->sin_addr;
    if (!IsTetherAddress(address)) continue;
    NSString *path = UsbHardwarePath(item->ifa_name);
    unsigned int index = if_nametoindex(item->ifa_name);
    char ip[INET_ADDRSTRLEN];
    if (path == nil || index == 0 || inet_ntop(AF_INET, &address, ip, sizeof(ip)) == NULL) continue;
    NSString *addressString = @(ip);
    if (addressString == nil) continue;
    [adapters addObject:@{
      @"id": [NSString stringWithFormat:@"%@#%@", path, name],
      @"name": [NSString stringWithFormat:@"USB network (%@)", name],
      @"address": addressString,
      @"index": @(index),
    }];
    [ethernet removeObject:name];
  }
  freeifaddrs(interfaces);
  return adapters;
}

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

@interface DisplayBridge ()
@property(nonatomic, strong) id<AeduxVirtualDisplay> display;
@property(nonatomic, strong) MacScreenCapture *capture;
- (void)requestScreenAccess:(FlutterResult)result;
- (FlutterError *)screenAccessError:(NSError *)error API_AVAILABLE(macos(13.0));
@end

@implementation DisplayBridge

+ (void)registerWithMessenger:(NSObject<FlutterBinaryMessenger> *)messenger {
  DisplayBridge *bridge = [[DisplayBridge alloc] init];
  bridge.capture = [[MacScreenCapture alloc] init];
  FlutterMethodChannel *channel = [FlutterMethodChannel
      methodChannelWithName:@"aedux/display"
            binaryMessenger:messenger];
  [channel setMethodCallHandler:^(FlutterMethodCall *call, FlutterResult result) {
    [bridge handle:call result:result];
  }];
}

- (BOOL)canExtend {
  return NSClassFromString(@"CGVirtualDisplay") != Nil &&
      NSClassFromString(@"CGVirtualDisplayDescriptor") != Nil &&
      NSClassFromString(@"CGVirtualDisplayMode") != Nil &&
      NSClassFromString(@"CGVirtualDisplaySettings") != Nil;
}

- (void)handle:(FlutterMethodCall *)call result:(FlutterResult)result {
  if ([call.method isEqualToString:@"usbAdapters"]) {
    result(UsbAdapters());
  } else if ([call.method isEqualToString:@"canExtend"]) {
    result([self canExtend] ? @YES : @NO);
  } else if ([call.method isEqualToString:@"requestScreenAccess"]) {
    [self requestScreenAccess:result];
  } else if ([call.method isEqualToString:@"screens"]) {
    NSMutableArray *screens = [NSMutableArray array];
    for (NSScreen *screen in NSScreen.screens) {
      NSNumber *number = screen.deviceDescription[@"NSScreenNumber"];
      if (number == nil) continue;
      NSDictionary *entry = @{@"id": number.stringValue, @"name": screen.localizedName};
      if (number.unsignedIntValue == CGMainDisplayID()) {
        [screens insertObject:entry atIndex:0];
      } else {
        [screens addObject:entry];
      }
    }
    result(screens);
  } else if ([call.method isEqualToString:@"create"]) {
    NSDictionary *arguments = [call.arguments isKindOfClass:NSDictionary.class]
        ? call.arguments : nil;
    [self createWithTrial:[arguments[@"trial1x"] isEqual:@YES] result:result];
  } else if ([call.method isEqualToString:@"remove"]) {
    _display = nil;
    result(nil);
  } else if ([call.method isEqualToString:@"startCapture"]) {
    NSDictionary *arguments = call.arguments;
    NSString *sourceID = arguments[@"display"];
    BOOL isVirtual = _display != nil &&
        [sourceID isEqualToString:[NSString stringWithFormat:@"%u", _display.displayID]];
    if (isVirtual && [arguments[@"diagnostics"] boolValue]) {
      LogDisplaySize(@"Extend capture", ReadDisplaySize(_display.displayID));
    }
    CGSize sourceSize = isVirtual ? CGSizeMake(kExtendWidth, kExtendHeight) : CGSizeZero;
    [self.capture startDisplay:sourceID stream:arguments[@"stream"]
                    sourceSize:sourceSize
                     resolution:[arguments[@"resolution"] intValue]
                      frameRate:[arguments[@"frameRate"] intValue] == 30 ? 30 : 60
                     diagnostics:[arguments[@"diagnostics"] boolValue]
                         result:result];
  } else if ([call.method isEqualToString:@"setResolution"]) {
    NSNumber *resolution = call.arguments;
    [self.capture setResolution:[resolution isKindOfClass:NSNumber.class] ? resolution.intValue : 0
                         result:result];
  } else if ([call.method isEqualToString:@"stopCapture"]) {
    [self.capture stop:result];
  } else if ([call.method isEqualToString:@"screenAvailable"]) {
    if (@available(macOS 13.0, *)) {
      NSString *sourceID = call.arguments;
      [SCShareableContent getShareableContentWithCompletionHandler:^(
          SCShareableContent *content, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
          if (error != nil) {
            result([self screenAccessError:error]);
            return;
          }
          for (SCDisplay *screen in content.displays) {
            if ([[NSString stringWithFormat:@"%u", screen.displayID] isEqualToString:sourceID]) {
              result(@YES);
              return;
            }
          }
          result(@NO);
        });
      }];
    } else {
      result(@NO);
    }
  } else {
    result(FlutterMethodNotImplemented);
  }
}

- (void)requestScreenAccess:(FlutterResult)result {
  if (CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()) {
    result(@YES);
    return;
  }
  if (@available(macOS 13.0, *)) {
    [SCShareableContent getShareableContentWithCompletionHandler:^(
        SCShareableContent *content, NSError *error) {
      dispatch_async(dispatch_get_main_queue(), ^{
        if (error != nil) {
          result([self screenAccessError:error]);
        } else {
          result(content != nil ? @YES : @NO);
        }
      });
    }];
  } else {
    result(@NO);
  }
}

- (FlutterError *)screenAccessError:(NSError *)error API_AVAILABLE(macos(13.0)) {
  BOOL denied = [error.domain isEqualToString:SCStreamErrorDomain] &&
      error.code == SCStreamErrorUserDeclined;
  NSString *message = denied
      ? @"ScreenCaptureKit was denied access. Enable Aedux in Screen & System Audio Recording, then quit and reopen the Mac host."
      : @"ScreenCaptureKit could not list the Mac displays.";
  return [FlutterError errorWithCode:denied ? @"screen_access_denied" : @"screen_access_failed"
                             message:[NSString stringWithFormat:@"%@ (%@ %ld)",
                                     message, error.domain, (long)error.code]
                             details:nil];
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
