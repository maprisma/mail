/// The mail window's state and what it does: the Dart port of the orchestration omamail keeps
/// in QML (ui/account/MailAccount.qml, SendQueue.qml, BackendSync.qml, Conversation.js) for
/// the first slice — accounts, mailboxes, the list with its cursor and checks, the reader and
/// its conversation rail, triage actions with optimistic display, sending through the outbox
/// with undo, and background checks for the unread counts.
///
/// Stale answers are dropped by generation counters: a list or a reader answer only lands
/// when it still belongs to the account, mailbox and message on screen.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'api.dart';
import 'attachment_apps.dart';
import 'models.dart';
import 'notifier.dart';
import 'rpc/client.dart';
import 'rpc/wire.dart';
import 'spam/phishing_report.dart';
import 'spam/spam_filter.dart';
import 'spam/spam_models.dart';
import 'threads.dart';

/// The reader's state for the open message.
final class ReaderState {
  ReaderState(this.id);
  final String id;
  bool loading = true;
  String error = '';
  Map<String, dynamic> view = const {};
  bool imagesLoaded = false, imagesLoading = false;
  Map<String, dynamic> conversation = const {};
  UnsubscribeInfo? _unsubscribeOverride;

  Summary? get summary => view['nativeSummary'] is Map ? Summary(asMap(view['nativeSummary'])) : null;
  Map<String, dynamic> get render => asMap(view['nativeRender']);
  String get plainText => asText(asMap(asMap(view['nativeContent'])['body'])['text']);
  bool get hasHtml => view['hasHtml'] == true;
  int get blockedImages => render['blockedImages'] is int ? render['blockedImages'] as int : 0;
  List<String> get remoteImageSources => [for (final s in asList(render['remoteImageSources'])) asText(s)];
  List<Map<String, dynamic>> get attachments => [for (final a in asList(asMap(view['nativeContent'])['attachments'])) asMap(a)];
  UnsubscribeInfo get unsubscribe => _unsubscribeOverride ?? UnsubscribeInfo.from(view['unsubscribe'] ?? asMap(view['nativeContent'])['unsubscribe']);

  /// The document for [mode], or null (plain text then).
  DocNode? document(ReaderMode mode) {
    if (mode == ReaderMode.plain || !hasHtml) return null;
    final doc = mode == ReaderMode.reading ? asMap(render['reader'])['document'] : render['document'];
    if (doc is! Map) return null;
    return DocNode(Map<String, dynamic>.from(doc));
  }

  List<Map<String, dynamic>> get stops => [for (final s in asList(conversation['stops'])) asMap(s)];
  bool get showsRail => stops.length >= 2;
  String get caption => asText(conversation['caption']);
  Map<String, dynamic> navigation(String id) => asMap(asMap(conversation['navigation'])[id]);
}

final class _PendingSend {
  _PendingSend(this.sendId, this.accountId, this.provider);
  final String sendId, accountId, provider;

  /// The MIME composed for each text tried under [sendId] (by fingerprint): the same text must
  /// go with the same bytes, or the backend's dedup cannot recognise it.
  final payloads = <String, Map<String, Object?>>{};
}

final class _LastSend {
  _LastSend(this.sendId, this.accountId, this.draft);
  final String sendId, accountId;
  final Draft draft;
}

final class MailController extends Notifier {
  MailController({
    required this.api,
    required Stream<RpcNotification> notifications,
    Stream<void>? backendRestarted,
    this.pageSize = 50,
    this.undoSeconds = 10,
    this.checkSeconds = 120,
    this.actionDelay = Duration.zero,
    this.spamFilter,
    Future<void> Function(String path)? openExternal,
    Future<void> Function(String path, AttachmentApp app)? openWithApp,
    this.attachmentAppFor,
  }) : openExternal = openExternal ?? _xdgOpen,
       openWithApp = openWithApp ?? launchAttachmentApp {
    _subscriptions.add(notifications.listen(_onNotification));
    if (backendRestarted != null) {
      _subscriptions.add(backendRestarted.listen((_) => unawaited(_afterRestart())));
    }
    spamFilter?.addListener(notify);
  }

  final MailApi api;
  final SpamFilterService? spamFilter;
  final _subscriptions = <StreamSubscription<Object?>>[];
  final _scanningAccounts = <String>{};
  final _rescanPending = <String>{};
  final _lastFingerprints = <String, String>{};
  final _gmailTickets = <String, Completer<Map<String, dynamic>>>{};
  final _unsubscribeCache = <String, UnsubscribeInfo>{};
  bool _disposed = false;
  bool scanningSpam = false;
  MessageGrouping grouping = MessageGrouping.none;
  int pageSize;

  /// Seconds a sent message waits in the outbox (Undo send, Alt+Z) — 0 to 60.
  int undoSeconds;

  /// Seconds between background checks (30–3600).
  int checkSeconds;

  /// How long an archive, trash, spam or move waits before it reaches the server; Undo (z, the
  /// snackbar) cancels it meanwhile. Zero: at once, no Undo (tests that check the server).
  /// Waiting instead of reversing: exact for every provider (an IMAP move gives the message a new
  /// id; a reversed Gmail or JMAP archive would also move a conversation's sent messages).
  Duration actionDelay;

  final _pending = <_PendingAction>[];

  /// Hands a stored attachment to the desktop's app for its type (tests record it instead).
  final Future<void> Function(String path) openExternal;

  /// Hands a stored attachment to a specific user-chosen app (tests record it instead).
  final Future<void> Function(String path, AttachmentApp app) openWithApp;

  /// Looks up a saved app association for an attachment type key (e.g. `application/pdf`).
  final AttachmentApp? Function(String typeKey)? attachmentAppFor;

  static Future<void> _xdgOpen(String path) async {
    if (Platform.isWindows) {
      await Process.start('rundll32.exe', ['url.dll,FileProtocolHandler', path], mode: ProcessStartMode.detached);
    } else {
      await Process.start('xdg-open', [path], mode: ProcessStartMode.detached);
    }
  }

  /// At most this much in a draft's attachments together (omamail composes up to 32 MB of
  /// message, base64 makes 4 bytes of 3; most servers take 25 MB).
  static const maxAttachmentBytes = 20 * 1024 * 1024;

  /// Received attachments being fetched right now (`message/attachment`): a second click on the
  /// same one does nothing until the first is done.
  final busyAttachments = <String>{};

  /// Unread inbox rows that an archive, trash, spam or move took out of the list and the server
  /// has not confirmed gone yet: they no longer count (the badge, the title, the bar icon).
  final _unreadHolds = <_UnreadHold>[];

  /// Actions whose wait is over and whose call runs: their rows stay hidden until it answers.
  final _executing = <_PendingAction, Future<bool>>{};
  final _inFlightDeletes = <Future<bool>>{};

  /// Actions waiting for the server or on their way to it.
  bool get hasPending => _pending.isNotEmpty || _executing.isNotEmpty || _inFlightDeletes.isNotEmpty;

  /// Undo can still cancel something (the snackbar's button goes when this turns false).
  bool get canUndo => _pending.isNotEmpty;
  Future<void>? _flushing;

  // --- state ----------------------------------------------------------------------------
  bool started = false;
  String startError = '';
  Map<String, ProviderInfo> providers = {};
  List<MailAccount> accounts = [];
  String activeId = '';
  String mailbox = 'inbox';
  String query = '';
  List<Summary> messages = [];
  String nextPageToken = '';
  int estimate = 0;
  bool loading = false, loadingMore = false;
  String listError = '';
  int cursor = 0;
  final checked = <String>{};
  ReaderState? reader;

  /// The member open in the reader when it is not the list's row (n/p on the rail).
  String? get openId => reader?.id;
  final unread = <String, int>{};
  final checkErrors = <String, String>{};
  final outbox = <String, List<OutboxEntry>>{};
  Notice? notice;
  int _noticeSerial = 0;
  _LastSend? _lastSend;

  int _listGeneration = 0, _readerGeneration = 0;

  /// Counts changes of the view (account, mailbox, search): an action's late answer only
  /// touches the list it was started in.
  int _view = 0;

  /// The view's generation (account, mailbox, search): a flow that waits (a picker, a menu) acts
  /// only while it is unchanged.
  int get view => _view;
  Timer? _quietReload;

  MailAccount? get account => accounts.where((a) => a.id == activeId).firstOrNull;
  ProviderInfo get provider => providers[account?.provider] ?? ProviderInfo.fallback;
  List<String> get mailboxes => provider.mailboxes;
  Summary? get current => cursor >= 0 && cursor < messages.length ? messages[cursor] : null;

  /// Something is queued or being sent: the window hides instead of quitting.
  bool get sending => outbox.values.any((entries) => entries.any((e) => e.queued || e.sending));

  /// The send Alt+Z can still take back, or null.
  OutboxEntry? get undoable {
    final last = _lastSend;
    if (last == null) return null;
    return outbox[last.accountId]?.where((e) => e.id == last.sendId && e.queued).firstOrNull;
  }

  void tell(String code, [List<Object?> values = const [], bool error = false, bool undo = false]) {
    notice = Notice(++_noticeSerial, code, values, error, undo);
    notify();
  }

  // --- start, accounts ------------------------------------------------------------------------
  Future<void> start() async {
    try {
      final snapshot = await api.providersSnapshot();
      providers = {for (final e in snapshot.entries) if (e.value is Map) e.key: ProviderInfo(asMap(e.value))};
      await reloadAccounts();
      // Mail left waiting in the outbox by an earlier run: known before "started" (the runner
      // refuses Quit while it waits, and is told "ready" only after this).
      for (final a in accounts) {
        await _refreshOutbox(a.id);
      }
      started = true;
      startError = '';
      notify();
      await _watchAll();
      if (activeId.isNotEmpty) await load();
    } on RpcError catch (e) {
      startError = e.message;
      started = true;
      notify();
    }
  }

  Future<void> reloadAccounts() async {
    final list = await api.accountsList();
    final entries = <String, Map<String, dynamic>>{};
    try {
      final read = await api.accountsRead();
      for (final a in asList(asMap(read['registry'])['accounts'])) {
        final m = asMap(a);
        final provider = asText(m['provider']).toLowerCase();
        final email = asText(m['email']).trim().toLowerCase();
        entries[provider.isEmpty || provider == 'gmail' ? email : '$provider:$email'] = m;
      }
    } on RpcError {
      // the names stay empty
    }
    accounts = [
      for (final a in asList(list['accounts']))
        if (asText(asMap(a)['id']).isNotEmpty && asMap(a)['pending'] != true)
          MailAccount(
            id: asText(asMap(a)['id']),
            email: asText(asMap(a)['email']),
            provider: asText(asMap(a)['provider']),
            label: asText(asMap(a)['label']),
            senderName: asText(entries[asText(asMap(a)['id'])]?['senderName']),
          ),
    ];
    if (!accounts.any((a) => a.id == activeId)) {
      final backendActive = asText(list['activeId']);
      activeId = accounts.any((a) => a.id == backendActive) ? backendActive : (accounts.isEmpty ? '' : accounts.first.id);
      _clearView();
    }
    unread.removeWhere((id, _) => !accounts.any((a) => a.id == id));
    notify();
  }

  Future<void> _watchAll() async {
    for (final a in accounts) {
      await _watch(a);
    }
  }

  Future<void> _watch(MailAccount a) async {
    final info = providers[a.provider] ?? ProviderInfo.fallback;
    final query = asText(info.queries['unread']);
    if (query.isEmpty) return;
    try {
      final snapshot = await api.mailWatch(a.id, query: query, intervalSec: checkSeconds, pageSize: 25);
      _applyCheck(snapshot);
      await api.mailCheck(a.id);
    } on RpcError catch (e) {
      checkErrors[a.id] = e.message;
    }
  }

  Future<void> _afterRestart() async {
    // A new backend knows no watches and no open reader.
    await _watchAll();
    if (activeId.isNotEmpty) await load(quiet: true);
  }

