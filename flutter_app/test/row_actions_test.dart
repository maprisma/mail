import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_mail/composer.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'helpers.dart';

/// The row actions omamail has (MessageRow, MessageMenu): Ctrl/Shift+click selection, hover
/// buttons, middle click, the right-click menu, plus the bulk bar of the checked rows.
void main() {
  Finder row(String id) => find.byKey(ValueKey('row-$id'));

  Future<void> click(WidgetTester tester, Finder target, {bool ctrl = false, bool shift = false}) async {
    if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(target);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
  }

  Future<void> rightClick(WidgetTester tester, Finder target) async {
    await tester.tap(target, buttons: kSecondaryMouseButton);
    await settle(tester);
  }

  testWidgets('Ctrl+click checks one row, Shift+click a range; the bulk bar acts on them', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    final ids = [for (final m in mail.messages) m.id];
    await click(tester, row(ids[0]), ctrl: true);
    expect(mail.checked, {ids[0]});
    expect(mail.reader, isNull, reason: 'a Ctrl+click never opens');
    expect(find.byKey(const ValueKey('bulk-bar')), findsOneWidget);
    await click(tester, row(ids[2]), shift: true);
    expect(mail.checked, {ids[0], ids[1], ids[2]});
    expect(find.text('3 selected'), findsWidgets);
    // Shift+click on a checked row clears the range.
    await click(tester, row(ids[1]), shift: true);
    expect(mail.checked, {ids[0]});
    await click(tester, row(ids[1]), shift: true);
    expect(mail.checked, {ids[0], ids[1]});
    await tester.tap(find.byKey(const ValueKey('bulk-trash')));
    await settle(tester);
    expect(mail.messages.map((m) => m.id), isNot(contains(ids[0])));
    expect(mail.messages.map((m) => m.id), isNot(contains(ids[1])));
    expect(find.text('2 messages moved to the trash'), findsOneWidget);
    expect(find.byKey(const ValueKey('bulk-bar')), findsNothing);
    // The tick box of the bar takes all, then none; ✕ clears.
    await click(tester, row(mail.messages.first.id), ctrl: true);
    await tester.tap(find.byKey(const ValueKey('bulk-all')));
    await settle(tester);
    expect(mail.checked, hasLength(mail.messages.length));
    await tester.tap(find.byKey(const ValueKey('bulk-clear')));
    await settle(tester);
    expect(mail.checked, isEmpty);
  });

  testWidgets('right click on an unchecked row: its own menu, acting on that row alone', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    final ids = [for (final m in mail.messages) m.id];
    await click(tester, row(ids[0]), ctrl: true);
    await rightClick(tester, row(ids[2]));
    expect(find.byKey(const ValueKey('menu-reply')), findsOneWidget);
    expect(find.byKey(const ValueKey('menu-forward')), findsOneWidget);
    expect(find.byKey(const ValueKey('menu-count')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('menu-archive')));
    await settle(tester);
    expect(mail.messages.map((m) => m.id), isNot(contains(ids[2])));
    expect(mail.messages.map((m) => m.id), contains(ids[0]));
    expect(mail.checked, {ids[0]}, reason: 'the other ticks stay');
  });

  testWidgets('right click on a checked row: the menu of the selection', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    final ids = [for (final m in mail.messages) m.id];
    await click(tester, row(ids[0]), ctrl: true);
    await click(tester, row(ids[1]), ctrl: true);
    await rightClick(tester, row(ids[1]));
    expect(find.byKey(const ValueKey('menu-count')), findsOneWidget);
    expect(find.byKey(const ValueKey('menu-reply')), findsNothing);
    final star = find.byKey(const ValueKey('menu-star'));
    expect(star, findsOneWidget);
    await tester.tap(star);
    await settle(tester);
    expect(mail.messages.where((m) => ids.take(2).contains(m.id)).every((m) => m.starred), isTrue);
    expect(mail.messages.where((m) => m.id == ids[3]).single.starred, isFalse, reason: 'unchecked rows stay as they were');
  });

  testWidgets('menu Reply opens that message and the composer', (tester) async {
    final w = await openWindow(tester);
    final ids = [for (final m in w.mail.messages) m.id];
    await rightClick(tester, row(ids[1]));
    await tester.tap(find.byKey(const ValueKey('menu-reply')));
    await settle(tester);
    expect(w.mail.reader?.id, ids[1]);
    expect(find.byType(Composer), findsOneWidget);
  });

  testWidgets('hover shows archive and trash; a middle click archives', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    final ids = [for (final m in mail.messages) m.id];
    expect(find.byKey(const ValueKey('row-archive')), findsNothing);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(row(ids[0])));
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(find.descendant(of: row(ids[0]), matching: find.byKey(const ValueKey('row-archive'))), findsOneWidget);
    expect(find.descendant(of: row(ids[0]), matching: find.byType(Checkbox)), findsOneWidget, reason: 'the tick box shows on hover');
    await tester.tap(find.descendant(of: row(ids[0]), matching: find.byKey(const ValueKey('row-trash'))));
    await settle(tester);
    expect(mail.messages.map((m) => m.id), isNot(contains(ids[0])));
    await tester.tap(row(ids[1]), buttons: kMiddleMouseButton);
    await settle(tester);
    expect(mail.messages.map((m) => m.id), isNot(contains(ids[1])));
    expect(w.fake.folders['imap:me@example.org']!['archive'], hasLength(1));
  });

  testWidgets('Shift+F10 and the Menu key open the cursor row\'s menu; Esc closes it', (tester) async {
    await openWindow(tester);
    await key(tester, LogicalKeyboardKey.f10, shift: true);
    expect(find.byKey(const ValueKey('menu-open')), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.byKey(const ValueKey('menu-open')), findsNothing);
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.byKey(const ValueKey('menu-open')), findsOneWidget);
  });

  testWidgets('Shift on a row\'s tick box checks the range too', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    final ids = [for (final m in mail.messages) m.id];
    await click(tester, row(ids[0]), ctrl: true);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(find.descendant(of: row(ids[2]), matching: find.byType(Checkbox)));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await settle(tester);
    expect(mail.checked, {ids[0], ids[1], ids[2]});
  });

  testWidgets('a middle press dragged away archives nothing; a full middle click does', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    final ids = [for (final m in mail.messages) m.id];
    final g = await tester.startGesture(tester.getCenter(row(ids[0])), kind: PointerDeviceKind.mouse, buttons: kMiddleMouseButton);
    await g.moveBy(const Offset(0, 200));
    await g.up();
    await settle(tester);
    expect(mail.messages.map((m) => m.id), contains(ids[0]));
    await tester.tap(row(ids[0]), buttons: kMiddleMouseButton);
    await settle(tester);
    expect(mail.messages.map((m) => m.id), isNot(contains(ids[0])));
  });

  testWidgets('Move to…: a new view (here a search) while the picker is open moves nothing', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    final ids = [for (final m in mail.messages) m.id];
    await rightClick(tester, row(ids[1]));
    await tester.tap(find.byKey(const ValueKey('menu-move')));
    await settle(tester);
    expect(find.byKey(const ValueKey('move-dialog')), findsOneWidget);
    await tester.runAsync(() => mail.search('parcel'));
    await settle(tester);
    expect(mail.canMove, isTrue, reason: 'still an IMAP inbox: only the view check stops it');
    await tester.tap(find.byKey(const ValueKey('move-Projects')));
    await settle(tester);
    expect(w.fake.folders['imap:me@example.org']!['Projects'], isNull);
    // Back in the same view, the move goes through.
    await tester.runAsync(() => mail.search(''));
    await settle(tester);
    await rightClick(tester, row(ids[1]));
    await tester.tap(find.byKey(const ValueKey('menu-move')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('move-Projects')));
    await settle(tester);
    expect(w.fake.folders['imap:me@example.org']!['Projects']!.single.id, ids[1]);
  });

  Future<void> drag(WidgetTester tester, Finder from, Finder to, {Future<void> Function()? midway}) async {
    final g = await tester.startGesture(tester.getCenter(from), kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(-30, 0));
    await tester.pump();
    await g.moveTo(tester.getCenter(to));
    await tester.pump();
    if (midway != null) await midway();
    await g.up();
    await settle(tester);
  }

  testWidgets('drag a row onto Trash; the checked rows onto Archive; onto Starred stars', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    final ids = [for (final m in mail.messages) m.id];
    await drag(tester, row(ids[0]), find.byKey(const ValueKey('mailbox-trash')));
    expect(mail.messages.map((m) => m.id), isNot(contains(ids[0])));
    expect(w.fake.folders['imap:me@example.org']!['trash']!.map((m) => m.id), contains(ids[0]));
    await click(tester, row(ids[1]), ctrl: true);
    await click(tester, row(ids[2]), ctrl: true);
    await drag(tester, row(ids[2]), find.byKey(const ValueKey('mailbox-archive')));
    expect(w.fake.folders['imap:me@example.org']!['archive']!.map((m) => m.id).toSet(), {ids[1], ids[2]});
    await drag(tester, row(ids[4]), find.byKey(const ValueKey('mailbox-starred')));
    expect(mail.messages.firstWhere((m) => m.id == ids[4]).starred, isTrue);
    expect(mail.messages.map((m) => m.id), contains(ids[4]), reason: 'a star keeps it in the inbox');
  });

  testWidgets('a drop on Sent or after a new view does nothing; the chip names the count', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    final ids = [for (final m in mail.messages) m.id];
    await drag(tester, row(ids[0]), find.byKey(const ValueKey('mailbox-sent')));
    expect(mail.messages.map((m) => m.id), contains(ids[0]));
    await click(tester, row(ids[0]), ctrl: true);
    await click(tester, row(ids[1]), ctrl: true);
    await drag(tester, row(ids[0]), find.byKey(const ValueKey('mailbox-trash')), midway: () async {
      expect(find.text('2 messages'), findsOneWidget);
      await tester.runAsync(() => mail.search('parcel'));
      await tester.pump();
    });
    expect(w.fake.folders['imap:me@example.org']!['trash'] ?? const [], isEmpty);
  });

  testWidgets('a press on the tick box or a row button never drags; messages gone meanwhile are not sent again', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    final ids = [for (final m in mail.messages) m.id];
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    final star = find.descendant(of: row(ids[1]), matching: find.byKey(const ValueKey('row-star')));
    await mouse.addPointer(location: tester.getCenter(row(ids[1])));
    addTearDown(mouse.removePointer);
    await tester.pump();
    await mouse.moveTo(tester.getCenter(star));
    await tester.pump();
    await mouse.down(tester.getCenter(star));
    await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('mailbox-trash'))));
    await tester.pump();
    expect(find.byKey(const ValueKey('drag-chip')), findsNothing);
    await mouse.up();
    await settle(tester);
    expect(mail.messages.map((m) => m.id), contains(ids[1]));
    // Drag two checked rows; one is trashed by key midway; the drop archives only the other.
    await click(tester, row(ids[2]), ctrl: true);
    await click(tester, row(ids[3]), ctrl: true);
    await drag(tester, row(ids[3]), find.byKey(const ValueKey('mailbox-archive')), midway: () async {
      await tester.runAsync(() => mail.act(MailOperation.trash, ids: [ids[2]]));
      await tester.pump();
    });
    final archive = w.fake.folders['imap:me@example.org']!['archive']!.map((m) => m.id).toList();
    expect(archive, [ids[3]]);
    expect(w.fake.folders['imap:me@example.org']!['trash']!.map((m) => m.id), [ids[2]]);
  });

  testWidgets('Undo: the snackbar\'s button or z brings messages back; nothing reaches the server', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    mail.actionDelay = const Duration(seconds: 5);
    final ids = [for (final m in mail.messages) m.id];
    await key(tester, LogicalKeyboardKey.keyD, character: 'd');
    expect(mail.messages.map((m) => m.id), isNot(contains(ids[0])));
    expect(find.text('Moved to the trash'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('undo-action')));
    await settle(tester);
    expect(mail.messages.map((m) => m.id), ids);
    expect(find.text('Undone'), findsOneWidget);
    // drag two onto Archive, then z
    await click(tester, row(ids[1]), ctrl: true);
    await click(tester, row(ids[2]), ctrl: true);
    await drag(tester, row(ids[2]), find.byKey(const ValueKey('mailbox-archive')));
    expect(mail.messages, hasLength(3));
    await key(tester, LogicalKeyboardKey.keyZ, character: 'z');
    expect(mail.messages.map((m) => m.id), ids);
    expect(find.text('Undone: 2 messages are back'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(w.fake.folders['imap:me@example.org']!['trash'] ?? const [], isEmpty);
    expect(w.fake.folders['imap:me@example.org']!['archive'] ?? const [], isEmpty);
  });

  testWidgets('the Undo button goes once the action has reached the server', (tester) async {
    final w = await openWindow(tester);
    w.mail.actionDelay = const Duration(seconds: 2);
    await key(tester, LogicalKeyboardKey.keyE, character: 'e');
    expect(find.byKey(const ValueKey('undo-action')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 2100));
    await settle(tester);
    expect(w.fake.folders['imap:me@example.org']!['archive'], hasLength(1));
    expect(find.byKey(const ValueKey('undo-action')), findsNothing);
  });

  testWidgets('list header select-all button checks every loaded message', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    expect(mail.checked, isEmpty);
    await tester.tap(find.byKey(const ValueKey('list-select-all')));
    await settle(tester);
    expect(mail.checked, hasLength(mail.messages.length));
    expect(find.byKey(const ValueKey('bulk-bar')), findsOneWidget);
  });

  testWidgets('Trash: permanent delete via hover, bulk select-all, context menu, and reader with confirmation', (tester) async {
    final w = await openWindow(tester);
    final mail = w.mail;
    final ids = [for (final m in mail.messages) m.id];
    await tester.runAsync(() => mail.act(MailOperation.trash, ids: ids.take(4).toList()));
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('mailbox-trash')));
    await settle(tester);
    expect(mail.messages, hasLength(4));

    // Hover a row in Trash: shows row-delete-forever instead of row-trash; cancel leaves it intact.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(row(ids[0])));
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(find.descendant(of: row(ids[0]), matching: find.byKey(const ValueKey('row-trash'))), findsNothing);
    final rowDelete = find.descendant(of: row(ids[0]), matching: find.byKey(const ValueKey('row-delete-forever')));
    expect(rowDelete, findsOneWidget);
    await tester.tap(rowDelete);
    await settle(tester);
    expect(find.byKey(const ValueKey('delete-permanently-dialog')), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(mail.messages, hasLength(4));

    // Confirm single permanent delete from hover button.
    await tester.tap(rowDelete);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('delete-permanently-confirm')));
    await settle(tester);
    expect(mail.messages.map((m) => m.id), isNot(contains(ids[0])));
    expect(w.fake.folders['imap:me@example.org']!['trash']!.map((m) => m.id), isNot(contains(ids[0])));

    // Open a message in Trash: reader toolbar shows delete-forever; confirm deletes it.
    await tester.tap(row(ids[1]));
    await settle(tester);
    expect(find.byKey(const ValueKey('reader-delete-forever')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('reader-delete-forever')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('delete-permanently-confirm')));
    await settle(tester);
    expect(mail.messages.map((m) => m.id), isNot(contains(ids[1])));

    // Right-click menu on remaining Trash row shows menu-delete-forever.
    await rightClick(tester, row(ids[2]));
    expect(find.byKey(const ValueKey('menu-delete-forever')), findsOneWidget);
    await tester.tapAt(Offset.zero);
    await settle(tester);

    // Select all remaining messages with the header button and permanently delete them all.
    await tester.tap(find.byKey(const ValueKey('list-select-all')));
    await settle(tester);
    expect(mail.checked, hasLength(2));
    await tester.tap(find.byKey(const ValueKey('bulk-delete-forever')));
    await settle(tester);
    expect(find.byKey(const ValueKey('delete-permanently-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('delete-permanently-confirm')));
    await settle(tester);
    expect(mail.messages, isEmpty);
    expect(w.fake.folders['imap:me@example.org']!['trash'], isEmpty);
  });
}
