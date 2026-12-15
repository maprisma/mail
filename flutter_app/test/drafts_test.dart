import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  testWidgets('Save draft button and Ctrl+S save without sending, then Edit draft re-opens it', (tester) async {
    final w = await openWindow(tester);

    // Compose a draft with no recipients and save via the Save draft button.
    await key(tester, LogicalKeyboardKey.keyC, character: 'c');
    expect(find.text('New message'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('compose-subject')), 'Later email');
    await tester.enterText(find.byKey(const ValueKey('compose-body')), 'Will finish tomorrow.');
    await tester.tap(find.byKey(const ValueKey('compose-save-draft')));
    await settle(tester);

    expect(find.text('New message'), findsNothing);
    expect(find.text('Draft saved'), findsOneWidget);
    expect(w.fake.outbox['imap:me@example.org'], isNull);
    expect(w.fake.folders['imap:me@example.org']!['drafts']!, hasLength(1));

    // Switch to Drafts, open the draft, and click Edit draft.
    await tester.tap(find.byKey(const ValueKey('mailbox-drafts')));
    await settle(tester);
    await tester.tap(find.text('Later email'));
    await settle(tester);
    expect(find.byKey(const ValueKey('edit-draft')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('edit-draft')));
    await settle(tester);
    expect(find.text('Edit draft'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Later email'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Will finish tomorrow.'), findsOneWidget);

    // Edit and re-save with Ctrl+S: updates existing draft without creating a duplicate.
    await tester.enterText(find.byKey(const ValueKey('compose-subject')), 'Later email v2');
    await key(tester, LogicalKeyboardKey.keyS, ctrl: true);
    expect(find.text('Edit draft'), findsNothing);
    expect(w.fake.folders['imap:me@example.org']!['drafts']!, hasLength(1));
    expect(w.fake.folders['imap:me@example.org']!['drafts']!.single.subject, 'Later email v2');
  });

  testWidgets('Esc on an edited message offers Save draft and saves it', (tester) async {
    final w = await openWindow(tester);
    await key(tester, LogicalKeyboardKey.keyC, character: 'c');
    await tester.enterText(find.byKey(const ValueKey('compose-subject')), 'Unsent note');
    await key(tester, LogicalKeyboardKey.escape);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('Save this draft?'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('discard-save')));
    await settle(tester);
    expect(find.text('New message'), findsNothing);
    expect(find.text('Draft saved'), findsOneWidget);
    expect(w.fake.folders['imap:me@example.org']!['drafts']!, hasLength(1));
    expect(w.fake.folders['imap:me@example.org']!['drafts']!.single.subject, 'Unsent note');
  });
}
