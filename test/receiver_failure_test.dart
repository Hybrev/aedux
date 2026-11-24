import 'dart:async';

import 'package:aedux/session/display_size.dart';
import 'package:aedux/session/local_link.dart';
import 'package:aedux/session/receiver_connection.dart';
import 'package:aedux/session/receiver_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

class _Peer extends Fake implements RTCPeerConnection {
  _Peer({this.beforeOffer});

  final void Function()? beforeOffer;
  int closes = 0;
  int disposals = 0;
  final finishClose = Completer<void>();
  @override
  RTCIceGatheringState get iceGatheringState =>
      RTCIceGatheringState.RTCIceGatheringStateComplete;
  @override
  Future<RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async {
    beforeOffer?.call();
    return RTCSessionDescription('a=candidate:test', 'offer');
  }

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {}
  @override
  Future<RTCSessionDescription> getLocalDescription() async =>
      RTCSessionDescription('a=candidate:test', 'offer');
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
  final starts = <Json>[];
  Json? appliedDisplay;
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
    if (path == '/session/start') starts.add(data);
    return {'answer': 'answer', 'appliedDisplay': ?appliedDisplay};
  }

  @override
  void close() {}
}

void main() {
  for (final scenario in [
    'stable',
    'resized',
    'different host size',
    'old host',
  ]) {
    testWidgets(
      'Extend verifies the viewer and host size before connecting ($scenario)',
      (tester) async {
        const channel = MethodChannel('aedux/client_display');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          return call.method == 'physicalSize'
              ? {
                  'refreshRates': [60],
                }
              : null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final host = ApprovedConnection(
          HostAddress('127.0.0.1', 'a' * 64),
          'Mac',
          'token',
        );
        var size = DisplaySize.fromCapture(1080, 2400)!;
        final unfolded = DisplaySize.fromCapture(2160, 1856)!;
        final client = _Client()
          ..appliedDisplay = switch (scenario) {
            'old host' => null,
            'different host size' => size.toJson(),
            _ => unfolded.toJson(),
          };
        final peer = _Peer(beforeOffer: () => size = unfolded)
          ..finishClose.complete();
        final session = ReceiverSession(
          clientFor: (_) => client,
          createPeer: ({relay}) async => peer,
        );
        await session.connect(host, randomToken(), readDisplaySize: () => size);
        expect(client.starts.single['clientDisplay'], {
          ...unfolded.toJson(),
          'refreshRates': [60],
        });
        if (scenario == 'stable' || scenario == 'resized') {
          expect(session.state, ReceiverState.connecting);
          if (scenario == 'resized') {
            size = DisplaySize.fromCapture(1856, 2160)!;
          }
          session.media = _Media();
          session.videoStarted();
        }
        await tester.pump();
        if (scenario == 'stable') {
          expect(session.state, ReceiverState.connected);
          expect(client.ends, isEmpty);
        } else {
          expect(session.state, ReceiverState.failed);
          expect(
            session.message,
            contains(switch (scenario) {
              'resized' => 'screen size changed',
              'old host' => 'Update Aedux on the computer',
              _ => 'different Extend size',
            }),
          );
          expect(client.ends, [client.starts.single['session']]);
        }
        await session.disconnect();
        expect(peer.closes, 1);
        session.dispose();
      },
    );
  }

  for (final retry in [true, false]) {
    testWidgets(
      'terminal failure releases old peer exactly once on ${retry ? "retry" : "disconnect"}',
      (tester) async {
        const channel = MethodChannel('aedux/client_display');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (_) async => null);
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final host = ApprovedConnection(
          HostAddress('127.0.0.1', 'a' * 64),
          'Mac',
          'token',
        );
        final size = DisplaySize.fromCapture(1080, 2400)!;
        final client = _Client()..appliedDisplay = size.toJson();
        final peers = <_Peer>[];
        final session = ReceiverSession(
          clientFor: (_) => client,
          createPeer: ({relay}) async {
            final peer = _Peer();
            peers.add(peer);
            return peer;
          },
        );
        await session.connect(host, randomToken(), readDisplaySize: () => size);
        session.media = _Media();
        session.videoStarted();
        await tester.pump(const Duration(seconds: 6));
        expect(session.state, ReceiverState.failed);
        expect(session.media, isNull);
        expect(session.message, 'Lease expired');
        expect(peers.single.closes, 1);
        final next = retry
            ? session.connect(host, randomToken(), readDisplaySize: () => size)
            : session.disconnect();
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
