import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../session/display_size.dart';
import '../session/local_link.dart';
import '../session/peer.dart';
import '../session/video_diagnostics.dart';
import '../session/wifi_sender_queue.dart';

const _channel = MethodChannel('aedux/display');

enum StreamResolution {
  p1080(1080),
  p720(720),
  native(0);

  const StreamResolution(this.lines);
  final int lines;
}

enum WindowsExtendStatus { ready, setupRequired, restartRequired, unavailable }

enum ExtendSetupResult { installed, cancelled, restartRequired }

class ScreenRecordingAccessDenied extends LinkException {
  const ScreenRecordingAccessDenied()
    : super(description, HttpStatus.forbidden);

  static const description =
      'Allow Aedux in Screen & System Audio Recording, then reconnect.';
}

class DesktopCapture {
  bool get supportsExtendQuality => Platform.isMacOS;
  bool get supportsWindowsExtendSetup => Platform.isWindows;

  Future<WindowsExtendStatus> windowsExtendStatus() async {
    try {
      final status = await _channel.invokeMethod<String>('windowsExtendStatus');
      return switch (status) {
        'ready' => WindowsExtendStatus.ready,
        'setupRequired' => WindowsExtendStatus.setupRequired,
        'restartRequired' => WindowsExtendStatus.restartRequired,
        _ => WindowsExtendStatus.unavailable,
      };
    } on PlatformException {
      return WindowsExtendStatus.unavailable;
    } on MissingPluginException {
      return WindowsExtendStatus.unavailable;
    }
  }

  Future<ExtendSetupResult> setupWindowsExtend() async {
    try {
      return switch (await _channel.invokeMethod<String>(
        'setupWindowsExtend',
      )) {
        'installed' => ExtendSetupResult.installed,
        'cancelled' => ExtendSetupResult.cancelled,
        'restartRequired' => ExtendSetupResult.restartRequired,
        _ => throw const LinkException('Could not set up Extend. Try again.'),
      };
    } on PlatformException catch (failure) {
      throw LinkException(
        failure.message ?? 'Could not set up Extend. Try again.',
      );
    }
  }

