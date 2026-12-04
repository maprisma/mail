/// Ask AI's generic part: which coding agents are there and signed in, and
/// one run of one of them (the runner copied from Maprisma Theme's ask_ai.dart; the
/// helper table and pi/Hermes model detection from Maprisma Launcher's
/// ask_ai.dart).
///
/// - The agent has no tools (Claude Code, pi, Hermes) or a read-only sandbox
///   (Codex), which then runs in a bubblewrap jail that shows it no home
///   folder, only a new, empty config folder of its own (its sign-in file
///   alone is bound and written through), and no session bus.
/// - It runs as an argv subprocess (no shell) in a new empty private folder
///   (0700), in its own process group (`setsid`), with a time limit, a hard
///   cap on every file it writes (`prlimit --fsize`, RLIMIT_FSIZE 256 MiB), the
///   private folder checked against 64 MiB and its answer read up to 256 KiB.
/// - Sign-in is judged only by whether a credentials file exists or an API key
///   variable is set; their content is never read.
/// - Model servers on this PC (pi's loopback providers, Hermes's loopback default): run with
///   `--offline`; their port is used only when every listening socket on it
///   belongs to this user or a system service (asked from the kernel over
///   netlink sock_diag, as `ss` does); a server that does not answer is an error ("Ollama is
///   not running"), nothing is started for an Ask and the question is sent once; a model an Ask
///   loaded is unloaded again on request. Maprisma Mail never promises that a question stays
///   anywhere (`local` false for every helper, `model_server` true for these): every helper's
///   `destination` names where mail goes (pi/Hermes and the model server's address), shown with
///   the warning that the helper may pass it on to other services (for example a cloud model),
///   which Maprisma Mail cannot check; mail goes only to a destination the user approved.
/// - Every other agent of Maprisma's helpers catalog (helpers_catalog.dart) that
///   is installed: run by the catalog's `ask` argv (one answer on stdout, no
///   tools or read-only), the same private folder and limits; its sign-in is
///   not known here (an Ask shows it), `verified: false` ones are "(untested)".
library;

import '../i18n.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:maprisma_core_kit/ai.dart';
import 'package:maprisma_core_kit/files.dart' show chmodPath;
import 'package:maprisma_core_kit/process.dart';
import 'package:path/path.dart' as p;

import 'posix.dart';

const askTimeout = Duration(seconds: 240);
const maxAnswerBytes = 256 * 1024;
const agentFileMax = 256 * 1024 * 1024;
const workMax = 64 * 1024 * 1024;
const jailTmpfs = 64 * 1024 * 1024;

