import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../session/local_link.dart';
import '../session/receiver_controller.dart';
import 'display_panes.dart';
import 'edge_panel_toggle.dart';
import 'shared.dart';
import 'viewer_window.dart';

export 'display_panes.dart' show largestPane;

class Viewer extends StatelessWidget {
  const Viewer(this.receiver, {
    super.key, required this.onDisconnect, this.onUpdateUsbAddress,
  });

  final ReceiverController receiver;
  final VoidCallback onDisconnect;
  final VoidCallback? onUpdateUsbAddress;

  @override
  Widget build(BuildContext context) {
    final stream = receiver.media;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onDisconnect();
      },
      child: SessionViewer(
        device: receiver.selected?.name ?? 'Computer',
        mode: receiver.mode,
        state: receiver.state,
        transport: receiver.transport,
        onUpdateUsbAddress: onUpdateUsbAddress,
        error: receiver.message,
        onRetry: receiver.connect,
        onDisconnect: onDisconnect,
        stream: stream == null
            ? null
            : _RenderedStream(
                key: ObjectKey(stream),
                stream: stream,
                onFirstFrame: receiver.videoStarted,
              ),
      ),
    );
  }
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
  bool _immersive = false;

  bool _keepsScreenOn(ReceiverState state) =>
      state == ReceiverState.connected || state == ReceiverState.reconnecting;

  @override
  void initState() {
    super.initState();
    if (widget.state == ReceiverState.connected) _enterImmersive();
    if (_keepsScreenOn(widget.state)) {
      unawaited(setViewerKeepScreenOn(true));
    }
  }

  void _enterImmersive() {
    if (_immersive) return;
    _immersive = true;
    unawaited(setViewerImmersive(true));
  }
  Offset _panelDock = const Offset(1, 0);

  @override
  void didUpdateWidget(SessionViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final keepsScreenOn = _keepsScreenOn(widget.state);
    if (keepsScreenOn != _keepsScreenOn(oldWidget.state)) {
      unawaited(setViewerKeepScreenOn(keepsScreenOn));
    }
    if (widget.state == ReceiverState.connected &&
        oldWidget.state != ReceiverState.connected) {
      _panelVisible = false;
      _transferPanelFocus(_closePanelFocus, _openPanelFocus);
      _transferPanelFocus(_endFocus, _openPanelFocus);
      _enterImmersive();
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
    if (_immersive) unawaited(setViewerImmersive(false));
    if (_keepsScreenOn(widget.state)) {
      unawaited(setViewerKeepScreenOn(false));
    }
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
    final secondary = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: surfaces.viewerSecondary,
    );
    final content = widget.mode == DisplayMode.extend
        ? 'Extended desktop'
        : 'Mirrored desktop';
    final metadata = widget.state == ReceiverState.connected
        ? '$content · ${widget.transport.label}'
        : '${widget.device} · $content · ${widget.transport.label}';
    final stageMessage = switch (widget.state) {
      ReceiverState.connecting => 'Opening the display…',
      ReceiverState.reconnecting => widget.transport == LinkTransport.usb
          ? 'Reconnect the USB cable to restore the stream.'
          : 'Trying to restore the stream',
      ReceiverState.failed =>
        widget.error == null || widget.error == 'Connection lost.'
            ? 'Could not restore screen sharing. Try reconnecting.'
            : widget.error,
      ReceiverState.idle => 'Screen sharing ended.',
      ReceiverState.connected => widget.stream == null ? 'Waiting for video…' : null,
    };
    final header = Column(
      key: _headerKey,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        StatusText(status, icon: icon, color: Colors.white),
        Text(metadata, style: secondary),
      ],
    );
    final stage = ClipRRect(
      key: _stageKey,
      borderRadius: _panelVisible ? BorderRadius.circular(8) : BorderRadius.zero,
      child: ColoredBox(
        color: surfaces.viewerStage,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (widget.stream case final stream?)
              ExcludeSemantics(excluding: stageMessage != null, child: stream),
            if (stageMessage != null)
              ColoredBox(
                color: surfaces.viewerStage,
                child: Center(
                  child: SingleChildScrollView(
                    primary: false,
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      stageMessage,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Colors.white,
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
          if (failed)
            CloudButton(
              key: const ValueKey('retry-session'),
              variant: CloudButtonVariant.viewer,
              focusNode: _retryFocus,
              onPressed: widget.onRetry,
              child: const Text('Retry'),
            ),
          if (failed) const Divider(),
          if (widget.transport == LinkTransport.usb &&
              widget.state == ReceiverState.reconnecting &&
              widget.onUpdateUsbAddress != null)
            CloudButton(
              variant: CloudButtonVariant.viewerSecondary,
              onPressed: widget.onUpdateUsbAddress,
              child: const Text('Update USB address'),
            ),
          CloudButton(
            key: const ValueKey('end-session'),
            variant: failed ? CloudButtonVariant.viewerSecondary : CloudButtonVariant.viewer,
            focusNode: _endFocus,
            onPressed: widget.onDisconnect,
            child: Text(failed ? 'Choose another device' : 'Disconnect'),
          ),
          if (!failed)
            Text('Ends screen sharing on this device.', style: secondary),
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
            child: _ViewerLayout(
              header: header,
              stage: stage,
              actions: actions,
              panelVisible: _panelVisible,
              onOpenPanel: () => _setPanelVisible(true),
              onClosePanel: () => _setPanelVisible(false),
              openPanelFocus: _openPanelFocus,
              closePanelFocus: _closePanelFocus,
              collapsedStatus: status,
              panelDock: _panelDock,
              onPanelDocked: (dock) => _panelDock = dock,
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
    required this.actions,
    required this.panelVisible,
    required this.onOpenPanel,
    required this.onClosePanel,
    required this.openPanelFocus,
    required this.closePanelFocus,
    required this.collapsedStatus,
    required this.panelDock,
    required this.onPanelDocked,
  });

  final Widget header;
  final Widget stage;
  final Widget actions;
  final bool panelVisible;
  final VoidCallback onOpenPanel;
  final VoidCallback onClosePanel;
  final FocusNode openPanelFocus;
  final FocusNode closePanelFocus;
  final String collapsedStatus;
  final Offset panelDock;
  final ValueChanged<Offset> onPanelDocked;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
      final gestures = MediaQuery.systemGestureInsetsOf(context);
      final wide = bounds.maxWidth >= 840 &&
          bounds.maxHeight >= 280 &&
          scale <= 1.3;
      final panel = _SessionControls(
        header: header,
        actions: actions,
        closeFocus: closePanelFocus,
        onClose: onClosePanel,
        compact: !wide,
      );

      return FocusTraversalGroup(
        policy: WidgetOrderTraversalPolicy(),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: stage),
                if (panelVisible && wide)
                  SizedBox(width: 328, child: panel),
              ],
            ),
            if (panelVisible && !wide)
              Align(
                alignment: Alignment.bottomCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 560,
                    maxHeight: bounds.maxHeight * 0.7,
                  ),
                  child: panel,
                ),
              ),
            if (!panelVisible) ...[
              Semantics(liveRegion: true, label: collapsedStatus),
              EdgePanelToggle(
                key: const ValueKey('viewer-panel-toggle'),
                size: bounds.biggest,
                focusNode: openPanelFocus,
                onPressed: onOpenPanel,
                initialDock: panelDock,
                onDocked: onPanelDocked,
                insets: EdgeInsets.fromLTRB(
                  math.max(16, gestures.left),
                  math.max(16, gestures.top),
                  math.max(16, gestures.right),
                  math.max(16, gestures.bottom),
                ),
              ),
            ],
          ],
        ),
      );
    },
  );
}

class _SessionControls extends StatelessWidget {
  const _SessionControls({
    required this.header,
    required this.actions,
    required this.closeFocus,
    required this.onClose,
    required this.compact,
  });

  final Widget header;
  final Widget actions;
  final FocusNode closeFocus;
  final VoidCallback onClose;
  final bool compact;

  @override
  Widget build(BuildContext context) => Material(
    color: CloudSurfaces.of(context).viewer,
    borderRadius: compact
        ? const BorderRadius.vertical(top: Radius.circular(16))
        : BorderRadius.zero,
    child: ListView(
      primary: false,
      shrinkWrap: compact,
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: header),
            FocusRing(
              color: Colors.white,
              radius: 24,
              child: IconButton(
                focusNode: closeFocus,
                tooltip: 'Close session controls',
                style: IconButton.styleFrom(
                  foregroundColor: Colors.white,
                  minimumSize: const Size(48, 48),
                ),
                onPressed: onClose,
                icon: const Icon(Icons.close),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        actions,
      ],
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
