// Coach eval runner. See docs/coach.md, "Eval".
//
// Builds each case's context with the real CoachContextBuilder, sends it
// through the app's own Gemini client (prompt, schema, streaming, no
// fallback), answers its lookups from the case's log, validates with the real
// ProposalValidator, and retries once, exactly as CoachProvider does. Never
// part of CI: it spends real model requests on your own key.
//
// The exercise catalog needs Flutter, so it runs under the test runner. From
// the repo root:
//   tool/coach_eval/run.sh --model gemini-3.5-flash-lite --repeat 2
//   tool/coach_eval/run.sh --cases sore_shoulder,new_split_upper_lower
//   tool/coach_eval/run.sh --dry-run      # contexts only, no calls
//   tool/coach_eval/run.sh --report       # re-render report.md, no calls
//
// Options: --model, --thinking LEVEL (minimal, low, medium, high; default
// low), --cases (comma-separated ids), --repeat N, --max-calls N, --prompt
// FILE (a candidate system prompt), --label NAME (names the prompt in the
// report), --pace SECONDS between calls (default 5).
// Reads the key from the GEMINI_API_KEY environment variable (never a file in
// the repo). Writes tool/coach_eval/results/<run>.json, then regenerates
// report.md.

// ignore_for_file: avoid_print, a command-line tool.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:gymapp/models/coach_proposal.dart';
import 'package:gymapp/services/coach/coach_context_builder.dart';
import 'package:gymapp/services/coach/coach_key_store.dart';
import 'package:gymapp/services/coach/coach_partial.dart';
import 'package:gymapp/services/coach/coach_prompt.dart';
import 'package:gymapp/services/coach/coach_request.dart';
import 'package:gymapp/services/coach/gemini_coach_client.dart';
import 'package:gymapp/services/coach/proposal_diff.dart';
import 'package:gymapp/services/coach/proposal_validator.dart';

import 'cases.dart';
import 'diff_render.dart';
import 'report.dart' as report;

const String _keyVariable = 'GEMINI_API_KEY';
const String _resultsDir = 'tool/coach_eval/results';

Future<void> runEval(List<String> args) async {
  final options = _Options.parse(args);
  if (options.reportOnly) return report.writeReport(_resultsDir);
  final cases =
      options.caseIds == null
          ? evalCases
          : [
            for (final id in options.caseIds!)
              evalCases.firstWhere(
                (item) => item.id == id,
                orElse: () => throw ArgumentError('Unknown case "$id"'),
              ),
          ];

  if (options.dryRun) {
    for (final item in cases) {
      final context = item.context();
      final request = fitRequest(context.json, item);
      final bytes = utf8.encode(jsonEncode(request.toJson())).length;
      print(
        '${item.id}: ${context.snapshot.plans.length} plans, '
        '${(context.json['exercises'] as List).length} exercises, '
        'body $bytes bytes, ${request.messages.length} messages',
      );
    }
    return;
  }

  final key = Platform.environment[_keyVariable]?.trim() ?? '';
  if (key.isEmpty) {
    throw StateError('Set $_keyVariable to a Google AI Studio key.');
  }
  final helper = _ModelCaller(
    key,
    systemPrompt:
        options.promptFile == null
            ? null
            : File(options.promptFile!).readAsStringSync(),
  );
  final runner = _Runner(helper, options);
  final started = DateTime.now();
  final turns = <Map<String, dynamic>>[];
  try {
    // Turns overlap, so a run takes as long as the rate limit makes it, not
    // as long as the answers added up.
    final queue = [
      for (var rep = 1; rep <= options.repeat; rep++)
        for (final item in cases) (item, rep),
    ];
    Future<void> work() async {
      while (queue.isNotEmpty &&
          runner.budgetLeft != 0 &&
          !runner.dailyLimitHit) {
        final (item, rep) = queue.removeAt(0);
        final turn = await runner.runTurn(item, rep);
        turns.add(turn);
        _printTurn(turn);
      }
    }

    await Future.wait([for (var worker = 0; worker < 4; worker++) work()]);
  } finally {
    helper.close();
  }

  final stamp = started
      .toIso8601String()
      .replaceAll(RegExp(r'[:.]'), '-')
      .substring(0, 19);
  final label = options.label ?? options.model;
  final file = File('$_resultsDir/${stamp}_$label.json');
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert({
      'run': '${stamp}_$label',
      'startedAt': started.toIso8601String(),
      'model': options.model,
      'thinking': options.thinking,
      'prompt': options.label ?? (options.promptFile == null ? 'v2' : 'custom'),
      'promptFile': options.promptFile,
      'calls': runner.calls,
      'turns': turns,
    }),
  );
  print('\n${runner.calls} calls. Wrote ${file.path}');
  report.writeReport(_resultsDir);
}

