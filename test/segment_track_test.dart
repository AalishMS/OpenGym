import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/segment_track.dart';
import 'package:gymapp/widgets/statistics/block_trend.dart';

void main() {
  // Whether a label fits depends on the production glyphs, not test squares.
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    for (final weight in [FontWeight.w500, FontWeight.w600]) {
      GoogleFonts.manrope(fontWeight: weight);
    }
    await GoogleFonts.pendingFonts();
  });

  Widget host(Widget track, {double width = 312}) => MaterialApp(
    theme: buildTheme(const Color(0xFF41B9B9), Brightness.light),
    home: Scaffold(body: Center(child: SizedBox(width: width, child: track))),
  );

  testWidgets('the four block measures fit a 360dp phone at normal text', (
    tester,
  ) async {
    // Stats → Blocks on a 360dp phone: the page's 24px margins leave 312.
    await tester.pumpWidget(
      host(
        SegmentTrack<BlockTrendMeasure>(
          values: BlockTrendMeasure.values,
          selected: BlockTrendMeasure.workouts,
          labelFor: (measure) => measure.label,
          onSelected: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final labels = tester.renderObjectList<RenderParagraph>(
      find.descendant(
        of: find.byType(SegmentTrack<BlockTrendMeasure>),
        matching: find.byType(RichText),
      ),
    );
    expect(labels, hasLength(BlockTrendMeasure.values.length));
    for (final label in labels) {
      expect(
        label.didExceedMaxLines,
        isFalse,
        reason: '${label.text.toPlainText()} is cut short',
      );
    }
  });

  testWidgets('a segment draws its ink above the track and the thumb', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        SegmentTrack<String>(
          values: const ['Light', 'Dark'],
          selected: 'Light',
          labelFor: (value) => value,
          onSelected: (_) {},
        ),
      ),
    );
    final track = find.byType(SegmentTrack<String>);
    final ink = find.descendant(of: track, matching: find.byType(InkWell));
    // InkWell paints on the nearest Material. It has to sit inside the track,
    // past the thumb, or both opaque fills cover the ripple and focus.
    final ground = find.ancestor(
      of: ink.first,
      matching: find.byType(Material),
    );
    final nearest = tester.widgetList<Material>(ground).first;
    expect(nearest.type, MaterialType.transparency);
    final groundFinder = find.byWidget(nearest);
    expect(find.descendant(of: track, matching: groundFinder), findsOneWidget);
    expect(
      find.descendant(
        of: groundFinder,
        matching: find.byKey(const ValueKey('segment-thumb')),
      ),
      findsNothing,
    );
  });
}
