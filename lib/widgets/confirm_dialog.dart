import 'package:flutter/material.dart';

import '../theme/spacing.dart';
import 'app_button.dart';
import 'motion/app_modals.dart';

/// Asks before something happens. True only when the person chose to go ahead:
/// a tap outside or Back is the same as [cancel].
///
/// [title] is a short question, [message] says what goes and what stays, and
/// [action] names what its button does. When that loses something
/// ([destructive]), the button's label is in the error ink, the only red in
/// the dialog. An answer whose work can fail is a `PersistenceDialog`, which
/// looks the same and stays open until the work is done.
Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
  String cancel = 'Cancel',
  bool destructive = false,
}) async =>
    await showAppDialog<bool>(
      context: context,
      builder:
          (dialog) => AlertDialog(
            scrollable: true,
            title: Text(title),
            content: Text(message),
            // Where the two don't fit side by side, Cancel is the lower one.
            actionsOverflowDirection: VerticalDirection.up,
            actions: [
              AppButton.text(
                label: cancel,
                onPressed: () => Navigator.pop(dialog, false),
              ),
              AppButton(
                kind:
                    destructive
                        ? AppButtonKind.destructive
                        : AppButtonKind.primary,
                label: action,
                onPressed: () => Navigator.pop(dialog, true),
              ),
            ],
          ),
    ) ??
    false;

/// A dialog's answers when there are three or more: full width in one column,
/// the default first and Cancel last. Side by side they would wrap into a
/// ragged edge.
class StackedAnswers extends StatelessWidget {
  final List<Widget> answers;

  const StackedAnswers({required this.answers, super.key});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, answer) in answers.indexed) ...[
          if (index > 0)
            SizedBox(
              height:
                  index == answers.length - 1 ? AppSpacing.xs : AppSpacing.sm,
            ),
          answer,
        ],
      ],
    ),
  );
}
