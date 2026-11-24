import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../platform/receiver_device_name.dart';
import 'display_size.dart';
import 'local_link.dart';
import 'paired_host.dart';
import 'receiver_pairing.dart';
import 'receiver_performance.dart';
import 'receiver_saved_hosts.dart';
import 'receiver_session.dart';

export 'paired_host.dart' show PairedHost;
export 'receiver_pairing.dart' show PairingCodeException;
export 'receiver_session.dart' show ReceiverState;

typedef PairingOutcome = ({bool approved, LinkException? failure});

class ReceiverController extends ChangeNotifier {
  ReceiverController(this.store, {ReceiverSavedHosts? hosts})
    : _hosts = hosts ?? ReceiverSavedHosts(store);

  final LocalStore store;
  final ReceiverSavedHosts _hosts;
  final _pairing = ReceiverPairing();
  late final _session = ReceiverSession(() => selected, () => mode)
    ..addListener(_notify);

  Map<String, PairedHost> get known => _hosts.known;
  List<DiscoveredHost> get unpairedNearby => _hosts.unpairedNearby;
  DiscoveredHost? discovered(String pin) => _hosts.discovered(pin);
  PairedHost? selected;
  bool searching = false;
  bool pairing = false;
  bool canExtend = false;
  DisplayMode mode = DisplayMode.mirror;
  ReceiverState get state => _session.state;
  set state(ReceiverState value) => _session.state = value;
  MediaStream? get media => _session.media;
  ValueListenable<ReceiverPerformance> get performance => _session.performance;
  String? get message => _session.message;
  set message(String? value) => _session.message = value;
  int _pairGeneration = 0;
  int _selectionGeneration = 0;
  bool _closed = false;

  bool get viewing => _session.viewing;
  LinkTransport get transport => selected?.host.transport ?? LinkTransport.lan;

  void _notify() {
    if (!_closed) notifyListeners();
  }

  Future<void> initialize() async {
    try {
      await _hosts.load();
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
      final found = await LocalDiscovery.scan();
      if (_closed) return;
      final changed = _hosts.updateDiscovery(found, (saved, updated) {
        if (!viewing && selected == saved) selected = updated;
      });
      if (changed) await _hosts.save();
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
    _hosts.remember(updated);
    await select(updated);
    try {
      await _hosts.save();
    } catch (_) {
      message = 'Could not save the connection preference.';
      _notify();
    }
  }

  Future<void> updateUsbAddress(String address) async {
    final host = selected;
    final generation = _session.generation;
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
        generation != _session.generation ||
        selected?.host.pin != host.host.pin) {
      return;
    }
    final updated = (_hosts.known[host.host.pin] ?? host).withAddress(endpoint);
    _hosts.remember(updated);
    selected = updated;
    _session.updateUsbEndpoint(updated);
    _notify();
    try {
      await _hosts.save();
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

  Future<PairingOutcome> pair(
    PairInvite invite, {
    bool showFailure = true,
  }) async {
    const cancelled = (approved: false, failure: null);
    if (pairing) return cancelled;
    final generation = ++_pairGeneration;
    pairing = true;
    message = null;
    _notify();
    try {
      final deviceName = await readReceiverDeviceName();
      if (_closed || generation != _pairGeneration) return cancelled;
      final approved = await _pairing.request(invite, deviceName);
      if (approved == null || _closed || generation != _pairGeneration) {
        return cancelled;
      }
      final host = _hosts.rememberPairing(approved);
      await _hosts.save();
      final saved = known[host.host.pin];
      if (saved != null && !_closed && generation == _pairGeneration) {
        await select(saved);
      }
      if (_closed || generation != _pairGeneration) return cancelled;
      return (approved: true, failure: null);
    } catch (failure) {
      if (_closed || generation != _pairGeneration) return cancelled;
      final error = failure is LinkException
          ? failure
          : const LinkException('Could not save the pairing.');
      if (showFailure) message = error.message;
      return (approved: false, failure: error);
    } finally {
      if (generation == _pairGeneration) {
        pairing = false;
        _notify();
      }
    }
  }

  void cancelPairing() {
    _pairGeneration++;
    _pairing.cancel();
    pairing = false;
    message = null;
    _notify();
  }

  Future<void> setNickname(String pin, String nickname) async {
    await _hosts.setNickname(pin, nickname);
    if (selected?.host.pin == pin) selected = known[pin];
    _notify();
  }

  Future<void> forget(PairedHost host) async {
    _hosts.remove(host.host.pin);
    if (selected?.host.pin == host.host.pin) {
      _selectionGeneration++;
      selected = null;
      canExtend = false;
      mode = DisplayMode.mirror;
    }
    try {
      await _hosts.save();
    } catch (_) {
      _hosts.remember(host);
      message = 'Could not remove this computer.';
    }
    _notify();
  }

  Future<void> connect({DisplaySize? Function()? readDisplaySize}) =>
      _session.connect(readDisplaySize: readDisplaySize);
  Future<void> recover() => _session.recover();
  void videoStarted() => _session.videoStarted();
  void setPerformanceHudEnabled(bool enabled) =>
      _session.setPerformanceHudEnabled(enabled);
  Future<void> disconnect() => _session.disconnect();

  @override
  void dispose() {
    _closed = true;
    _pairGeneration++;
    _pairing.cancel();
    _session.removeListener(_notify);
    _session.dispose();
    super.dispose();
  }
}
