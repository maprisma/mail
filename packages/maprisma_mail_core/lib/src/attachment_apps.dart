/// Per-file-type app associations for opening email attachments:
/// canonical type keys, freedesktop `.desktop` discovery, `Exec=` expansion, and launching.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// A desktop application or custom command associated with an attachment file type.
final class AttachmentApp {
  const AttachmentApp({
    required this.name,
    required this.exec,
    this.id = '',
    this.mimeTypes = const {},
  });

  /// Desktop entry filename (e.g. `pdfraft.desktop`), or empty for a custom command.
  final String id;

  /// Human-readable display name (e.g. `PDFraft`).
  final String name;

  /// Command line or freedesktop `Exec=` value (e.g. `pdfraft %f`).
  final String exec;

  /// Lowercase MIME types declared by the `.desktop` file (in-memory only).
  final Set<String> mimeTypes;

  static final _controlChars = RegExp(r'[\x00-\x1F\x7F]');

  bool get isValid =>
      name.trim().isNotEmpty &&
      name.length <= 200 &&
      exec.trim().isNotEmpty &&
      exec.length <= 1000 &&
      id.length <= 255 &&
      !_controlChars.hasMatch(name) &&
      !_controlChars.hasMatch(exec) &&
      !_controlChars.hasMatch(id);

  /// Whether this app declares support for [typeKey] (exact match or `type/*` wildcard).
  bool matchesType(String typeKey) {
    final key = typeKey.trim().toLowerCase();
    if (key.isEmpty || mimeTypes.isEmpty) return false;
    if (mimeTypes.contains(key)) return true;
    final slash = key.indexOf('/');
    if (slash > 0) {
      final wildcard = '${key.substring(0, slash)}/*';
      if (mimeTypes.contains(wildcard)) return true;
    }
    return false;
  }

  Map<String, Object?> toJson() => {
        'name': name.trim(),
        'exec': exec.trim(),
        if (id.trim().isNotEmpty) 'id': id.trim(),
      };

  static AttachmentApp? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    final exec = raw['exec'];
    final id = raw['id'];
    if (name is! String || exec is! String) return null;
    if (id != null && id is! String) return null;
    final app = AttachmentApp(
      id: (id ?? '').trim(),
      name: name.trim(),
      exec: exec.trim(),
    );
    return app.isValid ? app : null;
  }

  /// Derives a clean display name from a custom command or executable path.
  static String nameFromCommand(String command) {
    final tokens = _tokenizeExec(command.trim());
    if (tokens.isEmpty) return command.trim();
    var first = tokens.first;
    if (first == 'env' && tokens.length > 1) {
      first = tokens.skip(1).firstWhere((t) => !t.contains('='), orElse: () => first);
    }
    final base = p.basename(first);
    return base.isEmpty ? first : base;
  }

  @override
  bool operator ==(Object other) =>
      other is AttachmentApp &&
      other.id == id &&
      other.name == name &&
      other.exec == exec;

  @override
  int get hashCode => Object.hash(id, name, exec);
}

const _genericMimeTypes = {
  '',
  'application/octet-stream',
  'binary/octet-stream',
};

