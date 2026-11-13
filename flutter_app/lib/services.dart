import 'dart:async';
import 'dart:io';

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
  });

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
    final mail = MailController(
      api: api,
      notifications: backend.notifications,
      backendRestarted: restarted.stream,
      undoSeconds: s['undo_seconds'] as int,
      checkSeconds: s['check_seconds'] as int,
    );
    if (!state.ready) {
      mail.started = true;
      mail.startError = state.reason;
    }
    return MailServices(
      mail: mail,
      setup: AccountSetup(api, clearRegistry: () {
        final f = File('${where.backendConfig}/accounts.json');
        if (f.existsSync()) f.deleteSync();
      }),
      settings: store,
      readLook: () => desktopLook(LookContext()),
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
