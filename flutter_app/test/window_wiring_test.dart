import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/process.dart' show RunOutput;
import 'package:maprisma_core_kit/testing.dart' show FakeProcessRunner;
import 'package:maprisma_mail/app.dart';
import 'package:maprisma_mail/home.dart';
import 'package:maprisma_ui/testing.dart';

import 'helpers.dart';

const tilingOn = '[Plugins]\nmaprisma-tilingEnabled=true\n';
const tilingOff = '[Plugins]\nmaprisma-tilingEnabled=false\n';

/// `hyprctl -j clients` / `-j monitors` for this process's window at (300, 200), [floating] or tiled.
FakeProcessRunner fakeHyprctl({bool floating = true}) {
  final clients = '[{"pid": $pid, "floating": $floating, "fullscreen": 0, "at": [300, 200], "size": [1200, 760]}]';
  const monitors = '[{"x": 0, "y": 0, "width": 2560, "height": 1440, "scale": 1.0}]';
  return FakeProcessRunner(fallback: const RunOutput(exitCode: 0, stdout: '', stderr: ''))
    ..on(['hyprctl', '-j', 'clients'], RunOutput(exitCode: 0, stdout: clients, stderr: ''))
    ..on(['hyprctl', '-j', 'monitors'], const RunOutput(exitCode: 0, stdout: monitors, stderr: ''));
}

Directory tempDir() {
  final dir = Directory.systemTemp.createTempSync('mail-desktop-');
  addTearDown(() => dir.deleteSync(recursive: true));
  return dir;
}

/// Resizes the view (didChangeMetrics → the size controller samples geometry at once).
Future<void> resizeView(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  await tester.pump();
}

MailHomeState home(WidgetTester tester) => tester.state<MailHomeState>(find.byType(MailHome));

