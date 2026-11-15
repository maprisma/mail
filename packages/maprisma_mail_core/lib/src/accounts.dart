/// Adding and removing accounts: the Dart port of omamail's ImapAuth.qml / JmapAuth.qml,
/// AuthManager.qml / OutlookAuth.qml (sign-in orchestration) and Accounts.js registry handling.
/// The password is checked by using it (an IMAP NOOP, or JMAP session discovery), then written
/// to the Secret Service through `credentials.put`, and the server settings (never secrets) go
/// into the backend's accounts.json via `accounts.save`. Google and Microsoft sign in in the
/// browser instead (oauth.dart): their refresh tokens go to the keyring through the backend.
library;

import 'dart:async';
import 'dart:convert';

import 'api.dart';
import 'autoconfig.dart' show domainOf;
import 'models.dart';
import 'oauth.dart';
import 'registry_lock.dart';
import 'rpc/client.dart';

/// imap/jmap: a password. google: the Gmail API with the user's own Google OAuth client.
/// microsoft: Outlook.com, Hotmail and Microsoft 365 by Microsoft's device-code sign-in.
enum AccountKind { imap, jmap, google, microsoft }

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

/// The presets (docs/proposal.md): Gmail by app password over IMAP (the easy way), Google by
/// OAuth (the Gmail API), Microsoft by OAuth, iCloud, Fastmail by JMAP, t-online, and any IMAP
/// or JMAP server.
const accountPresets = <AccountPreset>[
  AccountPreset(
    id: 'gmail',
    name: 'Gmail with app password (IMAP)',
    kind: AccountKind.imap,
    imapHost: 'imap.gmail.com',
    smtpHost: 'smtp.gmail.com',
    passwordName: 'App password',
    helpUrl: 'https://myaccount.google.com/apppasswords',
    helpText: 'Gmail needs 2-Step Verification and an app password (16 letters) made for this app; your Google password does not work here.',
    domains: ['gmail.com', 'googlemail.com'],
  ),
  AccountPreset(id: 'google', name: 'Google (Gmail)', kind: AccountKind.google),
  AccountPreset(
    id: 'microsoft',
    name: 'Microsoft (Outlook, Hotmail, Microsoft 365)',
    kind: AccountKind.microsoft,
    domains: ['outlook.com', 'hotmail.com', 'live.com', 'msn.com', 'outlook.de', 'hotmail.de', 'live.de'],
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

AccountPreset presetById(String id) => accountPresets.firstWhere((p) => p.id == id, orElse: () => accountPresets.firstWhere((p) => p.id == 'imap'));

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

/// A form problem, by key (the UI translates it). A server's answer can add [detail]: the
/// server's own words, cleaned by [serverReason] (one line, bounded, no secrets), and [server],
/// the host that said them ('' when unknown).
final class SetupProblem implements Exception {
  SetupProblem(this.code, {this.detail = '', this.server = ''});
  final String code;
  final String detail, server;
  @override
  String toString() => 'SetupProblem($code)';
}

/// The longest server reason shown (in characters, before the ellipsis).
const serverReasonLimit = 160;

final _reasonStatus = RegExp(r'^(?:(?:\*|[A-Za-z0-9.]{1,12})\s+)?(?:NO|BAD|BYE)\b\s*');
final _reasonAddress = RegExp(r'[^\s@<>"(),;:]+@[^\s@<>"(),;:]+');
final _reasonBlob = RegExp(r'[A-Za-z0-9+/_-]{24,}={0,2}');

/// What a server said when it refused a sign-in, fit to show under our own message: the text
/// from a JSON-RPC error's `data` (a string, or a map's `serverText`, `response`, `detail`,
/// `reason` or `text`), on one line, without its IMAP tag and NO/BAD word, at most
/// [serverReasonLimit] characters. Whatever could be a secret goes: [secrets] (the password,
/// the user name, the address; case-insensitive, and the address's local part), any e-mail
/// address and any long base64-like run (an echoed SASL string). A password of fewer than four
/// characters can hide in any word, so then nothing is shown. '' when there is nothing to show.
String serverReason(Object? data, {List<String> secrets = const []}) {
  String? raw;
  if (data is String) {
    raw = data;
  } else if (data is Map) {
    for (final key in const ['serverText', 'response', 'detail', 'reason', 'text']) {
      if (data[key] is String && (data[key] as String).trim().isNotEmpty) {
        raw = data[key] as String;
        break;
      }
    }
  }
  if (raw == null) return '';
  // Bounded before any work: a server can send a long line.
  var text = raw.length > 4096 ? raw.substring(0, 4096) : raw;
  text = text.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  final words = <String>{};
  for (final s in secrets) {
    final t = s.trim();
    if (t.isEmpty) continue;
    words.add(t);
    final at = t.indexOf('@');
    if (at >= 3) words.add(t.substring(0, at));
  }
  final secret = secrets.isEmpty ? '' : secrets.first;
  if (secret.isNotEmpty && secret.length < 4) return '';
  // Longest first, so the address goes before its local part.
  for (final w in words.toList()..sort((a, b) => b.length.compareTo(a.length))) {
    text = text.replaceAll(RegExp(RegExp.escape(w), caseSensitive: false), '***');
  }
  text = text.replaceAll(_reasonAddress, '***').replaceAll(_reasonBlob, '***');
  text = text.replaceFirst(_reasonStatus, '').trim();
  if (!RegExp(r'[A-Za-z\u00c0-\uffff]{2,}').hasMatch(text.replaceAll('***', ''))) return '';
  if (text.length > serverReasonLimit) text = '${text.substring(0, serverReasonLimit).trimRight()}…';
  return text;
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

/// A browser sign-in while it runs: what the page shows ([stage], the device [code]) and its
/// Cancel. Cancelling ends the backend's flow (`auth.cancel` for Google; Microsoft's device code
/// simply stops being polled) and the sign-in throws `SetupProblem('cancelled')`.
final class SignInFlow {
  SignInFlow({this.onChange});
  final void Function()? onChange;

  /// starting · browser (Google: waiting for the browser) · code (Microsoft: a code to enter) ·
  /// checking (the mailbox is tried) · saving · graph (the second Microsoft code).
  String stage = 'starting';

  /// The page the browser was sent to (shown, so it can be opened again).
  String url = '';

  /// Microsoft: the code on screen.
  DeviceCode? code;

  final _cancelled = Completer<void>();
  bool get cancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
    onChange?.call();
  }

  void _show(String next, {String? url, DeviceCode? code}) {
    stage = next;
    if (url != null) this.url = url;
    this.code = code;
    onChange?.call();
  }
}

/// What a Microsoft sign-in left: the account's id, and why Microsoft Graph is not allowed yet
/// ('' = fine or not asked for). The account works for reading either way.
typedef MicrosoftAdded = ({String id, String graphProblem});

final class AccountSetup {
  AccountSetup(this.api, {this.clearRegistry, OAuthClientStore? clients, this.pause = _pause, bool Function()? omamailInstalled})
      : clients = clients ?? MemoryOAuthClientStore(),
        omamailInstalled = omamailInstalled ?? _no;

  /// A real omamail install seems to share the keyring (MailPaths.omamailInstalled): a token
  /// whose earlier state is unknown is then never deleted.
  final bool Function() omamailInstalled;
  static bool _no() => false;
  final MailApi api;

  /// The Google clients and the last Microsoft client ID (FileOAuthClientStore in the app).
  final OAuthClientStore clients;

  /// How a sign-in waits between polls (tests: at once).
  final Future<void> Function(Duration) pause;
  static Future<void> _pause(Duration d) => Future<void>.delayed(d);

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
        throw SetupProblem(_serverProblem(e.message), detail: serverReason(e.data, secrets: [secret, form.user, email]), server: settings['imapHost'] as String);
      }
      entry = {'provider': 'imap', 'email': email, 'imap': settings};
      kind = 'imap-password';
    } else {
      Map<String, dynamic> verified;
      try {
        verified = await api.jmapVerify(address: email, secret: secret, server: form.jmapServer.trim(), username: form.username.trim());
      } on RpcError catch (e) {
        final host = Uri.tryParse(form.jmapServer.trim())?.host ?? '';
        throw SetupProblem(_serverProblem(e.message), detail: serverReason(e.data, secrets: [secret, form.user, email]), server: host.isNotEmpty ? host : domainOf(email));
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

  // --- Google (Gmail API) -------------------------------------------------------------------------

  /// Signs in to Google in the browser with the user's own [client] and saves the Gmail account;
  /// returns its id (the address Google names). The backend runs the loopback callback, checks
  /// the grant's permissions and the profile's address, and stores the refresh token in the
  /// keyring before it answers (omamail's src/auth/callback.rs); the client goes into omamail's
  /// credentials.json (0600), the account (no secret) into the registry.
  /// Throws [SetupProblem]: `google_client_invalid`, `cancelled`, `google_port_busy`,
  /// `google_failed`, `google_missing_scope`, `google_offline_missing`, `google_client_refused`,
  /// `signin_declined`, `signin_timeout`, `keyring_unavailable`, `client_save_failed`, plus the
  /// registry's `accounts_busy`, `save_failed`.
  Future<String> addGoogle({
    required GoogleClient client,
    required SignInFlow flow,
    required void Function(String url) openBrowser,
    String loginHint = '',
    String senderName = '',
    String label = '',
  }) async {
    if (!validGoogleClientId(client.clientId)) throw SetupProblem('google_client_invalid');
    final hint = validEmail(loginHint.trim()) ? loginHint.trim() : '';
    // The backend stores the new refresh token under the address Google names as soon as the
    // browser comes back, over whatever was there: the keyring item omamail shares
    // (docs/architecture.md, "Keyring"). What it held for the expected address is read first
    // (kept in memory only), so a sign-in that does not end in a saved account can put it back.
    final before = hint.isEmpty ? null : await _tokenBefore('google-refresh-token', hint.toLowerCase(), client.clientId);
    _stopIfCancelled(flow);
    Map<String, dynamic>? begun;
    for (var port = googleLoopbackPort; port < googleLoopbackPort + 10 && begun == null; port++) {
      _stopIfCancelled(flow);
      try {
        begun = await api.authBegin(clientId: client.clientId, clientSecret: client.clientSecret, port: port, scopes: googleScopes, loginHint: hint);
      } on RpcError catch (e) {
        if (e.message == 'auth_port_unavailable') continue;
        throw SetupProblem(_invalid(e) ? 'google_client_invalid' : 'google_failed');
      }
    }
    if (begun == null) throw SetupProblem('google_port_busy');
    final flowId = asText(begun['id']);
    final url = asText(begun['url']);
    if (flowId.isEmpty || !url.startsWith('https://accounts.google.com/')) {
      if (flowId.isNotEmpty) await _quietly(() => api.authCancel(flowId));
      throw SetupProblem('google_failed');
    }
    // Undoes what a finished flow stored, for a sign-in that ends without a saved account.
    Future<void> undo(Map<String, dynamic> finished) async {
      final email = asText(asMap(finished['profile'])['emailAddress']).trim().toLowerCase();
      if (finished['status'] != 200 || !validEmail(email)) return;
      final existed = (await entries()).any((a) => a['id'] == email);
      await _restoreToken('google-refresh-token', email, client.clientId, email == hint.toLowerCase() ? before : null, existed: existed);
    }

    Map<String, dynamic> done;
    try {
      if (flow.cancelled) throw SetupProblem('cancelled');
      flow._show('browser', url: url);
      openBrowser(url);
      final started = DateTime.now();
      while (true) {
        await _wait(flow, const Duration(milliseconds: 500));
        // omamail's backend gives up after 180 s itself (auth_timeout); this is the backstop.
        if (DateTime.now().difference(started) > const Duration(seconds: 200)) throw SetupProblem('signin_timeout');
        final Map<String, dynamic> answer;
        try {
          answer = await api.authPoll(flowId);
        } on RpcError catch (e) {
          throw SetupProblem(switch (e.message) {
            'auth_missing_scope' => 'google_missing_scope',
            'auth_keyring_failed' => 'keyring_unavailable',
            'auth_offline_access_missing' => 'google_offline_missing',
            'auth_timeout' => 'signin_timeout',
            'auth_cancelled' || 'auth_flow_missing' => 'cancelled',
            _ => 'google_failed',
          });
        }
        if (answer['pending'] == true) continue;
        done = answer;
        break;
      }
    } on SetupProblem catch (p) {
      if (p.code == 'cancelled' || p.code == 'signin_timeout') {
        // The browser may have come back since the last poll (the token is stored then): one
        // more poll tells; a finished flow is undone, a running one ends.
        Map<String, dynamic>? last;
        try {
          last = await api.authPoll(flowId);
        } on RpcError {
          last = null;
        }
        if (last != null && last['pending'] != true) {
          await undo(last);
        } else {
          await _quietly(() => api.authCancel(flowId));
        }
      }
      rethrow;
    }
    if (flow.cancelled) {
      await undo(done);
      throw SetupProblem('cancelled');
    }
    final status = done['status'] is int ? done['status'] as int : 0;
    if (status != 200) {
      final error = asText(asMap(_jsonOrNull(asText(done['body'])))['error']);
      throw SetupProblem(switch (error) {
        'invalid_client' || 'unauthorized_client' => 'google_client_refused',
        'access_denied' => 'signin_declined',
        _ => 'google_failed',
      });
    }
    final email = asText(asMap(done['profile'])['emailAddress']).trim();
    if (!validEmail(email)) throw SetupProblem('google_failed');
    flow._show('saving');
    final id = email.toLowerCase();
    final existed = (await entries()).any((a) => a['id'] == id);
    final previous = id == hint.toLowerCase() ? before : null;
    Future<void> rollBack() => _restoreToken('google-refresh-token', id, client.clientId, previous, existed: existed);
    if (flow.cancelled) {
      await rollBack();
      throw SetupProblem('cancelled');
    }
    try {
      clients.saveGoogleClient(id, client);
    } on Object {
      await rollBack();
      throw SetupProblem('client_save_failed');
    }
    final entry = <String, Object?>{'provider': 'gmail', 'email': email, 'clientId': client.clientId};
    if (label.trim().isNotEmpty) entry['label'] = label.trim();
    if (senderName.trim().isNotEmpty) entry['senderName'] = senderName.trim();
    if (flow.cancelled) {
      await rollBack();
      throw SetupProblem('cancelled');
    }
    // From here the account is saved: a Cancel now is too late and changes nothing.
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
      await rollBack();
      rethrow;
    }
    // A cached token of an earlier grant (the same address signed in again) goes.
    await _quietly(() => api.gmailInvalidate(id));
    return id;
  }

  // --- Microsoft (Outlook.com, Hotmail, Microsoft 365) ------------------------------------------

  /// Signs in to Microsoft by device code: [flow] shows the code (and the browser is sent to
  /// Microsoft's page), the token is polled, the mailbox is tried by IMAP (XOAUTH2), then the
  /// account is saved and its refresh token stored through the backend (`auth.store`, which
  /// needs the saved entry). With [graphSend] (work or school only) Microsoft Graph is tried
  /// next, and a second code asks for its consent when Microsoft wants one. A Graph refusal
  /// does not undo the account: it comes back as `graphProblem`.
  /// Throws [SetupProblem]: `email_invalid`, `microsoft_client_invalid`, `cancelled`, the
  /// `microsoft_*` codes of [microsoftProblem], `microsoft_unreachable`, `microsoft_code_expired`,
  /// `microsoft_missing_scope`, `microsoft_offline_missing`, `microsoft_imap_refused`,
  /// `server_unreachable`, `keyring_unavailable`, `accounts_busy`, `save_failed`.
  Future<MicrosoftAdded> addMicrosoft({
    required String email,
    required String clientId,
    required SignInFlow flow,
    required void Function(String url) openBrowser,
    bool work = false,
    bool graphSend = false,
    String senderName = '',
    String label = '',
  }) async {
    final address = email.trim();
    if (!validEmail(address)) throw SetupProblem('email_invalid');
    final client = clientId.trim().toLowerCase();
    if (!validMicrosoftClientId(client)) throw SetupProblem('microsoft_client_invalid');
    final tenant = microsoftTenant(work: work);
    final mail = await _deviceSignIn(flow, openBrowser, client, tenant, microsoftScopes, graph: false);
    final missing = missingMailScopes(mail.scope);
    if (missing.isNotEmpty) throw SetupProblem('microsoft_missing_scope');
    if (mail.refreshToken.isEmpty) throw SetupProblem('microsoft_offline_missing');
    flow._show('checking');
    final settings = outlookSettings(address, work: work, graphSend: graphSend);
    try {
      await api.imapVerifyOAuth(settings, mail.accessToken);
    } on RpcError catch (e) {
      throw SetupProblem(e.message == 'mail_auth_failed' ? 'microsoft_imap_refused' : (e.message == 'mail_tls_failed' ? 'tls_failed' : 'server_unreachable'));
    }
    _stopIfCancelled(flow);
    flow._show('saving');
    final id = 'outlook:${address.toLowerCase()}';
    final entry = <String, Object?>{'provider': 'outlook', 'email': address, 'clientId': client, 'imap': settings};
    if (label.trim().isNotEmpty) entry['label'] = label.trim();
    if (senderName.trim().isNotEmpty) entry['senderName'] = senderName.trim();
    final read = await api.accountsRead();
    final before = [for (final a in asList(asMap(read['registry'])['accounts'])) if (a is Map && _idOf(Map<String, dynamic>.from(a)) == id) Map<String, dynamic>.from(a)].firstOrNull;
    // The token stored for this address and client before (an account added again, or
    // omamail's shared entry): put back when storing the new one fails.
    Map<String, dynamic> oldToken = const {};
    try {
      oldToken = await api.oauthTokenGet('outlook-refresh-token', id, client);
    } on RpcError {
      // none, or no keyring (auth.store will say so)
    }
    await _edit((accounts) {
      final i = accounts.indexWhere((a) => _idOf(a) == id);
      if (i >= 0) {
        accounts[i] = {...accounts[i], ...entry};
      } else {
        accounts.add(entry);
      }
    }, activeId: id);
    try {
      final stored = await api.authStore(id, client, mail.refreshToken);
      if (stored['saved'] != true) throw RpcError(-32000, 'auth_keyring_failed', 'auth.store');
    } on RpcError {
      // The settings go back to what they were (or away), so no account is left signed out.
      try {
        await _edit((accounts) {
          final i = accounts.indexWhere((a) => _idOf(a) == id);
          if (i < 0) return;
          if (before != null) {
            accounts[i] = before;
          } else {
            accounts.removeAt(i);
          }
        }, released: before == null ? [id] : const []);
        if (oldToken['found'] == true && asText(oldToken['secret']).isNotEmpty) {
          await _quietly(() => api.oauthTokenPut('outlook-refresh-token', id, client, asText(oldToken['secret'])));
        }
      } on Object {
        // the registry changed meanwhile: nothing more can be done
      }
      throw SetupProblem('keyring_unavailable');
    }
    await _quietly(() => api.authInvalidate(id));
    clients.microsoftClientId = client;
    var graphProblem = '';
    if (work && graphSend) graphProblem = await _allowGraph(flow, openBrowser, id, address, client, tenant, mail.idToken);
    return (id: id, graphProblem: graphProblem);
  }

  /// Microsoft Graph for [id]: a token for it from the stored refresh token, else (consent
  /// missing) a second code with Graph's scopes, entered as the same account. '' when Graph
  /// works, else the problem code.
  Future<String> _allowGraph(SignInFlow flow, void Function(String url) openBrowser, String id, String email, String client, String tenant, String mailIdToken) async {
    flow._show('checking');
    try {
      final token = await api.authToken(id, resource: 'graph');
      if (scopeListed(asText(token['scope']), microsoftGraphScopes.first)) return '';
    } on RpcError catch (e) {
      if (e.message != 'auth_consent_required') return 'graph_unchecked';
    }
    final MicrosoftToken graph;
    try {
      graph = await _deviceSignIn(flow, openBrowser, client, tenant, microsoftGraphSignInScopes, graph: true);
    } on SetupProblem catch (p) {
      return p.code == 'cancelled' ? 'graph_cancelled' : p.code;
    }
    if (!sameMicrosoftAccount(graph.idToken, email, microsoftAccountKey(mailIdToken))) return 'graph_other_account';
    if (!scopeListed(graph.scope, microsoftGraphScopes.first)) return 'graph_missing_scope';
    if (graph.refreshToken.isNotEmpty) {
      try {
        await api.authStore(id, client, graph.refreshToken);
      } on RpcError {
        return 'keyring_unavailable';
      }
    }
    await _quietly(() => api.authInvalidate(id));
    return '';
  }

  /// One device-code sign-in: the code, the browser, polling until Microsoft answers.
  Future<MicrosoftToken> _deviceSignIn(SignInFlow flow, void Function(String url) openBrowser, String client, String tenant, List<String> scopes, {required bool graph}) async {
    _stopIfCancelled(flow);
    flow._show(graph ? 'graph' : 'starting');
    final DeviceCode code;
    try {
      final answer = await api.authForm(provider: 'outlook', endpoint: 'device', tenant: tenant, body: deviceAuthorizationBody(client, scopes));
      code = parseDeviceResponse(answer['status'] is int ? answer['status'] as int : 0, asText(answer['body']), graph: graph);
    } on RpcError catch (e) {
      throw SetupProblem(_invalid(e) ? 'microsoft_client_invalid' : 'microsoft_unreachable');
    }
    _stopIfCancelled(flow);
    flow._show(graph ? 'graph' : 'code', url: code.verificationUri, code: code);
    openBrowser(code.verificationUri);
    final expires = DateTime.now().add(Duration(seconds: code.expiresIn));
    var interval = code.interval;
    while (true) {
      await _wait(flow, Duration(seconds: interval));
      if (DateTime.now().isAfter(expires)) throw SetupProblem('microsoft_code_expired');
      final MicrosoftToken token;
      try {
        final answer = await api.authForm(provider: 'outlook', endpoint: 'token', tenant: tenant, body: deviceTokenBody(client, code.deviceCode));
        token = parseTokenResponse(answer['status'] is int ? answer['status'] as int : 0, asText(answer['body']));
      } on RpcError catch (e) {
        // A lost answer while polling: ask again (the code stays valid until it expires).
        if (e.message == 'auth_transport_failed' || e.message == 'auth_timeout' || e.message == 'rpc_timeout') continue;
        throw SetupProblem('microsoft_unreachable');
      }
      _stopIfCancelled(flow);
      if (token.pending) {
        if (token.slowDown) interval += 5;
        continue;
      }
      if (!token.ok) throw SetupProblem(token.problem);
      flow._show(graph ? 'graph' : 'checking');
      return token;
    }
  }

  /// A refused parameter: JSON-RPC's -32602 from the backend (the fake says invalid_params).
  static bool _invalid(RpcError e) => e.code == -32602 || e.message == 'invalid_params';

  static void _stopIfCancelled(SignInFlow flow) {
    if (flow.cancelled) throw SetupProblem('cancelled');
  }

  /// Waits [d] or until [flow] is cancelled (then throws `cancelled`).
  Future<void> _wait(SignInFlow flow, Duration d) async {
    _stopIfCancelled(flow);
    await Future.any([pause(d), flow.whenCancelled]);
    _stopIfCancelled(flow);
  }

  static Object? _jsonOrNull(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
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
  /// with [deleteSecret]: omamail itself reads the same entry (see docs/architecture.md). For
  /// Gmail and Outlook that is the refresh token, deleted only after the entry is gone.
  Future<void> remove(String id, {required bool deleteSecret}) async {
    final entry = (await entries()).where((a) => a['id'] == id).firstOrNull ?? const <String, dynamic>{};
    final provider = asText(entry['provider']).isEmpty ? (id.contains(':') ? id.substring(0, id.indexOf(':')) : 'gmail') : asText(entry['provider']).toLowerCase();
    final clientId = provider == 'gmail' ? (asText(entry['clientId']).isNotEmpty ? asText(entry['clientId']) : clients.googleClient(id)?.clientId ?? '') : asText(entry['clientId']);
    // The entry goes first: when that fails, the account stays and so does its sign-in.
    await _edit((accounts) => accounts.removeWhere((a) => _idOf(a) == id), released: [id]);
    await _quietly(() => api.mailUnwatch(id));
    if (provider == 'gmail') await _quietly(() => api.gmailInvalidate(id));
    if (provider == 'outlook') await _quietly(() => api.authInvalidate(id));
    if (deleteSecret) {
      if (provider == 'gmail' || provider == 'outlook') {
        // credentials.delete names the exact item ({service: omamail, kind, client-id, account});
        // auth.clear would need the entry just removed. With the entry gone the backend has
        // nothing left to refresh it with, so no rotation can write it back.
        if (clientId.isNotEmpty) {
          await _quietly(() => api.oauthTokenDelete(provider == 'gmail' ? 'google-refresh-token' : 'outlook-refresh-token', id, clientId));
        }
      } else {
        await _quietly(() => api.credentialsDelete(id.startsWith('jmap:') ? 'jmap-secret' : 'imap-password', id));
      }
    }
    await _quietly(() => api.cacheBodyClear(id));
  }

  /// What the keyring held for [accountId] and [clientId] before a sign-in: `found` and the
  /// secret (in memory only, to put it back), or null when it cannot be told (no keyring).
  Future<({bool found, String secret})?> _tokenBefore(String kind, String accountId, String clientId) async {
    try {
      final got = await api.oauthTokenGet(kind, accountId, clientId);
      final secret = asText(got['secret']);
      return (found: got['found'] == true && secret.isNotEmpty, secret: secret);
    } on RpcError catch (e) {
      // omamail's credentials.get answers a missing item as credential_missing.
      if (e.message == 'credential_missing') return (found: false, secret: '');
      return null;
    }
  }

  /// After a sign-in that ends without a saved account: the keyring goes back to [before]. An
  /// account Mail already had keeps the new (working) token; when [before] is not known, the
  /// token is deleted only if no omamail install could be sharing the item.
  Future<void> _restoreToken(String kind, String accountId, String clientId, ({bool found, String secret})? before, {required bool existed}) async {
    if (existed) return;
    if (before != null) {
      if (before.found) {
        await _quietly(() => api.oauthTokenPut(kind, accountId, clientId, before.secret));
      } else {
        await _quietly(() => api.oauthTokenDelete(kind, accountId, clientId));
      }
      return;
    }
    if (omamailInstalled()) return;
    await _quietly(() => api.oauthTokenDelete(kind, accountId, clientId));
  }

  /// Runs [call]; an RpcError (not watched, already gone, no keyring) is no failure here.
  static Future<bool> _quietly(Future<Object?> Function() call) async {
    try {
      await call();
      return true;
    } on RpcError {
      return false;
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
