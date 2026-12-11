/// Content, multilingual (EN/DE) phishing lure, obfuscation, and attachment risk heuristics.
///
/// Urgency/credential language alone carries modest weight so legitimate bank alerts, 2FA mails,
/// or parcel notifications are never quarantined by text alone; it escalates cleanly when combined
/// with sender spoofing, failed authentication, suspicious links, or risky attachments.
library;

import '../api.dart';
import 'spam_models.dart';

const _maxBodyChars = 64 * 1024;

/// High-risk executable, script, shortcut, disk-image, and macro-enabled extensions.
const _highRiskExtensions = {
  'exe', 'scr', 'bat', 'cmd', 'com', 'pif', 'vbs', 'vbe', 'js', 'jse',
  'wsf', 'wsh', 'ps1', 'psm1', 'msi', 'msp', 'hta', 'lnk', 'iso', 'img',
  'vhd', 'vhdx', 'cab', 'jar', 'apk', 'appimage', 'sh', 'bash', 'reg',
  'docm', 'xlsm', 'pptm', 'xlam', 'dotm', 'ppam',
};

/// HTML smuggling / browser-executed attachments (moderate alone, severe when double-extension or paired with lures).
const _smugglingExtensions = {'html', 'htm', 'shtml', 'mht', 'mhtml', 'xht', 'xhtml'};

