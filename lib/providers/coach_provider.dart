import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/coach_proposal.dart';
import '../models/split.dart';
import '../services/coach/coach_applier.dart';
import '../services/coach/coach_client.dart';
import '../services/coach/coach_connection.dart';
import '../services/coach/coach_context_builder.dart';
import '../services/coach/coach_key_store.dart';
import '../services/coach/proposal_diff.dart';
import '../services/coach/proposal_selection.dart';
import '../services/coach/gemini_coach_client.dart';
import '../services/coach/proposal_validator.dart';
import '../services/hive_service.dart';
import '../services/supabase_service.dart';
import 'split_provider.dart';

enum CoachEntryRole { user, coach, failure }

enum CoachProposalStatus { pending, applied, discarded, stale }

/// A validated proposal in the chat, with the diff its card and review screen
/// show.
class CoachProposalItem {
  final ValidatedProposal proposal;
  final ProposalDiff diff;

  /// The changes the user keeps. Lives here so leaving the review screen and
  /// coming back keeps their choices.
  late final ProposalSelection selection = ProposalSelection(diff);
  CoachProposalStatus status = CoachProposalStatus.pending;

  /// Applied with some changes skipped.
  bool appliedPartly = false;

  CoachProposalItem(this.proposal) : diff = ProposalDiff.compute(proposal);

  /// The split the plans land in.
  String get splitName => proposal.newSplitName ?? proposal.snapshot.splitName;

  /// "2 plans changed, 1 added".
  String get summary {
    final parts = [
      for (final (kind, verb) in const [
        (DiffKind.changed, 'changed'),
        (DiffKind.added, 'added'),
        (DiffKind.removed, 'removed'),
      ])
        if (diff.count(kind) > 0) (diff.count(kind), verb),
    ];
    return [
      for (var index = 0; index < parts.length; index++)
        index == 0
            ? '${parts[index].$1} ${parts[index].$1 == 1 ? 'plan' : 'plans'} '
                '${parts[index].$2}'
            : '${parts[index].$1} ${parts[index].$2}',
    ].join(', ');
  }
}

/// One line of the conversation.
class CoachEntry {
  final CoachEntryRole role;

  /// The user's message, the Coach's reply, or the failure copy.
  final String text;

  /// For Coach and failure entries: the user message that asked for it, so
  /// it can be sent again.
  final String? prompt;

  /// What the model said, as sent back in later turns. Coach entries only.
  final String? output;

  /// The model suggested a plan that failed validation twice.
  final bool planUnusable;
  final CoachFailureKind? failure;
  final CoachProposalItem? proposal;

  const CoachEntry._({
    required this.role,
    required this.text,
    this.prompt,
    this.output,
    this.planUnusable = false,
    this.failure,
    this.proposal,
  });
}

typedef CoachContextSource = CoachContext Function(Split split);

/// Whether a Gemini key is saved. Unknown until the store has been read, so
/// the Coach doesn't flash its key screen at someone who already has one.
enum CoachKeyState { unknown, missing, present }

/// The Coach conversation for this app session. Never stored: not in Hive,
/// not synced, not in backups. It clears when the account changes and starts
/// over when the active split changes, because refs and proposals belong to
/// one split.
class CoachProvider with ChangeNotifier {
  /// History turns sent with each request. Every call is billed to the
  /// user's own key, so the history stays short.
  static const int maxHistoryTurns = 5;

  late final CoachKeyStore _keys;
  late final CoachClient _client;
  final SplitProvider _splits;
  final String? Function() _userIdProvider;
  final CoachContextSource _contextSource;
  final ProposalValidator _validator;
  final Future<bool> Function() _probeConnection;

  final List<CoachEntry> _entries = [];
  String? _model;
  bool _disposed = false;
  bool _sending = false;
  bool _applying = false;
  bool _connectionNotice = false;
  CoachKeyState _keyState = CoachKeyState.unknown;
  String? _splitId;
  String? _ownerId;
  bool _enabled;

  /// Bumped on every reset, so a reply to an abandoned conversation is
  /// dropped.
  int _generation = 0;

