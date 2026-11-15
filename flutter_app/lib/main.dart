import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'app.dart';
import 'services.dart';
import 'window.dart';
import 'window_size.dart';

/// `maprisma-mail [--compose | --check | --page settings]`: the window (`--toggle`, the bar
/// icon's click, is the runner's own). The backend (`omamail serve`, bundled as bin/omamail) starts
/// with it and ends with it; MAPRISMA_MAIL_BACKEND names another build.
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final paths = MailPaths.fromEnvironment();
  final settings = SettingsStore(paths.settingsFile).read();
  configureLanguage(settings['language'] as String?);
  // Rule 5a: the window opens at the size the user left it, before the first frame shows it.
  final size = parseWindowSize(settings['window_size']);
  if (size != null) unawaited(AppWindow.resize(size.$1, size.$2));
  final look = await desktopLook(LookContext()).catchError((_) => <String, dynamic>{});
  final services = await MailServices.start(paths: paths);
  runApp(MailApp(services: services, look: look, words: args, barState: BarStateFile.fromEnvironment()));
  unawaited(services.mail.start());
}