  /// After the setup page added [id]: show it.
  Future<void> accountAdded(String id) async {
    await reloadAccounts();
    final a = accounts.where((x) => x.id == id).firstOrNull;
    if (a != null) {
      await _watch(a);
      await selectAccount(id);
    }
  }

  Future<void> accountRemoved(String id) async {
    unread.remove(id);
    outbox.remove(id);
    _lastFingerprints.remove(id);
    _rescanPending.remove(id);
    spamFilter?.clearAccount(id);
    if (activeId == id) activeId = '';
    await reloadAccounts();
    if (activeId.isNotEmpty) await load();
  }

  Future<void> selectAccount(String id) async {
    if (!accounts.any((a) => a.id == id)) return;
    activeId = id;
    mailbox = 'inbox';
    query = '';
    _clearView();
    notify();
    await load();
  }

  /// Alt+1–0: the n-th account (0-based).
  Future<void> selectAccountAt(int index) async {
    if (index >= 0 && index < accounts.length) await selectAccount(accounts[index].id);
  }

  Future<void> selectMailbox(String key) async {
    if (!mailboxes.contains(key)) return;
    mailbox = key;
    query = '';
    _clearView();
    notify();
    await load();
  }

  /// Ctrl+1–9: the n-th mailbox (0-based).
  Future<void> selectMailboxAt(int index) async {
    final boxes = mailboxes;
    if (index >= 0 && index < boxes.length) await selectMailbox(boxes[index]);
  }

  Future<void> search(String text) async {
    query = text.trim();
    _clearView();
    notify();
    await load();
  }

  void _clearView() {
    messages = [];
    nextPageToken = '';
    estimate = 0;
    cursor = 0;
    checked.clear();
    _anchor = null;
    reader = null;
    listError = '';
    _listGeneration++;
    _readerGeneration++;
    _view++;
  }

  // --- the list ----------------------------------------------------------------------------
  /// Loads the first page. [quiet]: no spinner, the cursor stays on its message.
  Future<void> load({bool quiet = false}) async {
    final a = account;
    if (a == null) return;
    final generation = ++_listGeneration;
    final keep = current?.id;
    if (!quiet) {
      loading = true;
      listError = '';
      notify();
    }
    try {
      final page = await api.mailList(a.id, mailbox: mailbox, query: query, limit: pageSize);
      if (generation != _listGeneration) return;
      final hidden = _pendingIds(a.id);
      messages = [for (final m in asList(page['messages'])) if (!hidden.contains(asText(asMap(m)['id']))) Summary(asMap(m))];
      nextPageToken = asText(page['nextPageToken']);
      estimate = page['estimate'] is int ? page['estimate'] as int : messages.length;
      final at = keep == null ? -1 : messages.indexWhere((m) => m.id == keep);
      cursor = at >= 0 ? at : (cursor < messages.length ? cursor : (messages.isEmpty ? 0 : messages.length - 1));
      checked.removeWhere((id) => !messages.any((m) => m.id == id));
      listError = '';
    } on RpcError catch (e) {
      if (generation != _listGeneration) return;
      if (!quiet) listError = e.message;
    } finally {
      if (generation == _listGeneration) {
        loading = false;
        notify();
        if (query.isEmpty && (mailbox == 'inbox' || mailbox == 'unread')) {
          _scheduleSpamScan(a, List<Summary>.of(messages));
        }
      }
    }
  }

  Future<void> loadMore() async {
    final a = account;
    if (a == null || nextPageToken.isEmpty || loadingMore) return;
    final generation = _listGeneration;
    loadingMore = true;
    notify();
    try {
      final page = await api.mailList(a.id, mailbox: mailbox, query: query, limit: pageSize, pageToken: nextPageToken);
      if (generation != _listGeneration) return;
      final known = {for (final m in messages) m.id, ..._pendingIds(a.id)};
      messages = [...messages, for (final m in asList(page['messages'])) if (!known.contains(asText(asMap(m)['id']))) Summary(asMap(m))];
      nextPageToken = asText(page['nextPageToken']);
    } on RpcError catch (e) {
      if (generation == _listGeneration) tell('load_more_failed', [e.message], true);
    } finally {
      loadingMore = false;
      notify();
    }
  }

  /// F5 / Ctrl+R: a check now and the list again.
  Future<void> refresh() async {
    final a = account;
    if (a == null) return;
    try {
      await api.mailCheck(a.id);
    } on RpcError {
      // the list still reloads
    }
    await load(quiet: messages.isNotEmpty);
  }

  /// The bar icon's "Check for mail" (`maprisma-mail --check`): every account is checked; the
  /// list shown reloads quietly.
  Future<void> checkAccounts() async {
    for (final a in List.of(accounts)) {
      try {
        await api.mailCheck(a.id);
      } on RpcError {
        // that account's watch reports its problem
      }
    }
    if (account != null) await load(quiet: messages.isNotEmpty);
  }

  /// j/k: moves the cursor; with [open] (the reader is showing) opens that message.
  Future<void> moveCursor(int delta, {bool? open}) async {
    if (messages.isEmpty) return;
    final next = (cursor + delta).clamp(0, messages.length - 1);
    final changed = next != cursor;
    cursor = next;
    _anchor = null;
    notify();
    if ((open ?? reader != null) && (changed || reader?.id != messages[cursor].id)) await this.open(messages[cursor].id);
    if (cursor >= messages.length - 5 && nextPageToken.isNotEmpty) unawaited(loadMore());
  }

  void setCursor(int index) {
    if (index < 0 || index >= messages.length) return;
    cursor = index;
    _anchor = null;
    notify();
  }

  /// Where the next Shift+click range starts: the row last ticked by Ctrl+click, x or a range
  /// (as in a file manager). Moving the cursor (a plain click, j/k) clears it: then the range
  /// starts at the cursor.
  String? _anchor;

  /// x / Space: checks or unchecks the cursor's row; Ctrl+click: [id]'s row.
  void toggleCheck([String? id]) {
    final target = id ?? current?.id;
    if (target == null) return;
    if (!checked.remove(target)) checked.add(target);
    _anchor = target;
    notify();
  }

  /// Shift+click (omamail's toggleRange): the rows from the anchor (the row last ticked, else the
  /// cursor) to [id] take [id]'s next state (all checked, or all cleared when [id] was checked);
  /// the cursor and the anchor move to [id] so the next stretch starts there.
  void checkRange(String id) {
    final to = messages.indexWhere((m) => m.id == id);
    if (to < 0) return;
    final anchored = _anchor == null ? -1 : messages.indexWhere((m) => m.id == _anchor);
    final from = anchored >= 0 ? anchored : (messages.isEmpty ? to : cursor.clamp(0, messages.length - 1));
    final range = [for (var i = min(from, to); i <= max(from, to); i++) messages[i].id];
    if (checked.contains(id)) {
      checked.removeAll(range);
    } else {
      checked.addAll(range);
    }
    cursor = to;
    _anchor = id;
    notify();
  }

  /// A row's own button or menu: the selection when [id] is checked, that row alone when not
  /// (omamail's rule, so a click and a key on the same row never mean different messages).
  List<String> rowTargets(String id) => checked.contains(id) ? checked.toList() : [id];

  /// Star unless every one of [ids] is starred already (then unstar).
  MailOperation starFor(List<String> ids) {
    final rows = [for (final m in messages) if (ids.contains(m.id)) m];
    return rows.isNotEmpty && rows.every((m) => m.starred) ? MailOperation.unstar : MailOperation.star;
  }

  /// Read unless every one of [ids] is read already (then unread).
  MailOperation readFor(List<String> ids) {
    final rows = [for (final m in messages) if (ids.contains(m.id)) m];
    return rows.isNotEmpty && rows.every((m) => !m.unread) ? MailOperation.unread : MailOperation.read;
  }

  /// Ctrl+A: every loaded row, or none.
  void checkAll() {
    if (checked.length == messages.length) {
      checked.clear();
    } else {
      checked
        ..clear()
        ..addAll(messages.map((m) => m.id));
    }
    notify();
  }

  // --- the reader --------------------------------------------------------------------------
  /// o / Enter: opens [id] (default: the cursor's message) and marks it read.
  Future<void> open([String? id, bool member = false]) async {
    final a = account;
    final target = id ?? current?.id;
    if (a == null || target == null) return;
    if (!member) {
      final at = messages.indexWhere((m) => m.id == target);
      if (at >= 0) cursor = at;
    }
    final generation = ++_readerGeneration;
    final previous = reader;
    final state = ReaderState(target);
    if (member && previous != null) state.conversation = previous.conversation;
    reader = state;
    notify();
    try {
      final view = await api.readerOpen(a.id, target, requestId: api.requestId('reader'));
      if (generation != _readerGeneration) return;
      state
        ..view = view
        ..loading = false;
      if (state.unsubscribe.isNotEmpty) {
        _unsubscribeCache['${a.id}:$target'] = state.unsubscribe;
      } else if (view['unsubscribe'] == null && mailbox != 'sent' && mailbox != 'drafts') {
        unawaited(loadUnsubscribeInfo(target, accountId: a.id).catchError((_) => const UnsubscribeInfo()));
      }
      notify();
      final summary = state.summary ?? messages.where((m) => m.id == target).firstOrNull;
      if (summary != null && summary.unread) unawaited(act(MailOperation.read, ids: [target], quiet: true));
      if (summary != null && mailbox != 'sent' && mailbox != 'drafts') {
        final sf = spamFilter;
        if (sf != null && sf.config.enabledFor(a.id) && !sf.isScanned(a.id, target)) {
          try {
            sf.evaluate(
              accountId: a.id,
              summary: summary,
              view: view,
              countStats: mailbox == 'inbox' || mailbox == 'unread',
            );
          } on Object {
            // never break message reading on an unexpected analyzer error
          }
        }
      }
      await _conversation(state, summary, member: member, generation: generation);
    } on RpcError catch (e) {
      if (generation != _readerGeneration) return;
      state
        ..loading = false
        ..error = e.message;
      notify();
    }
  }

  Future<void> _conversation(ReaderState state, Summary? summary, {required bool member, required int generation}) async {
    if (summary == null) return;
    final info = provider;
    Map<String, Object?>? thread;
    if (info.can('threads') || info.can('conversations')) {
      final listed = messages.where((m) => m.id == state.id).firstOrNull ?? summary;
      if (listed.threadMembers.length >= 2) thread = listed.thread;
    } else {
      thread = localThread(summary, messages);
    }
    if (thread == null) {
      if (!member) state.conversation = const {};
      notify();
      return;
    }
    try {
      final result = await api.accountConversation(
        operation: 'seed',
        thread: thread,
        summaries: const {},
        selectedId: state.id,
        summary: summary.raw,
        messages: [for (final m in messages) m.raw, summary.raw],
        mailboxKey: mailbox,
        searching: query.isNotEmpty,
        mailboxes: [for (final key in standardMailboxes) {'key': key, 'label': key}],
      );
      if (generation != _readerGeneration) return;
      state.conversation = result;
      notify();
    } on RpcError {
      // no rail
    }
  }

  /// u / Left: back to the list.
  void closeReader() {
    _readerGeneration++;
    reader = null;
    notify();
  }

  /// n / p: the next (older) or previous (newer) message of the conversation rail.
  Future<void> openMember({required bool next}) async {
    final r = reader;
    if (r == null || !r.showsRail) return;
    final target = asText(r.navigation(r.id)[next ? 'next' : 'previous']);
    if (target.isEmpty) return;
    await open(target, true);
  }

