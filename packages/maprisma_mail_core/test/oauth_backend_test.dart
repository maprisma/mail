// The Google and Microsoft sign-in calls against the real built backend, offline: omamail's
// `auth.*` parameters and answers as Maprisma Mail sends and reads them (the Google loopback
// listener, forged callbacks, Cancel, the Microsoft form gate, the refresh-token calls), and the
// clients file as the backend reads it. No session bus (no keyring is reached), no network: no
// request ever leaves for Google or Microsoft.
@Tags(['backend'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:test/test.dart';

import 'support/backend_binary.dart';

const client = GoogleClient(clientId: '123456789-abcdef.apps.googleusercontent.com', clientSecret: 'GOCSPX-synthetic');
const msClient = '0a1b2c3d-1111-2222-3333-444455556666';

final class _Caller implements RpcCaller {
  _Caller(this.backend);
  final BackendSupervisor backend;
  @override
  Future<Object?> call(String method, [Map<String, Object?> params = const {}, Duration? timeout]) => backend.call(method, params, timeout ?? const Duration(seconds: 10));
}

Future<int> freePort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = s.port;
  await s.close();
  return port;
}

void main() {
  final binary = backendBinary();
  late Directory home;
  late BackendSupervisor backend;
  late MailApi api;
  late String config;

  setUpAll(() async {
    if (binary == null) return;
    home = Directory(Directory.systemTemp.createTempSync('mail-oauth-backend-').resolveSymbolicLinksSync());
    config = '${home.path}/config';
    for (final d in ['$config/omamail', '${home.path}/cache/omamail', '${home.path}/state/omamail', '${home.path}/run']) {
      Directory(d).createSync(recursive: true);
      Process.runSync('chmod', ['700', d]);
    }
    final registry = File('$config/omamail/accounts.json')
      ..writeAsStringSync(jsonEncode({
        'version': 1,
        'activeId': 'me@gmail.com',
        'accounts': [
          {'provider': 'gmail', 'email': 'me@gmail.com', 'clientId': client.clientId},
          {'provider': 'outlook', 'email': 'me@outlook.com', 'clientId': msClient, 'imap': outlookSettings('me@outlook.com', work: false)},
        ],
      }));
    Process.runSync('chmod', ['600', registry.path]);
    Directory('${home.path}/bin').createSync();
    final helper = File('${home.path}/bin/secret-tool')..writeAsStringSync('#!/bin/sh\nexit 1\n');
    Process.runSync('chmod', ['700', helper.path]);
    backend = BackendSupervisor(
      executable: binary,
      starter: isolatedStarter,
      environment: {
        'PATH': '${home.path}/bin:/usr/bin:/bin',
        'LANG': 'C.UTF-8',
        'HOME': home.path,
        'XDG_CONFIG_HOME': config,
        'XDG_CACHE_HOME': '${home.path}/cache',
        'XDG_STATE_HOME': '${home.path}/state',
        'XDG_RUNTIME_DIR': '${home.path}/run',
        'TMPDIR': '${home.path}/run',
      },
    );
    final started = await backend.start();
    expect(started.phase, BackendPhase.ready, reason: started.reason);
    api = MailApi(_Caller(backend));
  });

  tearDownAll(() async {
    if (binary == null) return;
    await backend.stop();
    home.deleteSync(recursive: true);
  });

  // A refused parameter is JSON-RPC's -32602 "Invalid params"; a domain failure its code.
  Future<String> errorOf(Future<Object?> call) async {
    try {
      await call;
    } on RpcError catch (e) {
      return e.code == -32602 ? 'invalid_params' : e.message;
    }
    return 'no error';
  }

  final skip = binary == null ? 'no backend built (tools/build-backend)' : false;

  test('the registry keeps Gmail and Outlook entries as Mail saves them', () async {
    final setup = AccountSetup(api);
    await setup.rename('outlook:me@outlook.com', senderName: 'Me');
    final list = await api.accountsList();
    final byId = {for (final a in asList(list['accounts'])) asText(asMap(a)['id']): asMap(a)};
    expect(byId['me@gmail.com']?['provider'], 'gmail');
    expect(byId['outlook:me@outlook.com']?['provider'], 'outlook');
    final entries = await setup.entries();
    final outlook = entries.firstWhere((e) => e['id'] == 'outlook:me@outlook.com');
    expect(outlook['clientId'], msClient);
    expect(asMap(outlook['imap'])['tenant'], '');
    expect(outlook['senderName'], 'Me');
    expect(entries.firstWhere((e) => e['id'] == 'me@gmail.com')['clientId'], client.clientId);
  }, skip: skip);

  test('Google: the loopback flow starts, ignores a forged callback, and Cancel closes it', () async {
    final port = await freePort();
    final begun = await api.authBegin(clientId: client.clientId, clientSecret: client.clientSecret, port: port, scopes: googleScopes, loginHint: 'me@gmail.com');
    final url = Uri.parse(asText(begun['url']));
    expect(url.origin, 'https://accounts.google.com');
    expect(url.queryParameters['client_id'], client.clientId);
    expect(url.queryParameters['redirect_uri'], 'http://127.0.0.1:$port/oauth2callback');
    expect(url.queryParameters['code_challenge_method'], 'S256');
    expect(url.queryParameters['scope'], googleScopes.join(' '));
    expect(url.queryParameters['login_hint'], 'me@gmail.com');
    expect(url.queryParameters['access_type'], 'offline');
    final id = asText(begun['id']);
    expect(await api.authPoll(id), {'pending': true});

    final http = HttpClient();
    addTearDown(http.close);
    final forged = await (await http.getUrl(Uri.parse('http://127.0.0.1:$port/oauth2callback?state=forged&code=stolen'))).close();
    expect(forged.statusCode, 400);
    await forged.drain<void>();
    expect(await api.authPoll(id), {'pending': true}, reason: 'a wrong state never finishes the flow');

    await api.authCancel(id);
    expect(await errorOf(api.authPoll(id)), 'auth_flow_missing');
    // The listener is gone: the port can be bound again.
    for (var i = 0; i < 50; i++) {
      try {
        await (await ServerSocket.bind(InternetAddress.loopbackIPv4, port)).close();
        return;
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
    fail('the loopback listener stayed open after auth.cancel');
  }, skip: skip);

  test('Google: AccountSetup takes the next port when one is taken, and Cancel ends the flow', () async {
    final taken = await ServerSocket.bind(InternetAddress.loopbackIPv4, googleLoopbackPort);
    addTearDown(taken.close);
    final flow = SignInFlow();
    final opened = <String>[];
    final setup = AccountSetup(api, pause: (_) async {});
    await expectLater(
      setup.addGoogle(client: client, flow: flow, openBrowser: (u) {
        opened.add(u);
        flow.cancel();
      }),
      throwsA(isA<SetupProblem>().having((p) => p.code, 'code', 'cancelled')),
    );
    final redirect = Uri.parse(Uri.parse(opened.single).queryParameters['redirect_uri']!);
    expect(redirect.port, greaterThan(googleLoopbackPort));
    expect(redirect.port, lessThan(googleLoopbackPort + 10));
  }, skip: skip);

  test('Google: invalid parameters are refused before any listener starts', () async {
    expect(await errorOf(api.authBegin(clientId: '', clientSecret: '', port: 9500, scopes: googleScopes)), 'invalid_params');
    expect(await errorOf(api.authBegin(clientId: client.clientId, clientSecret: '', port: 80, scopes: googleScopes)), 'invalid_params');
  }, skip: skip);

  test("the clients file Mail writes is the one the backend's Gmail reads", () async {
    // Without the file the client is missing; with it the backend goes on to the keyring
    // (which this test has none of): the 0600 file in the 0700 folder passed its checks.
    expect(await errorOf(api.gmailInvalidate('me@gmail.com')), 'no error');
    expect(await errorOf(api.mailList('me@gmail.com')), anyOf('gmail_client_unreadable', 'gmail_client_missing'));
    FileOAuthClientStore(backendConfig: '$config/omamail', settings: SettingsStore('$config/settings.json')).saveGoogleClient('me@gmail.com', client);
    expect(await errorOf(api.mailList('me@gmail.com')), anyOf('gmail_keyring_failed', 'gmail_token_missing'));
  }, skip: skip);

  test('Microsoft: the form gate keeps credentials on Microsoft hosts', () async {
    for (final tenant in ['https://evil.example', 'a/b', '..', 'a\n']) {
      expect(await errorOf(api.authForm(provider: 'outlook', endpoint: 'device', tenant: tenant, body: deviceAuthorizationBody(msClient, microsoftScopes))), 'invalid_params', reason: tenant);
    }
    expect(await errorOf(api.authForm(provider: 'outlook', endpoint: 'elsewhere', body: 'a=b')), 'invalid_params');
    expect(await errorOf(api.authForm(provider: 'outlook', endpoint: 'token', tenant: 'consumers', body: 'a=b\nc')), 'invalid_params');
  }, skip: skip);

  test('Microsoft: the refresh-token calls are bound to the saved entry and its client', () async {
    expect(await errorOf(api.authStore('outlook:nobody@outlook.com', msClient, 'synthetic')), 'auth_account_missing');
    expect(await errorOf(api.authStore('outlook:me@outlook.com', 'ffffffff-1111-2222-3333-444455556666', 'synthetic')), 'auth_client_invalid');
    expect(await errorOf(api.authClear('outlook:me@outlook.com', 'ffffffff-1111-2222-3333-444455556666')), 'auth_client_invalid');
    expect(await errorOf(api.authStore('outlook:me@outlook.com', msClient, 'bad\ntoken')), 'auth_secret_invalid');
    // The right entry and client reach the keyring, which this test has none of.
    expect(await errorOf(api.authStore('outlook:me@outlook.com', msClient, 'synthetic')), 'auth_keyring_failed');
    expect(await errorOf(api.authToken('outlook:me@outlook.com')), anyOf('auth_keyring_failed', 'auth_signed_out'));
    expect(await errorOf(api.authInvalidate('outlook:me@outlook.com')), 'no error');
    expect(await errorOf(api.oauthTokenGet('outlook-refresh-token', 'outlook:me@outlook.com', msClient)), 'credential_store_unavailable');
  }, skip: skip);

  test('Microsoft: the IMAP check with a token (XOAUTH2) is a valid request', () async {
    final closed = await freePort();
    final settings = {...outlookSettings('me@outlook.com', work: false), 'imapHost': '127.0.0.1', 'imapPort': closed, 'insecure': true};
    final code = await errorOf(api.imapVerifyOAuth(settings, 'synthetic-access-token'));
    expect(code, isNot('invalid_params'));
    expect(code, isNot('no error'));
  }, skip: skip);
}
