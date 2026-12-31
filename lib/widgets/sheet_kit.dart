import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../theme/motion.dart';
import '../theme/radii.dart';
import '../theme/spacing.dart';
import '../utils/haptics.dart';
import 'motion/app_modals.dart';
import 'motion/press_give.dart';
import 'motion/state_switcher.dart';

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
/// keyboard open or not. While a figure is being tuned, [dock] takes the
/// foot instead, the way the keypad takes the workout's.
class SheetFrame extends StatelessWidget {
  final Widget header;
  final Widget body;

  /// A setting that belongs with the answer, above [actions].
  final Widget? footer;
  final Widget actions;

  /// A [FigureDock], in place of [footer] and [actions].
  final Widget? dock;

  const SheetFrame({
    super.key,
    required this.header,
    required this.body,
    required this.actions,
    this.footer,
    this.dock,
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
            padding: EdgeInsets.fromLTRB(
              kSheetGutter,
              0,
              kSheetGutter,
              // The dock has a ground of its own, which the last line would
              // otherwise touch.
              dock == null ? 0 : AppSpacing.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [header, const SizedBox(height: AppSpacing.xl), body],
            ),
          ),
        ),
        StateSwitcher(
          animateSize: true,
          alignment: AlignmentDirectional.bottomStart,
          child:
              dock == null
                  ? Padding(
                    key: const ValueKey('sheet-actions'),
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
                  )
                  : KeyedSubtree(
                    key: const ValueKey('sheet-dock'),
                    child: dock!,
                  ),
        ),
      ],
    ),
  );
}

/// Rows as a ledger, a hairline between them and no ground of their own, the
/// way History and Home list things: rows on the sheet, not boxes on it.
class SettingGroup extends StatelessWidget {
  final List<Widget> children;

  const SettingGroup({super.key, required this.children});

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (i, child) in children.indexed) ...[
        if (i > 0)
          Divider(height: 1, thickness: 1, color: hairlineColor(context)),
        child,
      ],
    ],
  );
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
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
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
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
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

/// A figure in a sheet's table. It sits bare until chosen, then lifts into
/// the accent wash the set table's chosen cell wears, its figure in
/// `accentOnMutedColor` (the caller's to paint), while a [FigureDock] tunes
/// it. Chosen, it scrolls clear of the dock rising under it.
class FigureCell extends StatefulWidget {
  final Widget child;
  final bool selected;
  final VoidCallback onTap;

  /// What the cell says aloud: `Week 3 load, +5%`.
  final String semanticLabel;
  final AlignmentGeometry alignment;

  /// The room inside the wash, beside the figure.
  final double padding;

  /// [padding] unless told otherwise; a heading over a start-aligned column
  /// moves in by the same so the two line up.
  static const double inset = AppSpacing.sm;

  const FigureCell({
    super.key,
    required this.child,
    required this.selected,
    required this.onTap,
    required this.semanticLabel,
    this.alignment = Alignment.center,
    this.padding = inset,
  });

  @override
  State<FigureCell> createState() => _FigureCellState();
}

class _FigureCellState extends State<FigureCell> {
  @override
  void initState() {
    super.initState();
    if (widget.selected) _revealAfterLayout();
  }

  @override
  void didUpdateWidget(FigureCell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected && !oldWidget.selected) _revealAfterLayout();
  }

  /// Scrolls the cell into view with room below it for the dock to rise
  /// into, so the figure being tuned is never under the tuner.
  void _revealAfterLayout() =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final box = context.findRenderObject();
        if (box is! RenderBox || !box.hasSize) return;
        box.showOnScreen(
          rect:
              Offset.zero &
              Size(
                box.size.width,
                box.size.height +
                    MediaQuery.textScalerOf(context).scale(FigureDock.rise),
              ),
          duration: AppMotion.of(context, AppMotion.standard),
          curve: AppMotion.move,
        );
      });

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: widget.selected,
    label: widget.semanticLabel,
    // Its own tap: the InkWell's is excluded with the rest of the subtree.
    onTap: widget.onTap,
    excludeSemantics: true,
    child: InkWell(
      onTap: widget.onTap,
      borderRadius: AppRadius.field,
      child: AnimatedContainer(
        duration: AppMotion.of(context, AppMotion.quick),
        curve: AppMotion.curve,
        constraints: const BoxConstraints(minHeight: 48),
        padding: EdgeInsets.symmetric(horizontal: widget.padding),
        alignment: widget.alignment,
        decoration: BoxDecoration(
          color:
              widget.selected
                  ? accentMutedColor(context)
                  : accentMutedColor(context).withAlpha(0),
          borderRadius: AppRadius.field,
        ),
        child: widget.child,
      ),
    ),
  );
}

