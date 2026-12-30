import 'package:flutter/foundation.dart';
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
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/plan_color_settings.dart';
import 'support/test_fonts.dart';

// A plan's colour dresses its own day (`PlanTheme`), and a button gives under
// the finger (`PressGive`).

/// Solved tones land on their target and are then rounded to 8 bits a
/// channel, which can cost a hundredth of a ratio.
const double _aa = 4.49;

/// The accent a plan whose stored colour is [stored] wears in an app whose
/// theme is [app].
Color _accentOf(int? stored, ThemeData app) =>
    stored == null
        ? app.colorScheme.primary
        : deriveColorScheme(
          planSeed(planSlotOf(stored)),
          app.brightness,
        ).accent;

/// A plan's theme changes colours, never type: every text style in [theme] is
/// [app]'s but for its colour. Only the label the framework gives a merged or
/// blended style may differ.
void _expectSameText(ThemeData theme, ThemeData app) {
  for (final (styles, appStyles) in [
    (theme.textTheme, app.textTheme),
    (theme.primaryTextTheme, app.primaryTextTheme),
  ]) {
    final expected = _stylesOf(appStyles);
    for (final (index, style) in _stylesOf(styles).indexed) {
      expect(
        style.compareTo(expected[index]),
        isIn([RenderComparison.identical, RenderComparison.paint]),
        reason: '$style\nis not\n${expected[index]}',
      );
      expect(style.inherit, isFalse);
    }
  }
}

List<TextStyle> _stylesOf(TextTheme theme) => [
  theme.displayLarge!,
  theme.displayMedium!,
  theme.displaySmall!,
  theme.headlineLarge!,
  theme.headlineMedium!,
  theme.headlineSmall!,
  theme.titleLarge!,
  theme.titleMedium!,
  theme.titleSmall!,
  theme.bodyLarge!,
  theme.bodyMedium!,
  theme.bodySmall!,
  theme.labelLarge!,
  theme.labelMedium!,
  theme.labelSmall!,
];

/// Material's strings for a language written in [script].
class _ScriptDelegate extends LocalizationsDelegate<MaterialLocalizations> {
  final ScriptCategory script;

  const _ScriptDelegate(this.script);

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      SynchronousFuture(_ScriptLocalizations(script));

  @override
  bool shouldReload(_ScriptDelegate old) => script != old.script;
}

class _ScriptLocalizations extends DefaultMaterialLocalizations {
  @override
  final ScriptCategory scriptCategory;

  const _ScriptLocalizations(this.scriptCategory);
}

