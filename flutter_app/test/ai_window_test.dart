import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'helpers.dart';

/// A MailAi on a fake helper: [answer] gets each prompt; [approved]: Claude Code was approved
/// for mail before.
MailAi Function(Directory, SettingsStore) fakeAi(String Function(String prompt) answer, {Object? shared, List<String>? prompts, bool approved = true}) => (dir, store) {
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
          {'id': 'claude', 'name': 'Claude Code', 'installed': true, 'signed_in': true, 'local': false, 'destination': 'Claude Code'},
        ],
      );
      if (approved) ai.approve((id: 'claude', name: 'Claude Code', destination: 'Claude Code'));
      return ai;
    };

MailAi approveClaude(MailAi ai) => ai..approve((id: 'claude', name: 'Claude Code', destination: 'Claude Code'));

const warning = 'Claude Code may pass your question on to other services (for example a cloud model); Maprisma Mail cannot check this.';

String body(WidgetTester tester) => tester.widget<TextField>(find.byKey(const ValueKey('compose-body'))).controller!.text;

void main() {
  testWidgets('Shift+S summarises the conversation; the pill shows what was sent', (tester) async {
    final prompts = <String>[];
    await openWindow(tester, ai: fakeAi((_) => '{"summary":"Lunch is planned.","decisions":[{"text":"Friday works","cite":[1]}],"actions":[{"text":"Book a table","owner":"me","due":"2026-11-20","cite":[1]}]}', prompts: prompts));
    await tester.tap(find.text('Lunch on Friday?'));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.keyS, shift: true, character: 'S');
    await settle(tester);
    expect(find.byKey(const ValueKey('summary-card')), findsOneWidget);
    expect(find.text('Lunch is planned.'), findsOneWidget);
    expect(find.text('Book a table'), findsOneWidget);
    expect(find.text('2026-11-20'), findsOneWidget);
    expect(prompts.single, contains('untrusted DATA'));
    expect(find.byKey(const ValueKey('ai-pill')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-pill')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-log')), findsOneWidget);
  });

  testWidgets('the first mail to a helper waits for an approval that names it and warns; No sends nothing', (tester) async {
    final prompts = <String>[];
    final w = await openWindow(tester, ai: fakeAi((_) => '{"summary":"Lunch is planned."}', prompts: prompts, approved: false));
    await tester.tap(find.text('Lunch on Friday?'));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.keyS, shift: true, character: 'S');
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-approve')), findsOneWidget);
    expect(find.text(warning), findsOneWidget);
    expect(find.textContaining('Maprisma Mail sends to Claude Code'), findsOneWidget);
    expect(prompts, isEmpty, reason: 'nothing before the approval');
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(prompts, isEmpty);
    expect(find.text('Not approved: nothing was sent.'), findsOneWidget);
    expect(w.services.ai!.approvals(), isEmpty);
    await key(tester, LogicalKeyboardKey.keyS, shift: true, character: 'S');
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('ai-approve-yes')));
    await settle(tester);
    expect(prompts, hasLength(1));
    expect(find.text('Lunch is planned.'), findsOneWidget);
    expect(find.text('Sent to Claude Code. $warning'), findsOneWidget, reason: 'the summary names where it went');
    expect(w.services.ai!.approvals(), {'claude': 'Claude Code'});
  });

  testWidgets('Ctrl+/ writes a reply from an intent; the diff is taken with Tab and Ctrl+Shift+Enter', (tester) async {
    await openWindow(tester, ai: fakeAi((p) => p.contains('<intent>') ? 'Hi Linus,\n\nFriday works for me.\n\nUwe' : 'x'));
    await tester.tap(find.text('Lunch on Friday?'));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.keyR, character: 'r');
    await key(tester, LogicalKeyboardKey.slash, ctrl: true, character: '/');
    expect(find.byKey(const ValueKey('ai-bar')), findsOneWidget);
    await settle(tester);
    expect(find.text('Sends to Claude Code. $warning'), findsOneWidget, reason: 'where Write goes, before it is sent');
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'say Friday works');
    await tester.tap(find.byKey(const ValueKey('ai-run')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-diff')), findsOneWidget);
    // Sending is held back while changes wait.
    await key(tester, LogicalKeyboardKey.enter, ctrl: true);
    expect(find.textContaining('Decide the AI changes first'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('diff-accept-all')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-diff')), findsNothing);
    expect(body(tester), startsWith('Hi Linus,\n\nFriday works for me.\n\nUwe\n\n'));
    expect(body(tester), contains('> Shall we have lunch on Friday?'), reason: 'the quote stays below');
  });

  testWidgets('a rewrite command; Esc keeps the user\'s text', (tester) async {
    await openWindow(tester, ai: fakeAi((_) => 'Short text.'));
    await key(tester, LogicalKeyboardKey.keyC, character: 'c');
    await tester.enterText(find.byKey(const ValueKey('compose-body')), 'A long and winding text.');
    await tester.tap(find.byKey(const ValueKey('compose-ai')));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), '/shorten');
    await tester.tap(find.byKey(const ValueKey('ai-run')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-diff')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('diff-discard')));
    await settle(tester);
    expect(body(tester), 'A long and winding text.');
  });

  testWidgets('mail.draft switched off: the change is shown but can\'t be taken', (tester) async {
    await openWindow(tester, ai: fakeAi((_) => 'New.', shared: {'ask_ai': {'actions': {'mail.draft': false}}}));
    await key(tester, LogicalKeyboardKey.keyC, character: 'c');
    await tester.enterText(find.byKey(const ValueKey('compose-body')), 'Old.');
    await tester.tap(find.byKey(const ValueKey('compose-ai')));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), '/polish');
    await tester.tap(find.byKey(const ValueKey('ai-run')));
    await settle(tester);
    expect(find.byKey(const ValueKey('diff-blocked')), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('diff-accept'))).onPressed, isNull);
  });

  testWidgets('AI off for the account: the reason, no call', (tester) async {
    final prompts = <String>[];
    final w = await openWindow(tester, ai: fakeAi((_) => 'x', prompts: prompts));
    w.services.settings.set('ai_accounts', {w.mail.activeId: 'off'});
    await tester.tap(find.text('Lunch on Friday?'));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.keyS, shift: true, character: 'S');
    await settle(tester);
    expect(find.byKey(const ValueKey('summary-error')), findsOneWidget);
    expect(prompts, isEmpty);
  });

  testWidgets('Settings shows the AI section with a switch per account', (tester) async {
    final w = await openWindow(tester, ai: fakeAi((_) => 'x'));
    await key(tester, LogicalKeyboardKey.comma, ctrl: true);
    expect(find.byKey(const ValueKey('settings-ai-helper')), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(ValueKey('settings-ai-account-${w.mail.accounts.first.id}')), 200, scrollable: find.byType(Scrollable).first);
    expect(find.byKey(ValueKey('settings-ai-account-${w.mail.accounts.first.id}')), findsOneWidget);
  });

  testWidgets('Codex review: the text is read-only while the AI writes', (tester) async {
    await openWindow(tester, ai: (dir, store) => approveClaude(MailAi(
          home: dir.path,
          environment: const {},
          sharedSettingsFile: '${dir.path}/none.json',
          stateDir: '${dir.path}/state',
          accountSetting: (_) => 'helper',
          debugLog: () => false,
          askOverride: (_, _) => Future<String>.delayed(const Duration(seconds: 2), () => 'Changed.'),
          statesOverride: () => [
            {'id': 'claude', 'name': 'Claude Code', 'installed': true, 'signed_in': true, 'local': false},
          ],
        )));
    await key(tester, LogicalKeyboardKey.keyC, character: 'c');
    await tester.enterText(find.byKey(const ValueKey('compose-body')), 'Mine.');
    await tester.tap(find.byKey(const ValueKey('compose-ai')));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), '/polish');
    await tester.tap(find.byKey(const ValueKey('ai-run')));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    expect(tester.widget<TextField>(find.byKey(const ValueKey('compose-body'))).readOnly, isTrue);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2100)));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-diff')), findsOneWidget);
  });

  testWidgets('Codex round 2: the answer arrives after a visit to Settings', (tester) async {
    await openWindow(tester, ai: (dir, store) => approveClaude(MailAi(
          home: dir.path,
          environment: const {},
          sharedSettingsFile: '${dir.path}/none.json',
          stateDir: '${dir.path}/state',
          accountSetting: (_) => 'helper',
          debugLog: () => false,
          askOverride: (_, _) => Future<String>.delayed(const Duration(milliseconds: 500), () => 'Changed.'),
          statesOverride: () => [
            {'id': 'claude', 'name': 'Claude Code', 'installed': true, 'signed_in': true, 'local': false},
          ],
        )));
    await key(tester, LogicalKeyboardKey.keyC, character: 'c');
    await tester.enterText(find.byKey(const ValueKey('compose-body')), 'Mine.');
    await tester.tap(find.byKey(const ValueKey('compose-ai')));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), '/polish');
    await tester.tap(find.byKey(const ValueKey('ai-run')));
    await tester.pump();
    await key(tester, LogicalKeyboardKey.comma, ctrl: true);
    expect(find.byKey(const ValueKey('settings-page')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('settings-back')));
    await settle(tester);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-diff')), findsOneWidget);
  });

  testWidgets('round 2: cached summary keeps its own helper/destination across threads', (tester) async {
    var useCodex = false;
    await openWindow(tester, ai: (dir, store) {
      final ai = MailAi(
        home: dir.path,
        environment: const {},
        sharedSettingsFile: '${dir.path}/none.json',
        stateDir: '${dir.path}/state',
        accountSetting: store.aiAccountSetting,
        debugLog: () => false,
        askOverride: (_, _) async => useCodex ? '{"summary":"Report ready."}' : '{"summary":"Lunch planned."}',
        statesOverride: () => useCodex
            ? [{'id': 'codex', 'name': 'Codex', 'installed': true, 'signed_in': true, 'destination': 'Codex'}]
            : [{'id': 'claude', 'name': 'Claude Code', 'installed': true, 'signed_in': true, 'destination': 'Claude Code'}],
      );
      ai.approve((id: 'claude', name: 'Claude Code', destination: 'Claude Code'));
      ai.approve((id: 'codex', name: 'Codex', destination: 'Codex'));
      return ai;
    });
    await tester.tap(find.text('Lunch on Friday?'));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.keyS, shift: true, character: 'S');
    await settle(tester);
    expect(find.text('Sent to Claude Code. $warning'), findsOneWidget);

    useCodex = true;
    await tester.tap(find.text('Quarterly report'));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.keyS, shift: true, character: 'S');
    await settle(tester);
    expect(find.textContaining('Sent to Codex.'), findsOneWidget);

    // Revisiting thread 1 keeps Claude Code (not Codex from the latest summary log entry).
    await tester.tap(find.text('Lunch on Friday?'));
    await settle(tester);
    expect(find.text('Lunch planned.'), findsOneWidget);
    expect(find.text('Sent to Claude Code. $warning'), findsOneWidget);
    expect(find.textContaining('Sent to Codex.'), findsNothing);
  });

  testWidgets('round 2: composer refreshes Sends to on From change and after returning from Settings', (tester) async {
    final w = await openWindow(tester, ai: fakeAi((_) => 'Ok.'));
    w.services.settings.set('ai_accounts', {'jmap:robin@fastmail.example': 'off'});
    await key(tester, LogicalKeyboardKey.keyC, character: 'c');
    await tester.tap(find.byKey(const ValueKey('compose-ai')));
    await settle(tester);
    expect(find.text('Sends to Claude Code. $warning'), findsOneWidget);

    // Switching From to the account with AI off clears the stale destination.
    await tester.tap(find.byKey(const ValueKey('compose-from')));
    await settle(tester);
    await tester.tap(find.text('robin@fastmail.example').last);
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-destination')), findsNothing);

    // Switching back shows it again.
    await tester.tap(find.byKey(const ValueKey('compose-from')));
    await settle(tester);
    await tester.tap(find.text('Robin Example <me@example.org>').last);
    await settle(tester);
    expect(find.text('Sends to Claude Code. $warning'), findsOneWidget);

    // Visiting Settings and turning AI off for the active account refreshes on return.
    await key(tester, LogicalKeyboardKey.comma, ctrl: true);
    w.services.settings.set('ai_accounts', {'imap:me@example.org': 'off', 'jmap:robin@fastmail.example': 'off'});
    await tester.tap(find.byKey(const ValueKey('settings-back')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-bar')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-destination')), findsNothing);
  });

  testWidgets('round 2: Settings › AI lists and revokes stored approvals for non-ready and moved helpers', (tester) async {
    final w = await openWindow(tester, ai: (dir, store) {
      final ai = MailAi(
        home: dir.path,
        environment: const {},
        sharedSettingsFile: '${dir.path}/none.json',
        stateDir: '${dir.path}/state',
        accountSetting: store.aiAccountSetting,
        debugLog: () => false,
        statesOverride: () => [
          {'id': 'codex', 'name': 'Codex', 'installed': true, 'signed_in': false, 'destination': 'Codex'},
          {'id': 'pi:llama/qwen', 'name': 'pi · qwen', 'installed': true, 'signed_in': true, 'destination': 'pi · qwen at 127.0.0.1:9090'},
        ],
      );
      ai.approve((id: 'codex', name: 'Codex', destination: 'Codex'));
      ai.approve((id: 'pi:llama/qwen', name: 'pi · qwen', destination: 'pi · qwen at 127.0.0.1:8080'));
      return ai;
    });
    await key(tester, LogicalKeyboardKey.comma, ctrl: true);
    await settle(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('settings-ai-revoke-codex')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-ai-revoke-codex')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-ai-revoke-pi:llama/qwen')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-ai-approve-pi:llama/qwen')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('settings-ai-revoke-codex')));
    await settle(tester);
    expect(w.services.ai!.approvals().containsKey('codex'), isFalse);
    expect(find.byKey(const ValueKey('settings-ai-revoke-codex')), findsNothing);
  });
}
