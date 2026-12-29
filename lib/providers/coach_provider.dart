import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../models/coach_chat.dart';
import '../models/coach_profile.dart';
import '../models/coach_proposal.dart';
import '../models/split.dart';
import '../services/block_program.dart';
import '../services/coach/coach_applier.dart';
import '../services/coach/coach_client.dart';
import '../services/coach/coach_connection.dart';
import '../services/coach/coach_context_builder.dart';
import '../services/coach/coach_entry.dart';
import '../services/coach/coach_insights.dart';
import '../services/coach/coach_key_store.dart';
import '../services/coach/coach_memory.dart';
import '../services/coach/coach_partial.dart';
import '../services/coach/coach_training_log.dart';
import '../services/coach/gemini_coach_client.dart';
import '../services/coach/proposal_validator.dart';
import '../services/hive_service.dart';
import '../services/supabase_service.dart';
import '../utils/weight_units.dart';
import 'split_provider.dart';

export '../services/coach/coach_entry.dart';
export '../services/coach/coach_partial.dart' show CoachStage;

typedef CoachContextSource = CoachContext Function(Split split);

/// Whether a Gemini key is saved. Unknown until the store has been read, so
/// the Coach doesn't flash its key screen at someone who already has one.
enum CoachKeyState { unknown, missing, present }

/// How far along the answer on its way is.
class CoachProgress {
  final CoachStage stage;

  /// The reply so far.
  final String draft;

  /// What is being looked up, for [CoachStage.lookingUp]: `Checking your
  /// Bench Press history`.
  final String? lookingUp;

  const CoachProgress(this.stage, {this.draft = '', this.lookingUp});

  static const CoachProgress start = CoachProgress(CoachStage.thinking);

  @override
  bool operator ==(Object other) =>
      other is CoachProgress &&
      other.stage == stage &&
      other.draft == draft &&
      other.lookingUp == lookingUp;

  @override
  int get hashCode => Object.hash(stage, draft, lookingUp);
}

/// The Coach conversation. Kept on this device through [CoachMemory], and
/// never synced or backed up. It clears when the account changes and starts
/// over when the active split changes, because refs and proposals belong to
/// one split.
class CoachProvider with ChangeNotifier {
  /// History turns sent with each request. Every call is billed to the
  /// user's own key, so the history stays short.
  static const int maxHistoryTurns = 6;

  /// Lines kept of a long chat.
  static const int maxSavedEntries = 60;

  static const Uuid _uuid = Uuid();

  late final CoachKeyStore _keys;
  late final CoachClient _client;
  final SplitProvider _splits;
  final String? Function() _userIdProvider;
  late final CoachContextSource _contextSource;
  final CoachMemory _memory;
  final ProposalValidator _validator;
  final Future<bool> Function() _probeConnection;

  /// The answer on its way, apart from the provider's own notifications: it
  /// changes many times a second, and only the row that shows it rebuilds.
  final ValueNotifier<CoachProgress> progress = ValueNotifier(
    CoachProgress.start,
  );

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
  String _weightUnit = kWeightUnitKg;

  CoachProfile _profile = CoachProfile.empty;
  List<CoachChat> _chats = const [];

  /// Whether [_profile] starts from the stored one. Until it does, it holds
  /// only what was added since, and saving it would replace what is stored.
  bool _profileRead = false;

  /// Loads the profile and chats once for each owner and split.
  Future<void>? _loading;

  /// Bumped when a load is given up, so what it still reads is dropped.
  int _memoryGeneration = 0;

  /// The conversation on screen, once it has something to keep.
  String? _chatId;
  List<CoachInsight>? _insights;

  /// A question that waits for a key.
  String? _queued;
  Completer<void>? _abort;

  /// Bumped on every reset, so a reply to an abandoned conversation is
  /// dropped.
  int _generation = 0;

  CoachProvider({
    required SplitProvider splitProvider,
    CoachClient? client,
    CoachKeyStore? keyStore,
    CoachMemory? memory,
    String? Function()? userIdProvider,
    CoachContextSource? contextSource,
    this._validator = const ProposalValidator(),
    Future<bool> Function()? probeConnection,
    this._enabled = true,
  }) : _splits = splitProvider,
       _userIdProvider =
           userIdProvider ?? (() => SupabaseService.currentUserId),
       _memory = memory ?? SessionCoachMemory(),
       _probeConnection = probeConnection ?? probeCoachConnection {
    _keys = keyStore ?? SecureCoachKeyStore(ownerId: _userIdProvider);
    _client = client ?? GeminiCoachClient(keys: _keys);
    _contextSource = contextSource ?? _hiveContext;
    _splitId = _splits.activeSplitId;
    _ownerId = ownerId;
    _splits.addListener(_onSplitsChanged);
  }