  /// "Load images": fetches the blocked pictures through the backend and renders again.
  Future<void> loadImages() async {
    final a = account;
    final r = reader;
    if (a == null || r == null || r.imagesLoaded || r.imagesLoading) return;
    final generation = _readerGeneration;
    r.imagesLoading = true;
    notify();
    final data = <String, String>{};
    for (final url in r.remoteImageSources.take(40)) {
      try {
        final uri = await api.publicImage(url);
        if (uri.isNotEmpty) data[url] = uri;
      } on RpcError {
        // that one stays blocked
      }
      if (generation != _readerGeneration) return;
    }
    try {
      final rendered = await api.readerRender(a.id, r.id, readerKey: asText(r.view['readerKey']), allowRemoteImages: true, remoteImageData: data);
      if (generation != _readerGeneration) return;
      r.view = {...r.view, 'nativeRender': rendered['nativeRender']};
      r.imagesLoaded = true;
      if (data.length < r.remoteImageSources.length) tell('images_partly', [data.length, r.remoteImageSources.length]);
    } on RpcError catch (e) {
      if (generation == _readerGeneration) tell('images_failed', [e.message], true);
    } finally {
      r.imagesLoading = false;
      notify();
    }
  }

  // --- actions ------------------------------------------------------------------------------
  /// The ids an action takes: the checked rows, else the open message, else the cursor's row.
  List<String> targets() {
    if (checked.isNotEmpty) return checked.toList();
    final open = reader?.id;
    if (open != null) return [open];
    final c = current;
    return c == null ? const [] : [c.id];
  }

  bool canDo(MailOperation op) => switch (op) {
        MailOperation.archive => provider.can('archive') && mailbox != 'archive',
        MailOperation.star || MailOperation.unstar => provider.can('star'),
        MailOperation.spam => (provider.can('spam') || _imapFolders(account?.provider ?? '')) && mailbox != 'spam',
        MailOperation.trash => mailbox != 'trash',
        _ => true,
      };

  /// Whether "Not spam" (move back to Inbox) is available for the current account & mailbox.
  /// (omamail's JMAP mutation does not clear `mailboxIds/<junk>` or `$junk`, so only IMAP/Outlook/Gmail
  /// can move messages out of Spam on the server.)
  bool get canMarkNotSpam {
    final p = account?.provider ?? '';
    return mailbox == 'spam' && (p == 'imap' || p == 'outlook' || p == 'gmail');
  }

  final Map<String, bool> _uidExpungeSupported = {};

  /// Whether messages in the current mailbox can be permanently deleted from the server.
  /// Only Trash (outside search, since omamail searches across non-Trash folders) supports
  /// permanent deletion, and omamail 0.11.0 only exposes UID expunge for IMAP and Outlook.
  bool get canDeletePermanently {
    final a = account;
    if (a == null) return false;
    final p = a.provider;
    return mailbox == 'trash' &&
        query.isEmpty &&
        (p == 'imap' || p == 'outlook') &&
        _uidExpungeSupported[a.id] != false;
  }

  /// Cached spam/phishing verdict for [messageId] in [accountId] (default: active account).
  SpamVerdict? spamVerdict(String messageId, {String? accountId}) {
    final sf = spamFilter;
    final id = accountId ?? activeId;
    if (sf == null || id.isEmpty || !sf.config.enabledFor(id)) return null;
    return sf.verdictFor(id, messageId);
  }

  /// e, d, s, Shift+I, Shift+U: runs [op] with an optimistic display; reverts on failure.
  Future<bool> act(MailOperation op, {List<String>? ids, bool quiet = false}) async {
    final a = account;
    final targetIds = ids ?? targets();
    if (a == null || targetIds.isEmpty) return false;
    if (!canDo(op)) {
      if (!quiet) tell('action_unavailable', [op.name]);
      return false;
    }
    final before = List<Summary>.of(messages);
    final beforeCursor = cursor;
    final view = _view;
    final removes = op == MailOperation.archive || op == MailOperation.trash || op == MailOperation.spam ||
        (mailbox == 'unread' && op == MailOperation.read && !quiet) || (mailbox == 'starred' && op == MailOperation.unstar);
    final readerWasOpen = reader != null && targetIds.contains(reader!.id);
    final openBefore = reader?.id;
    final openBeforeSummary = reader?.summary;
    final openBeforeView = reader?.view;
    if (removes) {
      final firstIndex = messages.indexWhere((m) => targetIds.contains(m.id));
      messages = [for (final m in messages) if (!targetIds.contains(m.id)) m];
      checked.removeAll(targetIds);
      cursor = messages.isEmpty ? 0 : (firstIndex < 0 ? cursor : firstIndex).clamp(0, messages.length - 1);
      if (readerWasOpen) {
        // The reader moves on to the next message, as the list cursor does.
        if (messages.isEmpty) {
          closeReader();
        } else {
          unawaited(open(messages[cursor].id));
        }
      }
    } else {
      messages = [
        for (final m in messages)
          if (targetIds.contains(m.id))
            m.withFlags(
              unread: op == MailOperation.read ? false : (op == MailOperation.unread ? true : null),
              starred: op == MailOperation.star ? true : (op == MailOperation.unstar ? false : null),
            )
          else
            m,
      ];
      final r = reader;
      final s = r?.summary;
      if (r != null && s != null && targetIds.contains(r.id)) {
        r.view = {
          ...r.view,
          'nativeSummary': s.withFlags(
            unread: op == MailOperation.read ? false : (op == MailOperation.unread ? true : null),
            starred: op == MailOperation.star ? true : (op == MailOperation.unstar ? false : null),
          ).raw,
        };
      }
    }
    if (op == MailOperation.read || op == MailOperation.unread) _adjustUnread(a.id, before, targetIds, op);
    final hold = op == MailOperation.archive || op == MailOperation.trash || op == MailOperation.spam ? _holdUnread(a.id, before, targetIds) : null;
    notify();
    final undoable = removes && !quiet && actionDelay > Duration.zero && (op == MailOperation.archive || op == MailOperation.trash || op == MailOperation.spam);
    if (undoable) {
      _defer(_PendingAction(
          a.id,
          targetIds,
          view,
          before,
          beforeCursor,
          () => _send(a, op, targetIds, view, before, beforeCursor, quiet: quiet, removes: removes, told: true, hold: hold, openBeforeId: openBefore, openBeforeSummary: openBeforeSummary, openBeforeView: openBeforeView),
          readerId: readerWasOpen ? openBefore : null,
          nextReaderId: reader?.id,
          hold: hold));
      tell('done_${op.name}', [targetIds.length], false, true);
      return true;
    }
    return _send(a, op, targetIds, view, before, beforeCursor, quiet: quiet, removes: removes, hold: hold, openBeforeId: openBefore, openBeforeSummary: openBeforeSummary, openBeforeView: openBeforeView);
  }

  /// [op] to the server now; a failure puts the rows back (in the same view only).
  Future<bool> _send(MailAccount account, MailOperation op, List<String> targetIds, int view, List<Summary> before, int beforeCursor,
      {required bool quiet, required bool removes, bool told = false, _UnreadHold? hold, String? openBeforeId, Summary? openBeforeSummary, Map<String, dynamic>? openBeforeView}) async {
    final accountId = account.id;
    hold?.phase = _HoldPhase.sending;
    try {
      final List<String> failed;
      if (op == MailOperation.spam && _imapFolders(account.provider)) {
        final ok = await _moveToSpamOnServer(account, targetIds);
        failed = ok ? const [] : targetIds;
      } else {
        final result = await api.mailAct(accountId, op, targetIds);
        failed = [for (final id in asList(result['failedIds'])) asText(id)];
      }
      _settleUnread(hold, back: failed);
      if (op == MailOperation.spam && spamFilter != null) {
        for (final id in targetIds) {
          if (failed.contains(id)) continue;
          final s = before.where((m) => m.id == id).firstOrNull ?? (id == openBeforeId ? openBeforeSummary : null);
          if (s != null) {
            spamFilter!.trainSpam(accountId: accountId, summary: s, view: id == openBeforeId ? openBeforeView : null);
          }
        }
      }
      if (failed.isNotEmpty) {
        _revert(view, before, beforeCursor, failed);
        tell('action_partly_failed', [failed.length]);
      } else if (!quiet && removes && !told) {
        tell('done_${op.name}', [targetIds.length]);
      }
      return failed.isEmpty;
    } on RpcError catch (e) {
      _settleUnread(hold, back: targetIds, done: false);
      _revert(view, before, beforeCursor, targetIds);
      if (!quiet || e.message != 'mail_mailbox_unavailable') tell('action_failed', [e.message], true);
      return false;
    }
  }

  void _adjustUnread(String accountId, List<Summary> before, List<String> ids, MailOperation op) {
    if (mailbox != 'inbox' && mailbox != 'unread') return;
    var delta = 0;
    for (final m in before) {
      if (!ids.contains(m.id)) continue;
      if (op == MailOperation.read && m.unread) delta--;
      if (op == MailOperation.unread && !m.unread) delta++;
    }
    if (delta != 0 && unread.containsKey(accountId)) unread[accountId] = (unread[accountId]! + delta).clamp(0, 1 << 30);
  }

  /// The unread rows among [ids] leave the unread count now, not at the next check (which may
  /// come minutes later). Only the inbox and unread lists: those rows are the count's.
  _UnreadHold? _holdUnread(String accountId, List<Summary> before, List<String> ids) {
    if (mailbox != 'inbox' && mailbox != 'unread') return null;
    final out = {for (final m in before) if (m.unread && ids.contains(m.id)) m.id};
    if (out.isEmpty) return null;
    final hold = _UnreadHold(accountId, out);
    _unreadHolds.add(hold);
    if (unread.containsKey(accountId)) unread[accountId] = max(0, unread[accountId]! - out.length);
    return hold;
  }

  /// The server answered for [hold]: its rows in [back] count again (a failure, Undo). [done]: the
  /// rest went; a check that surely started after that confirms the count (see [_applyCheck]).
  void _settleUnread(_UnreadHold? hold, {Iterable<String> back = const [], bool done = true}) {
    if (hold == null || !_unreadHolds.contains(hold)) return;
    final returning = {for (final id in back) if (hold.ids.contains(id)) id};
    hold.ids.removeAll(returning);
    if (returning.isNotEmpty && unread.containsKey(hold.accountId)) unread[hold.accountId] = unread[hold.accountId]! + returning.length;
    if (!done || hold.ids.isEmpty) {
      _unreadHolds.remove(hold);
    } else {
      hold.phase = _HoldPhase.confirming;
      hold.settledAt = DateTime.now();
    }
    unawaited(api.mailCheck(hold.accountId).catchError((_) {}));
    notify();
  }

  /// Puts the rows of a failed action back — only into the list it started in ([view]). After a
  /// switch of account, mailbox or search the rows belong to another list (an IMAP id of one
  /// account may name another message in the next): nothing is merged; that list loads fresh
  /// from the server when it is shown again.
  void _revert(int view, List<Summary> before, int beforeCursor, List<String> ids) {
    if (view != _view) return;
    final restored = {for (final m in before) if (ids.contains(m.id)) m.id: m};
    final present = {for (final m in messages) m.id};
    messages = [
      for (final m in before)
        if (restored.containsKey(m.id)) restored[m.id]! else if (present.contains(m.id)) messages.firstWhere((x) => x.id == m.id),
    ];
    cursor = beforeCursor.clamp(0, messages.isEmpty ? 0 : messages.length - 1);
    notify();
  }

  /// s: stars or unstars the target (by the cursor's state).
  Future<void> toggleStar() async {
    final ids = targets();
    if (ids.isEmpty) return;
    final first = messages.where((m) => m.id == ids.first).firstOrNull ?? reader?.summary;
    await act(first != null && first.starred ? MailOperation.unstar : MailOperation.star, ids: ids);
  }

  /// v on IMAP (also Outlook, which omamail reads by IMAP): the folders a message can move to.
  Future<List<String>> moveTargets() async {
    final a = account;
    if (a == null || !_imapFolders(a.provider)) return const [];
    final result = await api.imapFolders(a.id);
    final names = <String>[];
    for (final f in asList(result['folders'])) {
      final m = asMap(f);
      final name = asText(m['id']).isNotEmpty ? asText(m['id']) : asText(m['name']);
      if (name.isNotEmpty && name.toUpperCase() != 'INBOX' && m['selectable'] != false) names.add(name);
    }
    return names;
  }

