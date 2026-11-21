import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'display_panes.dart';
import 'shared.dart';

class ReceiverLayout extends StatelessWidget {
  const ReceiverLayout({
    super.key,
    required this.pairedDevices,
    required this.nearbyDevices,
    required this.settings,
    required this.pairingActions,
    this.message,
  });

  final List<Widget> pairedDevices;
  final List<Widget> nearbyDevices;
  final List<Widget> settings;
  final List<Widget> pairingActions;
  final Widget? message;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final panes = displayPanes(media).toList();
    final availableWidth = media.size.width - media.padding.horizontal;
    final availableHeight = media.size.height - media.padding.vertical;
    const maxContentWidth = 1120.0;
    final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final minPaneWidth = 264.0 + 96.0 * math.max(0.0, textScale - 1);
    final gutter = availableWidth >= 840 ? 32.0 : 24.0;
    final paneSpace = math.min(availableWidth, maxContentWidth) - 3 * gutter;
    final hinge = _verticalHinge(panes, media, minPaneWidth);
    final canSplit = availableHeight >= 480 &&
        (hinge != null ||
            (panes.length == 1 &&
                availableWidth >= 600 &&
                paneSpace >= 2 * minPaneWidth));

    if (!canSplit) {
      return SetupPage(
        title: 'Choose a computer',
        sections: [
          if (message case final notice?) ...[notice, const SizedBox(height: 16)],
          ...pairedDevices,
          if (pairedDevices.isNotEmpty && settings.isNotEmpty)
            const SizedBox(height: 16),
          ...settings,
          if (pairedDevices.isNotEmpty) const SizedBox(height: 24),
          ...nearbyDevices,
          if (settings.isEmpty) ...pairingActions,
        ],
        actions: settings.isEmpty ? const [] : pairingActions,
      );
    }

    final direction = Directionality.of(context);
    final wide = availableWidth >= 840 && paneSpace * 0.4 >= minPaneWidth;
    final mainPane = _ReceiverPane(
      storageKey: 'receiver-computers',
      inset: hinge == null ? 0 : 16,
      children: [
        const ScreenTitle('Choose a computer'),
        const SizedBox(height: 24),
        ...pairedDevices,
        if (pairedDevices.isNotEmpty) const SizedBox(height: 24),
        ...nearbyDevices,
      ],
    );
    final supportingPane = _ReceiverPane(
      storageKey: 'receiver-settings',
      inset: hinge == null ? 0 : 16,
      children: [
        if (message case final notice?) ...[notice, const SizedBox(height: 16)],
        ...settings,
        if (pairingActions.isNotEmpty) ...[
          if (settings.isNotEmpty) const SizedBox(height: 24),
          Text(
            pairedDevices.isEmpty ? 'Pair a computer' : 'Pair another computer',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          ...pairingActions,
        ],
      ],
    );
    return Scaffold(
      appBar: setupAppBar(context),
      body: SafeArea(
        top: false,
        child: hinge == null
            ? Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: maxContentWidth),
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    child: Row(
                      spacing: gutter,
                      children: [
                        Expanded(
                          flex: wide ? 3 : 1,
                          child: mainPane,
                        ),
                        Expanded(
                          flex: wide ? 2 : 1,
                          child: supportingPane,
                        ),
                      ],
                    ),
                  ),
                ),
              )
            : Row(
                children: [
                  SizedBox(
                    width: direction == TextDirection.ltr ? hinge.left : hinge.right,
                    child: mainPane,
                  ),
                  SizedBox(width: hinge.gap),
                  Expanded(child: supportingPane),
                ],
              ),
      ),
    );
  }

  ({double left, double gap, double right})? _verticalHinge(
    List<Rect> panes,
    MediaQueryData media,
    double minPaneWidth,
  ) {
    if (panes.length != 2 ||
        panes.any((pane) => pane.height != media.size.height)) {
      return null;
    }
    final ordered = [...panes]..sort((a, b) => a.left.compareTo(b.left));
    final left = ordered.first.width - media.padding.left;
    final right = ordered.last.width - media.padding.right;
    if (left < minPaneWidth + 32 || right < minPaneWidth + 32) return null;
    return (left: left, gap: ordered.last.left - ordered.first.right, right: right);
  }
}

class _ReceiverPane extends StatelessWidget {
  const _ReceiverPane({
    required this.storageKey,
    required this.inset,
    required this.children,
  });

  final String storageKey;
  final double inset;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => FocusTraversalGroup(
    child: ListView(
      key: PageStorageKey(storageKey),
      primary: false,
      padding: EdgeInsets.fromLTRB(inset, 24, inset, 24),
      children: children,
    ),
  );
}
