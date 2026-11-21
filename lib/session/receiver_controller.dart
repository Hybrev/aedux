import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'local_link.dart';
import 'peer.dart';
import 'video_diagnostics.dart';

enum ReceiverState { idle, connecting, connected, reconnecting, failed }

class PairedHost {
  PairedHost(this.host, this.name, this.token, {this.alternate});

  factory PairedHost.fromJson(Json data) {
    final pin = field(data, 'pin');
    final transport = data['transport'] == 'usb'
        ? LinkTransport.usb
        : LinkTransport.lan;
    final alternate = data['alternateAddress'];
    return PairedHost(
      HostAddress(field(data, 'address'), pin, transport: transport),
      field(data, 'name'),
      field(data, 'token'),
      alternate: alternate is String
          ? HostAddress(
              alternate,
              pin,
              transport: transport == LinkTransport.usb
                  ? LinkTransport.lan
                  : LinkTransport.usb,
            )
          : null,
    );
  }

  final HostAddress host;
  final HostAddress? alternate;
  final String name;
  final String token;

  HostAddress? addressFor(LinkTransport transport) =>
      host.transport == transport ? host : alternate;

  PairedHost withAddress(HostAddress address, {bool prefer = false}) {
    if (host.transport == address.transport) {
      return PairedHost(address, name, token, alternate: alternate);
    }
    return prefer
        ? PairedHost(address, name, token, alternate: host)
        : PairedHost(host, name, token, alternate: address);
  }

