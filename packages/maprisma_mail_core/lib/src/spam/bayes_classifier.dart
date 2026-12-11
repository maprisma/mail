/// Local adaptive Robinson-Fisher Naive Bayes spam classifier.
///
/// Pure Dart, zero external dependencies, persisted in `~/.local/state/maprisma-mail/spam-filter.json`.
/// Safeguards:
/// - Cold-start gate: makes no prediction until at least [minTrainDocs] spam AND ham messages have
///   been explicitly trained by the user (never trained on auto-moved mail).
/// - Smart tokenization: strips URLs/hex/UUIDs/numbers so vocabulary never explodes.
/// - Bounded vocabulary ([maxTokens]): prunes lowest-frequency tokens when full.
/// - Warn-only design: downstream scoring caps Bayes so it assists classification and warnings
///   without being the sole trigger for automatic quarantine.
library;

import 'dart:math';

import '../api.dart';
import 'spam_models.dart';

const _stopwords = {
  // English
  'the', 'and', 'for', 'that', 'this', 'with', 'you', 'your', 'from', 'have', 'are', 'was',
  'were', 'not', 'but', 'all', 'can', 'will', 'just', 'has', 'had', 'our', 'out', 'about',
  'who', 'get', 'which', 'when', 'make', 'like', 'time', 'know', 'take', 'into',
  'year', 'some', 'could', 'them', 'see', 'other', 'than', 'then', 'now', 'look', 'only',
  'come', 'its', 'over', 'also', 'back', 'after', 'use', 'two', 'how', 'work', 'well',
  'way', 'even', 'new', 'want', 'because', 'any', 'these', 'give', 'day', 'most', 'very',
  'been', 'more', 'there', 'their', 'what', 'would', 'they', 'here', 'hello', 'dear',
  // German
  'der', 'die', 'das', 'und', 'ist', 'ein', 'eine', 'einen', 'einem', 'einer', 'mit', 'von',
  'auf', 'für', 'fuer', 'nicht', 'sich', 'den', 'dem', 'des', 'auch', 'als', 'bei', 'aus',
  'wie', 'oder', 'aber', 'noch', 'nach', 'über', 'uber', 'sind', 'wird', 'haben', 'hat',
  'war', 'wir', 'ihr', 'ihre', 'ihren', 'sie', 'uns', 'kann', 'mehr', 'sehr', 'bitte', 'hallo',
  'vielen', 'dank', 'grüße', 'gruesse', 'freundlichen',
};

final class BayesClassifier {
  BayesClassifier({
    this.spamDocs = 0,
    this.hamDocs = 0,
    Map<String, List<int>>? tokens,
  }) : tokens = tokens ?? <String, List<int>>{};

  factory BayesClassifier.fromJson(Map<String, dynamic> m) {
    final rawTokens = asMap(m['tokens']);
    final parsed = <String, List<int>>{};
    for (final e in rawTokens.entries) {
      final list = asList(e.value);
      if (list.length >= 2 && list[0] is int && list[1] is int) {
        final s = (list[0] as int).clamp(0, 1 << 24);
        final h = (list[1] as int).clamp(0, 1 << 24);
        if (s > 0 || h > 0) parsed[e.key] = [s, h];
      }
    }
    return BayesClassifier(
      spamDocs: m['spamDocs'] is int ? (m['spamDocs'] as int).clamp(0, 1 << 24) : 0,
      hamDocs: m['hamDocs'] is int ? (m['hamDocs'] as int).clamp(0, 1 << 24) : 0,
      tokens: parsed,
    );
  }

  /// Minimum explicit spam AND ham trainings required before emitting a probability.
  static const minTrainDocs = 5;

  /// Upper bound on stored vocabulary size to keep state compact and fast.
  static const maxTokens = 4000;

  /// Robinson smoothing parameters (s = strength of prior, x = neutral prior probability).
  static const double _s = 0.5;
  static const double _x = 0.5;

  int spamDocs;
  int hamDocs;

  /// token -> `[spamCount, hamCount]`.
  final Map<String, List<int>> tokens;

  bool get ready => spamDocs >= minTrainDocs && hamDocs >= minTrainDocs;
  int get totalTrained => spamDocs + hamDocs;

