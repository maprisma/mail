/// Data models, configuration, and Unicode/domain normalization helpers for Maprisma Mail's
/// local automatic spam and phishing filter.
library;

import '../api.dart';

/// How strict the automatic spam and phishing filter is.
enum SpamSensitivity {
  low,
  medium,
  high;

  static SpamSensitivity fromName(Object? value) => switch (value) {
        'low' => SpamSensitivity.low,
        'high' => SpamSensitivity.high,
        _ => SpamSensitivity.medium,
      };

  /// Score required to flag a message with a warning banner/badge.
  int get warnThreshold => switch (this) {
        SpamSensitivity.low => 65,
        SpamSensitivity.medium => 45,
        SpamSensitivity.high => 30,
      };

  /// Score required before a message is eligible for automatic quarantine to Spam.
  int get moveThreshold => switch (this) {
        SpamSensitivity.low => 85,
        SpamSensitivity.medium => 65,
        SpamSensitivity.high => 50,
      };
}

/// What to do when spam or phishing is detected on an incoming message.
enum SpamAction {
  move,
  warn;

  static SpamAction fromName(Object? value, {SpamAction fallback = SpamAction.move}) => switch (value) {
        'move' => SpamAction.move,
        'warn' => SpamAction.warn,
        _ => fallback,
      };
}

/// Overall classification of a scanned message.
enum ThreatLevel {
  clean,
  spam,
  phishing;

  static ThreatLevel fromName(Object? value) => switch (value) {
        'spam' => ThreatLevel.spam,
        'phishing' => ThreatLevel.phishing,
        _ => ThreatLevel.clean,
      };

  bool get isThreat => this != ThreatLevel.clean;
}

/// Independent signal categories (used to enforce multi-class agreement before auto-quarantine).
enum SignalCategory {
  listRule,
  serverHeader,
  auth,
  header,
  link,
  content,
  attachment,
  bayes;

  static SignalCategory fromName(Object? value) {
    for (final c in values) {
      if (c.name == value) return c;
    }
    return SignalCategory.content;
  }
}

/// User-configurable spam & phishing settings backed by `settings.json`.
final class SpamConfig {
  const SpamConfig({
    this.enabled = true,
    this.sensitivity = SpamSensitivity.medium,
    this.spamAction = SpamAction.move,
    this.phishingAction = SpamAction.move,
    this.trustServerHeaders = true,
    this.autoLearn = true,
    this.warnSuspiciousLinks = true,
    this.accounts = const {},
  });

  factory SpamConfig.fromSettings(Map<String, dynamic> settings) {
    final rawAccounts = settings['spam_accounts'];
    final accountMap = <String, bool>{};
    if (rawAccounts is Map) {
      for (final e in rawAccounts.entries) {
        if (e.key is String && e.value is bool) accountMap[e.key as String] = e.value as bool;
      }
    }
    return SpamConfig(
      enabled: settings['spam_filter_enabled'] != false,
      sensitivity: SpamSensitivity.fromName(settings['spam_sensitivity']),
      spamAction: SpamAction.fromName(settings['spam_action'], fallback: SpamAction.move),
      phishingAction: SpamAction.fromName(settings['phishing_action'], fallback: SpamAction.move),
      trustServerHeaders: settings['spam_trust_server_headers'] != false,
      autoLearn: settings['spam_auto_learn'] != false,
      warnSuspiciousLinks: settings['spam_link_warning'] != false,
      accounts: accountMap,
    );
  }

  final bool enabled;
  final SpamSensitivity sensitivity;
  final SpamAction spamAction;
  final SpamAction phishingAction;
  final bool trustServerHeaders;
  final bool autoLearn;
  final bool warnSuspiciousLinks;

  /// Per-account override (missing = enabled when global [enabled] is true).
  final Map<String, bool> accounts;

  bool enabledFor(String accountId) => enabled && (accounts[accountId] ?? true);

  SpamAction actionFor(ThreatLevel level) => switch (level) {
        ThreatLevel.phishing => phishingAction,
        ThreatLevel.spam => spamAction,
        ThreatLevel.clean => SpamAction.warn,
      };
}

