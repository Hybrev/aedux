import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../session/local_link.dart';
import '../session/receiver_controller.dart';
import 'display_panes.dart';
import 'rendered_stream.dart';
import 'shared.dart';
import 'viewer_layout.dart';
import 'viewer_window.dart';

export 'display_panes.dart' show largestPane;

class Viewer extends StatefulWidget {
  const Viewer(
    this.receiver, {
    super.key,
    required this.onDisconnect,
    this.onUpdateUsbAddress,
  });

  final ReceiverController receiver;
  final VoidCallback onDisconnect;
  final VoidCallback? onUpdateUsbAddress;

  @override
  State<Viewer> createState() => _ViewerState();
}

typedef _ViewerData = ({
  String device,
  DisplayMode mode,
  ReceiverState state,
  LinkTransport transport,
  String? error,
  MediaStream? stream,
});

class _ViewerState extends State<Viewer> {
  late _ViewerData _data;
  Widget? _renderedStream;

  _ViewerData _read() {
    final receiver = widget.receiver;
    return (
      device: receiver.selected?.displayName ?? 'Computer',
      mode: receiver.mode,
      state: receiver.state,
      transport: receiver.transport,
      error: receiver.message,
      stream: receiver.media,
    );
  }

  @override
  void initState() {
    super.initState();
    _data = _read();
    _updateStream();
    widget.receiver.addListener(_refresh);
  }

  @override
  void didUpdateWidget(Viewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.receiver != oldWidget.receiver) {
      oldWidget.receiver.removeListener(_refresh);
      widget.receiver.addListener(_refresh);
    }
    final next = _read();
    final streamChanged = !identical(next.stream, _data.stream);
    _data = next;
    if (streamChanged) _updateStream();
  }

  void _refresh() {
    final next = _read();
    if (next == _data && identical(next.stream, _data.stream)) return;
    setState(() {
      final streamChanged = !identical(next.stream, _data.stream);
      _data = next;
      if (streamChanged) _updateStream();
    });
  }

  void _updateStream() {
    final stream = _data.stream;
    _renderedStream = stream == null
        ? null
        : RenderedStream(
            key: ObjectKey(stream),
            stream: stream,
            onFirstFrame: () => widget.receiver.videoStarted(),
          );
  }

  @override
  void dispose() {
    widget.receiver.removeListener(_refresh);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) widget.onDisconnect();
    },
    child: SessionViewer(
      device: _data.device,
      mode: _data.mode,
      state: _data.state,
      transport: _data.transport,
      onUpdateUsbAddress: widget.onUpdateUsbAddress,
      error: _data.error,
      onRetry: widget.receiver.connect,
      onDisconnect: widget.onDisconnect,
      stream: _renderedStream,
    ),
  );
}

class SessionViewer extends StatefulWidget {
  const SessionViewer({
    super.key,
    required this.device,
    required this.mode,
    required this.state,
    required this.onRetry,
    required this.onDisconnect,
    this.stream,
    this.error,
    this.transport = LinkTransport.lan,
    this.onUpdateUsbAddress,
  });

  final String device;
  final DisplayMode mode;
  final ReceiverState state;
  final VoidCallback onRetry;
  final VoidCallback onDisconnect;
  final Widget? stream;
  final String? error;
  final LinkTransport transport;
  final VoidCallback? onUpdateUsbAddress;

  @override
  State<SessionViewer> createState() => _SessionViewerState();
}

class _SessionViewerState extends State<SessionViewer> {
  final _stageKey = GlobalKey();
  final _headerKey = GlobalKey();
  final _actionsKey = GlobalKey();
  final _retryFocus = FocusNode(debugLabel: 'Retry session');
  final _endFocus = FocusNode(debugLabel: 'End session');
  final _closePanelFocus = FocusNode(debugLabel: 'Close session controls');
  final _openPanelFocus = FocusNode(debugLabel: 'Show session controls');
  late bool _panelVisible = widget.state != ReceiverState.connected;
  final _window = SessionWindowFlags();

  @override
  void initState() {
    super.initState();
    _window.update(widget.state);
  }

  Offset _panelDock = const Offset(1, 0);

