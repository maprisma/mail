import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'private_files.dart';

/// What the window tells the bar icon (bar/src/state.rs reads it): a tiny file
/// `$XDG_RUNTIME_DIR/maprisma-mail/state.json` (folder 0700, file 0600, replaced at once)
///
///     {"version": 1, "pid": 4242, "unread": 3, "accounts": 2, "accounts_ok": true}
///
/// written whenever one of the values changes. `pid` is the window's process: the bar shows the
/// plain icon when that process is gone (the file of a crashed window stays, so its pid is
/// checked) or the file is missing. The runtime folder is per login and in memory, so nothing of
/// it outlives the session.
final class BarStateFile {
  BarStateFile(this.folder, {int? processId}) : processId = processId ?? pid;

  /// From the environment: null without an absolute `XDG_RUNTIME_DIR` (then no bar file).
  static BarStateFile? fromEnvironment([Map<String, String>? environment]) {
    final runtime = (environment ?? Platform.environment)['XDG_RUNTIME_DIR'] ?? '';
    if (runtime.isEmpty || !p.isAbsolute(runtime)) return null;
    return BarStateFile(p.join(runtime, 'maprisma-mail'));
  }

  final String folder;
  final int processId;
  String _last = '';

  static const name = 'state.json';
  String get path => p.join(folder, name);

  /// The file's text for these values.
  String encode({required int unread, required int accounts, required bool accountsOk}) =>
      jsonEncode({'version': 1, 'pid': processId, 'unread': unread < 0 ? 0 : unread, 'accounts': accounts, 'accounts_ok': accountsOk});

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