  /// Extracts bounded, normalized feature tokens (prefixed header/domain tokens + body words).
  static Set<String> tokenize({
    required String subject,
    required String fromDomain,
    String replyToDomain = '',
    Iterable<String> linkDomains = const [],
    String body = '',
  }) {
    final out = <String>{};

    void addDomain(String prefix, String domain) {
      final d = extractOrgDomain(domain);
      if (d.isNotEmpty) out.add('$prefix$d');
    }

    addDomain('from:', fromDomain);
    if (replyToDomain.isNotEmpty) addDomain('rto:', replyToDomain);
    for (final d in linkDomains.take(12)) {
      addDomain('url:', d);
    }

    void extractWords(String text, String prefix, int cap) {
      if (text.isEmpty) return;
      final slice = text.length > 16384 ? text.substring(0, 16384) : text;
      // Strip URLs, emails, hex hashes, and UUIDs before word splitting so vocab stays clean.
      final cleaned = normalizeForSpoofCheck(slice)
          .replaceAll(RegExp(r'https?://\S+'), ' ')
          .replaceAll(RegExp(r'\S+@\S+'), ' ')
          .replaceAll(RegExp(r'\b[0-9a-f]{8,}\b'), ' ')
          .replaceAll(RegExp(r'\b\d+\b'), ' ');
      var added = 0;
      for (final m in RegExp(r'[a-zäöüß]{3,28}').allMatches(cleaned)) {
        if (added >= cap) break;
        final w = m.group(0)!;
        if (_stopwords.contains(w)) continue;
        if (out.add('$prefix$w')) added++;
      }
    }

    extractWords(subject, 'subj:', 30);
    extractWords(body, '', 120);
    return out;
  }

  /// Trains the model on one explicit user-labelled message (`isSpam: true` = spam, `false` = ham).
  void train(Set<String> features, {required bool isSpam}) {
    if (features.isEmpty) return;
    if (isSpam) {
      spamDocs++;
    } else {
      hamDocs++;
    }
    for (final tok in features) {
      final counts = tokens.putIfAbsent(tok, () => [0, 0]);
      if (isSpam) {
        counts[0]++;
      } else {
        counts[1]++;
      }
    }
    _pruneIfNeeded();
  }

  void _pruneIfNeeded() {
    if (tokens.length <= maxTokens) return;
    final entries = tokens.entries.toList()
      ..sort((a, b) => (a.value[0] + a.value[1]).compareTo(b.value[0] + b.value[1]));
    final toRemove = tokens.length - (maxTokens * 9 ~/ 10);
    for (var i = 0; i < toRemove && i < entries.length; i++) {
      tokens.remove(entries[i].key);
    }
  }

  /// Robinson-Fisher combined spam probability in `[0.0, 1.0]`, or `null` during cold start.
  double? score(Set<String> features) {
    if (!ready || features.isEmpty) return null;

    final probs = <double>[];
    for (final tok in features) {
      final counts = tokens[tok];
      if (counts == null) continue;
      final spamHits = counts[0];
      final hamHits = counts[1];
      final n = spamHits + hamHits;
      if (n == 0) continue;
      final b = (spamHits / max(1, spamDocs)).clamp(0.0, 1.0);
      final g = (hamHits / max(1, hamDocs)).clamp(0.0, 1.0);
      if (b + g == 0) continue;
      final p = b / (b + g);
      // Robinson Bayesian smoothing
      final f = ((_s * _x) + (n * p)) / (_s + n);
      if ((f - 0.5).abs() >= 0.1) probs.add(f.clamp(0.0001, 0.9999));
    }

    if (probs.isEmpty) return null;

    // Pick top 15 most extreme (informative) tokens by distance from 0.5
    probs.sort((a, b) => (b - 0.5).abs().compareTo((a - 0.5).abs()));
    final top = probs.length > 15 ? probs.sublist(0, 15) : probs;

    var sumLogP = 0.0;
    var sumLog1mP = 0.0;
    for (final f in top) {
      sumLogP += log(f);
      sumLog1mP += log(1.0 - f);
    }
    final df = 2 * top.length;
    final h = _invChi2(-2.0 * sumLogP, df);
    final s = _invChi2(-2.0 * sumLog1mP, df);
    return ((1.0 + h - s) / 2.0).clamp(0.0, 1.0);
  }

  /// Inverse chi-square survival function for even degrees of freedom `df = 2k`:
  /// `Q(chi2, 2k) = exp(-m) * sum_{i=0}^{k-1} m^i / i!`, where `m = chi2 / 2`.
  static double _invChi2(double chi2, int df) {
    final m = chi2 / 2.0;
    var term = exp(-m);
    var sum = term;
    final halfDf = df ~/ 2;
    for (var i = 1; i < halfDf; i++) {
      term *= m / i;
      sum += term;
    }
    return sum.clamp(0.0, 1.0);
  }

  void reset() {
    spamDocs = 0;
    hamDocs = 0;
    tokens.clear();
  }

  Map<String, Object?> toJson() => {
        'spamDocs': spamDocs,
        'hamDocs': hamDocs,
        'tokens': tokens,
      };
}