  bool get canMove => _imapFolders(account?.provider ?? '') && provider.can('move') && mailbox == 'inbox';

  static bool _imapFolders(String provider) => provider == 'imap' || provider == 'outlook';

  /// Moves the targets out of the inbox into [folder] (IMAP).
  Future<void> moveTo(String folder, {List<String>? ids}) async {
    final a = account;
    final moving = ids ?? targets();
    if (a == null || moving.isEmpty || !canMove) return;
    final before = List<Summary>.of(messages);
    final beforeCursor = cursor;
    final view = _view;
    final readerWasOpen = reader != null && moving.contains(reader!.id);
    final openBefore = reader?.id;
    messages = [for (final m in messages) if (!moving.contains(m.id)) m];
    checked.removeAll(moving);
    cursor = cursor.clamp(0, messages.isEmpty ? 0 : messages.length - 1);
    if (reader != null && moving.contains(reader!.id)) closeReader();
    final hold = _holdUnread(a.id, before, moving);
    notify();
    Future<bool> send({bool told = false}) async {
      hold?.phase = _HoldPhase.sending;
      try {
        await api.imapMove(a.id, moving, folder);
        _settleUnread(hold);
        if (!told) tell('done_move', [moving.length, folder]);
        return true;
      } on RpcError catch (e) {
        _settleUnread(hold, back: moving, done: false);
        _revert(view, before, beforeCursor, moving);
        tell('action_failed', [e.message], true);
        return false;
      }
    }

    if (actionDelay > Duration.zero) {
      _defer(_PendingAction(a.id, moving, view, before, beforeCursor, () => send(told: true), readerId: readerWasOpen ? openBefore : null, nextReaderId: reader?.id, hold: hold));
      tell('done_move', [moving.length, folder], false, true);
      return;
    }
    await send();
  }

  // --- Spam & phishing automatic scanning and user feedback ------------------------------------

  static const _junkFolderNames = {
    'spam', 'junk', 'junk email', 'junk e-mail', 'spamverdacht', 'unerwünscht',
    'courrier indésirable', 'correo no deseado', 'posta indesiderata',
    'ongewenste e-mail', 'lixo eletrônico', 'bulk', 'bulk mail',
  };

  /// Moves [ids] to Spam/Junk on the server across Gmail, JMAP, IMAP, and Outlook.
  /// Returns true on success; false when no Junk/Spam folder is available on this account.
  Future<bool> _moveToSpamOnServer(MailAccount a, List<String> ids) async {
    if (ids.isEmpty) return false;
    if (_imapFolders(a.provider)) {
      try {
        await api.imapSpam(a.id, ids);
        return true;
      } on RpcError catch (e) {
        if (e.message != 'imap_folder_unavailable' && e.message != 'mail_mailbox_unavailable') rethrow;
        // Fallback: inspect server folder labels (decoded UTF-8 `name`, raw IMAP UTF-7 `id`)
        // for localized Junk/Spam folders without RFC 6154 \Junk flag.
        try {
          final folders = await api.imapFolders(a.id);
          final special = asMap(folders['special']);
          var target = asText(special['\\junk']);
          if (target.isEmpty) {
            final candidates = asList(folders['labels']).isNotEmpty ? asList(folders['labels']) : asList(folders['folders']);
            for (final f in candidates) {
              final m = asMap(f);
              final wireId = asText(m['id']).isNotEmpty ? asText(m['id']) : asText(m['name']);
              final displayName = asText(m['name']).isNotEmpty ? asText(m['name']) : wireId;
              final delim = asText(m['delimiter']);
              final parts = delim.isNotEmpty ? displayName.split(delim) : displayName.split(RegExp(r'[./]'));
              final leaf = parts.last.trim().toLowerCase();
              if (_junkFolderNames.contains(leaf) && m['selectable'] != false && wireId.isNotEmpty) {
                target = wireId;
                break;
              }
            }
          }
          if (target.isEmpty) return false;
          await api.imapMove(a.id, ids, target);
          return true;
        } on RpcError {
          return false;
        }
      }
    }
    final info = providers[a.provider] ?? ProviderInfo.fallback;
    if (!info.can('spam')) return false;
    final res = await api.mailAct(a.id, MailOperation.spam, ids);
    final failed = [for (final id in asList(res['failedIds'])) asText(id)];
    return failed.isEmpty;
  }

  Future<bool> _moveToInboxOnServer(MailAccount a, List<String> ids) async {
    if (ids.isEmpty) return false;
    switch (a.provider) {
      case 'imap' || 'outlook':
        await api.imapNotSpam(a.id, ids);
        return true;
      case 'gmail':
        final res = await api.gmailNotSpam(a.id, ids);
        if (res['queued'] == true) {
          final ticket = asText(res['ticket']);
          if (ticket.isNotEmpty) {
            final c = _gmailTickets.putIfAbsent(ticket, () => Completer<Map<String, dynamic>>());
            try {
              final settled = await c.future.timeout(const Duration(seconds: 30));
              if (settled['ok'] != true) {
                throw RpcError(-32000, asText(settled['error']).isEmpty ? 'gmail_modify_failed' : asText(settled['error']), 'gmail.batchModify');
              }
            } finally {
              _gmailTickets.remove(ticket);
            }
          }
        }
        return true;
      default:
        return false;
    }
  }

  /// Marks [ids] as "Not spam":
  /// - In the Spam mailbox, moves them back to Inbox and trains the local filter as ham.
  /// - In Inbox/Unread/Search, dismisses the threat banner/badge and trains the local filter as ham.
  Future<bool> markNotSpam({List<String>? ids, bool trustSender = false}) async {
    final a = account;
    final targetIds = ids ?? targets();
    if (a == null || targetIds.isEmpty) return false;

    final sf = spamFilter;
    final currentView = reader?.view;
    final inSpam = mailbox == 'spam';

    if (!inSpam) {
      if (sf != null) {
        for (final id in targetIds) {
          final s = messages.where((m) => m.id == id).firstOrNull ?? (reader?.id == id ? reader?.summary : null);
          if (s != null) {
            sf.trainHam(accountId: a.id, summary: s, view: reader?.id == id ? currentView : null, trustSenderToo: trustSender);
          } else {
            sf.dismissWarning(a.id, id);
          }
        }
      }
      tell(trustSender ? 'sender_trusted' : 'done_not_spam', [targetIds.length]);
      notify();
      return true;
    }

    if (!canMarkNotSpam) {
      tell('action_unavailable', ['not_spam']);
      return false;
    }

    final before = List<Summary>.of(messages);
    final beforeCursor = cursor;
    final view = _view;
    final readerWasOpen = reader != null && targetIds.contains(reader!.id);
    final openBefore = reader?.id;
    final openBeforeSummary = reader?.summary;
    final firstIndex = messages.indexWhere((m) => targetIds.contains(m.id));
    messages = [for (final m in messages) if (!targetIds.contains(m.id)) m];
    checked.removeAll(targetIds);
    cursor = messages.isEmpty ? 0 : (firstIndex < 0 ? cursor : firstIndex).clamp(0, messages.length - 1);
    if (readerWasOpen) {
      if (messages.isEmpty) {
        closeReader();
      } else {
        unawaited(open(messages[cursor].id));
      }
    }
    notify();

    Future<bool> send({bool told = false}) async {
      try {
        final ok = await _moveToInboxOnServer(a, targetIds);
        if (!ok) {
          _revert(view, before, beforeCursor, targetIds);
          tell('action_unavailable', ['not_spam']);
          return false;
        }
        if (sf != null) {
          for (final id in targetIds) {
            final s = before.where((m) => m.id == id).firstOrNull ?? (id == openBefore ? openBeforeSummary : null);
            if (s != null) {
              sf.trainHam(accountId: a.id, summary: s, view: id == openBefore ? currentView : null, trustSenderToo: trustSender);
            }
          }
        }
        if (!told) tell('done_not_spam', [targetIds.length]);
        unawaited(api.mailCheck(a.id).catchError((_) {}));
        return true;
      } on RpcError catch (e) {
        _revert(view, before, beforeCursor, targetIds);
        tell('action_failed', [e.message], true);
        return false;
      }
    }

    if (actionDelay > Duration.zero) {
      _defer(_PendingAction(a.id, targetIds, view, before, beforeCursor, () => send(told: true), readerId: readerWasOpen ? openBefore : null, nextReaderId: reader?.id));
      tell('done_not_spam', [targetIds.length], false, true);
      return true;
    }
    return send();
  }

  /// Adds [emailOrDomain] to the trusted senders list and clears any active threat warning for [messageId].
  void trustSender(String emailOrDomain, {String? messageId}) {
    final sf = spamFilter;
    final a = account;
    if (sf == null || a == null) return;
    sf.addTrustedSender(emailOrDomain);
    if (messageId != null) {
      final s = messages.where((m) => m.id == messageId).firstOrNull ?? (reader?.id == messageId ? reader?.summary : null);
      if (s != null) sf.trainHam(accountId: a.id, summary: s, view: reader?.id == messageId ? reader?.view : null);
    }
    tell('sender_trusted', [emailOrDomain]);
    notify();
  }

  /// Adds [emailOrDomain] to the blocked senders list and quarantines [messageId] if in Inbox/Unread.
  Future<void> blockSender(String emailOrDomain, {String? messageId}) async {
    final sf = spamFilter;
    final a = account;
    if (sf == null || a == null) return;
    sf.addBlockedSender(emailOrDomain);
    tell('sender_blocked_notice', [emailOrDomain]);
    if (messageId != null && mailbox != 'spam') {
      if (sf.config.spamAction == SpamAction.move && canDo(MailOperation.spam)) {
        await act(MailOperation.spam, ids: [messageId], quiet: true);
      } else {
        sf.markBlockedMessage(accountId: a.id, messageId: messageId, senderEmail: emailOrDomain);
        notify();
      }
    } else {
      notify();
    }
  }

  /// Sets the message list grouping mode (none, sender, or subject).
  void setGrouping(MessageGrouping mode) {
    if (grouping == mode) return;
    grouping = mode;
    notify();
  }

  /// Cached `List-Unsubscribe` metadata for [messageId] if already loaded, else null.
  UnsubscribeInfo? unsubscribeInfo(String messageId, {String? accountId}) {
    final acc = accountId ?? activeId;
    if (acc.isEmpty) return null;
    final cached = _unsubscribeCache['$acc:$messageId'];
    if (cached != null) return cached;
    if (acc == activeId && reader?.id == messageId && !reader!.loading && reader!.unsubscribe.isNotEmpty) {
      return reader!.unsubscribe;
    }
    return null;
  }

  /// Loads `List-Unsubscribe` metadata for [messageId] (from cache, open reader, or `mail.read`).
  Future<UnsubscribeInfo> loadUnsubscribeInfo(String messageId, {String? accountId}) async {
    final acc = accountId ?? activeId;
    if (acc.isEmpty) return const UnsubscribeInfo();
    final key = '$acc:$messageId';
    final cached = _unsubscribeCache[key];
    if (cached != null) return cached;
    if (acc == activeId && reader?.id == messageId && !reader!.loading && reader!.unsubscribe.isNotEmpty) {
      _unsubscribeCache[key] = reader!.unsubscribe;
      return reader!.unsubscribe;
    }
    try {
      final res = await api.mailRead(acc, messageId);
      final info = UnsubscribeInfo.from(asMap(res['message'])['unsubscribe']);
      _unsubscribeCache[key] = info;
      if (!_disposed && acc == activeId && reader?.id == messageId) {
        reader!._unsubscribeOverride = info;
        notify();
      }
      return info;
    } on Object {
      return const UnsubscribeInfo();
    }
  }

