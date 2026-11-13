import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';
import 'package:test/test.dart';

AccountForm imapForm({String email = 'me@gmail.com', String secret = 'app-password', String host = 'imap.gmail.com'}) =>
    AccountForm(kind: AccountKind.imap, email: email, secret: secret, imapHost: host, smtpHost: 'smtp.gmail.com', senderName: 'Me');

void main() {
  group('presets', () {
    test('Gmail is IMAP with an app password and a link to make one', () {
      final g = presetById('gmail');
      expect(g.kind, AccountKind.imap);
      expect(g.imapHost, 'imap.gmail.com');
      expect(g.imapPort, 993);
      expect(g.smtpHost, 'smtp.gmail.com');
      expect(g.helpUrl, 'https://myaccount.google.com/apppasswords');
    });

    test('the address picks the preset by its domain', () {
      expect(presetForAddress('a@GMAIL.com')?.id, 'gmail');
      expect(presetForAddress('x@icloud.com')?.id, 'icloud');
      expect(presetForAddress('x@fastmail.com')?.id, 'fastmail');
      expect(presetForAddress('x@t-online.de')?.id, 't-online');
      expect(presetForAddress('x@example.org'), isNull);
      expect(presetById('fastmail').kind, AccountKind.jmap);
    });
  });

  group('form', () {
    test('problems in the order the form reads', () {
      expect(formProblem(imapForm(email: 'nope')), 'email_invalid');
      expect(formProblem(imapForm(secret: '')), 'secret_missing');
      expect(formProblem(imapForm(secret: 'a\u0007b')), 'secret_control');
      expect(formProblem(imapForm(secret: 'pasted\n')), isNull, reason: 'a trailing line break from pasting is dropped');
      expect(formProblem(imapForm(host: 'bad host')), 'imap_host_invalid');
      expect(formProblem(AccountForm(kind: AccountKind.jmap, email: 'a@b.org', secret: 's', jmapServer: 'http://x')), 'jmap_server_invalid');
      expect(formProblem(imapForm()), isNull);
    });

    test('insecure (self-signed allowed) only for a loopback server', () {
      expect(imapSettings(imapForm())['insecure'], isFalse);
      expect(imapSettings(imapForm(host: '127.0.0.1'))['insecure'], isTrue);
      expect(imapSettings(imapForm())['username'], 'me@gmail.com');
    });
  });

  group('AccountSetup', () {
    test('checks the password, stores it in the keyring and saves the account', () async {
      final fake = FakeMailBackend();
      final id = await AccountSetup(MailApi(fake)).add(imapForm());
      expect(id, 'imap:me@gmail.com');
      expect(fake.secrets['imap-password/imap:me@gmail.com'], 'app-password');
      final saved = (fake.registry['accounts'] as List).single as Map;
      expect(saved['provider'], 'imap');
      expect(saved['senderName'], 'Me');
      expect((saved['imap'] as Map)['imapHost'], 'imap.gmail.com');
      expect(saved.toString(), isNot(contains('app-password')), reason: 'no secret in accounts.json');
      expect(fake.registry['activeId'], id);
      expect(fake.calls.indexOf('imap.request'), lessThan(fake.calls.indexOf('credentials.put')));
    });

    test('a refused password saves nothing', () async {
      final fake = FakeMailBackend();
      await expectLater(AccountSetup(MailApi(fake)).add(imapForm(secret: 'wrong')), throwsA(isA<SetupProblem>().having((p) => p.code, 'code', 'auth_failed')));
      expect(fake.secrets, isEmpty);
      expect(fake.registry['accounts'], isEmpty);
    });

    test('JMAP keeps what discovery learned', () async {
      final fake = FakeMailBackend();
      final id = await AccountSetup(MailApi(fake)).add(AccountForm(kind: AccountKind.jmap, email: 'me@fastmail.com', secret: 'app-password'));
      expect(id, 'jmap:me@fastmail.com');
      final jmap = ((fake.registry['accounts'] as List).single as Map)['jmap'] as Map;
      expect(jmap['sessionUrl'], 'https://api.example.org/jmap/session');
      expect(jmap['accountId'], 'u1');
      expect(fake.secrets['jmap-secret/jmap:me@fastmail.com'], 'app-password');
    });

    test('removing keeps the keyring entry unless asked; the last account clears the registry', () async {
      final fake = FakeMailBackend();
      final setup = AccountSetup(MailApi(fake), clearRegistry: () => fake.registry = {'version': 1, 'accounts': [], 'activeId': ''});
      await setup.add(imapForm());
      await setup.add(imapForm(email: 'two@gmail.com'));
      await setup.remove('imap:two@gmail.com', deleteSecret: false);
      expect(fake.secrets.keys, contains('imap-password/imap:two@gmail.com'));
      expect((fake.registry['accounts'] as List), hasLength(1));
      await setup.remove('imap:me@gmail.com', deleteSecret: true);
      expect(fake.secrets.keys, isNot(contains('imap-password/imap:me@gmail.com')));
      expect(fake.registry['accounts'], isEmpty);
    });
  });

  group('threads (IMAP, built locally)', () {
    Summary s(String id, String subject, {String date = '2026-11-13T10:00:00Z', String messageId = '', String inReplyTo = ''}) =>
        Summary({'id': id, 'subject': subject, 'date': date, 'messageId': messageId, 'inReplyTo': inReplyTo});

    test('a reply joins its original by subject, oldest first', () {
      final a = s('1', 'Lunch?', date: '2026-11-13T09:00:00Z');
      final b = s('2', 'Re: Lunch?', date: '2026-11-13T10:00:00Z');
      final c = s('3', 'AW: lunch?', date: '2026-11-13T11:00:00Z');
      final other = s('4', 'Hello');
      expect(localThread(b, [c, b, other, a])!['memberIds'], ['1', '2', '3']);
      expect(localThread(other, [c, b, other, a]), isNull);
    });

    test('two unrelated mails with the same subject stay apart; In-Reply-To links across subjects', () {
      expect(localThread(s('1', 'Hello'), [s('1', 'Hello'), s('2', 'Hello')]), isNull);
      final orig = s('1', 'Plan', messageId: '<p@x>', date: '2026-11-12T00:00:00Z');
      final reply = s('2', 'Changed subject', inReplyTo: '<p@x>');
      expect(localThread(reply, [reply, orig])!['memberIds'], ['1', '2']);
      expect(threadSubject('Re: Fwd: AW[2]:  Hello  World'), 'hello world');
    });
  });
}
