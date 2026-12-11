/// URL, anchor-vs-href mismatch, homograph/punycode, lookalike domain, and link-guard analysis.
///
/// Inspects both `nativeRender.document` (`DocNode` `<a href>` + visible anchor text) and
/// plain-text URLs. Never performs DNS lookups or follows redirects (zero network / zero tracking).
library;

import '../models.dart';
import 'spam_models.dart';

/// One extracted link (from HTML DocNode or plain text).
final class ExtractedLink {
  const ExtractedLink({required this.url, this.anchorText = ''});
  final String url;
  final String anchorText;
}

/// Result of analyzing all links in a message.
final class LinkAnalysis {
  const LinkAnalysis({required this.signals, required this.links, required this.linkDomains});
  final List<SpamSignal> signals;
  final List<ExtractedLink> links;
  final Set<String> linkDomains;
}

const _maxNodes = 2000;
const _maxDepth = 40;
const _maxLinks = 100;
const _maxPlainChars = 64 * 1024;

/// High-abuse TLDs frequently used in disposable phishing infrastructure.
const _highRiskTlds = {
  'tk', 'ml', 'ga', 'cf', 'gq', 'top', 'xyz', 'click', 'loan', 'work',
  'zip', 'mov', 'icu', 'buzz', 'cam', 'rest', 'cfd', 'sbs', 'quest', 'cyou',
};

/// URL shorteners & form backends commonly abused to hide phishing destinations.
const _shortenerOrExfilDomains = {
  'bit.ly', 'tinyurl.com', 't.co', 'rb.gy', 'cutt.ly', 'is.gd', 'v.gd',
  'rebrand.ly', 'shorturl.at', 'ow.ly', 'tiny.cc', 't.ly', 'bl.ink',
  'formspree.io', 'formbold.com', 'forms.gle', 'getform.io',
};

final _credentialPathPattern = RegExp(
  r'(login|log-in|signin|sign-in|verify|verification|confirm|password|passwd|reset|security|account|banking|tan|phototan|pushtan|update-card|billing|wallet|webscr|anmelden|bestaetigen|sicherheit|konto)',
  caseSensitive: false,
);

final _plainUrlPattern = RegExp(r'https?://[^\s<>"\)\]]+', caseSensitive: false);
final _visibleUrlPattern = RegExp(
  r'(?:https?://)?(?:www\.)?([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+)(?:[:/?#][^\s]*)?$',
  caseSensitive: false,
);

/// Walks a sanitized `DocNode` tree (bounded) to collect `<a href>` links with their anchor text.
List<ExtractedLink> extractDocLinks(DocNode? root) {
  if (root == null) return const [];
  final out = <ExtractedLink>[];
  var visited = 0;

  String innerText(DocNode node, int depth) {
    if (depth > _maxDepth || visited >= _maxNodes) return '';
    visited++;
    if (node.isText) return node.text;
    if (node.name == 'br') return ' ';
    final buf = StringBuffer();
    for (final c in node.children) {
      if (visited >= _maxNodes) break;
      buf.write(innerText(c, depth + 1));
    }
    return buf.toString();
  }

  void walk(DocNode node, int depth) {
    if (depth > _maxDepth || visited >= _maxNodes || out.length >= _maxLinks) return;
    visited++;
    if (!node.isText && node.name == 'a') {
      final href = node.attr('href').trim();
      if (href.isNotEmpty) {
        final anchor = innerText(node, depth + 1).replaceAll(RegExp(r'\s+'), ' ').trim();
        out.add(ExtractedLink(url: href, anchorText: anchor));
        return;
      }
    }
    for (final c in node.children) {
      if (visited >= _maxNodes || out.length >= _maxLinks) break;
      walk(c, depth + 1);
    }
  }

  walk(root, 0);
  return out;
}