  /// Unsubscribes from the mailing list of [messageId] using RFC 8058 one-click POST when
  /// supported, or by opening the `List-Unsubscribe` URL / `mailto:` link externally.
  Future<bool> unsubscribe(String messageId) async {
    final a = account;
    if (a == null) return false;
    final info = await loadUnsubscribeInfo(messageId, accountId: a.id);
    if (info.isEmpty) {
      tell('unsubscribe_unavailable', []);
      return false;
    }
    if (info.oneClick && info.primaryUrl.isNotEmpty) {
      try {
        await api.publicUnsubscribe(info.primaryUrl);
        tell('unsubscribed', [info.targetLabel]);
        return true;
      } on RpcError catch (e) {
        tell('unsubscribe_failed', [e.message], true);
        return false;
      }
    }
    if (info.primaryUrl.isNotEmpty) {
      await openExternal(info.primaryUrl);
      tell('unsubscribe_opened', [info.targetLabel]);
      return true;
    }
    if (info.primaryMailto.isNotEmpty) {
      final uri = info.primaryMailto.toLowerCase().startsWith('mailto:') ? info.primaryMailto : 'mailto:${info.primaryMailto}';
      await openExternal(uri);
      tell('unsubscribe_opened', [info.targetLabel]);
      return true;
    }
    tell('unsubscribe_unavailable', []);
    return false;
  }

  /// Prepares external phishing/spam reporting context (accountId, summary, view, verdict, and
  /// extracted links) for [messageId] without marking the message read.
  Future<({String accountId, Summary summary, Map<String, dynamic>? view, SpamVerdict? verdict, List<ReportableLink> links})?> preparePhishingReport(
      String messageId, {String? accountId}) async {
    final a = accountId == null ? account : accounts.where((x) => x.id == accountId).firstOrNull;
    if (a == null) return null;
    final isCurrentAccount = a.id == activeId;
    final summary = isCurrentAccount
        ? ((reader?.id == messageId ? reader?.summary : null) ?? messages.where((m) => m.id == messageId).firstOrNull)
        : null;
    if (summary == null) return null;
    Map<String, dynamic>? view;
    if (isCurrentAccount && reader?.id == messageId && reader!.view.isNotEmpty) {
      view = reader!.view;
    } else {
      try {
        view = await api.readerOpen(a.id, messageId, requestId: api.requestId('report'));
      } on Object {
        view = null;
      }
    }
    final verdict = spamVerdict(messageId, accountId: a.id);
    final links = extractReportableLinks(summary: summary, view: view, verdict: verdict);
    return (accountId: a.id, summary: summary, view: view, verdict: verdict, links: links);
  }

  /// Builds a forward-style phishing report draft for [target] using [accountId] (or the active account).
  Draft? phishingReportDraft({
    String? accountId,
    required Summary summary,
    Map<String, dynamic>? view,
    SpamVerdict? verdict,
    required EmailReportTarget target,
    bool redactOwnAddress = true,
    bool includeHeaders = true,
    bool stripLinkQueries = true,
  }) {
    final a = accountId == null ? account : accounts.where((x) => x.id == accountId).firstOrNull;
    if (a == null) return null;
    return buildPhishingReportDraft(
      accountId: a.id,
      ownEmail: a.email,
      summary: summary,
      view: view,
      verdict: verdict,
      target: target,
      redactOwnAddress: redactOwnAddress,
      includeHeaders: includeHeaders,
      stripLinkQueries: stripLinkQueries,
    );
  }

  static const _maxAutoScanBatch = 15;

  void _scheduleSpamScan(MailAccount a, List<Summary> candidates) {
    final sf = spamFilter;
    if (_disposed || sf == null || !sf.config.enabledFor(a.id)) return;
    final pending = _pendingIds(a.id);
    final unseen = [
      for (final m in candidates)
        if (!m.isSent && !m.isDraft && !pending.contains(m.id) && !sf.isScanned(a.id, m.id)) m,
    ];
    if (unseen.isEmpty) return;
    if (_scanningAccounts.contains(a.id)) {
      _rescanPending.add(a.id);
      return;
    }
    unawaited(_scanCandidates(a, unseen.take(_maxAutoScanBatch).toList(), force: false));
  }

  Future<void> _scanAccountInbox(String accountId) async {
    final sf = spamFilter;
    if (_disposed || sf == null || !sf.config.enabledFor(accountId)) return;
    final a = accounts.where((x) => x.id == accountId).firstOrNull;
    if (a == null) return;
    if (_scanningAccounts.contains(a.id)) {
      _rescanPending.add(a.id);
      return;
    }
    try {
      final page = await api.mailList(a.id, mailbox: 'inbox', limit: _maxAutoScanBatch);
      if (_disposed) return;
      final pending = _pendingIds(a.id);
      final list = [for (final m in asList(page['messages'])) Summary(asMap(m))];
      final unseen = [
        for (final m in list)
          if (!m.isSent && !m.isDraft && !pending.contains(m.id) && !sf.isScanned(a.id, m.id)) m,
      ];
      if (unseen.isEmpty) return;
      await _scanCandidates(a, unseen, force: false);
    } on Object {
      // non-fatal: background check failures are already reported by mail.watch
    }
  }

  /// Manually scans the active (or specified) account's inbox messages now (Settings › Scan inbox now).
  Future<({int scanned, int spam, int phishing, int moved})> scanInboxNow({String? accountId}) async {
    final sf = spamFilter;
    final a = accountId == null ? account : accounts.where((x) => x.id == accountId).firstOrNull;
    if (sf == null || a == null) return (scanned: 0, spam: 0, phishing: 0, moved: 0);
    if (_scanningAccounts.contains(a.id)) return (scanned: 0, spam: 0, phishing: 0, moved: 0);
    try {
      final page = await api.mailList(a.id, mailbox: 'inbox', limit: 30);
      final pending = _pendingIds(a.id);
      final list = [
        for (final m in asList(page['messages']))
          if (!pending.contains(asText(asMap(m)['id']))) Summary(asMap(m)),
      ];
      return await _scanCandidates(a, list, force: true);
    } on Object {
      return (scanned: 0, spam: 0, phishing: 0, moved: 0);
    }
  }

  Future<({int scanned, int spam, int phishing, int moved})> _scanCandidates(MailAccount a, List<Summary> candidates, {required bool force}) async {
    final sf = spamFilter;
    if (_disposed || sf == null || !sf.config.enabledFor(a.id) || candidates.isEmpty) {
      return (scanned: 0, spam: 0, phishing: 0, moved: 0);
    }
    if (!_scanningAccounts.add(a.id)) {
      _rescanPending.add(a.id);
      return (scanned: 0, spam: 0, phishing: 0, moved: 0);
    }
    scanningSpam = true;
    notify();
    var scanned = 0, spamCount = 0, phishingCount = 0, movedCount = 0;
    try {
      for (final m in candidates) {
        if (_disposed || !sf.config.enabledFor(a.id)) break;
        if (_pendingIds(a.id).contains(m.id)) continue;
        final cached = sf.verdictFor(a.id, m.id);
        if (cached != null && cached.userDismissed) continue;
        if (!force && sf.isScanned(a.id, m.id)) continue;
        if (m.isSent || m.isDraft) continue;
        Map<String, dynamic>? view;
        try {
          // reader.open fetches full headers + body + links without ever marking the message read.
          view = await api.readerOpen(a.id, m.id, requestId: api.requestId('spam'));
        } on Object {
          // Fall back to summary-only analysis if full fetch fails transiently.
          view = null;
        }
        if (_disposed) break;
        SpamVerdict verdict;
        try {
          // If full fetch failed transiently and summary alone looks clean, don't permanently mark
          // scanned so a subsequent check can inspect headers/links/attachments once online.
          final preview = view == null ? sf.evaluate(accountId: a.id, summary: m, view: null, record: false) : null;
          if (view == null && preview != null && !preview.level.isThreat) {
            continue;
          }
          verdict = sf.evaluate(accountId: a.id, summary: m, view: view);
        } on Object {
          continue;
        }
        scanned++;
        if (verdict.level == ThreatLevel.spam) spamCount++;
        if (verdict.level == ThreatLevel.phishing) phishingCount++;

        // Never yank the message currently open in the reader out from under the user's eyes.
        final currentlyReading = a.id == activeId && reader?.id == m.id;
        if (verdict.shouldAutoMove && !currentlyReading && !_pendingIds(a.id).contains(m.id)) {
          try {
            final moved = await _moveToSpamOnServer(a, [m.id]);
            if (moved) {
              sf.markAutoMoved(a.id, m.id);
              movedCount++;
              // Remove moved row immediately so user cannot click a stale message while the batch finishes.
              if (!_disposed && a.id == activeId && (mailbox == 'inbox' || mailbox == 'unread')) {
                final idx = messages.indexWhere((x) => x.id == m.id);
                if (idx >= 0) {
                  final wasUnread = messages[idx].unread;
                  messages = [for (final x in messages) if (x.id != m.id) x];
                  checked.remove(m.id);
                  cursor = messages.isEmpty ? 0 : cursor.clamp(0, messages.length - 1);
                  if (wasUnread && unread.containsKey(a.id)) {
                    unread[a.id] = max(0, unread[a.id]! - 1);
                  }
                  notify();
                }
              }
            }
          } on Object {
            // Leave in Inbox with visible warning banner if server move fails.
          }
        }
      }
      if (movedCount > 0 && !_disposed) {
        tell('auto_moved_spam', [movedCount]);
        unawaited(api.mailCheck(a.id).catchError((_) {}));
      }
    } finally {
      _scanningAccounts.remove(a.id);
      scanningSpam = _scanningAccounts.isNotEmpty;
      final rescan = _rescanPending.remove(a.id);
      if (!_disposed) {
        notify();
        if (rescan) unawaited(_scanAccountInbox(a.id));
      }
    }
    return (scanned: scanned, spam: spamCount, phishing: phishingCount, moved: movedCount);
  }

  // --- Undo (z, the snackbar) -----------------------------------------------------------------
  final Map<String, Set<String>> _deletingIds = {};

  Set<String> _pendingIds(String accountId) => {
        for (final p in [..._pending, ..._executing.keys])
          if (p.accountId == accountId) ...p.ids,
        ...?_deletingIds[accountId],
      };

  void _defer(_PendingAction p) {
    _pending.add(p);
    p.timer = Timer(actionDelay, () => unawaited(_runPending(p)));
  }

  Future<void> _runPending(_PendingAction p) async {
    if (!_pending.remove(p)) return;
    p.timer?.cancel();
    final call = p.run();
    _executing[p] = call;
    notify();
    try {
      await call;
    } finally {
      _executing.remove(p);
      notify();
    }
  }

  /// z / the snackbar's Undo: the last waiting action is cancelled (it never reached the server)
  /// and its rows come back where they were, if that list is still shown (another list loads
  /// them fresh from the server, where they never left). False: nothing to undo (too late).
  bool undoLast() {
    final p = _pending.isEmpty ? null : _pending.removeLast();
    if (p == null) {
      tell('undo_none');
      return false;
    }
    p.timer?.cancel();
    _settleUnread(p.hold, back: List.of(p.hold?.ids ?? const <String>{}), done: false);
    _restore(p);
    tell('undone', [p.ids.length]);
    // Another list is shown (account, mailbox or search changed meanwhile): it hid the rows
    // while they waited; load it again so they show.
    if (p.view != _view && p.accountId == activeId) unawaited(load(quiet: true));
    return true;
  }

