/// Orchestrates Maprisma Mail's local automatic spam and phishing filter:
/// combines allowlist/blocklist rules, header/auth analysis, link heuristics,
/// content/attachment checks, and adaptive local Naive Bayes classification.
library;

import 'dart:math';

import '../api.dart';
import '../models.dart';
import '../notifier.dart';
import 'bayes_classifier.dart';
import 'content_analyzer.dart';
import 'header_analyzer.dart';
import 'link_analyzer.dart';
import 'spam_models.dart';
import 'spam_store.dart';

final class SpamFilterService extends Notifier {
  SpamFilterService({
    required this.store,
    required SpamConfig Function() readConfig,
  }) : _readConfig = readConfig;

  final SpamStore store;
  final SpamConfig Function() _readConfig;
  SpamConfig? _cachedConfig;

  SpamConfig get config => _cachedConfig ??= _readConfig();

  /// Refreshes the cached [SpamConfig] after settings change and notifies listeners.
  void reloadConfig() {
    _cachedConfig = _readConfig();
    notify();
  }
  SpamStats get stats => store.stats;
  List<String> get trustedSenders => store.trustedSenders.toList()..sort();
  List<String> get blockedSenders => store.blockedSenders.toList()..sort();
  int get learnedSpamCount => store.bayes.spamDocs;
  int get learnedHamCount => store.bayes.hamDocs;
  bool get bayesReady => store.bayes.ready;

  bool isScanned(String accountId, String messageId) => store.isScanned(accountId, messageId);
  SpamVerdict? verdictFor(String accountId, String messageId) => store.verdictFor(accountId, messageId);

