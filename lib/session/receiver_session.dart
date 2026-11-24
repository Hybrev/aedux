import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'display_size.dart';
import 'local_link.dart';
import 'receiver_connection.dart';
import 'peer.dart';
import 'receiver_performance.dart';
import 'refresh_rate.dart';
import 'video_diagnostics.dart';

const _displayChannel = MethodChannel('aedux/client_display');

Future<List<int>> _readClientRefreshRates() async {
  try {
    final pixels = await _displayChannel.invokeMethod<Object?>('physicalSize');
    return refreshTiers(
      pixels is Map ? pixels['refreshRates'] : null,
      enabled: true,
    );
  } on MissingPluginException {
    return const [60];
  } on PlatformException {
    return const [60];
  }
}

Future<RTCPeerConnection> _createReceiverPeer({RelayCredentials? relay}) async {
  final peer = await createLocalPeer(relay: relay);
  try {
    final transceiver = await peer.addTransceiver(
      kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
      init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
    );
    final capabilities = await getRtpReceiverCapabilities('video');
    final h264 = (capabilities.codecs ?? <RTCRtpCodecCapability>[])
        .where((codec) => codec.mimeType.toLowerCase() == 'video/h264')
        .toList();
    if (h264.isNotEmpty) await transceiver.setCodecPreferences(h264);

    return peer;
  } catch (_) {
    await closePeer(peer);
    rethrow;
  }
}

enum ReceiverState { idle, connecting, connected, reconnecting, failed }

class ReceiverSession extends ChangeNotifier {
  ReceiverSession({
    this._clientFor = LocalClient.new,
    this._createPeer = _createReceiverPeer,
  });

  final LocalClient Function(HostAddress) _clientFor;
  final Future<RTCPeerConnection> Function({RelayCredentials? relay})
  _createPeer;
  ReceiverState state = ReceiverState.idle;
  MediaStream? media;
  String? message;
  String? computerName;
  LinkTransport transport = LinkTransport.lan;
  HostAddress? get endpoint => _sessionHost?.host;

  RTCPeerConnection? _peer;
  VideoDiagnostics? _videoDiagnostics;
  final _performance = ValueNotifier<ReceiverPerformance>(
    emptyReceiverPerformance,
  );
  ReceiverPerformanceSampler? _performanceSampler;
  bool _performanceHudEnabled = false;
  ValueListenable<ReceiverPerformance> get performance => _performance;
  Timer? _heartbeat;
  Timer? _videoWatchdog;
  String? _session;
  ApprovedConnection? _sessionHost;
  ({DisplaySize size, DisplaySize? Function() read})? _pendingExtendDisplay;
  Completer<void>? _usbVideoReady;
  int _generation = 0;
  bool _heartbeatRunning = false;
  Future<void> _cleanup = Future.value();
  bool _closed = false;

  bool get viewing => state != ReceiverState.idle;

  void _notify() {
    if (!_closed) notifyListeners();
  }

  Future<void> connect(
    ApprovedConnection host,
    String id, {
    required DisplaySize? Function() readDisplaySize,
  }) async {
    if (_closed ||
        (state != ReceiverState.idle && state != ReceiverState.failed)) {
      return;
    }
    final generation = _generation + 1;
    computerName = host.name;
    transport = host.host.transport;
    final cleanup = _endConnection(ReceiverState.connecting);
    _session = id;
    _sessionHost = host;
    try {
      await cleanup;
    } catch (_) {
      // The host will release a session that could not be closed remotely.
    }
    if (_closed || generation != _generation) return;
    try {
      await _negotiate(
        host,
        id,
        generation,
        resume: false,
        readDisplaySize: readDisplaySize,
      );
      if (generation == _generation) _startHeartbeat();
    } catch (failure) {
      if (generation == _generation) {
        _fail(
          failure is LinkException
              ? failure.message
              : 'Could not start the display.',
        );
      }
    }
  }

