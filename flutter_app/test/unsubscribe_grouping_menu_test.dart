import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/testing.dart' show FakeProcessRunner;
import 'package:maprisma_mail/app.dart';
import 'package:maprisma_mail/services.dart';
import 'package:maprisma_mail/setup_page.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';

import 'helpers.dart';

Future<({FakeMailBackend backend, MailServices services, List<String> opened})> _openApp(
  WidgetTester tester, {
  required List<FakeMessage> inbox,
}) async {
  configureLanguage('en');
  SetupPageState.lookup = (_) async => null;
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final dir = Directory.systemTemp.createTempSync('mail-unsub-group-');
  addTearDown(() => dir.deleteSync(recursive: true));

  final store = SettingsStore('${dir.path}/settings.json');
  store.set('spam_action', 'warn');
  store.set('phishing_action', 'warn');
  store.set('spam_link_warning', true);

  final backend = FakeMailBackend(
    accounts: const [
      {'email': 'uwe@example.org', 'provider': 'imap', 'label': 'Work', 'senderName': 'Uwe', 'imap': {'imapHost': 'imap.example.org'}},
    ],
    folders: {
      'imap:uwe@example.org': {
        'inbox': inbox,
        'spam': const [],
        'sent': const [],
        'archive': const [],
        'trash': const [],
        'drafts': const [],
      },
    },
  )..registry['activeId'] = 'imap:uwe@example.org';
  final opened = <String>[];
  final filter = SpamFilterService(
    store: SpamStore(file: '${dir.path}/spam.json', debounce: Duration.zero),
    readConfig: () => SpamConfig.fromSettings(store.read()),
  );
  addTearDown(filter.dispose);

  final api = MailApi(backend);
  final mail = MailController(
    api: api,
    notifications: backend.notifications,
    undoSeconds: 0,
    spamFilter: filter,
    openExternal: (url) async => opened.add(url),
  );
  addTearDown(mail.dispose);

  final services = MailServices(
    mail: mail,
    setup: AccountSetup(api),
    openUrl: opened.add,
    settings: store,
    spamFilter: filter,
    readLook: () async => darkLook,
    stateHome: '${dir.path}/state-home',
  );

  await tester.pumpWidget(
    MailApp(
      key: UniqueKey(),
      services: services,
      look: darkLook,
      relook: null,
      screenshots: '${dir.path}/shots',
      windowEnvironment: privateDesktop(dir, 'COSMIC'),
      windowProcessRunner: FakeProcessRunner(),
    ),
  );
  await tester.runAsync(() async {
    await mail.start();
    for (var i = 0; i < 40; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      if (!mail.scanningSpam) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        if (!mail.scanningSpam) break;
      }
    }
  });
  await tester.pumpAndSettle();
  return (backend: backend, services: services, opened: opened);
}

