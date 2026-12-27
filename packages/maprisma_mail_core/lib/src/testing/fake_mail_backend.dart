/// An in-memory stand-in for `omamail serve` with omamail's answer shapes, for the controller
/// tests, the widget tests and the offscreen screenshots (no process, no network, no keyring).
library;

import 'dart:async';
import 'dart:convert';

import '../api.dart';
import '../rpc/client.dart';
import '../rpc/wire.dart';

final class FakeMessage {
  FakeMessage({
    required this.id,
    required this.subject,
    required this.fromName,
    required this.fromEmail,
    required this.body,
    this.html,
    this.unread = true,
    this.starred = false,
    this.minutesAgo = 10,
    this.to = 'me@example.org',
    this.cc = '',
    this.bcc = '',
    this.messageId = '',
    this.inReplyTo = '',
    this.images = const [],
    this.files = const {},
    this.replyToEmail = '',
    this.replyToName = '',
    this.headers = const [],
    this.links = const [],
    this.unsubscribe,
  });
  final String id, subject, fromName, fromEmail, body, to, cc, bcc, replyToEmail, replyToName;

  /// Optional `List-Unsubscribe` payload (`{'urls': [...], 'mailto': [...], 'oneClick': true}`).
  final Map<String, Object?>? unsubscribe;

  /// Optional RFC 5322 headers (`[{'name': ..., 'value': ...}]`) returned in `reader.open`.
  final List<Map<String, String>> headers;

  /// Optional extra links `(anchorText, href)` included in the rendered document tree.
  final List<(String, String)> links;

  /// Attachments: file name → bytes.
  final Map<String, List<int>> files;
  final String? html;
  bool unread, starred;
  int minutesAgo;
  String messageId, inReplyTo;
  final List<String> images;
}

final class FakeMailBackend implements RpcCaller {
  FakeMailBackend({List<Map<String, Object?>>? accounts, Map<String, Map<String, List<FakeMessage>>>? folders, DateTime? now})
      : now = now ?? DateTime(2026, 11, 13, 12),
        registry = {
          'version': 1,
          'activeId': '',
          'accounts': accounts ?? [],
        },
        folders = folders ?? {};

  final DateTime now;
  Map<String, Object?> registry;
  int _revision = 0, _composed = 0, _draftSeq = 0;

  /// accountId → folder key (inbox, sent, archive, trash, …) → messages, newest first.
  final Map<String, Map<String, List<FakeMessage>>> folders;
  final secrets = <String, String>{};
  final calls = <String>[];
  final callParams = <Map<String, Object?>>[];
  final outbox = <String, List<Map<String, dynamic>>>{};
  final sentRaw = <String>[];
  final unsubscribedUrls = <String>[];

  /// Local files `attachment.read` reads (path → bytes); `attachment.store` writes into [stored].
  final localFiles = <String, List<int>>{};
  final stored = <String, List<int>>{};

  /// The last `message.compose` fields (what a send carried).
  Map<String, dynamic> lastComposed = const {};

  /// Methods that answer with this error code (a failing server).
  final failing = <String, String>{};

  /// Methods that do their work but whose answer is lost (the caller sees a timeout), as many
  /// times as the count says.
  final losingReplies = <String, int>{};

  /// Calls wait for this before answering (null: at once) — a slow server.
  Completer<void>? gate;

  /// Methods that fail with this code once, after the [gate] (a slow request that fails).
  final throwAfterGate = <String, String>{};

  /// A password the fake IMAP/JMAP server accepts (others: mail_auth_failed).
  String acceptedSecret = 'app-password';

  /// The JSON-RPC error `data` a refused sign-in carries (a server's own words; omamail 0.11
  /// sends none, so null by default).
  Object? refusalData;

  // --- OAuth (no Google or Microsoft: answers in their shapes) ---------------------------------
  /// The address Google's profile names after a sign-in.
  String googleEmail = 'me@gmail.com';

  /// auth.poll answers pending this many times before the flow finishes.
  int googlePendingPolls = 1;

  /// auth.poll fails with this code instead of finishing (e.g. auth_missing_scope).
  String? googlePollError;

  /// The token endpoint's error for the code exchange (e.g. invalid_client): status 400.
  String? googleTokenError;

  /// Loopback ports already taken (auth.begin: auth_port_unavailable).
  final busyPorts = <int>{};

  /// Running Google flows (id → polls left) and the ones cancelled.
  final googleFlows = <String, int>{};
  final cancelledFlows = <String>[];
  int _flows = 0;

  /// Who enters Microsoft's code (the id token's preferred_username), and their object id.
  String microsoftUser = 'me@outlook.com';
  String microsoftObjectId = 'oid-1';

  /// The token endpoint answers authorization_pending this many times per code.
  int microsoftPendingPolls = 1;

  /// The token endpoint's error instead of tokens (e.g. invalid_client, expired_token).
  String? microsoftTokenError;
  String microsoftErrorDescription = '';