  /// Undo's rows back into the list as it is now (rows that came meanwhile stay): each after the
  /// nearest row that was above it before. The cursor goes to the first; when the reader showed
  /// one of them (and moved on or closed), it shows that one again.
  void _restore(_PendingAction p) {
    if (p.view != _view) {
      notify();
      return;
    }
    final out = List<Summary>.of(messages);
    final listed = {for (final m in out) m.id};
    String? first;
    for (var i = 0; i < p.before.length; i++) {
      final m = p.before[i];
      if (!p.ids.contains(m.id) || listed.contains(m.id)) continue;
      var at = 0;
      for (var j = i - 1; j >= 0; j--) {
        final k = out.indexWhere((x) => x.id == p.before[j].id);
        if (k >= 0) {
          at = k + 1;
          break;
        }
      }
      out.insert(at, m);
      listed.add(m.id);
      first ??= m.id;
    }
    messages = out;
    if (first != null) {
      final back = p.readerId;
      // The reader showed one of them and still shows what the action left it on (the next
      // message, or nothing): it shows that one again. Another message opened since stays.
      if (back != null && listed.contains(back) && reader?.id == p.nextReaderId) {
        cursor = messages.indexWhere((m) => m.id == back);
        unawaited(open(back));
      } else {
        cursor = messages.indexWhere((m) => m.id == first);
      }
    }
    notify();
  }

  /// Quitting: every waiting action goes to the server now, and this waits for those already on
  /// their way. One flush at a time: a second quit waits for the same one.
  Future<void> flushPending() => _flushing ??= () async {
        try {
          final all = List.of(_pending);
          await Future.wait([for (final p in all) _runPending(p), ..._executing.values, ..._inFlightDeletes]);
        } finally {
          _flushing = null;
        }
      }();

  // --- for the AI ---------------------------------------------------------------------------
  /// A message's view for the AI (`reader.open`, never marks it read).
  Future<Map<String, dynamic>> viewFor(String accountId, String id) => api.readerOpen(accountId, id, requestId: api.requestId('ai'));

  /// The open conversation's message ids, oldest first (just the open message without one).
  List<String> threadIds() {
    final r = reader;
    if (r == null) return const [];
    final ids = [for (final s in r.stops.reversed) asText(s['id'])].where((id) => id.isNotEmpty).toList();
    return ids.isEmpty ? [r.id] : ids;
  }

  /// A key for the open conversation (the provider's thread, else its oldest message).
  String threadKey() {
    final r = reader;
    if (r == null) return '';
    final t = r.summary?.threadId ?? '';
    return t.isNotEmpty ? 't:$t' : 'm:${threadIds().first}';
  }

  /// The thread a draft answers: the open conversation when it is that reply's, else none.
  List<String> threadIdsFor(Draft draft) {
    if (draft.kind == DraftKind.fresh || draft.kind == DraftKind.forward) return const [];
    final r = reader;
    if (r == null) return const [];
    final s = r.summary;
    if (s != null && (s.messageId == draft.inReplyTo || (draft.threadId.isNotEmpty && s.threadId == draft.threadId))) return threadIds();
    return const [];
  }

  /// The texts of up to [max] of the account's sent messages (for "my tone"; read here, never
  /// sent anywhere by this).
  Future<List<String>> sentTexts(String accountId, {int max = 40}) async {
    final page = await api.mailList(accountId, mailbox: 'sent', limit: max);
    final out = <String>[];
    for (final m in asList(page['messages']).take(max)) {
      final id = asText(asMap(m)['id']);
      if (id.isEmpty) continue;
      try {
        final view = await viewFor(accountId, id);
        final body = asMap(asMap(view['nativeContent'])['body']);
        final text = asText(body['text']);
        if (text.trim().isNotEmpty) out.add(text);
      } on RpcError {
        continue;
      }
    }
    return out;
  }

  // --- attachments ----------------------------------------------------------------------------
  /// The open message's attachment [file] (an entry of [ReaderState.attachments]) opened with the
  /// user's saved app for its type, or the desktop's default app. omamail refuses to open active
  /// content (web pages, scripts, programs): Save still works for those. The stored path, or null.
  Future<String?> openAttachment(Map<String, dynamic> file) => _keepAttachment(file, open: true);

  /// Opens [file] with [app] (or the desktop's default app when [app] is null), ignoring any
  /// saved association for this one open.
  Future<String?> openAttachmentWith(Map<String, dynamic> file, AttachmentApp? app) =>
      _keepAttachment(file, open: true, explicitApp: true, app: app);

  /// [file] saved into Downloads (a taken name gets a number, nothing is overwritten).
  Future<String?> saveAttachment(Map<String, dynamic> file) => _keepAttachment(file, open: false);

  /// [file] saved at [path] the user chose (Save as…).
  Future<String?> saveAttachmentAs(Map<String, dynamic> file, String path) => _keepAttachment(file, open: false, to: path);

  static String _nameOf(Map<String, dynamic> file) => asText(file['filename']).isEmpty ? 'attachment' : asText(file['filename']);

  static String attachmentKey(String messageId, Map<String, dynamic> file) => '$messageId/${asText(file['attachmentId'])}';

  Future<String?> _keepAttachment(
    Map<String, dynamic> file, {
    required bool open,
    String? to,
    bool explicitApp = false,
    AttachmentApp? app,
  }) async {
    final a = account;
    final r = reader;
    final name = _nameOf(file);
    final id = asText(file['attachmentId']);
    if (a == null || r == null || id.isEmpty) {
      tell('attachment_unavailable', [name], true);
      return null;
    }
    final key = attachmentKey(r.id, file);
    if (!busyAttachments.add(key)) return null;
    notify();
    try {
      final data = await api.attachmentData(a.id, a.provider, r.id, id);
      if (to != null) {
        await File(to).writeAsBytes(decodeAttachment(data), flush: true);
        tell('attachment_saved', [to.split('/').last, File(to).parent.path]);
        return to;
      }
      final path = await api.attachmentStore(name, data, open: open);
      if (open) {
        final chosen = explicitApp ? app : attachmentAppFor?.call(attachmentTypeKeyOf(file));
        if (chosen != null) {
          await openWithApp(path, chosen);
        } else {
          await openExternal(path);
        }
        tell('attachment_opening', [name]);
      } else {
        final at = path.lastIndexOf('/');
        tell('attachment_saved', at > 0 ? [path.substring(at + 1), path.substring(0, at)] : [path, '']);
      }
      return path;
    } on RpcError catch (e) {
      tell(e.message == 'attachment_open_refused' ? 'attachment_open_refused' : (open ? 'attachment_open_failed' : 'attachment_save_failed'), [name, e.message], true);
      return null;
    } on Object catch (e) {
      tell(open ? 'attachment_open_failed' : 'attachment_save_failed', [name, e is FileSystemException ? (e.osError?.message ?? e.message) : '$e'], true);
      return null;
    } finally {
      busyAttachments.remove(key);
      notify();
    }
  }

  /// Bytes of base64 as the providers send it (Gmail: URL-safe, sometimes without padding).
  static List<int> decodeAttachment(String data) =>
      base64.decode(base64.normalize(data.replaceAll(RegExp(r'\s'), '').replaceAll('-', '+').replaceAll('_', '/')));

  /// The files at [paths] (picked or dropped) added to a draft's [into]. One too big, unreadable
  /// or beyond [maxAttachmentBytes] together is left out and said; the rest are added. How many.
  Future<int> attachFiles(List<DraftAttachment> into, List<String> paths) async {
    var added = 0;
    for (final path in paths) {
      final name = path.split('/').last;
      try {
        final file = DraftAttachment.fromRead(await api.attachmentRead(path));
        if (into.fold<int>(0, (n, a) => n + a.size) + file.size > maxAttachmentBytes) {
          tell('attachments_too_large', [name, maxAttachmentBytes ~/ (1024 * 1024)], true);
          continue;
        }
        into.add(file);
        added++;
      } on RpcError catch (e) {
        tell(e.message == 'attachment_too_large' ? 'attachments_too_large' : 'attach_failed', e.message == 'attachment_too_large' ? [name, maxAttachmentBytes ~/ (1024 * 1024)] : [name, e.message], true);
      }
    }
    notify();
    return added;
  }

  /// A forward carries the original's attachments: their bytes are fetched first, so the draft
  /// never claims a file it does not hold. One that cannot be fetched is left out and said.
  Future<void> _forwardAttachments(MailAccount a, ReaderState r, Draft draft) async {
    final missing = <String>[];
    for (final file in r.attachments) {
      final name = _nameOf(file);
      final id = asText(file['attachmentId']);
      try {
        if (id.isEmpty) throw RpcError(-32000, 'attachment_unavailable');
        final data = await api.attachmentData(a.id, a.provider, r.id, id);
        final size = decodeAttachment(data).length;
        if (draft.attachmentBytes + size > maxAttachmentBytes) throw RpcError(-32000, 'attachment_too_large');
        final type = asText(file['mimeType']);
        draft.attachments.add(DraftAttachment(filename: name, mimeType: type.isEmpty ? 'application/octet-stream' : type, size: size, data: data));
      } on Object {
        missing.add(name);
      }
    }
    if (missing.isNotEmpty) tell('forward_attachments_missing', [missing.join(', ')], true);
  }

  // --- composing ----------------------------------------------------------------------------
  Draft newDraft() => Draft(accountId: activeId);

  /// r / a / f: a draft answering (or forwarding) the open message (or the cursor's).
  Future<Draft?> replyDraft(DraftKind kind) async {
    final a = account;
    if (a == null) return null;
    var r = reader;
    if (r == null || r.loading) {
      if (current == null) return null;
      await open(current!.id);
      r = reader;
    }
    final summary = r?.summary;
    if (r == null || summary == null) return null;
    final text = r.plainText;
    final own = a.email.toLowerCase();
    if (kind == DraftKind.forward) {
      final header = [
        '---------- Forwarded message ----------',
        'From: ${summary.from.address}',
        'Date: ${summary.fullTime}',
        'Subject: ${summary.subject}',
        if (summary.to.isNotEmpty) 'To: ${summary.to.map((p) => p.address).join(', ')}',
      ].join('\n');
      final subject = RegExp(r'^\s*(fwd?|wg)\s*:', caseSensitive: false).hasMatch(summary.subject) ? summary.subject : 'Fwd: ${summary.subject}';
      final draft = Draft(accountId: a.id, subject: subject, body: '\n\n$header\n\n$text', kind: kind);
      await _forwardAttachments(a, r, draft);
      return draft;
    }
    final composed = await api.messageComposeText(summary: summary.raw, body: text);
    final replyTo = summary.replyTo.email.isNotEmpty ? summary.replyTo : summary.from;
    final to = <String>[];
    final cc = <String>[];
    final seen = <String>{own};
    void add(List<String> into, Person p) {
      if (p.email.isEmpty || seen.contains(p.email.toLowerCase())) return;
      seen.add(p.email.toLowerCase());
      into.add(p.address);
    }

    if (summary.isSent) {
      for (final p in summary.to) {
        add(to, p);
      }
    } else {
      add(to, replyTo);
    }
    if (kind == DraftKind.replyAll) {
      for (final p in [...summary.to, ...summary.cc]) {
        add(cc, p);
      }
    }
    final refs = summary.messageId;
    return Draft(
      accountId: a.id,
      to: to.join(', '),
      cc: cc.join(', '),
      subject: asText(composed['replySubject']).isNotEmpty ? asText(composed['replySubject']) : 'Re: ${summary.subject}',
      body: asText(composed['body']),
      inReplyTo: summary.messageId,
      references: refs,
      threadId: summary.threadId,
      kind: kind,
    );
  }

  /// The first address of [draft] that is not one, or null.
  static String? badAddress(Draft draft) {
    for (final field in [draft.to, draft.cc, draft.bcc]) {
      for (final entry in splitAddresses(field)) {
        if (!validEmail(bareAddress(entry))) return entry;
      }
    }
    return null;
  }

