import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../providers/settings_provider.dart';
import '../../services/plate_preferences.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../../utils/haptics.dart';
import '../../utils/plates.dart';
import '../../utils/weight_units.dart';
import '../motion/app_modals.dart';
import '../motion/state_switcher.dart';
import '../readable_table_viewport.dart';
import '../rolling_figure.dart';
import '../segment_track.dart';

/// Opens the plate calculator for one exercise: which plates go on each side
/// of the bar for a weight.
///
/// [weights] are the exercise's set weights in stored kilograms, in set
/// order. The sheet starts on [initialWeight] (the set the keypad is on) or,
/// without one, on the first set weight, and offers the rest; nothing it
/// does changes a set. The bar is the one last chosen for [exerciseId].
Future<void> showPlateSheet(
  BuildContext context, {
  required String exerciseName,
  required String exerciseId,
  required List<double> weights,
  double? initialWeight,
}) async {
  final unit = SettingsProvider.unitOf(context, listen: false);
  final bar = await PlatePreferences.barFor(exerciseId, unit);
  if (!context.mounted) return;
  await showAppSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder:
        (_) => PlateSheet(
          exerciseName: exerciseName,
          exerciseId: exerciseId,
          weights: weights,
          initialWeight: initialWeight,
          unit: unit,
          initialBar: bar,
        ),
  );
}

/// The plate calculator's content; see [showPlateSheet].
class PlateSheet extends StatefulWidget {
  final String exerciseName;
  final String exerciseId;

  /// Set weights in stored kilograms, in set order.
  final List<double> weights;

  /// The stored kilograms to open on. Null or zero opens on the first set
  /// weight, or on the bar alone when no set has one.
  final double? initialWeight;
  final String unit;
  final double initialBar;

  const PlateSheet({
    super.key,
    required this.exerciseName,
    required this.exerciseId,
    required this.weights,
    this.initialWeight,
    required this.unit,
    required this.initialBar,
  });

  @override
  State<PlateSheet> createState() => _PlateSheetState();
}

class _PlateSheetState extends State<PlateSheet> {
  late double _bar = widget.initialBar;

  /// The exercise's distinct loaded weights in the display unit, in the
  /// order its sets reach them.
  late final List<double> _setWeights = [
    for (final weight in {
      for (final kilograms in widget.weights)
        shownLoadTarget(kilograms, widget.unit),
    })
      if (weight > 0) weight,
  ];

  late double _target = () {
    final asked = shownLoadTarget(widget.initialWeight ?? 0, widget.unit);
    if (asked > 0) return asked;
    return _setWeights.isEmpty ? _bar : _setWeights.first;
  }();

  String get _unit => widget.unit;

  String _weight(double value) =>
      '${formatEntryValue(value)} ${weightUnitLabel(_unit)}';

  String _spoken(double value) =>
      '${formatEntryValue(value)} ${weightUnitSpoken(_unit)}';

  String _barLabel(double bar) => bar == 0 ? 'No bar' : _weight(bar);

  void _show(double target) {
    if (target == _target) return;
    Haptics.selection();
    setState(() => _target = target);
  }

