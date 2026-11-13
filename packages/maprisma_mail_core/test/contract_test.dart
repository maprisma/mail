// omamail's backend-api.json contract cases (63 for API 7), run as Dart client tests against
// the real built backend, as omamail's tests/test_backend_api.py runs them with its QML codecs:
// an isolated temporary home (XDG roots, a seeded account registry, sentinel files), no
// session bus (so no keyring is reached), a `secret-tool` on PATH that only records being
// called, and the same checks — the method inventory, every case's `equals` and `types`, and no
// storage or credential effects for the cases that must not write.
//
// The fixture is a copy of omamail 0.11.0's backend-api.json (MIT, Jason Lee/huacnlee).
@Tags(['backend'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:test/test.dart';

import 'support/backend_binary.dart';

void main() {
  final binary = backendBinary();
  final contract = jsonDecode(File('test/fixtures/omamail-backend-api.json').readAsStringSync()) as Map<String, dynamic>;
  final cases = [for (final c in contract['contractCases'] as List) Map<String, dynamic>.from(c as Map)];
  final methods = [for (final m in contract['methods'] as List) m as String];

  late Directory home;
  late BackendSupervisor backend;
  late String registryPath;
  final tested = <String>{};

  setUpAll(() async {
    if (binary == null) return;
    home = Directory(Directory.systemTemp.createTempSync('mail-contract-').resolveSymbolicLinksSync());
    final config = '${home.path}/config', cache = '${home.path}/cache', state = '${home.path}/state', data = '${home.path}/data', run = '${home.path}/run';
    for (final d in [run]) {
      Directory(d).createSync(recursive: true);
      Process.runSync('chmod', ['700', d]);
    }
    registryPath = '$config/omamail/accounts.json';
    Directory('$config/omamail').createSync(recursive: true);
    Process.runSync('chmod', ['700', '$config/omamail']);
    File(registryPath).writeAsStringSync(jsonEncode({
      'version': 1,
      'activeId': 'contract@example.org',
      'accounts': [
        {'email': 'contract@example.org'},
        {'provider': 'imap', 'email': 'sender@example.org', 'imap': {'username': 'sender@example.org'}},
        {'provider': 'imap', 'email': 'named@example.org', 'senderName': 'Jane Example', 'imap': {'username': 'named@example.org'}},
        {'provider': 'hey', 'email': 'sender@example.org'},
        {'provider': 'outlook', 'email': 'sender@example.org'},
      ],
    }));
    Process.runSync('chmod', ['600', registryPath]);
    for (final root in [cache, state, data]) {
      Directory('$root/omamail').createSync(recursive: true);
      Process.runSync('chmod', ['700', '$root/omamail']);
      File('$root/omamail/sentinel').writeAsStringSync('preserve existing user state\n');
    }
    Directory('${home.path}/bin').createSync();
    final helper = File('${home.path}/bin/secret-tool')..writeAsStringSync('#!/bin/sh\nprintf touched >> "\$HOME/credential-touched"\nexit 1\n');
    Process.runSync('chmod', ['700', helper.path]);
    backend = BackendSupervisor(
      executable: binary,
      starter: isolatedStarter,
      environment: {
        'PATH': '${home.path}/bin:/usr/bin:/bin',
        'LANG': 'C.UTF-8',
        'HOME': home.path,
        'XDG_CONFIG_HOME': config,
        'XDG_CACHE_HOME': cache,
        'XDG_DATA_HOME': data,
        'XDG_STATE_HOME': state,
        'XDG_RUNTIME_DIR': run,
        'TMPDIR': run,
      },
    );
    final started = await backend.start();
    expect(started.phase, BackendPhase.ready, reason: started.reason);
  });

  tearDownAll(() async {
    if (binary == null) return;
    await backend.stop();
    home.deleteSync(recursive: true);
  });

  Future<Object?> call(String method, Map<String, Object?> params, {int? errorCode}) async {
    expect(methods, contains(method), reason: 'method inventory: $method');
    tested.add(method);
    try {
      final result = await backend.call(method, params, const Duration(seconds: 10));
      if (errorCode != null) fail('$method: expected error $errorCode, got a result');
      return result;
    } on RpcError catch (e) {
      if (errorCode == null) fail('$method: $e');
      expect(e.code, errorCode, reason: '$method: ${e.message}');
      return {'code': e.code, 'message': e.message};
    }
  }

  /// Every path under the home with its type, mode, size, time and content digest.
  Map<String, String> snapshot() {
    final out = <String, String>{};
    void visit(FileSystemEntity e) {
      final s = e.statSync();
      final content = s.type == FileSystemEntityType.file ? fnv1a(File(e.path).readAsBytesSync()) : '';
      out[e.path] = '${s.type} ${s.mode} ${s.size} ${s.modified.microsecondsSinceEpoch} $content';
      if (s.type == FileSystemEntityType.directory) {
        for (final c in (Directory(e.path).listSync(followLinks: false)..sort((a, b) => a.path.compareTo(b.path)))) {
          visit(c);
        }
      }
    }

    visit(home);
    return out;
  }

  Object? at(Object? value, String path) {
    if (path.isEmpty) return value;
    Object? v = value;
    for (final key in path.split('.')) {
      if (v is Map) {
        v = v[key];
      } else if ((v is List || v is String) && key == 'length') {
        // the JavaScript harness reads `length` of arrays and strings
        v = v is List ? v.length : (v as String).length;
      } else if (v is List && int.tryParse(key) != null && int.parse(key) < v.length) {
        v = v[int.parse(key)];
      } else {
        return null;
      }
    }
    return v;
  }

  String typeOf(Object? v) => switch (v) {
        null => 'null',
        List() => 'array',
        Map() => 'object',
        String() => 'string',
        num() => 'number',
        bool() => 'boolean',
        _ => 'unknown',
      };

  test('system.info: name, protocol, API and the whole method inventory', () async {
    final info = await call('system.info', {}) as Map;
    expect(info['name'], 'omamail');
    expect(info['protocol'], contract['protocolVersion']);
    expect(info['apiVersion'], contract['apiVersion']);
    expect(info['version'], File('../../backend-version').readAsStringSync().trim());
    expect(info['capabilities']?['agent'], isTrue, reason: 'standalone build on Linux keeps the native assistant');
    for (final m in methods) {
      expect(info['methods'] as List, contains(m), reason: 'advertised: $m');
    }
    expect(cases, hasLength(63));
  }, skip: binary == null ? 'no backend built (tools/build-backend)' : false);

  for (final fixture in cases) {
    final name = fixture['name'] as String;
    test('contract: $name', () async {
      final method = fixture['method'] as String;
      final params = Map<String, Object?>.from(fixture['params'] as Map? ?? {});
      if (name == 'AI transcript pages preserve native session identity') {
        final root = Directory('${home.path}/state/omamail/assistant')..createSync(recursive: true);
        Process.runSync('chmod', ['700', root.path]);
        String id(int n) => (n + 1).toRadixString(16).padLeft(32, '0');
        for (var index = 0; index < 10; index++) {
          final dir = Directory('${root.path}/${id(index)}')..createSync();
          Process.runSync('chmod', ['700', dir.path]);
          final job = {
            'id': id(index), 'conversationId': id(0), 'accountId': 'contract-account', 'messageId': 'mail',
            'messageIds': ['mail'], 'draftKey': '', 'draftFingerprint': '', 'subject': 'Synthetic', 'kind': 'message',
            'state': 'done', 'created': 1, 'createdOrder': index + 1, 'updated': 1, 'resultReady': true, 'displayVersion': 2,
            'sessionId': '11111111-2222-3333-4444-555555555555', 'provider': 'claude',
          };
          final display = {
            'transcript': [{'role': 'user', 'text': 'question-$index'}, {'role': 'assistant', 'text': 'answer-$index'}],
            'output': 'answer-$index', 'complete': true, 'sessionId': job['sessionId'],
          };
          final context = {'accountId': job['accountId'], 'prompt': 'question-$index', if (index > 0) 'parent': id(index - 1)};
          final files = {'job.json': job, 'display.json': display, 'context.json': context, if (index < 9) 'next.json': id(index + 1)};
          files.forEach((file, value) {
            final f = File('${dir.path}/$file')..writeAsStringSync(jsonEncode(value));
            Process.runSync('chmod', ['600', f.path]);
          });
        }
      }
      final emptyRegistry = name == 'mail list requires an account';
      final registryBefore = emptyRegistry ? File(registryPath).readAsBytesSync() : null;
      if (emptyRegistry) File(registryPath).writeAsStringSync(jsonEncode({'version': 1, 'accounts': []}));
      final noWrites = method.startsWith('mail.') || name == 'recovery rejects invalid edit history' || name == 'AI recovery refuses nontext quote metadata';
      final before = noWrites ? snapshot() : null;
      if (name == 'AI recovery preserves app-owned quote metadata') {
        params['expectedRevision'] = (await call('compose.recoveryRead', {}) as Map)['revision'];
      }
      final value = await call(method, params, errorCode: fixture['errorCode'] as int?);
      if (noWrites) expect(snapshot(), before, reason: '$name: no storage or credential effects');
      if (emptyRegistry) File(registryPath).writeAsBytesSync(registryBefore!);
      (fixture['equals'] as Map? ?? {}).forEach((path, expected) {
        expect(at(value, path as String), expected, reason: '$name: $path');
      });
      (fixture['types'] as Map? ?? {}).forEach((path, expected) {
        expect(typeOf(at(value, path as String)), expected, reason: '$name: $path type');
      });
      if (name == 'recovery reads edit history') {
        expect(((at(value, 'record.parked') as List)[1] as Map).containsKey('userModified'), isFalse, reason: 'legacy edit history remains absent');
      }
    }, skip: binary == null ? 'no backend built (tools/build-backend)' : false);
  }

  test('the client paths the harness checks after the cases', () async {
    await call('message.parse', {'raw': 17}, errorCode: -32602);
    final providers = await call('providers.snapshot', {}) as Map;
    for (final id in ['gmail', 'outlook', 'hey', 'jmap', 'imap']) {
      expect(providers[id]['queries'], isNotNull);
      expect(providers[id]['capabilities'], isNotNull);
      expect(providers[id]['nativeSync'], isA<bool>());
    }
    const text = 'Hello 合成 📨';
    final raw = 'From: Sender <sender@example.org>\r\nTo: reader@example.org\r\nSubject: Contract message\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n$text';
    final payload = await call('message.parse', {'raw': base64Url.encode(utf8.encode(raw)).replaceAll('=', '')}) as Map;
    expect(payload['mimeType'], 'text/plain');
    expect(utf8.decode(base64Url.decode(base64Url.normalize(payload['body']['data'] as String))), text);
    final message = {'id': 'contract-message', 'labelIds': ['INBOX', 'UNREAD'], 'internalDate': '1700000000000', 'payload': payload};
    final prepared = await call('message.prepare', {'message': message, 'now': 1700000000000}) as Map;
    expect(prepared['body']['text'], text);
    expect(prepared['summary']['subject'], 'Contract message');
    expect(await call('message.summarize', {'message': message, 'now': 1700000000000}), prepared['summary']);
    const html = '<p>Safe text</p><script>forbiddenScript()</script><img src="https://example.org/pixel.png">';
    final rendered = await call('message.render', {'html': html, 'options': {'allowRemoteImages': false, 'withReader': true}}) as Map;
    for (final doc in [rendered['document'], rendered['reader']['document']]) {
      expect(jsonEncode(doc), isNot(contains('forbiddenScript')));
    }
    expect(jsonEncode(rendered['document']), isNot(contains('https://example.org/pixel.png')));
    const accountId = 'contract@example.org', id = 'cached';
    final resource = {
      'id': id,
      'payload': {
        'mimeType': 'multipart/alternative',
        'headers': payload['headers'],
        'parts': [payload, {'mimeType': 'text/html', 'body': {'data': base64Url.encode(utf8.encode(html)).replaceAll('=', '')}}],
      },
    };
    expect((await call('cache.resourcePut', {'accountId': accountId, 'id': id, 'resource': resource}) as Map)['stored'], isTrue);
    final cached = await call('message.prepareCached', {'accountId': accountId, 'id': id}) as Map;
    expect(cached['nativeContent']['body']['text'], text);
    expect(await call('message.prepareCached', {'accountId': accountId, 'id': 'missing'}), isNull);
    final view = await call('reader.open', {
      'accountId': accountId, 'id': id, 'requestId': 'contract-reader', 'now': 1700000000000, 'cacheOnly': true, 'options': {'allowRemoteImages': false},
    }) as Map;
    expect(view['readerKey'], isA<String>());
    expect(view['hasHtml'], isTrue);
    expect(view['nativeContent']['html'], isNull, reason: 'sender HTML stays in the backend');
    final again = await call('reader.render', {'accountId': accountId, 'id': id, 'readerKey': view['readerKey'], 'now': 1700000000000, 'options': {'allowRemoteImages': false}}) as Map;
    expect(again['nativeRender']['revision'], view['nativeRender']['revision']);
    await call('reader.render', {'accountId': accountId, 'id': 'other', 'readerKey': view['readerKey'], 'now': 1700000000000, 'options': {}}, errorCode: -32000);
    // More than one transport frame, Unicode preserved through the Dart chunk assembler.
    final large = '合成 📨' * 30000;
    expect((await call('cache.bodyPut', {'accountId': accountId, 'id': 'chunked', 'body': {'text': large}}) as Map)['stored'], isTrue);
    expect((await call('cache.bodyRead', {'accountId': accountId, 'id': 'chunked'}) as Map)['text'], large);
    expect((await call('cache.bodyClear', {'accountId': accountId}) as Map)['cleared'], isTrue);
    expect(await call('cache.bodyRead', {'accountId': accountId, 'id': 'chunked'}), isNull);
    // Parameters larger than one frame go through upload.begin/append and request.upload.
    final upload = await call('cache.bodyPut', {'accountId': accountId, 'id': 'uploaded', 'body': {'text': 'x' * (1100 * 1024)}}) as Map;
    expect(upload['stored'], isTrue);
    expect(File('${home.path}/credential-touched').existsSync(), isFalse, reason: 'no credential helper ran');
  }, skip: binary == null ? 'no backend built (tools/build-backend)' : false);
}
