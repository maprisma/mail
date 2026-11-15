// Why the server refused (the server's own words, cleaned, and the provider's hint) and the
// "found" line for a provider of the built-in list (t-online.de: servers found in Maprisma
// Mail's list).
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

Future<void> addWith(WidgetTester tester, String password) async {
  await tester.enterText(find.byKey(const ValueKey('setup-secret')), password);
  await tester.tap(find.byKey(const ValueKey('setup-add')));
  await settle(tester);
}

const tOnlineHint = 'Use the separate e-mail password of the Telekom e-mail center (Settings › Passwords), not the login password.';

void main() {
  FakeMailBackend empty() => FakeMailBackend()..registry = {'version': 1, 'accounts': [], 'activeId': ''};

  testWidgets('a t-online address: the preset is picked and the line says where the servers came from', (tester) async {
    await openWindow(tester, backend: empty());
    var lookups = 0;
    SetupPageState.lookup = (_) async {
      lookups++;
      return null;
    };
    await typeAddress(tester, 'uwe@t-online.de');
    expect(page(tester).preset.id, 't-online');
    expect(find.text("t-online.de: servers found in Maprisma Mail's list."), findsOneWidget);
    expect(lookups, 0, reason: 'a known provider is not looked up');
    await typeAddress(tester, 'uwe@magenta.de');
    expect(find.text("magenta.de: servers found in Maprisma Mail's list."), findsOneWidget);
    await typeAddress(tester, 'uwe@outlook.com');
    expect(page(tester).preset.id, 'microsoft');
    expect(find.text("outlook.com: found in Maprisma Mail's list: sign in in your browser."), findsOneWidget);
  });

  testWidgets('the line goes when the address names another domain, and a chosen provider drops it', (tester) async {
    await openWindow(tester, backend: empty());
    await typeAddress(tester, 'uwe@t-online.de');
    expect(find.byKey(const ValueKey('setup-found')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('setup-email')), 'uwe@t-online.d');
    await tester.pump();
    expect(find.textContaining("Maprisma Mail's list"), findsNothing);
    await typeAddress(tester, 'uwe@t-online.de');
    await tester.tap(find.byKey(const ValueKey('preset-imap')));
    await settle(tester);
    expect(find.textContaining("Maprisma Mail's list"), findsNothing);
  });

  testWidgets('a refused t-online password: the server\'s words (no user name or password) and the e-mail password hint', (tester) async {
    final fake = empty()..refusalData = 'A1 NO [AUTHENTICATIONFAILED] Login failed for uwe@t-online.de (secret wrong-pass-1)';
    await openWindow(tester, backend: fake);
    await typeAddress(tester, 'uwe@t-online.de');
    await addWith(tester, 'wrong-pass-1');
    expect(find.byKey(const ValueKey('setup-problem')), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-refused')), findsOneWidget);
    final answer = tester.widget<SelectableText>(find.byKey(const ValueKey('setup-server-answer'))).data!;
    expect(answer, 'secureimap.t-online.de answered: “[AUTHENTICATIONFAILED] Login failed for *** (secret ***)”');
    expect(answer, isNot(contains('uwe@')));
    expect(answer, isNot(contains('wrong-pass-1')));
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-refused-hint'))).data, tOnlineHint);
    expect(find.text(tOnlineHint), findsNWidgets(2), reason: 'the help under the field and again next to the error');
  });

  testWidgets('no words from the server (omamail 0.11): said so, with the hint', (tester) async {
    await openWindow(tester, backend: empty());
    await typeAddress(tester, 'uwe@t-online.de');
    await addWith(tester, 'wrong-pass-1');
    expect(find.text('secureimap.t-online.de gave no reason.'), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-refused-hint')), findsOneWidget);
    // a corrected password starts over: no old note
    await tester.enterText(find.byKey(const ValueKey('setup-secret')), 'app-password');
    await tester.tap(find.byKey(const ValueKey('setup-add')));
    await tester.pump();
    expect(find.byKey(const ValueKey('setup-refused')), findsNothing);
    await settle(tester);
  });

  testWidgets('a server without a preset: the general hint', (tester) async {
    await openWindow(tester, backend: empty());
    await tester.tap(find.byKey(const ValueKey('preset-imap')));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('setup-email')), 'ada@example.net');
    await tester.enterText(find.byKey(const ValueKey('setup-imap-host')), 'imap.example.net');
    await tester.enterText(find.byKey(const ValueKey('setup-smtp-host')), 'smtp.example.net');
    await addWith(tester, 'nope-nope');
    expect(find.text('imap.example.net gave no reason.'), findsOneWidget);
    expect(find.textContaining('Many providers want a separate app password'), findsOneWidget);
  });

  testWidgets('German: the new texts are translated', (tester) async {
    await openWindow(tester, backend: empty());
    configureLanguage('de');
    addTearDown(() => configureLanguage('en'));
    await typeAddress(tester, 'uwe@t-online.de');
    final line = trf('{0}: servers found in {1}.', ['t-online.de', tr("Maprisma Mail's list")]);
    expect(line, isNot("t-online.de: servers found in Maprisma Mail's list."));
    expect(find.text(line), findsOneWidget);
    await addWith(tester, 'wrong-pass-1');
    expect(find.text('secureimap.t-online.de nannte keinen Grund.'), findsOneWidget);
  });
}
