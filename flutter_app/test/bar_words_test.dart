// The bar icon's words (`--compose`, `--check`, `--page settings`; the runner hands a second
// start's to Dart) and the state file the bar reads (unread count, accounts' state).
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
    final bar = BarStateFile('${dir.path}/maprisma-mail', processId: 4242);
    final w = await openWindow(tester, barState: bar);
    Map<String, dynamic> read() => jsonDecode(File(bar.path).readAsStringSync()) as Map<String, dynamic>;
    expect(read(), {'version': 1, 'pid': 4242, 'unread': 3, 'accounts': 2, 'accounts_ok': true});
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
