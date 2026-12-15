import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';
import 'package:test/test.dart';

void main() {
  test('saveDraft saves an IMAP draft without recipients and without queueing to outbox', () async {
    final fake = demoBackend();
    final mail = MailController(api: MailApi(fake), notifications: fake.notifications);
    addTearDown(mail.dispose);
    await mail.start();

    final draft = Draft(
      accountId: 'imap:me@example.org',
      subject: 'Work in progress',
      body: 'Half-written note',
    );
    await mail.saveDraft(draft);

    expect(fake.outbox['imap:me@example.org'], isNull);
    expect(fake.calls, contains('imap.saveDraft'));
    expect(mail.notice?.code, 'draft_saved');
    final saved = fake.folders['imap:me@example.org']!['drafts']!;
    expect(saved, hasLength(1));
    expect(saved.single.subject, 'Work in progress');
    expect(saved.single.body, 'Half-written note');
  });

  test('saveDraft rejects an empty draft', () async {
    final fake = demoBackend();
    final mail = MailController(api: MailApi(fake), notifications: fake.notifications);
    addTearDown(mail.dispose);
    await mail.start();

    await expectLater(
      mail.saveDraft(mail.newDraft()),
      throwsA(isA<SendProblem>().having((e) => e.code, 'code', 'empty_draft')),
    );
  });

  test('editDraft opens a saved draft, re-saving replaces it, and sending removes it', () async {
    final fake = demoBackend();
    final mail = MailController(api: MailApi(fake), notifications: fake.notifications);
    addTearDown(mail.dispose);
    await mail.start();

    await mail.saveDraft(Draft(
      accountId: 'imap:me@example.org',
      to: 'ada@example.org',
      cc: 'grace@example.org',
      bcc: 'linus@example.org',
      subject: 'First version',
      body: 'Initial body',
    ));

    await mail.selectMailbox('drafts');
    expect(mail.messages, hasLength(1));
    final opened = await mail.editDraft(mail.messages.single.id);
    expect(opened, isNotNull);
    expect(opened!.draftId, isNotEmpty);
    expect(opened.to, 'ada@example.org');
    expect(opened.cc, 'grace@example.org');
    expect(opened.bcc, 'linus@example.org');
    expect(opened.subject, 'First version');
    expect(opened.body, 'Initial body');

    // Update the saved draft: replaces in place without duplicating.
    opened.subject = 'Second version';
    opened.body = 'Updated body';
    await mail.saveDraft(opened);
    final draftsAfterUpdate = fake.folders['imap:me@example.org']!['drafts']!;
    expect(draftsAfterUpdate, hasLength(1));
    expect(draftsAfterUpdate.single.subject, 'Second version');

    // Re-open and send: outbox carries draftId and delivery removes the draft.
    await mail.selectMailbox('drafts');
    final toSend = await mail.editDraft(mail.messages.single.id);
    await mail.send(toSend!);
    fake.deliverDue();
    expect(fake.sentRaw, hasLength(1));
    expect(fake.folders['imap:me@example.org']!['drafts']!, isEmpty);
  });

  test('deleteDraft removes the draft from the server and local list', () async {
    final fake = demoBackend();
    final mail = MailController(api: MailApi(fake), notifications: fake.notifications);
    addTearDown(mail.dispose);
    await mail.start();

    await mail.saveDraft(Draft(accountId: 'imap:me@example.org', subject: 'Throwaway', body: 'tmp'));
    await mail.selectMailbox('drafts');
    expect(mail.messages, hasLength(1));

    await mail.deleteDraft(mail.messages.single.id);
    expect(fake.calls, contains('imap.deleteDraft'));
    expect(fake.folders['imap:me@example.org']!['drafts']!, isEmpty);
    expect(mail.messages, isEmpty);
    expect(mail.notice?.code, 'draft_deleted');
  });

  test('saveDraft dispatches to gmail.saveDraft, gmail.updateDraft, and jmap.saveDraft', () async {
    final fake = FakeMailBackend(
      accounts: [
        {'provider': 'gmail', 'email': 'me@gmail.com', 'label': 'Gmail'},
        {'provider': 'jmap', 'email': 'me@fastmail.example', 'label': 'JMAP'},
      ],
      folders: {
        'me@gmail.com': {'inbox': [], 'drafts': []},
        'jmap:me@fastmail.example': {'inbox': [], 'drafts': []},
      },
    )..registry['activeId'] = 'me@gmail.com';
    final mail = MailController(api: MailApi(fake), notifications: fake.notifications);
    addTearDown(mail.dispose);
    await mail.start();

    final gmailDraftId = await mail.saveDraft(Draft(accountId: 'me@gmail.com', subject: 'G1', body: 'hi'));
    expect(fake.calls, contains('gmail.saveDraft'));
    expect(gmailDraftId, isNotEmpty);

    await mail.saveDraft(Draft(accountId: 'me@gmail.com', draftId: gmailDraftId, subject: 'G2', body: 'hi2'));
    expect(fake.calls, contains('gmail.updateDraft'));
    expect(fake.folders['me@gmail.com']!['drafts']!, hasLength(1));
    expect(fake.folders['me@gmail.com']!['drafts']!.single.subject, 'G2');

    await mail.saveDraft(Draft(accountId: 'jmap:me@fastmail.example', subject: 'J1', body: 'hello'));
    expect(fake.calls, contains('jmap.saveDraft'));
    expect(fake.folders['jmap:me@fastmail.example']!['drafts']!, hasLength(1));
  });
}
