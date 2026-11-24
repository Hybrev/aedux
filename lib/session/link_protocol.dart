import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

const linkPort = 42617;
const discoveryPort = 42618;
const usbLinkPort = 42619;

enum LinkTransport {
  lan('Wi-Fi', linkPort),
  usb('USB', usbLinkPort);

  const LinkTransport(this.label, this.port);
  final String label;
  final int port;
}

const leaseWindow = Duration(seconds: 45);
const _maxMessageBytes = 256 * 1024;
final _random = Random.secure();

typedef Json = Map<String, dynamic>;

class LinkException implements Exception {
  const LinkException(this.message, [this.status = HttpStatus.badRequest]);

  final String message;
  final int status;

  @override
  String toString() => message;
}

const connectionWindow = Duration(minutes: 3);
final _connectionSecret = RegExp(r'^[A-Za-z0-9_-]{43}=$');

bool isConnectionSecret(String value) => _connectionSecret.hasMatch(value);

String randomToken() =>
    base64Url.encode(List.generate(32, (_) => _random.nextInt(256)));

String digest(List<int> bytes) => sha256.convert(bytes).toString();
String tokenDigest(String token) => digest(utf8.encode(token));

bool sameSecret(String first, String second) {
  if (first.length != second.length) return false;
  var difference = 0;
  for (var index = 0; index < first.length; index++) {
    difference |= first.codeUnitAt(index) ^ second.codeUnitAt(index);
  }
  return difference == 0;
}

String field(Json json, String name, {int maxLength = 256}) {
  final value = json[name];
  if (value is! String || value.isEmpty || value.length > maxLength) {
    throw const LinkException('Invalid connection details.');
  }
  return value;
}

Future<Json> readJson(Stream<List<int>> stream) async {
  final bytes = <int>[];
  await for (final chunk in stream.timeout(const Duration(seconds: 5))) {
    if (bytes.length + chunk.length > _maxMessageBytes) {
      throw const LinkException('Connection message is too large.');
    }
    bytes.addAll(chunk);
  }
  try {
    final value = jsonDecode(utf8.decode(bytes));
    if (value is Json) return value;
  } on FormatException {
    // Report malformed requests uniformly.
  }
  throw const LinkException('Invalid connection message.');
}

class HostAddress {
  HostAddress(this.address, this.pin, {this.transport = LinkTransport.lan}) {
    if (!isSupportedAddress(address) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(pin)) {
      throw const LinkException('Invalid computer address or fingerprint.');
    }
  }

  final String address;
  final String pin;
  final LinkTransport transport;

  static bool isSupportedAddress(String address) =>
      InternetAddress.tryParse(address)?.type == InternetAddressType.IPv4;
}

class ConnectionInvite {
  ConnectionInvite(this.host, this.secret) {
    if (!isConnectionSecret(secret)) {
      throw const LinkException(
        'Scan the connection QR shown on the computer.',
      );
    }
  }

  final HostAddress host;
  final String secret;

  String get qr => Uri(
    scheme: 'aedux',
    host: host.address,
    path: '/connect',
    queryParameters: {
      'fingerprint': host.pin,
      'invite': secret,
      if (host.transport == LinkTransport.usb) 'transport': 'usb',
    },
  ).toString();

  factory ConnectionInvite.fromQr(String raw) {
    const invalid = LinkException(
      'Scan the connection QR shown on the computer.',
    );
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        uri.scheme != 'aedux' ||
        uri.path != '/connect' ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty) {
      throw invalid;
    }
    final Map<String, String> parameters;
    try {
      parameters = uri.queryParameters;
    } on FormatException {
      throw invalid;
    }
    final transport = parameters['transport'];
    if (transport != null && transport != 'usb') throw invalid;
    return ConnectionInvite(
      HostAddress(
        uri.host,
        parameters['fingerprint'] ?? '',
        transport: transport == 'usb' ? LinkTransport.usb : LinkTransport.lan,
      ),
      parameters['invite'] ?? '',
    );
  }
}
