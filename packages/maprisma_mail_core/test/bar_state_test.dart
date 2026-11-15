// The window's state for the bar icon ($XDG_RUNTIME_DIR/maprisma-mail/state.json, read by
// bar/src/state.rs).
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_mail_core/testing.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('mail-bar-state'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('the process start time: field 22 of /proc/<pid>/stat, counted after the name', () {
    expect(parseStartTime('42 (a) b)) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 123456 9'), 123456);
    expect(parseStartTime('42 (x) S 1'), 0);
    expect(parseStartTime('nonsense'), 0);
    expect(processStartTime('/proc/self/stat'), greaterThan(0));
    expect(processStartTime('${dir.path}/missing'), 0);
    expect(BarStateFile(dir.path).processStart, processStartTime('/proc/self/stat'));
  });

  test('only an absolute XDG_RUNTIME_DIR gives a file', () {
    expect(BarStateFile.fromEnvironment({'XDG_RUNTIME_DIR': '/run/user/1000'})!.path, '/run/user/1000/maprisma-mail/state.json');
    expect(BarStateFile.fromEnvironment({'XDG_RUNTIME_DIR': 'run'}), isNull);
    expect(BarStateFile.fromEnvironment({}), isNull);
  });

  test('written when a value changes, in a private folder; cleared only when it is ours', () {
    final f = BarStateFile('${dir.path}/maprisma-mail', processId: 4242, processStart: 777);
    expect(f.write(unread: 3, accounts: 2, accountsOk: true), isTrue);
    expect(jsonDecode(File(f.path).readAsStringSync()), {'version': 1, 'pid': 4242, 'start': 777, 'unread': 3, 'accounts': 2, 'accounts_ok': true});
    expect(File(f.path).statSync().mode & 0x1ff, 0x180, reason: '0600');
    expect(Directory(f.folder).statSync().mode & 0x1ff, 0x1c0, reason: '0700');
    expect(f.write(unread: 3, accounts: 2, accountsOk: true), isFalse, reason: 'unchanged: not written again');
    expect(f.write(unread: 3, accounts: 2, accountsOk: false), isTrue);
    expect(jsonDecode(File(f.path).readAsStringSync())['accounts_ok'], isFalse);
    // another window's file is left alone
    final other = BarStateFile(f.folder, processId: 99);
    other.clear();
    expect(File(f.path).existsSync(), isTrue);
    f.clear();
    expect(File(f.path).existsSync(), isFalse);
  });

  test('a folder that is a link is never written to', () {
    Directory('${dir.path}/elsewhere').createSync();
    Link('${dir.path}/maprisma-mail').createSync('${dir.path}/elsewhere');
    final f = BarStateFile('${dir.path}/maprisma-mail', processId: 1);
    expect(f.write(unread: 1, accounts: 1, accountsOk: true), isFalse);
    expect(Directory('${dir.path}/elsewhere').listSync(), isEmpty);
  });

  test('the controller: accountsOk follows the checks; checkAccounts checks every account', () async {
    final fake = demoBackend();
    final c = MailController(api: MailApi(fake), notifications: fake.notifications);
    await c.start();
    expect(c.accountsOk, isTrue);
    fake.notify('mail.updated', {'accountId': 'imap:me@example.org', 'estimate': 0, 'checkedAt': 5, 'error': 'mail_auth_failed'});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c.accountsOk, isFalse);
    fake.notify('mail.updated', {'accountId': 'imap:me@example.org', 'estimate': 2, 'checkedAt': 6, 'error': ''});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c.accountsOk, isTrue);
    fake.callParams.clear();
    fake.calls.clear();
    await c.checkAccounts();
    final checked = [for (var i = 0; i < fake.calls.length; i++) if (fake.calls[i] == 'mail.check') fake.callParams[i]['accountId']];
    expect(checked, ['imap:me@example.org', 'jmap:robin@fastmail.example']);
    c.dispose();
  });
}
