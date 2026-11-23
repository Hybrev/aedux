import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import 'shared.dart';

class EdgePanelToggle extends StatefulWidget {
  const EdgePanelToggle({
    super.key,
    required this.size,
    required this.focusNode,
    required this.onPressed,
    required this.initialDock,
    required this.onDocked,
    required this.insets,
  });

  final Size size;
  final FocusNode focusNode;
  final VoidCallback onPressed;
  final Offset initialDock;
  final ValueChanged<Offset> onDocked;
  final EdgeInsets insets;

  @override
  State<EdgePanelToggle> createState() => _EdgePanelToggleState();
}

class _EdgePanelToggleState extends State<EdgePanelToggle>
    with SingleTickerProviderStateMixin {
  static const _extent = 56.0;
  static const _projectionSeconds = 0.14;
  static final _spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 230,
    ratio: 0.85,
  );

  late final _horizontal = AnimationController.unbounded(
    vsync: this,
    value: widget.initialDock.dx,
  );
  late double _height = widget.initialDock.dy;

  @override
  void dispose() {
    _horizontal.dispose();
    super.dispose();
  }

  void _move(Offset delta, Size travel) {
    _horizontal.value =
        (_horizontal.value + delta.dx / math.max(1, travel.width)).clamp(0, 1);
    setState(
      () => _height = (_height + delta.dy / math.max(1, travel.height)).clamp(
        0,
        1,
      ),
    );
  }

  void _dock(double velocity, double width) {
    final start = _horizontal.value.clamp(0.0, 1.0);
    final speed = (velocity / math.max(1, width)).clamp(-6.0, 6.0);
    final projected = start + speed * _projectionSeconds;
    final target = projected < 0.5 ? 0.0 : 1.0;
    widget.onDocked(Offset(target, _height));

    if (MediaQuery.disableAnimationsOf(context) || start == target) {
      _horizontal.value = target;
    } else {
      _horizontal.animateWith(
        SpringSimulation(
          _spring,
          start,
          target,
          speed,
          tolerance: const Tolerance(distance: 0.001, velocity: 0.004),
          snapToEnd: true,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final travel = Size(
      math.max(0, widget.size.width - widget.insets.horizontal - _extent),
      math.max(0, widget.size.height - widget.insets.vertical - _extent),
    );
    return AnimatedBuilder(
      animation: _horizontal,
      child: GestureDetector(
        onPanStart: (_) {
          _horizontal.value = _horizontal.value.clamp(0, 1);
        },
        onPanUpdate: (update) => _move(update.delta, travel),
        onPanEnd: (end) => _dock(end.velocity.pixelsPerSecond.dx, travel.width),
        onPanCancel: () => _dock(0, travel.width),
        child: Semantics(
          expanded: false,
          child: FocusRing(
            color: Colors.white,
            radius: 24,
            child: IconButton.filled(
              tooltip: 'Show session controls',
              focusNode: widget.focusNode,
              style: IconButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: charcoal,
                minimumSize: const Size(48, 48),
                iconSize: 18,
              ),
              onPressed: widget.onPressed,
              icon: const Icon(
                Icons.tune,
                semanticLabel: 'Show session controls',
              ),
            ),
          ),
        ),
      ),
      builder: (context, child) => Stack(
        children: [
          Positioned(
            left:
                widget.insets.left +
                _horizontal.value.clamp(0, 1) * travel.width,
            top: widget.insets.top + _height * travel.height,
            width: _extent,
            height: _extent,
            child: child!,
          ),
        ],
      ),
    );
  }
}
