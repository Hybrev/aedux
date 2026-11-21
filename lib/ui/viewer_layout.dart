import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'edge_panel_toggle.dart';
import 'shared.dart';

class ViewerLayout extends StatelessWidget {
  const ViewerLayout({
    super.key,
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
      final wide =
          bounds.maxWidth >= 840 && bounds.maxHeight >= 280 && scale <= 1.3;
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
                if (panelVisible && wide) SizedBox(width: 328, child: panel),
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