/// A short reason why an Ask did not get an answer.
final class AskError implements Exception {
  AskError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// One helper: how it runs without tools, how its sign-in is recognised.
typedef Helper = ({
  String id,
  String name,
  List<String> argv,
  List<String> files,
  List<String> env,
  String login,
  String note,
  // Codex can read files: it runs in bubblewrap with an empty home, where
  // the folders in `fresh` are new and empty (none of the real ones'
  // sessions, config or MCP setup) and only the files in `keep` (its
  // sign-in) are bound in from the real home, written through.
  ({List<String> fresh, List<String> keep})? jail,
  // Web search for wallpapers: these arguments of argv (`off`, its "no tools")
  // are swapped for `on` (only its web search and web fetch tools); null when
  // the helper has no web tools. A helper (local ones too) that gains web
  // search only needs this filled in.
  ({List<String> off, List<String> on})? web,
  // A helper of Maprisma's catalog run by its `ask` argv (null: one of the four
  // above, with their own stricter argv, sign-in check and special handling).
  CatalogHelper? catalog,
  // false: the catalog's entry was not tried with the agent yet ("(untested)").
  bool verified,
});

/// The helpers in the catalog's order: Claude Code, Codex, pi and Hermes with
/// their own handling ([ownHelpers]), every other entry with an `ask` as the
/// catalog runs it.
List<Helper> get helpers => helpersFrom(helpersCatalog());

List<Helper> helpersFrom(HelpersCatalog catalog) {
  final own = ownHelpers;
  final out = <Helper>[
    for (final e in catalog.helpers) own.where((h) => h.id == e.id).firstOrNull ?? catalogHelper(e),
  ];
  for (final h in own) {
    if (!out.any((o) => o.id == h.id)) out.add(h);
  }
  return out;
}

/// API key variables passed to a catalog helper (no other provider's key reaches it).
const catalogEnv = <String, List<String>>{
  'gemini': ['GEMINI_API_KEY', 'GOOGLE_API_KEY', 'GOOGLE_CLOUD_PROJECT', 'GOOGLE_CLOUD_LOCATION', 'GOOGLE_GENAI_USE_VERTEXAI'],
  'agy': ['GEMINI_API_KEY', 'GOOGLE_API_KEY'],
  'cursor-agent': ['CURSOR_API_KEY'],
  'copilot': ['COPILOT_GITHUB_TOKEN', 'GH_TOKEN', 'GITHUB_TOKEN'],
  'grok': ['XAI_API_KEY', 'GROK_API_KEY'],
  'omp': ['ANTHROPIC_API_KEY', 'OPENAI_API_KEY', 'GEMINI_API_KEY', 'OPENROUTER_API_KEY'],
  'openclaw': ['ANTHROPIC_API_KEY', 'OPENAI_API_KEY', 'OPENROUTER_API_KEY'],
};

Helper catalogHelper(CatalogHelper e) => (
  id: e.id,
  name: e.name,
  argv: e.argv,
  files: const [],
  env: catalogEnv[e.id] ?? const [],
  login: '',
  note: '',
  jail: null,
  web: null,
  catalog: e,
  verified: e.verified,
);

List<Helper> get ownHelpers => [
  (
    id: 'claude',
    name: 'Claude Code',
    argv: [
      'claude',
      '-p',
      '--tools',
      '',
      '--strict-mcp-config',
      '--no-session-persistence',
      '--disable-slash-commands',
      '--output-format',
      'text',
      '--settings',
      '{"disableAllHooks": true}',
    ],
    files: ['.claude/.credentials.json'],
    env: ['ANTHROPIC_API_KEY'],
    login: 'claude auth login',
    note: tr("No tools: it only reads what Maprisma Mail sends."),
    jail: null,
    web: (off: ['--tools', ''], on: ['--tools', 'WebSearch,WebFetch', '--allowedTools', 'WebSearch,WebFetch']),
    catalog: null,
    verified: true,
  ),
  (
    id: 'codex',
    name: 'Codex',
    argv: [
      'codex',
      'exec',
      '--sandbox',
      'read-only',
      '--skip-git-repo-check',
      // no session saved, no user config or rules, no web search
      '--ephemeral',
      '--ignore-user-config',
      '--ignore-rules',
      '-c',
      'web_search="disabled"',
      // no tools: it only answers
      for (final feature in codexOff) ...['--disable', feature],
      '--output-last-message',
      '{answer}',
      '-',
    ],
    files: ['.codex/auth.json'],
    env: ['OPENAI_API_KEY'],
    login: 'codex login',
    note: tr("Read-only sandbox, inside a bubblewrap jail that shows it none of your files."),
    jail: (fresh: ['.codex'], keep: ['.codex/auth.json']),
    web: null,
    catalog: null,
    verified: true,
  ),
  (
    id: 'pi',
    name: 'pi',
    argv: ['pi', '-p', '--no-session', '--no-tools', '--no-mcp', '--no-extensions', '--no-context-files', '--no-approve'],
    files: ['.pi/agent/auth.json'],
    env: ['ANTHROPIC_API_KEY', 'OPENAI_API_KEY', 'GEMINI_API_KEY'],
    login: 'pi',
    note: tr("No tools, MCP servers, extensions or project files."),
    jail: null,
    web: null,
    catalog: null,
    verified: true,
  ),
  (
    id: 'hermes',
    name: 'Hermes',
    argv: ['hermes', 'chat', '--query-file', '-', '--oneshot', '-t', 'todo', '--ignore-rules'],
    files: ['.hermes/auth.json'],
    env: ['OPENROUTER_API_KEY', 'ANTHROPIC_API_KEY', 'OPENAI_API_KEY'],
    login: 'hermes',
    note: tr("Only its in-memory task list: no files, terminal, web or MCP."),
    jail: null,
    web: null,
    catalog: null,
    verified: true,
  ),
];

/// Codex features turned off for an Ask: its tools (shell, exec, code mode,
/// images, browser, computer use, sleep, goals) and its integrations. Names
/// Codex 0.167 knows; an unknown name stops it, so only remove names here.
/// Checked live 2026-11-11: it can't run a command ("code-mode host is
/// disabled"). Its spawn_agent tool has no switch in 0.167; a spawned agent
/// has the same limits, and --ephemeral makes the spawn fail anyway.
const codexOff = [
  'shell_tool', 'unified_exec', 'shell_snapshot', 'code_mode_host', 'view_image', 'image_generation',
  'browser_use', 'computer_use', 'multi_agent', 'sleep_tool', 'goals', 'tool_suggest', 'apps', 'plugins',
  'hooks',
];

/// Whether the helper with this id (`pi:<provider>/<model>` too) can search the web.
bool canSearchWeb(String helperId) => helperFor(helperId)?.web != null;

/// [argv] with the helper's web tools instead of none (unchanged without).
List<String> withWebTools(Helper helper, List<String> argv) {
  final web = helper.web;
  if (web == null) return argv;
  for (var i = 0; i + web.off.length <= argv.length; i++) {
    var match = true;
    for (var j = 0; j < web.off.length && match; j++) {
      match = argv[i + j] == web.off[j];
    }
    if (match) return [...argv.sublist(0, i), ...web.on, ...argv.sublist(i + web.off.length)];
  }
  return argv;
}

Helper? helperFor(String id) {
  final base = id.startsWith('pi:') ? 'pi' : id;
  for (final h in helpers) {
    if (h.id == base) return h;
  }
  return null;
}

// --- local models ---------------------------------------------------------------------

typedef LocalModel = ({String provider, String model, String host, int port});

const localHosts = {'127.0.0.1', 'localhost', '::1'};

/// Ollama's port; a provider on it (or named so) is called Ollama when its server is down.
const ollamaPort = 11434;
final _name = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._:/@+-]{0,127}$');
final _notChat = RegExp(
  r'tts|whisper|embed|rerank|tokenizer|mmproj|clip|vae|diffusion|flux|sdxl|stable-?diffusion|speech|asr|vision-encoder',
  caseSensitive: false,
);

(String, int)? _localUrl(Object? value) {
  final url = Uri.tryParse('${value ?? ''}');
  if (url == null || !localHosts.contains(url.host)) return null;
  return (url.host, url.hasPort ? url.port : (url.scheme == 'https' ? 443 : 80));
}

/// Why an Ask on [m] cannot run while its server does not answer: "Ollama is not running" for a
/// provider on Ollama's port or named so, else "your model server (`provider`) is not running".
String serverDownMessage(LocalModel m) => m.port == ollamaPort || m.provider.toLowerCase().contains('ollama')
    ? tr("Ollama is not running")
    : trf("your model server ({0}) is not running", [m.provider]);

