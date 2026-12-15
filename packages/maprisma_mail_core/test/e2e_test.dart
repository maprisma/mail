// End to end: the real omamail backend (built by tools/build-backend), a private session bus
// with its own gnome-keyring, and the local fake IMAP/SMTP server (TLS by STARTTLS with a
// self-signed certificate on loopback). Add an IMAP account → list the inbox → open a message
// → archive it → send a mail through the outbox (undo first, then for real).
@Tags(['e2e'])
library;

import 'dart:async';
import 'dart:io';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:test/test.dart';

import 'support/backend_binary.dart';
import 'support/sandbox.dart';

void main() {
  final binary = backendBinary();
  final skip = binary == null ? 'no backend built (tools/build-backend)' : (!MailSandbox.available ? 'needs dbus-daemon, gnome-keyring-daemon, python3, openssl' : false);
  late MailSandbox sandbox;
  late BackendSupervisor backend;
  late MailApi api;
  late MailPaths paths;
  const user = 'tester@example.test', password = 'app-password-1234';

  setUpAll(() async {
    if (skip != false) return;
    sandbox = await MailSandbox.start();
    paths = MailPaths.fromEnvironment(sandbox.env)..ensure();
    backend = BackendSupervisor(executable: binary, starter: isolatedStarter, environment: {...sandbox.env, ...paths.backendEnvironment});
    final state = await backend.start();
    expect(state.ready, isTrue, reason: state.reason);
    api = MailApi(FunctionCaller((m, p) => backend.call(m, p)));
  });

  tearDownAll(() async {
    if (skip != false) return;
    await backend.stop();
    await sandbox.stop();
  });

  AccountForm form(String secret) => AccountForm(
        kind: AccountKind.imap,
        email: user,
        secret: secret,
        senderName: 'Test Person',
        imapHost: '127.0.0.1',
        imapPort: sandbox.imapPort,
        smtpHost: '127.0.0.1',
        smtpPort: sandbox.smtpPort,
      );

  test('a wrong password is refused and nothing is stored', () async {
    await expectLater(AccountSetup(api).add(form('wrong')), throwsA(isA<SetupProblem>().having((p) => p.code, 'code', 'auth_failed')));
    expect(sandbox.keyringSearch('omamail'), isNot(contains('imap:$user')));
    expect((await api.accountsList())['accounts'], isEmpty);
  }, skip: skip);

  test('add IMAP account → inbox → open → archive → send through the outbox', () async {
    final id = await AccountSetup(api).add(form(password));
    expect(id, 'imap:$user');
    // The secret is in the sandbox keyring, under omamail's attributes; not in any file.
    final keyring = sandbox.keyringSearch('omamail');
    expect(keyring, contains('attribute.account = imap:$user'));
    expect(keyring, contains('attribute.kind = imap-password'));
    // Data isolation: the backend's registry is in Maprisma Mail's folder.
    final registry = File('${paths.config}/omamail/accounts.json');
    expect(registry.existsSync(), isTrue);
    expect(registry.readAsStringSync(), isNot(contains(password)));
    expect(Directory('${sandbox.env['HOME']}/.config/omamail').existsSync(), isFalse);

    final c = MailController(api: api, notifications: backend.notifications, undoSeconds: 2, checkSeconds: 30);
    await c.start();
    expect(c.accounts.single.senderName, 'Test Person');
    expect(c.messages.map((m) => m.subject), ['Re: Lunch on Friday?', 'Lunch on Friday?', 'Quarterly report', 'Welcome to Maprisma Mail']);
    expect(c.messages.where((m) => m.unread), hasLength(3));

    // Open the HTML message: reading/original documents, the picture blocked.
    final report = c.messages.firstWhere((m) => m.subject == 'Quarterly report');
    await c.open(report.id);
    final r = c.reader!;
    expect(r.error, isEmpty);
    expect(r.hasHtml, isTrue);
    expect(r.blockedImages, 1);
    expect(r.remoteImageSources, ['https://images.example.org/chart.png']);
    String text(DocNode n) => n.isText ? n.text : n.children.map(text).join(' ');
    expect(text(r.document(ReaderMode.reading)!), contains('report'));
    expect(r.plainText, contains('The report is attached in spirit.'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final reread = await api.mailList(id);
    expect(Summary(asMap((reread['messages'] as List).firstWhere((m) => m['id'] == report.id))).unread, isFalse, reason: 'opening marked it read on the server');

    // The local conversation rail for the lunch thread.
    await c.open(c.messages.first.id);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(c.reader!.showsRail, isTrue);
    expect(c.reader!.stops, hasLength(2));

    // Archive the open message: gone from the inbox, in Archive on the server.
    final archived = c.reader!.id;
    expect(await c.act(MailOperation.archive), isTrue);
    expect(c.messages.map((m) => m.id), isNot(contains(archived)));
    final archive = await api.mailList(id, mailbox: 'archive');
    expect([for (final m in archive['messages'] as List) m['subject']], ['Re: Lunch on Friday?']);

    // Send to ourselves: undo once, then let it go.
    final draft = Draft(accountId: id, to: 'Test Person <$user>', cc: 'ada@example.org', subject: 'Hello from Maprisma Mail', body: 'First line\nSecond line äöü');
    await c.send(draft);
    expect(c.undoable, isNotNull);
    final back = await c.undoSend();
    expect(back?.subject, 'Hello from Maprisma Mail');
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(sandbox.outgoing(), isEmpty, reason: 'undone in time: nothing reached SMTP');

    await c.send(draft);
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (c.sending && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    expect(c.sending, isFalse);
    expect(c.notice?.code, 'sent');
    final mails = sandbox.outgoing();
    expect(mails, hasLength(1));
    expect(mails.single, contains('Subject: Hello from Maprisma Mail'));
    expect(mails.single, contains('From: "Test Person" <$user>'));
    // The copy in Sent, and the delivery to ourselves in the inbox.
    final sent = await api.mailList(id, mailbox: 'sent');
    expect([for (final m in sent['messages'] as List) m['subject']], contains('Hello from Maprisma Mail'));
    await c.refresh();
    expect(c.messages.map((m) => m.subject), contains('Hello from Maprisma Mail'));
    c.dispose();
  }, skip: skip);

  test('the backend restarts after a crash and the account still works', () async {
    final pid = backend.pid!;
    Process.killPid(pid, ProcessSignal.sigkill);
    await backend.states.firstWhere((s) => s.ready).timeout(const Duration(seconds: 10));
    expect(backend.pid, isNot(pid));
    final page = await api.mailList('imap:$user');
    expect(page['messages'], isNotEmpty);
  }, skip: skip);

  test('a lost outbox.enqueue reply: Send again delivers exactly one mail', () async {
    final id = 'imap:$user';
    var lose = 1;
    // The real backend queues it; only its answer goes missing (as on a timeout).
    final lossy = MailApi(FunctionCaller((m, p) async {
      final result = await backend.call(m, p);
      if (m == 'outbox.enqueue' && lose-- > 0) throw RpcError(RpcError.timeout, 'rpc_timeout', m);
      return result;
    }));
    final c = MailController(api: lossy, notifications: backend.notifications, undoSeconds: 1, checkSeconds: 30);
    await c.start();
    final before = sandbox.outgoing().length;
    final draft = Draft(accountId: id, to: user, subject: 'Exactly once', body: 'One copy only');
    await expectLater(c.send(draft), throwsA(isA<SendProblem>().having((p) => p.code, 'code', 'send_uncertain')));
    await c.send(draft);
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (sandbox.outgoing().length == before && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    await Future<void>.delayed(const Duration(seconds: 2));
    final mails = sandbox.outgoing().skip(before).where((m) => m.contains('Subject: Exactly once')).toList();
    expect(mails, hasLength(1));
    c.dispose();
  }, skip: skip);

  test('removing the last account clears the registry under the backend lock; adding works again', () async {
    final setup = AccountSetup(api, clearRegistry: (stillCurrent) => clearRegistryFile(paths.backendConfig, stillCurrent));
    final registry = File('${paths.backendConfig}/accounts.json');
    expect(registry.existsSync(), isTrue);
    await setup.remove('imap:$user', deleteSecret: false);
    expect(registry.existsSync(), isFalse);
    expect((await api.accountsList())['accounts'], isEmpty);
    // The backend still takes the lock file Dart held.
    expect(await setup.add(form(password)), 'imap:$user');
    expect(registry.existsSync(), isTrue);
  }, skip: skip);

  test('save draft → re-open → update → send removes draft; delete draft works', () async {
    final id = 'imap:$user';
    final c = MailController(api: api, notifications: backend.notifications, undoSeconds: 1, checkSeconds: 30);
    await c.start();
    final beforeOutgoing = sandbox.outgoing().length;

    // Save a draft with no recipients: nothing is sent.
    await c.saveDraft(Draft(accountId: id, subject: 'Real draft v1', body: 'Saved without sending'));
    expect(sandbox.outgoing().length, beforeOutgoing);

    await c.selectMailbox('drafts');
    expect(c.messages.map((m) => m.subject), contains('Real draft v1'));
    final opened = await c.editDraft(c.messages.first.id);
    expect(opened, isNotNull);
    expect(opened!.subject, 'Real draft v1');
    expect(opened.body, contains('Saved without sending'));

    // Update the draft in place (no duplicate created) and add a recipient.
    opened.to = user;
    opened.subject = 'Real draft v2';
    opened.body = 'Ready to send now';
    await c.saveDraft(opened);
    await c.refresh();
    expect(c.messages.where((m) => m.subject.startsWith('Real draft')), hasLength(1));
    expect(c.messages.first.subject, 'Real draft v2');

    // Re-open and send: outbox delivers it and removes the draft from Drafts.
    final toSend = await c.editDraft(c.messages.first.id);
    await c.send(toSend!);
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (c.sending && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    expect(c.sending, isFalse);
    final draftsAfterSend = await api.mailList(id, mailbox: 'drafts');
    expect([for (final m in draftsAfterSend['messages'] as List) m['subject']], isNot(contains('Real draft v2')));

    // Save and delete another draft.
    await c.saveDraft(Draft(accountId: id, subject: 'Throwaway draft', body: 'Bye'));
    await c.selectMailbox('drafts');
    final throwaway = c.messages.firstWhere((m) => m.subject == 'Throwaway draft');
    await c.deleteDraft(throwaway.id);
    final draftsAfterDelete = await api.mailList(id, mailbox: 'drafts');
    expect([for (final m in draftsAfterDelete['messages'] as List) m['subject']], isNot(contains('Throwaway draft')));
    c.dispose();
  }, skip: skip);
}
