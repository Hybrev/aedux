import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../platform/receiver_device_name.dart';
import 'display_size.dart';
import 'local_link.dart';
import 'receiver_connection.dart';
import 'receiver_performance.dart';
import 'receiver_session.dart';

export 'receiver_connection.dart' show ApprovedConnection;
export 'receiver_session.dart' show ReceiverState;

enum ConnectionStep { waitingForQr, scanQr, waitingForApproval }

class ReceiverController extends ChangeNotifier {
  ReceiverController({
    this._scan = LocalDiscovery.scan,
    LocalClient Function(HostAddress) openClient = LocalClient.new,
    ReceiverSession? session,
  }) : _openClient = openClient,
       _session = session ?? ReceiverSession(clientFor: openClient) {
    _session.addListener(_notify);
  }

  final Future<List<DiscoveredHost>> Function() _scan;
  final LocalClient Function(HostAddress) _openClient;
  final ReceiverSession _session;
  List<DiscoveredHost> nearby = const [];
  bool searching = false;
  bool _closed = false;
  ReceiverConnectionAttempt? _attempt;
  Timer? _qrDeadline;
  ConnectionStep? connectionStep;
  String? get pendingComputer => _attempt?.computer;
  String? get nearbyRequest => _attempt?.nearby == true ? _attempt?.id : null;
  String? get expectedQrPin =>
      _attempt?.nearby == true ? _attempt?.host.pin : null;
  String? get computerName => _session.computerName;
  HostAddress? get activeHost => _session.endpoint;
  ReceiverState get state => _session.state;
  MediaStream? get media => _session.media;
  ValueListenable<ReceiverPerformance> get performance => _session.performance;
  String? _discoveryError;
  String? get message => _session.message ?? _discoveryError;
  bool get viewing => _session.viewing;
  LinkTransport get transport => _session.transport;

  void _notify() {
    if (!_closed) notifyListeners();
  }

  Future<void> initialize() => discover();

  Future<void> discover() async {
    if (_closed || searching) return;
    searching = true;
    _notify();
    try {
      final found = await _scan();
      if (!_closed) {
        nearby = found;
        _discoveryError = null;
      }
    } catch (_) {
      if (!_closed && _attempt == null && !viewing) {
        _discoveryError =
            'Discovery is unavailable. Use the connection QR or link.';
      }
    } finally {
      searching = false;
      _notify();
    }
  }

  Future<void> requestNearby(DiscoveredHost computer) async {
    if (_closed || _attempt != null || viewing) return;
    final attempt = _begin(computer.host, computer.name, nearby: true);
    try {
      final name = await readReceiverDeviceName();
      if (_attempt != attempt) return;
      final result = await attempt.request(null, name);
      if (_attempt != attempt) return;
      if (result['state'] != 'qrReady') {
        throw const LinkException('The computer did not generate a QR.');
      }
      connectionStep = ConnectionStep.scanQr;
      _qrDeadline = Timer(
        connectionWindow,
        () => _fail(
          attempt,
          const LinkException(
            'The connection invitation expired. Start again.',
          ),
        ),
      );
      _notify();
    } catch (failure) {
      _fail(attempt, failure);
    }
  }

  Future<void> connectQr(
    ConnectionInvite invite, {
    String? nearbyRequest,
    required DisplaySize? Function() readDisplaySize,
  }) async {
    if (_closed || viewing) return;
    final current = _attempt;
    if (nearbyRequest != null) {
      if (current == null ||
          current.id != nearbyRequest ||
          connectionStep != ConnectionStep.scanQr) {
        return;
      }
      if (invite.host.pin != current.host.pin ||
          invite.host.transport != current.host.transport) {
        _fail(
          current,
          const LinkException('Scan the QR on the selected computer.'),
        );
        return;
      }
    } else if (current != null) {
      return;
    }

    final attempt = current ?? _begin(invite.host, '', nearby: false);
    _qrDeadline?.cancel();
    connectionStep = ConnectionStep.waitingForApproval;
    _notify();
    try {
      final name = await readReceiverDeviceName();
      if (_attempt != attempt) return;
      final result = await attempt.request(invite.secret, name);
      if (_attempt != attempt) return;
      if (result['state'] != 'approved') {
        throw const LinkException('The computer did not approve Extend.');
      }
      final connection = ApprovedConnection(
        attempt.host,
        field(result, 'name', maxLength: 80),
        field(result, 'token', maxLength: 64),
      );
      attempt.close();
      _attempt = null;
      connectionStep = null;
      await _session.connect(
        connection,
        attempt.id,
        readDisplaySize: readDisplaySize,
      );
    } catch (failure) {
      _fail(attempt, failure);
    }
  }

  ReceiverConnectionAttempt _begin(
    HostAddress host,
    String computer, {
    required bool nearby,
  }) {
    final attempt = _attempt = ReceiverConnectionAttempt(
      host,
      computer,
      _openClient,
      nearby: nearby,
    );
    _session.message = null;
    connectionStep = nearby
        ? ConnectionStep.waitingForQr
        : ConnectionStep.waitingForApproval;
    _notify();
    return attempt;
  }

  void _fail(ReceiverConnectionAttempt attempt, Object failure) {
    if (_attempt != attempt) return;
    _session.message = failure is LinkException
        ? failure.message
        : 'Could not connect to the computer.';
    cancelConnection();
  }

  void cancelConnection() {
    _qrDeadline?.cancel();
    final attempt = _attempt;
    _attempt = null;
    connectionStep = null;
    if (attempt != null) unawaited(attempt.cancel());
    _notify();
  }

  Future<void> updateUsbAddress(String address) =>
      _session.updateUsbAddress(address);

  Future<void> disconnect() => _session.disconnect();

  void videoStarted() => _session.videoStarted();

  void setPerformanceHudEnabled(bool enabled) =>
      _session.setPerformanceHudEnabled(enabled);

  @override
  void dispose() {
    _closed = true;
    cancelConnection();
    _session.removeListener(_notify);
    _session.dispose();
    super.dispose();
  }
}
