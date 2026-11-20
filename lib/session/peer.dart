import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'local_link.dart';

Future<RTCPeerConnection> createLocalPeer() => createPeerConnection({
  'iceServers': <Map<String, Object>>[],
  'sdpSemantics': 'unified-plan',
});

Future<String> localDescription(
  RTCPeerConnection peer,
  RTCSessionDescription description,
) async {
  final gathered = Completer<void>();
  peer.onIceGatheringState = (state) {
    if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
        !gathered.isCompleted) {
      gathered.complete();
    }
  };
  try {
    await peer.setLocalDescription(description);
    if (peer.iceGatheringState !=
        RTCIceGatheringState.RTCIceGatheringStateComplete) {
      await gathered.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      );
    }

    final sdp = (await peer.getLocalDescription())?.sdp;
    if (sdp == null || !sdp.contains('a=candidate:')) {
      throw const LinkException(
        'No local media connection could be established.',
        503,
      );
    }
    return sdp;
  } finally {
    peer.onIceGatheringState = null;
  }
}

Future<void> closePeer(RTCPeerConnection? peer) async {
  if (peer == null) return;
  peer.onConnectionState = null;
  peer.onTrack = null;
  try {
    await peer.close();
  } finally {
    await peer.dispose();
  }
}