/// Where a question to [name] goes: the helper, and for one on a model server that server's
/// address ("pi · qwen3 through the model server “ollama” at 127.0.0.1:11434").
String helperDestination(String name, LocalModel? server) => server == null
    ? name
    : trf("{0} through the model server “{1}” at {2}", [name, server.provider, '${server.host.contains(':') ? '[${server.host}]' : server.host}:${server.port}']);

/// The warning shown with every destination (consent, the AI bar, the summary): Maprisma Mail
/// cannot see where a helper sends what it gets.
String forwardWarning(String helperName) => trf(
  "{0} may pass your question on to other services (for example a cloud model); Maprisma Mail cannot check this.",
  [helperName],
);

String localHelperId(LocalModel m) => 'pi:${m.provider}/${m.model}';
String localKey(LocalModel m) => '${m.host}|${m.port}|${m.model}';

/// pi's local chat models (~/.pi/agent/models.json, providers on loopback)
/// and its default provider and model (settings.json); bounded reads.
({List<LocalModel> local, String? provider, String? model}) piModels(String home) {
  Map? read(String name) {
    final bytes = Posix.instance.readRegular(p.join(home, '.pi/agent', name), 1024 * 1024, follow: false);
    if (bytes == null) return null;
    try {
      final data = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      return data is Map ? data : null;
    } on FormatException {
      return null;
    }
  }

  final local = <LocalModel>[];
  final providers = read('models.json')?['providers'];
  if (providers is Map) {
    for (final e in providers.entries) {
      final provider = '${e.key}';
      final conf = e.value;
      if (conf is! Map || !_name.hasMatch(provider)) continue;
      final where = _localUrl(conf['baseUrl']);
      if (where == null) continue;
      final seen = <String>{};
      final models = conf['models'];
      for (final m in models is List ? models : const []) {
        final id = m is Map ? '${m['id'] ?? ''}' : '$m';
        if (!_name.hasMatch(id) || _notChat.hasMatch(id) || !seen.add(id)) continue;
        local.add((provider: provider, model: id, host: where.$1, port: where.$2));
      }
    }
  }
  final settings = read('settings.json');
  final provider = settings?['defaultProvider'], model = settings?['defaultModel'];
  return (
    local: local.take(40).toList(),
    provider: provider is String && _name.hasMatch(provider) ? provider : null,
    model: model is String && _name.hasMatch(model) ? model : null,
  );
}

/// Hermes's default model (~/.hermes/config.yaml, a few YAML lines read by
/// indentation) and, when it runs on this PC, where.
({String? model, LocalModel? local}) hermesModel(String home) {
  final bytes = Posix.instance.readRegular(p.join(home, '.hermes/config.yaml'), 1024 * 1024, follow: false);
  if (bytes == null) return (model: null, local: null);
  String? model, provider;
  final apis = <String, String>{};
  final path = <(int, String)>[];
  for (final raw in utf8.decode(bytes, allowMalformed: true).split('\n')) {
    final line = raw.replaceAll('\t', '        ');
    final m = RegExp(r'^(\s*)([A-Za-z0-9_.-]+):\s*(.*?)\s*$').firstMatch(line);
    if (m == null || line.trimLeft().startsWith('#')) continue;
    final indent = m[1]!.length, key = m[2]!;
    var value = m[3]!;
    if (value.startsWith('"') || value.startsWith("'")) {
      final close = value.indexOf(value[0], 1);
      value = close > 0 ? value.substring(1, close) : value.substring(1);
    } else {
      final hash = value.indexOf(' #');
      if (hash >= 0) value = value.substring(0, hash).trimRight();
    }
    while (path.isNotEmpty && path.last.$1 >= indent) {
      path.removeLast();
    }
    final parents = [for (final (_, k) in path) k];
    if (parents.length == 1 && parents[0] == 'model') {
      if (key == 'default') model = value;
      if (key == 'provider') provider = value;
    } else if (parents.length == 2 && parents[0] == 'providers' && key == 'api') {
      apis[parents[1]] = value;
    }
    path.add((indent, key));
  }
  if (model == null || !_name.hasMatch(model)) return (model: null, local: null);
  final where = provider != null && _name.hasMatch(provider) ? _localUrl(apis[provider]) : null;
  return (model: model, local: where == null ? null : (provider: provider!, model: model, host: where.$1, port: where.$2));
}

