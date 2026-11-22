import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../platform/desktop_capture.dart';
import '../platform/usb_tether.dart';
import 'display_size.dart';
import 'local_link.dart';
import 'host_pairing.dart';
import 'host_requests.dart';
import 'host_sessions.dart';

export 'host_pairing.dart' show PairRequest;

const _hostSettings = 'host-settings';
const _extendSettings = 'extend-display';
const _extendQualitySettings = 'extend-video';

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
  late final _pairing = HostPairing(store, identity, name, _notify, _setError);
  late final _sessions = HostSessions(
    capture,
    usb,
    leaseDuration,
    _pairing.paired.containsKey,
    _notify,
    _setError,
  );
  late final _requests = HostRequests(
    _pairing,
    () => _expire(pruneCompleted: false),
    _capabilities,
    (path, data, owner, device, transport) => _sessions.dispatch(
      path,
      data,
      owner,
      device,
      transport,
      mirrorSource,
      _resolution,
      _customExtendSize,
      supportsExtendQuality ? _extendQuality : null,
    ),
  );
  List<String> addresses = [];
  List<DesktopScreen> displays = [];
  String? mirrorSource;
  bool canExtend = false;
  String? error;
  String? pairedDeviceError;
  HttpServer? _server;
  HttpServer? _usbServer;
  bool _refreshingUsb = false;
  RawDatagramSocket? _discovery;
  Timer? _timer;
  bool _closed = false;
  StreamResolution _resolution = StreamResolution.p1080;
  StreamResolution _savedResolution = StreamResolution.p1080;
  bool _updatingResolution = false;
  bool _resolutionUnsaved = false;
  String? _resolutionError;
  DisplaySize? _customExtendSize;
  bool _savingExtendSize = false;
  String? _extendSizeError;

  StreamResolution _extendQuality = StreamResolution.p1080;
  StreamResolution _savedExtendQuality = StreamResolution.p1080;
  bool _updatingExtendQuality = false;
  bool _extendQualityUnsaved = false;
  String? _extendQualityError;

  bool get supportsExtendQuality => capture.supportsExtendQuality;
  StreamResolution get extendQuality => _extendQuality;
  StreamResolution get savedExtendQuality => _savedExtendQuality;
  bool get updatingExtendQuality => _updatingExtendQuality;
  bool get extendQualityUnsaved => _extendQualityUnsaved;
  String? get extendQualityError => _extendQualityError;

  DisplaySize? get customExtendSize => _customExtendSize;
  ExtendDisplay? get activeExtendDisplay => _sessions.activeExtendDisplay;
  bool get savingExtendSize => _savingExtendSize;
  String? get extendSizeError => _extendSizeError;

  Map<String, String> get paired => _pairing.paired;
  PairRequest? get pairing => _pairing.pairing;
  String? get code => _pairing.code;
  String? get connectedDevice => _sessions.connectedDevice;
  DisplayMode? get activeMode => _sessions.activeMode;
  LinkTransport get activeTransport => _sessions.activeTransport;

  @visibleForTesting
  int? get usbBackendPort => _usbServer?.port;
  bool get busy => _sessions.busy;
  bool get listening => _server != null;
  int? get localPort => _server?.port;
  StreamResolution get resolution => _resolution;
  StreamResolution get savedResolution => _savedResolution;
  bool get updatingResolution => _updatingResolution;
  bool get resolutionUnsaved => _resolutionUnsaved;
  String? get resolutionError => _resolutionError;

  Future<void> start({bool loopbackOnly = false}) async {
    if (_closed) return;
    try {
      await _pairing.loadDevices();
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
      _savedResolution = _resolution;
      try {
        final settings = await store.read(_extendSettings);
        _customExtendSize = DisplaySize.parse(settings['customSize']);
      } on FormatException {
        _customExtendSize = null;
      } on TypeError {
        _customExtendSize = null;
      } on FileSystemException {
        _customExtendSize = null;
      }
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

  void _setError(String message) => error = message;

  void _notify() {
    if (!_closed) notifyListeners();
  }

  Future<void> saveExtendSize(DisplaySize? size) async {
    if (_closed || !listening || _savingExtendSize) return;
    _savingExtendSize = true;
    _extendSizeError = null;
    _notify();
    try {
      await store.write(_extendSettings, {'customSize': size?.toJson()});
      _customExtendSize = size;
    } catch (_) {
      _extendSizeError = 'Could not save the Extend monitor size.';
    } finally {
      _savingExtendSize = false;
      _notify();
    }
  }

  Future<void> selectExtendQuality(StreamResolution quality) async {
    if (_closed ||
        !listening ||
        busy ||
        !supportsExtendQuality ||
        !StreamResolution.extendPresets.contains(quality) ||
        _updatingExtendQuality ||
        (quality == _extendQuality && !_extendQualityUnsaved)) {
      return;
    }

    final desktop = _sessions.desktop;
    _updatingExtendQuality = true;
    _extendQualityError = null;
    _notify();
    try {
      if (activeMode == DisplayMode.extend && quality != _extendQuality) {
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

  Future<void> selectResolution(StreamResolution resolution) async {
    if (_closed ||
        !listening ||
        busy ||
        activeMode == DisplayMode.extend ||
        !StreamResolution.mirrorPresets.contains(resolution) ||
        _updatingResolution ||
        (resolution == _resolution && !_resolutionUnsaved)) {
      return;
    }

    final desktop = _sessions.desktop;
    _updatingResolution = true;
    _resolutionError = null;
    _notify();
    try {
      if (desktop != null && resolution != _resolution) {
        try {
          await desktop.setResolution(resolution);
        } catch (_) {
          if (identical(_sessions.desktop, desktop)) {
            _resolutionError = 'Could not change the stream resolution.';
          }
          return;
        }
        if (_closed || !identical(_sessions.desktop, desktop)) return;
      }
      _resolution = resolution;
      try {
        await store.write(_hostSettings, {'resolution': resolution.lines});
        _savedResolution = resolution;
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
        (selection != null && (busy || _sessions.ownsResources))) {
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
      _pairing.issue(transport);
      error = null;
    }
    _notify();
  }

  PairInvite? invite(
    String? address, {
    LinkTransport transport = LinkTransport.lan,
  }) => _pairing.invite(address, transport: transport);

  Future<void> approve(bool approved) => _pairing.approve(approved);

  Future<void> forget(String hash) async {
    final name = paired.remove(hash);
    try {
      await _pairing.saveDevices();
    } catch (_) {
      if (name != null) paired[hash] = name;
      pairedDeviceError = 'Could not remove this phone.';
      _notify();
      return;
    }
    try {
      await _sessions.revoke(hash);
      pairedDeviceError = null;
    } catch (_) {
      pairedDeviceError = 'Phone removed. Could not cleanly close its session.';
    }
    _notify();
  }

  Future<void> endSession() => _sessions.endSession();

  void _expire({bool pruneCompleted = true}) {
    final now = DateTime.now();
    _pairing.expire(now, pruneCompleted: pruneCompleted);
    _sessions.expire(now);
  }

  Future<Json> _capabilities() async {
    final supported = await capture.canExtend();
    canExtend = supported;
    _notify();
    return {'extend': supported};
  }

  Future<void> shutdown() async {
    _closed = true;
    _timer?.cancel();
    _discovery?.close();
    _pairing.cancelPending();
    await Future.wait([
      if (_server case final server?) server.close(force: true),
      if (_usbServer case final server?) server.close(force: true),
      _sessions.shutdown(),
    ]);
  }
}
