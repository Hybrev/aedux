import 'package:material_ui/material_ui.dart';

const cloudWhite = Color(0xfff7f7f7);
const charcoal = Color(0xff191919);
const graphite = Color(0xff595959);
const mist = Color(0xffeeeeee);
const silver = Color(0xffd7d7d7);
const slate = Color(0xff858585);

enum CloudButtonVariant { primary, secondary, text, viewer, viewerSecondary }

bool isViewerButton(CloudButtonVariant variant) =>
    variant == CloudButtonVariant.viewer ||
    variant == CloudButtonVariant.viewerSecondary;

ButtonStyle cloudButtonStyle(
  CloudButtonVariant variant, {
  required ColorScheme colors,
  required bool reduceMotion,
}) {
  final (background, hover, foreground) = switch (variant) {
    CloudButtonVariant.primary => (
      colors.primary,
      Color.lerp(colors.primary, colors.onPrimary, 0.18)!,
      colors.onPrimary,
    ),
    CloudButtonVariant.secondary => (
      colors.secondaryContainer,
      colors.surfaceContainerHighest,
      colors.onSecondaryContainer,
    ),
    CloudButtonVariant.text => (
      Colors.transparent,
      colors.secondaryContainer,
      colors.onSurface,
    ),
    CloudButtonVariant.viewer => (Colors.white, silver, charcoal),
    CloudButtonVariant.viewerSecondary => (graphite, graphite, Colors.white),
  };
  final viewer = isViewerButton(variant);
  final pressedBackground = viewer ? Colors.white : colors.surface;
  final pressedForeground = viewer ? charcoal : colors.onSurface;
  return ButtonStyle(
    animationDuration: reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 120),
    minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
    padding: const WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    ),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
    overlayColor: const WidgetStatePropertyAll(Colors.transparent),
    elevation: const WidgetStatePropertyAll(0),
    backgroundColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) {
        return variant == CloudButtonVariant.text
            ? Colors.transparent
            : viewer
            ? silver
            : colors.surfaceContainerHighest;
      }
      if (states.contains(WidgetState.pressed)) return pressedBackground;
      if (states.contains(WidgetState.hovered)) return hover;
      return background;
    }),
    foregroundColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) {
        return viewer ? graphite : colors.onSurfaceVariant;
      }
      if (states.contains(WidgetState.pressed)) return pressedForeground;
      return foreground;
    }),
    side: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.pressed)) {
        return BorderSide(color: pressedForeground, width: 2);
      }
      if (variant == CloudButtonVariant.viewerSecondary &&
          states.contains(WidgetState.hovered)) {
        return const BorderSide(color: silver);
      }
      return BorderSide.none;
    }),
  );
}

class CloudSurfaces extends ThemeExtension<CloudSurfaces> {
  const CloudSurfaces({
    this.selected = mist,
    this.viewer = charcoal,
    this.viewerStage = graphite,
    this.viewerSecondary = silver,
  });

  final Color selected;
  final Color viewer;
  final Color viewerStage;
  final Color viewerSecondary;

  static CloudSurfaces of(BuildContext context) =>
      Theme.of(context).extension<CloudSurfaces>() ?? const CloudSurfaces();

  @override
  CloudSurfaces copyWith({
    Color? selected,
    Color? viewer,
    Color? viewerStage,
    Color? viewerSecondary,
  }) => CloudSurfaces(
    selected: selected ?? this.selected,
    viewer: viewer ?? this.viewer,
    viewerStage: viewerStage ?? this.viewerStage,
    viewerSecondary: viewerSecondary ?? this.viewerSecondary,
  );

  @override
  CloudSurfaces lerp(CloudSurfaces? other, double t) {
    if (other == null) return this;
    return CloudSurfaces(
      selected: Color.lerp(selected, other.selected, t)!,
      viewer: Color.lerp(viewer, other.viewer, t)!,
      viewerStage: Color.lerp(viewerStage, other.viewerStage, t)!,
      viewerSecondary: Color.lerp(viewerSecondary, other.viewerSecondary, t)!,
    );
  }
}

