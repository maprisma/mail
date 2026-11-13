/// Runs `omamail serve` for the app: one process at a time, stdout for the protocol, stderr
/// kept as a bounded log only (never shown verbatim, never parsed), the `system.info`
/// handshake (protocol 1, apiVersion 7), and a restart with back-off when it ends unasked.
///
/// The backend ends by itself when its stdin closes (it drains accepted work first), so it
/// cannot outlive the app: when the app dies, the pipe closes.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import '../rpc/client.dart';
import '../rpc/wire.dart';

/// What the app speaks (omamail backend-api.json).
const expectedProtocol = 1;
const expectedApiVersion = 7;

enum BackendPhase { stopped, starting, ready, restarting, failed }

final class BackendState {
  const BackendState(this.phase, {this.reason = '', this.version = '', this.restarts = 0});
  final BackendPhase phase;

  /// Why it failed or restarts: a static code (`backend_missing`, `backend_api_mismatch`, …).
  final String reason;
  final String version;
  final int restarts;
  bool get ready => phase == BackendPhase.ready;
  @override
  String toString() => 'BackendState(${phase.name}${reason.isEmpty ? '' : ', $reason'})';
}

/// Starts processes; tests give a fake.
typedef ProcessStarter = Future<Process> Function(String executable, List<String> arguments, Map<String, String> environment);

Future<Process> _startProcess(String executable, List<String> arguments, Map<String, String> environment) =>
    Process.start(executable, arguments, environment: environment, includeParentEnvironment: true);

/// Starts with exactly [environment] (nothing inherited): the contract and end-to-end tests.
Future<Process> isolatedStarter(String executable, List<String> arguments, Map<String, String> environment) =>
    Process.start(executable, arguments, environment: environment, includeParentEnvironment: false);

/// The handshake's verdict on a `system.info` result: null when fine, else the reason.
String? handshakeProblem(Object? info) {
  if (info is! Map) return 'backend_handshake_invalid';
  if (info['name'] != 'omamail') return 'backend_not_omamail';
  if (info['protocol'] != expectedProtocol) return 'backend_protocol_mismatch';
  if (info['apiVersion'] != expectedApiVersion) return 'backend_api_mismatch';
  return null;
}

final class BackendSupervisor {
  BackendSupervisor({
    required this.executable,
    this.environment = const {},
    ProcessStarter? starter,
    this.restartDelays = const [Duration(milliseconds: 500), Duration(seconds: 1), Duration(seconds: 2), Duration(seconds: 5), Duration(seconds: 10), Duration(seconds: 30)],
    this.healthyAfter = const Duration(seconds: 60),
    this.handshakeTimeout = const Duration(seconds: 15),
    this.logLimit = 64 * 1024,
  }) : _starter = starter ?? _startProcess;

  final String? executable;
  final Map<String, String> environment;
  final ProcessStarter _starter;
  final List<Duration> restartDelays;
  final Duration healthyAfter, handshakeTimeout;
  final int logLimit;

  Process? _process;
  RpcClient? _client;
  BackendState _state = const BackendState(BackendPhase.stopped);
  final _states = StreamController<BackendState>.broadcast(sync: true);
  final _notifications = StreamController<RpcNotification>.broadcast(sync: true);
  final _log = ListQueue<String>();
  int _logBytes = 0;
  int _restarts = 0, _failuresInRow = 0;
  bool _stopping = false;
  Timer? _restartTimer;
  DateTime? _readyAt;
  Map<String, dynamic> info = const {};
  Completer<void> _readyGate = Completer<void>();

  BackendState get state => _state;
  Stream<BackendState> get states => _states.stream;

  /// Every backend notification, across restarts.
  Stream<RpcNotification> get notifications => _notifications.stream;

  /// The last lines the backend wrote to stderr (bounded; for diagnostics only).
  List<String> get log => List.unmodifiable([..._log, if (_partial.isNotEmpty) _partial]);

  /// Completes when the backend is ready (again).
  Future<void> get ready => _readyGate.future;

  void _set(BackendState s) {
    _state = s;
    // Before telling anyone: a listener may call right away (the stream is synchronous).
    if (!s.ready && _readyGate.isCompleted) _readyGate = Completer<void>();
    if (s.ready && !_readyGate.isCompleted) _readyGate.complete();
    _states.add(s);
  }

  /// Starts the backend and waits for its handshake. Never throws: see [state].
  Future<BackendState> start() async {
    _stopping = false;
    if (_process != null) return _state;
    final exe = executable;
    if (exe == null || !File(exe).existsSync()) {
      _set(const BackendState(BackendPhase.failed, reason: 'backend_missing'));
      return _state;
    }
    _set(BackendState(_restarts == 0 ? BackendPhase.starting : BackendPhase.restarting, restarts: _restarts));
    final Process process;
    try {
      process = await _starter(exe, const ['serve'], environment);
    } on Object {
      return _crashed('backend_start_failed');
    }
    _process = process;
    final client = RpcClient(
      lines: process.stdout.transform(const BoundedLines()),
      write: (frame) => process.stdin.write(frame),
    );
    _client = client;
    client.notifications.listen(_notifications.add);
    // A broken stream (a malformed or oversized frame) ends the client while the process may
    // live on: that backend is useless, so it goes and the restart follows from its exit.
    unawaited(client.closed.then((_) => _clientClosed(process, client), onError: (_) => _clientClosed(process, client)));
    process.stdin.done.then((_) {}, onError: (_) {});
    _partial = '';
    process.stderr.transform(const Utf8Decoder(allowMalformed: true)).listen(_logChunk, onError: (_) {});
    unawaited(process.exitCode.then((code) => _exited(process, code)));
    try {
      final result = await client.call('system.info', const {}, handshakeTimeout);
      final problem = handshakeProblem(result);
      if (problem != null) {
        // A wrong backend is not restarted: it would be just as wrong next time.
        _stopping = true;
        _kill(process);
        _set(BackendState(BackendPhase.failed, reason: problem));
        return _state;
      }
      info = Map<String, dynamic>.from(result as Map);
    } on RpcError {
      // The exit handler schedules the restart.
      if (identical(_process, process)) _kill(process);
      return _state;
    }
    _readyAt = DateTime.now();
    _set(BackendState(BackendPhase.ready, version: '${info['version'] ?? ''}', restarts: _restarts));
    return _state;
  }

