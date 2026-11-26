/// Google and Microsoft sign-in: the parts omamail keeps in QML (ui/providers/Credentials.js,
/// OAuth.js and MicrosoftOAuth.js, MIT, Jason Lee/huacnlee), in Dart. The network, the PKCE
/// loopback callback, the identity check and the keyring stay in omamail's backend (`auth.*`);
/// this file only builds the requests it forwards and reads their answers.
library;

import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import 'accounts.dart' show SetupProblem;
import 'settings.dart';

// --- Google ------------------------------------------------------------------------------------

/// What omamail's backend requires of a Google grant (src/auth/callback.rs `finish_google`): it
/// refuses a sign-in without any of them (`auth_missing_scope`). gmail.modify reads and changes
/// labels but cannot delete for good; gmail.send sends; the two calendar scopes are omamail's
/// calendar (Maprisma Mail does not use it yet, the backend still asks for them).
const googleScopes = [
  'https://www.googleapis.com/auth/gmail.modify',
  'https://www.googleapis.com/auth/gmail.send',
  'https://www.googleapis.com/auth/calendar.events',
  'https://www.googleapis.com/auth/calendar.calendarlist.readonly',
];

/// omamail's loopback port (OAuth.js DEFAULT_PORT); the next ones are tried when it is taken.
const googleLoopbackPort = 9481;

/// The Google Cloud pages of the one-time setup.
const googleGmailApiUrl = 'https://console.cloud.google.com/apis/library/gmail.googleapis.com';
const googleConsentUrl = 'https://console.cloud.google.com/auth/overview';
const googleAudienceUrl = 'https://console.cloud.google.com/auth/audience';
const googleClientsUrl = 'https://console.cloud.google.com/auth/clients/create';

final _googleClientId = RegExp(r'^[0-9]+-[A-Za-z0-9_]+\.apps\.googleusercontent\.com$');
bool validGoogleClientId(String value) => _googleClientId.hasMatch(value.trim());

/// A Google Cloud OAuth client of type "Desktop app". Its secret is not confidential to Google
/// (a desktop client cannot keep one), but it is still kept out of world-readable files.
final class GoogleClient {
  const GoogleClient({required this.clientId, this.clientSecret = '', this.projectId = ''});
  final String clientId, clientSecret, projectId;

  /// What the page shows to tell clients apart: the project and the id's number.
  String get short {
    final dash = clientId.indexOf('-');
    final head = dash < 0 ? clientId.substring(0, clientId.length.clamp(0, 8)) : clientId.substring(0, dash);
    return projectId.isEmpty ? head : '$projectId · $head';
  }

  /// The console's own "installed" block (omamail's Credentials.installedBlock).
  Map<String, Object?> installed() => {
        'client_id': clientId,
        'project_id': projectId,
        'auth_uri': 'https://accounts.google.com/o/oauth2/auth',
        'token_uri': 'https://oauth2.googleapis.com/token',
        'auth_provider_x509_cert_url': 'https://www.googleapis.com/oauth2/v1/certs',
        'client_secret': clientSecret,
        'redirect_uris': ['http://localhost'],
      };

  @override
  bool operator ==(Object other) => other is GoogleClient && other.clientId == clientId && other.clientSecret == clientSecret;
  @override
  int get hashCode => Object.hash(clientId, clientSecret);
}

bool _hasControl(String s) => RegExp(r'[\x00-\x1f\x7f]').hasMatch(s);

/// A client from the console's JSON object (`installed`, or the flat id/secret omamail also
/// writes), or null.
GoogleClient? _clientFromObject(Object? raw) {
  if (raw is! Map) return null;
  Map body = raw;
  if (raw['installed'] is Map) {
    body = raw['installed'] as Map;
  } else if (raw['web'] is Map) {
    return null;
  }
  String field(String snake, String camel) {
    final a = body[snake], b = body[camel];
    return (a is String && a.isNotEmpty ? a : (b is String ? b : '')).trim();
  }

  for (final k in ['client_id', 'clientId', 'client_secret', 'clientSecret']) {
    final v = body[k];
    if (v is String && _hasControl(v)) return null;
  }
  final id = field('client_id', 'clientId');
  if (!validGoogleClientId(id)) return null;
  return GoogleClient(clientId: id, clientSecret: field('client_secret', 'clientSecret'), projectId: field('project_id', 'projectId'));
}