  CoachContext _hiveContext(Split split) => const CoachContextBuilder().build(
    split: split,
    splits: _splits.splits,
    plans: HiveService.getPlans(splitId: split.id),
    sessions: HiveService.getCompletedSessions(splitId: split.id),
    maxSplits: SplitProvider.maxSplits,
    weightUnit: _weightUnit,
    profile: _profile,
    blocks: _blockPlaces(split.id),
    liveWorkout: HiveService.liveSessionIndex().underway,
  );

  /// Where each plan is in its block, by plan ID.
  static Map<String, CoachBlockPlace> _blockPlaces(String splitId) {
    final places = <String, CoachBlockPlace>{};
    for (final plan in HiveService.getPlans(splitId: splitId)) {
      final progress = HiveService.progressForPlan(splitId, plan.id!);
      final week =
          progress == null
              ? null
              : HiveService.getTrainingWeekById(progress.activeWeekId);
      final block =
          week == null ? null : HiveService.getTrainingBlockById(week.blockId);
      if (week == null || block == null || block.deletedAt != null) continue;
      places[plan.id!] = CoachBlockPlace(
        block: block.name,
        week: week.number,
        weeks:
            block.plannedWeeks ??
            HiveService.weeksForBlock(splitId, block.id).length,
        program: [
          for (final week in BlockProgram.of(plan, block.id).weeks)
            week.describe(),
        ],
      );
    }
    return places;
  }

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

  /// The unit the user lifts in, which the Coach reads and answers in.
  String get weightUnit => _weightUnit;

  set weightUnit(String value) {
    final unit = normalizeWeightUnit(value);
    if (unit == _weightUnit) return;
    _weightUnit = unit;
    _insights = null;
  }

  /// What the user told the Coach about themselves.
  CoachProfile get profile => _profile;

  /// Earlier chats about the active split, newest first, without the one on
  /// screen.
  List<CoachChat> get chats => [
    for (final chat in _chats)
      if (chat.id != _chatId) chat,
  ];

  /// What in the log is worth asking about. Read from history the first time
  /// it is asked for, then kept until something changes.
  List<CoachInsight> get insights => _insights ??= _findInsights();

  List<CoachInsight> _findInsights() {
    final split = _splits.activeSplit;
    if (split == null) return const [];
    try {
      return CoachInsights.of(_contextSource(split));
    } catch (error) {
      debugPrint('Coach insights not read: ${error.runtimeType}');
      return const [];
    }
  }

  /// Called each time the Coach opens: its key, what it remembers, and
  /// whatever the log says today.
  void open() {
    _insights = null;
    loadKey();
    unawaited(loadMemory());
    refreshStale();
    checkConnection();
  }

  /// The profile and chats of this owner and split. A store that can't be
  /// read leaves the Coach without them rather than unusable, and is tried
  /// again the next time they are wanted.
  Future<void> loadMemory() => _loading ??= () async {
    final generation = _memoryGeneration;
    final owner = ownerId;
    final split = _splits.activeSplitId;
    bool left() =>
        _disposed ||
        generation != _memoryGeneration ||
        owner != ownerId ||
        split != _splits.activeSplitId;
    try {
      if (!_profileRead) {
        final stored = await _memory.profile(owner);
        if (left()) return;
        _profile = _addedTo(stored, _profile);
        _profileRead = true;
      }
      final chats =
          split == null
              ? const <CoachChat>[]
              : await _memory.chats(owner, split);
      if (left()) return;
      _chats = chats;
      notifyListeners();
    } catch (error) {
      debugPrint('Coach memory not read: ${error.runtimeType}');
      if (generation == _memoryGeneration) _loading = null;
    }
  }();

  /// [stored] with what was filled in before it could be read.
  static CoachProfile _addedTo(CoachProfile stored, CoachProfile added) =>
      stored
          .copyWith(
            goal: added.goal ?? stored.goal,
            level: added.level ?? stored.level,
            days: added.days ?? stored.days,
            minutes: added.minutes ?? stored.minutes,
            equipment: added.equipment ?? stored.equipment,
            limits: added.limits ?? stored.limits,
          )
          .remembering(added.notes);

