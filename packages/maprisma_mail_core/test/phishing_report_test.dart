import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';
import 'package:test/test.dart';

Summary _summary({
  String id = 'm1',
  String subject = 'Verify your account',
  String snippet = 'Snippet text https://snippet.example/check?id=1',
  String fromName = 'Security',
  String fromEmail = 'alert@evil.example',
  String replyToName = '',
  String replyToEmail = '',
  String fullTime = '2026-12-11 08:30:00 +0100',
  String messageId = '<msg-1@evil.example>',
}) =>
    Summary({
      'id': id,
      'subject': subject,
      'snippet': snippet,
      'from': {'display': fromName, 'name': fromName, 'email': fromEmail},
      'replyTo': {'display': replyToName, 'name': replyToName, 'email': replyToEmail},
      'fullTime': fullTime,
      'messageId': messageId,
      'unread': true,
      'labelIds': ['INBOX', 'UNREAD'],
    });

Map<String, dynamic> _view({
  List<MapEntry<String, String>> headers = const [],
  String plainText = '',
  DocNode? doc,
  DocNode? readerDoc,
  List<Map<String, dynamic>> attachments = const [],
}) =>
    {
      'payload': {
        'headers': [
          for (final h in headers) {'name': h.key, 'value': h.value},
        ],
      },
      'nativeContent': {
        'body': {'text': plainText},
        'attachments': attachments,
      },
      if (doc != null || readerDoc != null)
        'nativeRender': {
          if (doc != null) 'document': doc.raw,
          if (readerDoc != null) 'reader': {'document': readerDoc.raw},
        },
    };

DocNode _linkDoc(List<(String anchor, String href)> links) => DocNode({
      'type': 'root',
      'children': [
        for (final (anchor, href) in links)
          {
            'type': 'element',
            'name': 'p',
            'attrs': const <Object?>[],
            'children': [
              {
                'type': 'element',
                'name': 'a',
                'attrs': [
                  {'name': 'href', 'value': href},
                ],
                'children': [
                  if (anchor.isNotEmpty) {'type': 'text', 'text': anchor},
                ],
              },
            ],
          },
      ],
    });

