import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_mail/app.dart';
import 'package:maprisma_mail/skin.dart';
import 'package:maprisma_mail/theme.dart';
import 'package:maprisma_mail/window_style.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'helpers.dart';

void main() {
  test('appSkins order and normalizeSkin', () {
    expect(appSkins, ['native', 'synthwave', 'cozy', 'terminal', 'disco', 'zen']);
    expect(normalizeSkin(null), 'native');
    expect(normalizeSkin(''), 'native');
    expect(normalizeSkin('unknown'), 'native');
    expect(normalizeSkin('  Synthwave '), 'synthwave');
    for (final s in appSkins) {
      expect(normalizeSkin(s), s);
    }
  });

  test('skinStyle returns exact palettes for all 5 non-native skins and null for native', () {
    expect(skinStyle('native'), isNull);
    expect(skinStyle(null), isNull);
    expect(skinStyle('bogus'), isNull);

    final synth = skinStyle('synthwave')!;
    expect(synth.accent, const Color(0xffff2e93));
    expect(synth.borderTint, const Color(0xff00e5ff));
    expect(synth.bgTint, const Color(0xff3a1259));
    expect(synth.windowBg, const Color(0xff130924));
    expect(synth.foreground, const Color(0xfff4eaff));
    expect(synth.borderWidth, 1.5);
    expect(synth.toDesktopColors()['accent'], '#ff2e93');
    expect(synth.toDesktopColors()['background'], '#130924');
    expect(synth.toDesktopColors()['foreground'], '#f4eaff');

    final cozy = skinStyle('cozy')!;
    expect(cozy.accent, const Color(0xfff09a36));
    expect(cozy.borderTint, const Color(0xffe0822a));
    expect(cozy.bgTint, const Color(0xff593012));
    expect(cozy.windowBg, const Color(0xff21150e));
    expect(cozy.foreground, const Color(0xfff5e8d6));
    expect(cozy.borderWidth, 1.25);

    final terminal = skinStyle('terminal')!;
    expect(terminal.accent, const Color(0xff2ce868));
    expect(terminal.borderTint, const Color(0xff22c55e));
    expect(terminal.bgTint, const Color(0xff0d381a));
    expect(terminal.windowBg, const Color(0xff09130b));
    expect(terminal.foreground, const Color(0xffd2fce0));
    expect(terminal.borderWidth, 1.25);

    final disco = skinStyle('disco')!;
    expect(disco.accent, const Color(0xffd946ef));
    expect(disco.borderTint, const Color(0xfffacc15));
    expect(disco.bgTint, const Color(0xff4c1666));
    expect(disco.windowBg, const Color(0xff1c0c2b));
    expect(disco.foreground, const Color(0xfff8ecff));
    expect(disco.borderWidth, 1.5);

    final zen = skinStyle('zen')!;
    expect(zen.accent, const Color(0xff52b798));
    expect(zen.borderTint, const Color(0xff64c2a4));
    expect(zen.bgTint, const Color(0xff1e3832));
    expect(zen.windowBg, const Color(0xff141d1c));
    expect(zen.foreground, const Color(0xffe2f0ec));
    expect(zen.borderWidth, 1.0);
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

  test('SettingsStore persists non-native skin and omits skin key when saving native', () {
    final dir = Directory.systemTemp.createTempSync('mail-skin-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/settings.json');
    final store = SettingsStore(file.path);

    expect(store.read()[skinKey], 'native');
    store.set(skinKey, 'disco');
    expect(store.read()[skinKey], 'disco');
    expect((jsonDecode(file.readAsStringSync()) as Map)[skinKey], 'disco');

    store.set(skinKey, 'native');
    expect(store.read()[skinKey], 'native');
    expect((jsonDecode(file.readAsStringSync()) as Map).containsKey(skinKey), isFalse);

    file.writeAsStringSync('{"skin": "invalid"}');
    expect(store.read()[skinKey], 'native');
    expect(() => store.set(skinKey, 'invalid'), throwsArgumentError);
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
