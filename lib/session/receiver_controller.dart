import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'local_link.dart';
import 'peer.dart';

enum ReceiverState { idle, connecting, connected, reconnecting, failed }

class PairedHost {
  PairedHost(this.host, this.name, this.token);

  factory PairedHost.fromJson(Json data) => PairedHost(
    HostAddress(field(data, 'address'), field(data, 'pin')),
    field(data, 'name'),
    field(data, 'token'),
  );

  final HostAddress host;
  final String name;
  final String token;

  Json toJson() => {
    'address': host.address,
    'pin': host.pin,
    'name': name,
    'token': token,
  };
}

class ReceiverController extends ChangeNotifier {
  ReceiverController(this.store);

  final LocalStore store;
  final known = <String, PairedHost>{};
  List<DiscoveredHost> nearby = [];
  PairedHost? selected;
  bool searching = false;
  bool pairing = false;
  bool canExtend = false;
  DisplayMode mode = DisplayMode.mirror;
  ReceiverState state = ReceiverState.idle;
  MediaStream? media;
  String? message;

  RTCPeerConnection? _peer;
  Timer? _heartbeat;
  Timer? _videoWatchdog;
  String? _session;
  int _connectionGeneration = 0;
  int _pairGeneration = 0;
  int _selectionGeneration = 0;
  bool _heartbeatRunning = false;
  bool _connecting = false;
  Future<void> _cleanup = Future.value();
  bool _closed = false;

  bool get viewing => state != ReceiverState.idle;

  void _notify() {
    if (!_closed) notifyListeners();
  }

  Future<void> initialize() async {
    try {
      final stored = await store.read('hosts');
      for (final data in stored.values) {
        final host = PairedHost.fromJson(data as Json);
        known[host.host.pin] = host;
      }
    } catch (_) {
      message = 'Could not read saved computers.';
    }
    if (_closed) return;
    await discover();
    if (_closed || selected != null || known.length != 1) return;
    await select(known.values.single);
  }

  Future<void> discover() async {
    if (searching) return;
    searching = true;
    _notify();
    try {
      nearby = await LocalDiscovery.scan();
      var changed = false;
      for (final device in nearby) {
        final saved = known[device.host.pin];
        if (saved != null && saved.host.address != device.host.address) {
          final updated = PairedHost(device.host, saved.name, saved.token);
          known[device.host.pin] = updated;
          if (selected == saved) selected = updated;
          changed = true;
        }
      }
      if (changed) await _save();
    } catch (_) {
      message =
          'Discovery is unavailable. Enter the computer address manually.';
    } finally {
      searching = false;
      _notify();
    }
  }

  Future<void> select(PairedHost host) async {
    final generation = ++_selectionGeneration;
    selected = host;
    canExtend = false;
    mode = DisplayMode.mirror;
    message = null;
    _notify();
    final client = LocalClient(host.host);
    try {
      final result = await client.post('/capabilities', {}, token: host.token);
      if (generation != _selectionGeneration || _closed) return;
      canExtend = result['extend'] == true;
    } on LinkException catch (failure) {
      if (generation == _selectionGeneration) message = failure.message;
    } finally {
      client.close();
      _notify();
    }
  }

  void selectMode(DisplayMode value) {
    if (value == DisplayMode.extend && !canExtend) return;
    mode = value;
    _notify();
  }

