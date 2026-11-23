import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'receiver_performance.dart';
import 'wifi_sender_queue.dart';

const videoDiagnosticsEnabled = !kReleaseMode;
const captureFrameRate =
    videoDiagnosticsEnabled &&
        int.fromEnvironment('AEDUX_CAPTURE_FPS', defaultValue: 60) == 30
    ? 30
    : 60;

class VideoDiagnostics {
  VideoDiagnostics(
    this._readStats, {
    required bool outbound,
    this.usb = false,
    this.wifiQueue,
  }) : _type = outbound ? 'outbound-rtp' : 'inbound-rtp',
       _label = outbound ? 'sender' : 'receiver' {
    _schedule();
  }

  final Future<List<StatsReport>> Function() _readStats;
  final String _type;
  final String _label;
  final bool usb;
  final WifiSenderQueue? wifiQueue;
  String? _selectedPair;
  Timer? _timer;
  ReceiverPerformanceSampler? _performance;
  bool _disposed = false;
  Map<String, StatsReport> _previous = {};
  bool _sampling = false;

  void setPerformanceSampler(ReceiverPerformanceSampler? sampler) {
    if (identical(_performance, sampler)) return;
    _performance?.clear();
    _performance = sampler;
    _schedule();
    if (sampler != null) unawaited(_sample());
  }

  void _schedule() {
    _timer?.cancel();
    if (_performance == null && !videoDiagnosticsEnabled && wifiQueue == null) {
      _timer = null;
      return;
    }
    final queue = wifiQueue;
    final seconds = _performance != null
        ? 1
        : queue == null
        ? 6
        : queue.lowLatency
        ? 1
        : 2;
    _timer = Timer.periodic(
      Duration(seconds: seconds),
      (_) => unawaited(_sample()),
    );
  }

  Future<void> _sample() async {
    if (_disposed || _sampling) return;
    _sampling = true;
    final performance = _performance;
    try {
      final trackId = performance?.trackId();
      final reports = await _readStats();
      if (_disposed) return;
      if (performance != null &&
          identical(performance, _performance) &&
          trackId == performance.trackId()) {
        final reading = performance.sample(reports, trackId);
        if (reading.rttMs case final double rtt when videoDiagnosticsEnabled) {
          debugPrint('Aedux receiver video rtt_ms=${rtt.toStringAsFixed(1)}');
        }
      }
      if (!videoDiagnosticsEnabled && wifiQueue == null) return;
      if (usb && videoDiagnosticsEnabled) _logUsbPair(reports);
      final path = wifiQueue != null && videoDiagnosticsEnabled
          ? _wifiPath(reports)
          : '';
      final current = <String, StatsReport>{};
      for (final report in reports) {
        final values = report.values;
        if (report.type != _type ||
            (values['kind'] ?? values['mediaType'] ?? 'video') != 'video') {
          continue;
        }
        current[report.id] = report;
        final previous = _previous[report.id];
        if (wifiQueue != null) {
          await wifiQueue!.sample(report, previous);
          if (_disposed) return;
        }
        if (!videoDiagnosticsEnabled) continue;
        final metrics = videoIntervalMetrics(report, previous);
        if (metrics.isNotEmpty) {
          debugPrint('Aedux $_label video ${metrics.join(' ')}$path');
        }
      }
      if (current.isEmpty) wifiQueue?.resetSamples();
      _previous = current;
    } catch (_) {
      _previous.clear();
      wifiQueue?.resetSamples();
      if (identical(performance, _performance)) performance?.clear();
      // Stats can become unavailable while the peer is closing.
    } finally {
      _sampling = false;
    }
  }

  String _wifiPath(List<StatsReport> reports) {
    final byId = {for (final report in reports) report.id: report};
    for (final transport in reports.where((r) => r.type == 'transport')) {
      final pair = byId[transport.values['selectedCandidatePairId']]?.values;
      if (pair == null) continue;
      final rtt = pair['currentRoundTripTime'];
      final bandwidth = pair['availableOutgoingBitrate'];
      return [
        if (rtt is num) ' rtt_ms=${(rtt * 1000).toStringAsFixed(1)}',
        if (bandwidth is num) ' available_bps=${bandwidth.round()}',
      ].join();
    }
    return '';
  }

