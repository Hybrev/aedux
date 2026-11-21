import 'local_link.dart';
import 'paired_host.dart';

class ReceiverSavedHosts {
  ReceiverSavedHosts(this.store);

  final LocalStore store;
  final known = <String, PairedHost>{};
  List<DiscoveredHost> nearby = [];
  Future<void> _write = Future.value();

  Future<void> load() async {
    final stored = await store.read('hosts');
    for (final data in stored.values) {
      final host = PairedHost.fromJson(data as Json);
      known[host.host.pin] = host;
    }
  }

  Future<bool> discover(void Function(PairedHost, PairedHost) onUpdated) async {
    nearby = await LocalDiscovery.scan();
    var changed = false;
    for (final device in nearby) {
      final saved = known[device.host.pin];
      if (saved != null &&
          saved.addressFor(LinkTransport.lan)?.address != device.host.address) {
        final updated = saved.withAddress(device.host);
        known[device.host.pin] = updated;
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
            for (final entry in known.entries) entry.key: entry.value.toJson(),
          }),
        );
    return _write = next;
  }
}
