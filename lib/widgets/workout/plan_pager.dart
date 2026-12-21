import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../../theme/motion.dart';
import '../../theme/spacing.dart';

/// How the workout's plans move as pages of one book (`WorkoutScreen`).
///
/// The logs sit side by side, a [gap] apart, and a horizontal drag carries
/// them with the finger one to one, so the next plan's log is seen coming
/// in while the current one goes. Let go, they settle on [AppMotion.settle]
/// carrying the hand's speed: on to the plan the drag was heading for once
/// it was flicked or carried far enough ([decide]), else back. Past the
/// first or last plan there is nothing to go to, so the log barely moves.
/// The header and the week bar hold still; the plan tabs' underline travels
/// with the pages.
abstract final class PlanPager {
  /// The space between two plans' logs while both are on screen.
  static const double gap = AppSpacing.lg;

  /// A release at least this fast, in logical pixels a second, goes on to
  /// the plan it is heading for however short the drag.
  static const double flingVelocity = 300;

  /// A slower release goes on once the drag has carried the log this share
  /// of the width, and never for less than [minCommit] pixels.
  static const double commitShare = 0.15;
  static const double minCommit = 40;

  /// Past the first or last plan, how far the log moves for each pixel the
  /// finger drags; it never moves more than [AppMotion.shift].
  static const double edgeFollow = 0.05;

  /// Rest, in pages: a few hundredths of a pixel on a phone.
  static const Tolerance rest = Tolerance(distance: 1e-4, velocity: 1e-3);

  /// The spring's natural rate. Thrown toward rest faster than this many
  /// times its distance, a critically damped spring overshoots once.
  static final double _springRate = math.sqrt(
    AppMotion.settle.stiffness / AppMotion.settle.mass,
  );

  /// Where a release goes, in plans from the current one: 1 for the next,
  /// -1 for the previous, 0 back. [offset] is how far the pages have been
  /// carried (positive toward the next plan); [velocity] is how fast they
  /// were moving, in logical pixels a second (positive toward the next
  /// plan, so against the finger's own sign). A flick goes on to the
  /// nearest place the way it was flicked, as a page view does, so a flick
  /// back against the drag returns. Slower, a drag that started from rest
  /// goes on once it has carried the pages [reach] pages; one that caught
  /// the pages mid-settle ([caught]) goes to the nearest place.
  static int decide({
    required double offset,
    required double velocity,
    required double reach,
    required bool caught,
  }) {
    final int way;
    if (velocity.abs() >= flingVelocity) {
      way = (offset + (velocity > 0 ? 0.5 : -0.5)).round();
    } else if (caught) {
      way = offset.round();
    } else {
      way = offset.abs() >= reach ? offset.sign.toInt() : 0;
    }
    return way.clamp(-1, 1);
  }

  /// How far a slow drag from rest has to carry the pages to go on, in
  /// pages, for pages [width] wide, [pitch] apart.
  static double reachFor(double width, double pitch) =>
      math.max(minCommit, width * commitShare) / pitch;

  /// The settle from [from] pages off rest, moving at [velocity] pages a
  /// second, to rest. Speed that would carry it past rest is kept short of
  /// that, so a page never overshoots its place.
  static Simulation settle(double from, double velocity) {
    var speed = velocity;
    final limit = _springRate * from.abs();
    // Moving toward rest: no faster than the spring can absorb.
    if (speed.sign == -from.sign && speed.abs() > limit) {
      speed = speed.sign * limit;
    }
    return SpringSimulation(AppMotion.settle, from, 0, speed, tolerance: rest);
  }

  /// How far the log moves for a finger [distance] past the first or last
  /// plan.
  static double atEdge(double distance) =>
      (distance * edgeFollow).clamp(-AppMotion.shift, AppMotion.shift);
}

/// One plan's page in the pager: placed [slot] pages from the current
/// plan, less how far the pager has been carried ([offset], in pages,
/// positive toward the next plan), [pitch] pixels to a page. Only the
/// transform changes per frame; the page is built once and passed through,
/// and is laid out and painted only while some of it is on screen.
///
/// Only the [current] page takes taps, focus and semantics, and runs its
/// tickers; a page coming in is announced once it is the current one.
class PlanPageSlot extends StatelessWidget {
  final Animation<double> offset;
  final int slot;
  final double pitch;
  final bool current;
  final Widget child;

  const PlanPageSlot({
    super.key,
    required this.offset,
    required this.slot,
    required this.pitch,
    required this.current,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return TickerMode(
      enabled: current,
      child: ExcludeFocus(
        excluding: !current,
        child: ExcludeSemantics(
          excluding: !current,
          child: IgnorePointer(
            ignoring: !current,
            child: AnimatedBuilder(
              animation: offset,
              // Its own layer, so a frame of the move repaints nothing.
              child: RepaintBoundary(child: child),
              builder: (context, child) {
                final dx = (slot - offset.value) * pitch;
                return Visibility(
                  visible: dx.abs() < width,
                  maintainState: true,
                  maintainAnimation: true,
                  child: Transform.translate(
                    offset: Offset(dx, 0),
                    child: child,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// The header's title as the pager changes plans: the title on show, keyed
/// by its plan, crosses to the next one in place over [AppMotion.quick], the
/// old one giving way on [AppMotion.exit]. Nothing animates while the plan
/// stays, and under reduced motion the title simply changes. Only the title
/// on show is announced or tapped.
class PlanTitleCrossing extends StatefulWidget {
  final Widget child;

  const PlanTitleCrossing({super.key, required this.child});

  @override
  State<PlanTitleCrossing> createState() => _PlanTitleCrossingState();
}

class _PlanTitleCrossingState extends State<PlanTitleCrossing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _crossing = AnimationController(
    vsync: this,
    duration: AppMotion.quick,
    value: 1,
  );
  Widget? _left;
  int _crossings = 0;

  static final Animatable<double> _arriving = CurveTween(
    curve: AppMotion.curve,
  );
  // The leaving title runs [AppMotion.exit] backwards, as a reverse curve
  // would: it gives way at once and is mostly gone in the first half.
  static final Animatable<double> _leaving = CurveTween(
    curve: AppMotion.exit,
  ).chain(Tween<double>(begin: 1, end: 0));

  @override
  void didUpdateWidget(PlanTitleCrossing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.child.key == oldWidget.child.key) return;
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _left = null;
      _crossing.value = 1;
      return;
    }
    _left = oldWidget.child;
    final crossing = ++_crossings;
    _crossing.forward(from: 0).whenCompleteOrCancel(() {
      // A crossing cut short by the next keeps that one's title.
      if (mounted && crossing == _crossings) setState(() => _left = null);
    });
  }

  @override
  void dispose() {
    _crossing.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final left = _left;
    return Stack(
      alignment: AlignmentDirectional.centerStart,
      children: [
        if (left != null)
          IgnorePointer(
            child: ExcludeSemantics(
              child: FadeTransition(
                opacity: _crossing.drive(_leaving),
                child: left,
              ),
            ),
          ),
        FadeTransition(
          opacity: _crossing.drive(_arriving),
          alwaysIncludeSemantics: true,
          child: widget.child,
        ),
      ],
    );
  }
}
