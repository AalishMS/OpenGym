import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/data/plan_colors.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/training_block_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/theme/motion.dart';
import 'package:gymapp/widgets/action_progress.dart';
import 'package:gymapp/widgets/motion/collapsible.dart';
import 'package:gymapp/widgets/plan_title_hero.dart';
import 'package:gymapp/widgets/underline_tab_strip.dart';
import 'package:gymapp/widgets/workout/exercise_card.dart';
import 'package:gymapp/widgets/workout/plan_pager.dart';
import 'package:gymapp/widgets/workout/training_block_strip.dart';
import 'package:gymapp/widgets/workout/workout_header.dart';
import 'package:gymapp/widgets/workout/workout_header_actions.dart';
import 'package:gymapp/widgets/workout/workout_plan_page.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/hive_test_harness.dart';
import 'support/plan_color_settings.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

/// Motion on the workout screen itself: the plans as pages, carried by the
/// finger and settling while the header holds still, the screen leaving
/// like any page, the progress line that waits a beat before it moves the
/// log, and the drag lift.
void main() {
  final harness = HiveTestHarness();
  final plans = [
    for (final name in ['Push', 'Pull', 'Legs'])
      WorkoutPlan(
        id: name,
        name: name,
        exercises: [
          for (var index = 0; index < 3; index++)
            ExerciseTemplate(name: '$name exercise $index', sets: 1),
        ],
      ),
  ];

  final allPlans = plans;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await loadTestFonts();
    await harness.open();
  });
  tearDownAll(harness.close);
  setUp(() async {
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
    for (final plan in plans) {
      for (final week in [1, 2]) {
        final session = WorkoutSession(
          id: '${plan.id}-$week',
          planId: plan.id,
          planName: plan.name,
          weekNumber: week,
          date: DateTime(2026, 9, week),
          isCompleted: week == 1,
          exercises: [
            for (final template in plan.exercises)
              Exercise(name: template.name, sets: []),
          ],
        );
        await Hive.box<WorkoutSession>(
          HiveService.sessionsBox,
        ).put(session.id, session);
      }
    }
  });

  Future<_Sessions> open(
    WidgetTester tester, {
    int index = 1,
    bool reduceMotion = false,
    bool fromHome = false,
    TargetPlatform? platform,
    List<WorkoutPlan>? of,
    void Function(TrainingBlockProvider training)? sharedTraining,
    bool planColors = false,
  }) async {
    final plans = of ?? allPlans;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 844);
    addTearDown(tester.view.reset);
    final sessions = _Sessions();
    await tester.runAsync(() => harness.prepareTraining(plans));
    TrainingBlockProvider? training;
    if (sharedTraining != null) {
      training = TrainingBlockProvider(
        splitIdProvider: () => plans.first.splitId,
        ownerId: () => null,
      );
      addTearDown(training.dispose);
      sharedTraining(training);
    }
    Widget workout() => WorkoutScreen(plan: plans[index], planIndex: index);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<WorkoutPlanProvider>.value(
            value: _Plans(plans),
          ),
          ChangeNotifierProvider<WorkoutSessionProvider>.value(value: sessions),
          // Off by default: a workout then keeps the app's accent.
          if (planColors)
            ChangeNotifierProvider<SettingsProvider>(
              create: (_) => PlanColorSettings(),
            ),
          if (training != null)
            ChangeNotifierProvider<TrainingBlockProvider>.value(
              value: training,
            ),
        ],
        child: MaterialApp(
          theme: buildTheme(
            const Color(0xFF008D8D),
            Brightness.light,
          ).copyWith(platform: platform),
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(disableAnimations: reduceMotion),
                child: child!,
              ),
          home:
              fromHome
                  ? Builder(
                    builder:
                        (context) => Scaffold(
                          body: TextButton(
                            onPressed:
                                () => Navigator.push(
                                  context,
                                  MaterialPageRoute<void>(
                                    builder: (_) => workout(),
                                  ),
                                ),
                            child: const Text('Open workout'),
                          ),
                        ),
                  )
                  : workout(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (fromHome) {
      await tester.tap(find.text('Open workout'));
      await tester.pumpAndSettle();
    }
    return sessions;
  }

  /// The plan on show: the one the plan tabs have selected.
  String currentPlan(WidgetTester tester) {
    final tabs = tester.widget<WorkoutPlanTabs>(find.byType(WorkoutPlanTabs));
    return tabs.plans[tabs.selectedIndex].name;
  }

  /// [plan]'s log: the scroll view holding its exercises.
  Finder log(String plan) => find.ancestor(
    of: find.text('$plan exercise 0'),
    matching: find.byType(CustomScrollView),
  );

  /// How visible [plan]'s log is through every fade above it.
  double opacityOf(WidgetTester tester, String plan) => tester
      .widgetList(
        find.ancestor(
          of: log(plan),
          matching: find.byWidgetPredicate(
            (widget) => widget is Opacity || widget is FadeTransition,
          ),
        ),
      )
      .fold(
        1.0,
        (opacity, widget) =>
            opacity *
            (widget is Opacity
                ? widget.opacity
                : (widget as FadeTransition).opacity.value),
      );

  /// How far the only log on screen has followed a plan swipe: its plan
  /// page's own transform, above the week trade's.
  double bodyOffset(WidgetTester tester) =>
      tester
          .widget<Transform>(
            find
                .descendant(
                  of: find.ancestor(
                    of: find.byType(CustomScrollView),
                    matching: find.byType(PlanPageSlot),
                  ),
                  matching: find.byType(Transform),
                )
                .first,
          )
          .transform
          .storage[12];

  Finder title(String plan) => find.descendant(
    of: find.byType(PlanTitleHero),
    matching: find.text(plan),
  );

  final planStrip = find.byWidgetPredicate(
    (widget) => widget is UnderlineTabStrip && widget.rule == StripRule.bottom,
  );

  Future<void> switchTo(WidgetTester tester, String plan) async {
    await tester.tap(
      find.descendant(of: planStrip.last, matching: find.text(plan)),
    );
  }

  /// Where the parts that hold still through a switch stand: the title, the
  /// plan tabs, the week bar. The page on top is the last in the tree.
  List<Rect> frame(WidgetTester tester, String plan) => [
    tester.getRect(title(plan).last),
    tester.getRect(planStrip.last),
    tester.getRect(
      find.descendant(of: planStrip.last, matching: find.text('Legs')),
    ),
    tester.getRect(find.byType(TrainingBlockStrip).last),
  ];

  /// The plan tabs' underline while it slides between two tabs.
  Finder slidingMark() =>
      find.descendant(of: planStrip.last, matching: find.byType(Positioned));

  /// Where [plan]'s page stands: how far its log is from its place.
  double pageOffset(WidgetTester tester, String plan) =>
      tester
          .widget<Transform>(
            find
                .descendant(
                  of: find.ancestor(
                    of: log(plan),
                    matching: find.byType(PlanPageSlot),
                  ),
                  matching: find.byType(Transform),
                )
                .first,
          )
          .transform
          .storage[12];

  bool onScreen(String plan) =>
      find.text('$plan exercise 0').evaluate().isNotEmpty;

  /// The page width plus the gap between two pages.
  const pitch = 600 + PlanPager.gap;

  group('plan pager', () {
    test('a release goes on when flicked or carried far enough, and a '
        'catch mid-settle goes to the nearest plan', () {
      const reach = 0.25;
      int decide(double offset, double velocity, {bool caught = false}) =>
          PlanPager.decide(
            offset: offset,
            velocity: velocity,
            reach: reach,
            caught: caught,
          );
      // From rest: a short slow drag goes back, a longer one goes on.
      expect(decide(0.1, 0), 0);
      expect(decide(0.3, 0), 1);
      expect(decide(-0.3, 0), -1);
      // A flick goes on however short the drag, and one back against the
      // drag returns.
      expect(decide(0.05, PlanPager.flingVelocity), 1);
      expect(decide(0.4, -PlanPager.flingVelocity), 0);
      // Caught on its way back to rest, a slow release goes to whichever
      // plan is nearer, not on from where the catch began.
      expect(decide(0.3, 0, caught: true), 0);
      expect(decide(0.6, 0, caught: true), 1);
      expect(decide(-0.6, 0, caught: true), -1);
      // Never more than a plan at a time.
      expect(decide(0.9, PlanPager.flingVelocity * 4), 1);
    });

    testWidgets('a drag carries the log with the finger and brings the next '
        'one in beside it, while the header holds still', (tester) async {
      await open(tester);
      final rest = frame(tester, 'Pull');
      // The neighbours are there before the first swipe, but off screen.
      expect(onScreen('Legs'), isFalse);
      final gesture = await tester.startGesture(const Offset(300, 450));
      // Recognised as a swipe: the log starts from where it is, rather than
      // jumping by the slop to catch the finger up.
      await gesture.moveBy(const Offset(-20, 0));
      await tester.pump();
      expect(pageOffset(tester, 'Pull'), 0);
      await gesture.moveBy(const Offset(-120, 0));
      await tester.pump();
      expect(pageOffset(tester, 'Pull'), -120);
      // The next plan's log, one page and a gap along, already in sight.
      expect(pageOffset(tester, 'Legs'), closeTo(pitch - 120, 1e-6));
      expect(opacityOf(tester, 'Pull'), 1);
      expect(opacityOf(tester, 'Legs'), 1);
      expect(frame(tester, 'Pull'), rest);
      expect(currentPlan(tester), 'Pull');
      // The underline travels with the pages.
      final mark = tester.getRect(slidingMark());
      final pullTab = tester.getRect(
        find.descendant(of: planStrip.last, matching: find.text('Pull')),
      );
      final legsTab = tester.getRect(
        find.descendant(of: planStrip.last, matching: find.text('Legs')),
      );
      expect(mark.left, inExclusiveRange(pullTab.left - 1, legsTab.left));

      await gesture.up();
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Legs');
      expect(pageOffset(tester, 'Legs'), 0);
      expect(onScreen('Pull'), isFalse);
      expect(slidingMark(), findsNothing);
      expect(frame(tester, 'Legs'), rest);
      expect(find.byType(WorkoutScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('let go, the pages settle carrying on the hand\'s way, with '
        'no blank frame and no overshoot', (tester) async {
      await open(tester);
      final gesture = await tester.startGesture(const Offset(300, 450));
      await gesture.moveBy(const Offset(-20, 0));
      await gesture.moveBy(const Offset(-200, 0));
      await tester.pump();
      await gesture.up();
      var previous = pageOffset(tester, 'Legs');
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        final legs = pageOffset(tester, 'Legs');
        // Always closing on its place, never past it.
        expect(legs, lessThanOrEqualTo(previous + 1e-6));
        expect(legs, greaterThanOrEqualTo(-1e-6));
        // The pages fill the width between them: no frame shows neither.
        if (onScreen('Pull')) {
          expect(pageOffset(tester, 'Pull'), closeTo(legs - pitch, 1e-6));
        } else {
          expect(legs, lessThan(PlanPager.gap + 1));
        }
        previous = legs;
      }
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Legs');
      expect(pageOffset(tester, 'Legs'), 0);
    });

    testWidgets('a quick flick goes on however short, and a slow short drag '
        'springs back', (tester) async {
      await open(tester);
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(-60, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Legs');

      final gesture = await tester.startGesture(const Offset(300, 450));
      await gesture.moveBy(const Offset(20, 0));
      await gesture.moveBy(const Offset(50, 0));
      await tester.pump();
      expect(pageOffset(tester, 'Legs'), 50);
      expect(onScreen('Pull'), isTrue);
      await tester.pump(const Duration(seconds: 1));
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(pageOffset(tester, 'Legs'), inExclusiveRange(0, 50));
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Legs');
      expect(pageOffset(tester, 'Legs'), 0);
      expect(onScreen('Pull'), isFalse);
    });

    testWidgets('past the last plan it rubber-bands, and a flick springs back '
        'without overshoot', (tester) async {
      await open(tester, index: 2);
      final gesture = await tester.startGesture(const Offset(300, 450));
      await gesture.moveBy(const Offset(-20, 0));
      await gesture.moveBy(const Offset(-160, 0));
      await tester.pump();
      // It gives at first, then resists: well short of the finger, and
      // less for each further pixel.
      final first = bodyOffset(tester);
      expect(first, inInclusiveRange(-60, -15));
      await gesture.moveBy(const Offset(-160, 0));
      await tester.pump();
      final second = bodyOffset(tester);
      expect(second, lessThan(first));
      expect(second - first, greaterThan(first));
      expect(second, greaterThan(-PlanPager.edgeReach));
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(-160, 0),
        1500,
      );
      final offsets = <double>[];
      for (var frame = 0; frame < 40; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        offsets.add(bodyOffset(tester));
      }
      expect(currentPlan(tester), 'Legs');
      // It moved with the flick, and only ever on the side it was pulled.
      expect(offsets.reduce((a, b) => a < b ? a : b), lessThan(-1));
      for (final offset in offsets) {
        expect(offset, lessThanOrEqualTo(1e-6));
        expect(offset, greaterThan(-PlanPager.edgeReach));
      }
      await tester.pumpAndSettle();
      expect(bodyOffset(tester), 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tab tap slides the pages the same way', (tester) async {
      await open(tester);
      final rest = frame(tester, 'Pull');
      await switchTo(tester, 'Push');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      // Toward an earlier plan: it comes in from the left, the old log going
      // right, side by side.
      final push = pageOffset(tester, 'Push');
      expect(push, inExclusiveRange(-pitch, 0));
      expect(pageOffset(tester, 'Pull'), closeTo(push + pitch, 1e-6));
      expect(currentPlan(tester), 'Push');
      await tester.pumpAndSettle();
      expect(pageOffset(tester, 'Push'), 0);
      expect(frame(tester, 'Push'), rest);
    });

    testWidgets('a tab further off brings its plan in beside the one left, '
        'without passing the plans between', (tester) async {
      await open(tester, index: 0);
      // Settle any neighbour building before the tap.
      await tester.pumpAndSettle();
      await switchTo(tester, 'Legs');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final legs = pageOffset(tester, 'Legs');
      expect(legs, inExclusiveRange(0, pitch));
      expect(pageOffset(tester, 'Push'), closeTo(legs - pitch, 1e-6));
      expect(onScreen('Pull'), isFalse);
      // The underline crosses the tabs between.
      final mark = tester.getRect(slidingMark());
      final legsTab = tester.getRect(
        find.descendant(of: planStrip.last, matching: find.text('Legs')),
      );
      expect(mark.left, lessThan(legsTab.left));
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Legs');
      expect(pageOffset(tester, 'Legs'), 0);
      expect(onScreen('Push'), isFalse);
      // Its neighbour is there for the next swipe.
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(160, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Pull');
      expect(tester.takeException(), isNull);
    });

    double fade(WidgetTester tester, Finder text) => tester
        .widgetList<FadeTransition>(
          find.ancestor(of: text, matching: find.byType(FadeTransition)),
        )
        .fold(1.0, (opacity, fade) => opacity * fade.opacity.value);

    testWidgets('the title gives way with the drag, and the next plan\'s '
        'takes its place', (tester) async {
      await open(tester);
      final rest = tester.getRect(title('Pull'));
      // At rest only the title on show is there.
      expect(title('Legs'), findsNothing);
      final gesture = await tester.startGesture(const Offset(300, 450));
      await gesture.moveBy(const Offset(-20, 0));
      await gesture.moveBy(const Offset(-pitch * 0.3, 0));
      await tester.pump();
      // Three tenths of the way: half gone, the next not yet begun.
      expect(fade(tester, title('Pull')), closeTo(0.5, 1e-6));
      expect(fade(tester, title('Legs')), 0);
      expect(tester.getRect(title('Pull')), rest);
      await gesture.moveBy(const Offset(-pitch * 0.5, 0));
      await tester.pump();
      // Eight tenths: the next plan's title is most of the way in, in the
      // same place.
      expect(fade(tester, title('Pull')), 0);
      expect(fade(tester, title('Legs')), closeTo(2 / 3, 1e-6));
      expect(tester.getRect(title('Legs')).topLeft, rest.topLeft);
      // Letting go changes which plan is on show, and nothing on screen.
      await gesture.up();
      await tester.pump();
      expect(currentPlan(tester), 'Legs');
      expect(fade(tester, title('Legs')), closeTo(2 / 3, 0.05));
      await tester.pumpAndSettle();
      expect(title('Pull'), findsNothing);
      expect(fade(tester, title('Legs')), 1);
      expect(tester.takeException(), isNull);
    });

    for (final (name, index, start, dx, end) in [
      ('from a plan with no colour to a coloured one', 1, null, -1, 0),
      ('from a coloured plan to one with no colour', 2, 0, 1, null),
    ]) {
      testWidgets('the header\'s accent is carried $name', (tester) async {
        await open(
          tester,
          index: index,
          planColors: true,
          of: [
            plans[0],
            plans[1],
            plans[2].copyWith(planColor: kPlanColors[0]),
          ],
        );
        final app = accentColor(tester.element(find.byType(WorkoutScreen)));
        Color accentOf(int? slot) =>
            slot == null
                ? app
                : deriveColorScheme(planSeed(slot), Brightness.light).accent;
        Color header() =>
            accentColor(tester.element(find.byType(WorkoutTimerButton)));
        expect(header(), accentOf(start));

        final gesture = await tester.startGesture(const Offset(300, 450));
        await gesture.moveBy(Offset(20.0 * dx, 0));
        await gesture.moveBy(Offset(pitch * 0.25 * dx, 0));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(header(), Color.lerp(accentOf(start), accentOf(end), 0.25));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(header(), accentOf(end));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('past the last plan the title stays whole', (tester) async {
      await open(tester, index: 2);
      final gesture = await tester.startGesture(const Offset(300, 450));
      await gesture.moveBy(const Offset(-20, 0));
      await gesture.moveBy(const Offset(-200, 0));
      await tester.pump();
      expect(fade(tester, title('Legs')), 1);
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('changing plans ticks under the hand, and coming back to '
        'rest does not', (tester) async {
      final ticks = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'HapticFeedback.vibrate') {
            ticks.add(call.arguments);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await open(tester);
      // A short slow drag goes back: nothing changed.
      await tester.timedDragFrom(
        const Offset(300, 450),
        const Offset(-40, 0),
        const Duration(seconds: 1),
      );
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Pull');
      expect(ticks, isEmpty);
      await switchTo(tester, 'Legs');
      await tester.pumpAndSettle();
      expect(ticks, ['HapticFeedbackType.selectionClick']);
    });

    testWidgets('the pages share one replay of training progress, so the '
        'training store is reloaded once and not once per plan', (
      tester,
    ) async {
      var reloads = 0;
      await open(
        tester,
        sharedTraining: (training) => training.addListener(() => reloads++),
      );
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
      // Three pages, each of which has read its progress.
      final pages = tester.stateList<WorkoutPlanPageState>(
        find.byType(WorkoutPlanPage, skipOffstage: false),
      );
      expect(pages, hasLength(3));
      expect(pages.every((page) => page.replayed), isTrue);
      expect(reloads, 1);
      // And a swipe to the next plan asks for no other.
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(-200, 0),
        1200,
      );
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Legs');
      expect(reloads, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('plans further off are built in quiet frames, so a far tab '
        'finds its log there', (tester) async {
      final five = [
        ...plans,
        for (final name in ['Arms', 'Core'])
          WorkoutPlan(
            id: name,
            name: name,
            exercises: [ExerciseTemplate(name: '$name exercise 0', sets: 1)],
          ),
      ];
      await open(tester, index: 0, of: five);
      // One page each, built without a swipe or a tap.
      expect(
        find.byType(WorkoutPlanPage, skipOffstage: false),
        findsNWidgets(5),
      );
      expect(onScreen('Core'), isFalse);
      await switchTo(tester, 'Core');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      // In sight on the first frame of the slide, beside the plan left.
      expect(onScreen('Core'), isTrue);
      expect(onScreen('Push'), isTrue);
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Core');
      expect(pageOffset(tester, 'Core'), 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('only the page on show takes taps and is announced', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await open(tester);
      final gesture = await tester.startGesture(const Offset(300, 450));
      await gesture.moveBy(const Offset(-20, 0));
      await gesture.moveBy(const Offset(-300, 0));
      await tester.pump();
      expect(find.bySemanticsLabel(RegExp('Legs exercise 0')), findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.text('Legs exercise 0')).label,
        contains('Legs exercise 0'),
      );
      final card = find.byType(ExerciseCard).first;
      await tester.tap(
        find.descendant(of: card, matching: find.text('Add set')),
      );
      await tester.pump();
      expect(tester.widget<ExerciseCard>(card).exercise.sets, hasLength(1));
      await pumpWithStorage(tester);
      handle.dispose();
    });

    testWidgets('a plan swiped away saves in the background, and the pager '
        'comes back to it if that fails', (tester) async {
      final sessions = await open(tester);
      sessions.pending = Completer<void>();
      tester.widget<ExerciseCard>(find.byType(ExerciseCard).first).onAddSet(0);
      await tester.pump();
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(-160, 0),
        1200,
      );
      await tester.pumpAndSettle();
      // Gone on at once, without waiting for the save.
      expect(currentPlan(tester), 'Legs');
      sessions.pending!.completeError(StateError('disk full'));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Pull');
      expect(find.text('Retry'), findsOneWidget);
      expect(
        tester
            .widget<ExerciseCard>(find.byType(ExerciseCard).first)
            .exercise
            .sets,
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('under reduced motion the log stays put and the plan '
        'changes at once', (tester) async {
      await open(tester, reduceMotion: true);
      final gesture = await tester.startGesture(const Offset(300, 450));
      await gesture.moveBy(const Offset(-30, 0));
      await gesture.moveBy(const Offset(-100, 0));
      await tester.pump();
      expect(bodyOffset(tester), 0);
      await gesture.up();
      await tester.pump();
      expect(currentPlan(tester), 'Legs');
      expect(pageOffset(tester, 'Legs'), 0);
      expect(onScreen('Pull'), isFalse);
      expect(slidingMark(), findsNothing);
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
    });

    testWidgets('after a switch, Back leaves the whole screen as a page', (
      tester,
    ) async {
      await open(tester, fromHome: true);
      await switchTo(tester, 'Legs');
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final route = ModalRoute.of(tester.element(title('Legs')))!;
      expect(route.animation!.value, inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsNothing);
      expect(find.text('Open workout'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('after a switch, an iOS edge swipe goes back', (tester) async {
      await open(tester, fromHome: true, platform: TargetPlatform.iOS);
      await switchTo(tester, 'Legs');
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Legs');
      // A logged week, so nothing holds the page.
      await tester.tap(find.text('Week 1').last);
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
      final back = tester.getCenter(find.byTooltip('Back'));
      await tester.dragFrom(Offset(5, back.dy), const Offset(500, 0));
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsNothing);
      expect(find.text('Open workout'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('progress line', () {
    Finder band() =>
        find
            .ancestor(
              of: find.byType(ActionProgress),
              matching: find.byType(SizeTransition),
            )
            .first;
    double logTop(WidgetTester tester) =>
        tester.getTopLeft(find.text('Pull exercise 0')).dy;

    testWidgets('a save that ends within a beat never moves the log', (
      tester,
    ) async {
      final sessions = await open(tester);
      final rest = logTop(tester);
      sessions.pending = Completer<void>();
      tester.widget<ExerciseCard>(find.byType(ExerciseCard).first).onAddSet(0);
      await tester.pump();
      // Named at once, for anything that looks, without taking any room.
      expect(find.text('Saving workout'), findsOneWidget);
      expect(tester.getSize(band()).height, 0);
      await tester.pump(const Duration(milliseconds: 200));
      expect(logTop(tester), rest);
      sessions.pending!.complete();
      await tester.pump();
      expect(find.byType(ActionProgress), findsNothing);
      expect(logTop(tester), rest);
      await tester.pumpAndSettle();
      expect(logTop(tester), rest);
    });

    testWidgets('work still going after a beat folds the line open and away', (
      tester,
    ) async {
      final sessions = await open(tester);
      final rest = logTop(tester);
      sessions.pending = Completer<void>();
      tester.widget<ExerciseCard>(find.byType(ExerciseCard).first).onAddSet(0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(AppMotion.standard ~/ 2);
      final opening = tester.getSize(band()).height;
      expect(opening, greaterThan(0));
      await tester.pump(AppMotion.standard);
      final opened = tester.getSize(band()).height;
      expect(opened, greaterThan(opening));
      expect(logTop(tester), closeTo(rest + opened, 0.5));
      sessions.pending!.complete();
      await tester.pump();
      await tester.pump(AppMotion.standard ~/ 2);
      // Folding away, keeping its label as it goes.
      expect(find.text('Saving workout'), findsOneWidget);
      expect(tester.getSize(band()).height, inExclusiveRange(0, opened));
      await tester.pumpAndSettle();
      expect(find.byType(ActionProgress), findsNothing);
      expect(logTop(tester), rest);
    });

    testWidgets('under reduced motion it opens and closes at once', (
      tester,
    ) async {
      final sessions = await open(tester, reduceMotion: true);
      final rest = logTop(tester);
      sessions.pending = Completer<void>();
      tester.widget<ExerciseCard>(find.byType(ExerciseCard).first).onAddSet(0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      final opened = tester.getSize(band()).height;
      expect(opened, greaterThan(0));
      expect(logTop(tester), closeTo(rest + opened, 0.5));
      sessions.pending!.complete();
      await tester.pump();
      await tester.pump();
      expect(find.byType(ActionProgress), findsNothing);
      expect(logTop(tester), rest);
    });

    testWidgets('a failed save folds its message open, and away after retry', (
      tester,
    ) async {
      final sessions = await open(tester);
      sessions.pending = Completer<void>();
      tester.widget<ExerciseCard>(find.byType(ExerciseCard).first).onAddSet(0);
      await tester.pump();
      sessions.pending!.completeError(StateError('disk full'));
      await tester.pump();
      await tester.pump();
      Finder message() =>
          find
              .ancestor(
                of: find.text('Retry'),
                matching: find.byType(Collapsible),
              )
              .first;
      // There to find and tap from the first frame, opening rather than
      // appearing at full height.
      expect(find.text('Retry'), findsOneWidget);
      await tester.pump(AppMotion.standard ~/ 4);
      final opening = tester.getSize(message()).height;
      await tester.pumpAndSettle();
      final full = tester.getSize(message()).height;
      expect(opening, inExclusiveRange(0, full));
      sessions.pending = null;
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Retry'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('block menu', () {
    double menuScale(WidgetTester tester) =>
        tester
            .widget<ScaleTransition>(
              find
                  .ancestor(
                    of: find.text('Training blocks'),
                    matching: find.byType(ScaleTransition),
                  )
                  .first,
            )
            .scale
            .value;

    /// How visible the menu is through every fade above its title.
    double menuOpacity(WidgetTester tester) => tester
        .widgetList<FadeTransition>(
          find.ancestor(
            of: find.text('Training blocks'),
            matching: find.byType(FadeTransition),
          ),
        )
        .fold(1.0, (opacity, fade) => opacity * fade.opacity.value);

    testWidgets('grows out of the block button, and leaves with a plain fade', (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.text('Block 1'));
      await tester.pump();
      expect(menuScale(tester), AppMotion.scale);
      await tester.pump(AppMotion.standard ~/ 2);
      expect(menuScale(tester), inExclusiveRange(AppMotion.scale, 1));
      await tester.pump(AppMotion.standard ~/ 2);
      expect(menuScale(tester), 1);
      expect(menuOpacity(tester), 1);
      await tester.pumpAndSettle();

      // Leaving, it holds its size as a dialog does, and is mostly gone
      // halfway through.
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      await tester.pump(AppMotion.standard ~/ 2);
      expect(find.text('Training blocks'), findsOneWidget);
      expect(menuScale(tester), 1);
      expect(menuOpacity(tester), lessThan(0.2));
      await tester.pumpAndSettle();
      expect(find.text('Training blocks'), findsNothing);
    });

    testWidgets('opens at once under reduced motion', (tester) async {
      await open(tester, reduceMotion: true);
      await tester.tap(find.text('Block 1'));
      await tester.pump();
      final route =
          ModalRoute.of(tester.element(find.text('Training blocks')))!;
      expect(route.animation!.isCompleted, isTrue);
      expect(menuScale(tester), 1);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
    });
  });

  testWidgets('a held exercise rises onto a raised ground and sinks back', (
    tester,
  ) async {
    await open(tester);
    final raised = surfaceColor(tester.element(find.text('Pull exercise 0')));
    final folded = find.byKey(const ValueKey('exercise-reorder'));
    Color? ground() =>
        (tester
                    .widget<DecoratedBox>(
                      find
                          .ancestor(
                            of: find.descendant(
                              of: folded,
                              matching: find.text('Pull exercise 0'),
                            ),
                            matching: find.byType(DecoratedBox),
                          )
                          .first,
                    )
                    .decoration
                as BoxDecoration)
            .color;
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Pull exercise 0')),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await tester.pump();
    // Picked up, it is still the title on the page.
    expect(ground()!.a, 0);
    await tester.pump(const Duration(milliseconds: 400));
    expect(ground(), raised);
    await gesture.up();
    await tester.pump();
    await tester.pump();
    await tester.pump(AppMotion.quick);
    final sinking = ground()!.a;
    expect(sinking, greaterThan(0));
    expect(sinking, lessThan(raised.a));
    await tester.pumpAndSettle();
    expect(folded, findsNothing);
    expect(tester.takeException(), isNull);
  });
}

class _Plans extends WorkoutPlanProvider {
  final List<WorkoutPlan> values;
  _Plans(this.values);

  @override
  List<WorkoutPlan> get plans => values;
}

class _Sessions extends WorkoutSessionProvider {
  Completer<void>? pending;

  @override
  Future<void> upsertSession(WorkoutSession session) async {
    await pending?.future;
  }
}