  Future<void> _negotiate(
    ApprovedConnection host,
    String id,
    int generation, {
    required bool resume,
    DisplaySize? Function()? readDisplaySize,
  }) async {
    RTCPeerConnection? candidate;
    final client = _clientFor(host.host);
    final prior = _peer;
    var replaced = false;
    try {
      RelayCredentials? relay;
      String? ticket;
      if (host.host.transport == LinkTransport.usb) {
        final prepared = await client.post(
          '/session/prepare',
          {'session': id, 'resume': resume},
          token: host.token,
          timeout: const Duration(seconds: 5),
        );
        relay = RelayCredentials.fromJson(prepared['relay'] as Json);
        if (relay.url !=
            'turn:${host.host.address}:$usbLinkPort?transport=udp') {
          throw const LinkException(
            'The computer returned an invalid USB relay.',
            503,
          );
        }
        ticket = field(prepared, 'ticket');
        if (generation != _generation) {
          await _closeRemote(host, id);
          return;
        }
      }
      final next = candidate = await _createPeer(relay: relay);
      final refreshRates = !resume ? await _readClientRefreshRates() : null;
      final offer = await localDescription(next, await next.createOffer());
      if (relay != null) requireUsbCandidates(offer, host.host.address);
      if (generation != _generation) return;
      final displaySize = refreshRates == null ? null : readDisplaySize?.call();
      if (refreshRates != null && displaySize == null) {
        throw const LinkException(
          'Could not read this screen size. Try again.',
        );
      }
      final response = await client.post('/session/start', {
        'session': id,
        'mode': 'extend',
        'resume': resume,
        'offer': offer,
        if (displaySize != null)
          'clientDisplay': {
            ...displaySize.toJson(),
            'refreshRates': refreshRates,
          },
        'ticket': ?ticket,
      }, token: host.token);
      if (generation != _generation) {
        // A cancelled negotiation can complete on the host after a local disconnect.
        await _closeRemote(host, id);
        return;
      }
      if (displaySize != null) {
        final applied = DisplaySize.parse(response['appliedDisplay']);
        if (applied == null) {
          throw const LinkException(
            'The host did not confirm the Extend size. Update Aedux on the computer and retry.',
          );
        }
        if (applied != displaySize.fitMonitor()) {
          throw const LinkException(
            'The host applied a different Extend size. Try again.',
          );
        }
        _pendingExtendDisplay = (size: displaySize, read: readDisplaySize!);
      }
      next.onTrack = (event) {
        if (_peer == next &&
            generation == _generation &&
            event.streams.isNotEmpty) {
          media = event.streams.first;
          _syncPerformanceSampler();
          _notify();
        }
      };
      next.onConnectionState = (connection) {
        if (_peer != next || generation != _generation) return;
        if (connection == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
            connection ==
                RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
          unawaited(recover());
        }
      };
      final answer = field(response, 'answer', maxLength: 65536);
      if (relay != null) requireUsbCandidates(answer, host.host.address);
      _stopVideoDiagnostics();
      _peer = next;
      replaced = true;
      media = null;
      await next.setRemoteDescription(RTCSessionDescription(answer, 'answer'));
      if (_peer == next && generation == _generation) {
        final rate = response['frameRate'];
        unawaited(
          _setViewerRate(
            rate is int && const [30, 60, 90, 120].contains(rate) ? rate : 60,
          ),
        );
        _videoWatchdog?.cancel();
        _videoDiagnostics = VideoDiagnostics(
          next.getStats,
          outbound: false,
          usb: relay != null,
        );
        _syncPerformanceSampler();
        if (!resume || relay == null) {
          _videoWatchdog = Timer(const Duration(seconds: 12), () {
            if (_peer == next && state != ReceiverState.connected) {
              _fail(
                'No video arrived. Check screen recording permissions and retry.',
              );
            }
          });
        }
      }
    } catch (_) {
      if (candidate != null && _peer == candidate) {
        _peer = null;
        await closePeer(candidate);
      }
      rethrow;
    } finally {
      client.close();
      if (replaced) {
        await closePeer(prior);
      } else {
        await closePeer(candidate);
      }
    }
  }

