import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../../theme/motion.dart';
import '../motion/page_switcher.dart';

/// The plan switch, as a trade between two pages of one book. The header,
/// the plan tabs and the week bar hold still; only the log moves.
///
/// The workout being switched away from starts its log leaving the moment
/// the switch is chosen, from wherever the finger left it and at the hand's
/// speed ([WorkoutLogMotion.leave]), before the save that has to come first.
/// It stays in sight while it goes. Once that save is done, this route
/// pushes the chosen plan's workout over it. That page is opaque where it
/// holds still, but its body lets the replaced page show through until it
/// has landed ([PlanSwitchArrival]), so the old log is seen going as the new
/// one comes in over it from the other side: [AppMotion.swipeShift] over
/// [AppMotion.enter] on [AppMotion.curve].
///
/// From the push on, both logs and the title run on this route's one
/// animation ([WorkoutLogMotion.handOver]): the old log clears out over the
/// first part ([PlanSwitchFades.leaving]) while the new one fades in from
/// early on ([PlanSwitchFades.arriving]), so the two cross and there is
/// never a frame with neither. A save that takes a frame or a fifth of a
/// second only changes when the trade starts, never how it looks; one that
/// outlasts [AppMotion.long] has let the old log go by itself.
///
/// Once the switch has landed the page is an ordinary one: Back, the
/// platform's back gestures (Android's predictive back, iOS's edge swipe) and
/// the pop transition all come from the theme, exactly as for the workout it
/// replaced, and it lets go of that route. Under reduced motion the switch
/// lands at once.
class PlanSwitchRoute extends MaterialPageRoute<void> {
  /// +1 when the chosen plan comes after the current one, so its log enters
  /// from the right; -1 when it comes before.
  final double direction;

  /// The plan tab the switch left, for the underline to slide from.
  final int fromIndex;

  /// Where the replaced page's plan tabs stood scrolled.
  final double tabOffset;

  /// The plan title, marker colour and accent the switch left, for the
  /// header to cross from ([PlanSwitchArrival]).
  final String fromTitle;
  final Color fromMarker;
  final Color fromAccent;

  /// The workout being switched away from, until the switch has landed.
  /// Only the push needs it; held any longer, each switch would keep the
  /// disposed workout before it alive, and that one the one before it.
  Route<dynamic>? _replacing;
  final bool reduceMotion;

  /// True until the switch has landed.
  bool _switching = true;

  PlanSwitchRoute({
    required super.builder,
    required this.direction,
    required this.fromIndex,
    required this.tabOffset,
    required this.fromTitle,
    required this.fromMarker,
    required this.fromAccent,
    required this._replacing,
    required this.reduceMotion,
  });

  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : AppMotion.enter;

  @override
  Duration get reverseTransitionDuration =>
      reduceMotion ? Duration.zero : super.reverseTransitionDuration;

  // The platform's transitions would also move the outgoing workout aside;
  // here it stays where it is while the new one arrives over it. Any other
  // page under this one (Home) still takes part as usual.
  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) =>
      previousRoute != _replacing && super.canTransitionFrom(previousRoute);

  @override
  TickerFuture didPush() {
    final pushed = super.didPush();
    pushed.whenCompleteOrCancel(() {
      _switching = false;
      _replacing = null;
    });
    return pushed;
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // One tree shape before and after the switch lands, so the workout keeps
    // its state: the platform's transition sits still while the log comes
    // in, and the arrival sits still for everything after.
    final switching = _switching;
    return super.buildTransitions(
      context,
      switching ? kAlwaysCompleteAnimation : animation,
      secondaryAnimation,
      PlanSwitchArrival(
        animation: switching ? animation : kAlwaysCompleteAnimation,
        arriving: switching,
        direction: direction,
        fromIndex: fromIndex,
        tabOffset: tabOffset,
        fromTitle: fromTitle,
        fromMarker: fromMarker,
        fromAccent: fromAccent,
        child: child,
      ),
    );
  }
}

/// How the two logs of a plan switch fade over the arrival's one animation.
///
/// Not [PageSwitchTransition]'s fade-through: there both pages start at rest,
/// so a beat with neither reads as a turn. Here the old log is already in
/// flight from the finger when the trade starts, and a beat with neither
/// reads as a blink between two separate moves. So they cross: the new log
/// is seen from a tenth of the way, while it still travels fast enough to
/// carry the old one's speed on, and the old one is gone by 40%.
abstract final class PlanSwitchFades {
  /// The leaving log's (and title's) fade, as the share of it gone.
  static const Interval leaving = Interval(0, 0.4);

  /// The arriving log's (and title's) fade in.
  static const Interval arriving = Interval(0.1, 0.7, curve: AppMotion.curve);
}

/// What a workout arriving by a plan switch needs from its route: how far
/// its log has come in, from which side, where the replaced page's plan
/// tabs stood, and the title and colours its header crosses from. Only
/// [arriving] changes for the page, once, when it lands.
class PlanSwitchArrival extends InheritedWidget {
  /// The arrival, 0 to 1 over [AppMotion.enter]; complete once landed.
  final Animation<double> animation;

