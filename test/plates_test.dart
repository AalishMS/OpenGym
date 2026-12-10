import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/services/plate_preferences.dart';
import 'package:gymapp/utils/plates.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('plateLoad', () {
    test('loads the heaviest plates first', () {
      final load = plateLoad(75, bar: 20, unit: 'kg');
      expect(load.perSide, [25, 2.5]);
      expect(load.loaded, 75);
      expect(load.exact, isTrue);
      expect(load.sideWeight, 27.5);
    });

    test('repeats a plate and reaches the smallest pair', () {
      final load = plateLoad(182.5, bar: 20, unit: 'kg');
      expect(load.perSide, [25, 25, 25, 5, 1.25]);
      expect(load.exact, isTrue);
      expect(load.grouped, [(25.0, 3), (5.0, 1), (1.25, 1)]);
    });

    test('pounds use pound plates and bars', () {
      final load = plateLoad(225, bar: 45, unit: 'lbs');
      expect(load.perSide, [45, 45]);
      expect(load.exact, isTrue);
      expect(plateLoad(185, bar: 45, unit: 'lbs').perSide, [45, 25]);
    });

    test('a weight between plate pairs shows the closest lighter load', () {
      final load = plateLoad(76, bar: 20, unit: 'kg');
      expect(load.perSide, [25, 2.5]);
      expect(load.loaded, 75);
      expect(load.exact, isFalse);
      expect(load.belowBar, isFalse);
    });

    test('the bar alone needs no plates', () {
      final load = plateLoad(20, bar: 20, unit: 'kg');
      expect(load.perSide, isEmpty);
      expect(load.exact, isTrue);
    });

    test('a weight under the bar is flagged, with nothing loaded', () {
      final load = plateLoad(10, bar: 20, unit: 'kg');
      expect(load.perSide, isEmpty);
      expect(load.belowBar, isTrue);
      expect(load.exact, isFalse);
      expect(load.loaded, 20);
    });

    test('no bar splits the whole weight across two sides', () {
      final load = plateLoad(100, bar: 0, unit: 'kg');
      expect(load.perSide, [25, 25]);
      expect(load.exact, isTrue);
    });

    test('every loadable weight comes out exact', () {
      for (final unit in ['kg', 'lbs']) {
        final step = 2 * platesFor(unit).last;
        for (final bar in barsFor(unit)) {
          for (var weight = bar; weight <= 400; weight += step) {
            final load = plateLoad(weight, bar: bar, unit: unit);
            expect(load.exact, isTrue, reason: '$weight $unit on $bar');
            expect(
              bar + 2 * load.perSide.fold<double>(0, (a, b) => a + b),
              weight,
            );
          }
        }
      }
    });

    test('a stored weight targets the figure the set table shows', () {
      // 102.0583 kg is 225 lbs.
      expect(shownLoadTarget(102.0582832, 'lbs'), 225);
      expect(shownLoadTarget(75, 'kg'), 75);
    });
  });

  group('nextPlateLoad', () {
    test('steps by the smallest pair', () {
      expect(nextPlateLoad(75, bar: 20, unit: 'kg', up: true), 77.5);
      expect(nextPlateLoad(75, bar: 20, unit: 'kg', up: false), 72.5);
      expect(nextPlateLoad(225, bar: 45, unit: 'lbs', up: true), 230);
    });

    test('snaps a weight that cannot be loaded to its neighbours', () {
      expect(nextPlateLoad(76, bar: 20, unit: 'kg', up: true), 77.5);
      expect(nextPlateLoad(76, bar: 20, unit: 'kg', up: false), 75);
    });

    test('stops at the bar and at the ceiling', () {
      expect(nextPlateLoad(20, bar: 20, unit: 'kg', up: false), isNull);
      expect(nextPlateLoad(22.5, bar: 20, unit: 'kg', up: false), 20);
      expect(nextPlateLoad(10, bar: 20, unit: 'kg', up: true), 20);
      expect(nextPlateLoad(10, bar: 20, unit: 'kg', up: false), isNull);
      expect(nextPlateLoad(997.5, bar: 20, unit: 'kg', up: true), isNull);
    });
  });

  group('PlatePreferences', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('an exercise starts on the standard bar of its unit', () async {
      expect(await PlatePreferences.barFor('builtin:bench-press', 'kg'), 20);
      expect(await PlatePreferences.barFor('builtin:bench-press', 'lbs'), 45);
    });

    test('remembers a bar per exercise and per unit', () async {
      await PlatePreferences.setBar('builtin:barbell-curl', 'kg', 10);
      await PlatePreferences.setBar('builtin:leg-press', 'kg', 0);
      expect(await PlatePreferences.barFor('builtin:barbell-curl', 'kg'), 10);
      expect(await PlatePreferences.barFor('builtin:leg-press', 'kg'), 0);
      expect(await PlatePreferences.barFor('builtin:bench-press', 'kg'), 20);
      expect(await PlatePreferences.barFor('builtin:barbell-curl', 'lbs'), 45);
    });

    test('choosing the standard bar again clears the entry', () async {
      await PlatePreferences.setBar('builtin:barbell-curl', 'kg', 10);
      await PlatePreferences.setBar('builtin:barbell-curl', 'kg', 20);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PlatePreferences.barsKey), '{}');
    });

    test(
      'unreadable or foreign values fall back to the standard bar',
      () async {
        SharedPreferences.setMockInitialValues({
          PlatePreferences.barsKey: 'not json',
        });
        expect(await PlatePreferences.barFor('a', 'kg'), 20);
        SharedPreferences.setMockInitialValues({
          PlatePreferences.barsKey: '{"kg|a": 17}',
        });
        expect(await PlatePreferences.barFor('a', 'kg'), 20);
      },
    );
  });
}
