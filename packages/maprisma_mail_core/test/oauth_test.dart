import 'dart:convert';
import 'dart:io';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';
import 'package:test/test.dart';

const client = GoogleClient(clientId: '123456789-abcdef.apps.googleusercontent.com', clientSecret: 'GOCSPX-synthetic', projectId: 'my-mail');
const msClient = '0a1b2c3d-1111-2222-3333-444455556666';

Matcher problem(String code) => throwsA(isA<SetupProblem>().having((p) => p.code, 'code', code));

AccountSetup setupOn(FakeMailBackend fake, {OAuthClientStore? clients, Future<void> Function(Duration)? pause}) =>
    AccountSetup(MailApi(fake), clients: clients, pause: pause ?? (_) async {}, clearRegistry: (stillCurrent) async {
      if (!await stillCurrent()) return false;
      fake.registry = {'version': 1, 'accounts': [], 'activeId': ''};
      return true;
    });

List<Map> registryAccounts(FakeMailBackend fake) => [for (final a in fake.registry['accounts'] as List) a as Map];

void main() {
  group('Google client input', () {
    test('the downloaded JSON (installed), its path, or the ID and secret typed in', () {
      final json = jsonEncode({'installed': {'client_id': client.clientId, 'client_secret': 'GOCSPX-x', 'project_id': 'p1'}});
      final a = parseGoogleClient(json);
      expect(a.clientId, client.clientId);
      expect(a.clientSecret, 'GOCSPX-x');
      expect(a.projectId, 'p1');
      expect(a.short, 'p1 · 123456789');

      final b = parseGoogleClient('${client.clientId}\nGOCSPX-two');
      expect(b.clientSecret, 'GOCSPX-two');
      expect(parseGoogleClient('GOCSPX-first ${client.clientId}').clientSecret, 'GOCSPX-first');

      final dir = Directory.systemTemp.createTempSync('mail-client-');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/client_secret_1.json').writeAsStringSync(json);
      expect(parseGoogleClient('${dir.path}/client_secret_1.json').clientId, client.clientId);
      expect(parseGoogleClient('~/client_secret_1.json', home: dir.path).clientSecret, 'GOCSPX-x');
      expect(() => parseGoogleClient('${dir.path}/missing.json'), problem('google_client_unreadable'));
    });

    test('a web client, broken JSON, no ID and control characters are refused', () {
      expect(() => parseGoogleClient(''), problem('google_client_missing'));
      expect(() => parseGoogleClient(jsonEncode({'web': {'client_id': client.clientId}})), problem('google_client_web'));
      expect(() => parseGoogleClient('{"installed": '), problem('google_client_json_invalid'));
      expect(() => parseGoogleClient('not-a-client-id'), problem('google_client_invalid'));
      expect(() => parseGoogleClient(jsonEncode({'installed': {'client_id': client.clientId, 'client_secret': 'a\nb'}})), problem('google_client_invalid'));
      expect(validGoogleClientId('123-abc.apps.googleusercontent.com'), isTrue);
      expect(validGoogleClientId('abc-abc.apps.googleusercontent.com'), isFalse);
    });
  });

  group('where the clients are kept', () {
    late Directory dir;
    late FileOAuthClientStore store;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('mail-oauth-');
      store = FileOAuthClientStore(backendConfig: '${dir.path}/omamail', settings: SettingsStore('${dir.path}/settings.json'));
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test("omamail's credentials.json: 0600 in a 0700 folder, the last one used first", () {
      expect(store.googleClient(), isNull);
      store.saveGoogleClient('One@Gmail.com', client);
      const other = GoogleClient(clientId: '42-other.apps.googleusercontent.com', clientSecret: 'GOCSPX-o');
      store.saveGoogleClient('two@gmail.com', other);
      final file = File(store.file);
      expect(file.statSync().mode & 0x1ff, 0x180);
      expect(Directory('${dir.path}/omamail').statSync().mode & 0x1ff, 0x1c0);
      final json = jsonDecode(file.readAsStringSync()) as Map;
      expect(json['version'], 2);
      final accounts = json['accounts'] as List;
      expect([for (final a in accounts) (a as Map)['id']], ['two@gmail.com', 'one@gmail.com']);
      expect(((accounts.last as Map)['installed'] as Map)['client_secret'], 'GOCSPX-synthetic');
      expect(store.googleClient('one@gmail.com'), client);
      expect(store.googleClient(), other, reason: 'a new account starts with the last client');
      expect(store.googleClient('new@gmail.com'), other);
      expect(dir.listSync().whereType<File>().where((f) => f.path.endsWith('.tmp')), isEmpty);
    });

    test("a console download put there by hand is read (omamail's single-client form)", () {
      Directory('${dir.path}/omamail').createSync();
      File(store.file).writeAsStringSync(jsonEncode({'installed': {'client_id': client.clientId, 'client_secret': 's'}}));
      expect(store.googleClient('any@gmail.com')?.clientSecret, 's');
      store.saveGoogleClient('me@gmail.com', client);
      final accounts = (jsonDecode(File(store.file).readAsStringSync()) as Map)['accounts'] as List;
      expect(accounts.length, 2, reason: 'the nameless client is kept for the accounts that use it');
    });

    test('the Microsoft client ID goes into settings.json (a public client: no secret)', () {
      store.microsoftClientId = msClient;
      expect(store.microsoftClientId, msClient);
      expect(File('${dir.path}/settings.json').readAsStringSync(), contains(msClient));
      expect(() => store.microsoftClientId = 'not-a-guid', throwsArgumentError);
    });
  });

  group('Microsoft answers', () {
    test('only Microsoft pages as the place to enter the code', () {
      expect(microsoftVerificationUri('https://microsoft.com/devicelogin'), 'https://microsoft.com/devicelogin');
      expect(microsoftVerificationUri('https://login.microsoftonline.com/common/oauth2/deviceauth'), isNotEmpty);
      expect(microsoftVerificationUri('https://microsoft.com.evil.example/devicelogin'), '');
      expect(microsoftVerificationUri('http://microsoft.com/devicelogin'), '');
    });

    test('errors become plain codes', () {
      expect(microsoftProblem({'error': 'invalid_client', 'error_description': 'AADSTS7000218: The request body must contain client_assertion'}), 'microsoft_public_client_off');
      expect(microsoftProblem({'error': 'unauthorized_client', 'error_codes': [700016]}), 'microsoft_client_unknown');
      expect(microsoftProblem({'error': 'invalid_request', 'error_codes': [50020]}), 'microsoft_account_type');
      expect(microsoftProblem({'error': 'expired_token'}), 'microsoft_code_expired');
      expect(microsoftProblem({'error': 'authorization_declined'}), 'signin_declined');
      expect(parseTokenResponse(400, '{"error":"authorization_pending"}').pending, isTrue);
      expect(parseTokenResponse(400, '{"error":"slow_down"}').slowDown, isTrue);
      expect(parseTokenResponse(400, jsonEncode({'error': 'invalid_grant', 'suberror': 'consent_required'})).consentRequired, isTrue);
      expect(() => parseDeviceResponse(200, jsonEncode({'device_code': 'd', 'user_code': 'u', 'verification_uri': 'https://evil.example/'})), problem('microsoft_failed'));
    });

    test('scopes by full or short name; an id token names who signed in', () {
      expect(missingMailScopes('https://outlook.office.com/IMAP.AccessAsUser.All https://outlook.office.com/SMTP.Send'), isEmpty);
      expect(missingMailScopes('IMAP.AccessAsUser.All'), ['https://outlook.office.com/SMTP.Send']);
      expect(scopeListed('Mail.Send Calendars.ReadWrite', microsoftGraphScopes.first), isTrue);
      String part(Map<String, Object?> m) => base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
      final token = '${part({'alg': 'none'})}.${part({'preferred_username': 'Me@Outlook.com', 'tid': 't', 'oid': 'o'})}.';
      expect(signedInAs(token), 'me@outlook.com');
      expect(microsoftAccountKey(token), 't/o');
      expect(sameMicrosoftAccount(token, 'me@outlook.com', ''), isTrue);
      expect(sameMicrosoftAccount(token, 'other@outlook.com', ''), isFalse);
      expect(sameMicrosoftAccount(token, 'other@outlook.com', 't/o'), isTrue, reason: 'the object id wins over the name');
    });

    test('Outlook settings: Microsoft 365 sends by its own SMTP host or Graph', () {
      expect(outlookSettings('a@outlook.com', work: false)['smtpHost'], 'smtp-mail.outlook.com');
      expect(outlookSettings('a@outlook.com', work: false, graphSend: true)['send'], '', reason: 'Graph sending is for work or school');
      final work = outlookSettings('a@contoso.com', work: true, graphSend: true);
      expect(work['smtpHost'], 'smtp.office365.com');
      expect(work['send'], 'graph');
      expect(work['tenant'], 'organizations');
    });
  });

  group('Google sign-in', () {
    test('browser, poll, then the account: client in the clients file, no secret in the registry', () async {
      final fake = FakeMailBackend()..googlePendingPolls = 2;
      final clients = MemoryOAuthClientStore();
      final opened = <String>[];
      final stages = <String>[];
      late SignInFlow flow;
      flow = SignInFlow(onChange: () => stages.add(flow.stage));
      final id = await setupOn(fake, clients: clients).addGoogle(client: client, flow: flow, openBrowser: opened.add, loginHint: 'me@gmail.com', senderName: 'Me', label: 'Private');
      expect(id, 'me@gmail.com');
      expect(opened.single, startsWith('https://accounts.google.com/'));
      expect(flow.url, opened.single);
      expect(stages, containsAllInOrder(['browser', 'saving']));
      final begin = fake.callParams[fake.calls.indexOf('auth.begin')];
      expect(begin['port'], googleLoopbackPort);
      expect(begin['scopes'], googleScopes);
      expect(begin['loginHint'], 'me@gmail.com');
      expect(fake.calls.where((c) => c == 'auth.poll').length, 3);
      final saved = registryAccounts(fake).single;
      expect(saved['provider'], 'gmail');
      expect(saved['email'], 'me@gmail.com');
      expect(saved['clientId'], client.clientId);
      expect(saved['senderName'], 'Me');
      expect(saved['label'], 'Private');
      expect(jsonEncode(fake.registry), isNot(contains('GOCSPX')), reason: 'the client secret stays out of accounts.json');
      expect(fake.registry['activeId'], 'me@gmail.com');
      expect(clients.googleClient('me@gmail.com'), client);
      expect(fake.secrets['google-refresh-token/me@gmail.com/${client.clientId}'], 'google-refresh');
      expect(fake.calls, contains('gmail.invalidate'));
    });

    test('the address is the one Google names, whatever was typed as a hint', () async {
      final fake = FakeMailBackend()..googleEmail = 'Real.Name@gmail.com';
      final id = await setupOn(fake).addGoogle(client: client, flow: SignInFlow(), openBrowser: (_) {}, loginHint: 'typo@gmail.com');
      expect(id, 'real.name@gmail.com');
      expect(registryAccounts(fake).single['email'], 'Real.Name@gmail.com');
    });

    test('a taken loopback port: the next one', () async {
      final fake = FakeMailBackend()..busyPorts.addAll({googleLoopbackPort, googleLoopbackPort + 1});
      await setupOn(fake).addGoogle(client: client, flow: SignInFlow(), openBrowser: (_) {});
      expect(fake.callParams.where((p) => p.containsKey('scopes')).map((p) => p['port']), [googleLoopbackPort, googleLoopbackPort + 1, googleLoopbackPort + 2]);
    });

    test('Cancel ends the backend flow and saves nothing', () async {
      final fake = FakeMailBackend()..googlePendingPolls = 1000;
      final flow = SignInFlow();
      final setup = AccountSetup(MailApi(fake), pause: (_) async {
        if (fake.calls.where((c) => c == 'auth.poll').length >= 3) flow.cancel();
      });
      await expectLater(setup.addGoogle(client: client, flow: flow, openBrowser: (_) {}), problem('cancelled'));
      expect(fake.cancelledFlows, ['flow-1']);
      expect(fake.registry['accounts'], isEmpty);
    });

    test('permissions unticked on the consent screen, or a refused client: plain codes, nothing saved', () async {
      final fake = FakeMailBackend()..googlePollError = 'auth_missing_scope';
      await expectLater(setupOn(fake).addGoogle(client: client, flow: SignInFlow(), openBrowser: (_) {}), problem('google_missing_scope'));
      fake
        ..googlePollError = null
        ..googleTokenError = 'invalid_client';
      await expectLater(setupOn(fake).addGoogle(client: client, flow: SignInFlow(), openBrowser: (_) {}), problem('google_client_refused'));
      fake
        ..googleTokenError = null
        ..googlePollError = 'auth_keyring_failed';
      await expectLater(setupOn(fake).addGoogle(client: client, flow: SignInFlow(), openBrowser: (_) {}), problem('keyring_unavailable'));
      expect(fake.registry['accounts'], isEmpty);
      expect(() => setupOn(fake).addGoogle(client: const GoogleClient(clientId: 'nope'), flow: SignInFlow(), openBrowser: (_) {}), problem('google_client_invalid'));
    });

    test('Cancel while the finishing poll is on its way: nothing saved, the token undone', () async {
      final fake = FakeMailBackend()..googlePendingPolls = 1;
      final clients = MemoryOAuthClientStore();
      final flow = SignInFlow();
      var polls = 0;
      fake.beforeAnswer = (method) {
        if (method == 'auth.poll' && ++polls == 2) flow.cancel();
      };
      await expectLater(setupOn(fake, clients: clients).addGoogle(client: client, flow: flow, openBrowser: (_) {}), problem('cancelled'));
      expect(fake.registry['accounts'], isEmpty);
      expect(clients.googleClient(), isNull);
      expect(fake.secrets.keys.where((k) => k.startsWith('google-refresh-token/')), isEmpty);
    });

    test('Cancel after the browser came back but before the next poll: the stored token is undone', () async {
      final fake = FakeMailBackend()..googlePendingPolls = 1;
      final flow = SignInFlow();
      final setup = setupOn(fake, pause: (_) async {
        // The first poll answered pending; the backend has stored the grant meanwhile.
        if (fake.calls.where((c) => c == 'auth.poll').length == 1) flow.cancel();
      });
      await expectLater(setup.addGoogle(client: client, flow: flow, openBrowser: (_) {}), problem('cancelled'));
      expect(fake.registry['accounts'], isEmpty);
      expect(fake.secrets.keys.where((k) => k.startsWith('google-refresh-token/')), isEmpty);
      expect(fake.googleFlows, isEmpty, reason: 'the flow is finished or cancelled, never left running');
    });

    test("a failed save puts omamail's token for the address back", () async {
      final fake = FakeMailBackend()..failing['accounts.save'] = 'accounts_write_failed';
      fake.secrets['google-refresh-token/me@gmail.com/${client.clientId}'] = 'omamail-token';
      await expectLater(setupOn(fake).addGoogle(client: client, flow: SignInFlow(), openBrowser: (_) {}, loginHint: 'me@gmail.com'), problem('save_failed'));
      expect(fake.secrets['google-refresh-token/me@gmail.com/${client.clientId}'], 'omamail-token');
    });

    test('an earlier token that could not be known is never deleted while omamail is installed', () async {
      final fake = FakeMailBackend()..failing['accounts.save'] = 'accounts_write_failed';
      final setup = AccountSetup(MailApi(fake), pause: (_) async {}, omamailInstalled: () => true);
      // No address typed: which address Google names is not known before.
      await expectLater(setup.addGoogle(client: client, flow: SignInFlow(), openBrowser: (_) {}), problem('save_failed'));
      expect(fake.secrets['google-refresh-token/me@gmail.com/${client.clientId}'], 'google-refresh');
      // Signed in as another address than typed: the same.
      fake.googleEmail = 'other@gmail.com';
      await expectLater(setup.addGoogle(client: client, flow: SignInFlow(), openBrowser: (_) {}, loginHint: 'me@gmail.com'), problem('save_failed'));
      expect(fake.secrets['google-refresh-token/other@gmail.com/${client.clientId}'], 'google-refresh');
    });

    test('a registry that cannot be saved leaves no refresh token of a new account', () async {
      final fake = FakeMailBackend()..failing['accounts.save'] = 'accounts_write_failed';
      await expectLater(setupOn(fake).addGoogle(client: client, flow: SignInFlow(), openBrowser: (_) {}), problem('save_failed'));
      expect(fake.secrets.keys.where((k) => k.startsWith('google-refresh-token/')), isEmpty);
    });

    test('the Gmail account reads with Gmail queries: labels, no Archive mailbox', () async {
      final fake = FakeMailBackend();
      final id = await setupOn(fake).addGoogle(client: client, flow: SignInFlow(), openBrowser: (_) {});
      fake.folders[id] = {'inbox': [FakeMessage(id: 'g1', subject: 'Hello', fromName: 'Ann', fromEmail: 'ann@example.org', body: 'Hi')]};
      final mail = MailController(api: MailApi(fake), notifications: fake.notifications);
      addTearDown(mail.dispose);
      await mail.start();
      expect(mail.account?.provider, 'gmail');
      expect(mail.mailboxes, isNot(contains('archive')));
      expect(mail.messages.single.subject, 'Hello');
      expect(mail.canDo(MailOperation.archive), isTrue);
      expect(mail.canMove, isFalse, reason: 'Gmail moves by labels, not folders');
      final watch = fake.callParams[fake.calls.indexOf('mail.watch')];
      expect(watch['query'], 'in:inbox is:unread');
    });
  });

  group('Microsoft sign-in', () {
    test('code on screen, browser, poll, IMAP check, then the account and its token', () async {
      final fake = FakeMailBackend()..microsoftPendingPolls = 2;
      final clients = MemoryOAuthClientStore();
      final opened = <String>[];
      final codes = <String>[];
      late SignInFlow flow;
      flow = SignInFlow(onChange: () {
        if (flow.code != null) codes.add(flow.code!.userCode);
      });
      final added = await setupOn(fake, clients: clients).addMicrosoft(email: 'me@outlook.com', clientId: msClient.toUpperCase(), flow: flow, openBrowser: opened.add, senderName: 'Me');
      expect(added.id, 'outlook:me@outlook.com');
      expect(added.graphProblem, '');
      expect(codes.toSet(), {'ABCD-1001'});
      expect(opened, ['https://microsoft.com/devicelogin']);
      final device = fake.callParams[fake.calls.indexOf('auth.form')];
      expect(device['endpoint'], 'device');
      expect(device['tenant'], 'consumers');
      expect(Uri.splitQueryString(device['body'] as String)['scope'], microsoftScopes.join(' '));
      final verify = fake.callParams[fake.calls.indexOf('imap.request')];
      expect(verify['oauth'], isTrue);
      expect(verify['credential'], 'ms-access');
      expect((verify['settings'] as Map)['imapHost'], 'outlook.office365.com');
      final saved = registryAccounts(fake).single;
      expect(saved['provider'], 'outlook');
      expect(saved['clientId'], msClient);
      expect((saved['imap'] as Map)['tenant'], '');
      expect((saved['imap'] as Map)['send'], '');
      expect(jsonEncode(fake.registry), isNot(contains('ms-refresh')));
      expect(fake.secrets['outlook-refresh-token/outlook:me@outlook.com/$msClient'], 'ms-refresh');
      expect(fake.calls.indexOf('accounts.save'), lessThan(fake.calls.indexOf('auth.store')), reason: 'auth.store reads the saved entry');
      expect(clients.microsoftClientId, msClient);
      expect(fake.calls, isNot(contains('auth.token')), reason: 'no Graph without "Send through Microsoft Graph"');
    });

    test('work or school with Graph sending: the second code when Graph needs consent', () async {
      final fake = FakeMailBackend()..microsoftUser = 'me@contoso.com';
      final codes = <({String code, bool graph})>[];
      late SignInFlow flow;
      flow = SignInFlow(onChange: () {
        final c = flow.code;
        if (c != null && !codes.any((x) => x.code == c.userCode)) codes.add((code: c.userCode, graph: c.graph));
      });
      final added = await setupOn(fake).addMicrosoft(email: 'me@contoso.com', clientId: msClient, work: true, graphSend: true, flow: flow, openBrowser: (_) {});
      expect(added.graphProblem, '');
      expect(codes, [(code: 'ABCD-1001', graph: false), (code: 'ABCD-1002', graph: true)]);
      final forms = [for (var i = 0; i < fake.calls.length; i++) if (fake.calls[i] == 'auth.form') fake.callParams[i]];
      expect(forms.first['tenant'], 'organizations');
      final graphDevice = forms.where((f) => f['endpoint'] == 'device').last;
      expect(Uri.splitQueryString(graphDevice['body'] as String)['scope'], microsoftGraphSignInScopes.join(' '));
      final imap = registryAccounts(fake).single['imap'] as Map;
      expect(imap['send'], 'graph');
      expect(imap['tenant'], 'organizations');
      expect(imap['smtpHost'], 'smtp.office365.com');
      expect(fake.secrets['outlook-refresh-token/outlook:me@contoso.com/$msClient'], 'ms-graph-refresh');
    });

    test('Graph already consented: no second code', () async {
      final fake = FakeMailBackend()
        ..microsoftUser = 'me@contoso.com'
        ..graphConsented = true;
      final added = await setupOn(fake).addMicrosoft(email: 'me@contoso.com', clientId: msClient, work: true, graphSend: true, flow: SignInFlow(), openBrowser: (_) {});
      expect(added.graphProblem, '');
      expect(fake.deviceCodes.length, 1);
    });

    test('the second code entered as someone else: the mailbox stays, Graph is refused', () async {
      final fake = FakeMailBackend()..microsoftUser = 'me@contoso.com';
      final setup = AccountSetup(MailApi(fake), pause: (_) async {
        if (fake.deviceCodes.length == 2) fake.microsoftObjectId = 'someone-else';
      });
      final added = await setup.addMicrosoft(email: 'me@contoso.com', clientId: msClient, work: true, graphSend: true, flow: SignInFlow(), openBrowser: (_) {});
      expect(added.graphProblem, 'graph_other_account');
      expect(registryAccounts(fake), hasLength(1));
      expect(fake.secrets['outlook-refresh-token/outlook:me@contoso.com/$msClient'], 'ms-refresh');
    });

    test('IMAP switched off in Outlook.com: said so, nothing saved', () async {
      final fake = FakeMailBackend()..outlookImapOff = true;
      await expectLater(setupOn(fake).addMicrosoft(email: 'me@outlook.com', clientId: msClient, flow: SignInFlow(), openBrowser: (_) {}), problem('microsoft_imap_refused'));
      expect(fake.registry['accounts'], isEmpty);
      expect(fake.secrets, isEmpty);
    });

    test('public client flows off, an expired code, a missing permission: plain codes', () async {
      final fake = FakeMailBackend()
        ..microsoftDeviceError = 'invalid_client'
        ..microsoftErrorDescription = 'AADSTS7000218: The request body must contain the following parameter: client_assertion or client_secret.';
      await expectLater(setupOn(fake).addMicrosoft(email: 'me@outlook.com', clientId: msClient, flow: SignInFlow(), openBrowser: (_) {}), problem('microsoft_public_client_off'));
      fake
        ..microsoftDeviceError = null
        ..microsoftTokenError = 'expired_token';
      await expectLater(setupOn(fake).addMicrosoft(email: 'me@outlook.com', clientId: msClient, flow: SignInFlow(), openBrowser: (_) {}), problem('microsoft_code_expired'));
      fake
        ..microsoftTokenError = null
        ..microsoftMailScope = 'https://outlook.office.com/IMAP.AccessAsUser.All';
      await expectLater(setupOn(fake).addMicrosoft(email: 'me@outlook.com', clientId: msClient, flow: SignInFlow(), openBrowser: (_) {}), problem('microsoft_missing_scope'));
      expect(() => setupOn(fake).addMicrosoft(email: 'me@outlook.com', clientId: 'abc', flow: SignInFlow(), openBrowser: (_) {}), problem('microsoft_client_invalid'));
      expect(() => setupOn(fake).addMicrosoft(email: 'me', clientId: msClient, flow: SignInFlow(), openBrowser: (_) {}), problem('email_invalid'));
      expect(fake.registry['accounts'], isEmpty);
    });

    test('Cancel while the code waits: polling stops, nothing saved', () async {
      final fake = FakeMailBackend()..microsoftPendingPolls = 1000;
      final flow = SignInFlow();
      final setup = AccountSetup(MailApi(fake), pause: (_) async {
        if ((fake.deviceCodes['device-1']?.polls ?? 0) >= 2) flow.cancel();
      });
      await expectLater(setup.addMicrosoft(email: 'me@outlook.com', clientId: msClient, flow: flow, openBrowser: (_) {}), problem('cancelled'));
      expect(fake.registry['accounts'], isEmpty);
      final polls = fake.deviceCodes['device-1']!.polls;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fake.deviceCodes['device-1']!.polls, polls);
    });

    test('a token that cannot be stored: the registry goes back', () async {
      final fake = FakeMailBackend()..failing['auth.store'] = 'auth_keyring_failed';
      await expectLater(setupOn(fake).addMicrosoft(email: 'me@outlook.com', clientId: msClient, flow: SignInFlow(), openBrowser: (_) {}), problem('keyring_unavailable'));
      expect(fake.registry['accounts'], isEmpty);
    });

    test('the Outlook account moves by IMAP folders from the inbox', () async {
      final fake = FakeMailBackend();
      await setupOn(fake).addMicrosoft(email: 'me@outlook.com', clientId: msClient, flow: SignInFlow(), openBrowser: (_) {});
      final mail = MailController(api: MailApi(fake), notifications: fake.notifications);
      addTearDown(mail.dispose);
      await mail.start();
      expect(mail.account?.provider, 'outlook');
      expect(mail.canMove, isTrue);
      expect(await mail.moveTargets(), ['Projects', 'Receipts']);
    });
  });

  group('removing an OAuth account', () {
    test('Gmail: the refresh token goes only with "delete the saved password"', () async {
      final fake = FakeMailBackend();
      final setup = setupOn(fake);
      final id = await setup.addGoogle(client: client, flow: SignInFlow(), openBrowser: (_) {});
      await setup.remove(id, deleteSecret: false);
      expect(fake.secrets['google-refresh-token/me@gmail.com/${client.clientId}'], 'google-refresh', reason: 'omamail may read the same entry');
      final again = await setup.addGoogle(client: client, flow: SignInFlow(), openBrowser: (_) {});
      fake.registry['accounts'] = [...fake.registry['accounts'] as List, {'provider': 'imap', 'email': 'keep@example.org'}];
      await setup.remove(again, deleteSecret: true);
      expect(fake.secrets.keys.where((k) => k.startsWith('google-refresh-token/')), isEmpty);
      expect(fake.calls, contains('gmail.invalidate'));
    });

    test('Outlook: the entry goes first, then the exact keyring item', () async {
      final fake = FakeMailBackend();
      final setup = setupOn(fake);
      final added = await setup.addMicrosoft(email: 'me@outlook.com', clientId: msClient, flow: SignInFlow(), openBrowser: (_) {});
      fake.registry['accounts'] = [...fake.registry['accounts'] as List, {'provider': 'imap', 'email': 'keep@example.org'}];
      fake.calls.clear();
      fake.callParams.clear();
      await setup.remove(added.id, deleteSecret: true);
      final delete = fake.calls.indexOf('credentials.delete');
      expect(delete, greaterThan(fake.calls.indexOf('accounts.save')));
      expect(fake.callParams[delete], {'kind': 'outlook-refresh-token', 'accountId': 'outlook:me@outlook.com', 'clientId': msClient});
      expect(fake.calls, isNot(contains('auth.clear')));
      expect(fake.secrets.keys.where((k) => k.startsWith('outlook-refresh-token/')), isEmpty);
      expect(registryAccounts(fake).single['email'], 'keep@example.org');
    });

    test('a removal that fails signs nobody out', () async {
      final fake = FakeMailBackend();
      final setup = setupOn(fake);
      final ms = await setup.addMicrosoft(email: 'me@outlook.com', clientId: msClient, flow: SignInFlow(), openBrowser: (_) {});
      final google = await setup.addGoogle(client: client, flow: SignInFlow(), openBrowser: (_) {});
      fake.calls.clear();
      fake.failing['accounts.save'] = 'accounts_busy';
      await expectLater(setup.remove(ms.id, deleteSecret: true), problem('accounts_busy'));
      await expectLater(setup.remove(google, deleteSecret: true), problem('accounts_busy'));
      expect(fake.calls, isNot(anyOf(contains('auth.clear'), contains('credentials.delete'))));
      expect(fake.secrets['outlook-refresh-token/outlook:me@outlook.com/$msClient'], 'ms-refresh');
      expect(fake.secrets['google-refresh-token/me@gmail.com/${client.clientId}'], 'google-refresh');
      expect(registryAccounts(fake), hasLength(2));
    });

    test('Outlook without deleting: the token stays, its cached access goes', () async {
      final fake = FakeMailBackend();
      final setup = setupOn(fake);
      final added = await setup.addMicrosoft(email: 'me@outlook.com', clientId: msClient, flow: SignInFlow(), openBrowser: (_) {});
      fake.registry['accounts'] = [...fake.registry['accounts'] as List, {'provider': 'imap', 'email': 'keep@example.org'}];
      fake.calls.clear();
      await setup.remove(added.id, deleteSecret: false);
      expect(fake.calls, contains('auth.invalidate'));
      expect(fake.calls, isNot(contains('auth.clear')));
      expect(fake.secrets['outlook-refresh-token/outlook:me@outlook.com/$msClient'], 'ms-refresh');
    });
  });
}
