import 'dart:async';

import '../platform/desktop_capture.dart';
import '../platform/usb_tether.dart';
import 'display_size.dart';
import 'local_link.dart';
import 'peer.dart';
import 'refresh_rate.dart';

class HostSessions {
  HostSessions(
    this.capture,
    this.usb,
    this.leaseDuration,
    this._notify,
    this._reportError,
  );

  final DesktopCapture capture;
  final UsbTether usb;
  final Duration leaseDuration;
  final void Function() _notify;
  final void Function(LinkException) _reportError;
  _UsbReservation? _usbReservation;
  _HostSession? _session;
  _SessionAttempt? _attempt;
  Future<void>? _ending;
  bool _closed = false;

  String? get connectedDevice => _session?.name;
  LinkTransport get activeTransport => _session?.transport ?? LinkTransport.lan;
  ExtendDisplay? get activeExtendDisplay {
    final display = _session?.extendDisplay;
    final dimensions = _session?.desktop.dimensions?.value;
    if (display == null || dimensions == null) return display;
    return ExtendDisplay.applied(dimensions);
  }

  CapturedDesktop? get desktop => _session?.desktop;
  bool get busy => _attempt != null || _ending != null;
  bool get ownsResources => _session != null || _usbReservation != null;

  Future<bool> applyExtendQuality(StreamResolution quality) async {
    final session = _session;
    final display = session?.extendDisplay;
    if (session == null || display == null) return false;
    await session.desktop.setResolution(quality);
    final current = _session;
    if (current == null || !identical(current.desktop, session.desktop)) {
      return false;
    }
    current.extendDisplay = display.withVideoLines(quality.lines);
    return true;
  }

  String? nameFor(String id, String owner, LinkTransport transport) {
    final session = _session;
    return session != null &&
            session.transport == transport &&
            sameSecret(session.owner, owner) &&
            sameSecret(session.id, id)
        ? session.name
        : null;
  }

  Future<void> endSession() {
    _attempt?.cancelled = true;
    final session = _session;
    if (session == null) return _ending ?? Future.value();
    session.desktop.dimensions?.removeListener(_notify);
    _session = null;
    final ending = _ending = Future<void>.microtask(
      () => _closeSession(session),
    );
    _notify();
    return ending;
  }

