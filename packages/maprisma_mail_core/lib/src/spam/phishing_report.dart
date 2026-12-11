/// External spam & phishing reporting helpers: URL sanitization, web reporting targets,
/// reportable link extraction, privacy redaction, and abuse-report draft generation.
library;

import '../api.dart';
import '../models.dart';
import 'header_analyzer.dart';
import 'link_analyzer.dart';
import 'spam_models.dart';

/// External web-based phishing reporting portals.
enum WebReportService {
  googleSafeBrowsing,
  netcraft,
  phishReport,
  microsoftSmartScreen;

  /// Whether this portal accepts a prefilled `url` query parameter.
  bool get supportsUrlParam => switch (this) {
        WebReportService.googleSafeBrowsing || WebReportService.netcraft => true,
        WebReportService.phishReport || WebReportService.microsoftSmartScreen => false,
      };

  /// Builds the reporting URL for [sanitizedUrl].
  String buildReportUrl(String sanitizedUrl) => switch (this) {
        WebReportService.googleSafeBrowsing =>
          Uri.https('safebrowsing.google.com', '/safebrowsing/report_phish/', {'url': sanitizedUrl}).toString(),
        WebReportService.netcraft =>
          Uri.https('report.netcraft.com', '/report', {'url': sanitizedUrl}).toString(),
        WebReportService.phishReport => 'https://phish.report/',
        WebReportService.microsoftSmartScreen =>
          'https://www.microsoft.com/en-us/wdsi/support/report-unsafe-site-guest',
      };
}

/// External abuse / phishing email reporting targets.
enum EmailReportTarget {
  apwg,
  netcraft,
  verbraucherzentrale;

  String get address => switch (this) {
        EmailReportTarget.apwg => 'reportphishing@apwg.org',
        EmailReportTarget.netcraft => 'scam@netcraft.com',
        EmailReportTarget.verbraucherzentrale => 'phishing@vz-nrw.de',
      };
}

/// A sanitized, analyzed HTTP(S) link extracted from a message for reporting.
final class ReportableLink {
  const ReportableLink({
    required this.originalUrl,
    required this.sanitizedUrl,
    required this.host,
    this.anchorText = '',
    this.reasons = const [],
  });

  final String originalUrl;
  final String sanitizedUrl;
  final String host;
  final String anchorText;
  final List<String> reasons;

  bool get suspicious => reasons.isNotEmpty;

  String urlFor({required bool stripQuery}) =>
      stripQuery ? sanitizedUrl : sanitizeReportUrl(originalUrl, stripQuery: false);
}

/// Sanitizes [rawUrl] for safe external reporting:
/// - Strips invisible/bidi characters and ASCII tabs/newlines before parsing.
/// - Accepts only `http` or `https` URLs with a non-empty host; returns `''` otherwise.
/// - Always strips `userInfo` (`user:pass@`) and fragments (`#...`).
/// - Strips query strings when [stripQuery] is `true`.
/// - Lowercases scheme and host, omits default ports (80 / 443), preserves non-default ports & paths.
String sanitizeReportUrl(String rawUrl, {bool stripQuery = true}) {
  final cleaned = stripInvisibleAndBidi(rawUrl).replaceAll(RegExp(r'[\t\n\r]'), '').trim();
  if (cleaned.isEmpty) return '';
  final uri = Uri.tryParse(cleaned);
  if (uri == null || !uri.hasScheme) return '';
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return '';
  final host = uri.host.toLowerCase();
  if (host.isEmpty) return '';

  final isDefaultPort = !uri.hasPort ||
      uri.port <= 0 ||
      (scheme == 'http' && uri.port == 80) ||
      (scheme == 'https' && uri.port == 443);
  final port = isDefaultPort ? null : uri.port;

  return Uri(
    scheme: scheme,
    host: host,
    port: port,
    path: uri.path,
    query: stripQuery || !uri.hasQuery ? null : uri.query,
  ).toString();
}

