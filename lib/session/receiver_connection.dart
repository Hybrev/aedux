import 'local_link.dart';

class ApprovedConnection {
  const ApprovedConnection(this.host, this.name, this.token);

  final HostAddress host;
  final String name;
  final String token;
}

class ReceiverConnectionAttempt {
  ReceiverConnectionAttempt(
    this.host,
    this.computer,
    this._openClient, {
    required this.nearby,
  }) : _client = _openClient(host);

  final HostAddress host;
  final String computer;
  final bool nearby;
  final LocalClient Function(HostAddress) _openClient;
  final LocalClient _client;
  final id = randomToken();
  Future<Json>? _submission;
  bool _closed = false;

  Future<Json> request(String? invite, String name) async {
    if (_closed) return {};
    final submission = _submission = _client.post(
      invite == null ? '/connection/qr' : '/connection/request',
      {
        'session': id,
        'name': name,
        if (invite != null) ...{'invite': invite, 'operation': 'extend'},
      },
    );
    try {
      await submission;
    } finally {
      if (identical(_submission, submission)) _submission = null;
    }
    final deadline = DateTime.now().add(connectionWindow);
    while (!_closed && DateTime.now().isBefore(deadline)) {
      final status = await _client.post('/connection/status', {'session': id});
      if (_closed || status['state'] != 'waiting') return status;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (_closed) return {};
    throw const LinkException(
      'The connection request expired. Start again.',
      410,
    );
  }

  void close() {
    _closed = true;
    _client.close();
  }

  Future<void> cancel() async {
    if (_closed) return;
    _closed = true;
    try {
      await _submission;
    } catch (_) {
      // The host can receive a request even when its response is lost.
    } finally {
      _client.close();
    }
    final client = _openClient(host);
    try {
      await client.post('/connection/cancel', {
        'session': id,
      }, timeout: const Duration(seconds: 3));
    } on LinkException {
      // The host expires an unreachable request.
    } finally {
      client.close();
    }
  }
}