/// A number in a form: its name, and the bare figure at the end of the line
/// for a [FigureDock] to tune once it is chosen. A tap anywhere on the line
/// chooses it.
class SettingFigure extends StatelessWidget {
  final String label;
  final String value;
  final bool selected;
  final VoidCallback onTap;

  /// Enough that a single digit's wash is not a sliver.
  static const double _padding = AppSpacing.md;

  const SettingFigure({
    super.key,
    required this.label,
    required this.value,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        // The figure says its name with its value.
        child: ExcludeSemantics(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: textPrimaryColor(context),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      const SizedBox(width: AppSpacing.sm),
      // The cell's own room reaches into the margin, so the figure ends where
      // the fields above it do.
      Transform.translate(
        offset: Offset(
          Directionality.of(context) == TextDirection.rtl
              ? -_padding
              : _padding,
          0,
        ),
        child: FigureCell(
          padding: _padding,
          selected: selected,
          onTap: onTap,
          semanticLabel: '$label, $value',
          child: Text(
            value,
            maxLines: 1,
            style: AppTypography.figures(
              fontSize: AppFontSize.headlineSmall,
              fontWeight: FontWeight.w700,
              color:
                  selected
                      ? accentOnMutedColor(context)
                      : textPrimaryColor(context),
            ),
          ),
        ),
      ),
    ],
  );
}

/// How a [DockKey] reads: a step in accent ink, a plain choice in primary
/// ink, or the choice already made on the accent wash.
enum DockKeyTone { step, plain, chosen }

/// One key of a [FigureDock].
class DockKey {
  final String label;
  final VoidCallback? onPressed;
  final DockKeyTone tone;

  /// Read in place of [label], for keys like `+2.5%`.
  final String? semanticLabel;

  const DockKey(
    this.label, {
    required this.onPressed,
    this.tone = DockKeyTone.plain,
    this.semanticLabel,
  });
}

/// The tuner a sheet docks at its foot while one of its figures is chosen,
/// built like the workout keypad: what is being tuned (`Week 3 · Load`), the
/// value large enough to read at arm's length, a row of keys, and a tick
/// that closes it. A step moves the value the way it went.
class FigureDock extends StatelessWidget {
  /// `Week 3`, in primary ink.
  final String subject;

  /// `Load`, after it.
  final String field;

  /// The value as it reads now; ignored when [editor] is given.
  final String value;

  /// In place of the value: a field to type into, for a name.
  final Widget? editor;

  /// Counts the steps, so each one plays; [nudgeUp] says which way.
  final int nudges;
  final bool nudgeUp;

  final List<DockKey> keys;
  final VoidCallback onDone;

  const FigureDock({
    super.key,
    required this.subject,
    required this.field,
    required this.keys,
    required this.onDone,
    this.value = '',
    this.editor,
    this.nudges = 0,
    this.nudgeUp = true,
  });

