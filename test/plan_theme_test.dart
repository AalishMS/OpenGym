import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gymapp/data/plan_colors.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/theme/motion.dart';
import 'package:gymapp/theme/tones.dart';
import 'package:gymapp/widgets/app_button.dart';
import 'package:gymapp/widgets/motion/app_modals.dart';
import 'package:gymapp/widgets/motion/press_give.dart';
import 'package:gymapp/widgets/plan_theme.dart';

import 'support/test_fonts.dart';

// A plan's colour dresses its own day (`PlanTheme`), and a button gives under
// the finger (`PressGive`).

/// Solved tones land on their target and are then rounded to 8 bits a
/// channel, which can cost a hundredth of a ratio.
const double _aa = 4.49;

void main() {
  setUpAll(loadTestFonts);

  group('PlanTheme', () {
    Future<(BuildContext, BuildContext)> pump(
      WidgetTester tester, {
      required int? planColor,
      required Brightness brightness,
      Color seed = const Color(0xFF41B9B9),
    }) async {
      late BuildContext outer;
      late BuildContext inner;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(seed, brightness),
          home: Builder(
            builder: (context) {
              outer = context;
              return PlanTheme(
                planColor: planColor,
                child: Builder(
                  builder: (context) {
                    inner = context;
                    return const SizedBox();
                  },
                ),
              );
            },
          ),
        ),
      );
      // A colour that changes eases to the new one; read it once settled.
      await tester.pumpAndSettle();
      return (outer, inner);
    }

    testWidgets('every plan colour keeps its contrast in both modes', (
      tester,
    ) async {
      for (final brightness in Brightness.values) {
        for (var slot = 0; slot < kPlanColors.length; slot++) {
          final stored = kPlanColors[slot];
          final (outer, inner) = await pump(
            tester,
            planColor: stored,
            brightness: brightness,
          );
          final reason = '${kPlanColorNames[slot]} $brightness';

          // Inside, the accent roles are the plan's, and the neutrals are
          // the app's own.
          final scheme = deriveColorScheme(planSeed(slot), brightness);
          final fill = accentFillColor(inner);
          expect(fill, scheme.accentFill, reason: reason);
          expect(accentMutedColor(inner), scheme.accentMuted);
          expect(backgroundColor(inner), backgroundColor(outer));
          expect(textPrimaryColor(inner), textPrimaryColor(outer));

          // The summary's block: ink and soft ink on the plan's fill.
          expect(
            contrastRatio(onAccentColor(inner), fill),
            greaterThanOrEqualTo(_aa),
            reason: 'ink on fill, $reason',
          );
          expect(
            contrastRatio(onAccentSoftColor(inner), fill),
            greaterThanOrEqualTo(_aa),
            reason: 'soft ink on fill, $reason',
          );
          // A block or a button in the plan's fill is found on the page.
          expect(
            contrastRatio(fill, backgroundColor(inner)),
            greaterThanOrEqualTo(2.99),
            reason: 'fill on page, $reason',
          );
          // The plan's colour as ink: accent text in its workout.
          for (final ground in [
            backgroundColor(inner),
            surfaceColor(inner),
            controlFillColor(inner),
          ]) {
            expect(
              contrastRatio(accentColor(inner), ground),
              greaterThanOrEqualTo(_aa),
              reason: 'accent ink, $reason',
            );
          }
          // The tonal button's label on the plan's wash.
          expect(
            contrastRatio(accentOnMutedColor(inner), accentMutedColor(inner)),
            greaterThanOrEqualTo(_aa),
            reason: 'tonal, $reason',
          );
        }
      }
    });

    testWidgets('soft ink reads on every accent fill too', (tester) async {
      for (final brightness in Brightness.values) {
        for (final accent in SettingsProvider.accents) {
          final (outer, _) = await pump(
            tester,
            planColor: null,
            brightness: brightness,
            seed: accent.seed,
          );
          expect(
            contrastRatio(onAccentSoftColor(outer), accentFillColor(outer)),
            greaterThanOrEqualTo(_aa),
            reason: '${accent.name} $brightness',
          );
        }
      }
    });

    testWidgets('a plan with no colour keeps the accent', (tester) async {
      final (outer, inner) = await pump(
        tester,
        planColor: null,
        brightness: Brightness.dark,
      );
      expect(accentColor(inner), accentColor(outer));
      expect(accentFillColor(inner), accentFillColor(outer));
      expect(accentMutedColor(inner), accentMutedColor(outer));
    });

    testWidgets('a stored colour from before the palette lands on its slot', (
      tester,
    ) async {
      // An old hand-picked purple resolves to the palette's nearest hue, so
      // its workout wears the colour its marker shows.
      const legacy = 0xFF9C6ADE;
      final (_, inner) = await pump(
        tester,
        planColor: legacy,
        brightness: Brightness.dark,
      );
      expect(
        accentFillColor(inner),
        deriveColorScheme(
          planSeed(planSlotOf(legacy)),
          Brightness.dark,
        ).accentFill,
      );
    });

    testWidgets("a sheet's field types in the plan's colour", (tester) async {
      Future<(EditableText, ColorScheme)> openField(int? planColor) async {
        final (_, inner) = await pump(
          tester,
          planColor: planColor,
          brightness: Brightness.dark,
        );
        final scheme = Theme.of(inner).colorScheme;
        final sheet = showAppSheet<void>(
          context: inner,
          builder: (_) => const Material(child: TextField(autofocus: true)),
        );
        await tester.pumpAndSettle();
        final field = tester.widget<EditableText>(find.byType(EditableText));
        Navigator.of(inner).pop();
        await tester.pumpAndSettle();
        await sheet;
        // A fresh tree for the next plan, not an ease between the two.
        await tester.pumpWidget(const SizedBox());
        return (field, scheme);
      }

      final (appField, app) = await openField(null);
      final (planField, plan) = await openField(0xFFE573B5);
      expect(plan.primary, isNot(app.primary));

      for (final (field, scheme) in [(appField, app), (planField, plan)]) {
        expect(field.cursorColor, scheme.primary);
        expect(field.selectionColor, scheme.primary.withAlpha(102));
      }
    });
  });

  group('CarriedPlanTheme', () {
    testWidgets('blends toward the plan the pages are carried to, and stays '
        'the current plan\'s where there is none', (tester) async {
      final offset = AnimationController.unbounded(vsync: tester);
      addTearDown(offset.dispose);
      late BuildContext inner;
      var builds = 0;
      final child = Builder(
        builder: (context) {
          inner = context;
          builds++;
          accentColor(context);
          return const SizedBox();
        },
      );
      const brightness = Brightness.dark;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(const Color(0xFF41B9B9), brightness),
          home: CarriedPlanTheme(
            planColor: kPlanColors[0],
            previous: null,
            next: PlanColor(kPlanColors[5]),
            offset: offset,
            child: child,
          ),
        ),
      );
      final from = deriveColorScheme(planSeed(0), brightness).accent;
      final to = deriveColorScheme(planSeed(5), brightness).accent;
      expect(accentColor(inner), from);

      offset.value = 0.5;
      await tester.pump();
      expect(accentColor(inner), Color.lerp(from, to, 0.5));
      offset.value = 1;
      await tester.pump();
      expect(accentColor(inner), to);

      // Nothing to go to that way: the colour holds, and nothing rebuilds.
      offset.value = 0;
      await tester.pump();
      final before = builds;
      offset.value = -0.5;
      await tester.pump();
      expect(accentColor(inner), from);
      expect(builds, before);
    });
  });

  group('PressGive', () {
    Widget host({
      bool enabled = true,
      bool reducedMotion = false,
      VoidCallback? onPressed,
    }) => MaterialApp(
      theme: buildTheme(const Color(0xFF41B9B9), Brightness.light),
      builder:
          (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(disableAnimations: reducedMotion),
            child: child!,
          ),
      home: Scaffold(
        body: Center(
          child: PressGive(
            enabled: enabled,
            child: ElevatedButton(
              onPressed: enabled ? onPressed ?? () {} : null,
              child: const Text('Start'),
            ),
          ),
        ),
      ),
    );

    double scaleOf(WidgetTester tester) =>
        tester
            .widget<AnimatedScale>(
              find.descendant(
                of: find.byType(PressGive),
                matching: find.byType(AnimatedScale),
              ),
            )
            .scale;

    testWidgets('gives while pressed, springs back, and the tap still lands', (
      tester,
    ) async {
      var taps = 0;
      await tester.pumpWidget(host(onPressed: () => taps++));
      expect(scaleOf(tester), 1);

      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Start')),
      );
      await tester.pump();
      expect(scaleOf(tester), AppMotion.scale);
      await gesture.up();
      await tester.pump();
      expect(scaleOf(tester), 1);
      await tester.pumpAndSettle();
      expect(taps, 1);
    });

    testWidgets('lets go once the press has become a scroll', (tester) async {
      await tester.pumpWidget(host());
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Start')),
      );
      await tester.pump();
      expect(scaleOf(tester), AppMotion.scale);
      await gesture.moveBy(const Offset(0, kTouchSlop + 4));
      await tester.pump();
      expect(scaleOf(tester), 1);
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('stays still when disabled or under reduced motion', (
      tester,
    ) async {
      for (final widget in [host(enabled: false), host(reducedMotion: true)]) {
        await tester.pumpWidget(widget);
        final gesture = await tester.startGesture(
          tester.getCenter(find.text('Start')),
        );
        await tester.pump();
        expect(scaleOf(tester), 1);
        await gesture.up();
        await tester.pumpAndSettle();
      }
    });

    testWidgets('filled buttons give; a text button answers with ink alone', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(const Color(0xFF41B9B9), Brightness.light),
          home: Scaffold(
            body: Column(
              children: [
                AppButton.primary(label: 'Primary', onPressed: () {}),
                AppButton.tonal(label: 'Tonal', onPressed: () {}),
                AppButton.secondary(label: 'Secondary', onPressed: () {}),
                AppButton.destructive(label: 'Delete', onPressed: () {}),
                AppButton.text(label: 'Text', onPressed: () {}),
              ],
            ),
          ),
        ),
      );
      for (final label in ['Primary', 'Tonal', 'Secondary', 'Delete']) {
        expect(
          find.ancestor(of: find.text(label), matching: find.byType(PressGive)),
          findsOneWidget,
          reason: label,
        );
      }
      expect(
        find.ancestor(of: find.text('Text'), matching: find.byType(PressGive)),
        findsNothing,
      );
    });
  });
}
