import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../theme/motion.dart';
import '../theme/radii.dart';
import '../theme/spacing.dart';
import 'motion/app_modals.dart';

/// The parts every form sheet is built from, so the block sheets, the week
/// program, the review and the exercise options read as one family: a large
/// title, settings grouped on one control fill, choices marked with a check,
/// and two equal buttons pinned at the foot.

/// The side margin of a sheet's content.
const double kSheetGutter = AppSpacing.lg + AppSpacing.xs;

/// Shows [builder]'s sheet with a drag handle, above the keyboard, scrolling
/// when its content outgrows the screen.
Future<T?> showFormSheet<T>(BuildContext context, WidgetBuilder builder) =>
    showAppSheet<T>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder:
          (sheet) => Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(sheet).bottom,
            ),
            child: builder(sheet),
          ),
    );

/// A sheet's title, with an optional supporting line and an optional action
/// at its right (`Auto-fill`).
class SheetHeader extends StatelessWidget {
  final String title;
  final String? description;
  final String? footnote;
  final Widget? trailing;

  const SheetHeader({
    super.key,
    required this.title,
    this.description,
    this.footnote,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final secondary = textSecondaryColor(context);
    final heading = Semantics(
      header: true,
      child: Text(
        title,
        style: textTheme.titleLarge?.copyWith(
          fontSize: AppFontSize.headlineLarge,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.4,
          color: textPrimaryColor(context),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (trailing == null)
          heading
        else
          Row(
            children: [
              Expanded(child: heading),
              const SizedBox(width: AppSpacing.sm),
              trailing!,
            ],
          ),
        if (description != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            description!,
            style: textTheme.bodyMedium?.copyWith(
              color: secondary,
              height: 1.45,
            ),
          ),
        ],
        if (footnote != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            footnote!,
            style: textTheme.bodySmall?.copyWith(
              color: secondary,
              height: 1.45,
            ),
          ),
        ],
      ],
    );
  }
}

/// A quiet label over a group of settings or choices.
class SheetSectionLabel extends StatelessWidget {
  final String text;

  const SheetSectionLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.sm),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
          color: textSecondaryColor(context),
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

/// Two equal buttons at the foot of a sheet, the quiet one first, tall
/// enough to be the obvious end of the sheet.
class SheetActions extends StatelessWidget {
  final Widget secondary;
  final Widget primary;

  const SheetActions({
    super.key,
    required this.secondary,
    required this.primary,
  });

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 52),
    child: IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: secondary),
          const SizedBox(width: AppSpacing.md),
          Expanded(child: primary),
        ],
      ),
    ),
  );
}

/// A form sheet's layout: [header] and [body] scroll, [footer] and
/// [actions] stay pinned at the foot so the answer is always in reach, the
/// keyboard open or not.
class SheetFrame extends StatelessWidget {
  final Widget header;
  final Widget body;

  /// A setting that belongs with the answer, above [actions].
  final Widget? footer;
  final Widget actions;

  const SheetFrame({
    super.key,
    required this.header,
    required this.body,
    required this.actions,
    this.footer,
  });

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * .85,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: kSheetGutter),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [header, const SizedBox(height: AppSpacing.xl), body],
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            kSheetGutter,
            footer == null ? AppSpacing.lg : AppSpacing.sm,
            kSheetGutter,
            kSheetGutter + MediaQuery.paddingOf(context).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (footer != null) ...[
                footer!,
                const SizedBox(height: AppSpacing.md),
              ],
              actions,
            ],
          ),
        ),
      ],
    ),
  );
}

/// The steppers' own ground: a step lighter than the control fill they sit
/// in, white on light grey and lifted grey on dark.
Color stepperKeyColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
        ? Color.lerp(controlFillColor(context), textPrimaryColor(context), .08)!
        : surfaceColor(context);

/// A round stepper key. One that can't be pressed sinks into its ground: no
/// disc and a faded glyph, so a dead key never looks as live as its partner.
ButtonStyle stepperKeyStyle(BuildContext context, {double size = 48}) =>
    IconButton.styleFrom(
      minimumSize: Size(size, size),
      fixedSize: Size(size, size),
      padding: EdgeInsets.zero,
      backgroundColor: stepperKeyColor(context),
      foregroundColor: textPrimaryColor(context),
      disabledBackgroundColor: Colors.transparent,
      disabledForegroundColor: textSecondaryColor(context).withAlpha(120),
      shape: const CircleBorder(),
    );

