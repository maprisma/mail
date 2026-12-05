// maprisma-kit v0.3.5: Copilot is asked with file reads and its built-in MCP servers denied, also
// when an older installed helpers.json (version 6 or below, without those flags) is present.
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/ai.dart' as kit;
import 'package:maprisma_mail_core/src/ai/ask_ai.dart' show helpers;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  final savedCatalog = kit.systemHelpersCatalog;
  late Directory t;

  setUp(() => t = Directory.systemTemp.createTempSync('mail-kit035-'));
  tearDown(() {
    kit.systemHelpersCatalog = savedCatalog;
    if (t.existsSync()) t.deleteSync(recursive: true);
  });

  List<String> copilotArgv() => helpers.firstWhere((h) => h.id == 'copilot').argv;

  test('the built-in catalog asks Copilot without file reads or built-in MCP servers', () {
    kit.systemHelpersCatalog = p.join(t.path, 'missing.json');
    expect(kit.shippedHelpersCatalog.version, greaterThanOrEqualTo(7));
    expect(copilotArgv(), containsAll(['--deny-tool=read', '--disable-builtin-mcps', '--deny-tool=shell']));
    expect(jsonDecode(File('data/helpers.json').readAsStringSync())['version'], kit.shippedHelpersCatalog.version);
  });

  test('an older installed catalog (version 6) does not bring back the old Copilot argv', () {
    final old = File(p.join(t.path, 'helpers.json'))
      ..writeAsStringSync(
        jsonEncode({
          'version': 6,
          'helpers': [
            {
              'id': 'copilot',
              'name': 'GitHub Copilot',
              'command': 'copilot',
              'ask': {
                'argv': ['copilot', '-s', '--no-ask-user', '--deny-tool=shell', '--deny-tool=write'],
                'stdin': true,
              },
            },
          ],
        }),
      );
    kit.systemHelpersCatalog = old.path;
    expect(copilotArgv(), containsAll(['--deny-tool=read', '--disable-builtin-mcps']));
  });
}