/// One concrete, explainable finding produced by an analyzer.
final class SpamSignal {
  const SpamSignal({
    required this.code,
    required this.category,
    this.spamPoints = 0,
    this.phishingPoints = 0,
    this.detail = '',
    this.authoritative = false,
  });

  factory SpamSignal.fromJson(Map<String, dynamic> m) => SpamSignal(
        code: asText(m['code']),
        category: SignalCategory.fromName(m['category']),
        spamPoints: m['spamPoints'] is int ? m['spamPoints'] as int : 0,
        phishingPoints: m['phishingPoints'] is int ? m['phishingPoints'] as int : 0,
        detail: asText(m['detail']),
        authoritative: m['authoritative'] == true,
      );

  /// Machine-readable reason code (translated in the UI).
  final String code;
  final SignalCategory category;
  final int spamPoints;
  final int phishingPoints;

  /// Short sanitized detail (e.g. a hostname or attachment filename), never raw untrusted HTML.
  final String detail;

  /// High-confidence trigger that may authorize quarantine even without a second signal category.
  final bool authoritative;

  int get maxPoints => spamPoints > phishingPoints ? spamPoints : phishingPoints;

  Map<String, Object?> toJson() => {
        'code': code,
        'category': category.name,
        if (spamPoints != 0) 'spamPoints': spamPoints,
        if (phishingPoints != 0) 'phishingPoints': phishingPoints,
        if (detail.isNotEmpty) 'detail': detail,
        if (authoritative) 'authoritative': true,
      };
}

/// Classification result for a single message.
final class SpamVerdict {
  const SpamVerdict({
    required this.accountId,
    required this.messageId,
    required this.level,
    this.senderEmail = '',
    this.spamScore = 0,
    this.phishingScore = 0,
    this.signals = const [],
    this.trustedOverride = false,
    this.blockedOverride = false,
    this.autoMoved = false,
    this.userDismissed = false,
    this.shouldAutoMove = false,
    required this.scannedAtMs,
  });

  factory SpamVerdict.fromJson(Map<String, dynamic> m) => SpamVerdict(
        accountId: asText(m['accountId']),
        messageId: asText(m['messageId']),
        level: ThreatLevel.fromName(m['level']),
        senderEmail: asText(m['senderEmail']),
        spamScore: m['spamScore'] is int ? m['spamScore'] as int : 0,
        phishingScore: m['phishingScore'] is int ? m['phishingScore'] as int : 0,
        signals: [for (final s in asList(m['signals'])) if (s is Map) SpamSignal.fromJson(asMap(s))],
        trustedOverride: m['trustedOverride'] == true,
        blockedOverride: m['blockedOverride'] == true,
        autoMoved: m['autoMoved'] == true,
        userDismissed: m['userDismissed'] == true,
        shouldAutoMove: m['shouldAutoMove'] == true,
        scannedAtMs: m['scannedAtMs'] is int ? m['scannedAtMs'] as int : 0,
      );

  final String accountId;
  final String messageId;
  final ThreatLevel level;
  final String senderEmail;
  final int spamScore;
  final int phishingScore;
  final List<SpamSignal> signals;
  final bool trustedOverride;
  final bool blockedOverride;
  final bool autoMoved;
  final bool userDismissed;

  /// Whether the score + multi-class safety gate permits automatic move to Spam.
  final bool shouldAutoMove;
  final int scannedAtMs;

  bool get isThreat => level.isThreat && !userDismissed;
  bool get isPhishing => level == ThreatLevel.phishing && !userDismissed;
  bool get isSpam => level == ThreatLevel.spam && !userDismissed;

  SpamVerdict copyWith({
    ThreatLevel? level,
    String? senderEmail,
    bool? trustedOverride,
    bool? blockedOverride,
    bool? autoMoved,
    bool? userDismissed,
    bool? shouldAutoMove,
  }) =>
      SpamVerdict(
        accountId: accountId,
        messageId: messageId,
        level: level ?? this.level,
        senderEmail: senderEmail ?? this.senderEmail,
        spamScore: spamScore,
        phishingScore: phishingScore,
        signals: signals,
        trustedOverride: trustedOverride ?? this.trustedOverride,
        blockedOverride: blockedOverride ?? this.blockedOverride,
        autoMoved: autoMoved ?? this.autoMoved,
        userDismissed: userDismissed ?? this.userDismissed,
        shouldAutoMove: shouldAutoMove ?? this.shouldAutoMove,
        scannedAtMs: scannedAtMs,
      );

