import 'dart:async';
import 'dart:convert';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:test/test.dart';

String chunk(String transfer, int index, int total, int size, String data) =>
    jsonEncode({'jsonrpc': '2.0', 'method': 'transport.chunk', 'params': {'transfer': transfer, 'index': index, 'total': total, 'size': size, 'data': data}});

void main() {
  group('frames', () {
    test('a request is one line with a string id and params', () {
      final line = encodeRequest('mm-1', 'system.info', const {});
      expect(line.endsWith('\n'), isTrue);
      expect(line.indexOf('\n'), line.length - 1);
      expect(jsonDecode(line), {'jsonrpc': '2.0', 'id': 'mm-1', 'method': 'system.info', 'params': {}});
    });

    test('a notification has no id', () {
      expect((jsonDecode(encodeRequest(null, 'x', {'a': 1})) as Map).containsKey('id'), isFalse);
    });

    test('a frame over 1 MiB is refused (counted in UTF-8 bytes, newline included)', () {
      final fits = 'a' * (maxFrameBytes - 200);
      expect(() => encodeRequest('1', 'm', {'v': fits}), returnsNormally);
      // Three bytes per character: fewer characters than the limit, more bytes.
      expect(() => encodeRequest('1', 'm', {'v': '合' * (maxFrameBytes ~/ 3)}), throwsA(isA<FrameTooLarge>()));
    });

    test('a batch holds 1 to 128 entries', () {
      final one = (id: '1', method: 'm', params: null);
      expect(() => encodeBatch([]), throwsArgumentError);
      expect(() => encodeBatch(List.filled(129, one)), throwsArgumentError);
      expect(jsonDecode(encodeBatch(List.filled(128, one))), hasLength(128));
    });

    test('classify tells replies, errors and notifications apart', () {
      final items = classify(jsonDecode('[{"jsonrpc":"2.0","id":"a","result":1},{"jsonrpc":"2.0","id":"b","error":{"code":-32000,"message":"x"}},{"jsonrpc":"2.0","method":"mail.updated","params":{"accountId":"q"}}]'));
      expect(items[0], isA<RpcReply>().having((r) => r.result, 'result', 1));
      expect(items[1], isA<RpcReply>().having((r) => r.error!['message'], 'error', 'x'));
      expect(items[2], isA<RpcNotification>().having((n) => n.method, 'method', 'mail.updated'));
      expect(() => classify({'jsonrpc': '1.0', 'id': 'a', 'result': 1}), throwsA(isA<WireError>()));
      expect(() => classify({'jsonrpc': '2.0', 'id': 7, 'result': 1}), throwsA(isA<WireError>()));
      expect(() => classify({'jsonrpc': '2.0', 'id': 'a'}), throwsA(isA<WireError>()));
    });
  });

  group('transport.chunk', () {
    test('reassembles a transfer with Unicode split across chunks', () {
      final whole = jsonEncode({'jsonrpc': '2.0', 'id': 'mm-3', 'result': {'text': '合成 📨' * 10}});
      final a = ChunkAssembler();
      final cut = 17;
      expect(a.accept(chunk('9', 0, 2, whole.length, whole.substring(0, cut))), isEmpty);
      expect(a.busy, isTrue);
      final items = a.accept(chunk('9', 1, 2, whole.length, whole.substring(cut)));
      expect((items.single as RpcReply).result, {'text': '合成 📨' * 10});
      expect(a.busy, isFalse);
    });

    test('refuses a transfer not starting at 0, out of order, inconsistent or short', () {
      expect(() => ChunkAssembler().accept(chunk('1', 1, 2, 4, 'ab')), throwsA(isA<WireError>()));
      final a = ChunkAssembler()..accept(chunk('1', 0, 3, 6, 'ab'));
      expect(() => a.accept(chunk('1', 2, 3, 6, 'cd')), throwsA(isA<WireError>()));
      final b = ChunkAssembler()..accept(chunk('1', 0, 2, 6, 'ab'));
      expect(() => b.accept(chunk('2', 1, 2, 6, 'cd')), throwsA(isA<WireError>()));
      final c = ChunkAssembler()..accept(chunk('1', 0, 2, 6, 'ab'));
      expect(() => c.accept(chunk('1', 1, 2, 6, 'cd')), throwsA(isA<WireError>()), reason: 'size 6, got 4');
    });

    test('refuses an ordinary frame inside a transfer, and too many chunks', () {
      final a = ChunkAssembler()..accept(chunk('1', 0, 2, 4, 'ab'));
      expect(() => a.accept('{"jsonrpc":"2.0","id":"x","result":1}'), throwsA(isA<WireError>()));
      expect(() => ChunkAssembler().accept(chunk('1', 0, 1026, 4, 'ab')), throwsA(isA<WireError>()));
      expect(() => ChunkAssembler().accept(chunk('1', 0, 1, 2, 'ab')), throwsA(isA<WireError>()), reason: 'a transfer has at least 2 chunks');
    });

    test('a transfer must finish within 30 seconds', () {
      var now = DateTime(2026);
      final a = ChunkAssembler(clock: () => now)..accept(chunk('1', 0, 3, 6, 'ab'));
      now = now.add(const Duration(seconds: 31));
      expect(() => a.accept(chunk('1', 1, 3, 6, 'cd')), throwsA(isA<WireError>()));
      expect(a.busy, isFalse);
    });
  });

  group('BoundedLines', () {
    Future<List<String>> lines(List<List<int>> chunks) => Stream.fromIterable(chunks).transform(const BoundedLines()).toList();

    test('splits on newlines across chunks and decodes UTF-8', () async {
      final bytes = utf8.encode('one\nzwei 合\nthree\n');
      expect(await lines([bytes.sublist(0, 6), bytes.sublist(6, 11), bytes.sublist(11)]), ['one', 'zwei 合', 'three']);
    });

    test('an over-long or unterminated line ends the stream with an error', () async {
      await expectLater(lines([List.filled(maxFrameBytes + 1, 97)]), throwsA(isA<WireError>()));
      await expectLater(lines([utf8.encode('{"a":1}')]), throwsA(isA<WireError>()));
    });
  });
}
