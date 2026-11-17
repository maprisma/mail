import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_mail/composer.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';

import 'helpers.dart';

/// Attachments: open, save and Save as in the reader; attach, remove and forward in the composer.
void main() {
  FakeMailBackend withInvoice() {
    final fake = demoBackend();
    fake.folders['imap:me@example.org']!['inbox']!.insert(
        0, FakeMessage(id: '9:INBOX', subject: 'Invoice', fromName: 'Shop', fromEmail: 'shop@example.org', body: 'Attached.', files: {'invoice.pdf': utf8.encode('%PDF-1.7 bill')}));
    return fake;
  }

  testWidgets('a click opens an attachment, the arrow saves it, right-click offers Save as', (tester) async {
    final opened = <String>[];
    final w = await openWindow(tester, backend: withInvoice(), openExternal: (p) async => opened.add(p));
    await tester.tap(find.byKey(const ValueKey('row-9:INBOX')));
    await settle(tester);
    final chip = find.byKey(const ValueKey('attachment-invoice.pdf'));
    expect(chip, findsOneWidget);
    expect(find.text('13 B'), findsOneWidget);
    await tester.tap(chip);
    await settle(tester);
    expect(opened, hasLength(1));
    expect(utf8.decode(w.fake.stored[opened.single]!), '%PDF-1.7 bill');
    await tester.tap(find.byKey(const ValueKey('attachment-save-invoice.pdf')));
    await settle(tester);
    expect(w.fake.stored.keys, contains('/home/me/Downloads/invoice.pdf'));
    expect(find.text('Saved invoice.pdf to /home/me/Downloads'), findsOneWidget);
    await tester.tap(chip, buttons: kSecondaryMouseButton);
    await settle(tester);
    expect(find.byKey(const ValueKey('attachment-menu-save-as')), findsOneWidget);
    expect(find.byKey(const ValueKey('attachment-menu-open')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
  });

  testWidgets('a forward starts with the original attachments; × removes one; attached files are sent', (tester) async {
    final w = await openWindow(tester, backend: withInvoice());
    await tester.tap(find.byKey(const ValueKey('row-9:INBOX')));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.keyF, character: 'f');
    expect(find.byKey(const ValueKey('draft-attachment-0')), findsOneWidget);
    expect(find.text('invoice.pdf'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('draft-attachment-remove-0')));
    await settle(tester);
    expect(find.byKey(const ValueKey('draft-attachment-0')), findsNothing);
    w.fake.localFiles['/home/me/notes.txt'] = utf8.encode('notes');
    final state = tester.state<ComposerState>(find.byType(Composer));
    await tester.runAsync(() => state.attachPaths(['/home/me/notes.txt']));
    await settle(tester);
    expect(find.text('notes.txt'), findsOneWidget);
    expect(find.byKey(const ValueKey('compose-attach')), findsOneWidget);
    state.session.attaching = true;
    state.session.changed();
    await tester.pump();
    // The paperclip's spinner turns: pump, never settle.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    expect(find.text('Wait until the files are attached.'), findsOneWidget);
    expect(w.fake.lastComposed, isEmpty, reason: 'nothing sent while files are read in');
    state.session.attaching = false;
    state.session.changed();
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('compose-to')), 'ada@example.org');
    await key(tester, LogicalKeyboardKey.enter, ctrl: true);
    final sent = asList(w.fake.lastComposed['attachments']);
    expect([for (final a in sent) asMap(a)['filename']], ['notes.txt']);
  });
}
