import 'dart:io';

import 'package:maprisma_core_kit/files.dart'
    show userHome, xdgCacheHome, xdgConfigHome, xdgStateHome;
import 'package:path/path.dart' as p;

/// Where Maprisma Mail keeps its things. The backend gets its own XDG roots so that omamail's
/// data (`<root>/omamail/…`, see omamail's src/platform/dirs.rs) lands in Maprisma Mail's folders
/// and never in a real omamail install's:
///
/// - `~/.config/maprisma-mail/omamail` (accounts.json, the backend's settings)
/// - `~/.cache/maprisma-mail/omamail` (message cache, ≤ 256 MiB)
/// - `~/.local/state/maprisma-mail/omamail` (outbox, compose recovery)
///
/// The app's own settings are `~/.config/maprisma-mail/settings.json`.
final class MailPaths {
  MailPaths({required this.home, required this.config, required this.cache, required this.state});

  /// From the environment (XDG_*_HOME when absolute, else the defaults under HOME / APPDATA).
  factory MailPaths.fromEnvironment([Map<String, String>? environment]) {
    final env = environment ?? Platform.environment;
    final home = userHome(env);
    return MailPaths(
      home: home,
      config: p.join(xdgConfigHome(env), 'maprisma-mail'),
      cache: p.join(xdgCacheHome(env), 'maprisma-mail'),
      state: p.join(xdgStateHome(env), 'maprisma-mail'),
    );
  }

  final String home, config, cache, state;

  String get settingsFile => p.join(config, 'settings.json');
  String get spamFilterFile => p.join(state, 'spam-filter.json');

  /// The backend's XDG/Windows roots (it appends `omamail`).
  Map<String, String> get backendEnvironment => {
        'XDG_CONFIG_HOME': config,
        'XDG_CACHE_HOME': cache,
        'XDG_STATE_HOME': state,
        if (Platform.isWindows) ...{
          'APPDATA': config,
          'LOCALAPPDATA': state,
        },
      };

  String get backendConfig => p.join(config, 'omamail');

  /// Creates the three roots privately (0700) when missing; the backend refuses to create its
  /// own folder below a root that is not there.
  void ensure() {
    for (final dir in [config, cache, state]) {
      final d = Directory(dir);
      if (!d.existsSync()) {
        d.createSync(recursive: true);
        if (!Platform.isWindows) Process.runSync('chmod', ['700', dir]);
      }
    }
  }

  /// A real omamail install's account file seems to exist (only checked, never read). Its
  /// keyring entries share ours (see docs/architecture.md, "Keyring").
  bool get omamailInstalled {
    final env = Platform.environment;
    final xdg = env['XDG_CONFIG_HOME'];
    final base = xdg != null && p.isAbsolute(xdg) ? xdg : p.join(home, '.config');
    return FileSystemEntity.typeSync(p.join(base, 'omamail', 'accounts.json'), followLinks: false) != FileSystemEntityType.notFound;
  }
}

/// The backend binary: $MAPRISMA_MAIL_BACKEND, else `bin/omamail` next to the app's executable
/// (the bundle), else the build output of tools/build-backend in a source checkout.
String? findBackend({Map<String, String>? environment, String? executable, String? sourceRoot}) {
  final env = environment ?? Platform.environment;
  final explicit = env['MAPRISMA_MAIL_BACKEND'];
  if (explicit != null && explicit.isNotEmpty) return File(explicit).existsSync() ? explicit : null;
  final exe = executable ?? Platform.resolvedExecutable;
  final binName = Platform.isWindows ? 'omamail.exe' : 'omamail';
  final candidates = [
    p.join(p.dirname(exe), 'bin', binName),
    p.join(p.dirname(exe), binName),
    if (sourceRoot != null) p.join(sourceRoot, 'build', 'backend', binName),
  ];
  for (final c in candidates) {
    if (File(c).existsSync()) return c;
  }
  return null;
}