  Future<void> _closeSession(_HostSession session) async {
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
      _ending = null;
      _notify();
    }
  }

  void expire(DateTime now) {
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
          _reportError(
            const LinkException('Could not cleanly close the desktop session.'),
          );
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

  Future<void> cancelPending(
    String id,
    String owner,
    LinkTransport transport,
  ) async {
    final attempt = _attempt;
    if (attempt != null &&
        attempt.owner == owner &&
        attempt.transport == transport &&
        sameSecret(attempt.id, id)) {
      attempt.cancelled = true;
    }
    final reservation = _usbReservation;
    if (transport == LinkTransport.usb &&
        reservation != null &&
        reservation.owner == owner &&
        sameSecret(reservation.id, id)) {
      await _discardReservation();
    }
  }

  Future<Json> dispatch(
    String path,
    Json data,
    String owner,
    String device,
    LinkTransport transport,
    StreamResolution extendQuality,
    bool Function() isAuthorized,
  ) async {
    if (_closed) {
      throw const LinkException('The desktop session has ended.', 410);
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
      final attempt = _attempt = _SessionAttempt(id, owner, transport);
      try {
        final lease = await usb.prepare();
        if (attempt.cancelled ||
            !isAuthorized() ||
            !identical(session, _session)) {
          await usb.release(lease);
          throw const LinkException('The desktop session has ended.', 410);
        }
        final reservation = _UsbReservation(id, owner, lease);
        _usbReservation = reservation;
        return {'relay': lease.receiver.toJson(), 'ticket': reservation.ticket};
      } finally {
        _finishAttempt(attempt);
      }
    }
    if (path == '/session/start') {
      if (busy || (session != null && !ownsSession)) {
        throw const LinkException('Another desktop session is active.', 409);
      }
      if (data['resume'] == true && !ownsSession) {
        throw const LinkException('The desktop session has ended.', 410);
      }
      if (data['mode'] != 'extend') {
        throw const LinkException('Unsupported display operation.');
      }
      final report = data['clientDisplay'];
      DisplaySize? requestedSize;
      if (data['resume'] != true) {
        if (session != null) {
          throw const LinkException(
            'End the active Extend session first.',
            409,
          );
        }
        requestedSize = DisplaySize.parse(report)?.fitMonitor();
        if (requestedSize == null) {
          throw const LinkException(
            'The phone did not report its screen size. Update Aedux on the phone and retry.',
            409,
          );
        }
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
      return _connect(
        id,
        owner,
        device,
        offer,
        transport,
        relay,
        requestedSize,
        extendQuality,
        isAuthorized,
        refreshTiers(report is Map ? report['refreshRates'] : null),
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
    String offer,
    LinkTransport transport,
    UsbRelayLease? relay,
    DisplaySize? requestedSize,
    StreamResolution extendQuality,
    bool Function() isAuthorized,
    List<int> refreshRates,
  ) async {
    final attempt = _attempt = _SessionAttempt(id, owner, transport);
    final existing = _session;
    _notify();
    CapturedDesktop? desktop;
    ExtendDisplay? extendDisplay;
    HostPeer? peer;
    var attached = false;
    void requireCurrent() {
      if (attempt.cancelled ||
          !isAuthorized() ||
          !identical(_session, existing)) {
        throw const LinkException('The desktop session was closed.', 410);
      }
    }

    try {
      requireCurrent();
      if (existing == null) {
        final size = requestedSize!;
        try {
          desktop = await capture.start(
            extendSize: size,
            refreshRates: refreshRates,
            resolution: extendQuality,
          );
        } on LinkException catch (failure) {
          if (isAuthorized() && !attempt.cancelled) {
            _reportError(failure);
          }
          rethrow;
        }
        extendDisplay = ExtendDisplay(size, videoLines: extendQuality.lines);
      }
      final source = existing?.desktop ?? desktop!;
      requireCurrent();
      peer = await source.connect(offer, relay: relay?.host);
      requireCurrent();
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
      final display = existing?.extendDisplay ?? extendDisplay;
      final dimensions = source.dimensions?.value;
      if (existing == null &&
          display != null &&
          dimensions != null &&
          dimensions.monitor != display.monitor) {
        throw LinkException(
          'The host could not apply the ${display.monitor} monitor size.',
          409,
        );
      }
      final oldPeer = existing?.peer;
      _session = _HostSession(
        id,
        owner,
        device,
        transport,
        relay,
        source,
        display,
        peer,
        DateTime.now().add(leaseDuration),
      );
      if (existing == null) {
        source.dimensions?.addListener(_notify);
      }
      attached = true;
      desktop = null;
      peer = null;
      if (oldPeer != null) {
        unawaited(oldPeer.close().catchError((Object _) {}));
      }
      return {
        'answer': answer,
        if (display != null) ...{
          'frameRate': source.frameRate,
          'appliedDisplay': display.monitor.toJson(),
        },
      };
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
            _finishAttempt(attempt);
          }
        }
      }
    }
  }

  void _finishAttempt(_SessionAttempt attempt) {
    _attempt = null;
    attempt.finished.complete();
    _notify();
  }

  Future<void> shutdown() async {
    _closed = true;
    final attempt = _attempt;
    try {
      await endSession();
    } finally {
      try {
        await attempt?.finished.future;
        await _discardReservation();
      } finally {
        await usb.close();
      }
    }
  }
}

class _SessionAttempt {
  _SessionAttempt(this.id, this.owner, this.transport);

  final String id;
  final String owner;
  final LinkTransport transport;
  final finished = Completer<void>();
  bool cancelled = false;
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
    this.transport,
    this.relay,
    this.desktop,
    this.extendDisplay,
    this.peer,
    this.deadline,
  );

  final String id;
  final String owner;
  final String name;
  final LinkTransport transport;
  final UsbRelayLease? relay;
  final CapturedDesktop desktop;
  ExtendDisplay? extendDisplay;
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
