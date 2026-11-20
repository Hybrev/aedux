import 'package:material_ui/material_ui.dart';

const cloudWhite = Color(0xfff7f7f7);
const charcoal = Color(0xff191919);
const graphite = Color(0xff595959);
const mist = Color(0xffeeeeee);
const silver = Color(0xffd7d7d7);

ThemeData aevroTheme() {
  final colors = const ColorScheme.light(
    primary: charcoal,
    onPrimary: Colors.white,
    surface: cloudWhite,
    onSurface: charcoal,
    onSurfaceVariant: graphite,
    outline: Color(0xff858585),
  );
  final theme = ThemeData(
    colorScheme: colors,
    scaffoldBackgroundColor: cloudWhite,
  );
  final focusBorder = WidgetStateProperty.resolveWith<BorderSide?>(
    (states) => states.contains(WidgetState.focused)
        ? const BorderSide(width: 2, color: graphite)
        : null,
  );
  return theme.copyWith(
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ).copyWith(side: focusBorder),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(minimumSize: const Size(48, 48))
          .copyWith(side: focusBorder),
    ),
    inputDecorationTheme: const InputDecorationThemeData(
      border: OutlineInputBorder(),
    ),
  );
}

class SetupPage extends StatelessWidget {
  const SetupPage({
    super.key,
    required this.title,
    required this.sections,
    this.width = 520,
  });

  final String title;
  final List<Widget> sections;
  final double width;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
            children: [
              Text(title, style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 24),
              ...sections,
            ],
          ),
        ),
      ),
    ),
  );
}

class StatusText extends StatelessWidget {
  const StatusText(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(text),
    ),
  );
}

String modeName(bool extend) => extend ? 'Extend' : 'Mirror';