void main() {
  group('sanitizeReportUrl', () {
    test('lowercases scheme & host, strips userinfo & fragment, toggles query stripping', () {
      const raw = 'HTTPS://paypal.com:secret@Evil.Example:443/login/verify?token=abc&user=me%40site.com#frag';
      expect(sanitizeReportUrl(raw, stripQuery: true), 'https://evil.example/login/verify');
      expect(
        sanitizeReportUrl(raw, stripQuery: false),
        'https://evil.example/login/verify?token=abc&user=me%40site.com',
      );
    });

    test('omits default ports (80/443) and preserves non-default ports', () {
      expect(sanitizeReportUrl('http://Example.ORG:80/a'), 'http://example.org/a');
      expect(sanitizeReportUrl('https://Example.ORG:443/a'), 'https://example.org/a');
      expect(sanitizeReportUrl('http://Example.ORG:8080/a'), 'http://example.org:8080/a');
      expect(sanitizeReportUrl('https://Example.ORG:8443/a?x=1#top', stripQuery: false),
          'https://example.org:8443/a?x=1');
    });

    test('strips invisible/bidi characters and ASCII tabs/newlines', () {
      const obfuscated = 'https://\u200Bevil\t.ex\r\nample/ph\u202Eish?a=1#b';
      expect(sanitizeReportUrl(obfuscated, stripQuery: true), 'https://evil.example/phish');
      expect(sanitizeReportUrl(obfuscated, stripQuery: false), 'https://evil.example/phish?a=1');
    });

    test('rejects non-http(s) schemes, missing hosts, and unparseable strings', () {
      expect(sanitizeReportUrl(''), '');
      expect(sanitizeReportUrl('   '), '');
      expect(sanitizeReportUrl('not a url'), '');
      expect(sanitizeReportUrl('javascript:alert(1)'), '');
      expect(sanitizeReportUrl('java\tscript:alert(1)'), '');
      expect(sanitizeReportUrl('mailto:scam@evil.example'), '');
      expect(sanitizeReportUrl('data:text/html,<h1>hi</h1>'), '');
      expect(sanitizeReportUrl('ftp://files.example.org/a'), '');
      expect(sanitizeReportUrl('https:///no-host'), '');
    });
  });

  group('WebReportService & EmailReportTarget', () {
    test('builds correct report URLs and supportsUrlParam flags for all 4 services', () {
      const targetUrl = 'https://evil.example/login?id=1';

      expect(WebReportService.googleSafeBrowsing.supportsUrlParam, isTrue);
      expect(
        WebReportService.googleSafeBrowsing.buildReportUrl(targetUrl),
        'https://safebrowsing.google.com/safebrowsing/report_phish/?url=https%3A%2F%2Fevil.example%2Flogin%3Fid%3D1',
      );

      expect(WebReportService.netcraft.supportsUrlParam, isTrue);
      expect(
        WebReportService.netcraft.buildReportUrl(targetUrl),
        'https://report.netcraft.com/report?url=https%3A%2F%2Fevil.example%2Flogin%3Fid%3D1',
      );

      expect(WebReportService.phishReport.supportsUrlParam, isFalse);
      expect(WebReportService.phishReport.buildReportUrl(targetUrl), 'https://phish.report/');

      expect(WebReportService.microsoftSmartScreen.supportsUrlParam, isFalse);
      expect(
        WebReportService.microsoftSmartScreen.buildReportUrl(targetUrl),
        'https://www.microsoft.com/en-us/wdsi/support/report-unsafe-site-guest',
      );
    });

    test('exposes expected EmailReportTarget addresses', () {
      expect(EmailReportTarget.apwg.address, 'reportphishing@apwg.org');
      expect(EmailReportTarget.netcraft.address, 'scam@netcraft.com');
      expect(EmailReportTarget.verbraucherzentrale.address, 'phishing@vz-nrw.de');
    });
  });

  group('extractReportableLinks', () {
    test('deduplicates HTML and plain links, prefers non-empty anchor, ignores non-http(s), sorts suspicious first', () {
      final doc = _linkDoc([
        ('Benign site', 'https://example.org/home#section'),
        ('Contact us', 'mailto:help@example.org'),
        ('Run', 'javascript:alert(1)'),
        // Suspicious: mismatch + insecure credential path + userinfo -> multiple reasons
        ('https://paypal.com/login', 'http://paypal@evil.example/login?tok=1'),
        // Empty anchor first; later occurrence in doc has anchor text
        ('', 'https://192.168.1.50/signin?x=1'),
        ('Sign in now', 'https://192.168.1.50/signin?x=1#top'),
      ]);
      final view = _view(
        doc: doc,
        plainText: 'Also visit https://example.org/home?ignored=no#x and http://paypal@evil.example/login?tok=1 and https://docs.example.org/help',
      );

      final links = extractReportableLinks(summary: _summary(), view: view);

      // Should ignore mailto/javascript and deduplicate evil.example and 192.168.1.50.
      // example.org/home vs example.org/home?ignored=no differ when stripQuery:false.
      expect(links.map((l) => l.host).toList(), [
        'evil.example', // 3 reasons: userinfo, domain mismatch, insecure credential
        '192.168.1.50', // 1 reason: ip address
        'example.org', // benign
        'example.org', // benign (?ignored=no)
        'docs.example.org', // benign
      ]);

      expect(links[0].suspicious, isTrue);
      expect(links[0].reasons.length, greaterThan(links[1].reasons.length));
      expect(links[0].sanitizedUrl, 'https://evil.example/login'.replaceFirst('https://', 'http://'));
      expect(links[0].urlFor(stripQuery: true), 'http://evil.example/login');
      expect(links[0].urlFor(stripQuery: false), 'http://evil.example/login?tok=1');

      // Preferred non-empty anchor text from second duplicate occurrence
      expect(links[1].anchorText, 'Sign in now');
      expect(links[1].suspicious, isTrue);

      // Benign links stay in relative order
      expect(links[2].suspicious, isFalse);
      expect(links[2].sanitizedUrl, 'https://example.org/home');
      expect(links[4].sanitizedUrl, 'https://docs.example.org/help');
    });

    test('falls back to nativeRender.reader.document and summary.snippet when nativeContent body text is empty', () {
      final view = _view(
        readerDoc: _linkDoc([('Update', 'https://paypal-verify.evil.top/login?a=1')]),
        plainText: '',
      );
      final links = extractReportableLinks(
        summary: _summary(snippet: 'Fallback link https://benign.example/info'),
        view: view,
      );
      expect(links.length, 2);
      expect(links.first.host, 'paypal-verify.evil.top');
      expect(links.first.suspicious, isTrue);
      expect(links.last.host, 'benign.example');
      expect(links.last.suspicious, isFalse);
    });
  });

  group('redactEmailAddress', () {
    test('redacts plain and URL-encoded forms case-insensitively', () {
      const own = 'Alice.Smith+work@Example.COM';
      final encoded = Uri.encodeComponent(own);
      final atEncoded = own.replaceAll('@', '%40');
      final input =
          'Hello alice.smith+work@example.com, click https://evil.test/?u=$encoded&m=${atEncoded.toLowerCase()}';
      expect(
        redactEmailAddress(input, own),
        'Hello [redacted], click https://evil.test/?u=[redacted]&m=[redacted]',
      );
    });

    test('returns text unchanged when ownEmail is blank', () {
      expect(redactEmailAddress('hello@example.org', '   '), 'hello@example.org');
    });
  });

  group('buildPhishingReportDraft', () {
    test('includes metadata, signals, URLs, filtered headers, body, and redacts ownEmail', () {
      final summary = _summary(
        subject: 'Action needed for alice@mycorp.example',
        fromName: 'Bank',
        fromEmail: 'notice@evil.example',
        replyToName: 'Scammer',
        replyToEmail: 'drop@gmail.com',
        fullTime: 'Fri, 11 Dec 2026 08:30:00 +0100',
        messageId: '<123@evil.example>',
      );
      final verdict = const SpamVerdict(
        accountId: 'acc-1',
        messageId: 'm1',
        level: ThreatLevel.phishing,
        phishingScore: 85,
        signals: [
          SpamSignal(code: 'link_domain_mismatch', category: SignalCategory.link, phishingPoints: 65, detail: 'bank.de -> evil.example'),
          SpamSignal(code: 'auth_dmarc_fail', category: SignalCategory.auth, phishingPoints: 65),
        ],
        scannedAtMs: 1000,
      );
      final headers = <MapEntry<String, String>>[
        const MapEntry('From', 'Bank <notice@evil.example>'),
        const MapEntry('Authentication-Results', 'mx.example; dmarc=fail'),
        const MapEntry('X-Unrelated-Custom', 'should-not-be-included'),
        for (var i = 1; i <= 12; i++) MapEntry('Received', 'from hop-$i.example by mx.example'),
      ];
      final view = _view(
        headers: headers,
        doc: _linkDoc([
          for (var i = 1; i <= 25; i++) ('Link $i', 'https://evil.example/p$i?email=alice%40mycorp.example'),
        ]),
        plainText: 'Dear alice@mycorp.example, please sign in.',
        attachments: [
          {'attachmentId': 'att-1', 'filename': 'malware.html', 'mimeType': 'text/html', 'size': 120},
        ],
      );

      final draft = buildPhishingReportDraft(
        accountId: 'acc-1',
        ownEmail: 'alice@mycorp.example',
        summary: summary,
        view: view,
        verdict: verdict,
        target: EmailReportTarget.apwg,
        redactOwnAddress: true,
        includeHeaders: true,
        stripLinkQueries: false,
      );

      expect(draft.accountId, 'acc-1');
      expect(draft.to, 'reportphishing@apwg.org');
      expect(draft.kind, DraftKind.forward);
      expect(draft.attachments, isEmpty);
      expect(draft.subject, 'Phishing report: Action needed for [redacted]');

      expect(draft.body, contains('Phishing / suspicious email report'));
      expect(draft.body, contains('From: Bank <notice@evil.example>'));
      expect(draft.body, contains('Reply-To: Scammer <drop@gmail.com>'));
      expect(draft.body, contains('Date: Fri, 11 Dec 2026 08:30:00 +0100'));
      expect(draft.body, contains('Message-ID: <123@evil.example>'));
      expect(draft.body, contains('link_domain_mismatch: bank.de -> evil.example'));
      expect(draft.body, contains('auth_dmarc_fail'));

      // Up to 20 URLs and own email redacted even in URL-encoded query
      expect(draft.body, contains('https://evil.example/p1?email=[redacted]'));
      expect(draft.body, contains('https://evil.example/p20?email=[redacted]'));
      expect(draft.body, isNot(contains('https://evil.example/p21')));

      // Security headers kept, unrelated dropped, Received capped at 10
      expect(draft.body, contains('authentication-results: mx.example; dmarc=fail'));
      expect(draft.body, isNot(contains('x-unrelated-custom')));
      expect(draft.body, contains('from hop-10.example'));
      expect(draft.body, isNot(contains('from hop-11.example')));

      expect(draft.body, contains('Dear [redacted], please sign in.'));
      expect(draft.body, isNot(contains('alice@mycorp.example')));
      expect(draft.body, isNot(contains('alice%40mycorp.example')));
    });

    test('respects redactOwnAddress: false, includeHeaders: false, stripLinkQueries: true, and subject dedup', () {
      final summary = _summary(
        subject: 'Phishing report: Already prefixed for alice@mycorp.example',
        replyToEmail: 'alert@evil.example', // same as From -> omitted
      );
      final view = _view(
        headers: const [MapEntry('Authentication-Results', 'mx; dmarc=fail')],
        doc: _linkDoc([('Click', 'https://evil.example/login?u=alice%40mycorp.example')]),
        plainText: 'Body for alice@mycorp.example',
      );

      final draft = buildPhishingReportDraft(
        accountId: 'acc-1',
        ownEmail: 'alice@mycorp.example',
        summary: summary,
        view: view,
        target: EmailReportTarget.verbraucherzentrale,
        redactOwnAddress: false,
        includeHeaders: false,
        stripLinkQueries: true,
      );

      expect(draft.to, 'phishing@vz-nrw.de');
      expect(draft.subject, 'Phishing report: Already prefixed for alice@mycorp.example');
      expect(draft.body, isNot(contains('Reply-To:')));
      expect(draft.body, isNot(contains('authentication-results:')));
      expect(draft.body, contains('- https://evil.example/login'));
      expect(draft.body, isNot(contains('?u=')));
      expect(draft.body, contains('Body for alice@mycorp.example'));
    });

    test('caps header section at 8192 chars and body section at 24576 chars', () {
      final hugeHeader = 'v=${'a' * 10000}';
      final hugeBody = 'b' * 30000;
      final view = _view(
        headers: [MapEntry('DKIM-Signature', hugeHeader)],
        plainText: hugeBody,
      );
      final draft = buildPhishingReportDraft(
        accountId: 'acc-1',
        ownEmail: 'me@example.org',
        summary: _summary(subject: ''),
        view: view,
        target: EmailReportTarget.netcraft,
      );

      expect(draft.to, 'scam@netcraft.com');
      expect(draft.subject, 'Phishing report: (no subject)');
      // Total length stays bounded well below raw 10000 + 30000
      final headerStart = draft.body.indexOf('Relevant headers:\n');
      final origStart = draft.body.indexOf('Original message:\n');
      expect(headerStart, greaterThan(0));
      expect(origStart, greaterThan(headerStart));
      final headerSection = draft.body.substring(headerStart, origStart).trimRight();
      final bodySection = draft.body.substring(origStart + 'Original message:\n'.length);
      expect(headerSection.length, 8192);
      expect(bodySection.length, 24576);
    });
  });

  group('MailController phishing reporting', () {
    test('preparePhishingReport reuses open reader view, fetches closed message, and handles errors', () async {
      final phish = FakeMessage(
        id: 'm-phish',
        subject: 'Urgent update for me@example.org',
        fromName: 'PayPal Support',
        fromEmail: 'spoof@evil.xyz',
        replyToEmail: 'collect@gmail.com',
        body: 'Hello me@example.org, verify at https://evil.xyz/login?u=me%40example.org',
        headers: const [
          {'name': 'Authentication-Results', 'value': 'mx.example; dmarc=fail'},
        ],
        links: const [
          ('https://paypal.com/verify', 'https://evil.xyz/login?u=me%40example.org'),
        ],
      );
      final closed = FakeMessage(
        id: 'm-closed',
        subject: 'Closed suspicious',
        fromName: 'Sender',
        fromEmail: 'sender@other.example',
        body: 'Check https://192.0.2.1/auth',
      );
      final fake = FakeMailBackend(
        accounts: [
          {'provider': 'imap', 'email': 'me@example.org', 'imap': {'imapHost': 'imap.example.org'}},
        ],
        folders: {
          'imap:me@example.org': {
            'inbox': [phish, closed],
          },
        },
      )..registry['activeId'] = 'imap:me@example.org';

      final filter = SpamFilterService(
        store: SpamStore(),
        readConfig: () => const SpamConfig(spamAction: SpamAction.warn, phishingAction: SpamAction.warn),
      );
      final mail = MailController(api: MailApi(fake), notifications: fake.notifications, spamFilter: filter);
      addTearDown(mail.dispose);

      // No active account before start()
      expect(await mail.preparePhishingReport('m-phish'), isNull);
      expect(
        mail.phishingReportDraft(summary: _summary(), target: EmailReportTarget.apwg),
        isNull,
      );

      await mail.start();

      // Open m-phish in the reader so reader.view is populated
      await mail.open('m-phish');
      final callsBeforeReuse = fake.calls.where((c) => c == 'reader.open').length;

      final openReport = await mail.preparePhishingReport('m-phish');
      expect(openReport, isNotNull);
      expect(openReport!.summary.id, 'm-phish');
      expect(openReport.view, isNotNull);
      expect(openReport.verdict?.level, ThreatLevel.phishing);
      expect(openReport.links.first.host, 'evil.xyz');
      expect(openReport.links.first.suspicious, isTrue);
      // Reused reader.view without issuing an extra reader.open call
      expect(fake.calls.where((c) => c == 'reader.open').length, callsBeforeReuse);

      // Build draft through controller
      final draft = mail.phishingReportDraft(
        summary: openReport.summary,
        view: openReport.view,
        verdict: openReport.verdict,
        target: EmailReportTarget.apwg,
      );
      expect(draft, isNotNull);
      expect(draft!.accountId, 'imap:me@example.org');
      expect(draft.to, 'reportphishing@apwg.org');
      expect(draft.subject, 'Phishing report: Urgent update for [redacted]');
      expect(draft.body, isNot(contains('me@example.org')));
      expect(draft.body, isNot(contains('me%40example.org')));
      expect(draft.body, contains('https://evil.xyz/login'));
      expect(draft.body, contains('authentication-results: mx.example; dmarc=fail'));

      // Prepare for m-closed (not open in reader) -> calls reader.open
      final closedReport = await mail.preparePhishingReport('m-closed');
      expect(closedReport, isNotNull);
      expect(closedReport!.view, isNotNull);
      expect(closedReport.links.first.host, '192.0.2.1');
      expect(closedReport.links.first.suspicious, isTrue);
      expect(fake.calls.where((c) => c == 'reader.open').length, callsBeforeReuse + 1);

      // Graceful fallback to view == null when reader.open fails
      fake.failing['reader.open'] = 'network_error';
      final fallbackReport = await mail.preparePhishingReport('m-closed');
      expect(fallbackReport, isNotNull);
      expect(fallbackReport!.view, isNull);
      expect(fallbackReport.links.single.host, '192.0.2.1');

      // Unknown message id -> null
      expect(await mail.preparePhishingReport('does-not-exist'), isNull);
    });
  });
}
