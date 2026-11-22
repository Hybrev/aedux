import 'dart:async';

import 'package:aedux/session/local_link.dart';
import 'package:aedux/session/paired_host.dart';
import 'package:aedux/session/receiver_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

class _Peer extends Fake implements RTCPeerConnection {
  int closes = 0;
  int disposals = 0;
  final finishClose = Completer<void>();
  @override
  RTCIceGatheringState get iceGatheringState =>
      RTCIceGatheringState.RTCIceGatheringStateComplete;
  @override
  Future<RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async => RTCSessionDescription('a=candidate:test', 'offer');
  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {}
  @override
  Future<RTCSessionDescription> getLocalDescription() => createOffer();
  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async {}
  @override
  Future<List<StatsReport>> getStats([MediaStreamTrack? track]) async => [];
  @override
  Future<void> close() async {
    closes++;
    await finishClose.future;
  }

  @override
  Future<void> dispose() async {
    disposals++;
  }

  @override
  dynamic noSuchMethod(Invocation call) =>
      call.isSetter ? null : super.noSuchMethod(call);
}

class _Media extends Fake implements MediaStream {}

class _Client extends Fake implements LocalClient {
  final ends = <Object?>[];
  @override
  Future<Json> post(
    String path,
    Json data, {
    String? token,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (path == '/session/keepalive') {
      throw const LinkException('Lease expired', 410);
    }
    if (path == '/session/end') ends.add(data['session']);
    return {'answer': 'answer'};
  }

  @override
  void close() {}
}

void main() {
  for (final retry in [true, false]) {
    testWidgets(
      'terminal failure releases old peer exactly once on ${retry ? "retry" : "disconnect"}',
      (tester) async {
        final host = PairedHost(
          HostAddress('127.0.0.1', 'a' * 64),
          'Mac',
          'token',
        );
        final client = _Client();
        final peers = <_Peer>[];
        final session = ReceiverSession(
          () => host,
          () => DisplayMode.mirror,
          clientFor: (_) => client,
          createPeer: ({relay}) async {
            final peer = _Peer();
            peers.add(peer);
            return peer;
          },
        );
        await session.connect();
        session.media = _Media();
        session.videoStarted();
        await tester.pump(const Duration(seconds: 6));
        expect(session.state, ReceiverState.failed);
        expect(session.media, isNull);
        expect(session.message, 'Lease expired');
        expect(peers.single.closes, 1);
        final next = retry ? session.connect() : session.disconnect();
        await tester.pump();
        expect(peers, hasLength(1));
        peers.first.finishClose.complete();
        await next;
        expect(peers.first.disposals, 1);
        expect(client.ends, hasLength(1));
        if (retry) {
          expect(peers, hasLength(2));
          peers.last.finishClose.complete();
        }
        await session.disconnect();
        expect(peers.first.closes, 1);
        session.dispose();
      },
    );
  }
}
