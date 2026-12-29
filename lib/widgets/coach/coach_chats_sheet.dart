import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../models/coach_chat.dart';
import '../../providers/coach_provider.dart';
import '../../theme/app_theme.dart';
import '../../theme/spacing.dart';
import '../../utils/statistics_format.dart';
import '../app_button.dart';
import '../motion/app_modals.dart';
import '../sheet_kit.dart';

/// Earlier chats about this split, to open or delete.
Future<void> showCoachChatsSheet(BuildContext context) {
  final coach = context.read<CoachProvider>();
  return showFormSheet<void>(
    context,
    (_) => ChangeNotifierProvider<CoachProvider>.value(
      value: coach,
      child: const CoachChatsSheet(),
    ),
  );
}

class CoachChatsSheet extends StatelessWidget {
  const CoachChatsSheet({super.key});

  Future<void> _deleteAll(BuildContext context) async {
    final coach = context.read<CoachProvider>();
    final navigator = Navigator.of(context);
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder:
          (dialog) => AlertDialog(
            title: const Text('Delete all chats?'),
            content: const Text(
              'This deletes your chats with the Coach in every split. Your '
              'plans and what you wrote in About you stay.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialog).pop(false),
                child: const Text('Cancel'),
              ),
              TextButton(
                key: const ValueKey('coach-chats-delete-confirm'),
                onPressed: () => Navigator.of(dialog).pop(true),
                style: TextButton.styleFrom(
                  foregroundColor: errorColor(dialog),
                ),
                child: const Text('Delete'),
              ),
            ],
          ),
    );
    if (confirmed != true) return;
    await coach.deleteAllChats();
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final coach = context.watch<CoachProvider>();
    final chats = coach.chats;
    return SheetFrame(
      header: const SheetHeader(
        title: 'Past chats',
        description: 'Kept only on this device.',
      ),
      body:
          chats.isEmpty
              ? Text(
                'No other chats about this split.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: textSecondaryColor(context),
                ),
              )
              : SettingGroup(
                children: [
                  for (final chat in chats)
                    _ChatRow(
                      key: ValueKey('coach-past-${chat.id}'),
                      chat: chat,
                      onOpen: () {
                        coach.openChat(chat);
                        Navigator.of(context).pop();
                      },
                      onDelete: () => coach.deleteChat(chat),
                    ),
                ],
              ),
      actions: SheetActions(
        secondary: AppButton.destructive(
          key: const ValueKey('coach-chats-delete-all'),
          label: 'Delete all',
          onPressed: () => _deleteAll(context),
        ),
        primary: AppButton.primary(
          label: 'Done',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
    );
  }
}

class _ChatRow extends StatelessWidget {
  final CoachChat chat;
  final VoidCallback onOpen;
  final VoidCallback onDelete;

  const _ChatRow({
    required this.chat,
    required this.onOpen,
    required this.onDelete,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final secondary = textSecondaryColor(context);
    return Row(
      children: [
        Expanded(
          child: MergeSemantics(
            child: Semantics(
              button: true,
              child: InkWell(
                onTap: onOpen,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        chat.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleMedium?.copyWith(
                          color: textPrimaryColor(context),
                        ),
                      ),
                      Text(
                        formatStatisticsDate(chat.updatedAt),
                        style: textTheme.bodySmall?.copyWith(color: secondary),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: 'Delete chat',
          onPressed: onDelete,
          icon: Icon(LucideIcons.trash2, size: 18, color: secondary),
        ),
      ],
    );
  }
}