/// What the user pasted (omamail's Credentials.parse): the JSON file the console downloads, the
/// path of that file, or the client ID and secret on one or two lines.
/// Throws [SetupProblem]: `google_client_missing`, `google_client_unreadable`,
/// `google_client_json_invalid`, `google_client_web`, `google_client_invalid`.
GoogleClient parseGoogleClient(String input, {String home = ''}) {
  var text = input.trim();
  if (text.isEmpty) throw SetupProblem('google_client_missing');
  if ((text.startsWith('/') || text.startsWith('~/')) && !text.contains('\n') && text.toLowerCase().endsWith('.json')) {
    final path = text.startsWith('~/') ? p.join(home.isEmpty ? (Platform.environment['HOME'] ?? '/') : home, text.substring(2)) : text;
    final read = readRegularNoFollow(path, maxBytes: 1024 * 1024);
    if (read.isEmpty) throw SetupProblem('google_client_unreadable');
    text = read.trim();
  }
  if (text.startsWith('{')) {
    Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      throw SetupProblem('google_client_json_invalid');
    }
    if (json is Map && json['web'] is Map && json['installed'] is! Map) throw SetupProblem('google_client_web');
    return _clientFromObject(json) ?? (throw SetupProblem('google_client_invalid'));
  }
  if (_hasControl(text.replaceAll(RegExp(r'[\r\n\t]'), ' '))) throw SetupProblem('google_client_invalid');
  var id = '', secret = '';
  for (final part in text.split(RegExp(r'[\s,]+'))) {
    if (part.isEmpty) continue;
    if (validGoogleClientId(part)) {
      id = part;
    } else if (part.startsWith('GOCSPX-') || (id.isNotEmpty && secret.isEmpty)) {
      secret = part;
    }
  }
  if (id.isEmpty) throw SetupProblem('google_client_invalid');
  return GoogleClient(clientId: id, clientSecret: secret);
}

// --- Microsoft ---------------------------------------------------------------------------------

/// The mail sign-in (MicrosoftOAuth.js SCOPES): `openid` brings an id token naming the account.
const microsoftScopes = [
  'openid',
  'offline_access',
  'https://outlook.office.com/IMAP.AccessAsUser.All',
  'https://outlook.office.com/SMTP.Send',
];

/// Microsoft Graph (sending where the tenant switched SMTP off; omamail's calendar): a second
/// consent, as Microsoft refuses two resources in one sign-in (AADSTS28000).
const microsoftGraphScopes = [
  'https://graph.microsoft.com/Mail.Send',
  'https://graph.microsoft.com/Calendars.ReadWrite',
];
const microsoftGraphSignInScopes = ['openid', 'profile', 'email', 'offline_access', ...microsoftGraphScopes];

/// The Microsoft pages of the one-time setup.
const microsoftAppRegistrationsUrl = 'https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade';
const outlookImapHelpUrl = 'https://support.microsoft.com/en-us/outlook/pop-imap-and-smtp-settings-for-outlook-com';
const outlookImapSettingsUrl = 'https://outlook.live.com/mail/0/options/mail/forwarding';

final _microsoftClientId = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', caseSensitive: false);
bool validMicrosoftClientId(String value) => _microsoftClientId.hasMatch(value.trim());

/// The tenant a sign-in is addressed to: `consumers` (personal accounts) or `organizations` (work
/// or school; Microsoft finds the tenant from the address).
String microsoftTenant({required bool work}) => work ? 'organizations' : 'consumers';

