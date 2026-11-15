/// The JSON-RPC client for `omamail serve`: string ids, deadlines, batches of at most 128,
/// `transport.chunk` reassembly, and upload.begin/append/request.upload for parameters larger
/// than one frame. Replies can arrive in any order and are matched by id.
library;

import 'dart:async';
import 'dart:convert';

import 'wire.dart';

/// A JSON-RPC error answer (`code`, static `message`, e.g. -32000 `mail_auth_failed`).
final class RpcError implements Exception {
  RpcError(this.code, this.message, [this.method, this.data]);
  final int code;
  final String message;
  final String? method;

  /// JSON-RPC's optional `data` of the error (omamail 0.11 sends none; a server's own words,
  /// e.g. an IMAP NO line, would come here). Untrusted: only an allowlisted response code is
  /// taken from it ([serverResponseCode]).
  final Object? data;

  /// The backend went away (or never answered in time) before replying.
  static const gone = -1, timeout = -2;
  bool get isGone => code == gone;
  @override
  String toString() => 'RpcError($code, $message${method == null ? '' : ', $method'})';
}

/// One call of a batch.
typedef BatchCall = ({String method, Map<String, Object?> params});

/// A request's answer inside a batch: a result or an error.
final class BatchAnswer {
  BatchAnswer(this.result, this.error);
  final Object? result;
  final RpcError? error;
}

final class _Pending {
  _Pending(this.method, this.completer, this.timer);
  final String method;
  final Completer<Object?> completer;
  final Timer? timer;
}

/// Speaks to one backend process through [write] (frames out) and the lines [lines] (frames
/// in). The supervisor builds a new client for each process.
final class RpcClient {
  RpcClient({
    required Stream<String> lines,
    required void Function(String frame) write,
    this.defaultTimeout = const Duration(seconds: 45),
    String idPrefix = 'mm',
    DateTime Function()? clock,
  })  : _write = write,
        _prefix = idPrefix,
        _chunks = ChunkAssembler(clock: clock) {
    _subscription = lines.listen(_line, onError: (Object e) => _end(e), onDone: () => _end(null));
  }

  final void Function(String frame) _write;
  final String _prefix;
  final Duration defaultTimeout;
  final ChunkAssembler _chunks;
  late final StreamSubscription<String> _subscription;
  final _pending = <String, _Pending>{};
  final _notifications = StreamController<RpcNotification>.broadcast(sync: true);
  final _closed = Completer<Object?>();
  int _serial = 0;
  bool _ended = false;

  /// Notifications other than transport chunks (mail.updated, accounts.changed, outbox.changed,
  /// gmail.settled, …).
  Stream<RpcNotification> get notifications => _notifications.stream;

  /// Completes when the stream ended (with the wire error, if one ended it).
  Future<Object?> get closed => _closed.future;
  bool get isClosed => _ended;
  int get pendingCount => _pending.length;

  String _nextId() => '$_prefix-${++_serial}';

  /// Calls [method]; the result, or throws [RpcError].
  Future<Object?> call(String method, [Map<String, Object?> params = const {}, Duration? timeout]) async {
    if (_ended) throw RpcError(RpcError.gone, 'backend_unavailable', method);
    final id = _nextId();
    String frame;
    try {
      frame = encodeRequest(id, method, params);
    } on FrameTooLarge {
      return _uploaded(method, params, timeout);
    }
    final future = _expect(id, method, timeout ?? defaultTimeout);
    _send(frame);
    return future;
  }

  /// A typed [call] for methods answering an object.
  Future<Map<String, dynamic>> callMap(String method, [Map<String, Object?> params = const {}, Duration? timeout]) async {
    final result = await call(method, params, timeout);
    if (result is Map) return Map<String, dynamic>.from(result);
    if (result == null) return const {};
    throw RpcError(-32603, 'unexpected_result', method);
  }

  /// A notification to the backend (no answer, also not on failure).
  void notify(String method, [Map<String, Object?> params = const {}]) {
    if (_ended) return;
    _send(encodeRequest(null, method, params));
  }

  /// Several calls in batch frames of at most [maxBatch]; the answers in the same order.
  /// Entries run in order on the backend; a batch too large for one frame is split.
  Future<List<BatchAnswer>> batch(List<BatchCall> calls, {Duration? timeout}) async {
    final answers = <BatchAnswer>[];
    for (var start = 0; start < calls.length; start += maxBatch) {
      final part = calls.sublist(start, start + maxBatch > calls.length ? calls.length : start + maxBatch);
      answers.addAll(await _batchFrame(part, timeout ?? defaultTimeout));
    }
    return answers;
  }