/// `CoachProvider._fitRequest`: as much history as fits the size cap.
CoachRequest fitRequest(Map<String, dynamic> context, EvalCase item) {
  var turns = item.encodedHistory();
  while (true) {
    final request = CoachRequest(
      context: context,
      messages: [
        for (final (question, answer) in turns) ...[
          CoachMessage.user(question),
          CoachMessage.assistant(answer),
        ],
        CoachMessage.user(item.message),
      ],
      images: [
        if (item.photo case final photo?)
          CoachImage(
            bytes: File('tool/coach_eval/photos/$photo').readAsBytesSync(),
            mimeType: 'image/png',
          ),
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

class _Options {
  final String model;
  final String thinking;
  final List<String>? caseIds;
  final int repeat;
  final int? maxCalls;
  final String? promptFile;
  final String? label;
  final Duration pace;
  final bool dryRun;
  final bool reportOnly;

  _Options({
    required this.model,
    required this.thinking,
    required this.caseIds,
    required this.repeat,
    required this.maxCalls,
    required this.promptFile,
    required this.label,
    required this.pace,
    required this.dryRun,
    required this.reportOnly,
  });

  factory _Options.parse(List<String> args) {
    final values = <String, String>{};
    var dryRun = false;
    var reportOnly = false;
    for (var index = 0; index < args.length; index++) {
      final arg = args[index];
      if (arg == '--dry-run') {
        dryRun = true;
      } else if (arg == '--report') {
        reportOnly = true;
      } else if (arg.startsWith('--') && index + 1 < args.length) {
        values[arg.substring(2)] = args[++index];
      } else {
        throw ArgumentError('Unexpected argument "$arg"');
      }
    }
    return _Options(
      model: values['model'] ?? kCoachModel,
      thinking: values['thinking'] ?? 'low',
      caseIds: values['cases']?.split(',').map((id) => id.trim()).toList(),
      repeat: int.parse(values['repeat'] ?? '1'),
      maxCalls:
          values['max-calls'] == null ? null : int.parse(values['max-calls']!),
      promptFile: values['prompt'],
      label: values['label'],
      pace: Duration(seconds: int.parse(values['pace'] ?? '5')),
      dryRun: dryRun,
      reportOnly: reportOnly,
    );
  }
}

class _Runner {
  final _ModelCaller helper;
  final _Options options;
  final ProposalValidator validator = const ProposalValidator();
  int calls = 0;
  bool dailyLimitHit = false;
  DateTime _nextCall = DateTime.now();

  _Runner(this.helper, this.options);

  int? get budgetLeft =>
      options.maxCalls == null ? null : options.maxCalls! - calls;

  Future<Map<String, dynamic>> runTurn(EvalCase item, int rep) async {
    final context = item.context();
    var request = fitRequest(context.json, item);
    final attempts = <Map<String, dynamic>>[];
    final lookups = <Map<String, dynamic>>[];
    final turn = <String, dynamic>{
      'case': item.id,
      'model': options.model,
      'rep': rep,
      'attempts': attempts,
      'lookups': lookups,
    };

    // The same loop as CoachProvider.send.
    var retried = false;
    while (true) {
      if (attempts.isNotEmpty && (budgetLeft == 0 || dailyLimitHit)) {
        turn['retrySkipped'] = true;
        return _finish(turn, item, context, null);
      }
      final result = await _call(request);
      attempts.add(result);
      if (result['kind'] != 'ok') return _finish(turn, item, context, null);
      final output = result['output'] as String;
      final checked = validator.validate(
        output,
        context.snapshot,
        allowLookups:
            !retried && request.lookups.length < kCoachMaxLookupRounds,
      );
      result['errors'] = checked.errors;
      final reply = checked.reply;
      if (reply == null) {
        if (retried) return _finish(turn, item, context, null);
        retried = true;
        request = request.withRetry(
          CoachRetry(previousOutput: output, errors: checked.errors),
        );
        continue;
      }
      if (reply.lookups.isEmpty) return _finish(turn, item, context, checked);
      final answers = [
        for (final lookup in reply.lookups) context.log!.answer(lookup),
      ];
      lookups.addAll([
        for (final (index, lookup) in reply.lookups.indexed)
          {
            'asked': _describe(lookup),
            'bytes': utf8.encode(jsonEncode(answers[index])).length,
          },
      ]);
      request = request.withLookup(
        CoachLookupRound(previousOutput: output, results: answers),
      );
    }
  }

  static String _describe(CoachLookup lookup) => [
    lookup.kind.name,
    ?lookup.exercise,
    if (lookup.from case final from?) 'from ${coachDate(from)}',
    if (lookup.to case final to?) 'to ${coachDate(to)}',
  ].join(' ');

  Map<String, dynamic> _finish(
    Map<String, dynamic> turn,
    EvalCase item,
    CoachContext context,
    ProposalValidationResult? valid,
  ) {
    final attempts = turn['attempts'] as List<Map<String, dynamic>>;
    turn['passedFirst'] =
        valid != null &&
        attempts.every((attempt) => (attempt['errors'] as List?)!.isEmpty);
    turn['passedAfterRetry'] = valid != null;
    turn['infraFailure'] = attempts.any((attempt) => attempt['kind'] != 'ok');
    turn['latencyMs'] = attempts.fold<int>(
      0,
      (sum, attempt) => sum + ((attempt['latencyMs'] as int?) ?? 0),
    );
    final reply = valid?.reply;
    if (reply != null) {
      turn['reply'] = reply.reply;
      turn['charts'] = [
        for (final chart in reply.charts)
          '${chart.exercise} (${chart.metric.wireName}'
              '${context.log?.progress(chart) == null ? ', nothing to draw' : ''})',
      ];
      turn['remember'] = reply.remember;
      turn['followUps'] = reply.followUps;
      final proposal = reply.proposal;
      if (proposal != null) {
        final diff = ProposalDiff.compute(proposal);
        turn['proposal'] = {
          'target': proposal.target.name,
          'newSplitName': proposal.newSplitName,
          'summary': diffSummary(diff),
          'counts': diffCounts(diff),
          'diff': renderDiff(diff, context.snapshot.weightUnit),
        };
      } else {
        turn['proposal'] = null;
      }
    } else {
      // What the chat would still show: the reply read leniently.
      final last = attempts.lastWhere(
        (attempt) => attempt['output'] != null,
        orElse: () => const {},
      );
      turn['reply'] = _lenientReply(last['output'] as String?);
      turn['planUnusable'] = last.isNotEmpty;
    }
    return turn;
  }

  Future<Map<String, dynamic>> _call(CoachRequest request) async {
    var waits = 0;
    while (true) {
      final now = DateTime.now();
      final slot = _nextCall.isAfter(now) ? _nextCall : now;
      _nextCall = slot.add(options.pace);
      await Future<void>.delayed(slot.difference(now));
      calls++;
      final result = await helper.call(
        model: GeminiModel(options.model, thinkingLevel: options.thinking),
        request: request,
      );
      if (result['kind'] != 'rate_limited') {
        if (waits > 0) result['rateLimitWaits'] = waits;
        return result;
      }
      // A per-minute limit clears; a daily one doesn't. Two waits, then stop.
      if (waits == 2 || budgetLeft == 0) {
        dailyLimitHit = true;
        return result;
      }
      waits++;
      stderr.writeln('  429, waiting 65 s');
      await Future<void>.delayed(const Duration(seconds: 65));
    }
  }

  static String? _lenientReply(String? output) {
    if (output == null) return null;
    try {
      final decoded = jsonDecode(output);
      final reply = decoded is Map ? decoded['reply'] : null;
      return reply is String ? reply : null;
    } on FormatException {
      return null;
    }
  }
}

void _printTurn(Map<String, dynamic> turn) {
  final attempts = turn['attempts'] as List;
  final verdict =
      turn['passedFirst'] == true
          ? 'pass'
          : turn['passedAfterRetry'] == true
          ? 'pass after retry'
          : turn['infraFailure'] == true
          ? 'call failed (${attempts.last['kind']} ${attempts.last['status']})'
          : 'FAIL';
  final summary = (turn['proposal'] as Map?)?['summary'] ?? 'no proposal';
  print(
    '${turn['case']} #${turn['rep']}: $verdict, ${turn['latencyMs']} ms, '
    '$summary',
  );
  for (final lookup in turn['lookups'] as List) {
    print('    looked up: ${lookup['asked']} (${lookup['bytes']} bytes)');
  }
  for (final attempt in attempts) {
    for (final error in (attempt['errors'] as List?) ?? const []) {
      print('    $error');
    }
  }
}

/// One Gemini call per request through the app's client: the same prompt,
/// schema, and request shaping, without the fallback.
class _ModelCaller {
  final String _key;
  final GeminiCoachClient _client;

  _ModelCaller(this._key, {String? systemPrompt})
    : _client = GeminiCoachClient(
        keys: _OneKey(_key),
        systemPrompt: systemPrompt ?? kCoachSystemPrompt,
      );

  Future<Map<String, dynamic>> call({
    required GeminiModel model,
    required CoachRequest request,
  }) async {
    final started = DateTime.now();
    int? firstWordsMs;
    final attempt = await _client.attempt(
      _key,
      request,
      model,
      onOutput: (output) {
        if (firstWordsMs == null && CoachPartial.parse(output).reply != '') {
          firstWordsMs = DateTime.now().difference(started).inMilliseconds;
        }
      },
    );
    final latencyMs = DateTime.now().difference(started).inMilliseconds;
    return {
      'kind': switch (attempt.kind) {
        GeminiAttemptKind.rateLimited => 'rate_limited',
        final kind => kind.name,
      },
      'status': attempt.status,
      'latencyMs': latencyMs,
      'firstWordsMs': ?firstWordsMs,
      if (attempt.output != null) 'output': attempt.output,
      if (attempt.kind == GeminiAttemptKind.ok) ...{
        'inputTokens': attempt.inputTokens,
        'outputTokens': attempt.outputTokens,
      },
    };
  }

  void close() => _client.close();
}

class _OneKey implements CoachKeyStore {
  final String _key;

  _OneKey(this._key);

  @override
  Future<String?> read() async => _key;

  @override
  Future<void> write(String key) async {}

  @override
  Future<void> delete() async {}
}