  /// Ctrl+Enter: composes the MIME and queues it in the outbox; it leaves after
  /// [undoSeconds] unless Alt+Z takes it back. Throws [SendProblem].
  ///
  /// No double delivery: when `outbox.enqueue` fails without a clear answer (a lost reply, a
  /// timeout, a backend restart) the backend may still have queued the message. The send id
  /// and the composed MIME are then kept for this draft ([Draft.localId]); the next Send first
  /// asks `outbox.snapshot` for that id: found, the earlier attempt counts (or, when the text
  /// changed meanwhile, is taken back while it still waits, else refused as already sent);
  /// not found, the same id goes again (the backend's dedup answers a late duplicate, and a
  /// changed text under the same id is refused as `outbox_send_id_conflict` instead of being
  /// sent twice).
  Future<String> send(Draft draft) async {
    final a = accounts.where((x) => x.id == draft.accountId).firstOrNull ?? account;
    if (a == null) throw SendProblem('no_account');
    if (!draft.hasRecipients) throw SendProblem('no_recipients');
    final bad = badAddress(draft);
    if (bad != null) throw SendProblem('bad_address', bad);
    final fingerprint = '${a.id}\u0000${a.email}\u0000${a.senderName}\u0000${draft.fingerprint}';
    var pending = _uncertain[draft.localId];
    if (pending != null) {
      final done = await _reconcile(pending, fingerprint, draft);
      if (done != null) return done;
      pending = _uncertain[draft.localId];
    }
    if (pending != null && pending.accountId != a.id) {
      // Another account now: the old id does not protect it. The earlier attempt was not in its
      // outbox when asked, so it never arrived there.
      _uncertain.remove(draft.localId);
      pending = null;
    }
    var payload = pending?.payloads[fingerprint];
    if (payload == null) {
      final Map<String, dynamic> composed;
      try {
        composed = await api.messageCompose({
          'from': a.email,
          'fromName': a.senderName,
          'accountAddress': a.email,
          'to': draft.to.trim(),
          'cc': draft.cc.trim(),
          'bcc': draft.bcc.trim(),
          'replyTo': '',
          'signature': '',
          'signatureHtml': '',
          'subject': draft.subject,
          'body': draft.body,
          'attachments': [for (final f in draft.attachments) f.toPayload()],
          'threadId': draft.threadId,
          'inReplyTo': draft.inReplyTo,
          'references': draft.references,
          'draftId': draft.draftId,
        });
      } on RpcError catch (e) {
        throw SendProblem('compose_failed', e.message);
      }
      payload = {
        'raw': composed['raw'],
        if (draft.threadId.isNotEmpty) 'threadId': draft.threadId,
        if (draft.draftId.isNotEmpty) 'draftId': draft.draftId,
      };
    }
    final sendId = pending?.sendId ?? 'maprisma-send-${DateTime.now().microsecondsSinceEpoch}';
    final attempt = pending ?? _PendingSend(sendId, a.id, a.provider);
    attempt.payloads[fingerprint] = payload;
    // Kept until the outbox answered: whatever happens next, a retry reuses this id.
    _uncertain[draft.localId] = attempt;
    try {
      final result = await api.outboxEnqueue(a.id, a.provider, payload, sendId: sendId, delaySeconds: undoSeconds);
      _applyOutbox(asMap(result['snapshot']));
    } on RpcError catch (e) {
      if (e.message == 'outbox_send_id_conflict') {
        // The earlier attempt arrived meanwhile with the older text: the next Send sorts it out.
        throw SendProblem('send_uncertain', e.message);
      }
      if (_refusedBeforeQueueing.contains(e.message)) _uncertain.remove(draft.localId);
      throw SendProblem(_uncertain.containsKey(draft.localId) ? 'send_uncertain' : 'queue_failed', e.message);
    }
    _uncertain.remove(draft.localId);
    _lastSend = _LastSend(sendId, a.id, draft.copy());
    tell(undoSeconds > 0 ? 'send_queued' : 'send_now', [undoSeconds]);
    return sendId;
  }

  /// Ctrl+S: composes the MIME and saves [draft] to the account's Drafts folder without sending.
  /// Replaces an existing server draft when [Draft.draftId] is set. Throws [SendProblem].
  Future<String> saveDraft(Draft draft) async {
    final a = accounts.where((x) => x.id == draft.accountId).firstOrNull ?? account;
    if (a == null) throw SendProblem('no_account');
    if (draft.isEmpty) throw SendProblem('empty_draft');
    final Map<String, dynamic> composed;
    try {
      composed = await api.messageCompose({
        'from': a.email,
        'fromName': a.senderName,
        'accountAddress': a.email,
        'to': draft.to.trim(),
        'cc': draft.cc.trim(),
        'bcc': draft.bcc.trim(),
        'replyTo': '',
        'signature': '',
        'signatureHtml': '',
        'subject': draft.subject,
        'body': draft.body,
        'attachments': [for (final f in draft.attachments) f.toPayload()],
        'threadId': draft.threadId,
        'inReplyTo': draft.inReplyTo,
        'references': draft.references,
        'draftId': draft.draftId,
      });
    } on RpcError catch (e) {
      throw SendProblem('compose_failed', e.message);
    }
    final raw = asText(composed['raw']);
    final Map<String, dynamic> saved;
    try {
      saved = switch (a.provider) {
        'gmail' => draft.draftId.isNotEmpty
            ? await api.gmailUpdateDraft(a.id, draft.draftId, raw, threadId: draft.threadId)
            : await api.gmailSaveDraft(a.id, raw, threadId: draft.threadId),
        'imap' || 'outlook' => await api.imapSaveDraft(a.id, raw, draftId: draft.draftId),
        'jmap' => await api.jmapSaveDraft(a.id, raw, draftId: draft.draftId),
        _ => throw SendProblem('draft_unsupported'),
      };
    } on RpcError catch (e) {
      throw SendProblem('save_draft_failed', e.message);
    }
    final nextId = asText(saved['draftId']).isNotEmpty
        ? asText(saved['draftId'])
        : (asText(saved['id']).isNotEmpty ? asText(saved['id']) : draft.draftId);
    tell('draft_saved');
    if (a.id == activeId && mailbox == 'drafts') unawaited(load(quiet: true));
    return nextId;
  }

  /// Opens an existing server draft (the open message, or [id]) for editing in the composer.
  Future<Draft?> editDraft([String? id]) async {
    final a = account;
    if (a == null) return null;
    final targetId = id ?? reader?.id ?? current?.id;
    if (targetId == null || targetId.isEmpty) return null;
    var r = reader;
    if (r == null || r.loading || r.id != targetId) {
      await open(targetId);
      r = reader;
    }
    final summary = r?.summary;
    if (r == null || summary == null) return null;
    final draft = Draft(
      accountId: a.id,
      to: summary.to.map((p) => p.address).join(', '),
      cc: summary.cc.map((p) => p.address).join(', '),
      bcc: summary.bcc.map((p) => p.address).join(', '),
      subject: summary.subject,
      body: r.plainText,
      inReplyTo: summary.inReplyTo,
      threadId: a.provider == 'imap' || a.provider == 'outlook' ? '' : summary.threadId,
      draftId: summary.draftId.isNotEmpty ? summary.draftId : summary.id,
    );
    await _forwardAttachments(a, r, draft);
    return draft;
  }

  /// Deletes a saved draft (the open message, or [id]) from the server.
  Future<void> deleteDraft([String? id]) async {
    final a = account;
    if (a == null) return;
    final summary = (id == null ? (reader?.summary ?? current) : messages.where((m) => m.id == id).firstOrNull) ?? reader?.summary;
    final targetId = id ?? summary?.id ?? '';
    if (targetId.isEmpty) return;
    final serverId = (summary != null && summary.draftId.isNotEmpty) ? summary.draftId : targetId;
    try {
      switch (a.provider) {
        case 'gmail':
          await api.gmailDeleteDraft(a.id, serverId);
        case 'imap' || 'outlook':
          await api.imapDeleteDraft(a.id, serverId);
        default:
          await api.mailAct(a.id, MailOperation.trash, [targetId]);
      }
    } on RpcError catch (e) {
      tell('action_failed', [e.message], true);
      return;
    }
    messages.removeWhere((m) => m.id == targetId);
    checked.remove(targetId);
    if (reader?.id == targetId) reader = null;
    if (cursor >= messages.length) cursor = messages.isEmpty ? 0 : messages.length - 1;
    tell('draft_deleted');
    notify();
    if (mailbox == 'drafts') unawaited(load(quiet: true));
  }

  /// Permanently deletes (expunges) [ids] (default: [targets]) from Trash on the server.
  /// Unlike [act], permanent deletion does not defer for Undo — callers confirm first.
  Future<bool> deletePermanently({List<String>? ids}) {
    final a = account;
    final rawIds = ids ?? targets();
    if (a == null || rawIds.isEmpty) return Future.value(false);
    if (!canDeletePermanently) {
      tell('action_unavailable', ['delete_permanently']);
      return Future.value(false);
    }
    final listedIds = {for (final m in messages) m.id};
    final targetIds = <String>[];
    final seen = <String>{};
    for (final id in rawIds) {
      if (!listedIds.contains(id)) {
        tell('action_unavailable', ['delete_permanently']);
        return Future.value(false);
      }
      if (seen.add(id)) targetIds.add(id);
    }
    final view = _view;

    Future<bool> run() async {
      try {
        final folders = await api.imapFolders(a.id);
        final caps = {for (final c in asList(folders['capabilities'])) asText(c).toUpperCase()};
        final supported = caps.contains('UIDPLUS') || caps.contains('IMAP4REV2');
        _uidExpungeSupported[a.id] = supported;
        if (!supported) {
          notify();
          tell('action_unavailable', ['delete_permanently']);
          return false;
        }
      } on RpcError catch (e) {
        tell('action_failed', [e.message], true);
        return false;
      }
      if (view != _view || !canDeletePermanently) {
        tell('action_unavailable', ['delete_permanently']);
        return false;
      }
      final currentListed = {for (final m in messages) m.id};
      if (targetIds.any((id) => !currentListed.contains(id))) {
        tell('action_unavailable', ['delete_permanently']);
        return false;
      }

      final before = List<Summary>.of(messages);
      final beforeCursor = cursor;
      final readerWasOpen = reader != null && targetIds.contains(reader!.id);
      final openBefore = readerWasOpen ? reader!.id : null;
      final firstIndex = messages.indexWhere((m) => targetIds.contains(m.id));
      messages = [for (final m in messages) if (!targetIds.contains(m.id)) m];
      checked.removeAll(targetIds);
      cursor = messages.isEmpty ? 0 : (firstIndex < 0 ? cursor : firstIndex).clamp(0, messages.length - 1);
      if (readerWasOpen) {
        if (messages.isEmpty) {
          closeReader();
        } else {
          unawaited(open(messages[cursor].id));
        }
      }
      final nextReaderId = reader?.id;
      final pendingSet = _deletingIds.putIfAbsent(a.id, () => <String>{})..addAll(targetIds);
      notify();

      final failed = <String>[];
      String? lastError;
      var hadTimeout = false;
      try {
        // Delete in bounded parallel batches so large Trash selections finish
        // well within the shutdown flush window without overwhelming the backend.
        const batchSize = 8;
        for (var i = 0; i < targetIds.length; i += batchSize) {
          final chunk = targetIds.sublist(i, (i + batchSize).clamp(0, targetIds.length));
          await Future.wait([
            for (final id in chunk)
              api.imapDeleteMessage(a.id, id).catchError((Object e) {
                if (e is RpcError) {
                  failed.add(id);
                  lastError = e.message;
                  if (e.code == RpcError.timeout) hadTimeout = true;
                  return <String, dynamic>{};
                }
                throw e;
              }),
          ]);
        }
      } finally {
        pendingSet.removeAll(targetIds);
        if (pendingSet.isEmpty) _deletingIds.remove(a.id);
      }
      if (failed.isNotEmpty) {
        if (view == _view) {
          _mergeBack(before, beforeCursor, failed);
          if (openBefore != null && failed.contains(openBefore) && reader?.id == nextReaderId) {
            unawaited(open(openBefore));
          }
        } else if (mailbox == 'trash' && activeId == a.id) {
          unawaited(load(quiet: true));
        }
        if (failed.length == targetIds.length && lastError != null) {
          tell('action_failed', [lastError], true);
        } else {
          tell('action_partly_failed', [failed.length]);
        }
        if (view == _view && hadTimeout) {
          unawaited(load(quiet: true));
        }
        return false;
      }
      tell('done_delete_permanently', [targetIds.length]);
      unawaited(api.mailCheck(a.id).catchError((_) {}));
      return true;
    }

    final future = run();
    _inFlightDeletes.add(future);
    return future.whenComplete(() => _inFlightDeletes.remove(future));
  }