  /// Evaluates a message (pure classification + optional state recording).
  ///
  /// [view] is the full `reader.open` result (optional; when absent, evaluates from [summary] alone).
  /// Note: never exempts based on `From == ownAddress` because `From:` is trivially spoofable;
  /// only exempts actual sent/draft messages (`summary.isSent || summary.isDraft`).
  SpamVerdict evaluate({
    required String accountId,
    required Summary summary,
    Map<String, dynamic>? view,
    SpamConfig? overrideConfig,
    bool record = true,
    bool countStats = true,
  }) {
    final cfg = overrideConfig ?? config;
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    // 1. Sent and draft messages are never classified as incoming threats.
    if (summary.isSent || summary.isDraft) {
      final clean = SpamVerdict(accountId: accountId, messageId: summary.id, level: ThreatLevel.clean, senderEmail: summary.from.email, scannedAtMs: nowMs);
      if (record) _record(clean, countStats: false);
      return clean;
    }

    // 2. Run header/auth analysis BEFORE allowlist so spoofed `From:` with failed authentication
    //    cannot bypass protection by impersonating a trusted sender.
    final headers = extractHeaders(view);
    final headerResult = analyzeHeaders(
      summary: summary,
      headers: headers,
      trustServerHeaders: cfg.trustServerHeaders,
    );
    final authFailed = headerResult.context.dmarcFailed ||
        (headerResult.context.spfFailed && !headerResult.context.dkimPassed && headerResult.signals.any((s) => s.code == 'auth_spf_dkim_fail'));

    // 3. Trusted sender / domain allowlist wins when authentication did not explicitly fail.
    if (!authFailed && matchesSenderRules(summary.from.email, store.trustedSenders)) {
      final trusted = SpamVerdict(
        accountId: accountId,
        messageId: summary.id,
        level: ThreatLevel.clean,
        senderEmail: summary.from.email,
        trustedOverride: true,
        scannedAtMs: nowMs,
      );
      if (record) _record(trusted, countStats: countStats);
      return trusted;
    }

    // 4. Blocked sender / domain blocklist always quarantines.
    if (matchesSenderRules(summary.from.email, store.blockedSenders)) {
      final blocked = SpamVerdict(
        accountId: accountId,
        messageId: summary.id,
        level: ThreatLevel.spam,
        senderEmail: summary.from.email,
        spamScore: 100,
        signals: [
          SpamSignal(
            code: 'sender_blocked',
            category: SignalCategory.listRule,
            spamPoints: 100,
            detail: summary.from.email,
            authoritative: true,
          ),
        ],
        blockedOverride: true,
        shouldAutoMove: cfg.spamAction == SpamAction.move,
        scannedAtMs: nowMs,
      );
      if (record) _record(blocked, countStats: countStats);
      return blocked;
    }

    // 5. Run remaining independent signal analyzers.
    final plainText = _extractPlainText(summary, view);
    final doc = _extractDoc(view);
    final attachments = _extractAttachments(view);

    final linkResult = analyzeLinks(
      document: doc,
      plainText: plainText,
      fromOrgDomain: headerResult.context.fromOrgDomain,
    );

    final contentSignals = analyzeContent(
      subject: summary.subject,
      plainText: plainText,
      attachments: attachments,
    );

    final signals = <SpamSignal>[
      ...headerResult.signals,
      ...linkResult.signals,
      ...contentSignals,
    ];

    // 6. Optional local adaptive Robinson-Fisher Naive Bayes (warn-only helper, never sole auto-move trigger).
    if (cfg.autoLearn && store.bayes.ready) {
      final features = BayesClassifier.tokenize(
        subject: summary.subject,
        fromDomain: headerResult.context.fromDomain,
        replyToDomain: headerResult.context.replyToDomain,
        linkDomains: linkResult.linkDomains,
        body: plainText,
      );
      final prob = store.bayes.score(features);
      if (prob != null && prob >= 0.85) {
        final pts = prob >= 0.95 ? 45 : 30;
        signals.add(SpamSignal(
          code: 'bayes_spam',
          category: SignalCategory.bayes,
          spamPoints: pts,
          detail: '${(prob * 100).round()}%',
        ));
      }
    }

    // 7. Combine scores with category caps so soft text heuristics cannot stack into a false positive alone.
    int capFor(SignalCategory c) => switch (c) {
          SignalCategory.content => 45,
          SignalCategory.bayes => 45,
          _ => 100,
        };
    final spamByCat = <SignalCategory, int>{};
    final phishByCat = <SignalCategory, int>{};
    for (final s in signals) {
      final cap = capFor(s.category);
      spamByCat[s.category] = min(cap, (spamByCat[s.category] ?? 0) + s.spamPoints);
      phishByCat[s.category] = min(cap, (phishByCat[s.category] ?? 0) + s.phishingPoints);
    }

    var spamScore = spamByCat.values.fold<int>(0, (a, b) => a + b).clamp(0, 100);
    var phishingScore = phishByCat.values.fold<int>(0, (a, b) => a + b).clamp(0, 100);

    // Legitimate authenticated mail (DMARC pass) gets a modest cushion against soft heuristic FPs,
    // unless an authoritative link/attachment/server-phishing trigger fired.
    final hasAuthoritative = signals.any((s) => s.authoritative);
    if (headerResult.context.dmarcPassed && !hasAuthoritative) {
      phishingScore = max(0, phishingScore - 15);
      spamScore = max(0, spamScore - 10);
    }

    // Sort signals by highest impact first for concise UI display.
    signals.sort((a, b) => b.maxPoints.compareTo(a.maxPoints));

    final warnThreshold = cfg.sensitivity.warnThreshold;
    final moveThreshold = cfg.sensitivity.moveThreshold;

    ThreatLevel level = ThreatLevel.clean;
    if (phishingScore >= warnThreshold && phishingScore >= spamScore) {
      level = ThreatLevel.phishing;
    } else if (spamScore >= warnThreshold) {
      level = ThreatLevel.spam;
    } else if (phishingScore >= warnThreshold) {
      level = ThreatLevel.phishing;
    }

    // Multi-class safety gate for automatic quarantine:
    // Require either an authoritative high-confidence signal OR >= 2 independent non-Bayes signal classes
    // meeting the move threshold, AND user setting configured to move for that threat level.
    final topScore = max(spamScore, phishingScore);
    final nonBayesCategories = {
      for (final s in signals)
        if (s.category != SignalCategory.bayes && s.maxPoints >= 15) s.category,
    };
    final gatePassed = hasAuthoritative || nonBayesCategories.length >= 2;
    final wantsMove = level.isThreat && cfg.actionFor(level) == SpamAction.move;
    final shouldAutoMove = wantsMove && topScore >= moveThreshold && gatePassed;

    final verdict = SpamVerdict(
      accountId: accountId,
      messageId: summary.id,
      level: level,
      senderEmail: summary.from.email,
      spamScore: spamScore,
      phishingScore: phishingScore,
      signals: signals,
      shouldAutoMove: shouldAutoMove,
      scannedAtMs: nowMs,
    );

    if (record) _record(verdict, countStats: countStats);
    return verdict;
  }

