/// Adding and removing accounts: the Dart port of omamail's ImapAuth.qml / JmapAuth.qml and
/// Accounts.js registry handling. The password is checked by using it (an IMAP NOOP, or JMAP
/// session discovery), then written to the Secret Service through `credentials.put`, and the
/// server settings (never secrets) go into the backend's accounts.json via `accounts.save`.
library;

import 'api.dart';
import 'models.dart';
import 'registry_lock.dart';
import 'rpc/client.dart';

enum AccountKind { imap, jmap }

/// A ready-made server setup.
final class AccountPreset {
  const AccountPreset({
    required this.id,
    required this.name,
    required this.kind,
    this.imapHost = '',
    this.imapPort = 993,
    this.smtpHost = '',
    this.smtpPort = 465,
    this.jmapServer = '',
    this.passwordName = 'Password',
    this.helpUrl = '',
    this.helpText = '',
    this.domains = const [],
  });
  final String id, name;
  final AccountKind kind;
  final String imapHost, smtpHost, jmapServer;
  final int imapPort, smtpPort;

  /// What the secret is called at that provider (shown as the field's label).
  final String passwordName;

  /// Where the user makes that secret.
  final String helpUrl, helpText;

  /// Address domains that pick this preset.
  final List<String> domains;
}

/// The presets of step 1 (docs/proposal.md): Gmail by app password over IMAP, iCloud,
/// Fastmail by JMAP, t-online, and any IMAP or JMAP server.
const accountPresets = <AccountPreset>[
  AccountPreset(
    id: 'gmail',
    name: 'Gmail',
    kind: AccountKind.imap,
    imapHost: 'imap.gmail.com',
    smtpHost: 'smtp.gmail.com',
    passwordName: 'App password',
    helpUrl: 'https://myaccount.google.com/apppasswords',
    helpText: 'Gmail needs 2-Step Verification and an app password (16 letters) made for this app; your Google password does not work here.',
    domains: ['gmail.com', 'googlemail.com'],
  ),
  AccountPreset(
    id: 'icloud',
    name: 'iCloud Mail',
    kind: AccountKind.imap,
    imapHost: 'imap.mail.me.com',
    smtpHost: 'smtp.mail.me.com',
    smtpPort: 587,
    passwordName: 'App-specific password',
    helpUrl: 'https://account.apple.com/account/manage',
    helpText: 'Make an app-specific password under Sign-In and Security at your Apple Account.',
    domains: ['icloud.com', 'me.com', 'mac.com'],
  ),
  AccountPreset(
    id: 'fastmail',
    name: 'Fastmail',
    kind: AccountKind.jmap,
    jmapServer: 'https://api.fastmail.com/jmap/session',
    passwordName: 'App password',
    helpUrl: 'https://app.fastmail.com/settings/security/apps',
    helpText: 'Make an app password with mail access (IMAP/JMAP) under Settings › Privacy & Security.',
    domains: ['fastmail.com', 'fastmail.fm'],
  ),
  AccountPreset(
    id: 't-online',
    name: 't-online.de',
    kind: AccountKind.imap,
    imapHost: 'secureimap.t-online.de',
    smtpHost: 'securesmtp.t-online.de',
    passwordName: 'E-mail password',
    helpUrl: 'https://email.t-online.de/em#method=showSettings',
    helpText: 'Use the separate e-mail password of the Telekom e-mail center (Settings › Passwords), not the login password.',
    domains: ['t-online.de', 'magenta.de'],
  ),
  AccountPreset(id: 'imap', name: 'IMAP and SMTP', kind: AccountKind.imap),
  AccountPreset(id: 'jmap', name: 'JMAP', kind: AccountKind.jmap, passwordName: 'App password or API token'),
];

AccountPreset presetById(String id) => accountPresets.firstWhere((p) => p.id == id, orElse: () => accountPresets[4]);

/// The preset an address suggests (by domain), or null.
AccountPreset? presetForAddress(String address) {
  final at = address.lastIndexOf('@');
  if (at < 0) return null;
  final domain = address.substring(at + 1).trim().toLowerCase();
  for (final p in accountPresets) {
    if (p.domains.contains(domain)) return p;
  }
  return null;
}

/// What the setup page filled in.
final class AccountForm {
  AccountForm({
    required this.kind,
    required this.email,
    required this.secret,
    this.senderName = '',
    this.label = '',
    this.username = '',
    this.imapHost = '',
    this.imapPort = 993,
    this.smtpHost = '',
    this.smtpPort = 465,
    this.jmapServer = '',
  });
  final AccountKind kind;
  final String email, secret, senderName, label, username, imapHost, smtpHost, jmapServer;
  final int imapPort, smtpPort;

  String get id => '${kind.name}:${email.trim().toLowerCase()}';
  String get user => username.trim().isEmpty ? email.trim() : username.trim();
}

