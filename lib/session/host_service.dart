import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../platform/desktop_capture.dart';
import '../platform/usb_tether.dart';
import 'display_size.dart';
import 'local_link.dart';
import 'host_connections.dart';
import 'host_requests.dart';
import 'host_sessions.dart';

export 'host_connections.dart' show ConnectionPrompt;

const _extendQualitySettings = 'extend-video';

class HostService extends ChangeNotifier {
  HostService(
    this.store,
    this.identity,
    this.capture,
    this.name, {
    this.leaseDuration = leaseWindow,
    UsbTether? usb,
    DateTime Function()? now,
  }) : usb = usb ?? UsbTether(),
       _now = now ?? DateTime.now;

  final LocalStore store;
  final HostIdentity identity;
  final DesktopCapture capture;
  final String name;
  final Duration leaseDuration;
  final UsbTether usb;
  final DateTime Function() _now;
  late final _connections = HostConnections(identity.pin, name, _now, _notify);
  late final _sessions = HostSessions(
    capture,
    usb,
    leaseDuration,
    _notify,
    _reportCaptureError,
  );
  late final _requests = HostRequests(
    _connections,
    _expire,
    _requireAvailable,
    _sessions.cancelPending,
    _dispatchSession,
  );

  List<String> addresses = [];
  bool canExtend = false;
  WindowsExtendStatus windowsExtendStatus = WindowsExtendStatus.unavailable;
  bool settingUpExtend = false;
  String? extendSetupMessage;
  String? error;
  bool starting = false;
  bool screenAccessDenied = false;
  bool checkingScreenAccess = false;
  HttpServer? _server;
  HttpServer? _usbServer;
  bool _refreshingUsb = false;
  RawDatagramSocket? _discovery;
  Timer? _timer;
  bool _closed = false;
  StreamResolution _extendQuality = StreamResolution.p1080;
  StreamResolution _savedExtendQuality = StreamResolution.p1080;
  bool _updatingExtendQuality = false;
  bool _extendQualityUnsaved = false;
  String? _extendQualityError;

  bool get supportsExtendQuality => capture.supportsExtendQuality;
  bool get supportsWindowsExtendSetup => capture.supportsWindowsExtendSetup;
  StreamResolution get extendQuality => _extendQuality;
  StreamResolution get savedExtendQuality => _savedExtendQuality;
  bool get updatingExtendQuality => _updatingExtendQuality;
  bool get extendQualityUnsaved => _extendQualityUnsaved;
  String? get extendQualityError => _extendQualityError;

  ExtendDisplay? get activeExtendDisplay => _sessions.activeExtendDisplay;

  ConnectionPrompt? get connectionPrompt => _connections.prompt;
  String? get connectionMessage => _connections.message;
  bool get connectionPending => _connections.pending;
  LinkTransport? get inviteTransport => _connections.inviteTransport;
  String? get connectedDevice => _sessions.connectedDevice;
  LinkTransport get activeTransport => _sessions.activeTransport;

