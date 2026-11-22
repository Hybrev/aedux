import 'dart:async';

import 'package:aedux/session/video_diagnostics.dart';
import 'package:aedux/session/wifi_sender_queue.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

StatsReport point(
  int tick, {
  int delayMs = 60,
  String id = 'v',
  int frames = 120,
}) => StatsReport(id, 'outbound-rtp', tick * 2000000.0, {
  'kind': 'video',
  'bytesSent': tick * 1000000,
  'packetsSent': tick * 100,
  'totalPacketSendDelay': tick * 100 * delayMs / 1000,
  'framesEncoded': tick * frames,
});

void main() {
  late List<int> limits;
  late WifiSenderQueue queue;
  setUp(() {
    limits = [];
    queue = WifiSenderQueue((limit) async {
      limits.add(limit);
      return true;
    });
  });
  Future<void> step(int i, {int delay = 60}) =>
      queue.sample(point(i, delayMs: delay), point(i - 1, delayMs: delay));

  test(
    'cuts measured 4 Mbps by 20% then recovers after ten healthy seconds',
    () async {
      await step(1);
      expect(limits, isEmpty);
      await step(2);
      expect(limits, [3200000]);
      for (var i = 3; i <= 6; i++) {
        await step(i, delay: 12);
      }
      expect(limits, [3200000]);
      await step(7, delay: 12);
      expect(limits, [3200000, 3840000]);
    },
  );

  test(
    'idle, missing, reset, and different streams break consecutive samples',
    () async {
      for (final invalid in [
        point(2, frames: 0),
        StatsReport('v', 'outbound-rtp', 4000000, {}),
        point(0),
        point(2, id: 'new'),
        point(10),
      ]) {
        await step(1);
        await queue.sample(invalid, point(1));
        await step(3);
        expect(limits, isEmpty);
        queue.resetSamples();
      }
    },
  );

  testWidgets(
    'pending update stays on old peer while replacement starts uncapped',
    (tester) async {
      final pending = Completer<bool>();
      var reads = 0;
      final old = VideoDiagnostics(
        () async => [point(++reads)],
        outbound: true,
        wifiQueue: WifiSenderQueue((limit) {
          limits.add(limit);
          return pending.future;
        }),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(seconds: 2));
      }
      expect(reads, 3);
      expect(limits, [3200000]);
      old.dispose();
      var newReads = 0;
      final replacement = VideoDiagnostics(
        () async => [point(++newReads)],
        outbound: true,
        wifiQueue: queue,
      );
      await tester.pump(const Duration(seconds: 2));
      pending.complete(true);
      await tester.pump(const Duration(seconds: 2));
      expect(limits, [3200000]);
      await tester.pump(const Duration(seconds: 2));
      expect(limits, [3200000, 3200000]);
      replacement.dispose();
    },
  );
}
