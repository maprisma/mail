/// Standalone stdio MCP server binary for Maprisma Mail (`maprisma-mail-mcp`).
///
/// Usage:
///   maprisma-mail-mcp [--allow-changes] [--backend PATH] [--help] [--version]
///
/// stdout carries newline-delimited JSON-RPC 2.0 only; diagnostics go to stderr.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';

Future<void> main(List<String> args) async {
  var allowChanges = false;
  String? backendOverride;
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--allow-changes':
        allowChanges = true;
      case '--backend' when i + 1 < args.length:
        backendOverride = args[++i];
      case '--version' || '-v':
        stderr.writeln('$mcpServerName $mcpServerVersion');
        exit(0);
      case '--help' || '-h':
        stderr.writeln('Usage: maprisma-mail-mcp [--allow-changes] [--backend PATH]');
        stderr.writeln('  Read-only by default. --allow-changes enables MailRules-gated actions');
        stderr.writeln('  (flags, archive, move, trash) with confirm: true and actions.jsonl audit.');
        exit(0);
      default:
        stderr.writeln('Unknown option: ${args[i]}');
        exit(2);
    }
  }

  final env = Platform.environment;
  final paths = MailPaths.fromEnvironment(env)..ensure();
  final backendPath = backendOverride ??
      findBackend(environment: env, executable: Platform.resolvedExecutable);
  if (backendPath == null || !File(backendPath).existsSync()) {
    stderr.writeln('maprisma-mail-mcp: omamail backend binary not found (set MAPRISMA_MAIL_BACKEND or --backend).');
    exit(1);
  }

  final supervisor = BackendSupervisor(
    executable: backendPath,
    environment: paths.backendEnvironment,
  );
  final state = await supervisor.start();
  if (!state.ready) {
    stderr.writeln('maprisma-mail-mcp: omamail backend failed to start (${state.reason}).');
    await supervisor.stop();
    exit(1);
  }

  final api = MailApi(_SupervisorRpcCaller(supervisor));
  final store = SettingsStore(paths.settingsFile);
  final sharedFile = sharedAiSettingsFile(xdgConfigHome(env));
  final stateHome = xdgStateHome(env);

  void writeLine(String line) {
    stdout.writeln(line);
  }

  final server = MailMcpServer(
    backend: ApiMailMcpBackend(api),
    accountSetting: store.aiAccountSetting,
    sharedSettingsFile: sharedFile,
    stateHome: stateHome,
    allowChanges: allowChanges,
    onNotification: (n) => writeLine(jsonEncode(n)),
  );

  StreamSubscription<ProcessSignal>? sigInt;
  StreamSubscription<ProcessSignal>? sigTerm;
  Future<void> shutdown() async {
    await sigInt?.cancel();
    await sigTerm?.cancel();
    await supervisor.stop();
  }

  sigInt = ProcessSignal.sigint.watch().listen((_) async {
    await shutdown();
    exit(0);
  });
  sigTerm = ProcessSignal.sigterm.watch().listen((_) async {
    await shutdown();
    exit(0);
  });

  try {
    await serveMailMcpStdio(server, input: stdin, writeLine: writeLine);
  } finally {
    await shutdown();
  }
}

final class _SupervisorRpcCaller implements RpcCaller {
  _SupervisorRpcCaller(this._supervisor);
  final BackendSupervisor _supervisor;

  @override
  Future<Object?> call(String method, [Map<String, Object?> params = const {}, Duration? timeout]) =>
      _supervisor.call(method, params, timeout);
}
