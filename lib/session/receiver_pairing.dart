import 'local_link.dart';
import 'paired_host.dart';

class PairingCodeException extends LinkException {
  const PairingCodeException(super.message, [super.status]);
}

class ReceiverPairing {
  LocalClient? _client;

  Future<PairedHost?> request(PairInvite invite, String deviceName) async {
    final client = LocalClient(invite.host);
    _client = client;
    try {
      final start = await client
          .post('/pair/start', {'code': invite.code, 'name': deviceName})
          .onError<LinkException>((failure, stack) {
            if (failure.status == 403) {
              throw PairingCodeException(failure.message, failure.status);
            }
            Error.throwWithStackTrace(failure, stack);
          });
      final request = field(start, 'request');
      final deadline = DateTime.now().add(const Duration(minutes: 3));
      while (_client == client && DateTime.now().isBefore(deadline)) {
        final response = await client
            .post('/pair/status', {'request': request})
            .onError<LinkException>((failure, stack) {
              if (failure.status == 404) {
                throw PairingCodeException(failure.message, failure.status);
              }
              Error.throwWithStackTrace(failure, stack);
            });
        if (_client != client) return null;
        if (response['approved'] == true) {
          final pin = client.verifiedPin;
          if (pin == null) {
            throw const LinkException('Could not verify the computer.');
          }
          final endpoint = HostAddress(
            invite.host.address,
            pin,
            transport: invite.host.transport,
          );
          return PairedHost(
            endpoint,
            field(response, 'name'),
            field(response, 'token'),
          );
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (_client != client) return null;
      throw const PairingCodeException('Pairing expired. Scan a new code.');
    } finally {
      if (_client == client) {
        _client = null;
        client.close();
      }
    }
  }

  void cancel() {
    final client = _client;
    _client = null;
    client?.close();
  }
}
