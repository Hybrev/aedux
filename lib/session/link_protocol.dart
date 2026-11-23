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

enum DisplayMode { mirror, extend }

String randomToken() =>
    base64Url.encode(List.generate(32, (_) => _random.nextInt(256)));

String newPairCode() => _random.nextInt(1000000).toString().padLeft(6, '0');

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
        !RegExp(r'^(?:[a-f0-9]{16}|[a-f0-9]{64})$').hasMatch(pin)) {
      throw const LinkException('Check the computer address and pairing code.');
    }
  }

  final String address;
  final String pin;
  final LinkTransport transport;

  static bool isSupportedAddress(String address) =>
      InternetAddress.tryParse(address)?.type == InternetAddressType.IPv4;
}

class PairInvite {
  PairInvite(this.host, this.code) {
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      throw const LinkException('Check the pairing code.');
    }
  }

  final HostAddress host;
  final String code;

  String get qr => Uri(
    scheme: 'aedux',
    host: host.address,
    path: '/pair',
    queryParameters: {
      'fingerprint': host.pin,
      'code': code,
      if (host.transport == LinkTransport.usb) 'transport': 'usb',
    },
  ).toString();

  String get manualCode {
    final prefix = host.pin.substring(0, 16).toUpperCase();
    return '${prefix.substring(0, 4)}-${prefix.substring(4, 8)}-'
        '${prefix.substring(8, 12)}-${prefix.substring(12)}-$code';
  }

  factory PairInvite.fromQr(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        uri.scheme != 'aedux' ||
        uri.path != '/pair' ||
        uri.queryParameters['fingerprint']?.length != 64 ||
        (uri.queryParameters['transport'] != null &&
            uri.queryParameters['transport'] != 'usb')) {
      throw const LinkException(
        'Scan the pairing QR code shown on the computer.',
      );
    }
    return PairInvite(
      HostAddress(
        uri.host,
        uri.queryParameters['fingerprint']!,
        transport: uri.queryParameters['transport'] == 'usb'
            ? LinkTransport.usb
            : LinkTransport.lan,
      ),
      uri.queryParameters['code'] ?? '',
    );
  }

  factory PairInvite.fromManual(
    String address,
    String code, {
    LinkTransport transport = LinkTransport.lan,
  }) {
    final compact = code.replaceAll(RegExp(r'[-\s]'), '').toLowerCase();
    if (compact.length != 22) {
      throw const LinkException(
        'Enter the full pairing code shown on the computer.',
      );
    }
    return PairInvite(
      HostAddress(
        address.trim(),
        compact.substring(0, 16),
        transport: transport,
      ),
      compact.substring(16),
    );
  }
}