  void _dropMemoryLoad() {
    _memoryGeneration++;
    _loading = null;
  }

  /// Has the profile and chats read again when they are next wanted. Called
  /// once the owner's data is ready on this device: signing in from local-only
  /// use brings them along, and anything read before that missed them.
  void rereadMemory() {
    _dropMemoryLoad();
    _profile = CoachProfile.empty;
    _profileRead = false;
    _chats = const [];
  }

  /// Saves what the user wrote about themselves. Returns false when it could
  /// not be stored, which includes a stored profile that can't be read: it may
  /// hold more than [profile] does.
  Future<bool> saveProfile(CoachProfile profile) async {
    final owner = ownerId;
    _profile = profile;
    notifyListeners();
    if (!_profileRead) {
      await loadMemory();
      if (!_profileRead || owner != ownerId) return false;
    }
    try {
      await _memory.saveProfile(owner, _profile);
      return true;
    } catch (error) {
      debugPrint('Coach profile not saved: ${error.runtimeType}');
      return false;
    }
  }

  /// Takes back what [entry] added to the profile.
  Future<void> forget(CoachEntry entry) async {
    entry.forgotten = true;
    await loadMemory();
    await saveProfile(_profile.forgetting(entry.remembered));
    _saveChat();
  }

  /// Leaves the conversation for a new one. What was said stays in [chats].
  void newChat() {
    _reset();
    notifyListeners();
  }

  /// Opens an earlier chat where it was left. A proposal still waiting in it
  /// can be applied only if the plans haven't changed since.
  void openChat(CoachChat chat) {
    final split = _splits.activeSplit;
    if (split == null || split.id != chat.splitId || _applying) return;
    _reset();
    CoachContext? context;
    try {
      context = _contextSource(split);
    } catch (error) {
      debugPrint('Coach chat opened without the log: ${error.runtimeType}');
    }
    _chatId = chat.id;
    _entries.addAll([
      for (final entry in chat.entries)
        ?CoachEntry.fromJson(
          entry,
          snapshot: context?.snapshot,
          rebuild: (output, snapshot) => _validator
              .validate(output, snapshot, allowLookups: false)
              .reply
              ?.proposal,
          charts: (refs) => _chartsFor(refs, context?.log),
        ),
    ]);
    notifyListeners();
  }

  Future<void> deleteChat(CoachChat chat) async {
    _chats = [
      for (final other in _chats)
        if (other.id != chat.id) other,
    ];
    if (chat.id == _chatId) _reset();
    notifyListeners();
    try {
      await _memory.deleteChat(ownerId, chat.id);
    } catch (error) {
      debugPrint('Coach chat not deleted: ${error.runtimeType}');
    }
  }

  /// Every chat about every split, the one on screen included.
  Future<void> deleteAllChats() async {
    _chats = const [];
    _reset();
    notifyListeners();
    try {
      await _memory.deleteChats(ownerId);
    } catch (error) {
      debugPrint('Coach chats not deleted: ${error.runtimeType}');
    }
  }

  /// Keeps the conversation as it is now, in the background. [entries] is a
  /// conversation that has since left the screen.
  void _saveChat({String? id, String? splitId, List<CoachEntry>? entries}) {
    final lines = entries ?? _entries;
    final split = splitId ?? _splitId;
    final question =
        lines.where((entry) => entry.role == CoachEntryRole.user).firstOrNull;
    // Nothing to keep until the Coach has said something.
    if (split == null ||
        question == null ||
        !lines.any((entry) => entry.role == CoachEntryRole.coach)) {
      return;
    }
    final chat = CoachChat(
      id: id ?? (_chatId ??= _uuid.v4()),
      splitId: split,
      title: CoachProfile.clean(question.text, 80) ?? 'Chat',
      updatedAt: DateTime.now(),
      entries: [
        for (final entry in lines.skip(
          lines.length > maxSavedEntries ? lines.length - maxSavedEntries : 0,
        ))
          entry.toJson(),
      ],
    );
    if (split == _splits.activeSplitId) {
      _chats = [
        chat,
        for (final other in _chats)
          if (other.id != chat.id) other,
      ];
    }
    unawaited(
      _memory
          .saveChat(ownerId, chat)
          .catchError(
            (Object error) =>
                debugPrint('Coach chat not saved: ${error.runtimeType}'),
          ),
    );
  }

