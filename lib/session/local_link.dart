import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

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
const _probe = 'aedux-discover/1';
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
    if (InternetAddress.tryParse(address)?.type != InternetAddressType.IPv4 ||
        !RegExp(r'^(?:[a-f0-9]{16}|[a-f0-9]{64})$').hasMatch(pin)) {
      throw const LinkException('Check the computer address and pairing code.');
    }
  }

  final String address;
  final String pin;
  final LinkTransport transport;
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

class LocalStore {
  LocalStore(this.directory);

  final Directory directory;

  static Future<LocalStore> open() async {
    final appDirectory = await getApplicationSupportDirectory();
    final directory = Directory(
      '${appDirectory.path}${Platform.pathSeparator}local-link',
    );
    await directory.create(recursive: true);
    return LocalStore(directory);
  }

  File _file(String name) =>
      File('${directory.path}${Platform.pathSeparator}$name.json');

  Future<Json> read(String name) async {
    final file = _file(name);
    if (!await file.exists()) return {};
    return jsonDecode(await file.readAsString()) as Json;
  }

  Future<void> write(String name, Json json) async {
    final file = _file(name);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(json), flush: true);
    await temporary.rename(file.path);
  }
}

class HostIdentity {
  HostIdentity._(this.pin, this.context);

  final String pin;
  final SecurityContext context;

  static Future<HostIdentity> load(LocalStore store) async {
    var data = await store.read('identity');
    if (data.isEmpty) {
      data = await Isolate.run(() {
        final keys = CryptoUtils.generateRSAKeyPair(keySize: 2048);
        final privateKey = keys.privateKey as RSAPrivateKey;
        final csr = X509Utils.generateRsaCsrPem(
          {'CN': 'Aedux local host'},
          privateKey,
          keys.publicKey as RSAPublicKey,
        );
        return {
          'key': CryptoUtils.encodeRSAPrivateKeyToPem(privateKey),
          'certificate': X509Utils.generateSelfSignedCertificate(
            privateKey,
            csr,
            3650,
          ),
        };
      });
      await store.write('identity', data);
    }

    final certificate = field(data, 'certificate', maxLength: 8192);
    final key = field(data, 'key', maxLength: 8192);
    final der = base64.decode(
      certificate.replaceAll(RegExp(r'-----[^-]+-----|\s+'), ''),
    );
    return HostIdentity._(
      digest(der),
      SecurityContext()
        ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2
        ..useCertificateChainBytes(utf8.encode(certificate))
        ..usePrivateKeyBytes(utf8.encode(key)),
    );
  }
}

class LocalClient {
  LocalClient(this.host, {int? port}) : port = port ?? host.transport.port {
    _client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..connectionTimeout = const Duration(seconds: 4)
      ..findProxy = ((_) => 'DIRECT')
      ..badCertificateCallback = (certificate, address, port) {
        final fingerprint = digest(certificate.der);
        final now = DateTime.now();
        if (!sameSecret(fingerprint.substring(0, host.pin.length), host.pin) ||
            now.isBefore(certificate.startValidity) ||
            now.isAfter(certificate.endValidity)) {
          return false;
        }
        verifiedPin = fingerprint;
        return true;
      };
  }

  final HostAddress host;
  final int port;
  late final HttpClient _client;
  String? verifiedPin;

  Future<Json> post(
    String path,
    Json data, {
    String? token,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    try {
      final request = await _client.postUrl(
        Uri(scheme: 'https', host: host.address, port: port, path: path),
      );
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      if (token != null) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      request.write(jsonEncode(data));
      final response = await request.close().timeout(timeout);
      final result = await readJson(response);
      if (response.statusCode != HttpStatus.ok) {
        throw LinkException(field(result, 'message'), response.statusCode);
      }
      return result;
    } on HandshakeException {
      throw const LinkException(
        'Could not verify the computer. Check the pairing code.',
      );
    } on SocketException {
      throw LinkException(
        'Could not reach the computer over ${host.transport.label}.',
        503,
      );
    } on TimeoutException {
      throw const LinkException('The computer did not respond in time.', 503);
    } on HttpException {
      throw const LinkException(
        'The connection to the computer was interrupted.',
        503,
      );
    }
  }

  void close() => _client.close(force: true);
}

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
