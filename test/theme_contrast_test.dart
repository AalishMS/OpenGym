/// Contrast guards for the derived colour system. A hex can't be wrong on its
/// own, only against the ground it is drawn on, so these check the promises
/// `app_theme.dart` makes in its role table for every accent in both modes.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/data/plan_colors.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/theme/semantic_colors.dart';
import 'package:gymapp/theme/tones.dart';

/// Solved tones quantise to 8 bits per channel, which can shave a hair off a
/// ratio that is mathematically exact. This is rounding slack, not a softened
/// target.
const double _quantisationSlack = 0.02;

/// Collects every failing pair, so one run lists everything wrong.
class _Contrast {
  final failures = <String>[];

  void check(String what, Color ink, Color ground, double atLeast) {
    final ratio = contrastRatio(ink, ground);
    if (ratio < atLeast - _quantisationSlack) {
      failures.add('$what: ${ratio.toStringAsFixed(2)}:1, needs $atLeast:1');
    }
  }

  void expectNone() => expect(failures, isEmpty, reason: failures.join('\n'));
}

void main() {
  test('every colour role reads on its grounds, for every accent in both '
      'modes', () {
    final contrast = _Contrast();
    for (final brightness in Brightness.values) {
      for (final accent in SettingsProvider.accents) {
        final scheme = deriveColorScheme(accent.seed, brightness);
        final label = '${accent.name} / ${brightness.name}';
        final grounds = {
          'page': scheme.background,
          'surface': scheme.surface,
          'control fill': scheme.controlFill,
        };
        for (final MapEntry(key: name, value: ground) in grounds.entries) {
          for (final (role, ink, atLeast) in [
            ('primary text', scheme.textPrimary, 12.0),
            ('secondary text', scheme.textSecondary, 4.5),
            ('accent', scheme.accent, 4.5),
            ('error', scheme.error, 4.5),
            ('success', scheme.success, 4.5),
          ]) {
            contrast.check('$label $role on $name', ink, ground, atLeast);
          }
        }
        for (final name in ['page', 'surface']) {
          final ground = grounds[name]!;
          contrast
            ..check('$label wordmark on $name', scheme.brandAccent, ground, 4.5)
            // The edge of an unfilled control, held to WCAG 1.4.11.
            ..check('$label border on $name', scheme.border, ground, 3)
            ..check('$label hairline on $name', scheme.hairline, ground, 1.1);
        }
        contrast
          ..check('$label fill on page', scheme.accentFill, grounds['page']!, 3)
          ..check('$label onAccent', scheme.onAccent, scheme.accentFill, 4.5)
          ..check('$label on error', onColor(scheme.error), scheme.error, 4.5)
          ..check(
            '$label on success',
            onColor(scheme.success),
            scheme.success,
            4.5,
          );
      }
    }
    contrast.expectNone();
  });

  test('raised surfaces and the heatmap ramp keep visible steps', () {
    for (final brightness in Brightness.values) {
      for (final accent in SettingsProvider.accents) {
        final scheme = deriveColorScheme(accent.seed, brightness);
        final label = '${accent.name} / ${brightness.name}';
        // A perceptual step, not a ratio: near black the same ratio costs dark
        // mode a far bigger step, which once made its cards grey boxes.
        expect(
          oklchOf(scheme.surface).l - oklchOf(scheme.background).l,
          inInclusiveRange(0.03, 0.06),
          reason: '$label: raised surface against the page',
        );
        final ramp = [
          for (final tone in [
            scheme.background,
            scheme.accentMuted,
            scheme.accentDim,
            scheme.accentFill,
          ])
            contrastRatio(tone, scheme.background),
        ];
        for (var i = 1; i < ramp.length; i++) {
          expect(
            ramp[i],
            greaterThan(ramp[i - 1]),
            reason: '$label: heatmap step $i does not climb',
          );
        }
      }
    }
  });

  testWidgets('plan colours and effort colours read on every ground', (
    tester,
  ) async {
    final contrast = _Contrast();
    for (final brightness in Brightness.values) {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          // A fresh app per mode, so the theme isn't still animating.
          key: UniqueKey(),
          theme: buildTheme(SettingsProvider.accents.first.seed, brightness),
          home: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      final colors = {
        for (var slot = 0; slot < kPlanColors.length; slot++)
          'plan slot $slot': planSwatch(slot, context),
        for (var rpe = 1; rpe <= 10; rpe++) 'RPE $rpe': rpeColor(rpe, context),
      };
      for (final MapEntry(key: name, value: color) in colors.entries) {
        for (final (groundName, ground) in [
          ('page', backgroundColor(context)),
          ('surface', surfaceColor(context)),
          ('control fill', controlFillColor(context)),
        ]) {
          contrast.check(
            '$name on $groundName / ${brightness.name}',
            color,
            ground,
            4.5,
          );
        }
        contrast.check('label on $name', onColor(color), color, 4.5);
      }
    }
    contrast.expectNone();
  });

  test('every colour the plan picker saves maps back to its slot', () {
    for (var slot = 0; slot < kPlanColors.length; slot++) {
      expect(planSlotOf(kPlanColors[slot]), slot);
    }
  });

  // `onAccent` is solved against `accentFill`; on the text accent it scores
  // about 3.6:1 in light mode. Both tokens exist and both compile, so the
  // source is scanned for the swap.
  test('no widget paints onAccent on the text accent', () {
    final ground = RegExp(
      r'(backgroundColor:|color:)\s*'
      r'(accent|accentColor\(context\))\s*[,)]',
    );
    // What the text accent is for: lines and ink, not grounds.
    final lineOrInk = RegExp(r'Border|BorderSide|Icon\(|Text\(|style:|Divider');

    /// Lines painting an accent ground with an `onAccent` foreground inside
    /// the same widget, taken as the next dozen lines.
    List<int> violations(List<String> lines) => [
      for (var i = 0; i < lines.length; i++)
        if (ground.hasMatch(lines[i]) &&
            !lineOrInk.hasMatch(lines[i]) &&
            lines
                .sublist(i, (i + 12).clamp(0, lines.length))
                .join('\n')
                .contains('onAccentColor(context)'))
          i,
    ];

    expect(
      violations([
        'decoration: BoxDecoration(',
        '  color: accent,',
        '),',
        "child: Text('Save', style: TextStyle(color: onAccentColor(context)))",
      ]),
      [1],
      reason: 'the scan no longer sees the swap it was written for',
    );

    final offenders = <String>[];
    for (final file in Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        // The theme layer defines the roles and pairs them itself.
        .where((f) => !f.path.contains('theme'))) {
      final lines = file.readAsLinesSync();
      for (final i in violations(lines)) {
        offenders.add('${file.path}:${i + 1}: ${lines[i].trim()}');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'Use accentFillColor(context) as the ground under onAccentColor:\n'
          '${offenders.join('\n')}',
    );
  });
}
