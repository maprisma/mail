import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/testing.dart' show FakeProcessRunner;
import 'package:maprisma_mail/app.dart';
import 'package:maprisma_mail/services.dart';
import 'package:maprisma_mail/setup_page.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';

import 'helpers.dart';

final class _ReportTestWindow {
  _ReportTestWindow(this.fake, this.services, this.filter, this.openedUrls, this.clipboardText);
  final FakeMailBackend fake;
  final MailServices services;
  final SpamFilterService filter;
  final List<String> openedUrls;
  final List<String> clipboardText;
  MailController get mail => services.mail;
}

Future<_ReportTestWindow> _openReportWindow(
  WidgetTester tester, {
  required FakeMailBackend backend,
  Map<String, Object?> settings = const {'spam_action': 'warn', 'phishing_action': 'warn', 'spam_link_warning': true},
  Size size = const Size(1280, 900),
}) async {
  configureLanguage('en');
  SetupPageState.lookup = (_) async => null;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final clipboardText = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        final args = call.arguments as Map?;
        final text = args?['text'] as String?;
        if (text != null) clipboardText.add(text);
      } else if (call.method == 'Clipboard.getData') {
        return <String, dynamic>{'text': clipboardText.isEmpty ? '' : clipboardText.last};
      }
      return null;
    },
  );
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  final dir = Directory.systemTemp.createTempSync('mail-phishing-report-widget-');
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

  return _ReportTestWindow(backend, services, filter, openedUrls, clipboardText);
}

FakeMailBackend _reportBackend({List<FakeMessage>? inbox, List<FakeMessage>? spam}) => FakeMailBackend(
      accounts: [
        {
          'provider': 'imap',
          'email': 'me@example.org',
          'senderName': 'Robin Example',
          'label': 'Work',
          'imap': {'imapHost': 'imap.example.org'},
        },
      ],
      folders: {
        'imap:me@example.org': {
          'inbox': inbox ?? [_phishingWithLinks('phish-1')],
          'spam': spam ?? [],
          'sent': [],
          'archive': [],
          'trash': [],
          'drafts': [],
        },
      },
    )..registry['activeId'] = 'imap:me@example.org';

FakeMessage _phishingWithLinks(String id) => FakeMessage(
      id: id,
      subject: 'Urgent update for me@example.org',
      fromName: 'PayPal Security',
      fromEmail: 'attacker@evil.xyz',
      body: 'Dear me@example.org,\n\nYour account is suspended. Please verify immediately.',
      html: '<p>Dear me@example.org, verify your account.</p>',
      unread: true,
      minutesAgo: 2,
      messageId: '<phish-1@evil.xyz>',
      headers: const [
        {'name': 'Authentication-Results', 'value': 'mx.local; spf=fail; dmarc=fail header.from=evil.xyz'},
        {'name': 'X-Mailer', 'value': 'PhishMailer 1.0'},
      ],
      files: const {
        'invoice.pdf': [1, 2, 3, 4],
      },
      links: const [
        // 2 reasons (brand lookalike + high-risk TLD with credential path) -> ranked index 0.
        ('Verify PayPal account', 'https://paypal-verify.evil.xyz/login?token=secret123&user=me%40example.org'),
        // 1 reason (anchor/href domain mismatch) -> ranked index 1.
        ('https://paypal.com/security', 'https://attacker-portal.example/steal?sid=abc'),
        // 0 reasons -> ranked index 2.
        ('Help centre', 'https://example.org/help?utm_source=mail'),
      ],
    );

