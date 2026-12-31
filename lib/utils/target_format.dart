/// How written training targets read on screen.
///
/// Presets, backups and the Coach keep them as plain text (`3 x 8-12`,
/// `RIR 2`, `2-3 min`). That text is stored and sent as it is; only what the
/// lifter sees goes through here.
library;

final RegExp _times = RegExp(r'(\d)\s*x\s*(?=\d)');
final RegExp _range = RegExp(r'(\d)\s*-\s*(?=\d)');

/// `3 x 8-12` in the app's own signs: `3 × 8–12`. Only a sign between two
/// numbers changes, so a hyphen inside a word stays one.
String formatWrittenTarget(String text) => text
    .replaceAllMapped(_times, (m) => '${m[1]} × ')
    .replaceAllMapped(_range, (m) => '${m[1]}–');

/// `RIR 2`, a range (`RIR 1-2`), or one for each set (`RIR 3 / 2-3 / 2`).
final RegExp _inReserve = RegExp(
  r'^RIR\s+(\d(?:\s*[-–]\s*\d)?(?:\s*/\s*\d(?:\s*[-–]\s*\d)?)*)$',
  caseSensitive: false,
);
final RegExp _reserve = RegExp(r'(\d)(?:\s*[-–]\s*(\d))?');

/// Effort in the unit the set table logs: `RIR 1-2` reads `RPE 8–9`. Anything
/// but reps in reserve stays as written.
String formatWrittenEffort(String text) {
  final match = _inReserve.firstMatch(text);
  if (match == null) return formatWrittenTarget(text);
  final rpe = match[1]!.replaceAllMapped(_reserve, (m) {
    final hardest = 10 - int.parse(m[1]!);
    final easiest = m[2] == null ? null : 10 - int.parse(m[2]!);
    return easiest == null ? '$hardest' : '$easiest–$hardest';
  });
  return 'RPE $rpe';
}

final RegExp _none = RegExp(r'^none\b', caseSensitive: false);

/// Rest as a phrase: `Rest 2–3 min`, or `No rest, superset` where the program
/// writes `None, superset`.
String formatWrittenRest(String text) =>
    _none.hasMatch(text)
        ? text.replaceFirst(_none, 'No rest')
        : 'Rest ${formatWrittenTarget(text)}';