  List<CoachChart> _chartsFor(
    List<CoachChartRef> refs,
    CoachTrainingLog? log,
  ) => [
    for (final ref in refs)
      if (log?.progress(ref) case final progress?)
        CoachChart(
          CoachChartRef(log!.trainedName(ref.exercise)!, ref.metric),
          progress,
        ),
  ];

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
  /// be a key or the key couldn't be stored, and null once it is saved. A
  /// question that was waiting for a key, or that the old one failed, is asked
  /// with the new one.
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
    // Read before the failures go: the question the old key left unanswered.
    final unanswered = switch (_entries.lastOrNull) {
      final CoachEntry last
          when (last.failure?.needsKey ?? false) && !_sending =>
        last,
      _ => null,
    };
    final photos =
        unanswered != null && _entries.length > 1
            ? _entries[_entries.length - 2].images
            : const <CoachImage>[];
    _dropKeyFailures();
    notifyListeners();
    final question = _queued ?? unanswered?.prompt;
    final images = _queued == null ? photos : const <CoachImage>[];
    _queued = null;
    if (question != null) unawaited(send(question, images: images));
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
  /// the store says otherwise. Its profile and chats are read when they are
  /// next wanted, because signing in may still be moving them.
  void resetForAccount() {
    _ownerId = ownerId;
    _model = null;
    _keyState = CoachKeyState.unknown;
    rereadMemory();
    _queued = null;
    _reset();
    loadKey();
  }

  Future<void> checkConnection() async {
    final online = await _probeConnection();
    if (online == !_connectionNotice) return;
    _connectionNotice = !online;
    notifyListeners();
  }

  /// Asks [prompt] from another screen, in a chat of its own. Without a key it
  /// waits for one, so the question isn't lost to the key screen.
  Future<void> ask(String prompt) async {
    if (_sending || _applying) return;
    if (_keyState != CoachKeyState.present) await loadKey();
    if (_sending || _applying || _disposed) return;
    if (_entries.isNotEmpty) newChat();
    if (_keyState == CoachKeyState.missing) {
      _queued = prompt;
      return;
    }
    return send(prompt);
  }

  /// One turn: the context, then as many calls as the answer takes. The model
  /// may look things up in the log first, [kCoachMaxLookupRounds] times at
  /// most, and an answer that can't be used is sent back once.
  Future<void> send(
    String rawText, {
    List<CoachImage> images = const [],
  }) async {
    final text = rawText.trim();
    final split = _splits.activeSplit;
    if (text.isEmpty || _sending || split == null || !available) return;
    if (ownerId != _ownerId) resetForAccount();
    if (split.id != _splitId) {
      _splitId = split.id;
      _dropMemoryLoad();
      _reset();
    }

    final generation = _generation;
    _entries.add(
      CoachEntry(role: CoachEntryRole.user, text: text, images: images),
    );
    _sending = true;
    _queued = null;
    progress.value = CoachProgress.start;
    final abort = _abort = Completer<void>();
    notifyListeners();
    bool left() => _disposed || generation != _generation;

    try {
      await loadMemory();
      if (left()) return;
      final context = _contextSource(split);
      // The unit this answer is written in, whatever is picked meanwhile.
      final unit = context.snapshot.weightUnit;
      var request = _fitRequest(context.json, _history(unit), text, images);
      // What the first of two unusable answers said.
      String? rejected;
      while (true) {
        final result = await _client.send(
          request,
          onOutput: (output) {
            if (!left()) _follow(output, correcting: rejected != null);
          },
          abort: abort.future,
        );
        if (left()) return;
        if (result is! CoachAnswer) {
          return rejected == null
              ? _fail(result as CoachFailure, text)
              : _unusable(replyText(rejected), text, unit);
        }
        _model = result.model ?? _model;

        final checked = _validator.validate(
          result.output,
          context.snapshot,
          allowLookups:
              rejected == null &&
              request.lookups.length < kCoachMaxLookupRounds &&
              context.log != null,
        );
        final reply = checked.reply;
        if (reply == null) {
          if (rejected != null) {
            return _unusable(
              replyText(result.output) ?? replyText(rejected),
              text,
              unit,
            );
          }
          rejected = result.output;
          request = request.withRetry(
            CoachRetry(
              previousOutput: result.output,
              errors: checked.errors,
            ),
          );
          continue;
        }
        if (reply.lookups.isEmpty) {
          return _answer(reply, result.output, text, unit, context.log);
        }
        progress.value = CoachProgress(
          CoachStage.lookingUp,
          lookingUp: _lookupLabel(reply.lookups, context.log!),
        );
        request = request.withLookup(
          CoachLookupRound(
            previousOutput: compactOutput(result.output),
            results: [
              for (final lookup in reply.lookups) context.log!.answer(lookup),
            ],
          ),
        );
      }
    } catch (error) {
      if (left()) return;
      debugPrint('Coach turn failed: ${error.runtimeType}');
      _fail(const CoachFailure(CoachFailureKind.unavailable), text);
    } finally {
      if (!left()) {
        _sending = false;
        _abort = null;
        notifyListeners();
      }
    }
  }

