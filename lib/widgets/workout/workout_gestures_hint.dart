import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../services/tutorial_preferences.dart';
import '../../theme/app_theme.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../../utils/haptics.dart';
import '../motion/collapsible.dart';
import '../raised_card.dart';
import 'set_done_toggle.dart';

/// The sentence the hint says: the workout's interactions nobody can guess.
const String kWorkoutGesturesHint =
    'Tap a weight or reps to change it. Hold a set to delete it, or an '
    'exercise name to reorder.';

/// How sets are marked done, said above a set number to try it on.
const String kSetDoneGuideTitle = 'Sets tick off as you go';
const String kSetDoneGuide =
    'Change a set\'s weight or reps and it ticks off when you move on, '
    'with the sets before it. Done as planned? Tap its number.';

/// A one-time notice at the top of the log, scrolling with it, that teaches what the workout
/// log does not show: its hidden gestures, and how a set is marked done,
/// with a set number to try it on.
///
/// The gestures are taught while [TutorialPreferences] has that hint pending
/// (after the tour, or Settings → Replay tutorial). Marking sets done is
/// taught once to every installation, on a workout whose sets can be ticked.
/// Both fold away for good on *Got it*.
///
/// It is read in its place, never announced as it appears.
class WorkoutGesturesHint extends StatefulWidget {
  /// False on a logged workout, where the hint has nothing to teach.
  final bool show;

  /// The open workout's sets can be marked done.
  final bool ticks;

  const WorkoutGesturesHint({
    required this.show,
    this.ticks = false,
    super.key,
  });

  @override
  State<WorkoutGesturesHint> createState() => _WorkoutGesturesHintState();
}

class _WorkoutGesturesHintState extends State<WorkoutGesturesHint> {
  bool? _gestures;
  bool _setDone = false;

  /// What the notice last showed, so it folds away with its content.
  ({bool gestures, bool setDone}) _shown = (gestures: false, setDone: false);

  /// The sample set has been ticked.
  bool _tried = false;

  /// Counts dismissals, so every hint already built (the workout pager keeps
  /// a page per plan) folds away with the one dismissed.
  static final ValueNotifier<int> _dismissals = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    _dismissals.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _dismissals.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final gestures = await TutorialPreferences.isWorkoutGesturesHintPending();
      final setDone = await TutorialPreferences.isSetDoneGuidePending();
      if (!mounted) return;
      setState(() {
        _gestures = gestures;
        _setDone = setDone;
      });
    } catch (error) {
      debugPrint('Could not read the workout hint preference: $error');
    }
  }

  Future<void> _dismiss() async {
    final shown = _shown;
    setState(() {
      if (shown.gestures) _gestures = false;
      if (shown.setDone) _setDone = false;
    });
    try {
      if (shown.gestures) {
        await TutorialPreferences.dismissWorkoutGesturesHint();
      }
      if (shown.setDone) await TutorialPreferences.dismissSetDoneGuide();
      _dismissals.value++;
    } catch (error) {
      debugPrint('Could not save the workout hint preference: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final gestures = _gestures;
    // Until the preference is read there is nothing to show. The region is
    // built only then, so a pending hint is simply there rather than opening.
    if (gestures == null) return const SizedBox.shrink();
    // Someone learning the gestures learns the ticks with them, in one
    // notice; everyone else is told about the ticks alone.
    final setDone = widget.ticks && (gestures || _setDone);
    final open = widget.show && (gestures || setDone);
    if (open) _shown = (gestures: gestures, setDone: setDone);
    final body = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: textPrimaryColor(context));
    return Collapsible(
      open: open,
      child: Semantics(
        container: true,
        child: Padding(
          // The first exercise has no top inset of its own.
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.sm,
          ),
          child: DecoratedBox(
            decoration: raisedDecoration(context),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.md,
                AppSpacing.xs,
                AppSpacing.xs,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ExcludeSemantics(
                        child: Icon(
                          LucideIcons.hand,
                          size: 18,
                          color: accentColor(context),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(right: AppSpacing.sm),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (_shown.gestures)
                                Text(kWorkoutGesturesHint, style: body),
                              if (_shown.gestures && _shown.setDone)
                                const SizedBox(height: AppSpacing.md),
                              if (_shown.setDone) ...[
                                Text(
                                  kSetDoneGuideTitle,
                                  style: body?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: AppSpacing.xxs),
                                Text(kSetDoneGuide, style: body),
                                _SetDoneDemo(
                                  done: _tried,
                                  onTap: () {
                                    if (!_tried) Haptics.selection();
                                    setState(() => _tried = !_tried);
                                  },
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(
                      onPressed: _dismiss,
                      child: const Text('Got it'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A sample set number to tick, drawn as the rows below draw theirs. It is a
/// picture to try the gesture on and logs nothing, so a screen reader is
/// left with the sentence above it.
class _SetDoneDemo extends StatelessWidget {
  final bool done;
  final VoidCallback onTap;

  const _SetDoneDemo({required this.done, required this.onTap});

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: AppRadius.control,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('set-done-demo'),
          borderRadius: AppRadius.control,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 32,
                  child: Center(
                    child: SetDoneMark(index: 0, done: done, next: true),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.only(right: AppSpacing.sm),
                    child: Text(
                      done
                          ? 'Done. Tap the check to undo.'
                          : 'Try it: tap this number.',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: textSecondaryColor(context),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
