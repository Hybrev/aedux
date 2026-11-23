import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'wifi_sender_queue.dart' show statsDelta;

typedef ReceiverPerformance = ({double? fps, bool rendered, double? rttMs});

const ReceiverPerformance emptyReceiverPerformance = (
  fps: null,
  rendered: false,
  rttMs: null,
);

const _expiry = Duration(seconds: 3);

class ReceiverPerformanceSampler {
  ReceiverPerformanceSampler({required this.trackId, required this.onSample});

  final String? Function() trackId;
  final void Function(ReceiverPerformance) onSample;
  StatsReport? _previousVideo;
  StatsReport? _previousPair;
  String? _track;
  bool _rendered = false;
  Timer? _expiryTimer;

  ReceiverPerformance sample(List<StatsReport> reports, String? track) {
    if (track != _track) clear();
    _track = track;
    final video = track == null ? null : _videoReport(reports, track);
    final pair = video == null ? null : _candidatePair(reports, video);
    final previous = _previousVideo;
    double? fps;
    if (video != null) {
      final baseline =
          previous != null &&
              video.timestamp - previous.timestamp <= _expiry.inMicroseconds
          ? previous
          : null;
      final renderedFps = videoFramesPerSecond(
        video,
        baseline,
        'framesRendered',
      );
      if (renderedFps == null) {
        _rendered = false;
      } else if (renderedFps > 0) {
        _rendered = true;
      }
      fps = _rendered
          ? renderedFps
          : videoFramesPerSecond(video, baseline, 'framesDecoded');
    } else {
      _rendered = false;
    }
    final rtt = pair?.values['currentRoundTripTime'];
    final previousPair = _previousPair;
    final rttMs =
        pair != null &&
            (previousPair == null ||
                pair.id != previousPair.id ||
                pair.timestamp > previousPair.timestamp) &&
            rtt is num &&
            rtt >= 0 &&
            (rtt * 1000).isFinite
        ? rtt * 1000.0
        : null;
    if (video == null ||
        previous == null ||
        video.id != previous.id ||
        video.timestamp > previous.timestamp) {
      _previousVideo = video;
    }
    if (pair == null ||
        previousPair == null ||
        pair.id != previousPair.id ||
        pair.timestamp > previousPair.timestamp) {
      _previousPair = pair;
    }
    final reading = (fps: fps, rendered: _rendered, rttMs: rttMs);
    onSample(reading);
    _expiryTimer?.cancel();
    _expiryTimer = Timer(_expiry, clear);
    return reading;
  }

  void clear() {
    _expiryTimer?.cancel();
    _expiryTimer = null;
    _previousVideo = null;
    _previousPair = null;
    _track = null;
    _rendered = false;
    onSample(emptyReceiverPerformance);
  }
}

StatsReport? _videoReport(List<StatsReport> reports, String track) {
  StatsReport? untagged;
  var count = 0;
  for (final report in reports) {
    if (report.type != 'inbound-rtp' || !report.timestamp.isFinite) continue;
    final kind = report.values['kind'] ?? report.values['mediaType'];
    if (kind != 'video' &&
        !(kind == null && report.values.containsKey('framesDecoded'))) {
      continue;
    }
    final identifier = report.values['trackIdentifier'];
    if (identifier == track) return report;
    if (identifier == null) untagged = report;
    count++;
  }
  return count == 1 ? untagged : null;
}

StatsReport? _candidatePair(List<StatsReport> reports, StatsReport video) {
  final transportId = video.values['transportId'];
  Object? selected;
  for (final report in reports) {
    if (report.type != 'transport' ||
        (transportId != null && report.id != transportId)) {
      continue;
    }
    final pairId = report.values['selectedCandidatePairId'];
    if (pairId is! String) continue;
    if (selected != null && selected != pairId) return null;
    selected = pairId;
  }
  for (final report in reports) {
    if (report.type == 'candidate-pair' &&
        report.id == selected &&
        report.timestamp.isFinite) {
      return report;
    }
  }
  return null;
}

double? videoFramesPerSecond(
  StatsReport current,
  StatsReport? previous,
  String counter,
) {
  final delta = statsDelta(current, previous, counter);
  if (delta == null || previous == null) return null;
  if ((previous.values[counter] as num) < 0) return null;
  final elapsed = current.timestamp - previous.timestamp;
  if (!elapsed.isFinite || elapsed <= 0) return null;
  final rate = delta * Duration.microsecondsPerSecond / elapsed;
  return rate.isFinite ? rate : null;
}