const _extensionToMime = <String, String>{
  '.pdf': 'application/pdf',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.gif': 'image/gif',
  '.webp': 'image/webp',
  '.svg': 'image/svg+xml',
  '.bmp': 'image/bmp',
  '.tif': 'image/tiff',
  '.tiff': 'image/tiff',
  '.ico': 'image/x-icon',
  '.avif': 'image/avif',
  '.txt': 'text/plain',
  '.md': 'text/markdown',
  '.csv': 'text/csv',
  '.tsv': 'text/tab-separated-values',
  '.json': 'application/json',
  '.xml': 'application/xml',
  '.yaml': 'application/yaml',
  '.yml': 'application/yaml',
  '.rtf': 'application/rtf',
  '.epub': 'application/epub+zip',
  '.ics': 'text/calendar',
  '.vcf': 'text/vcard',
  '.zip': 'application/zip',
  '.tar': 'application/x-tar',
  '.gz': 'application/gzip',
  '.tgz': 'application/gzip',
  '.bz2': 'application/x-bzip2',
  '.xz': 'application/x-xz',
  '.7z': 'application/x-7z-compressed',
  '.rar': 'application/vnd.rar',
  '.doc': 'application/msword',
  '.docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  '.xls': 'application/vnd.ms-excel',
  '.xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  '.ppt': 'application/vnd.ms-powerpoint',
  '.pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  '.odt': 'application/vnd.oasis.opendocument.text',
  '.ods': 'application/vnd.oasis.opendocument.spreadsheet',
  '.odp': 'application/vnd.oasis.opendocument.presentation',
  '.mp3': 'audio/mpeg',
  '.wav': 'audio/wav',
  '.ogg': 'audio/ogg',
  '.flac': 'audio/flac',
  '.m4a': 'audio/mp4',
  '.mp4': 'video/mp4',
  '.mkv': 'video/x-matroska',
  '.webm': 'video/webm',
  '.mov': 'video/quicktime',
  '.avi': 'video/x-msvideo',
};

/// Canonical document-type key for an attachment (e.g. `application/pdf`, `image/png`, or `.dwg`).
///
/// Uses the normalized MIME type when specific; falls back to the filename's extension
/// (mapped to its standard MIME type when known) for missing or generic `application/octet-stream`
/// attachments.
String attachmentTypeKey(String filename, String mimeType) {
  final semi = mimeType.indexOf(';');
  final cleanMime = (semi >= 0 ? mimeType.substring(0, semi) : mimeType).trim().toLowerCase();
  if (!_genericMimeTypes.contains(cleanMime) && cleanMime.contains('/')) {
    return cleanMime;
  }
  final ext = p.extension(filename.trim()).toLowerCase();
  if (ext.isNotEmpty) {
    return _extensionToMime[ext] ?? ext;
  }
  return cleanMime.isNotEmpty ? cleanMime : 'application/octet-stream';
}

/// Canonical document-type key for a `ReaderState.attachments` map entry.
String attachmentTypeKeyOf(Map<String, dynamic> file) => attachmentTypeKey(
  file['filename'] is String ? file['filename'] as String : '',
  file['mimeType'] is String ? file['mimeType'] as String : '',
);

/// Validates a map of `typeKey -> AttachmentApp` for `SettingsStore`.
bool validAttachmentAppsMap(Object? value) {
  if (value is! Map || value.length > 200) return false;
  for (final e in value.entries) {
    final k = e.key;
    if (k is! String || k.trim().isEmpty || k.length > 150) return false;
    if (AttachmentApp._controlChars.hasMatch(k)) return false;
    if (AttachmentApp.fromJson(e.value) == null) return false;
  }
  return true;
}

/// Parses the `attachment_apps` setting into typed [AttachmentApp] entries.
Map<String, AttachmentApp> attachmentAppsFromSettings(Map<String, dynamic> settings) {
  final raw = settings['attachment_apps'];
  if (raw is! Map) return const {};
  final out = <String, AttachmentApp>{};
  for (final e in raw.entries) {
    if (e.key is! String) continue;
    final key = (e.key as String).trim().toLowerCase();
    final app = AttachmentApp.fromJson(e.value);
    if (key.isNotEmpty && app != null) out[key] = app;
  }
  return out;
}

/// Serializes typed [AttachmentApp] associations for `SettingsStore.set('attachment_apps', ...)`.
Map<String, Object?> attachmentAppsToSettings(Map<String, AttachmentApp> apps) => {
      for (final e in apps.entries) e.key.trim().toLowerCase(): e.value.toJson(),
    };