  CoachProvider({
    required SplitProvider splitProvider,
    CoachClient? client,
    CoachKeyStore? keyStore,
    String? Function()? userIdProvider,
    CoachContextSource? contextSource,
    ProposalValidator validator = const ProposalValidator(),
    Future<bool> Function()? probeConnection,
    bool enabled = true,
  }) : _enabled = enabled,
       _splits = splitProvider,
       _userIdProvider =
           userIdProvider ?? (() => SupabaseService.currentUserId),
       _contextSource = contextSource ?? _hiveContext(splitProvider),
       _validator = validator,
       _probeConnection = probeConnection ?? probeCoachConnection {
    _keys = keyStore ?? SecureCoachKeyStore(ownerId: _userIdProvider);
    _client = client ?? GeminiCoachClient(keys: _keys);
    _splitId = _splits.activeSplitId;
    _ownerId = ownerId;
    _splits.addListener(_onSplitsChanged);
  }

  static CoachContextSource _hiveContext(SplitProvider splits) =>
      (split) => const CoachContextBuilder().build(
        split: split,
        splits: splits.splits,
        plans: HiveService.getPlans(splitId: split.id),
        sessions: HiveService.getCompletedSessions(splitId: split.id),
        maxSplits: SplitProvider.maxSplits,
      );

  List<CoachEntry> get entries => List.unmodifiable(_entries);
  bool get isEmpty => _entries.isEmpty;
  bool get sending => _sending;
  bool get applying => _applying;

  /// The model that answered last, as Google named it.
  String? get model => _model;

  /// Who the Coach's key and disclosure belong to: the signed-in user, or
  /// the device when there is no account.
  String get ownerId => _userIdProvider() ?? 'device';

  /// The signed-in user, if any. The Coach itself doesn't need one.
  String? get userId => _userIdProvider();

  /// Hidden only while the user has it turned off in Settings.
  bool get available => _enabled;

  bool get enabled => _enabled;

  /// Follows the Settings toggle. Turning it off drops the conversation and
  /// any reply still on its way.
  set enabled(bool value) {
    if (value == _enabled) return;
    _enabled = value;
    if (!value) _reset();
    notifyListeners();
  }

  CoachKeyState get keyState => _keyState;

  /// Reads the key store, so the screens know whether to ask for a key. The
  /// key itself never leaves the store: only whether one exists.
  Future<void> loadKey() async {
    final owner = ownerId;
    final CoachKeyState state;
    try {
      final key = await _keys.read();
      state =
          key == null || key.isEmpty
              ? CoachKeyState.missing
              : CoachKeyState.present;
    } catch (error) {
      debugPrint('Coach key not read: ${error.runtimeType}');
      return;
    }
    if (_disposed || owner != ownerId || state == _keyState) return;
    _keyState = state;
    notifyListeners();
  }

  /// Saves a key the user pasted. Returns the line to show when [raw] can't
  /// be a key or the key couldn't be stored, and null once it is saved.
  Future<String?> saveKey(String raw) async {
    final key = CoachApiKey.normalize(raw);
    if (key == null) return CoachApiKey.errorFor(raw);
    try {
      await _keys.write(key);
    } catch (error) {
      debugPrint('Coach key not saved: ${error.runtimeType}');
      return "The key couldn't be saved on this device. Try again.";
    }
    _keyState = CoachKeyState.present;
    _dropKeyFailures();
    notifyListeners();
    return null;
  }

  /// Removes the key from this device. Returns false when storage failed.
  Future<bool> removeKey() async {
    try {
      await _keys.delete();
    } catch (error) {
      debugPrint('Coach key not removed: ${error.runtimeType}');
      return false;
    }
    _keyState = CoachKeyState.missing;
    notifyListeners();
    return true;
  }

  /// A new key answers the failures the old one caused, so each leaves the
  /// chat with the question it was the answer to, as `Try again` does.
  void _dropKeyFailures() {
    for (var index = _entries.length - 1; index >= 0; index--) {
      final entry = _entries[index];
      if (entry.role != CoachEntryRole.failure ||
          !(entry.failure?.needsKey ?? false)) {
        continue;
      }
      final question =
          index > 0 && _entries[index - 1].role == CoachEntryRole.user
              ? index - 1
              : index;
      _entries.removeRange(question, index + 1);
      index = question;
    }
  }

  /// "The Coach needs a connection" shows above the chat.
  bool get connectionNotice => _connectionNotice;

  /// Clears the conversation. Called when the signed-in account changes.
  /// The key belongs to the account, so the next one starts without it until
  /// the store says otherwise.
  void resetForAccount() {
    _ownerId = ownerId;
    _model = null;
    _keyState = CoachKeyState.unknown;
    _reset();
    loadKey();
  }