  void _logUsbPair(List<StatsReport> reports) {
    final byId = {for (final report in reports) report.id: report};
    for (final report in reports) {
      if (report.type != 'transport') continue;
      final id = report.values['selectedCandidatePairId'];
      if (id == _selectedPair || id is! String) continue;
      final pair = byId[id]?.values;
      final local = byId[pair?['localCandidateId']]?.values;
      final remote = byId[pair?['remoteCandidateId']]?.values;
      if (local == null || remote == null) continue;
      _selectedPair = id;
      debugPrint(
        'Aedux USB: ICE local=${local['candidateType']} '
        'remote=${remote['candidateType']} '
        'relay_protocol=${local['relayProtocol'] ?? local['protocol']}',
      );
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _performance?.clear();
    _performance = null;
  }
}

@visibleForTesting
List<String> videoIntervalMetrics(StatsReport current, StatsReport? previous) {
  final values = current.values;
  if (previous != null &&
      (previous.id != current.id ||
          previous.type != current.type ||
          current.timestamp <= previous.timestamp)) {
    previous = null;
  }

  num? delta(String key) => statsDelta(current, previous, key);

  final metrics = <String>[];
  void add(String key, num? value, int decimals) {
    if (value != null && value.isFinite) {
      metrics.add('$key=${value.toStringAsFixed(decimals)}');
    }
  }

  void duration(String key, String time, String count) {
    final seconds = delta(time);
    final samples = delta(count);
    if (seconds != null && samples != null && samples > 0) {
      add(key, seconds * 1000 / samples, 2);
    }
  }

  final width = values['frameWidth'];
  final height = values['frameHeight'];
  if (width is num && height is num) {
    metrics.add('${width.toInt()}x${height.toInt()}');
  }
  final fps = values['framesPerSecond'];
  if (fps is num) add('fps', fps, 1);
  final outbound = current.type == 'outbound-rtp';
  final frameCount = delta(outbound ? 'framesEncoded' : 'framesDecoded');
  add(outbound ? 'frames_encoded' : 'frames_decoded', frameCount, 0);
  if (previous != null) {
    final microseconds = current.timestamp - previous.timestamp;
    if (microseconds.isFinite && microseconds > 0) {
      add(
        outbound ? 'encoded_fps' : 'decoded_fps',
        videoFramesPerSecond(
          current,
          previous,
          outbound ? 'framesEncoded' : 'framesDecoded',
        ),
        2,
      );
      if (!outbound) {
        add(
          'rendered_fps',
          videoFramesPerSecond(current, previous, 'framesRendered'),
          2,
        );
      }
      final bytes = delta(outbound ? 'bytesSent' : 'bytesReceived');
      if (bytes != null) add('mbps', bytes * 8 / microseconds, 2);
    }
  }
  final implementation =
      values[outbound ? 'encoderImplementation' : 'decoderImplementation'];
  if (implementation is String && implementation.isNotEmpty) {
    metrics.add('${outbound ? 'encoder' : 'decoder'}=$implementation');
  }
  if (outbound) {
    duration('encode_ms', 'totalEncodeTime', 'framesEncoded');
    duration('send_queue_ms', 'totalPacketSendDelay', 'packetsSent');
    return metrics;
  }

  final received = delta('packetsReceived');
  final lost = delta('packetsLost');
  if (received != null && lost != null && received + lost > 0) {
    add('packet_loss_pct', 100 * lost / (received + lost), 2);
  }
  duration('jitter_buffer_ms', 'jitterBufferDelay', 'jitterBufferEmittedCount');
  duration(
    'jitter_target_ms',
    'jitterBufferTargetDelay',
    'jitterBufferEmittedCount',
  );
  duration(
    'jitter_minimum_ms',
    'jitterBufferMinimumDelay',
    'jitterBufferEmittedCount',
  );
  duration('decode_ms', 'totalDecodeTime', 'framesDecoded');
  add('frames_rendered', delta('framesRendered'), 0);
  add('frames_dropped', delta('framesDropped'), 0);
  add('freezes', delta('freezeCount'), 0);
  final freezeSeconds = delta('totalFreezesDuration');
  if (freezeSeconds != null) add('freeze_duration_ms', freezeSeconds * 1000, 2);
  return metrics;
}