  Json toJson() => {
    'address': host.address,
    'pin': host.pin,
    'name': name,
    'token': token,
    if (host.transport == LinkTransport.usb) 'transport': 'usb',
    if (alternate case final endpoint?) 'alternateAddress': endpoint.address,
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
  VideoDiagnostics? _videoDiagnostics;
  Timer? _heartbeat;
  Timer? _videoWatchdog;
  String? _session;
  int _connectionGeneration = 0;
  int _pairGeneration = 0;
  int _selectionGeneration = 0;
  bool _heartbeatRunning = false;
  Future<void> _cleanup = Future.value();
  bool _closed = false;

  bool get viewing => state != ReceiverState.idle;
  LinkTransport get transport => selected?.host.transport ?? LinkTransport.lan;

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
        if (saved != null &&
            saved.addressFor(LinkTransport.lan)?.address !=
                device.host.address) {
          final updated = saved.withAddress(device.host);
          known[device.host.pin] = updated;
          if (!viewing && selected == saved) selected = updated;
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

  Future<void> selectTransport(LinkTransport transport) async {
    final host = selected;
    final endpoint = host?.addressFor(transport);
    if (host == null ||
        endpoint == null ||
        host.host.transport == transport ||
        viewing) {
      return;
    }
    final updated = host.withAddress(endpoint, prefer: true);
    known[updated.host.pin] = updated;
    await select(updated);
    try {
      await _save();
    } catch (_) {
      message = 'Could not save the connection preference.';
      _notify();
    }
  }

  Future<void> updateUsbAddress(String address) async {
    final host = selected;
    final generation = _connectionGeneration;
    if (host == null ||
        host.host.transport != LinkTransport.usb ||
        state != ReceiverState.reconnecting) {
      return;
    }
    final endpoint = HostAddress(
      address.trim(),
      host.host.pin,
      transport: LinkTransport.usb,
    );
    final client = LocalClient(endpoint);
    try {
      await client.post(
        '/capabilities',
        {},
        token: host.token,
        timeout: const Duration(seconds: 3),
      );
    } finally {
      client.close();
    }
    if (_closed ||
        generation != _connectionGeneration ||
        selected?.host.pin != host.host.pin) {
      return;
    }
    final updated = host.withAddress(endpoint);
    known[updated.host.pin] = updated;
    selected = updated;
    _notify();
    try {
      await _save();
    } catch (_) {
      message = 'Reconnecting. Could not save the new USB address.';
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
          final endpoint = HostAddress(
            invite.host.address,
            pin,
            transport: invite.host.transport,
          );
          final prior = known[pin];
          final alternate = prior?.addressFor(
            endpoint.transport == LinkTransport.usb
                ? LinkTransport.lan
                : LinkTransport.usb,
          );
          final host = PairedHost(
            endpoint,
            field(response, 'name'),
            field(response, 'token'),
            alternate: alternate,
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
    if (host == null || state == ReceiverState.connecting || _closed) {
      return;
    }
    final generation = _connectionGeneration + 1;
    try {
      await _endConnection(ReceiverState.connecting);
    } catch (_) {
      // The host will release a session that could not be closed remotely.
    }
    if (_closed || selected != host || generation != _connectionGeneration) {
      return;
    }
    final id = _session = randomToken();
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
    RTCPeerConnection? candidate;
    final client = LocalClient(host.host);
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
        if (generation != _connectionGeneration) {
          await _closeRemote(host, id);
          return;
        }
      }
      final next = candidate = await createLocalPeer(relay: relay);
      final transceiver = await next.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      final capabilities = await getRtpReceiverCapabilities('video');
      final h264 = (capabilities.codecs ?? <RTCRtpCodecCapability>[])
          .where((codec) => codec.mimeType.toLowerCase() == 'video/h264')
          .toList();
      if (h264.isNotEmpty) await transceiver.setCodecPreferences(h264);

      final offer = await localDescription(next, await next.createOffer());
      if (relay != null) requireUsbCandidates(offer, host.host.address);
      if (generation != _connectionGeneration) return;
      final response = await client.post('/session/start', {
        'session': id,
        'mode': mode.name,
        'resume': resume,
        'offer': offer,
        'ticket': ?ticket,
      }, token: host.token);
      if (generation != _connectionGeneration) {
        // A cancelled negotiation can complete on the host after a local disconnect.
        await _closeRemote(host, id);
        return;
      }
      next.onTrack = (event) {
        if (_peer == next &&
            generation == _connectionGeneration &&
            event.streams.isNotEmpty) {
          media = event.streams.first;
          _notify();
        }
      };
      next.onConnectionState = (connection) {
        if (_peer != next || generation != _connectionGeneration) return;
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
      _videoWatchdog?.cancel();
      if (_peer == next && generation == _connectionGeneration) {
        if (videoDiagnosticsEnabled) {
          _videoDiagnostics = VideoDiagnostics(next.getStats, outbound: false);
        }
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

  void _stopVideoDiagnostics() {
    _videoDiagnostics?.dispose();
    _videoDiagnostics = null;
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
    _stopVideoDiagnostics();
    state = ReceiverState.reconnecting;
    message = transport == LinkTransport.usb
        ? 'Reconnect the USB cable.'
        : 'Reconnecting…';
    _notify();
    final deadline = DateTime.now().add(
      leaseWindow - const Duration(seconds: 5),
    );
    while (generation == _connectionGeneration &&
        DateTime.now().isBefore(deadline)) {
      try {
        final endpoint = selected;
        if (endpoint == null ||
            endpoint.host.pin != host.host.pin ||
            endpoint.host.transport != host.host.transport) {
          return;
        }
        await _negotiate(endpoint, id, generation, resume: true);
        if (endpoint.host.transport == LinkTransport.usb &&
            generation == _connectionGeneration) {
          // Signaling can succeed just before the cable drops again.
          await _waitForUsbVideo(generation, deadline);
        }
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
    if (generation == _connectionGeneration) {
      _fail(
        transport == LinkTransport.usb
            ? 'USB connection lost.'
            : 'Connection lost.',
      );
    }
  }

  Future<void> _waitForUsbVideo(int generation, DateTime deadline) async {
    if (state == ReceiverState.connected) return;
    final ready = Completer<void>();
    void check() {
      if (!ready.isCompleted &&
          (state == ReceiverState.connected ||
              generation != _connectionGeneration)) {
        ready.complete();
      }
    }

    final remaining = deadline.difference(DateTime.now());
    const attempt = Duration(seconds: 8);
    addListener(check);
    try {
      await ready.future.timeout(remaining < attempt ? remaining : attempt);
    } finally {
      removeListener(check);
    }
  }

  void _fail(String reason) {
    _connectionGeneration++;
    _heartbeat?.cancel();
    _videoWatchdog?.cancel();
    _stopVideoDiagnostics();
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

  Future<void> disconnect() => _endConnection(ReceiverState.idle);

  Future<void> _endConnection(ReceiverState nextState) {
    _connectionGeneration++;
    _heartbeat?.cancel();
    _videoWatchdog?.cancel();
    _stopVideoDiagnostics();
    final id = _session;
    final host = selected;
    final peer = _peer;
    _session = null;
    _peer = null;
    media = null;
    state = nextState;
    message = null;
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
    _pairGeneration++;
    unawaited(disconnect().catchError((Object _) {}));
    super.dispose();
  }
}