  /// The tray: the page in dark mode, a control grey in light, so the keys
  /// stand one step above it as the keypad's do.
  static Color trayColor(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? backgroundColor(context)
          : controlFillColor(context);

  /// About how much taller the dock stands than the actions it replaces at
  /// normal text size: the room a chosen [FigureCell] keeps below itself,
  /// scaled with the text.
  static const double rise = 72;

  static Color keyColor(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? controlFillColor(context)
          : surfaceColor(context);

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    Widget readout = Text(
      value,
      maxLines: 1,
      softWrap: false,
      style: AppTypography.figures(
        fontSize: AppFontSize.displayMedium,
        fontWeight: FontWeight.w700,
        color: textPrimaryColor(context),
      ),
    );
    if (nudges > 0 && !MediaQuery.disableAnimationsOf(context)) {
      readout = TweenAnimationBuilder<double>(
        key: ValueKey(nudges),
        tween: Tween(begin: nudgeUp ? AppMotion.lift : -AppMotion.lift, end: 0),
        duration: AppMotion.standard,
        curve: AppMotion.spring,
        builder:
            (context, offset, child) =>
                Transform.translate(offset: Offset(0, offset), child: child),
        child: readout,
      );
    }
    return Material(
      color: trayColor(context),
      borderRadius: AppRadius.sheet,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.sm,
          AppSpacing.md,
          AppSpacing.md + MediaQuery.paddingOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: subject,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: textPrimaryColor(context),
                              ),
                            ),
                            TextSpan(text: '  ·  $field'),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.labelMedium!.copyWith(
                          color: textSecondaryColor(context),
                        ),
                      ),
                      if (editor != null)
                        // The keypad's underline: this one is typed into.
                        DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: accentColor(context),
                                width: 2,
                              ),
                            ),
                          ),
                          child: editor!,
                        )
                      else
                        // The cell is what is announced; reading the
                        // readout too would say every step twice.
                        ExcludeSemantics(child: readout),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Done',
                  onPressed: onDone,
                  color: accentColor(context),
                  icon: const Icon(LucideIcons.check, size: 24),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                for (final (i, key) in keys.indexed) ...[
                  if (i > 0) const SizedBox(width: AppSpacing.sm),
                  Expanded(child: _DockKeyButton(dockKey: key)),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DockKeyButton extends StatelessWidget {
  final DockKey dockKey;

  const _DockKeyButton({required this.dockKey});

  @override
  Widget build(BuildContext context) {
    final (ground, ink) = switch (dockKey.tone) {
      DockKeyTone.step => (FigureDock.keyColor(context), accentColor(context)),
      DockKeyTone.plain => (
        FigureDock.keyColor(context),
        textPrimaryColor(context),
      ),
      DockKeyTone.chosen => (
        accentMutedColor(context),
        textPrimaryColor(context),
      ),
    };
    final chosen = dockKey.tone == DockKeyTone.chosen;
    // The choice already made stays drawn as chosen, never as a dead key;
    // pressing it again changes nothing.
    final enabled = dockKey.onPressed != null || chosen;
    final VoidCallback? press =
        enabled
            ? () {
              if (dockKey.onPressed case final onPressed?) {
                Haptics.selection();
                onPressed();
              }
            }
            : null;
    return PressGive(
      enabled: enabled,
      scale: AppMotion.keyScale,
      child: Semantics(
        button: true,
        enabled: enabled,
        selected: chosen,
        label: dockKey.semanticLabel ?? dockKey.label,
        // Its own tap: the button's is excluded with the rest of the subtree.
        onTap: press,
        excludeSemantics: true,
        child: TextButton(
          onPressed: press,
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 52),
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            backgroundColor: ground,
            foregroundColor: ink,
            // A key that can't be pressed sinks into the tray, as the
            // keypad's do.
            disabledBackgroundColor: FigureDock.trayColor(context),
            disabledForegroundColor: textSecondaryColor(context),
            side:
                enabled
                    ? BorderSide.none
                    : BorderSide(color: hairlineColor(context)),
            shape: const RoundedRectangleBorder(borderRadius: AppRadius.button),
            textStyle: AppTypography.figures(
              fontSize: AppFontSize.titleMedium,
              fontWeight: FontWeight.w600,
            ),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(dockKey.label, maxLines: 1),
          ),
        ),
      ),
    );
  }
}
