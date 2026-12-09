import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_ui/errors.dart' show installMaprismaErrorHandlers;
import 'package:maprisma_ui/voice.dart';
import 'package:maprisma_ui/window.dart' show WindowSizeController;

import 'app.dart';
import 'services.dart';
import 'window.dart';

/// `maprisma-mail [--compose | --check | --page settings]`: the window (`--toggle`, the bar
/// icon's click, is the runner's own). The backend (`omamail serve`, bundled as bin/omamail) starts
/// with it and ends with it; MAPRISMA_MAIL_BACKEND names another build.
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  installMaprismaErrorHandlers(appId: 'maprisma-mail');
  final paths = MailPaths.fromEnvironment();
  final settings = SettingsStore(paths.settingsFile).read();
  configureLanguage(settings['language'] as String?);
  privateFilesMessageFormatter = trf;
  VoiceInput.formatMessage = trf;
  // Rule 5a: the window opens at the size the user left it, before the first frame shows it.
  unawaited(WindowSizeController.restore(appWindow, settings['window_size']));
  final look = await readDesktopLook(
    desktop: detectDesktop(Platform.environment, 'MAPRISMA_MAIL_DESKTOP'),
  ).catchError((_) => <String, dynamic>{});
  final services = await MailServices.start(paths: paths);
  runApp(MailApp(services: services, look: look, words: args, barState: BarStateFile.fromEnvironment(), startUpdater: true));
  unawaited(services.mail.start());
}
