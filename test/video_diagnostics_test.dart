import 'dart:async';

import 'package:aedux/session/receiver_performance.dart';
import 'package:aedux/session/video_diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

void main() {
  testWidgets('HUD samples the viewed stream and its selected pair', (
    tester,
  ) async {
    ReceiverPerformance reading = emptyReceiverPerformance;
    final sampler = ReceiverPerformanceSampler(
      trackId: () => 'screen',
      onSample: (sample) => reading = sample,
    );
    addTearDown(sampler.clear);

    void sample(int seconds, int decoded, int? rendered, {double rtt = .0124}) {
      sampler.sample(
        _performanceReports(seconds, decoded, rendered, rtt: rtt),
        'screen',
      );
    }

    sample(1, 20, 0);
    expect(reading, (fps: null, rendered: false, rttMs: 12.4));
    sample(2, 70, 0);
    expect(reading, (fps: 50.0, rendered: false, rttMs: 12.4));
    sample(3, 100, 28);
    expect(reading, (fps: 28.0, rendered: true, rttMs: 12.4));
    sample(4, 100, 28);
    expect(reading, (fps: 0.0, rendered: true, rttMs: 12.4));
    sample(4, 100, 28);
    expect(reading, emptyReceiverPerformance);
    sample(5, 4, 2, rtt: double.nan);
    expect(reading, emptyReceiverPerformance);
    sample(6, 22, null);
    expect(reading, (fps: 18.0, rendered: false, rttMs: 12.4));
    await tester.pump(const Duration(seconds: 3));
    expect(reading, emptyReceiverPerformance);
    sample(10, 160, null);
    expect(reading.fps, isNull);
    sampler.clear();
  });

  testWidgets('HUD shares the poller and drops reads from a previous run', (
    tester,
  ) async {
    final reads = <Completer<List<StatsReport>>>[];
    ReceiverPerformance reading = emptyReceiverPerformance;
    final diagnostics = VideoDiagnostics(() {
      final pending = Completer<List<StatsReport>>();
      reads.add(pending);
      return pending.future;
    }, outbound: false);
    ReceiverPerformanceSampler sampler() => ReceiverPerformanceSampler(
      trackId: () => 'screen',
      onSample: (sample) => reading = sample,
    );
    addTearDown(diagnostics.dispose);
    diagnostics.setPerformanceSampler(sampler());
    expect(reads, hasLength(1));
    await tester.pump(const Duration(seconds: 2));
    expect(reads, hasLength(1));
    diagnostics.setPerformanceSampler(null);
    diagnostics.setPerformanceSampler(sampler());
    reads[0].complete(_performanceReports(1, 30, null));
    await tester.pump();
    expect(reading, emptyReceiverPerformance);
    await tester.pump(const Duration(seconds: 1));
    expect(reads, hasLength(2));
    reads[1].complete(_performanceReports(2, 60, null));
    await tester.pump();
    expect(reading, (fps: null, rendered: false, rttMs: 12.4));
    await tester.pump(const Duration(seconds: 1));
    expect(reads, hasLength(3));
    await tester.pump(const Duration(seconds: 2));
    expect(reading, emptyReceiverPerformance);
    diagnostics.dispose();
    reads[2].complete(_performanceReports(3, 90, null));
    await tester.pump();
    expect(reading, emptyReceiverPerformance);
  });

  test('reports receiver metrics for the current interval', () {
    final previous = StatsReport('video', 'inbound-rtp', 1, {
      'packetsReceived': 100,
      'packetsLost': 10,
      'jitterBufferDelay': 1.0,
      'jitterBufferTargetDelay': 0.8,
      'jitterBufferMinimumDelay': 0.4,
      'jitterBufferEmittedCount': 50,
      'totalDecodeTime': 0.5,
      'framesDecoded': 50,
      'bytesReceived': 200,
      'framesRendered': 48,
      'framesDropped': 2,
      'freezeCount': 2,
      'totalFreezesDuration': 0.5,
    });
    final current = StatsReport('video', 'inbound-rtp', 2000001, {
      'frameWidth': 1920,
      'frameHeight': 1080,
      'framesPerSecond': 60,
      'packetsReceived': 190,
      'packetsLost': 20,
      'jitterBufferDelay': 2.0,
      'jitterBufferTargetDelay': 1.8,
      'jitterBufferMinimumDelay': 0.65,
      'jitterBufferEmittedCount': 100,
      'totalDecodeTime': 0.75,
      'framesDecoded': 100,
      'bytesReceived': 2000200,
      'framesRendered': 97,
      'framesDropped': 3,
      'decoderImplementation': 'hardware decoder',
      'freezeCount': 3,
      'totalFreezesDuration': 0.75,
    });
    expect(videoIntervalMetrics(current, previous), [
      '1920x1080',
      'fps=60.0',
      'frames_decoded=50',
      'decoded_fps=25.00',
      'rendered_fps=24.50',
      'mbps=8.00',
      'decoder=hardware decoder',
      'packet_loss_pct=10.00',
      'jitter_buffer_ms=20.00',
      'jitter_target_ms=20.00',
      'jitter_minimum_ms=5.00',
      'decode_ms=5.00',
      'frames_rendered=49',
      'frames_dropped=1',
      'freezes=1',
      'freeze_duration_ms=250.00',
    ]);
  });

  test('omits missing, reset, and zero-sample counters', () {
    final previous = StatsReport('video', 'inbound-rtp', 1, {
      'framesDropped': 9,
      'framesDecoded': 30,
      'totalDecodeTime': 1.0,
      'freezeCount': 5,
    });
    final current = StatsReport('video', 'inbound-rtp', 2000001, {
      'framesPerSecond': 30,
      'framesDropped': 1,
      'framesDecoded': 30,
      'totalDecodeTime': 1.0,
      'freezeCount': 0,
    });
    expect(videoIntervalMetrics(current, previous), [
      'fps=30.0',
      'frames_decoded=0',
      'decoded_fps=0.00',
    ]);
    expect(videoIntervalMetrics(current, null), ['fps=30.0']);
  });

  test('reports sender encode time only for the same stream', () {
    final previous = StatsReport('video', 'outbound-rtp', 1, {
      'totalEncodeTime': 0.5,
      'framesEncoded': 50,
      'totalPacketSendDelay': 0.5,
      'packetsSent': 240,
    });
    final values = {
      'encoderImplementation': 'VideoToolbox',
      'totalEncodeTime': 1.5,
      'framesEncoded': 250,
      'totalPacketSendDelay': 1.5,
      'packetsSent': 640,
    };
    expect(
      videoIntervalMetrics(
        StatsReport('video', 'outbound-rtp', 5000001, values),
        previous,
      ),
      [
        'frames_encoded=200',
        'encoded_fps=40.00',
        'encoder=VideoToolbox',
        'encode_ms=5.00',
        'send_queue_ms=2.50',
      ],
    );
    expect(
      videoIntervalMetrics(
        StatsReport('reconnected', 'outbound-rtp', 5000001, values),
        previous,
      ),
      ['encoder=VideoToolbox'],
    );
  });
}

List<StatsReport> _performanceReports(
  int seconds,
  int decoded,
  int? rendered, {
  double rtt = .0124,
}) {
  final timestamp = seconds * Duration.microsecondsPerSecond.toDouble();
  return [
    StatsReport('other-video', 'inbound-rtp', timestamp, {
      'kind': 'video',
      'trackIdentifier': 'camera',
      'framesDecoded': 5000,
    }),
    StatsReport('screen-video', 'inbound-rtp', timestamp, {
      'kind': 'video',
      'trackIdentifier': 'screen',
      'transportId': 'video-transport',
      'framesDecoded': decoded,
      'framesRendered': ?rendered,
    }),
    StatsReport('other-transport', 'transport', timestamp, {
      'selectedCandidatePairId': 'other-pair',
    }),
    StatsReport('video-transport', 'transport', timestamp, {
      'selectedCandidatePairId': 'video-pair',
    }),
    StatsReport('other-pair', 'candidate-pair', timestamp, {
      'currentRoundTripTime': .09,
    }),
    StatsReport('video-pair', 'candidate-pair', timestamp, {
      'currentRoundTripTime': rtt,
    }),
  ];
}