  /// Inserts failed [ids] from [before] back into the current [messages] list without dropping
  /// rows appended meanwhile (e.g., via [loadMore]).
  void _mergeBack(List<Summary> before, int beforeCursor, List<String> ids) {
    final keepId = (cursor >= 0 && cursor < messages.length) ? messages[cursor].id : null;
    final out = List<Summary>.of(messages);
    final listed = {for (final m in out) m.id};
    final wanted = ids.toSet();
    for (var i = 0; i < before.length; i++) {
      final m = before[i];
      if (!wanted.contains(m.id) || listed.contains(m.id)) continue;
      var at = 0;
      for (var j = i - 1; j >= 0; j--) {
        final k = out.indexWhere((x) => x.id == before[j].id);
        if (k >= 0) {
          at = k + 1;
          break;
        }
      }
      out.insert(at, m);
      listed.add(m.id);
    }
    messages = out;
    final kept = keepId == null ? -1 : messages.indexWhere((m) => m.id == keepId);
    cursor = kept >= 0 ? kept : beforeCursor.clamp(0, messages.isEmpty ? 0 : messages.length - 1);
    notify();
  }

  /// Answers of `outbox.enqueue` that mean nothing was queued (validation before the queue).
  static const _refusedBeforeQueueing = {
    'outbox_invalid_params', 'outbox_invalid_payload', 'outbox_message_too_large', 'outbox_invalid_delay', 'outbox_full', 'invalid_params',
  };

  /// Sends whose outcome is unknown, by [Draft.localId].
  final _uncertain = <String, _PendingSend>{};

  /// This draft's last send failed without a clear answer (the next Send checks the outbox).
  bool sendUncertain(Draft draft) => _uncertain.containsKey(draft.localId);

  /// Looks up an uncertain earlier attempt: returns its send id when it already is this message
  /// in the outbox, null when sending may go on (the attempt is dropped or still to be reused).
  Future<String?> _reconcile(_PendingSend pending, String fingerprint, Draft draft) async {
    Map<String, dynamic> found;
    try {
      found = await api.outboxSnapshot(pending.accountId, sendId: pending.sendId, includePayloads: true);
    } on RpcError catch (e) {
      throw SendProblem('send_uncertain', e.message);
    }
    final entry = [for (final e in asList(found['entries'])) asMap(e)].where((e) => asText(e['id']) == pending.sendId).firstOrNull;
    if (entry == null) return null; // never arrived: the same id goes again
    final state = asText(entry['state']);
    final raw = asText(asMap(entry['payload'])['raw']);
    // A sent entry no longer carries its MIME: then it is this message only when this text is
    // the only one ever tried under the id.
    final same = raw.isNotEmpty
        ? asText(pending.payloads[fingerprint]?['raw']) == raw
        : pending.payloads.length == 1 && pending.payloads.containsKey(fingerprint);
    if (state == 'cancelled' || state == 'failed') {
      // Over without being sent: a new attempt with a new id.
      _uncertain.remove(draft.localId);
      return null;
    }
    if (same && (state == 'queued' || state == 'sending' || state == 'sent')) {
      // It is this very message: nothing more to send.
      _uncertain.remove(draft.localId);
      await _refreshOutbox(pending.accountId);
      _lastSend = _LastSend(pending.sendId, pending.accountId, draft.copy());
      tell(state == 'sent' ? 'sent' : (state == 'queued' && undoSeconds > 0 ? 'send_queued' : 'send_now'), [undoSeconds]);
      return pending.sendId;
    }
    if (state == 'queued') {
      // An older text waits: take it back, then send this one under a new id.
      try {
        await api.outboxUndo(pending.accountId, sendId: pending.sendId);
      } on RpcError catch (e) {
        throw SendProblem('send_uncertain', e.message);
      }
      _uncertain.remove(draft.localId);
      await _refreshOutbox(pending.accountId);
      return null;
    }
    // An older text is sending or sent, or the delivery is unknown: never a second copy. The
    // user checks Sent; a further Send then is a new message.
    _uncertain.remove(draft.localId);
    await _refreshOutbox(pending.accountId);
    throw SendProblem('earlier_sent');
  }

  Future<void> _refreshOutbox(String accountId) async {
    try {
      _applyOutbox(await api.outboxSnapshot(accountId));
    } on RpcError {
      // outbox.changed brings it
    }
  }

  /// Alt+Z: takes the last send back while it still waits; returns its draft, or null.
  Future<Draft?> undoSend() async {
    final last = _lastSend;
    if (last == null || undoable == null) {
      tell('undo_too_late');
      return null;
    }
    try {
      final result = await api.outboxUndo(last.accountId, sendId: last.sendId);
      _applyOutbox(asMap(result['snapshot']));
      _lastSend = null;
      tell('send_undone');
      return last.draft;
    } on RpcError {
      tell('undo_too_late');
      return null;
    }
  }

  /// Sends what waits now (the window is closing).
  Future<void> flushOutbox() async {
    for (final id in outbox.keys.toList()) {
      if (!(outbox[id]?.any((e) => e.queued) ?? false)) continue;
      try {
        _applyOutbox(await api.outboxFlush(id));
      } on RpcError {
        // it goes when it is due
      }
    }
  }

  void _applyOutbox(Map<String, dynamic> snapshot) {
    final id = asText(snapshot['accountId']);
    if (id.isEmpty) return;
    final previous = {for (final e in outbox[id] ?? const <OutboxEntry>[]) e.id: e.state};
    final entries = [for (final e in asList(snapshot['entries'])) OutboxEntry(asMap(e))];
    outbox[id] = entries;
    for (final e in entries) {
      final was = previous[e.id];
      if (was == e.state || was == null && !e.sent && !e.failed) continue;
      if (e.sent && was != null) {
        tell('sent');
        if (id == activeId && (mailbox == 'sent' || mailbox == 'drafts')) unawaited(load(quiet: true));
      } else if (e.failed && was != null) {
        tell('send_failed', [e.error], true);
      }
    }
    notify();
  }

  // --- notifications ------------------------------------------------------------------------
  void _onNotification(RpcNotification n) {
    switch (n.method) {
      case 'mail.updated':
        _applyCheck(n.map);
        final id = asText(n.map['accountId']);
        final fp = asText(n.map['fingerprint']);
        final prevFp = _lastFingerprints[id];
        if (fp.isNotEmpty) _lastFingerprints[id] = fp;
        final isActiveInbox = id == activeId && query.isEmpty && (mailbox == 'inbox' || mailbox == 'unread');
        if (isActiveInbox) {
          _quietReload?.cancel();
          _quietReload = Timer(const Duration(milliseconds: 300), () => unawaited(load(quiet: true)));
        } else if (id.isNotEmpty && (fp.isEmpty || fp != prevFp)) {
          // Background scan for non-active accounts (or when viewing another mailbox).
          unawaited(_scanAccountInbox(id));
        }
      case 'accounts.changed':
        unawaited(reloadAccounts().catchError((_) {}));
      case 'outbox.changed':
        _applyOutbox(n.map);
      case 'gmail.settled':
        final ticket = asText(n.map['ticket']);
        final c = _gmailTickets.remove(ticket);
        if (c != null && !c.isCompleted) c.complete(n.map);
    }
  }

  void _applyCheck(Map<String, dynamic> snapshot) {
    final id = asText(snapshot['accountId']);
    if (id.isEmpty) return;
    final error = asText(snapshot['error']);
    if (error.isNotEmpty) {
      checkErrors[id] = error;
    } else {
      checkErrors.remove(id);
      final count = snapshot['estimate'] ?? snapshot['count'];
      if (count is int && (snapshot['checkedAt'] is! int || (snapshot['checkedAt'] as int) > 0)) unread[id] = _countWithHolds(id, count);
    }
    notify();
  }

  /// [count] from a check of [accountId] with the rows actions took out:
  /// - waiting for their Undo time: the server still has them, so they come off [count];
  /// - on their way, or done before this check (which may have started before, omamail ignores
  ///   mail.check while one runs): [count] may or may not hold them, so the count shown only
  ///   goes down; such a hold asks for one more check, which surely starts after it;
  /// - done, and this is that next check: confirmed, [count] is right.
  int _countWithHolds(String accountId, int count) {
    final now = DateTime.now();
    _unreadHolds.removeWhere((h) =>
        h.accountId == accountId && h.phase == _HoldPhase.confirming && (h.checksSince > 0 || now.difference(h.settledAt!) > const Duration(minutes: 1)));
    final holds = [for (final h in _unreadHolds) if (h.accountId == accountId) h];
    int value = count - holds.where((h) => h.phase == _HoldPhase.waiting).fold<int>(0, (n, h) => n + h.ids.length);
    final shown = unread[accountId];
    if (shown != null && holds.any((h) => h.phase != _HoldPhase.waiting)) value = min(value, shown);
    var again = false;
    for (final h in holds) {
      if (h.phase == _HoldPhase.confirming) {
        h.checksSince++;
        again = true;
      }
    }
    if (again) unawaited(api.mailCheck(accountId).catchError((_) {}));
    return max(0, value);
  }

  /// Unread in all accounts (the window title and the bar icon).
  int get totalUnread => unread.values.fold(0, (a, b) => a + b);

  /// Every account checks fine (the bar icon's problem state when not): the backend started and
  /// no account's last check failed.
  bool get accountsOk => startError.isEmpty && !checkErrors.keys.any((id) => accounts.any((a) => a.id == id));

  @override
  void dispose() {
    _disposed = true;
    for (final c in _gmailTickets.values) {
      if (!c.isCompleted) c.completeError(RpcError(-32000, 'disposed', 'gmail.settled'));
    }
    _gmailTickets.clear();
    spamFilter?.removeListener(notify);
    _quietReload?.cancel();
    // Ending without a quit (tests, a crash): what waits never reaches the server; the messages
    // simply stay where they were.
    for (final p in _pending) {
      p.timer?.cancel();
    }
    _pending.clear();
    for (final s in _subscriptions) {
      unawaited(s.cancel());
    }
    super.dispose();
  }
}

final class SendProblem implements Exception {
  SendProblem(this.code, [this.detail = '']);
  final String code, detail;
  @override
  String toString() => 'SendProblem($code${detail.isEmpty ? '' : ', $detail'})';
}

/// An archive, trash, spam or move waiting [MailController.actionDelay] for the server.
final class _PendingAction {
  _PendingAction(this.accountId, this.ids, this.view, this.before, this.beforeCursor, this.run, {this.readerId, this.nextReaderId, this.hold});

  /// Its unread rows, out of the count while it waits (Undo puts them back).
  final _UnreadHold? hold;

  /// The message the reader showed, if the action took it; the one it showed right after.
  final String? readerId, nextReaderId;
  final String accountId;
  final List<String> ids;
  final int view;
  final List<Summary> before;
  final int beforeCursor;
  final Future<bool> Function() run;
  Timer? timer;
}

/// Unread rows an action took out of an account's count until the server confirms them gone.
final class _UnreadHold {
  _UnreadHold(this.accountId, this.ids);
  final String accountId;
  final Set<String> ids;
  _HoldPhase phase = _HoldPhase.waiting;

  /// When the server took it, and the checks that came since.
  DateTime? settledAt;
  int checksSince = 0;
}

/// Waiting for its Undo time; on its way to the server; done, waiting for a check that confirms it.
enum _HoldPhase { waiting, sending, confirming }
