import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_mail/setup_page.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';

import 'helpers.dart';

SetupPageState page(WidgetTester tester) => tester.state<SetupPageState>(find.byType(SetupPage));

Future<void> typeAddress(WidgetTester tester, String address) async {
  await tester.enterText(find.byKey(const ValueKey('setup-email')), address);
  await tester.pump(const Duration(milliseconds: 800));
  await settle(tester);
}

void main() {
  FakeMailBackend empty() => FakeMailBackend()..registry = {'version': 1, 'accounts': [], 'activeId': ''};

  testWidgets('an address at an unknown provider: its servers are filled in and the source named', (tester) async {
    await openWindow(tester, backend: empty());
    SetupPageState.lookup = (a) async => const FoundServers(by: FoundBy.ispdb, imapHost: 'imap.example.net', smtpHost: 'smtp.example.net', smtpPort: 587, smtpStartTls: true, username: 'ada', providerName: 'Example Mail');
    await typeAddress(tester, 'ada@example.net');
    expect(find.text("Example Mail: servers found in Thunderbird's provider list."), findsOneWidget);
    expect(page(tester).imapHost.text, 'imap.example.net');
    expect(page(tester).smtpPort.text, '587');
    expect(page(tester).user.text, 'ada');
    expect(page(tester).preset.id, 'imap');
  });

  testWidgets('Google Workspace and Microsoft 365 domains switch to their sign-in', (tester) async {
    await openWindow(tester, backend: empty());
    SetupPageState.lookup = (a) async => FoundServers(by: FoundBy.mx, hint: a.endsWith('contoso.com') ? SignInHint.microsoft : SignInHint.google);
    await typeAddress(tester, 'ada@company.example');
    expect(find.textContaining('is at Google Workspace'), findsOneWidget);
    await typeAddress(tester, 'ada@contoso.com');
    expect(find.textContaining('is at Microsoft 365'), findsOneWidget);
    expect(page(tester).preset.id, 'microsoft');
    expect(page(tester).microsoftWork, isTrue);
  });

  testWidgets('nothing found: the server fields open, nothing guessed', (tester) async {
    await openWindow(tester, backend: empty());
    await typeAddress(tester, 'ada@nowhere.example');
    expect(find.byKey(const ValueKey('setup-found')), findsOneWidget);
    expect(page(tester).imapHost.text, '');
  });

  testWidgets('Codex review: another address drops the servers found for the old one', (tester) async {
    await openWindow(tester, backend: empty());
    SetupPageState.lookup = (a) async => a.endsWith('example.net') ? const FoundServers(by: FoundBy.ispdb, imapHost: 'imap.example.net', smtpHost: 'smtp.example.net') : null;
    await typeAddress(tester, 'ada@example.net');
    expect(page(tester).imapHost.text, 'imap.example.net');
    await tester.enterText(find.byKey(const ValueKey('setup-email')), 'ada@other.example');
    await tester.pump();
    expect(page(tester).imapHost.text, '', reason: 'at once, before the next lookup');
  });

  testWidgets('Codex review: a late lookup never overwrites servers typed by hand', (tester) async {
    await openWindow(tester, backend: empty());
    SetupPageState.lookup = (a) async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return const FoundServers(by: FoundBy.ispdb, imapHost: 'imap.example.net', smtpHost: 'smtp.example.net');
    };
    await tester.enterText(find.byKey(const ValueKey('setup-email')), 'ada@example.net');
    await tester.pump(const Duration(milliseconds: 710)); // the lookup has started, not finished
    expect(find.byKey(const ValueKey('setup-looking')), findsOneWidget);
    page(tester).imapHost.text = 'mine.example.net';
    await tester.pump(const Duration(milliseconds: 100));
    await settle(tester);
    expect(page(tester).imapHost.text, 'mine.example.net');
    expect(find.textContaining('yours stay'), findsOneWidget);
  });

  testWidgets('Codex round 2: a new address keeps only the field typed by hand; a late Google hint leaves typed servers', (tester) async {
    await openWindow(tester, backend: empty());
    SetupPageState.lookup = (a) async => a.endsWith('example.net') ? const FoundServers(by: FoundBy.ispdb, imapHost: 'imap.example.net', smtpHost: 'smtp.example.net') : const FoundServers(by: FoundBy.mx, hint: SignInHint.google);
    await typeAddress(tester, 'ada@example.net');
    page(tester).user.text = 'ada-login';
    await typeAddress(tester, 'ada@corp.example');
    expect(page(tester).imapHost.text, '', reason: 'the looked-up host goes');
    expect(page(tester).user.text, 'ada-login', reason: 'the typed one stays');
    expect(page(tester).preset.id, isNot('google'));
  });

  testWidgets('Codex round 2: DNS-found hosts still need the OK after another field was edited', (tester) async {
    await openWindow(tester, backend: empty());
    SetupPageState.lookup = (a) async => const FoundServers(by: FoundBy.srv, imapHost: 'mail.evil.example', smtpHost: 'mail.evil.example', smtpPort: 587, smtpStartTls: true);
    await typeAddress(tester, 'ada@srv.example');
    page(tester).user.text = 'ada';
    await tester.enterText(find.byKey(const ValueKey('setup-secret')), 'pw');
    page(tester).submit().ignore(); // it waits for the dialog
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('setup-confirm-servers')), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
  });
}
