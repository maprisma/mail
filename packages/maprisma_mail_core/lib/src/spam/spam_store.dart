/// Private persistent state for the spam and phishing filter (`~/.local/state/maprisma-mail/spam-filter.json`):
/// trusted/blocked senders and domains, per-account scanned message LRU, cached verdicts,
/// adaptive Bayesian model, and filter statistics.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import '../api.dart';
import 'bayes_classifier.dart';
import 'spam_models.dart';

final class SpamStore {
  SpamStore({this.file, this.debounce = const Duration(milliseconds: 400)}) {
    load();
  }

  /// Path to `spam-filter.json` (null: in-memory only, useful for pure unit tests).
  final String? file;
  final Duration debounce;

  static const _maxBytes = 512 * 1024;
  static const _maxScannedPerAccount = 1000;
  static const _maxVerdicts = 500;
  static const _maxRuleEntries = 500;
  static const _version = 1;

  final trustedSenders = <String>{};
  final blockedSenders = <String>{};

  /// accountId -> insertion-ordered scanned message IDs (oldest evicted first).
  final scannedIds = <String, Set<String>>{};

  /// `$accountId\u0000$messageId` -> cached [SpamVerdict] (insertion-ordered LRU).
  final verdicts = <String, SpamVerdict>{};

  BayesClassifier bayes = BayesClassifier();
  SpamStats stats = const SpamStats();

  Timer? _saveTimer;
  bool _dirty = false;

  static String verdictKey(String accountId, String messageId) => '$accountId\u0000$messageId';

  bool isScanned(String accountId, String messageId) => scannedIds[accountId]?.contains(messageId) == true;

  void markScanned(String accountId, String messageId) {
    final set = scannedIds.putIfAbsent(accountId, () => <String>{});
    set.remove(messageId);
    set.add(messageId);
    while (set.length > _maxScannedPerAccount) {
      set.remove(set.first);
    }
    _scheduleSave();
  }

  SpamVerdict? verdictFor(String accountId, String messageId) => verdicts[verdictKey(accountId, messageId)];

  void putVerdict(SpamVerdict verdict) {
    final k = verdictKey(verdict.accountId, verdict.messageId);
    verdicts.remove(k);
    verdicts[k] = verdict;
    while (verdicts.length > _maxVerdicts) {
      verdicts.remove(verdicts.keys.first);
    }
    _scheduleSave();
  }

  void clearVerdictsFor(String accountId) {
    verdicts.removeWhere((_, v) => v.accountId == accountId);
    scannedIds.remove(accountId);
    _scheduleSave();
  }

  void clearScanCache() {
    verdicts.clear();
    scannedIds.clear();
    _scheduleSave();
  }

  bool addTrusted(String raw) {
    final entry = normalizeRuleEntry(raw);
    if (entry.isEmpty || trustedSenders.length >= _maxRuleEntries) return false;
    blockedSenders.remove(entry);
    final added = trustedSenders.add(entry);
    if (added) _scheduleSave();
    return added;
  }

  bool removeTrusted(String entry) {
    final removed = trustedSenders.remove(entry);
    if (removed) _scheduleSave();
    return removed;
  }

  bool addBlocked(String raw) {
    final entry = normalizeRuleEntry(raw);
    if (entry.isEmpty || blockedSenders.length >= _maxRuleEntries) return false;
    trustedSenders.remove(entry);
    final added = blockedSenders.add(entry);
    if (added) _scheduleSave();
    return added;
  }

  bool removeBlocked(String entry) {
    final removed = blockedSenders.remove(entry);
    if (removed) _scheduleSave();
    return removed;
  }

  void resetLearned() {
    bayes.reset();
    verdicts.clear();
    scannedIds.clear();
    _scheduleSave();
  }

  void resetStats() {
    stats = const SpamStats();
    _scheduleSave();
  }

  void recordStats({required SpamVerdict verdict, bool moved = false}) {
    stats = stats.copyWith(
      scannedTotal: stats.scannedTotal + 1,
      spamCaught: stats.spamCaught + (verdict.level == ThreatLevel.spam ? 1 : 0),
      phishingCaught: stats.phishingCaught + (verdict.level == ThreatLevel.phishing ? 1 : 0),
      autoMoved: stats.autoMoved + (moved ? 1 : 0),
      lastScanAtMs: verdict.scannedAtMs,
    );
    _scheduleSave();
  }

