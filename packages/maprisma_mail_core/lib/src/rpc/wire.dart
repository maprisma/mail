/// omamail's wire format (docs/BACKEND.md, "Build and protocol"): newline-delimited JSON-RPC 2.0
/// over the backend's stdin/stdout. Frames are at most 1 MiB including the newline; batches at
/// most 128 entries; replies larger than a frame arrive as contiguous `transport.chunk`
/// notifications that are put back together here (the rules of omamail's ui/backend/Chunks.js).
library;

import 'dart:async';
import 'dart:convert';

/// The largest frame, newline included, either way.
const maxFrameBytes = 1024 * 1024;

/// The most entries in one batch.
const maxBatch = 128;

/// A transfer's limits: chunks, total UTF-16 code units, and time to finish it.
const maxChunks = 1025;
const maxTransferUnits = 64 * 1024 * 1024;
const maxChunkUnits = 65536;
const transferDeadline = Duration(seconds: 30);

/// A request too large for one frame (the client then uses upload.begin/append).
final class FrameTooLarge implements Exception {
  FrameTooLarge(this.bytes);
  final int bytes;
  @override
  String toString() => 'FrameTooLarge($bytes bytes)';
}

/// The wire broke a rule: the stream cannot be trusted any more.
final class WireError implements Exception {
  WireError(this.message);
  final String message;
  @override
  String toString() => 'WireError($message)';
}

/// One request as a frame (with its newline). [id] null makes it a notification.
String encodeRequest(String? id, String method, Object? params) {
  final line = '${jsonEncode({'jsonrpc': '2.0', 'id': ?id, 'method': method, 'params': params ?? const <String, Object?>{}})}\n';
  final bytes = utf8.encode(line).length;
  if (bytes > maxFrameBytes) throw FrameTooLarge(bytes);
  return line;
}

/// Several requests as one batch frame.
String encodeBatch(List<({String? id, String method, Object? params})> calls) {
  if (calls.isEmpty || calls.length > maxBatch) {
    throw ArgumentError.value(calls.length, 'calls', 'a batch holds 1 to $maxBatch entries');
  }
  final line = '${jsonEncode([
    for (final c in calls) {'jsonrpc': '2.0', 'id': ?c.id, 'method': c.method, 'params': c.params ?? const <String, Object?>{}},
  ])}\n';
  final bytes = utf8.encode(line).length;
  if (bytes > maxFrameBytes) throw FrameTooLarge(bytes);
  return line;
}

/// A decoded reply.
final class RpcReply {
  RpcReply(this.id, this.result, this.error);
  final String? id;
  final Object? result;
  final Map<String, dynamic>? error;
  bool get ok => error == null;
}

/// A decoded notification.
final class RpcNotification {
  RpcNotification(this.method, this.params);
  final String method;
  final Object? params;
  Map<String, dynamic> get map => params is Map ? Map<String, dynamic>.from(params as Map) : const {};
  @override
  String toString() => 'RpcNotification($method)';
}

/// What one complete frame (or reassembled transfer) holds.
List<Object> classify(Object? value) {
  if (value is List) {
    return [for (final v in value) ...classify(v)];
  }
  if (value is! Map) throw WireError('frame is not an object');
  if (value['jsonrpc'] != '2.0') throw WireError('not JSON-RPC 2.0');
  if (value.containsKey('method') && !value.containsKey('id')) {
    final method = value['method'];
    if (method is! String) throw WireError('notification without a method name');
    return [RpcNotification(method, value['params'])];
  }
  if (!value.containsKey('id')) throw WireError('reply without an id');
  final id = value['id'];
  if (id != null && id is! String) throw WireError('reply id is not a string');
  final error = value['error'];
  if (error != null && error is! Map) throw WireError('error is not an object');
  if (error == null && !value.containsKey('result')) throw WireError('reply without result or error');
  return [RpcReply(id as String?, value['result'], error == null ? null : Map<String, dynamic>.from(error as Map))];
}

/// Puts `transport.chunk` transfers back together: one contiguous transfer at a time, with
/// consistent metadata, consecutive indexes, at most [maxChunks] chunks and [maxTransferUnits]
/// UTF-16 units, finished within [transferDeadline].
final class ChunkAssembler {
  ChunkAssembler({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;
  String? _transfer;
  int _total = 0, _size = 0, _next = 0, _length = 0;
  DateTime? _started;
  final _parts = StringBuffer();

  bool get busy => _transfer != null;

  void reset() {
    _transfer = null;
    _parts.clear();
    _next = _length = _total = _size = 0;
    _started = null;
  }

  /// Decodes [line]; returns the frame's items, or an empty list while a transfer is still
  /// incomplete. Throws [WireError] for anything outside the rules (the caller ends the stream).
  List<Object> accept(String line) {
    if (line.length >= maxFrameBytes) throw WireError('frame too large');
    Object? value;
    try {
      value = jsonDecode(line);
    } on FormatException {
      throw WireError('frame is not JSON');
    }
    final chunk = value is Map && value['method'] == 'transport.chunk' && !value.containsKey('id');
    if (!chunk) {
      if (_transfer != null) throw WireError('frame inside a chunked transfer');
      return classify(value);
    }
    final p = value['params'];
    if (value['jsonrpc'] != '2.0' || p is! Map) throw WireError('bad chunk');
    final transfer = p['transfer'], index = p['index'], total = p['total'], size = p['size'], data = p['data'];
    if (transfer is! String || !RegExp(r'^[0-9]{1,20}$').hasMatch(transfer) ||
        index is! int || total is! int || size is! int || data is! String ||
        total < 2 || total > maxChunks || index < 0 || index >= total ||
        size < 1 || size > maxTransferUnits || data.isEmpty || data.length > maxChunkUnits) {
      throw WireError('bad chunk metadata');
    }
    if (_transfer == null) {
      if (index != 0) throw WireError('transfer does not start at 0');
      _transfer = transfer;
      _total = total;
      _size = size;
      _started = _clock();
    }
    if (_transfer != transfer || _total != total || _size != size || _next != index || _length + data.length > _size) {
      reset();
      throw WireError('inconsistent chunk');
    }
    if (_clock().difference(_started!) > transferDeadline) {
      reset();
      throw WireError('transfer took too long');
    }
    _parts.write(data);
    _length += data.length;
    _next++;
    if (_next < _total) return const [];
    final whole = _parts.toString();
    final complete = _length == _size;
    reset();
    if (!complete) throw WireError('transfer size mismatch');
    try {
      return classify(jsonDecode(whole));
    } on FormatException {
      throw WireError('transfer is not JSON');
    }
  }
}

/// Splits a byte stream into lines of at most [maxFrameBytes] (newline included), decoded as
/// UTF-8. An over-long unfinished line is an error: the stream ends.
final class BoundedLines extends StreamTransformerBase<List<int>, String> {
  const BoundedLines({this.limit = maxFrameBytes});
  final int limit;
  @override
  Stream<String> bind(Stream<List<int>> stream) async* {
    var buffer = <int>[];
    await for (final chunk in stream) {
      var start = 0;
      for (var i = 0; i < chunk.length; i++) {
        if (chunk[i] != 10) continue;
        buffer.addAll(chunk.sublist(start, i));
        start = i + 1;
        if (buffer.length + 1 > limit) throw WireError('line too long');
        yield utf8.decode(buffer, allowMalformed: false);
        buffer = <int>[];
      }
      buffer.addAll(chunk.sublist(start));
      if (buffer.length >= limit) throw WireError('line too long');
    }
    if (buffer.isNotEmpty) throw WireError('unterminated last line');
  }
}
