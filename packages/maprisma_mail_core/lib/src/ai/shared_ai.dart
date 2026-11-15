/// The AI helper chosen for every Maprisma app (Maprisma Settings → AI):
/// `${XDG_CONFIG_HOME:-$HOME/.config}/maprisma-ai/settings.json`, a JSON object whose `helper` is
/// `"auto"` or a helper id. A missing or broken file or value is "auto"; unknown keys are kept
/// when it is written (under `settings.lock`, atomically, folder 0700, file 0600; an unreadable
/// file is never rewritten). Maprisma Mail keeps no helper setting of its own.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'posix.dart';

const sharedHelperAuto = 'auto';
final _helperId = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._:/@+-]{0,160}$');

/// A helper id the shared file may hold (not "auto").
bool validSharedHelperId(Object? v) => v is String && v != sharedHelperAuto && _helperId.hasMatch(v);

/// The shared settings file below [configHome] (XDG_CONFIG_HOME or ~/.config).
String sharedAiSettingsFile(String configHome) => '$configHome/maprisma-ai/settings.json';

/// The file as a map; null when it exists but can't be read or isn't a JSON object, {} when
/// it doesn't exist.
Map<String, dynamic>? readSharedObject(String path) {
  if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) return {};
  final bytes = Posix.instance.readRegular(path, 65536, follow: false);
  if (bytes == null) return null;
  try {
    final value = jsonDecode(utf8.decode(bytes));
    return value is Map<String, dynamic> ? value : null;
  } on FormatException {
    return null;
  }
}

/// The shared choice: "auto" or a helper id.
String readSharedHelper(String path) {
  final v = readSharedObject(path)?['helper'];
  return validSharedHelperId(v) ? v as String : sharedHelperAuto;
}

final _chmod = DynamicLibrary.open('libc.so.6')
    .lookupFunction<Int Function(Pointer<Utf8>, Uint32), int Function(Pointer<Utf8>, int)>('chmod');

bool chmodPath(String path, int mode) {
  final p = path.toNativeUtf8();
  try {
    return _chmod(p, mode) == 0;
  } finally {
    malloc.free(p);
  }
}

/// Writes [helper] ("auto" or a valid id; else ArgumentError) and keeps the file's other keys.
void writeSharedHelper(String path, String helper) {
  if (helper != sharedHelperAuto && !validSharedHelperId(helper)) {
    throw ArgumentError.value(helper, 'helper');
  }
  final dir = File(path).parent;
  dir.createSync(recursive: true);
  chmodPath(dir.path, 448);
  Posix.instance.withFlock('${dir.path}/settings.lock', () {
    final data = readSharedObject(path);
    if (data == null) throw FileSystemException('Shared AI settings cannot be read', path);
    final tmp = '${dir.path}/.settings.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp';
    if (!Posix.instance.writeNewPrivate(tmp, utf8.encode('${jsonEncode({...data, 'helper': helper})}\n'))) {
      throw FileSystemException('Could not write shared AI settings', path);
    }
    File(tmp).renameSync(path);
  });
}

/// The helper to use: [choice] when it is among [ready] (ids in the catalog's order), else the
/// first ready one (auto); null when none is ready.
String? resolveSharedHelper(String choice, List<String> ready) =>
    choice != sharedHelperAuto && ready.contains(choice) ? choice : ready.firstOrNull;
