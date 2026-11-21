import 'dart:io';

import 'package:aedux/session/host_pairing.dart';
import 'package:aedux/session/local_link.dart';
import 'package:aedux/session/paired_host.dart';
import 'package:aedux/session/receiver_saved_hosts.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