void main() {
  setUpAll(loadTestFonts);
  // Plan colours are off by default, so each group but the last pumps under
  // settings that have them on (`pumpWearingPlanColors`).
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('PlanTheme', () {
    Future<(BuildContext, BuildContext)> pump(
      WidgetTester tester, {
      required int? planColor,
      required Brightness brightness,
      Color seed = const Color(0xFF41B9B9),
    }) async {
      late BuildContext outer;
      late BuildContext inner;
      await pumpWearingPlanColors(
        tester,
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

    testWidgets('with no settings in scope a plan keeps the accent', (
      tester,
    ) async {
      late BuildContext worn;
      final app = buildTheme(const Color(0xFF41B9B9), Brightness.dark);
      await tester.pumpWidget(
        MaterialApp(
          theme: app,
          home: PlanTheme(
            planColor: kPlanColors[0],
            child: Builder(
              builder: (context) {
                worn = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      expect(accentColor(worn), app.colorScheme.primary);
    });

    testWidgets('plan colours are off until turned on: every plan keeps the '
        'accent', (tester) async {
      // A new install, which has stored nothing.
      await SettingsProvider.preload();
      final settings = SettingsProvider();
      addTearDown(settings.dispose);
      final app = buildTheme(settings.accentSeed, Brightness.dark);
      late BuildContext worn;
      late BuildContext carried;
      await tester.pumpWidget(
        ChangeNotifierProvider<SettingsProvider>.value(
          value: settings,
          child: MaterialApp(
            theme: app,
            home: PlanTheme(
              planColor: kPlanColors[0],
              child: Column(
                children: [
                  Builder(
                    builder: (context) {
                      worn = context;
                      return const SizedBox();
                    },
                  ),
                  CarriedPlanTheme(
                    planColor: kPlanColors[0],
                    previous: null,
                    next: PlanColor(kPlanColors[5]),
                    offset: const AlwaysStoppedAnimation(0.5),
                    child: Builder(
                      builder: (context) {
                        carried = context;
                        return const SizedBox();
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      expect(
        accentFillColor(worn),
        app.extension<AppColorScheme>()!.accentFill,
      );
      expect(accentColor(worn), app.colorScheme.primary);
      expect(accentColor(carried), app.colorScheme.primary);

      // Turning it on dresses what is already on screen.
      await tester.runAsync(() => settings.setPlanColorsInWorkouts(true));
      await tester.pumpAndSettle();
      expect(accentColor(worn), _accentOf(kPlanColors[0], app));
      expect(accentColor(carried), isNot(app.colorScheme.primary));
    });

    testWidgets('an open plan follows a change of the app\'s theme', (
      tester,
    ) async {
      final inner = <int?, BuildContext>{};
      late BuildContext outer;
      // The same widgets from one theme to the next, so that only the theme
      // can rebuild them.
      final home = Column(
        children: [
          Builder(
            builder: (context) {
              outer = context;
              Theme.of(context);
              return const SizedBox();
            },
          ),
          for (final stored in [null, kPlanColors[0]])
            PlanTheme(
              planColor: stored,
              child: Builder(
                builder: (context) {
                  inner[stored] = context;
                  Theme.of(context);
                  return const SizedBox();
                },
              ),
            ),
        ],
      );
      for (final brightness in [
        Brightness.light,
        Brightness.dark,
        Brightness.light,
      ]) {
        await pumpWearingPlanColors(
          tester,
          MaterialApp(
            theme: buildTheme(const Color(0xFF41B9B9), brightness),
            home: home,
          ),
        );
        await tester.pumpAndSettle();
        final app = Theme.of(outer);
        expect(app.brightness, brightness);
        expect(Theme.of(inner[null]!), app);
        final plan = Theme.of(inner[kPlanColors[0]]!);
        expect(plan.brightness, brightness);
        expect(plan.colorScheme.primary, _accentOf(kPlanColors[0], app));
        expect(tester.takeException(), isNull);
      }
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

    for (final (name, from, to) in [
      ('no colour to a colour', null, kPlanColors[0]),
      ('a colour to no colour', kPlanColors[0], null),
    ]) {
      testWidgets('eases from $name', (tester) async {
        for (final brightness in Brightness.values) {
          final planColor = ValueNotifier<int?>(from);
          addTearDown(planColor.dispose);
          late BuildContext outer;
          late BuildContext inner;
          final child = Builder(
            builder: (context) {
              inner = context;
              Theme.of(context);
              return const SizedBox();
            },
          );
          await pumpWearingPlanColors(
            tester,
            MaterialApp(
              key: ValueKey(brightness),
              theme: buildTheme(const Color(0xFF41B9B9), brightness),
              home: Builder(
                builder: (context) {
                  outer = context;
                  return ValueListenableBuilder(
                    valueListenable: planColor,
                    builder:
                        (context, stored, _) =>
                            PlanTheme(planColor: stored, child: child),
                  );
                },
              ),
            ),
          );
          final app = Theme.of(outer);
          expect(accentColor(inner), _accentOf(from, app));

          planColor.value = to;
          await tester.pump();
          await tester.pump(AppMotion.standard * 0.25);
          expect(tester.takeException(), isNull);
          expect(
            accentColor(inner),
            Color.lerp(
              _accentOf(from, app),
              _accentOf(to, app),
              AppMotion.curve.transform(0.25),
            ),
          );
          _expectSameText(Theme.of(inner), app);

          await tester.pumpAndSettle();
          expect(accentColor(inner), _accentOf(to, app));
          _expectSameText(Theme.of(inner), app);
        }
      });
    }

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
      await pumpWearingPlanColors(
        tester,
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

    for (final (name, from, to) in [
      ('no colour to a colour', null, kPlanColors[0]),
      ('a colour to no colour', kPlanColors[0], null),
    ]) {
      testWidgets('blends from $name, also inside another plan\'s theme', (
        tester,
      ) async {
        final offset = AnimationController.unbounded(vsync: tester);
        addTearDown(offset.dispose);
        for (final brightness in Brightness.values) {
          // What is around it: no plan's theme, then a plan's with no colour
          // and a coloured one.
          for (final around in [
            null,
            const PlanColor(null),
            PlanColor(kPlanColors[5]),
          ]) {
            offset.value = 0;
            late BuildContext outer;
            final parts = <BuildContext>[];
            Widget part() => CarriedPlanTheme(
              planColor: from,
              previous: null,
              next: PlanColor(to),
              offset: offset,
              child: Builder(
                builder: (context) {
                  parts.add(context);
                  Theme.of(context);
                  return const SizedBox();
                },
              ),
            );
            final header = Column(children: [part(), part()]);
            await pumpWearingPlanColors(
              tester,
              MaterialApp(
                key: UniqueKey(),
                theme: buildTheme(const Color(0xFF41B9B9), brightness),
                home: Builder(
                  builder: (context) {
                    outer = context;
                    return around == null
                        ? header
                        : PlanTheme(planColor: around.stored, child: header);
                  },
                ),
              ),
            );
            final app = Theme.of(outer);
            final [first, second] = parts.toList();
            for (final carried in [0.0, 0.25, 0.5, 0.75, 1.0]) {
              offset.value = carried;
              await tester.pump();
              expect(tester.takeException(), isNull);
              expect(
                accentColor(first),
                Color.lerp(_accentOf(from, app), _accentOf(to, app), carried),
              );
              _expectSameText(Theme.of(first), app);
              // Both parts of the header wear one theme, blended once.
              expect(Theme.of(second), same(Theme.of(first)));
            }
          }
        }
      });
    }

    testWidgets('a blend follows the language\'s text geometry', (
      tester,
    ) async {
      final offset = AnimationController.unbounded(vsync: tester);
      addTearDown(offset.dispose);
      late BuildContext outer;
      late BuildContext inner;
      final home = Builder(
        builder: (context) {
          outer = context;
          Theme.of(context);
          return CarriedPlanTheme(
            planColor: null,
            previous: null,
            next: PlanColor(kPlanColors[0]),
            offset: offset,
            child: Builder(
              builder: (context) {
                inner = context;
                Theme.of(context);
                return const SizedBox();
              },
            ),
          );
        },
      );
      for (final (script, baseline) in [
        (ScriptCategory.englishLike, TextBaseline.alphabetic),
        (ScriptCategory.dense, TextBaseline.ideographic),
      ]) {
        await pumpWearingPlanColors(
          tester,
          MaterialApp(
            theme: buildTheme(const Color(0xFF41B9B9), Brightness.dark),
            localizationsDelegates: [_ScriptDelegate(script)],
            home: home,
          ),
        );
        for (final carried in [0.0, 0.25, 0.75, 1.0]) {
          offset.value = carried;
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(Theme.of(inner).textTheme.bodyMedium!.textBaseline, baseline);
          _expectSameText(Theme.of(inner), Theme.of(outer));
        }
      }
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