  Future<void> checkConnection() async {
    final online = await _probeConnection();
    if (online == !_connectionNotice) return;
    _connectionNotice = !online;
    notifyListeners();
  }

  /// One turn: context, request, validation, and at most one retry.
  Future<void> send(String rawText) async {
    final text = rawText.trim();
    final split = _splits.activeSplit;
    if (text.isEmpty || _sending || split == null || !available) return;
    if (ownerId != _ownerId) resetForAccount();
    if (split.id != _splitId) {
      _splitId = split.id;
      _reset();
    }

    final generation = _generation;
    final history = _history();
    _entries.add(CoachEntry._(role: CoachEntryRole.user, text: text));
    _sending = true;
    notifyListeners();

    try {
      final context = _contextSource(split);
      final request = _fitRequest(context.json, history, text);
      final first = await _client.send(request);
      if (generation != _generation) return;
      if (first is CoachFailure) return _fail(first, text);
      final answer = first as CoachAnswer;
      _model = answer.model ?? _model;

      final checked = _validator.validate(answer.output, context.snapshot);
      if (checked.isValid) return _answer(checked.reply!, answer.output, text);

      final second = await _client.send(
        CoachRequest(
          context: request.context,
          messages: request.messages,
          retry: CoachRetry(
            previousOutput: answer.output,
            errors: checked.errors,
          ),
        ),
      );
      if (generation != _generation) return;
      if (second is CoachAnswer) {
        _model = second.model ?? _model;
        final rechecked = _validator.validate(second.output, context.snapshot);
        if (rechecked.isValid) {
          return _answer(rechecked.reply!, second.output, text);
        }
        return _unusable(
          replyText(second.output) ?? replyText(answer.output),
          text,
        );
      }
      _unusable(replyText(answer.output), text);
    } catch (error) {
      if (generation != _generation) return;
      debugPrint('Coach turn failed: ${error.runtimeType}');
      _fail(const CoachFailure(CoachFailureKind.unavailable), text);
    } finally {
      if (generation == _generation) {
        _sending = false;
        notifyListeners();
      }
    }
  }

  /// Only the newest failure can be retried. Once the conversation has moved
  /// on, an older failure stays as a plain line rather than offering a stale
  /// `Try again`.
  bool canRetry(CoachEntry failure) =>
      failure.role == CoachEntryRole.failure &&
      failure.prompt != null &&
      _entries.isNotEmpty &&
      identical(_entries.last, failure);

  /// `Try again` on a failure line: the failed question and its failure leave
  /// the chat, and the question is sent again as a new turn.
  Future<void> retry(CoachEntry failure) {
    final prompt = failure.prompt;
    final index = _entries.indexOf(failure);
    if (prompt == null ||
        !canRetry(failure) ||
        _sending ||
        _splits.activeSplit == null) {
      return Future.value();
    }
    final question =
        index > 0 && _entries[index - 1].role == CoachEntryRole.user
            ? index - 1
            : index;
    _entries.removeRange(question, index + 1);
    return send(prompt);
  }

  /// Marks a proposal out of date and asks the same question again with the
  /// latest plans.
  Future<void> askAgain(CoachEntry entry) {
    entry.proposal?.status = CoachProposalStatus.stale;
    notifyListeners();
    return send(entry.prompt ?? '');
  }

  /// Marks pending proposals whose plans changed since they were made.
  /// Returns whether [entry], if given, is still current.
  bool refreshStale([CoachEntry? entry]) {
    // No account is an owner too: the device's own splits.
    final userId = _userIdProvider();
    var changed = false;
    for (final item in _entries) {
      final proposal = item.proposal;
      if (proposal == null || proposal.status != CoachProposalStatus.pending) {
        continue;
      }
      final reason = CoachApplier.staleReason(
        proposal.proposal.snapshot,
        userId: userId,
      );
      if (reason != null) {
        proposal.status = CoachProposalStatus.stale;
        changed = true;
      }
    }
    if (changed) notifyListeners();
    return entry?.proposal?.status == CoachProposalStatus.pending;
  }

  /// Writes the changes kept in [entry]'s review. Throws when the write
  /// fails; a stale proposal writes nothing and is marked out of date.
  Future<CoachApplyOutcome> apply(
    CoachEntry entry, {
    Map<String, String> startingWeekIds = const {},
  }) async {
    final item = entry.proposal!;
    final selection = item.selection;
    _applying = true;
    notifyListeners();
    try {
      final outcome = await _splits.applyCoachProposal(
        selection.resolve(),
        startingWeekIds: startingWeekIds,
      );
      item.status = switch (outcome) {
        CoachApplied() => CoachProposalStatus.applied,
        CoachApplyStale() => CoachProposalStatus.stale,
      };
      item.appliedPartly = outcome is CoachApplied && !selection.keepsAll;
      return outcome;
    } finally {
      _applying = false;
      notifyListeners();
    }
  }

