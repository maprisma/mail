import 'dart:io';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';
import 'package:test/test.dart';

Summary _summary({
  String id = 'm1',
  String subject = 'Hello',
  String snippet = 'Normal message body.',
  String fromName = 'Alice',
  String fromEmail = 'alice@example.org',
  String replyToEmail = '',
  String replyToName = '',
  bool unread = true,
  bool isSent = false,
  bool isDraft = false,
}) =>
    Summary({
      'id': id,
      'subject': subject,
      'snippet': snippet,
      'from': {'display': fromName, 'name': fromName, 'email': fromEmail},
      'replyTo': {'display': replyToName, 'name': replyToName, 'email': replyToEmail},
      'unread': unread,
      'isSent': isSent,
      'isDraft': isDraft,
      'labelIds': [if (unread) 'UNREAD', if (isSent) 'SENT', if (!isSent && !isDraft) 'INBOX'],
    });

Map<String, dynamic> _view({
  List<MapEntry<String, String>> headers = const [],
  String plainText = '',
  DocNode? doc,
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
      if (doc != null) 'nativeRender': {'document': doc.raw},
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
                  {'type': 'text', 'text': anchor},
                ],
              },
            ],
          },
      ],
    });

/// Waits for background async spam scans on [MailController] to finish.
Future<void> _waitForScan(MailController mail) async {
  for (var i = 0; i < 40; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (!mail.scanningSpam) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      if (!mail.scanningSpam) break;
    }
  }
}