/// Settings on one control fill, a hairline between them: one control, not
/// a stack of boxes.
class SettingGroup extends StatelessWidget {
  final List<Widget> children;

  const SettingGroup({super.key, required this.children});

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: controlFillColor(context),
      borderRadius: AppRadius.card,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, child) in children.indexed) ...[
          if (i > 0)
            Divider(
              height: 1,
              thickness: 1,
              indent: AppSpacing.lg,
              endIndent: AppSpacing.lg,
              color: hairlineColor(context),
            ),
          child,
        ],
      ],
    ),
  );
}

/// One setting in a [SettingGroup]: its name on the left, round − and +
/// keys either side of its value on the right. Values share one width, so
/// a group of steppers lines up. [noun] names the keys, `Less load` and
/// `More load`.
class SettingStepper extends StatelessWidget {
  final String label;
  final String noun;
  final String value;
  final VoidCallback? onMinus;
  final VoidCallback? onPlus;

  /// A dimmer value, for one that means "as the plan has it".
  final bool quiet;

  const SettingStepper({
    super.key,
    required this.label,
    required this.noun,
    required this.value,
    required this.onMinus,
    required this.onPlus,
    this.quiet = false,
  });

  @override
  Widget build(BuildContext context) {
    final style = stepperKeyStyle(context, size: 40);
    return Semantics(
      container: true,
      label: '$label $value',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.sm,
          AppSpacing.sm,
          AppSpacing.sm,
        ),
        child: Row(
          children: [
            Expanded(
              child: ExcludeSemantics(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: textPrimaryColor(context),
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Less $noun',
              style: style,
              onPressed: onMinus,
              icon: const Icon(LucideIcons.minus, size: 18),
            ),
            ExcludeSemantics(
              child: SizedBox(
                width: 72,
                child: AnimatedDefaultTextStyle(
                  duration: AppMotion.of(context, AppMotion.quick),
                  style: AppTypography.figures(
                    fontSize: AppFontSize.titleMedium,
                    fontWeight: quiet ? FontWeight.w500 : FontWeight.w700,
                    color:
                        quiet
                            ? textSecondaryColor(context)
                            : textPrimaryColor(context),
                  ),
                  child: Text(
                    value,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'More $noun',
              style: style,
              onPressed: onPlus,
              icon: const Icon(LucideIcons.plus, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}

/// A setting in a [SettingGroup] switched on or off.
class SettingSwitch extends StatelessWidget {
  final String label;
  final bool value;
  final ValueChanged<bool>? onChanged;

  const SettingSwitch({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: InkWell(
      onTap: onChanged == null ? null : () => onChanged!(!value),
      borderRadius: AppRadius.card,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.sm,
          AppSpacing.md,
          AppSpacing.sm,
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: textPrimaryColor(context),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Switch(value: value, onChanged: onChanged),
          ],
        ),
      ),
    ),
  );
}

/// One option of a single choice: its name, an optional short detail, and a
/// check at the right when chosen. Selection is the check and the weight,
/// not a wash, as in a menu.
class ChoiceRow extends StatelessWidget {
  final String title;
  final String? detail;
  final bool selected;
  final VoidCallback onTap;

  const ChoiceRow({
    super.key,
    required this.title,
    required this.selected,
    required this.onTap,
    this.detail,
  });

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.card,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.sm,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: text.bodyLarge?.copyWith(
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          color: textPrimaryColor(context),
                        ),
                      ),
                      if (detail != null)
                        Padding(
                          padding: const EdgeInsets.only(top: AppSpacing.xxs),
                          child: Text(
                            detail!,
                            style: text.bodySmall?.copyWith(
                              color: textSecondaryColor(context),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                SizedBox.square(
                  dimension: 24,
                  child: AnimatedScale(
                    scale: selected ? 1 : 0,
                    duration: AppMotion.of(context, AppMotion.quick),
                    curve: selected ? AppMotion.spring : AppMotion.exit,
                    child: Icon(
                      LucideIcons.check,
                      size: 20,
                      color: accentColor(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
