import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../session/local_link.dart';
import '../session/receiver_controller.dart';
import 'shared.dart';

class Viewer extends StatelessWidget {
  const Viewer(this.receiver, {super.key, required this.onDisconnect});

  final ReceiverController receiver;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    final device = receiver.selected?.name ?? 'Computer';
    final surfaces = CloudSurfaces.of(context);
    final anchor = largestPane(MediaQuery.of(context)).center;
    final status = switch (receiver.state) {
      ReceiverState.idle => ('Disconnected', Icons.link_off),
      ReceiverState.connecting => ('Connecting…', Icons.timelapse),
      ReceiverState.connected => ('Connected', Icons.check),
      ReceiverState.reconnecting => ('Reconnecting…', Icons.sync),
      ReceiverState.failed => ('Connection lost', Icons.warning_amber_outlined),
    };

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onDisconnect();
      },
      child: receiver.state == ReceiverState.failed
          ? DisplayFeatureSubScreen(
              anchorPoint: anchor,
              child: SetupPage(
                title: status.$1,
                sections: [
                  StatusPanel(
                    title: device,
                    icon: status.$2,
                    detail: receiver.message ?? 'Could not connect to $device.',
                    action: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        CloudButton(
                          onPressed: receiver.connect,
                          child: const Text('Retry'),
                        ),
                        CloudButton(
                          variant: CloudButtonVariant.text,
                          onPressed: onDisconnect,
                          child: const Text('Choose another device'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            )
          : Scaffold(
              backgroundColor: surfaces.viewer,
              body: DisplayFeatureSubScreen(
                anchorPoint: anchor,
                child: SafeArea(
                  minimum: const EdgeInsets.all(16),
                  child: _ViewerLayout(
                    header: Wrap(
                      spacing: 16,
                      runSpacing: 4,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        StatusText(status.$1, icon: status.$2, color: Colors.white),
                        Text(
                          '${modeName(receiver.mode == DisplayMode.extend)} · Wi-Fi',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: surfaces.viewerSecondary,
                          ),
                        ),
                      ],
                    ),
                    stage: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: ColoredBox(
                        color: surfaces.viewerStage,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (receiver.media case final stream?)
                              _RenderedStream(
                                key: ObjectKey(stream),
                                stream: stream,
                                onFirstFrame: receiver.videoStarted,
                              ),
                            if (receiver.state == ReceiverState.reconnecting)
                              _ViewerProgress(
                                label: 'Trying to resume the session with $device.',
                                indicator: Icons.sync,
                              )
                            else if (receiver.media == null)
                              _ViewerProgress(label: 'Opening the display on $device.'),
                          ],
                        ),
                      ),
                    ),
                    controls: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: CloudButton(
                        variant: CloudButtonVariant.viewer,
                        onPressed: onDisconnect,
                        child: const Text('Disconnect'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

class _ViewerLayout extends StatelessWidget {
  const _ViewerLayout({
    required this.header,
    required this.stage,
    required this.controls,
  });

  final Widget header;
  final Widget stage;
  final Widget controls;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
      final compact = bounds.maxHeight < 180 + 48 * textScale;
      final content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          header,
          if (compact)
            SizedBox(height: 136, child: stage)
          else
            Expanded(child: stage),
          controls,
        ],
      );
      return compact ? SingleChildScrollView(child: content) : content;
    },
  );
}

class _ViewerProgress extends StatelessWidget {
  const _ViewerProgress({required this.label, this.indicator});

  final String label;
  final IconData? indicator;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: CloudSurfaces.of(context).viewerStage,
    child: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            if (indicator case final icon?)
              Icon(icon, color: Colors.white)
            else
              const SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(color: Colors.white),
              ),
            Text(
              label,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white),
            ),
          ],
        ),
      ),
    ),
  );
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
      return RTCVideoView(
        _renderer,
        objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
      );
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