/// A form problem, by key (the UI translates it).
final class SetupProblem implements Exception {
  SetupProblem(this.code);
  final String code;
  @override
  String toString() => 'SetupProblem($code)';
}

bool _isLoopback(String host) => const {'127.0.0.1', '::1', 'localhost'}.contains(host.trim().toLowerCase());
final _hostPattern = RegExp(r'^[A-Za-z0-9.:-]+$');

/// The first problem of [form], or null (the order the form reads).
String? formProblem(AccountForm form) {
  if (!validEmail(form.email)) return 'email_invalid';
  // Pasting can bring a trailing line break; anything else that is a control is refused.
  final secret = form.secret.replaceFirst(RegExp(r'[\r\n]+$'), '');
  if (secret.isEmpty) return 'secret_missing';
  if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(secret)) return 'secret_control';
  if (form.kind == AccountKind.imap) {
    if (form.user.isEmpty || form.user.contains(RegExp(r'[\s:]'))) return 'username_invalid';
    if (!_hostPattern.hasMatch(form.imapHost.trim())) return 'imap_host_invalid';
    if (!_hostPattern.hasMatch(form.smtpHost.trim())) return 'smtp_host_invalid';
    if (form.imapPort < 1 || form.imapPort > 65535) return 'imap_port_invalid';
    if (form.smtpPort < 1 || form.smtpPort > 65535) return 'smtp_port_invalid';
  } else if (form.jmapServer.trim().isNotEmpty && !form.jmapServer.trim().startsWith('https://')) {
    return 'jmap_server_invalid';
  }
  return null;
}

/// The IMAP settings block omamail's registry and imap.* calls take.
Map<String, Object?> imapSettings(AccountForm form) => {
      'imapHost': form.imapHost.trim().toLowerCase(),
      'imapPort': form.imapPort,
      'smtpHost': form.smtpHost.trim().toLowerCase(),
      'smtpPort': form.smtpPort,
      'username': form.user,
      // Loopback only (a local bridge or the test server): a self-signed certificate is
      // accepted, never plaintext.
      'insecure': _isLoopback(form.imapHost),
    };

final class AccountSetup {
  AccountSetup(this.api, {this.clearRegistry});
  final MailApi api;

  /// Deletes the backend's registry file of this app, for removing the last account: under
  /// omamail's registry lock and only when `stillCurrent()` (asked under the lock) is true, as
  /// [clearRegistryFile] does. Returns false when the registry changed meanwhile; throws
  /// [RegistryBusy] when another writer holds the lock.
  final Future<bool> Function(Future<bool> Function() stillCurrent)? clearRegistry;

  /// Checks the sign-in, stores the secret and saves the account; returns its id.
  /// Throws [SetupProblem] (form or server answer) — codes: see [formProblem], plus
  /// `auth_failed`, `server_unreachable`, `tls_failed`, `keyring_unavailable`,
  /// `jmap_discovery_failed`, `jmap_no_mailbox`, `accounts_busy`, `save_failed`.
  Future<String> add(AccountForm form) async {
    final problem = formProblem(form);
    if (problem != null) throw SetupProblem(problem);
    final secret = form.secret.replaceFirst(RegExp(r'[\r\n]+$'), '');
    final email = form.email.trim();
    final Map<String, Object?> entry;
    final String kind;
    if (form.kind == AccountKind.imap) {
      final settings = imapSettings(form);
      try {
        await api.imapVerify(settings, form.user, secret);
      } on RpcError catch (e) {
        throw SetupProblem(_serverProblem(e.message));
      }
      entry = {'provider': 'imap', 'email': email, 'imap': settings};
      kind = 'imap-password';
    } else {
      Map<String, dynamic> verified;
      try {
        verified = await api.jmapVerify(address: email, secret: secret, server: form.jmapServer.trim(), username: form.username.trim());
      } on RpcError catch (e) {
        throw SetupProblem(_serverProblem(e.message));
      }
      entry = {
        'provider': 'jmap',
        'email': email,
        'jmap': {
          'sessionUrl': asText(verified['sessionUrl']).isNotEmpty ? asText(verified['sessionUrl']) : form.jmapServer.trim(),
          'username': form.username.trim(),
          'authScheme': asText(verified['authScheme']) == 'bearer' ? 'bearer' : 'basic',
          'accountId': asText(verified['accountId']),
        },
      };
      kind = 'jmap-secret';
    }
    if (form.label.trim().isNotEmpty) entry['label'] = form.label.trim();
    if (form.senderName.trim().isNotEmpty) entry['senderName'] = form.senderName.trim();
    final id = form.id;
    // What the keyring held for this address before (an account added again, or omamail's
    // shared entry): put back if saving the settings fails, so a working account is never left
    // with the new password and its old servers.
    final Map<String, dynamic> before;
    try {
      before = await api.credentialsGet(kind, id);
      if (!(before['found'] == true && asText(before['secret']) == secret)) await api.credentialsPut(kind, id, secret);
    } on RpcError catch (e) {
      throw SetupProblem(e.message == 'invalid_params' ? 'secret_control' : 'keyring_unavailable');
    }
    try {
      await _edit((accounts) {
        final i = accounts.indexWhere((a) => _idOf(a) == id);
        if (i >= 0) {
          accounts[i] = {...accounts[i], ...entry};
        } else {
          accounts.add(entry);
        }
      }, activeId: id);
    } on Object {
      try {
        if (before['found'] == true) {
          if (asText(before['secret']) != secret) await api.credentialsPut(kind, id, asText(before['secret']));
        } else {
          await api.credentialsDelete(kind, id);
        }
      } on RpcError {
        // the keyring went away meanwhile: nothing more can be done
      }
      rethrow;
    }
    return id;
  }