/// Every supported agent: installed? signed in? (no tokens spent). Codex is
/// installed only when bubblewrap is there to jail it. A catalog helper counts
/// as signed in when installed (only an Ask can tell); `verified` false marks
/// an untested catalog entry.
Future<List<Map<String, dynamic>>> helperStates(String home, Map<String, String> environment) async {
  final all = helpers;
  // Every program looked for at once (`mise which` only for one mise has a shim for).
  final commands = {for (final h in all) h.argv.first}.toList();
  final paths = await Future.wait([for (final c in commands) findHelperCommand(c, home, environment)]);
  final found = <String, String?>{for (var i = 0; i < commands.length; i++) commands[i]: paths[i]};
  Future<bool> has(String program) async =>
      (found.containsKey(program) ? found[program] : found[program] = await findHelperCommand(program, home, environment)) != null;
  final jail = which('bwrap', environment) != null;
  final pi = await has('pi') ? piModels(home) : null;
  final hermes = await has('hermes') ? hermesModel(home) : null;
  final piLocalDefault = pi != null && pi.local.any((m) => m.provider == pi.provider && m.model == pi.model);
  final out = <Map<String, dynamic>>[];
  for (final h in all) {
    final installed = await has(h.argv.first) && (jail || h.jail == null);
    final signedIn =
        h.catalog != null ||
        h.env.any((e) => (environment[e] ?? '').isNotEmpty) ||
        h.files.any((f) => FileSystemEntity.typeSync(p.join(home, f), followLinks: false) != FileSystemEntityType.notFound);
    var name = h.name;
    // runs on a model server on this PC (needs no sign-in), but is never "local": an AI agent
    LocalModel? server;
    if (h.id == 'pi' && pi?.model != null) {
      name = 'pi · ${pi!.model}';
      server = piLocalDefault ? pi.local.firstWhere((m) => m.provider == pi.provider && m.model == pi.model) : null;
    } else if (h.id == 'hermes' && hermes?.model != null) {
      name = 'Hermes · ${hermes!.model}';
      server = hermes.local;
    }
    final modelServer = server != null;
    out.add({
      'id': h.id,
      'name': name,
      'installed': installed,
      'signed_in': installed && (signedIn || modelServer),
      'local': false,
      'model_server': modelServer,
      'server': server,
      'destination': helperDestination(name, server),
      'login': h.login,
      'note': h.jail != null && !jail && found[h.argv.first] != null
          ? 'Needs bubblewrap (bwrap) to run jailed.'
          : (modelServer ? forwardWarning(name) : h.note),
      'verified': h.verified,
    });
  }
  for (final m in pi?.local ?? const <LocalModel>[]) {
    if (m.provider == pi!.provider && m.model == pi.model) continue; // the "pi" entry already
    out.add({
      'id': localHelperId(m),
      'name': 'pi · ${m.model}',
      'installed': true,
      'signed_in': true,
      'local': false,
      'model_server': true,
      'server': m,
      'destination': helperDestination('pi · ${m.model}', m),
      'login': '',
      'note': forwardWarning('pi · ${m.model}'),
      'verified': true,
    });
  }
  return out;
}

/// The model server a helper runs on (on this PC), or null (an online agent, or unknown).
LocalModel? localModelOf(String? helperId, String home) {
  if (helperId == null) return null;
  if (helperId == 'pi' || helperId.startsWith('pi:')) {
    final pi = piModels(home);
    if (helperId == 'pi') {
      return pi.local.where((m) => m.provider == pi.provider && m.model == pi.model).firstOrNull;
    }
    return pi.local.where((m) => localHelperId(m) == helperId).firstOrNull;
  }
  if (helperId == 'hermes') return hermesModel(home).local;
  return null;
}

// --- who listens on a port (netlink sock_diag) ------------------------------------------

final _libc = DynamicLibrary.open('libc.so.6');
final _socket = _libc.lookupFunction<Int Function(Int, Int, Int), int Function(int, int, int)>('socket');
final _close = _libc.lookupFunction<Int Function(Int), int Function(int)>('close');
final _sendto = _libc
    .lookupFunction<
      IntPtr Function(Int, Pointer<Uint8>, Size, Int, Pointer<Uint8>, Uint32),
      int Function(int, Pointer<Uint8>, int, int, Pointer<Uint8>, int)
    >('sendto');
final _recv = _libc.lookupFunction<IntPtr Function(Int, Pointer<Uint8>, Size, Int), int Function(int, Pointer<Uint8>, int, int)>('recv');
final _setsockopt = _libc
    .lookupFunction<Int Function(Int, Int, Int, Pointer<Uint8>, Uint32), int Function(int, int, int, Pointer<Uint8>, int)>('setsockopt');
final _kill = _libc.lookupFunction<Int Function(Int, Int), int Function(int, int)>('kill');

const _netlinkDeadline = Duration(seconds: 2);
const _netlinkMaxSockets = 200000;

/// (family, owner uid) of every listening TCP socket on [port], IPv4 and
/// IPv6, from the kernel (NETLINK_SOCK_DIAG, as `ss`). Only a dump the kernel
/// ended (NLMSG_DONE with error 0) counts; anything else returns null.
List<(int, int)>? listeners(int port) {
  final fd = _socket(16 /* AF_NETLINK */, 2 /* SOCK_DGRAM */ | 0x80000 /* CLOEXEC */, 4 /* SOCK_DIAG */);
  if (fd < 0) return null;
  final buffer = calloc<Uint8>(65536);
  final addr = calloc<Uint8>(12);
  final tv = calloc<Uint8>(16);
  try {
    ByteData.sublistView(addr.asTypedList(12)).setUint16(0, 16, Endian.host); // nl_family
    final deadline = DateTime.now().add(_netlinkDeadline);
    final found = <(int, int)>[];
    var seq = 0;
    for (final family in const [2 /* AF_INET */, 10 /* AF_INET6 */]) {
      seq++;
      // nlmsghdr + inet_diag_req_v2 (family, TCP, no extensions, LISTEN only).
      final req = ByteData(16 + 56);
      req.setUint32(0, 72, Endian.host);
      req.setUint16(4, 20 /* SOCK_DIAG_BY_FAMILY */, Endian.host);
      req.setUint16(6, 0x1 | 0x300 /* REQUEST|DUMP */, Endian.host);
      req.setUint32(8, seq, Endian.host);
      req.setUint8(16, family);
      req.setUint8(17, 6 /* IPPROTO_TCP */);
      req.setUint32(20, 1 << 10 /* TCP_LISTEN */, Endian.host);
      buffer.asTypedList(72).setAll(0, req.buffer.asUint8List());
      if (_sendto(fd, buffer, 72, 0, addr, 12) != 72) return null;
      var done = false, count = 0;
      while (!done) {
        final left = deadline.difference(DateTime.now());
        if (left <= Duration.zero) return null;
        final t = ByteData.sublistView(tv.asTypedList(16));
        t.setInt64(0, left.inSeconds, Endian.host);
        t.setInt64(8, left.inMicroseconds % 1000000, Endian.host);
        if (_setsockopt(fd, 1 /* SOL_SOCKET */, 20 /* SO_RCVTIMEO */, tv, 16) != 0) return null;
        final n = _recv(fd, buffer, 65536, 0);
        if (n <= 0) return null;
        final data = ByteData.sublistView(Uint8List.fromList(buffer.asTypedList(n)));
        var offset = 0;
        while (offset + 16 <= n) {
          final length = data.getUint32(offset, Endian.host);
          final kind = data.getUint16(offset + 4, Endian.host);
          final flags = data.getUint16(offset + 6, Endian.host);
          final gotSeq = data.getUint32(offset + 8, Endian.host);
          if (length < 16 || offset + length > n || gotSeq != seq) return null;
          if (flags & 0x10 != 0) return null; // NLM_F_DUMP_INTR: may have missed sockets
          if (kind == 3) {
            // NLMSG_DONE: complete only with error 0.
            if (length < 20 || data.getInt32(offset + 16, Endian.host) != 0) return null;
            done = true;
            break;
          }
          if (kind != 20 || length < 16 + 72) return null;
          final msg = offset + 16;
          final sport = data.getUint16(msg + 4, Endian.big);
          final uid = data.getUint32(msg + 64, Endian.host);
          if (++count > _netlinkMaxSockets) return null;
          if (data.getUint8(msg + 1) == 10 && sport == port) found.add((family, uid));
          offset += (length + 3) & ~3;
        }
      }
    }
    return found;
  } finally {
    calloc.free(buffer);
    calloc.free(addr);
    calloc.free(tv);
    _close(fd);
  }
}

