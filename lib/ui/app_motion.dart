import 'package:material_ui/material_ui.dart';

abstract final class AppMotion {
  static const content = Duration(milliseconds: 180);
  static const dialogEnter = Duration(milliseconds: 240);
  static const dialogExit = Duration(milliseconds: 160);
  static const feedback = Duration(milliseconds: 120);
  static const curve = Curves.easeOutCubic;
}

class MotionEntrance extends StatefulWidget {
  const MotionEntrance({
    super.key,
    required this.child,
    this.trigger,
    this.offset = const Offset(0, 12),
    this.duration = AppMotion.content,
    this.animateOnMount = true,
  });

  final Widget child;
  final Object? trigger;
  final Offset offset;
  final Duration duration;
  final bool animateOnMount;

  @override
  State<MotionEntrance> createState() => _MotionEntranceState();
}

class _MotionEntranceState extends State<MotionEntrance>
    with SingleTickerProviderStateMixin {
  late final _progress = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: 1,
  );
  bool? _reduceMotion;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final firstBuild = _reduceMotion == null;
    _reduceMotion = reduceMotion;
    if (reduceMotion) {
      _progress.value = 1;
    } else if (firstBuild && widget.animateOnMount) {
      _progress.forward(from: 0);
    }
  }

  @override
  void didUpdateWidget(MotionEntrance oldWidget) {
    super.didUpdateWidget(oldWidget);
    _progress.duration = widget.duration;
    if (widget.trigger != oldWidget.trigger && _reduceMotion == false) {
      _progress.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _progress,
    child: widget.child,
    builder: (context, child) {
      final progress = AppMotion.curve.transform(_progress.value);
      return Transform.translate(
        offset: widget.offset * (1 - progress),
        child: Opacity(
          opacity: progress,
          alwaysIncludeSemantics: true,
          child: child,
        ),
      );
    },
  );
}