  Map<String, Object?> toJson() => {
        'accountId': accountId,
        'messageId': messageId,
        'level': level.name,
        if (senderEmail.isNotEmpty) 'senderEmail': senderEmail,
        'spamScore': spamScore,
        'phishingScore': phishingScore,
        'signals': [for (final s in signals) s.toJson()],
        if (trustedOverride) 'trustedOverride': true,
        if (blockedOverride) 'blockedOverride': true,
        if (autoMoved) 'autoMoved': true,
        if (userDismissed) 'userDismissed': true,
        if (shouldAutoMove) 'shouldAutoMove': true,
        'scannedAtMs': scannedAtMs,
      };
}

/// Real-time assessment of a single clicked URL (for the reader link guard).
final class LinkInspection {
  const LinkInspection({
    required this.url,
    required this.host,
    this.anchorText = '',
    this.reasons = const [],
    this.fromFlaggedMessage = false,
  });

  final String url;
  final String host;
  final String anchorText;
  final List<String> reasons;
  final bool fromFlaggedMessage;

  bool get suspicious => reasons.isNotEmpty || fromFlaggedMessage;
}

/// Counters shown in Maprisma Mail Settings › Spam and phishing.
final class SpamStats {
  const SpamStats({
    this.scannedTotal = 0,
    this.spamCaught = 0,
    this.phishingCaught = 0,
    this.autoMoved = 0,
    this.lastScanAtMs = 0,
  });

  factory SpamStats.fromJson(Map<String, dynamic> m) => SpamStats(
        scannedTotal: m['scannedTotal'] is int ? m['scannedTotal'] as int : 0,
        spamCaught: m['spamCaught'] is int ? m['spamCaught'] as int : 0,
        phishingCaught: m['phishingCaught'] is int ? m['phishingCaught'] as int : 0,
        autoMoved: m['autoMoved'] is int ? m['autoMoved'] as int : 0,
        lastScanAtMs: m['lastScanAtMs'] is int ? m['lastScanAtMs'] as int : 0,
      );

  final int scannedTotal;
  final int spamCaught;
  final int phishingCaught;
  final int autoMoved;
  final int lastScanAtMs;

  SpamStats copyWith({
    int? scannedTotal,
    int? spamCaught,
    int? phishingCaught,
    int? autoMoved,
    int? lastScanAtMs,
  }) =>
      SpamStats(
        scannedTotal: scannedTotal ?? this.scannedTotal,
        spamCaught: spamCaught ?? this.spamCaught,
        phishingCaught: phishingCaught ?? this.phishingCaught,
        autoMoved: autoMoved ?? this.autoMoved,
        lastScanAtMs: lastScanAtMs ?? this.lastScanAtMs,
      );

  Map<String, Object?> toJson() => {
        'scannedTotal': scannedTotal,
        'spamCaught': spamCaught,
        'phishingCaught': phishingCaught,
        'autoMoved': autoMoved,
        'lastScanAtMs': lastScanAtMs,
      };
}

// --- Normalization, domain & homoglyph helpers -----------------------------------------------

/// Zero-width and bidirectional override characters frequently used to evade filters or spoof names.
final invisibleAndBidiPattern = RegExp(r'[\u200B-\u200F\u202A-\u202E\u2060-\u206F\uFEFF\u00AD]');
final bidiOverridePattern = RegExp(r'[\u202A-\u202E\u2066-\u2069]');

String stripInvisibleAndBidi(String input) => input.replaceAll(invisibleAndBidiPattern, '');

