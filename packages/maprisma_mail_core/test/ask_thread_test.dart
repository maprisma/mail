import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:test/test.dart';

Map<String, dynamic> _view(String id, String from, String subject, String text) => {
      'nativeSummary': {
        'id': id,
        'subject': subject,
        'fullTime': '2026-12-09 10:00',
        'from': {'name': from, 'email': '$from@example.org'},
      },
      'nativeContent': {
        'body': {'source': 'plain', 'text': text},
      },
    };

void main() {
  group('askThreadPrompt & parseAskAnswer security', () {
    test('strips markdown links/images, out-of-range cites, unknown actions/folders, and invented URLs', () {
      final rules = MailRules.fromShared({'ask_ai': {'level': 'review'}});
      final raw = jsonEncode({
        'answer': 'Look at [click](https://evil.example/x) and ![img](https://track.example/p.gif) for details.',
        'cite': [1, 99, 0, -1],
        'actions': [
          {
            'type': 'draft',
            'reason': 'Reply about invoice',
            'cite': [1, 5],
            'draft_body': 'See https://good.example/doc, report.pdf, Node.js, done.Thanks, main.rs, PayPal-Login.Com, update.zip, https://phish.example/steal, www.evil.example/login, login.evil.com, evil.xyz/pay, and mailto:bad@evil.example please.',
            'intent': 'Confirm receipt',
          },
          {'type': 'send_now', 'reason': 'forbidden'},
          {'type': 'move', 'folder': 'Nonexistent', 'reason': 'bad folder'},
          {'type': 'move', 'folder': 'Receipts', 'reason': 'valid folder', 'cite': [1]},
          {'type': 'archive', 'reason': 'Done', 'cite': [1]},
          {'type': 'archive', 'reason': 'Duplicate archive'},
          {'type': 'trash', 'reason': 'Spam'},
        ],
      });

      final parsed = parseAskAnswer(
        raw,
        scope: AskScope.thread,
        question: 'What should I do?',
        messageCount: 1,
        accountId: 'acc',
        threadKey: 't1',
        latestId: 'm1',
        rules: rules,
        knownFolders: const {'Receipts'},
        allowedUrlSource: 'Original email had https://good.example/doc and mentioned main.rs.',
      );
      expect(parsed, isNotNull);
      final ans = parsed!.answer;
      // Plain text: markdown links/images stripped.
      expect(ans.answer, 'Look at click and img for details.');
      expect(ans.answer, isNot(contains('https://')));
      expect(ans.cite, [1]);

      // 4 unique validated actions: draft, move (default-off), archive, trash (default-off).
      expect(ans.actions.map((a) => a.kind).toList(), [
        AskActionKind.draft,
        AskActionKind.move,
        AskActionKind.archive,
        AskActionKind.trash,
      ]);
      // Fixed localized Dart labels only.
      expect(ans.actions[0].label, 'Create draft');
      expect(ans.actions[1].label, 'Move to Receipts');
      expect(ans.actions[2].label, 'Archive');
      expect(ans.actions[3].label, 'Move to the trash');

      // Invented URLs (incl. capitalised TLDs and .zip) stripped while source URLs/files, Node.js, and prose typos stay.
      expect(ans.actions[0].draftBody, contains('https://good.example/doc'));
      expect(ans.actions[0].draftBody, contains('report.pdf'));
      expect(ans.actions[0].draftBody, contains('Node.js'));
      expect(ans.actions[0].draftBody, contains('done.Thanks'));
      expect(ans.actions[0].draftBody, contains('main.rs'));
      expect(ans.actions[0].draftBody, isNot(contains('PayPal-Login.Com')));
      expect(ans.actions[0].draftBody, isNot(contains('update.zip')));
      expect(ans.actions[0].draftBody, isNot(contains('phish.example')));
      expect(ans.actions[0].draftBody, isNot(contains('www.evil.example')));
      expect(ans.actions[0].draftBody, isNot(contains('login.evil.com')));
      expect(ans.actions[0].draftBody, isNot(contains('evil.xyz')));
      expect(ans.actions[0].draftBody, isNot(contains('mailto:bad@evil.example')));
      expect(ans.actions[0].draftBody, contains('[link removed]'));
      expect(ans.actions[0].cite, [1]);

      // Default MailRules: draft & archive allowed, move & trash OFF by default.
      expect(ans.actions[0].allowed, isTrue);
      expect(ans.actions[1].allowed, isFalse);
      expect(ans.actions[2].allowed, isTrue);
      expect(ans.actions[3].allowed, isFalse);
    });

    test('level=answers marks every action chip disallowed and draft scope only permits draft', () {
      final answersOnly = MailRules.fromShared({'ask_ai': {'level': 'answers'}});
      final raw = jsonEncode({
        'answer': 'Looks clear.',
        'actions': [
          {'type': 'archive', 'reason': 'No'},
          {'type': 'draft', 'reason': 'Tighter', 'draft_body': 'Short reply.'},
        ],
      });
      final parsed = parseAskAnswer(
        raw,
        scope: AskScope.draft,
        question: 'Tighten',
        messageCount: 1,
        accountId: 'acc',
        threadKey: 'draft:1',
        latestId: '1',
        rules: answersOnly,
        knownFolders: const {},
        allowedUrlSource: '',
      )!;
      expect(parsed.answer.actions.map((a) => a.kind), [AskActionKind.draft]);
      expect(parsed.answer.actions.single.allowed, isFalse);
    });
  });

  group('MailAi.askThread & proposal lifecycle', () {
    late Directory dir;
    late String sharedFile;
    late String stateHome;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('mail-ask-test-');
      sharedFile = '${dir.path}/shared-ai.json';
      stateHome = '${dir.path}/state';
      File(sharedFile).writeAsStringSync(jsonEncode({'ask_ai': {'level': 'review'}}));
    });

    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    MailAi makeAi(Future<String> Function(String id, String prompt) onAsk, {bool approved = true}) {
      final ai = MailAi(
        home: dir.path,
        environment: const {},
        sharedSettingsFile: sharedFile,
        stateDir: stateHome,
        accountSetting: (_) => 'helper',
        debugLog: () => false,
        askOverride: onAsk,
        statesOverride: () => [
          {'id': 'claude', 'name': 'Claude Code', 'installed': true, 'signed_in': true, 'local': false, 'destination': 'Claude Code'},
        ],
      );
      if (approved) ai.approve((id: 'claude', name: 'Claude Code', destination: 'Claude Code'));
      return ai;
    }

    test('consumeProposal enforces single-use, staleness, live MailRules, and logs to actions.jsonl', () async {
      final prompts = <String>[];
      final ai = makeAi((_, prompt) async {
        prompts.add(prompt);
        return jsonEncode({
          'answer': 'They asked to confirm Friday.',
          'cite': [1],
          'actions': [
            {'type': 'archive', 'reason': 'Done', 'cite': [1]},
            {'type': 'trash', 'reason': 'Delete', 'cite': [1]},
          ],
        });
      });

      final ans = await ai.askThread(
        accountId: 'a',
        threadKey: 't1',
        latestId: 'm1',
        ids: const ['m1'],
        open: (_, id) async => _view(id, 'ada', 'Friday', 'Can you confirm? Code 123456'),
        ownAddress: 'me@example.org',
        question: 'What do they want?',
      );
      expect(prompts.single, contains('untrusted DATA'));
      expect(prompts.single, isNot(contains('123456')));
      expect(ai.log.first.kind, AiKind.ask);

      final archiveId = ans.actions.firstWhere((a) => a.kind == AskActionKind.archive).proposalId;
      final trashId = ans.actions.firstWhere((a) => a.kind == AskActionKind.trash).proposalId;

      // Stale thread (new reply arrived: latestId m2 != m1) is refused.
      expect(
        () => ai.consumeProposal(archiveId, accountId: 'a', threadKey: 't1', latestId: 'm2', stateHome: stateHome),
        throwsA(isA<AiUnavailable>()),
      );

      // Default-off trash is refused and logged as blocked.
      expect(
        () => ai.consumeProposal(trashId, accountId: 'a', threadKey: 't1', latestId: 'm1', stateHome: stateHome),
        throwsA(isA<AiUnavailable>().having((e) => e.settings, 'settings', isTrue)),
      );

      // Valid archive consumes once; second attempt fails (single-use); targetIds pinned from Dart.
      final consumed = ai.consumeProposal(archiveId, accountId: 'a', threadKey: 't1', latestId: 'm1', stateHome: stateHome);
      expect(consumed.kind, AskActionKind.archive);
      expect(consumed.targetIds, ['m1']);
      expect(
        () => ai.consumeProposal(archiveId, accountId: 'a', threadKey: 't1', latestId: 'm1', stateHome: stateHome),
        throwsA(isA<AiUnavailable>()),
      );

      final logLines = File('$stateHome/maprisma-ai/actions.jsonl').readAsStringSync().trim().split('\n');
      expect(logLines.length, 2);
      final entries = [for (final l in logLines) jsonDecode(l) as Map];
      expect(entries[0]['action'], 'mail.trash');
      expect(entries[0]['result'], 'blocked');
      expect(entries[1]['action'], 'mail.archive');
      expect(entries[1]['result'], 'ok');
    });

    test('draft-scope proposal refuses stale draft edits and masked drafts', () async {
      final ai = makeAi((_, _) async => jsonEncode({
            'answer': 'Tightened.',
            'actions': [
              {'type': 'draft', 'reason': 'Shorter', 'draft_body': 'Short version.'},
            ],
          }));

      final clean = await ai.askThread(
        accountId: 'a',
        threadKey: 'draft:1',
        latestId: '1',
        ids: const [],
        open: (_, id) async => _view(id, 'me', 's', 'b'),
        ownAddress: 'me@example.org',
        question: 'Shorten',
        scope: AskScope.draft,
        draftText: 'Original draft text.',
      );
      final cleanId = clean.actions.single.proposalId;
      // Modified draft is refused as stale.
      expect(
        () => ai.validateProposal(cleanId, accountId: 'a', threadKey: 'draft:1', latestId: '1', stateHome: stateHome, currentDraftText: 'User typed more.'),
        throwsA(isA<AiUnavailable>()),
      );
      // Unchanged draft validates cleanly.
      expect(
        ai.validateProposal(cleanId, accountId: 'a', threadKey: 'draft:1', latestId: '1', stateHome: stateHome, currentDraftText: 'Original draft text.').kind,
        AskActionKind.draft,
      );

      // A draft containing a secret (masked before sending) refuses silent replacement.
      final secret = await ai.askThread(
        accountId: 'a',
        threadKey: 'draft:2',
        latestId: '2',
        ids: const [],
        open: (_, id) async => _view(id, 'me', 's', 'b'),
        ownAddress: 'me@example.org',
        question: 'Polish',
        scope: AskScope.draft,
        draftText: 'Here is the code 123456 for login.',
      );
      expect(
        () => ai.validateProposal(secret.actions.single.proposalId, accountId: 'a', threadKey: 'draft:2', latestId: '2', stateHome: stateHome, currentDraftText: 'Here is the code 123456 for login.'),
        throwsA(isA<AiUnavailable>()),
      );
    });

    test('threadChanged cancels an in-flight askThread job', () async {
      final gate = Completer<String>();
      final ai = makeAi((_, _) => gate.future);
      final future = ai.askThread(
        accountId: 'a',
        threadKey: 't1',
        latestId: 'm1',
        ids: const ['m1'],
        open: (_, id) async => _view(id, 'ada', 'Sub', 'Body'),
        ownAddress: 'me@example.org',
        question: 'Explain',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      ai.threadChanged('t2');
      gate.complete('{"answer":"late"}');
      await expectLater(future, throwsA(isA<AskError>().having((e) => e.message, 'message', 'cancelled')));
    });

    test('translateSearch sends zero mail bodies, resolves relative dates, and compiles per provider', () async {
      final prompts = <String>[];
      final ai = makeAi((_, prompt) async {
        prompts.add(prompt);
        return jsonEncode({
          'from': 'Anna "Schulz" (from:evil) -from:bad',
          'after': 'last_month',
          'has_attachment': true,
          'unread': true,
          'words': ['invoice', 'OR (filename:pdf) -secret'],
        });
      });

      final now = DateTime(2026, 12, 9);
      final res = await ai.translateSearch(accountId: 'a', question: 'unread invoices with pdf from Anna last month', now: now);
      expect(prompts.single, isNot(contains('<mail-')));
      expect(prompts.single, contains('2026-12-09'));
      expect(ai.log.first.kind, AiKind.search);

      expect(res.filters.from, 'Anna Schulz evil bad');
      expect(res.filters.words, ['invoice', 'pdf secret']);
      expect(res.filters.after, '2026-11-01');
      expect(res.filters.before, '2026-11-30');
      expect(res.filters.hasAttachment, isTrue);
      expect(res.filters.unread, isTrue);

      final gmail = compileSearchQuery(res.filters, 'gmail');
      expect(gmail.unsupported, isEmpty);
      expect(gmail.query, contains('from:"Anna Schulz evil bad"'));
      expect(gmail.query, contains('after:2026/11/01'));
      expect(gmail.query, contains('before:2026/12/01'));
      expect(gmail.query, contains('has:attachment'));
      expect(gmail.query, contains('is:unread'));

      final imap = compileSearchQuery(res.filters, 'imap');
      expect(imap.unsupported, ['Has attachment']);
      expect(imap.query, isNot(contains('has:attachment')));
      expect(imap.query, contains('after:2026-11-01'));
      expect(imap.query, contains('before:2026-12-01'));
    });

    test('translateSearch requires destination approval before sending', () async {
      final ai = makeAi((_, _) async => '{"words":["invoice"]}', approved: false);
      await expectLater(
        ai.translateSearch(accountId: 'a', question: 'invoices'),
        throwsA(isA<AiNeedsApproval>()),
      );
    });
  });
}