  @visibleForTesting
  int? get usbBackendPort => _usbServer?.port;
  bool get busy => _sessions.busy;
  bool get listening => _server != null;
  int? get localPort => _server?.port;
  Future<void> start({bool loopbackOnly = false}) async {
    if (_closed || starting || listening) return;
    starting = true;
    error = null;
    _notify();
    try {
      if (supportsExtendQuality) {
        try {
          final settings = await store.read(_extendQualitySettings);
          _extendQuality = switch (settings['resolution']) {
            0 => StreamResolution.native,
            720 => StreamResolution.p720,
            _ => StreamResolution.p1080,
          };
        } on FormatException {
          _extendQuality = StreamResolution.p1080;
        } on TypeError {
          _extendQuality = StreamResolution.p1080;
        } on FileSystemException {
          _extendQuality = StreamResolution.p1080;
        }
        _savedExtendQuality = _extendQuality;
      }
      addresses = loopbackOnly
          ? [InternetAddress.loopbackIPv4.address]
          : await LocalDiscovery.addresses();
      await refreshExtendSupport();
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
        (request) => _requests.handle(request, LinkTransport.lan),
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
          (request) => _requests.handle(request, LinkTransport.usb),
          onError: (Object _) {},
        );
      } on SocketException {
        usb.error = 'Could not start the USB connection service.';
      }
      try {
        if (!loopbackOnly) {
          unawaited(refreshUsbAdapters());
          _discovery = await LocalDiscovery.advertise(
            name,
            identity.pin,
            extendReady: supportsWindowsExtendSetup ? () => canExtend : null,
          );
        }
        if (_closed) _discovery?.close();
      } on SocketException {
        error = 'Discovery is unavailable. Use the connection QR.';
      }
    } catch (_) {
      error = 'Could not start the local host.';
    } finally {
      starting = false;
      _notify();
    }
  }

  void _setError(String message) => error = message;

  void _reportCaptureError(LinkException failure) {
    screenAccessDenied = failure is ScreenRecordingAccessDenied;
    error = failure.message;
  }

  Future<void> recheckScreenAccess() async {
    if (_closed || checkingScreenAccess || !screenAccessDenied) return;
    checkingScreenAccess = true;
    final previousError = error;
    _notify();
    try {
      if (await capture.requestScreenAccess()) {
        screenAccessDenied = false;
        if (error == previousError) error = null;
      }
    } on LinkException catch (failure) {
      if (error == previousError) error = failure.message;
    } finally {
      checkingScreenAccess = false;
      _notify();
    }
  }

  void _notify() {
    if (!_closed) notifyListeners();
  }

  Future<void> selectExtendQuality(StreamResolution quality) async {
    if (_closed ||
        !listening ||
        busy ||
        !supportsExtendQuality ||
        _updatingExtendQuality ||
        (quality == _extendQuality && !_extendQualityUnsaved)) {
      return;
    }

    final desktop = _sessions.desktop;
    _updatingExtendQuality = true;
    _extendQualityError = null;
    _notify();
    try {
      if (connectedDevice != null && quality != _extendQuality) {
        try {
          if (!await _sessions.applyExtendQuality(quality) || _closed) return;
        } catch (_) {
          if (identical(_sessions.desktop, desktop)) {
            _extendQualityError = 'Could not change Extend video quality.';
          }
          return;
        }
      }
      _extendQuality = quality;
      try {
        await store.write(_extendQualitySettings, {
          'resolution': quality.lines,
        });
        _savedExtendQuality = quality;
        _extendQualityUnsaved = false;
      } catch (_) {
        _extendQualityUnsaved = true;
        _extendQualityError = 'Could not save Extend video quality.';
      }
    } finally {
      _updatingExtendQuality = false;
      _notify();
    }
  }

  Future<void> refreshExtendSupport() async {
    if (_closed) return;
    final status = supportsWindowsExtendSetup
        ? await capture.windowsExtendStatus()
        : null;
    final available = status == null
        ? await capture.canExtend()
        : status == WindowsExtendStatus.ready;
    if (_closed ||
        (canExtend == available &&
            (status == null || status == windowsExtendStatus))) {
      return;
    }
    canExtend = available;
    if (status != null) windowsExtendStatus = status;
    if (available) extendSetupMessage = null;
    _notify();
  }

  Future<void> setupExtend() async {
    if (_closed ||
        !supportsWindowsExtendSetup ||
        settingUpExtend ||
        busy ||
        _sessions.ownsResources ||
        windowsExtendStatus != WindowsExtendStatus.setupRequired) {
      return;
    }
    settingUpExtend = true;
    extendSetupMessage = null;
    _notify();
    try {
      final result = await capture.setupWindowsExtend();
      await refreshExtendSupport();
      if (result == ExtendSetupResult.cancelled) {
        extendSetupMessage = 'Extend setup was canceled.';
      } else if (result == ExtendSetupResult.installed && !canExtend) {
        extendSetupMessage = 'Windows could not start the display driver. Try setting up Extend again.';
      }
    } on LinkException catch (failure) {
      await refreshExtendSupport();
      extendSetupMessage = failure.message;
    } catch (_) {
      await refreshExtendSupport();
      extendSetupMessage = 'Could not set up Extend. Try again.';
    } finally {
      settingUpExtend = false;
      _notify();
    }
  }

  String get extendUnavailable => !supportsWindowsExtendSetup
      ? 'This Mac cannot create an Aedux virtual display.'
      : switch (windowsExtendStatus) {
          WindowsExtendStatus.setupRequired =>
            'Open Aedux on the PC and choose Set up Extend.',
          WindowsExtendStatus.restartRequired =>
            'Restart the PC to finish setting up Extend.',
          _ => 'Extend is unavailable on this PC.',
        };

  Future<void> refreshUsbAdapters({String? selection}) async {
    final backend = _usbServer;
    if (_closed ||
        backend == null ||
        (selection == null && _refreshingUsb) ||
        (selection != null &&
            (busy || _sessions.ownsResources || connectionPending))) {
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
        _adaptersChanged(priorAdapters, adapters)) {
      _notify();
    }
  }

  bool _adaptersChanged(List<UsbAdapter> previous, List<UsbAdapter> current) {
    final byId = {for (final adapter in previous) adapter.id: adapter};
    return current.any((adapter) {
      final old = byId[adapter.id];
      return old == null || !adapter.matches(old);
    });
  }

  Future<List<String>> _connectionAddresses() async {
    final bound = _server?.address;
    return bound != null && bound.isLoopback
        ? [bound.address]
        : LocalDiscovery.addresses();
  }

  Future<void> showConnectionQr(LinkTransport transport) async {
    final List<String> refreshed;
    try {
      refreshed = await _connectionAddresses();
    } on SocketException {
      _setError('Could not read the computer’s network address.');
      _notify();
      return;
    }
    if (_closed || connectionPending || busy || connectedDevice != null) return;
    addresses = refreshed;
    if (transport == LinkTransport.usb && usb.address == null) {
      error = 'Select a connected USB tether adapter first.';
    } else if (transport == LinkTransport.lan && addresses.isEmpty) {
      error = 'Connect the computer to the local network first.';
    } else {
      error = null;
      _connections.issue(transport);
    }
    _notify();
  }

  ConnectionInvite? invite(String? address, LinkTransport transport) =>
      _connections.invite(address, transport);

  void closeConnectionQr(LinkTransport transport) =>
      _connections.closeInvite(transport);

  Future<void> decideConnection(ConnectionPrompt prompt, bool approved) async {
    if (connectionPrompt != prompt) return;
    if (approved && prompt.generateQr) {
      try {
        final refreshed = await _connectionAddresses();
        if (_closed || connectionPrompt != prompt) return;
        if (refreshed.isEmpty) {
          _setError('Connect the computer to the local network first.');
          _notify();
          return;
        }
        addresses = refreshed;
      } on SocketException {
        _setError('Could not read the computer’s network address.');
        _notify();
        return;
      }
    }
    error = null;
    _connections.decide(prompt, approved);
  }

  Future<void> endSession() => _sessions.endSession();

  void _expire() {
    _connections.expire();
    _sessions.expire(DateTime.now());
  }

  Future<void> _requireAvailable(LinkTransport transport) async {
    if (supportsWindowsExtendSetup || !canExtend) await refreshExtendSupport();
    if (_closed || busy || _sessions.ownsResources) {
      throw const LinkException('Another desktop session is active.', 409);
    }
    if (!canExtend) throw LinkException(extendUnavailable, 409);
    if (transport == LinkTransport.usb && usb.address == null) {
      throw const LinkException('Reconnect the USB tether and try again.', 503);
    }
  }

  Future<Json> _dispatchSession(
    String path,
    Json data,
    String owner,
    LinkTransport transport,
  ) async {
    final id = field(data, 'session', maxLength: 64);
    String? authorizedName() =>
        _sessions.nameFor(id, owner, transport) ??
        _connections.authorize(id, owner, transport);
    final device = authorizedName();
    if (device == null) {
      throw const LinkException(
        'This Extend connection is no longer approved.',
        401,
      );
    }
    if (path == '/session/end' &&
        _connections.authorize(id, owner, transport) != null) {
      _connections.complete(id, owner, transport);
      await _sessions.cancelPending(id, owner, transport);
      return {};
    }
    if (supportsWindowsExtendSetup &&
        path == '/session/start' &&
        data['mode'] == 'extend' &&
        data['resume'] != true &&
        _connections.authorize(id, owner, transport) != null) {
      await refreshExtendSupport();
      if (!canExtend) throw LinkException(extendUnavailable, 409);
    }
    final result = await _sessions.dispatch(
      path,
      data,
      owner,
      device,
      transport,
      supportsExtendQuality ? _extendQuality : StreamResolution.native,
      () => authorizedName() != null,
    );
    if (path == '/session/start') {
      _connections.complete(id, owner, transport);
    }
    return result;
  }

  Future<void> shutdown() async {
    _closed = true;
    _timer?.cancel();
    _discovery?.close();
    _connections.clear();
    await Future.wait([
      if (_server case final server?) server.close(force: true),
      if (_usbServer case final server?) server.close(force: true),
      _sessions.shutdown(),
    ]);
  }
}