/// The IMAP/SMTP block of an Outlook registry entry (omamail's Outlook.settings; the backend
/// fixes the servers itself, it reads only `tenant` and `send`).
Map<String, Object?> outlookSettings(String email, {required bool work, bool graphSend = false}) => {
      'imapHost': 'outlook.office365.com',
      'imapPort': 993,
      'smtpHost': work ? 'smtp.office365.com' : 'smtp-mail.outlook.com',
      'smtpPort': 587,
      'username': email.trim(),
      'insecure': false,
      'send': work && graphSend ? 'graph' : '',
      // omamail's setup page stores '' for a personal account.
      'tenant': work ? 'organizations' : '',
    };

String formBody(Map<String, String> fields) => fields.entries.map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}').join('&');

String deviceAuthorizationBody(String clientId, List<String> scopes) => formBody({'client_id': clientId.trim(), 'scope': scopes.join(' ')});

String deviceTokenBody(String clientId, String deviceCode) =>
    formBody({'client_id': clientId.trim(), 'grant_type': 'urn:ietf:params:oauth:grant-type:device_code', 'device_code': deviceCode});

/// The page Microsoft sends people to, when it is one of Microsoft's own (else '').
String microsoftVerificationUri(String value) {
  final text = value.trim();
  final m = RegExp(r'^https://([^/:?#]+)(?::443)?(?:[/?#]|$)', caseSensitive: false).firstMatch(text);
  if (m == null) return '';
  final host = m[1]!.toLowerCase();
  return const {'microsoft.com', 'www.microsoft.com', 'login.microsoft.com', 'login.microsoftonline.com'}.contains(host) ? text : '';
}

/// A code to enter on Microsoft's page.
final class DeviceCode {
  const DeviceCode({required this.deviceCode, required this.userCode, required this.verificationUri, required this.expiresIn, required this.interval, this.graph = false});
  final String deviceCode, userCode, verificationUri;
  final int expiresIn, interval;

  /// The second code (Microsoft Graph), not the mail sign-in.
  final bool graph;
}

Map<String, dynamic>? _json(String text) {
  try {
    final v = jsonDecode(text);
    return v is Map ? Map<String, dynamic>.from(v) : null;
  } on FormatException {
    return null;
  }
}

/// A Microsoft error answer as one of the setup's codes (never Microsoft's own text).
String microsoftProblem(Map<String, dynamic>? payload) {
  final code = '${payload?['error'] ?? ''}';
  final detail = '${payload?['error_description'] ?? ''}';
  final codes = [for (final c in payload?['error_codes'] is List ? payload!['error_codes'] as List : const []) '$c'];
  bool aadsts(String n) => codes.contains(n) || detail.contains('AADSTS$n');
  if (code == 'authorization_declined' || code == 'access_denied') return 'signin_declined';
  if (code == 'expired_token' || code == 'bad_verification_code') return 'microsoft_code_expired';
  if (aadsts('7000218')) return 'microsoft_public_client_off';
  if (aadsts('700016')) return 'microsoft_client_unknown';
  if (aadsts('50020') || aadsts('50194') || aadsts('9002331') || aadsts('70002')) return 'microsoft_account_type';
  if (code == 'invalid_client' || code == 'unauthorized_client') return 'microsoft_client_refused';
  if (code == 'invalid_scope') return 'microsoft_scope_refused';
  return 'microsoft_failed';
}

/// The device-code answer, or a [SetupProblem].
DeviceCode parseDeviceResponse(int status, String body, {bool graph = false}) {
  final payload = _json(body);
  final uri = microsoftVerificationUri('${payload?['verification_uri'] ?? ''}');
  if (status < 200 || status >= 300 || payload == null || '${payload['device_code'] ?? ''}'.isEmpty || '${payload['user_code'] ?? ''}'.isEmpty || uri.isEmpty) {
    throw SetupProblem(payload == null || status == 0 ? 'microsoft_unreachable' : microsoftProblem(payload));
  }
  int number(Object? v, int fallback) => v is num ? v.toInt() : (int.tryParse('$v') ?? fallback);
  return DeviceCode(
    deviceCode: '${payload['device_code']}',
    userCode: '${payload['user_code']}',
    verificationUri: uri,
    expiresIn: number(payload['expires_in'], 900).clamp(60, 3600),
    interval: number(payload['interval'], 5).clamp(5, 60),
    graph: graph,
  );
}