  /// Shows the answer as it is written. An answer being corrected keeps the
  /// reply already read on screen, so it isn't typed out twice.
  void _follow(String output, {required bool correcting}) {
    final partial = CoachPartial.parse(output);
    final shown = progress.value;
    if (correcting) {
      progress.value = CoachProgress(CoachStage.planning, draft: shown.draft);
      return;
    }
    // Between a lookup and the answer it leads to, the last line stands.
    if (partial.stage == CoachStage.thinking &&
        shown.stage == CoachStage.lookingUp) {
      return;
    }
    progress.value = CoachProgress(
      partial.stage,
      draft: partial.reply,
      lookingUp:
          partial.stage == CoachStage.lookingUp ? shown.lookingUp : null,
    );
  }

  static String _lookupLabel(List<CoachLookup> lookups, CoachTrainingLog log) {
    final lookup = lookups.first;
    return switch (lookup.kind) {
      CoachLookupKind.exerciseHistory =>
        'Checking your '
            '${log.trainedName(lookup.exercise!) ?? lookup.exercise!} history',
      CoachLookupKind.workouts => 'Looking through your workouts',
      CoachLookupKind.records => 'Checking your records',
      CoachLookupKind.volume => 'Adding up your weekly sets',
    };
  }

  /// Stops the answer on its way and takes its question back out of the chat.
  /// Returns the question, so it can be edited and sent again.
  CoachEntry? stop() {
    if (!_sending) return null;
    final question = _entries.last;
    _generation++;
    _abort?.complete();
    _abort = null;
    _sending = false;
    _entries.removeLast();
    notifyListeners();
    return question;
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
    final images = _entries[question].images;
    _entries.removeRange(question, index + 1);
    return send(prompt, images: images);
  }

