import 'local_link.dart';

typedef ConnectionPrompt = ({
  String id,
  String name,
  LinkTransport transport,
  bool generateQr,
});

enum _Stage { qrRequested, qrReady, approval, approved }

class _Connection {
  _Connection(this.id, this.name, this.transport, this.stage, this.expires);

  final String id;
  final String name;
  final LinkTransport transport;
  _Stage stage;
  DateTime expires;
  String? token;
  String? owner;
}

class HostConnections {
  HostConnections(this.pin, this.name, this._now, this._notify);

  final String pin;
  final String name;
  final DateTime Function() _now;
  final void Function() _notify;
  _Connection? _pending;
  ({String secret, LinkTransport transport, DateTime expires})? _invite;
  final _finished =
      <String, ({LinkTransport transport, DateTime expires, bool declined})>{};

  String? message;

  bool get pending => _pending != null;
  LinkTransport? get inviteTransport => _invite?.transport;

  ConnectionPrompt? get prompt {
    final request = _pending;
    if (request == null ||
        (request.stage != _Stage.qrRequested &&
            request.stage != _Stage.approval)) {
      return null;
    }
    return (
      id: request.id,
      name: request.name,
      transport: request.transport,
      generateQr: request.stage == _Stage.qrRequested,
    );
  }

  void issue(LinkTransport transport) {
    if (_pending != null) return;
    _issue(transport);
  }

  void _issue(LinkTransport transport) {
    message = null;
    _invite = (
      secret: randomToken(),
      transport: transport,
      expires: _now().add(connectionWindow),
    );
    _notify();
  }

  ConnectionInvite? invite(String? address, LinkTransport transport) {
    final current = _invite;
    if (address == null || current == null || current.transport != transport) {
      return null;
    }
    return ConnectionInvite(
      HostAddress(address, pin, transport: transport),
      current.secret,
    );
  }

  void closeInvite(LinkTransport transport) {
    if (_invite?.transport != transport) return;
    _invite = null;
    if (_pending case final request? when request.stage == _Stage.qrReady) {
      _rememberFinished(request);
      _pending = null;
    }
    _notify();
  }

  void decide(ConnectionPrompt decision, bool approved) {
    expire();
    final request = _pending;
    if (request == null || prompt != decision) return;
    if (!approved) {
      _rememberFinished(request, declined: true);
      _pending = null;
      message = 'Connection request declined.';
      _notify();
      return;
    }
    request.expires = _now().add(connectionWindow);
    if (decision.generateQr) {
      request.stage = _Stage.qrReady;
      _issue(request.transport);
    } else {
      final token = request.token = randomToken();
      request.owner = tokenDigest(token);
      request.stage = _Stage.approved;
      _notify();
    }
  }

  Json requestQr(Json data, LinkTransport transport) {
    if (transport != LinkTransport.lan) {
      throw const LinkException(
        'Scan the USB connection QR on the computer.',
        403,
      );
    }
    final id = _id(data);
    final current = _pending;
    if (current?.id == id && current?.stage == _Stage.qrRequested) return {};
    if (current != null) throw _busy;
    _checkFinished(id, transport);
    message = null;
    _pending = _Connection(
      id,
      _receiverName(data),
      transport,
      _Stage.qrRequested,
      _now().add(connectionWindow),
    );
    _notify();
    return {};
  }

  Json requestExtend(Json data, LinkTransport transport) {
    final id = _id(data);
    final secret = field(data, 'invite', maxLength: 64);
    if (data['operation'] != 'extend') {
      throw const LinkException('Unsupported display operation.');
    }
    final current = _pending;
    if (current != null &&
        (current.id != id ||
            current.transport != transport ||
            current.stage != _Stage.qrReady)) {
      throw _busy;
    }
    final invite = _invite;
    if (invite == null ||
        invite.transport != transport ||
        !sameSecret(invite.secret, secret)) {
      throw const LinkException(
        'This QR is invalid or expired. Scan a new QR.',
        403,
      );
    }
    _checkFinished(id, transport);
    message = null;
    _pending = _Connection(
      id,
      current?.name ?? _receiverName(data),
      transport,
      _Stage.approval,
      _now().add(connectionWindow),
    );
    _invite = null;
    _notify();
    return {};
  }

  Json status(Json data, LinkTransport transport) {
    final id = _id(data);
    _checkFinished(id, transport);
    final current = _pending;
    if (current == null || current.id != id || current.transport != transport) {
      throw const LinkException(
        'The connection request expired. Start again.',
        410,
      );
    }
    return switch (current.stage) {
      _Stage.qrRequested || _Stage.approval => {'state': 'waiting'},
      _Stage.qrReady => {'state': 'qrReady'},
      _Stage.approved => {
        'state': 'approved',
        'name': name,
        'token': current.token,
      },
    };
  }

  ({String id, String owner})? cancel(Json data, LinkTransport transport) {
    final id = _id(data);
    final current = _pending;
    if (current == null || current.id != id || current.transport != transport) {
      return null;
    }
    if (current.stage == _Stage.qrReady) _invite = null;
    _rememberFinished(current);
    _pending = null;
    message = 'Connection request canceled.';
    _notify();
    final owner = current.owner;
    return owner == null ? null : (id: id, owner: owner);
  }

  String? authorize(String id, String owner, LinkTransport transport) {
    final request = _pending;
    if (request == null ||
        request.stage != _Stage.approved ||
        !_now().isBefore(request.expires) ||
        request.transport != transport ||
        !sameSecret(request.id, id) ||
        !sameSecret(request.owner!, owner)) {
      return null;
    }
    return request.name;
  }

  void complete(String id, String owner, LinkTransport transport) {
    if (authorize(id, owner, transport) != null) {
      _rememberFinished(_pending!);
      _pending = null;
      _notify();
    }
  }

  void expire() {
    final now = _now();
    final inviteExpiry = _invite?.expires;
    final requestExpiry = _pending?.expires;
    var changed = false;
    if (inviteExpiry != null && !now.isBefore(inviteExpiry)) {
      _invite = null;
      message = 'Connection QR expired.';
      changed = true;
    }
    if (requestExpiry != null && !now.isBefore(requestExpiry)) {
      if (_pending!.stage == _Stage.qrReady) _invite = null;
      _rememberFinished(_pending!);
      _pending = null;
      message = 'Connection request expired.';
      changed = true;
    }
    _finished.removeWhere((_, result) => !now.isBefore(result.expires));
    if (changed) _notify();
  }

  void clear() {
    _invite = null;
    _pending = null;
    _finished.clear();
  }

  void _rememberFinished(_Connection request, {bool declined = false}) {
    if (_finished.length == 16) _finished.remove(_finished.keys.first);
    _finished[request.id] = (
      transport: request.transport,
      expires: _now().add(connectionWindow),
      declined: declined,
    );
  }

  void _checkFinished(String id, LinkTransport transport) {
    final result = _finished[id];
    if (result == null || result.transport != transport) return;
    if (result.declined) {
      throw const LinkException('The computer declined the request.', 403);
    }
    throw const LinkException(
      'The connection request ended. Start again.',
      410,
    );
  }

  String _id(Json data) {
    final id = field(data, 'session', maxLength: 64);
    if (!isConnectionSecret(id)) {
      throw const LinkException('Invalid connection request.');
    }
    return id;
  }

  String _receiverName(Json data) {
    final value = field(data, 'name', maxLength: 80).trim();
    if (value.isEmpty) throw const LinkException('Invalid phone name.');
    return value;
  }
}

const _busy = LinkException(
  'Another phone is connecting. Try again shortly.',
  409,
);
