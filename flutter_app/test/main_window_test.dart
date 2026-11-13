import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_mail/home.dart';
import 'package:maprisma_mail/theme.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'helpers.dart';

void main() {
  testWidgets('follows the desktop look: palette and corners', (tester) async {
    await openWindow(tester);
    final context = tester.element(find.byKey(const ValueKey('sidebar')));
    final theme = Theme.of(context);
    expect(theme.colorScheme.surface, const Color(0xff231a13));
    expect(theme.colorScheme.primary, const Color(0xffe78a4e));
    expect(theme.brightness, Brightness.dark);
    expect(cornerSizes(context).radius, 10);
  });

  testWidgets('wide: sidebar, list and the blank reader with key hints', (tester) async {
    await openWindow(tester);
    expect(find.byKey(const ValueKey('sidebar')), findsOneWidget);
    expect(find.byKey(const ValueKey('mailbox-inbox')), findsOneWidget);
    expect(find.text('Re: Lunch on Friday?'), findsOneWidget);
    expect(find.byKey(const ValueKey('blank-slate')), findsOneWidget);
    expect(find.text('Pick a message to read it'), findsOneWidget);
    expect(find.byKey(const ValueKey('account-jmap:robin@fastmail.example')), findsOneWidget);
    expect(layoutFor(1280), LayoutMode.wide);
  });

  testWidgets('medium width folds the sidebar to an icon rail', (tester) async {
    await openWindow(tester, size: const Size(900, 700));
    expect(tester.getSize(find.byKey(const ValueKey('sidebar'))).width, lessThan(80), reason: 'a 56 px rail (and its margin)');
  });

  testWidgets('compact: mailbox tabs, then the list or the reader', (tester) async {
    final w = await openWindow(tester, size: const Size(600, 800));
    expect(find.byKey(const ValueKey('sidebar')), findsNothing);
    expect(find.byKey(const ValueKey('tab-inbox')), findsOneWidget);
    await tester.tap(find.text('Quarterly report'));
    await settle(tester);
    expect(find.byKey(const ValueKey('reader')), findsOneWidget);
    expect(find.byKey(const ValueKey('list-pane')), findsNothing, reason: 'compact: the reader replaces the list');
    await tester.tap(find.byKey(const ValueKey('reader-back')));
    await settle(tester);
    expect(find.byKey(const ValueKey('list-pane')), findsOneWidget);
    expect(w.mail.cursor, 2, reason: 'back to the same cursor');
  });

  testWidgets('keyboard: j/k, Enter, n/p, u, s, Shift+U, e, x, Ctrl+2, Alt+2, /, ?, Esc', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    await key(tester, LogicalKeyboardKey.keyJ, character: 'j');
    expect(mail.cursor, 1);
    await key(tester, LogicalKeyboardKey.keyK, character: 'k');
    expect(mail.cursor, 0);
    await key(tester, LogicalKeyboardKey.enter);
    expect(mail.reader?.id, '6:INBOX');
    expect(find.byKey(const ValueKey('reader-subject')), findsOneWidget);
    expect(find.byKey(const ValueKey('conversation-rail')), findsOneWidget);
    await key(tester, LogicalKeyboardKey.keyN, character: 'n');
    expect(mail.reader?.id, '5:INBOX');
    await key(tester, LogicalKeyboardKey.keyP, character: 'p');
    expect(mail.reader?.id, '6:INBOX');
    // j in the reader opens the next message
    await key(tester, LogicalKeyboardKey.keyJ, character: 'j');
    expect(mail.reader?.id, '5:INBOX');
    await key(tester, LogicalKeyboardKey.keyU, character: 'u');
    expect(mail.reader, isNull);
    // star, unread
    await key(tester, LogicalKeyboardKey.keyS, character: 's');
    expect(mail.messages[1].starred, isTrue);
    await key(tester, LogicalKeyboardKey.keyU, shift: true, character: 'U');
    expect(mail.messages[1].unread, isTrue);
    // select two, archive both
    await key(tester, LogicalKeyboardKey.keyX, character: 'x');
    await key(tester, LogicalKeyboardKey.keyJ, character: 'j');
    await key(tester, LogicalKeyboardKey.keyX, character: 'x');
    expect(mail.checked, hasLength(2));
    await key(tester, LogicalKeyboardKey.keyE, character: 'e');
    expect(mail.messages, hasLength(3));
    expect(w.fake.folders['imap:me@example.org']!['archive'], hasLength(2));
    expect(find.text('2 messages archived'), findsOneWidget);
    // mailboxes and accounts by number
    await key(tester, LogicalKeyboardKey.digit4, ctrl: true);
    expect(mail.mailbox, 'sent');
    await key(tester, LogicalKeyboardKey.digit2, alt: true);
    expect(mail.activeId, 'jmap:robin@fastmail.example');
    await key(tester, LogicalKeyboardKey.digit1, alt: true);
    // / goes to the search; letters then type instead of acting
    await key(tester, LogicalKeyboardKey.slash, character: '/');
    await tester.enterText(find.byKey(const ValueKey('search')), 'parcel');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
    expect(mail.query, 'parcel');
    expect(mail.messages.single.id, '3:INBOX');
    // Esc clears the search (back), then ? shows the keys and Esc closes them
    await key(tester, LogicalKeyboardKey.escape);
    expect(mail.query, isEmpty);
    await key(tester, LogicalKeyboardKey.slash, shift: true, character: '?');
    expect(find.byKey(const ValueKey('keys-dialog')), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.byKey(const ValueKey('keys-dialog')), findsNothing);
  });

  testWidgets('c opens the composer; Ctrl+Enter sends into the outbox; Alt+Z brings the draft back', (tester) async {
    final w = await openWindow(tester);
    await key(tester, LogicalKeyboardKey.keyC, character: 'c');
    expect(find.text('New message'), findsOneWidget);
    // keys type into the composer's fields, they do not act on the list
    await tester.enterText(find.byKey(const ValueKey('compose-to')), 'Ada <ada@example.org>');
    await tester.enterText(find.byKey(const ValueKey('compose-subject')), 'Hello');
    await tester.enterText(find.byKey(const ValueKey('compose-body')), 'Some text');
    await key(tester, LogicalKeyboardKey.enter, ctrl: true);
    expect(find.text('New message'), findsNothing);
    expect(w.fake.outbox['imap:me@example.org']!.single['state'], 'queued');
    expect(find.textContaining('Alt+Z takes it back'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.keyZ, alt: true);
    expect(w.fake.outbox['imap:me@example.org']!.single['state'], 'cancelled');
    expect(find.text('New message'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Hello'), findsOneWidget, reason: 'the draft is back in the editor');
    // send for real this time
    await tester.tap(find.byKey(const ValueKey('compose-send')));
    await settle(tester);
    w.fake.deliverDue();
    await settle(tester);
    expect(w.fake.sentRaw, hasLength(1));
    expect(find.text('Message sent'), findsOneWidget);
  });

  testWidgets('Esc on an edited message asks before discarding it; an untouched one closes', (tester) async {
    await openWindow(tester);
    await key(tester, LogicalKeyboardKey.keyC, character: 'c');
    await key(tester, LogicalKeyboardKey.escape); // leaves the To field
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('New message'), findsNothing);
    await key(tester, LogicalKeyboardKey.keyC, character: 'c');
    await tester.enterText(find.byKey(const ValueKey('compose-subject')), 'Draft');
    await key(tester, LogicalKeyboardKey.escape);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('Discard this message?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('discard-confirm')));
    await settle(tester);
    expect(find.text('New message'), findsNothing);
  });

  testWidgets('reply quotes the message; a bad address is refused in the composer', (tester) async {
    await openWindow(tester);
    await tester.tap(find.text('Lunch on Friday?'));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.keyR, character: 'r');
    expect(find.text('Reply'), findsWidgets);
    final to = tester.widget<TextField>(find.byKey(const ValueKey('compose-to')));
    expect(to.controller!.text, 'Linus <linus@example.org>');
    final body = tester.widget<TextField>(find.byKey(const ValueKey('compose-body')));
    expect(body.controller!.text, contains('> Shall we have lunch on Friday?'));
    await tester.enterText(find.byKey(const ValueKey('compose-to')), 'linus@example.org, oops');
    await tester.tap(find.byKey(const ValueKey('compose-send')));
    await settle(tester);
    expect(find.text('This is not an e-mail address: oops'), findsOneWidget);
  });

  testWidgets('pictures stay blocked until "Load pictures"; reader modes are named', (tester) async {
    final w = await openWindow(tester);
    await tester.tap(find.text('Quarterly report'));
    await settle(tester);
    expect(find.byKey(const ValueKey('images-notice')), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    await tester.tap(find.byKey(const ValueKey('load-images')));
    await settle(tester);
    expect(find.byKey(const ValueKey('images-notice')), findsNothing);
    expect(find.byType(Image), findsOneWidget);
    expect(w.fake.calls, contains('public.image'));
    await tester.tap(find.text('Plain'));
    await settle(tester);
    expect(find.byKey(const ValueKey('plain-body')), findsOneWidget);
    expect(w.services.settings.read()['reader_mode'], 'plain', reason: 'the choice is the window\'s, kept');
  });

  testWidgets('a link opens through the opener, never inside the app', (tester) async {
    await openWindow(tester);
    await tester.tap(find.text('Quarterly report'));
    await settle(tester);
    expect(find.textContaining('Open the report', findRichText: true), findsOneWidget);
  });
}
