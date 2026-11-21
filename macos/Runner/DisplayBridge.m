#import "DisplayBridge.h"
#import "MacScreenCapture.h"

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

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
  if ([call.method isEqualToString:@"canExtend"]) {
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
    [self create:result];
  } else if ([call.method isEqualToString:@"remove"]) {
    _display = nil;
    result(nil);
  } else if ([call.method isEqualToString:@"startCapture"]) {
    NSDictionary *arguments = call.arguments;
    NSString *sourceID = arguments[@"display"];
    BOOL isVirtual = _display != nil &&
        [sourceID isEqualToString:[NSString stringWithFormat:@"%u", _display.displayID]];
    CGSize output = isVirtual ? CGSizeMake(kExtendWidth, kExtendHeight) : CGSizeZero;
    [self.capture startDisplay:sourceID stream:arguments[@"stream"]
                    outputSize:output
                      frameRate:[arguments[@"frameRate"] intValue] == 30 ? 30 : 60
                     diagnostics:[arguments[@"diagnostics"] boolValue]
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

- (void)create:(FlutterResult)result {
  if (_display != nil || ![self canExtend]) {
    result([FlutterError errorWithCode:@"display_unavailable"
                               message:@"Extend is unavailable on this Mac."
                               details:nil]);
    return;
  }

  @try {

    id<AeduxDisplayDescriptor> descriptor = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
    descriptor.vendorID = 0x4145;
    descriptor.productID = 1;
    // Stable identity helps macOS restore the display arrangement across sessions.
    descriptor.serialNum = 1;
    descriptor.name = @"Aedux";
    descriptor.sizeInMillimeters = CGSizeMake(250, 141);
    // Use a 2× backing mode so WindowServer chooses a 1920×1080 workspace
    // without a display configuration transaction that can retain the monitor.
    descriptor.maxPixelsWide = kExtendWidth * 2;
    descriptor.maxPixelsHigh = kExtendHeight * 2;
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
      settings.hiDPI = 1;
      settings.modes = @[mode];
      if ([display applySettings:settings] && display.displayID != kCGNullDirectDisplay) {
        _display = display;
        result([NSString stringWithFormat:@"%u", display.displayID]);
        return;
      }
    }
  } @catch (NSException *exception) {
    NSLog(@"Aedux virtual display failed: %@", exception.name);
  }

  result([FlutterError errorWithCode:@"display_create_failed"
                             message:@"macOS could not create a virtual display."
                             details:nil]);
}

@end