/// Tokenizes a freedesktop `Exec=` string respecting single/double quotes and backslash escapes.
List<String> _tokenizeExec(String exec) {
  final out = <String>[];
  final buf = StringBuffer();
  var hasToken = false;
  var inSingle = false;
  var inDouble = false;

  for (var i = 0; i < exec.length; i++) {
    final c = exec[i];
    if (inSingle) {
      if (c == "'") {
        inSingle = false;
      } else {
        buf.write(c);
      }
      continue;
    }
    if (inDouble) {
      if (c == '"') {
        inDouble = false;
      } else if (c == r'\' && i + 1 < exec.length) {
        final next = exec[i + 1];
        if (next == '"' || next == '`' || next == r'$' || next == r'\') {
          buf.write(next);
          i++;
        } else {
          buf.write(c);
        }
      } else {
        buf.write(c);
      }
      continue;
    }
    if (c == ' ' || c == '\t') {
      if (hasToken) {
        out.add(buf.toString());
        buf.clear();
        hasToken = false;
      }
    } else if (c == "'") {
      inSingle = true;
      hasToken = true;
    } else if (c == '"') {
      inDouble = true;
      hasToken = true;
    } else if (c == r'\' && i + 1 < exec.length) {
      buf.write(exec[++i]);
      hasToken = true;
    } else {
      buf.write(c);
      hasToken = true;
    }
  }
  if (hasToken) out.add(buf.toString());
  return out;
}

const _droppedFieldCodes = {'i', 'c', 'k', 'd', 'D', 'n', 'N', 'v', 'm'};

/// Expands a freedesktop `Exec=` command (or custom command) with [filePath].
///
/// Replaces `%f`/`%F` with [filePath] and `%u`/`%U` with `file://` URI, strips non-file field
/// codes, and appends [filePath] when no file/URL placeholder was present.
List<String> expandDesktopExec(String exec, String filePath) {
  final tokens = _tokenizeExec(exec.trim());
  if (tokens.isEmpty) return const [];
  final uri = Uri.file(filePath).toString();
  final out = <String>[];
  var insertedFile = false;

  for (final token in tokens) {
    if (token == '%f' || token == '%F') {
      out.add(filePath);
      insertedFile = true;
      continue;
    }
    if (token == '%u' || token == '%U') {
      out.add(uri);
      insertedFile = true;
      continue;
    }
    if (token.length == 2 && token[0] == '%' && _droppedFieldCodes.contains(token[1])) {
      continue;
    }
    if (!token.contains('%')) {
      out.add(token);
      continue;
    }
    final buf = StringBuffer();
    for (var i = 0; i < token.length; i++) {
      if (token[i] == '%' && i + 1 < token.length) {
        final code = token[i + 1];
        if (code == '%') {
          buf.write('%');
          i++;
        } else if (code == 'f' || code == 'F') {
          buf.write(filePath);
          insertedFile = true;
          i++;
        } else if (code == 'u' || code == 'U') {
          buf.write(uri);
          insertedFile = true;
          i++;
        } else if (_droppedFieldCodes.contains(code)) {
          i++;
        } else {
          buf.write('%');
        }
      } else {
        buf.write(token[i]);
      }
    }
    final expanded = buf.toString();
    if (expanded.isNotEmpty) out.add(expanded);
  }

  if (out.isNotEmpty && !insertedFile) {
    out.add(filePath);
  }
  return out;
}

/// Launches [app] with [filePath] detached, without invoking a shell.
Future<void> launchAttachmentApp(
  String filePath,
  AttachmentApp app, {
  Map<String, String>? environment,
}) async {
  final argv = expandDesktopExec(app.exec, filePath);
  if (argv.isEmpty) {
    throw ProcessException(app.exec, [filePath], 'Empty application command');
  }
  final env = cleanLaunchEnvironment(environment ?? Platform.environment);
  final executable = resolveAttachmentExecutable(argv.first, environment: env);
  await Process.start(
    executable,
    argv.sublist(1),
    environment: env,
    mode: ProcessStartMode.detached,
  );
}