/// Extracts plain-text HTTP(S) URLs (bounded).
List<ExtractedLink> extractPlainLinks(String plainText) {
  if (plainText.isEmpty) return const [];
  final slice = plainText.length > _maxPlainChars ? plainText.substring(0, _maxPlainChars) : plainText;
  final out = <ExtractedLink>[];
  final seen = <String>{};
  for (final m in _plainUrlPattern.allMatches(slice)) {
    if (out.length >= _maxLinks) break;
    final raw = m.group(0)!.replaceAll(RegExp(r'[.,;:!?]+$'), '');
    if (seen.add(raw)) out.add(ExtractedLink(url: raw));
  }
  return out;
}

/// Decodes and parses a URL safely for host/authority inspection without throwing.
/// Strips WHATWG-ignored ASCII tab/newline characters (`\t`, `\n`, `\r`) before parsing so
/// obfuscated schemes like `java\tscript:` or `pay\tpal.example` cannot evade inspection.
({String scheme, String host, String orgDomain, String userInfo, String pathAndQuery, bool valid}) _parseUrl(String raw) {
  final cleaned = stripInvisibleAndBidi(raw).replaceAll(RegExp(r'[\t\n\r]'), '').trim();
  final uri = Uri.tryParse(cleaned);
  if (uri == null || !uri.hasScheme) {
    return (scheme: '', host: '', orgDomain: '', userInfo: '', pathAndQuery: '', valid: false);
  }
  var host = uri.host.toLowerCase();
  try {
    host = Uri.decodeComponent(host).toLowerCase();
  } on ArgumentError {
    // keep raw host
  }
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  final scheme = uri.scheme.toLowerCase();
  final org = extractOrgDomain(host);
  final pq = '${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}'.toLowerCase();
  return (scheme: scheme, host: host, orgDomain: org, userInfo: uri.userInfo, pathAndQuery: pq, valid: true);
}

/// Extracts a visible domain when the anchor text is or embeds a URL/domain name
/// (e.g. `https://paypal.com/verify` or `Visit https://sparkasse.de/login`).
String _visibleAnchorDomain(String anchorText) {
  final trimmed = normalizeForSpoofCheck(anchorText);
  if (trimmed.isEmpty) return '';

  String checkToken(String token) {
    final cleaned = token.replaceAll(RegExp(r'^[(\[<"]+|[.,;:!?)\]>\"]+$'), '');
    if (cleaned.isEmpty || cleaned.contains('@')) return '';
    final m = _visibleUrlPattern.firstMatch(cleaned);
    if (m == null) return '';
    final candidate = m.group(1)!.toLowerCase();
    final parts = candidate.split('.');
    if (parts.length < 2) return '';
    final tld = parts.last;
    // Require a realistic alphabetic TLD (avoid flagging version strings like "v1.2" or filenames like "report.pdf").
    if (tld.length < 2 || tld.length > 12 || !RegExp(r'^[a-z]+$').hasMatch(tld)) return '';
    if (const {'pdf', 'doc', 'docx', 'xls', 'xlsx', 'png', 'jpg', 'jpeg', 'gif', 'txt', 'csv', 'mp4', 'mp3'}.contains(tld)) {
      return '';
    }
    return candidate;
  }

  // Whole anchor text as a URL/domain
  if (!trimmed.contains(' ')) return checkToken(trimmed);
  // Multi-word anchor text: only check tokens that explicitly start with http(s):// or www.
  for (final tok in trimmed.split(' ')) {
    if (tok.startsWith('http://') || tok.startsWith('https://') || tok.startsWith('www.')) {
      final hit = checkToken(tok);
      if (hit.isNotEmpty) return hit;
    }
  }
  return '';
}

