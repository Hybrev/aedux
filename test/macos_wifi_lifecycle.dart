// Profile entry point for Mac host allocation checks with a local WebRTC receiver.
import 'dart:io';

import 'package:aedux/platform/desktop_capture.dart';
import 'package:aedux/session/display_size.dart';
import 'package:aedux/session/local_link.dart';
import 'package:aedux/session/peer.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final capture = DesktopCapture();
  try {
    stdout.writeln('Ready for initial allocation snapshot');
    await Future<void>.delayed(const Duration(seconds: 15));
    for (var cycle = 1; cycle <= 10; cycle++) {
      final desktop = await capture.start(
        DisplayMode.extend,
        null,
        resolution: StreamResolution.p720,
        extendSize: DisplaySize.parse({'width': 2160, 'height': 1854}),
      );
      RTCPeerConnection? receiver;
      HostPeer? sender;
      try {
        receiver = await createLocalPeer();
        final transceiver = await receiver.addTransceiver(
          kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
          init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
        );
        final codecs = (await getRtpReceiverCapabilities('video')).codecs ?? [];
        await transceiver.setCodecPreferences(
          codecs
              .where((c) => c.mimeType.toLowerCase() == 'video/h264')
              .toList(),
        );
        final offer = await localDescription(
          receiver,
          await receiver.createOffer(),
        );
        sender = await desktop.connect(offer);
        await receiver.setRemoteDescription(
          RTCSessionDescription(sender.answer, 'answer'),
        );
        final deadline = DateTime.now().add(const Duration(seconds: 12));
        while (await receiver.getConnectionState() !=
            RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          if (DateTime.now().isAfter(deadline)) {
            throw StateError('ICE did not connect in cycle $cycle');
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        // Resizing produces a fresh image even on an empty virtual desktop.
        await desktop.setResolution(StreamResolution.native);
        while (true) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          final stats = await receiver.getStats();
          if (stats.any(
            (s) =>
                s.type == 'inbound-rtp' &&
                s.values['frameWidth'] == 2160 &&
                s.values['frameHeight'] == 1854 &&
                (s.values['framesDecoded'] ?? 0) > 0,
          )) {
            break;
          }
          if (DateTime.now().isAfter(deadline)) {
            throw StateError('No decoded frame in cycle $cycle');
          }
        }
      } finally {
        try {
          await sender?.close();
        } finally {
          try {
            await closePeer(receiver);
          } finally {
            await desktop.close();
          }
        }
      }
      await Future<void>.delayed(const Duration(seconds: 2));
      stdout.writeln('Released cycle $cycle');
      if (cycle == 1 || cycle == 10) {
        await Future<void>.delayed(const Duration(seconds: 25));
      }
    }
    exit(0);
  } catch (error, trace) {
    stderr.writeln('Lifecycle check failed: $error\n$trace');
    exit(1);
  }
}