  void _record(SpamVerdict verdict, {required bool countStats}) {
    store.markScanned(verdict.accountId, verdict.messageId);
    if (verdict.level.isThreat || verdict.trustedOverride) {
      store.putVerdict(verdict);
    }
    if (countStats) {
      store.recordStats(verdict: verdict);
    }
    notify();
  }

  /// Marks a cached verdict as having been automatically moved to Spam.
  void markAutoMoved(String accountId, String messageId) {
    final existing = store.verdictFor(accountId, messageId);
    if (existing != null) {
      store.putVerdict(existing.copyWith(autoMoved: true));
    }
    store.incrementAutoMoved();
    store.saveNow(force: true);
    notify();
  }

  /// Evaluates a single clicked URL against phishing heuristics and the open message's verdict.
  LinkInspection inspectLink(String url, {String anchorText = '', SpamVerdict? verdict}) =>
      inspectSingleLink(url, anchorText: anchorText, verdict: verdict);

  // --- User feedback & rule management ---------------------------------------------------------

  /// Trains adaptive Bayes on an explicit user "Report spam" action (never called for auto-moves).
  void trainSpam({required String accountId, required Summary summary, Map<String, dynamic>? view}) {
    if (summary.isSent || summary.isDraft) return;
    if (config.autoLearn) {
      final features = _featuresFor(summary, view);
      store.bayes.train(features, isSpam: true);
      store.markDirty();
    }
    store.markScanned(accountId, summary.id);
    store.saveNow(force: true);
    notify();
  }

  /// Trains adaptive Bayes on an explicit user "Not spam" action and clears the threat warning.
  void trainHam({required String accountId, required Summary summary, Map<String, dynamic>? view, bool trustSenderToo = false}) {
    if (!summary.isSent && !summary.isDraft && config.autoLearn) {
      final features = _featuresFor(summary, view);
      store.bayes.train(features, isSpam: false);
      store.markDirty();
    }
    if (trustSenderToo && summary.from.email.isNotEmpty) {
      store.addTrusted(summary.from.email);
    }
    final existing = store.verdictFor(accountId, summary.id);
    if (existing != null) {
      store.putVerdict(existing.copyWith(level: ThreatLevel.clean, userDismissed: true, shouldAutoMove: false));
    } else {
      store.putVerdict(SpamVerdict(
        accountId: accountId,
        messageId: summary.id,
        level: ThreatLevel.clean,
        userDismissed: true,
        scannedAtMs: DateTime.now().millisecondsSinceEpoch,
      ));
    }
    store.markScanned(accountId, summary.id);
    store.saveNow();
    notify();
  }

  void dismissWarning(String accountId, String messageId) {
    final existing = store.verdictFor(accountId, messageId);
    if (existing == null) return;
    store.putVerdict(existing.copyWith(userDismissed: true));
    notify();
  }

