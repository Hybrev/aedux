import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../session/receiver_performance.dart';
import 'shared.dart';

class PerformanceHud extends StatelessWidget {
  const PerformanceHud({super.key, required this.readings});

  final ValueListenable<ReceiverPerformance>? readings;

  static const _padding = EdgeInsets.symmetric(horizontal: 10, vertical: 6);
  static const _columnGap = 10.0;
  static const _rowGap = 2.0;

  static TextStyle _style(BuildContext context) =>
      Theme.of(context).textTheme.bodySmall!.copyWith(
        color: Colors.white,
        fontWeight: FontWeight.w500,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  static Size sizeFor(BuildContext context) {
    final style = _style(context);
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    var width = 0.0;
    var lineHeight = 0.0;
    for (final label in ['Rendered FPS', 'Decoded FPS', 'Network RTT']) {
      painter.text = TextSpan(text: '$label 88888.8 ms', style: style);
      painter.layout();
      if (painter.width > width) width = painter.width;
      if (painter.height > lineHeight) lineHeight = painter.height;
    }
    painter.dispose();
    return Size(
      width + _columnGap + _padding.horizontal,
      lineHeight * 2 + _rowGap + _padding.vertical,
    );
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: charcoal,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: _padding,
          child: DefaultTextStyle(
            style: _style(context),
            maxLines: 1,
            child: readings == null
                ? _values(emptyReceiverPerformance)
                : ValueListenableBuilder(
                    valueListenable: readings!,
                    builder: (context, value, _) => _values(value),
                  ),
          ),
        ),
      ),
    ),
  );

  Widget _values(ReceiverPerformance value) => _Readings(
    fpsLabel: value.rendered ? 'Rendered FPS' : 'Decoded FPS',
    fps: value.fps?.toStringAsFixed(1) ?? '—',
    rtt: value.rttMs == null ? '—' : '${value.rttMs!.toStringAsFixed(1)} ms',
  );
}

class _Readings extends StatelessWidget {
  const _Readings({
    required this.fpsLabel,
    required this.fps,
    required this.rtt,
  });

  final String fpsLabel;
  final String fps;
  final String rtt;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: PerformanceHud._rowGap,
    children: [_row(fpsLabel, fps), _row('Network RTT', rtt)],
  );

  Widget _row(String label, String value) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    spacing: PerformanceHud._columnGap,
    children: [
      Text(label),
      Flexible(
        child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ],
  );
}
