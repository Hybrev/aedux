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
const _extend1xTrial = kProfileMode && bool.fromEnvironment('AEDUX_EXTEND_1X');

enum StreamResolution {
  p1080(1080),
  p720(720),
  p540(540),
  native(0);

  static const mirrorPresets = [p1080, p720, p540];
  static const extendPresets = [p1080, p720, native];

  const StreamResolution(this.lines);
  final int lines;

  static StreamResolution fromStored(Object? value) => switch (value) {
    720 => p720,
    540 => p540,
    _ => p1080,
  };
}

class DesktopScreen {
  const DesktopScreen(this.id, this.name);
  final String id;
  final String name;
}

class DesktopCapture {
  bool get supportsExtendQuality => Platform.isMacOS;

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
      throw LinkException(
        failure.message ?? 'The Mac could not check screen recording access.',
        failure.code == 'screen_access_denied' ? 403 : 503,
      );
    }
  }

  Future<List<DesktopScreen>> screens() async {
    try {
      final entries =
          await _channel.invokeListMethod<Map<Object?, Object?>>('screens') ??
          [];
      return [
        for (final screen in entries)
          DesktopScreen(screen['id'] as String, screen['name'] as String),
      ];
    } on MissingPluginException {
      throw _displayBridgeUnavailable;
    } on PlatformException catch (failure) {
      throw LinkException(
        failure.message ?? 'Could not read the desktop displays.',
        503,
      );
    }
  }

  Future<CapturedDesktop> start(
    DisplayMode mode,
    String? mirrorSource, {
    StreamResolution resolution = StreamResolution.p1080,
    DisplaySize? extendSize,
    List<int> refreshRates = const [60],
  }) async {
    if (!await requestScreenAccess()) {
      throw const LinkException(
        'Allow screen recording on the Mac in Privacy & Security, then reconnect.',
        403,
      );
    }

    final extend = mode == DisplayMode.extend;
    final requestedSize = extend ? extendSize : null;
    final captureResolution = resolution.lines;
    var created = false;
    try {
      final String sourceId;
      if (extend) {
        final nativeId = await _channel.invokeMethod<String>('create', {
          if (requestedSize != null) ...requestedSize.toJson(),
          if (Platform.isMacOS) ...{
            'trial1x': _extend1xTrial,
            'refreshRates': captureFrameRate == 30 ? const [60] : refreshRates,
          },
        });
        created = nativeId != null;
        if (nativeId == null) {
          throw const LinkException(
            'No virtual display was created. Try Mirror.',
            409,
          );
        }
        sourceId = await _waitForVirtualDisplay(
          nativeId,
          sized: requestedSize != null,
        );
      } else {
        final available = await screens();
        if (available.isEmpty) {
          throw const LinkException('No desktop display is available.', 409);
        }
        sourceId = mirrorSource ?? available.first.id;
        if (!available.any((screen) => screen.id == sourceId)) {
          throw const LinkException(
            'The selected monitor was disconnected.',
            409,
          );
        }
      }

      final remove = extend ? _remove : null;
      if (Platform.isWindows) {
        await _channel.invokeMethod<void>('startCapture', {
          'display': sourceId,
          'resolution': captureResolution,
          'diagnostics': videoDiagnosticsEnabled,
          'frameRate': captureFrameRate,
        });
        return _WindowsDesktop(remove);
      }

      if (await _channel.invokeMethod<bool>('screenAvailable', sourceId) !=
          true) {
        throw const LinkException(
          'The selected display is not ready to share.',
          409,
        );
      }
      var frameRate = captureFrameRate;
      if (extend && frameRate != 30 && refreshRates.any((rate) => rate > 60)) {
        final applied = await _channel.invokeMethod<int>(
          'displayRefreshRate',
          sourceId,
        );
        if (refreshRates.contains(applied)) frameRate = applied!;
      }
      final stream = await createLocalMediaStream('aedux-desktop');
      final desktop = _MacDesktop(stream, remove, frameRate);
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
            'Could not capture the selected display.',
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
      throw LinkException(
        failure.message ?? 'Could not capture the selected display.',
        failure.code == 'screen_access_denied' ? 403 : 409,
      );
    } catch (_) {
      if (created) await _remove();
      rethrow;
    }
  }

  Future<String> _waitForVirtualDisplay(
    String nativeId, {
    required bool sized,
  }) async {
    for (var attempt = 0; attempt < 24; attempt++) {
      if (Platform.isWindows) {
        final source = await _channel.invokeMethod<String>('virtualScreen');
        if (source != null) return source;
      } else {
        final available = await screens();
        if (available.any((source) => source.id == nativeId) &&
            await _channel.invokeMethod<bool>('screenAvailable', nativeId) ==
                true) {
          return nativeId;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    throw LinkException(
      sized
          ? 'The requested virtual monitor did not become available.'
          : 'The virtual monitor could not be captured. Try Mirror.',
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

  final Future<void> Function()? removeDisplay;
  bool _closed = false;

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
    if (_closed) throw StateError('Capture closed');
    final id = await _channel.invokeMethod<int>(
      'beginResolutionUpdate',
      resolution.lines,
    );
    if (id == null) throw StateError('Resolution update unavailable');
    while (!_closed) {
      final applied = await _channel.invokeMethod<bool>(
        'pollResolutionUpdate',
        id,
      );
      if (applied == true && !_closed) return;
      if (applied == false) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    throw StateError('Resolution update failed');
  }

  @override
  Future<void> close() async {
    _closed = true;
    try {
      await _channel.invokeMethod<void>('stopCapture');
    } finally {
      await removeDisplay?.call();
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
  final Future<void> Function()? removeDisplay;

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
    if (!wifi && removeDisplay == null) return null;
    // addTrack returns pre-negotiation parameters. Read the negotiated encoding.
    Future<RTCRtpSender> negotiatedSender() async =>
        (await peer.getSenders()).firstWhere((s) => s.senderId == senderId);
    final sender = await negotiatedSender();
    final parameters = sender.parameters;
    final encoding = parameters.encodings?.singleOrNull;
    if (encoding == null) return null;
    if (removeDisplay != null) encoding.maxFramerate = frameRate;
    parameters.degradationPreference =
        RTCDegradationPreference.MAINTAIN_RESOLUTION;
    await sender.setParameters(parameters);
    if (removeDisplay != null) {
      final readback = (await negotiatedSender())
          .parameters
          .encodings
          ?.singleOrNull
          ?.maxFramerate;
      if (videoDiagnosticsEnabled ||
          (readback != null && readback != frameRate)) {
        debugPrint(
          'Aedux sender requested_fps=$frameRate applied_fps=$readback',
        );
      }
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
        await removeDisplay?.call();
      }
    }
  }
}
