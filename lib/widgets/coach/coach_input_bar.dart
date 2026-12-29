import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../services/coach/coach_request.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../motion/collapsible.dart';
import '../motion/state_switcher.dart';
import 'coach_chat_entry.dart';

/// Where the user writes to the Coach: photos to go with the message, the
/// message, and a button that sends it, or stops the answer on its way.
class CoachInputBar extends StatelessWidget {
  /// Long enough to paste a whole program.
  static const int maxLength = 6000;

  final TextEditingController controller;
  final FocusNode? focusNode;
  final List<CoachImage> photos;
  final bool sending;

  /// Null while there is nothing to send.
  final VoidCallback? onSend;
  final VoidCallback onStop;

  /// Null once no more photos fit.
  final VoidCallback? onAddPhoto;
  final ValueChanged<CoachImage> onRemovePhoto;

  const CoachInputBar({
    required this.controller,
    required this.sending,
    required this.onSend,
    required this.onStop,
    required this.onAddPhoto,
    required this.onRemovePhoto,
    this.focusNode,
    this.photos = const [],
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final secondary = textSecondaryColor(context);
    return Container(
      decoration: BoxDecoration(
        color: backgroundColor(context),
        border: Border(top: BorderSide(color: hairlineColor(context))),
      ),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppSpacing.sm,
        AppSpacing.sm,
        AppSpacing.sm,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Collapsible(
            open: photos.isNotEmpty,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm,
                AppSpacing.xs,
                AppSpacing.sm,
                AppSpacing.sm,
              ),
              child: Wrap(
                spacing: AppSpacing.sm,
                children: [
                  for (final (index, photo) in photos.indexed)
                    _PhotoToSend(
                      key: ObjectKey(photo),
                      photo: photo,
                      label: 'Photo ${index + 1} of ${photos.length}',
                      onRemove: () => onRemovePhoto(photo),
                    ),
                ],
              ),
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              IconButton(
                key: const ValueKey('coach-add-photo'),
                tooltip: 'Add a photo of a program',
                onPressed: onAddPhoto,
                icon: Icon(
                  LucideIcons.imagePlus,
                  size: 20,
                  color: onAddPhoto == null ? null : secondary,
                ),
              ),
              Expanded(
                child: TextField(
                  key: const ValueKey('coach-input'),
                  controller: controller,
                  focusNode: focusNode,
                  minLines: 1,
                  maxLines: 5,
                  maxLength: maxLength,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => onSend?.call(),
                  decoration: const InputDecoration(
                    hintText: 'Ask about your training',
                    counterText: '',
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              _SendButton(sending: sending, onSend: onSend, onStop: onStop),
            ],
          ),
        ],
      ),
    );
  }
}

class _PhotoToSend extends StatelessWidget {
  final CoachImage photo;
  final String label;
  final VoidCallback onRemove;

  const _PhotoToSend({
    required this.photo,
    required this.label,
    required this.onRemove,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    // The photo sits in from the corner, so the button over it keeps a full
    // target.
    return SizedBox(
      width: 88,
      height: 80,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            bottom: 0,
            child: CoachPhoto(image: photo, label: label, size: 64),
          ),
          Positioned(
            top: 0,
            right: 0,
            child: IconButton(
              tooltip: 'Remove photo',
              onPressed: onRemove,
              icon: Container(
                padding: const EdgeInsets.all(AppSpacing.xxs),
                decoration: BoxDecoration(
                  color: controlFillColor(context),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  LucideIcons.x,
                  size: 14,
                  color: textPrimaryColor(context),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SendButton extends StatelessWidget {
  final bool sending;
  final VoidCallback? onSend;
  final VoidCallback onStop;

  const _SendButton({
    required this.sending,
    required this.onSend,
    required this.onStop,
  });

  @override
  Widget build(BuildContext context) {
    final ready = !sending && onSend != null;
    final action = sending ? onStop : onSend;
    return SizedBox.square(
      dimension: 48,
      // The ground eases between quiet and the accent as the message empties
      // and fills, while the arrow crosses with it, or to a stop mark while
      // an answer is on its way.
      child: TweenAnimationBuilder<Color?>(
        tween: ColorTween(
          end: ready ? accentFillColor(context) : controlFillColor(context),
        ),
        duration: AppMotion.of(context, AppMotion.quick),
        curve: AppMotion.curve,
        builder:
            (context, ground, child) => Material(
              color: ground,
              borderRadius: AppRadius.button,
              child: child,
            ),
        child: InkWell(
          key: const ValueKey('coach-send'),
          onTap: action,
          borderRadius: AppRadius.button,
          child: Semantics(
            button: true,
            enabled: action != null,
            label: sending ? 'Stop' : 'Send',
            child: Center(
              child: StateSwitcher(
                alignment: Alignment.center,
                child:
                    sending
                        ? Icon(
                          LucideIcons.square,
                          key: const ValueKey('sending'),
                          size: 18,
                          color: textPrimaryColor(context),
                        )
                        : Icon(
                          LucideIcons.arrowUp,
                          key: ValueKey(ready),
                          size: 20,
                          color:
                              ready
                                  ? onAccentColor(context)
                                  : textSecondaryColor(context),
                        ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
