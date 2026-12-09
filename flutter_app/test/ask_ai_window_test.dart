import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'helpers.dart';

MailAi Function(Directory, SettingsStore) _fakeAi(
  String Function(String prompt) answer, {
  Object? shared,
  List<String>? prompts,
  bool approved = true,
}) =>
    (dir, store) {
      final file = '${dir.path}/shared-ai.json';
      if (shared != null) File(file).writeAsStringSync(jsonEncode(shared));
      final ai = MailAi(
        home: dir.path,
        environment: const {},
        sharedSettingsFile: file,
        stateDir: '${dir.path}/state',
        accountSetting: store.aiAccountSetting,
        debugLog: () => false,
        askOverride: (_, prompt) async {
          prompts?.add(prompt);
          return answer(prompt);
        },
        statesOverride: () => [
          {
            'id': 'claude',
            'name': 'Claude Code',
            'installed': true,
            'signed_in': true,
            'local': false,
            'destination': 'Claude Code',
          },
        ],
      );
      if (approved) ai.approve((id: 'claude', name: 'Claude Code', destination: 'Claude Code'));
      return ai;
    };

void main() {
  testWidgets('Ctrl+J opens Ask AI sheet, fills suggestion without auto-send, shows answer & confirms Archive', (tester) async {
    final prompts = <String>[];
    final w = await openWindow(
      tester,
      ai: _fakeAi(
        (_) => jsonEncode({
          'answer': 'Linus asks whether Friday works for lunch.',
          'cite': [1],
          'actions': [
            {'type': 'archive', 'reason': 'No reply needed', 'cite': [1]},
            {'type': 'trash', 'reason': 'Delete thread', 'cite': [1]},
          ],
        }),
        prompts: prompts,
      ),
    );
    await tester.tap(find.text('Lunch on Friday?'));
    await settle(tester);

    // Open via Ctrl+J.
    await key(tester, LogicalKeyboardKey.keyJ, ctrl: true);
    await settle(tester);
    expect(find.byKey(const ValueKey('ask-sheet')), findsOneWidget);
    expect(find.byKey(const ValueKey('ask-scope')), findsOneWidget);
    expect(find.text('Thread'), findsOneWidget);

    // Suggestion chip fills the input without sending.
    await tester.tap(find.text('What do they need from me?'));
    await settle(tester);
    expect(prompts, isEmpty);

    // Preview toggle shows what will be sent.
    await tester.tap(find.byKey(const ValueKey('ask-preview-toggle')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ask-sent-preview')), findsOneWidget);

    // Ask sends once and shows cited answer + action chips.
    await tester.tap(find.byKey(const ValueKey('ask-send')));
    await settle(tester);
    expect(prompts, hasLength(1));
    expect(find.byKey(const ValueKey('ask-answer')), findsOneWidget);
    expect(find.text('Linus asks whether Friday works for lunch.'), findsOneWidget);
    expect(find.byKey(const ValueKey('ask-cite-1')), findsOneWidget);

    // Default-off trash chip is disabled with RulesLink notice.
    final trashChip = tester.widget<ActionChip>(find.byKey(const ValueKey('ask-action-trash')));
    expect(trashChip.onPressed, isNull);
    expect(find.byKey(const ValueKey('ask-rules-blocked')), findsOneWidget);

    // Clicking Archive shows inline confirmation before acting.
    await tester.ensureVisible(find.byKey(const ValueKey('ask-action-archive')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('ask-action-archive')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ask-confirm-bar')), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('ask-confirm')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('ask-confirm')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ask-confirm-bar')), findsNothing);
    // Archive ran (actions.jsonl logged it).
    final log = File('${w.services.stateHome}/maprisma-ai/actions.jsonl').readAsStringSync();
    expect(log, contains('mail.archive'));

    // Esc closes the Ask AI sheet before closing the reader.
    await key(tester, LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byKey(const ValueKey('ask-sheet')), findsNothing);
    expect(find.byKey(const ValueKey('reader')), findsOneWidget);
  });

  testWidgets('Create draft action chip opens Composer with reply recipient and AI draft body', (tester) async {
    await openWindow(
      tester,
      ai: _fakeAi(
        (_) => jsonEncode({
          'answer': 'Here is a short reply.',
          'actions': [
            {
              'type': 'draft',
              'reason': 'Confirm Friday lunch',
              'cite': [1],
              'draft_body': 'Hi Linus,\n\nFriday at 12:30 works great!',
            },
          ],
        }),
      ),
    );
    await tester.tap(find.text('Lunch on Friday?'));
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('reader-ask')));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('ask-input')), 'draft a reply');
    await tester.tap(find.byKey(const ValueKey('ask-send')));
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('ask-action-draft')));
    await settle(tester);
    expect(find.byKey(const ValueKey('compose-body')), findsOneWidget);
    final composeText = tester.widget<TextField>(find.byKey(const ValueKey('compose-body'))).controller!.text;
    expect(composeText, contains('Friday at 12:30 works great!'));
  });

  testWidgets('Search in your own words translates query into removable filter chips', (tester) async {
    final prompts = <String>[];
    final w = await openWindow(
      tester,
      ai: _fakeAi(
        (_) => jsonEncode({
          'from': 'Linus',
          'unread': true,
          'has_attachment': true,
          'words': ['lunch'],
        }),
        prompts: prompts,
      ),
    );
    await tester.enterText(find.byKey(const ValueKey('search')), 'unread lunch mails with pdf from Linus');
    await tester.tap(find.byKey(const ValueKey('search-ai')));
    await settle(tester);

    expect(prompts, hasLength(1));
    expect(prompts.single, isNot(contains('<mail-')));
    expect(find.byKey(const ValueKey('search-ai-bar')), findsOneWidget);
    expect(find.byKey(const ValueKey('filter-from')), findsOneWidget);
    expect(find.byKey(const ValueKey('filter-unread')), findsOneWidget);
    expect(w.services.mail.query, contains('from:Linus'));
    expect(w.services.mail.query, contains('is:unread'));

    // Removing the Unread chip recompiles the query without is:unread.
    final unreadChip = find.byKey(const ValueKey('filter-unread'));
    await tester.tap(find.descendant(of: unreadChip, matching: find.byIcon(Icons.clear)));
    await settle(tester);
    expect(find.byKey(const ValueKey('filter-unread')), findsNothing);
    expect(w.services.mail.query, isNot(contains('is:unread')));
    expect(w.services.mail.query, contains('from:Linus'));
  });
}