/// Checks whether [host] impersonates a protected brand via subdomain/hyphenation or typosquatting.
String? _brandLookalike(String host, String orgDomain) {
  if (host.isEmpty || orgDomain.isEmpty || isIpHost(host)) return null;
  final decodedHost = decodeIdnHost(host);
  final normHost = normalizeForSpoofCheck(decodedHost);
  // Fold leetspeak digits inside labels when checking brand typosquats (e.g. `paypa1`, `micros0ft`).
  final deLeet = normHost.replaceAll('0', 'o').replaceAll('1', 'l').replaceAll('3', 'e').replaceAll('5', 's');
  final orgLabel = extractOrgDomain(deLeet).split('.').first;
  final rnFoldedHost = deLeet.replaceAll('rn', 'm');
  final rnFoldedOrg = orgLabel.replaceAll('rn', 'm');

  for (final entry in protectedBrands.entries) {
    final brand = entry.key.replaceAll(' ', '');
    final official = entry.value;
    if (official.contains(orgDomain)) return null;

    // 1. Exact brand token in subdomain or hyphenated host of an unrelated org domain
    //    e.g. `paypal-verify.example.top`, `dhl-paket.evil.xyz`, `dkb-tan.top`, `n26-verify.com`
    final boundary = RegExp('(^|[.-])${RegExp.escape(brand)}([.-]|\$)');
    if (boundary.hasMatch(deLeet) || (brand.contains('m') && boundary.hasMatch(rnFoldedHost))) {
      return entry.key;
    }
    // 2. Edit-distance-1 typosquat on the primary org label (only for >= 6-char brands to prevent FPs)
    if (brand.length >= 6 && orgLabel.length >= 5) {
      if (editDistance(orgLabel, brand, maxDistance: 1) == 1 ||
          (brand.contains('m') && rnFoldedOrg == brand)) {
        return entry.key;
      }
    }
  }
  return null;
}

/// Inspects a single link (used both during full-message analysis and on link click in the reader).
LinkInspection inspectSingleLink(String url, {String anchorText = '', SpamVerdict? verdict}) {
  final parsed = _parseUrl(url);
  final reasons = <String>[];

  if (!parsed.valid) {
    reasons.add('link_unparseable');
  } else if (parsed.scheme == 'javascript' || parsed.scheme == 'data' || parsed.scheme == 'vbscript') {
    reasons.add('link_dangerous_scheme');
  } else if (parsed.scheme == 'http' || parsed.scheme == 'https') {
    if (parsed.userInfo.isNotEmpty) {
      reasons.add('link_userinfo_trick');
    }
    if (isIpHost(parsed.host)) {
      reasons.add('link_ip_address');
    }
    if (isSuspiciousIdnHost(parsed.host)) {
      reasons.add('link_punycode_homograph');
    }
    final visibleHost = _visibleAnchorDomain(anchorText);
    if (visibleHost.isNotEmpty) {
      final visibleOrg = extractOrgDomain(visibleHost);
      if (visibleOrg.isNotEmpty && parsed.orgDomain.isNotEmpty && visibleOrg != parsed.orgDomain) {
        reasons.add('link_domain_mismatch');
      }
    }
    final lookalike = _brandLookalike(parsed.host, parsed.orgDomain);
    if (lookalike != null) {
      reasons.add('link_brand_lookalike');
    }
    final tld = parsed.host.contains('.') ? parsed.host.split('.').last : '';
    if (_highRiskTlds.contains(tld) && _credentialPathPattern.hasMatch('${parsed.host}${parsed.pathAndQuery}')) {
      reasons.add('link_high_risk_tld');
    }
    if (parsed.scheme == 'http' && _credentialPathPattern.hasMatch(parsed.pathAndQuery)) {
      reasons.add('link_insecure_credential');
    }
  }

  return LinkInspection(
    url: url,
    host: parsed.host,
    anchorText: anchorText,
    reasons: reasons,
    fromFlaggedMessage: verdict != null && verdict.isThreat,
  );
}