void main() {
  testWidgets('unsubscribe menu item sends RFC 8058 one-click request after confirmation', (tester) async {
    final env = await _openApp(tester, inbox: [
      FakeMessage(
        id: 'news-1',
        subject: 'Weekly Digest',
        fromName: 'Newsletter',
        fromEmail: 'news@example.com',
        body: 'Latest articles.',
        unsubscribe: const {
          'urls': ['https://example.com/unsubscribe?id=42'],
          'oneClick': true,
        },
      ),
      FakeMessage(
        id: 'plain-1',
        subject: 'Hello',
        fromName: 'Alice',
        fromEmail: 'alice@example.org',
        body: 'Just checking in.',
      ),
    ]);

    // Open newsletter in reader: unsubscribe notice appears.
    await tester.tap(find.byKey(const ValueKey('row-news-1')));
    await settle(tester);
    expect(find.byKey(const ValueKey('unsubscribe-notice')), findsOneWidget);

    // Right-click newsletter -> Unsubscribe… -> confirm -> backend receives public.unsubscribe.
    await tester.tap(find.byKey(const ValueKey('row-news-1')), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-unsubscribe')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('menu-unsubscribe')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('unsubscribe-dialog')), findsOneWidget);
    expect(find.textContaining('example.com'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('unsubscribe-confirm')));
    await settle(tester);
    expect(env.backend.unsubscribedUrls, ['https://example.com/unsubscribe?id=42']);

    // Open plain email without unsubscribe metadata: notice and menu item are hidden.
    await tester.tap(find.byKey(const ValueKey('row-plain-1')));
    await settle(tester);
    expect(find.byKey(const ValueKey('unsubscribe-notice')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('row-plain-1')), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-unsubscribe')), findsNothing);
  });

  testWidgets('groups emails by sender or subject and toggles collapse', (tester) async {
    await _openApp(tester, inbox: [
      FakeMessage(id: 'm1', subject: 'Project Plan', fromName: 'Alice', fromEmail: 'alice@example.org', body: 'v1'),
      FakeMessage(id: 'm2', subject: 'Re: Project Plan', fromName: 'Bob', fromEmail: 'bob@example.org', body: 'looks good'),
      FakeMessage(id: 'm3', subject: 'Lunch', fromName: 'Alice', fromEmail: 'alice@example.org', body: 'noon?'),
    ]);

    // Initially ungrouped: no group headers.
    expect(find.byKey(const ValueKey('group-header-alice@example.org')), findsNothing);

    // Group by sender -> Alice (2) and Bob (1).
    await tester.tap(find.byKey(const ValueKey('list-grouping')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-sender')));
    await settle(tester);

    expect(find.byKey(const ValueKey('group-header-alice@example.org')), findsOneWidget);
    expect(find.byKey(const ValueKey('group-header-bob@example.org')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-m1')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-m3')), findsOneWidget);

    // Collapse Alice's group -> m1 and m3 hide.
    await tester.tap(find.byKey(const ValueKey('group-header-alice@example.org')));
    await settle(tester);
    expect(find.byKey(const ValueKey('row-m1')), findsNothing);
    expect(find.byKey(const ValueKey('row-m3')), findsNothing);
    expect(find.byKey(const ValueKey('row-m2')), findsOneWidget);

    // Switch to Group by subject -> "Project Plan" (2) and "Lunch" (1).
    await tester.tap(find.byKey(const ValueKey('list-grouping')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-subject')));
    await settle(tester);

    expect(find.byKey(const ValueKey('group-header-project plan')), findsOneWidget);
    expect(find.byKey(const ValueKey('group-header-lunch')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-m1')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-m2')), findsOneWidget);
  });

  testWidgets('phishing alert works and spam/phishing menu actions only show on affected emails', (tester) async {
    await _openApp(tester, inbox: [
      FakeMessage(
        id: 'clean-1',
        subject: 'Team sync',
        fromName: 'Alice',
        fromEmail: 'alice@example.org',
        body: 'See you at 10.',
      ),
      FakeMessage(
        id: 'phish-1',
        subject: 'Urgent: verify your PayPal account now',
        fromName: 'PayPal Security',
        fromEmail: 'security@evil-phish.xyz',
        body: 'Click to verify your password immediately.',
        headers: const [
          {'name': 'Authentication-Results', 'value': 'mx.example.org; spf=fail; dkim=fail; dmarc=fail'},
        ],
        links: const [('Verify Account', 'https://paypal-verify.evil.xyz/login')],
      ),
    ]);

    // Clean email: spam/phishing menu actions must NOT appear.
    await tester.tap(find.byKey(const ValueKey('row-clean-1')), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-report-phishing')), findsNothing);
    expect(find.byKey(const ValueKey('menu-not-spam')), findsNothing);
    expect(find.byKey(const ValueKey('menu-trust-sender')), findsNothing);
    expect(find.byKey(const ValueKey('menu-block-sender')), findsNothing);
    // Dismiss menu.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // Phishing email: badge in list, alert banner in reader, and spam/phishing actions in context menu.
    expect(find.byKey(const ValueKey('spam-badge-phishing')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('row-phish-1')));
    await settle(tester);
    expect(find.byKey(const ValueKey('phishing-banner')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('row-phish-1')), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-report-phishing')), findsOneWidget);
    expect(find.byKey(const ValueKey('menu-not-spam')), findsOneWidget);
    expect(find.byKey(const ValueKey('menu-trust-sender')), findsOneWidget);
    expect(find.byKey(const ValueKey('menu-block-sender')), findsOneWidget);
  });
}
