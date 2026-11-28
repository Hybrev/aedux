#import "DisplayBridge.h"
#import "MacScreenCapture.h"
#import "UsbAdapters.h"
#import "VirtualDisplay.h"

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

@interface DisplayBridge ()
@property(nonatomic, strong) VirtualDisplay *display;
@property(nonatomic, strong) MacScreenCapture *capture;
- (void)requestScreenAccess:(FlutterResult)result;
- (FlutterError *)screenAccessError:(NSError *)error API_AVAILABLE(macos(13.0));
@end

@implementation DisplayBridge

+ (void)registerWithMessenger:(NSObject<FlutterBinaryMessenger> *)messenger {
  DisplayBridge *bridge = [[DisplayBridge alloc] init];
  bridge.display = [[VirtualDisplay alloc] init];
  bridge.capture = [[MacScreenCapture alloc] init];
  FlutterMethodChannel *channel = [FlutterMethodChannel
      methodChannelWithName:@"aedux/display"
            binaryMessenger:messenger];
  bridge.capture.dimensionsChanged = ^(NSDictionary *dimensions) {
    [channel invokeMethod:@"captureDimensionsChanged" arguments:dimensions];
  };
  [channel setMethodCallHandler:^(FlutterMethodCall *call, FlutterResult result) {
    [bridge handle:call result:result];
  }];
}

- (void)handle:(FlutterMethodCall *)call result:(FlutterResult)result {
  if ([call.method isEqualToString:@"usbAdapters"]) {
    result(AeduxUsbAdapters());
  } else if ([call.method isEqualToString:@"canExtend"]) {
    result([self.display canExtend] ? @YES : @NO);
  } else if ([call.method isEqualToString:@"requestScreenAccess"]) {
    [self requestScreenAccess:result];
  } else if ([call.method isEqualToString:@"openScreenRecordingSettings"]) {
    NSURL *settings = [NSURL URLWithString:
        @"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"];
    result(@([[NSWorkspace sharedWorkspace] openURL:settings]));
  } else if ([call.method isEqualToString:@"create"]) {
    NSDictionary *arguments = [call.arguments isKindOfClass:NSDictionary.class]
        ? call.arguments : nil;
    [self.display createWithWidth:arguments[@"width"] height:arguments[@"height"]
                     refreshRates:arguments[@"refreshRates"] result:result];
  } else if ([call.method isEqualToString:@"displayRefreshRate"]) {
    result([self.display refreshRateForSource:call.arguments]);
  } else if ([call.method isEqualToString:@"remove"]) {
    [self.display remove];
    result(nil);
  } else if ([call.method isEqualToString:@"startCapture"]) {
    NSDictionary *arguments = call.arguments;
    NSString *sourceID = arguments[@"display"];
    CGSize sourceSize = [self.display captureSizeForSource:sourceID
                                               diagnostics:[arguments[@"diagnostics"] boolValue]];
    if (CGSizeEqualToSize(sourceSize, CGSizeZero)) {
      result([FlutterError errorWithCode:@"display_size"
                                 message:@"macOS did not apply the requested monitor size."
                                 details:nil]);
      return;
    }
    int requestedRate = [arguments[@"frameRate"] intValue];
    int verifiedRate = [self.display refreshRateForSource:sourceID].intValue;
    int frameRate = requestedRate == 30 ? 30 : (verifiedRate == 0 ? 60 : verifiedRate);
    BOOL diagnostics = [arguments[@"diagnostics"] boolValue];
    [self.capture startDisplay:sourceID stream:arguments[@"stream"]
                    sourceSize:sourceSize
                     resolution:[arguments[@"resolution"] intValue]
                      frameRate:frameRate
                    showsCursor:!diagnostics || ![arguments[@"showsCursor"] isEqual:@NO]
               explicitInterval:diagnostics && [arguments[@"explicitInterval"] isEqual:@YES]
                     diagnostics:diagnostics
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
      ? @"Screen recording access is off."
      : @"The Mac could not read its display list.";
  return [FlutterError errorWithCode:denied ? @"screen_access_denied" : @"screen_access_failed"
                             message:message
                             details:@{@"domain": error.domain, @"code": @(error.code)}];
}

@end
