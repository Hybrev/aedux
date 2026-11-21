import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../platform/desktop_capture.dart';
import '../platform/usb_tether.dart';
import 'local_link.dart';
import 'peer.dart';

const _pairWindow = Duration(minutes: 3);
const _hostSettings = 'host-settings';

class PairRequest {
  PairRequest(this.name, this.expires, [this.transport = LinkTransport.lan]);
  final String name;
  final DateTime expires;
  final LinkTransport transport;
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
    UsbTether? usb,
  }) : usb = usb ?? UsbTether();

  final LocalStore store;
  final HostIdentity identity;
  final DesktopCapture capture;
  final String name;
  final Duration leaseDuration;
  final UsbTether usb;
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
  HttpServer? _usbServer;
  LinkTransport _codeTransport = LinkTransport.lan;
  bool _refreshingUsb = false;
  _UsbReservation? _usbReservation;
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
  LinkTransport get activeTransport => _session?.transport ?? LinkTransport.lan;

  @visibleForTesting
  int? get usbBackendPort => _usbServer?.port;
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
        (request) => _handle(request, LinkTransport.lan),
        onError: (Object error) {
          this.error = 'The local connection was interrupted.';
          _notify();
        },
      );
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        _expire();
        if (usb.selectedId != null) unawaited(refreshUsbAdapters());
      });
      try {
        final usbServer = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          identity.context,
        );
        if (_closed) {
          await usbServer.close(force: true);
          return;
        }
        _usbServer = usbServer;
        usbServer.listen(
          (request) => _handle(request, LinkTransport.usb),
          onError: (Object _) {},
        );
      } on SocketException {
        usb.error = 'Could not start the USB connection service.';
      }
      try {
        if (!loopbackOnly) {
          unawaited(refreshUsbAdapters());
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

  Future<void> refreshUsbAdapters({String? selection}) async {
    final backend = _usbServer;
    if (_closed ||
        backend == null ||
        (selection == null && _refreshingUsb) ||
        (selection != null &&
            (busy || _session != null || _usbReservation != null))) {
      return;
    }
    final prior = usb.address;
    final priorSelection = usb.selectedId;
    final priorError = usb.error;
    final priorAdapters = usb.adapters;
    _refreshingUsb = true;
    try {
      await usb.refresh(backend.port, selection: selection);
    } finally {
      _refreshingUsb = false;
    }
    final adapters = usb.adapters;
    if (prior != usb.address ||
        priorSelection != usb.selectedId ||
        priorError != usb.error ||
        priorAdapters.length != adapters.length ||
        adapters.any((item) => !priorAdapters.any(item.matches))) {
      _notify();
    }
  }

  Future<void> newCode({LinkTransport transport = LinkTransport.lan}) async {
    final bound = _server?.address;
    addresses = bound != null && bound.isLoopback
        ? [bound.address]
        : await LocalDiscovery.addresses();
    if (_closed) return;
    if (transport == LinkTransport.usb && usb.address == null) {
      error = 'Select a connected USB tether adapter first.';
    } else if (transport == LinkTransport.lan && addresses.isEmpty) {
      error = 'Connect the computer to Wi-Fi or the local network first.';
    } else {
      _codeTransport = transport;
      code = newPairCode();
      _codeExpiry = DateTime.now().add(_pairWindow);
      _attempts = 0;
      error = null;
    }
    _notify();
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
      if (_usbReservation?.owner == hash) await _discardReservation();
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
      try {
        if (_usbReservation?.owner == session.owner) {
          await _discardReservation();
        }
        if (session.relay case final relay?) await usb.release(relay);
      } finally {
        await session.close();
      }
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
    final reservation = _usbReservation;
    if (!busy &&
        reservation != null &&
        (reservation.expires.isBefore(now) ||
            !usb.isCurrent(reservation.lease))) {
      unawaited(_discardReservation());
    }
    if (!busy && (_session?.deadline.isBefore(now) ?? false)) {
      unawaited(
        endSession().catchError((Object _) {
          error = 'Could not cleanly close the desktop session.';
          _notify();
        }),
      );
    }
  }

  Future<void> _discardReservation() async {
    final pending = _usbReservation;
    _usbReservation = null;
    if (pending != null) await usb.release(pending.lease);
  }

  Future<void> _handle(HttpRequest request, LinkTransport transport) async {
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
    _expire();
    if (path == '/pair/start') {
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
    if (path == '/pair/status') {
      final id = field(data, 'request');
      final request =
          _completedPairs[id] ?? (pairing?.id == id ? pairing : null);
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
        session != null &&
        session.transport == transport &&
        session.owner == owner &&
        sameSecret(session.id, id);
    if (path == '/session/prepare' && transport == LinkTransport.usb) {
      if (busy || (session != null && !ownsSession)) {
        throw const LinkException('Another desktop session is active.', 409);
      }
      if (data['resume'] == true && !ownsSession) {
        throw const LinkException('The desktop session has ended.', 410);
      }
      final pending = _usbReservation;
      if (pending != null &&
          (pending.owner != owner || !sameSecret(pending.id, id))) {
        throw const LinkException('Another USB session is connecting.', 409);
      }
      _busy = true;
      try {
        final lease = await usb.prepare();
        if (_closed ||
            !paired.containsKey(owner) ||
            !identical(session, _session)) {
          await usb.release(lease);
          throw const LinkException('The desktop session has ended.', 410);
        }
        final reservation = _UsbReservation(id, owner, lease);
        _usbReservation = reservation;
        return {'relay': lease.receiver.toJson(), 'ticket': reservation.ticket};
      } finally {
        _busy = false;
        _notify();
      }
    }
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
      final offer = field(data, 'offer', maxLength: 65536);
      UsbRelayLease? relay;
      final reservation = _usbReservation;
      if (transport == LinkTransport.usb) {
        if (reservation == null ||
            reservation.owner != owner ||
            !sameSecret(reservation.id, id) ||
            data['ticket'] != reservation.ticket ||
            !usb.isCurrent(reservation.lease)) {
          throw const LinkException('Prepare the USB connection again.', 409);
        }
        relay = reservation.lease;
        requireUsbCandidates(offer, relay.address);
        _usbReservation = null;
      } else if (reservation != null) {
        throw const LinkException('A USB session is connecting.', 409);
      }
      return _connect(id, owner, device, mode, offer, transport, relay);
    }

    if (!ownsSession) {
      final reservation = _usbReservation;
      if (path == '/session/end' &&
          transport == LinkTransport.usb &&
          reservation != null &&
          reservation.owner == owner &&
          sameSecret(reservation.id, id)) {
        await _discardReservation();
        return {};
      }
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
    LinkTransport transport,
    UsbRelayLease? relay,
  ) async {
    _busy = true;
    final existing = _session;
    _notify();
    CapturedDesktop? desktop;
    HostPeer? peer;
    var attached = false;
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
      peer = await source.connect(offer, relay: relay?.host);
      final answer = peer.answer;
      if (relay != null) {
        if (!usb.isCurrent(relay)) {
          throw const LinkException(
            'Reconnect the USB tether and try again.',
            503,
          );
        }
        requireUsbCandidates(answer, relay.address);
      }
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
        transport,
        relay,
        source,
        peer,
        DateTime.now().add(leaseDuration),
      );
      attached = true;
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
          try {
            if (!attached && relay != null) await usb.release(relay);
          } finally {
            _busy = false;
            _notify();
          }
        }
      }
    }
  }

  Future<void> shutdown() async {
    _closed = true;
    _timer?.cancel();
    _discovery?.close();
    await _server?.close(force: true);
    await _usbServer?.close(force: true);
    try {
      await endSession();
    } finally {
      await usb.close();
    }
  }
}

class _UsbReservation {
  _UsbReservation(this.id, this.owner, this.lease);
  final String id;
  final String owner;
  final UsbRelayLease lease;
  final String ticket = randomToken();
  final DateTime expires = DateTime.now().add(const Duration(seconds: 15));
}

class _HostSession {
  _HostSession(
    this.id,
    this.owner,
    this.name,
    this.mode,
    this.transport,
    this.relay,
    this.desktop,
    this.peer,
    this.deadline,
  );

  final String id;
  final String owner;
  final String name;
  final DisplayMode mode;
  final LinkTransport transport;
  final UsbRelayLease? relay;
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
