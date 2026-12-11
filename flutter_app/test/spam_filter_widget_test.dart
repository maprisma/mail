import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/testing.dart' show FakeProcessRunner;
import 'package:maprisma_mail/app.dart';
import 'package:maprisma_mail/services.dart';
import 'package:maprisma_mail/setup_page.dart';
import 'package:maprisma_mail/spam_widgets.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';

import 'helpers.dart';

final class _SpamTestWindow {
  _SpamTestWindow(this.fake, this.services, this.filter, this.openedUrls);
  final FakeMailBackend fake;
  final MailServices services;
  final SpamFilterService filter;
  final List<String> openedUrls;
  MailController get mail => services.mail;
}

Future<_SpamTestWindow> _openSpamWindow(
  WidgetTester tester, {
  required FakeMailBackend backend,
  Map<String, Object?> settings = const {},
  Size size = const Size(1280, 860),
}) async {
  configureLanguage('en');
  SetupPageState.lookup = (_) async => null;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final dir = Directory.systemTemp.createTempSync('mail-spam-widget-');
  addTearDown(() => dir.deleteSync(recursive: true));

  final store = SettingsStore('${dir.path}/settings.json');
  settings.forEach(store.set);

  final spamStore = SpamStore(file: '${dir.path}/spam-filter.json', debounce: Duration.zero);
  final filter = SpamFilterService(
    store: spamStore,
    readConfig: () => SpamConfig.fromSettings(store.read()),
  );
  addTearDown(filter.dispose);

  final api = MailApi(backend);
  final mail = MailController(
    api: api,
    notifications: backend.notifications,
    undoSeconds: store.read()['undo_seconds'] as int,
    spamFilter: filter,
    openExternal: (_) async {},
  );
  addTearDown(mail.dispose);

  final openedUrls = <String>[];
  final services = MailServices(
    mail: mail,
    setup: AccountSetup(
      api,
      clearRegistry: (stillCurrent) async {
        if (!await stillCurrent()) return false;
        backend.registry = {'version': 1, 'accounts': [], 'activeId': ''};
        return true;
      },
      pause: (_) => Future<void>.delayed(const Duration(milliseconds: 50)),
    ),
    openUrl: openedUrls.add,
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

  return _SpamTestWindow(backend, services, filter, openedUrls);
}

FakeMailBackend _spamBackend({List<FakeMessage>? inbox, List<FakeMessage>? spam}) => FakeMailBackend(
      accounts: [
        {'provider': 'imap', 'email': 'me@example.org', 'senderName': 'Robin Example', 'label': 'Work', 'imap': {'imapHost': 'imap.example.org'}},
      ],
      folders: {
        'imap:me@example.org': {
          'inbox': inbox ??
              [
                _phishingMsg('phish-1'),
                _spamMsg('spam-1'),
                _cleanMsg('clean-1'),
              ],
          'spam': spam ?? [],
          'sent': [],
          'archive': [],
          'trash': [],
          'drafts': [],
        },
      },
    )..registry['activeId'] = 'imap:me@example.org';

FakeMessage _phishingMsg(String id) => FakeMessage(
      id: id,
      subject: 'Urgent: verify your PayPal account',
      fromName: 'security@paypal.com',
      fromEmail: 'attacker@evil.xyz',
      body: 'Your account has been suspended. Click the link below to verify your account immediately.',
      html: '<p>Your account has been suspended.</p>',
      unread: true,
      minutesAgo: 2,
      headers: const [
        {'name': 'Authentication-Results', 'value': 'mx.local; spf=fail; dmarc=fail header.from=evil.xyz'},
      ],
      links: const [
        ('https://paypal.com/login', 'https://evil-site.xyz/steal'),
      ],
    );

FakeMessage _spamMsg(String id) => FakeMessage(
      id: id,
      subject: 'CONGRATULATIONS YOU WON FREE CASINO BONUS!!!',
      fromName: 'Prize Center',
      fromEmail: 'promo@bulk-deals.example',
      body: 'You have won a lottery prize! 100% free act now for guaranteed returns.',
      html: '<p>You have won!</p>',
      unread: true,
      minutesAgo: 10,
      headers: const [
        {'name': 'X-Spam-Flag', 'value': 'YES'},
      ],
    );

FakeMessage _cleanMsg(String id) => FakeMessage(
      id: id,
      subject: 'Project meeting notes',
      fromName: 'Ada Lovelace',
      fromEmail: 'ada@example.org',
      body: 'Here are the notes from our Tuesday design meeting.',
      html: '<p>Here are the notes from our Tuesday design meeting.</p>',
      unread: true,
      minutesAgo: 30,
      headers: const [
        {'name': 'Authentication-Results', 'value': 'mx.local; spf=pass; dkim=pass header.d=example.org; dmarc=pass'},
        {'name': 'Message-ID', 'value': '<clean@example.org>'},
      ],
      links: const [
        ('Read project docs', 'https://example.org/docs'),
      ],
    );

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    240,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

void main() {
  group('Spam and phishing Settings UI', () {
    testWidgets('renders all controls, persists changes, and hides sub-options when master switch is off', (tester) async {
      final w = await _openSpamWindow(
        tester,
        backend: _spamBackend(inbox: [_cleanMsg('clean-1')]),
      );

      // Open Settings via Ctrl+,
      await key(tester, LogicalKeyboardKey.comma, ctrl: true);
      expect(find.byKey(const ValueKey('settings-page')), findsOneWidget);

      await _scrollTo(tester, find.byKey(const ValueKey('settings-spam-enabled')));
      expect(find.text('Spam and phishing'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-spam-enabled')), findsOneWidget);

      for (final k in const [
        'settings-spam-sensitivity',
        'settings-spam-action',
        'settings-phishing-action',
        'settings-spam-server-headers',
        'settings-spam-auto-learn',
        'settings-spam-link-warning',
        'settings-spam-trusted',
        'settings-spam-blocked',
        'settings-spam-activity',
      ]) {
        await _scrollTo(tester, find.byKey(ValueKey(k)));
        expect(find.byKey(ValueKey(k)), findsOneWidget, reason: '$k should be visible');
      }

      // Change sensitivity dropdown to high
      final sensFinder = find.byKey(const ValueKey('settings-spam-sensitivity'));
      await tester.ensureVisible(sensFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: sensFinder, matching: find.byType(DropdownButton<String>)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('High (strict)').last);
      await tester.pumpAndSettle();
      expect(w.services.settings.read()['spam_sensitivity'], 'high');

      // Change spam action to warn
      final spamActionFinder = find.byKey(const ValueKey('settings-spam-action'));
      await tester.ensureVisible(spamActionFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: spamActionFinder, matching: find.byType(DropdownButton<String>)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep in Inbox and show warning').last);
      await tester.pumpAndSettle();
      expect(w.services.settings.read()['spam_action'], 'warn');

      // Toggle trust server headers off
      final headersToggle = find.byKey(const ValueKey('settings-spam-server-headers'));
      await tester.ensureVisible(headersToggle);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: headersToggle, matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      expect(w.services.settings.read()['spam_trust_server_headers'], isFalse);

      // Toggle master switch OFF -> sub-options disappear
      final masterToggle = find.byKey(const ValueKey('settings-spam-enabled'));
      await tester.ensureVisible(masterToggle);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: masterToggle, matching: find.byType(Switch)));
      await tester.pumpAndSettle();

      expect(w.services.settings.read()['spam_filter_enabled'], isFalse);
      expect(find.byKey(const ValueKey('settings-spam-sensitivity')), findsNothing);
      expect(find.byKey(const ValueKey('settings-spam-action')), findsNothing);
      expect(find.byKey(const ValueKey('settings-phishing-action')), findsNothing);
      expect(find.byKey(const ValueKey('settings-spam-server-headers')), findsNothing);
      expect(find.byKey(const ValueKey('settings-spam-auto-learn')), findsNothing);
      expect(find.byKey(const ValueKey('settings-spam-link-warning')), findsNothing);
      expect(find.byKey(const ValueKey('settings-spam-scan-now')), findsNothing);

      // Toggle master switch back ON -> sub-options reappear
      await tester.tap(find.descendant(of: masterToggle, matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      expect(w.services.settings.read()['spam_filter_enabled'], isTrue);
      expect(find.byKey(const ValueKey('settings-spam-sensitivity')), findsOneWidget);
    });

    testWidgets('Scan inbox now button scans inbox and updates filter activity text', (tester) async {
      final w = await _openSpamWindow(
        tester,
        backend: _spamBackend(),
        settings: const {'spam_action': 'warn', 'phishing_action': 'warn'},
      );

      await key(tester, LogicalKeyboardKey.comma, ctrl: true);
      await _scrollTo(tester, find.byKey(const ValueKey('settings-spam-scan-now')));
      expect(find.byKey(const ValueKey('settings-spam-scan-now')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('settings-spam-scan-now')));
      await settle(tester);

      expect(
        find.text('Scanned 3 messages: 1 spam, 1 phishing (0 moved to Spam).'),
        findsOneWidget,
      );
      expect(w.filter.stats.scannedTotal, greaterThanOrEqualTo(3));
    });
  });

  group('Message list SpamBadge and Reader SpamWarningBanner', () {
    testWidgets('shows SpamBadge on flagged rows, SpamWarningBanner with reasons, and Not spam / Move to Spam actions work', (tester) async {
      final w = await _openSpamWindow(
        tester,
        backend: _spamBackend(),
        settings: const {'spam_action': 'warn', 'phishing_action': 'warn'},
      );

      // Flagged rows have SpamBadge; clean row does not
      expect(
        find.descendant(of: find.byKey(const ValueKey('row-phish-1')), matching: find.byKey(const ValueKey('spam-badge-phishing'))),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(const ValueKey('row-spam-1')), matching: find.byKey(const ValueKey('spam-badge-spam'))),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(const ValueKey('row-clean-1')), matching: find.byType(SpamBadge)),
        findsNothing,
      );

      // Open phishing message -> phishing-banner with human-readable reasons
      await tester.tap(find.byKey(const ValueKey('row-phish-1')));
      await settle(tester);

      expect(find.byKey(const ValueKey('phishing-banner')), findsOneWidget);
      expect(find.text('Suspected phishing message'), findsOneWidget);
      expect(
        find.textContaining('Sender authentication failed (DMARC): the address may be forged.'),
        findsOneWidget,
      );

      // Click "Not spam" -> banner and badge clear, ham is trained
      await tester.tap(find.byKey(const ValueKey('banner-not-spam')));
      await settle(tester);
      expect(find.byKey(const ValueKey('phishing-banner')), findsNothing);
      expect(
        find.descendant(of: find.byKey(const ValueKey('row-phish-1')), matching: find.byType(SpamBadge)),
        findsNothing,
      );
      expect(w.filter.learnedHamCount, 1);

      // Open spam message -> spam-banner -> click "Move to Spam"
      await tester.tap(find.byKey(const ValueKey('row-spam-1')));
      await settle(tester);
      expect(find.byKey(const ValueKey('spam-banner')), findsOneWidget);
      expect(find.text('Suspected spam message'), findsOneWidget);
      expect(find.textContaining('Your mail server marked this message as spam.'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('banner-move-spam')));
      await settle(tester);
      expect(w.fake.folders['imap:me@example.org']!['spam']!.map((m) => m.id), contains('spam-1'));
      expect(find.byKey(const ValueKey('row-spam-1')), findsNothing);
      expect(w.filter.learnedSpamCount, 1);
    });

    testWidgets('Trust sender button in SpamWarningBanner adds sender to trusted list and removes warning', (tester) async {
      final w = await _openSpamWindow(
        tester,
        backend: _spamBackend(inbox: [_phishingMsg('phish-trust'), _cleanMsg('clean-1')]),
        settings: const {'spam_action': 'warn', 'phishing_action': 'warn'},
      );

      await tester.tap(find.byKey(const ValueKey('row-phish-trust')));
      await settle(tester);
      expect(find.byKey(const ValueKey('phishing-banner')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('banner-trust-sender')));
      await settle(tester);

      expect(w.filter.trustedSenders, contains('attacker@evil.xyz'));
      expect(find.byKey(const ValueKey('phishing-banner')), findsNothing);
      expect(
        find.descendant(of: find.byKey(const ValueKey('row-phish-trust')), matching: find.byType(SpamBadge)),
        findsNothing,
      );
    });

    testWidgets('opening a message in Spam mailbox shows Spam banner and Not spam moves it back to Inbox', (tester) async {
      final w = await _openSpamWindow(
        tester,
        backend: _spamBackend(inbox: [_cleanMsg('clean-1')], spam: [_cleanMsg('rescued-1')]),
      );

      await tester.tap(find.byKey(const ValueKey('mailbox-spam')));
      await settle(tester);
      expect(find.byKey(const ValueKey('row-rescued-1')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('row-rescued-1')));
      await settle(tester);

      expect(find.byKey(const ValueKey('spam-banner')), findsOneWidget);
      expect(find.text('This message is in Spam'), findsOneWidget);
      expect(find.text('Not spam (Move to Inbox)'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('banner-not-spam')));
      await settle(tester);

      expect(w.fake.folders['imap:me@example.org']!['inbox']!.map((m) => m.id), contains('rescued-1'));
      expect(w.fake.folders['imap:me@example.org']!['spam'], isEmpty);
      expect(w.filter.learnedHamCount, 1);
    });
  });

  group('Reader link guard dialog', () {
    testWidgets('tapping a deceptive link opens link-warning-dialog; Cancel blocks, Open anyway launches', (tester) async {
      final w = await _openSpamWindow(
        tester,
        backend: _spamBackend(inbox: [_phishingMsg('phish-link')]),
        settings: const {'spam_action': 'warn', 'phishing_action': 'warn', 'spam_link_warning': true},
      );

      await tester.tap(find.byKey(const ValueKey('row-phish-link')));
      await settle(tester);

      final deceptiveLink = find.text('https://paypal.com/login', findRichText: true);
      expect(deceptiveLink, findsOneWidget);

      // Tap deceptive link -> dialog appears showing real destination URL
      await tester.tap(deceptiveLink);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('link-warning-dialog')), findsOneWidget);
      expect(find.byKey(const ValueKey('link-warning-url')), findsOneWidget);
      expect(find.text('https://evil-site.xyz/steal'), findsOneWidget);
      expect(
        find.textContaining('The visible link text points to a different domain than the real target.'),
        findsOneWidget,
      );

      // Cancel -> does NOT launch URL
      await tester.tap(find.byKey(const ValueKey('link-warning-cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('link-warning-dialog')), findsNothing);
      expect(w.openedUrls, isEmpty);

      // Tap again -> Open anyway -> launches URL
      await tester.tap(deceptiveLink);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('link-warning-dialog')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('link-warning-open')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('link-warning-dialog')), findsNothing);
      expect(w.openedUrls, ['https://evil-site.xyz/steal']);
    });

    testWidgets('spam_link_warning: false skips link-warning-dialog and launches URL directly', (tester) async {
      final w = await _openSpamWindow(
        tester,
        backend: _spamBackend(inbox: [_phishingMsg('phish-link-off')]),
        settings: const {'spam_action': 'warn', 'phishing_action': 'warn', 'spam_link_warning': false},
      );

      await tester.tap(find.byKey(const ValueKey('row-phish-link-off')));
      await settle(tester);

      final deceptiveLink = find.text('https://paypal.com/login', findRichText: true);
      expect(deceptiveLink, findsOneWidget);

      await tester.tap(deceptiveLink);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('link-warning-dialog')), findsNothing);
      expect(w.openedUrls, ['https://evil-site.xyz/steal']);
    });
  });

  group('Trusted and blocked sender dialogs', () {
    testWidgets('add, validate, remove entries, and close dialogs cleanly', (tester) async {
      final w = await _openSpamWindow(
        tester,
        backend: _spamBackend(inbox: [_cleanMsg('clean-1')]),
      );

      await key(tester, LogicalKeyboardKey.comma, ctrl: true);

      // Trusted senders dialog
      await _scrollTo(tester, find.byKey(const ValueKey('settings-spam-trusted-manage')));
      await tester.tap(find.byKey(const ValueKey('settings-spam-trusted-manage')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('trusted-senders-dialog')), findsOneWidget);

      // Invalid input shows validation error
      await tester.enterText(find.byKey(const ValueKey('sender-rule-input')), 'not valid');
      await tester.tap(find.byKey(const ValueKey('sender-rule-add')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Enter an e-mail address'), findsOneWidget);
      expect(w.filter.trustedSenders, isEmpty);

      // Add valid email and domain
      await tester.enterText(find.byKey(const ValueKey('sender-rule-input')), 'Alice@Example.ORG');
      await tester.tap(find.byKey(const ValueKey('sender-rule-add')));
      await tester.pumpAndSettle();
      expect(w.filter.trustedSenders, ['alice@example.org']);

      await tester.enterText(find.byKey(const ValueKey('sender-rule-input')), '@partner.co.uk');
      await tester.tap(find.byKey(const ValueKey('sender-rule-add')));
      await tester.pumpAndSettle();
      expect(w.filter.trustedSenders, ['@partner.co.uk', 'alice@example.org']);

      // Remove one entry
      await tester.tap(find.byKey(const ValueKey('remove-rule-alice@example.org')));
      await tester.pumpAndSettle();
      expect(w.filter.trustedSenders, ['@partner.co.uk']);

      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('trusted-senders-dialog')), findsNothing);
      expect(find.text('1 entries'), findsOneWidget);

      // Blocked senders dialog
      await _scrollTo(tester, find.byKey(const ValueKey('settings-spam-blocked-manage')));
      await tester.tap(find.byKey(const ValueKey('settings-spam-blocked-manage')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('blocked-senders-dialog')), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('sender-rule-input')), 'spammer@evil.xyz');
      await tester.tap(find.byKey(const ValueKey('sender-rule-add')));
      await tester.pumpAndSettle();
      expect(w.filter.blockedSenders, ['spammer@evil.xyz']);

      await tester.tap(find.byKey(const ValueKey('remove-rule-spammer@evil.xyz')));
      await tester.pumpAndSettle();
      expect(w.filter.blockedSenders, isEmpty);

      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('blocked-senders-dialog')), findsNothing);
    });
  });
}
