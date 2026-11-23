import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show EdgeInsets;

import '../session/receiver_controller.dart' show ReceiverState;

const _channel = MethodChannel('aedux/viewer_window');

Future<void> setViewerImmersive(bool enabled) =>
    _setWindowFlag('setImmersive', enabled);

Future<void> setViewerKeepScreenOn(bool enabled) =>
    _setWindowFlag('setKeepScreenOn', enabled);

Future<EdgeInsets> readViewerHudInsets() async {
  if (defaultTargetPlatform != TargetPlatform.android || kIsWeb) {
    return EdgeInsets.zero;
  }
  try {
    final edges = await _channel.invokeListMethod<num>('hudInsets');
    if (edges == null || edges.length != 4) return EdgeInsets.zero;
    return EdgeInsets.fromLTRB(
      edges[0].toDouble(),
      edges[1].toDouble(),
      edges[2].toDouble(),
      edges[3].toDouble(),
    );
  } on MissingPluginException {
    return EdgeInsets.zero;
  } on PlatformException {
    return EdgeInsets.zero;
  }
}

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

class SessionWindowFlags {
  bool _immersive = false;
  bool _keepsScreenOn = false;

  void update(ReceiverState state) {
    if (!_immersive && state == ReceiverState.connected) {
      _immersive = true;
      unawaited(setViewerImmersive(true));
    }
    final keepOn =
        state == ReceiverState.connected || state == ReceiverState.reconnecting;
    if (_keepsScreenOn != keepOn) {
      _keepsScreenOn = keepOn;
      unawaited(setViewerKeepScreenOn(keepOn));
    }
  }

  void close() {
    if (_immersive) unawaited(setViewerImmersive(false));
    if (_keepsScreenOn) unawaited(setViewerKeepScreenOn(false));
  }
}
