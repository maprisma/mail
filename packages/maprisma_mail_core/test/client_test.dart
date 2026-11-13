import 'dart:async';
import 'dart:convert';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:test/test.dart';

/// A pretend backend: frames written by the client land in [sent]; [reply] answers.
final class Wire {
  final lines = StreamController<String>();
  final sent = <Object?>[];
  late final RpcClient client = RpcClient(lines: lines.stream, write: (f) => sent.add(jsonDecode(f)), defaultTimeout: const Duration(seconds: 2));
  void reply(Object? frame) => lines.add(jsonEncode(frame));
  Map<String, dynamic> last() => Map<String, dynamic>.from(sent.last as Map);
}

void main() {
  test('replies are matched by id, in any order', () async {
    final w = Wire();
    final a = w.client.call('a');
    final b = w.client.call('b', {'x': 1});
    final ids = [for (final f in w.sent) (f as Map)['id']];
    expect(ids, everyElement(isA<String>()));
    w.reply({'jsonrpc': '2.0', 'id': ids[1], 'result': 'B'});
    w.reply({'jsonrpc': '2.0', 'id': ids[0], 'result': 'A'});
    expect(await a, 'A');
    expect(await b, 'B');
  });

  test('an error answer throws RpcError with its code and static message', () async {
    final w = Wire();
    final f = w.client.call('mail.list');
    w.reply({'jsonrpc': '2.0', 'id': w.last()['id'], 'error': {'code': -32000, 'message': 'mail_account_unknown'}});
    await expectLater(f, throwsA(isA<RpcError>().having((e) => e.code, 'code', -32000).having((e) => e.message, 'message', 'mail_account_unknown')));
  });

  test('a reply to an id never asked for is ignored', () async {
    final w = Wire();
    final f = w.client.call('a');
    w.reply({'jsonrpc': '2.0', 'id': 'someone-else', 'result': 1});
    w.reply({'jsonrpc': '2.0', 'id': w.last()['id'], 'result': 2});
    expect(await f, 2);
  });

  test('notifications are delivered; chunked replies reassembled', () async {
    final w = Wire();
    final seen = <String>[];
    w.client.notifications.listen((n) => seen.add(n.method));
    final f = w.client.call('big');
    final whole = jsonEncode({'jsonrpc': '2.0', 'id': w.last()['id'], 'result': '📨' * 5});
    w.reply({'jsonrpc': '2.0', 'method': 'outbox.changed', 'params': {'accountId': 'x'}});
    w.reply({'jsonrpc': '2.0', 'method': 'transport.chunk', 'params': {'transfer': '4', 'index': 0, 'total': 2, 'size': whole.length, 'data': whole.substring(0, 10)}});
    w.reply({'jsonrpc': '2.0', 'method': 'transport.chunk', 'params': {'transfer': '4', 'index': 1, 'total': 2, 'size': whole.length, 'data': whole.substring(10)}});
    expect(await f, '📨' * 5);
    expect(seen, ['outbox.changed']);
  });

  test('a deadline fails the call; the end of the stream fails every pending call', () async {
    final w = Wire();
    await expectLater(w.client.call('slow', const {}, const Duration(milliseconds: 20)), throwsA(isA<RpcError>().having((e) => e.code, 'code', RpcError.timeout)));
    final pending = w.client.call('never');
    await w.lines.close();
    await expectLater(pending, throwsA(isA<RpcError>().having((e) => e.isGone, 'gone', true)));
    await expectLater(w.client.call('after'), throwsA(isA<RpcError>()));
  });

  test('a broken frame ends the stream', () async {
    final w = Wire();
    final f = w.client.call('a');
    w.lines.add('{not json');
    await expectLater(f, throwsA(isA<RpcError>().having((e) => e.isGone, 'gone', true)));
    expect(await w.client.closed, isA<WireError>());
  });

  test('batches go out at most 128 per frame, answers in order', () async {
    final w = Wire();
    w.lines.stream; // listened by the client already
    final calls = [for (var i = 0; i < 130; i++) (method: 'echo', params: <String, Object?>{'i': i})];
    final future = w.client.batch(calls);
    await Future<void>.delayed(Duration.zero);
    expect(w.sent.first, isA<List>().having((l) => l.length, 'length', 128));
    // answer the first frame backwards, with one error
    final first = (w.sent.first as List).cast<Map>();
    w.reply([
      for (final r in first.reversed)
        r['params']['i'] == 5 ? {'jsonrpc': '2.0', 'id': r['id'], 'error': {'code': -32000, 'message': 'no'}} : {'jsonrpc': '2.0', 'id': r['id'], 'result': r['params']['i']},
    ]);
    await Future<void>.delayed(Duration.zero);
    final second = (w.sent[1] as List).cast<Map>();
    expect(second, hasLength(2));
    w.reply([for (final r in second) {'jsonrpc': '2.0', 'id': r['id'], 'result': r['params']['i']}]);
    final answers = await future;
    expect(answers, hasLength(130));
    expect(answers[0].result, 0);
    expect(answers[5].error?.message, 'no');
    expect(answers[129].result, 129);
  });

  test('parameters over one frame go up with upload.begin/append and request.upload', () async {
    final w = Wire();
    final big = 'x' * (maxFrameBytes + 1000);
    final f = w.client.call('message.parse', {'raw': big});
    Future<void> answer(Object? result) async {
      await Future<void>.delayed(Duration.zero);
      w.reply({'jsonrpc': '2.0', 'id': w.last()['id'], 'result': result});
    }

    await answer({'upload': 'upload-1', 'chunkSize': 262144});
    expect((w.sent.first as Map)['method'], 'upload.begin');
    final size = ((w.sent.first as Map)['params'] as Map)['size'] as int;
    expect(size, utf8.encode(jsonEncode({'raw': big})).length);
    var offset = 0;
    final received = <int>[];
    while (true) {
      await Future<void>.delayed(Duration.zero);
      final last = w.last();
      if (last['method'] != 'upload.append') break;
      expect(last['params']['offset'], offset);
      final data = last['params']['data'] as String;
      final bytes = base64Url.decode(base64Url.normalize(data));
      expect(bytes.length, lessThanOrEqualTo(64 * 1024));
      received.addAll(bytes);
      offset += bytes.length;
      w.reply({'jsonrpc': '2.0', 'id': last['id'], 'result': {'offset': offset}});
    }
    expect(w.last()['method'], 'request.upload');
    expect(w.last()['params'], {'method': 'message.parse', 'upload': 'upload-1'});
    expect(utf8.decode(received), jsonEncode({'raw': big}));
    w.reply({'jsonrpc': '2.0', 'id': w.last()['id'], 'result': 'parsed'});
    expect(await f, 'parsed');
  });
}
