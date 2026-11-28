import 'dart:math' as math;

import 'package:aedux/ui/cloud_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

double _contrast(Color first, Color second) {
  final firstLuminance = first.computeLuminance();
  final secondLuminance = second.computeLuminance();
  return (math.max(firstLuminance, secondLuminance) + 0.05) /
      (math.min(firstLuminance, secondLuminance) + 0.05);
}

void main() {
  for (final brightness in Brightness.values) {
    for (final highContrast in [false, true]) {
      test('Text and button contrast for $brightness ($highContrast)', () {
        final theme = aeduxTheme(
          brightness: brightness,
          highContrast: highContrast,
        );
        final colors = theme.colorScheme;
        final minimum = highContrast ? 7.0 : 4.5;

        expect(theme.brightness, brightness);
        expect(theme.textTheme.bodyMedium!.fontFamily, 'IBM Plex Sans');
        for (final surface in [colors.surface, theme.scaffoldBackgroundColor]) {
          expect(_contrast(colors.onSurface, surface), greaterThan(minimum));
          expect(
            _contrast(colors.onSurfaceVariant, surface),
            greaterThan(minimum),
          );
          expect(_contrast(colors.outline, surface), greaterThan(3.0));
        }

        for (final variant in [
          CloudButtonVariant.primary,
          CloudButtonVariant.secondary,
          CloudButtonVariant.text,
        ]) {
          final style = cloudButtonStyle(
            variant,
            colors: colors,
            reduceMotion: true,
          );
          for (final state in [
            <WidgetState>{},
            {WidgetState.hovered},
            {WidgetState.pressed},
          ]) {
            final foreground = style.foregroundColor!.resolve(state)!;
            final background = style.backgroundColor!.resolve(state)!;
            final surface = background == Colors.transparent
                ? colors.surface
                : background;
            expect(
              _contrast(foreground, surface),
              greaterThan(minimum),
              reason: '$variant $state',
            );
          }
        }
      });
    }
  }
}
