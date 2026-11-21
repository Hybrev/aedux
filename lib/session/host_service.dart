import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../platform/desktop_capture.dart';
import 'local_link.dart';

const _pairWindow = Duration(minutes: 3);
const _hostSettings = 'host-settings';

class PairRequest {
  PairRequest(this.name, this.expires);
  final String name;
  final DateTime expires;
  final id = randomToken();
  String? token;
  bool denied = false;
}

class HostService extends ChangeNotifier {
  HostService(
    this.store,
    this.identity,
    this.capture,
    this.name, {
    this.leaseDuration = leaseWindow,
  });

  final LocalStore store;
  final HostIdentity identity;
  final DesktopCapture capture;
  final String name;
  final Duration leaseDuration;
  final paired = <String, String>{};
  List<String> addresses = [];
  List<DesktopScreen> displays = [];
  String? mirrorSource;
  bool canExtend = false;
  PairRequest? pairing;
  final _completedPairs = <String, PairRequest>{};
  bool _approving = false;
  String? code;
  DateTime? _codeExpiry;
  int _attempts = 0;
  String? error;
  String? pairedDeviceError;
  HttpServer? _server;
  RawDatagramSocket? _discovery;
  Timer? _timer;
  _HostSession? _session;
  bool _busy = false;
  bool _closing = false;
  Future<void> _deviceWrite = Future.value();
  bool _closed = false;
  StreamResolution _resolution = StreamResolution.p1080;
  bool _updatingResolution = false;
  bool _resolutionUnsaved = false;
  String? _resolutionError;

  String? get connectedDevice => _session?.name;
  DisplayMode? get activeMode => _session?.mode;
  bool get busy => _busy || _closing;
  bool get listening => _server != null;
  int? get localPort => _server?.port;
  StreamResolution get resolution => _resolution;
  bool get updatingResolution => _updatingResolution;
  bool get resolutionUnsaved => _resolutionUnsaved;
  String? get resolutionError => _resolutionError;