const systemUidMax = 999;

/// Whether every socket listening on [port] is this user's or a system
/// service's: null when nothing listens, false when another person's
/// account does or the kernel's list was not complete.
bool? portIsTrusted(int port, {List<(int, int)>? Function(int)? lister}) {
  final found = (lister ?? listeners)(port);
  if (found == null) return false;
  if (found.isEmpty) return null;
  final mine = Posix.instance.uid;
  return found.every((l) => l.$2 == mine || l.$2 <= systemUidMax);
}

Future<bool> _portOpen(String host, int port) async {
  try {
    final s = await Socket.connect(host, port, timeout: const Duration(milliseconds: 500));
    s.destroy();
    return true;
  } on Object {
    return false;
  }
}

/// One small JSON request to a loopback model server: HTTP/1.0, one 3 s
/// deadline for all of it, the reply capped at 1 MiB; null on any failure,
/// and when the port is not provably the user's own.
Future<Object?> localJson(String method, String host, int port, String path, [Object? body]) async {
  if (!localHosts.contains(host) || port <= 0 || port >= 65536) return null;
  if (portIsTrusted(port) != true) return null;
  final data = body == null ? const <int>[] : utf8.encode(jsonEncode(body));
  final head =
      '$method $path HTTP/1.0\r\nHost: $host\r\nAccept: application/json\r\n'
      '${body == null ? '' : 'Content-Type: application/json\r\nContent-Length: ${data.length}\r\n'}'
      'Connection: close\r\n\r\n';
  final reply = BytesBuilder(copy: false);
  Socket? socket;
  try {
    final work = () async {
      socket = await Socket.connect(host, port, timeout: const Duration(seconds: 3));
      socket!.add([...utf8.encode(head), ...data]);
      await for (final chunk in socket!) {
        reply.add(chunk);
        if (reply.length > 1024 * 1024) throw FormatException(tr("too large"));
      }
    }();
    await work.timeout(const Duration(seconds: 3));
  } on Object {
    socket?.destroy();
    return null;
  }
  socket?.destroy();
  final bytes = reply.takeBytes();
  var split = -1;
  for (var i = 0; i + 3 < bytes.length; i++) {
    if (bytes[i] == 13 && bytes[i + 1] == 10 && bytes[i + 2] == 13 && bytes[i + 3] == 10) {
      split = i;
      break;
    }
  }
  if (split < 0) return null;
  final lines = latin1.decode(bytes.sublist(0, split)).split('\r\n');
  final status = lines.first.split(' ');
  if (status.length < 2 || !status[0].startsWith('HTTP/1.')) return null;
  final code = int.tryParse(status[1]);
  if (code == null || code >= 300) return null;
  var payload = bytes.sublist(split + 4);
  if (lines.skip(1).any((l) => l.toLowerCase().startsWith('transfer-encoding:') && l.toLowerCase().contains('chunked'))) {
    final un = unchunk(payload);
    if (un == null) return null;
    payload = un;
  }
  final text = utf8.decode(payload, allowMalformed: true);
  if (text.trim().isEmpty) return const {};
  try {
    return jsonDecode(text);
  } on FormatException {
    return null;
  }
}

/// A chunked body, parsed by offsets with a chunk count cap; null if malformed.
Uint8List? unchunk(Uint8List payload, {int maxChunks = 4096}) {
  final out = BytesBuilder(copy: false);
  var pos = 0;
  for (var n = 0; n < maxChunks; n++) {
    var end = -1;
    for (var i = pos; i + 1 < payload.length; i++) {
      if (payload[i] == 13 && payload[i + 1] == 10) {
        end = i;
        break;
      }
    }
    if (end < 0) return null;
    final sizeText = latin1.decode(payload.sublist(pos, end)).split(';').first.trim();
    final size = int.tryParse(sizeText, radix: 16);
    if (size == null || size < 0) return null;
    if (size == 0) return out.takeBytes();
    final start = end + 2;
    if (payload.length < start + size + 2) return null;
    out.add(payload.sublist(start, start + size));
    pos = start + size + 2;
  }
  return null;
}

