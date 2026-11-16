import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_mail/labels.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';

import 'helpers.dart';

const client = GoogleClient(clientId: '123456789-abcdef.apps.googleusercontent.com', clientSecret: 'GOCSPX-synthetic', projectId: 'my-mail');
const msClient = '0a1b2c3d-1111-2222-3333-444455556666';
final clientJson = jsonEncode({'installed': {'client_id': client.clientId, 'client_secret': client.clientSecret, 'project_id': client.projectId}});

/// Lets a running sign-in go on: the fake backend answers (real microtasks) and the polls'
/// pauses pass (test time). The progress indicator spins while it runs, so no pumpAndSettle.
Future<void> advance(WidgetTester tester, [int steps = 6]) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// Until [done] (or a bound): a whole sign-in on the fake backend.
Future<void> advanceUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await advance(tester, 1);
  }
  await settle(tester);
}

void main() {
  group('Google (Gmail API)', () {
    testWidgets('the walk-through, then the browser sign-in adds the Gmail account', (tester) async {
      final opened = <String>[];
      final fake = FakeMailBackend()..googlePendingPolls = 4;
      final clients = MemoryOAuthClientStore();
      final w = await openWindow(tester, backend: fake, openUrl: opened.add, clients: clients);
      await tester.tap(find.byKey(const ValueKey('preset-google')));
      await settle(tester);
      expect(find.byKey(const ValueKey('setup-google-steps')), findsOneWidget);
      expect(find.text('Sign in with Google…'), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-secret')), findsNothing, reason: 'no password for Google');
      expect(find.byKey(const ValueKey('setup-google-easier')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('setup-google-api')));
      await tester.tap(find.byKey(const ValueKey('setup-google-api')));
      await tester.ensureVisible(find.byKey(const ValueKey('setup-google-consent')));
      await tester.tap(find.byKey(const ValueKey('setup-google-consent')));
      await tester.ensureVisible(find.byKey(const ValueKey('setup-google-clients')));
      await tester.tap(find.byKey(const ValueKey('setup-google-clients')));
      expect(opened, [googleGmailApiUrl, googleConsentUrl, googleClientsUrl]);

      // Signing in without a client says what to paste.
      await tester.tap(find.byKey(const ValueKey('setup-add')));
      await settle(tester);
      expect(find.text(setupProblemText('google_client_missing')), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('setup-google-client')), clientJson);
      await tester.enterText(find.byKey(const ValueKey('setup-name')), 'Robin');
      await tester.tap(find.byKey(const ValueKey('setup-add')));
      await advance(tester, 3);
      expect(find.byKey(const ValueKey('setup-waiting')), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-progress')), findsOneWidget);
      expect(opened.last, startsWith('https://accounts.google.com/'));
      expect(tester.widget<TextField>(find.byKey(const ValueKey('setup-google-client'))).enabled, isFalse);
      final before = opened.length;
      await tester.ensureVisible(find.byKey(const ValueKey('setup-open-again')));
      await tester.tap(find.byKey(const ValueKey('setup-open-again')));
      expect(opened.length, before + 1);
      expect(opened.last, opened[before - 1]);

      await advanceUntil(tester, () => w.mail.accounts.isNotEmpty);
      expect(w.mail.accounts.single.id, 'me@gmail.com');
      expect(w.mail.accounts.single.provider, 'gmail');
      expect(clients.googleClient('me@gmail.com'), client);
      expect(find.byKey(const ValueKey('setup-add')), findsNothing, reason: 'the window shows the new account');
      expect(tester.takeException(), isNull);
      w.mail.dispose();
    });

    testWidgets('Esc during the sign-in cancels it (auth.cancel); nothing is added', (tester) async {
      final fake = FakeMailBackend()..googlePendingPolls = 100000;
      final w = await openWindow(tester, backend: fake);
      await tester.tap(find.byKey(const ValueKey('preset-google')));
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('setup-google-client')), '${client.clientId}\n${client.clientSecret}');
      await tester.tap(find.byKey(const ValueKey('setup-add')));
      await advance(tester, 3);
      expect(find.byKey(const ValueKey('setup-cancel-signin')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await advanceUntil(tester, () => fake.cancelledFlows.isNotEmpty);
      expect(fake.cancelledFlows, ['flow-1']);
      expect(find.text('Sign-in cancelled.'), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-add')), findsOneWidget, reason: 'the setup page stays (first run)');
      expect(w.mail.accounts, isEmpty);
      w.mail.dispose();
    });

    testWidgets('a second account uses the saved client: no walk-through', (tester) async {
      final fake = FakeMailBackend()..googleEmail = 'second@gmail.com';
      final clients = MemoryOAuthClientStore()..saveGoogleClient('first@gmail.com', client);
      final w = await openWindow(tester, backend: fake, clients: clients);
      await tester.tap(find.byKey(const ValueKey('preset-google')));
      await settle(tester);
      expect(find.byKey(const ValueKey('setup-google-remembered')), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-google-client')), findsNothing);
      expect(find.textContaining('my-mail · 123456789'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('setup-add')));
      await advanceUntil(tester, () => w.mail.accounts.isNotEmpty);
      expect(w.mail.accounts.single.id, 'second@gmail.com');
      final begin = fake.callParams[fake.calls.indexOf('auth.begin')];
      expect(begin['clientId'], client.clientId);
      w.mail.dispose();
    });

    testWidgets('a Google problem in plain words; "Use an app password instead" switches preset', (tester) async {
      final fake = FakeMailBackend()..googlePollError = 'auth_missing_scope';
      final w = await openWindow(tester, backend: fake, clients: MemoryOAuthClientStore()..saveGoogleClient('', client));
      await tester.tap(find.byKey(const ValueKey('preset-google')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('setup-add')));
      await advanceUntil(tester, () => find.byKey(const ValueKey('setup-problem')).evaluate().isNotEmpty);
      expect(find.text('Google did not grant every permission. Sign in again and leave every box ticked.'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('setup-use-app-password')));
      await tester.tap(find.byKey(const ValueKey('setup-use-app-password')));
      await settle(tester);
      expect(find.byKey(const ValueKey('setup-secret')), findsOneWidget);
      expect(find.text('Add account'), findsOneWidget);
      w.mail.dispose();
    });
  });

  group('Microsoft (Outlook, Hotmail, Microsoft 365)', () {
    testWidgets('the device code, large and copyable, then the Outlook account', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final opened = <String>[];
      final fake = FakeMailBackend()..microsoftPendingPolls = 4;
      final clients = MemoryOAuthClientStore();
      final w = await openWindow(tester, backend: fake, openUrl: opened.add, clients: clients);
      // The address picks the preset.
      await tester.enterText(find.byKey(const ValueKey('setup-email')), 'me@outlook.com');
      await settle(tester);
      expect(find.byKey(const ValueKey('setup-ms-steps')), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-ms-imap')), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-ms-graph')), findsNothing, reason: 'Graph sending is for work or school');
      await tester.ensureVisible(find.byKey(const ValueKey('setup-ms-entra')));
      await tester.tap(find.byKey(const ValueKey('setup-ms-entra')));
      expect(opened, [microsoftAppRegistrationsUrl]);

      await tester.tap(find.byKey(const ValueKey('setup-add')));
      await settle(tester);
      expect(find.textContaining('Application (client) ID of your Microsoft app'), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('setup-ms-client')), msClient);
      await tester.tap(find.byKey(const ValueKey('setup-add')));
      await advance(tester, 3);
      expect(find.byKey(const ValueKey('setup-device-code')), findsOneWidget);
      expect(tester.widget<SelectableText>(find.byKey(const ValueKey('setup-device-code'))).data, 'ABCD-1001');
      expect(opened.last, 'https://microsoft.com/devicelogin');
      await tester.ensureVisible(find.byKey(const ValueKey('setup-copy-code')));
      await tester.tap(find.byKey(const ValueKey('setup-copy-code')));
      await advance(tester, 1);
      expect(copied, ['ABCD-1001']);

      await advanceUntil(tester, () => w.mail.accounts.isNotEmpty);
      expect(w.mail.accounts.single.id, 'outlook:me@outlook.com');
      expect(clients.microsoftClientId, msClient);
      expect(fake.secrets['outlook-refresh-token/outlook:me@outlook.com/$msClient'], 'ms-refresh');
      expect(tester.takeException(), isNull);
      w.mail.dispose();
    });

    testWidgets('Cancel stops the code; the saved client ID is filled in next time', (tester) async {
      final fake = FakeMailBackend()..microsoftPendingPolls = 100000;
      final clients = MemoryOAuthClientStore()..microsoftClientId = msClient;
      final w = await openWindow(tester, backend: fake, clients: clients);
      await tester.tap(find.byKey(const ValueKey('preset-microsoft')));
      await settle(tester);
      expect(find.byKey(const ValueKey('setup-ms-steps')), findsNothing, reason: 'a remembered client folds the steps away');
      expect(tester.widget<TextField>(find.byKey(const ValueKey('setup-ms-client'))).controller!.text, msClient);
      await tester.tap(find.byKey(const ValueKey('setup-ms-steps-toggle')));
      await settle(tester);
      expect(find.byKey(const ValueKey('setup-ms-steps')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('setup-ms-work')));
      await tester.tap(find.byKey(const ValueKey('setup-ms-work')));
      await settle(tester);
      expect(find.byKey(const ValueKey('setup-ms-graph')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('setup-email')), 'me@contoso.com');
      await tester.tap(find.byKey(const ValueKey('setup-add')));
      await advance(tester, 3);
      expect(find.byKey(const ValueKey('setup-device-code')), findsOneWidget);
      final form = fake.callParams[fake.calls.indexOf('auth.form')];
      expect(form['tenant'], 'organizations');
      await tester.tap(find.byKey(const ValueKey('setup-cancel-signin')));
      await advanceUntil(tester, () => find.byKey(const ValueKey('setup-problem')).evaluate().isNotEmpty);
      expect(find.text('Sign-in cancelled.'), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-device-code')), findsNothing);
      final polls = fake.deviceCodes['device-1']!.polls;
      await advance(tester, 4);
      expect(fake.deviceCodes['device-1']!.polls, polls, reason: 'no more polling after Cancel');
      expect(w.mail.accounts, isEmpty);
      w.mail.dispose();
    });

    testWidgets('IMAP switched off in Outlook.com: said so in plain words', (tester) async {
      final fake = FakeMailBackend()..outlookImapOff = true;
      final w = await openWindow(tester, backend: fake, clients: MemoryOAuthClientStore()..microsoftClientId = msClient);
      await tester.enterText(find.byKey(const ValueKey('setup-email')), 'me@hotmail.com');
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('setup-add')));
      await advanceUntil(tester, () => find.byKey(const ValueKey('setup-problem')).evaluate().isNotEmpty);
      expect(find.textContaining('the mailbox refused IMAP'), findsOneWidget);
      expect(w.mail.accounts, isEmpty);
      w.mail.dispose();
    });
  });

  testWidgets('Settings › Accounts names Google and Microsoft; Remove signs out with the box ticked', (tester) async {
    final fake = FakeMailBackend(accounts: [
      {'provider': 'gmail', 'email': 'me@gmail.com', 'clientId': client.clientId},
      {'provider': 'outlook', 'email': 'me@outlook.com', 'clientId': msClient, 'imap': outlookSettings('me@outlook.com', work: false)},
    ])
      ..registry['activeId'] = 'me@gmail.com';
    fake.secrets['google-refresh-token/me@gmail.com/${client.clientId}'] = 'google-refresh';
    fake.secrets['outlook-refresh-token/outlook:me@outlook.com/$msClient'] = 'ms-refresh';
    final w = await openWindow(tester, backend: fake);
    await tester.tap(find.byKey(const ValueKey('nav-settings')));
    await settle(tester);
    expect(find.textContaining('Google (Gmail)'), findsWidgets);
    expect(find.textContaining('Microsoft (Outlook)'), findsWidgets);
    // Centred: at the page's lower edge the row would be under the window's edge.
    await Scrollable.ensureVisible(tester.element(find.byKey(const ValueKey('remove-outlook:me@outlook.com'))), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('remove-outlook:me@outlook.com')));
    await settle(tester);
    expect(find.text('Also sign out: delete the saved sign-in from the keyring'), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('remove-secret'))).value, isTrue, reason: 'no omamail install in the test');
    await tester.tap(find.byKey(const ValueKey('remove-confirm')));
    await settle(tester);
    expect(fake.calls, contains('credentials.delete'));
    expect(fake.calls, isNot(contains('auth.clear')));
    expect(fake.secrets.containsKey('outlook-refresh-token/outlook:me@outlook.com/$msClient'), isFalse);
    expect(fake.secrets['google-refresh-token/me@gmail.com/${client.clientId}'], 'google-refresh');
    expect(w.mail.accounts.map((a) => a.id), ['me@gmail.com']);
    w.mail.dispose();
  });
}
