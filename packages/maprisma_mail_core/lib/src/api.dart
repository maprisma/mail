/// Typed wrappers for the omamail RPCs Maprisma Mail's first slice uses (API 7). Every call that
/// changes mail passes `execute: true` explicitly (omamail's mail.* calls are dry runs without).
library;

import 'dart:math';

import 'rpc/client.dart';

/// Something that can call the backend (the supervisor, a client, or a test fake).
abstract interface class RpcCaller {
  Future<Object?> call(String method, [Map<String, Object?> params, Duration? timeout]);
}

/// Adapts a function to [RpcCaller].
final class FunctionCaller implements RpcCaller {
  FunctionCaller(this._f);
  final Future<Object?> Function(String method, Map<String, Object?> params) _f;
  @override
  Future<Object?> call(String method, [Map<String, Object?> params = const {}, Duration? timeout]) => _f(method, params);
}

Map<String, dynamic> asMap(Object? v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
List<dynamic> asList(Object? v) => v is List ? v : const [];
String asText(Object? v) => v is String ? v : '';

/// The standard mailboxes `mail.list` knows, in the sidebar's order (Ctrl+1–9).
const standardMailboxes = ['inbox', 'unread', 'starred', 'sent', 'drafts', 'archive', 'spam', 'trash'];

/// The `mail.act` operations.
enum MailOperation { read, unread, star, unstar, archive, trash, spam }

final class MailApi {
  MailApi(this._rpc);
  final RpcCaller _rpc;
  final _random = Random();

  Future<Map<String, dynamic>> _map(String method, [Map<String, Object?> params = const {}, Duration? timeout]) async =>
      asMap(await _rpc.call(method, params, timeout));

  /// A request id unique to this app instance (reader.open, jmap.verify, imap requests).
  String requestId(String kind) => 'maprisma-$kind-${DateTime.now().microsecondsSinceEpoch}-${_random.nextInt(1 << 30)}';

  // --- system ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> systemInfo() => _map('system.info');

  // --- accounts and credentials -----------------------------------------------------------
  /// {accounts: [{id, email, provider, label, pending}], activeId}
  Future<Map<String, dynamic>> accountsList() => _map('accounts.list');

  /// {registry, revision}: the whole registry (server settings, never secrets).
  Future<Map<String, dynamic>> accountsRead() => _map('accounts.read');

  /// Saves the registry when [revision] still matches (else `accounts_conflict`). Removing an
  /// account needs its id in [releasedIds] (or [allowDrop]).
  Future<Map<String, dynamic>> accountsSave(Map<String, Object?> registry, String revision, {List<String> releasedIds = const [], bool allowDrop = false}) =>
      _map('accounts.save', {'registry': registry, 'revision': revision, if (releasedIds.isNotEmpty) 'releasedIds': releasedIds, if (allowDrop) 'allowDrop': true});

  /// kind: imap-password or jmap-secret. The secret goes over the pipe only, never argv.
  Future<void> credentialsPut(String kind, String accountId, String secret) => _map('credentials.put', {'kind': kind, 'accountId': accountId, 'secret': secret});
  /// {found, secret}: the stored secret (to put it back when a setup fails after replacing it).
  Future<Map<String, dynamic>> credentialsGet(String kind, String accountId) => _map('credentials.get', {'kind': kind, 'accountId': accountId});
  Future<void> credentialsDelete(String kind, String accountId) => _map('credentials.delete', {'kind': kind, 'accountId': accountId});

  // --- providers --------------------------------------------------------------------------
  /// Capabilities and mailbox queries of every provider.
  Future<Map<String, dynamic>> providersSnapshot() => _map('providers.snapshot');

  /// A provider query: operation `query` with `mailbox` and/or `search`.
  Future<String> providersResolve(Map<String, Object?> params) async => asText((await _map('providers.resolve', params))['value']);

  // --- mail --------------------------------------------------------------------------------
  /// {accountId, mailbox, messages, nextPageToken, estimate}
  Future<Map<String, dynamic>> mailList(String account, {String mailbox = 'inbox', String query = '', int limit = 50, String pageToken = ''}) =>
      _map('mail.list', {'account': account, 'mailbox': mailbox, if (query.isNotEmpty) 'query': query, 'limit': limit, if (pageToken.isNotEmpty) 'pageToken': pageToken});

  /// {accountId, message: {summary, nativeContent, nativeRender, links, attachments, unsubscribe}, conversation}
  Future<Map<String, dynamic>> mailRead(String account, String id) => _map('mail.read', {'account': account, 'id': id});

  /// Executes [operation] on [ids]; {succeededIds, failedIds, targetIds, …}.
  Future<Map<String, dynamic>> mailAct(String account, MailOperation operation, List<String> ids, {bool execute = true}) =>
      _map('mail.act', {'account': account, 'operation': operation.name, 'ids': ids, 'execute': execute});

  /// Background checks for [accountId] (interval 30–3600 s); `mail.updated` follows.
  Future<Map<String, dynamic>> mailWatch(String accountId, {required String query, int intervalSec = 120, int pageSize = 50}) =>
      _map('mail.watch', {'accountId': accountId, 'query': query, 'intervalSec': intervalSec.clamp(30, 3600), 'pageSize': pageSize});
  Future<void> mailUnwatch(String accountId) => _map('mail.unwatch', {'accountId': accountId});
  Future<void> mailCheck(String accountId) => _map('mail.check', {'accountId': accountId});
  Future<Map<String, dynamic>> mailSnapshot(String accountId) => _map('mail.snapshot', {'accountId': accountId});

  // --- reader --------------------------------------------------------------------------------
  /// Opens a message for reading: nativeContent (plain text), nativeRender (original document
  /// and its `reader` document), readerKey, remoteImageSources. Never marks it read.
  Future<Map<String, dynamic>> readerOpen(String accountId, String id, {required String requestId, bool cacheOnly = false, bool allowRemoteImages = false, Map<String, String>? remoteImageData}) =>
      _map('reader.open', {
        'accountId': accountId,
        'id': id,
        'requestId': requestId,
        'cacheOnly': cacheOnly,
        'now': DateTime.now().millisecondsSinceEpoch,
        'options': _readerOptions(allowRemoteImages, remoteImageData),
      });

  /// Renders the open message again with other options (images allowed, their bytes).
  Future<Map<String, dynamic>> readerRender(String accountId, String id, {required String readerKey, bool allowRemoteImages = false, Map<String, String>? remoteImageData}) =>
      _map('reader.render', {
        'accountId': accountId,
        'id': id,
        'readerKey': readerKey,
        'now': DateTime.now().millisecondsSinceEpoch,
        'options': _readerOptions(allowRemoteImages, remoteImageData),
      });
  Future<void> readerCancel(String accountId, String requestId) => _map('reader.cancel', {'accountId': accountId, 'requestId': requestId});

  Map<String, Object?> _readerOptions(bool allow, Map<String, String>? data) => {
        'allowRemoteImages': allow,
        if (allow && data != null && data.isNotEmpty) 'remoteImageData': data,
        'withReader': true,
      };

  /// A remote raster image through the backend's public-host fetcher: a data: URI, or ''.
  Future<String> publicImage(String url) async {
    final data = asText((await _map('public.image', {'url': url}))['data']);
    return RegExp(r'^data:image/(png|jpeg|gif|webp|bmp);base64,').hasMatch(data) ? data : '';
  }

  /// Submits an RFC 8058 one-click HTTP POST unsubscribe request through the backend.
  Future<Map<String, dynamic>> publicUnsubscribe(String url) => _map('public.unsubscribe', {'url': url});

  // --- conversations ---------------------------------------------------------------------------
  /// The conversation rail for [thread] ({id, memberIds}) and the member summaries known.
  Future<Map<String, dynamic>> accountConversation({
    required String operation,
    required Map<String, Object?>? thread,
    required Map<String, Object?> summaries,
    required String selectedId,
    Map<String, Object?>? summary,
    List<Object?> messages = const [],
    bool conversations = true,
    String mailboxKey = 'inbox',
    bool searching = false,
    List<Map<String, String>> mailboxes = const [],
  }) =>
      _map('account.conversation', {
        'operation': operation,
        'thread': thread,
        'summaries': summaries,
        'selectedId': selectedId,
        'summary': ?summary,
        'messages': messages,
        'previewMessages': const [],
        'conversations': conversations,
        'mailboxKey': mailboxKey,
        'searching': searching,
        'mailboxes': mailboxes,
      });

  // --- composing and sending -----------------------------------------------------------------
  /// MIME for a message: {raw (base64url), draftId}. No delivery.
  Future<Map<String, dynamic>> messageCompose(Map<String, Object?> fields) => _map('message.compose', {'fields': fields});

  /// The quoted text and subject of a reply: {body, quote, replySubject}.
  Future<Map<String, dynamic>> messageComposeText({required Map<String, Object?> summary, required String body, String signature = '', String? subject}) =>
      _map('message.composeText', {'summary': summary, 'body': body, 'signature': signature, 'subject': ?subject});

  /// Queues [payload] for [accountId]; it is sent after [delaySeconds] (undo until then).
  Future<Map<String, dynamic>> outboxEnqueue(String accountId, String provider, Map<String, Object?> payload, {required String sendId, int delaySeconds = 10}) =>
      _map('outbox.enqueue', {'accountId': accountId, 'provider': provider, 'payload': payload, 'sendId': sendId, 'delaySeconds': delaySeconds.clamp(0, 60)});
  Future<Map<String, dynamic>> outboxSnapshot(String accountId, {String? sendId, bool includePayloads = false}) =>
      _map('outbox.snapshot', {'accountId': accountId, 'sendId': ?sendId, if (includePayloads) 'includePayloads': true});
  Future<Map<String, dynamic>> outboxUndo(String accountId, {String? sendId}) => _map('outbox.undo', {'accountId': accountId, 'sendId': ?sendId});
  Future<Map<String, dynamic>> outboxFlush(String accountId) => _map('outbox.flush', {'accountId': accountId});
  Future<Map<String, dynamic>> outboxForget(String accountId, String sendId) => _map('outbox.forget', {'accountId': accountId, 'sendId': sendId});

  // --- drafts --------------------------------------------------------------------------------
  /// Saves (or replaces [draftId]) a composed MIME draft in the IMAP/Outlook `\Drafts` folder.
  Future<Map<String, dynamic>> imapSaveDraft(String accountId, String raw, {String draftId = ''}) =>
      _map('imap.saveDraft', {'accountId': accountId, 'raw': raw, if (draftId.isNotEmpty) 'draftId': draftId}, const Duration(minutes: 1));

  /// Deletes an IMAP/Outlook draft by its message [id].
  Future<Map<String, dynamic>> imapDeleteDraft(String accountId, String id) =>
      _map('imap.deleteDraft', {'accountId': accountId, 'id': id});

  /// Permanently deletes (flags `\Deleted` and expunges) an IMAP/Outlook message [id] (`uid:folder`).
  /// (omamail 0.11.0 exposes `imap.deleteDraft`, which runs `SELECT <folder>` + `UID STORE \Deleted` + `UID EXPUNGE <uid>`.)
  Future<Map<String, dynamic>> imapDeleteMessage(String accountId, String id) =>
      _map('imap.deleteDraft', {'accountId': accountId, 'id': id});

  /// Creates a new Gmail draft from composed MIME [raw].
  Future<Map<String, dynamic>> gmailSaveDraft(String accountId, String raw, {String threadId = ''}) =>
      _map('gmail.saveDraft', {'accountId': accountId, 'raw': raw, if (threadId.isNotEmpty) 'threadId': threadId}, const Duration(minutes: 1));

  /// Replaces an existing Gmail draft [id] with composed MIME [raw].
  Future<Map<String, dynamic>> gmailUpdateDraft(String accountId, String id, String raw, {String threadId = ''}) =>
      _map('gmail.updateDraft', {'accountId': accountId, 'id': id, 'raw': raw, if (threadId.isNotEmpty) 'threadId': threadId}, const Duration(minutes: 1));

  /// Deletes a Gmail draft [id].
  Future<Map<String, dynamic>> gmailDeleteDraft(String accountId, String id) =>
      _map('gmail.deleteDraft', {'accountId': accountId, 'id': id});

  /// Saves (or replaces [draftId]) a composed MIME draft on a JMAP account.
  Future<Map<String, dynamic>> jmapSaveDraft(String accountId, String raw, {String draftId = ''}) =>
      _map('jmap.saveDraft', {'accountId': accountId, 'raw': raw, if (draftId.isNotEmpty) 'draftId': draftId}, const Duration(minutes: 1));

  // --- attachments ----------------------------------------------------------------------------
  /// A received attachment's bytes (base64) from its provider: Gmail by its API, IMAP (and Outlook,
  /// read by IMAP) from the full message, JMAP by its blob. Other providers: `attachment_unsupported`.
  Future<String> attachmentData(String accountId, String provider, String messageId, String attachmentId) async {
    final (method, params) = switch (provider) {
      'gmail' => ('gmail.attachment', <String, Object?>{'accountId': accountId, 'messageId': messageId, 'attachmentId': attachmentId}),
      'imap' || 'outlook' => ('imap.attachment', <String, Object?>{'accountId': accountId, 'messageId': messageId, 'attachmentId': attachmentId, 'requestToken': requestId('attachment')}),
      'jmap' => ('jmap.attachment', <String, Object?>{'accountId': accountId, 'attachmentId': attachmentId}),
      _ => throw RpcError(-32000, 'attachment_unsupported', 'attachment'),
    };
    final data = asText((await _map(method, params, const Duration(minutes: 2)))['data']);
    if (data.isEmpty) throw RpcError(-32000, 'attachment_empty', method);
    return data;
  }

  /// A local file as an attachment: {filename, path, mimeType, size, data} (at most 20 MB).
  Future<Map<String, dynamic>> attachmentRead(String path) => _map('attachment.read', {'path': path});

  /// Writes an attachment: [open] into a private runtime folder (only types safe to open; else
  /// `attachment_open_refused`), else into Downloads. Never overwrites: {path}.
  Future<String> attachmentStore(String filename, String data, {bool open = false}) async =>
      asText((await _map('attachment.store', {'filename': filename, 'data': data, 'open': open}))['path']);

  // --- provider specifics (setup, folders) -----------------------------------------------------
  /// Signs in to an IMAP server with [settings] once (NOOP on INBOX): throws `mail_auth_failed`
  /// for a refused password.
  Future<void> imapVerify(Map<String, Object?> settings, String username, String secret) =>
      _map('imap.request', {'settings': settings, 'credential': '$username:$secret', 'folder': 'INBOX', 'commands': ['NOOP']}, const Duration(seconds: 40));

  /// {folders, special, capabilities, labels} of an IMAP account.
  Future<Map<String, dynamic>> imapFolders(String accountId, {bool refresh = false}) =>
      _map('imap.folders', {'accountId': accountId, 'refresh': refresh, 'requestToken': requestId('folders')});

  /// Moves [ids] (in INBOX) to [folder] on an IMAP account.
  Future<Map<String, dynamic>> imapMove(String accountId, List<String> ids, String folder) =>
      _map('imap.modify', {'accountId': accountId, 'ids': ids, 'addLabelIds': [folder], 'removeLabelIds': ['INBOX']});

  /// Moves [ids] to the server's Junk/Spam folder (`\Junk`) on an IMAP/Outlook account.
  /// (omamail's `mail.act spam` omits IMAP/Outlook; `imap.modify` with `SPAM` resolves `\Junk`.)
  Future<Map<String, dynamic>> imapSpam(String accountId, List<String> ids) =>
      _map('imap.modify', {'accountId': accountId, 'ids': ids, 'addLabelIds': ['SPAM'], 'removeLabelIds': const <String>[]});

  /// Moves [ids] back to `INBOX` on an IMAP/Outlook account ("Not spam").
  Future<Map<String, dynamic>> imapNotSpam(String accountId, List<String> ids) =>
      _map('imap.modify', {'accountId': accountId, 'ids': ids, 'addLabelIds': ['INBOX'], 'removeLabelIds': const <String>[]});

  /// Restores [ids] from Gmail Spam back to INBOX ("Not spam").
  Future<Map<String, dynamic>> gmailNotSpam(String accountId, List<String> ids) =>
      _map('gmail.batchModify', {'accountId': accountId, 'ids': ids, 'addLabelIds': ['INBOX'], 'removeLabelIds': ['SPAM']});

  /// Restores [ids] to INBOX on a JMAP account ("Not spam").
  Future<Map<String, dynamic>> jmapNotSpam(String accountId, List<String> ids) =>
      _map('jmap.batchModify', {'accountId': accountId, 'ids': ids, 'addLabelIds': ['INBOX'], 'removeLabelIds': const <String>[]});

  /// Discovers and checks a JMAP account: {sessionUrl, authScheme, accountId, session, mailboxes}.
  Future<Map<String, dynamic>> jmapVerify({required String address, required String secret, String server = '', String username = '', String authScheme = 'basic'}) =>
      _map('jmap.verify', {
        'requestId': requestId('jmap-verify'),
        'settings': {'sessionUrl': server, 'username': username, 'authScheme': authScheme, 'accountId': ''},
        'address': address,
        'secret': secret,
      }, const Duration(seconds: 60));

  /// Signs in to an IMAP server with [settings] and an OAuth access token (XOAUTH2), once.
  Future<void> imapVerifyOAuth(Map<String, Object?> settings, String accessToken) =>
      _map('imap.request', {'settings': settings, 'credential': accessToken, 'oauth': true, 'folder': 'INBOX', 'commands': ['NOOP']}, const Duration(seconds: 40));

  // --- OAuth (omamail's src/auth: Google loopback flow, Microsoft forms, refresh tokens) ------------
  /// Starts a Google sign-in: the backend listens on 127.0.0.1:[port] for the browser's callback
  /// (PKCE and state stay in it). {id, url}: open url in the browser, then [authPoll] id.
  Future<Map<String, dynamic>> authBegin({required String clientId, required String clientSecret, required int port, required List<String> scopes, String loginHint = ''}) =>
      _map('auth.begin', {'clientId': clientId, 'clientSecret': clientSecret, 'port': port, 'scopes': scopes, 'loginHint': loginHint});

  /// {pending: true}, or the finished flow once: {status, body (the token answer without the
  /// refresh token, which the backend stored under the profile's address), profile}.
  Future<Map<String, dynamic>> authPoll(String id) => _map('auth.poll', {'id': id});

  /// Ends a running Google flow (its listener closes).
  Future<void> authCancel(String id) => _map('auth.cancel', {'id': id});

  /// A form POST to Microsoft's fixed token or device-code endpoint of [tenant]: {status, body}.
  Future<Map<String, dynamic>> authForm({required String provider, required String endpoint, required String body, String? tenant}) =>
      _map('auth.form', {'provider': provider, 'endpoint': endpoint, 'tenant': ?tenant, 'body': body}, const Duration(seconds: 30));

  /// A fresh Outlook access token for [resource] (mail or graph) from the stored refresh token:
  /// {access_token, expires_in, scope}; `auth_consent_required` when Graph needs its consent.
  Future<Map<String, dynamic>> authToken(String accountId, {String resource = 'mail'}) =>
      _map('auth.token', {'provider': 'outlook', 'accountId': accountId, 'resource': resource}, const Duration(seconds: 30));

  /// Stores an Outlook refresh token (the account must be saved with this [clientId]).
  Future<Map<String, dynamic>> authStore(String accountId, String clientId, String token) =>
      _map('auth.store', {'accountId': accountId, 'clientId': clientId, 'token': token});

  /// Deletes an Outlook refresh token (the account must still be saved with this [clientId]).
  Future<Map<String, dynamic>> authClear(String accountId, String clientId) => _map('auth.clear', {'accountId': accountId, 'clientId': clientId});

  /// Forgets the cached Outlook access tokens of [accountId].
  Future<void> authInvalidate(String accountId) => _map('auth.invalidate', {'accountId': accountId});

  /// Forgets the cached Gmail access token of [accountId].
  Future<void> gmailInvalidate(String accountId) => _map('gmail.invalidate', {'accountId': accountId});

  /// {found, secret} of an OAuth refresh token (kind google-refresh-token or outlook-refresh-token).
  Future<Map<String, dynamic>> oauthTokenGet(String kind, String accountId, String clientId) =>
      _map('credentials.get', {'kind': kind, 'accountId': accountId, 'clientId': clientId});
  Future<void> oauthTokenPut(String kind, String accountId, String clientId, String token) =>
      _map('credentials.put', {'kind': kind, 'accountId': accountId, 'clientId': clientId, 'secret': token});
  Future<void> oauthTokenDelete(String kind, String accountId, String clientId) =>
      _map('credentials.delete', {'kind': kind, 'accountId': accountId, 'clientId': clientId});

  Future<void> cacheBodyClear(String accountId) => _map('cache.bodyClear', {'accountId': accountId});
}

/// A static error code from an [RpcError], or `error`.
String errorCode(Object error) => error is RpcError ? error.message : 'error';
