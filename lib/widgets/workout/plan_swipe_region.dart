import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Recognizes deliberate plan swipes while leaving vertical scrolling and
/// nested horizontal controls to their own gesture recognizers, and reports
/// the drag for the workout pager to follow and settle.
class PlanSwipeRegion extends StatefulWidget {
  final Widget child;

  /// Whether a horizontal drag here moves among the plans.
  final bool enabled;

  /// A drag was recognised as a plan swipe.
  final VoidCallback? onDragStart;

  /// How far the finger has dragged since the drag was recognised, in
  /// logical pixels. The movement it took to tell a swipe from a scroll is
  /// left out, so content that follows the finger starts from where it is
  /// instead of jumping to catch up, as a page view does.
  final ValueChanged<double>? onDragUpdate;

  /// The finger let go after dragging [distance] since the drag was
  /// recognised, at [velocity] logical pixels per second.
  final void Function(double distance, double velocity)? onDragEnd;

  /// The drag was taken away before it ended.
  final VoidCallback? onDragCancel;

  const PlanSwipeRegion({
    super.key,
    required this.child,
    this.enabled = true,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    this.onDragCancel,
  });

  @override
  State<PlanSwipeRegion> createState() => _PlanSwipeRegionState();
}

class _PlanSwipeRegionState extends State<PlanSwipeRegion> {
  /// How far the finger has moved since it touched down.
  double _dragDistance = 0;

  /// [_dragDistance] when the drag was recognised.
  double? _recognisedAt;

  double get _followed => _dragDistance - (_recognisedAt ?? _dragDistance);

  @override
  void didUpdateWidget(PlanSwipeRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Disabled mid-drag, the recognizer goes without ending the drag: end it
    // here, so what followed the finger goes back.
    if (oldWidget.enabled && !widget.enabled && _recognisedAt != null) {
      _dragDistance = 0;
      _recognisedAt = null;
      widget.onDragCancel?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: {
        if (widget.enabled)
          _PlanDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<_PlanDragGestureRecognizer>(
                () => _PlanDragGestureRecognizer(),
                (instance) {
                  instance
                    ..dragStartBehavior = DragStartBehavior.down
                    ..onlyAcceptDragOnThreshold = true
                    ..onStart = (_) {
                      _dragDistance = 0;
                      _recognisedAt = null;
                    }
                    ..onUpdate = (details) {
                      _dragDistance += details.delta.dx;
                      // The first update carries the movement since touch
                      // down (DragStartBehavior.down), the slop included.
                      if (_recognisedAt == null) {
                        _recognisedAt = _dragDistance;
                        widget.onDragStart?.call();
                      }
                      widget.onDragUpdate?.call(_followed);
                    }
                    ..onEnd = (details) {
                      if (_recognisedAt != null) {
                        widget.onDragEnd?.call(
                          _followed,
                          details.primaryVelocity ?? 0,
                        );
                      }
                      _dragDistance = 0;
                      _recognisedAt = null;
                    }
                    ..onCancel = () {
                      if (_recognisedAt != null) widget.onDragCancel?.call();
                      _dragDistance = 0;
                      _recognisedAt = null;
                    };
                },
              ),
      },
      child: widget.child,
    );
  }
}

class _PlanDragGestureRecognizer extends HorizontalDragGestureRecognizer {
  int? _pointer;
  Offset _movement = Offset.zero;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_pointer == null) {
      _pointer = event.pointer;
      _movement = Offset.zero;
    }
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent && event.pointer == _pointer) {
      _movement += event.delta;
    }
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    // Check the angle before accepting: horizontal drag update callbacks have
    // already discarded dy, so they cannot disambiguate diagonal gestures.
    return _movement.dx.abs() > _movement.dy.abs() * 1.5 &&
        super.hasSufficientGlobalDistanceToAccept(
          pointerDeviceKind,
          deviceTouchSlop,
        );
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    super.didStopTrackingLastPointer(pointer);
    _pointer = null;
    _movement = Offset.zero;
  }
}
