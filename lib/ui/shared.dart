import 'package:material_ui/material_ui.dart';

import '../session/local_link.dart';
import 'cloud_theme.dart';
import 'display_panes.dart';

export 'cloud_theme.dart';

class CloudButton extends StatelessWidget {
  const CloudButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.variant = CloudButtonVariant.primary,
    this.icon,
    this.focusNode,
  });

  final VoidCallback? onPressed;
  final Widget child;
  final CloudButtonVariant variant;
  final Widget? icon;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final style = cloudButtonStyle(
      variant,
      reduceMotion: MediaQuery.disableAnimationsOf(context),
    );
    final content = icon == null
        ? child
        : Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 8,
            children: [
              ExcludeSemantics(child: icon!),
              Flexible(child: child),
            ],
          );
    return FocusRing(
      color: isViewerButton(variant) ? Colors.white : charcoal,
      child: variant == CloudButtonVariant.text
          ? TextButton(
              onPressed: onPressed,
              focusNode: focusNode,
              style: style,
              child: content,
            )
          : FilledButton(
              onPressed: onPressed,
              focusNode: focusNode,
              style: style,
              child: content,
            ),
    );
  }
}

class CloudIconButton extends StatelessWidget {
  const CloudIconButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.focusNode,
    this.dark = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final FocusNode? focusNode;
  final bool dark;

  @override
  Widget build(BuildContext context) => FocusRing(
    color: dark ? Colors.white : charcoal,
    child: IconButton(
      tooltip: label,
      focusNode: focusNode,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        foregroundColor: dark ? Colors.white : charcoal,
        backgroundColor: dark ? graphite : mist,
        minimumSize: const Size.square(48),
        iconSize: 18,
        visualDensity: VisualDensity.standard,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      icon: Icon(icon, semanticLabel: label),
    ),
  );
}

class CloudSelect<T> extends StatelessWidget {
  const CloudSelect({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    this.placeholder,
  });

  final String label;
  final T? value;
  final Map<T, String> options;
  final ValueChanged<T>? onChanged;
  final String? placeholder;

  @override
  Widget build(BuildContext context) {
    Widget selected(String text) => ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        heightFactor: 1,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(label, style: Theme.of(context).textTheme.labelLarge),
                Text(text),
              ],
            ),
          ),
        ),
      ),
    );
    return FocusRing(
      child: Material(
        color: CloudSurfaces.of(context).selected,
        borderRadius: BorderRadius.circular(10),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            value: value,
            hint: placeholder == null ? null : selected(placeholder!),
            isExpanded: true,
            itemHeight: null,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            borderRadius: BorderRadius.circular(10),
            icon: const Icon(Icons.expand_more, size: 18),
            onChanged: onChanged == null
                ? null
                : (option) {
                    if (option != null) onChanged!(option);
                  },
            selectedItemBuilder: (_) => options.values.map(selected).toList(),
            items: [
              for (final MapEntry(key: option, value: name) in options.entries)
                DropdownMenuItem(
                  value: option,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(name),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class SetupPage extends StatelessWidget {
  const SetupPage({
    super.key,
    this.title,
    required this.sections,
    this.actions = const [],
    this.width = 520,
    this.desktop = false,
  });

  final String? title;
  final List<Widget> sections;
  final List<Widget> actions;
  final double width;
  final bool desktop;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final pane = largestPane(media);
    if (!desktop && pane.size != media.size) {
      return DisplayFeatureSubScreen(
        anchorPoint: pane.center,
        child: Builder(builder: _buildPage),
      );
    }
    return _buildPage(context);
  }

  Widget _buildPage(BuildContext context) => Scaffold(
    appBar: setupAppBar(context, desktop: desktop),
    body: SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width),
          child: CustomScrollView(
            key: ValueKey(title),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(24, desktop ? 32 : 24, 24, 24),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    if (title case final heading?) ...[
                      ScreenTitle(heading, desktop: desktop),
                      const SizedBox(height: 24),
                    ],
                    ...sections,
                  ]),
                ),
              ),
              if (actions.isNotEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 8,
                      children: actions,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

AppBar setupAppBar(BuildContext context, {bool desktop = false}) => AppBar(
  backgroundColor: desktop ? Theme.of(context).colorScheme.surface : null,
  leading: ModalRoute.of(context)?.canPop == true
      ? CloudIconButton(
          label: 'Back',
          icon: Icons.arrow_back,
          onPressed: () => Navigator.maybePop(context),
        )
      : null,
  title: Row(
    children: [
      if (ModalRoute.of(context)?.canPop != true) ...[
        const Icon(Icons.desktop_windows_outlined, size: 20),
        const SizedBox(width: 12),
      ],
      const Flexible(child: Text('Aedux')),
    ],
  ),
  bottom: desktop
      ? const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1),
        )
      : null,
);

