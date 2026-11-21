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

  Future<void> save() {
    final next = _write
        .catchError((Object _) {})
        .then(
          (_) => store.write('hosts', {
            for (final entry in _known.entries) entry.key: entry.value.toJson(),
          }),
        );
    return _write = next;
  }
}