  Future<void> start({bool loopbackOnly = false}) async {
    if (_closed) return;
    try {
      final saved = await store.read('devices');
      paired.addAll(saved.cast<String, String>());
      try {
        final settings = await store.read(_hostSettings);
        _resolution = StreamResolution.fromStored(settings['resolution']);
      } on FormatException {
        _resolution = StreamResolution.p1080;
      } on TypeError {
        _resolution = StreamResolution.p1080;
      } on FileSystemException {
        _resolution = StreamResolution.p1080;
      }
      addresses = loopbackOnly
          ? [InternetAddress.loopbackIPv4.address]
          : await LocalDiscovery.addresses();
      canExtend = await capture.canExtend();
      final server = await HttpServer.bindSecure(
        loopbackOnly ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4,
        loopbackOnly ? 0 : linkPort,
        identity.context,
      );
      if (_closed) {
        await server.close(force: true);
        return;
      }
      _server = server;
      server.listen(
        _handle,
        onError: (Object error) {
          this.error = 'The local connection was interrupted.';
          _notify();
        },
      );
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => _expire());
      try {
        if (!loopbackOnly) {
          _discovery = await LocalDiscovery.advertise(name, identity.pin);
        }
        if (_closed) _discovery?.close();
      } on SocketException {
        error = 'Discovery is unavailable. Pair using the QR or manual code.';
      }
    } catch (_) {
      error = 'Could not start the local host. Check Wi-Fi and reopen Aedux.';
    }
    _notify();
  }

  void _notify() {
    if (!_closed) notifyListeners();
  }

  Future<void> selectResolution(StreamResolution resolution) async {
    if (_closed ||
        !listening ||
        busy ||
        _updatingResolution ||
        (resolution == _resolution && !_resolutionUnsaved)) {
      return;
    }

    final desktop = _session?.desktop;
    _updatingResolution = true;
    _resolutionError = null;
    _notify();
    try {
      if (desktop != null && resolution != _resolution) {
        try {
          await desktop.setResolution(resolution);
        } catch (_) {
          if (identical(_session?.desktop, desktop)) {
            _resolutionError = 'Could not change the stream resolution.';
          }
          return;
        }
        if (_closed || !identical(_session?.desktop, desktop)) return;
      }
      _resolution = resolution;
      try {
        await store.write(_hostSettings, {'resolution': resolution.lines});
        _resolutionUnsaved = false;
      } catch (_) {
        _resolutionUnsaved = true;
        _resolutionError = 'Could not save the stream resolution on this host.';
      }
    } finally {
      _updatingResolution = false;
      _notify();
    }
  }

  Future<void> refreshDisplays() async {
    try {
      if (!await capture.requestScreenAccess()) {
        error = 'Allow screen recording in Privacy & Security, then try again.';
      } else {
        displays = await capture.screens();
        error = null;
      }
      canExtend = await capture.canExtend();
      addresses = await LocalDiscovery.addresses();
    } on LinkException catch (failure) {
      error = failure.message;
    } catch (failure, stack) {
      error = 'Could not refresh the desktop displays.';
      if (kDebugMode) {
        debugPrint('Display refresh failed (${failure.runtimeType}).');
        debugPrintStack(stackTrace: stack);
      }
    }
    _notify();
  }

  void selectMirrorSource(String? id) {
    mirrorSource = id;
    _notify();
  }

  Future<void> newCode() async {
    final bound = _server?.address;
    addresses = bound != null && bound.isLoopback
        ? [bound.address]
        : await LocalDiscovery.addresses();
    if (_closed) return;
    if (addresses.isEmpty) {
      error = 'Connect the computer to Wi-Fi or the local network first.';
    } else {
      code = newPairCode();
      _codeExpiry = DateTime.now().add(_pairWindow);
      _attempts = 0;
      error = null;
    }
    _notify();
  }

  PairInvite? invite(String? address) {
    final currentCode = code;
    if (address == null || currentCode == null) return null;
    return PairInvite(HostAddress(address, identity.pin), currentCode);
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
          await _saveDevices();
          if (!identical(pairing, request) ||
              request.expires.isBefore(DateTime.now())) {
            paired.remove(hash);
            await _saveDevices();
            return;
          }
          request.token = credential;
        } catch (_) {
          paired.remove(hash);
          request.denied = true;
          error = 'Could not save this pairing.';
        }
      }
      if (identical(pairing, request)) {
        _completedPairs[request.id] = request;
        pairing = null;
      }
    } finally {
      _approving = false;
      _notify();
    }
  }

  Future<void> _saveDevices() {
    final next = _deviceWrite
        .catchError((Object _) {})
        .then((_) => store.write('devices', paired));
    return _deviceWrite = next;
  }

  Future<void> forget(String hash) async {
    final name = paired.remove(hash);
    try {
      await _saveDevices();
      if (_session?.owner == hash) await endSession();
      pairedDeviceError = null;
    } catch (_) {
      if (name != null) paired[hash] = name;
      pairedDeviceError = 'Could not remove this phone.';
    }
    _notify();
  }

  Future<void> endSession() async {
    final session = _session;
    if (session == null) return;
    _session = null;
    _closing = true;
    _notify();
    try {
      await session.close();
    } finally {
      _closing = false;
      _notify();
    }
  }

  void _expire() {
    final now = DateTime.now();
    if (_codeExpiry?.isBefore(now) ?? false) {
      code = null;
      _codeExpiry = null;
      _notify();
    }
    if (pairing?.expires.isBefore(now) ?? false) {
      pairing = null;
      _notify();
    }
    _completedPairs.removeWhere((_, request) => request.expires.isBefore(now));
    if (!busy && (_session?.deadline.isBefore(now) ?? false)) {
      unawaited(
        endSession().catchError((Object _) {
          error = 'Could not cleanly close the desktop session.';
          _notify();
        }),
      );
    }
  }

  Future<void> _handle(HttpRequest request) async {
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

  Future<Json> _dispatch(String path, Json data, String? authorization) async {
    _expire();
    if (path == '/pair/start') {
      final submitted = field(data, 'code', maxLength: 6);
      if (code == null || ++_attempts > 8 || !sameSecret(code!, submitted)) {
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
      );
      pairing = request;
      code = null;
      _notify();
      return {'request': request.id};
    }
    if (path == '/pair/status') {
      final id = field(data, 'request');
      final request =
          _completedPairs[id] ?? (pairing?.id == id ? pairing : null);
      if (request == null) {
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

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      throw const LinkException('Pair this phone first.', 401);
    }
    final owner = tokenDigest(authorization.substring(7));
    final device = paired[owner];
    if (device == null) {
      throw const LinkException('Pair this phone again.', 401);
    }
    if (path == '/capabilities') {
      final supported = await capture.canExtend();
      canExtend = supported;
      _notify();
      return {'extend': supported};
    }

    final id = field(data, 'session', maxLength: 64);
    final session = _session;
    final ownsSession =
        session != null && session.owner == owner && sameSecret(session.id, id);
    if (path == '/session/start') {
      if (busy || (session != null && !ownsSession)) {
        throw const LinkException('Another desktop session is active.', 409);
      }
      if (data['resume'] == true && !ownsSession) {
        throw const LinkException('The desktop session has ended.', 410);
      }
      final mode = switch (data['mode']) {
        'mirror' => DisplayMode.mirror,
        'extend' => DisplayMode.extend,
        _ => throw const LinkException('Unknown display mode.'),
      };
      if (session != null && session.mode != mode) {
        throw const LinkException(
          'The desktop session uses a different mode.',
          409,
        );
      }
      return _connect(
        id,
        owner,
        device,
        mode,
        field(data, 'offer', maxLength: 65536),
      );
    }

    if (!ownsSession) {
      throw const LinkException('The desktop session has ended.', 410);
    }
    if (path == '/session/keepalive') {
      session.deadline = DateTime.now().add(leaseDuration);
      return {};
    }
    if (path == '/session/end') {
      await endSession();
      return {};
    }
    throw const LinkException('Unknown request.', 404);
  }

  Future<Json> _connect(
    String id,
    String owner,
    String device,
    DisplayMode mode,
    String offer,
  ) async {
    _busy = true;
    final existing = _session;
    _notify();
    CapturedDesktop? desktop;
    HostPeer? peer;
    try {
      if (mode == DisplayMode.extend &&
          existing == null &&
          !await capture.canExtend()) {
        throw const LinkException(
          'Extend is unavailable on this computer. Try Mirror.',
          409,
        );
      }
      final source =
          existing?.desktop ??
          (desktop = await capture.start(
            mode,
            mirrorSource,
            resolution: _resolution,
          ));
      peer = await source.connect(offer);
      final answer = peer.answer;
      if (_closed ||
          !paired.containsKey(owner) ||
          !identical(_session, existing)) {
        throw const LinkException('The desktop session was closed.', 410);
      }
      final oldPeer = existing?.peer;
      _session = _HostSession(
        id,
        owner,
        device,
        mode,
        source,
        peer,
        DateTime.now().add(leaseDuration),
      );
      desktop = null;
      peer = null;
      if (oldPeer != null) {
        unawaited(oldPeer.close().catchError((Object _) {}));
      }
      return {'answer': answer};
    } finally {
      try {
        await peer?.close();
      } finally {
        try {
          await desktop?.close();
        } finally {
          _busy = false;
          _notify();
        }
      }
    }
  }

  Future<void> shutdown() async {
    _closed = true;
    _timer?.cancel();
    _discovery?.close();
    await _server?.close(force: true);
    await endSession();
  }
}

class _HostSession {
  _HostSession(
    this.id,
    this.owner,
    this.name,
    this.mode,
    this.desktop,
    this.peer,
    this.deadline,
  );

  final String id;
  final String owner;
  final String name;
  final DisplayMode mode;
  final CapturedDesktop desktop;
  final HostPeer peer;
  DateTime deadline;

  Future<void> close() async {
    try {
      await peer.close();
    } finally {
      await desktop.close();
    }
  }
}