FakeMessage _linkFreePhishingMsg(String id) => FakeMessage(
      id: id,
      subject: 'Urgent wire transfer request',
      fromName: 'CEO Office',
      fromEmail: 'ceo-urgent@scam-domain.xyz',
      body: 'Hello me@example.org,\n\nPlease reply immediately to confirm the urgent wire transfer.',
      unread: true,
      minutesAgo: 5,
      headers: const [
        {'name': 'Authentication-Results', 'value': 'mx.local; spf=fail; dmarc=fail header.from=scam-domain.xyz'},
        {'name': 'X-Spam-Flag', 'value': 'YES'},
      ],
      // Non-HTTP link prevents FakeMailBackend from injecting its default https://example.org/report link.
      links: const [('Reply by email', 'mailto:ceo-urgent@scam-domain.xyz')],
    );

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  group('External spam & phishing reporting UI', () {
    testWidgets('opens from SpamWarningBanner, sanitizes/toggles URL preview, and opens web reporting portals', (tester) async {
      final w = await _openReportWindow(tester, backend: _reportBackend());

      // Open the flagged phishing message in ReaderView.
      await tester.tap(find.byKey(const ValueKey('row-phish-1')));
      await settle(tester);

      expect(find.byKey(const ValueKey('phishing-banner')), findsOneWidget);
      expect(find.byKey(const ValueKey('banner-report-phishing')), findsOneWidget);

      // Open Report spam or phishing dialog from SpamWarningBanner.
      await _tapVisible(tester, find.byKey(const ValueKey('banner-report-phishing')));
      expect(find.byKey(const ValueKey('report-phishing-dialog')), findsOneWidget);
      expect(find.text('Report spam or phishing'), findsOneWidget);

      // Suspicious brand lookalike link is ranked first and pre-selected, with query stripped by default.
      expect(find.byKey(const ValueKey('report-link-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('report-link-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('report-link-2')), findsOneWidget);
      expect(find.text('Suspicious'), findsNWidgets(2));

      final previewFinder = find.byKey(const ValueKey('report-url-preview'));
      expect(previewFinder, findsOneWidget);
      expect(tester.widget<SelectableText>(previewFinder).data, 'https://paypal-verify.evil.xyz/login');

      // Google Safe Browsing and Netcraft open properly formatted URLs with stripped query first.
      await _tapVisible(tester, find.byKey(const ValueKey('report-web-googleSafeBrowsing')));
      expect(
        w.openedUrls.last,
        Uri.https('safebrowsing.google.com', '/safebrowsing/report_phish/', {'url': 'https://paypal-verify.evil.xyz/login'}).toString(),
      );
      expect(w.clipboardText.last, 'https://paypal-verify.evil.xyz/login');
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('report-web-status'))).data,
        'Opened Google Safe Browsing and copied the link to the clipboard.',
      );

      // Toggle report-strip-query OFF -> preview now includes query parameters.
      await _tapVisible(tester, find.byKey(const ValueKey('report-strip-query')));
      expect(
        tester.widget<SelectableText>(previewFinder).data,
        'https://paypal-verify.evil.xyz/login?token=secret123&user=me%40example.org',
      );

      // Netcraft opens with the full URL (including query parameters).
      await _tapVisible(tester, find.byKey(const ValueKey('report-web-netcraft')));
      expect(
        w.openedUrls.last,
        Uri.https('report.netcraft.com', '/report', {
          'url': 'https://paypal-verify.evil.xyz/login?token=secret123&user=me%40example.org',
        }).toString(),
      );
      expect(w.clipboardText.last, 'https://paypal-verify.evil.xyz/login?token=secret123&user=me%40example.org');
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('report-web-status'))).data,
        'Opened Netcraft and copied the link to the clipboard.',
      );

      // Microsoft SmartScreen opens its portal URL and displays the paste hint.
      await _tapVisible(tester, find.byKey(const ValueKey('report-web-microsoftSmartScreen')));
      expect(w.openedUrls.last, 'https://www.microsoft.com/en-us/wdsi/support/report-unsafe-site-guest');
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('report-web-status'))).data,
        'Opened Microsoft SmartScreen — paste the copied link into the form.',
      );

      // Phish.report opens its portal URL and displays the paste hint.
      await _tapVisible(tester, find.byKey(const ValueKey('report-web-phishReport')));
      expect(w.openedUrls.last, 'https://phish.report/');
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('report-web-status'))).data,
        'Opened Phish.report — paste the copied link into the form.',
      );
    });

    testWidgets('selects EmailReportTarget, toggles redact/headers, and prepares Composer draft with no attachments', (tester) async {
      await _openReportWindow(tester, backend: _reportBackend());

      await tester.tap(find.byKey(const ValueKey('row-phish-1')));
      await settle(tester);

      // Open dialog from banner.
      await _tapVisible(tester, find.byKey(const ValueKey('banner-report-phishing')));
      expect(find.byKey(const ValueKey('report-phishing-dialog')), findsOneWidget);

      // Select Verbraucherzentrale target; keep redact own address & include headers enabled.
      await _tapVisible(tester, find.byKey(const ValueKey('report-target-verbraucherzentrale')));
      await _tapVisible(tester, find.byKey(const ValueKey('report-create-draft')));

      expect(find.byKey(const ValueKey('report-phishing-dialog')), findsNothing);
      expect(find.byKey(const ValueKey('compose-to')), findsOneWidget);

      final toText = tester.widget<TextField>(find.byKey(const ValueKey('compose-to'))).controller!.text;
      final subjectText = tester.widget<TextField>(find.byKey(const ValueKey('compose-subject'))).controller!.text;
      final bodyText = tester.widget<TextField>(find.byKey(const ValueKey('compose-body'))).controller!.text;

      expect(toText, 'phishing@vz-nrw.de');
      expect(subjectText, 'Phishing report: Urgent update for [redacted]');
      expect(bodyText, contains('Phishing / suspicious email report'));
      expect(bodyText, contains('[redacted]'));
      expect(bodyText, isNot(contains('me@example.org')));
      expect(bodyText, isNot(contains('me%40example.org')));
      expect(bodyText, contains('Relevant headers:'));
      expect(bodyText, contains('authentication-results: mx.local; spf=fail; dmarc=fail header.from=evil.xyz'));
      expect(bodyText, contains('Extracted URLs:'));
      expect(bodyText, contains('https://paypal-verify.evil.xyz/login'));
      expect(find.byKey(const ValueKey('draft-attachments')), findsNothing);

      // Discard the draft and test Netcraft with redact-own and include-headers toggled OFF.
      await _tapVisible(tester, find.byKey(const ValueKey('compose-discard')));
      expect(find.byKey(const ValueKey('banner-report-phishing')), findsOneWidget);

      await _tapVisible(tester, find.byKey(const ValueKey('banner-report-phishing')));
      expect(find.byKey(const ValueKey('report-phishing-dialog')), findsOneWidget);

      await _tapVisible(tester, find.byKey(const ValueKey('report-target-netcraft')));
      await _tapVisible(tester, find.byKey(const ValueKey('report-redact-own')));
      await _tapVisible(tester, find.byKey(const ValueKey('report-include-headers')));
      await _tapVisible(tester, find.byKey(const ValueKey('report-create-draft')));

      expect(find.byKey(const ValueKey('report-phishing-dialog')), findsNothing);
      final toText2 = tester.widget<TextField>(find.byKey(const ValueKey('compose-to'))).controller!.text;
      final subjectText2 = tester.widget<TextField>(find.byKey(const ValueKey('compose-subject'))).controller!.text;
      final bodyText2 = tester.widget<TextField>(find.byKey(const ValueKey('compose-body'))).controller!.text;

      expect(toText2, 'scam@netcraft.com');
      expect(subjectText2, 'Phishing report: Urgent update for me@example.org');
      expect(bodyText2, contains('me@example.org'));
      expect(bodyText2, isNot(contains('[redacted]')));
      expect(bodyText2, isNot(contains('Relevant headers:')));
      expect(find.byKey(const ValueKey('draft-attachments')), findsNothing);
    });

    testWidgets('opens from suspicious link warning dialog (link-warning-report) with clicked link pre-selected', (tester) async {
      await _openReportWindow(tester, backend: _reportBackend());

      await tester.tap(find.byKey(const ValueKey('row-phish-1')));
      await settle(tester);

      // Click the second suspicious link (index 1, domain mismatch) in the reader.
      final clickedLink = find.text('https://paypal.com/security', findRichText: true);
      expect(clickedLink, findsOneWidget);
      await tester.tap(clickedLink);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('link-warning-dialog')), findsOneWidget);
      expect(find.byKey(const ValueKey('link-warning-report')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('link-warning-report')));
      await settle(tester);

      expect(find.byKey(const ValueKey('link-warning-dialog')), findsNothing);
      expect(find.byKey(const ValueKey('report-phishing-dialog')), findsOneWidget);

      // Verify the clicked link (index 1) is pre-selected instead of index 0.
      expect(
        tester.widget<SelectableText>(find.byKey(const ValueKey('report-url-preview'))).data,
        'https://attacker-portal.example/steal',
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('report-link-1')),
          matching: find.byIcon(Icons.radio_button_checked),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('report-link-0')),
          matching: find.byIcon(Icons.radio_button_unchecked),
        ),
        findsOneWidget,
      );
    });

    testWidgets('opens from message row context menu (menu-report-phishing) via right-click', (tester) async {
      await _openReportWindow(tester, backend: _reportBackend());

      // Right-click directly on the row without opening it in the reader first.
      await tester.tap(find.byKey(const ValueKey('row-phish-1')), buttons: kSecondaryButton);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('menu-report-phishing')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('menu-report-phishing')));
      await settle(tester);

      expect(find.byKey(const ValueKey('report-phishing-dialog')), findsOneWidget);
      expect(
        tester.widget<SelectableText>(find.byKey(const ValueKey('report-url-preview'))).data,
        'https://paypal-verify.evil.xyz/login',
      );
    });

    testWidgets('shows empty web-links state for link-free messages while allowing email report draft', (tester) async {
      await _openReportWindow(
        tester,
        backend: _reportBackend(inbox: [_linkFreePhishingMsg('phish-nolinks')]),
      );

      await tester.tap(find.byKey(const ValueKey('row-phish-nolinks')));
      await settle(tester);

      await _tapVisible(tester, find.byKey(const ValueKey('banner-report-phishing')));
      expect(find.byKey(const ValueKey('report-phishing-dialog')), findsOneWidget);

      // Empty web links state is displayed and web-report controls are absent.
      expect(find.text('No web links were found in this message.'), findsOneWidget);
      expect(find.byKey(const ValueKey('report-url-preview')), findsNothing);
      expect(find.byKey(const ValueKey('report-strip-query')), findsNothing);
      expect(find.byKey(const ValueKey('report-web-googleSafeBrowsing')), findsNothing);
      expect(find.byKey(const ValueKey('report-web-netcraft')), findsNothing);
      expect(find.byKey(const ValueKey('report-web-microsoftSmartScreen')), findsNothing);
      expect(find.byKey(const ValueKey('report-web-phishReport')), findsNothing);

      // Preparing an email report draft still works.
      await _tapVisible(tester, find.byKey(const ValueKey('report-create-draft')));
      expect(find.byKey(const ValueKey('report-phishing-dialog')), findsNothing);
      expect(find.byKey(const ValueKey('compose-to')), findsOneWidget);

      final toText = tester.widget<TextField>(find.byKey(const ValueKey('compose-to'))).controller!.text;
      final subjectText = tester.widget<TextField>(find.byKey(const ValueKey('compose-subject'))).controller!.text;
      final bodyText = tester.widget<TextField>(find.byKey(const ValueKey('compose-body'))).controller!.text;

      expect(toText, 'reportphishing@apwg.org');
      expect(subjectText, 'Phishing report: Urgent wire transfer request');
      expect(bodyText, contains('Original message:'));
      expect(bodyText, contains('[redacted]'));
      expect(bodyText, isNot(contains('Extracted URLs:')));
      expect(find.byKey(const ValueKey('draft-attachments')), findsNothing);
    });
  });
}