/// Common Cyrillic/Greek/fullwidth/leetspeak confusables folded to ASCII Latin for spoofing checks.
const _homoglyphs = <String, String>{
  // Cyrillic lookalikes
  'а': 'a', 'е': 'e', 'о': 'o', 'р': 'p', 'с': 'c', 'у': 'y', 'х': 'x', 'і': 'i', 'ј': 'j', 'ѕ': 's', 'һ': 'h', 'ԁ': 'd', 'ԛ': 'q', 'ԝ': 'w',
  'А': 'a', 'В': 'b', 'Е': 'e', 'К': 'k', 'М': 'm', 'Н': 'h', 'О': 'o', 'Р': 'p', 'С': 'c', 'Т': 't', 'Х': 'x', 'І': 'i', 'Ј': 'j', 'Ѕ': 's',
  // Greek lookalikes
  'α': 'a', 'β': 'b', 'ε': 'e', 'ι': 'i', 'κ': 'k', 'ν': 'v', 'ο': 'o', 'ρ': 'p', 'τ': 't', 'υ': 'u', 'χ': 'x',
  'Α': 'a', 'Β': 'b', 'Ε': 'e', 'Ζ': 'z', 'Η': 'h', 'Ι': 'i', 'Κ': 'k', 'Μ': 'm', 'Ν': 'n', 'Ο': 'o', 'Ρ': 'p', 'Τ': 't', 'Χ': 'x',
  // Special Latin / accent-stripped common spoofs
  'ı': 'i', 'ⅼ': 'l', 'ℓ': 'l',
};

/// Folds common Unicode confusables and strips invisible/bidi characters, lowercased.
String normalizeForSpoofCheck(String input) {
  final stripped = stripInvisibleAndBidi(input);
  final buf = StringBuffer();
  for (final rune in stripped.runes) {
    // Fullwidth ASCII U+FF01..U+FF5E -> U+0021..U+007E
    if (rune >= 0xFF01 && rune <= 0xFF5E) {
      buf.writeCharCode(rune - 0xFEE0);
      continue;
    }
    final ch = String.fromCharCode(rune);
    buf.write(_homoglyphs[ch] ?? ch);
  }
  return buf.toString().toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// True when [text] mixes Latin with Cyrillic or Greek characters (classic IDN homograph).
bool hasMixedScripts(String text) {
  var latin = false, cyrillic = false, greek = false;
  for (final r in text.runes) {
    if ((r >= 0x41 && r <= 0x5A) || (r >= 0x61 && r <= 0x7A)) {
      latin = true;
    } else if (r >= 0x0400 && r <= 0x04FF) {
      cyrillic = true;
    } else if (r >= 0x0370 && r <= 0x03FF) {
      greek = true;
    }
  }
  return latin && (cyrillic || greek);
}

/// Pure-Dart RFC 3492 Punycode decoder for a single DNS label (`xn--...` -> Unicode).
/// Returns null if malformed.
String? decodePunycodeLabel(String label) {
  final low = label.toLowerCase();
  if (!low.startsWith('xn--')) return low;
  final input = low.substring(4);
  if (input.isEmpty || input.length > 128) return null;

  const base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700, initialBias = 72, initialN = 128;
  int adapt(int delta, int numPoints, bool firstTime) {
    var d = firstTime ? delta ~/ damp : delta ~/ 2;
    d += d ~/ numPoints;
    var k = 0;
    while (d > ((base - tMin) * tMax) ~/ 2) {
      d ~/= (base - tMin);
      k += base;
    }
    return k + ((base - tMin + 1) * d) ~/ (d + skew);
  }

  final output = <int>[];
  final delim = input.lastIndexOf('-');
  var idx = 0;
  if (delim > 0) {
    for (var j = 0; j < delim; j++) {
      final cp = input.codeUnitAt(j);
      if (cp >= 0x80) return null;
      output.add(cp);
    }
    idx = delim + 1;
  }

  var n = initialN;
  var i = 0;
  var bias = initialBias;
  while (idx < input.length) {
    final oldI = i;
    var w = 1;
    for (var k = base;; k += base) {
      if (idx >= input.length) return null;
      final cp = input.codeUnitAt(idx++);
      final int digit;
      if (cp >= 0x30 && cp <= 0x39) {
        digit = cp - 0x30 + 26;
      } else if (cp >= 0x61 && cp <= 0x7A) {
        digit = cp - 0x61;
      } else {
        return null;
      }
      if (digit > (0x7fffffff - i) ~/ w) return null;
      i += digit * w;
      final t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias);
      if (digit < t) break;
      if (w > 0x7fffffff ~/ (base - t)) return null;
      w *= (base - t);
    }
    final outLen = output.length + 1;
    bias = adapt(i - oldI, outLen, oldI == 0);
    if (i ~/ outLen > 0x10ffff - n) return null;
    n += i ~/ outLen;
    i %= outLen;
    if (n < 0 || n > 0x10ffff || (n >= 0xD800 && n <= 0xDFFF)) return null;
    output.insert(i, n);
    i++;
  }
  return String.fromCharCodes(output);
}

