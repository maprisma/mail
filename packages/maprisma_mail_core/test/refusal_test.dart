// Why a server refused a sign-in (the setup's "t-online.de answered: …"): the server's words
// from a JSON-RPC error's data, cleaned (one line, bounded, no password, user name or address).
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
  group('serverReason', () {
    const secrets = ['hunter22x', 'uwe.example@t-online.de', 'Uwe.Example@t-online.de'];
    test('the IMAP tag and NO go; the rest stays', () {
      expect(serverReason('A1 NO [AUTHENTICATIONFAILED] Authentication failed.', secrets: secrets), '[AUTHENTICATIONFAILED] Authentication failed.');
      expect(serverReason('* BYE Too many login failures', secrets: secrets), 'Too many login failures');
      expect(serverReason('No such user here', secrets: secrets), 'No such user here', reason: 'a sentence starting with "No" is kept');
    });

    test('the password, the user name and the address never come back', () {
      final r = serverReason('O1 NO LOGIN failed for UWE.EXAMPLE@T-ONLINE.DE (user uwe.example, password hunter22x) from 1.2.3.4', secrets: secrets);
      expect(r.toLowerCase(), isNot(contains('uwe.example')));
      expect(r, isNot(contains('hunter22x')));
      expect(r, contains('LOGIN failed for ***'));
      expect(r, contains('password ***'));
    });

    test('any other address and long base64 runs go too (an echoed SASL string)', () {
      final sasl = base64.encode(utf8.encode('\u0000someone\u0000hunter22x'));
      final r = serverReason('NO bad credentials $sasl for other@example.org', secrets: const ['zzzzzzzz']);
      expect(r, 'bad credentials *** for ***');
    });

    test('one line, bounded', () {
      final r = serverReason('NO line one\r\nline\ttwo ${'word ' * 100}', secrets: secrets);
      expect(r, startsWith('line one line two '));
      expect(r.contains('\n'), isFalse);
      expect(r.length, lessThanOrEqualTo(serverReasonLimit + 1));
      expect(r, endsWith('…'));
    });

    test('nothing to show: no data, no words, or a password too short to find safely', () {
      expect(serverReason(null), '');
      expect(serverReason(42), '');
      expect(serverReason('A1 NO', secrets: secrets), '');
      expect(serverReason('NO  hunter22x', secrets: secrets), '', reason: 'only the redacted password was left');
      expect(serverReason('NO Login failed', secrets: const ['abc']), '');
    });

    test('a map: its serverText (or response, detail, reason, text)', () {
      expect(serverReason({'serverText': 'NO Login failed'}), 'Login failed');
      expect(serverReason({'detail': 'Mailbox locked'}), 'Mailbox locked');
      expect(serverReason({'other': 'x'}), '');
    });
  });

  group('the setup shows the server\'s words', () {
    test('a refused t-online password: auth_failed with the cleaned answer and the host', () async {
      final fake = FakeMailBackend()
        ..refusalData = 'A1 NO [AUTHENTICATIONFAILED] Login for uwe.example@t-online.de with password hunter22x refused (user Uwe.Example@t-online.de)';
      SetupProblem? problem;
      try {
        await AccountSetup(MailApi(fake)).add(tOnline());
      } on SetupProblem catch (p) {
        problem = p;
      }
      expect(problem!.code, 'auth_failed');
      expect(problem.server, 'secureimap.t-online.de');
      expect(problem.detail, '[AUTHENTICATIONFAILED] Login for *** with password *** refused (user ***)');
      expect(problem.detail.toLowerCase(), isNot(contains('uwe')));
      expect(fake.secrets, isEmpty);
    });

    test('a separate user name is redacted too', () async {
      final fake = FakeMailBackend()..refusalData = {'serverText': 'NO user mailuser42 unknown'};
      await expectLater(
          AccountSetup(MailApi(fake)).add(tOnline(username: 'mailuser42')),
          throwsA(isA<SetupProblem>().having((p) => p.detail, 'detail', 'user *** unknown')));
    });

    test('omamail 0.11 sends no words: no detail, the host still known', () async {
      final fake = FakeMailBackend();
      await expectLater(
          AccountSetup(MailApi(fake)).add(tOnline()),
          throwsA(isA<SetupProblem>().having((p) => p.detail, 'detail', '').having((p) => p.server, 'server', 'secureimap.t-online.de')));
    });

    test('JMAP: the server is the session URL\'s host, else the address\'s domain', () async {
      final fake = FakeMailBackend()..refusalData = 'Unauthorized';
      final form = AccountForm(kind: AccountKind.jmap, email: 'robin@fastmail.com', secret: 'wrong-one', jmapServer: 'https://api.fastmail.com/jmap/session');
      await expectLater(AccountSetup(MailApi(fake)).add(form),
          throwsA(isA<SetupProblem>().having((p) => p.server, 'server', 'api.fastmail.com').having((p) => p.detail, 'detail', 'Unauthorized')));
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
