import 'package:aedux/session/video_diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

void main() {
  test('reports receiver metrics for the current interval', () {
    final previous = StatsReport('video', 'inbound-rtp', 1, {
      'packetsReceived': 100,
      'packetsLost': 10,
      'jitterBufferDelay': 1.0,
      'jitterBufferEmittedCount': 50,
      'totalDecodeTime': 0.5,
      'framesDecoded': 50,
      'framesDropped': 2,
    });
    final current = StatsReport('video', 'inbound-rtp', 2, {
      'frameWidth': 1920,
      'frameHeight': 1080,
      'framesPerSecond': 60,
      'packetsReceived': 190,
      'packetsLost': 20,
      'jitterBufferDelay': 2.0,
      'jitterBufferEmittedCount': 100,
      'totalDecodeTime': 0.75,
      'framesDecoded': 100,
      'framesDropped': 3,
    });
    expect(videoIntervalMetrics(current, previous), [
      '1920x1080',
      'fps=60.0',
      'packet_loss_pct=10.00',
      'jitter_buffer_ms=20.00',
      'decode_ms=5.00',
      'frames_dropped=1',
    ]);
  });

  test('omits missing, reset, and zero-sample counters', () {
    final previous = StatsReport('video', 'inbound-rtp', 1, {
      'framesDropped': 9,
      'framesDecoded': 30,
      'totalDecodeTime': 1.0,
    });
    final current = StatsReport('video', 'inbound-rtp', 2, {
      'framesPerSecond': 30,
      'framesDropped': 1,
      'framesDecoded': 30,
      'totalDecodeTime': 1.0,
    });
    expect(videoIntervalMetrics(current, previous), ['fps=30.0']);
    expect(videoIntervalMetrics(current, null), ['fps=30.0']);
  });

  test('reports sender encode time only for the same stream', () {
    final previous = StatsReport('video', 'outbound-rtp', 1, {
      'totalEncodeTime': 0.5,
      'framesEncoded': 50,
    });
    final values = {'totalEncodeTime': 1.5, 'framesEncoded': 250};
    expect(
      videoIntervalMetrics(
        StatsReport('video', 'outbound-rtp', 2, values),
        previous,
      ),
      ['encode_ms=5.00'],
    );
    expect(
      videoIntervalMetrics(
        StatsReport('reconnected', 'outbound-rtp', 2, values),
        previous,
      ),
      isEmpty,
    );
  });
}
