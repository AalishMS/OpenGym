// Reads an answer while it is still arriving. The model writes one JSON
// object, so what has come so far is a prefix no JSON parser accepts; this
// walks it far enough to show the reply and say what is being written.

/// What the model is writing right now.
enum CoachStage {
  /// Nothing to show yet.
  thinking,

  /// Asking the app for more of the training log.
  lookingUp,

  /// Writing the reply.
  replying,

  /// The reply is done and a plan is being written.
  planning,
}

/// The readable part of an unfinished answer.
class CoachPartial {
  final CoachStage stage;

  /// The reply so far, or empty.
  final String reply;

  const CoachPartial(this.stage, this.reply);

  static const CoachPartial none = CoachPartial(CoachStage.thinking, '');

  /// Never throws: text this can't follow reads as nothing yet.
  factory CoachPartial.parse(String output) {
    final start = output.indexOf('{');
    if (start < 0) return none;
    final scanner = _Scanner(output, start + 1);
    var stage = CoachStage.thinking;
    var reply = '';
    while (true) {
      final key = scanner.key();
      if (key == null) break;
      if (key == 'reply' && scanner.at('"')) {
        reply = scanner.string();
        if (reply.trim().isNotEmpty) stage = CoachStage.replying;
        if (scanner.done) break;
        continue;
      }
      if (key == 'proposal' && scanner.at('{')) stage = CoachStage.planning;
      final from = scanner.position;
      scanner.skipValue();
      // `[` alone is an empty list that hasn't closed yet; an entry inside it
      // is a real lookup.
      if (key == 'lookups' &&
          output.substring(from, scanner.position).contains('{')) {
        stage = CoachStage.lookingUp;
      }
      if (scanner.done) break;
    }
    return CoachPartial(stage, reply);
  }
}

class _Scanner {
  final String text;
  int position;

  _Scanner(this.text, this.position);

  bool get done => position >= text.length;

  static bool _isBlank(int unit) =>
      unit == 0x20 || unit == 0x0A || unit == 0x0D || unit == 0x09;

  void _blanks() {
    while (!done && _isBlank(text.codeUnitAt(position))) {
      position++;
    }
  }

  bool at(String character) {
    _blanks();
    return !done && text[position] == character;
  }

  /// The next key of the object, with its colon passed, or null at the end of
  /// what has arrived (or of the object).
  String? key() {
    if (at(',')) position++;
    if (!at('"')) return null;
    final name = string();
    if (!at(':')) return null;
    position++;
    _blanks();
    return done ? null : name;
  }

  /// The string starting here, decoded as far as it has arrived.
  String string() {
    position++;
    final buffer = StringBuffer();
    while (!done) {
      final character = text[position];
      if (character == '"') {
        position++;
        return buffer.toString();
      }
      if (character != r'\') {
        buffer.write(character);
        position++;
        continue;
      }
      if (position + 1 >= text.length) break;
      final escaped = text[position + 1];
      if (escaped == 'u') {
        final end = position + 6;
        if (end > text.length) break;
        final unit = int.tryParse(text.substring(position + 2, end), radix: 16);
        if (unit != null) buffer.writeCharCode(unit);
        position = end;
        continue;
      }
      buffer.write(switch (escaped) {
        'n' => '\n',
        't' => '\t',
        'r' => '',
        'b' || 'f' => '',
        _ => escaped,
      });
      position += 2;
    }
    position = text.length;
    return buffer.toString();
  }

  void skipValue() {
    _blanks();
    var depth = 0;
    while (!done) {
      switch (text[position]) {
        case '"':
          string();
          if (depth == 0) return;
          continue;
        case '{' || '[':
          depth++;
        case '}' || ']':
          if (depth == 0) return;
          depth--;
          if (depth == 0) {
            position++;
            return;
          }
        case ',':
          if (depth == 0) return;
      }
      position++;
    }
  }
}
