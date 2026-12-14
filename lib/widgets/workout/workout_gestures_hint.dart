import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../services/tutorial_preferences.dart';
import '../motion/collapsible.dart';
import 'training_boundary_sheet.dart';

/// The sentence the hint says: the workout's interactions nobody can guess.
const String kWorkoutGesturesHint =
    'Tap a number to change it, or the circle to mark a set done. Hold a set '
    'to delete it, or an exercise name to reorder.';

/// A one-time notice above the first exercise that teaches the workout log's
/// hidden interactions. It shows while [TutorialPreferences] has the hint
/// pending (after the tour, or Settings → Replay tutorial) and the open
/// workout is a draft, and folds away for good on *Got it*.
///
/// It is one polite node with a real button: read in its place, never
/// announced as it appears.
class WorkoutGesturesHint extends StatefulWidget {
  /// False on a logged workout, where the hint has nothing to teach.
  final bool show;

  const WorkoutGesturesHint({required this.show, super.key});

  @override
  State<WorkoutGesturesHint> createState() => _WorkoutGesturesHintState();
}

class _WorkoutGesturesHintState extends State<WorkoutGesturesHint> {
  bool? _pending;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final pending = await TutorialPreferences.isWorkoutGesturesHintPending();
      if (mounted) setState(() => _pending = pending);
    } catch (error) {
      debugPrint('Could not read the workout hint preference: $error');
    }
  }

  Future<void> _dismiss() async {
    setState(() => _pending = false);
    try {
      await TutorialPreferences.dismissWorkoutGesturesHint();
    } catch (error) {
      debugPrint('Could not save the workout hint preference: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pending;
    // Until the preference is read there is nothing to show. The region is
    // built only then, so a pending hint is simply there rather than opening.
    if (pending == null) return const SizedBox.shrink();
    return Collapsible(
      open: pending && widget.show,
      child: Semantics(
        container: true,
        child: TrainingProgressNotice(
          icon: LucideIcons.hand,
          message: kWorkoutGesturesHint,
          actionLabel: 'Got it',
          onAction: _dismiss,
        ),
      ),
    );
  }
}