  /// Marks a proposal out of date and asks the same question again with the
  /// latest plans.
  Future<void> askAgain(CoachEntry entry) {
    entry.proposal?.status = CoachProposalStatus.stale;
    notifyListeners();
    final index = _entries.indexOf(entry);
    return send(
      entry.prompt ?? '',
      images: index > 0 ? _entries[index - 1].images : const [],
    );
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
    // A new split becomes the active one, which starts the conversation over
    // before this returns: the chat it came from is saved as it was.
    final (chatId, splitId) = (_chatId, _splitId);
    final entries = [..._entries];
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
      _insights = null;
      _saveChat(id: chatId, splitId: splitId, entries: entries);
      return outcome;
    } finally {
      _applying = false;
      notifyListeners();
    }
  }

  void discard(CoachEntry entry) {
    entry.proposal?.status = CoachProposalStatus.discarded;
    _saveChat();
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
      _chats = const [];
      _dropMemoryLoad();
      _reset();
      unawaited(loadMemory());
      return;
    }
    _insights = null;
    refreshStale();
  }

  void _reset() {
    _generation++;
    final hadState = _entries.isNotEmpty || _sending || _applying;
    _abort?.complete();
    _abort = null;
    _chatId = null;
    _insights = null;
    _entries.clear();
    _sending = false;
    _applying = false;
    if (hadState) notifyListeners();
  }

  /// Completed turns, oldest first, as user/assistant pairs. Failed turns
  /// are left out so the roles keep alternating, and so are turns answered in
  /// another unit than [unit]: beside today's context, their figures would
  /// read as other weights.
  List<_Turn> _history(String unit) {
    final turns = <_Turn>[];
    for (var index = 1; index < _entries.length; index++) {
      final answer = _entries[index];
      final question = _entries[index - 1];
      if (answer.role == CoachEntryRole.coach &&
          question.role == CoachEntryRole.user &&
          answer.output != null &&
          answer.weightUnit == unit) {
        turns.add(
          _Turn(
            question.imageCount == 0
                ? question.text
                : '${question.text}\n[App: with ${question.imageCount} '
                      '${question.imageCount == 1 ? 'photo' : 'photos'}, not '
                      'attached again.]',
            answer.output!,
            answer.proposal?.status,
          ),
        );
      }
    }
    return turns.length > maxHistoryTurns
        ? turns.sublist(turns.length - maxHistoryTurns)
        : turns;
  }

  /// What became of a proposal, told with the message after it. The plans in
  /// the context include it only once it is applied, so without this "make it
  /// four sets" would drop everything it changed.
  static String? _proposalNote(CoachProposalStatus? status) => switch (status) {
    null => null,
    CoachProposalStatus.applied =>
      '[App: your last proposal was applied. "plans" shows the result.]',
    CoachProposalStatus.discarded =>
      '[App: the user discarded your last proposal, so "plans" doesn\'t '
          'include it.]',
    CoachProposalStatus.stale =>
      '[App: the plans changed after your last proposal, so it can\'t be '
          'applied. "plans" shows them as they are now.]',
    CoachProposalStatus.pending =>
      '[App: your last proposal has not been applied, so "plans" doesn\'t '
          'include it. To change it, propose the whole of it again.]',
  };

  /// The request with as much history as fits the size cap.
  CoachRequest _fitRequest(
    Map<String, dynamic> context,
    List<_Turn> history,
    String text,
    List<CoachImage> images,
  ) {
    String noted(String? note, String message) =>
        note == null ? message : '$note\n$message';
    var turns = history;
    while (true) {
      final request = CoachRequest(
        context: context,
        messages: [
          for (final (index, turn) in turns.indexed) ...[
            CoachMessage.user(
              noted(
                index == 0 ? null : _proposalNote(turns[index - 1].proposal),
                turn.question,
              ),
            ),
            CoachMessage.assistant(turn.answer),
          ],
          CoachMessage.user(
            noted(_proposalNote(turns.lastOrNull?.proposal), text),
          ),
        ],
        images: images,
      );
      if (turns.isEmpty ||
          utf8.encode(jsonEncode(request.toJson())).length <=
              kCoachMaxBodyBytes) {
        return request;
      }
      turns = turns.sublist(1);
    }
  }

  void _answer(
    CoachReply reply,
    String output,
    String prompt,
    String unit,
    CoachTrainingLog? log,
  ) {
    _connectionNotice = false;
    final proposal = reply.proposal;
    final before = {..._profile.notes};
    final profile = _profile.remembering(reply.remember);
    final remembered = [
      for (final note in profile.notes)
        if (!before.contains(note)) note,
    ];
    if (remembered.isNotEmpty) unawaited(saveProfile(profile));
    _entries.add(
      CoachEntry(
        role: CoachEntryRole.coach,
        text: reply.reply,
        prompt: prompt,
        output: compactOutput(output),
        weightUnit: unit,
        proposal: proposal == null ? null : CoachProposalItem(proposal),
        charts: _chartsFor(reply.charts, log),
        remembered: remembered,
        followUps: reply.followUps,
        streamed: progress.value.draft.isNotEmpty,
      ),
    );
    _saveChat();
  }

  /// The second answer failed too: show what the Coach said, without a plan.
  /// Later turns see the reply alone, not the plan that couldn't be used.
  void _unusable(String? reply, String prompt, String unit) {
    _connectionNotice = false;
    final text = reply ?? '';
    _entries.add(
      CoachEntry(
        role: CoachEntryRole.coach,
        text: text,
        prompt: prompt,
        output:
            text.isEmpty ? null : jsonEncode({'reply': text, 'proposal': null}),
        weightUnit: unit,
        planUnusable: true,
      ),
    );
    _saveChat();
  }

  void _fail(CoachFailure failure, String prompt) {
    if (failure.kind == CoachFailureKind.noConnection) _connectionNotice = true;
    // The key was removed from under the chat, or never read: ask for one.
    if (failure.kind == CoachFailureKind.noKey) {
      _keyState = CoachKeyState.missing;
    }
    _entries.add(
      CoachEntry(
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
    _abort?.complete();
    _splits.removeListener(_onSplitsChanged);
    progress.dispose();
    super.dispose();
  }
}

/// A finished turn as later requests repeat it.
class _Turn {
  final String question;
  final String answer;

  /// What became of the plan it proposed, if it did.
  final CoachProposalStatus? proposal;

  const _Turn(this.question, this.answer, this.proposal);
}
