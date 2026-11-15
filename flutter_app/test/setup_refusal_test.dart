// Why the server refused (an allowlisted response code in our words, never the server's prose,
// and the provider's hint) and the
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

  testWidgets('a refused t-online password: the response code in our words, none of the server\'s prose, and the e-mail password hint', (tester) async {
    // (the address and the password are in the form's own fields, so the prose's other words are checked)
    const prose = 'Zugang verweigert für uwe@t-online.de, Kennung d3JvbmctcGFzcy0x (wrong-pass-1) quirkyword';
    final fake = empty()..refusalData = 'A1 NO [AUTHENTICATIONFAILED] $prose';
    await openWindow(tester, backend: fake);
    await typeAddress(tester, 'uwe@t-online.de');
    await addWith(tester, 'wrong-pass-1');
    expect(find.byKey(const ValueKey('setup-problem')), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-refused')), findsOneWidget);
    final answer = tester.widget<Text>(find.byKey(const ValueKey('setup-server-answer'))).data!;
    expect(answer, 'secureimap.t-online.de says: the sign-in failed (AUTHENTICATIONFAILED)');
    for (final word in const ['Zugang', 'verweigert', 'Kennung', 'd3JvbmctcGFzcy0x', 'quirkyword']) {
      expect(find.textContaining(word, findRichText: true), findsNothing, reason: 'no part of the server\'s prose reaches the window: $word');
    }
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

  testWidgets('an unknown code ([ALERT] with prose) counts as no reason', (tester) async {
    final fake = empty()..refusalData = 'A1 NO [ALERT] Your password wrong-pass-1 is wrong';
    await openWindow(tester, backend: fake);
    await typeAddress(tester, 'uwe@t-online.de');
    await addWith(tester, 'wrong-pass-1');
    expect(find.text('secureimap.t-online.de gave no reason.'), findsOneWidget);
    expect(find.textContaining('Your password', findRichText: true), findsNothing);
  });

  testWidgets('Codex review: servers changed by hand stay when the address goes away from the provider and back', (tester) async {
    await openWindow(tester, backend: empty());
    await typeAddress(tester, 'uwe@t-online.de');
    page(tester).imapHost.text = 'imap.mine.example';
    page(tester).imapPort.text = '143';
    await typeAddress(tester, 'uwe@t-online.d');
    await typeAddress(tester, 'uwe@t-online.de');
    expect(page(tester).preset.id, 't-online');
    expect(find.text("t-online.de: servers found in Maprisma Mail's list."), findsOneWidget);
    expect(page(tester).imapHost.text, 'imap.mine.example');
    expect(page(tester).imapPort.text, '143');
    // a real provider change still applies that provider's servers
    await typeAddress(tester, 'uwe@icloud.com');
    expect(page(tester).imapHost.text, 'imap.mail.me.com');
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