void main() {
  group('Normalization & domain helpers', () {
    test('extractOrgDomain handles standard, multi-part suffixes, trailing dots, and IPs', () {
      expect(extractOrgDomain('www.example.com'), 'example.com');
      expect(extractOrgDomain('a.b.c.example.org.'), 'example.org');
      expect(extractOrgDomain('EXAMPLE.DE'), 'example.de');
      expect(extractOrgDomain('mail.bank.co.uk'), 'bank.co.uk');
      expect(extractOrgDomain('www.shop.com.au'), 'shop.com.au');
      expect(extractOrgDomain('portal.sub.co.jp'), 'sub.co.jp');
      expect(extractOrgDomain('billing.store.com.br'), 'store.com.br');
      expect(extractOrgDomain('192.168.1.10'), '192.168.1.10');
      expect(extractOrgDomain('[2001:db8::1]'), '[2001:db8::1]');
      expect(extractOrgDomain(''), '');
      expect(extractOrgDomain('localhost'), 'localhost');
      expect(extractOrgDomain('mail.\u200Bexample.com'), 'example.com');
    });

    test('extractEmailDomain extracts bare and angle-bracket domains', () {
      expect(extractEmailDomain('Alice@Sub.Example.ORG'), 'sub.example.org');
      expect(extractEmailDomain('"Bob" <bob@mail.bank.co.uk>'), 'mail.bank.co.uk');
      expect(extractEmailDomain('not-an-email'), '');
      expect(extractEmailDomain('@missing-local.com'), '');
    });

    test('normalizeRuleEntry normalizes valid emails/domains and rejects invalid inputs', () {
      expect(normalizeRuleEntry('  Alice@Example.ORG  '), 'alice@example.org');
      expect(normalizeRuleEntry('@Example.ORG'), '@example.org');
      expect(normalizeRuleEntry('Example.CO.UK'), '@example.co.uk');
      expect(normalizeRuleEntry('user+tag@sub.example.com'), 'user+tag@sub.example.com');
      expect(normalizeRuleEntry('\u200Balice@example.org'), 'alice@example.org');

      // Invalid entries
      expect(normalizeRuleEntry(''), '');
      expect(normalizeRuleEntry('   '), '');
      expect(normalizeRuleEntry('localhost'), '');
      expect(normalizeRuleEntry('@localhost'), '');
      expect(normalizeRuleEntry('user@localhost'), '');
      expect(normalizeRuleEntry('not a domain.com'), '');
      expect(normalizeRuleEntry('bad email@example.com'), '');
      expect(normalizeRuleEntry('@-bad.com'), '');
      expect(normalizeRuleEntry('@bad..com'), '');
      expect(normalizeRuleEntry('${'a' * 250}@example.com'), '');
    });

    test('matchesSenderRules matches exact emails, exact domains, and subdomains safely', () {
      final rules = [
        normalizeRuleEntry('vip@partner.org'),
        normalizeRuleEntry('@trusted.co.uk'),
      ];

      expect(matchesSenderRules('vip@partner.org', rules), isTrue);
      expect(matchesSenderRules('VIP@PARTNER.ORG', rules), isTrue);
      expect(matchesSenderRules('other@partner.org', rules), isFalse);

      expect(matchesSenderRules('alerts@trusted.co.uk', rules), isTrue);
      expect(matchesSenderRules('noreply@mail.sub.trusted.co.uk', rules), isTrue);
      // Must NOT match lookalike suffix domains that merely end with the string
      expect(matchesSenderRules('evil@nottrusted.co.uk', rules), isFalse);
      expect(matchesSenderRules('evil@trusted.co.uk.evil.com', rules), isFalse);
      expect(matchesSenderRules('', rules), isFalse);
    });

    test('normalizeForSpoofCheck folds Cyrillic, Greek, fullwidth, and strips invisible/bidi chars', () {
      // Cyrillic 'а' (U+0430), 'р' (U+0440), 'е' (U+0435), 'о' (U+043E), 'с' (U+0441)
      expect(normalizeForSpoofCheck('P\u0430yP\u0430l'), 'paypal');
      expect(normalizeForSpoofCheck('\u0440\u0430y\u0440\u0430l'), 'paypal');
      expect(normalizeForSpoofCheck('Mi\u0441r\u043es\u043eft'), 'microsoft');
      // Greek 'α' (U+03B1), 'ο' (U+03BF), 'ε' (U+03B5)
      expect(normalizeForSpoofCheck('\u03B1ppl\u03B5'), 'apple');
      expect(normalizeForSpoofCheck('g\u03BF\u03BFgle'), 'google');
      // Fullwidth ASCII
      expect(normalizeForSpoofCheck('\uFF30\uFF41\uFF59\uFF30\uFF41\uFF4C'), 'paypal');
      // Zero-width and bidi override characters
      expect(normalizeForSpoofCheck('P\u200Ba\u200Cy\u200DP\uFEFFa\u202El\u00AD'), 'paypal');
    });

    test('hasMixedScripts detects Latin+Cyrillic and Latin+Greek but not pure single scripts', () {
      expect(hasMixedScripts('paypal.com'), isFalse);
      expect(hasMixedScripts('привет'), isFalse);
      expect(hasMixedScripts('ελλάδα'), isFalse);
      expect(hasMixedScripts('p\u0430ypal.com'), isTrue); // Latin + Cyrillic
      expect(hasMixedScripts('p\u03B1ypal.com'), isTrue); // Latin + Greek
    });

    test('isIpHost detects IPv4, bracketed IPv6, decimal, and hex IP hosts', () {
      expect(isIpHost('192.168.1.1'), isTrue);
      expect(isIpHost('8.8.4.4'), isTrue);
      expect(isIpHost('[::1]'), isTrue);
      expect(isIpHost('[2001:db8::42]'), isTrue);
      expect(isIpHost('2130706433'), isTrue);
      expect(isIpHost('0x7f000001'), isTrue);
      expect(isIpHost('0x7f.0.0.1'), isTrue);
      expect(isIpHost('example.com'), isFalse);
      expect(isIpHost(''), isFalse);
    });
  });

  group('Header analyzer', () {
    test('recognizes SpamAssassin, Rspamd, and Microsoft Forefront/Exchange spam & phishing headers', () {
      final s = _summary(fromEmail: 'promo@sender.example');

      final saFlag = analyzeHeaders(
        summary: s,
        headers: const [MapEntry('x-spam-flag', 'YES')],
        trustServerHeaders: true,
      );
      expect(saFlag.signals.any((x) => x.code == 'server_spam_flag' && x.authoritative), isTrue);

      final saStatus = analyzeHeaders(
        summary: s,
        headers: const [MapEntry('x-spam-status', 'Yes, score=8.2 required=5.0')],
        trustServerHeaders: true,
      );
      expect(saStatus.signals.any((x) => x.code == 'server_spam_flag' && x.authoritative), isTrue);

      final saStatusLow = analyzeHeaders(
        summary: s,
        headers: const [MapEntry('x-spam-status', 'No, score=1.2 required=5.0')],
        trustServerHeaders: true,
      );
      expect(saStatusLow.signals.where((x) => x.category == SignalCategory.serverHeader), isEmpty);

      final rspamd = analyzeHeaders(
        summary: s,
        headers: const [MapEntry('x-rspamd-action', 'reject')],
        trustServerHeaders: true,
      );
      expect(rspamd.signals.any((x) => x.code == 'server_spam_flag' && x.authoritative), isTrue);

      final forefrontPhish = analyzeHeaders(
        summary: s,
        headers: const [MapEntry('x-forefront-antispam-report', 'CIP:1.2.3.4;CAT:PHSH;SCL:6;SFV:SPM')],
        trustServerHeaders: true,
      );
      expect(forefrontPhish.signals.any((x) => x.code == 'server_phishing_flag' && x.authoritative), isTrue);
      expect(forefrontPhish.signals.any((x) => x.code == 'server_spam_flag' && x.detail == 'SCL:6'), isTrue);

      final forefrontSclOnly = analyzeHeaders(
        summary: s,
        headers: const [MapEntry('x-forefront-antispam-report', 'CIP:1.2.3.4;SCL:6')],
        trustServerHeaders: true,
      );
      expect(forefrontSclOnly.signals.any((x) => x.code == 'server_spam_flag'), isTrue);
    });

    test('trustServerHeaders: false completely ignores all server spam/phishing headers', () {
      final s = _summary(fromEmail: 'promo@sender.example');
      final res = analyzeHeaders(
        summary: s,
        headers: const [
          MapEntry('x-spam-flag', 'YES'),
          MapEntry('x-spam-status', 'Yes, score=12.4'),
          MapEntry('x-rspamd-action', 'reject'),
          MapEntry('x-forefront-antispam-report', 'CAT:PHSH;SCL:9'),
          MapEntry('x-gm-spam', '1'),
        ],
        trustServerHeaders: false,
      );
      expect(res.signals.where((x) => x.category == SignalCategory.serverHeader), isEmpty);
    });

    test('Authentication-Results: dmarc=fail triggers phishing; spf=fail + aligned dkim=pass is NOT penalized', () {
      final s = _summary(fromEmail: 'alerts@bank.example');

      final dmarcFail = analyzeHeaders(
        summary: s,
        headers: const [
          MapEntry('authentication-results', 'mx.local; spf=fail; dkim=fail; dmarc=fail header.from=bank.example'),
        ],
        trustServerHeaders: true,
      );
      expect(dmarcFail.context.dmarcFailed, isTrue);
      expect(dmarcFail.signals.any((x) => x.code == 'auth_dmarc_fail' && x.authoritative && x.phishingPoints >= 60), isTrue);

      // Legitimate forwarding: SPF breaks at forwarder, aligned DKIM survives
      final forwarded = analyzeHeaders(
        summary: s,
        headers: const [
          MapEntry('authentication-results', 'mx.local; spf=fail smtp.mailfrom=bank.example; dkim=pass header.d=mail.bank.example; dmarc=pass'),
        ],
        trustServerHeaders: true,
      );
      expect(forwarded.context.spfFailed, isTrue);
      expect(forwarded.context.dkimPassed, isTrue);
      expect(forwarded.signals.where((x) => x.category == SignalCategory.auth), isEmpty);

      // Even without explicit dmarc=pass, spf=fail + aligned dkim=pass is NOT penalized
      final forwardedNoDmarc = analyzeHeaders(
        summary: s,
        headers: const [
          MapEntry('authentication-results', 'mx.local; spf=fail; dkim=pass header.d=bank.example'),
        ],
        trustServerHeaders: true,
      );
      expect(forwardedNoDmarc.signals.where((x) => x.category == SignalCategory.auth), isEmpty);
    });

    test('top-most Authentication-Results wins over attacker-forged lower dmarc=pass header', () {
      final s = _summary(fromEmail: 'security@paypal.com');
      final res = analyzeHeaders(
        summary: s,
        headers: const [
          MapEntry('authentication-results', 'mx.receiver.net; spf=fail; dmarc=fail header.from=paypal.com'),
          MapEntry('authentication-results', 'mx.attacker.evil; spf=pass; dkim=pass header.d=paypal.com; dmarc=pass'),
        ],
        trustServerHeaders: true,
      );
      expect(res.context.dmarcFailed, isTrue);
      expect(res.context.dmarcPassed, isFalse);
      expect(res.signals.any((x) => x.code == 'auth_dmarc_fail'), isTrue);
    });

    test('display-name embedded email spoofing vs legitimate same-org display name', () {
      final spoof = analyzeHeaders(
        summary: _summary(fromName: 'security@paypal.com', fromEmail: 'attacker@evil.xyz'),
        headers: const [],
        trustServerHeaders: true,
      );
      expect(spoof.signals.any((x) => x.code == 'header_display_email_spoof' && x.authoritative), isTrue);

      final legit = analyzeHeaders(
        summary: _summary(fromName: 'support@mail.example.org', fromEmail: 'noreply@example.org'),
        headers: const [],
        trustServerHeaders: true,
      );
      expect(legit.signals.any((x) => x.code == 'header_display_email_spoof'), isFalse);
    });

    test('brand impersonation catches fake Sparkasse but allows real sparkasse.de', () {
      final fake = analyzeHeaders(
        summary: _summary(fromName: 'Sparkasse Sicherheit', fromEmail: 'help@evil.org'),
        headers: const [],
        trustServerHeaders: true,
      );
      expect(fake.signals.any((x) => x.code == 'header_brand_impersonation'), isTrue);

      final fakeFreemail = analyzeHeaders(
        summary: _summary(fromName: 'Sparkasse Sicherheit', fromEmail: 'sparkasse.alert@gmail.com'),
        headers: const [],
        trustServerHeaders: true,
      );
      final freemailSig = fakeFreemail.signals.firstWhere((x) => x.code == 'header_brand_impersonation');
      final nonFreemailSig = fake.signals.firstWhere((x) => x.code == 'header_brand_impersonation');
      expect(freemailSig.phishingPoints, greaterThan(nonFreemailSig.phishingPoints));

      final real = analyzeHeaders(
        summary: _summary(fromName: 'Sparkasse Sicherheit', fromEmail: 'info@mail.sparkasse.de'),
        headers: const [],
        trustServerHeaders: true,
      );
      expect(real.signals.any((x) => x.code == 'header_brand_impersonation'), isFalse);
    });

    test('freemail Reply-To hijacking detected; mailing list (List-Id) and SRS Return-Path tolerated', () {
      final bec = analyzeHeaders(
        summary: _summary(
          fromName: 'CEO',
          fromEmail: 'ceo@corp.com',
          replyToEmail: 'ceo.urgent@gmail.com',
        ),
        headers: const [],
        trustServerHeaders: true,
      );
      expect(bec.signals.any((x) => x.code == 'header_reply_to_freemail'), isTrue);

      // Mailing list suppresses Reply-To & Return-Path mismatch
      final listMail = analyzeHeaders(
        summary: _summary(
          fromName: 'Jane Dev',
          fromEmail: 'jane@corp.com',
          replyToEmail: 'list@gmail.com',
        ),
        headers: const [
          MapEntry('list-id', '<dev-list.example.org>'),
          MapEntry('return-path', '<bounce@lists.example.org>'),
          MapEntry('message-id', '<123@corp.com>'),
        ],
        trustServerHeaders: true,
      );
      expect(listMail.context.isMailingList, isTrue);
      expect(listMail.signals.any((x) => x.code == 'header_reply_to_freemail'), isFalse);
      expect(listMail.signals.any((x) => x.code == 'header_return_path_mismatch'), isFalse);

      // SRS Return-Path suppresses Return-Path mismatch and standalone SPF fail
      final srsMail = analyzeHeaders(
        summary: _summary(fromEmail: 'friend@orig-domain.org'),
        headers: const [
          MapEntry('return-path', '<SRS0=abcd=ef=orig-domain.org=friend@forwarder.net>'),
          MapEntry('authentication-results', 'mx.local; spf=fail'),
          MapEntry('message-id', '<srs1@orig-domain.org>'),
        ],
        trustServerHeaders: true,
      );
      expect(srsMail.signals.any((x) => x.code == 'header_return_path_mismatch'), isFalse);
      expect(srsMail.signals.any((x) => x.code == 'auth_spf_fail'), isFalse);
    });

    test('detects punycode/mixed-script sender, combined SPF+DKIM fail, standalone SPF fail, and ARC rescue', () {
      final puny = analyzeHeaders(
        summary: _summary(fromEmail: 'info@xn--pypal-4ve.com'),
        headers: const [],
        trustServerHeaders: true,
      );
      expect(puny.signals.any((x) => x.code == 'header_punycode_sender'), isTrue);

      final spfDkim = analyzeHeaders(
        summary: _summary(fromEmail: 'info@example.org'),
        headers: const [MapEntry('authentication-results', 'mx.local; spf=fail; dkim=fail')],
        trustServerHeaders: true,
      );
      expect(spfDkim.signals.any((x) => x.code == 'auth_spf_dkim_fail'), isTrue);

      final spfOnly = analyzeHeaders(
        summary: _summary(fromEmail: 'info@example.org'),
        headers: const [MapEntry('authentication-results', 'mx.local; spf=fail')],
        trustServerHeaders: true,
      );
      expect(spfOnly.signals.any((x) => x.code == 'auth_spf_fail'), isTrue);

      // Unverified ARC-Authentication-Results alone (without receiving MX arc=pass) MUST NOT grant dmarcPassed
      final forgedArc = analyzeHeaders(
        summary: _summary(fromEmail: 'info@example.org'),
        headers: const [
          MapEntry('arc-authentication-results', 'i=1; evil.mx; arc=pass; dmarc=pass'),
        ],
        trustServerHeaders: true,
      );
      expect(forgedArc.context.dmarcPassed, isFalse);

      // Verified receiving MX arc=pass + ARC dmarc=pass DOES rescue forwarded mail
      final arcRescued = analyzeHeaders(
        summary: _summary(fromEmail: 'info@example.org'),
        headers: const [
          MapEntry('authentication-results', 'mx.local; arc=pass; spf=fail'),
          MapEntry('arc-authentication-results', 'i=1; mx.fwd; arc=pass; dmarc=pass'),
        ],
        trustServerHeaders: true,
      );
      expect(arcRescued.context.dmarcPassed, isTrue);

      // Unaligned attacker DKIM pass must NOT erase SPF failure
      final unalignedDkim = analyzeHeaders(
        summary: _summary(fromEmail: 'alerts@bank.example'),
        headers: const [
          MapEntry('authentication-results', 'mx.local; spf=fail; dkim=pass header.d=attacker.xyz'),
        ],
        trustServerHeaders: true,
      );
      expect(unalignedDkim.signals.any((x) => x.code == 'auth_spf_fail'), isTrue);

      // Legitimate EU/German single-script Punycode IDN (müller.de -> xn--mller-kva.de) is NOT flagged as homograph,
      // while Cyrillic homograph (xn--80ak6aa92e.com -> Cyrillic apple.com) IS flagged!
      expect(decodePunycodeLabel('xn--mller-kva'), 'müller');
      expect(isSuspiciousIdnHost('xn--mller-kva.de'), isFalse);
      expect(isSuspiciousIdnHost('xn--80ak6aa92e.com'), isTrue);

      // WHATWG tab/newline URL evasion is caught and 3-letter brand lookalikes (dhl-paket.evil.xyz) are caught
      final tabEvasion = inspectSingleLink('java\tscript:alert(1)');
      expect(tabEvasion.suspicious, isTrue);
      expect(tabEvasion.reasons, contains('link_dangerous_scheme'));
      final dhlLookalike = inspectSingleLink('https://dhl-paket.evil.xyz/pay');
      expect(dhlLookalike.suspicious, isTrue);
      expect(dhlLookalike.reasons, contains('link_brand_lookalike'));

      // extractHeaders normalizes header names to lowercase and skips empty names
      final extracted = extractHeaders({
        'payload': {
          'headers': [
            {'name': 'X-Spam-Flag', 'value': ' YES '},
            {'name': '', 'value': 'ignored'},
          ],
        },
      });
      expect(extracted, hasLength(1));
      expect(extracted.single.key, 'x-spam-flag');
      expect(extracted.single.value, 'YES');
    });
  });

  group('Link analyzer', () {
    test('detects anchor text vs href domain mismatch', () {
      final res = analyzeLinks(
        document: _linkDoc([('https://paypal.com/login', 'https://evil-site.xyz/steal')]),
      );
      expect(res.signals.any((x) => x.code == 'link_domain_mismatch' && x.authoritative), isTrue);
    });

    test('does NOT trigger domain mismatch for safe same-org subdomains (.co.uk)', () {
      final res = analyzeLinks(
        document: _linkDoc([('https://mail.example.co.uk/docs', 'https://www.example.co.uk/docs')]),
      );
      expect(res.signals.any((x) => x.code == 'link_domain_mismatch'), isFalse);
      expect(res.signals, isEmpty);
    });

    test('detects @ userinfo trick, raw IP URL, punycode, and mixed-script homograph', () {
      final userinfo = analyzeLinks(plainText: 'Visit https://paypal.com@evil.xyz/login now.');
      expect(userinfo.signals.any((x) => x.code == 'link_userinfo_trick' && x.authoritative), isTrue);

      final rawIp = analyzeLinks(plainText: 'Login at http://185.10.20.30/account');
      expect(rawIp.signals.any((x) => x.code == 'link_ip_address'), isTrue);

      final punycode = analyzeLinks(plainText: 'Verify https://xn--pypal-4ve.com/verify');
      expect(punycode.signals.any((x) => x.code == 'link_punycode_homograph'), isTrue);

      final mixedScript = analyzeLinks(
        document: _linkDoc([('Verify', 'https://p\u0430ypal.com/verify')]),
      );
      expect(mixedScript.signals.any((x) => x.code == 'link_punycode_homograph'), isTrue);
    });

    test('detects brand typosquats and hyphenated lookalikes while allowing official domains', () {
      final leet = analyzeLinks(plainText: 'https://paypa1.com/login');
      expect(leet.signals.any((x) => x.code == 'link_brand_lookalike'), isTrue);

      final hyphen = analyzeLinks(plainText: 'https://paypal-verify.top/account');
      expect(hyphen.signals.any((x) => x.code == 'link_brand_lookalike'), isTrue);
      expect(hyphen.signals.any((x) => x.code == 'link_high_risk_tld'), isTrue);

      final editDist = analyzeLinks(plainText: 'https://microsaft.com/signin');
      expect(editDist.signals.any((x) => x.code == 'link_brand_lookalike'), isTrue);

      final official = analyzeLinks(plainText: 'https://www.paypal.com/signin');
      expect(official.signals.any((x) => x.code == 'link_brand_lookalike'), isFalse);
    });

    test('detects insecure http:// credential path without flagging normal http:// links', () {
      final insecureLogin = analyzeLinks(plainText: 'http://portal.example.org/login');
      expect(insecureLogin.signals.any((x) => x.code == 'link_insecure_credential'), isTrue);

      final benignHttp = analyzeLinks(plainText: 'http://example.org/blog/2026/news');
      expect(benignHttp.signals.any((x) => x.code == 'link_insecure_credential'), isFalse);

      final dangerousScheme = analyzeLinks(document: _linkDoc([('Click', 'javascript:alert(1)')]));
      expect(dangerousScheme.signals.any((x) => x.code == 'link_dangerous_scheme' && x.authoritative), isTrue);

      final shortener = analyzeLinks(plainText: 'Check https://bit.ly/3xyzabc');
      expect(shortener.signals.any((x) => x.code == 'link_shortener'), isTrue);
    });

    test('inspectSingleLink evaluates individual clicked links and flagged-message context', () {
      final mismatch = inspectSingleLink(
        'https://evil-site.xyz/steal',
        anchorText: 'https://paypal.com/login',
      );
      expect(mismatch.suspicious, isTrue);
      expect(mismatch.reasons, contains('link_domain_mismatch'));
      expect(mismatch.host, 'evil-site.xyz');

      final safe = inspectSingleLink(
        'https://www.example.co.uk/docs',
        anchorText: 'https://mail.example.co.uk/docs',
      );
      expect(safe.suspicious, isFalse);
      expect(safe.reasons, isEmpty);

      final flaggedVerdict = SpamVerdict(
        accountId: 'acc1',
        messageId: 'm1',
        level: ThreatLevel.phishing,
        phishingScore: 80,
        scannedAtMs: 1,
      );
      final safeInFlagged = inspectSingleLink('https://example.org/info', verdict: flaggedVerdict);
      expect(safeInFlagged.suspicious, isTrue);
      expect(safeInFlagged.fromFlaggedMessage, isTrue);
      expect(safeInFlagged.reasons, isEmpty);
    });
  });

  group('Content & attachment analyzer', () {
    test('detects RTL-override filename spoofing, double extensions (with trailing spaces), and dangerous attachments', () {
      final bidi = analyzeContent(
        subject: 'Invoice',
        plainText: 'See attached.',
        attachments: [
          {'filename': 'invoice\u202Efdp.exe'},
        ],
      );
      expect(bidi.any((x) => x.code == 'attachment_bidi_spoof' && x.authoritative), isTrue);

      final doubleExe = analyzeContent(
        subject: 'Rechnung',
        plainText: 'Anbei Ihre Rechnung.',
        attachments: [
          {'filename': 'rechnung.pdf.exe'},
        ],
      );
      expect(doubleExe.any((x) => x.code == 'attachment_double_extension' && x.authoritative), isTrue);

      final doubleHtmlTrailing = analyzeContent(
        subject: 'Invoice',
        plainText: 'Open document.',
        attachments: [
          {'filename': 'invoice.pdf.html   '},
        ],
      );
      expect(doubleHtmlTrailing.any((x) => x.code == 'attachment_double_extension' && x.authoritative), isTrue);

      final dangerExe = analyzeContent(
        subject: 'Tool',
        plainText: 'Run this.',
        attachments: [
          {'filename': 'installer.exe'},
        ],
      );
      expect(dangerExe.any((x) => x.code == 'attachment_dangerous'), isTrue);

      final dangerDocm = analyzeContent(
        subject: 'Macro doc',
        plainText: 'Enable macros.',
        attachments: [
          {'filename': 'budget.docm'},
        ],
      );
      expect(dangerDocm.any((x) => x.code == 'attachment_dangerous'), isTrue);

      final safePdf = analyzeContent(
        subject: 'Receipt',
        plainText: 'Thanks.',
        attachments: [
          {'filename': 'receipt.pdf'},
        ],
      );
      expect(safePdf.where((x) => x.category == SignalCategory.attachment), isEmpty);
    });

    test('detects multilingual EN & DE phishing lures, but urgency text alone stays clean in SpamFilterService', () {
      const enText = 'Urgent security alert: Your account has been suspended. Please verify your account within 24 hours to avoid suspension.';
      const deText = 'Ihr Konto wurde gesperrt! Bitte Identität sofort bestätigen (photoTAN) innerhalb von 24 Stunden um Sperrung vermeiden zu können.';

      final enSignals = analyzeContent(subject: 'Security notice', plainText: enText, attachments: const []);
      expect(enSignals.any((x) => x.code == 'content_phishing_lure'), isTrue);

      final deSignals = analyzeContent(subject: 'Sicherheitshinweis', plainText: deText, attachments: const []);
      expect(deSignals.any((x) => x.code == 'content_phishing_lure'), isTrue);

      // Urgency text ALONE with clean headers & clean links must NOT auto-move or even flag as threat at medium sensitivity
      final service = SpamFilterService(
        store: SpamStore(),
        readConfig: () => const SpamConfig(sensitivity: SpamSensitivity.medium),
      );
      final enVerdict = service.evaluate(
        accountId: 'acc1',
        summary: _summary(id: 'en1', subject: 'Security notice', fromEmail: 'alerts@mybank.example'),
        view: _view(
          headers: const [
            MapEntry('authentication-results', 'mx.local; spf=pass; dkim=pass header.d=mybank.example; dmarc=pass'),
            MapEntry('message-id', '<en1@mybank.example>'),
          ],
          plainText: enText,
        ),
      );
      expect(enVerdict.level, ThreatLevel.clean);
      expect(enVerdict.shouldAutoMove, isFalse);

      final deVerdict = service.evaluate(
        accountId: 'acc1',
        summary: _summary(id: 'de1', subject: 'Sicherheitshinweis', fromEmail: 'info@sparkasse.de'),
        view: _view(
          headers: const [
            MapEntry('authentication-results', 'mx.local; spf=pass; dkim=pass header.d=sparkasse.de; dmarc=pass'),
            MapEntry('message-id', '<de1@sparkasse.de>'),
          ],
          plainText: deText,
        ),
      );
      expect(deVerdict.level, ThreatLevel.clean);
      expect(deVerdict.shouldAutoMove, isFalse);
    });

    test('zero-width obfuscation triggers on Latin text but does NOT false-positive on Arabic or Hebrew RTL scripts', () {
      final obfuscatedLatin = analyzeContent(
        subject: 'Offer',
        plainText: 'B\u200Bu\u200By n\u200Co\u200Dw f\u200Br\u200Ce\u200De c\u200Ba\u200Bs\u200Bh',
        attachments: const [],
      );
      expect(obfuscatedLatin.any((x) => x.code == 'content_hidden_obfuscation'), isTrue);

      // Legitimate Arabic with frequent ZWNJ/ZWJ shaping characters
      final arabic = analyzeContent(
        subject: 'مرحبا',
        plainText: 'مرحبا\u200Cبكم\u200Dفي\u200Cرسالتنا\u200Dالجديدة\u200Cاليوم\u200Dوشكرا\u200Cجزيلا\u200Dلكم\u200Cجميعا',
        attachments: const [],
      );
      expect(arabic.any((x) => x.code == 'content_hidden_obfuscation'), isFalse);

      // Legitimate Hebrew with zero-width characters
      final hebrew = analyzeContent(
        subject: 'שלום',
        plainText: 'שלום\u200Cלכם\u200Dתודה\u200Cרבה\u200Dעל\u200Cהפנייה\u200Dשלכם\u200Cהיום\u200Dוכל\u200Cטוב',
        attachments: const [],
      );
      expect(hebrew.any((x) => x.code == 'content_hidden_obfuscation'), isFalse);
    });
  });

  group('BayesClassifier', () {
    test('enforces cold-start gate (< 5 spam or < 5 ham returns null)', () {
      final bayes = BayesClassifier();
      expect(bayes.ready, isFalse);
      expect(bayes.score({'lottery', 'prize', 'winner'}), isNull);

      for (var i = 0; i < 5; i++) {
        bayes.train({'lottery', 'jackpot', 'casino', 'viagra', 'from:spam$i.xyz'}, isSpam: true);
      }
      for (var i = 0; i < 4; i++) {
        bayes.train({'project', 'meeting', 'agenda', 'schedule', 'from:team$i.org'}, isSpam: false);
      }
      expect(bayes.spamDocs, 5);
      expect(bayes.hamDocs, 4);
      expect(bayes.ready, isFalse);
      expect(bayes.score({'lottery', 'jackpot', 'casino'}), isNull);
    });

    test('scores trained spam > 0.85 and ham < 0.2, supports reset and JSON round-trip', () {
      final bayes = BayesClassifier();
      for (var i = 0; i < 6; i++) {
        final feats = BayesClassifier.tokenize(
          subject: 'Claim your casino jackpot bonus $i',
          fromDomain: 'promo$i.spam-offers.xyz',
          body: 'Exclusive crypto multiplier guaranteed returns free spins viagra discount offer.',
        );
        bayes.train(feats, isSpam: true);
      }
      for (var i = 0; i < 6; i++) {
        final feats = BayesClassifier.tokenize(
          subject: 'Quarterly engineering roadmap review $i',
          fromDomain: 'company.example.org',
          body: 'Let us meet Tuesday afternoon to discuss the release checklist and design notes.',
        );
        bayes.train(feats, isSpam: false);
      }

      expect(bayes.ready, isTrue);

      final spamSample = BayesClassifier.tokenize(
        subject: 'Jackpot bonus free spins',
        fromDomain: 'promo9.spam-offers.xyz',
        body: 'Guaranteed returns crypto multiplier viagra discount.',
      );
      final hamSample = BayesClassifier.tokenize(
        subject: 'Engineering roadmap checklist',
        fromDomain: 'company.example.org',
        body: 'Meet Tuesday afternoon to discuss design notes and release.',
      );

      final spamScore = bayes.score(spamSample);
      final hamScore = bayes.score(hamSample);
      expect(spamScore, isNotNull);
      expect(hamScore, isNotNull);
      expect(spamScore!, greaterThan(0.85));
      expect(hamScore!, lessThan(0.2));

      // JSON round-trip preserves counts, tokens, and identical scores
      final restored = BayesClassifier.fromJson(bayes.toJson());
      expect(restored.spamDocs, bayes.spamDocs);
      expect(restored.hamDocs, bayes.hamDocs);
      expect(restored.tokens.length, bayes.tokens.length);
      expect(restored.score(spamSample), closeTo(spamScore, 1e-9));
      expect(restored.score(hamSample), closeTo(hamScore, 1e-9));

      // Reset clears everything
      restored.reset();
      expect(restored.spamDocs, 0);
      expect(restored.hamDocs, 0);
      expect(restored.tokens, isEmpty);
      expect(restored.ready, isFalse);
      expect(restored.score(spamSample), isNull);
    });
  });

  group('Multi-class safety gate, SpamFilterService & SpamStore', () {
    test('trusted sender/domain overrides everything; blocked sender/domain always quarantines', () {
      final store = SpamStore();
      store.addTrusted('@trusted-partner.co.uk');
      store.addBlocked('spammer@bad.example');
      final filter = SpamFilterService(store: store, readConfig: () => const SpamConfig());

      // Authenticated/normal mail from a trusted domain overrides heuristics & server headers
      final trustedVerdict = filter.evaluate(
        accountId: 'acc1',
        summary: _summary(id: 't1', fromName: 'Partner Alerts', fromEmail: 'alerts@mail.trusted-partner.co.uk'),
        view: _view(
          headers: const [
            MapEntry('x-forefront-antispam-report', 'CAT:PHSH;SCL:9'),
            MapEntry('authentication-results', 'mx.local; dmarc=pass'),
          ],
          doc: _linkDoc([('https://paypal.com/login', 'https://evil.xyz/steal')]),
        ),
      );
      expect(trustedVerdict.level, ThreatLevel.clean);
      expect(trustedVerdict.trustedOverride, isTrue);
      expect(trustedVerdict.shouldAutoMove, isFalse);

      // Anti-spoofing: forged mail claiming a trusted sender with dmarc=fail MUST NOT bypass protection
      final spoofedTrusted = filter.evaluate(
        accountId: 'acc1',
        summary: _summary(id: 't2', fromName: 'Partner Alerts', fromEmail: 'alerts@mail.trusted-partner.co.uk'),
        view: _view(
          headers: const [
            MapEntry('authentication-results', 'mx.local; dmarc=fail'),
          ],
          doc: _linkDoc([('https://trusted-partner.co.uk/login', 'https://evil.xyz/steal')]),
        ),
      );
      expect(spoofedTrusted.trustedOverride, isFalse);
      expect(spoofedTrusted.level, ThreatLevel.phishing);

      // Clean-looking message from blocked sender always quarantines
      final blockedVerdict = filter.evaluate(
        accountId: 'acc1',
        summary: _summary(id: 'b1', subject: 'Hi', fromEmail: 'spammer@bad.example'),
        view: _view(plainText: 'Just saying hi.'),
      );
      expect(blockedVerdict.level, ThreatLevel.spam);
      expect(blockedVerdict.spamScore, 100);
      expect(blockedVerdict.blockedOverride, isTrue);
      expect(blockedVerdict.shouldAutoMove, isTrue);
    });

    test('isSent and isDraft are always exempt, whereas spoofed incoming From == ownAddress is NOT exempt', () {
      final store = SpamStore()..addBlocked('me@example.org');
      final filter = SpamFilterService(store: store, readConfig: () => const SpamConfig());

      final sent = filter.evaluate(
        accountId: 'imap:me@example.org',
        summary: _summary(id: 's1', fromEmail: 'me@example.org', isSent: true),
        view: _view(headers: const [MapEntry('x-spam-flag', 'YES')]),
      );
      expect(sent.level, ThreatLevel.clean);
      expect(sent.shouldAutoMove, isFalse);

      final draft = filter.evaluate(
        accountId: 'imap:me@example.org',
        summary: _summary(id: 'd1', fromEmail: 'me@example.org', isDraft: true),
        view: _view(headers: const [MapEntry('x-spam-flag', 'YES')]),
      );
      expect(draft.level, ThreatLevel.clean);
      expect(draft.shouldAutoMove, isFalse);

      // Incoming message claiming to be From: me@example.org (without blocklist) must STILL be scanned!
      final unblockedFilter = SpamFilterService(store: SpamStore(), readConfig: () => const SpamConfig());
      final spoofedSelf = unblockedFilter.evaluate(
        accountId: 'imap:me@example.org',
        summary: _summary(id: 'in1', subject: 'Your account has been suspended', fromEmail: 'me@example.org', isSent: false, isDraft: false),
        view: _view(
          headers: const [MapEntry('authentication-results', 'mx.local; spf=fail; dmarc=fail')],
          plainText: 'Verify your account immediately.',
          doc: _linkDoc([('https://example.org/login', 'https://evil-phish.xyz/steal')]),
        ),
      );
      expect(spoofedSelf.level, ThreatLevel.phishing);
      expect(spoofedSelf.shouldAutoMove, isTrue);
    });

    test('multi-class safety gate requires authoritative signal or >= 2 independent non-Bayes categories', () {
      final filter = SpamFilterService(store: SpamStore(), readConfig: () => const SpamConfig(sensitivity: SpamSensitivity.medium));

      // Single non-authoritative category (content only): capped at 45 (flags warning at Medium,
      // yet shouldAutoMove MUST be false because only 1 non-Bayes category fired!)
      final singleCat = filter.evaluate(
        accountId: 'acc1',
        summary: _summary(id: 'c1', subject: 'CONGRATULATIONS YOU WON FREE PRIZE!!!', fromEmail: 'promo@normal.example'),
        view: _view(
          plainText: 'You have won a lottery winner prize! 100% free act now! Double your bitcoin guaranteed returns! Online casino free spins!',
        ),
      );
      expect(singleCat.level, ThreatLevel.spam);
      expect(singleCat.spamScore, 45);
      expect(singleCat.shouldAutoMove, isFalse);

      // Two independent non-Bayes categories (header brand impersonation + content phishing lure): 40 + 35 = 75 >= 65 -> auto-moves!
      final multiCat = filter.evaluate(
        accountId: 'acc1',
        summary: _summary(id: 'c2', subject: 'Urgent security alert', fromName: 'Sparkasse', fromEmail: 'help@unrelated.example'),
        view: _view(
          plainText: 'Ihr Konto wurde gesperrt. Bitte Identität sofort bestätigen innerhalb von 24 Stunden.',
        ),
      );
      expect(multiCat.level, ThreatLevel.phishing);
      expect(multiCat.phishingScore, greaterThanOrEqualTo(65));
      expect(multiCat.shouldAutoMove, isTrue);
    });

    test('sensitivity low / medium / high thresholds behave progressively', () {
      final filter = SpamFilterService(store: SpamStore(), readConfig: () => const SpamConfig());
      // Two independent non-Bayes categories scoring ~58 phishing:
      // header_brand_impersonation (40) + content_financial_lure (18) = 58
      final summary = _summary(id: 'sens1', subject: 'Customs fee notice', fromName: 'Amazon Support', fromEmail: 'help@unrelated.example');
      final view = _view(plainText: 'Please pay the unpaid postage customs fee for your delivery.');

      final low = filter.evaluate(
        accountId: 'acc1',
        summary: summary,
        view: view,
        overrideConfig: const SpamConfig(sensitivity: SpamSensitivity.low),
        record: false,
      );
      expect(low.phishingScore, 58);
      expect(low.level, ThreatLevel.clean, reason: 'low warnThreshold is 65');
      expect(low.shouldAutoMove, isFalse);

      final medium = filter.evaluate(
        accountId: 'acc1',
        summary: summary,
        view: view,
        overrideConfig: const SpamConfig(sensitivity: SpamSensitivity.medium),
        record: false,
      );
      expect(medium.level, ThreatLevel.phishing, reason: 'medium warnThreshold is 45');
      expect(medium.shouldAutoMove, isFalse, reason: 'medium moveThreshold is 65');

      final high = filter.evaluate(
        accountId: 'acc1',
        summary: summary,
        view: view,
        overrideConfig: const SpamConfig(sensitivity: SpamSensitivity.high),
        record: false,
      );
      expect(high.level, ThreatLevel.phishing, reason: 'high warnThreshold is 30');
      expect(high.shouldAutoMove, isTrue, reason: 'high moveThreshold is 50 and 2 categories fired');
    });

    test('SpamStore persists state to disk and recovers cleanly from corrupt files', () {
      final dir = Directory.systemTemp.createTempSync('spam-store-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/spam-filter.json';

      final store1 = SpamStore(file: path);
      store1.addTrusted('alice@example.org');
      store1.addBlocked('@evil.xyz');
      store1.markScanned('acc1', 'm1');
      final v = SpamVerdict(
        accountId: 'acc1',
        messageId: 'm1',
        level: ThreatLevel.phishing,
        phishingScore: 80,
        signals: const [SpamSignal(code: 'auth_dmarc_fail', category: SignalCategory.auth, phishingPoints: 65, authoritative: true)],
        shouldAutoMove: true,
        scannedAtMs: 123456,
      );
      store1.putVerdict(v);
      store1.recordStats(verdict: v, moved: true);
      store1.bayes.train({'lottery', 'jackpot'}, isSpam: true);
      store1.saveNow();
      store1.dispose();

      // Reload from disk
      final store2 = SpamStore(file: path);
      addTearDown(store2.dispose);
      expect(store2.trustedSenders, contains('alice@example.org'));
      expect(store2.blockedSenders, contains('@evil.xyz'));
      expect(store2.isScanned('acc1', 'm1'), isTrue);
      expect(store2.verdictFor('acc1', 'm1')?.level, ThreatLevel.phishing);
      expect(store2.verdictFor('acc1', 'm1')?.signals.single.code, 'auth_dmarc_fail');
      expect(store2.stats.scannedTotal, 1);
      expect(store2.stats.phishingCaught, 1);
      expect(store2.stats.autoMoved, 1);
      expect(store2.bayes.spamDocs, 1);

      // Corrupt-file recovery: writes backup and starts clean without throwing
      File(path).writeAsStringSync('{not valid json!!!');
      final store3 = SpamStore(file: path);
      addTearDown(store3.dispose);
      expect(store3.trustedSenders, isEmpty);
      expect(store3.blockedSenders, isEmpty);
      final backups = dir.listSync().where((e) => e.path.contains('spam-filter.json.corrupt-')).toList();
      expect(backups, hasLength(1));
    });
  });

  group('MailController spam integration & SettingsStore validation', () {
    FakeMessage phishingMsg(String id) => FakeMessage(
          id: id,
          subject: 'Urgent: verify your PayPal account',
          fromName: 'security@paypal.com',
          fromEmail: 'attacker@evil.xyz',
          body: 'Your account has been suspended. Click below to verify.',
          unread: true,
          headers: const [
            {'name': 'Authentication-Results', 'value': 'mx.local; spf=fail; dmarc=fail header.from=evil.xyz'},
          ],
          links: const [('https://paypal.com/login', 'https://evil-steal.xyz/login')],
        );

    FakeMessage cleanMsg(String id) => FakeMessage(
          id: id,
          subject: 'Team lunch',
          fromName: 'Ada Lovelace',
          fromEmail: 'ada@example.org',
          body: 'See you at noon on Friday!',
          unread: true,
          headers: const [
            {'name': 'Authentication-Results', 'value': 'mx.local; spf=pass; dkim=pass header.d=example.org; dmarc=pass'},
            {'name': 'Message-ID', 'value': '<clean@example.org>'},
          ],
        );

    test('automatic background scan on IMAP moves phishing to spam via imap.modify while clean stays UNREAD', () async {
      final fake = FakeMailBackend(
        accounts: [
          {'provider': 'imap', 'email': 'me@example.org', 'imap': {'imapHost': 'imap.example.org'}},
        ],
        folders: {
          'imap:me@example.org': {
            'inbox': [phishingMsg('phish-1'), cleanMsg('clean-1')],
            'spam': [],
            'sent': [],
          },
        },
      )..registry['activeId'] = 'imap:me@example.org';

      final filter = SpamFilterService(store: SpamStore(), readConfig: () => const SpamConfig());
      final mail = MailController(api: MailApi(fake), notifications: fake.notifications, spamFilter: filter);
      addTearDown(mail.dispose);

      await mail.start();
      await _waitForScan(mail);

      expect(fake.folders['imap:me@example.org']!['spam']!.map((m) => m.id), contains('phish-1'));
      expect(fake.folders['imap:me@example.org']!['inbox']!.map((m) => m.id), ['clean-1']);
      expect(mail.messages.map((m) => m.id), ['clean-1']);
      // Clean message must still be UNREAD — scanning never marks messages read!
      expect(fake.folders['imap:me@example.org']!['inbox']!.single.unread, isTrue);
      expect(mail.messages.single.unread, isTrue);
      expect(fake.calls, contains('imap.modify'));
      expect(fake.calls.where((c) => c == 'mail.act'), isEmpty);
      expect(filter.verdictFor('imap:me@example.org', 'phish-1')?.autoMoved, isTrue);
    });

    test('automatic background scan on Gmail and JMAP moves phishing via mail.act while clean stays UNREAD', () async {
      final fake = FakeMailBackend(
        accounts: [
          {'provider': 'gmail', 'email': 'me@gmail.com'},
          {'provider': 'jmap', 'email': 'me@fastmail.example', 'jmap': {'sessionUrl': 'https://api.example.org/jmap/session'}},
        ],
        folders: {
          'me@gmail.com': {
            'inbox': [phishingMsg('gm-phish'), cleanMsg('gm-clean')],
            'spam': [],
          },
          'jmap:me@fastmail.example': {
            'inbox': [phishingMsg('jm-phish'), cleanMsg('jm-clean')],
            'spam': [],
          },
        },
      )..registry['activeId'] = 'me@gmail.com';

      final filter = SpamFilterService(store: SpamStore(), readConfig: () => const SpamConfig());
      final mail = MailController(api: MailApi(fake), notifications: fake.notifications, spamFilter: filter);
      addTearDown(mail.dispose);

      await mail.start();
      await _waitForScan(mail);

      expect(fake.folders['me@gmail.com']!['spam']!.map((m) => m.id), ['gm-phish']);
      expect(fake.folders['me@gmail.com']!['inbox']!.map((m) => m.id), ['gm-clean']);
      expect(fake.folders['me@gmail.com']!['inbox']!.single.unread, isTrue);
      expect(fake.calls, contains('mail.act'));

      // Switch to JMAP account and verify it also scans & moves via mail.act
      await mail.selectAccount('jmap:me@fastmail.example');
      await _waitForScan(mail);

      expect(fake.folders['jmap:me@fastmail.example']!['spam']!.map((m) => m.id), ['jm-phish']);
      expect(fake.folders['jmap:me@fastmail.example']!['inbox']!.map((m) => m.id), ['jm-clean']);
      expect(fake.folders['jmap:me@fastmail.example']!['inbox']!.single.unread, isTrue);
    });

    test('spam_action / phishing_action warn keeps flagged messages in inbox with cached verdict', () async {
      final fake = FakeMailBackend(
        accounts: [
          {'provider': 'imap', 'email': 'me@example.org', 'imap': {'imapHost': 'imap.example.org'}},
        ],
        folders: {
          'imap:me@example.org': {
            'inbox': [phishingMsg('warn-1'), cleanMsg('clean-1')],
            'spam': [],
          },
        },
      )..registry['activeId'] = 'imap:me@example.org';

      final filter = SpamFilterService(
        store: SpamStore(),
        readConfig: () => const SpamConfig(spamAction: SpamAction.warn, phishingAction: SpamAction.warn),
      );
      final mail = MailController(api: MailApi(fake), notifications: fake.notifications, spamFilter: filter);
      addTearDown(mail.dispose);

      await mail.start();
      await _waitForScan(mail);

      expect(fake.folders['imap:me@example.org']!['inbox']!.map((m) => m.id), ['warn-1', 'clean-1']);
      expect(fake.folders['imap:me@example.org']!['spam'], isEmpty);
      final verdict = mail.spamVerdict('warn-1');
      expect(verdict, isNotNull);
      expect(verdict!.level, ThreatLevel.phishing);
      expect(verdict.autoMoved, isFalse);
      expect(verdict.shouldAutoMove, isFalse);
    });

    test('markNotSpam in Spam moves back to Inbox (IMAP, Gmail & JMAP) and trains ham; act(spam) on IMAP moves to Spam and trains spam', () async {
      final fake = FakeMailBackend(
        accounts: [
          {'provider': 'imap', 'email': 'me@example.org', 'imap': {'imapHost': 'imap.example.org'}},
          {'provider': 'gmail', 'email': 'me@gmail.com'},
          {'provider': 'jmap', 'email': 'me@fastmail.example', 'jmap': {'sessionUrl': 'https://api.example.org/jmap/session'}},
        ],
        folders: {
          'imap:me@example.org': {
            'inbox': [cleanMsg('in-1')],
            'spam': [cleanMsg('sp-imap')],
          },
          'me@gmail.com': {
            'inbox': [],
            'spam': [cleanMsg('sp-gmail')],
          },
          'jmap:me@fastmail.example': {
            'inbox': [],
            'spam': [cleanMsg('sp-jmap')],
          },
        },
      )..registry['activeId'] = 'imap:me@example.org';

      final filter = SpamFilterService(store: SpamStore(), readConfig: () => const SpamConfig());
      final mail = MailController(api: MailApi(fake), notifications: fake.notifications, spamFilter: filter);
      addTearDown(mail.dispose);

      await mail.start();
      await _waitForScan(mail);

      // 1. Report spam on IMAP inbox message -> moves to Spam via imap.modify & trains Bayes spam
      expect(mail.canDo(MailOperation.spam), isTrue);
      final reported = await mail.act(MailOperation.spam, ids: ['in-1']);
      expect(reported, isTrue);
      expect(fake.folders['imap:me@example.org']!['spam']!.map((m) => m.id), contains('in-1'));
      expect(filter.learnedSpamCount, 1);

      // 2. Switch to IMAP Spam mailbox -> markNotSpam moves back to Inbox & trains Bayes ham
      await mail.selectMailbox('spam');
      expect(mail.canMarkNotSpam, isTrue);
      final imapRestored = await mail.markNotSpam(ids: ['sp-imap']);
      expect(imapRestored, isTrue);
      expect(fake.folders['imap:me@example.org']!['inbox']!.map((m) => m.id), contains('sp-imap'));
      expect(fake.folders['imap:me@example.org']!['spam']!.map((m) => m.id), isNot(contains('sp-imap')));
      expect(filter.learnedHamCount, 1);

      // 3. Switch to Gmail Spam mailbox -> markNotSpam calls gmail.batchModify & trains Bayes ham
      await mail.selectAccount('me@gmail.com');
      await mail.selectMailbox('spam');
      expect(mail.canMarkNotSpam, isTrue);
      final gmailRestored = await mail.markNotSpam(ids: ['sp-gmail']);
      expect(gmailRestored, isTrue);
      expect(fake.calls, contains('gmail.batchModify'));
      expect(fake.folders['me@gmail.com']!['inbox']!.map((m) => m.id), contains('sp-gmail'));
      expect(filter.learnedHamCount, 2);

      // 4. Switch to JMAP Spam mailbox -> omamail's JMAP mutation cannot clear $junk, so canMarkNotSpam is false
      await mail.selectAccount('jmap:me@fastmail.example');
      await mail.selectMailbox('spam');
      expect(mail.canMarkNotSpam, isFalse);
    });

    test('trustSender, blockSender, and scanInboxNow work end-to-end', () async {
      final fake = FakeMailBackend(
        accounts: [
          {'provider': 'imap', 'email': 'me@example.org', 'imap': {'imapHost': 'imap.example.org'}},
        ],
        folders: {
          'imap:me@example.org': {
            'inbox': [
              phishingMsg('p1'),
              FakeMessage(id: 'c1', subject: 'Hello', fromName: 'Bob', fromEmail: 'bob@example.org', body: 'Hey there'),
            ],
            'spam': [],
          },
        },
      )..registry['activeId'] = 'imap:me@example.org';

      var cfg = const SpamConfig(spamAction: SpamAction.warn, phishingAction: SpamAction.warn);
      final filter = SpamFilterService(store: SpamStore(), readConfig: () => cfg);
      final mail = MailController(api: MailApi(fake), notifications: fake.notifications, spamFilter: filter);
      addTearDown(mail.dispose);

      await mail.start();
      await _waitForScan(mail);

      // p1 was flagged in warn mode
      expect(mail.spamVerdict('p1')?.isThreat, isTrue);

      // trustSender clears warning, adds trusted sender, and trains ham
      mail.trustSender('attacker@evil.xyz', messageId: 'p1');
      expect(filter.trustedSenders, contains('attacker@evil.xyz'));
      expect(mail.spamVerdict('p1')?.isThreat, isFalse);
      expect(filter.learnedHamCount, 1);

      // Switch to move mode, reload cached config, and block bob@example.org -> moves c1 to Spam
      cfg = const SpamConfig(spamAction: SpamAction.move, phishingAction: SpamAction.move);
      filter.reloadConfig();
      await mail.blockSender('bob@example.org', messageId: 'c1');
      expect(filter.blockedSenders, contains('bob@example.org'));
      expect(fake.folders['imap:me@example.org']!['spam']!.map((m) => m.id), contains('c1'));

      // Add a new phishing message directly in fake inbox and run scanInboxNow():
      // p1 was explicitly dismissed/trusted by the user so scanInboxNow MUST skip p1 and only scan/move p2!
      fake.folders['imap:me@example.org']!['inbox']!.insert(0, phishingMsg('p2'));
      filter.removeTrustedSender('attacker@evil.xyz');
      final res = await mail.scanInboxNow();
      expect(res.scanned, 1);
      expect(res.phishing, 1);
      expect(res.moved, 1);
      expect(fake.folders['imap:me@example.org']!['spam']!.map((m) => m.id), containsAll(['p2', 'c1']));
      expect(fake.folders['imap:me@example.org']!['inbox']!.map((m) => m.id), contains('p1'));
    });

    test('SettingsStore validates all new spam settings keys and rejects invalid values', () {
      final dir = Directory.systemTemp.createTempSync('mail-settings-spam-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/settings.json';
      final store = SettingsStore(path);

      // Defaults
      final defaults = store.read();
      expect(defaults['spam_filter_enabled'], isTrue);
      expect(defaults['spam_sensitivity'], 'medium');
      expect(defaults['spam_action'], 'move');
      expect(defaults['phishing_action'], 'move');
      expect(defaults['spam_trust_server_headers'], isTrue);
      expect(defaults['spam_auto_learn'], isTrue);
      expect(defaults['spam_link_warning'], isTrue);
      expect(defaults['spam_accounts'], isEmpty);

      // Valid writes
      store.set('spam_filter_enabled', false);
      store.set('spam_sensitivity', 'high');
      store.set('spam_action', 'warn');
      store.set('phishing_action', 'warn');
      store.set('spam_trust_server_headers', false);
      store.set('spam_auto_learn', false);
      store.set('spam_link_warning', false);
      store.set('spam_accounts', {'imap:me@example.org': false, 'me@gmail.com': true});

      final updated = store.read();
      expect(updated['spam_filter_enabled'], isFalse);
      expect(updated['spam_sensitivity'], 'high');
      expect(updated['spam_action'], 'warn');
      expect(updated['phishing_action'], 'warn');
      expect(updated['spam_trust_server_headers'], isFalse);
      expect(updated['spam_auto_learn'], isFalse);
      expect(updated['spam_link_warning'], isFalse);
      expect(updated['spam_accounts'], {'imap:me@example.org': false, 'me@gmail.com': true});

      // Invalid values rejected
      expect(() => store.set('spam_filter_enabled', 'yes'), throwsArgumentError);
      expect(() => store.set('spam_sensitivity', 'extreme'), throwsArgumentError);
      expect(() => store.set('spam_action', 'delete'), throwsArgumentError);
      expect(() => store.set('phishing_action', 'ignore'), throwsArgumentError);
      expect(() => store.set('spam_trust_server_headers', 1), throwsArgumentError);
      expect(() => store.set('spam_auto_learn', 'true'), throwsArgumentError);
      expect(() => store.set('spam_link_warning', null), throwsArgumentError);
      expect(() => store.set('spam_accounts', {'imap:me@example.org': 'off'}), throwsArgumentError);
      expect(() => store.set('spam_accounts', ['imap:me@example.org']), throwsArgumentError);

      // Corrupt values on disk fall back to defaults
      File(path).writeAsStringSync(
        '{"spam_sensitivity":"ultra","spam_action":"nuke","phishing_action":42,"spam_accounts":"bad"}',
      );
      final recovered = store.read();
      expect(recovered['spam_sensitivity'], 'medium');
      expect(recovered['spam_action'], 'move');
      expect(recovered['phishing_action'], 'move');
      expect(recovered['spam_accounts'], isEmpty);
    });
  });
}
