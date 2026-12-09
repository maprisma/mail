/// Ask AI's generic runner & helper discovery for Maprisma Mail, backed by `maprisma_core_kit`.
///
/// Mail never promises that a question stays on this PC (`local: false` for every helper); every
/// helper carries `destination`, model-server helpers carry `forwardWarning`, and [AskRunner.run]
/// pins the approved `localModel` destination.
library;

import 'package:maprisma_core_kit/ai.dart' as kit;

import '../i18n.dart';

export 'package:maprisma_core_kit/ai.dart'
    show
        AskError,
        Helper,
        LocalModel,
        askTimeout,
        canSearchWeb,
        catalogEnv,
        codexOff,
        folderSize,
        helperEnv,
        jailArgv,
        localHelperId,
        localHosts,
        localJson,
        localKey,
        localModelOf,
        localState,
        maxAnswerBytes,
        ollamaPort,
        portIsTrusted,
        realBinary,
        removeWork,
        unchunk,
        withWebTools;

List<kit.Helper> get helpers => kit.askHelpers(appName: 'Maprisma Mail', fmt: trf);

List<kit.Helper> helpersFrom(kit.HelpersCatalog catalog) =>
    kit.askHelpersFrom(catalog, appName: 'Maprisma Mail', fmt: trf);

kit.Helper? helperFor(String id) => kit.askHelperFor(id, helpers: helpers);

/// Where mail goes for a helper: its name, and when it uses a model server, that server's address.
String helperDestination(String name, kit.LocalModel? server) => server == null
    ? name
    : trf('{0} through the model server “{1}” at {2}', [
        name,
        server.provider,
        '${server.host.contains(':') ? '[${server.host}]' : server.host}:${server.port}',
      ]);

/// Warning shown with every destination in Mail: Mail cannot verify downstream forwarding.
String forwardWarning(String helperName) => trf(
  '{0} may pass your question on to other services (for example a cloud model); Maprisma Mail cannot check this.',
  [helperName],
);

/// Mail's [kit.AskRunner] supporting Mail's verified `localModel` destination pin.
final class AskRunner extends kit.AskRunner {
  AskRunner({required super.home, required super.environment})
    : super(tempPrefix: 'maprisma-mail-ask-', appName: 'Maprisma Mail', fmt: trf);

  @override
  Future<String> run(
    String helperId,
    String prompt, {
    Duration timeout = kit.askTimeout,
    bool web = false,
    kit.AskSession? session,
    double? temperature,
    Map<String, dynamic>? jsonSchema,
    String jsonSchemaName = 'answer',
    ({kit.LocalModel? model})? localModel,
  }) async {
    if (localModel != null) {
      final approved = localModel.model;
      if (approved != null) await ensureLocalServer(approved);
      final current = kit.localModelOf(helperId, home);
      if (approved != current) {
        throw kit.HelperChanged(
          helperId,
          message: trf('{0} changed since you approved it', [helperId]),
        );
      }
    }
    return super.run(
      helperId,
      prompt,
      timeout: timeout,
      web: web,
      session: session,
      temperature: temperature,
      jsonSchema: jsonSchema,
      jsonSchemaName: jsonSchemaName,
    );
  }
}

Future<List<Map<String, dynamic>>> helperStates(String home, Map<String, String> environment) async {
  final states = await kit.discoverAskHelpers(
    home: home,
    environment: environment,
    appName: 'Maprisma Mail',
    fmt: trf,
    orderAutomatically: false,
  );
  return [
    for (final s in states)
      () {
        final id = s['id'] as String;
        final name = s['name'] as String;
        final server = kit.localModelOf(id, home);
        final modelServer = server != null;
        final note = s['note'] as String? ?? '';
        final bwrapMissing = note.contains('bubblewrap (bwrap)');
        return {
          ...s,
          'local': false,
          'model_server': modelServer,
          'server': server,
          'destination': helperDestination(name, server),
          'note': bwrapMissing ? note : (modelServer ? forwardWarning(name) : note),
        };
      }(),
  ];
}
