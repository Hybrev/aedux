import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'link_protocol.dart';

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
