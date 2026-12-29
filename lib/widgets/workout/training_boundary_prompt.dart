import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../providers/workout_controller.dart';
import '../../utils/format.dart';
import 'training_block_dialogs.dart';
import 'training_boundary_sheet.dart';

/// The choices offered when a workout reaches the end of its block: the next
/// week, an added week, the next block or a new one. It follows the training
/// structure while open, and closes once a choice has been saved.
class TrainingBoundaryPrompt extends StatefulWidget {
  final WorkoutController controller;

  /// The progress revision the choices were offered at. A choice made after
  /// progress moved on is refused.
  final String revision;

  const TrainingBoundaryPrompt({
    super.key,
    required this.controller,
    required this.revision,
  });

  @override
  State<TrainingBoundaryPrompt> createState() => _TrainingBoundaryPromptState();
}

class _TrainingBoundaryPromptState extends State<TrainingBoundaryPrompt> {
  bool _saving = false;
  String? _error;

  WorkoutController get _c => widget.controller;

  Future<void> _choose(Future<void> Function() action) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await action();
      if (mounted) Navigator.pop(context);
      _c.boundaryChosen();
    } catch (_) {
      _c.boundaryFailed();
      if (mounted) {
        setState(
          () =>
              _error =
                  'Training choices changed or could not be saved. Try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _createBlock() async {
    final block = await TrainingBlockDialogs.create(
      context,
      onSave: (name, count) => _c.createBoundary(widget.revision, name, count),
    );
    if (block != null && mounted) {
      Navigator.pop(context);
      _c.boundaryChosen();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // The workout too, which moves to another store if the active split
    // changes while the choices are open.
    listenable: Listenable.merge([_c, _c.training]),
    builder: (context, _) {
      final revision = widget.revision;
      final planName = titleCase(_c.plan.name);
      final choices = _c.boundaryChoices(revision);
      final source = choices.source;
      final blockName = choices.blockName;
      final supplied = choices.supplied;
      final nextBlock = choices.nextBlock;
      final nextWeek = choices.nextWeek;
      return PopScope(
        canPop: !_saving,
        child: SafeArea(
          child: TrainingBoundarySheet(
            message:
                source == null || blockName == null
                    ? 'Choose where $planName goes next.'
                    : 'You finished Week ${source.number} of $blockName. '
                        'Choose where $planName goes next.',
            staleMessage:
                choices.stale
                    ? 'Training progress changed. Close and '
                        'open the workout again.'
                    : null,
            saving: _saving,
            error: _error,
            onDismiss: () => Navigator.pop(context),
            options: [
              if (supplied != null)
                TrainingBoundaryOption(
                  icon: LucideIcons.arrowRight,
                  title: 'Continue to Week ${supplied.number}',
                  detail:
                      'Week ${supplied.number} is ready'
                      '${blockName == null ? '' : ' in $blockName'}.',
                  onTap:
                      () => _choose(
                        () => _c.chooseBoundary(revision, supplied.id),
                      ),
                )
              else
                TrainingBoundaryOption(
                  icon:
                      choices.planned
                          ? LucideIcons.arrowRight
                          : LucideIcons.plus,
                  // The block was made longer after this workout reached its
                  // end: the next week is already planned, just not
                  // allocated yet.
                  title:
                      choices.planned
                          ? 'Continue to Week ${source!.number + 1}'
                          : 'Add week',
                  detail:
                      source == null || blockName == null
                          ? 'Keep going in this block.'
                          : 'Keep going in $blockName with '
                              'Week ${source.number + 1}.',
                  onTap: () => _choose(() => _c.extendBoundary(revision)),
                ),
              if (supplied == null && nextWeek != null)
                TrainingBoundaryOption(
                  icon: LucideIcons.chevronsRight,
                  title: 'Move to ${nextBlock!.name}',
                  detail:
                      'Start Week ${nextWeek.number} of '
                      '${nextBlock.name}.',
                  onTap:
                      () => _choose(
                        () => _c.chooseBoundary(revision, nextWeek.id),
                      ),
                ),
              if (supplied == null && nextWeek == null)
                TrainingBoundaryOption(
                  icon: LucideIcons.layersPlus,
                  title: 'Create block',
                  detail:
                      blockName == null
                          ? 'Start a new phase of training.'
                          : 'Start a new block after $blockName.',
                  onTap: _createBlock,
                ),
            ],
          ),
        ),
      );
    },
  );
}
