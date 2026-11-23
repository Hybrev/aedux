import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

class RenderedStream extends StatefulWidget {
  const RenderedStream({
    required super.key,
    required this.stream,
    required this.onFirstFrame,
    required this.videoAspectRatio,
  });

  final MediaStream stream;
  final VoidCallback onFirstFrame;
  final ValueNotifier<double?> videoAspectRatio;

  @override
  State<RenderedStream> createState() => _RenderedStreamState();
}

class _RenderedStreamState extends State<RenderedStream> {
  final _renderer = RTCVideoRenderer();
  late final Future<void> _initialize;

  @override
  void initState() {
    super.initState();
    _renderer.onFirstFrameRendered = () {
      if (mounted) widget.onFirstFrame();
    };
    _renderer.addListener(_updateAspectRatio);
    _initialize = _renderer.initialize().then((_) {
      if (mounted) _renderer.srcObject = widget.stream;
    });
  }

  void _updateAspectRatio() {
    final size = _renderer.value;
    if (size.width > 0 && size.height > 0) {
      widget.videoAspectRatio.value = size.aspectRatio;
    }
  }

  @override
  void dispose() {
    _renderer.removeListener(_updateAspectRatio);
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