  /// The device-code endpoint's error (e.g. invalid_client with AADSTS7000218).
  String? microsoftDeviceError;

  /// The scopes the mail grant lists ('' = Microsoft's usual full names).
  String? microsoftMailScope;

  /// Outlook's IMAP refuses the token (IMAP switched off in Outlook.com).
  bool outlookImapOff = false;

  /// Microsoft Graph has its consent (auth.token resource graph works).
  bool graphConsented = false;

  /// The codes handed out (by device code) and how often each was polled.
  final deviceCodes = <String, ({bool graph, int polls})>{};
  final _notes = StreamController<RpcNotification>.broadcast(sync: true);
  Stream<RpcNotification> get notifications => _notes.stream;

  /// Sends queued mail now (as the outbox timer would).
  void deliverDue() {
    outbox.forEach((account, entries) {
      for (final e in entries) {
        if (e['state'] == 'queued') {
          e['state'] = 'sent';
          sentRaw.add(e['payload']['raw'] as String);
          final decoded = utf8.decode(base64Url.decode(base64Url.normalize(e['payload']['raw'] as String)));
          final subject = RegExp(r'^Subject: (.*)$', multiLine: true).firstMatch(decoded)?.group(1)?.trim() ?? '';
          (folders[account] ??= {}).putIfAbsent('sent', () => []).insert(0, FakeMessage(id: 'sent-${sentRaw.length}', subject: subject, fromName: 'Me', fromEmail: 'me@example.org', body: decoded, unread: false, minutesAgo: 0));
          final draftId = asText(asMap(e['payload'])['draftId']);
          if (draftId.isNotEmpty) {
            folders[account]?['drafts']?.removeWhere((m) => m.id == draftId);
          }
        }
      }
      _notes.add(RpcNotification('outbox.changed', {'accountId': account, 'revision': ++_revision, 'entries': entries}));
    });
  }

  void notify(String method, Map<String, Object?> params) => _notes.add(RpcNotification(method, params));

  /// The Google client of each flow (auth.begin's clientId).
  final flowClients = <String, String>{};
  void _storeGoogleGrant(String flow) => secrets['google-refresh-token/${googleEmail.toLowerCase()}/${flowClients[flow]}'] = 'google-refresh';

  /// Runs before each answer (a test acting while a call is on its way, e.g. a Cancel).
  void Function(String method)? beforeAnswer;

  /// kind/accountId, plus /clientId for the OAuth refresh tokens.
  static String _secretKey(Map<String, Object?> p) => '${p['kind']}/${p['accountId']}${p['clientId'] != null ? '/${p['clientId']}' : ''}';

  String _id(Map<String, dynamic> a) {
    final provider = asText(a['provider']);
    final email = asText(a['email']).toLowerCase();
    return provider.isEmpty || provider == 'gmail' ? email : '$provider:$email';
  }

