import 'dart:convert';
import 'dart:io';

import 'link_protocol.dart';

const _probe = 'aedux-discover/2';

class DiscoveredHost {
  const DiscoveredHost(this.host, this.name, {this.extendReady});
  final HostAddress host;
  final String name;
  final bool? extendReady;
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

  static Future<RawDatagramSocket> advertise(
    String name,
    String pin, {
    bool Function()? extendReady,
  }) async {
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      discoveryPort,
      reuseAddress: false,
    );
    List<int> encodeReply(bool? ready) => utf8.encode(
      jsonEncode({
        'service': _probe,
        'name': name,
        'pin': pin,
        'extendReady': ?ready,
      }),
    );
    var lastReady = extendReady?.call();
    var reply = encodeReply(lastReady);
    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final packet = socket.receive();
      if (packet != null &&
          packet.data.length == _probe.length &&
          ascii.decode(packet.data, allowInvalid: true) == _probe) {
        final ready = extendReady?.call();
        if (ready != lastReady) {
          lastReady = ready;
          reply = encodeReply(ready);
        }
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
            extendReady: message['extendReady'] is bool
                ? message['extendReady'] as bool
                : null,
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