ThemeData aeduxTheme({
  Brightness brightness = Brightness.light,
  bool highContrast = false,
}) {
  final dark = brightness == Brightness.dark;
  final foreground = dark
      ? (highContrast ? Colors.white : cloudWhite)
      : (highContrast ? Colors.black : charcoal);
  final canvas = dark ? (highContrast ? Colors.black : charcoal) : cloudWhite;
  final surface = dark ? const Color(0xff262626) : Colors.white;
  final supporting = highContrast ? foreground : (dark ? silver : graphite);
  final selected = dark ? const Color(0xff353535) : mist;
  final outline = highContrast ? foreground : slate;
  final colors =
      ColorScheme.fromSeed(
        seedColor: charcoal,
        brightness: brightness,
        dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
      ).copyWith(
        primary: foreground,
        onPrimary: canvas,
        secondary: supporting,
        onSecondary: canvas,
        secondaryContainer: selected,
        onSecondaryContainer: foreground,
        surface: surface,
        onSurface: foreground,
        onSurfaceVariant: supporting,
        surfaceContainerHighest: dark ? const Color(0xff494949) : silver,
        outline: outline,
        outlineVariant: highContrast ? foreground : (dark ? graphite : silver),
        surfaceTint: Colors.transparent,
        inverseSurface: foreground,
        onInverseSurface: canvas,
        inversePrimary: canvas,
      );
  final theme = ThemeData(
    colorScheme: colors,
    fontFamily: 'IBM Plex Sans',
    scaffoldBackgroundColor: canvas,
    visualDensity: VisualDensity.standard,
    extensions: [
      CloudSurfaces(
        selected: selected,
        viewer: highContrast ? Colors.black : charcoal,
        viewerSecondary: highContrast ? Colors.white : silver,
      ),
    ],
  );
  const headingWeight = FontWeight.w500;
  const labelWeight = FontWeight.w400;

  final textTheme = theme.textTheme
      .apply(displayColor: colors.onSurface, bodyColor: colors.onSurface)
      .merge(
        const TextTheme(
          displayLarge: TextStyle(fontWeight: headingWeight),
          displayMedium: TextStyle(fontWeight: headingWeight),
          displaySmall: TextStyle(fontWeight: headingWeight),
          headlineLarge: TextStyle(
            fontSize: 36,
            height: 44 / 36,
            fontWeight: headingWeight,
          ),
          headlineMedium: TextStyle(
            fontSize: 28,
            height: 36 / 28,
            fontWeight: headingWeight,
          ),
          headlineSmall: TextStyle(fontWeight: headingWeight),
          titleLarge: TextStyle(
            fontSize: 20,
            height: 28 / 20,
            fontWeight: headingWeight,
          ),
          titleMedium: TextStyle(
            fontSize: 16,
            height: 24 / 16,
            fontWeight: labelWeight,
          ),
          titleSmall: TextStyle(fontWeight: labelWeight),
          bodyLarge: TextStyle(
            fontSize: 16,
            height: 24 / 16,
            fontWeight: labelWeight,
          ),
          bodyMedium: TextStyle(
            fontSize: 16,
            height: 24 / 16,
            fontWeight: labelWeight,
          ),
          bodySmall: TextStyle(
            fontSize: 13,
            height: 18 / 13,
            fontWeight: labelWeight,
          ),
          labelLarge: TextStyle(
            fontSize: 14,
            height: 20 / 14,
            fontWeight: labelWeight,
          ),
          labelMedium: TextStyle(fontWeight: labelWeight),
          labelSmall: TextStyle(fontWeight: labelWeight),
        ),
      );
  return theme.copyWith(
    textTheme: textTheme.copyWith(
      bodySmall: textTheme.bodySmall?.copyWith(color: supporting),
    ),
    appBarTheme: AppBarThemeData(
      backgroundColor: canvas,
      foregroundColor: foreground,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      titleTextStyle: textTheme.headlineMedium,
    ),
    dividerTheme: DividerThemeData(color: colors.outlineVariant, space: 1),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      errorMaxLines: 6,
      fillColor: colors.surface,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: colors.outline),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: foreground, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: colors.error, width: 2),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: colors.error, width: 2),
      ),
    ),
  );
}
