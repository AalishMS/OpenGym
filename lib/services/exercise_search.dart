import 'dart:math' as math;

/// How exercise search reads a name. It only ever finds candidates to choose
/// from: which exercise a name *is* stays with `ExerciseCatalog.normalize`,
/// which guesses nothing.
abstract final class ExerciseSearch {
  static final _notWord = RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true);
  static final _apostrophe = RegExp("['’]");
  static final _pluralEs = RegExp(r'(ss|ch|sh|x|y)es$');

  /// Short and spelled-out words for the same thing.
  static const _sameWord = {
    'db': 'dumbbell',
    'bb': 'barbell',
    'one': 'single',
    '1': 'single',
    'flye': 'fly',
    'calves': 'calf',
  };

  /// The words of [text]: lower case, in the singular, however they were
  /// spaced or hyphenated.
  static List<String> words(String text) => [
    for (final word in text
        .toLowerCase()
        .replaceAll(_apostrophe, '')
        .split(_notWord))
      if (word.isNotEmpty) _sameWord[word] ?? _singular(word),
  ];

  static String _singular(String word) {
    if (word.length < 3 || !word.endsWith('s') || word.endsWith('ss')) {
      return word;
    }
    String without(int letters) => word.substring(0, word.length - letters);
    if (word.endsWith('ies')) return '${without(3)}y';
    return without(_pluralEs.hasMatch(word) ? 2 : 1);
  }

  /// Whether [label] has every word of [query] ([words]), in any order and
  /// with or without the spaces. A word may be only the start of one, as it is
  /// while it is being typed. From four letters it may be any part of one, so
  /// `lat pull down` finds `Lat Pulldown`, while `lat` doesn't find `Flat`.
  static bool matches(List<String> query, String label) {
    if (query.isEmpty) return false;
    final candidate = words(label);
    final fromEachWord = [
      for (var i = 0; i < candidate.length; i++) candidate.sublist(i).join(),
    ];
    return query.every(
      (word) => fromEachWord.any(
        (rest) => word.length < 4 ? rest.startsWith(word) : rest.contains(word),
      ),
    );
  }

  /// How alike [query] ([words]) and [label] are, from 0 to 1: the share of
  /// their words they have in common, where a misspelt word counts in part, or
  /// how alike they are written as one word.
  static double likeness(List<String> query, String label) {
    final spelled = words(label);
    final wanted = query.toSet(), candidate = spelled.toSet();
    if (wanted.isEmpty || candidate.isEmpty) return 0;
    var shared = 0.0;
    for (final word in wanted) {
      shared += candidate.map((w) => _alike(word, w)).reduce(math.max);
    }
    return math.max(
      shared / (wanted.length + candidate.length - shared),
      _alike(query.join(), spelled.join()),
    );
  }

  static double _alike(String a, String b) {
    if (a == b) return 1;
    final alike = 1 - _edits(a, b) / math.max(a.length, b.length);
    return alike < 0.7 ? 0 : alike;
  }

  /// The typing slips between [a] and [b]: a letter missing, added, wrong or
  /// swapped with its neighbour.
  static int _edits(String a, String b) {
    var before = List.filled(b.length + 1, 0);
    var last = List.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final row = List.filled(b.length + 1, i);
      for (var j = 1; j <= b.length; j++) {
        row[j] = [
          last[j] + 1,
          row[j - 1] + 1,
          last[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1),
          if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1])
            before[j - 2] + 1,
        ].reduce(math.min);
      }
      before = last;
      last = row;
    }
    return last[b.length];
  }
}