  Future<void> pair(PairInvite invite, String phoneName) async {
    if (pairing) return;
    final generation = ++_pairGeneration;
    pairing = true;
    message = 'Waiting for approval on the computer…';
    _notify();
    final client = LocalClient(invite.host);
    try {
      final start = await client.post('/pair/start', {
        'code': invite.code,
        'name': phoneName,
      });
      final request = field(start, 'request');
      final deadline = DateTime.now().add(const Duration(minutes: 3));
      while (generation == _pairGeneration &&
          !_closed &&
          DateTime.now().isBefore(deadline)) {
        final response = await client.post('/pair/status', {
          'request': request,
        });
        if (generation != _pairGeneration || _closed) return;
        if (response['approved'] == true) {
          final pin = client.verifiedPin;
          if (pin == null) {
            throw const LinkException('Could not verify the computer.');
          }
          final host = PairedHost(
            HostAddress(invite.host.address, pin),
            field(response, 'name'),
            field(response, 'token'),
          );
          known[pin] = host;
          await _save();
          if (!_closed && generation == _pairGeneration) await select(host);
          return;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (generation == _pairGeneration) {
        message = 'Pairing expired. Scan a new code.';
      }
    } catch (failure) {
      if (generation == _pairGeneration) {
        message = failure is LinkException
            ? failure.message
            : 'Could not save the pairing.';
      }
    } finally {
      client.close();
      if (generation == _pairGeneration) {
        pairing = false;
        _notify();
      }
    }
  }

  void cancelPairing() {
    _pairGeneration++;
    pairing = false;
    message = null;
    _notify();
  }

  Future<void> forget(PairedHost host) async {
    known.remove(host.host.pin);
    if (selected?.host.pin == host.host.pin) {
      _selectionGeneration++;
      selected = null;
      canExtend = false;
      mode = DisplayMode.mirror;
    }
    try {
      await _save();
    } catch (_) {
      known[host.host.pin] = host;
      message = 'Could not remove this computer.';
    }
    _notify();
  }

  Future<void> _write = Future.value();

  Future<void> _save() {
    final next = _write
        .catchError((Object _) {})
        .then(
          (_) => store.write('hosts', {
            for (final entry in known.entries) entry.key: entry.value.toJson(),
          }),
        );
    return _write = next;
  }

  Future<void> connect() async {
    final host = selected;
    if (host == null ||
        _connecting ||
        state == ReceiverState.connecting ||
        _closed) {
      return;
    }
    _connecting = true;
    try {
      if (_session != null) await disconnect();
      await _cleanup;
    } catch (_) {
      // The host will release a session that could not be closed remotely.
    } finally {
      _connecting = false;
    }
    if (_closed || selected != host || _session != null) return;
    final generation = ++_connectionGeneration;
    final id = _session = randomToken();
    state = ReceiverState.connecting;
    message = null;
    _notify();
    try {
      await _negotiate(host, id, generation, resume: false);
      if (generation == _connectionGeneration) _startHeartbeat();
    } catch (failure) {
      if (generation == _connectionGeneration) {
        _fail(
          failure is LinkException
              ? failure.message
              : 'Could not start the display.',
        );
      }
    }
  }

  Future<void> _negotiate(
    PairedHost host,
    String id,
    int generation, {
    required bool resume,
  }) async {
    final candidate = await createLocalPeer();
    final client = LocalClient(host.host);
    final prior = _peer;
    var replaced = false;
    try {
      final transceiver = await candidate.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      final capabilities = await getRtpReceiverCapabilities('video');
      final h264 = (capabilities.codecs ?? <RTCRtpCodecCapability>[])
          .where((codec) => codec.mimeType.toLowerCase() == 'video/h264')
          .toList();
      if (h264.isNotEmpty) await transceiver.setCodecPreferences(h264);

      final offer = await localDescription(
        candidate,
        await candidate.createOffer(),
      );
      if (generation != _connectionGeneration) return;
      final response = await client.post('/session/start', {
        'session': id,
        'mode': mode.name,
        'resume': resume,
        'offer': offer,
      }, token: host.token);
      if (generation != _connectionGeneration) {
        // A cancelled negotiation can complete on the host after a local disconnect.
        await _closeRemote(host, id);
        return;
      }
      candidate.onTrack = (event) {
        if (_peer == candidate &&
            generation == _connectionGeneration &&
            event.streams.isNotEmpty) {
          media = event.streams.first;
          _notify();
        }
      };
      candidate.onConnectionState = (connection) {
        if (_peer != candidate || generation != _connectionGeneration) return;
        if (connection == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
            connection ==
                RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
          unawaited(recover());
        }
      };
      _peer = candidate;
      replaced = true;
      media = null;
      await candidate.setRemoteDescription(
        RTCSessionDescription(
          field(response, 'answer', maxLength: 65536),
          'answer',
        ),
      );
      _videoWatchdog?.cancel();
      if (_peer == candidate && generation == _connectionGeneration) {
        _videoWatchdog = Timer(const Duration(seconds: 12), () {
          if (_peer == candidate && state != ReceiverState.connected) {
            _fail(
              'No video arrived. Check screen recording permissions and retry.',
            );
          }
        });
      }
    } catch (_) {
      if (_peer == candidate) {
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

  void videoStarted() {
    if (media == null || !viewing || state == ReceiverState.failed) return;
    _videoWatchdog?.cancel();
    state = ReceiverState.connected;
    message = null;
    _notify();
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
    final host = selected;
    final id = _session;
    if (host == null || id == null) return;
    final generation = _connectionGeneration;
    final client = LocalClient(host.host);
    _heartbeatRunning = true;
    try {
      await client.post(
        '/session/keepalive',
        {'session': id},
        token: host.token,
        timeout: const Duration(seconds: 4),
      );
      final peer = _peer;
      if (kDebugMode && peer != null && generation == _connectionGeneration) {
        unawaited(_logVideoStats(peer));
      }
    } on LinkException catch (failure) {
      if (generation != _connectionGeneration) return;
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

  Future<void> _logVideoStats(RTCPeerConnection peer) async {
    try {
      final reports = await peer.getStats();
      for (final report in reports) {
        final values = report.values;
        final width = values['frameWidth'];
        final height = values['frameHeight'];
        final fps = values['framesPerSecond'];
        if (report.type == 'inbound-rtp' &&
            width is num &&
            height is num &&
            fps is num) {
          debugPrint(
            'Aevro video: ${width.toInt()}x${height.toInt()} at ${fps.toStringAsFixed(1)} fps',
          );
        }
      }
    } catch (_) {
      // Stats can become unavailable while the peer is closing.
    }
  }

  Future<void> recover() async {
    if (state == ReceiverState.reconnecting || state == ReceiverState.failed) {
      return;
    }
    final host = selected;
    final id = _session;
    if (host == null || id == null) return;
    final generation = ++_connectionGeneration;
    _videoWatchdog?.cancel();
    state = ReceiverState.reconnecting;
    message = 'Reconnecting…';
    _notify();
    final deadline = DateTime.now().add(
      leaseWindow - const Duration(seconds: 5),
    );
    while (generation == _connectionGeneration &&
        DateTime.now().isBefore(deadline)) {
      try {
        await _negotiate(host, id, generation, resume: true);
        if (generation == _connectionGeneration) _startHeartbeat();
        return;
      } on LinkException catch (failure) {
        if (generation != _connectionGeneration) return;
        if (failure.status == 410 || failure.status == 401) {
          _fail(failure.message);
          return;
        }
      } catch (_) {
        // Retry temporary media negotiation failures until the lease expires.
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    if (generation == _connectionGeneration) _fail('Connection lost.');
  }

  void _fail(String reason) {
    _connectionGeneration++;
    _heartbeat?.cancel();
    _videoWatchdog?.cancel();
    state = ReceiverState.failed;
    message = reason;
    _notify();
  }

  Future<void> _closeRemote(PairedHost host, String id) async {
    final client = LocalClient(host.host);
    try {
      await client.post('/session/end', {'session': id}, token: host.token);
    } on LinkException {
      // The host releases abandoned displays when their lease expires.
    } finally {
      client.close();
    }
  }

  Future<void> disconnect() async {
    _connectionGeneration++;
    _heartbeat?.cancel();
    _videoWatchdog?.cancel();
    final id = _session;
    final host = selected;
    final peer = _peer;
    _session = null;
    _peer = null;
    media = null;
    state = ReceiverState.idle;
    message = null;
    _notify();
    final previousCleanup = _cleanup;
    final cleaning = previousCleanup.catchError((Object _) {}).then((_) async {
      try {
        await closePeer(peer);
      } finally {
        if (host != null && id != null) await _closeRemote(host, id);
      }
    });
    _cleanup = cleaning;
    await cleaning;
  }

  @override
  void dispose() {
    _closed = true;
    _pairGeneration++;
    unawaited(disconnect().catchError((Object _) {}));
    super.dispose();
  }
}
