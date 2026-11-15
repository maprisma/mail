// Why a server refused a sign-in (the setup's "t-online.de says: … (AUTHENTICATIONFAILED)"): only
// an allowlisted IMAP response code from a JSON-RPC error's data; the server's prose never.
import 'dart:async';
import 'dart:convert';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';
import 'package:test/test.dart';

AccountForm tOnline({String secret = 'hunter22x', String username = ''}) => AccountForm(
    kind: AccountKind.imap,
    email: 'Uwe.Example@t-online.de',
    secret: secret,
    username: username,
    imapHost: 'secureimap.t-online.de',
    smtpHost: 'securesmtp.t-online.de');

void main() {
  group('serverResponseCode: only an allowlisted code, never the server\'s prose', () {
    test('RFC 5530 codes, anywhere in the reply, upper case', () {
      expect(serverResponseCode('A1 NO [AUTHENTICATIONFAILED] Authentication failed.'), 'AUTHENTICATIONFAILED');
      expect(serverResponseCode('a1 no [unavailable] try later'), 'UNAVAILABLE');
      expect(serverResponseCode('A1 NO [LIMIT 3] too many'), 'LIMIT');
      for (final c in serverResponseCodes) {
        expect(serverResponseCode('A1 NO [$c] x'), c);
      }
      expect(serverResponseCode({'serverText': 'NO [EXPIRED] password expired for uwe'}), 'EXPIRED');
    });

    test('an unknown code or none: nothing', () {
      expect(serverResponseCode('A1 NO [ALERT] Your password hunter22x is wrong'), '');
      expect(serverResponseCode('A1 NO [hunter22x] bad'), '', reason: 'a "code" made of the password is not one of ours');
      expect(serverResponseCode('A1 NO Login failed for uwe@t-online.de'), '');
      expect(serverResponseCode(null), '');
      expect(serverResponseCode(42), '');
      expect(serverResponseCode({'other': '[AUTHENTICATIONFAILED]'}), '');
    });

    test('a known code after an unknown one is found', () {
      expect(serverResponseCode('NO [ALERT] hello [CONTACTADMIN] call us'), 'CONTACTADMIN');
    });
  });

  group('the setup gets the code and the host, nothing else of the reply', () {
    test('a refused t-online password: auth_failed, AUTHENTICATIONFAILED, the host', () async {
      final fake = FakeMailBackend()
        ..refusalData = 'A1 NO [AUTHENTICATIONFAILED] Login for uwe.example@t-online.de with password aHVudGVyMjJ4 (hunter22x) refused';
      SetupProblem? problem;
      try {
        await AccountSetup(MailApi(fake)).add(tOnline());
      } on SetupProblem catch (p) {
        problem = p;
      }
      expect(problem!.code, 'auth_failed');
      expect(problem.server, 'secureimap.t-online.de');
      expect(problem.responseCode, 'AUTHENTICATIONFAILED');
      expect(problem.toString(), isNot(contains('hunter')));
      expect(fake.secrets, isEmpty);
    });

    test('omamail 0.11 sends no words: no code, the host still known', () async {
      final fake = FakeMailBackend();
      await expectLater(
          AccountSetup(MailApi(fake)).add(tOnline()),
          throwsA(isA<SetupProblem>().having((p) => p.responseCode, 'code', '').having((p) => p.server, 'server', 'secureimap.t-online.de')));
    });

    test('JMAP: the server is the session URL\'s host, else the address\'s domain', () async {
      final fake = FakeMailBackend()..refusalData = 'Unauthorized';
      final form = AccountForm(kind: AccountKind.jmap, email: 'robin@fastmail.com', secret: 'wrong-one', jmapServer: 'https://api.fastmail.com/jmap/session');
      await expectLater(AccountSetup(MailApi(fake)).add(form),
          throwsA(isA<SetupProblem>().having((p) => p.server, 'server', 'api.fastmail.com').having((p) => p.responseCode, 'code', '')));
      final bare = AccountForm(kind: AccountKind.jmap, email: 'robin@fastmail.com', secret: 'wrong-one');
      await expectLater(AccountSetup(MailApi(fake)).add(bare), throwsA(isA<SetupProblem>().having((p) => p.server, 'server', 'fastmail.com')));
    });
  });

  test('the client keeps an error\'s data', () async {
    final lines = StreamController<String>();
    final sent = <Map<String, dynamic>>[];
    final client = RpcClient(lines: lines.stream, write: (f) => sent.add(jsonDecode(f) as Map<String, dynamic>));
    final call = client.call('imap.request');
    lines.add(jsonEncode({'jsonrpc': '2.0', 'id': sent.single['id'], 'error': {'code': -32000, 'message': 'mail_auth_failed', 'data': {'serverText': 'NO nope'}}}));
    await expectLater(call, throwsA(isA<RpcError>().having((e) => e.message, 'message', 'mail_auth_failed').having((e) => e.data, 'data', {'serverText': 'NO nope'})));
    await lines.close();
  });
}