  /// Changes the sender name and label of [id].
  Future<void> rename(String id, {String? label, String? senderName}) => _edit((accounts) {
        for (final a in accounts) {
          if (_idOf(a) != id) continue;
          if (label != null) a['label'] = label.trim();
          if (senderName != null) a['senderName'] = senderName.trim();
        }
      });

  /// Makes [id] the account the app opens with.
  Future<void> activate(String id) => _edit((_) {}, activeId: id);

  /// Removes [id] from the registry and stops its checks. Its keyring entry is deleted only
  /// with [deleteSecret]: omamail itself reads the same entry (see docs/architecture.md).
  Future<void> remove(String id, {required bool deleteSecret}) async {
    await _edit((accounts) => accounts.removeWhere((a) => _idOf(a) == id), released: [id]);
    try {
      await api.mailUnwatch(id);
    } on RpcError {
      // not watched
    }
    if (deleteSecret) {
      final kind = id.startsWith('jmap:') ? 'jmap-secret' : 'imap-password';
      try {
        await api.credentialsDelete(kind, id);
      } on RpcError {
        // already gone, or no keyring: nothing more to do
      }
    }
    try {
      await api.cacheBodyClear(id);
    } on RpcError {
      // nothing cached
    }
  }

  /// The registry entries with their ids (for the account settings page).
  Future<List<Map<String, dynamic>>> entries() async {
    final read = await api.accountsRead();
    return [for (final a in asList(asMap(read['registry'])['accounts'])) if (a is Map) {...Map<String, dynamic>.from(a), 'id': _idOf(Map<String, dynamic>.from(a))}];
  }

  static String _idOf(Map<String, dynamic> a) {
    final provider = asText(a['provider']).toLowerCase();
    final email = asText(a['email']).trim().toLowerCase();
    if (provider.isEmpty || provider == 'gmail') return email;
    return '$provider:$email';
  }

  /// Read, change, save with the revision read; once more on a conflict (another writer).
  Future<void> _edit(void Function(List<Map<String, dynamic>> accounts) change, {String? activeId, List<String> released = const []}) async {
    for (var attempt = 0; ; attempt++) {
      final read = await api.accountsRead();
      final registry = asMap(read['registry']);
      final accounts = [for (final a in asList(registry['accounts'])) if (a is Map) Map<String, dynamic>.from(a)];
      change(accounts);
      final next = <String, Object?>{
        ...registry,
        'version': 1,
        'accounts': accounts,
        'activeId': activeId ?? (accounts.any((a) => _idOf(a) == asText(registry['activeId'])) ? asText(registry['activeId']) : (accounts.isEmpty ? '' : _idOf(accounts.first))),
      };
      try {
        if (accounts.isEmpty) {
          // omamail refuses to save a registry without accounts ("accounts_setup_replacement"):
          // the last one goes by removing Maprisma Mail's own accounts.json — under the
          // backend's registry lock and only while the revision is still the one read, so an
          // account another writer added meanwhile is never deleted with it.
          final clear = clearRegistry;
          if (clear == null) throw SetupProblem('save_failed');
          final revision = asText(read['revision']);
          final cleared = await clear(() async => asText((await api.accountsRead())['revision']) == revision);
          if (!cleared) {
            if (attempt == 0) continue;
            throw SetupProblem('accounts_busy');
          }
        } else {
          await api.accountsSave(next, asText(read['revision']), releasedIds: released);
        }
        return;
      } on RegistryBusy {
        throw SetupProblem('accounts_busy');
      } on RpcError catch (e) {
        if (e.message == 'accounts_conflict' && attempt == 0) continue;
        throw SetupProblem(e.message == 'accounts_busy' ? 'accounts_busy' : 'save_failed');
      }
    }
  }

  static String _serverProblem(String code) => switch (code) {
        'mail_auth_failed' || 'jmap_unauthorized' => 'auth_failed',
        'mail_tls_failed' => 'tls_failed',
        'jmap_discovery_failed' || 'jmap_invalid_url' => 'jmap_discovery_failed',
        'jmap_no_mailbox' => 'jmap_no_mailbox',
        'invalid_params' => 'form_invalid',
        _ => 'server_unreachable',
      };
}