  /// True until the switch has landed.
  final bool arriving;
  final double direction;
  final int fromIndex;
  final double tabOffset;
  final String fromTitle;
  final Color fromMarker;
  final Color fromAccent;

  const PlanSwitchArrival({
    super.key,
    required this.animation,
    required this.arriving,
    required this.direction,
    required this.fromIndex,
    required this.tabOffset,
    required this.fromTitle,
    required this.fromMarker,
    required this.fromAccent,
    required super.child,
  });

  static PlanSwitchArrival? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PlanSwitchArrival>();

  // Rebuilt on every frame of the push with the same animation, which the
  // log follows by itself; the page only rebuilds when it lands.
  @override
  bool updateShouldNotify(PlanSwitchArrival oldWidget) =>
      arriving != oldWidget.arriving || animation != oldWidget.animation;
}

/// How faint the log gets as a swipe carries it toward another plan: half,
/// so it reads as a page being moved aside, still legible if let go.
const double _swipeFadeFloor = 0.5;

/// The share of the width at which a swipe has faded the log to the floor.
const double _swipeFadeReach = 0.4;

/// How far the log moves for each pixel the finger drags past the first or
/// last plan, where there is nothing to go to.
const double _edgeFollow = 0.05;

/// The workout log's own sideways motion among the plans, in logical pixels:
/// following a plan swipe one to one and fading as it goes, rubber-banding
/// at the first and last plan, springing back when let go, and leaving when
/// the plan changes. [PlanLogTransition] applies it.
class WorkoutLogMotion {
  WorkoutLogMotion(TickerProvider vsync)
    : offset = AnimationController.unbounded(vsync: vsync),
      leaving = AnimationController(vsync: vsync, duration: AppMotion.long);

  /// How far the log has moved sideways.
  final AnimationController offset;

  /// How long the log has waited to be replaced, 0 to 1 over
  /// [AppMotion.long]. It fades on [AppMotion.exit], so through the frame or
  /// two a save takes it has barely dimmed, and only a save that outlasts it
  /// leaves the page without a log.
  final AnimationController leaving;

  /// How far the workout replacing this one has arrived ([handOver]). It
  /// only goes up, so the old log never comes back once it has cleared out.
  final ValueNotifier<double> _replaced = ValueNotifier(0);
  Animation<double>? _replacement;

  /// Whether [_replacement] has started forward. A replacing route takes
  /// on the value of the route it replaces until its push starts, so what
  /// it reads before then is not how far it has come.
  bool _replacementStarted = false;

  late final Listenable listenable = Listenable.merge([
    offset,
    leaving,
    _replaced,
  ]);

  /// How far the log moves for each pixel the finger drags.
  double _follow = 1;

  /// Whether the log is travelling toward another plan, and so fades.
  bool _fades = false;

  /// The spring's natural rate. A critically damped spring thrown toward its
  /// end faster than this many times the distance overshoots it once.
  static final double _springRate = math.sqrt(
    AppMotion.settle.stiffness / AppMotion.settle.mass,
  );

  /// A tenth of a pixel is rest; the spring's default tolerance would keep
  /// ticking through invisible fractions of one.
  static const Tolerance _rest = Tolerance(distance: 0.1, velocity: 1);

  /// The log's opacity for a page [width] wide.
  double opacity(double width) {
    var opacity =
        (1 - AppMotion.exit.transform(leaving.value)) *
        (1 - PlanSwitchFades.leaving.transform(_replaced.value));
    if (_fades && width > 0) {
      final travelled = offset.value.abs() / (width * _swipeFadeReach);
      opacity *= 1 - (1 - _swipeFadeFloor) * math.min(travelled, 1);
    }
    return opacity;
  }

  /// Follows a drag [distance] pixels from where it began. [towardPlan] says
  /// there is a plan to go to that way: the log then moves with the finger
  /// and fades. Past the first or last plan it barely moves, so the edge
  /// reads as an edge.
  void follow(double distance, {required bool towardPlan}) {
    _fades = towardPlan;
    _follow = towardPlan ? 1 : _edgeFollow;
    final moved = distance * _follow;
    offset.value =
        towardPlan ? moved : moved.clamp(-AppMotion.shift, AppMotion.shift);
  }

  /// Springs back to rest, carrying the finger's release [velocity] so a
  /// flick and a slow let-go settle differently, as the hand did. Critically
  /// damped, so it never overshoots; the opacity comes back with it.
  void settle(double velocity) {
    _letGoOfReplacement();
    _replaced.value = 0;
    if (leaving.value > 0) {
      leaving.animateBack(
        0,
        duration: AppMotion.standard,
        curve: AppMotion.curve,
      );
    }
    final from = offset.value;
    if (from == 0 && velocity == 0) {
      offset.value = 0;
      return;
    }
    // Content held at the end of its travel had stopped following the
    // finger, so it has no speed of its own away from rest.
    var speed = velocity * _follow;
    if (!_fades && from.abs() >= AppMotion.shift && speed.sign == from.sign) {
      speed = 0;
    }
    offset
        .animateWith(
          SpringSimulation(AppMotion.settle, from, 0, speed, tolerance: _rest),
        )
        .whenComplete(() => offset.value = 0);
  }

