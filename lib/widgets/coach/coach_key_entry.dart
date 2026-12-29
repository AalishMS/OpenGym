import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../providers/coach_provider.dart';
import '../../theme/app_theme.dart';
import '../../theme/breakpoints.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../app_button.dart';
import '../motion/app_modals.dart';

/// Where a user creates a Gemini API key. Free, and a Google account is all
/// it takes.
final Uri kAiStudioKeyUri = Uri.parse('https://aistudio.google.com/apikey');

typedef KeyPageLauncher = Future<bool> Function(Uri uri);

Future<bool> _launchKeyPage(Uri uri) =>
    launchUrl(uri, mode: LaunchMode.externalApplication);

/// The field for pasting a key, with its `Save key` button. Saves through
/// [CoachProvider.saveKey], which keeps the key in secure storage.
class CoachKeyForm extends StatefulWidget {
  /// The button's label: `Save key`, or `Replace key` when one exists.
  final String actionLabel;
  final VoidCallback? onSaved;

  const CoachKeyForm({this.actionLabel = 'Save key', this.onSaved, super.key});

  @override
  State<CoachKeyForm> createState() => _CoachKeyFormState();
}

class _CoachKeyFormState extends State<CoachKeyForm> {
  final TextEditingController _controller = TextEditingController();
  bool _hidden = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      if (_error != null) setState(() => _error = null);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (text == null || text.isEmpty || !mounted) return;
    _controller.text = text;
  }

  Future<void> _save() async {
    if (_saving) return;
    final coach = context.read<CoachProvider>();
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await coach.saveKey(_controller.text);
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _saving = false;
        _error = error;
      });
      return;
    }
    // Don't keep a credential in a field that outlives the save.
    _controller.clear();
    setState(() => _saving = false);
    widget.onSaved?.call();
  }

  @override
  Widget build(BuildContext context) {
    final secondary = textSecondaryColor(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('coach-key-input'),
          controller: _controller,
          obscureText: _hidden,
          enabled: !_saving,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.visiblePassword,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _save(),
          // Room for the button under it above the keyboard.
          scrollPadding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
          decoration: InputDecoration(
            labelText: 'Google AI Studio key',
            hintText: 'Paste your key',
            errorText: _error,
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: const ValueKey('coach-key-visibility'),
                  tooltip: _hidden ? 'Show key' : 'Hide key',
                  onPressed: () => setState(() => _hidden = !_hidden),
                  icon: Icon(
                    _hidden ? LucideIcons.eye : LucideIcons.eyeOff,
                    size: 18,
                    color: secondary,
                  ),
                ),
                IconButton(
                  key: const ValueKey('coach-key-paste'),
                  tooltip: 'Paste',
                  onPressed: _saving ? null : _paste,
                  icon: Icon(
                    LucideIcons.clipboardPaste,
                    size: 18,
                    color: secondary,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        AppButton.primary(
          key: const ValueKey('coach-key-save'),
          label: widget.actionLabel,
          onPressed: _saving ? null : _save,
        ),
      ],
    );
  }
}

/// What the Coach shows until a key is saved: why it needs one, where to get
/// it, and the field to paste it into.
class CoachKeyIntro extends StatelessWidget {
  final KeyPageLauncher? openLink;

  const CoachKeyIntro({this.openLink, super.key});