/// A token answer of Microsoft's: [pending] (keep polling, [slowDown] = wait 5 s more), a
/// [problem] code, or the tokens.
final class MicrosoftToken {
  MicrosoftToken._({this.pending = false, this.slowDown = false, this.problem = '', this.accessToken = '', this.refreshToken = '', this.scope = '', this.idToken = '', this.consentRequired = false});
  final bool pending, slowDown, consentRequired;
  final String problem, accessToken, refreshToken, scope, idToken;
  bool get ok => !pending && problem.isEmpty;
}

/// Microsoft's answer to an exchange for a resource not consented to yet (AADSTS65001).
bool microsoftConsentRequired(Map<String, dynamic>? payload) {
  if (payload == null) return false;
  final code = '${payload['error'] ?? ''}';
  if (code != 'invalid_grant' && code != 'interaction_required') return false;
  if ('${payload['suberror'] ?? ''}' == 'consent_required') return true;
  final codes = payload['error_codes'] is List ? payload['error_codes'] as List : const [];
  if (codes.any((c) => '$c' == '65001')) return true;
  return '${payload['error_description'] ?? ''}'.contains('AADSTS65001');
}

MicrosoftToken parseTokenResponse(int status, String body) {
  final payload = _json(body);
  final code = '${payload?['error'] ?? ''}';
  if (code == 'authorization_pending' || code == 'slow_down') return MicrosoftToken._(pending: true, slowDown: code == 'slow_down');
  final access = '${payload?['access_token'] ?? ''}';
  if (status < 200 || status >= 300 || payload == null || access.isEmpty) {
    return MicrosoftToken._(problem: payload == null || status == 0 ? 'microsoft_unreachable' : microsoftProblem(payload), consentRequired: microsoftConsentRequired(payload));
  }
  return MicrosoftToken._(
    accessToken: access,
    refreshToken: '${payload['refresh_token'] ?? ''}',
    scope: '${payload['scope'] ?? ''}',
    idToken: '${payload['id_token'] ?? ''}',
  );
}

/// Whether a token answer lists [scope], by its full or its short name. An answer that lists
/// none says nothing and counts as granted (a missing permission is refused where it is used).
bool scopeListed(String granted, String scope) {
  final text = granted.trim().toLowerCase();
  if (text.isEmpty) return true;
  final have = text.split(RegExp(r'\s+'));
  final full = scope.toLowerCase();
  return have.contains(full) || have.contains(full.substring(full.lastIndexOf('/') + 1));
}

List<String> missingMailScopes(String granted) => [
      for (final s in microsoftScopes)
        if (s != 'openid' && s != 'offline_access' && !scopeListed(granted, s)) s,
    ];

