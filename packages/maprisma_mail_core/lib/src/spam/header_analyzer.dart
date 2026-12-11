/// RFC 5322 header, authentication (SPF/DKIM/DMARC/ARC), and server spam-header analysis.
///
/// Reads headers from `reader.open`'s `payload.headers` (which never marks messages read).
/// Implements anti-evasion safeguards:
/// - Only trusts the top-most (receiving MX) `Authentication-Results` header so attackers cannot
///   inject a forged `dmarc=pass` header at the bottom.
/// - Tolerates legitimate forwarding (`spf=fail` + aligned `dkim=pass` is NOT penalized).
/// - Respects mailing-list and SRS forwarder semantics (`List-Id`, `Precedence: bulk`, `SRS0=`).
library;

import '../api.dart';
import '../models.dart';
import 'spam_models.dart';

/// Parsed authentication and mailing-list context extracted from message headers.
final class HeaderContext {
  const HeaderContext({
    this.dmarcPassed = false,
    this.dmarcFailed = false,
    this.dkimPassed = false,
    this.spfFailed = false,
    this.isMailingList = false,
    this.isAutoSubmitted = false,
    this.fromDomain = '',
    this.fromOrgDomain = '',
    this.replyToDomain = '',
    this.returnPathDomain = '',
  });

  final bool dmarcPassed;
  final bool dmarcFailed;
  final bool dkimPassed;
  final bool spfFailed;
  final bool isMailingList;
  final bool isAutoSubmitted;
  final String fromDomain;
  final String fromOrgDomain;
  final String replyToDomain;
  final String returnPathDomain;
}

/// Result of header inspection: the signals found plus parsed context for downstream analyzers.
final class HeaderAnalysis {
  const HeaderAnalysis({required this.signals, required this.context});
  final List<SpamSignal> signals;
  final HeaderContext context;
}

/// Extracts `[{"name": ..., "value": ...}]` headers from a `reader.open` view map.
List<MapEntry<String, String>> extractHeaders(Map<String, dynamic>? view) {
  if (view == null) return const [];
  final payload = asMap(view['payload']);
  final raw = asList(payload['headers']);
  final out = <MapEntry<String, String>>[];
  for (final item in raw) {
    final m = asMap(item);
    final name = asText(m['name']).trim();
    if (name.isEmpty) continue;
    out.add(MapEntry(name.toLowerCase(), asText(m['value']).trim()));
  }
  return out;
}