  Future<List<BatchAnswer>> _batchFrame(List<BatchCall> calls, Duration timeout) async {
    if (_ended) return [for (final c in calls) BatchAnswer(null, RpcError(RpcError.gone, 'backend_unavailable', c.method))];
    final ids = [for (var i = 0; i < calls.length; i++) _nextId()];
    String frame;
    try {
      frame = encodeBatch([for (var i = 0; i < calls.length; i++) (id: ids[i], method: calls[i].method, params: calls[i].params)]);
    } on FrameTooLarge {
      if (calls.length == 1) {
        try {
          return [BatchAnswer(await _uploaded(calls.single.method, calls.single.params, timeout), null)];
        } on RpcError catch (e) {
          return [BatchAnswer(null, e)];
        }
      }
      final half = calls.length ~/ 2;
      return [...await _batchFrame(calls.sublist(0, half), timeout), ...await _batchFrame(calls.sublist(half), timeout)];
    }
    final futures = [
      for (var i = 0; i < calls.length; i++)
        _expect(ids[i], calls[i].method, timeout)
            .then<BatchAnswer>((r) => BatchAnswer(r, null), onError: (Object e) => BatchAnswer(null, e is RpcError ? e : RpcError(-32603, '$e'))),
    ];
    _send(frame);
    return Future.wait(futures);
  }

  /// Parameters above one frame: upload.begin, upload.append in order (64 KiB of base64url
  /// each, as omamail's QML does), then request.upload for [method].
  Future<Object?> _uploaded(String method, Map<String, Object?> params, Duration? timeout) async {
    final bytes = utf8.encode(jsonEncode(params));
    final begin = await callMap('upload.begin', {'size': bytes.length});
    final upload = begin['upload'];
    if (upload is! String) throw RpcError(-32603, 'upload_refused', method);
    var chunk = 64 * 1024;
    final granted = begin['chunkSize'];
    if (granted is int && granted > 0 && granted < chunk) chunk = granted;
    try {
      for (var offset = 0; offset < bytes.length; offset += chunk) {
        final end = offset + chunk > bytes.length ? bytes.length : offset + chunk;
        final data = base64Url.encode(bytes.sublist(offset, end)).replaceAll('=', '');
        await call('upload.append', {'upload': upload, 'offset': offset, 'data': data});
      }
    } on Object {
      unawaited(call('upload.discard', {'upload': upload}).then((_) {}, onError: (_) {}));
      rethrow;
    }
    return call('request.upload', {'method': method, 'upload': upload}, timeout);
  }

  Future<Object?> _expect(String id, String method, Duration timeout) {
    final completer = Completer<Object?>();
    final timer = Timer(timeout, () {
      final p = _pending.remove(id);
      p?.completer.completeError(RpcError(RpcError.timeout, 'rpc_timeout', method));
    });
    _pending[id] = _Pending(method, completer, timer);
    return completer.future;
  }

  void _send(String frame) {
    try {
      _write(frame);
    } on Object catch (e) {
      _end(e);
    }
  }

  void _line(String line) {
    if (_ended) return;
    List<Object> items;
    try {
      items = _chunks.accept(line);
    } on WireError catch (e) {
      _end(e);
      return;
    }
    for (final item in items) {
      if (item is RpcNotification) {
        _notifications.add(item);
      } else if (item is RpcReply) {
        final id = item.id;
        // Replies to ids we never asked for are dropped (an unknown id is not ours to run).
        final p = id == null ? null : _pending.remove(id);
        if (p == null) continue;
        p.timer?.cancel();
        if (item.ok) {
          p.completer.complete(item.result);
        } else {
          final code = item.error!['code'];
          final message = item.error!['message'];
          p.completer.completeError(RpcError(code is int ? code : -32603, message is String ? message : 'error', p.method, item.error!['data']));
        }
      }
    }
  }

  void _end(Object? error) {
    if (_ended) return;
    _ended = true;
    _chunks.reset();
    final pending = Map.of(_pending);
    _pending.clear();
    for (final p in pending.values) {
      p.timer?.cancel();
      p.completer.completeError(RpcError(RpcError.gone, 'backend_unavailable', p.method));
    }
    unawaited(_subscription.cancel());
    unawaited(_notifications.close());
    if (!_closed.isCompleted) _closed.complete(error);
  }

  /// Stops listening; pending calls fail with [RpcError.gone].
  void close() => _end(null);
}