/// Decodes any `xn--` Punycode labels in [host] into Unicode for confusable/homograph inspection.
String decodeIdnHost(String host) {
  final parts = host.toLowerCase().split('.');
  return [for (final p in parts) decodePunycodeLabel(p) ?? p].join('.');
}

/// True when [host] is a suspicious IDN homograph or confusable domain.
/// Legitimate single-script Latin IDNs (e.g. German/French/Spanish umlauts/accents like
/// `müller-bäckerei.de`) return false; Cyrillic/Greek/mixed-script/whole-script confusables
/// (e.g. `xn--80ak6aa92e.com` -> Cyrillic `аpple.com`) or malformed `xn--` return true.
bool isSuspiciousIdnHost(String host) {
  final low = host.toLowerCase();
  final hasPuny = low.contains('xn--');
  if (hasMixedScripts(low)) return true;
  if (!hasPuny) {
    // Raw Unicode hostname: check for non-Latin confusable runes (Cyrillic/Greek) on Latin TLD.
    final hasConfusableScript = RegExp(r'[\u0400-\u04FF\u0370-\u03FF]').hasMatch(low);
    final tld = low.contains('.') ? low.split('.').last : '';
    final latinTld = RegExp(r'^[a-z]{2,}$').hasMatch(tld) && !const {'ru', 'ua', 'by', 'bg', 'rs', 'mk', 'kz', 'gr', 'cy'}.contains(tld);
    return hasConfusableScript && latinTld;
  }

  final labels = low.split('.');
  final tld = labels.isNotEmpty ? labels.last : '';
  final latinTld = RegExp(r'^[a-z]{2,}$').hasMatch(tld) && !const {'ru', 'ua', 'by', 'bg', 'rs', 'mk', 'kz', 'gr', 'cy'}.contains(tld);

  for (final label in labels) {
    if (!label.startsWith('xn--')) continue;
    final decoded = decodePunycodeLabel(label);
    if (decoded == null) return true; // malformed punycode
    if (hasMixedScripts(decoded)) return true;
    // Check if decoded label contains Cyrillic/Greek characters or homoglyph lookalikes under a Latin TLD
    // (catches whole-script Cyrillic homographs like `xn--80ak6aa92e.com` = Cyrillic `аррӏе.com`).
    var hasConfusable = false;
    var hasNonLatinExtended = false;
    for (final r in decoded.runes) {
      final ch = String.fromCharCode(r);
      if (_homoglyphs.containsKey(ch)) {
        hasConfusable = true;
      }
      // Latin Basic + Latin-1 Supplement + Latin Extended-A/B covers all legitimate European IDNs (DE/FR/ES/IT/PT/NL/PL/Nordic).
      final isStandardLatin = (r >= 0x20 && r <= 0x7E) || (r >= 0x00C0 && r <= 0x024F);
      if (!isStandardLatin) hasNonLatinExtended = true;
    }
    if (hasConfusable) return true;
    if (hasNonLatinExtended && latinTld) return true;
  }
  return false;
}

