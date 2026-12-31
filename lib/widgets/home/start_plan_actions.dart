import 'package:flutter/material.dart';

import '../../screens/plan_editor_screen.dart';
import '../../theme/spacing.dart';
import '../app_button.dart';
import '../coach/coach_button.dart';
import '../splits/preset_browser_dialog.dart';

/// The ways to a first plan, under the empty state of a screen that needs
/// one: the plan editor, the presets and, where it is on, the Coach.
class StartPlanActions extends StatelessWidget {
  const StartPlanActions({super.key});

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      AppButton.primary(
        label: 'New plan',
        onPressed:
            () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => const PlanEditorScreen.create(),
              ),
            ),
      ),
      const SizedBox(height: AppSpacing.sm),
      AppButton.secondary(
        label: 'Browse presets',
        onPressed: () => PresetBrowserDialog.show(context),
      ),
      const SizedBox(height: AppSpacing.xs),
      const CoachAskButton(
        label: 'Build one with the Coach',
        prompt: 'Build me a plan',
      ),
    ],
  );
}
