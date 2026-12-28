// The request the Coach sends to Gemini. Kept free of Flutter so
// tool/coach_eval can build requests with the same types.

import 'dart:typed_data';

/// The size the context and conversation are kept under, photos aside. A
/// proposal's history is what grows, and it is billed as input on every turn.
const int kCoachMaxBodyBytes = 60 * 1024;

/// How many times one turn may ask the app for more of the training log.
const int kCoachMaxLookupRounds = 2;

class CoachMessage {
  /// `user` or `assistant`.
  final String role;
  final String content;

  const CoachMessage.user(this.content) : role = 'user';
  const CoachMessage.assistant(this.content) : role = 'assistant';

  Map<String, dynamic> toJson() => {'role': role, 'content': content};
}

/// A photo or screenshot sent with the newest message. It goes with that turn
/// only: later turns say there was one, and it is never stored.
class CoachImage {
  final Uint8List bytes;
  final String mimeType;

  const CoachImage({required this.bytes, required this.mimeType});
}

/// What the model asked to look up, and what the phone answered.
class CoachLookupRound {
  final String previousOutput;
  final List<Map<String, dynamic>> results;

  const CoachLookupRound({required this.previousOutput, required this.results});

  Map<String, dynamic> toJson() => {
    'previousOutput': previousOutput,
    'results': results,
  };
}

/// The second attempt of a turn: the output that failed validation and the
/// errors, so the model can correct it.
class CoachRetry {
  final String previousOutput;
  final List<String> errors;

  const CoachRetry({required this.previousOutput, required this.errors});

  Map<String, dynamic> toJson() => {
    'previousOutput': previousOutput,
    'errors': errors,
  };
}

class CoachRequest {
  final Map<String, dynamic> context;

  /// Oldest first; the last one is the user's.
  final List<CoachMessage> messages;

  /// Photos with the last message.
  final List<CoachImage> images;

  /// This turn's lookups so far, oldest first.
  final List<CoachLookupRound> lookups;
  final CoachRetry? retry;

  const CoachRequest({
    required this.context,
    required this.messages,
    this.images = const [],
    this.lookups = const [],
    this.retry,
  });

  /// This request with one more lookup answered.
  CoachRequest withLookup(CoachLookupRound round) => CoachRequest(
    context: context,
    messages: messages,
    images: images,
    lookups: [...lookups, round],
  );

  CoachRequest withRetry(CoachRetry retry) => CoachRequest(
    context: context,
    messages: messages,
    images: images,
    lookups: lookups,
    retry: retry,
  );

  /// The size cap's measure, and what tests read. Photos aren't in it.
  Map<String, dynamic> toJson() => {
    'context': context,
    'messages': [for (final message in messages) message.toJson()],
    if (lookups.isNotEmpty)
      'lookups': [for (final round in lookups) round.toJson()],
    if (retry != null) 'retry': retry!.toJson(),
  };
}
