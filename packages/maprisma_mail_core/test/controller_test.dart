import 'dart:async';
import 'dart:convert';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';
import 'package:test/test.dart';

Future<(MailController, FakeMailBackend)> started() async {
  final fake = demoBackend();
  final c = MailController(api: MailApi(fake), notifications: fake.notifications);
  await c.start();
  return (c, fake);
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  test('start: providers, accounts with sender names, unread counts, the inbox', () async {
    final (c, _) = await started();
    expect(c.accounts.map((a) => a.id), ['imap:me@example.org', 'jmap:robin@fastmail.example']);
    expect(c.account!.senderName, 'Robin Example');
    expect(c.activeId, 'imap:me@example.org');
    expect(c.messages.map((m) => m.subject).first, 'Re: Lunch on Friday?');
    expect(c.unread['imap:me@example.org'], 2);
    expect(c.unread['jmap:robin@fastmail.example'], 1);
    expect(c.totalUnread, 3);
    expect(c.mailboxes, containsAllInOrder(['inbox', 'unread', 'starred', 'sent']));
  });

  test('j/k move the cursor; opening reads, marks read and builds the local thread rail', () async {
    final (c, fake) = await started();
    await c.moveCursor(1);
    expect(c.cursor, 1);
    expect(c.reader, isNull, reason: 'the list context only moves');
    await c.moveCursor(-1);
    await c.open();
    await settle();
    final r = c.reader!;
    expect(r.loading, isFalse);
    expect(r.summary!.subject, 'Re: Lunch on Friday?');
    expect(c.messages.first.unread, isFalse, reason: 'opening marks it read');
    expect(fake.folders['imap:me@example.org']!['inbox']!.first.unread, isFalse);
    expect(c.unread['imap:me@example.org'], 1);
    expect(r.showsRail, isTrue);
    expect(r.stops.map((s) => s['id']), ['6:INBOX', '5:INBOX'], reason: 'newest at the top');
    await c.openMember(next: true);
    expect(c.reader!.id, '5:INBOX');
    expect(c.cursor, 0, reason: 'n/p move the reader, not the list cursor');
    // j in the reader opens the next row
    await c.moveCursor(1);
    expect(c.reader!.id, '5:INBOX');
    expect(c.cursor, 1);
  });

  test('reader modes and blocked images, then "load images"', () async {
    final (c, fake) = await started();
    await c.open('4:INBOX');
    final r = c.reader!;
    expect(r.blockedImages, 1);
    expect(r.document(ReaderMode.reading), isNotNull);
    expect(r.document(ReaderMode.plain), isNull);
    expect(r.plainText, startsWith('The report is ready.'));
    String img(DocNode n) => n.name == 'img' ? n.attr('src') : n.children.map(img).join();
    expect(img(r.document(ReaderMode.original)!), isEmpty);
    await c.loadImages();
    expect(c.reader!.imagesLoaded, isTrue);
    expect(img(c.reader!.document(ReaderMode.original)!), startsWith('data:image/png;base64,'));
    expect(fake.calls, contains('public.image'));
  });

  test('archive removes the row at once and opens the next message', () async {
    final (c, fake) = await started();
    await c.open('6:INBOX');
    final ok = await c.act(MailOperation.archive);
    expect(ok, isTrue);
    expect(c.messages.map((m) => m.id), isNot(contains('6:INBOX')));
    await settle();
    expect(c.reader!.id, '5:INBOX');
    expect(fake.folders['imap:me@example.org']!['archive']!.single.id, '6:INBOX');
    expect(c.notice!.code, 'done_archive');
  });

  test('a failed action puts the rows back and says so', () async {
    final (c, fake) = await started();
    fake.failing['mail.act'] = 'mail_action_failed';
    final before = c.messages.map((m) => m.id).toList();
    c.toggleCheck('3:INBOX');
    c.toggleCheck('2:INBOX');
    expect(await c.act(MailOperation.trash), isFalse);
    expect(c.messages.map((m) => m.id), before);
    expect(c.notice!.code, 'action_failed');
    expect(c.notice!.error, isTrue);
  });

  test('s stars and unstars; Shift+U marks unread', () async {
    final (c, _) = await started();
    c.setCursor(2);
    await c.toggleStar();
    expect(c.messages[2].starred, isFalse, reason: 'it was starred');
    await c.toggleStar();
    expect(c.messages[2].starred, isTrue);
    c.setCursor(3);
    await c.act(MailOperation.unread);
    expect(c.messages[3].unread, isTrue);
  });

  test('mailboxes and accounts by number; search', () async {
    final (c, _) = await started();
    await c.selectMailboxAt(3);
    expect(c.mailbox, 'sent');
    expect(c.messages.single.subject, 'Notes');
    await c.selectAccountAt(1);
    expect(c.activeId, 'jmap:robin@fastmail.example');
    expect(c.mailbox, 'inbox');
    expect(c.messages.single.subject, 'Book club');
    await c.selectAccountAt(0);
    await c.search('parcel');
    expect(c.messages.single.id, '3:INBOX');
  });

  test('reply, reply all and forward drafts', () async {
    final (c, _) = await started();
    await c.open('5:INBOX');
    final reply = (await c.replyDraft(DraftKind.reply))!;
    expect(reply.to, 'Linus <linus@example.org>');
    expect(reply.subject, 'Re: Lunch on Friday?');
    expect(reply.body, contains('> Shall we have lunch on Friday?'));
    expect(reply.inReplyTo, '<5:INBOX@example.org>');
    final forward = (await c.replyDraft(DraftKind.forward))!;
    expect(forward.to, isEmpty);
    expect(forward.subject, 'Fwd: Lunch on Friday?');
    expect(forward.body, contains('---------- Forwarded message ----------'));
  });

  test('send queues in the outbox; Alt+Z takes it back with the draft; else it is sent', () async {
    final (c, fake) = await started();
    final draft = Draft(accountId: c.activeId, to: 'Ada <ada@example.org>', subject: 'Hi', body: 'Hello Ada');
    await c.send(draft);
    expect(c.undoable, isNotNull);
    expect(c.sending, isTrue);
    expect(c.notice!.code, 'send_queued');
    final back = await c.undoSend();
    expect(back!.subject, 'Hi');
    expect(c.undoable, isNull);
    expect(c.notice!.code, 'send_undone');
    await c.send(draft);
    fake.deliverDue();
    await settle();
    expect(c.sending, isFalse);
    expect(c.notice!.code, 'sent');
    expect(fake.sentRaw, hasLength(1));
    expect(await c.undoSend(), isNull);
    expect(c.notice!.code, 'undo_too_late');
  });

  test('send refuses a draft without recipients or with a bad address', () async {
    final (c, _) = await started();
    await expectLater(c.send(Draft(accountId: c.activeId, subject: 'x')), throwsA(isA<SendProblem>().having((p) => p.code, 'code', 'no_recipients')));
    await expectLater(c.send(Draft(accountId: c.activeId, to: 'ada@example.org, nobody')), throwsA(isA<SendProblem>().having((p) => p.detail, 'detail', 'nobody')));
  });

  test('mail.updated changes the unread count and reloads the inbox quietly', () async {
    final (c, fake) = await started();
    fake.folders['imap:me@example.org']!['inbox']!.insert(0, FakeMessage(id: '7:INBOX', subject: 'New!', fromName: 'X', fromEmail: 'x@example.org', body: 'new'));
    fake.notify('mail.updated', {'accountId': 'imap:me@example.org', 'estimate': 3, 'checkedAt': 5, 'error': ''});
    expect(c.unread['imap:me@example.org'], 3);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(c.messages.first.id, '7:INBOX');
  });

  test('a stale reader answer never replaces a newer one', () async {
    final (c, _) = await started();
    final first = c.open('2:INBOX');
    final second = c.open('3:INBOX');
    await Future.wait([first, second]);
    expect(c.reader!.id, '3:INBOX');
    expect(c.reader!.summary!.id, '3:INBOX');
  });

  test('Shift+click range from the cursor; row targets; star and read follow the whole set', () async {
    final (c, _) = await started();
    final ids = [for (final m in c.messages) m.id];
    c.setCursor(1);
    c.checkRange(ids[3]);
    expect(c.checked, {ids[1], ids[2], ids[3]});
    expect(c.cursor, 3);
    c.checkRange(ids[2]); // a checked endpoint clears the range
    expect(c.checked, {ids[1]});
    expect(c.rowTargets(ids[1]), [ids[1]]);
    expect(c.rowTargets(ids[4]), [ids[4]], reason: 'an unchecked row means itself alone');
    c.checkRange(ids[4]);
    expect(c.rowTargets(ids[4]).toSet(), {ids[1], ids[2], ids[3], ids[4]});
    // '4:INBOX' is starred, the rest are not: star them all; all starred: unstar.
    expect(c.starFor(['4:INBOX']), MailOperation.unstar);
    expect(c.starFor(['4:INBOX', '3:INBOX']), MailOperation.star);
    final unread = c.messages.where((m) => m.unread).map((m) => m.id).toList();
    final read = c.messages.where((m) => !m.unread).map((m) => m.id).toList();
    if (unread.isNotEmpty) expect(c.readFor(unread), MailOperation.read);
    if (read.isNotEmpty) expect(c.readFor(read), MailOperation.unread);
  });

  test('Shift+click starts at the row last ticked (Ctrl+click, x), else at the cursor', () async {
    final (c, _) = await started();
    final ids = [for (final m in c.messages) m.id];
    c.setCursor(0);
    c.toggleCheck(ids[2]); // Ctrl+click: the cursor stays on row 0
    c.checkRange(ids[4]);
    expect(c.checked, {ids[2], ids[3], ids[4]}, reason: 'from the ticked row, not from the cursor');
    c.toggleCheck(ids[1]);
    c.checkRange(ids[0]);
    expect(c.checked, {ids[0], ids[1], ids[2], ids[3], ids[4]});
    c.checked.clear();
    c.setCursor(3); // a plain click: the range starts at the cursor again
    c.checkRange(ids[1]);
    expect(c.checked, {ids[1], ids[2], ids[3]});
  });

  test('the start reads every account\'s outbox before it says started (Quit waits for it)', () async {
    final (c, fake) = await started();
    final firstOutbox = fake.calls.indexOf('outbox.snapshot');
    expect(firstOutbox, greaterThan(fake.calls.indexOf('accounts.list')));
    expect(fake.calls.where((m) => m == 'outbox.snapshot').length, greaterThanOrEqualTo(c.accounts.length));
    expect(firstOutbox, lessThan(fake.calls.indexOf('mail.watch')), reason: 'before the watches, i.e. before started');
  });

  group('attachments', () {
    Future<(MailController, FakeMailBackend, List<String>)> withFiles() async {
      final fake = demoBackend();
      fake.folders['imap:me@example.org']!['inbox']!.insert(
          0, FakeMessage(id: '9:INBOX', subject: 'Invoice', fromName: 'Shop', fromEmail: 'shop@example.org', body: 'Attached.', files: {'invoice.pdf': utf8.encode('%PDF-1.7 bill'), 'page.html': utf8.encode('<html>')}));
      final opened = <String>[];
      final c = MailController(api: MailApi(fake), notifications: fake.notifications, openExternal: (p) async => opened.add(p));
      await c.start();
      await c.open('9:INBOX');
      return (c, fake, opened);
    }

    test('open hands the stored file to the desktop; save goes to Downloads, never over a file; active content only saves', () async {
      final (c, fake, opened) = await withFiles();
      expect(c.reader!.attachments.map((a) => a['filename']), ['invoice.pdf', 'page.html']);
      final pdf = c.reader!.attachments.first;
      final path = await c.openAttachment(pdf);
      expect(opened, [path]);
      expect(utf8.decode(fake.stored[path]!), '%PDF-1.7 bill');
      expect(c.notice!.code, 'attachment_opening');
      expect(await c.saveAttachment(pdf), '/home/me/Downloads/invoice.pdf');
      expect(await c.saveAttachment(pdf), '/home/me/Downloads/invoice (2).pdf');
      expect(c.notice!.code, 'attachment_saved');
      expect(c.notice!.values, ['invoice (2).pdf', '/home/me/Downloads']);
      expect(await c.openAttachment(c.reader!.attachments.last), isNull);
      expect(c.notice!.code, 'attachment_open_refused');
      expect(opened, hasLength(1));
      expect(c.busyAttachments, isEmpty);
    });

    test('attached files go out with the mail; too much together is refused', () async {
      final (c, fake, _) = await withFiles();
      fake.localFiles['/home/me/notes.txt'] = utf8.encode('notes');
      fake.localFiles['/home/me/big.bin'] = List.filled(MailController.maxAttachmentBytes, 0);
      final draft = Draft(accountId: c.activeId, to: 'ada@example.org', subject: 'Files', body: 'Here');
      expect(await c.attachFiles(draft.attachments, ['/home/me/notes.txt', '/home/me/missing.txt']), 1);
      expect(c.notice!.code, 'attach_failed');
      expect(await c.attachFiles(draft.attachments, ['/home/me/big.bin']), 0);
      expect(c.notice!.code, 'attachments_too_large');
      expect(draft.attachments.map((a) => a.filename), ['notes.txt']);
      expect(Draft(accountId: c.activeId, attachments: [draft.attachments.first]).isEmpty, isFalse);
      await c.send(draft);
      final sent = asList(fake.lastComposed['attachments']);
      expect(sent, hasLength(1));
      expect(utf8.decode(base64.decode(asMap(sent.single)['data'] as String)), 'notes');
    });

    test('a forward carries the original attachments', () async {
      final (c, _, _) = await withFiles();
      final draft = (await c.replyDraft(DraftKind.forward))!;
      expect(draft.attachments.map((a) => a.filename), ['invoice.pdf', 'page.html']);
      expect(utf8.decode(MailController.decodeAttachment(draft.attachments.first.data)), '%PDF-1.7 bill');
      expect(draft.attachments.first.size, 13);
      final reply = (await c.replyDraft(DraftKind.reply))!;
      expect(reply.attachments, isEmpty, reason: 'a reply does not send them back');
    });
  });

  group('Undo (archive, trash, spam, move wait actionDelay for the server)', () {
    const delay = Duration(milliseconds: 150);
    List<String> folder(FakeMailBackend f, String box) => [for (final m in f.folders['imap:me@example.org']![box] ?? const []) m.id];

    test('Undo in time: nothing reaches the server, the rows come back in place', () async {
      final (c, fake) = await started();
      c.actionDelay = delay;
      final ids = [for (final m in c.messages) m.id];
      c.checked.addAll([ids[1], ids[3]]);
      expect(await c.act(MailOperation.trash), isTrue);
      expect(c.messages.map((m) => m.id), [ids[0], ids[2], ids[4]]);
      expect(c.notice!.code, 'done_trash');
      expect(c.notice!.undo, isTrue);
      expect(c.hasPending, isTrue);
      expect(c.undoLast(), isTrue);
      expect(c.messages.map((m) => m.id), ids);
      expect(c.notice!.code, 'undone');
      await Future<void>.delayed(delay * 2);
      expect(folder(fake, 'trash'), isEmpty);
      expect(fake.calls, isNot(contains('mail.act')));
      expect(c.undoLast(), isFalse);
      expect(c.notice!.code, 'undo_none');
    });

    test('without Undo it reaches the server after the delay; a reload meanwhile keeps the rows hidden', () async {
      final (c, fake) = await started();
      c.actionDelay = delay;
      final ids = [for (final m in c.messages) m.id];
      await c.act(MailOperation.archive, ids: [ids[0]]);
      await c.load(quiet: true);
      expect(c.messages.map((m) => m.id), isNot(contains(ids[0])), reason: 'still waiting: not shown again');
      expect(folder(fake, 'archive'), isEmpty);
      await Future<void>.delayed(delay * 2);
      expect(folder(fake, 'archive'), [ids[0]]);
      expect(c.hasPending, isFalse);
    });

    test('Undo puts rows back among rows that arrived meanwhile; only the last action is undone', () async {
      final (c, fake) = await started();
      c.actionDelay = const Duration(seconds: 30);
      final ids = [for (final m in c.messages) m.id];
      await c.act(MailOperation.archive, ids: [ids[1]]);
      await c.act(MailOperation.trash, ids: [ids[3]]);
      // a new message arrives and the list reloads
      fake.folders['imap:me@example.org']!['inbox']!.insert(0, FakeMessage(id: '9:INBOX', subject: 'New', fromName: 'N', fromEmail: 'n@example.org', body: 'x', minutesAgo: 0));
      await c.load(quiet: true);
      expect(c.messages.first.id, '9:INBOX');
      c.undoLast();
      expect(c.messages.map((m) => m.id), ['9:INBOX', ids[0], ids[2], ids[3], ids[4]]);
      await c.flushPending();
      expect(folder(fake, 'archive'), [ids[1]], reason: 'the earlier action was not undone and goes now');
      expect(folder(fake, 'trash'), isEmpty);
      c.dispose();
    });

    test('an unread row trashed or archived leaves the unread count at once; Undo and failures put it back', () async {
      final (c, fake) = await started();
      c.actionDelay = delay;
      const acc = 'imap:me@example.org';
      expect(c.unread[acc], 2);
      final unreadIds = [for (final m in c.messages) if (m.unread) m.id];
      final readId = c.messages.firstWhere((m) => !m.unread).id;
      await c.act(MailOperation.trash, ids: [unreadIds.first, readId]);
      expect(c.unread[acc], 1, reason: 'only the unread row counts');
      // A check that ran before the server moved it still counts it: it stays out.
      fake.notify('mail.updated', {'accountId': acc, 'estimate': 2, 'checkedAt': 5, 'error': ''});
      await settle();
      expect(c.unread[acc], 1);
      expect(c.undoLast(), isTrue);
      expect(c.unread[acc], 2);
      fake.calls.clear();
      await c.act(MailOperation.archive, ids: [unreadIds.first]);
      expect(c.unread[acc], 1);
      await Future<void>.delayed(delay * 2);
      expect(c.unread[acc], 1);
      expect(fake.calls, contains('mail.check'), reason: 'the server is asked for the real count');
      // The first check after the server took it may have started before (omamail ignores
      // mail.check while one runs): it still counts the row, the count stays down.
      final asked = fake.calls.where((m) => m == 'mail.check').length;
      fake.notify('mail.updated', {'accountId': acc, 'estimate': 2, 'checkedAt': 6, 'error': ''});
      await settle();
      expect(c.unread[acc], 1, reason: 'a stale check never brings it back');
      expect(fake.calls.where((m) => m == 'mail.check').length, asked + 1, reason: 'one more check, surely started after it');
      fake.notify('mail.updated', {'accountId': acc, 'estimate': 1, 'checkedAt': 7, 'error': ''});
      await settle();
      expect(c.unread[acc], 1, reason: 'confirmed: not taken out twice');
      fake.notify('mail.updated', {'accountId': acc, 'estimate': 3, 'checkedAt': 8, 'error': ''});
      await settle();
      expect(c.unread[acc], 3, reason: 'the hold is gone: new mail counts');
      c.actionDelay = Duration.zero;
      fake.failing['mail.act'] = 'mail_action_failed';
      expect(await c.act(MailOperation.trash, ids: [unreadIds.last]), isFalse);
      expect(c.unread[acc], 3, reason: 'the failure put it back');
    });

    test('flushPending sends every waiting action now (quitting)', () async {
      final (c, fake) = await started();
      c.actionDelay = const Duration(seconds: 30);
      final ids = [for (final m in c.messages) m.id];
      await c.act(MailOperation.archive, ids: [ids[0]]);
      await c.act(MailOperation.trash, ids: [ids[1]]);
      await c.flushPending();
      expect(folder(fake, 'archive'), [ids[0]]);
      expect(folder(fake, 'trash'), [ids[1]]);
      expect(c.hasPending, isFalse);
    });

    test('Undo after going to another list and back: the row shows again', () async {
      final (c, fake) = await started();
      c.actionDelay = const Duration(seconds: 30);
      final ids = [for (final m in c.messages) m.id];
      await c.act(MailOperation.archive, ids: [ids[0]]);
      await c.selectMailbox('sent');
      await c.selectMailbox('inbox');
      expect(c.messages.map((m) => m.id), isNot(contains(ids[0])), reason: 'hidden while it waits');
      c.undoLast();
      await settle();
      expect(c.messages.map((m) => m.id), contains(ids[0]));
      c.dispose();
    });

    test('Undo reopens the message the reader showed; another one opened since stays', () async {
      final (c, _) = await started();
      c.actionDelay = const Duration(seconds: 30);
      final ids = [for (final m in c.messages) m.id];
      await c.open(ids[0]);
      await c.act(MailOperation.archive);
      await settle();
      expect(c.reader!.id, ids[1], reason: 'moved on');
      c.undoLast();
      await settle();
      expect(c.reader!.id, ids[0]);
      // archived from the list while nothing was open; then another message is opened
      c.closeReader();
      await c.act(MailOperation.trash, ids: [ids[3]]);
      await c.open(ids[1]);
      c.undoLast();
      await settle();
      expect(c.reader!.id, ids[1]);
      c.dispose();
    });

    test('two flushes at once send each action once; rows on their way stay hidden', () async {
      final (c, fake) = await started();
      c.actionDelay = const Duration(seconds: 30);
      final ids = [for (final m in c.messages) m.id];
      await c.act(MailOperation.archive, ids: [ids[0]]);
      final first = c.flushPending();
      final second = c.flushPending();
      expect(c.hasPending, isTrue);
      expect(c.canUndo, isFalse, reason: 'on its way: no Undo');
      await Future.wait([first, second]);
      expect(fake.calls.where((m) => m == 'mail.act'), hasLength(1));
      expect(folder(fake, 'archive'), [ids[0]]);
      expect(c.hasPending, isFalse);
    });

    test('a failure after the delay puts the rows back and says so', () async {
      final (c, fake) = await started();
      c.actionDelay = delay;
      fake.failing['mail.act'] = 'mail_action_failed';
      final ids = [for (final m in c.messages) m.id];
      await c.act(MailOperation.trash, ids: [ids[2]]);
      expect(c.messages.map((m) => m.id), isNot(contains(ids[2])));
      await Future<void>.delayed(delay * 2);
      expect(c.messages.map((m) => m.id), contains(ids[2]));
      expect(c.notice!.code, 'action_failed');
    });
  });

  test('Ctrl+A checks all, again none; actions take the checked rows', () async {
    final (c, _) = await started();
    c.checkAll();
    expect(c.checked, hasLength(5));
    c.checkAll();
    expect(c.checked, isEmpty);
    c.toggleCheck('2:INBOX');
    expect(c.targets(), ['2:INBOX']);
  });

  test('moving (IMAP v) lists folders and moves out of the inbox', () async {
    final (c, fake) = await started();
    expect(c.canMove, isTrue);
    expect(await c.moveTargets(), ['Projects', 'Receipts']);
    c.setCursor(3);
    await c.moveTo('Receipts');
    expect(fake.folders['imap:me@example.org']!['Receipts']!.single.id, '3:INBOX');
    expect(c.messages.map((m) => m.id), isNot(contains('3:INBOX')));
  });

  group('an uncertain send is never delivered twice', () {
    Draft hello(MailController c) => Draft(accountId: c.activeId, to: 'ada@example.org', subject: 'Hi', body: 'Hello Ada');
    int enqueues(FakeMailBackend fake) => fake.calls.where((m) => m == 'outbox.enqueue').length;

    test('a lost enqueue reply: Send again finds it in the outbox and sends nothing more', () async {
      final (c, fake) = await started();
      final draft = hello(c);
      fake.losingReplies['outbox.enqueue'] = 1;
      await expectLater(c.send(draft), throwsA(isA<SendProblem>().having((p) => p.code, 'code', 'send_uncertain')));
      expect(c.sendUncertain(draft), isTrue);
      expect(fake.outbox['imap:me@example.org'], hasLength(1), reason: 'the backend did queue it');
      final id = await c.send(draft.copy());
      expect(fake.outbox['imap:me@example.org'], hasLength(1), reason: 'no second entry');
      expect(id, fake.outbox['imap:me@example.org']!.single['id']);
      expect(enqueues(fake), 1, reason: 'found by outbox.snapshot, not queued again');
      expect(c.sendUncertain(draft), isFalse);
      expect(c.undoable, isNotNull, reason: 'Alt+Z still takes it back');
      fake.deliverDue();
      expect(fake.sentRaw, hasLength(1));
    });

    test('not in the outbox: the retry reuses the send id and the composed MIME', () async {
      final (c, fake) = await started();
      final draft = hello(c);
      fake.failing['outbox.enqueue'] = 'backend_unavailable';
      await expectLater(c.send(draft), throwsA(isA<SendProblem>().having((p) => p.code, 'code', 'send_uncertain')));
      fake.failing.remove('outbox.enqueue');
      await c.send(draft);
      final ids = [for (final p in fake.callParams) if (p.containsKey('sendId') && p.containsKey('payload')) p['sendId']];
      expect(ids, hasLength(2));
      expect(ids.toSet(), hasLength(1), reason: 'the same id both times');
      final raws = [for (final p in fake.callParams) if (p.containsKey('payload')) (p['payload'] as Map)['raw']];
      expect(raws.toSet(), hasLength(1), reason: 'the same bytes (the dedup digest matches)');
      expect(fake.calls.where((m) => m == 'message.compose'), hasLength(1));
    });

    test('a late duplicate of the first attempt is answered by the dedup, not queued twice', () async {
      final (c, fake) = await started();
      final draft = hello(c);
      fake.losingReplies['outbox.enqueue'] = 1;
      await expectLater(c.send(draft), throwsA(isA<SendProblem>()));
      // The snapshot cannot be read: still uncertain, nothing queued again.
      fake.failing['outbox.snapshot'] = 'backend_unavailable';
      await expectLater(c.send(draft), throwsA(isA<SendProblem>().having((p) => p.code, 'code', 'send_uncertain')));
      expect(enqueues(fake), 1);
      fake.failing.remove('outbox.snapshot');
      await c.send(draft);
      expect(fake.outbox['imap:me@example.org'], hasLength(1));
    });

    test('edited after an uncertain failure: the waiting older text is taken back first', () async {
      final (c, fake) = await started();
      final draft = hello(c);
      fake.losingReplies['outbox.enqueue'] = 1;
      await expectLater(c.send(draft), throwsA(isA<SendProblem>()));
      final edited = draft.copy()..body = 'Hello Ada, see you at noon';
      await c.send(edited);
      final entries = fake.outbox['imap:me@example.org']!;
      expect(entries.map((e) => e['state']), ['cancelled', 'queued']);
      expect(entries[0]['id'], isNot(entries[1]['id']));
      fake.deliverDue();
      expect(fake.sentRaw, hasLength(1));
      expect(utf8.decode(base64Url.decode(base64Url.normalize(fake.sentRaw.single))), contains('see you at noon'));
    });

    test('edited, but the older text already left: refused, never a second copy', () async {
      final (c, fake) = await started();
      final draft = hello(c);
      fake.losingReplies['outbox.enqueue'] = 1;
      await expectLater(c.send(draft), throwsA(isA<SendProblem>()));
      fake.deliverDue();
      final edited = draft.copy()..body = 'changed';
      await expectLater(c.send(edited), throwsA(isA<SendProblem>().having((p) => p.code, 'code', 'earlier_sent')));
      expect(fake.sentRaw, hasLength(1));
      expect(enqueues(fake), 1);
    });

    test('another draft never reuses an uncertain send id', () async {
      final (c, fake) = await started();
      fake.failing['outbox.enqueue'] = 'backend_unavailable';
      await expectLater(c.send(hello(c)), throwsA(isA<SendProblem>()));
      fake.failing.remove('outbox.enqueue');
      await c.send(Draft(accountId: c.activeId, to: 'grace@example.org', subject: 'Other', body: 'x'));
      final ids = [for (final p in fake.callParams) if (p.containsKey('payload')) p['sendId']];
      expect(ids.toSet(), hasLength(2));
    });

    test('a refusal before queueing is a plain failure; the retry is a new attempt', () async {
      final (c, fake) = await started();
      final draft = hello(c);
      fake.failing['outbox.enqueue'] = 'outbox_full';
      await expectLater(c.send(draft), throwsA(isA<SendProblem>().having((p) => p.code, 'code', 'queue_failed')));
      expect(c.sendUncertain(draft), isFalse);
    });
  });

  group('a failed action only touches the list it started in', () {
    test('archive in account A fails after switching to B: B keeps its own rows', () async {
      final (c, fake) = await started();
      final gate = Completer<void>();
      fake.gate = gate;
      final archive = c.act(MailOperation.archive, ids: ['6:INBOX', '5:INBOX']);
      await settle();
      fake.gate = null;
      await c.selectAccount('jmap:robin@fastmail.example');
      fake.throwAfterGate['mail.act'] = 'mail_action_failed';
      gate.complete();
      await archive;
      await settle();
      expect(c.activeId, 'jmap:robin@fastmail.example');
      expect(c.messages.map((m) => m.id), ['M1'], reason: 'nothing of account A merged in');
    });

    test('a failed move after a mailbox switch is not merged into the new mailbox', () async {
      final (c, fake) = await started();
      final gate = Completer<void>();
      fake.gate = gate;
      c.setCursor(3);
      final move = c.moveTo('Receipts');
      await settle();
      fake.gate = null;
      await c.selectMailbox('sent');
      fake.throwAfterGate['imap.modify'] = 'mail_action_failed';
      gate.complete();
      await move;
      expect(c.mailbox, 'sent');
      expect(c.messages.map((m) => m.id), ['1:Sent']);
      expect(c.notice!.code, 'action_failed', reason: 'the failure is still told');
    });

    test('in the same list the rows still come back', () async {
      final (c, fake) = await started();
      final gate = Completer<void>();
      fake.gate = gate;
      final archive = c.act(MailOperation.archive, ids: ['6:INBOX']);
      await settle();
      expect(c.messages.map((m) => m.id), isNot(contains('6:INBOX')));
      fake.gate = null;
      fake.throwAfterGate['mail.act'] = 'mail_action_failed';
      gate.complete();
      await archive;
      expect(c.messages.first.id, '6:INBOX');
    });
  });

  group('permanent delete in Trash', () {
    test('canDeletePermanently is true only in Trash without search for IMAP and Outlook', () async {
      final (c, fake) = await started();
      expect(c.activeId, 'imap:me@example.org');
      expect(c.mailbox, 'inbox');
      expect(c.canDeletePermanently, isFalse);

      await c.selectMailbox('trash');
      expect(c.canDeletePermanently, isTrue);

      await c.search('hello');
      expect(c.canDeletePermanently, isFalse);
      await c.search('');
      expect(c.canDeletePermanently, isTrue);

      await c.selectAccount('jmap:robin@fastmail.example');
      await c.selectMailbox('trash');
      expect(c.canDeletePermanently, isFalse);

      c.accounts = [
        ...c.accounts,
        const MailAccount(id: 'outlook:me@outlook.com', email: 'me@outlook.com', provider: 'outlook', label: 'Outlook'),
      ];
      fake.folders['outlook:me@outlook.com'] = {'inbox': [], 'trash': []};
      await c.selectAccount('outlook:me@outlook.com');
      await c.selectMailbox('trash');
      expect(c.canDeletePermanently, isTrue);
    });

    test('deletePermanently expunges IMAP Trash messages and reverts on failure', () async {
      final (c, fake) = await started();
      fake.folders['imap:me@example.org']!['trash'] = [
        FakeMessage(id: '10:Trash', subject: 'Trashed A', fromName: 'Ada', fromEmail: 'ada@example.org', body: 'a'),
        FakeMessage(id: '11:Trash', subject: 'Trashed B', fromName: 'Ada', fromEmail: 'ada@example.org', body: 'b'),
      ];
      fake.folders['imap:me@example.org']!['inbox']!.add(
        FakeMessage(id: '10:INBOX', subject: 'Inbox UID 10', fromName: 'Ada', fromEmail: 'ada@example.org', body: 'keep'),
      );
      await c.selectMailbox('trash');
      expect(c.messages.map((m) => m.id), ['10:Trash', '11:Trash']);

      fake.failing['imap.deleteDraft'] = 'imap_command_failed';
      expect(await c.deletePermanently(ids: ['10:Trash']), isFalse);
      expect(c.messages.map((m) => m.id), ['10:Trash', '11:Trash']);
      expect(c.notice!.code, 'action_failed');

      fake.failing.remove('imap.deleteDraft');
      expect(await c.deletePermanently(ids: ['10:INBOX']), isFalse);
      expect(c.notice!.code, 'action_unavailable');
      expect(fake.folders['imap:me@example.org']!['inbox']!.any((m) => m.id == '10:INBOX'), isTrue);

      expect(await c.deletePermanently(ids: ['10:Trash', '11:Trash']), isTrue);
      expect(c.messages, isEmpty);
      expect(fake.folders['imap:me@example.org']!['trash'], isEmpty);
      expect(fake.folders['imap:me@example.org']!['inbox']!.any((m) => m.id == '10:INBOX'), isTrue);
      expect(c.notice!.code, 'done_delete_permanently');
    });

    test('deletePermanently preserves loaded pages when nextPageToken is non-empty', () async {
      final (c, fake) = await started();
      fake.folders['imap:me@example.org']!['trash'] = [
        FakeMessage(id: '10:Trash', subject: 'Trashed A', fromName: 'Ada', fromEmail: 'ada@example.org', body: 'a'),
        FakeMessage(id: '11:Trash', subject: 'Trashed B', fromName: 'Ada', fromEmail: 'ada@example.org', body: 'b'),
      ];
      await c.selectMailbox('trash');
      c.nextPageToken = 'page-2';
      expect(await c.deletePermanently(ids: ['10:Trash']), isTrue);
      expect(c.messages.map((m) => m.id), ['11:Trash']);
    });
  });
}
