import '../../models/coach_proposal.dart';
import '../../models/statistics.dart';
import '../../utils/weight_units.dart';
import 'coach_client.dart';
import 'proposal_diff.dart';
import 'proposal_selection.dart';

enum CoachEntryRole { user, coach, failure }

enum CoachProposalStatus { pending, applied, discarded, stale }

/// A validated proposal in the chat, with the diff its card and review screen
/// show.
class CoachProposalItem {
  /// Null in a chat opened again after the proposal was settled: the card
  /// still says what it was, and there is nothing left to review.
  final ValidatedProposal? _proposal;

  late final ProposalDiff diff = ProposalDiff.compute(proposal);

  /// The changes the user keeps. Lives here so leaving the review screen and
  /// coming back keeps their choices.
  late final ProposalSelection selection = ProposalSelection(diff);
  CoachProposalStatus status;

  /// Applied with some changes skipped.
  bool appliedPartly;

  /// The split the plans land in.
  final String splitName;

  /// "2 plans changed, 1 added".
  late final String summary;

  CoachProposalItem(ValidatedProposal this._proposal)
    : status = CoachProposalStatus.pending,
      appliedPartly = false,
      splitName = _proposal.newSplitName ?? _proposal.snapshot.splitName {
    summary = _summaryOf(diff);
  }

  CoachProposalItem._settled({
    required this.status,
    required this.appliedPartly,
    required this.splitName,
    required this.summary,
  }) : _proposal = null;

  /// Only a pending proposal has one.
  ValidatedProposal get proposal => _proposal!;

  bool get reviewable => _proposal != null;

  static String _summaryOf(ProposalDiff diff) {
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

  Map<String, dynamic> toJson() => {
    'status': status.name,
    'appliedPartly': appliedPartly,
    'splitName': splitName,
    'summary': summary,
    if (_proposal != null) 'planVersions': _versionsOf(_proposal.snapshot),
  };

  /// The plans it was made for, so a chat opened again can tell whether they
  /// have changed since.
  static Map<String, int?> _versionsOf(CoachSnapshot snapshot) => {
    for (final entry in snapshot.planVersions.entries)
      entry.key: entry.value?.microsecondsSinceEpoch,
  };

  /// A saved proposal. One still pending for the plans as they are in
  /// [snapshot] is built again by [rebuild]; otherwise it is out of date. So
  /// is every pending one without a [snapshot] to read it against.
  static CoachProposalItem? fromJson(
    Object? json, {
    required CoachSnapshot? snapshot,
    required ValidatedProposal? Function(CoachSnapshot snapshot) rebuild,
  }) {
    if (json is! Map<String, dynamic>) return null;
    final status =
        CoachProposalStatus.values.asNameMap()[json['status']] ??
        CoachProposalStatus.stale;
    if (status == CoachProposalStatus.pending && snapshot != null) {
      final now = _versionsOf(snapshot);
      final then = json['planVersions'];
      final same =
          then is Map &&
          then.length == now.length &&
          now.entries.every(
            (plan) =>
                then.containsKey(plan.key) && then[plan.key] == plan.value,
          );
      final proposal = same ? rebuild(snapshot) : null;
      if (proposal != null) return CoachProposalItem(proposal);
    }
    return CoachProposalItem._settled(
      status:
          status == CoachProposalStatus.pending
              ? CoachProposalStatus.stale
              : status,
      appliedPartly: json['appliedPartly'] == true,
      splitName: '${json['splitName'] ?? ''}',
      summary: '${json['summary'] ?? ''}',
    );
  }
}

/// A chart under an answer: what the model asked for, and the points from the
/// training log.
class CoachChart {
  final CoachChartRef ref;
  final ExerciseProgress progress;

  const CoachChart(this.ref, this.progress);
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

  /// The unit the weights in [output] are in. The user can pick another one
  /// later, and a figure read in the wrong unit is a different weight.
  final String? weightUnit;

  /// The model suggested a plan that failed validation twice.
  final bool planUnusable;
  final CoachFailureKind? failure;
  final CoachProposalItem? proposal;
  final List<CoachChart> charts;

  /// What this answer added to the user's profile.
  final List<String> remembered;

  /// The user took [remembered] back.
  bool forgotten;

  /// What the user might ask next.
  final List<String> followUps;

  /// The reply was already being read on screen as it was written, so it
  /// takes the draft's place without a change to see.
  final bool streamed;

  /// Read back from a saved chat, so it was never new on this screen.
  final bool restored;

  /// The photos sent with a question. In memory only: a chat opened again
  /// knows just how many there were.
  final List<CoachImage> images;
  final int imageCount;

  CoachEntry({
    required this.role,
    required this.text,
    this.prompt,
    this.output,
    this.weightUnit,
    this.planUnusable = false,
    this.failure,
    this.proposal,
    this.charts = const [],
    this.remembered = const [],
    this.forgotten = false,
    this.followUps = const [],
    this.streamed = false,
    this.restored = false,
    this.images = const [],
    int? imageCount,
  }) : imageCount = imageCount ?? images.length;

  Map<String, dynamic> toJson() => {
    'role': role.name,
    'text': text,
    if (prompt != null) 'prompt': prompt,
    if (output != null) 'output': output,
    if (weightUnit != null) 'weightUnit': weightUnit,
    if (planUnusable) 'planUnusable': true,
    if (failure != null) 'failure': failure!.name,
    if (proposal != null) 'proposal': proposal!.toJson(),
    if (charts.isNotEmpty)
      'charts': [for (final chart in charts) chart.ref.toJson()],
    if (remembered.isNotEmpty) 'remembered': remembered,
    if (forgotten) 'forgotten': true,
    if (followUps.isNotEmpty) 'followUps': followUps,
    if (imageCount > 0) 'images': imageCount,
  };

  /// A saved line, or null when this build can't read it.
  static CoachEntry? fromJson(
    Map<String, dynamic> json, {
    required CoachSnapshot? snapshot,
    required ValidatedProposal? Function(String output, CoachSnapshot snapshot)
    rebuild,
    required List<CoachChart> Function(List<CoachChartRef> refs) charts,
  }) {
    final role = CoachEntryRole.values.asNameMap()[json['role']];
    final text = json['text'];
    if (role == null || text is! String) return null;
    final output = json['output'];
    // Never guessed: a proposal whose unit isn't known is out of date.
    final unit =
        kWeightUnits.contains(json['weightUnit'])
            ? json['weightUnit'] as String
            : null;
    List<String> strings(String key) => [
      ...(json[key] is List ? json[key] as List : const []).whereType<String>(),
    ];
    return CoachEntry(
      role: role,
      text: text,
      prompt: json['prompt'] is String ? json['prompt'] as String : null,
      output: output is String ? output : null,
      weightUnit: unit,
      planUnusable: json['planUnusable'] == true,
      failure: CoachFailureKind.values.asNameMap()[json['failure']],
      proposal: CoachProposalItem.fromJson(
        json['proposal'],
        snapshot: unit == null ? null : snapshot?.readIn(unit),
        rebuild:
            (snapshot) => output is String ? rebuild(output, snapshot) : null,
      ),
      charts: charts([
        for (final chart
            in (json['charts'] is List ? json['charts'] as List : const [])
                .whereType<Map<String, dynamic>>())
          if (chart['exercise'] case final String exercise)
            CoachChartRef(exercise, CoachChartMetric.parse(chart['metric'])),
      ]),
      remembered: strings('remembered'),
      forgotten: json['forgotten'] == true,
      followUps: strings('followUps'),
      restored: true,
      imageCount: json['images'] is int ? json['images'] as int : 0,
    );
  }
}
