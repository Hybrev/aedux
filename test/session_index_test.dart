import 'dart:io';

import 'package:aedux/session/host_pairing.dart';
import 'package:aedux/session/local_link.dart';
import 'package:aedux/session/paired_host.dart';
import 'package:aedux/session/receiver_saved_hosts.dart';
import 'package:flutter_test/flutter_test.dart';

class _FailingStore extends LocalStore {
  _FailingStore(super.directory);

  bool failWrite = false;

  @override
  Future<void> write(String name, Json json) async {
    if (failWrite) throw const FileSystemException('Test write failure');
    await super.write(name, json);
  }
}

void main() {
  test(
    'A saved LAN host keeps its identity and token when USB is added',
    () async {
      final directory = await Directory.systemTemp.createTemp('aedux-hosts-');
      addTearDown(() => directory.delete(recursive: true));
      final store = _FailingStore(directory);
      final pin = 'a' * 64;
      await store.write('hosts', {
        pin: {
          'address': '192.0.2.1',
          'pin': pin,
          'name': 'Host',
          'token': 'saved-token',
        },
      });

      final hosts = ReceiverSavedHosts(store);
      await hosts.load();
      final host = hosts.known[pin]!;
      expect(host.host.transport, LinkTransport.lan);
      expect(host.displayName, 'Host');
      await hosts.setNickname(pin, '  Studio  ');
      hosts.remember(
        hosts.known[pin]!.withAddress(
          HostAddress('192.168.42.1', pin, transport: LinkTransport.usb),
          prefer: true,
        ),
      );
      await hosts.save();

      final reopened = ReceiverSavedHosts(store);
      await reopened.load();
      final saved = reopened.known.values.single;
      expect(saved.host.pin, pin);
      expect(saved.token, 'saved-token');
      expect(saved.host.transport, LinkTransport.usb);
      expect(saved.addressFor(LinkTransport.lan)?.address, '192.0.2.1');
      expect(saved.displayName, 'Studio');

      final repaired = reopened.rememberPairing(
        PairedHost(HostAddress('192.0.2.2', pin), 'Updated host', 'new-token'),
      );
      await reopened.save();
      expect(repaired.displayName, 'Studio');
      expect(repaired.addressFor(LinkTransport.usb)?.address, '192.168.42.1');
      expect(repaired.token, 'new-token');

      store.failWrite = true;
      await expectLater(
        reopened.setNickname(pin, 'Desk'),
        throwsA(isA<LinkException>()),
      );
      expect(reopened.known[pin], same(repaired));
      store.failWrite = false;
      await reopened.setNickname(pin, '  ');

      final cleared = ReceiverSavedHosts(store);
      await cleared.load();
      expect(cleared.known[pin]?.displayName, 'Updated host');
      expect(cleared.known[pin]?.nickname, isNull);
      expect(cleared.known[pin]?.token, 'new-token');
    },
  );

  for (final count in [10, 100, 1000]) {
    test('Pairing lookup and expiry with $count live requests', () {
      final now = DateTime.utc(2026);
      final deadline = now.add(const Duration(minutes: 3));
      final results = CompletedPairings();
      final current = [
        for (var index = 0; index < count; index++)
          PairRequest('$index', deadline.add(Duration(seconds: index))),
      ];
      final expired = PairRequest('Expired', now);
      for (final item in current.reversed) {
        results.add(item);
      }
      results.add(expired);
      results.add(PairRequest('Also expired', now, LinkTransport.usb));

      final after = now.add(const Duration(seconds: 1));
      expect(results.find(expired.id, now), same(expired));
      expect(results.find(expired.id, after), isNull);
      expect(results.expire(after), 2);
      expect(results.expire(after), 0);
      for (final item in current) {
        expect(results.find(item.id, after), same(item));
      }
      expect(results.expire(deadline), 0);
      expect(results.expire(deadline.add(const Duration(seconds: 1))), 1);
      expect(results.expire(deadline.add(Duration(seconds: count))), count - 1);
    });

    test('Discovery indexes $count hosts and reuses the filtered list', () {
      final hosts = ReceiverSavedHosts(LocalStore(Directory.systemTemp));
      final devices = List.generate(count, (index) {
        final pin = index.toRadixString(16).padLeft(64, '0');
        return DiscoveredHost(HostAddress('192.0.2.1', pin), 'Host $index');
      });
      var scans = 0;
      expect(
        hosts.updateDiscovery(
          devices.map((device) {
            scans++;
            return device;
          }),
          (_, _) => fail('No saved host to update'),
        ),
        isFalse,
      );

      final initial = hosts.unpairedNearby;
      for (final device in devices) {
        expect(hosts.discovered(device.host.pin), same(device));
        expect(hosts.unpairedNearby, same(initial));
      }
      expect(scans, count);

      final device = devices.last;
      final saved = PairedHost(device.host, device.name, 'test-token');
      hosts.remember(saved);
      final filtered = hosts.unpairedNearby;
      expect(filtered, devices.take(count - 1));
      hosts.remember(saved);
      expect(hosts.unpairedNearby, same(filtered));
      hosts.remove(device.host.pin);
      expect(hosts.unpairedNearby, devices);
    });
  }
}
