import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'app_motion.dart';
import 'edge_panel_toggle.dart';
import 'performance_hud.dart';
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
    this.hud,
    this.hudInsets = EdgeInsets.zero,
    this.videoAspectRatio,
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
  final Widget? hud;
  final EdgeInsets hudInsets;
  final ValueListenable<double?>? videoAspectRatio;

  @override
  Widget build(BuildContext context) {
    final hudSize = hud == null ? null : PerformanceHud.sizeFor(context);
    return LayoutBuilder(
      builder: (context, bounds) {
        final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final gestures = MediaQuery.systemGestureInsetsOf(context);
        final wide =
            bounds.maxWidth >= 840 && bounds.maxHeight >= 280 && scale <= 1.3;
        return FocusTraversalGroup(
          policy: WidgetOrderTraversalPolicy(),
          child: EdgePanelToggle(
            key: const ValueKey('viewer-panel-toggle'),
            visible: !panelVisible,
            size: bounds.biggest,
            focusNode: openPanelFocus,
            onPressed: onOpenPanel,
            insets: EdgeInsets.fromLTRB(
              math.max(16, gestures.left),
              math.max(16, gestures.top),
              math.max(16, gestures.right),
              math.max(16, gestures.bottom),
            ),
            layout: (buttonBounds, button) => CustomMultiChildLayout(
              delegate: _ViewerGeometry(
                wide: wide,
                button: buttonBounds,
                hudSize: hudSize,
                hudInsets: hudInsets,
                videoAspectRatio: hud == null ? null : videoAspectRatio,
              ),
              children: [
                LayoutId(
                  id: _ViewerSlot.status,
                  child: Semantics(liveRegion: true, label: status),
                ),
                LayoutId(id: _ViewerSlot.stage, child: stage),
                if (panelVisible)
                  LayoutId(
                    id: _ViewerSlot.panel,
                    child: MotionEntrance(
                      offset: wide ? const Offset(20, 0) : const Offset(0, 20),
                      child: _SessionControls(
                        header: header,
                        actions: actions,
                        closeFocus: closePanelFocus,
                        onClose: onClosePanel,
                        compact: !wide,
                      ),
                    ),
                  ),
                if (buttonBounds != null)
                  LayoutId(id: _ViewerSlot.button, child: button),
                if (hud != null)
                  LayoutId(
                    id: _ViewerSlot.hud,
                    child: LayoutBuilder(
                      builder: (context, size) =>
                          size.biggest.isEmpty ? const SizedBox.shrink() : hud!,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

enum _ViewerSlot { status, stage, panel, button, hud }

class _ViewerGeometry extends MultiChildLayoutDelegate {
  _ViewerGeometry({
    required this.wide,
    required this.button,
    required this.hudSize,
    required this.hudInsets,
    required this.videoAspectRatio,
  }) : super(relayout: videoAspectRatio);

  final bool wide;
  final Rect? button;
  final Size? hudSize;
  final EdgeInsets hudInsets;
  final ValueListenable<double?>? videoAspectRatio;

  @override
  void performLayout(Size size) {
    layoutChild(_ViewerSlot.status, BoxConstraints.tight(size));
    Rect? panel;
    var stage = Offset.zero & size;
    if (hasChild(_ViewerSlot.panel)) {
      final panelSize = layoutChild(
        _ViewerSlot.panel,
        wide
            ? BoxConstraints.tight(Size(328, size.height))
            : BoxConstraints(
                maxWidth: math.min(560, size.width),
                maxHeight: size.height * 0.7,
              ),
      );
      final origin = Offset(
        wide
            ? size.width - panelSize.width
            : (size.width - panelSize.width) / 2,
        size.height - panelSize.height,
      );
      positionChild(_ViewerSlot.panel, origin);
      panel = origin & panelSize;
      stage = Rect.fromLTWH(
        0,
        0,
        wide ? panel.left : size.width,
        wide ? size.height : panel.top,
      );
    }
    layoutChild(_ViewerSlot.stage, BoxConstraints.tight(stage.size));
    if (button case final bounds?) {
      layoutChild(_ViewerSlot.button, BoxConstraints.tight(bounds.size));
      positionChild(_ViewerSlot.button, bounds.topLeft);
    }
    if (hudSize case final hud?) {
      final safe = hudInsets.deflateRect(Offset.zero & size);
      final left = safe.topLeft & hud;
      final right = Offset(safe.right - hud.width, safe.top) & hud;
      final video = _videoBounds(stage);
      Rect? placement;
      for (final corner in [left, right]) {
        if (corner.left < safe.left ||
            corner.right > safe.right ||
            corner.bottom > safe.bottom ||
            (panel?.overlaps(corner) ?? false) ||
            (button?.overlaps(corner) ?? false)) {
          continue;
        }
        placement ??= corner;
        if (video != null && !video.overlaps(corner)) {
          placement = corner;
          break;
        }
      }
      layoutChild(
        _ViewerSlot.hud,
        BoxConstraints.tight(placement?.size ?? Size.zero),
      );
      positionChild(_ViewerSlot.hud, placement?.topLeft ?? Offset.zero);
    }
  }

  Rect? _videoBounds(Rect stage) {
    final aspectRatio = videoAspectRatio?.value;
    if (aspectRatio == null || !aspectRatio.isFinite || aspectRatio <= 0) {
      return null;
    }
    final fitted = applyBoxFit(
      BoxFit.contain,
      Size(aspectRatio, 1),
      stage.size,
    );
    return Alignment.center.inscribe(fitted.destination, stage);
  }

  @override
  bool shouldRelayout(_ViewerGeometry oldDelegate) =>
      wide != oldDelegate.wide ||
      button != oldDelegate.button ||
      hudSize != oldDelegate.hudSize ||
      hudInsets != oldDelegate.hudInsets ||
      videoAspectRatio != oldDelegate.videoAspectRatio;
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
