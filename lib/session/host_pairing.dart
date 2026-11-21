import 'dart:collection';

import 'local_link.dart';

const _pairWindow = Duration(minutes: 3);

class PairRequest {
  PairRequest(this.name, this.expires, [this.transport = LinkTransport.lan]);
  final String name;
  final DateTime expires;
  final LinkTransport transport;
  final id = randomToken();
  String? token;
  bool denied = false;
}

class CompletedPairings {
  final _requests = <String, PairRequest>{};
  final _deadlines = SplayTreeMap<DateTime, List<String>>(
    (first, second) => first.compareTo(second),
  );

  void add(PairRequest request) {
    _requests[request.id] = request;
    _deadlines.putIfAbsent(request.expires, () => []).add(request.id);
  }

  PairRequest? find(String id, DateTime now) {
    final request = _requests[id];
    return request == null || request.expires.isBefore(now) ? null : request;
  }

  int expire(DateTime now) {
    var removed = 0;
    for (
      var deadline = _deadlines.firstKey();
      deadline != null && deadline.isBefore(now);
      deadline = _deadlines.firstKey()
    ) {
      final ids = _deadlines.remove(deadline)!;
      for (final id in ids) {
        _requests.remove(id);
      }
      removed += ids.length;
    }
    return removed;
  }
}

class HostPairing {
  HostPairing(
    this.store,
    this.identity,
    this.name,
    this._notify,
    this._saveError,
  );

  final LocalStore store;
  final HostIdentity identity;
  final String name;
  final void Function() _notify;
  final void Function(String) _saveError;
  final paired = <String, String>{};
  PairRequest? pairing;
  final _completedPairs = CompletedPairings();
  bool _approving = false;
  String? code;
  DateTime? _codeExpiry;
  int _attempts = 0;
  LinkTransport _codeTransport = LinkTransport.lan;
  Future<void> _deviceWrite = Future.value();

  Future<void> loadDevices() async {
    final saved = await store.read('devices');
    paired.addAll(saved.cast<String, String>());
  }

  void cancelPending() {
    code = null;
    pairing = null;
    _codeExpiry = null;
  }

  void issue(LinkTransport transport) {
    _codeTransport = transport;
    code = newPairCode();
    _codeExpiry = DateTime.now().add(_pairWindow);
    _attempts = 0;
  }

  PairInvite? invite(
    String? address, {
    LinkTransport transport = LinkTransport.lan,
  }) {
    final currentCode = code;
    if (address == null || currentCode == null || _codeTransport != transport) {
      return null;
    }
    return PairInvite(
      HostAddress(address, identity.pin, transport: transport),
      currentCode,
    );
  }

  Future<void> approve(bool approved) async {
    final request = pairing;
    if (request == null || _approving) return;
    _approving = true;
    try {
      if (!approved) {
        request.denied = true;
      } else {
        final credential = randomToken();
        final hash = tokenDigest(credential);
        paired[hash] = request.name;
        try {
          await saveDevices();
          if (!identical(pairing, request) ||
              request.expires.isBefore(DateTime.now())) {
            paired.remove(hash);
            await saveDevices();
            return;
          }
          request.token = credential;
        } catch (_) {
          paired.remove(hash);
          request.denied = true;
          _saveError('Could not save this pairing.');
        }
      }
      if (identical(pairing, request)) {
        _completedPairs.add(request);
        pairing = null;
      }
    } finally {
      _approving = false;
      _notify();
    }
  }

  Future<void> saveDevices() {
    final next = _deviceWrite
        .catchError((Object _) {})
        .then((_) => store.write('devices', paired));
    return _deviceWrite = next;
  }

  void expire(DateTime now, {required bool pruneCompleted}) {
    if (_codeExpiry?.isBefore(now) ?? false) {
      code = null;
      _codeExpiry = null;
      _notify();
    }
    if (pairing?.expires.isBefore(now) ?? false) {
      pairing = null;
      _notify();
    }
    if (pruneCompleted) _completedPairs.expire(now);
  }

  Json startRequest(Json data, LinkTransport transport) {
    final submitted = field(data, 'code', maxLength: 6);
    if (code == null ||
        transport != _codeTransport ||
        ++_attempts > 8 ||
        !sameSecret(code!, submitted)) {
      throw const LinkException('Pairing code is invalid or expired.', 403);
    }
    if (pairing != null) {
      throw const LinkException(
        'Finish the pending pairing request first.',
        409,
      );
    }
    final receiverName = field(data, 'name', maxLength: 80).trim();
    if (receiverName.isEmpty) {
      throw const LinkException('Enter a phone name.');
    }
    final request = PairRequest(
      receiverName,
      DateTime.now().add(_pairWindow),
      transport,
    );
    pairing = request;
    code = null;
    _notify();
    return {'request': request.id};
  }

  Json requestStatus(Json data, LinkTransport transport) {
    final id = field(data, 'request');
    final request =
        _completedPairs.find(id, DateTime.now()) ??
        (pairing?.id == id ? pairing : null);
    if (request == null || request.transport != transport) {
      throw const LinkException('Pairing expired. Generate a new code.', 404);
    }
    if (request.denied) {
      throw const LinkException(
        'The computer declined the pairing request.',
        403,
      );
    }
    final token = request.token;
    if (token == null) return {'approved': false};
    if (!paired.containsKey(tokenDigest(token))) {
      throw const LinkException('Pair this phone again.', 401);
    }
    return {'approved': true, 'name': name, 'token': token};
  }
}
