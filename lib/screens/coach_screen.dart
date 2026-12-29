import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../models/coach_chat.dart';
import '../providers/coach_provider.dart';
import '../providers/split_provider.dart';
import '../providers/workout_plan_provider.dart';
import '../services/coach/coach_client.dart';
import '../services/coach/coach_photos.dart';
import '../theme/app_theme.dart';
import '../theme/breakpoints.dart';
import '../theme/motion.dart';
import '../theme/spacing.dart';
import '../widgets/app_header.dart';
import '../widgets/coach/coach_chat_entry.dart';
import '../widgets/coach/coach_chats_sheet.dart';
import '../widgets/coach/coach_input_bar.dart';
import '../widgets/coach/coach_key_entry.dart';
import '../widgets/coach/coach_profile_sheet.dart';
import '../widgets/coach/coach_welcome.dart';
import '../widgets/menu_action_label.dart';
import '../widgets/motion/collapsible.dart';
import '../widgets/motion/entrance.dart';
import '../widgets/motion/state_switcher.dart';
import '../widgets/own_scroll_controller.dart';
import 'coach_review_screen.dart';

/// The Coach chat. The app shell shows it inside the Home tab and passes
/// [onClose]; without it, the screen is a pushed route.
class CoachScreen extends StatefulWidget {
  final VoidCallback? onClose;

  const CoachScreen({this.onClose, super.key});

  @override
  State<CoachScreen> createState() => _CoachScreenState();
}

class _CoachScreenState extends State<CoachScreen> {
  /// How close to the end of the chat still counts as reading along.
  static const double _nearEnd = 120;

  /// What a photo sent without a word asks for.
  static const String _photoPrompt = 'Turn this program into plans';

  static const Listenable _still = AlwaysStoppedAnimation<double>(0);

  final TextEditingController _input = TextEditingController();
  final FocusNode _focus = FocusNode();
  List<CoachImage> _photos = const [];
  late final CoachProvider _coach;

  /// The conversation list on show. The list owns its controller
  /// ([OwnScrollController]): a conversation that starts again while the
  /// last is still crossing out arrives as a second list, and one controller
  /// can't hold both.
  ScrollController? _scroll;
  int _shownEntries = 0;
  bool _shownSending = false;

  /// The row of the newest question, which its answer is read from.
  (int, BuildContext)? _questionRow;

  /// How many chat rows were already on screen as of the last frame: the
  /// conversation the Coach opened with, and every row since. Only rows past
  /// it are new, so only they arrive, and a row rebuilt as it scrolls back
  /// into view never does.
  int _settledRows = 0;
  int? _settlingRows;

  /// Answers already on screen. Any other has just taken its draft's place.
  final Set<CoachEntry> _settledEntries = Set.identity();

