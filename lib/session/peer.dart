import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'local_link.dart';

class RelayCredentials {
  const RelayCredentials(this.url, this.username, this.password);

  factory RelayCredentials.fromJson(Json data) => RelayCredentials(
    field(data, 'url'),
    field(data, 'username'),
    field(data, 'password'),
  );

  final String url;
  final String username;
  final String password;

  Json toJson() => {'url': url, 'username': username, 'password': password};
}

Future<RTCPeerConnection> createLocalPeer({RelayCredentials? relay}) =>
    createPeerConnection({
      'iceServers': [
        if (relay != null)
          {
            'urls': relay.url,
            'username': relay.username,
            'credential': relay.password,
          },
      ],
      if (relay != null) 'iceTransportPolicy': 'relay',
      'sdpSemantics': 'unified-plan',
    });

void requireUsbCandidates(String description, String address) {
  final candidates = description
      .split(RegExp(r'\r?\n'))
      .where((line) => line.startsWith('a=candidate:'));
  if (candidates.isEmpty ||
      candidates.any((line) {
        final fields = line.split(RegExp(r'\s+'));
        return fields.length < 8 ||
            fields[2].toLowerCase() != 'udp' ||
            fields[4] != address ||
            fields[6] != 'typ' ||
            fields[7] != 'relay';
      })) {
    throw const LinkException('Could not establish the USB video path.', 503);
  }
}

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