/// (kind, loaded?) of a local model on its server: "llama" (llama.cpp
/// router) or "ollama"; loaded null when it cannot be told.
Future<(String?, bool?)> localState(LocalModel m) async {
  final routed = await localJson('GET', m.host, m.port, '/models');
  if (routed is Map && routed['data'] is List && (routed['data'] as List).any((e) => e is Map && e.containsKey('status'))) {
    final entry = (routed['data'] as List).whereType<Map>().where((e) => e['id'] == m.model).firstOrNull;
    if (entry == null) return ('llama', null);
    final status = entry['status'];
    final value = status is Map ? status['value'] : status;
    return ('llama', value is String ? const {'loaded', 'loading', 'sleeping'}.contains(value) : null);
  }
  final running = await localJson('GET', m.host, m.port, '/api/ps');
  if (running is Map && running['models'] is List) {
    final names = {for (final e in (running['models'] as List).whereType<Map>()) '${e['name'] ?? e['model'] ?? ''}'};
    return ('ollama', names.contains(m.model) || names.contains('${m.model}:latest'));
  }
  return (null, null);
}

// --- running a helper -------------------------------------------------------------------

const passedEnv = [
  'PATH',
  'LANG',
  'LC_ALL',
  'LC_MESSAGES',
  'LC_CTYPE',
  'TERM',
  'USER',
  'LOGNAME',
  'TZ',
  'HTTPS_PROXY',
  'HTTP_PROXY',
  'NO_PROXY',
  'ALL_PROXY',
  'https_proxy',
  'http_proxy',
  'no_proxy',
  'all_proxy',
  'SSL_CERT_FILE',
  'SSL_CERT_DIR',
];

/// Only what an agent needs: no other provider's key, no session secrets.
Map<String, String> helperEnv(Helper h, Map<String, String> environment, String home) => {
  for (final k in passedEnv)
    if (environment[k] != null) k: environment[k]!,
  'HOME': home,
  for (final k in h.env)
    if ((environment[k] ?? '').isNotEmpty) k: environment[k]!,
};

/// The agent's real program (a mise shim needs mise's own writable state,
/// which the jail does not have).
Future<String?> realBinary(String command, Map<String, String> environment) async {
  final found = which(command, environment);
  if (found == null) return null;
  String real;
  try {
    real = File(found).resolveSymbolicLinksSync();
  } on FileSystemException {
    return null;
  }
  if (p.basename(real) == 'mise') {
    final mise = real; // the shim is mise itself
    final out = (await readBoundedText(
      // by name: [command] may be the shim's own path
      [mise, 'which', p.basename(command)],
      maxBytes: 4096,
      timeout: const Duration(seconds: 10),
      environment: environment,
      includeParentEnvironment: false,
    ))?.trim();
    if (out == null || out.isEmpty || !FileSystemEntity.isFileSync(out)) return null;
    return File(out).resolveSymbolicLinksSync();
  }
  return real;
}

/// argv inside bubblewrap: the system read-only, an empty home with only the
/// agent's own folders (new and empty, its sign-in bound in and written through),
/// the private work folder, the network; no session bus.
Future<List<String>> jailArgv(Helper h, List<String> argv, String work, String home, Map<String, String> environment) async {
  final binary = await realBinary(argv.first, environment);
  if (binary == null) throw AskError(tr("helper not found"));
  final bwrap = which('bwrap', environment);
  if (bwrap == null) throw AskError(tr("bubblewrap (bwrap) is needed for this helper"));
  final jail = h.jail!;
  final args = [
    bwrap,
    '--ro-bind',
    '/usr',
    '/usr',
    '--ro-bind',
    '/etc',
    '/etc',
    '--symlink',
    'usr/lib',
    '/lib',
    '--symlink',
    'usr/lib64',
    '/lib64',
    '--symlink',
    'usr/bin',
    '/bin',
    '--symlink',
    'usr/bin',
    '/sbin',
    '--unshare-pid',
    '--proc',
    '/proc',
    '--dev',
    '/dev',
    '--size',
    '$jailTmpfs',
    '--tmpfs',
    '/tmp',
    '--ro-bind-try',
    '/run/systemd/resolve',
    '/run/systemd/resolve',
    '--size',
    '$jailTmpfs',
    '--tmpfs',
    home,
    '--bind',
    work,
    work,
  ];
  if (p.isWithin(home, binary)) {
    // Its install folder (mise keeps every version under installs/); a
    // program right in the home folder is bound alone, never the home.
    final installs = p.join(home, '.local/share/mise/installs');
    var root = p.isWithin(installs, binary) ? installs : p.dirname(binary);
    // Never a folder that is, holds or lies inside the agent's own folders (a codex installed as
    // ~/.codex/codex would otherwise bring the real config.toml, MCP servers, history): then only
    // the program file itself is bound.
    final private = [for (final name in [...jail.fresh, ...jail.keep]) p.join(home, name)];
    if (p.equals(root, home) ||
        p.isWithin(root, home) ||
        private.any((f) => p.equals(root, f) || p.isWithin(f, root) || p.isWithin(root, f))) {
      root = binary;
    }
    args.addAll(['--ro-bind', root, root]);
  }
  // Its own folders new and empty on the jail's home (a tmpfs): nothing of
  // the real ones (old sessions, config, MCP servers) is there to read.
  for (final name in jail.fresh) {
    args.addAll(['--perms', '0700', '--dir', p.join(home, name)]);
  }
  for (final name in jail.keep) {
    final path = p.join(home, name);
    if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.file) {
      args.addAll(['--bind', path, path]);
    }
  }
  args.addAll(['--unsetenv', 'DBUS_SESSION_BUS_ADDRESS']);
  args.addAll(['--setenv', 'HOME', home, '--die-with-parent', '--new-session', '--chdir', work, '--', binary, ...argv.skip(1)]);
  return args;
}

