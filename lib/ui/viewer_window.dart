import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('aedux/viewer_window');

Future<void> setViewerImmersive(bool enabled) =>
    _setWindowFlag('setImmersive', enabled);

Future<void> setViewerKeepScreenOn(bool enabled) =>
    _setWindowFlag('setKeepScreenOn', enabled);

Future<void> _setWindowFlag(String method, bool enabled) async {
  if (defaultTargetPlatform != TargetPlatform.android || kIsWeb) return;
  try {
    await _channel.invokeMethod<void>(method, enabled);
  } on MissingPluginException {
    // A viewer without the native bridge can still display the stream.
  } on PlatformException catch (error) {
    debugPrint('Aedux window: $method failed (${error.code}).');
  }
}
