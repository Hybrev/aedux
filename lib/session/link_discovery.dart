import 'dart:convert';
import 'dart:io';

import 'link_protocol.dart';

const _probe = 'aedux-discover/2';

class DiscoveredHost {
  const DiscoveredHost(this.host, this.name);
  final HostAddress host;
  final String name;
}

class LocalDiscovery {
  static Future<List<String>> addresses() async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    return {
      for (final interface in interfaces)
        for (final address in interface.addresses) address.address,
    }.toList();
  }

  static Future<RawDatagramSocket> advertise(String name, String pin) async {
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      discoveryPort,
      reuseAddress: false,
    );
    final reply = utf8.encode(
      jsonEncode({'service': _probe, 'name': name, 'pin': pin}),
    );
    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final packet = socket.receive();
      if (packet != null &&
          packet.data.length == _probe.length &&
          ascii.decode(packet.data, allowInvalid: true) == _probe) {
        socket.send(reply, packet.address, packet.port);
      }
    }, onError: (Object error) => socket.close());
    return socket;
  }

  static Future<List<DiscoveredHost>> scan() async {
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    final hosts = <String, DiscoveredHost>{};
    try {
      socket.broadcastEnabled = true;
      socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final packet = socket.receive();
        if (packet == null || packet.data.length > 1024) return;
        try {
          final message = jsonDecode(utf8.decode(packet.data));
          if (message is! Json || message['service'] != _probe) return;
          final pin = field(message, 'pin', maxLength: 64);
          if (pin.length != 64) return;
          final host = HostAddress(packet.address.address, pin);
          hosts[pin] = DiscoveredHost(
            host,
            field(message, 'name', maxLength: 80),
          );
        } on FormatException {
          // Other UDP services may respond on this port.
        } on LinkException {
          // Ignore malformed advertisements.
        }
      }, onError: (Object error) => socket.close());
      socket.send(
        utf8.encode(_probe),
        InternetAddress('255.255.255.255'),
        discoveryPort,
      );
      await Future<void>.delayed(const Duration(milliseconds: 850));
      return hosts.values.toList();
    } finally {
      socket.close();
    }
  }
}