/// Innocent-looking outer extensions commonly abused in double-extension lures (`invoice.pdf.exe`).
const _decoyOuterExtensions = {'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'txt', 'jpg', 'jpeg', 'png', 'gif', 'zip', 'rar', 'csv'};

/// Multilingual (English & German) credential/account-threat phishing phrases.
final _phishingLurePatterns = [
  // English
  RegExp(r'\b(verify|confirm|validate|reactivate|restore)\s+(your\s+)?(account|identity|billing|payment|bank|login|wallet|mailbox)\b', caseSensitive: false),
  RegExp(r'\b(account|access|card)\s+(has\s+been\s+|will\s+be\s+|is\s+)?(suspended|locked|restricted|disabled|limited|closed|terminated)\b', caseSensitive: false),
  RegExp(r'\b(unusual|unauthorized|suspicious)\s+(sign[- ]?in|login|activity|transaction)\b', caseSensitive: false),
  RegExp(r'\b(update|re-?enter)\s+(your\s+)?(payment|billing|credit\s+card|password|credentials)\b', caseSensitive: false),
  RegExp(r'\b(within\s+24\s+hours|immediate\s+action\s+required|urgent\s+security\s+alert|final\s+warning|avoid\s+suspension)\b', caseSensitive: false),
  RegExp(r'\b(click\s+(the\s+link\s+)?below\s+to\s+(verify|confirm|unlock|login|update))\b', caseSensitive: false),
  // German
  RegExp(r'\b(konto|zugang|karte)\s+(wurde\s+|wird\s+|ist\s+)?(gesperrt|eingeschr[aä]nkt|deaktiviert|vor[uü]bergehend\s+gesperrt)\b', caseSensitive: false),
  RegExp(r'\b(identit[aä]t|daten|konto|zugangsdaten|zahlungsdaten|sicherheit)\s+(jetzt\s+|sofort\s+|umgehend\s+)?(best[aä]tigen|verifizieren|aktualisieren|pr[uü]fen)\b', caseSensitive: false),
  RegExp(r'\b(phototan|pushtan|tan-?verfahren|sicherheits[uü]berpr[uü]fung|verifizierung\s+erforderlich|handlungsbedarf)\b', caseSensitive: false),
  RegExp(r'\b(innerhalb\s+von\s+24\s+stunden|sofortiges\s+handeln|letzte\s+mahnung|sperrung\s+vermeiden)\b', caseSensitive: false),
];

/// Parcel / customs fee / BEC wire-transfer / gift-card lures.
final _financialLurePatterns = [
  RegExp(r'\b(customs\s+fee|delivery\s+fee|unpaid\s+postage|parcel\s+(held|suspended|could\s+not\s+be\s+delivered))\b', caseSensitive: false),
  RegExp(r'\b(zollgeb[uü]hr|zustellgeb[uü]hr|paket\s+(konnte\s+nicht\s+zugestellt|zur[uü]ckgehalten)|offene\s+geb[uü]hr)\b', caseSensitive: false),
  RegExp(r'\b(wire\s+transfer|urgent\s+payment|gift\s+cards?|itunes\s+cards?|steam\s+cards?|crypto\s+wallet|seed\s+phrase|recovery\s+phrase)\b', caseSensitive: false),
  RegExp(r'\b(steuererstattung|r[uü]ckerstattung\s+anfordern|sofort[uü]berweisung\s+erforderlich)\b', caseSensitive: false),
];

/// Classic unsolicited bulk spam phrases (EN & DE).
final _spamPhrasePatterns = [
  RegExp(r'\b(you\s+have\s+won|congratulations!?\s+you\s+(are\s+a\s+)?winner|claim\s+your\s+(prize|reward|free\s+gift)|lottery\s+winner)\b', caseSensitive: false),
  RegExp(r'\b(sie\s+haben\s+gewonnen|herzlichen\s+gl[uü]ckwunsch.*gewinn|jetzt\s+gewinn\s+abholen)\b', caseSensitive: false),
  RegExp(r'\b(100%\s+free|act\s+now|limited\s+time\s+offer|no\s+obligation|risk[- ]?free\s+trial|earn\s+\$?\d+.*per\s+(day|week)|work\s+from\s+home\s+and\s+earn)\b', caseSensitive: false),
  RegExp(r'\b(double\s+your\s+(bitcoin|crypto|btc|money)|guaranteed\s+returns|passive\s+income\s+opportunity|forex\s+signals)\b', caseSensitive: false),
  RegExp(r'\b(viagra|cialis|cheap\s+meds|online\s+pharmacy|lose\s+\d+\s*(lbs|kg)\s+in\s+\d+\s+days|miracle\s+cure)\b', caseSensitive: false),
  RegExp(r'\b(online\s+casino|free\s+spins|jackpot\s+bonus|hot\s+singles\s+in\s+your\s+area|meet\s+local\s+singles)\b', caseSensitive: false),
  RegExp(r'\b(rank\s+#?1\s+on\s+google|seo\s+services|buy\s+backlinks|boost\s+your\s+website\s+traffic)\b', caseSensitive: false),
];

/// Analyzes subject, plain-text body, and attachment metadata.
List<SpamSignal> analyzeContent({
  required String subject,
  required String plainText,
  required List<Map<String, dynamic>> attachments,
}) {
  final signals = <SpamSignal>[];
  final bodySlice = plainText.length > _maxBodyChars ? plainText.substring(0, _maxBodyChars) : plainText;
  final combinedRaw = '$subject\n$bodySlice';
  final combined = normalizeForSpoofCheck(combinedRaw);

  // --- 1. Attachment risk inspection ---
  var addedBidi = false, addedDouble = false, addedDanger = false, addedSmuggle = false;
  for (final att in attachments) {
    final rawName = asText(att['filename']);
    if (rawName.isEmpty) continue;

    // Bidi / RTL-override filename spoofing (e.g. `invoice\u202Efdp.exe`)
    if (!addedBidi && bidiOverridePattern.hasMatch(rawName)) {
      addedBidi = true;
      signals.add(SpamSignal(
        code: 'attachment_bidi_spoof',
        category: SignalCategory.attachment,
        phishingPoints: 80,
        spamPoints: 40,
        detail: stripInvisibleAndBidi(rawName),
        authoritative: true,
      ));
      continue;
    }

    // Strip invisible chars and trailing dots/spaces (Windows/MIME obfuscation trick)
    final cleaned = stripInvisibleAndBidi(rawName).trim().replaceAll(RegExp(r'[.\s]+$'), '');
    final lower = cleaned.toLowerCase();
    final parts = lower.split('.').where((p) => p.isNotEmpty).toList();
    if (parts.length < 2) continue;

    final ext = parts.last;
    final prevExt = parts.length >= 3 ? parts[parts.length - 2] : '';

    if (!addedDouble &&
        _decoyOuterExtensions.contains(prevExt) &&
        (_highRiskExtensions.contains(ext) || _smugglingExtensions.contains(ext))) {
      addedDouble = true;
      signals.add(SpamSignal(
        code: 'attachment_double_extension',
        category: SignalCategory.attachment,
        phishingPoints: 75,
        spamPoints: 45,
        detail: cleaned,
        authoritative: true,
      ));
      continue;
    }

    if (!addedDanger && _highRiskExtensions.contains(ext)) {
      addedDanger = true;
      signals.add(SpamSignal(
        code: 'attachment_dangerous',
        category: SignalCategory.attachment,
        phishingPoints: 45,
        spamPoints: 30,
        detail: cleaned,
      ));
    } else if (!addedSmuggle && _smugglingExtensions.contains(ext)) {
      addedSmuggle = true;
      signals.add(SpamSignal(
        code: 'attachment_html_smuggling',
        category: SignalCategory.attachment,
        phishingPoints: 30,
        spamPoints: 20,
        detail: cleaned,
      ));
    }
  }

  // --- 2. Multilingual phishing social engineering cues ---
  var phishHits = 0;
  for (final re in _phishingLurePatterns) {
    if (re.hasMatch(combined)) phishHits++;
  }
  if (phishHits > 0) {
    // Kept deliberately below warn/move threshold by itself (max 35) so genuine security alerts
    // with valid auth & clean links are never flagged.
    signals.add(SpamSignal(
      code: 'content_phishing_lure',
      category: SignalCategory.content,
      phishingPoints: phishHits >= 2 ? 35 : 22,
      spamPoints: 10,
    ));
  }

  var finHits = 0;
  for (final re in _financialLurePatterns) {
    if (re.hasMatch(combined)) finHits++;
  }
  if (finHits > 0) {
    signals.add(SpamSignal(
      code: 'content_financial_lure',
      category: SignalCategory.content,
      phishingPoints: finHits >= 2 ? 30 : 18,
      spamPoints: 12,
    ));
  }

  // --- 3. Classic spam phrases ---
  var spamHits = 0;
  for (final re in _spamPhrasePatterns) {
    if (re.hasMatch(combined)) spamHits++;
  }
  if (spamHits > 0) {
    signals.add(SpamSignal(
      code: 'content_spam_phrases',
      category: SignalCategory.content,
      spamPoints: spamHits >= 3 ? 50 : (spamHits == 2 ? 35 : 22),
      phishingPoints: 5,
    ));
  }

  // --- 4. Hidden zero-width obfuscation in predominantly Latin text ---
  // Skip texts containing Arabic/Hebrew/Indic scripts where ZWJ/ZWNJ are legitimate shaping characters.
  final hasComplexScript = RegExp(r'[\u0600-\u06FF\u0590-\u05FF\u0900-\u0D7F]').hasMatch(combinedRaw);
  if (!hasComplexScript) {
    final zeroWidthCount = RegExp(r'[\u200B\u200C\u200D\uFEFF\u00AD]').allMatches(combinedRaw).length;
    if (zeroWidthCount >= 8) {
      signals.add(const SpamSignal(
        code: 'content_hidden_obfuscation',
        category: SignalCategory.content,
        spamPoints: 35,
        phishingPoints: 25,
      ));
    }
  }

  // --- 5. Shouting subject (ALL CAPS + exclamation / currency flood) ---
  final letters = RegExp(r'[A-Za-zÄÖÜäöüß]').allMatches(subject).length;
  final upper = RegExp(r'[A-ZÄÖÜ]').allMatches(subject).length;
  final exclamations = '!'.allMatches(subject).length;
  if ((letters >= 14 && upper / letters >= 0.85) || exclamations >= 3) {
    signals.add(const SpamSignal(
      code: 'content_shouting',
      category: SignalCategory.content,
      spamPoints: 18,
    ));
  }

  return signals;
}
