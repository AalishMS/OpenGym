import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../models/coach_profile.dart';
import '../../providers/coach_provider.dart';
import '../../theme/app_theme.dart';
import '../../theme/spacing.dart';
import '../app_button.dart';
import '../sheet_kit.dart';
import 'coach_pill.dart';

/// What the Coach knows about the user, to fill in or correct. Opens once the
/// stored answers are read: saving a sheet that never showed them would clear
/// them.
Future<void> showCoachProfileSheet(BuildContext context) async {
  final coach = context.read<CoachProvider>();
  await coach.loadMemory();
  if (!context.mounted) return;
  return showFormSheet<void>(context, (_) => CoachProfileSheet(coach: coach));
}

class CoachProfileSheet extends StatefulWidget {
  final CoachProvider coach;

  const CoachProfileSheet({required this.coach, super.key});

  @override
  State<CoachProfileSheet> createState() => _CoachProfileSheetState();
}

class _CoachProfileSheetState extends State<CoachProfileSheet> {
  static const List<int> _days = [2, 3, 4, 5, 6];
  static const List<int> _minutes = [30, 45, 60, 75, 90];

  late CoachProfile _profile = widget.coach.profile;
  late final TextEditingController _limits = TextEditingController(
    text: _profile.limits,
  );

  @override
  void dispose() {
    _limits.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final saved = await widget.coach.saveProfile(
      _profile.copyWith(
        limits: CoachProfile.clean(_limits.text, CoachProfile.maxTextLength),
      ),
    );
    navigator.pop();
    if (!saved) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            "This couldn't be saved on your device. The Coach will use it "
            'until you close the app.',
          ),
        ),
      );
    }
  }

  /// One question with its answers as pills. Choosing the answer already
  /// chosen clears it: nothing here has to be answered.
  Widget _choice<T>(
    String title,
    List<T> values,
    T? selected,
    String Function(T) labelFor,
    ValueChanged<T?> onChanged,
  ) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.md),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Label(title),
        Wrap(
          spacing: AppSpacing.sm,
          children: [
            for (final value in values)
              CoachPill(
                key: ValueKey('coach-profile-$title-$value'),
                label: labelFor(value),
                selected: value == selected,
                onTap:
                    () => setState(
                      () => onChanged(value == selected ? null : value),
                    ),
              ),
          ],
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final profile = _profile;
    return SheetFrame(
      header: const SheetHeader(
        title: 'About you',
        description: 'Sent with each question, and kept only on this device.',
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _choice(
            'Goal',
            CoachProfile.goals,
            profile.goal,
            (goal) => goal,
            (goal) => _profile = _profile.copyWith(goal: goal),
          ),
          _choice(
            'Experience',
            CoachProfile.levels,
            profile.level,
            (level) => level,
            (level) => _profile = _profile.copyWith(level: level),
          ),
          _choice(
            'Days a week',
            _days,
            profile.days,
            (days) => '$days',
            (days) => _profile = _profile.copyWith(days: days),
          ),
          _choice(
            'Time for a workout',
            _minutes,
            profile.minutes,
            (minutes) => '$minutes min',
            (minutes) => _profile = _profile.copyWith(minutes: minutes),
          ),
          _choice(
            'Equipment',
            CoachProfile.equipmentChoices,
            profile.equipment,
            (equipment) => equipment,
            (equipment) => _profile = _profile.copyWith(equipment: equipment),
          ),
          const _Label('Injuries or exercises to avoid'),
          const SizedBox(height: AppSpacing.xs),
          TextField(
            key: const ValueKey('coach-profile-limits'),
            controller: _limits,
            maxLength: CoachProfile.maxTextLength,
            minLines: 1,
            maxLines: 3,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              hintText: 'Sore left shoulder, no barbell squats',
              counterText: '',
            ),
          ),
          if (profile.notes.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xl),
            const _Label('Remembered from your chats'),
            SettingGroup(
              children: [
                for (final note in profile.notes)
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          note,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: textPrimaryColor(context)),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Forget this',
                        onPressed:
                            () => setState(
                              () => _profile = _profile.forgetting([note]),
                            ),
                        icon: Icon(
                          LucideIcons.x,
                          size: 18,
                          color: textSecondaryColor(context),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ],
      ),
      actions: SheetActions(
        secondary: AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.of(context).pop(),
        ),
        primary: AppButton.primary(
          key: const ValueKey('coach-profile-save'),
          label: 'Save',
          onPressed: _save,
        ),
      ),
    );
  }
}

class _Label extends StatelessWidget {
  final String text;

  const _Label(this.text);

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
        fontWeight: FontWeight.w600,
        color: textPrimaryColor(context),
      ),
    ),
  );
}