/// Extracts, deduplicates, and ranks HTTP(S) links from a message's rendered document and plain text.
List<ReportableLink> extractReportableLinks({
  required Summary summary,
  Map<String, dynamic>? view,
  SpamVerdict? verdict,
}) {
  DocNode? doc;
  var plainText = summary.snippet;
  if (view != null) {
    final render = asMap(view['nativeRender']);
    final rawDoc = render['document'] ?? asMap(render['reader'])['document'];
    if (rawDoc is Map) {
      doc = DocNode(Map<String, dynamic>.from(rawDoc));
    }
    final bodyText = asText(asMap(asMap(view['nativeContent'])['body'])['text']);
    if (bodyText.isNotEmpty) {
      plainText = bodyText;
    }
  }

  final rawLinks = <ExtractedLink>[
    ...extractDocLinks(doc),
    ...extractPlainLinks(plainText),
  ];

  final deduped = <String, ExtractedLink>{};
  final order = <String>[];
  for (final link in rawLinks) {
    final key = sanitizeReportUrl(link.url, stripQuery: false);
    if (key.isEmpty) continue;
    final existing = deduped[key];
    if (existing == null) {
      deduped[key] = link;
      order.add(key);
    } else if (existing.anchorText.trim().isEmpty && link.anchorText.trim().isNotEmpty) {
      deduped[key] = ExtractedLink(url: existing.url, anchorText: link.anchorText);
    }
  }

  final indexed = <(int, ReportableLink)>[];
  for (var i = 0; i < order.length; i++) {
    final key = order[i];
    final link = deduped[key]!;
    final sanitized = sanitizeReportUrl(link.url, stripQuery: true);
    final inspection = inspectSingleLink(link.url, anchorText: link.anchorText, verdict: verdict);
    final host = inspection.host.isNotEmpty ? inspection.host : (Uri.tryParse(key)?.host ?? '');
    indexed.add((
      i,
      ReportableLink(
        originalUrl: link.url,
        sanitizedUrl: sanitized,
        host: host,
        anchorText: link.anchorText,
        reasons: inspection.reasons,
      ),
    ));
  }

  // Sort suspicious links (more reasons first), preserving relative order on ties.
  indexed.sort((a, b) {
    final cmp = b.$2.reasons.length.compareTo(a.$2.reasons.length);
    return cmp != 0 ? cmp : a.$1.compareTo(b.$1);
  });

  return [for (final entry in indexed) entry.$2];
}

/// Case-insensitively replaces [ownEmail] and its URL-encoded forms with `[redacted]`.
String redactEmailAddress(String text, String ownEmail) {
  final email = ownEmail.trim();
  if (email.isEmpty || text.isEmpty) return text;

  final variants = <String>{
    Uri.encodeComponent(email),
    email.replaceAll('@', '%40'),
    email,
  }.where((v) => v.isNotEmpty).toList()
    ..sort((a, b) => b.length.compareTo(a.length));

  var out = text;
  for (final variant in variants) {
    out = out.replaceAll(RegExp(RegExp.escape(variant), caseSensitive: false), '[redacted]');
  }
  return out;
}

const _securityHeaderNames = {
  'from',
  'reply-to',
  'return-path',
  'message-id',
  'date',
  'subject',
  'authentication-results',
  'received-spf',
  'dkim-signature',
  'arc-authentication-results',
  'x-spam-status',
  'x-spam-flag',
  'x-spam-score',
  'x-spam-level',
  'x-microsoft-antispam',
  'x-mailer',
};

const _maxReportLinks = 20;
const _maxHeaderSectionChars = 8192;
const _maxBodySectionChars = 24576;
const _maxReceivedHeaders = 10;

final _plainUrlInBody = RegExp(r'https?://[^\s<>"\)\]]+', caseSensitive: false);

String _safeTruncate(String text, int maxUnits) {
  if (text.length <= maxUnits) return text;
  var end = maxUnits;
  if (end > 0 && end < text.length) {
    final code = text.codeUnitAt(end - 1);
    // Avoid splitting a UTF-16 surrogate pair.
    if (code >= 0xD800 && code <= 0xDBFF) end--;
  }
  return text.substring(0, end);
}

String _stripQueriesInText(String text) => text.replaceAllMapped(_plainUrlInBody, (m) {
      final full = m.group(0)!;
      final punct = RegExp(r'[.,;:!?]+$').firstMatch(full)?.group(0) ?? '';
      final rawUrl = punct.isEmpty ? full : full.substring(0, full.length - punct.length);
      final cleaned = sanitizeReportUrl(rawUrl, stripQuery: true);
      return cleaned.isEmpty ? full : '$cleaned$punct';
    });