  Future<bool> canExtend() async {
    try {
      return await _channel.invokeMethod<bool>('canExtend') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> requestScreenAccess() async {
    if (!Platform.isMacOS) return true;
    try {
      return await _channel.invokeMethod<bool>('requestScreenAccess') ?? false;
    } on MissingPluginException {
      throw _displayBridgeUnavailable;
    } on PlatformException catch (failure) {
      if (failure.code == 'screen_access_denied') {
        throw const ScreenRecordingAccessDenied();
      }
      throw LinkException(
        failure.message ?? 'The Mac could not check screen recording access.',
        HttpStatus.serviceUnavailable,
      );
    }
  }

  static Future<bool> openScreenRecordingSettings() async {
    if (!Platform.isMacOS) return false;
    try {
      return await _channel.invokeMethod<bool>('openScreenRecordingSettings') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<CapturedDesktop> start({
    required DisplaySize extendSize,
    StreamResolution resolution = StreamResolution.native,
    List<int> refreshRates = const [60],
  }) async {
    if (!await requestScreenAccess()) {
      throw const ScreenRecordingAccessDenied();
    }

    final captureResolution = resolution.lines;
    var created = false;
    try {
      final nativeId = await _channel.invokeMethod<String>('create', {
        ...extendSize.toJson(),
        if (Platform.isMacOS)
          'refreshRates': captureFrameRate == 30 ? const [60] : refreshRates,
      });
      created = nativeId != null;
      if (nativeId == null) {
        throw const LinkException('Could not create the virtual monitor.', 409);
      }
      final sourceId = await _waitForVirtualDisplay(nativeId);

      if (Platform.isWindows) {
        await _channel.invokeMethod<void>('startCapture', {
          'display': sourceId,
          'diagnostics': videoDiagnosticsEnabled,
          'frameRate': captureFrameRate,
        });
        return _WindowsDesktop(_remove);
      }

      var frameRate = captureFrameRate;
      if (frameRate != 30 && refreshRates.any((rate) => rate > 60)) {
        final applied = await _channel.invokeMethod<int>(
          'displayRefreshRate',
          sourceId,
        );
        if (refreshRates.contains(applied)) frameRate = applied!;
      }
      final stream = await createLocalMediaStream('aedux-desktop');
      final desktop = _MacDesktop(stream, _remove, frameRate);
      try {
        await _channel.invokeMethod<void>('startCapture', {
          'display': sourceId,
          'stream': stream.id,
          'resolution': captureResolution,
          'diagnostics': videoDiagnosticsEnabled,
          'frameRate': frameRate,
          if (videoDiagnosticsEnabled) ...{
            'showsCursor': const bool.fromEnvironment(
              'AEDUX_CAPTURE_CURSOR',
              defaultValue: true,
            ),
            'explicitInterval': const bool.fromEnvironment(
              'AEDUX_EXPLICIT_CAPTURE_INTERVAL',
            ),
          },
        });
        // The native adapter adds the track to this existing stream.
        // ignore: deprecated_member_use
        await stream.getMediaTracks();
        if (stream.getVideoTracks().length != 1) {
          throw const LinkException(
            'Could not capture the virtual monitor.',
            409,
          );
        }
      } catch (_) {
        desktop._detachDimensions();
        try {
          await _channel.invokeMethod<void>('stopCapture');
        } finally {
          await stream.dispose();
        }
        rethrow;
      }
      return desktop;
    } on MissingPluginException {
      if (created) await _remove();
      throw _displayBridgeUnavailable;
    } on PlatformException catch (failure) {
      if (created) await _remove();
      if (failure.code == 'screen_access_denied') {
        throw const ScreenRecordingAccessDenied();
      }
      throw LinkException(
        failure.message ?? 'Could not capture the virtual monitor.',
        HttpStatus.conflict,
      );
    } catch (_) {
      if (created) await _remove();
      rethrow;
    }
  }

  Future<String> _waitForVirtualDisplay(String nativeId) async {
    for (var attempt = 0; attempt < 24; attempt++) {
      if (Platform.isWindows) {
        final source = await _channel.invokeMethod<String>('virtualScreen');
        if (source != null) return source;
      } else if (await _channel.invokeMethod<bool>(
            'screenAvailable',
            nativeId,
          ) ==
          true) {
        return nativeId;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    throw LinkException(
      'The requested virtual monitor did not become available.',
      409,
    );
  }

  Future<void> _remove() => _channel.invokeMethod<void>('remove');
}

const _displayBridgeUnavailable = LinkException(
  'The desktop capture bridge is unavailable. Quit and relaunch the host after rebuilding it.',
  503,
);

abstract interface class CapturedDesktop {
  int get frameRate;
  ValueListenable<CaptureDimensions?>? get dimensions;
  Future<HostPeer> connect(String offer, {RelayCredentials? relay});
  Future<void> setResolution(StreamResolution resolution);
  Future<void> close();
}

class HostPeer {
  HostPeer(this.answer, this.close);
  final String answer;
  final Future<void> Function() close;
}

class _WindowsDesktop implements CapturedDesktop {
  _WindowsDesktop(this.removeDisplay);

  @override
  int get frameRate => captureFrameRate;

  @override
  ValueListenable<CaptureDimensions?>? get dimensions => null;

  final Future<void> Function() removeDisplay;

  @override
  Future<HostPeer> connect(String offer, {RelayCredentials? relay}) async {
    final id = await _channel.invokeMethod<int>(
      'answer',
      relay == null ? offer : {'offer': offer, 'relay': relay.toJson()},
    );
    if (id == null) {
      throw const LinkException(
        'Windows could not create the video session.',
        409,
      );
    }
    Future<void> close() => _channel.invokeMethod<void>('closePeer', id);
    try {
      for (var attempt = 0; attempt < 60; attempt++) {
        final answer = await _channel.invokeMethod<String>('pollAnswer', id);
        if (answer != null) {
          if (answer.contains('a=candidate:')) {
            final diagnostics = videoDiagnosticsEnabled
                ? VideoDiagnostics(() async {
                    final reports = await _channel.invokeListMethod<Map>(
                      'sampleSenderStats',
                      id,
                    );
                    return [
                      for (final report in reports ?? const <Map>[])
                        StatsReport(
                          report['id'] as String,
                          'outbound-rtp',
                          (report['timestamp'] as num).toDouble(),
                          report,
                        ),
                    ];
                  }, outbound: true)
                : null;
            return HostPeer(answer, () async {
              diagnostics?.dispose();
              await close();
            });
          }
          throw const LinkException(
            'Windows could not negotiate the video stream.',
            409,
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      throw const LinkException('The local video connection timed out.', 503);
    } catch (_) {
      await close();
      rethrow;
    }
  }

  @override
  Future<void> setResolution(StreamResolution resolution) async {
    throw UnsupportedError('Live Extend quality requires macOS.');
  }

  @override
  Future<void> close() async {
    try {
      await _channel.invokeMethod<void>('stopCapture');
    } finally {
      await removeDisplay();
    }
  }
}

class _MacDesktop implements CapturedDesktop {
  _MacDesktop(this.stream, this.removeDisplay, this.frameRate) {
    if (_streams.isEmpty) _channel.setMethodCallHandler(_handleDisplayEvent);
    _streams[stream.id] = this;
  }

  static final _streams = <String, _MacDesktop>{};

  static Future<void> _handleDisplayEvent(MethodCall call) async {
    if (call.method != 'captureDimensionsChanged') return;
    final data = call.arguments;
    if (data is! Map) return;
    final desktop = _streams[data['streamId']];
    if (desktop == null) return;
    final monitor = DisplaySize.fromCapture(
      data['monitorWidth'],
      data['monitorHeight'],
    );
    final video = DisplaySize.fromCapture(
      data['videoWidth'],
      data['videoHeight'],
    );
    if (monitor != null && video != null) {
      desktop.dimensions.value = (monitor: monitor, video: video);
    }
  }

  @override
  final ValueNotifier<CaptureDimensions?> dimensions = ValueNotifier(null);

  void _detachDimensions() {
    _streams.remove(stream.id);
    if (_streams.isEmpty) _channel.setMethodCallHandler(null);
    dimensions.dispose();
  }

  @override
  final int frameRate;
  final MediaStream stream;
  final Future<void> Function() removeDisplay;

  @override
  Future<HostPeer> connect(String offer, {RelayCredentials? relay}) async {
    final peer = await createLocalPeer(relay: relay);
    try {
      await peer.setRemoteDescription(RTCSessionDescription(offer, 'offer'));
      final track = stream.getVideoTracks().single;
      final sender = await peer.addTrack(track, stream);
      final answer = await localDescription(peer, await peer.createAnswer());
      final queue = await _configureSender(
        peer,
        sender.senderId,
        wifi: relay == null,
      );
      final diagnostics = videoDiagnosticsEnabled || queue != null
          ? VideoDiagnostics(peer.getStats, outbound: true, wifiQueue: queue)
          : null;
      return HostPeer(answer, () async {
        diagnostics?.dispose();
        await closePeer(peer);
      });
    } catch (_) {
      await closePeer(peer);
      rethrow;
    }
  }

  Future<WifiSenderQueue?> _configureSender(
    RTCPeerConnection peer,
    String senderId, {
    required bool wifi,
  }) async {
    // addTrack returns pre-negotiation parameters. Read the negotiated encoding.
    Future<RTCRtpSender> negotiatedSender() async =>
        (await peer.getSenders()).firstWhere((s) => s.senderId == senderId);
    final sender = await negotiatedSender();
    final parameters = sender.parameters;
    final encoding = parameters.encodings?.singleOrNull;
    if (encoding == null) return null;
    encoding.maxFramerate = frameRate;
    parameters.degradationPreference =
        RTCDegradationPreference.MAINTAIN_RESOLUTION;
    await sender.setParameters(parameters);
    final readback = (await negotiatedSender())
        .parameters
        .encodings
        ?.singleOrNull
        ?.maxFramerate;
    if (videoDiagnosticsEnabled ||
        (readback != null && readback != frameRate)) {
      debugPrint('Aedux sender requested_fps=$frameRate applied_fps=$readback');
    }
    if (!wifi) return null;
    return WifiSenderQueue(
      (bitrate) async {
        final active = await negotiatedSender();
        final latest = active.parameters;
        final layer = latest.encodings?.singleOrNull;
        if (layer == null) return false;
        layer.maxBitrate = bitrate;
        if (!await active.setParameters(latest)) return false;
        // The Darwin plugin acknowledges the call even when WebRTC rejects it.
        final applied = (await negotiatedSender())
            .parameters
            .encodings
            ?.singleOrNull
            ?.maxBitrate;
        if (videoDiagnosticsEnabled) {
          debugPrint(
            'Aedux Wi-Fi sender requested_bps=$bitrate applied_bps=$applied',
          );
        }
        return applied == bitrate;
      },
      frameRate: frameRate,
      lowLatency:
          frameRate > 60 &&
          const bool.fromEnvironment(
            'AEDUX_LOW_LATENCY_WIFI',
            defaultValue: true,
          ),
      maximumBitrate: encoding.maxBitrate,
      minimumBitrate: encoding.minBitrate ?? 1,
    );
  }

  @override
  Future<void> setResolution(StreamResolution resolution) =>
      _channel.invokeMethod<void>('setResolution', resolution.lines);

  @override
  Future<void> close() async {
    _detachDimensions();
    try {
      await _channel.invokeMethod<void>('stopCapture');
      for (final track in stream.getTracks()) {
        await track.stop();
      }
    } finally {
      try {
        await stream.dispose();
      } finally {
        await removeDisplay();
      }
    }
  }
}