  Map<String, Object?> summary(String accountId, String folder, FakeMessage m) {
    final at = now.subtract(Duration(minutes: m.minutesAgo));
    final labels = [if (m.unread) 'UNREAD', if (m.starred) 'STARRED', if (folder == 'inbox') 'INBOX', if (folder == 'sent') 'SENT'];
    String two(int n) => n.toString().padLeft(2, '0');
    return {
      'id': m.id,
      'subject': m.subject,
      'snippet': m.body.replaceAll('\n', ' ').substring(0, m.body.length.clamp(0, 120)),
      'from': {'display': m.fromName, 'name': m.fromName, 'email': m.fromEmail},
      'replyTo': {'display': m.replyToName, 'name': m.replyToName, 'email': m.replyToEmail},
      'to': m.to.trim().isEmpty
          ? const []
          : [for (final addr in m.to.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty)) {'display': addr == 'me@example.org' ? 'Me' : addr, 'name': addr == 'me@example.org' ? 'Me' : '', 'email': addr}],
      'cc': m.cc.trim().isEmpty
          ? const []
          : [for (final addr in m.cc.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty)) {'display': addr, 'name': '', 'email': addr}],
      'bcc': m.bcc.trim().isEmpty
          ? const []
          : [for (final addr in m.bcc.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty)) {'display': addr, 'name': '', 'email': addr}],
      'date': at.toUtc().toIso8601String(),
      'time': m.minutesAgo < 60 ? '${m.minutesAgo}m' : '${two(at.hour)}:${two(at.minute)}',
      'fullTime': 'Nov ${at.day}, ${at.year} ${two(at.hour)}:${two(at.minute)}',
      'labelIds': labels,
      'unread': m.unread,
      'starred': m.starred,
      'messageId': m.messageId.isEmpty ? '<${m.id}@example.org>' : m.messageId,
      'inReplyTo': m.inReplyTo,
      'threadId': m.id,
      'thread': {'id': m.id, 'memberIds': [], 'count': 0, 'unread': false, 'flagged': false},
      'isSent': folder == 'sent',
      'isDraft': folder == 'drafts',
      'inInbox': folder == 'inbox',
    };
  }

  (String, FakeMessage)? _find(String accountId, String id) {
    for (final e in (folders[accountId] ?? {}).entries) {
      for (final m in e.value) {
        if (m.id == id) return (e.key, m);
      }
    }
    return null;
  }

  Map<String, Object?> _node(String name, List<Object?> children, [Map<String, String> attrs = const {}]) => {
        'type': 'element',
        'name': name,
        'attrs': [for (final e in attrs.entries) {'name': e.key, 'value': e.value}],
        'children': children,
        'selfClosing': false,
      };
  Map<String, Object?> _text(String t) => {'type': 'text', 'text': t};

  Map<String, Object?> _document(FakeMessage m, bool images) {
    final paragraphs = [for (final p in m.body.split('\n\n')) _node('p', [_text(p)])];
    return {
      'type': 'root',
      'children': [
        ...paragraphs,
        for (final _ in m.images)
          images ? _node('img', [], {'src': 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'alt': 'Picture'}) : _node('p', [_text('Picture')]),
        if (m.links.isEmpty)
          _node('p', [_node('a', [_text('Open the report')], {'href': 'https://example.org/report'})])
        else
          for (final (label, href) in m.links)
            _node('p', [_node('a', [_text(label)], {'href': href})]),
      ],
    };
  }

  @override
  Future<Object?> call(String method, [Map<String, Object?> params = const {}, Duration? timeout]) async {
    calls.add(method);
    callParams.add(params);
    await Future<void>.delayed(Duration.zero);
    final fail = failing[method];
    if (fail != null) throw RpcError(-32000, fail, method);
    final wait = gate;
    if (wait != null) {
      await wait.future;
      final late = throwAfterGate.remove(method);
      if (late != null) throw RpcError(-32000, late, method);
    }
    beforeAnswer?.call(method);
    final result = _answer(method, params);
    final lose = losingReplies[method] ?? 0;
    if (lose > 0) {
      losingReplies[method] = lose - 1;
      throw RpcError(RpcError.timeout, 'rpc_timeout', method);
    }
    return result;
  }

  Object? _answer(String method, Map<String, Object?> params) {
    final accounts = [for (final a in registry['accounts'] as List) Map<String, dynamic>.from(a as Map)];
    switch (method) {
      case 'system.info':
        return {'name': 'omamail', 'version': '0.11.0', 'protocol': 1, 'apiVersion': 7, 'methods': []};
      case 'providers.snapshot':
        Map<String, Object?> p(bool threads, {bool spam = false}) => {
              'capabilities': {'archive': true, 'star': true, 'search': true, 'send': true, 'move': !threads, 'spam': spam, 'threads': threads, 'conversations': threads},
              'queries': {
                'inbox': 'folder:INBOX', 'unread': 'folder:INBOX UNSEEN', 'starred': 'folder:INBOX FLAGGED', 'sent': 'folder:\\Sent',
                'drafts': 'folder:\\Drafts', 'archive': 'folder:\\Archive', 'spam': 'folder:\\Junk', 'trash': 'folder:\\Trash',
              },
              'nativeSync': true,
            };
        // Gmail as omamail's: labels, no Archive mailbox (archive takes INBOX away).
        final gmail = p(true, spam: true);
        (gmail['queries'] as Map).remove('archive');
        (gmail['queries'] as Map)['inbox'] = 'in:inbox';
        (gmail['queries'] as Map)['unread'] = 'in:inbox is:unread';
        final outlook = p(false);
        (outlook['capabilities'] as Map)['move'] = true;
        return {'imap': p(false), 'jmap': p(true, spam: true), 'gmail': gmail, 'outlook': outlook, 'hey': p(false)};
      case 'accounts.list':
        return {
          'accounts': [for (final a in accounts) {'id': _id(a), 'email': a['email'], 'provider': a['provider'] ?? 'gmail', 'label': a['label'] ?? '', 'pending': false}],
          'activeId': registry['activeId'] ?? '',
        };
      case 'accounts.read':
        return {'registry': registry, 'revision': 'r$_revision'};
      case 'accounts.save':
        if (params['revision'] != 'r$_revision') throw RpcError(-32000, 'accounts_conflict', method);
        registry = Map<String, Object?>.from(params['registry'] as Map);
        _revision++;
        for (final a in registry['accounts'] as List) {
          folders.putIfAbsent(_id(Map<String, dynamic>.from(a as Map)), () => {'inbox': []});
        }
        return {'revision': 'r$_revision'};
      case 'credentials.put':
        secrets[_secretKey(params)] = params['secret'] as String;
        return {'stored': true};
      case 'credentials.get':
        final secret = secrets[_secretKey(params)];
        return secret == null ? {'found': false} : {'found': true, 'secret': secret};
      case 'credentials.delete':
        secrets.remove(_secretKey(params));
        return {'deleted': true};
      case 'auth.begin':
        if (asText(params['clientId']).isEmpty || params['port'] is! int) throw RpcError(-32000, 'invalid_params', method);
        if (busyPorts.contains(params['port'])) throw RpcError(-32000, 'auth_port_unavailable', method);
        final flow = 'flow-${++_flows}';
        googleFlows[flow] = googlePendingPolls;
        flowClients[flow] = asText(params['clientId']);
        return {'id': flow, 'url': 'https://accounts.google.com/o/oauth2/v2/auth?client_id=${Uri.encodeQueryComponent(asText(params['clientId']))}&redirect_uri=http%3A%2F%2F127.0.0.1%3A${params['port']}%2Foauth2callback'};
      case 'auth.poll':
        final flow = asText(params['id']);
        final left = googleFlows[flow];
        if (left == null) throw RpcError(-32000, 'auth_flow_missing', method);
        if (left > 0) {
          googleFlows[flow] = left - 1;
          // The browser came back after this poll: the backend stores the grant at once,
          // before the next poll tells the app (omamail's finish_google).
          if (left == 1 && googlePollError == null && googleTokenError == null) _storeGoogleGrant(flow);
          return {'pending': true};
        }
        googleFlows.remove(flow);
        final pollError = googlePollError;
        if (pollError != null) throw RpcError(-32000, pollError, method);
        final tokenError = googleTokenError;
        if (tokenError != null) return {'status': 400, 'body': jsonEncode({'error': tokenError})};
        _storeGoogleGrant(flow);
        return {
          'status': 200,
          'body': jsonEncode({'access_token': 'google-access', 'expires_in': 3599, 'scope': 'https://www.googleapis.com/auth/gmail.modify https://www.googleapis.com/auth/gmail.send', 'token_type': 'Bearer'}),
          'profile': {'emailAddress': googleEmail, 'messagesTotal': 1, 'threadsTotal': 1, 'historyId': '1'},
        };
      case 'auth.cancel':
        final flow = asText(params['id']);
        if (googleFlows.remove(flow) == null) throw RpcError(-32000, 'auth_flow_missing', method);
        cancelledFlows.add(flow);
        return {'cancelled': true};
      case 'auth.form':
        final body = Uri.splitQueryString(asText(params['body']));
        if (params['provider'] != 'outlook' || !const {'device', 'token'}.contains(params['endpoint'])) throw RpcError(-32602, 'invalid_params', method);
        if (params['endpoint'] == 'device') {
          final deviceError = microsoftDeviceError;
          if (deviceError != null) return {'status': 400, 'body': jsonEncode({'error': deviceError, 'error_description': microsoftErrorDescription})};
          final code = 'device-${deviceCodes.length + 1}';
          deviceCodes[code] = (graph: (body['scope'] ?? '').contains('graph.microsoft.com'), polls: 0);
          return {
            'status': 200,
            'body': jsonEncode({'device_code': code, 'user_code': 'ABCD-${1000 + deviceCodes.length}', 'verification_uri': 'https://microsoft.com/devicelogin', 'expires_in': 900, 'interval': 5, 'message': 'To sign in, …'}),
          };
        }
        final code = body['device_code'] ?? '';
        final known = deviceCodes[code];
        if (known == null) return {'status': 400, 'body': jsonEncode({'error': 'bad_verification_code'})};
        deviceCodes[code] = (graph: known.graph, polls: known.polls + 1);
        if (known.polls < microsoftPendingPolls) return {'status': 400, 'body': jsonEncode({'error': 'authorization_pending'})};
        final tokenError = microsoftTokenError;
        if (tokenError != null) return {'status': 400, 'body': jsonEncode({'error': tokenError, 'error_description': microsoftErrorDescription})};
        String part(Map<String, Object?> m) => base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
        final idToken = '${part({'alg': 'none'})}.${part({'preferred_username': microsoftUser, 'tid': 'tenant-1', 'oid': microsoftObjectId})}.';
        if (known.graph) graphConsented = true;
        return {
          'status': 200,
          'body': jsonEncode({
            'token_type': 'Bearer',
            'access_token': known.graph ? 'ms-graph-access' : 'ms-access',
            'refresh_token': known.graph ? 'ms-graph-refresh' : 'ms-refresh',
            'expires_in': 3600,
            'scope': known.graph ? 'https://graph.microsoft.com/Mail.Send https://graph.microsoft.com/Calendars.ReadWrite' : (microsoftMailScope ?? 'https://outlook.office.com/IMAP.AccessAsUser.All https://outlook.office.com/SMTP.Send'),
            'id_token': idToken,
          }),
        };
      case 'auth.store' || 'auth.clear':
        final id = asText(params['accountId']);
        final entry = accounts.where((a) => _id(a) == id && a['provider'] == 'outlook').firstOrNull;
        if (entry == null) throw RpcError(-32000, 'auth_account_missing', method);
        if (entry['clientId'] != params['clientId']) throw RpcError(-32000, 'auth_client_invalid', method);
        final key = 'outlook-refresh-token/$id/${params['clientId']}';
        if (method == 'auth.clear') {
          secrets.remove(key);
          return {'saved': false, 'cleared': true};
        }
        secrets[key] = asText(params['token']);
        return {'saved': true, 'cleared': false};
      case 'auth.token':
        final id = asText(params['accountId']);
        if (!secrets.containsKey('outlook-refresh-token/$id/${accounts.where((a) => _id(a) == id).firstOrNull?['clientId']}')) throw RpcError(-32000, 'auth_signed_out', method);
        if (params['resource'] == 'graph') {
          if (!graphConsented) throw RpcError(-32000, 'auth_consent_required', method);
          return {'access_token': 'ms-graph-access', 'expires_in': 60, 'scope': 'https://graph.microsoft.com/Mail.Send https://graph.microsoft.com/Calendars.ReadWrite'};
        }
        return {'access_token': 'ms-access', 'expires_in': 60, 'scope': 'https://outlook.office.com/IMAP.AccessAsUser.All https://outlook.office.com/SMTP.Send'};
      case 'auth.invalidate' || 'gmail.invalidate':
        return {'invalidated': true};
      case 'imap.request':
        if (params['oauth'] == true) {
          if (outlookImapOff || params['credential'] != 'ms-access') throw RpcError(-32000, 'mail_auth_failed', method);
          return {'data': ''};
        }
        final credential = params['credential'] as String;
        if (!credential.endsWith(':$acceptedSecret')) throw RpcError(-32000, 'mail_auth_failed', method, refusalData);
        return {'data': ''};
      case 'jmap.verify':
        if (params['secret'] != acceptedSecret) throw RpcError(-32000, 'jmap_unauthorized', method, refusalData);
        return {'sessionUrl': 'https://api.example.org/jmap/session', 'authScheme': 'basic', 'accountId': 'u1', 'mailboxes': []};
      case 'mail.watch' || 'mail.snapshot':
        final id = asText(params['accountId']);
        final count = (folders[id]?['inbox'] ?? []).where((m) => m.unread).length;
        return {'accountId': id, 'estimate': count, 'checkedAt': 1, 'error': '', 'messages': [], 'sequence': 1};
      case 'mail.check' || 'mail.unwatch' || 'reader.cancel' || 'cache.bodyClear':
        return {'ok': true};
      case 'mail.list':
        final id = asText(params['account']);
        final box = asText(params['mailbox']);
        final q = asText(params['query']).toLowerCase();
        var list = switch (box) {
          'unread' => [for (final m in folders[id]?['inbox'] ?? <FakeMessage>[]) if (m.unread) m],
          'starred' => [for (final m in folders[id]?['inbox'] ?? <FakeMessage>[]) if (m.starred) m],
          _ => folders[id]?[box] ?? <FakeMessage>[],
        };
        if (q.isNotEmpty) list = [for (final m in list) if ('${m.subject} ${m.body} ${m.fromName}'.toLowerCase().contains(q)) m];
        final folder = box == 'unread' || box == 'starred' ? 'inbox' : box;
        return {'accountId': id, 'mailbox': box, 'messages': [for (final m in list) summary(id, folder, m)], 'nextPageToken': '', 'estimate': list.length};
      case 'reader.open' || 'reader.render':
        final id = asText(params['accountId']);
        final found = _find(id, asText(params['id']));
        if (found == null) throw RpcError(-32000, 'reader_not_found', method);
        final (folder, m) = found;
        final images = (params['options'] as Map?)?['allowRemoteImages'] == true;
        final doc = _document(m, images);
        final render = {
          'document': doc,
          'reader': {'document': doc, 'empty': false, 'images': images ? m.images.length : 0, 'blockedImages': images ? 0 : m.images.length, 'tooHeavy': false},
          'blockedImages': images ? 0 : m.images.length,
          'remoteImageSources': m.images,
          'remoteImages': m.images.length,
          'revision': 'rev-${m.id}-$images',
        };
        if (method == 'reader.render') return {'nativeRender': render};
        return {
          'id': m.id,
          'hasHtml': m.html != null,
          'readerKey': '1',
          'payload': {
            'mimeType': 'multipart/mixed',
            'headers': m.headers,
            'parts': const [],
          },
          'nativeSummary': summary(id, folder, m),
          'nativeContent': {
            'body': {'text': m.body, 'source': 'plain', 'bodyDirection': 'ltr'},
            'attachments': [
              for (final f in m.files.entries) {'filename': f.key, 'mimeType': f.key.endsWith('.pdf') ? 'application/pdf' : 'application/octet-stream', 'size': f.value.length, 'attachmentId': 'att-${f.key}'},
            ],
          },
          'nativeRender': render,
          if (m.unsubscribe != null) 'unsubscribe': m.unsubscribe,
        };
      case 'mail.read':
        final id = asText(params['account']);
        final found = _find(id, asText(params['id']));
        if (found == null) throw RpcError(-32000, 'reader_not_found', method);
        final (folder, m) = found;
        return {
          'accountId': id,
          'message': {
            'summary': summary(id, folder, m),
            if (m.unsubscribe != null) 'unsubscribe': m.unsubscribe,
          },
        };
      case 'public.image':
        return {'data': 'data:image/png;base64,iVBORw0KGgo='};
      case 'public.unsubscribe':
        unsubscribedUrls.add(asText(params['url']));
        return {'ok': true};
      case 'mail.act':
        final id = asText(params['account']);
        final op = asText(params['operation']);
        final ids = [for (final x in params['ids'] as List) '$x'];
        for (final target in ids) {
          final found = _find(id, target);
          if (found == null) continue;
          final (folder, m) = found;
          switch (op) {
            case 'read':
              m.unread = false;
            case 'unread':
              m.unread = true;
            case 'star':
              m.starred = true;
            case 'unstar':
              m.starred = false;
            case 'archive' || 'trash' || 'spam':
              folders[id]![folder]!.remove(m);
              folders[id]!.putIfAbsent(op, () => []).insert(0, m);
          }
        }
        return {'accountId': id, 'operation': op, 'dryRun': false, 'executed': true, 'requestedIds': ids, 'targetIds': ids, 'succeededIds': ids, 'failedIds': []};
      case 'imap.folders':
        return {'folders': [{'id': 'INBOX'}, {'id': 'Projects'}, {'id': 'Receipts'}], 'special': {}, 'capabilities': ['IMAP4rev1', 'UIDPLUS'], 'labels': []};
      case 'imap.modify':
        final id = asText(params['accountId']);
        final rawDest = asText((params['addLabelIds'] as List).first);
        final dest = switch (rawDest.toUpperCase()) {
          'SPAM' => 'spam',
          'INBOX' => 'inbox',
          'TRASH' => 'trash',
          _ => rawDest,
        };
        for (final target in params['ids'] as List) {
          final found = _find(id, '$target');
          if (found == null) continue;
          folders[id]![found.$1]!.remove(found.$2);
          folders[id]!.putIfAbsent(dest, () => []).insert(0, found.$2);
        }
        return {'ok': true};
      case 'gmail.batchModify' || 'jmap.batchModify':
        final id = asText(params['accountId']);
        final added = [for (final x in asList(params['addLabelIds'])) asText(x).toUpperCase()];
        final dest = added.contains('SPAM') ? 'spam' : (added.contains('INBOX') ? 'inbox' : '');
        if (dest.isNotEmpty) {
          for (final target in asList(params['ids'])) {
            final found = _find(id, '$target');
            if (found == null) continue;
            folders[id]![found.$1]!.remove(found.$2);
            folders[id]!.putIfAbsent(dest, () => []).insert(0, found.$2);
          }
        }
        if (method == 'gmail.batchModify') {
          final ticket = 't-${++_revision}';
          scheduleMicrotask(() => _notes.add(RpcNotification('gmail.settled', {'accountId': id, 'ticket': ticket, 'method': method, 'ok': true})));
          return {'queued': true, 'ticket': ticket};
        }
        return {'ok': true};
      case 'account.conversation':
        final thread = asMap(params['thread']);
        final ids = [for (final x in asList(thread['memberIds'])) '$x'];
        final reversed = ids.reversed.toList();
        final known = {for (final m in asList(params['messages'])) asText(asMap(m)['id']): asMap(m)};
        return {
          'thread': thread,
          'memberIds': ids,
          'caption': ids.length < 2 ? '' : '${ids.length} messages',
          'showsRail': ids.length >= 2,
          'stops': [
            for (final id in reversed)
              {'id': id, 'known': known.containsKey(id), 'open': id == params['selectedId'], 'sender': asText(asMap(known[id]?['from'])['display']), 'time': asText(known[id]?['time']), 'unread': known[id]?['unread'] == true, 'flagged': false, 'mailbox': ''},
          ],
          'navigation': {
            for (var i = 0; i < reversed.length; i++)
              reversed[i]: {'previous': i > 0 ? reversed[i - 1] : '', 'next': i + 1 < reversed.length ? reversed[i + 1] : ''},
          },
        };
      case 'message.composeText':
        final s = asMap(params['summary']);
        final quote = asText(params['body']).split('\n').map((l) => '> $l').join('\n');
        return {'body': '\n\nOn ${s['fullTime']}, ${asMap(s['from'])['display']} wrote:\n$quote', 'quote': quote, 'replySubject': 'Re: ${s['subject']}'};
      case 'imap.attachment' || 'gmail.attachment' || 'jmap.attachment':
        final att = asText(params['attachmentId']);
        for (final box in (folders[asText(params['accountId'])] ?? {}).values) {
          for (final m in box) {
            for (final f in m.files.entries) {
              if ('att-${f.key}' == att && (method == 'jmap.attachment' || m.id == asText(params['messageId']))) return {'data': base64Url.encode(f.value).replaceAll('=', '')};
            }
          }
        }
        throw RpcError(-32000, 'attachment_missing', method);
      case 'attachment.read':
        final path = asText(params['path']);
        final bytes = localFiles[path];
        if (bytes == null) throw RpcError(-32000, 'attachment_unreadable', method);
        if (bytes.length > 20 * 1024 * 1024) throw RpcError(-32000, 'attachment_too_large', method);
        return {'ok': true, 'filename': path.split('/').last, 'path': path, 'mimeType': path.endsWith('.pdf') ? 'application/pdf' : 'application/octet-stream', 'size': bytes.length, 'data': base64.encode(bytes)};
      case 'attachment.store':
        final name = asText(params['filename']);
        final open = params['open'] == true;
        if (open && (name.endsWith('.html') || name.endsWith('.sh'))) throw RpcError(-32000, 'attachment_open_refused', method);
        final dir = open ? '/run/user/1000/omamail-attachment-1-0' : '/home/me/Downloads';
        var path = '$dir/$name';
        for (var n = 2; stored.containsKey(path); n++) {
          final dot = name.lastIndexOf('.');
          path = dot > 0 ? '$dir/${name.substring(0, dot)} ($n)${name.substring(dot)}' : '$dir/$name ($n)';
        }
        stored[path] = base64.decode(base64.normalize(asText(params['data']).replaceAll('-', '+').replaceAll('_', '/')));
        return {'ok': true, 'path': path, 'open': open};
      case 'message.compose':
        final f = asMap(params['fields']);
        lastComposed = f;
        // A fresh Message-ID each time, as the real composer: the same text twice is two mails.
        final headers = [
          'From: ${f['fromName']} <${f['from']}>',
          if (asText(f['to']).isNotEmpty) 'To: ${f['to']}',
          if (asText(f['cc']).isNotEmpty) 'Cc: ${f['cc']}',
          if (asText(f['bcc']).isNotEmpty) 'Bcc: ${f['bcc']}',
          'Subject: ${f['subject']}',
          'Message-ID: <${++_composed}@fake.example>',
        ].join('\r\n');
        final text = '$headers\r\n\r\n${f['body']}';
        return {'raw': base64Url.encode(utf8.encode(text)).replaceAll('=', ''), 'draftId': asText(f['draftId'])};
      case 'imap.saveDraft':
      case 'gmail.saveDraft':
      case 'gmail.updateDraft':
      case 'jmap.saveDraft':
        final accountId = asText(params['accountId']);
        final raw = asText(params['raw']);
        final replaceId = method == 'gmail.updateDraft' ? asText(params['id']) : asText(params['draftId']);
        final decoded = utf8.decode(base64Url.decode(base64Url.normalize(raw)));
        final sep = decoded.indexOf('\r\n\r\n');
        final head = sep >= 0 ? decoded.substring(0, sep) : decoded;
        final body = sep >= 0 ? decoded.substring(sep + 4) : '';
        String hdr(String name) => RegExp('^$name: (.*)\$', multiLine: true).firstMatch(head)?.group(1)?.trim() ?? '';
        final drafts = (folders[accountId] ??= {}).putIfAbsent('drafts', () => []);
        if (replaceId.isNotEmpty) drafts.removeWhere((m) => m.id == replaceId);
        final newId = method.startsWith('gmail.') ? 'draft-${++_draftSeq}' : '${++_draftSeq}:Drafts';
        drafts.insert(
          0,
          FakeMessage(
            id: newId,
            subject: hdr('Subject'),
            fromName: 'Me',
            fromEmail: 'me@example.org',
            to: hdr('To'),
            cc: hdr('Cc'),
            bcc: hdr('Bcc'),
            body: body,
            unread: false,
            minutesAgo: 0,
          ),
        );
        if (method == 'imap.saveDraft') return {'saved': true, 'warning': ''};
        return {'id': newId, 'draftId': newId};
      case 'imap.deleteDraft':
        final accountId = asText(params['accountId']);
        final id = asText(params['id']);
        final acctFolders = folders[accountId];
        final encodedFolder = id.contains(':') ? id.split(':').last.toLowerCase() : '';
        final target = acctFolders?[encodedFolder];
        if (target != null && target.any((m) => m.id == id)) {
          target.removeWhere((m) => m.id == id);
        } else {
          acctFolders?['drafts']?.removeWhere((m) => m.id == id);
          acctFolders?['trash']?.removeWhere((m) => m.id == id);
        }
        return {};
      case 'gmail.deleteDraft':
        final accountId = asText(params['accountId']);
        final id = asText(params['id']);
        folders[accountId]?['drafts']?.removeWhere((m) => m.id == id);
        return {};
      case 'outbox.enqueue':
        final id = asText(params['accountId']);
        final entries = outbox.putIfAbsent(id, () => []);
        Map<String, Object?> snap() => {'accountId': id, 'revision': _revision, 'entries': [for (final e in entries) {...e}..remove('payload')]};
        final existing = entries.where((e) => e['id'] == params['sendId']).firstOrNull;
        if (existing != null) {
          // omamail's dedup: the same id with the same payload is the same send.
          if (jsonEncode(existing['payload']) != jsonEncode(params['payload'])) throw RpcError(-32000, 'outbox_send_id_conflict', method);
          return {'id': params['sendId'], 'duplicate': true, 'snapshot': snap()};
        }
        entries.add({'id': params['sendId'], 'accountId': id, 'provider': params['provider'], 'payload': params['payload'], 'state': 'queued', 'dueAt': now.millisecondsSinceEpoch + 10000});
        _revision++;
        _notes.add(RpcNotification('outbox.changed', snap()));
        return {'id': params['sendId'], 'snapshot': snap()};
      case 'outbox.undo':
        final id = asText(params['accountId']);
        final entry = (outbox[id] ?? []).lastWhere((e) => e['state'] == 'queued' && (params['sendId'] == null || e['id'] == params['sendId']),
            orElse: () => throw RpcError(-32000, 'outbox_not_queued', method));
        entry['state'] = 'cancelled';
        final snap = {'accountId': id, 'revision': ++_revision, 'entries': outbox[id]};
        return {'id': entry['id'], 'snapshot': snap};
      case 'outbox.flush':
        deliverDue();
        return {'accountId': asText(params['accountId']), 'entries': outbox[asText(params['accountId'])] ?? []};
      case 'outbox.snapshot':
        final id = asText(params['accountId']);
        final wanted = params['sendId'];
        final payloads = params['includePayloads'] == true;
        return {
          'accountId': id,
          'revision': _revision,
          'entries': [
            for (final e in outbox[id] ?? <Map<String, dynamic>>[])
              if (wanted == null || e['id'] == wanted) payloads && e['state'] != 'sent' ? {...e} : ({...e}..remove('payload')),
          ],
        };
    }
    throw RpcError(-32601, 'Method not found', method);
  }
}