/// Common multi-label public suffixes so `mail.bank.co.uk` and `www.bank.co.uk` share `bank.co.uk`.
const _multiPartSuffixes = {
  'co.uk', 'org.uk', 'ac.uk', 'gov.uk', 'me.uk', 'net.uk',
  'com.au', 'net.au', 'org.au', 'edu.au', 'gov.au',
  'co.nz', 'org.nz', 'net.nz', 'govt.nz',
  'co.jp', 'ne.jp', 'or.jp', 'go.jp', 'ac.jp',
  'com.br', 'net.br', 'org.br', 'gov.br',
  'co.in', 'net.in', 'org.in', 'gov.in',
  'co.za', 'org.za', 'gov.za',
  'co.kr', 'or.kr', 'go.kr',
  'com.cn', 'net.cn', 'org.cn', 'gov.cn',
  'com.mx', 'org.mx', 'gob.mx',
  'com.tr', 'org.tr', 'gov.tr',
  'com.pl', 'net.pl', 'org.pl', 'gov.pl',
  'gv.at', 'or.at', 'co.at',
  'com.es', 'nom.es', 'org.es', 'gob.es',
  'com.fr', 'asso.fr', 'gouv.fr',
  'com.de', 'co.il', 'com.sg', 'com.hk', 'com.tw', 'com.ar', 'com.ua', 'com.pt',
};

/// Extracts the registrable organization domain (eTLD+1) from a hostname, lowercased.
String extractOrgDomain(String host) {
  var h = stripInvisibleAndBidi(host).trim().toLowerCase();
  while (h.endsWith('.')) {
    h = h.substring(0, h.length - 1);
  }
  if (h.isEmpty) return '';
  // Raw IPv4 / IPv6 addresses are returned as-is.
  if (isIpHost(h)) return h;
  final parts = h.split('.').where((p) => p.isNotEmpty).toList();
  if (parts.length <= 2) return parts.join('.');
  final lastTwo = '${parts[parts.length - 2]}.${parts.last}';
  if (_multiPartSuffixes.contains(lastTwo) && parts.length >= 3) {
    return '${parts[parts.length - 3]}.$lastTwo';
  }
  return lastTwo;
}

/// Extracts the lowercased hostname from an email address (or `Name <a@b>`), else `''`.
String extractEmailDomain(String address) {
  final cleaned = stripInvisibleAndBidi(address).trim().toLowerCase();
  final angle = RegExp(r'<([^>]+)>').firstMatch(cleaned);
  final bare = (angle?.group(1) ?? cleaned).trim();
  final at = bare.lastIndexOf('@');
  if (at <= 0 || at >= bare.length - 1) return '';
  return bare.substring(at + 1).replaceAll(RegExp(r'[\s>;,]+$'), '');
}

/// Normalizes a trusted/blocked rule entry: either `user@domain.tld` or `@domain.tld` (accepts bare `domain.tld` as `@domain.tld`).
/// Returns `''` when invalid.
String normalizeRuleEntry(String raw) {
  final s = stripInvisibleAndBidi(raw).trim().toLowerCase();
  if (s.isEmpty || s.length > 254 || s.contains(RegExp(r'\s'))) return '';
  if (s.startsWith('@')) {
    final dom = s.substring(1);
    return _domainRulePattern.hasMatch(dom) ? '@$dom' : '';
  }
  if (s.contains('@')) {
    return _emailRulePattern.hasMatch(s) ? s : '';
  }
  return _domainRulePattern.hasMatch(s) ? '@$s' : '';
}

final _domainRulePattern = RegExp(r'^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$');
final _emailRulePattern = RegExp(r'^[^\s@<>(),;:"\[\]]+@[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$');

/// True if [email] matches any rule in [rules] (exact email match, exact domain match, or subdomain match for `@domain`).
bool matchesSenderRules(String email, Iterable<String> rules) {
  final bare = stripInvisibleAndBidi(email).trim().toLowerCase();
  if (bare.isEmpty) return false;
  final domain = extractEmailDomain(bare);
  for (final r in rules) {
    if (r.startsWith('@')) {
      final target = r.substring(1);
      if (domain == target || domain.endsWith('.$target')) return true;
    } else if (bare == r) {
      return true;
    }
  }
  return false;
}

/// True if [host] is an IPv4, IPv6 (bracketed or unbracketed), decimal, or hex IP address.
bool isIpHost(String host) {
  final h = host.trim().toLowerCase();
  if (h.isEmpty) return false;
  if (h.startsWith('[') && h.endsWith(']')) return true;
  if (h.contains(':')) return true;
  if (RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(h)) return true;
  if (RegExp(r'^(0x[0-9a-f]+|\d{7,10})$').hasMatch(h)) return true;
  if (RegExp(r'^(0x[0-9a-f]+|\d+)(\.(0x[0-9a-f]+|\d+)){1,3}$').hasMatch(h)) return true;
  return false;
}

