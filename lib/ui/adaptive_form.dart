import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'app_motion.dart';
import 'display_panes.dart';
import 'shared.dart';

Future<T?> showAdaptiveForm<T>(BuildContext context, WidgetBuilder builder) =>
    Navigator.of(context, rootNavigator: true).push<T>(
      DialogRoute<T>(
        context: context,
        builder: builder,
        useSafeArea: false,
        barrierDismissible: false,
        traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
        anchorPoint: largestPane(MediaQuery.of(context)).center,
        animationStyle: MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : const AnimationStyle(
                duration: AppMotion.content,
                curve: AppMotion.curve,
              ),
      ),
    );

class AdaptiveForm extends StatelessWidget {
  const AdaptiveForm({
    super.key,
    required this.title,
    required this.children,
    this.onDismiss,
    this.announceTitle = false,
  });

  final String title;
  final List<Widget> children;
  final VoidCallback? onDismiss;
  final bool announceTitle;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
          final dialog =
              bounds.maxWidth >= 528 &&
              bounds.maxHeight >= 480 * math.max(1, scale);
          final dismiss = onDismiss ?? () => Navigator.maybePop(context);
          return Align(
            child: SizedBox(
              width: dialog ? 480 : double.infinity,
              height: dialog ? null : double.infinity,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: dialog ? bounds.maxHeight - 48 : bounds.maxHeight,
                ),
                child: Material(
                  color: dialog
                      ? Theme.of(context).colorScheme.surface
                      : Theme.of(context).scaffoldBackgroundColor,
                  borderRadius: BorderRadius.circular(dialog ? 16 : 0),
                  clipBehavior: Clip.antiAlias,
                  child: KeepFocusVisible(
                    constraints: bounds,
                    child: SingleChildScrollView(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.all(24),
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Stack(
                                children: [
                                  const SizedBox(
                                    height: 56,
                                    width: double.infinity,
                                  ),
                                  Padding(
                                    padding: EdgeInsetsDirectional.only(
                                      top: dialog ? 0 : 64,
                                      end: dialog ? 64 : 0,
                                    ),
                                    child: Semantics(
                                      namesRoute: true,
                                      header: true,
                                      liveRegion: announceTitle,
                                      child: Text(
                                        title,
                                        style: Theme.of(context)
                                            .textTheme
                                            .headlineMedium,
                                      ),
                                    ),
                                  ),
                                  PositionedDirectional(
                                    top: 0,
                                    start: dialog ? null : 0,
                                    end: dialog ? 0 : null,
                                    child: CloudIconButton(
                                      label: dialog ? 'Close' : 'Back',
                                      icon: dialog
                                          ? Icons.close
                                          : Icons.arrow_back,
                                      onPressed: dismiss,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 24),
                              ...children,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

class FormFieldInput extends StatelessWidget {
  const FormFieldInput({
    super.key,
    required this.controller,
    required this.label,
    this.focusNode,
    this.keyboardType,
    this.capitalization = TextCapitalization.none,
    this.error,
    this.onChanged,
    this.onSubmit,
    this.enabled = true,
    this.autofocus = false,
  });

  final TextEditingController controller;
  final String label;
  final FocusNode? focusNode;
  final TextInputType? keyboardType;
  final TextCapitalization capitalization;
  final String? error;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onSubmit;
  final bool enabled;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 4,
    children: [
      ExcludeSemantics(
        child: Text(label, style: Theme.of(context).textTheme.labelLarge),
      ),
      FocusRing(
        radius: 8,
        child: Semantics(
          label: label,
          child: TextField(
            controller: controller,
            focusNode: focusNode,
            keyboardType: keyboardType,
            textCapitalization: capitalization,
            textInputAction: onSubmit == null
                ? TextInputAction.next
                : TextInputAction.done,
            autocorrect: false,
            autofocus: autofocus,
            enabled: enabled,
            onChanged: onChanged,
            onSubmitted: onSubmit == null ? null : (_) => onSubmit!(),
            decoration: InputDecoration(
              errorText: error,
              errorStyle: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
      ),
    ],
  );
}