  @override
  void didUpdateWidget(SessionViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _window.update(widget.state);
    if (widget.state == ReceiverState.connected &&
        oldWidget.state != ReceiverState.connected) {
      _panelVisible = false;
      _transferPanelFocus(_closePanelFocus, _openPanelFocus);
      _transferPanelFocus(_endFocus, _openPanelFocus);
    }
    if (widget.transport == LinkTransport.usb &&
        widget.state == ReceiverState.reconnecting &&
        oldWidget.state != ReceiverState.reconnecting) {
      _panelVisible = true;
      _transferPanelFocus(_openPanelFocus, _closePanelFocus);
    }
    if (widget.state == ReceiverState.failed &&
        oldWidget.state != ReceiverState.failed) {
      _panelVisible = true;
      _transferPanelFocus(_openPanelFocus, _closePanelFocus);
    }
    if (oldWidget.state == ReceiverState.failed &&
        widget.state == ReceiverState.connecting &&
        _retryFocus.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.state != ReceiverState.failed) {
          _endFocus.requestFocus();
        }
      });
    }
  }

  void _transferPanelFocus(FocusNode from, FocusNode to) {
    if (!from.hasFocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && to.context != null) to.requestFocus();
    });
  }

  void _setPanelVisible(bool visible) {
    _transferPanelFocus(
      visible ? _openPanelFocus : _closePanelFocus,
      visible ? _closePanelFocus : _openPanelFocus,
    );
    setState(() => _panelVisible = visible);
  }

  @override
  void dispose() {
    _window.close();
    _retryFocus.dispose();
    _endFocus.dispose();
    _closePanelFocus.dispose();
    _openPanelFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final surfaces = CloudSurfaces.of(context);
    final (status, icon) = switch (widget.state) {
      ReceiverState.idle => ('Disconnected', Icons.link_off),
      ReceiverState.connecting => ('Connecting…', Icons.timelapse),
      ReceiverState.connected => ('Connected to ${widget.device}', Icons.check),
      ReceiverState.reconnecting => ('Reconnecting…', Icons.sync),
      ReceiverState.failed => ('Connection lost', Icons.warning_amber_outlined),
    };
    final failed = widget.state == ReceiverState.failed;
    final updatingUsb =
        widget.transport == LinkTransport.usb &&
        widget.state == ReceiverState.reconnecting &&
        widget.onUpdateUsbAddress != null;
    final secondary = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: surfaces.viewerSecondary);
    final content = widget.mode == DisplayMode.extend
        ? 'Extended desktop'
        : 'Mirrored desktop';
    final metadata = widget.state == ReceiverState.connected
        ? '$content · ${widget.transport.label}'
        : '${widget.device} · $content · ${widget.transport.label}';
    final stageMessage = switch (widget.state) {
      ReceiverState.connecting => 'Opening the display…',
      ReceiverState.reconnecting =>
        widget.transport == LinkTransport.usb
            ? 'Reconnect the USB cable.'
            : 'Trying to restore the stream',
      ReceiverState.failed => _panelVisible ? null : status,
      ReceiverState.idle => 'Screen sharing ended.',
      ReceiverState.connected =>
        widget.stream == null ? 'Waiting for video…' : null,
    };
    final header = Column(
      key: _headerKey,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        ExcludeSemantics(
          child: StatusText(
            status,
            icon: icon,
            color: Colors.white,
            live: false,
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        Text(metadata, style: secondary),
      ],
    );
    final stage = ClipRRect(
      key: _stageKey,
      borderRadius: _panelVisible
          ? BorderRadius.circular(8)
          : BorderRadius.zero,
      child: ColoredBox(
        color: surfaces.viewer,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (widget.stream case final stream?)
              ExcludeSemantics(
                excluding: stageMessage != null || failed,
                child: stream,
              ),
            if (failed || stageMessage != null)
              ColoredBox(color: surfaces.viewer),
            if (stageMessage != null)
              Center(
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: surfaces.viewerStage,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Center(
                      child: SingleChildScrollView(
                        primary: false,
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          stageMessage,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: Colors.white),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    final actions = FocusTraversalGroup(
      key: _actionsKey,
      policy: WidgetOrderTraversalPolicy(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          if (failed &&
              widget.error != null &&
              widget.error != 'Connection lost.')
            Text(widget.error!, style: secondary),
          if (failed)
            CloudButton(
              key: const ValueKey('retry-session'),
              variant: CloudButtonVariant.viewer,
              focusNode: _retryFocus,
              onPressed: widget.onRetry,
              child: const Text('Retry'),
            ),
          if (updatingUsb)
            CloudButton(
              variant: CloudButtonVariant.viewer,
              onPressed: widget.onUpdateUsbAddress,
              child: const Text('Update USB address'),
            ),
          CloudButton(
            key: const ValueKey('end-session'),
            variant: failed || updatingUsb
                ? CloudButtonVariant.viewerSecondary
                : CloudButtonVariant.viewer,
            focusNode: _endFocus,
            onPressed: widget.onDisconnect,
            child: Text(failed ? 'Choose another device' : 'Disconnect'),
          ),
        ],
      ),
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: surfaces.viewer,
        body: DisplayFeatureSubScreen(
          anchorPoint: largestPane(MediaQuery.of(context)).center,
          child: SafeArea(
            child: ViewerLayout(
              header: header,
              stage: stage,
              actions: actions,
              panelVisible: _panelVisible,
              onOpenPanel: () => _setPanelVisible(true),
              onClosePanel: () => _setPanelVisible(false),
              openPanelFocus: _openPanelFocus,
              closePanelFocus: _closePanelFocus,
              status: status,
              panelDock: _panelDock,
              onPanelDocked: (dock) => _panelDock = dock,
            ),
          ),
        ),
      ),
    );
  }
}
