import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'host_pairing.dart';
import 'local_link.dart';

class HostRequests {
  HostRequests(this.pairing, this.expire, this.capabilities, this.session);

  final HostPairing pairing;
  final void Function() expire;
  final Future<Json> Function() capabilities;
  final Future<Json> Function(
    String path,
    Json data,
    String owner,
    String device,
    LinkTransport transport,
  )
  session;

  Future<void> handle(HttpRequest request, LinkTransport transport) async {
    final response = request.response;
    response.headers.contentType = ContentType.json;
    try {
      if (request.method != 'POST') {
        throw const LinkException('Unknown request.', 404);
      }
      final data = await readJson(request);
      final result = await _dispatch(
        request.uri.path,
        data,
        request.headers.value(HttpHeaders.authorizationHeader),
        transport,
      );
      response.write(jsonEncode(result));
    } on LinkException catch (failure) {
      response.statusCode = failure.status;
      response.write(jsonEncode({'message': failure.message}));
    } catch (failure, stack) {
      if (kDebugMode) {
        debugPrint('Local request failed (${failure.runtimeType}).');
        debugPrintStack(stackTrace: stack);
      }
      response.statusCode = HttpStatus.internalServerError;
      response.write(
        jsonEncode({'message': 'The computer could not complete the request.'}),
      );
    } finally {
      try {
        await response.close();
      } on IOException {
        // A disconnected client will retry or let the lease expire.
      }
    }
  }

  Future<Json> _dispatch(
    String path,
    Json data,
    String? authorization,
    LinkTransport transport,
  ) async {
    expire();
    if (path == '/pair/start') return pairing.startRequest(data, transport);
    if (path == '/pair/status') return pairing.requestStatus(data, transport);

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      throw const LinkException('Pair this phone first.', 401);
    }
    final owner = tokenDigest(authorization.substring(7));
    final device = pairing.paired[owner];
    if (device == null) {
      throw const LinkException('Pair this phone again.', 401);
    }
    if (path == '/capabilities') return capabilities();
    return session(path, data, owner, device, transport);
  }
}