class ScreenTitle extends StatelessWidget {
  const ScreenTitle(this.text, {super.key, this.desktop = false});

  final String text;
  final bool desktop;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Semantics(
      header: true,
      child: Text(
        text,
        style: desktop ? type.headlineLarge : type.headlineMedium,
      ),
    );
  }
}

class SectionHeading extends StatelessWidget {
  const SectionHeading(this.text, {super.key, this.action});

  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final title = Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleLarge),
    );
    return action == null
        ? title
        : Row(
            spacing: 8,
            children: [
              Expanded(child: title),
              action!,
            ],
          );
  }
}

class CloudPanel extends StatelessWidget {
  const CloudPanel({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surface,
    borderRadius: BorderRadius.circular(12),
    child: Padding(padding: const EdgeInsets.all(16), child: child),
  );
}

class StatusText extends StatelessWidget {
  const StatusText(
    this.text, {
    super.key,
    this.icon,
    this.color,
    this.live = true,
    this.style,
  });

  final String text;
  final IconData? icon;
  final Color? color;
  final bool live;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: live,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon case final symbol?) ...[
            ExcludeSemantics(child: Icon(symbol, color: color, size: 20)),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Text(
              text,
              style: (style ?? Theme.of(context).textTheme.titleMedium)
                  ?.copyWith(color: color),
            ),
          ),
        ],
      ),
    ),
  );
}

class StatusPanel extends StatelessWidget {
  const StatusPanel({
    super.key,
    required this.title,
    required this.icon,
    this.detail,
    this.action,
  });

  final String title;
  final IconData icon;
  final String? detail;
  final Widget? action;

  @override
  Widget build(BuildContext context) => CloudPanel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        StatusText(title, icon: icon),
        if (detail case final text?)
          Text(
            text,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        if (action case final button?) ...[const SizedBox(height: 8), button],
      ],
    ),
  );
}

class DeviceRow extends StatelessWidget {
  const DeviceRow({
    super.key,
    required this.name,
    required this.icon,
    this.detail,
    this.selected = false,
    this.onTap,
  });

  final String name;
  final IconData icon;
  final String? detail;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => FocusRing(
    child: ExcludeFocus(
      excluding: onTap == null,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        leading: Icon(icon),
        title: Text(name, style: Theme.of(context).textTheme.titleMedium),
        subtitle: detail == null
            ? null
            : Text(detail!, style: Theme.of(context).textTheme.bodySmall),
        selected: selected,
        selectedTileColor: CloudSurfaces.of(context).selected,
        selectedColor: charcoal,
        onTap: onTap,
        trailing: selected
            ? const ExcludeSemantics(child: Icon(Icons.check))
            : null,
      ),
    ),
  );
}

class FocusRing extends StatefulWidget {
  const FocusRing({
    super.key,
    required this.child,
    this.color = charcoal,
    this.radius = 10,
  });

  final Widget child;
  final Color color;
  final double radius;

  @override
  State<FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<FocusRing> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    includeSemantics: false,
    onFocusChange: (focused) => setState(() => _focused = focused),
    child: Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(widget.radius + 4),
        border: Border.all(
          width: 2,
          color: _focused ? widget.color : Colors.transparent,
        ),
      ),
      child: widget.child,
    ),
  );
}

