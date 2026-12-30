// Screenshot-only entrypoint. Build with the skill's offline debug flags.
import 'package:flutter/widgets.dart';

import 'package:gymapp/main.dart' as app;
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/services/tutorial_preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Settle the settings a new install decides at first launch while this
  // still looks like one: once the intro is finished it reads as an older
  // install, which keeps plan colours in workouts on.
  await TutorialPreferences.loadIntroPending();
  await SettingsProvider.resolveStoredPlanColors();
  await TutorialPreferences.finishIntro(skipTutorial: true);
  app.main();
}