  void _chooseBar(double bar) {
    Haptics.selection();
    setState(() => _bar = bar);
    PlatePreferences.setBar(widget.exerciseId, _unit, bar).catchError(
      (Object error) => debugPrint('Could not save the bar: $error'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final load = plateLoad(_target, bar: _bar, unit: _unit);
    final lighter = nextPlateLoad(_target, bar: _bar, unit: _unit, up: false);
    final heavier = nextPlateLoad(_target, bar: _bar, unit: _unit, up: true);
    final stepStyle = IconButton.styleFrom(
      minimumSize: const Size(48, 48),
      backgroundColor: _stepKeyColor(context),
      foregroundColor: textPrimaryColor(context),
      disabledBackgroundColor: Colors.transparent,
      disabledForegroundColor: textSecondaryColor(context).withAlpha(120),
      shape: const CircleBorder(),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .85,
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          AppSpacing.lg,
          AppSpacing.lg + MediaQuery.paddingOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text('Plate calculator', style: textTheme.titleLarge),
            ),
            const SizedBox(height: AppSpacing.xxs),
            Text(
              widget.exerciseName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodyMedium?.copyWith(
                color: textSecondaryColor(context),
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            // One control, like the block sheet's week count: the steps sit
            // in the same fill as the weight they change.
            Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: controlFillColor(context),
                borderRadius: AppRadius.card,
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Lighter',
                    style: stepStyle,
                    onPressed: lighter == null ? null : () => _show(lighter),
                    icon: const Icon(LucideIcons.minus, size: 20),
                  ),
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      label: _spoken(_target),
                      excludeSemantics: true,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: RollingFigure(
                          _weight(_target),
                          textKey: const ValueKey('plate-target'),
                          alignment: Alignment.center,
                          maxLines: 1,
                          style: AppTypography.figures(
                            fontSize: AppFontSize.displayLarge,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.5,
                            color: textPrimaryColor(context),
                          ),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Heavier',
                    style: stepStyle,
                    onPressed: heavier == null ? null : () => _show(heavier),
                    icon: const Icon(LucideIcons.plus, size: 20),
                  ),
                ],
              ),
            ),
            if (_setWeights.length > 1) ...[
              const SizedBox(height: AppSpacing.md),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: [
                  for (final weight in _setWeights)
                    _WeightChip(
                      key: ValueKey('plate-weight-${formatEntryValue(weight)}'),
                      label: formatEntryValue(weight),
                      semanticLabel: _spoken(weight),
                      selected: weight == _target,
                      onTap: () => _show(weight),
                    ),
                ],
              ),
            ],
            const SizedBox(height: AppSpacing.xl),
            // The drawing repeats the line under it, which is what a screen
            // reader is given.
            ExcludeSemantics(
              child: SizedBox(
                height: _BarDrawing.height,
                child: StateSwitcher(
                  alignment: Alignment.center,
                  child: _BarDrawing(
                    key: ValueKey(load.perSide.join('|')),
                    plates: load.perSide,
                    unit: _unit,
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            _LoadLine(load: load, unit: _unit, barLabel: _barLabel(_bar)),
            const SizedBox(height: AppSpacing.xl),
            Text(
              'Bar',
              style: textTheme.labelMedium?.copyWith(
                color: textSecondaryColor(context),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Center(
              child: SegmentTrack<double>(
                values: barsFor(_unit),
                selected: _bar,
                labelFor: _barLabel,
                semanticLabelFor:
                    (bar) => bar == 0 ? 'No bar' : '${_spoken(bar)} bar',
                onSelected: _chooseBar,
                keyPrefix: 'plate-bar',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The steps' own ground: a step lighter than the control fill they sit in.
Color _stepKeyColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
        ? Color.lerp(controlFillColor(context), textPrimaryColor(context), .08)!
        : surfaceColor(context);

/// One of the exercise's own set weights, to look up without stepping to it.
class _WeightChip extends StatelessWidget {
  final String label;
  final String semanticLabel;
  final bool selected;
  final VoidCallback onTap;

  const _WeightChip({
    super.key,
    required this.label,
    required this.semanticLabel,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    label: semanticLabel,
    onTap: onTap,
    excludeSemantics: true,
    child: Material(
      color: selected ? accentMutedColor(context) : controlFillColor(context),
      borderRadius: AppRadius.chip,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.chip,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 56, minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: Center(
              widthFactor: 1,
              child: Text(
                label,
                style: AppTypography.figures(
                  fontSize: AppFontSize.titleMedium,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color:
                      selected
                          ? accentOnMutedColor(context)
                          : textPrimaryColor(context),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// What the drawing shows, in words: the plates for one side in the order
/// they go on, or why there are none.
class _LoadLine extends StatelessWidget {
  final PlateLoad load;
  final String unit;
  final String barLabel;

  const _LoadLine({
    required this.load,
    required this.unit,
    required this.barLabel,
  });

  String _amount(double value) =>
      '${formatEntryValue(value)} ${weightUnitLabel(unit)}';

  /// Why the plates shown are not the weight asked for, if they are not.
  String? get _notice {
    if (load.belowBar) {
      return '${_amount(load.target)} is lighter than the '
          '${_amount(load.bar)} bar.';
    }
    if (!load.exact) {
      return '${_amount(load.target)} can\'t be made with these plates. '
          'Showing ${_amount(load.loaded)}.';
    }
    return null;
  }

  String get _spokenPlates {
    final unitName = weightUnitSpoken(unit);
    return load.grouped
        .map((group) => '${group.$2} × ${formatEntryValue(group.$1)} $unitName')
        .join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final secondary = textSecondaryColor(context);
    final notice = _notice;
    final empty = load.perSide.isEmpty;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            empty
                ? (load.bar == 0 ? 'No plates' : 'The bar alone')
                : 'Each side',
            style: textTheme.labelMedium?.copyWith(color: secondary),
          ),
          if (!empty) ...[
            const SizedBox(height: AppSpacing.xxs),
            Text(
              load.perSide.map(formatEntryValue).join(' · '),
              key: const ValueKey('plate-list'),
              textAlign: TextAlign.center,
              semanticsLabel: _spokenPlates,
              style: AppTypography.figures(
                fontSize: AppFontSize.headlineSmall,
                fontWeight: FontWeight.w700,
                color: textPrimaryColor(context),
              ),
            ),
          ],
          if (notice != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              notice,
              key: const ValueKey('plate-notice'),
              textAlign: TextAlign.center,
              style: textTheme.bodySmall?.copyWith(color: secondary),
            ),
          ],
        ],
      ),
    );
  }
}

/// One end of the bar with its plates, heaviest against the collar. Each
/// plate carries its weight and stands as tall as it is heavy, so a load can
/// be checked against the bar at a glance. Painted in the accent, which is
/// the plan's colour inside a workout.
class _BarDrawing extends StatelessWidget {
  static const double height = 124;
  static const double _shaft = 6;
  static const double _gap = 2;

  final List<double> plates;
  final String unit;

  const _BarDrawing({super.key, required this.plates, required this.unit});

  @override
  Widget build(BuildContext context) {
    final steel = textSecondaryColor(context);
    final labelStyle = AppTypography.figures(
      fontSize: AppFontSize.labelSmall,
      fontWeight: FontWeight.w700,
      color: onAccentColor(context),
    );
    final stocked = platesFor(unit);
    final heaviest = stocked.first;
    // One thickness for every plate, wide enough for the longest label, so a
    // plate's size says its weight and not how many digits it has.
    final plateWidth = [
      28.0,
      for (final plate in stocked)
        readableTextWidth(context, formatEntryValue(plate), labelStyle) + 10,
    ].reduce(math.max);
    Widget rod(double width) =>
        Container(width: width, height: _shaft, color: steel);
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: SizedBox(
        height: height,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            rod(40),
            Container(
              width: 8,
              height: 26,
              decoration: BoxDecoration(
                color: steel,
                borderRadius: AppRadius.micro,
              ),
            ),
            for (final plate in plates) ...[
              const SizedBox(width: _gap),
              Container(
                width: plateWidth,
                // Area grows with weight, so height follows its root.
                height: 52 + (height - 52) * math.sqrt(plate / heaviest),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accentFillColor(context),
                  borderRadius: AppRadius.badge,
                ),
                child: Text(
                  formatEntryValue(plate),
                  maxLines: 1,
                  softWrap: false,
                  style: labelStyle,
                ),
              ),
            ],
            const SizedBox(width: _gap),
            rod(plates.isEmpty ? 96 : 20),
          ],
        ),
      ),
    );
  }
}
