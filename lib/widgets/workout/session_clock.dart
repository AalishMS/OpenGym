import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/workout_session.dart';
import '../../theme/app_theme.dart';
import '../../theme/spacing.dart';
import '../../utils/format.dart';

/// The session clock. It is read-only, so it gets no ground: a running clock
/// leads with an accent dot in primary ink, a paused one with the pause glyph
/// and a finished log with a timer, both in secondary ink.
class SessionClock extends StatelessWidget {
  final String elapsed;
  final WorkoutSession session;
  final TextStyle style;

  const SessionClock({
    super.key,
    required this.elapsed,
    required this.session,
    required this.style,
  });

  @override
  Widget build(BuildContext context) {
    final running = session.isTimerRunning;
    final accent = accentColor(context);
    final ink =
        running ? textPrimaryColor(context) : textSecondaryColor(context);
    final glyphSize = MediaQuery.textScalerOf(context).scale(style.fontSize!);
    final Widget glyph =
        running
            ? Container(
              width: glyphSize * .45,
              height: glyphSize * .45,
              decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
            )
            : Icon(
              session.isCompleted ? LucideIcons.timer : LucideIcons.pause,
              size: glyphSize,
              color: ink,
            );
    return Semantics(
      label:
          session.isCompleted
              ? 'Recorded duration $elapsed'
              : running
              ? 'Elapsed time $elapsed'
              : 'Paused at $elapsed',
      // One text run, so the time sits on the subtitle's baseline.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text.rich(
          TextSpan(
            children: [
              WidgetSpan(alignment: PlaceholderAlignment.middle, child: glyph),
              const WidgetSpan(
                child: SizedBox(width: AppSpacing.xs + AppSpacing.xxs),
              ),
              TextSpan(text: elapsed),
            ],
          ),
          key: const ValueKey('workout_elapsed_time'),
          maxLines: 1,
          style: style.copyWith(color: ink),
        ),
      ),
    );
  }
}

/// Builds with the time on [session]'s clock, again each second while it
/// runs, for a place outside the workout: Home's launcher and the resume
/// strip. Behind a pushed route or in another tab, where nobody sees it, it
/// holds still, and it builds with the right time on coming back.
class SessionTicker extends StatefulWidget {
  final WorkoutSession session;
  final Widget Function(BuildContext context, String elapsed) builder;

  const SessionTicker({
    super.key,
    required this.session,
    required this.builder,
  });

  @override
  State<SessionTicker> createState() => _SessionTickerState();
}

class _SessionTickerState extends State<SessionTicker> {
  Timer? _ticker;
  bool _inView = true;

  @override
  void initState() {
    super.initState();
    _syncTicker();
  }

  @override
  void didUpdateWidget(SessionTicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  void _syncTicker() {
    if (widget.session.isTimerRunning) {
      _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && _inView) setState(() {});
      });
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _inView = TickerMode.valuesOf(context).enabled && Visibility.of(context);
    return widget.builder(
      context,
      formatDuration(widget.session.elapsedSeconds()),
    );
  }
}
