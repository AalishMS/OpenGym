import 'package:flutter/material.dart';

import 'plan_pager.dart';

/// How a plan's log moves to another week: the whole log slides a page
/// width, the week left going out as the next comes in beside it, a
/// [PlanPager.gap] apart, on the same spring a tapped plan tab settles on.
/// A later week comes in from the end side, the way the week bar runs.
///
/// Only transforms move. Each log keeps its own layer, so a frame of the
/// slide composites two pictures and builds nothing; the week left is the
/// widget it was, kept as it stood. The slide starts on the frame after the
/// new week was first built and laid out, so that frame, the expensive one,
/// is not one of the slide's.
///
/// The week arriving takes taps, focus and semantics from its first frame;
/// the week leaving takes none. A change with [animate] false, or under
/// reduced motion, or with tickers muted, lands at rest.
class WeekSlide extends StatefulWidget {
  /// The week shown. A change of it slides.
  final Object identity;

  /// Whether the change goes to a later week.
  final bool forward;

  /// Whether a change of [identity] slides, read as it changes.
  final bool animate;

  final Widget child;

  const WeekSlide({
    super.key,
    required this.identity,
    required this.forward,
    required this.animate,
    required this.child,
  });

  @override
  State<WeekSlide> createState() => _WeekSlideState();
}

class _WeekSlideState extends State<WeekSlide>
    with SingleTickerProviderStateMixin {
  /// How far the week arriving still has to go, in pages: 1 as it starts
  /// beside the week left, 0 at rest.
  late final AnimationController _offset = AnimationController.unbounded(
    vsync: this,
  );

  Widget? _leaving;
  Object? _leavingIdentity;
  bool _forward = true;

  /// Counts slides, so a slide's late start can tell it was replaced.
  int _slide = 0;

  @override
  void didUpdateWidget(WeekSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.identity == oldWidget.identity) return;
    final slide = ++_slide;
    _offset.stop();
    final seen =
        widget.animate &&
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context);
    if (!seen) {
      _leaving = null;
      _leavingIdentity = null;
      _offset.value = 0;
      return;
    }
    _leaving = oldWidget.child;
    _leavingIdentity = oldWidget.identity;
    _forward = widget.forward;
    _offset.value = 1;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || slide != _slide) return;
      _offset.animateWith(PlanPager.settle(1, 0)).whenComplete(() {
        if (!mounted || slide != _slide) return;
        // Within a few hundredths of a pixel: rest exactly, so the log
        // never sits a fraction of a pixel off.
        _offset.value = 0;
        setState(() {
          _leaving = null;
          _leavingIdentity = null;
        });
      });
    });
  }

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  /// One week's log, in the same shape whether it is arriving, leaving or at
  /// rest, so a week keeps its state as it goes from one to another.
  Widget _page(Widget child, {required bool leaving}) => IgnorePointer(
    ignoring: leaving,
    child: ExcludeFocus(
      excluding: leaving,
      child: ExcludeSemantics(
        excluding: leaving,
        child: RepaintBoundary(child: child),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final leaving = _leaving;
    final arriving = _page(widget.child, leaving: false);
    final left = leaving == null ? null : _page(leaving, leaving: true);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final side = (_forward ? 1.0 : -1.0) * (rtl ? -1.0 : 1.0);
    // Each log owns its scroll position: two attached to one primary
    // controller would throw where its one position is read.
    return PrimaryScrollController.none(
      child: ClipRect(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final pitch = constraints.maxWidth + PlanPager.gap;
            return AnimatedBuilder(
              animation: _offset,
              builder: (context, _) {
                final at = _offset.value * pitch * side;
                // Keyed by week, so the log on show keeps its element, and
                // its state, as it becomes the log leaving. Both keys are
                // ValueKey<Object>: keys of different types never match.
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    if (left != null)
                      Transform.translate(
                        key: ValueKey<Object>(_leavingIdentity!),
                        offset: Offset(at - pitch * side, 0),
                        child: left,
                      ),
                    Transform.translate(
                      key: ValueKey<Object>(widget.identity),
                      offset: Offset(at, 0),
                      child: arriving,
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}