/// Mail for screenshots and widget tests: one IMAP account with a small inbox (a conversation,
/// an HTML message with a blocked picture).
FakeMailBackend demoBackend() => FakeMailBackend(
      accounts: [
        {'provider': 'imap', 'email': 'me@example.org', 'senderName': 'Robin Example', 'label': 'Work', 'imap': {'imapHost': 'imap.example.org'}},
        {'provider': 'jmap', 'email': 'robin@fastmail.example', 'label': 'Home', 'jmap': {'sessionUrl': 'https://api.example.org/jmap/session'}},
      ],
      folders: {
        'imap:me@example.org': {
          'inbox': [
            FakeMessage(id: '6:INBOX', subject: 'Re: Lunch on Friday?', fromName: 'Margaret Hamilton', fromEmail: 'margaret@example.org', body: 'Friday works for me. The usual place at noon?\n\n> Shall we have lunch on Friday?', minutesAgo: 5, inReplyTo: '<5:INBOX@example.org>'),
            FakeMessage(id: '5:INBOX', subject: 'Lunch on Friday?', fromName: 'Linus', fromEmail: 'linus@example.org', body: 'Shall we have lunch on Friday?', minutesAgo: 40, unread: false),
            FakeMessage(id: '4:INBOX', subject: 'Quarterly report', fromName: 'Grace Hopper', fromEmail: 'grace@example.org', body: 'The report is ready.\n\nThe figures for the third quarter are in the attached chart. Revenue is up eight percent.\n\nGrace', html: '<p>…</p>', images: ['https://images.example.org/chart.png'], minutesAgo: 95, starred: true),
            FakeMessage(id: '3:INBOX', subject: 'Your parcel is on its way', fromName: 'Parcel Service', fromEmail: 'noreply@parcels.example', body: 'Your parcel 4711 left the depot and arrives tomorrow between 10 and 14.', minutesAgo: 300, unread: false),
            FakeMessage(id: '2:INBOX', subject: 'Welcome to Maprisma Mail', fromName: 'Ada Lovelace', fromEmail: 'ada@example.org', body: 'Hello!\n\nThis is the first message in your new mail app.\n\nAda', minutesAgo: 1440, unread: false),
          ],
          'sent': [FakeMessage(id: '1:Sent', subject: 'Notes', fromName: 'Robin Example', fromEmail: 'me@example.org', body: 'My notes.', unread: false, minutesAgo: 2000)],
          'archive': [],
          'trash': [],
          'drafts': [],
        },
        'jmap:robin@fastmail.example': {
          'inbox': [FakeMessage(id: 'M1', subject: 'Book club', fromName: 'Hedy', fromEmail: 'hedy@example.org', body: 'Next book: Dune.', minutesAgo: 60)],
        },
      },
    )..registry['activeId'] = 'imap:me@example.org';