/// Bounded Levenshtein edit distance (stops early once distance > [maxDistance]).
int editDistance(String a, String b, {int maxDistance = 2}) {
  if ((a.length - b.length).abs() > maxDistance) return maxDistance + 1;
  if (a == b) return 0;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  var curr = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    curr[0] = i;
    var rowMin = curr[0];
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      var v = prev[j] + 1;
      if (curr[j - 1] + 1 < v) v = curr[j - 1] + 1;
      if (prev[j - 1] + cost < v) v = prev[j - 1] + cost;
      curr[j] = v;
      if (v < rowMin) rowMin = v;
    }
    if (rowMin > maxDistance) return maxDistance + 1;
    final tmp = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[b.length];
}

/// High-value brands commonly targeted by phishing (EN + DE/EU), mapped to their official
/// corporate org domains (consumer freemail domains like gmail.com / outlook.com / icloud.com /
/// t-online.de are deliberately excluded so attackers cannot impersonate these brands from
/// free accounts).
const protectedBrands = <String, Set<String>>{
  'paypal': {'paypal.com', 'paypal.de', 'paypal.eu', 'paypalobjects.com'},
  'apple': {'apple.com'},
  'microsoft': {'microsoft.com', 'office.com', 'office365.com', 'microsoftonline.com', 'azure.com'},
  'google': {'google.com', 'google.de', 'youtube.com'},
  'amazon': {'amazon.com', 'amazon.de', 'amazon.co.uk', 'amazon.fr', 'amazon.es', 'amazon.it', 'amazon.nl', 'amazon.pl'},
  'dhl': {'dhl.de', 'dhl.com', 'deutschepost.de', 'dpdhl.com'},
  'deutsche post': {'deutschepost.de', 'dhl.de', 'dpdhl.com'},
  'ups': {'ups.com'},
  'fedex': {'fedex.com'},
  'dpd': {'dpd.de', 'dpd.com', 'dpdgroup.com'},
  'hermes': {'myhermes.de', 'hermesworld.com', 'hermes-europe.de'},
  'sparkasse': {'sparkasse.de', 's-push-tan.de', 'sparkassen-finanzportal.de'},
  'volksbank': {'vr.de', 'volksbank.de', 'dzbank.de', 'atruvia.de'},
  'postbank': {'postbank.de', 'deutsche-bank.de'},
  'commerzbank': {'commerzbank.de', 'commerzbank.com'},
  'deutsche bank': {'deutsche-bank.de', 'db.com'},
  'ing-diba': {'ing.de', 'ing-diba.de', 'ing.com'},
  'dkb': {'dkb.de'},
  'n26': {'n26.com'},
  'klarna': {'klarna.com', 'klarna.de'},
  'telekom': {'telekom.de'},
  'vodafone': {'vodafone.de', 'vodafone.com'},
  'netflix': {'netflix.com'},
  'docusign': {'docusign.com', 'docusign.net'},
  'dropbox': {'dropbox.com', 'dropboxmail.com'},
  'stripe': {'stripe.com'},
  'meta': {'meta.com', 'facebook.com', 'facebookmail.com', 'instagram.com', 'whatsapp.com'},
  'whatsapp': {'whatsapp.com', 'meta.com'},
  'finanzamt': {'elster.de', 'bund.de', 'bzst.de', 'finanzamt.de'},
  'elster': {'elster.de', 'bund.de'},
};

/// Common consumer freemail providers (used to detect corporate-to-freemail Reply-To hijacking).
const freemailDomains = {
  'gmail.com', 'googlemail.com', 'yahoo.com', 'yahoo.de', 'yahoo.co.uk', 'yahoo.fr',
  'outlook.com', 'outlook.de', 'hotmail.com', 'hotmail.de', 'live.com', 'msn.com',
  'icloud.com', 'me.com', 'aol.com', 'proton.me', 'protonmail.com',
  'gmx.de', 'gmx.net', 'gmx.com', 'web.de', 't-online.de', 'freenet.de',
  'mail.ru', 'yandex.ru', 'yandex.com', 'zoho.com', 'mail.com', 'fastmail.com',
};
