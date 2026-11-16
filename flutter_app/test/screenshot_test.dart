// Offscreen pictures of the window for the look check (MAPRISMA_SHOTS=<folder>), on the
// in-memory backend with a fake account; without MAPRISMA_SHOTS they only check the states draw.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';

import 'helpers.dart';
import 'page_shots.dart';

void main() {
  setUpAll(loadShotFonts);

  for (final (name, look) in [('dark', darkLook), ('light', lightLook)]) {
    testWidgets('shots: inbox, reader with conversation, pictures, composer ($name)', (tester) async {
      final w = await openWindow(tester, look: look);
      await saveShot(tester, '$name-1-inbox');
      await tester.tap(find.text('Re: Lunch on Friday?'));
      await settle(tester);
      await saveShot(tester, '$name-2-reader-conversation');
      await tester.tap(find.text('Quarterly report'));
      await settle(tester);
      await saveShot(tester, '$name-3-reader-pictures-blocked');
      await key(tester, LogicalKeyboardKey.keyR, character: 'r');
      await saveShot(tester, '$name-4-composer-reply');
      expect(w.mail.reader, isNotNull);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (name, look) in [('dark', darkLook), ('light', lightLook)]) {
    testWidgets('shots: hovered row, row menu, bulk bar and its menu ($name)', (tester) async {
      final w = await openWindow(tester, look: look);
      final ids = [for (final m in w.mail.messages) m.id];
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(find.byKey(ValueKey('row-${ids[1]}'))));
      addTearDown(mouse.removePointer);
      await tester.pump();
      await saveShot(tester, '$name-8-row-hover');
      await tester.tap(find.byKey(ValueKey('row-${ids[1]}')), buttons: kSecondaryMouseButton);
      await settle(tester);
      await saveShot(tester, '$name-9-row-menu');
      await key(tester, LogicalKeyboardKey.escape);
      w.mail.toggleCheck(ids[0]);
      w.mail.checkRange(ids[2]);
      await settle(tester);
      await saveShot(tester, '$name-10-bulk-bar');
      await tester.tap(find.byKey(const ValueKey('bulk-more')));
      await settle(tester);
      await saveShot(tester, '$name-11-bulk-menu');
      await key(tester, LogicalKeyboardKey.escape);
      final g = await tester.startGesture(tester.getCenter(find.byKey(ValueKey('row-${ids[0]}'))), kind: PointerDeviceKind.mouse);
      await g.moveBy(const Offset(-30, 0));
      await tester.pump();
      await g.moveTo(tester.getCenter(find.byKey(const ValueKey('mailbox-trash'))));
      await tester.pump();
      await saveShot(tester, '$name-12-drag-to-trash');
      await g.cancel();
      await settle(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('shots: medium, compact, settings, setup, keys, German', (tester) async {
    await openWindow(tester, size: const Size(960, 700));
    await tester.tap(find.text('Quarterly report'));
    await settle(tester);
    await saveShot(tester, 'dark-5-medium-rail');
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('shots: compact list and reader', (tester) async {
    await openWindow(tester, size: const Size(560, 820));
    await saveShot(tester, 'dark-6-compact-list');
    await tester.tap(find.text('Quarterly report'));
    await settle(tester);
    await saveShot(tester, 'dark-7-compact-reader');
  });

  testWidgets('shots: settings, keys, setup (first run), German', (tester) async {
    final w = await openWindow(tester);
    await key(tester, LogicalKeyboardKey.comma, ctrl: true);
    await saveShot(tester, 'dark-8-settings');
    await key(tester, LogicalKeyboardKey.escape);
    await key(tester, LogicalKeyboardKey.slash, shift: true, character: '?');
    await saveShot(tester, 'dark-9-keys');
    await key(tester, LogicalKeyboardKey.escape);
    w.services.settings.set('language', 'de');
    configureLanguage('de');
    await tester.tap(find.byKey(const ValueKey('mailbox-sent')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('mailbox-inbox')));
    await settle(tester);
    await saveShot(tester, 'dark-10-german');
    configureLanguage('en');
  });

  testWidgets('shots: first run setup', (tester) async {
    await openWindow(tester, backend: FakeMailBackend());
    await tester.enterText(find.byKey(const ValueKey('setup-email')), 'robin@gmail.com');
    await settle(tester);
    await saveShot(tester, 'dark-11-setup-gmail');
    await tester.tap(find.byKey(const ValueKey('preset-imap')));
    await settle(tester);
    await saveShot(tester, 'light-12-setup-imap');
  });

  testWidgets('shots: Google and Microsoft sign-in', (tester) async {
    final fake = FakeMailBackend()
      ..googlePendingPolls = 100000
      ..microsoftPendingPolls = 100000;
    await openWindow(tester, backend: fake, size: const Size(1100, 1500));
    await tester.tap(find.byKey(const ValueKey('preset-google')));
    await settle(tester);
    await saveShot(tester, 'dark-13-setup-google');
    await tester.tap(find.byKey(const ValueKey('preset-microsoft')));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('setup-email')), 'robin@outlook.com');
    await tester.enterText(find.byKey(const ValueKey('setup-ms-client')), '0a1b2c3d-1111-2222-3333-444455556666');
    await tester.tap(find.byKey(const ValueKey('setup-add')));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.byKey(const ValueKey('setup-device-code')), findsOneWidget);
    await saveShot(tester, 'dark-14-setup-microsoft-code');
    await tester.tap(find.byKey(const ValueKey('setup-cancel-signin')));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  });
}
