import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/split.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/dashboard_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/sample_data_seeder.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/app_button.dart';
import 'package:gymapp/widgets/dashboard/dashboard_panel.dart';
import 'package:gymapp/widgets/dashboard/stat_tile.dart';
import 'package:gymapp/widgets/home/plan_marker.dart';
import 'package:gymapp/widgets/statistics/workout_heatmap.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

/// The desktop Dashboard drawn in the app's current language: sentence-case
/// copy, readable sizes, Stats' calendar and figures in primary ink.
void main() {
  const splitId = 'main';
  final storage = HiveTestHarness();
  late List<WorkoutPlan> plans;
  late List<WorkoutSession> sessions;

  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
    await storage.open(includeSplits: true);
    await HiveService.putSplitRaw(
      gym.Split(id: splitId, name: 'Main', createdAt: DateTime(2026)),
    );
    await SampleDataSeeder.seedSampleData(splitId: splitId);
    plans = HiveService.getPlans(splitId: splitId);
    sessions = HiveService.getSessions(splitId: splitId);
  });

  tearDownAll(storage.close);

  Future<void> pumpDashboard(
    WidgetTester tester, {
    Brightness brightness = Brightness.light,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<WorkoutPlanProvider>(
            create: (_) => _Plans(plans),
          ),
          ChangeNotifierProvider<WorkoutSessionProvider>(
            create: (_) => _Sessions(sessions),
          ),
          ChangeNotifierProvider<SettingsProvider>(
            create: (_) => SettingsProvider(),
          ),
        ],
        child: MaterialApp(
          theme: buildTheme(const Color(0xFF00A2FF), brightness),
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(1280, 800),
              textScaler: TextScaler.linear(textScale),
            ),
            child: const DashboardScreen(),
          ),
        ),
      ),
    );
    await pumpWithStorage(tester);
  }

  /// Every paragraph's text with the smallest font size any of its spans
  /// paints at, before text scaling.
  List<(String, double)> paintedText(WidgetTester tester) =>
      [
        for (final paragraph in tester.renderObjectList<RenderParagraph>(
          find.byType(RichText, skipOffstage: false),
        ))
          (paragraph.text.toPlainText(), _smallestSize(paragraph.text)),
      ].where((entry) => entry.$2.isFinite).toList();

  testWidgets('seeded dashboard at 1280x800 has no all-caps or tiny text', (
    tester,
  ) async {
    expect(sessions, isNotEmpty);
    await pumpDashboard(tester);

    final texts = paintedText(tester);
    expect(texts, isNotEmpty);
    final capitals = RegExp(r'^[^a-z]*[A-Z][^a-z]*[A-Z][^a-z]*$');
    for (final (text, size) in texts) {
      expect(
        capitals.hasMatch(text.trim()),
        isFalse,
        reason: '"$text" is set in capitals',
      );
      expect(size, greaterThanOrEqualTo(11), reason: '"$text" is ${size}px');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('panels carry sentence-case titles and the shared pieces', (
    tester,
  ) async {
    await pumpDashboard(tester);

    for (final title in [
      'Last workout',
      'Activity',
      'Recent records',
      'Your plans',
      'Progression',
    ]) {
      expect(
        find.descendant(
          of: find.byType(DashboardPanel),
          matching: find.text(title),
        ),
        findsOneWidget,
        reason: title,
      );
    }
    for (final label in [
      'Total workouts',
      'Workouts this week',
      'Personal records',
      'Plans',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    // Stats' calendar, not a second heatmap, and Home's plan markers.
    expect(find.byType(WorkoutHeatmap), findsOneWidget);
    expect(find.byType(PlanMarker), findsNWidgets(plans.length));
    // The one action keeps the app's secondary button.
    expect(
      find.descendant(
        of: find.widgetWithText(DashboardPanel, 'Last workout'),
        matching: find.byType(AppButton),
      ),
      findsOneWidget,
    );
  });

  testWidgets('totals are figures in primary ink, not accent', (tester) async {
    await pumpDashboard(tester);
    final context = tester.element(find.byType(StatTile).first);
    final figure = tester.renderObject<RenderParagraph>(
      find
          .descendant(
            of: find.byType(StatTile).first,
            matching: find.text('${sessions.length}'),
          )
          .first,
    );
    final style = figure.text.style!;
    expect(style.color, textPrimaryColor(context));
    // A tile's total is read on its own, so its digits are proportional.
    expect(
      style.fontFeatures,
      contains(const FontFeature.proportionalFigures()),
    );
    expect(style.fontFamily, isNot(contains('JetBrains')));
  });

  testWidgets('rows read their visible words, with commas for the dots', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpDashboard(tester);
    final row = tester.getSemantics(
      find.bySemanticsLabel(RegExp(r'^Workout 1 of \d+, ')),
    );
    expect(row.label, isNot(contains('·')));
    expect(row.label, contains(', '));
    expect(row.getSemanticsData().flagsCollection.isButton, isTrue);
    semantics.dispose();
  });

  testWidgets('large text does not overflow', (tester) async {
    for (final brightness in Brightness.values) {
      await pumpDashboard(tester, brightness: brightness, textScale: 2);
      expect(tester.takeException(), isNull, reason: '$brightness');
    }
  });
}

/// The smallest font size any non-blank run of [span] paints at; a span
/// without a size of its own inherits its parent's.
double _smallestSize(InlineSpan span, [double inherited = 14]) {
  final size = span.style?.fontSize ?? inherited;
  var smallest = double.infinity;
  if (span is TextSpan) {
    if (span.text?.trim().isNotEmpty ?? false) smallest = size;
    for (final child in span.children ?? const <InlineSpan>[]) {
      final childSize = _smallestSize(child, size);
      if (childSize < smallest) smallest = childSize;
    }
  }
  return smallest;
}

class _Plans extends WorkoutPlanProvider {
  _Plans(this.values);

  final List<WorkoutPlan> values;

  @override
  List<WorkoutPlan> get plans => values;
}

class _Sessions extends WorkoutSessionProvider {
  _Sessions(this.values);

  final List<WorkoutSession> values;

  @override
  List<WorkoutSession> get sessions => values;
}
