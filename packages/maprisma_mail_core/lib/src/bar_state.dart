import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

/// What the window tells the bar icon (bar/src/state.rs reads it): a tiny file
/// `$XDG_RUNTIME_DIR/maprisma-mail/state.json` (folder 0700, file 0600, replaced at once)
///
///     {"version": 1, "pid": 4242, "start": 123456, "unread": 3, "accounts": 2, "accounts_ok": true}
///
/// written whenever one of the values changes. `pid` and `start` (its start time, field 22 of
/// `/proc/<pid>/stat`) name the window's process: the bar trusts the file only while a process
/// with that pid, that start time and the name maprisma-mail runs (a crashed window's file
/// stays, and its pid can be reused later); otherwise, or without the file, the plain icon. The runtime folder is per login and in memory, so nothing of
/// it outlives the session.
final class BarStateFile {
  BarStateFile(this.folder, {int? processId, int? processStart})
      : processId = processId ?? pid,
        processStart = processStart ?? processStartTime('/proc/self/stat');

  /// From the environment: null without an absolute `XDG_RUNTIME_DIR` (then no bar file).
  static BarStateFile? fromEnvironment([Map<String, String>? environment]) {
    final runtime = (environment ?? Platform.environment)['XDG_RUNTIME_DIR'] ?? '';
    if (runtime.isEmpty || !p.isAbsolute(runtime)) return null;
    return BarStateFile(p.join(runtime, 'maprisma-mail'));
  }

  final String folder;
  final int processId;

  /// The process's start time in clock ticks since boot (0 when unknown: the bar then never
  /// trusts the file).
  final int processStart;
  String _last = '';

  static const name = 'state.json';
  String get path => p.join(folder, name);

  /// The file's text for these values.
  String encode({required int unread, required int accounts, required bool accountsOk}) =>
      jsonEncode({'version': 1, 'pid': processId, 'start': processStart, 'unread': unread < 0 ? 0 : unread, 'accounts': accounts, 'accounts_ok': accountsOk});

  /// Writes the values when they changed since the last write; true when it wrote. A folder that
  /// is not ours (a link, another owner, writable by others) is never written to.
  bool write({required int unread, required int accounts, required bool accountsOk}) {
    final text = encode(unread: unread, accounts: accounts, accountsOk: accountsOk);
    if (text == _last) return false;
    try {
      final dir = PrivateFolder.open(folder);
      try {
        dir.replace(name, utf8.encode(text));
      } finally {
        dir.close();
      }
      _last = text;
      return true;
    } on Object {
      return false;
    }
  }

  /// The window ends: the file goes, but only when it is still this process's (a newer window
  /// may have written its own).
  void clear() {
    try {
      final f = File(path);
      if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) return;
      final v = jsonDecode(f.readAsStringSync());
      if (v is Map && v['pid'] == processId) f.deleteSync();
    } on Object {
      // nothing to clear
    }
    _last = '';
  }
}

/// Field 22 of a `/proc/<pid>/stat` (`starttime`), or 0. The name in field 2 is in parentheses and
/// may hold spaces or ')' itself, so the fields are counted after the last ')'.
int processStartTime(String statPath) {
  try {
    return parseStartTime(File(statPath).readAsStringSync());
  } on Object {
    return 0;
  }
}

/// [processStartTime] of a stat line.
int parseStartTime(String stat) {
  final close = stat.lastIndexOf(')');
  if (close < 0) return 0;
  final fields = stat.substring(close + 1).trim().split(RegExp(r'\s+'));
  // fields[0] is field 3 (state): field 22 is fields[19]
  return fields.length > 19 ? int.tryParse(fields[19]) ?? 0 : 0;
}