/// Analyzes all links inside a message (DocNode HTML tree + plain text).
LinkAnalysis analyzeLinks({
  DocNode? document,
  String plainText = '',
  String fromOrgDomain = '',
}) {
  final docLinks = extractDocLinks(document);
  final seenUrls = {for (final l in docLinks) l.url};
  final plainLinks = [for (final l in extractPlainLinks(plainText)) if (!seenUrls.contains(l.url)) l];
  final all = [...docLinks, ...plainLinks].take(_maxLinks).toList();

  final signals = <SpamSignal>[];
  final addedCodes = <String>{};
  final domains = <String>{};

  void addOnce(SpamSignal s) {
    if (addedCodes.add(s.code)) signals.add(s);
  }

  for (final link in all) {
    final parsed = _parseUrl(link.url);
    if (parsed.orgDomain.isNotEmpty) domains.add(parsed.orgDomain);
    if (!parsed.valid) continue;

    if (parsed.scheme == 'javascript' || parsed.scheme == 'data' || parsed.scheme == 'vbscript') {
      addOnce(SpamSignal(
        code: 'link_dangerous_scheme',
        category: SignalCategory.link,
        phishingPoints: 70,
        spamPoints: 40,
        detail: parsed.scheme,
        authoritative: true,
      ));
      continue;
    }
    if (parsed.scheme != 'http' && parsed.scheme != 'https') continue;

    if (parsed.userInfo.isNotEmpty) {
      addOnce(SpamSignal(
        code: 'link_userinfo_trick',
        category: SignalCategory.link,
        phishingPoints: 70,
        spamPoints: 40,
        detail: parsed.host,
        authoritative: true,
      ));
    }

    if (isIpHost(parsed.host)) {
      addOnce(SpamSignal(
        code: 'link_ip_address',
        category: SignalCategory.link,
        phishingPoints: 50,
        spamPoints: 35,
        detail: parsed.host,
      ));
    }

    if (isSuspiciousIdnHost(parsed.host)) {
      addOnce(SpamSignal(
        code: 'link_punycode_homograph',
        category: SignalCategory.link,
        phishingPoints: 55,
        spamPoints: 30,
        detail: parsed.host,
      ));
    }

    final visibleHost = _visibleAnchorDomain(link.anchorText);
    if (visibleHost.isNotEmpty) {
      final visibleOrg = extractOrgDomain(visibleHost);
      if (visibleOrg.isNotEmpty && parsed.orgDomain.isNotEmpty && visibleOrg != parsed.orgDomain) {
        addOnce(SpamSignal(
          code: 'link_domain_mismatch',
          category: SignalCategory.link,
          phishingPoints: 65,
          spamPoints: 30,
          detail: '$visibleHost -> ${parsed.host}',
          authoritative: true,
        ));
      }
    }

    final lookalike = _brandLookalike(parsed.host, parsed.orgDomain);
    if (lookalike != null) {
      addOnce(SpamSignal(
        code: 'link_brand_lookalike',
        category: SignalCategory.link,
        phishingPoints: 55,
        spamPoints: 30,
        detail: '${parsed.host} ($lookalike)',
      ));
    }

    final tld = parsed.host.contains('.') ? parsed.host.split('.').last : '';
    if (_highRiskTlds.contains(tld)) {
      final hasCred = _credentialPathPattern.hasMatch('${parsed.host}${parsed.pathAndQuery}');
      addOnce(SpamSignal(
        code: 'link_high_risk_tld',
        category: SignalCategory.link,
        phishingPoints: hasCred ? 40 : 15,
        spamPoints: hasCred ? 30 : 20,
        detail: parsed.host,
      ));
    }

    if (parsed.scheme == 'http' && _credentialPathPattern.hasMatch(parsed.pathAndQuery)) {
      addOnce(SpamSignal(
        code: 'link_insecure_credential',
        category: SignalCategory.link,
        phishingPoints: 35,
        spamPoints: 15,
        detail: parsed.host,
      ));
    }

    if (_shortenerOrExfilDomains.contains(parsed.orgDomain)) {
      addOnce(SpamSignal(
        code: 'link_shortener',
        category: SignalCategory.link,
        phishingPoints: 15,
        spamPoints: 15,
        detail: parsed.orgDomain,
      ));
    }
  }

  return LinkAnalysis(signals: signals, links: all, linkDomains: domains);
}
