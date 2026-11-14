import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'helpers.dart';

void main() {
  tearDown(() => configureLanguage('en'));

  test('every tr()/trf() text of the app and the core is in all 7 catalogs', () {
    final keys = <String>{};
    // window_style.dart is the family's shared copy: its App windows choices are shown only in
    // Maprisma Settings and Maprisma Theme, so their texts are not in Mail's catalogs.
    final pattern = RegExp(r"""\btrf?\(\s*'((?:[^'\\]|\\.)*)'""");
    for (final dir in ['lib', '../packages/maprisma_mail_core/lib']) {
      for (final f in Directory(dir).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart') && !f.path.endsWith('translations_generated.dart') && !f.path.endsWith('window_style.dart'))) {
        for (final m in pattern.allMatches(f.readAsStringSync())) {
          keys.add(m[1]!.replaceAll(r"\'", "'").replaceAll(r'\$', r'$'));
        }
      }
    }
    expect(keys.length, greaterThan(150));
    for (final code in languageNames.keys.where((c) => c != 'en')) {
      final missing = [for (final k in keys) if (!catalogFor(code).containsKey(k)) k];
      expect(missing, isEmpty, reason: code);
    }
  });

  testWidgets('every language draws the window with its Material localization', (tester) async {
    for (final code in languageNames.keys) {
      final w = await openWindow(tester, settings: {'language': code});
      final context = tester.element(find.byKey(const ValueKey('sidebar')));
      expect(Localizations.localeOf(context).languageCode, code);
      expect(find.text(tr('Inbox')), findsWidgets);
      expect(tester.takeException(), isNull);
      w.mail.dispose();
    }
  });
}
