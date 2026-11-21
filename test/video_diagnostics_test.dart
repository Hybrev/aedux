import 'package:aedux/session/video_diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

void main() {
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
