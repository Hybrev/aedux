import 'dart:math' as math;

import 'package:flutter_webrtc/flutter_webrtc.dart';

/// One instance per Mac Wi-Fi video sender. Bitrate limits are bits per second.
class WifiSenderQueue {
  WifiSenderQueue(
    this.applyLimit, {
    this.frameRate = 60,
    this.lowLatency = false,
    this.maximumBitrate,
    this.minimumBitrate = 1,
  });

  final Future<bool> Function(int bitrate) applyLimit;
  final int frameRate;
  final bool lowLatency;
  final int? maximumBitrate;
  final int minimumBitrate;
  int? _limit;
  int _highSamples = 0;
  double _healthyMicros = 0;

  void resetSamples() {
    _highSamples = 0;
    _healthyMicros = 0;
  }

  Future<void> sample(StatsReport current, StatsReport? previous) async {
    final elapsed =
        current.timestamp - (previous?.timestamp ?? current.timestamp);
    final bytes = statsDelta(current, previous, 'bytesSent');
    final packets = statsDelta(current, previous, 'packetsSent');
    final delay = statsDelta(current, previous, 'totalPacketSendDelay');
    final frames = statsDelta(current, previous, 'framesEncoded');
    if (!elapsed.isFinite ||
        elapsed <= 0 ||
        elapsed > 4000000 ||
        bytes == null ||
        bytes <= 0 ||
        packets == null ||
        packets <= 0 ||
        delay == null ||
        frames == null ||
        frames <= elapsed / Duration.microsecondsPerSecond) {
      resetSamples();
      return;
    }

    final queueMs = delay * 1000 / packets;
    final highMs = lowLatency ? 2000 / frameRate : 50;
    final healthyMs = lowLatency ? 1000 / frameRate : 20;
    _highSamples = queueMs > highMs ? _highSamples + 1 : 0;
    _healthyMicros = queueMs < healthyMs ? _healthyMicros + elapsed : 0;
    final ceiling = maximumBitrate ?? 0x7fffffff;
    final limit = _limit;
    int next;
    if (_highSamples >= 2) {
      final measuredBps = bytes * 8 * Duration.microsecondsPerSecond / elapsed;
      next = (measuredBps * 0.8).round().clamp(
        minimumBitrate,
        limit ?? ceiling,
      );
    } else if (_healthyMicros >= 10 * Duration.microsecondsPerSecond &&
        limit != null) {
      next = math.min(ceiling, math.max(limit + 1, (limit * 1.2).round()));
    } else {
      return;
    }
    resetSamples();
    if (next != limit && await applyLimit(next)) _limit = next;
  }
}

num? statsDelta(StatsReport current, StatsReport? previous, String key) {
  if (previous == null ||
      current.id != previous.id ||
      current.type != previous.type ||
      current.timestamp <= previous.timestamp) {
    return null;
  }
  final now = current.values[key];
  final before = previous.values[key];
  return now is num &&
          before is num &&
          now.isFinite &&
          before.isFinite &&
          now >= before
      ? now - before
      : null;
}