  /// The unfinished last stderr line, at most [logLimit] (its tail).
  String _partial = '';

  /// stderr in chunks: lines go to the ring; an unfinished line is bounded too, so a backend
  /// writing without newlines cannot grow the app's memory.
  void _logChunk(String chunk) {
    final pieces = chunk.split('\n');
    for (var i = 0; i < pieces.length - 1; i++) {
      _logLine(_bounded(_partial + pieces[i]));
      _partial = '';
    }
    _partial = _bounded(_partial + pieces.last);
  }

  String _bounded(String text) => text.length > logLimit ? text.substring(text.length - logLimit) : text;

  void _clientClosed(Process process, RpcClient client) {
    if (!identical(_client, client) || !identical(_process, process) || _stopping) return;
    _client = null;
    _set(BackendState(BackendPhase.restarting, reason: 'backend_stream_broken', restarts: _restarts));
    _kill(process);
    // One that ignores SIGTERM is killed for good; its exit then schedules the restart.
    Timer(const Duration(seconds: 3), () {
      if (identical(_process, process)) {
        try {
          process.kill(ProcessSignal.sigkill);
        } on Object {
          // gone
        }
      }
    });
  }

  void _logLine(String line) {
    _log.add(line);
    _logBytes += line.length;
    while (_logBytes > logLimit && _log.isNotEmpty) {
      _logBytes -= _log.removeFirst().length;
    }
  }

  void _exited(Process process, int code) {
    if (!identical(_process, process)) return;
    _process = null;
    _client?.close();
    _client = null;
    if (_stopping) {
      if (_state.phase != BackendPhase.failed) _set(const BackendState(BackendPhase.stopped));
      return;
    }
    _crashed('backend_exited');
  }

  BackendState _crashed(String reason) {
    _process = null;
    if (_stopping) return _state;
    final healthy = _readyAt != null && DateTime.now().difference(_readyAt!) >= healthyAfter;
    _failuresInRow = healthy ? 1 : _failuresInRow + 1;
    _readyAt = null;
    if (_failuresInRow > restartDelays.length * 2) {
      _set(BackendState(BackendPhase.failed, reason: reason, restarts: _restarts));
      return _state;
    }
    final delay = restartDelays[(_failuresInRow - 1).clamp(0, restartDelays.length - 1)];
    _set(BackendState(BackendPhase.restarting, reason: reason, restarts: _restarts));
    _restartTimer?.cancel();
    _restartTimer = Timer(delay, () {
      _restarts++;
      unawaited(start());
    });
    return _state;
  }

  void _kill(Process process) {
    try {
      process.kill(ProcessSignal.sigterm);
    } on Object {
      // gone already
    }
  }

  /// Calls [method] on the running backend; waits up to [wait] for a (re)start first.
  Future<Object?> call(String method, [Map<String, Object?> params = const {}, Duration? timeout]) async {
    var client = _client;
    if (client == null || !_state.ready) {
      if (_state.phase == BackendPhase.failed || _state.phase == BackendPhase.stopped) {
        throw RpcError(RpcError.gone, _state.reason.isEmpty ? 'backend_unavailable' : _state.reason, method);
      }
      await ready.timeout(const Duration(seconds: 20), onTimeout: () => throw RpcError(RpcError.gone, 'backend_unavailable', method));
      client = _client;
      if (client == null) throw RpcError(RpcError.gone, 'backend_unavailable', method);
    }
    return client.call(method, params, timeout);
  }

  Future<Map<String, dynamic>> callMap(String method, [Map<String, Object?> params = const {}, Duration? timeout]) async {
    final result = await call(method, params, timeout);
    if (result is Map) return Map<String, dynamic>.from(result);
    if (result == null) return const {};
    throw RpcError(-32603, 'unexpected_result', method);
  }

  Future<List<BatchAnswer>> batch(List<BatchCall> calls) async {
    final client = _client;
    if (client == null || !_state.ready) {
      return [for (final c in calls) BatchAnswer(null, RpcError(RpcError.gone, 'backend_unavailable', c.method))];
    }
    return client.batch(calls);
  }

  /// `system.quit` (accepted work drains), then the end of stdin; killed after [grace].
  Future<void> stop({Duration grace = const Duration(seconds: 5)}) async {
    _stopping = true;
    _restartTimer?.cancel();
    final process = _process;
    if (process == null) {
      _set(const BackendState(BackendPhase.stopped));
      return;
    }
    try {
      await _client?.call('system.quit', const {}, const Duration(seconds: 2));
    } on Object {
      // it may be gone already
    }
    try {
      await process.stdin.close();
    } on Object {
      // closed
    }
    await process.exitCode.timeout(grace, onTimeout: () {
      process.kill(ProcessSignal.sigkill);
      return -9;
    });
  }

  /// For tests: the current process' pid.
  int? get pid => _process?.pid;
}