  /// Loads state from [file]. On corruption, backs up the corrupt file beside it and starts clean.
  void load() {
    final path = file;
    if (path == null || path.isEmpty) return;
    final found = readOwnFile(path, maxBytes: _maxBytes);
    if (found.missing) return;
    final bytes = found.bytes;
    if (bytes == null) {
      _backupCorrupt(path);
      return;
    }
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) throw const FormatException('Root is not a JSON object');
      final m = Map<String, dynamic>.from(decoded);
      trustedSenders
        ..clear()
        ..addAll([for (final v in asList(m['trustedSenders'])) normalizeRuleEntry(asText(v))].where((e) => e.isNotEmpty).take(_maxRuleEntries));
      blockedSenders
        ..clear()
        ..addAll([for (final v in asList(m['blockedSenders'])) normalizeRuleEntry(asText(v))].where((e) => e.isNotEmpty).take(_maxRuleEntries));
      scannedIds.clear();
      for (final e in asMap(m['scannedIds']).entries) {
        final ids = <String>{};
        for (final id in asList(e.value)) {
          final s = asText(id);
          if (s.isNotEmpty) ids.add(s);
        }
        while (ids.length > _maxScannedPerAccount) {
          ids.remove(ids.first);
        }
        if (ids.isNotEmpty) scannedIds[e.key] = ids;
      }
      verdicts.clear();
      for (final v in asList(m['verdicts'])) {
        if (v is Map) {
          final parsed = SpamVerdict.fromJson(asMap(v));
          if (parsed.accountId.isNotEmpty && parsed.messageId.isNotEmpty) {
            verdicts[verdictKey(parsed.accountId, parsed.messageId)] = parsed;
          }
        }
      }
      while (verdicts.length > _maxVerdicts) {
        verdicts.remove(verdicts.keys.first);
      }
      bayes = BayesClassifier.fromJson(asMap(m['bayes']));
      stats = SpamStats.fromJson(asMap(m['stats']));
    } on Object {
      _backupCorrupt(path);
    }
  }

  static void _backupCorrupt(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) {
        f.renameSync('$path.corrupt-${DateTime.now().millisecondsSinceEpoch}');
      }
    } on Object {
      // best effort only
    }
  }

  void _scheduleSave() {
    if (file == null || file!.isEmpty) return;
    _dirty = true;
    if (debounce == Duration.zero) {
      saveNow();
      return;
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(debounce, saveNow);
  }

  void markDirty() => _scheduleSave();

  void incrementAutoMoved() {
    stats = stats.copyWith(autoMoved: stats.autoMoved + 1);
    _scheduleSave();
  }

  /// Writes state atomically to [file] right now (0700 folder, 0600 file).
  void saveNow({bool force = false}) {
    _saveTimer?.cancel();
    _saveTimer = null;
    final path = file;
    if (path == null || path.isEmpty || (!force && !_dirty)) return;
    _dirty = false;
    List<int> encodePayload() => utf8.encode('${jsonEncode(<String, Object?>{
          'version': _version,
          'trustedSenders': trustedSenders.toList()..sort(),
          'blockedSenders': blockedSenders.toList()..sort(),
          'scannedIds': {for (final e in scannedIds.entries) e.key: e.value.toList()},
          'verdicts': [for (final v in verdicts.values) v.toJson()],
          'bayes': bayes.toJson(),
          'stats': stats.toJson(),
        })}\n');
    try {
      var bytes = encodePayload();
      // Progressive eviction if file approaches _maxBytes so user allow/block rules always persist.
      if (bytes.length > _maxBytes && verdicts.isNotEmpty) {
        verdicts.clear();
        bytes = encodePayload();
      }
      if (bytes.length > _maxBytes) {
        for (final ids in scannedIds.values) {
          while (ids.length > 200) {
            ids.remove(ids.first);
          }
        }
        bytes = encodePayload();
      }
      if (bytes.length > _maxBytes && bayes.tokens.length > 500) {
        final sorted = bayes.tokens.entries.toList()
          ..sort((a, b) => (a.value[0] + a.value[1]).compareTo(b.value[0] + b.value[1]));
        for (var i = 0; i < sorted.length ~/ 2; i++) {
          bayes.tokens.remove(sorted[i].key);
        }
        bytes = encodePayload();
      }
      if (bytes.length > _maxBytes) return;
      final folder = PrivateFolder.open(p.dirname(path));
      try {
        folder.replace(p.basename(path), bytes);
      } finally {
        folder.close();
      }
    } on Object {
      // never crash mail flows on a non-fatal state write error
    }
  }

  void dispose() {
    saveNow();
  }
}