  void discard(CoachEntry entry) {
    entry.proposal?.status = CoachProposalStatus.discarded;
    notifyListeners();
  }

  /// The model's `reply`, read leniently from output that failed validation.
  static String? replyText(String output) {
    final decoded = _decode(output);
    final reply = decoded is Map ? decoded['reply'] : null;
    return reply is String && reply.trim().isNotEmpty ? reply.trim() : null;
  }

  /// [output] as compact JSON for the history. The model answers with
  /// indented JSON, about three times the size, and the history is billed as
  /// input on every turn.
  static String compactOutput(String output) {
    final decoded = _decode(output);
    return decoded == null ? output : jsonEncode(decoded);
  }

  static Object? _decode(String output) {
    var text = output.trim();
    final fence = RegExp(r'^```(?:json)?\s*([\s\S]*?)\s*```$').firstMatch(text);
    if (fence != null) text = fence.group(1)!;
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  void _onSplitsChanged() {
    final active = _splits.activeSplitId;
    if (active != _splitId) {
      _splitId = active;
      _reset();
      return;
    }
    refreshStale();
  }

  void _reset() {
    _generation++;
    final hadState = _entries.isNotEmpty || _sending || _applying;
    _entries.clear();
    _sending = false;
    _applying = false;
    if (hadState) notifyListeners();
  }

  /// Completed turns, oldest first, as user/assistant pairs. Failed turns
  /// are left out so the roles keep alternating.
  List<(String, String)> _history() {
    final turns = <(String, String)>[];
    for (var index = 1; index < _entries.length; index++) {
      final answer = _entries[index];
      final question = _entries[index - 1];
      if (answer.role == CoachEntryRole.coach &&
          question.role == CoachEntryRole.user &&
          answer.output != null) {
        turns.add((question.text, answer.output!));
      }
    }
    return turns.length > maxHistoryTurns
        ? turns.sublist(turns.length - maxHistoryTurns)
        : turns;
  }

  /// The request with as much history as fits the size cap.
  CoachRequest _fitRequest(
    Map<String, dynamic> context,
    List<(String, String)> history,
    String text,
  ) {
    var turns = history;
    while (true) {
      final request = CoachRequest(
        context: context,
        messages: [
          for (final (question, answer) in turns) ...[
            CoachMessage.user(question),
            CoachMessage.assistant(answer),
          ],
          CoachMessage.user(text),
        ],
      );
      if (turns.isEmpty ||
          utf8.encode(jsonEncode(request.toJson())).length <=
              kCoachMaxBodyBytes) {
        return request;
      }
      turns = turns.sublist(1);
    }
  }

  void _answer(CoachReply reply, String output, String prompt) {
    _connectionNotice = false;
    final proposal = reply.proposal;
    _entries.add(
      CoachEntry._(
        role: CoachEntryRole.coach,
        text: reply.reply,
        prompt: prompt,
        output: compactOutput(output),
        proposal: proposal == null ? null : CoachProposalItem(proposal),
      ),
    );
  }

  /// The second answer failed too: show what the Coach said, without a plan.
  /// Later turns see the reply alone, not the plan that couldn't be used.
  void _unusable(String? reply, String prompt) {
    _connectionNotice = false;
    final text = reply ?? '';
    _entries.add(
      CoachEntry._(
        role: CoachEntryRole.coach,
        text: text,
        prompt: prompt,
        output:
            text.isEmpty ? null : jsonEncode({'reply': text, 'proposal': null}),
        planUnusable: true,
      ),
    );
  }

  void _fail(CoachFailure failure, String prompt) {
    if (failure.kind == CoachFailureKind.noConnection) _connectionNotice = true;
    // The key was removed from under the chat, or never read: ask for one.
    if (failure.kind == CoachFailureKind.noKey) {
      _keyState = CoachKeyState.missing;
    }
    _entries.add(
      CoachEntry._(
        role: CoachEntryRole.failure,
        text: failure.kind.message,
        prompt: prompt,
        failure: failure.kind,
      ),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _splits.removeListener(_onSplitsChanged);
    super.dispose();
  }
}