/// Builds a clean child environment for launching an external app (strips AppImage vars from
/// Maprisma Mail itself so launching another AppImage never collides with our own APPDIR).
Map<String, String> cleanLaunchEnvironment(Map<String, String> base) {
  final env = Map<String, String>.from(base);
  final appDir = env.remove('APPDIR');
  env.remove('APPIMAGE');
  env.remove('ARGV0');
  env.remove('OWD');
  if (appDir != null && appDir.isNotEmpty) {
    final ld = env['LD_LIBRARY_PATH'];
    if (ld != null && ld.contains(appDir)) {
      final kept = ld.split(':').where((s) => s.isNotEmpty && !s.startsWith(appDir)).toList();
      if (kept.isEmpty) {
        env.remove('LD_LIBRARY_PATH');
      } else {
        env['LD_LIBRARY_PATH'] = kept.join(':');
      }
    }
  }
  final home = env['HOME'] ?? '';
  if (home.isNotEmpty) {
    final localBin = p.join(home, '.local', 'bin');
    final currentPath = env['PATH'] ?? '';
    final parts = currentPath.split(':').where((s) => s.isNotEmpty).toList();
    if (!parts.contains(localBin)) {
      parts.insert(0, localBin);
      env['PATH'] = parts.join(':');
    }
  }
  return env;
}

/// Derives a clean application name from an AppImage filename
/// (e.g. `pdfcraft-0.23.2-linux-x86_64.AppImage` → `pdfcraft`).
String appImageDisplayName(String filename) {
  var base = filename.replaceFirst(RegExp(r'\.appimage$', caseSensitive: false), '');
  base = base.replaceFirst(
    RegExp(r'[-_](?:v?\d+(?:\.\d+)+.*|linux.*|x86_64|amd64|aarch64|arm64)$', caseSensitive: false),
    '',
  );
  return base.isEmpty ? filename : base;
}

bool _isExecutableFile(File file) {
  try {
    final stat = file.statSync();
    return stat.type == FileSystemEntityType.file && (stat.mode & 0x49) != 0;
  } on FileSystemException {
    return false;
  }
}

/// Resolves a bare command name (such as `pdfcraft`) against `PATH`, falling back to matching
/// executable AppImages in `$HOME/Applications`.
String resolveAttachmentExecutable(
  String command, {
  Map<String, String>? environment,
  List<String>? appImageDirs,
}) {
  if (command.isEmpty || command.contains('/')) return command;
  final env = environment ?? Platform.environment;
  final pathEnv = env['PATH'] ?? '';
  for (final dir in pathEnv.split(':')) {
    if (dir.isEmpty) continue;
    final candidate = File(p.join(dir, command));
    if (_isExecutableFile(candidate)) return command;
  }
  final wanted = command.toLowerCase();
  final dirs = appImageDirs ?? _defaultAppImageDirs(env);
  for (final dirPath in dirs) {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) continue;
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: true);
    } on FileSystemException {
      continue;
    }
    for (final entry in entries) {
      if (entry is! File) continue;
      final base = p.basename(entry.path);
      if (!base.toLowerCase().endsWith('.appimage')) continue;
      if (!_isExecutableFile(entry)) continue;
      if (appImageDisplayName(base).toLowerCase() == wanted) {
        return entry.path;
      }
    }
  }
  return command;
}

/// Parses a single `.desktop` file's `[Desktop Entry]` section.
AttachmentApp? parseDesktopEntry(String id, String content) {
  var inMain = false;
  String? type;
  String? name;
  String? exec;
  String? tryExec;
  var noDisplay = false;
  var hidden = false;
  final mimeTypes = <String>{};

  for (final rawLine in content.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('[') && line.endsWith(']')) {
      if (inMain) break;
      inMain = line == '[Desktop Entry]';
      continue;
    }
    if (!inMain) continue;
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final key = line.substring(0, eq).trim();
    final value = line.substring(eq + 1).trim();
    switch (key) {
      case 'Type':
        type = value;
      case 'Name':
        name ??= value;
      case 'Exec':
        exec ??= value;
      case 'TryExec':
        tryExec ??= value;
      case 'NoDisplay':
        noDisplay = value.toLowerCase() == 'true';
      case 'Hidden':
        hidden = value.toLowerCase() == 'true';
      case 'MimeType':
        for (final part in value.split(';')) {
          final m = part.trim().toLowerCase();
          if (m.isNotEmpty) mimeTypes.add(m);
        }
    }
  }

  if (type != 'Application' || noDisplay || hidden) return null;
  if (name == null || name.isEmpty || exec == null || exec.isEmpty) return null;
  if (tryExec != null && tryExec.startsWith('/') && !File(tryExec).existsSync()) return null;

  final app = AttachmentApp(
    id: id,
    name: name,
    exec: exec,
    mimeTypes: mimeTypes,
  );
  return app.isValid ? app : null;
}

