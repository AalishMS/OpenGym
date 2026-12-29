import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../theme/spacing.dart';

/// The Coach's words with the little formatting it is allowed: **bold**
/// figures, bullets and numbered steps. Anything else a model adds, such as a
/// heading or backticks, loses its marks and keeps its text.
///
/// It also draws a reply that is still being written: a mark that hasn't been
/// closed yet formats what there is, so no asterisk flashes past.
class CoachRichText extends StatelessWidget {
  final String text;

  const CoachRichText(this.text, {super.key});

  static final RegExp _bullet = RegExp(r'^\s*[-*•]\s+(.*)$');
  static final RegExp _step = RegExp(r'^\s*(\d{1,2})[.)]\s+(.*)$');
  static final RegExp _heading = RegExp(r'^\s*#{1,6}\s+(.*)$');

  /// A bullet or bold mark with nothing after it yet.
  static final RegExp _unfinished = RegExp(r'(^|\n)\s*[-*•#]{1,2}\s*$');

  /// A bullet the model ran on from the sentence before it: `growth.- Your`.
  static final RegExp _runOn = RegExp(r'(?<=[.!?:])- (?=[A-Z*])');

  /// A figure and its unit, which stay on one line.
  static final RegExp _figure = RegExp(r'(\d) (?=(?:kg|lbs?)\b)');

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyLarge?.copyWith(
      color: textPrimaryColor(context),
      height: 1.5,
    );
    final blocks = <Widget>[];
    final paragraph = <String>[];

    void add(Widget block, {double gap = AppSpacing.sm}) {
      if (blocks.isNotEmpty) blocks.add(SizedBox(height: gap));
      blocks.add(block);
    }

    void flush() {
      if (paragraph.isEmpty) return;
      add(Text.rich(_inline(paragraph.join('\n'), style)));
      paragraph.clear();
    }

    var afterItem = false;
    void item(String marker, String content) {
      flush();
      add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(
              excluding: marker == '•',
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: AppSpacing.lg),
                child: Text(
                  marker,
                  style: style?.copyWith(color: accentColor(context)),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Expanded(child: Text.rich(_inline(content, style))),
          ],
        ),
        gap: afterItem ? AppSpacing.xs : AppSpacing.sm,
      );
      afterItem = true;
    }

    final lines = text
        .replaceAll(_runOn, '\n- ')
        .replaceAll(_unfinished, '')
        .replaceAllMapped(_figure, (match) => '${match[1]}\u00A0')
        .split('\n');
    for (final line in lines) {
      if (_bullet.firstMatch(line) case final match?) {
        item('•', match.group(1)!);
      } else if (_step.firstMatch(line) case final match?) {
        item('${match.group(1)}.', match.group(2)!);
      } else if (_heading.firstMatch(line) case final match?) {
        flush();
        afterItem = false;
        add(Text.rich(_inline('**${match.group(1)!}**', style)));
      } else if (line.trim().isEmpty) {
        flush();
        afterItem = false;
      } else {
        afterItem = false;
        paragraph.add(line.trim());
      }
    }
    flush();
    if (blocks.length == 1) return blocks.single;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: blocks,
    );
  }

  /// `**bold**` and `__bold__`, with stray marks and backticks dropped.
  static TextSpan _inline(String text, TextStyle? style) {
    final parts = text.replaceAll('`', '').split(RegExp(r'\*\*|__'));
    if (parts.length == 1) return TextSpan(text: parts.single, style: style);
    return TextSpan(
      style: style,
      children: [
        for (final (index, part) in parts.indexed)
          if (part.isNotEmpty)
            TextSpan(
              text: part,
              style:
                  index.isOdd
                      ? const TextStyle(fontWeight: FontWeight.w700)
                      : null,
            ),
      ],
    );
  }
}