  static const List<String> _steps = [
    'Open Google AI Studio and sign in with a Google account.',
    'Create an API key. The free tier is enough for the Coach.',
    'Paste it below.',
  ];

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final primary = textPrimaryColor(context);
    final secondary = textSecondaryColor(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: Breakpoints.expanded),
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.xl,
            AppSpacing.lg,
            AppSpacing.xl,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(
                  'Add your own key',
                  style: textTheme.headlineMedium?.copyWith(color: primary),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                'The Coach runs on your own free Google AI Studio key. '
                "OpenGym doesn't provide one, and never sees yours.",
                style: textTheme.bodyMedium?.copyWith(color: secondary),
              ),
              const SizedBox(height: AppSpacing.xl),
              for (var index = 0; index < _steps.length; index++)
                _Step(number: index + 1, text: _steps[index]),
              const SizedBox(height: AppSpacing.md),
              Align(
                alignment: Alignment.centerLeft,
                child: AppButton.tonal(
                  key: const ValueKey('coach-key-link'),
                  label: 'Get a free key',
                  icon: const Icon(LucideIcons.externalLink, size: 18),
                  onPressed:
                      () => (openLink ?? _launchKeyPage)(kAiStudioKeyUri),
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
              const CoachKeyForm(),
              const SizedBox(height: AppSpacing.lg),
              Text(
                'Your key stays on this device, in its secure storage, until '
                'you remove it or sign out. It is never backed up or synced. '
                'When you ask the Coach something, '
                'your message, your plans and the workouts it needs go '
                'straight from this phone to Google, under your key and '
                "Google's terms.",
                style: textTheme.bodySmall?.copyWith(color: secondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  final int number;
  final String text;

  const _Step({required this.number, required this.text});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: Container(
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: accentMutedColor(context),
                borderRadius: AppRadius.badge,
              ),
              child: Text(
                '$number',
                style: textTheme.labelMedium?.copyWith(
                  color: accentOnMutedColor(context),
                ),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              text,
              style: textTheme.bodyMedium?.copyWith(
                color: textPrimaryColor(context),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Changes or removes the saved key. Opened from Settings and from a failure
/// line the key caused.
Future<void> showCoachKeySheet(BuildContext context) {
  final coach = context.read<CoachProvider>();
  coach.loadKey();
  return showAppSheet<void>(
    context: context,
    backgroundColor: surfaceColor(context),
    shape: const RoundedRectangleBorder(borderRadius: AppRadius.sheet),
    isScrollControlled: true,
    builder:
        (sheetContext) => ChangeNotifierProvider<CoachProvider>.value(
          value: coach,
          child: const CoachKeySheet(),
        ),
  );
}

class CoachKeySheet extends StatelessWidget {
  const CoachKeySheet({super.key});

  @override
  Widget build(BuildContext context) {
    final coach = context.watch<CoachProvider>();
    final textTheme = Theme.of(context).textTheme;
    final secondary = textSecondaryColor(context);
    final saved = coach.keyState == CoachKeyState.present;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.xl,
          AppSpacing.xl,
          AppSpacing.lg + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                'Coach key',
                style: textTheme.titleLarge?.copyWith(
                  color: textPrimaryColor(context),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              saved
                  ? 'A key is saved on this device, in its secure storage. '
                      'Paste a new one to replace it.'
                  : 'No key is saved. Create a free one in Google AI Studio, '
                      'then paste it here.',
              style: textTheme.bodyMedium?.copyWith(color: secondary),
            ),
            if (!saved) ...[
              const SizedBox(height: AppSpacing.sm),
              Align(
                alignment: Alignment.centerLeft,
                child: AppButton.text(
                  label: 'Get a free key',
                  icon: const Icon(LucideIcons.externalLink, size: 18),
                  onPressed: () => _launchKeyPage(kAiStudioKeyUri),
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.lg),
            CoachKeyForm(
              actionLabel: saved ? 'Replace key' : 'Save key',
              onSaved: () => Navigator.of(context).pop(),
            ),
            if (saved) ...[
              const SizedBox(height: AppSpacing.sm),
              AppButton.destructive(
                key: const ValueKey('coach-key-remove'),
                label: 'Remove key',
                onPressed: () async {
                  final navigator = Navigator.of(context);
                  final messenger = ScaffoldMessenger.of(context);
                  if (await coach.removeKey()) {
                    navigator.pop();
                  } else {
                    messenger.showSnackBar(
                      const SnackBar(
                        content: Text(
                          "The key couldn't be removed. Try again.",
                        ),
                      ),
                    );
                  }
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}
