import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_mail/app.dart';
import 'package:maprisma_mail/services.dart';
import 'package:maprisma_mail/setup_page.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';
import 'package:maprisma_core_kit/process.dart' as kit show ProcessRunner;
import 'package:maprisma_core_kit/testing.dart' show FakeProcessRunner;
import 'package:maprisma_ui/window.dart' show WindowChannelApi;

/// A window on the in-memory backend, with its settings in a temporary file.
final class TestWindow {
  TestWindow(this.fake, this.services, this.dir);
  final FakeMailBackend fake;
  final MailServices services;
  final Directory dir;
  MailController get mail => services.mail;
}

/// A dark palette like a Maprisma Theme scheme (the layout skill's test look).
const darkLook = {
  'desktop': 'hyprland',
  'colors': {'background': '#231a13', 'accent': '#e78a4e', 'foreground': '#e8d5b7', 'muted': '#928374', 'selection': '#3c3836', 'red': '#ea6962', 'yellow': '#d8a657', 'green': '#a9b665', 'orange': '#e78a4e'},
  'rounding': 10,
  'is_dark': true,
};

/// A light KDE-like palette.
const lightLook = {
  'desktop': 'kde',
  'colors': {'background': '#eff0f1', 'accent': '#3daee9', 'foreground': '#232627', 'muted': '#707d8a', 'selection': '#d6ecf8', 'red': '#da4453', 'yellow': '#f67400', 'green': '#27ae60'},
  'rounding': 8,
  'is_dark': false,
};

Future<TestWindow> openWindow(WidgetTester tester, {FakeMailBackend? backend, Map<String, dynamic> look = darkLook, Size size = const Size(1280, 800), Map<String, Object?> settings = const {}, bool start = true, MailAi Function(Directory dir, SettingsStore store)? ai, void Function(String url)? openUrl, OAuthClientStore? clients, Future<void> Function(Duration)? signInPause, List<String> words = const [], BarStateFile? barState, Future<void> Function(String path)? openExternal, Future<void> Function(String path, AttachmentApp app)? openWithApp, Future<List<AttachmentApp>> Function()? discoverApps, WindowChannelApi? window, Map<String, String>? windowEnvironment, kit.ProcessRunner? windowProcessRunner, Future<Map<String, dynamic>> Function()? readLook}) async {
  configureLanguage('en');
  // Never the network: the lookup by address finds nothing unless a test says otherwise.
  SetupPageState.lookup = (_) async => null;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fake = backend ?? demoBackend();
  final dir = Directory.systemTemp.createTempSync('mail-widget-');
  addTearDown(() => dir.deleteSync(recursive: true));
  final store = SettingsStore('${dir.path}/settings.json');
  settings.forEach(store.set);
  final api = MailApi(fake);
  final mail = MailController(
    api: api,
    notifications: fake.notifications,
    undoSeconds: store.read()['undo_seconds'] as int,
    openExternal: openExternal ?? (_) async {},
    openWithApp: openWithApp ?? (_, _) async {},
    attachmentAppFor: (type) => attachmentAppsFromSettings(store.read())[type],
  );
  final services = MailServices(
    mail: mail,
    discoverApps: discoverApps ?? () async => const [],
    setup: AccountSetup(
      api,
      clearRegistry: (stillCurrent) async {
        if (!await stillCurrent()) return false;
        fake.registry = {'version': 1, 'accounts': [], 'activeId': ''};
        return true;
      },
      clients: clients,
      // A browser sign-in polls in test time (pump advances it), never for real seconds.
      pause: signInPause ?? (d) => Future<void>.delayed(const Duration(milliseconds: 50)),
    ),
    // Links never reach a real browser in tests.
    openUrl: openUrl ?? (_) {},
    settings: store,
    readLook: readLook ?? () async => look,
    ai: ai?.call(dir, store),
    stateHome: '${dir.path}/state-home',
  );
  final w = TestWindow(fake, services, dir);
  // never the real desktop: a private COSMIC home (no Maprisma Tiling, no Hyprland) and no hyprctl
  await tester.pumpWidget(
    MailApp(
      key: UniqueKey(),
      services: services,
      look: look,
      relook: null,
      screenshots: '${dir.path}/shots',
      words: words,
      barState: barState,
      window: window,
      windowEnvironment: windowEnvironment ?? privateDesktop(dir, 'COSMIC'),
      windowProcessRunner: windowProcessRunner ?? FakeProcessRunner(),
    ),
  );
  if (start) {
    await tester.runAsync(() => mail.start());
    await tester.pumpAndSettle();
  }
  return w;
}

/// Lets the fake backend answer (its calls wait a microtask) and the frames settle.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Future<void> key(WidgetTester tester, LogicalKeyboardKey key, {bool shift = false, bool ctrl = false, bool alt = false, String? character}) async {
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyEvent(key, character: character);
  if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await settle(tester);
}

/// A private desktop environment under [dir] (never the real config): [desktop] as
/// XDG_CURRENT_DESKTOP, its own XDG folders, optionally a kwinrc; FLUTTER_TEST unless [live]
/// (then a Hyprland place keeper is active).
Map<String, String> privateDesktop(Directory dir, String desktop, {String? kwinrc, bool live = false}) {
  final home = '${dir.path}/desktop-$desktop';
  final env = {
    'HOME': home,
    'XDG_CONFIG_HOME': '$home/.config',
    'XDG_DATA_HOME': '$home/.local/share',
    'XDG_STATE_HOME': '$home/.local/state',
    'XDG_CURRENT_DESKTOP': desktop,
    if (!live) 'FLUTTER_TEST': 'true',
  };
  Directory(env['XDG_CONFIG_HOME']!).createSync(recursive: true);
  Directory(env['XDG_DATA_HOME']!).createSync(recursive: true);
  if (kwinrc != null) File('${env['XDG_CONFIG_HOME']}/kwinrc').writeAsStringSync(kwinrc);
  return env;
}