HeaderAnalysis analyzeHeaders({
  required Summary summary,
  required List<MapEntry<String, String>> headers,
  required bool trustServerHeaders,
}) {
  final signals = <SpamSignal>[];
  String firstHeader(String name) {
    for (final h in headers) {
      if (h.key == name) return h.value;
    }
    return '';
  }

  List<String> allHeaders(String name) => [for (final h in headers) if (h.key == name) h.value];

  final fromEmail = summary.from.email.isNotEmpty ? summary.from.email : firstHeader('from');
  final fromDomain = extractEmailDomain(fromEmail);
  final fromOrg = extractOrgDomain(fromDomain);
  final fromName = summary.from.name;

  final replyToRaw = summary.replyTo.email.isNotEmpty ? summary.replyTo.email : firstHeader('reply-to');
  final replyToDomain = extractEmailDomain(replyToRaw);
  final replyToOrg = extractOrgDomain(replyToDomain);

  final returnPathRaw = firstHeader('return-path');
  final returnPathDomain = extractEmailDomain(returnPathRaw);
  final returnPathOrg = extractOrgDomain(returnPathDomain);
  final isSrs = RegExp(r'<?srs[01]=', caseSensitive: false).hasMatch(returnPathRaw);

  final listId = firstHeader('list-id');
  final listUnsub = firstHeader('list-unsubscribe');
  final precedence = firstHeader('precedence').toLowerCase();
  final autoSubmitted = firstHeader('auto-submitted').toLowerCase();
  final hasListId = listId.isNotEmpty;
  final isMailingList = hasListId || listUnsub.isNotEmpty || precedence == 'bulk' || precedence == 'list';
  final isAutoSubmitted = autoSubmitted.isNotEmpty && autoSubmitted != 'no';

  // --- 1. Server-side spam headers (SpamAssassin, Rspamd, Microsoft Exchange/Defender, Gmail) ---
  if (trustServerHeaders) {
    var serverSpamAdded = false;
    var serverPhishAdded = false;

    void addServerSpam(String detail, {int points = 70}) {
      if (serverSpamAdded) return;
      serverSpamAdded = true;
      signals.add(SpamSignal(
        code: 'server_spam_flag',
        category: SignalCategory.serverHeader,
        spamPoints: points,
        detail: detail,
        authoritative: true,
      ));
    }

    void addServerPhish(String detail) {
      if (serverPhishAdded) return;
      serverPhishAdded = true;
      signals.add(SpamSignal(
        code: 'server_phishing_flag',
        category: SignalCategory.serverHeader,
        phishingPoints: 85,
        spamPoints: 60,
        detail: detail,
        authoritative: true,
      ));
    }

    final xSpamFlag = firstHeader('x-spam-flag').toLowerCase();
    if (xSpamFlag == 'yes' || xSpamFlag == 'true' || xSpamFlag == '1') {
      addServerSpam('X-Spam-Flag: YES');
    }

    final xSpamStatus = firstHeader('x-spam-status');
    if (xSpamStatus.isNotEmpty) {
      final low = xSpamStatus.toLowerCase();
      if (low.startsWith('yes')) {
        addServerSpam('X-Spam-Status: Yes');
      } else {
        final scoreMatch = RegExp(r'score=([+-]?\d+(?:\.\d+)?)', caseSensitive: false).firstMatch(xSpamStatus);
        final score = double.tryParse(scoreMatch?.group(1) ?? '');
        if (score != null && score >= 5.0) addServerSpam('X-Spam-Status: score=$score');
      }
    }

    final xSpamScore = double.tryParse(firstHeader('x-spam-score').trim());
    if (xSpamScore != null && xSpamScore >= 5.0) {
      addServerSpam('X-Spam-Score: $xSpamScore');
    }

    final xSpamLevel = firstHeader('x-spam-level');
    if (xSpamLevel.contains('*****')) {
      addServerSpam('X-Spam-Level');
    }

    final rspamdAction = firstHeader('x-rspamd-action').toLowerCase();
    if (rspamdAction == 'reject' || rspamdAction == 'add header' || rspamdAction == 'rewrite subject') {
      addServerSpam('Rspamd: $rspamdAction');
    }
    final rspamdBar = firstHeader('x-rspamd-bar');
    if (rspamdBar.contains('+++++')) {
      addServerSpam('X-Rspamd-Bar');
    }
    final rspamdScore = double.tryParse(firstHeader('x-rspamd-score').trim());
    if (rspamdScore != null && rspamdScore >= 6.0) {
      addServerSpam('X-Rspamd-Score: $rspamdScore');
    }

    // Microsoft Exchange / Defender / Forefront headers
    final forefront = firstHeader('x-forefront-antispam-report').toUpperCase();
    if (forefront.contains('CAT:PHSH') || forefront.contains('CAT:HPHSH')) {
      addServerPhish('Microsoft Antispam: Phishing');
    } else if (forefront.contains('CAT:SPM') || forefront.contains('CAT:HSPM')) {
      addServerSpam('Microsoft Antispam: Spam');
    }
    final sclMatch = RegExp(r'\bSCL:(\d+)\b').firstMatch(forefront);
    final scl = int.tryParse(sclMatch?.group(1) ?? firstHeader('x-ms-exchange-organization-scl').trim());
    if (scl != null && scl >= 5) {
      addServerSpam('SCL:$scl');
    }

    if (firstHeader('x-gm-spam') == '1' || firstHeader('x-google-spam') == '1') {
      addServerSpam('Gmail spam header');
    }
  }

  // --- 2. Authentication-Results / ARC / Received-SPF ---
  // Only evaluate the top-most Authentication-Results header (receiving MX prepends at top)
  // to avoid trusting attacker-forged headers appended lower down.
  final authHeader = firstHeader('authentication-results').toLowerCase();
  final arcAuth = firstHeader('arc-authentication-results').toLowerCase();
  final receivedSpf = firstHeader('received-spf').toLowerCase();

  var dmarcPassed = false;
  var dmarcFailed = false;
  var dkimPassed = false;
  var dkimFailed = false;
  var dkimAligned = false;
  var spfPassed = false;
  var spfFailed = false;

  if (authHeader.isNotEmpty) {
    final dmarcMatch = RegExp(r'\bdmarc=(pass|fail|bestguesspass|none|temperror|permerror)\b').firstMatch(authHeader);
    final dmarcRes = dmarcMatch?.group(1) ?? '';
    if (dmarcRes == 'pass') dmarcPassed = true;
    if (dmarcRes == 'fail') dmarcFailed = true;

    for (final m in RegExp(r'\bdkim=(pass|fail|none|neutral|temperror|permerror)\b([^;]*)').allMatches(authHeader)) {
      final res = m.group(1);
      final tail = m.group(2) ?? '';
      if (res == 'pass') {
        dkimPassed = true;
        final dMatch = RegExp(r'header\.d=([a-z0-9._-]+)').firstMatch(tail);
        if (dMatch != null && fromOrg.isNotEmpty && extractOrgDomain(dMatch.group(1)!) == fromOrg) {
          dkimAligned = true;
        }
      } else if (res == 'fail') {
        dkimFailed = true;
      }
    }

    final spfMatch = RegExp(r'\bspf=(pass|fail|softfail|neutral|none|temperror|permerror)\b').firstMatch(authHeader);
    final spfRes = spfMatch?.group(1) ?? '';
    if (spfRes == 'pass') spfPassed = true;
    if (spfRes == 'fail') spfFailed = true;
  }

  if (!spfPassed && !spfFailed && receivedSpf.isNotEmpty) {
    if (receivedSpf.startsWith('pass')) spfPassed = true;
    if (receivedSpf.startsWith('fail')) spfFailed = true;
  }

  // ARC only rescues forwarded mail when the receiving MX's own top-most Authentication-Results
  // explicitly verified `arc=pass` (never trusting an attacker-injectable ARC-Authentication-Results alone).
  if (!dmarcFailed && !dmarcPassed && authHeader.contains('arc=pass') && arcAuth.contains('dmarc=pass')) {
    dmarcPassed = true;
  }

  if (dmarcFailed) {
    // Mailing lists that rewrite/forward routinely fail DMARC: demote to non-authoritative so
    // legitimate list traffic is not auto-quarantined by DMARC failure alone.
    signals.add(SpamSignal(
      code: 'auth_dmarc_fail',
      category: SignalCategory.auth,
      phishingPoints: hasListId ? 30 : 65,
      spamPoints: hasListId ? 15 : 40,
      detail: fromDomain,
      authoritative: !hasListId,
    ));
  } else if (spfFailed && dkimFailed) {
    signals.add(SpamSignal(
      code: 'auth_spf_dkim_fail',
      category: SignalCategory.auth,
      phishingPoints: 45,
      spamPoints: 30,
      detail: fromDomain,
    ));
  } else if (spfFailed && !dkimAligned && !isSrs) {
    // SPF fail without an aligned surviving DKIM signature (forwarding with aligned DKIM is NOT penalized;
    // unaligned attacker-signed DKIM does not suppress SPF failure).
    signals.add(SpamSignal(
      code: 'auth_spf_fail',
      category: SignalCategory.auth,
      phishingPoints: 25,
      spamPoints: 20,
      detail: fromDomain,
    ));
  }

  // --- 3. Sender & Display-Name Spoofing ---
  if (fromDomain.isNotEmpty && isSuspiciousIdnHost(fromDomain)) {
    signals.add(SpamSignal(
      code: 'header_punycode_sender',
      category: SignalCategory.header,
      phishingPoints: 45,
      spamPoints: 25,
      detail: fromDomain,
    ));
  }

  if (fromName.isNotEmpty && fromOrg.isNotEmpty) {
    final normName = normalizeForSpoofCheck(fromName);

    // 3a. Display name embeds a different email address: `"ceo@bank.com" <attacker@gmail.com>`
    // Legitimate DMARC-munged mailing lists ("alice@corp.com via List") with passing DMARC are exempted.
    final embeddedEmail = RegExp(r'([a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,})').firstMatch(normName);
    if (embeddedEmail != null) {
      final claimedDomain = extractEmailDomain(embeddedEmail.group(1)!);
      final claimedOrg = extractOrgDomain(claimedDomain);
      final isDmarcMungedList = dmarcPassed && (hasListId || normName.contains(' via '));
      if (claimedOrg.isNotEmpty && claimedOrg != fromOrg && !isDmarcMungedList) {
        signals.add(SpamSignal(
          code: 'header_display_email_spoof',
          category: SignalCategory.header,
          phishingPoints: 70,
          spamPoints: 35,
          detail: '$claimedDomain != $fromDomain',
          authoritative: true,
        ));
      }
    }

    // 3b. Display name impersonates a major protected brand from an unrelated domain.
    // Note: List-Unsubscribe / Precedence: bulk are attacker-controllable and NEVER suppress this;
    // only an authenticated mailing list with List-Id is skipped.
    for (final entry in protectedBrands.entries) {
      final brand = entry.key;
      final official = entry.value;
      final brandRegex = RegExp('(^|[^a-z0-9])${RegExp.escape(brand)}([^a-z0-9]|\$)');
      if (brandRegex.hasMatch(normName) && !official.contains(fromOrg)) {
        if (hasListId && dmarcPassed) break;
        signals.add(SpamSignal(
          code: 'header_brand_impersonation',
          category: SignalCategory.header,
          phishingPoints: freemailDomains.contains(fromOrg) ? 55 : 40,
          spamPoints: 20,
          detail: '$brand ($fromDomain)',
        ));
        break;
      }
    }
  }

  // --- 4. Reply-To & Return-Path discrepancies ---
  if (replyToOrg.isNotEmpty && fromOrg.isNotEmpty && replyToOrg != fromOrg) {
    final fromIsFree = freemailDomains.contains(fromOrg);
    final replyIsFree = freemailDomains.contains(replyToOrg);
    if (!fromIsFree && replyIsFree && !hasListId) {
      // Corporate/institutional From redirecting replies to a consumer freemail inbox (classic BEC/phishing).
      // Attacker-set List-Unsubscribe / Precedence: bulk must NOT suppress this.
      signals.add(SpamSignal(
        code: 'header_reply_to_freemail',
        category: SignalCategory.header,
        phishingPoints: 40,
        spamPoints: 20,
        detail: replyToDomain,
      ));
    } else if (!dmarcPassed && !hasListId && !isMailingList) {
      signals.add(SpamSignal(
        code: 'header_reply_to_mismatch',
        category: SignalCategory.header,
        phishingPoints: 15,
        spamPoints: 10,
        detail: replyToDomain,
      ));
    }
  }

  if (returnPathOrg.isNotEmpty &&
      fromOrg.isNotEmpty &&
      returnPathOrg != fromOrg &&
      !isMailingList &&
      !isSrs &&
      !isAutoSubmitted &&
      !dmarcPassed &&
      !dkimAligned) {
    // Only a mild signal on its own (many ESPs like SendGrid/Mailgun use a bounce domain);
    // never triggers quarantine alone.
    signals.add(SpamSignal(
      code: 'header_return_path_mismatch',
      category: SignalCategory.header,
      phishingPoints: 10,
      spamPoints: 10,
      detail: returnPathDomain,
    ));
  }

  // Suspiciously empty/missing standard headers on full-header messages.
  if (headers.length >= 3 && allHeaders('message-id').isEmpty && !isAutoSubmitted) {
    signals.add(const SpamSignal(
      code: 'header_missing_message_id',
      category: SignalCategory.header,
      spamPoints: 15,
    ));
  }

  return HeaderAnalysis(
    signals: signals,
    context: HeaderContext(
      dmarcPassed: dmarcPassed,
      dmarcFailed: dmarcFailed,
      dkimPassed: dkimPassed,
      spfFailed: spfFailed,
      isMailingList: isMailingList,
      isAutoSubmitted: isAutoSubmitted,
      fromDomain: fromDomain,
      fromOrgDomain: fromOrg,
      replyToDomain: replyToDomain,
      returnPathDomain: returnPathDomain,
    ),
  );
}
