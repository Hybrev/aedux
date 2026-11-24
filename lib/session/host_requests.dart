import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'host_connections.dart';
import 'local_link.dart';

class HostRequests {
  HostRequests(
    this.connections,
    this.expire,
    this.requireAvailable,
    this.cancelPending,
    this.session,
  );

  final HostConnections connections;
  final void Function() expire;
  final Future<void> Function(LinkTransport) requireAvailable;
  final Future<void> Function(String, String, LinkTransport) cancelPending;
  final Future<Json> Function(
    String path,
    Json data,
    String owner,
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
    switch (path) {
      case '/connection/qr':
        await requireAvailable(transport);
        expire();
        return connections.requestQr(data, transport);
      case '/connection/request':
        await requireAvailable(transport);
        expire();
        return connections.requestExtend(data, transport);
      case '/connection/status':
        return connections.status(data, transport);
      case '/connection/cancel':
        if (connections.cancel(data, transport) case final request?) {
          await cancelPending(request.id, request.owner, transport);
        }
        return {};
      case '/session/prepare':
      case '/session/start':
      case '/session/keepalive':
      case '/session/end':
        if (authorization == null || !authorization.startsWith('Bearer ')) {
          throw const LinkException('Get approval on the computer first.', 401);
        }
        return session(
          path,
          data,
          tokenDigest(authorization.substring(7)),
          transport,
        );
      default:
        throw const LinkException(
          'Unknown request. Update Aedux on both devices.',
          404,
        );
    }
  }
}