/// Discovers installed desktop applications from standard XDG application directories
/// and executable AppImages in `~/Applications`.
Future<List<AttachmentApp>> discoverDesktopApps({
  Map<String, String>? environment,
  List<String>? directories,
  List<String>? appImageDirs,
}) async {
  final env = environment ?? Platform.environment;
  final dirs = directories ?? _xdgApplicationDirs(env);
  final seenIds = <String>{};
  final seenExecPaths = <String>{};
  final apps = <AttachmentApp>[];

  for (final dirPath in dirs) {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) continue;
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: true);
    } on FileSystemException {
      continue;
    }
    for (final entry in entries) {
      if (entry is! File) continue;
      final id = p.basename(entry.path);
      if (!id.endsWith('.desktop') || !seenIds.add(id)) continue;
      String content;
      try {
        content = await entry.readAsString();
      } on Object {
        continue;
      }
      final app = parseDesktopEntry(id, content);
      if (app != null) {
        apps.add(app);
        final tokens = _tokenizeExec(app.exec);
        if (tokens.isNotEmpty) seenExecPaths.add(tokens.first);
      }
    }
  }

  final aiDirs = appImageDirs ?? (directories != null ? const <String>[] : _defaultAppImageDirs(env));
  for (final dirPath in aiDirs) {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) continue;
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: true);
    } on FileSystemException {
      continue;
    }
    for (final entry in entries) {
      if (entry is! File) continue;
      final base = p.basename(entry.path);
      final lower = base.toLowerCase();
      if (!lower.endsWith('.appimage')) continue;
      if (lower.startsWith('appimagetool')) continue;
      if (!_isExecutableFile(entry)) continue;
      if (seenExecPaths.contains(entry.path)) continue;
      final id = 'appimage:$base';
      if (!seenIds.add(id)) continue;
      final name = appImageDisplayName(base);
      final exec = entry.path.contains(' ') ? '"${entry.path}"' : entry.path;
      final mimeHints = <String>{
        if (name.toLowerCase().contains('pdf')) 'application/pdf',
      };
      final app = AttachmentApp(
        id: id,
        name: name,
        exec: exec,
        mimeTypes: mimeHints,
      );
      if (app.isValid) apps.add(app);
    }
  }

  apps.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return apps;
}

List<String> _defaultAppImageDirs(Map<String, String> env) {
  final home = env['HOME'] ?? '';
  if (home.isEmpty) return const [];
  return [p.join(home, 'Applications')];
}

List<String> _xdgApplicationDirs(Map<String, String> env) {
  final dirs = <String>[];
  void add(String dir) {
    if (dir.isNotEmpty && !dirs.contains(dir)) dirs.add(dir);
  }

  final home = env['HOME'] ?? '';
  final xdgDataHome = env['XDG_DATA_HOME'] ?? '';
  if (xdgDataHome.startsWith('/')) {
    add(p.join(xdgDataHome, 'applications'));
  } else if (home.isNotEmpty) {
    add(p.join(home, '.local', 'share', 'applications'));
  }
  if (home.isNotEmpty) {
    add(p.join(home, '.local', 'share', 'flatpak', 'exports', 'share', 'applications'));
  }

  final xdgDataDirs = env['XDG_DATA_DIRS'];
  final systemRoots = (xdgDataDirs != null && xdgDataDirs.isNotEmpty)
      ? xdgDataDirs.split(':').where((s) => s.startsWith('/'))
      : const ['/usr/local/share', '/usr/share'];
  for (final root in systemRoots) {
    add(p.join(root, 'applications'));
  }
  add('/var/lib/flatpak/exports/share/applications');
  return dirs;
}
