import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The expression passed as each `fontSize:` argument in [source], with line
/// comments removed: everything up to the comma or bracket that closes the
/// argument at its own depth.
List<({int line, String expression})> _fontSizeArguments(String source) {
  final code = source.replaceAll(RegExp(r'//[^\n]*'), '');
  final arguments = <({int line, String expression})>[];
  for (final match in RegExp(r'\bfontSize:').allMatches(code)) {
    var depth = 0;
    var end = match.end;
    for (; end < code.length; end++) {
      final char = code[end];
      if ('([{'.contains(char)) {
        depth++;
      } else if (')]}'.contains(char)) {
        if (depth == 0) break;
        depth--;
      } else if (char == ',' && depth == 0) {
        break;
      }
    }
    arguments.add((
      line: '\n'.allMatches(code.substring(0, match.start)).length + 1,
      expression: code.substring(match.end, end).trim(),
    ));
  }
  return arguments;
}

/// A number literal standing on its own, not part of a name like `h1`.
final _numberLiteral = RegExp(r'(?<![\w.])\d+(\.\d+)?');

/// Every `AppFontSize` step and its size, read from the scale's source so a
/// new step needs no change here.
Map<String, double> _fontSizeSteps() => {
  for (final match in RegExp(
    r'static const double (\w+) = (\d+(?:\.\d+)?);',
  ).allMatches(File('lib/theme/app_typography.dart').readAsStringSync()))
    match.group(1)!: double.parse(match.group(2)!),
};

/// Each size [expression] can take: every `AppFontSize` step it names (both
/// arms of a ternary) and every number literal in it.
List<double> _possibleSizes(String expression, Map<String, double> steps) => [
  for (final match in RegExp(r'AppFontSize\.(\w+)').allMatches(expression))
    steps[match.group(1)!]!,
  for (final match in _numberLiteral.allMatches(
    expression.replaceAll(RegExp(r'AppFontSize\.\w+'), ''),
  ))
    double.parse(match.group(0)!),
];

/// Every Dart file at or under [paths].
List<File> _dartFiles(List<String> paths) => [
  for (final path in paths)
    if (path.endsWith('.dart'))
      File(path)
    else
      ...Directory(path)
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart')),
];

/// docs/ui-rules.md's type rules, scanned in the source: they are about every
/// call site, including the next one someone adds.
void main() {
  // At readout size a tabular 1 stands apart: "153 kg" read as "1 53 kg".
  // Smaller figures sit in columns and on axes, and stay tabular.
  test('Stats, the Dashboard and the workout summary set readouts with '
      'proportional digits', () {
    final files = _dartFiles([
      'lib/widgets/statistics',
      'lib/widgets/dashboard',
      'lib/screens/workout_summary_screen.dart',
    ]);
    final steps = _fontSizeSteps();
    final offenders = <String>[];
    var headlines = 0;
    for (final file in files) {
      final source = file.readAsStringSync();
      for (final call in RegExp(
        r'AppTypography\.figures\(',
      ).allMatches(source)) {
        // The call's own arguments, up to its closing parenthesis.
        var depth = 1;
        var end = call.end;
        for (; end < source.length && depth > 0; end++) {
          if (source[end] == '(') depth++;
          if (source[end] == ')') depth--;
        }
        final arguments = source.substring(call.end, end - 1);
        for (final size in _fontSizeArguments(arguments)) {
          if (_possibleSizes(size.expression, steps).any((s) => s >= 20)) {
            offenders.add(
              '${file.path}: figures(fontSize: ${size.expression})',
            );
          }
        }
      }
      headlines += 'AppTypography.headlineFigures'.allMatches(source).length;
    }
    expect(headlines, greaterThan(8), reason: 'scan found no readouts');
    expect(
      offenders,
      isEmpty,
      reason:
          'Use AppTypography.headlineFigures for a figure of 20px or more:\n'
          '${offenders.join('\n')}',
    );
  });

  test('Stats, Settings, the Dashboard and workout dialogs never ask '
      'for monospace', () {
    final files = _dartFiles([
      'lib/widgets/statistics',
      'lib/widgets/dashboard',
      'lib/screens/stats_screen.dart',
      'lib/screens/settings_screen.dart',
      'lib/screens/dashboard_screen.dart',
      'lib/widgets/workout/workout_dialogs.dart',
    ]);
    final banned = RegExp(r'jetBrainsMono|trainingData\(');
    final offenders = <String>[];

    for (final file in files) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (banned.hasMatch(lines[i])) {
          offenders.add('${file.path}:${i + 1}: ${lines[i].trim()}');
        }
      }
    }

    expect(files.length, greaterThan(2), reason: 'scan found no Stats files');
    expect(
      offenders,
      isEmpty,
      reason:
          'Use AppTypography.figures for numbers and theme text styles '
          'for copy in Stats, Settings, the Dashboard and workout '
          'dialogs:\n'
          '${offenders.join('\n')}',
    );
  });

  test('font sizes come from AppFontSize or a text-theme role, never a '
      'number literal', () {
    final files = _dartFiles(['lib']).where(
      (f) =>
          !f.path.endsWith('.g.dart') &&
          !f.path.endsWith('app_typography.dart'),
    );
    final offenders = <String>[];
    var sizes = 0;
    for (final file in files) {
      for (final size in _fontSizeArguments(file.readAsStringSync())) {
        sizes++;
        if (_numberLiteral.hasMatch(size.expression)) {
          offenders.add(
            '${file.path}:${size.line}: fontSize: ${size.expression}',
          );
        }
      }
    }
    expect(sizes, greaterThan(50), reason: 'scan found no font sizes');
    expect(
      offenders,
      isEmpty,
      reason:
          'Take a font size from AppFontSize (lib/theme/app_typography.dart) '
          'or from a text-theme role, not a number literal:\n'
          '${offenders.join('\n')}',
    );
  });
}