/// The claims of an id token (read for the name only: it authorises nothing).
Map<String, dynamic>? idTokenClaims(String idToken) {
  final parts = idToken.split('.');
  if (parts.length < 2) return null;
  try {
    return _json(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
  } on FormatException {
    return null;
  }
}

/// Who entered the code, lower case, or ''.
String signedInAs(String idToken) {
  final claims = idTokenClaims(idToken);
  if (claims == null) return '';
  for (final name in ['preferred_username', 'email', 'upn']) {
    final v = '${claims[name] ?? ''}'.trim().toLowerCase();
    if (v.isNotEmpty) return v;
  }
  return '';
}

/// The account by tenant and object id (what does not change with a rename), or ''.
String microsoftAccountKey(String idToken) {
  final claims = idTokenClaims(idToken);
  final tid = '${claims?['tid'] ?? ''}'.trim(), oid = '${claims?['oid'] ?? ''}'.trim();
  return tid.isNotEmpty && oid.isNotEmpty ? '$tid/$oid' : '';
}

/// Whether [idToken] names the mailbox's own account: by id where the mail sign-in's is known,
/// else by name against [email]; a token that names nobody cannot be told and passes.
bool sameMicrosoftAccount(String idToken, String email, String mailKey) {
  if (mailKey.isNotEmpty) return microsoftAccountKey(idToken) == mailKey;
  final who = signedInAs(idToken);
  return who.isEmpty || who == email.trim().toLowerCase();
}

// --- where the clients are kept ------------------------------------------------------------------

/// The Google clients and the last Microsoft client ID, so a second account does not ask again.
abstract interface class OAuthClientStore {
  /// The client [accountId] signed in with, else the last one used, else null.
  GoogleClient? googleClient([String accountId = '']);

  /// Remembers [client] for [accountId] (and as the last one used).
  void saveGoogleClient(String accountId, GoogleClient client);

  String get microsoftClientId;
  set microsoftClientId(String value);
}

/// In memory (tests, or no backend folder).
final class MemoryOAuthClientStore implements OAuthClientStore {
  final google = <String, GoogleClient>{};
  GoogleClient? last;
  @override
  String microsoftClientId = '';

  @override
  GoogleClient? googleClient([String accountId = '']) => google[accountId.trim().toLowerCase()] ?? last;

  @override
  void saveGoogleClient(String accountId, GoogleClient client) {
    google[accountId.trim().toLowerCase()] = client;
    last = client;
  }
}

/// omamail's own place for Google clients: `credentials.json` in the backend's config folder
/// (`~/.config/maprisma-mail/omamail/`, 0600 in a 0700 folder; never settings.json, which is not
/// private). Format as omamail's Credentials.serialize: `{"version":2,"accounts":[{"id":
/// "<address>","installed":{…}}]}` (a downloaded `{"installed":…}` file is read too). The
/// backend reads it for every token refresh (src/providers/gmail_credentials.rs: the account's
/// own entry, else the first one); the entry used last is kept first. The Microsoft client ID
/// is not a secret (a public client): it goes into Mail's settings.json.
final class FileOAuthClientStore implements OAuthClientStore {
  FileOAuthClientStore({required this.backendConfig, required this.settings});
  final String backendConfig;
  final SettingsStore settings;

  String get file => p.join(backendConfig, 'credentials.json');

  List<({String id, GoogleClient client})> _entries() {
    final text = readRegularNoFollow(file, maxBytes: 1024 * 1024).trim();
    if (text.isEmpty) return [];
    Object? raw;
    try {
      raw = jsonDecode(text);
    } on FormatException {
      return [];
    }
    if (raw is! Map) return [];
    if (raw['accounts'] is List) {
      final out = <({String id, GoogleClient client})>[];
      for (final e in raw['accounts'] as List) {
        final client = _clientFromObject(e);
        if (client == null || e is! Map) continue;
        final id = (e['id'] is String ? e['id'] as String : '').trim().toLowerCase();
        if (out.any((x) => x.id == id)) continue;
        out.add((id: id, client: client));
      }
      return out;
    }
    final single = _clientFromObject(raw);
    return single == null ? [] : [(id: '', client: single)];
  }

  @override
  GoogleClient? googleClient([String accountId = '']) {
    final entries = _entries();
    final id = accountId.trim().toLowerCase();
    for (final e in entries) {
      if (id.isNotEmpty && e.id == id) return e.client;
    }
    return entries.isEmpty ? null : entries.first.client;
  }

  @override
  void saveGoogleClient(String accountId, GoogleClient client) {
    final id = accountId.trim().toLowerCase();
    final entries = [for (final e in _entries()) if (e.id != id) e];
    final next = [(id: id, client: client), ...entries];
    final json = jsonEncode({
      'version': 2,
      'accounts': [for (final e in next) {'id': e.id, 'installed': e.client.installed()}],
    });
    final folder = PrivateFolder.open(backendConfig);
    try {
      folder.replace('credentials.json', utf8.encode(json));
    } finally {
      folder.close();
    }
  }

  @override
  String get microsoftClientId => '${settings.read()['microsoft_client_id'] ?? ''}';

  @override
  set microsoftClientId(String value) => settings.set('microsoft_client_id', value.trim());
}
