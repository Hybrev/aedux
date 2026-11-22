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
    required this.status,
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
  final String status;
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
            Semantics(liveRegion: true, label: status),
            Flex(
              direction: wide ? Axis.horizontal : Axis.vertical,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: stage),
                if (panelVisible)
                  Align(
                    alignment: Alignment.bottomCenter,
                    widthFactor: wide ? 1 : null,
                    heightFactor: wide ? null : 1,
                    child: ConstrainedBox(
                      constraints: wide
                          ? const BoxConstraints.tightFor(width: 328)
                          : BoxConstraints(
                              maxWidth: 560,
                              maxHeight: bounds.maxHeight * 0.7,
                            ),
                      child: panel,
                    ),
                  ),
              ],
            ),
            if (!panelVisible)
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
      padding: const EdgeInsets.all(24),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: header),
            CloudIconButton(
              dark: true,
              focusNode: closeFocus,
              label: 'Close session controls',
              onPressed: onClose,
              icon: Icons.close,
            ),
          ],
        ),
        const SizedBox(height: 24),
        actions,
      ],
    ),
  );
}