  int _viewerRate = 0;
  Future<void> _setViewerRate(int rate) async {
    if (_viewerRate == rate) return;
    _viewerRate = rate;
    try {
      await _displayChannel.invokeMethod<void>('viewerRefreshRate', {
        'rate': rate,
        'diagnostics': videoDiagnosticsEnabled,
      });
    } on MissingPluginException {
      // Older receivers use the system's display cadence.
    } on PlatformException catch (error) {
      if (videoDiagnosticsEnabled) {
        debugPrint('Viewer refresh request failed: $error');
      }
    }
  }

  void videoStarted() {
    if (media == null || !viewing || state == ReceiverState.failed) return;
    final pending = _pendingExtendDisplay;
    _pendingExtendDisplay = null;
    if (pending != null && pending.read() != pending.size) {
      _fail('The screen size changed while connecting. Try again.');
      return;
    }
    _videoWatchdog?.cancel();
    state = ReceiverState.connected;
    message = null;
    _syncPerformanceSampler();
    _finishWaitingForUsbVideo();
    _notify();
  }

  Future<void> updateUsbAddress(String address) async {
    final current = _sessionHost;
    final id = _session;
    if (current == null ||
        id == null ||
        transport != LinkTransport.usb ||
        state != ReceiverState.reconnecting) {
      return;
    }
    final endpoint = HostAddress(
      address.trim(),
      current.host.pin,
      transport: transport,
    );
    final client = _clientFor(endpoint);
    try {
      await client.post(
        '/session/keepalive',
        {'session': id},
        token: current.token,
        timeout: const Duration(seconds: 3),
      );
    } finally {
      client.close();
    }
    if (identical(_sessionHost, current) &&
        state == ReceiverState.reconnecting) {
      _sessionHost = ApprovedConnection(endpoint, current.name, current.token);
      _notify();
    }
  }

  void _startHeartbeat() {
    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(
      const Duration(seconds: 6),
      (_) => unawaited(_ping()),
    );
  }

  Future<void> _ping() async {
    if (_heartbeatRunning ||
        (state != ReceiverState.connected &&
            state != ReceiverState.connecting)) {
      return;
    }
    final host = _sessionHost;
    final id = _session;
    if (host == null || id == null) return;
    final generation = _generation;
    final client = _clientFor(host.host);
    _heartbeatRunning = true;
    try {
      await client.post(
        '/session/keepalive',
        {'session': id},
        token: host.token,
        timeout: const Duration(seconds: 4),
      );
    } on LinkException catch (failure) {
      if (generation != _generation) return;
      if (failure.status == 410 || failure.status == 401) {
        _fail(failure.message);
      } else {
        unawaited(recover());
      }
    } finally {
      client.close();
      _heartbeatRunning = false;
    }
  }

  void _stopVideoDiagnostics() {
    _videoDiagnostics?.dispose();
    _videoDiagnostics = null;
    _performanceSampler = null;
  }

  void setPerformanceHudEnabled(bool enabled) {
    if (_closed || _performanceHudEnabled == enabled) return;
    _performanceHudEnabled = enabled;
    _syncPerformanceSampler();
  }

  void _syncPerformanceSampler() {
    final diagnostics = _videoDiagnostics;
    if (diagnostics == null) return;
    if (_performanceHudEnabled && state == ReceiverState.connected) {
      diagnostics.setPerformanceSampler(
        _performanceSampler ??= ReceiverPerformanceSampler(
          trackId: () => media?.getVideoTracks().firstOrNull?.id,
          onSample: (reading) => _performance.value = reading,
        ),
      );
    } else {
      diagnostics.setPerformanceSampler(null);
      _performanceSampler = null;
    }
  }

