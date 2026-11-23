import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'display_panes.dart';
import 'shared.dart';

class ReceiverLayout extends StatefulWidget {
  const ReceiverLayout({
    super.key,
    this.pairedDevices,
    required this.nearbyDevices,
    this.settings,
    required this.pairingActions,
    this.message,
  });

  final Widget? pairedDevices;
  final Widget nearbyDevices;
  final Widget? settings;
  final Widget pairingActions;
  final Widget? message;

  @override
  State<ReceiverLayout> createState() => _ReceiverLayoutState();
}

class _ReceiverLayoutState extends State<ReceiverLayout> {
  final _paired = GlobalKey();
  final _nearby = GlobalKey();
  final _settings = GlobalKey();
  final _actions = GlobalKey();

  static const _inset = 24.0;
  static const _maxWideWidth = 1120.0;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final panes = displayPanes(media).toList();
    final width = media.size.width - media.padding.horizontal;
    final height = media.size.height - media.padding.vertical;
    final textScale = media.textScaler.scale(16) / 16;
    final minPaneWidth = 264.0 + 96.0 * math.max(0.0, textScale - 1);
    final paneSpace = math.min(width, _maxWideWidth) - 3 * _inset;
    final hinge = _verticalHinge(panes, media, minPaneWidth);
    final split =
        height >= 480 &&
        (hinge != null ||
            (panes.length == 1 &&
                width >= 600 &&
                paneSpace >= 2 * minPaneWidth));
    final wide = width >= 840 && paneSpace * .4 >= minPaneWidth;

    final paired = widget.pairedDevices == null
        ? null
        : KeyedSubtree(key: _paired, child: widget.pairedDevices!);
    final nearby = KeyedSubtree(key: _nearby, child: widget.nearbyDevices);
    final settings = widget.settings == null
        ? null
        : KeyedSubtree(key: _settings, child: widget.settings!);
    final actions = KeyedSubtree(key: _actions, child: widget.pairingActions);

    final Widget page;
    if (split) {
      final computers = _ReceiverPane(
        storageKey: 'receiver-computers',
        inset: hinge == null ? 0 : _inset,
        sections: [const ScreenTitle('Choose a computer'), ?paired, nearby],
      );
      final controls = _ReceiverPane(
        storageKey: 'receiver-settings',
        inset: hinge == null ? 0 : _inset,
        sections: [?widget.message, ?settings, actions],
      );
      final rtl = Directionality.of(context) == TextDirection.rtl;
      page = Scaffold(
        appBar: setupAppBar(context),
        body: SafeArea(
          top: false,
          child: hinge == null
              ? Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: _maxWideWidth),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: _inset),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: _inset,
                        children: [
                          Expanded(flex: wide ? 3 : 1, child: computers),
                          Expanded(flex: wide ? 2 : 1, child: controls),
                        ],
                      ),
                    ),
                  ),
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: rtl ? hinge.right : hinge.left,
                      child: computers,
                    ),
                    SizedBox(width: hinge.gap),
                    Expanded(child: controls),
                  ],
                ),
        ),
      );
    } else {
      page = SetupPage(
        title: 'Choose a computer',
        sections:
            [?widget.message, ?paired, ?settings, nearby, actions]
                .expand((section) => [section, const SizedBox(height: _inset)])
                .toList()
              ..removeLast(),
      );
    }
    return KeepFocusVisible(
      constraints: BoxConstraints.tight(media.size),
      layout: (split, hinge, wide, textScale, media.padding),
      child: page,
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
    if (left < minPaneWidth + 2 * _inset || right < minPaneWidth + 2 * _inset) {
      return null;
    }
    return (
      left: left,
      gap: ordered.last.left - ordered.first.right,
      right: right,
    );
  }
}

class _ReceiverPane extends StatelessWidget {
  const _ReceiverPane({
    required this.storageKey,
    required this.inset,
    required this.sections,
  });

  final String storageKey;
  final double inset;
  final List<Widget> sections;

  @override
  Widget build(BuildContext context) => FocusTraversalGroup(
    child: SingleChildScrollView(
      key: PageStorageKey(storageKey),
      primary: false,
      padding: EdgeInsets.symmetric(horizontal: inset, vertical: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 24,
        children: sections,
      ),
    ),
  );
}