  bool addTrustedSender(String raw) {
    final ok = store.addTrusted(raw);
    if (ok) {
      // Clear cached threat verdicts for matching senders so badges/banners disappear immediately.
      final entry = normalizeRuleEntry(raw);
      store.verdicts.removeWhere((_, v) {
        if (!v.isThreat) return false;
        if (v.senderEmail.isNotEmpty && matchesSenderRules(v.senderEmail, [entry])) return true;
        return v.signals.any((s) => s.code == 'sender_blocked' && matchesSenderRules(s.detail, [entry]));
      });
      store.saveNow(force: true);
      notify();
    }
    return ok;
  }

  /// Records an immediate blocked-sender verdict (e.g. when user clicks "Block sender" in warn mode).
  void markBlockedMessage({required String accountId, required String messageId, required String senderEmail}) {
    store.putVerdict(SpamVerdict(
      accountId: accountId,
      messageId: messageId,
      level: ThreatLevel.spam,
      senderEmail: senderEmail,
      spamScore: 100,
      signals: [
        SpamSignal(
          code: 'sender_blocked',
          category: SignalCategory.listRule,
          spamPoints: 100,
          detail: senderEmail,
          authoritative: true,
        ),
      ],
      blockedOverride: true,
      shouldAutoMove: config.spamAction == SpamAction.move,
      scannedAtMs: DateTime.now().millisecondsSinceEpoch,
    ));
    store.saveNow(force: true);
    notify();
  }

  void clearAccount(String accountId) {
    store.clearVerdictsFor(accountId);
    store.saveNow(force: true);
    notify();
  }

  bool removeTrustedSender(String entry) {
    final ok = store.removeTrusted(entry);
    if (ok) {
      store.saveNow();
      notify();
    }
    return ok;
  }

  bool addBlockedSender(String raw) {
    final ok = store.addBlocked(raw);
    if (ok) {
      store.saveNow();
      notify();
    }
    return ok;
  }

  bool removeBlockedSender(String entry) {
    final ok = store.removeBlocked(entry);
    if (ok) {
      store.saveNow();
      notify();
    }
    return ok;
  }

  void resetLearned() {
    store.resetLearned();
    store.saveNow();
    notify();
  }

  void clearScanCache() {
    store.clearScanCache();
    store.saveNow();
    notify();
  }

  void flush() => store.saveNow();

  @override
  void dispose() {
    store.dispose();
    super.dispose();
  }

  // --- Helpers ---------------------------------------------------------------------------------

  static String _extractPlainText(Summary summary, Map<String, dynamic>? view) {
    if (view != null) {
      final text = asText(asMap(asMap(view['nativeContent'])['body'])['text']);
      if (text.isNotEmpty) return text;
    }
    return summary.snippet;
  }

  static DocNode? _extractDoc(Map<String, dynamic>? view) {
    if (view == null) return null;
    final render = asMap(view['nativeRender']);
    final rawDoc = render['document'] ?? asMap(render['reader'])['document'];
    if (rawDoc is Map) return DocNode(Map<String, dynamic>.from(rawDoc));
    return null;
  }

  static List<Map<String, dynamic>> _extractAttachments(Map<String, dynamic>? view) {
    if (view == null) return const [];
    return [for (final a in asList(asMap(view['nativeContent'])['attachments'])) asMap(a)];
  }

  static Set<String> _featuresFor(Summary summary, Map<String, dynamic>? view) {
    final plainText = _extractPlainText(summary, view);
    final doc = _extractDoc(view);
    final links = analyzeLinks(document: doc, plainText: plainText);
    return BayesClassifier.tokenize(
      subject: summary.subject,
      fromDomain: extractEmailDomain(summary.from.email),
      replyToDomain: extractEmailDomain(summary.replyTo.email),
      linkDomains: links.linkDomains,
      body: plainText,
    );
  }
}