  @override
  void initState() {
    super.initState();
    final coach = _coach = context.read<CoachProvider>();
    _settledRows = _rowCount(coach);
    _settledEntries.addAll(coach.entries);
    coach.open();
    coach.progress.addListener(_followDraft);
    _input.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _coach.progress.removeListener(_followDraft);
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _close() {
    final onClose = widget.onClose;
    if (onClose != null) {
      onClose();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  /// Sends what is in the bar, or [text] on its own.
  void _send([String? text]) {
    final coach = context.read<CoachProvider>();
    if (coach.sending) return;
    if (text != null) {
      coach.send(text);
      return;
    }
    final photos = _photos;
    final written = _input.text.trim();
    if (written.isEmpty && photos.isEmpty) return;
    _input.clear();
    setState(() => _photos = const []);
    // The keyboard makes way for the answer. A hardware one takes no room, so
    // there the next question can be typed straight away.
    if (View.of(context).viewInsets.bottom > 0) _focus.unfocus();
    coach.send(written.isEmpty ? _photoPrompt : written, images: photos);
  }

  /// Stops the answer and puts the question back to be changed, unless
  /// another is already being written.
  void _stop() {
    final question = context.read<CoachProvider>().stop();
    if (question == null || _input.text.isNotEmpty) return;
    _input.text = question.text;
    setState(() => _photos = question.images);
  }

  Future<void> _addPhotos() async {
    final messenger = ScaffoldMessenger.of(context);
    void say(String message) =>
        messenger.showSnackBar(SnackBar(content: Text(message)));
    try {
      final picked = await CoachPhotos.pick(
        CoachPhotos.maxPhotos - _photos.length,
      );
      if (!mounted) return;
      if (picked.photos.isNotEmpty) {
        setState(() => _photos = [..._photos, ...picked.photos]);
        _focus.requestFocus();
      }
      if (picked.skipped) {
        say(
          "Some photos weren't added. You can send "
          '${CoachPhotos.maxPhotos} at a time.',
        );
      }
    } catch (error) {
      debugPrint('Coach photo not added: ${error.runtimeType}');
      if (mounted) say("The photo couldn't be opened. Try another one.");
    }
  }

  Future<void> _review(CoachEntry entry) async {
    final coach = context.read<CoachProvider>();
    if (!coach.refreshStale(entry)) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => CoachReviewScreen(entry: entry)),
    );
    // Applying returns to where the Coach was opened: Home inside the shell,
    // or the screen under it, such as the workout in progress.
    if (!mounted) return;
    if (entry.proposal?.status == CoachProposalStatus.applied) _close();
  }

  /// Chat rows: every entry, and the progress line while a reply is in
  /// flight.
  static int _rowCount(CoachProvider coach) =>
      _rowsFor(coach.entries, sending: coach.sending);

  static int _rowsFor(List<CoachEntry> entries, {required bool sending}) =>
      entries.length + (sending ? 1 : 0);

  /// Rows built this frame see the count from before it, so every row new
  /// in it arrives; afterwards they are settled.
  void _settleRows(int count, List<CoachEntry> entries) {
    final settled = entries.every(_settledEntries.contains);
    if (_settlingRows == null && count == _settledRows && settled) return;
    final scheduled = _settlingRows != null;
    _settlingRows = count;
    if (scheduled) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _settledRows = _settlingRows ?? _settledRows;
      _settlingRows = null;
      if (mounted) _settledEntries.addAll(_coach.entries);
    });
  }

  /// Keeps the newest message in view as the conversation grows. A finished
  /// answer takes the progress line's row, so the count stays the same while a
  /// chart, a plan to review or `Try again` arrives below: that is shown too.
  void _followConversation(int count, {required bool sending}) {
    final answered = _shownSending && !sending;
    _shownSending = sending;
    if (count != _shownEntries) {
      _shownEntries = count;
      _showNewest();
    } else if (answered && _readingAlong) {
      _showNewest();
    }
  }

  /// Keeps the words being written in view.
  void _followDraft() {
    if (_readingAlong) _showNewest(animate: false);
  }

  /// Whether the end of the chat is on screen, or nearly. One who has scrolled
  /// back to read is left there.
  bool get _readingAlong {
    final scroll = _following;
    return scroll != null &&
        !scroll.position.isScrollingNotifier.value &&
        scroll.position.extentAfter <= _nearEnd;
  }

  /// Scrolls to the end of the chat, or as far as its newest question at the
  /// top of the screen: a long answer then grows downwards instead of running
  /// away from its reader. Never scrolls back.
  void _showNewest({bool animate = true}) {
    final binding = WidgetsBinding.instance..ensureVisualUpdate();
    binding.addPostFrameCallback((_) {
      final scroll = _following;
      if (scroll == null) return;
      final end = scroll.position.maxScrollExtent;
      final target = math.min(end, _questionOffset ?? end);
      if (target <= scroll.position.pixels) return;
      final duration =
          animate ? AppMotion.of(context, AppMotion.enter) : Duration.zero;
      if (duration == Duration.zero) {
        scroll.jumpTo(target);
        return;
      }
      // The height of rows not built yet is a guess, so the end may turn out
      // to be further on. A touch in between stops it short of the target.
      scroll
          .animateTo(target, duration: duration, curve: AppMotion.curve)
          .then((_) {
            final now = _following;
            if (identical(now, scroll) && scroll.position.pixels == target) {
              _showNewest();
            }
          });
    });
  }

  /// The list to keep at its end: only the conversation on show, so none while
  /// the welcome shows, and never one on its way out.
  ScrollController? get _following {
    final scroll = _scroll;
    return !mounted || scroll == null || !scroll.hasClients || _coach.isEmpty
        ? null
        : scroll;
  }

  /// Where the chat is scrolled to with the newest question at the top. Null
  /// when that row isn't built.
  double? get _questionOffset {
    final (index, row) = _questionRow ?? (-1, null);
    if (row == null || !row.mounted) return null;
    if (index != _coach.entries.lastIndexWhere(_isQuestion)) return null;
    final box = row.findRenderObject();
    if (box == null || !box.attached) return null;
    return RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset -
        AppSpacing.xl;
  }

  static bool _isQuestion(CoachEntry entry) =>
      entry.role == CoachEntryRole.user;

  /// Space above an entry. A question opens a new turn, so it gets more room
  /// than the answer under it.
  double _gapAbove(List<CoachEntry> entries, int index) {
    if (index == 0) return 0;
    final opensTurn =
        index < entries.length && entries[index].role == CoachEntryRole.user;
    return opensTurn ? AppSpacing.xxl : AppSpacing.md;
  }

  /// One chat row. Each row is a place in the conversation whose content can
  /// cross to the next: the progress line hands over to the reply in the
  /// same place, and a failure to the progress line when it is tried again.
  /// A reply read as it was written keeps its key once it is whole, so its
  /// words hold still and only what comes with them arrives.
  /// A row new to the screen (a question just sent, and the progress line
  /// under it) also fades and lifts into place, once. A row that crosses
  /// from what was there doesn't, so nothing fades twice.
  Widget _buildRow(
    CoachProvider coach,
    List<CoachEntry> entries,
    int index, {
    required int settledRows,
    required bool busy,
  }) {
    final pending = index == entries.length;
    final arrives =
        index >= settledRows && (pending || !entries[index].restored);
    return ListenableBuilder(
      // Only the answer on its way changes between the provider's own
      // notifications.
      listenable: pending ? coach.progress : _still,
      builder: (context, _) {
        if (index == entries.lastIndexWhere(_isQuestion)) {
          _questionRow = (index, context);
        }
        final Widget content;
        final Key key;
        if (pending) {
          final progress = coach.progress.value;
          key =
              progress.draft.isEmpty
                  ? const ValueKey('coach-thinking')
                  : ValueKey(('coach-answer', index));
          content = CoachPendingReply(progress: progress);
        } else {
          final entry = entries[index];
          // A question sent again (Try again) is the same line in the same
          // place, so it holds still rather than crossing to itself.
          key =
              entry.role == CoachEntryRole.user
                  ? ValueKey(('coach-question', index, entry.text))
                  : entry.streamed
                  ? ValueKey(('coach-answer', index))
                  : ObjectKey(entry);
          final last = index == entries.length - 1;
          content = CoachChatEntry(
            entry: entry,
            arriving: entry.streamed && !_settledEntries.contains(entry),
            onReview: () => _review(entry),
            onAskAgain: busy ? null : () => coach.askAgain(entry),
            onRetry:
                busy || !coach.canRetry(entry)
                    ? null
                    : () => coach.retry(entry),
            onChangeKey: () => showCoachKeySheet(context),
            onForget: () => coach.forget(entry),
            onFollowUp: last && !busy ? _send : null,
          );
        }
        return StateSwitcher(
          child: Entrance(
            key: key,
            animate: arrives,
            index: arrives ? index - settledRows : 0,
            child: content,
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final coach = context.watch<CoachProvider>();
    final splitName = context.watch<SplitProvider>().activeSplit?.name;
    final planCount = context.watch<WorkoutPlanProvider?>()?.plans.length;
    final textTheme = Theme.of(context).textTheme;
    final busy = coach.sending;
    // The conversation as of this build, which the list built from it keeps.
    // A list on its way out goes on building rows as a fling carries it,
    // after the provider may have cleared them for another split.
    final entries = coach.entries;
    final rows = _rowsFor(entries, sending: coach.sending);
    _settleRows(rows, entries);
    _followConversation(rows, sending: busy);
    final hasKey = coach.keyState != CoachKeyState.missing;
    final subtitle = [
      ?splitName,
      // Named once it has answered, so a fallback shows.
      if (coach.model case final model?) coachModelLabel(model),
    ].join(' · ');
    // The app bar grows with large text, so the second line isn't cut off.
    // AppBar itself stops its title growing at this scale.
    final titleScaler = MediaQuery.textScalerOf(
      context,
    ).clamp(maxScaleFactor: 1.34);
    double lineHeight(TextStyle? style) =>
        titleScaler.scale(style?.fontSize ?? 0) * (style?.height ?? 1.4);
    final titleHeight =
        lineHeight(AppBarTheme.of(context).titleTextStyle) +
        lineHeight(textTheme.bodySmall);

    return Scaffold(
      backgroundColor: backgroundColor(context),
      // Inside the shell, its Scaffold already makes room for the keyboard.
      resizeToAvoidBottomInset: widget.onClose == null,
      appBar: AppHeader(
        toolbarHeight: math.max(kToolbarHeight, titleHeight + AppSpacing.sm),
        leading: AppBackButton(
          tooltip: widget.onClose == null ? 'Back' : 'Back to plans',
          onPressed: _close,
        ),
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Coach'),
            if (subtitle.isNotEmpty)
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodySmall?.copyWith(
                  color: textSecondaryColor(context),
                ),
              ),
          ],
        ),
        actions: [
          if (hasKey && !coach.isEmpty)
            IconButton(
              key: const ValueKey('coach-new-chat'),
              tooltip: 'New chat',
              onPressed: coach.applying ? null : coach.newChat,
              icon: const Icon(LucideIcons.squarePen, size: 20),
            ),
          if (hasKey) const _CoachMenu(),
          const SizedBox(width: AppSpacing.xs),
        ],
      ),
      // Without a key there is nothing to chat with: the key screen takes the
      // place of the conversation, and crosses back to it once one is saved.
      body: StateSwitcher(
        child:
            coach.keyState == CoachKeyState.missing
                ? const SafeArea(
                  key: ValueKey('coach-key-screen'),
                  top: false,
                  child: CoachKeyIntro(),
                )
                : _chatBody(
                  coach,
                  splitName: splitName,
                  planCount: planCount,
                  entries: entries,
                  rows: rows,
                  busy: busy,
                ),
      ),
    );
  }

  bool get _photosFull => _photos.length >= CoachPhotos.maxPhotos;

  void _openChat(CoachChat chat) => context.read<CoachProvider>().openChat(chat);

  Widget _chatBody(
    CoachProvider coach, {
    required String? splitName,
    required int? planCount,
    required List<CoachEntry> entries,
    required int rows,
    required bool busy,
  }) {
    return SafeArea(
      key: const ValueKey('coach-body'),
      top: false,
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: Breakpoints.expanded,
                ),
                child: Column(
                  children: [
                    Collapsible(
                      // A question that just failed for want of one says so
                      // itself, with `Try again`.
                      open:
                          coach.connectionNotice &&
                          entries.lastOrNull?.failure !=
                              CoachFailureKind.noConnection,
                      child: const _ConnectionNotice(),
                    ),
                    Expanded(
                      // The welcome gives way to the conversation, and
                      // comes back if the conversation starts over.
                      child: StateSwitcher(
                        child:
                            coach.isEmpty
                                ? CoachWelcome(
                                  key: const ValueKey('coach-welcome'),
                                  splitName: splitName,
                                  planCount: planCount,
                                  insights: coach.insights,
                                  lastChat: coach.chats.firstOrNull,
                                  introduces: coach.profile.isBlank,
                                  onAsk: busy ? null : _send,
                                  onPhoto: _photosFull ? null : _addPhotos,
                                  onContinue: _openChat,
                                  onAboutYou:
                                      () => showCoachProfileSheet(context),
                                )
                                : OwnScrollController(
                                  key: const ValueKey('coach-chat'),
                                  onAttach: (scroll) => _scroll = scroll,
                                  onDetach: (scroll) {
                                    if (identical(_scroll, scroll)) {
                                      _scroll = null;
                                    }
                                  },
                                  builder:
                                      (context, scroll) => ListView.builder(
                                        controller: scroll,
                                        padding: const EdgeInsets.fromLTRB(
                                          AppSpacing.lg,
                                          AppSpacing.xl,
                                          AppSpacing.lg,
                                          AppSpacing.lg,
                                        ),
                                        itemCount: rows,
                                        itemBuilder:
                                            (context, index) => Padding(
                                              padding: EdgeInsets.only(
                                                top: _gapAbove(entries, index),
                                              ),
                                              // Read as each row is built,
                                              // not when the list was: a row
                                              // built lazily later, as it
                                              // scrolls back into view, is
                                              // settled by then. Rows built in
                                              // the frame of a change still see
                                              // the count from before it.
                                              child: _buildRow(
                                                coach,
                                                entries,
                                                index,
                                                settledRows: _settledRows,
                                                busy: busy,
                                              ),
                                            ),
                                      ),
                                ),
                      ),
                    ),
                    CoachInputBar(
                      controller: _input,
                      focusNode: _focus,
                      photos: _photos,
                      sending: coach.sending,
                      onSend:
                          _input.text.trim().isEmpty && _photos.isEmpty
                              ? null
                              : _send,
                      onStop: _stop,
                      onAddPhoto: _photosFull ? null : _addPhotos,
                      onRemovePhoto:
                          (photo) => setState(
                            () =>
                                _photos = [
                                  for (final other in _photos)
                                    if (!identical(other, photo)) other,
                                ],
                          ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ConnectionNotice extends StatelessWidget {
  const _ConnectionNotice();

  @override
  Widget build(BuildContext context) {
    final secondary = textSecondaryColor(context);
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: hairlineColor(context))),
        ),
        child: Row(
          children: [
            Icon(LucideIcons.wifiOff, size: 18, color: secondary),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                'The Coach needs a connection. Your plans still work offline.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: textPrimaryColor(context),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _CoachMenuItem { aboutYou, chats, key }

/// What isn't part of the chat itself: the profile, earlier chats, the key.
class _CoachMenu extends StatelessWidget {
  const _CoachMenu();

  @override
  Widget build(BuildContext context) => PopupMenuButton<_CoachMenuItem>(
    key: const ValueKey('coach-menu'),
    tooltip: 'Coach options',
    icon: Icon(
      LucideIcons.ellipsisVertical,
      color: textSecondaryColor(context),
    ),
    onSelected:
        (item) => switch (item) {
          _CoachMenuItem.aboutYou => showCoachProfileSheet(context),
          _CoachMenuItem.chats => showCoachChatsSheet(context),
          _CoachMenuItem.key => showCoachKeySheet(context),
        },
    itemBuilder:
        (context) => const [
          PopupMenuItem(
            value: _CoachMenuItem.aboutYou,
            height: 48,
            child: MenuActionLabel(
              icon: LucideIcons.userRound,
              label: 'About you',
            ),
          ),
          PopupMenuItem(
            value: _CoachMenuItem.chats,
            height: 48,
            child: MenuActionLabel(
              icon: LucideIcons.history,
              label: 'Past chats',
            ),
          ),
          PopupMenuItem(
            value: _CoachMenuItem.key,
            height: 48,
            child: MenuActionLabel(
              icon: LucideIcons.keyRound,
              label: 'Coach key',
            ),
          ),
        ],
  );
}
