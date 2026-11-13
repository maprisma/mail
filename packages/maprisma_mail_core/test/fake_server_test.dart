// The local IMAP/SMTP fixture the end-to-end tests use must itself be right: its own tests
// (tests/test_fake_mail_server.py — IDLE through quiet periods, concurrent SMTP deliveries).
import 'dart:io';

import 'package:test/test.dart';

void main() {
  final script = File('${Directory.current.path}/../../tests/test_fake_mail_server.py').absolute.path;
  final python = Process.runSync('sh', ['-c', 'command -v python3 && command -v openssl']).exitCode == 0;
  test('the fake mail server: IDLE stays usable when quiet; SMTP numbers stay paired', () {
    final run = Process.runSync('python3', ['-I', script]);
    expect(run.exitCode, 0, reason: '${run.stdout}${run.stderr}');
  }, skip: python ? false : 'needs python3 and openssl', timeout: const Timeout(Duration(minutes: 1)));
}
