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
/// The header and the week bar hold still, and the header goes with the
/// pages in place: the plan tabs' underline travels between the tabs, the
/// title gives way to the next plan's ([PlanTitles]) and the plan's colour
/// blends toward it (`CarriedPlanTheme`).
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
  /// finger drags at first. It gives less the further it is pulled, and
  /// never as far as [edgeReach].
  static const double edgeFollow = 0.3;
  static const double edgeReach = AppMotion.shift * 2;

  /// How long the workouts off show have to be still before their pages
  /// catch up with them.
  static const Duration catchUpAfter = Duration(milliseconds: 400);

  /// How many plans' pages the pager builds before they are asked for: the
  /// neighbours a swipe brings in, then the nearest plans a tab tap would.
  static const int kept = 7;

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
  /// plan: [edgeFollow] of the drag to begin with, then less and less, the
  /// way a stretched band resists.
  static double atEdge(double distance) {
    final pull = distance.abs() * edgeFollow / edgeReach;
    return distance.sign * edgeReach * (1 - 1 / (pull + 1));
  }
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

/// The header's titles as the pager moves between plans. The title on show
/// holds its place and gives way as the pages are carried ([offset], in
/// pages, positive toward the next plan), and the title of the plan coming
/// in takes the same place, so a title is read through a swipe the way its
/// log is seen through it. The two cross around half way, and where there
/// is no plan to go to the title on show stays whole.
///
/// At rest only the title on show is in the tree. Each title is keyed by
/// its plan ([currentKey] and the neighbours' keys), so the one coming in
/// is the same title once its plan is the one on show. Only that one is
/// announced or tapped.
class PlanTitles extends StatefulWidget {
  final Animation<double> offset;
  final Object currentKey;
  final Widget current;

  /// The plans a page away each side, where there is one built.
  final ({Object key, Widget title})? previous;
  final ({Object key, Widget title})? next;

  const PlanTitles({
    super.key,
    required this.offset,
    required this.currentKey,
    required this.current,
    required this.previous,
    required this.next,
  });

  /// How far the pages have been carried when the title on show has gone;
  /// the one coming in starts as far short of its place.
  static const double crossed = 0.6;

  @override
  State<PlanTitles> createState() => _PlanTitlesState();
}

class _PlanTitlesState extends State<PlanTitles> {
  bool _moving = false;

  @override
  void initState() {
    super.initState();
    _moving = widget.offset.value != 0;
    widget.offset.addListener(_moved);
  }

  @override
  void didUpdateWidget(PlanTitles oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.offset == widget.offset) return;
    oldWidget.offset.removeListener(_moved);
    widget.offset.addListener(_moved);
    _moving = widget.offset.value != 0;
  }

  @override
  void dispose() {
    widget.offset.removeListener(_moved);
    super.dispose();
  }

  void _moved() {
    final moving = widget.offset.value != 0;
    if (moving != _moving) setState(() => _moving = moving);
  }

  Widget _title(Object key, Widget title, _TitleFade fade) {
    final shown = fade.side == 0;
    return IgnorePointer(
      key: ValueKey(key),
      ignoring: !shown,
      child: ExcludeSemantics(
        excluding: !shown,
        child: FadeTransition(
          opacity: widget.offset.drive(fade),
          alwaysIncludeSemantics: shown,
          child: title,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final previous = widget.previous;
    final next = widget.next;
    return Stack(
      alignment: AlignmentDirectional.centerStart,
      children: [
        if (_moving && previous != null)
          _title(previous.key, previous.title, const _TitleFade(-1)),
        if (_moving && next != null)
          _title(next.key, next.title, const _TitleFade(1)),
        _title(
          widget.currentKey,
          widget.current,
          _TitleFade(0, before: previous != null, after: next != null),
        ),
      ],
    );
  }
}

/// A title's opacity for how far the pages have been carried: the title on
/// show ([side] 0), which gives way toward a side with a plan on it, or the
/// title of the plan on [side]. A title is as visible coming in at some
/// distance from its place as it is going out at that distance, so making
/// the plan coming in the one on show changes nothing on screen.
class _TitleFade extends Animatable<double> {
  final int side;
  final bool before;
  final bool after;

  const _TitleFade(this.side, {this.before = false, this.after = false});

  @override
  double transform(double t) {
    if (side != 0) {
      final toward = (t * side).clamp(0.0, 1.0);
      return 1 - ((1 - toward) / PlanTitles.crossed).clamp(0.0, 1.0);
    }
    final gives = t > 0 ? after : before;
    return gives ? 1 - (t.abs() / PlanTitles.crossed).clamp(0.0, 1.0) : 1;
  }
}