/// Removes the Ask's private folder. overlayfs leaves its work folder
/// unreadable (mode 000), so `chmod -R u+rwx` gives the owner access back
/// first, then `rm -rf` removes it: separate processes (argv only; neither
/// follows a link inside the tree), each with a time limit, so a huge tree
/// never holds up the core. What is left after the limit stays in the temp
/// folder (never fatal).
Future<void> removeWork(String work) async {
  if (!work.startsWith('/') || FileSystemEntity.typeSync(work, followLinks: false) != FileSystemEntityType.directory) {
    return;
  }
  await runBounded(['chmod', '-R', 'u+rwx', '--', work], timeout: const Duration(seconds: 30));
  await runBounded(['rm', '-rf', '--', work], timeout: const Duration(seconds: 30));
}

/// All regular files in [folder] together (links not followed); too many
/// entries count as too large. Streamed one folder at a time, stopping at
/// [maxEntries]; an unreadable folder (overlayfs' work folder) is skipped.
Future<int> folderSize(String folder, {int maxEntries = 2000}) async {
  var total = 0, seen = 0;
  final stack = [folder];
  while (stack.isNotEmpty) {
    try {
      await for (final e in Directory(stack.removeLast()).list(followLinks: false)) {
        if (++seen > maxEntries) return workMax + 1;
        if (e is Directory) {
          stack.add(e.path);
        } else if (e is File) {
          try {
            total += (await e.stat()).size;
          } on FileSystemException {
            continue;
          }
        }
      }
    } on FileSystemException {
      continue;
    }
  }
  return total;
}

/// One Ask at a time: the agent in a private folder, bounded in time,
/// output and disk; the loads of models on this PC's model servers tracked (a server is never
/// started for an Ask).
final class AskRunner {
  AskRunner({required this.home, required this.environment});
  final String home;
  final Map<String, String> environment;

  Process? _running;
  var _cancelled = false;
  bool get busy => _busy;
  var _busy = false;

  /// Models an Ask loaded: key -> server kind ("llama"/"ollama"), null
  /// while an Ask is still loading it.
  final owned = <String, (LocalModel, String?)>{};
  Future<void> _unloading = Future.value();

  void cancel() {
    _cancelled = true;
    final proc = _running;
    if (proc != null) _killGroup(proc);
  }

  static void _killGroup(Process proc) {
    if (_kill(-proc.pid, 9) != 0) proc.kill(ProcessSignal.sigkill);
  }

