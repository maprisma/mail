import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_mail/app.dart';
import 'package:maprisma_mail/skin.dart';
import 'package:maprisma_mail/theme.dart';
import 'package:maprisma_ui/window_style.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'helpers.dart';

void main() {
  // The skins themselves (ids, colours, recipes) are tested in maprisma-kit; here only the
  // app's wrapper: the kit's classic recipe with the app's corner radius.
  group('App Skins wrapper', () {
    const colors = {'background': '#202020', 'foreground': '#eeeeee', 'accent': '#3584e4'};

    test('applySkinToTheme is the kit applySkin with the app corners', () {
      final base = appTheme(Brightness.dark, colors, 10);
      expect(identical(applySkinToTheme(base, 'native'), base), isTrue);
      expect(identical(applySkinToTheme(base, null), base), isTrue);
      for (final id in appSkins.skip(1)) {
        expect(applySkinToTheme(base, id) == applySkin(base, id, radius: 10), isTrue, reason: id);
        expect(applySkinToTheme(base, id, radius: 4) == applySkin(base, id, radius: 4), isTrue, reason: id);
      }
      final card = applySkinToTheme(base, 'zen').cardTheme.shape! as RoundedRectangleBorder;
      expect(card.borderRadius, BorderRadius.circular(10));
      final plain = ThemeData();
      expect((applySkinToTheme(plain, 'zen').cardTheme.shape! as RoundedRectangleBorder).borderRadius, BorderRadius.circular(12));
      expect(applySkinToTheme(base, 'disco').extension<AppSkin>()!.skin, 'disco');
    });

    test('appTheme takes the skin colours over the desktop palette', () {
      for (final id in appSkins.skip(1)) {
        final style = skinStyle(id)!;
        final theme = appTheme(Brightness.light, colors, 10, skin: id);
        expect(theme.colorScheme.primary, style.accent, reason: id);
        // Parts the skin itself leaves alone come from the merged palette, not the desktop's.
        expect(theme.cardColor, style.windowBg, reason: id);
      }
      expect(appTheme(Brightness.light, colors, 10, skin: 'native').colorScheme.primary, const Color(0xff3584e4));
    });

    test('skin labels go through the app catalog', () {
      configureLanguage('de');
      addTearDown(() => configureLanguage('en'));
      expect(skinLabel('native', tr), 'Nativ');
      expect(skinLabel('zen', tr), 'Zen');
    });
  });

  test('applySkinToTheme keeps native untouched and composes cleanly with withWindowAlpha', () {
    final base = appTheme(Brightness.light, const {'background': '#f5f5f5', 'foreground': '#111111', 'accent': '#3584e4'}, 12);
    expect(identical(applySkinToTheme(base, 'native'), base), isTrue);

    final skinned = applySkinToTheme(base, 'synthwave', radius: 10);
    expect(skinned.brightness, Brightness.dark);
    expect(skinned.colorScheme.primary, const Color(0xffff2e93));
    expect(skinned.scaffoldBackgroundColor, const Color(0xff130924));
    expect(skinned.colorScheme.onSurface, const Color(0xfff4eaff));
    final shape = skinned.cardTheme.shape! as RoundedRectangleBorder;
    expect(shape.side.width, 1.5);
    expect(shape.side.color.toARGB32(), const Color(0xff00e5ff).withValues(alpha: 0.48).toARGB32());

    final glassy = withWindowAlpha(skinned, glassyAlpha);
    expect(glassy.scaffoldBackgroundColor.a, closeTo(glassyAlpha, 0.01));
    expect(glassy.cardTheme.color!.a, closeTo((1 + glassyAlpha) / 2, 0.01));
    expect(glassy.dialogTheme.backgroundColor!.a, closeTo(1.0, 0.01));
    expect((glassy.cardTheme.shape! as RoundedRectangleBorder).side.width, 1.5);
  });

  test('SettingsStore defaults to follow, persists non-follow skin, and omits skin key when saving follow', () {
    final dir = Directory.systemTemp.createTempSync('mail-skin-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/settings.json');
    final store = SettingsStore(file.path);

    expect(store.read()[skinKey], 'follow');
    store.set(skinKey, 'disco');
    expect(store.read()[skinKey], 'disco');
    expect((jsonDecode(file.readAsStringSync()) as Map)[skinKey], 'disco');

    store.set(skinKey, 'native');
    expect(store.read()[skinKey], 'native');
    expect((jsonDecode(file.readAsStringSync()) as Map)[skinKey], 'native');

    store.set(skinKey, 'follow');
    expect(store.read()[skinKey], 'follow');
    expect((jsonDecode(file.readAsStringSync()) as Map).containsKey(skinKey), isFalse);

    file.writeAsStringSync('{"skin": "invalid"}');
    expect(store.read()[skinKey], 'native');
    expect(() => store.set(skinKey, 'invalid'), throwsArgumentError);

    expect(normalizeAppSkin(null), followSkin);
    expect(resolveAppSkin(null, globalSkin: 'cozy'), 'cozy');
    expect(resolveAppSkin('follow', globalSkin: 'synthwave'), 'synthwave');
    expect(resolveAppSkin('native', globalSkin: 'cozy'), 'native');
  });

  testWidgets('Settings page changes skin live and persists it', (tester) async {
    final w = await openWindow(tester);
    addTearDown(() => w.mail.dispose());

    tester.state<MailAppState>(find.byType(MailApp)).openWords(const ['--page', 'settings']);
    await settle(tester);

    final skinControl = find.byKey(const ValueKey('settings-skin'));
    expect(skinControl, findsOneWidget);
    expect(find.text('App skin'), findsOneWidget);

    await tester.tap(find.descendant(of: skinControl, matching: find.byType(DropdownButton<String>)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Synthwave').last);
    await tester.pumpAndSettle();

    expect(w.services.settings.read()[skinKey], 'synthwave');
    final theme = Theme.of(tester.element(find.byKey(const ValueKey('settings-skin'))));
    expect(theme.colorScheme.primary, const Color(0xffff2e93));
    expect(theme.scaffoldBackgroundColor, const Color(0xff130924));
  });
}