  Future<void> recover() async {
    if (state == ReceiverState.reconnecting || state == ReceiverState.failed) {
      return;
    }
    final host = _sessionHost;
    final id = _session;
    if (host == null || id == null) return;
    final generation = ++_generation;
    _videoWatchdog?.cancel();
    _stopVideoDiagnostics();
    state = ReceiverState.reconnecting;
    message = transport == LinkTransport.usb
        ? 'Reconnect the USB cable.'
        : 'Reconnecting…';
    _notify();
    final deadline = DateTime.now().add(
      leaseWindow - const Duration(seconds: 5),
    );
    while (generation == _generation && DateTime.now().isBefore(deadline)) {
      try {
        final endpoint = _sessionHost;
        if (endpoint == null ||
            endpoint.host.pin != host.host.pin ||
            endpoint.host.transport != host.host.transport) {
          return;
        }
        await _negotiate(endpoint, id, generation, resume: true);
        if (endpoint.host.transport == LinkTransport.usb &&
            generation == _generation) {
          // Signaling can succeed just before the cable drops again.
          await _waitForUsbVideo(generation, deadline);
        }
        if (generation == _generation) _startHeartbeat();
        return;
      } on LinkException catch (failure) {
        if (generation != _generation) return;
        if (failure.status == 410 || failure.status == 401) {
          _fail(failure.message);
          return;
        }
      } catch (_) {
        // Retry temporary media negotiation failures until the lease expires.
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    if (generation == _generation) {
      _fail(
        transport == LinkTransport.usb
            ? 'USB connection lost.'
            : 'Connection lost.',
      );
    }
  }

  Future<void> _waitForUsbVideo(int generation, DateTime deadline) async {
    if (state == ReceiverState.connected || generation != _generation) return;
    final ready = _usbVideoReady = Completer<void>();
    final remaining = deadline.difference(DateTime.now());
    const attempt = Duration(seconds: 8);
    try {
      await ready.future.timeout(remaining < attempt ? remaining : attempt);
    } finally {
      if (identical(_usbVideoReady, ready)) _usbVideoReady = null;
    }
  }

  void _finishWaitingForUsbVideo() {
    final ready = _usbVideoReady;
    _usbVideoReady = null;
    ready?.complete();
  }

  void _fail(String reason) {
    unawaited(
      _endConnection(
        ReceiverState.failed,
        reason: reason,
      ).catchError((Object _) {}),
    );
  }

  Future<void> _closeRemote(ApprovedConnection host, String id) async {
    final client = _clientFor(host.host);
    try {
      await client.post('/session/end', {'session': id}, token: host.token);
    } on LinkException {
      // The host releases abandoned displays when their lease expires.
    } finally {
      client.close();
    }
  }

  Future<void> disconnect() => _endConnection(ReceiverState.idle);

  Future<void> _endConnection(ReceiverState nextState, {String? reason}) {
    _generation++;
    unawaited(_setViewerRate(0));
    _finishWaitingForUsbVideo();
    _heartbeat?.cancel();
    _videoWatchdog?.cancel();
    _stopVideoDiagnostics();
    final id = _session;
    final host = _sessionHost;
    final peer = _peer;
    _session = null;
    _sessionHost = null;
    _pendingExtendDisplay = null;
    _peer = null;
    media = null;
    state = nextState;
    if (nextState == ReceiverState.idle) computerName = null;
    message = reason;
    final previousCleanup = _cleanup;
    final cleaning = previousCleanup.catchError((Object _) {}).then((_) async {
      try {
        await closePeer(peer);
      } finally {
        if (host != null && id != null) await _closeRemote(host, id);
      }
    });
    _cleanup = cleaning;
    _notify();
    return cleaning;
  }

  @override
  void dispose() {
    _closed = true;
    unawaited(disconnect().catchError((Object _) {}));
    _performance.dispose();
    super.dispose();
  }
}