class KeepFocusVisible extends StatefulWidget {
  const KeepFocusVisible({
    super.key,
    required this.constraints,
    required this.child,
    this.layout,
  });

  final BoxConstraints constraints;
  final Widget child;
  final Object? layout;

  @override
  State<KeepFocusVisible> createState() => _KeepFocusVisibleState();
}

class _KeepFocusVisibleState extends State<KeepFocusVisible> {
  @override
  void didUpdateWidget(KeepFocusVisible oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.constraints == widget.constraints &&
        oldWidget.layout == widget.layout) {
      return;
    }
    final focus = FocusManager.instance.primaryFocus;
    final focusedContext = focus?.context;
    if (focusedContext == null || !focusedContext.mounted) return;
    var inside = false;
    focusedContext.visitAncestorElements((element) {
      inside = element == context;
      return !inside;
    });
    if (!inside) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final focused = focus?.context;
      if (!mounted || focused == null || !focused.mounted) return;
      var target = focused;
      focused.visitAncestorElements((element) {
        if (element == context) return false;
        if (element.widget is FocusRing) {
          target = element;
          return false;
        }
        return true;
      });
      if (FocusManager.instance.primaryFocus != focus) focus?.requestFocus();
      Scrollable.ensureVisible(
        target,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
      Scrollable.ensureVisible(
        target,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class DisplayModePicker extends StatelessWidget {
  const DisplayModePicker({
    super.key,
    required this.mode,
    required this.canExtend,
    required this.onChanged,
  });

  final DisplayMode mode;
  final bool canExtend;
  final ValueChanged<DisplayMode> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 8,
    children: [
      Text('Display mode', style: Theme.of(context).textTheme.labelLarge),
      LayoutBuilder(
        builder: (context, bounds) {
          final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final vertical = bounds.maxWidth < 220 * textScale;
          final segmentStyle =
              TextButtonTheme.of(context).style ?? const ButtonStyle();
          return DecoratedBox(
            decoration: BoxDecoration(
              color: CloudSurfaces.of(context).selected,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: TextButtonTheme(
                data: TextButtonThemeData(
                  style: segmentStyle.copyWith(
                    side: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.focused)
                          ? const BorderSide(color: charcoal, width: 2)
                          : BorderSide.none,
                    ),
                  ),
                ),
                child: SegmentedButton<DisplayMode>(
                  direction: vertical ? Axis.vertical : Axis.horizontal,
                  expandedInsets: vertical ? null : EdgeInsets.zero,
                  selectedIcon: const Icon(Icons.check, size: 18),
                  segments: [
                    const ButtonSegment(
                      value: DisplayMode.mirror,
                      label: Text('Mirror'),
                    ),
                    ButtonSegment(
                      value: DisplayMode.extend,
                      label: const Text('Extend'),
                      enabled: canExtend,
                      icon: canExtend
                          ? null
                          : const Icon(Icons.block, size: 18),
                    ),
                  ],
                  selected: {mode},
                  onSelectionChanged: (selection) =>
                      onChanged(selection.single),
                  style: SegmentedButton.styleFrom(
                    foregroundColor: charcoal,
                    selectedForegroundColor: charcoal,
                    selectedBackgroundColor: Colors.white,
                    disabledForegroundColor: graphite,
                    minimumSize: const Size(48, 48),
                    side: BorderSide.none,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
      if (!canExtend)
        Text(
          'This computer supports Mirror only.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
    ],
  );
}

String modeName(bool extend) => extend ? 'Extend' : 'Mirror';

Future<bool> confirmForget(BuildContext context, String device) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text('Forget $device?'),
        content: const Text('This device will need to pair again.'),
        actions: [
          CloudButton(
            variant: CloudButtonVariant.secondary,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          CloudButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Forget device'),
          ),
        ],
      ),
    ) ??
    false;
