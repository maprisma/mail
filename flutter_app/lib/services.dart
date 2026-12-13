import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:flutter/foundation.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

/// What the window works with; tests build it on the in-memory backend.
final class MailServices {
  MailServices({
    required this.mail,
    required this.setup,
    required this.settings,
    required this.readLook,
    this.backend,
    this.omamailInstalled = false,
    this.backendVersion = '',
    this.ai,
    this.spamFilter,
    this.stateHome = '',
    this.openUrl,
    Future<List<AttachmentApp>> Function()? discoverApps,
  }) : discoverApps = discoverApps ?? discoverDesktopApps;

  /// Opens a link in the browser (null: xdg-open; tests record it).
  final void Function(String url)? openUrl;

  /// Lists installed desktop applications for the "Open with…" chooser (tests inject a list).
  final Future<List<AttachmentApp>> Function() discoverApps;

  /// Mail's AI (null: no AI in this window, e.g. tests that don't need it).
  final MailAi? ai;

  /// Local automatic spam & phishing filter (null in minimal tests that don't wire it).
  final SpamFilterService? spamFilter;

  /// XDG_STATE_HOME (the shared Ask AI log lives below it).
  final String stateHome;

  final MailController mail;
  final AccountSetup setup;
  final SettingsStore settings;
  final Future<Map<String, dynamic>> Function() readLook;

  /// The supervised backend (null in tests).
  final BackendSupervisor? backend;

  /// A real omamail install seems to share the keyring (remove asks about the password then).
  final bool omamailInstalled;
  final String backendVersion;

  /// Starts the backend and the mail state for the real app.
  static Future<MailServices> start({MailPaths? paths, String? backendPath}) async {
    final where = paths ?? MailPaths.fromEnvironment();
    where.ensure();
    final store = SettingsStore(where.settingsFile);
    final s = store.read();
    final backend = BackendSupervisor(
      executable: backendPath ?? findBackend(),
      environment: where.backendEnvironment,
    );
    final restarted = StreamController<void>.broadcast();
    var wasReady = false;
    backend.states.listen((state) {
      if (state.ready && wasReady) restarted.add(null);
      if (state.ready) wasReady = true;
    });
    final state = await backend.start();
    final api = MailApi(_SupervisorCaller(backend));
    final spamFilter = SpamFilterService(
      store: SpamStore(file: where.spamFilterFile),
      readConfig: () => SpamConfig.fromSettings(store.read()),
    );
    final mail = MailController(
      api: api,
      notifications: backend.notifications,
      backendRestarted: restarted.stream,
      undoSeconds: s['undo_seconds'] as int,
      checkSeconds: s['check_seconds'] as int,
      // Archive, trash, spam and move wait this long for Undo (z, the snackbar).
      actionDelay: const Duration(seconds: 5),
      spamFilter: spamFilter,
      attachmentAppFor: (type) => attachmentAppsFromSettings(store.read())[type],
    );
    if (!state.ready) {
      mail.started = true;
      mail.startError = state.reason;
    }
    final env = Platform.environment;
    final xdgConfig = env['XDG_CONFIG_HOME'] ?? '';
    final configHome = xdgConfig.startsWith('/') ? xdgConfig : p.join(where.home, '.config');
    final ai = MailAi(
      home: where.home,
      environment: Map.of(env),
      sharedSettingsFile: sharedAiSettingsFile(configHome),
      stateDir: where.state,
      // fail closed: an unreadable settings file or ai_accounts is no AI for any account
      accountSetting: store.aiAccountSetting,
      debugLog: () => store.read()['ai_debug_log'] == true,
    )..pruneDebugLog();
    // The debug log keeps 24 hours also while Mail stays open without new AI calls.
    Timer.periodic(const Duration(minutes: 15), (_) => ai.pruneDebugLog());
    return MailServices(
      ai: ai,
      spamFilter: spamFilter,
      stateHome: p.dirname(where.state),
      mail: mail,
      setup: AccountSetup(
        api,
        clearRegistry: (stillCurrent) => clearRegistryFile(where.backendConfig, stillCurrent),
        clients: FileOAuthClientStore(backendConfig: where.backendConfig, settings: store),
        omamailInstalled: () => where.omamailInstalled,
      ),
      settings: store,
      readLook: () => readDesktopLook(desktop: detectDesktop(Platform.environment, 'MAPRISMA_MAIL_DESKTOP')),
      backend: backend,
      omamailInstalled: where.omamailInstalled,
      backendVersion: state.version,
    );
  }
}

final class _SupervisorCaller implements RpcCaller {
  _SupervisorCaller(this.backend);
  final BackendSupervisor backend;
  @override
  Future<Object?> call(String method, [Map<String, Object?> params = const {}, Duration? timeout]) => backend.call(method, params, timeout);
}

/// Any core [Notifier] as a Flutter [Listenable].
final class NotifierListenable extends ChangeNotifier {
  NotifierListenable(this.source) {
    source.addListener(notifyListeners);
  }
  final Notifier source;
  @override
  void dispose() {
    source.removeListener(notifyListeners);
    super.dispose();
  }
}

/// The core's [Notifier] as a Flutter [Listenable].
final class MailListenable extends ChangeNotifier {
  MailListenable(this.mail) {
    mail.addListener(notifyListeners);
  }
  final MailController mail;
  @override
  void dispose() {
    mail.removeListener(notifyListeners);
    super.dispose();
  }
}
