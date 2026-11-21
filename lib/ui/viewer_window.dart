import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('aedux/viewer_window');

Future<void> setViewerImmersive(bool enabled) async {
  if (defaultTargetPlatform != TargetPlatform.android || kIsWeb) return;
  try {
    await _channel.invokeMethod<void>('setImmersive', enabled);
  } on MissingPluginException {
    // A viewer without the native bridge can still display the stream.
  } on PlatformException catch (error) {
    debugPrint('Aedux window: could not change immersive mode (${error.code}).');
  }
}