  /// Leaves for the plan [direction] away (+1 the next), carrying on from
  /// wherever it is: by [distance] further, on the same spring as a settle
  /// so the finger's [velocity] carries it out, while it fades away within
  /// the first part of the trade.
  void leave({
    required double direction,
    required double velocity,
    required double distance,
  }) {
    _fades = true;
    _follow = 1;
    final from = offset.value;
    // Only speed already carrying the log out goes with it; a flick back
    // that still switched starts it from rest.
    final speed = velocity * direction < 0 ? velocity : 0.0;
    // Reaching further than a hard flick would overshoot keeps the log
    // going one way.
    final reach = math.max(distance, speed.abs() / _springRate);
    offset.animateWith(
      SpringSimulation(
        AppMotion.settle,
        from,
        from - direction * reach,
        speed,
        tolerance: _rest,
      ),
    );
    leaving.forward();
  }

  /// The workout replacing this one has been pushed, arriving on
  /// [arrival]: from here the log clears out on that same animation, so the
  /// two logs cross rather than one going before the other comes.
  void handOver(Animation<double> arrival) {
    _letGoOfReplacement();
    _replacement = arrival..addListener(_followReplacement);
    _followReplacement();
  }

  void _followReplacement() {
    final replacement = _replacement;
    if (replacement == null) return;
    if (replacement.status == AnimationStatus.forward) {
      _replacementStarted = true;
    }
    if (!_replacementStarted) return;
    if (replacement.value > _replaced.value) {
      _replaced.value = replacement.value;
    }
  }

  void _letGoOfReplacement() {
    _replacement?.removeListener(_followReplacement);
    _replacement = null;
    _replacementStarted = false;
  }

  /// At rest at once, for reduced motion.
  void rest() {
    _letGoOfReplacement();
    _replaced.value = 0;
    offset.value = 0;
    leaving.value = 0;
  }

  void dispose() {
    _letGoOfReplacement();
    _replaced.dispose();
    offset.dispose();
    leaving.dispose();
  }
}

/// Moves one part of a workout page (its log, or a notice above it) as the
/// page moves among the plans: its own [motion], and, while the page arrives
/// by a plan switch, coming in from [arrivingFrom] pixels aside and fading in
/// as [PlanSwitchFades.arriving] says. Only the transform and opacity change per frame; the
/// child is built once and passed through.
///
/// The arriving log is laid out, tappable and announced from its first
/// frame. A [leaving] log leaves the semantics tree; the page stops taking
/// taps then too, as it does for any navigation.
class PlanLogTransition extends StatelessWidget {
  final WorkoutLogMotion motion;
  final Animation<double> arrival;
  final double arrivingFrom;
  final bool leaving;
  final Widget child;

  const PlanLogTransition({
    super.key,
    required this.motion,
    required this.arrival,
    required this.arrivingFrom,
    required this.leaving,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    // The outer boundary keeps each frame's move from repainting the header
    // and bars; the inner one keeps it from repainting the log, which moves
    // as one picture while both logs are on screen.
    return RepaintBoundary(
      child: ExcludeSemantics(
        excluding: leaving,
        child: AnimatedBuilder(
          animation: Listenable.merge([motion.listenable, arrival]),
          child: RepaintBoundary(child: child),
          builder: (context, child) {
            final arrived = arrival.value;
            return Opacity(
              opacity:
                  motion.opacity(width) *
                  PlanSwitchFades.arriving.transform(arrived),
              alwaysIncludeSemantics: true,
              child: Transform.translate(
                offset: Offset(
                  motion.offset.value +
                      arrivingFrom * (1 - AppMotion.curve.transform(arrived)),
                  0,
                ),
                child: child,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The header's title while its page arrives by a plan switch: the title
/// the switch [left] crosses to this page's in place, on the arrival's own
/// [animation] and the logs' fades ([PlanSwitchFades]), so the name changes
/// with the log rather than ahead of it. Only [child] is announced or
/// tapped.
class PlanTitleCrossing extends StatelessWidget {
  final Animation<double> animation;
  final Widget left;
  final Widget child;

  const PlanTitleCrossing({
    super.key,
    required this.animation,
    required this.left,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: AlignmentDirectional.centerStart,
      children: [
        IgnorePointer(
          child: ExcludeSemantics(
            child: FadeTransition(
              opacity: animation.drive(
                Tween<double>(
                  begin: 1,
                  end: 0,
                ).chain(CurveTween(curve: PlanSwitchFades.leaving)),
              ),
              child: left,
            ),
          ),
        ),
        FadeTransition(
          opacity: animation.drive(CurveTween(curve: PlanSwitchFades.arriving)),
          alwaysIncludeSemantics: true,
          child: child,
        ),
      ],
    );
  }
}
