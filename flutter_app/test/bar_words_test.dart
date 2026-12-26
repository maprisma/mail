// The bar icon's words (`--compose`, `--check`, `--page settings`; the runner hands a second
// start's to Dart) and the state file the bar reads (unread count, accounts' state).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_mail/app.dart';
import 'package:maprisma_mail/home.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'helpers.dart';

MailHomeState home(WidgetTester tester) => tester.state<MailHomeState>(find.byType(MailHome));

/// What the runner sends on "maprisma-mail/window" (a second start's words, a --check).
Future<void> fromRunner(WidgetTester tester, String method, [Object? args]) async {
  const codec = StandardMethodCodec();
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage('maprisma-mail/window', codec.encodeMethodCall(MethodCall(method, args)), (_) {});
  await settle(tester);
}

void main() {
  testWidgets('Codex review: the runner hears "ready" once, only after the accounts are loaded', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('maprisma-mail/window'), (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('maprisma-mail/window'), null));
    final w = await openWindow(tester, start: false);
    await tester.pump();
    expect(calls, isNot(contains('ready')), reason: 'not before the mail has started');
    // a --check before then waits too (the window shows a spinner meanwhile: no settling)
    const codec = StandardMethodCodec();
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage('maprisma-mail/window', codec.encodeMethodCall(const MethodCall('check')), (_) {});
    await tester.pump();
    expect(w.fake.calls, isNot(contains('mail.check')));
    w.fake.calls.clear();
    await tester.runAsync(() => w.mail.start());
    await settle(tester);
    expect(calls.where((c) => c == 'ready'), hasLength(1));
    expect(w.mail.accounts, isNotEmpty);
    // the start's own watch checks each account once; the waiting --check then checks both again,
    // after the accounts list was read
    expect(w.fake.calls.where((c) => c == 'mail.check'), hasLength(4), reason: 'the waiting --check ran for both accounts');
    expect(w.fake.calls.lastIndexOf('mail.check'), greaterThan(w.fake.calls.indexOf('accounts.list')));
    w.fake.notify('mail.updated', {'accountId': 'imap:me@example.org', 'estimate': 1, 'checkedAt': 7, 'error': ''});
    await settle(tester);
    expect(calls.where((c) => c == 'ready'), hasLength(1), reason: 'said once');
    await tester.pump(const Duration(seconds: 1)); // the quiet reload's timer
    await settle(tester);
  });

  testWidgets('Settings › Keep checking … tells the runner (on by default; off: the close button quits)', (tester) async {
    final keep = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('maprisma-mail/window'), (call) async {
      if (call.method == 'keep') keep.add(call.arguments);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('maprisma-mail/window'), null));
    if (Platform.isWindows) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('maprisma/tray'), (call) async {
        if (call.method == 'getState' || call.method == 'setTrayEnabled' || call.method == 'setAutostartEnabled') {
          return {'trayEnabled': false, 'autostartEnabled': false, 'supported': true};
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('maprisma/tray'), null));
    }
    final w = await openWindow(tester);
    expect(keep, [true], reason: 'told once, on by default');
    await tester.tap(find.byKey(const ValueKey('nav-settings')));
    await settle(tester);
    if (!Platform.isWindows) {
      await Scrollable.ensureVisible(tester.element(find.byKey(const ValueKey('settings-keep-running'))), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('settings-keep-running')), matching: find.byType(Switch)));
      await settle(tester);
      expect(keep, [true, false]);
      expect(w.services.settings.read()['keep_running'], isFalse);
    } else {
      await Scrollable.ensureVisible(tester.element(find.byKey(const ValueKey('settings-windows-tray-permanent'))), alignment: .5);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-windows-tray-permanent')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-windows-tray-autostart')), findsOneWidget);
    }
  });

  testWidgets('Ctrl+Q asks the runner to quit; not while a message is being written', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('maprisma-mail/window'), (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('maprisma-mail/window'), null));
    await openWindow(tester);
    await key(tester, LogicalKeyboardKey.keyQ, ctrl: true);
    expect(calls.where((c) => c == 'quit'), hasLength(1));
    await key(tester, LogicalKeyboardKey.keyC, character: 'c');
    expect(home(tester).session, isNotNull);
    await key(tester, LogicalKeyboardKey.keyQ, ctrl: true);
    expect(calls.where((c) => c == 'quit'), hasLength(1), reason: 'the message being written stays');
  });

  testWidgets('quitting: the runner\'s quit-request sends what waits for Undo, then quit-now', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('maprisma-mail/window'), (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('maprisma-mail/window'), null));
    final w = await openWindow(tester);
    w.mail.actionDelay = const Duration(seconds: 30);
    final first = w.mail.messages.first.id;
    await key(tester, LogicalKeyboardKey.keyE, character: 'e');
    expect(w.fake.folders['imap:me@example.org']!['archive'] ?? const [], isEmpty, reason: 'waiting for Undo');
    // not awaited: the handler waits for the fake backend, which settle() lets answer
    unawaited(tester.binding.defaultBinaryMessenger.handlePlatformMessage('maprisma-mail/window', const StandardMethodCodec().encodeMethodCall(const MethodCall('quit-request')), (_) {}));
    await settle(tester);
    await settle(tester);
    expect(w.fake.folders['imap:me@example.org']!['archive']!.map((m) => m.id), [first]);
    expect(calls.last, 'quit-now');
  });

  testWidgets('a first start with --compose opens a new message once the accounts are there', (tester) async {
    await openWindow(tester, words: const ['--compose']);
    await settle(tester);
    expect(home(tester).session, isNotNull);
    expect(find.byKey(const ValueKey('compose-from')), findsOneWidget);
  });

  testWidgets('a second start: --page settings, then --compose; a message being written stays', (tester) async {
    await openWindow(tester);
    await fromRunner(tester, 'open', ['--page', 'settings']);
    expect(home(tester).page, SidePage.settings);
    await fromRunner(tester, 'open', ['--compose']);
    final first = home(tester).session;
    expect(first, isNotNull);
    expect(home(tester).page, SidePage.none);
    await fromRunner(tester, 'open', ['--page', 'settings']);
    await fromRunner(tester, 'open', ['--compose']);
    expect(identical(home(tester).session, first), isTrue, reason: 'not replaced: brought to the front');
    expect(home(tester).page, SidePage.none);
  });

  testWidgets('--check (the runner\'s "check") checks every account', (tester) async {
    final w = await openWindow(tester);
    w.fake.calls.clear();
    w.fake.callParams.clear();
    await fromRunner(tester, 'check');
    final checked = [for (var i = 0; i < w.fake.calls.length; i++) if (w.fake.calls[i] == 'mail.check') w.fake.callParams[i]['accountId']];
    expect(checked, ['imap:me@example.org', 'jmap:robin@fastmail.example']);
  });

  testWidgets('the bar state: written with the unread count and the accounts\' state, gone with the window', (tester) async {
    final dir = Directory.systemTemp.createTempSync('mail-bar-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final bar = BarStateFile('${dir.path}/maprisma-mail', processId: 4242, processStart: 777);
    final w = await openWindow(tester, barState: bar);
    Map<String, dynamic> read() => jsonDecode(File(bar.path).readAsStringSync()) as Map<String, dynamic>;
    expect(read(), {'version': 1, 'pid': 4242, 'start': 777, 'unread': 3, 'accounts': 2, 'accounts_ok': true});
    w.fake.notify('mail.updated', {'accountId': 'jmap:robin@fastmail.example', 'estimate': 0, 'checkedAt': 9, 'error': 'jmap_unauthorized'});
    await settle(tester);
    expect(read()['accounts_ok'], isFalse);
    w.fake.notify('mail.updated', {'accountId': 'jmap:robin@fastmail.example', 'estimate': 4, 'checkedAt': 10, 'error': ''});
    await settle(tester);
    expect(read(), containsPair('unread', 6));
    expect(read()['accounts_ok'], isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(File(bar.path).existsSync(), isFalse);
    expect(find.byType(MailApp), findsNothing);
  });
}