  /// One answer from [helperId] for [prompt]; throws [AskError].
  /// [web]: the helper may search and read the web (only helpers with web
  /// tools, see [Helper.web]); otherwise it has none.
  /// [localModel]: when provided (including `(model: null)` for a non-model-server helper),
  /// uses that already-verified destination directly instead of re-reading pi/Hermes config files.
  Future<String> run(
    String helperId,
    String prompt, {
    Duration timeout = askTimeout,
    bool web = false,
    ({LocalModel? model})? localModel,
  }) async {
    if (_busy) throw AskError(tr("another Ask is running"));
    _busy = true;
    _cancelled = false;
    try {
      final helper = helperFor(helperId);
      if (helper == null) throw AskError(tr("unknown helper"));
      final local = localModel != null ? localModel.model : localModelOf(helperId, home);
      if (helper.id == 'pi' && helperId != 'pi' && local == null) throw AskError(tr("unknown helper"));
      final extra = <String>[];
      bool? before;
      if (local != null) {
        await _unloading; // an unload in flight ends first
        before = await _portOpen(local.host, local.port) ? (await localState(local)).$2 : false;
        if (before == false) owned.putIfAbsent(localKey(local), () => (local, null));
        try {
          await ensureLocalServer(local);
        } on AskError {
          await _remember(local, before);
          rethrow;
        }
        if (helper.id == 'pi') extra.addAll(['--offline', '--provider', local.provider, '--model', local.model]);
      }
      try {
        return await _runHelper(helper, extra, prompt, timeout, web: web && helper.web != null);
      } finally {
        if (local != null) await _remember(local, before);
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _remember(LocalModel m, bool? before) async {
    if (before != false) return;
    final (kind, now) = await localState(m);
    final key = localKey(m);
    if (kind != null && now == true) {
      owned[key] = (m, kind);
    } else if (owned[key]?.$2 == null) {
      owned.remove(key); // it never loaded
    }
  }

  /// Unloads every model an Ask loaded, except [keep] (a localKey); a failed
  /// unload stays recorded and is tried again. Never during an Ask.
  Future<List<String>> release({String? keep}) {
    final done = <String>[];
    final job = _unloading.then((_) async {
      if (_busy) return;
      for (final e in owned.entries.toList()) {
        if (e.key == keep) continue;
        final m = e.value.$1;
        final kind = e.value.$2 ?? (await localState(m)).$1;
        final reply = switch (kind) {
          'llama' => await localJson('POST', m.host, m.port, '/models/unload', {'model': m.model}),
          'ollama' => await localJson('POST', m.host, m.port, '/api/generate', {'model': m.model, 'prompt': '', 'keep_alive': 0}),
          _ => null,
        };
        if (reply != null) {
          owned.remove(e.key);
          done.add(e.key);
        }
      }
    });
    _unloading = job.catchError((_) {});
    return job.then((_) => done, onError: (_) => done);
  }

  /// The model's server answers and is the user's (or a system service's); otherwise an error
  /// ("Ollama is not running"). Nothing is started for an Ask (no `systemctl --user start`).
  Future<void> ensureLocalServer(LocalModel m) async {
    if (!await _portOpen(m.host, m.port)) throw AskError(serverDownMessage(m));
    if (portIsTrusted(m.port) != true) throw AskError(trf("port {0} is not your model server: not used", [m.port]));
  }

  Future<String> _runHelper(Helper helper, List<String> extra, String prompt, Duration timeout, {bool web = false}) async {
    final setsid = which('setsid', environment), prlimit = which('prlimit', environment);
    if (setsid == null || prlimit == null) throw AskError(tr("setsid and prlimit (util-linux) are needed"));
    final binary = await findHelperCommand(helper.argv.first, home, environment);
    if (binary == null) throw AskError(tr("not installed"));
    final catalog = helper.catalog;
    // A catalog helper reads the prompt from stdin only, never from argv (which /proc shows).
    final work = Directory.systemTemp.createTempSync('maprisma-mail-ask-').path;
    chmodPath(work, 448);
    final answerFile = p.join(work, 'answer.txt');
    Process? process;
    try {
      List<String> argv;
      if (catalog != null) {
        try {
          argv = catalogAskArgv(catalog, binary);
        } on ArgumentError {
          throw AskError('this helper cannot read the question from stdin');
        }
      } else {
        argv = [binary, ...[for (final a in helper.argv) a == '{answer}' ? answerFile : a].skip(1), ...extra];
        if (web) argv = withWebTools(helper, argv);
        if (helper.jail != null) argv = await jailArgv(helper, argv, work, home, environment);
      }
      // Its own process group (setsid execs it, so pid = group), and a hard
      // cap on every file it writes, inherited by all it starts.
      final full = [setsid, prlimit, '--fsize=$agentFileMax:$agentFileMax', '--', ...argv];
      if (_cancelled) throw AskError('cancelled');
      process = _running = await Process.start(
        full.first,
        full.sublist(1),
        workingDirectory: work,
        environment: helperEnv(helper, environment, home),
        includeParentEnvironment: false,
      );
      final proc = process;
      // A cancel while it was starting (no process to kill yet): the prompt never goes to it.
      if (_cancelled) {
        _killGroup(proc);
        await proc.exitCode;
        throw AskError('cancelled');
      }
      final out = BytesBuilder(copy: false);
      var errTail = <int>[];
      var errBytes = 0;
      var tooLong = false;
      final outDone = proc.stdout
          .listen((chunk) {
            if (out.length + chunk.length > maxAnswerBytes) {
              tooLong = true;
              _killGroup(proc);
            } else {
              out.add(chunk);
            }
          })
          .asFuture<void>()
          .catchError((_) {});
      final errDone = proc.stderr
          .listen((chunk) {
            errBytes += chunk.length;
            if (errBytes > maxAnswerBytes) {
              tooLong = true;
              _killGroup(proc);
              return;
            }
            errTail = [...errTail, ...chunk];
            if (errTail.length > 4096) errTail = errTail.sublist(errTail.length - 4096);
          })
          .asFuture<void>()
          .catchError((_) {});
      proc.stdin.done.ignore();
      try {
        proc.stdin.add(catalog != null ? catalogAskStdin(prompt, helper: catalog) : utf8.encode(prompt));
      } on Object {
        // it went away; its exit code says how
      }
      unawaited(proc.stdin.close().catchError((_) {}));
      int? code;
      unawaited(proc.exitCode.then((c) => code = c));
      final started = DateTime.now();
      while (code == null) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (code != null) break;
        if (_cancelled) {
          _killGroup(proc);
          await proc.exitCode;
          throw AskError('cancelled');
        }
        if (DateTime.now().difference(started) > timeout) {
          _killGroup(proc);
          await proc.exitCode;
          throw AskError(tr("no answer in time"));
        }
        if (tooLong || _fileSize(answerFile) > maxAnswerBytes || await folderSize(work) > workMax) {
          _killGroup(proc);
          await proc.exitCode;
          throw AskError(tr("the answer is too long"));
        }
      }
      // Leftovers of its group (anything it started) go too.
      _kill(-proc.pid, 9);
      await outDone.timeout(const Duration(seconds: 2), onTimeout: () {});
      await errDone.timeout(const Duration(seconds: 2), onTimeout: () {});
      if (_cancelled) throw AskError('cancelled');
      if (tooLong || _fileSize(answerFile) > maxAnswerBytes) throw AskError(tr("the answer is too long"));
      String text;
      if (FileSystemEntity.typeSync(answerFile, followLinks: false) != FileSystemEntityType.notFound) {
        final bytes = Posix.instance.readRegular(answerFile, maxAnswerBytes, follow: false);
        if (bytes == null) throw AskError(tr("the answer file is not a regular file within the size limit"));
        text = utf8.decode(bytes, allowMalformed: true);
      } else {
        text = utf8.decode(out.takeBytes(), allowMalformed: true);
      }
      if (code != 0 && text.trim().isEmpty) {
        var tail = utf8.decode(errTail, allowMalformed: true).trim();
        if (tail.length > 400) tail = tail.substring(tail.length - 400);
        throw AskError(tail.isEmpty ? trf('exit {0}', [code]) : tail);
      }
      if (catalog != null) {
        // agy answers in stream-json: only its final result event's response is the answer
        try {
          text = catalogAskAnswer(catalog, text);
        } on StateError catch (e) {
          throw AskError(e.message);
        } on FormatException {
          throw AskError('no answer');
        }
      }
      return text;
    } on ProcessException catch (e) {
      throw AskError(e.message);
    } finally {
      final proc = process;
      if (proc != null) _kill(-proc.pid, 9); // whatever went wrong, the agent does not outlive the Ask
      _running = null;
      await removeWork(work);
    }
  }

  static int _fileSize(String path) {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return 0;
    if (type != FileSystemEntityType.file) return maxAnswerBytes + 1; // replaced by a link or folder
    try {
      return File(path).lengthSync();
    } on FileSystemException {
      return maxAnswerBytes + 1;
    }
  }
}
