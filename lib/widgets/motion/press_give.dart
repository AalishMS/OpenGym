import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../theme/motion.dart';

/// A button gives under the finger and springs back when let go.
///
/// Wrap a filled button, a keypad key or any other control that is pressed
/// as an object. It shrinks to [scale] the moment a finger lands and returns
/// past full size ([AppMotion.spring]) on release, which is what makes a tap
/// feel like it landed on something.
///
/// It only watches the pointer (a [Listener]), so it adds no gesture
/// recognizer and cannot take a tap, a long press or a drag from its child,
/// and it leaves semantics alone. A press that turns into a scroll lets go
/// as soon as the finger has travelled the touch slop. Pass [enabled] false
/// while the child is disabled. Under reduced motion it stays still.
///
/// A card that owns an [InkWell] uses [PressScale] instead, which follows the
/// ink and so waits out a scroll before giving.
class PressGive extends StatefulWidget {
  final Widget child;
  final bool enabled;

  /// How small the child gets while pressed.
  final double scale;

  const PressGive({
    required this.child,
    this.enabled = true,
    this.scale = AppMotion.scale,
    super.key,
  });

  @override
  State<PressGive> createState() => _PressGiveState();
}

class _PressGiveState extends State<PressGive> {
  bool _pressed = false;
  Offset? _origin;

  void _set(bool pressed) {
    if (pressed == _pressed || !mounted) return;
    setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) {
    final give =
        _pressed && widget.enabled && !MediaQuery.disableAnimationsOf(context);
    return Listener(
      onPointerDown: (event) {
        _origin = event.position;
        _set(true);
      },
      onPointerMove: (event) {
        final origin = _origin;
        if (origin != null && (event.position - origin).distance > kTouchSlop) {
          _set(false);
        }
      },
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: give ? widget.scale : 1,
        // Down at once, back on a spring.
        duration: give ? AppMotion.press : AppMotion.standard,
        curve: give ? AppMotion.curve : AppMotion.spring,
        child: widget.child,
      ),
    );
  }
}
