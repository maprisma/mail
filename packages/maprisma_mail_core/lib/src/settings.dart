/// Maprisma Mail's own settings (`~/.config/maprisma-mail/settings.json`): written atomically,
/// unknown keys kept, broken values fall back to their defaults.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

const settingDefaults = <String, Object?>{
  'language': 'auto',
  'corners': 'desktop',
  'skin': 'native',
  'screenshot_key': true,
  'reader_mode': 'reading',
  'undo_seconds': 10,
  'check_seconds': 120,
  // The close button hides the window; the backend keeps checking, the bar icon shows new mail.
  'keep_running': true,
  'ai_accounts': <String, Object?>{},
  'ai_tone': 'mine',
  'ai_debug_log': false,
};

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
    if (out['corners'] == 'windows') out['corners'] = 'desktop';
    return out;
  }

  static bool valid(String key, Object? v) => switch (key) {
        'language' => v is String && const {'auto', 'en', 'de', 'fr', 'es', 'it', 'pt', 'nl', 'pl'}.contains(v),
        'corners' => v is String && const {'desktop', 'windows', 'slight', 'rounded', 'square'}.contains(v),
        'skin' => v is String && const {'native', 'synthwave', 'cozy', 'terminal', 'disco', 'zen'}.contains(v),
        'screenshot_key' => v is bool,
        'reader_mode' => v is String && const {'reading', 'original', 'plain'}.contains(v),
        'undo_seconds' => v is int && v >= 0 && v <= 60,
        'check_seconds' => v is int && v >= 30 && v <= 3600,
        'keep_running' => v is bool,
        'window_size' => v is List && v.length == 2 && v.every((x) => x is int && x > 0 && x <= 20000),
        // Hyprland: the window's place [x, y] (layout pixels, may be negative), saved when it moved.
        'window_position' => v is List && v.length == 2 && v.every((x) => x is int && x.abs() <= 100000),
        // Per account: 'off' | 'local' | 'helper' (missing = helper).
        'ai_accounts' => v is Map && v.length <= 200 && v.entries.every((e) => e.key is String && const {'off', 'local', 'helper'}.contains(e.value)),
        'ai_tone' => v is String && const {'mine', 'direct', 'warm', 'formal'}.contains(v),
        'ai_debug_log' => v is bool,
        // The last Microsoft Application (client) ID (a public client: not a secret).
        'microsoft_client_id' => v is String && (v.isEmpty || RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$').hasMatch(v)),
        _ => true,
      };

  Map<String, dynamic> _raw() {
    try {
      final f = File(file);
      if (!f.existsSync() || f.lengthSync() > 256 * 1024) return {};
      final v = jsonDecode(f.readAsStringSync());
      return v is Map ? Map<String, dynamic>.from(v) : {};
    } on Object {
      return {};
    }
  }

  /// Sets [key] (refusing a value that is not valid for it) and writes the file.
  /// Saving `'native'` for `'skin'` removes the key from disk so the default stays clean.
  void set(String key, Object? value) {
    final Map<String, dynamic> next;
    if (key == 'skin' && (value == null || value == 'native')) {
      next = {..._raw()}..remove('skin');
    } else {
      if (!valid(key, value)) throw ArgumentError.value(value, key);
      next = {..._raw(), key: value};
    }
    final dir = Directory(p.dirname(file));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final tmp = File('$file.tmp.$pid');
    tmp.writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(next)}\n', flush: true);
    tmp.renameSync(file);
  }
}
