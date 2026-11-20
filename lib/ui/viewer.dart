import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../session/local_link.dart';
import '../session/receiver_controller.dart';
import 'shared.dart';

class Viewer extends StatelessWidget {
  const Viewer(this.receiver, {super.key});

  final ReceiverController receiver;

  Widget _video() {
    final stream = receiver.media;
    return stream == null
        ? const Center(child: CircularProgressIndicator(color: Colors.white))
        : _RenderedStream(
            key: ObjectKey(stream),
            stream: stream,
            onFirstFrame: receiver.videoStarted,
          );
  }

  @override
  Widget build(BuildContext context) {
    final device = receiver.selected?.name ?? 'Computer';
    final failed = receiver.state == ReceiverState.failed;
    final status = switch (receiver.state) {
      ReceiverState.idle => 'Disconnected',
      ReceiverState.connecting => 'Connecting…',
      ReceiverState.connected => 'Connected',
      ReceiverState.reconnecting => 'Reconnecting…',
      ReceiverState.failed => 'Connection lost',
    };
    final controls = Wrap(
      spacing: 8,
      runSpacing: 4,
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (failed)
          FilledButton(onPressed: receiver.connect, child: const Text('Retry')),
        TextButton(
          style: TextButton.styleFrom(foregroundColor: Colors.white).copyWith(
            side: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.focused)
                  ? const BorderSide(color: Colors.white, width: 2)
                  : null,
            ),
          ),
          onPressed: receiver.disconnect,
          child: Text(failed ? 'Choose another computer' : 'Disconnect'),
        ),
      ],
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(receiver.disconnect());
      },
      child: Scaffold(
        backgroundColor: charcoal,
        body: DisplayFeatureSubScreen(
          anchorPoint: largestPane(MediaQuery.of(context)).center,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: LayoutBuilder(
                builder: (context, bounds) {
                  final statusWidget = Semantics(
                    liveRegion: true,
                    child: Text(
                      '$device · ${modeName(receiver.mode == DisplayMode.extend)} · $status',
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: silver),
                    ),
                  );
                  if (bounds.maxHeight < 150) {
                    return Stack(
                      children: [
                        if (!failed) Positioned.fill(child: _video()),
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: ColoredBox(color: charcoal, child: controls),
                        ),
                      ],
                    );
                  }
                  return Column(
                    children: [
                      const SizedBox(height: 8),
                      statusWidget,
                      Expanded(
                        child: failed
                            ? Center(
                                child: Text(
                                  receiver.message ?? status,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: Colors.white),
                                ),
                              )
                            : _video(),
                      ),
                      controls,
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RenderedStream extends StatefulWidget {
  const _RenderedStream({
    required super.key,
    required this.stream,
    required this.onFirstFrame,
  });

  final MediaStream stream;
  final VoidCallback onFirstFrame;

  @override
  State<_RenderedStream> createState() => _RenderedStreamState();
}

class _RenderedStreamState extends State<_RenderedStream> {
  final _renderer = RTCVideoRenderer();
  late final Future<void> _initialize;

  @override
  void initState() {
    super.initState();
    _renderer.onFirstFrameRendered = () {
      if (mounted) widget.onFirstFrame();
    };
    _initialize = _renderer.initialize().then((_) {
      if (mounted) _renderer.srcObject = widget.stream;
    });
  }

  @override
  void dispose() {
    _renderer.onFirstFrameRendered = null;
    unawaited(
      _initialize.then((_) => _renderer.dispose()).catchError((Object _) {}),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _initialize,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return const Center(
          child: Text(
            'The video viewer could not start.',
            style: TextStyle(color: Colors.white),
          ),
        );
      }
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(
          child: CircularProgressIndicator(color: Colors.white),
        );
      }
      return RTCVideoView(_renderer);
    },
  );
}

Rect largestPane(MediaQueryData media) {
  final bounds = Offset.zero & media.size;
  final panes = DisplayFeatureSubScreen.subScreensInBounds(
    bounds,
    DisplayFeatureSubScreen.avoidBounds(media),
  );
  return panes.fold(bounds, (Rect best, Rect pane) {
    final area = pane.width * pane.height;
    final bestArea = best.width * best.height;
    if (best == bounds ||
        area > bestArea ||
        (area == bestArea &&
            (pane.top < best.top ||
                (pane.top == best.top && pane.left < best.left)))) {
      return pane;
    }
    return best;
  });
}