/// Builds a forward-style phishing/spam report [Draft] (with no attachments) for [target].
Draft buildPhishingReportDraft({
  required String accountId,
  required String ownEmail,
  required Summary summary,
  Map<String, dynamic>? view,
  SpamVerdict? verdict,
  required EmailReportTarget target,
  bool redactOwnAddress = true,
  bool includeHeaders = true,
  bool stripLinkQueries = true,
}) {
  String maybeRedact(String text) => redactOwnAddress ? redactEmailAddress(text, ownEmail) : text;

  final rawSubject = summary.subject;
  var subject = rawSubject.trim().isEmpty
      ? 'Phishing report: (no subject)'
      : (RegExp(r'^\s*phishing report:', caseSensitive: false).hasMatch(rawSubject)
          ? rawSubject.trim()
          : 'Phishing report: $rawSubject');
  subject = maybeRedact(subject);

  final links = extractReportableLinks(summary: summary, view: view, verdict: verdict);

  final sections = <String>[];

  // Title & metadata
  final meta = <String>[
    'Phishing / suspicious email report',
    '',
    'From: ${summary.from.address}',
    if (summary.replyTo.email.isNotEmpty &&
        summary.replyTo.email.toLowerCase() != summary.from.email.toLowerCase())
      'Reply-To: ${summary.replyTo.address}',
    'Date: ${summary.fullTime}',
    'Subject: ${summary.subject}',
    if (summary.messageId.isNotEmpty) 'Message-ID: ${summary.messageId}',
  ];
  sections.add(maybeRedact(meta.join('\n')));

  // Detected signals
  if (verdict != null && verdict.signals.isNotEmpty) {
    final signalLines = <String>[
      'Detected signals:',
      for (final s in verdict.signals)
        s.detail.isNotEmpty ? '- ${s.code}: ${s.detail}' : '- ${s.code}',
    ];
    sections.add(maybeRedact(signalLines.join('\n')));
  }

  // Extracted URLs (deduplicated after formatting, up to 20)
  if (links.isNotEmpty) {
    final seenUrls = <String>{};
    final formattedUrls = <String>[];
    for (final link in links) {
      final url = link.urlFor(stripQuery: stripLinkQueries);
      if (url.isNotEmpty && seenUrls.add(url)) {
        formattedUrls.add(url);
        if (formattedUrls.length >= _maxReportLinks) break;
      }
    }
    if (formattedUrls.isNotEmpty) {
      final urlLines = <String>[
        'Extracted URLs:',
        for (final url in formattedUrls) '- $url',
      ];
      sections.add(maybeRedact(urlLines.join('\n')));
    }
  }

  // Security-relevant headers (redact before truncating so ownEmail cannot straddle the cap)
  if (includeHeaders && view != null) {
    final allHeaders = extractHeaders(view);
    final kept = <String>[];
    var receivedCount = 0;
    for (final h in allHeaders) {
      if (h.key == 'received') {
        if (receivedCount < _maxReceivedHeaders) {
          kept.add('${h.key}: ${h.value}');
          receivedCount++;
        }
      } else if (_securityHeaderNames.contains(h.key)) {
        kept.add('${h.key}: ${h.value}');
      }
    }
    if (kept.isNotEmpty) {
      final headerBlock = _safeTruncate(maybeRedact('Relevant headers:\n${kept.join('\n')}'), _maxHeaderSectionChars);
      sections.add(headerBlock);
    }
  }

  // Original message text (redact & optionally strip URL query tokens before truncating)
  var plainText = summary.snippet;
  if (view != null) {
    final bodyText = asText(asMap(asMap(view['nativeContent'])['body'])['text']);
    if (bodyText.isNotEmpty) {
      plainText = bodyText;
    }
  }
  if (stripLinkQueries) {
    plainText = _stripQueriesInText(plainText);
  }
  plainText = _safeTruncate(maybeRedact(plainText), _maxBodySectionChars);
  sections.add('Original message:\n$plainText');

  final body = sections.join('\n\n');

  return Draft(
    accountId: accountId,
    to: target.address,
    subject: subject,
    body: body,
    kind: DraftKind.forward,
  );
}