/// The window's wiring to the runner over the kit's AppWindowEvents and window controllers
/// (kit 0.6.0), with an in-memory channel and a private desktop (never the real config).
void main() {
  testWidgets('start: title, keep, title bar (dark) and, once the accounts are loaded, ready', (tester) async {
    final window = FakeWindowChannel();
    await openWindow(tester, window: window, start: false);
    expect(window.hasHandler, isTrue);
    expect(window.methods, isNot(contains('ready')));
    expect(window.argumentsOf('titlebar'), [true]);
    expect(window.argumentsOf('keep'), [true]);
    expect(window.argumentsOf('title'), ['Maprisma Mail']);
    window.clear();
    final w = await openWindow(tester, window: window);
    expect(w.mail.started, isTrue);
    expect(window.methods.where((m) => m == 'ready'), hasLength(1));
  });

  testWidgets('a light look: titlebar(false); a new desktop look on a light/dark change sends it again', (tester) async {
    final window = FakeWindowChannel();
    Map<String, dynamic> current = lightLook;
    var reads = 0;
    await openWindow(
      tester,
      window: window,
      look: lightLook,
      readLook: () async {
        reads++;
        return current;
      },
    );
    expect(window.argumentsOf('titlebar').last, isFalse);
    window.clear();
    current = darkLook;
    tester.binding.handlePlatformBrightnessChanged();
    await tester.pump();
    await tester.pump();
    expect(reads, 1);
    expect(window.argumentsOf('titlebar'), [true]);
    expect(tester.state<MailAppState>(find.byType(MailApp)).look, darkLook);
  });

  testWidgets('open: a second start\'s words go to the window (--page settings)', (tester) async {
    final window = FakeWindowChannel();
    await openWindow(tester, window: window);
    expect(await window.send('open', ['--page', 'settings']), isNull);
    await settle(tester);
    expect(find.byKey(const ValueKey('settings-page')), findsOneWidget);
  });

  testWidgets('check (through onOther): every account is checked, the answer is null', (tester) async {
    final window = FakeWindowChannel();
    final w = await openWindow(tester, window: window);
    w.fake.calls.clear();
    expect(await window.send('check'), isNull);
    await settle(tester);
    expect(w.fake.calls.where((c) => c == 'mail.check'), hasLength(2));
  });

  testWidgets('unknown runner methods are not swallowed', (tester) async {
    final window = FakeWindowChannel();
    await openWindow(tester, window: window);
    await expectLater(window.send('control'), throwsA(isA<MissingPluginException>()));
  });

  testWidgets('quit-request: a pending resize and the actions waiting for Undo first, then quit-now', (tester) async {
    final window = FakeWindowChannel(geometryAnswer: {'width': 1111, 'height': 777, 'free': true});
    final w = await openWindow(tester, window: window);
    w.mail.actionDelay = const Duration(seconds: 30);
    final first = w.mail.messages.first.id;
    await key(tester, LogicalKeyboardKey.keyE, character: 'e');
    expect(w.fake.folders['imap:me@example.org']!['archive'] ?? const [], isEmpty, reason: 'waiting for Undo');
    await resizeView(tester, const Size(1300, 820));
    window.clear();
    final answer = window.send('quit-request');
    await settle(tester);
    await settle(tester);
    expect(await answer, isNull);
    expect(w.services.settings.read()['window_size'], [1111, 777]);
    expect(w.fake.folders['imap:me@example.org']!['archive']!.map((m) => m.id), [first]);
    expect(window.methods.last, 'quit-now');
    expect(window.methods.where((m) => m == 'quit-now'), hasLength(1));
  });

  testWidgets('a message being written guards the close button; close-request asks, Discard closes', (tester) async {
    final window = FakeWindowChannel();
    await openWindow(tester, window: window);
    await key(tester, LogicalKeyboardKey.keyC, character: 'c');
    expect(window.argumentsOf('guard').last, isTrue);
    await tester.enterText(find.byKey(const ValueKey('compose-subject')), 'Unsent');
    window.clear();
    unawaited(window.send('close-request'));
    await settle(tester);
    expect(find.text('Discard this message?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('discard-keep')));
    await settle(tester);
    expect(window.methods, isNot(contains('close')));
    unawaited(window.send('close-request'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('discard-confirm')));
    await settle(tester);
    expect(window.methods.where((m) => m == 'close'), hasLength(1));
    expect(window.argumentsOf('guard').last, isFalse);
  });

  testWidgets('close-request right after a resize: saved at once (before the 500 ms), then close', (tester) async {
    final window = FakeWindowChannel(geometryAnswer: {'width': 1111, 'height': 777, 'free': true});
    final w = await openWindow(tester, window: window);
    window.clear();
    await resizeView(tester, const Size(1300, 820));
    await tester.pump(const Duration(milliseconds: 100));
    expect(w.services.settings.read()['window_size'], isNull, reason: 'not yet: the 500 ms run');
    await window.send('close-request');
    expect(w.services.settings.read()['window_size'], [1111, 777]);
    expect(window.methods, ['geometry', 'close']);
    await tester.pump(const Duration(milliseconds: 600));
  });

  testWidgets('Esc on the main page hides the window, Ctrl+Q quits through the app\'s channel', (tester) async {
    final window = FakeWindowChannel();
    await openWindow(tester, window: window);
    window.clear();
    await key(tester, LogicalKeyboardKey.escape);
    expect(window.methods, ['hide']);
    window.clear();
    await key(tester, LogicalKeyboardKey.keyQ, ctrl: true);
    expect(window.methods, ['quit']);
    expect(home(tester).session, isNull);
  });

  testWidgets('Settings › Keep checking …: keep(false) to the runner', (tester) async {
    final window = FakeWindowChannel();
    final w = await openWindow(tester, window: window);
    window.clear();
    tester.state<MailAppState>(find.byType(MailApp)).setSetting('keep_running', false);
    await settle(tester);
    expect(window.argumentsOf('keep'), [false]);
    expect(w.services.settings.read()['keep_running'], isFalse);
  });

  testWidgets('a resize is saved as window_size 500 ms later, a size that is not free never', (tester) async {
    final window = FakeWindowChannel(geometryAnswer: {'width': 1200, 'height': 760, 'free': true});
    final w = await openWindow(tester, window: window);
    await resizeView(tester, const Size(1200, 760));
    await tester.pump(const Duration(milliseconds: 400));
    expect(w.services.settings.read()['window_size'], isNull);
    await tester.pump(const Duration(milliseconds: 150));
    expect(w.services.settings.read()['window_size'], [1200, 760]);
    window.geometryAnswer = {'width': 2560, 'height': 1440, 'free': false};
    await resizeView(tester, const Size(1400, 900));
    await tester.pump(const Duration(milliseconds: 600));
    expect(w.services.settings.read()['window_size'], [1200, 760]);
  });

  for (final (name, desktop, kwinrc, floating, saves) in [
    ('KDE, Maprisma Tiling off: saved', 'KDE', tilingOff, true, true),
    ('KDE, Maprisma Tiling on: not saved (the script sizes the window)', 'KDE', tilingOn, true, false),
    ('COSMIC: saved', 'COSMIC', tilingOn, true, true),
    ('Hyprland, floating: saved', 'Hyprland', null, true, true),
    ('Hyprland, tiled: not saved', 'Hyprland', null, false, false),
  ]) {
    testWidgets('size per desktop — $name', (tester) async {
      final runner = fakeHyprctl(floating: floating);
      final window = FakeWindowChannel(geometryAnswer: {'width': 1200, 'height': 760, 'free': true});
      final w = await openWindow(
        tester,
        window: window,
        windowEnvironment: privateDesktop(tempDir(), desktop, kwinrc: kwinrc),
        windowProcessRunner: runner,
      );
      await resizeView(tester, const Size(1200, 760));
      await tester.pump(const Duration(milliseconds: 600));
      expect(w.services.settings.read()['window_size'], saves ? [1200, 760] : isNull);
      final asked = runner.argvs.any((a) => a.join(' ') == 'hyprctl -j clients');
      expect(asked, desktop == 'Hyprland', reason: 'hyprctl (faked) only on Hyprland');
    });
  }

  testWidgets('Hyprland: the saved place is restored on start and the place is kept on hiding', (tester) async {
    final runner = fakeHyprctl();
    final w = await openWindow(
      tester,
      window: FakeWindowChannel(),
      settings: const {
        'window_position': [10, 20],
      },
      windowEnvironment: privateDesktop(tempDir(), 'Hyprland', live: true),
      windowProcessRunner: runner,
    );
    await tester.pump(const Duration(milliseconds: 100));
    final moves = [
      for (final a in runner.argvs)
        if (a.length == 3 && a[1] == 'eval') a[2],
    ];
    expect(moves, hasLength(1));
    expect(moves.single, contains('x = 10, y = 20'));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(w.services.settings.read()['window_position'], [300, 200]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the app gone: the handler is removed', (tester) async {
    final window = FakeWindowChannel();
    await openWindow(tester, window: window);
    await tester.pumpWidget(const SizedBox());
    expect(window.hasHandler, isFalse);
  });
}
