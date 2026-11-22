import 'dart:collection';

import 'local_link.dart';
import 'paired_host.dart';

class ReceiverSavedHosts {
  ReceiverSavedHosts(this.store);

  final LocalStore store;
  final _known = <String, PairedHost>{};
  late final Map<String, PairedHost> known = UnmodifiableMapView(_known);
  Map<String, DiscoveredHost> _nearby = {};
  List<DiscoveredHost>? _unpairedNearby;
  Future<void> _write = Future.value();

  DiscoveredHost? discovered(String pin) => _nearby[pin];

  List<DiscoveredHost> get unpairedNearby =>
      _unpairedNearby ??= List.unmodifiable(
        _nearby.values.where((device) => !_known.containsKey(device.host.pin)),
      );

  void remember(PairedHost host) {
    final pin = host.host.pin;
    if (_known[pin] == null && _nearby.containsKey(pin)) _unpairedNearby = null;
    _known[pin] = host;
  }

  PairedHost rememberPairing(PairedHost approved) {
    final endpoint = approved.host;
    final previous = _known[endpoint.pin];
    final alternate = previous?.addressFor(
      endpoint.transport == LinkTransport.usb
          ? LinkTransport.lan
          : LinkTransport.usb,
    );
    final host = PairedHost(
      endpoint,
      approved.name,
      approved.token,
      alternate: alternate,
      nickname: previous?.nickname,
    );
    remember(host);
    return host;
  }

  void remove(String pin) {
    if (_known.remove(pin) != null && _nearby.containsKey(pin)) {
      _unpairedNearby = null;
    }
  }

  Future<void> load() async {
    final stored = await store.read('hosts');
    for (final data in stored.values) {
      final host = PairedHost.fromJson(data as Json);
      remember(host);
    }
  }

  bool updateDiscovery(
    Iterable<DiscoveredHost> found,
    void Function(PairedHost, PairedHost) onUpdated,
  ) {
    _nearby = {for (final device in found) device.host.pin: device};
    _unpairedNearby = null;
    var changed = false;
    for (final device in _nearby.values) {
      final saved = _known[device.host.pin];
      if (saved != null &&
          saved.addressFor(LinkTransport.lan)?.address != device.host.address) {
        final updated = saved.withAddress(device.host);
        remember(updated);
        onUpdated(saved, updated);
        changed = true;
      }
    }
    return changed;
  }

  Future<void> setNickname(String pin, String value) => _enqueueWrite(() async {
    final current = _known[pin];
    if (current == null) {
      throw const LinkException('Computer is no longer paired.');
    }
    final updated = current.withNickname(value);
    if (updated.nickname == current.nickname) return;

    try {
      await _writeHosts(replacement: updated);
    } catch (_) {
      throw const LinkException('Could not save the nickname.');
    }

    // Discovery may refresh the address while the write is in flight.
    if (_known[pin] case final latest?) {
      remember(latest.withNickname(updated.nickname));
    }
  });

  Future<void> save() => _enqueueWrite(() => _writeHosts());

  Future<void> _enqueueWrite(Future<void> Function() write) {
    return _write = _write.catchError((Object _) {}).then((_) => write());
  }

  Future<void> _writeHosts({PairedHost? replacement}) => store.write('hosts', {
    for (final entry in _known.entries)
      entry.key:
          (replacement != null && replacement.host.pin == entry.key
                  ? replacement
                  : entry.value)
              .toJson(),
  });
}
