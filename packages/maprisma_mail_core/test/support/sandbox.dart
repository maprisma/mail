import 'dart:convert';
import 'dart:io';

/// A private session bus with its own gnome-keyring (a temporary keyring that only this test
/// sees) and the local fake IMAP/SMTP server: the real backend runs against these, never
/// against the user's keyring or mail. Null when the tools are missing (the test skips).
final class MailSandbox {
  MailSandbox._(this.root, this.env, this._dbusPid, this._server, this.imapPort, this.smtpPort);
  final Directory root;
  final Map<String, String> env;
  final int _dbusPid;
  final Process _server;
  final int imapPort, smtpPort;

  String get serverDir => '${root.path}/server';

  static bool get available => ['dbus-daemon', 'gnome-keyring-daemon', 'python3', 'openssl'].every((t) => Process.runSync('sh', ['-c', 'command -v $t']).exitCode == 0);

  static Future<MailSandbox> start() async {
    final root = Directory(Directory.systemTemp.createTempSync('mail-e2e-').resolveSymbolicLinksSync());
    final home = '${root.path}/home', run = '${root.path}/run';
    for (final d in [home, run, '$home/.local/share', '${root.path}/server']) {
      Directory(d).createSync(recursive: true);
    }
    Process.runSync('chmod', ['700', run]);
    final env = <String, String>{
      'PATH': '/usr/bin:/bin',
      'LANG': 'C.UTF-8',
      'HOME': home,
      'XDG_RUNTIME_DIR': run,
      'XDG_DATA_HOME': '$home/.local/share',
      'XDG_CONFIG_HOME': '$home/.config',
      'XDG_CACHE_HOME': '$home/.cache',
      'XDG_STATE_HOME': '$home/.local/state',
      'TMPDIR': run,
    };
    final bus = Process.runSync('dbus-daemon', ['--session', '--fork', '--print-address=1', '--print-pid=1'], environment: env, includeParentEnvironment: false);
    final lines = const LineSplitter().convert('${bus.stdout}');
    if (bus.exitCode != 0 || lines.length < 2) throw StateError('dbus-daemon: ${bus.stderr}');
    env['DBUS_SESSION_BUS_ADDRESS'] = lines[0].trim();
    final dbusPid = int.parse(lines[1].trim());
    final keyring = await Process.start('gnome-keyring-daemon', ['--unlock', '--components=secrets', '--daemonize'], environment: env, includeParentEnvironment: false);
    keyring.stdin.write('sandbox-keyring-password');
    await keyring.stdin.close();
    await keyring.stdout.drain<void>();
    await keyring.exitCode;
    final server = await Process.start('python3', ['-I', '${Directory.current.path}/../../tests/fake_mail_server.py', '--dir', '${root.path}/server', '--seed'], environment: env, includeParentEnvironment: false);
    final ports = jsonDecode(await server.stdout.transform(utf8.decoder).transform(const LineSplitter()).first) as Map;
    server.stderr.drain<void>();
    return MailSandbox._(root, env, dbusPid, server, ports['imap'] as int, ports['smtp'] as int);
  }

  /// The keyring's items for [service] (attribute lines), through secret-tool on the private bus.
  String keyringSearch(String service) {
    final r = Process.runSync('secret-tool', ['search', '--all', 'service', service], environment: env, includeParentEnvironment: false);
    return '${r.stdout}${r.stderr}';
  }

  /// Mail the server's SMTP side received.
  List<String> outgoing() {
    final dir = Directory('$serverDir/outgoing');
    if (!dir.existsSync()) return [];
    return [for (final f in (dir.listSync().whereType<File>().where((f) => f.path.endsWith('.eml')).toList()..sort((a, b) => a.path.compareTo(b.path)))) f.readAsStringSync()];
  }

  Future<void> stop() async {
    _server.kill();
    await _server.exitCode;
    Process.killPid(_dbusPid);
    // gnome-keyring-daemon ends with its bus.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    root.deleteSync(recursive: true);
  }
}
