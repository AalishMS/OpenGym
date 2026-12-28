import 'coach_request.dart';

export 'coach_request.dart';

/// Why a request produced no model output. Each kind has one line of copy.
enum CoachFailureKind {
  /// The request never got a response.
  noConnection,

  /// No Gemini key is saved on this device.
  noKey,

  /// Google didn't accept the key: wrong, deleted, or restricted.
  invalidKey,

  /// 429: the key's free (or paid) limit is used up for now.
  quotaExhausted,

  /// Google refused the request itself, for a reason retrying won't change.
  badRequest,

  /// 5xx from Google on every model tried.
  unavailable,

  /// A timeout, or a 200 with no answer this build can read.
  upstream;

  String get message => switch (this) {
    noConnection =>
      'The Coach needs a connection. Your plans still work offline.',
    noKey => 'Add your Google AI Studio key to use the Coach.',
    invalidKey =>
      "Google didn't accept your key. Check it in Google AI Studio, or paste a "
          'new one.',
    quotaExhausted =>
      'Your Google AI Studio key has reached its limit for now. Free keys '
          'reset every day, so try again later.',
    badRequest => 'Google refused the request. Try a shorter message.',
    unavailable => "Google's AI service is unavailable right now. Try again.",
    upstream => "The Coach couldn't answer. Try again.",
  };

  /// A failure the user can fix by changing the key.
  bool get needsKey => this == noKey || this == invalidKey;
}

sealed class CoachClientResult {
  const CoachClientResult();
}

/// The model's raw output, still unvalidated.
class CoachAnswer extends CoachClientResult {
  final String output;

  /// The model that answered, which is the fallback after a failover.
  final String? model;

  const CoachAnswer({required this.output, this.model});
}

class CoachFailure extends CoachClientResult {
  final CoachFailureKind kind;

  const CoachFailure(this.kind);
}

/// One model call. Never throws: every outcome is a [CoachClientResult].
abstract interface class CoachClient {
  /// [onOutput] is called with everything the model has written so far, each
  /// time more arrives. It starts over, from an empty string, when another
  /// model takes the request. Completing [abort] ends the call early.
  Future<CoachClientResult> send(
    CoachRequest request, {
    void Function(String output)? onOutput,
    Future<void>? abort,
  });
}

/// A model's ID as a name: `gemini-3.5-flash-lite` is `Gemini 3.5 Flash-Lite`.
/// An ID of another shape is shown as it is.
String coachModelLabel(String id) {
  final match = RegExp(
    r'^gemini-([\d.]+)-([a-z]+(?:-[a-z]+)*)$',
  ).firstMatch(id);
  if (match == null) return id;
  final variant = [
    for (final word in match[2]!.split('-'))
      '${word[0].toUpperCase()}${word.substring(1)}',
  ].join('-');
  return 'Gemini ${match[1]} $variant';
}
