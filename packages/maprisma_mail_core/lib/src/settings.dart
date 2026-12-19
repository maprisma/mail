/// Maprisma Mail's own settings (`~/.config/maprisma-mail/settings.json`): written atomically,
/// unknown keys kept, broken values fall back to their defaults — except the per-account AI
/// switch ([SettingsStore.aiAccountSetting]): a file that exists but cannot be read, or an
/// `ai_accounts` that is not valid, turns AI off for every account until it reads cleanly.
library;

import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:maprisma_core_kit/skin.dart' show followSkin, normalizeAppSkin, perAppSkins;
import 'package:path/path.dart' as p;

import 'attachment_apps.dart';

const settingDefaults = <String, Object?>{
  'language': 'auto',
  'corners': 'desktop',
  'skin': followSkin,
  'screenshot_key': true,
  'reader_mode': 'reading',
  'message_grouping': 'none',
  'undo_seconds': 10,
  'check_seconds': 120,
  // The close button hides the window; the backend keeps checking, the bar icon shows new mail.
  'keep_running': true,
  'ai_accounts': <String, Object?>{},
  'ai_tone': 'mine',
  'ai_debug_log': false,
  'spam_filter_enabled': true,
  'spam_sensitivity': 'medium',
  'spam_action': 'move',
  'phishing_action': 'move',
  'spam_trust_server_headers': true,
  'spam_auto_learn': true,
  'spam_link_warning': true,
  'spam_accounts': <String, Object?>{},
  'attachment_apps': <String, Object?>{},
};

/// [SettingsStore.aiAccountSetting] for a settings file that cannot be read.
const aiSettingsUnreadable = 'unreadable';

final class SettingsStore {
  SettingsStore(this.file);
  final String file;

  /// All settings, defaults filled in for missing or broken values.
  Map<String, dynamic> read() {
    final raw = _raw();
    final out = <String, dynamic>{...raw};
    settingDefaults.forEach((key, fallback) {
      final v = raw[key];
      out[key] = valid(key, v) ? v : fallback;
    });
    if (raw['skin'] is String) out['skin'] = normalizeAppSkin(raw['skin'] as String);
    if (out['corners'] == 'windows') out['corners'] = 'desktop';
    return out;
  }

  static bool valid(String key, Object? v) => switch (key) {
        'language' => v is String && const {'auto', 'en', 'de', 'fr', 'es', 'it', 'pt', 'nl', 'pl'}.contains(v),
        'corners' => v is String && const {'desktop', 'windows', 'slight', 'rounded', 'square'}.contains(v),
        'skin' => v is String && perAppSkins.contains(v),
        'screenshot_key' => v is bool,
        'reader_mode' => v is String && const {'reading', 'original', 'plain'}.contains(v),
        'message_grouping' => v is String && const {'none', 'sender', 'subject'}.contains(v),
        'undo_seconds' => v is int && v >= 0 && v <= 60,
        'check_seconds' => v is int && v >= 30 && v <= 3600,
        'keep_running' => v is bool,
        'window_size' => v is List && v.length == 2 && v.every((x) => x is int && x > 0 && x <= 20000),
        // Hyprland: the window's place [x, y] (layout pixels, may be negative), saved when it moved.
        'window_position' => v is List && v.length == 2 && v.every((x) => x is int && x.abs() <= 100000),
        // Per account: 'off' | 'approved' (only helpers approved in Settings › AI) | 'helper'
        // (missing = helper); 'local' of 0.10.2 reads as 'approved' (its approvals start empty).
        'ai_accounts' => v is Map && v.length <= 200 && v.entries.every((e) => e.key is String && const {'off', 'local', 'approved', 'helper'}.contains(e.value)),
        'ai_tone' => v is String && const {'mine', 'direct', 'warm', 'formal'}.contains(v),
        'ai_debug_log' => v is bool,
        'spam_filter_enabled' => v is bool,
        'spam_sensitivity' => v is String && const {'low', 'medium', 'high'}.contains(v),
        'spam_action' => v is String && const {'move', 'warn'}.contains(v),
        'phishing_action' => v is String && const {'move', 'warn'}.contains(v),
        'spam_trust_server_headers' => v is bool,
        'spam_auto_learn' => v is bool,
        'spam_link_warning' => v is bool,
        'spam_accounts' => v is Map && v.length <= 200 && v.entries.every((e) => e.key is String && e.value is bool),
        'attachment_apps' => validAttachmentAppsMap(v),
        // The last Microsoft Application (client) ID (a public client: not a secret).
        'microsoft_client_id' => v is String && (v.isEmpty || RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$').hasMatch(v)),
        _ => true,
      };

  /// The account's AI switch: 'off' | 'approved' | 'helper' (no entry = 'helper'), or
  /// [aiSettingsUnreadable] when the file exists but cannot be read (too large, not JSON, not an
  /// object, a link, unreadable) or its `ai_accounts` is not valid: no AI for any account then
  /// (fail closed), never the default.
  String aiAccountSetting(String accountId) {
    final raw = _rawOrNull();
    if (raw == null) return aiSettingsUnreadable;
    if (!raw.containsKey('ai_accounts')) return 'helper';
    final v = raw['ai_accounts'];
    if (!valid('ai_accounts', v)) return aiSettingsUnreadable;
    final mode = (v as Map)[accountId] ?? 'helper';
    return mode == 'local' ? 'approved' : '$mode';
  }

  static const _maxBytes = 256 * 1024;

  static Map<String, dynamic>? _decode(List<int>? bytes) {
    if (bytes == null) return null;
    try {
      final v = jsonDecode(utf8.decode(bytes));
      return v is Map ? Map<String, dynamic>.from(v) : null;
    } on FormatException {
      return null;
    }
  }

  /// The raw file: {} when it does not exist, null when it exists but cannot be read.
  Map<String, dynamic>? _rawOrNull() {
    final found = readOwnFile(file, maxBytes: _maxBytes);
    return found.missing ? {} : _decode(found.bytes);
  }

  Map<String, dynamic> _raw() => _rawOrNull() ?? {};

  /// Sets [key] (refusing a value that is not valid for it) and writes the file.
  /// Saving `'follow'` for `'skin'` removes the key from disk so the default stays clean.
  /// Refuses to overwrite an existing file that cannot be read (so a corrupt or refused file
  /// stays fail-closed instead of being reset to defaults).
  void set(String key, Object? value) {
    final removeSkin = key == 'skin' && (value == null || value == followSkin);
    if (!removeSkin && !valid(key, value)) throw ArgumentError.value(value, key);
    final dir = p.dirname(file);
    final name = p.basename(file);
    final folder = PrivateFolder.open(dir);
    try {
      final found = folder.readOwn(name, maxBytes: _maxBytes);
      final existing = found.missing ? <String, dynamic>{} : _decode(found.bytes);
      if (existing == null) throw FileSystemException('Settings file cannot be read', file);
      final next = <String, dynamic>{...existing};
      if (removeSkin) {
        next.remove('skin');
      } else {
        next[key] = value;
      }
      final bytes = utf8.encode('${const JsonEncoder.withIndent('  ').convert(next)}\n');
      if (bytes.length > _maxBytes) throw FileSystemException('Settings file would be too large', file);
      folder.replace(name, bytes);
    } finally {
      folder.close();
    }
  }
}
