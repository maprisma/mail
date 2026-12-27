import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_ui/update.dart';
import 'package:maprisma_ui/window.dart' show WindowChannelApi;

import 'ai_widgets.dart';
import 'app_look.dart';
import 'ask_sheet.dart';
import 'composer.dart';
import 'help.dart';
import 'labels.dart';
import 'message_list.dart';
import 'reader_view.dart';
import 'services.dart';
import 'settings_page.dart';
import 'setup_page.dart';
import 'sidebar.dart';
import 'spam_widgets.dart';
import 'window.dart';

/// The window's widths (omamail's DESIGN.md modes): wide shows sidebar, list and reader; medium
/// folds the sidebar to an icon rail; compact puts mailbox tabs above the list and shows the
/// list or the reader.
enum LayoutMode { wide, medium, compact }

LayoutMode layoutFor(double width) => width >= 1100 ? LayoutMode.wide : (width >= 720 ? LayoutMode.medium : LayoutMode.compact);

enum SidePage { none, setup, settings }

class MailHome extends StatefulWidget {
  const MailHome({super.key, required this.services, required this.listenable, required this.settings, required this.onSetting, this.openUrl, this.updater, this.window});
  final MailServices services;

  /// The runner's window channel (tests: a FakeWindowChannel); null: [appWindow].
  final WindowChannelApi? window;
  final MailListenable listenable;
  final Map<String, dynamic> settings;
  final void Function(String key, Object? value) onSetting;

  /// Opens a link (tests record it); null: xdg-open.
  final void Function(String url)? openUrl;
  final Updater? updater;
  @override
  State<MailHome> createState() => MailHomeState();
}

class MailHomeState extends State<MailHome> {
  WindowChannelApi get _window => widget.window ?? appWindow;

  MailController get mail => widget.services.mail;
  SidePage page = SidePage.none;
  /// The message being written (outside the composer widget, so Settings or a rebuild never
  /// loses it); null: none.
  DraftSession? session;
  bool sidebarHidden = false;
  /// A fresh key per draft: a new message never inherits the last one's fields.
  var composer = GlobalKey<ComposerState>();

  /// The setup page (Esc stops a browser sign-in on it first).
  final setupPage = GlobalKey<SetupPageState>();
  bool _closing = false;
  final search = TextEditingController();
  final searchFocus = FocusNode();
  final readerScroll = ScrollController();
  int _noticeShown = 0;
  bool _undoShown = false;

  /// The summary the user asked for in the open conversation (Shift+S), if any.
  SummaryRequest? summary;
  bool askOpen = false;
  List<String> askFolders = const [];
  SearchFilters? aiSearchFilters;
  List<String> aiSearchUnsupported = const [];
  String aiSearchHelper = '';
  String aiSearchDest = '';
  String aiSearchError = '';
  bool aiSearchSettingsLink = false;
  bool aiSearchRunning = false;
  int _aiSearchGen = 0;
  String _lastAccount = '';
  NotifierListenable? _ai;
  String _lastThread = '';
  String _lastCacheKey = '';
  MailAi? get ai => widget.services.ai;

  ReaderMode get mode => ReaderMode.values.byName(widget.settings['reader_mode'] as String? ?? 'reading');
  MessageGrouping get grouping => MessageGrouping.values.byName(widget.settings['message_grouping'] as String? ?? 'none');

  @override
  void initState() {
    super.initState();
    mail.grouping = grouping;
    HardwareKeyboard.instance.addHandler(_key);
    widget.listenable.addListener(_changed);
    final a = ai;
    if (a != null) _ai = NotifierListenable(a)..addListener(_aiChanged);
  }

  void _aiChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    session?.dispose();
    HardwareKeyboard.instance.removeHandler(_key);
    widget.listenable.removeListener(_changed);
    _ai?.dispose();
    search.dispose();
    searchFocus.dispose();
    readerScroll.dispose();
    super.dispose();
  }

  void _changed() {
    // Another conversation: its summary is another one (a running one is cancelled).
    final thread = mail.reader == null ? '' : mail.threadKey();
    final loading = mail.reader?.loading ?? false;
    final cacheKey = thread.isEmpty || loading ? '' : '$thread|${mail.threadIds().last}';
    if (mail.activeId != _lastAccount) {
      _lastAccount = mail.activeId;
      askFolders = const [];
      _clearAiSearch(keepQuery: true);
    }
    if (thread != _lastThread) {
      _lastThread = thread;
      ai?.threadChanged(thread.isEmpty ? null : thread);
      summary = null;
      if (thread.isEmpty && session == null) askOpen = false;
    }
    if (cacheKey != _lastCacheKey) {
      _lastCacheKey = cacheKey;
      final cached = cacheKey.isEmpty ? null : ai?.cachedSummary(thread, mail.threadIds().last);
      if (cached != null) {
        summary = SummaryRequest(thread, mail.threadIds())
          ..result = cached
          ..helperName = cached.helperName
          ..destination = cached.destination
          ..running = false;
      }
    }
    // The action reached the server: its Undo button goes (it would only say too late).
    if (_undoShown && !mail.canUndo && mounted) {
      _undoShown = false;
      ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    }
    final n = mail.notice;
    if (n != null && n.serial != _noticeShown && mounted) {
      _undoShown = n.undo;
      _noticeShown = n.serial;
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(SnackBar(
        key: ValueKey('notice-${n.code}'),
        content: Text(noticeText(n)),
        duration: n.code == 'send_queued' ? Duration(seconds: mail.undoSeconds.clamp(2, 60)) : (n.undo ? mail.actionDelay + const Duration(seconds: 5) : const Duration(seconds: 4)),
        action: n.code == 'send_queued'
            ? SnackBarAction(label: tr('Undo'), onPressed: undoSend)
            : (n.undo ? SnackBarAction(key: const ValueKey('undo-action'), label: '${tr('Undo')} (z)', onPressed: () => mail.undoLast()) : null),
      ));
    }
  }

  // --- Esc / Back --------------------------------------------------------------------------
  /// Something above the list is open: Esc goes back to it first.
  bool get hasSidePage => (setupPage.currentState?.signingIn ?? false) || page != SidePage.none || askOpen || session != null || mail.reader != null || mail.query.isNotEmpty || aiSearchFilters != null || mail.checked.isNotEmpty;

  void back() {
    if (setupPage.currentState?.cancelSignIn() ?? false) return;
    if (page != SidePage.none && session != null) {
      // Settings or setup over a message being written: back to it.
      if (page == SidePage.setup && mail.accounts.isEmpty) return;
      setState(() => page = SidePage.none);
    } else if (page != SidePage.none) {
      if (page == SidePage.setup && mail.accounts.isEmpty) return;
      setState(() => page = SidePage.none);
    } else if (askOpen) {
      if (ai?.running?.kind == AiKind.ask) ai?.cancel();
      setState(() => askOpen = false);
    } else if (session != null) {
      final state = composer.currentState;
      if (state == null) {
        closeComposer();
      } else {
        unawaited(state.close());
      }
    } else if (mail.reader != null) {
      mail.closeReader();
    } else if (mail.checked.isNotEmpty) {
      mail.checked.clear();
      mail.notify();
    } else if (mail.query.isNotEmpty || aiSearchFilters != null || aiSearchError.isNotEmpty) {
      _clearAiSearch();
      search.clear();
      unawaited(mail.search(''));
    }
  }

  // --- actions -------------------------------------------------------------------------------
  void openLink(String url, {String anchorText = ''}) {
    if (url.toLowerCase().startsWith('mailto:')) {
      final to = Uri.decodeComponent(url.substring(7).split('?').first);
      unawaited(compose(Draft(accountId: mail.activeId, to: to)));
      return;
    }
    final cfg = SpamConfig.fromSettings(widget.settings);
    final warnEnabled = cfg.enabledFor(mail.activeId) && cfg.warnSuspiciousLinks;
    final readerId = mail.reader?.id;
    final verdict = readerId == null ? null : mail.spamVerdict(readerId);
    final inSpam = mail.mailbox == 'spam';
    if (warnEnabled) {
      final rawInspection = inspectSingleLink(url, anchorText: anchorText, verdict: verdict);
      final inspection = inSpam && !rawInspection.fromFlaggedMessage
          ? LinkInspection(url: rawInspection.url, host: rawInspection.host, anchorText: rawInspection.anchorText, reasons: rawInspection.reasons, fromFlaggedMessage: true)
          : rawInspection;
      if (inspection.suspicious) {
        unawaited(_confirmAndOpenLink(inspection));
        return;
      }
    }
    _launchUrl(url);
  }

  bool _reportingPhishing = false;

  Future<void> _confirmAndOpenLink(LinkInspection inspection) async {
    if (!mounted) return;
    final readerId = mail.reader?.id;
    final accountId = mail.activeId;
    final canReportUrl = readerId != null && sanitizeReportUrl(inspection.url, stripQuery: false).isNotEmpty;
    final ok = await showLinkWarningDialog(
      context,
      inspection,
      onReportLink: canReportUrl
          ? () => unawaited(reportPhishing(readerId, accountId: accountId, initialUrl: inspection.url))
          : null,
    );
    if (ok && mounted) _launchUrl(inspection.url);
  }

  /// Confirms and executes mailing-list unsubscribe for [messageId].
  Future<void> confirmUnsubscribe(String messageId) async {
    final info = await mail.loadUnsubscribeInfo(messageId);
    if (!mounted) return;
    if (info.isEmpty) {
      mail.tell('unsubscribe_unavailable', []);
      return;
    }
    final dest = info.targetLabel;
    final oneClick = info.oneClick && info.primaryUrl.isNotEmpty;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey('unsubscribe-dialog'),
        title: Text(tr('Unsubscribe from mailing list?')),
        content: Text(
          oneClick
              ? trf('Send a one-click unsubscribe request to {0}?', [dest])
              : trf('Open the unsubscribe link for {0}?', [dest]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
          FilledButton(
            key: const ValueKey('unsubscribe-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Unsubscribe')),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await mail.unsubscribe(messageId);
    }
  }

  /// Opens the external spam & phishing reporting dialog (web URL portals + reviewable forward draft).
  Future<void> reportPhishing(String messageId, {String? accountId, String? initialUrl}) async {
    if (_reportingPhishing) return;
    final targetAccountId = accountId ?? mail.activeId;
    _reportingPhishing = true;
    try {
      final prep = await mail.preparePhishingReport(messageId, accountId: targetAccountId);
      if (!mounted || mail.activeId != targetAccountId || prep == null) return;
      final links = List<ReportableLink>.of(prep.links);
      if (initialUrl != null && initialUrl.isNotEmpty) {
        final normInitial = sanitizeReportUrl(initialUrl, stripQuery: false);
        if (normInitial.isNotEmpty &&
            !links.any((l) => l.originalUrl == initialUrl || l.urlFor(stripQuery: false) == normInitial)) {
          final inspection = inspectSingleLink(initialUrl, verdict: prep.verdict);
          links.insert(
            0,
            ReportableLink(
              originalUrl: initialUrl,
              sanitizedUrl: sanitizeReportUrl(initialUrl, stripQuery: true),
              host: inspection.host,
              reasons: inspection.reasons,
            ),
          );
        }
      }
      await showReportPhishingDialog(
        context,
        links: links,
        initialUrl: initialUrl,
        onOpenUrl: _launchUrl,
        onBuildDraft: ({
          required target,
          required redactOwnAddress,
          required includeHeaders,
          required stripLinkQueries,
        }) =>
            mail.phishingReportDraft(
          accountId: prep.accountId,
          summary: prep.summary,
          view: prep.view,
          verdict: prep.verdict,
          target: target,
          redactOwnAddress: redactOwnAddress,
          includeHeaders: includeHeaders,
          stripLinkQueries: stripLinkQueries,
        ),
        onComposeDraft: (draft) => compose(draft),
      );
    } finally {
      _reportingPhishing = false;
    }
  }

  void _launchUrl(String url) {
    final open = widget.openUrl;
    if (open != null) {
      open(url);
    } else if (Platform.isWindows) {
      Process.start('rundll32.exe', ['url.dll,FileProtocolHandler', url], mode: ProcessStartMode.detached).ignore();
    } else {
      Process.start('xdg-open', [url], mode: ProcessStartMode.detached).ignore();
    }
  }

  /// Opens the composer with [d] (default: a new message). A message already being written is
  /// never replaced silently: an edited one asks first, one being sent stays.
  Future<void> compose([Draft? d, bool edited = false]) async {
    if (mail.account == null) return;
    if (!await _mayReplace()) return;
    if (!mounted) return;
    _setSession(DraftSession(d ?? mail.newDraft(), edited: edited));
  }

  /// The open message may go: none, untouched, or the user said Discard or Save draft.
  Future<bool> _mayReplace() async {
    final s = session;
    if (s == null) return true;
    if (s.busy) return false;
    if (!s.dirty) return true;
    if (page != SidePage.none) setState(() => page = SidePage.none);
    final action = await askCloseDraft(context, allowSave: !s.current.isEmpty);
    if (action == DraftCloseAction.discard) return true;
    if (action == DraftCloseAction.save) return await s.save(mail);
    return false;
  }

  void _setSession(DraftSession? next) {
    final old = session;
    setState(() {
      session = next;
      composer = GlobalKey<ComposerState>();
      askOpen = false;
      if (next != null) page = SidePage.none;
    });
    // The window's close button asks Dart first while a message is open.
    unawaited(_window.guard(next != null));
    if (old != null && !identical(old, next)) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  void closeComposer() => _setSession(null);

  /// Ctrl+Enter / Send: the session sends (on to its end even if Settings is opened meanwhile);
  /// queued, the composer closes.
  Future<void> sendDraft() async {
    final s = session;
    if (s == null) return;
    if (await s.send(mail) && identical(session, s) && mounted) closeComposer();
  }

  /// Ctrl+S / Save draft: saves to the server's Drafts folder without sending; closes when saved.
  Future<void> saveDraft() async {
    final s = session;
    if (s == null) return;
    if (await s.save(mail) && identical(session, s) && mounted) closeComposer();
  }

  /// Opens the currently selected/open draft in the composer for editing.
  Future<void> editDraft() async {
    final d = await mail.editDraft();
    if (d != null && mounted) await compose(d);
  }

  Future<void> reply(DraftKind kind) async {
    final d = await mail.replyDraft(kind);
    if (d != null && mounted) await compose(d);
  }

  /// Alt+Z: the last send back into the editor — asking first when another message is being
  /// written (else that one would be replaced).
  Future<void> undoSend() async {
    if (mail.undoable == null) {
      await mail.undoSend(); // says it is too late
      return;
    }
    if (!await _mayReplace() || !mounted) return;
    final back = await mail.undoSend();
    if (back != null && mounted) _setSession(DraftSession(back, edited: true));
  }

  /// The window's close button (the runner asked): a message being written is finished first
  /// (a send under way ends; an edited one asks), then the window closes (or hides while mail
  /// waits in the outbox).
  Future<void> windowCloseRequested() async {
    if (_closing) return;
    _closing = true;
    try {
      final running = session?.inFlight;
      if (running != null) await running;
      final s = session;
      if (s != null && mounted) {
        if (s.dirty) {
          if (page != SidePage.none) setState(() => page = SidePage.none);
          final action = await askCloseDraft(context, allowSave: !s.current.isEmpty);
          if (action == DraftCloseAction.keep) return;
          if (action == DraftCloseAction.save && !await s.save(mail)) return;
        }
        if (mounted && identical(session, s)) closeComposer();
      }
      await _window.close();
    } finally {
      _closing = false;
    }
  }

  /// v, Move to…: the folder picker for [ids] (default: the targets). The ids are taken now and
  /// moved only in the same view: after a switch of account, mailbox or search they would name
  /// other messages (an IMAP id is only unique within one account), so the move is dropped.
  Future<void> moveDialog([List<String>? ids]) async {
    final targets = ids ?? mail.targets();
    if (!mail.canMove || targets.isEmpty) return;
    final view = mail.view;
    List<String> folders;
    try {
      folders = await mail.moveTargets();
    } on RpcError catch (e) {
      if (mail.view == view) mail.tell('action_failed', [e.message], true);
      return;
    }
    if (!mounted || folders.isEmpty || mail.view != view) return;
    final chosen = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        key: const ValueKey('move-dialog'),
        title: Text(tr('Move to')),
        children: [for (final f in folders) SimpleDialogOption(key: ValueKey('move-$f'), onPressed: () => Navigator.pop(context, f), child: Text(f))],
      ),
    );
    if (chosen != null && mail.view == view) await mail.moveTo(chosen, ids: targets);
  }

  Future<void> confirmDeletePermanently([List<String>? ids]) async {
    final targets = ids ?? mail.targets();
    if (!mail.canDeletePermanently || targets.isEmpty) return;
    final view = mail.view;
    final scheme = Theme.of(context).colorScheme;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey('delete-permanently-dialog'),
        title: Text(tr('Delete permanently?')),
        content: Text(
          targets.length == 1
              ? tr('This message will be permanently deleted and cannot be recovered.')
              : trf('{0} messages will be permanently deleted and cannot be recovered.', [targets.length]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
          FilledButton(
            key: const ValueKey('delete-permanently-confirm'),
            style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Delete permanently')),
          ),
        ],
      ),
    );
    if (ok == true && mounted && mail.view == view) {
      await mail.deletePermanently(ids: targets);
    }
  }

  final listPane = GlobalKey<MessageListState>();

  /// The row menu (omamail's MessageMenu): right-click on a row, the bulk bar's ⋮, the Menu key or
  /// Shift+F10. On a checked row (or [id] null) it acts on every checked row; on any other row on
  /// that row alone, whatever else is checked.
  Future<void> rowMenu(String? id, Offset at) async {
    final ids = id == null ? mail.checked.toList() : mail.rowTargets(id);
    if (ids.isEmpty) return;
    final single = ids.length == 1 ? ids.single : null;
    final index = single == null ? -1 : mail.messages.indexWhere((m) => m.id == single);
    if (index >= 0 && mail.reader?.id != single) mail.setCursor(index);
    final read = mail.readFor(ids), star = mail.starFor(ids);
    final singleSummary = (single != null && index >= 0 && index < mail.messages.length) ? mail.messages[index] : null;
    final singleSender = (singleSummary != null && !singleSummary.isSent) ? singleSummary.from.email : '';
    final singleVerdict = single == null ? null : mail.spamVerdict(single);
    final isReceived = single != null && mail.mailbox != 'sent' && mail.mailbox != 'drafts' && !(singleSummary?.isSent == true || singleSummary?.isDraft == true);
    final isAffected = mail.mailbox == 'spam' || (singleVerdict != null && singleVerdict.isThreat);
    final anyAffected = mail.mailbox == 'spam' || ids.any((id) => mail.spamVerdict(id)?.isThreat == true);
    final unsubInfo = single == null ? null : mail.unsubscribeInfo(single);
    // Reply, Forward, Summarise act on the open message: only when [single] is the one that
    // opened (another click, a key or a switch meanwhile wins; nothing is sent to the wrong one).
    final view = mail.view;
    Future<void> openThen(Future<void> Function() then) async {
      if (single == null) return;
      if (mail.reader?.id != single) await mail.open(single);
      final r = mail.reader;
      if (!mounted || mail.view != view || r == null || r.id != single || r.loading || r.summary == null) return;
      await then();
    }

    PopupMenuEntry<VoidCallback> item(String key, IconData icon, String label, String? keys, VoidCallback run, {bool danger = false}) {
      final scheme = Theme.of(context).colorScheme;
      final text = Theme.of(context).textTheme;
      final color = danger ? scheme.error : scheme.onSurface;
      return PopupMenuItem<VoidCallback>(
        key: ValueKey('menu-$key'),
        value: run,
        height: 36,
        child: Row(children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: AppSpace.md),
          Expanded(child: Text(label, style: text.bodyMedium?.copyWith(color: color))),
          if (keys != null) ...[const SizedBox(width: AppSpace.lg), Text(keys, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant))],
        ]),
      );
    }

    const line = PopupMenuDivider(height: 9);
    final entries = <PopupMenuEntry<VoidCallback>>[
      if (single == null)
        PopupMenuItem<VoidCallback>(enabled: false, height: 32, child: Text(trf('{0} selected', [ids.length]), key: const ValueKey('menu-count')))
      else if (mail.mailbox == 'drafts' || ((mail.mailbox != 'trash' || mail.query.isNotEmpty) && singleSummary?.isDraft == true)) ...[
        item('edit-draft', Icons.edit_outlined, tr('Edit draft'), null, () => unawaited(openThen(editDraft))),
        item('delete-draft', Icons.delete_outline, tr('Delete draft'), null, () {
          if (mail.view == view) unawaited(mail.deleteDraft(single));
        }, danger: true),
      ] else ...[
        item('open', Icons.mail_outline, tr('Open'), 'o', () => unawaited(mail.open(single))),
        item('reply', Icons.reply, tr('Reply'), 'r', () => unawaited(openThen(() => reply(DraftKind.reply)))),
        item('reply-all', Icons.reply_all, tr('Reply all'), 'a', () => unawaited(openThen(() => reply(DraftKind.replyAll)))),
        item('forward', Icons.forward, tr('Forward'), 'f', () => unawaited(openThen(() => reply(DraftKind.forward)))),
      ],
      line,
      if (mail.canDo(MailOperation.archive)) item('archive', Icons.archive_outlined, tr('Archive'), 'e', () => unawaited(mail.act(MailOperation.archive, ids: ids))),
      if (mail.canMove) item('move', Icons.drive_file_move_outlined, tr('Move to…'), 'v', () => unawaited(moveDialog(ids))),
      if (mail.canDo(MailOperation.trash)) item('trash', Icons.delete_outline, tr('Move to the trash'), 'd', () => unawaited(mail.act(MailOperation.trash, ids: ids)), danger: true),
      if (mail.canDeletePermanently) item('delete-forever', Icons.delete_forever_outlined, tr('Delete permanently'), 'd', () => unawaited(confirmDeletePermanently(ids)), danger: true),
      if (mail.canDo(MailOperation.spam)) item('spam', Icons.report_outlined, tr('Report spam'), null, () => unawaited(mail.act(MailOperation.spam, ids: ids)), danger: true),
      if (isReceived && (unsubInfo == null || unsubInfo.isNotEmpty))
        item('unsubscribe', Icons.unsubscribe_outlined, tr('Unsubscribe…'), null, () => unawaited(openThen(() => confirmUnsubscribe(single)))),
      if (isReceived && isAffected)
        item('report-phishing', Icons.flag_outlined, tr('Report phishing…'), null, () {
          if (mail.view == view) unawaited(reportPhishing(single));
        }),
      if (mail.canMarkNotSpam || anyAffected)
        item('not-spam', Icons.verified_user_outlined, tr('Not spam'), null, () => unawaited(mail.markNotSpam(ids: ids))),
      if (singleSender.isNotEmpty && mail.spamFilter != null && isAffected) ...[
        if (!matchesSenderRules(singleSender, mail.spamFilter!.trustedSenders))
          item('trust-sender', Icons.check_circle_outline, tr('Trust sender'), null, () {
            if (mail.view == view) mail.trustSender(singleSender, messageId: single);
          }),
        if (!matchesSenderRules(singleSender, mail.spamFilter!.blockedSenders))
          item('block-sender', Icons.block_outlined, tr('Block sender'), null, () {
            if (mail.view == view) unawaited(mail.blockSender(singleSender, messageId: single));
          }, danger: true),
      ],
      line,
      read == MailOperation.read
          ? item('read', Icons.mark_email_read_outlined, tr('Mark as read'), 'Shift+I', () => unawaited(mail.act(MailOperation.read, ids: ids)))
          : item('unread', Icons.mark_email_unread_outlined, tr('Mark as unread'), 'Shift+U', () => unawaited(mail.act(MailOperation.unread, ids: ids))),
      if (mail.canDo(MailOperation.star))
        star == MailOperation.star
            ? item('star', Icons.star_border, tr('Star'), 's', () => unawaited(mail.act(MailOperation.star, ids: ids)))
            : item('unstar', Icons.star, tr('Unstar'), 's', () => unawaited(mail.act(MailOperation.unstar, ids: ids))),
      if (single != null && ai != null) ...[
        line,
        item('summary', Icons.auto_awesome_outlined, tr('Summarise with AI'), 'Shift+S', () => unawaited(openThen(() => summarize()))),
        item('ask-ai', Icons.auto_awesome, tr('Ask AI'), 'Ctrl+J', () => unawaited(openThen(() async => openAsk()))),
      ],
      if (single == null || mail.checked.isNotEmpty) ...[
        line,
        item('clear', Icons.close, tr('Clear the selection'), 'Esc', () {
          mail.checked.clear();
          mail.notify();
        }),
      ],
    ];
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final local = overlay.globalToLocal(at);
    final run = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(local & const Size(1, 1), Offset.zero & overlay.size),
      constraints: const BoxConstraints(minWidth: 240, maxWidth: 340),
      items: entries,
    );
    if (run != null && mounted) run();
  }

  /// Menu key / Shift+F10: the menu of the cursor's row.
  void _keyboardMenu() {
    final c = mail.current;
    if (c == null) return;
    final at = listPane.currentState?.rowAnchor(c.id) ?? (context.findRenderObject() as RenderBox?)?.localToGlobal(const Offset(240, 120)) ?? Offset.zero;
    unawaited(rowMenu(c.id, at));
  }

  /// Shift+S: the open conversation's summary (cached per thread and latest message).
  Future<void> summarize({bool refresh = false}) async {
    final service = ai;
    final r = mail.reader;
    final account = mail.account;
    if (service == null || r == null || r.loading || account == null) return;
    final key = mail.threadKey();
    final ids = mail.threadIds();
    final req = SummaryRequest(key, ids);
    setState(() => summary = req);
    try {
      final res = await service.summarize(accountId: account.id, threadKey: key, ids: ids, open: mail.viewFor, ownAddress: account.email, refresh: refresh);
      req
        ..result = res
        ..helperName = res.helperName
        ..destination = res.destination;
    } on AiNeedsApproval catch (e) {
      // The first mail to a helper waits for the user's approval of its destination (nothing was
      // sent); the card waits without a spinner, a yes summarises again.
      req.running = false;
      if (mounted && identical(summary, req)) setState(() => summary = null);
      if (mounted && await approveHelper(context, service, e.helper)) {
        if (mounted) unawaited(summarize(refresh: refresh));
        return;
      }
      req.error = tr('Not approved: nothing was sent.');
      if (mounted) setState(() => summary = req);
    } on Object catch (e) {
      final why = aiErrorText(e);
      req
        ..error = why.text.isEmpty ? tr('Cancelled.') : why.text
        ..settingsLink = why.settings;
    } finally {
      req.running = false;
      if (mounted && identical(summary, req)) setState(() {});
    }
  }

  /// Ctrl+J: toggles the docked Ask AI sheet for the open thread or open draft.
  void toggleAsk() {
    if (ai == null || mail.account == null) return;
    if (session == null && (mail.reader == null || mail.reader!.loading)) return;
    if (askOpen) {
      if (ai?.running?.kind == AiKind.ask) ai?.cancel();
      setState(() => askOpen = false);
      return;
    }
    openAsk();
  }

  void openAsk() {
    if (ai == null || mail.account == null) return;
    if (session == null && (mail.reader == null || mail.reader!.loading)) return;
    setState(() => askOpen = true);
    if (session == null && mail.canMove) {
      final view = mail.view;
      unawaited(mail.moveTargets().then((folders) {
        if (mounted && mail.view == view) setState(() => askFolders = folders);
      }, onError: (_) {}));
    }
  }

  Future<void> _executeAskAction(AskAction action) async {
    final service = ai;
    final account = mail.account;
    if (service == null || account == null) return;
    final isDraft = session != null;
    final threadKey = isDraft ? 'draft:${session!.draft.localId}' : mail.threadKey();
    final ids = isDraft ? mail.threadIdsFor(session!.draft) : mail.threadIds();
    final latestId = ids.isEmpty ? (isDraft ? session!.draft.localId : (mail.reader?.id ?? '')) : ids.last;
    final proposal = service.validateProposal(
      action.proposalId,
      accountId: account.id,
      threadKey: threadKey,
      latestId: latestId,
      stateHome: widget.services.stateHome,
      currentDraftText: isDraft ? session!.body.text : null,
    );
    final targets = proposal.targetIds.isNotEmpty ? proposal.targetIds : (mail.reader?.id != null ? [mail.reader!.id] : const <String>[]);
    try {
      switch (proposal.kind) {
        case AskActionKind.draft:
          if (isDraft) {
            if (proposal.draftBody.isNotEmpty) {
              session!.body.text = proposal.draftBody;
              session!.edited = true;
              session!.changed();
            }
          } else {
            final d = await mail.replyDraft(DraftKind.reply);
            if (d == null || !mounted) {
              service.finishProposal(proposal, stateHome: widget.services.stateHome, result: 'failed');
              throw AiUnavailable(tr('This action is not supported here.'));
            }
            final body = proposal.draftBody.isNotEmpty
                ? (d.body.isEmpty ? proposal.draftBody : '${proposal.draftBody}\n\n${d.body}')
                : d.body;
            final next = Draft(
              accountId: d.accountId,
              to: d.to,
              cc: d.cc,
              bcc: d.bcc,
              subject: d.subject,
              body: body,
              inReplyTo: d.inReplyTo,
              references: d.references,
              threadId: d.threadId,
              kind: d.kind,
              localId: d.localId,
              attachments: d.attachments,
            );
            setState(() => askOpen = false);
            await compose(next, proposal.draftBody.isNotEmpty);
          }
        case AskActionKind.archive:
          if (!mail.canDo(MailOperation.archive) || targets.isEmpty) {
            service.finishProposal(proposal, stateHome: widget.services.stateHome, result: 'unsupported');
            throw AiUnavailable(tr('This action is not supported here.'));
          }
          await mail.act(MailOperation.archive, ids: targets);
        case AskActionKind.markUnread:
          if (!mail.canDo(MailOperation.unread) || targets.isEmpty) {
            service.finishProposal(proposal, stateHome: widget.services.stateHome, result: 'unsupported');
            throw AiUnavailable(tr('This action is not supported here.'));
          }
          await mail.act(MailOperation.unread, ids: targets);
        case AskActionKind.markRead:
          if (!mail.canDo(MailOperation.read) || targets.isEmpty) {
            service.finishProposal(proposal, stateHome: widget.services.stateHome, result: 'unsupported');
            throw AiUnavailable(tr('This action is not supported here.'));
          }
          await mail.act(MailOperation.read, ids: targets);
        case AskActionKind.star:
          if (!mail.canDo(MailOperation.star) || targets.isEmpty) {
            service.finishProposal(proposal, stateHome: widget.services.stateHome, result: 'unsupported');
            throw AiUnavailable(tr('This action is not supported here.'));
          }
          await mail.act(MailOperation.star, ids: targets);
        case AskActionKind.unstar:
          if (!mail.canDo(MailOperation.star) || targets.isEmpty) {
            service.finishProposal(proposal, stateHome: widget.services.stateHome, result: 'unsupported');
            throw AiUnavailable(tr('This action is not supported here.'));
          }
          await mail.act(MailOperation.unstar, ids: targets);
        case AskActionKind.move:
          if (!mail.canMove || proposal.folder.isEmpty || targets.isEmpty) {
            service.finishProposal(proposal, stateHome: widget.services.stateHome, result: 'unsupported');
            throw AiUnavailable(tr('This action is not supported here.'));
          }
          await mail.moveTo(proposal.folder, ids: targets);
        case AskActionKind.trash:
          if (!mail.canDo(MailOperation.trash) || targets.isEmpty) {
            service.finishProposal(proposal, stateHome: widget.services.stateHome, result: 'unsupported');
            throw AiUnavailable(tr('This action is not supported here.'));
          }
          await mail.act(MailOperation.trash, ids: targets);
      }
      service.finishProposal(proposal, stateHome: widget.services.stateHome, result: 'ok');
    } on AiUnavailable {
      rethrow;
    } on Object {
      service.finishProposal(proposal, stateHome: widget.services.stateHome, result: 'failed');
      rethrow;
    }
  }

  Future<void> _draftFromSummaryPoint(SummaryPoint pt) async {
    final service = ai;
    if (service == null || !MailRules.read(service.sharedSettingsFile).allows('mail.draft')) return;
    final d = await mail.replyDraft(DraftKind.reply);
    if (d == null || !mounted) return;
    await compose(d);
    if (!mounted || session == null) return;
    appendMailAiLog(widget.services.stateHome, op: newProposalId(), action: 'mail.draft', target: 'summary_action', result: 'ok');
    session!.ai.barOpen = true;
    session!.ai.input.text = pt.text;
    session!.changed();
  }

  void _clearAiSearch({bool keepQuery = false}) {
    _aiSearchGen++;
    if (aiSearchRunning && ai?.running?.kind == AiKind.search) ai?.cancel();
    aiSearchFilters = null;
    aiSearchUnsupported = const [];
    aiSearchHelper = '';
    aiSearchDest = '';
    aiSearchError = '';
    aiSearchSettingsLink = false;
    aiSearchRunning = false;
    if (!keepQuery && mounted) setState(() {});
  }

  Future<void> _runAiSearch(String rawQuestion) async {
    final service = ai;
    final account = mail.account;
    final q = rawQuestion.trim().replaceFirst(RegExp(r'^\?\s*'), '');
    if (service == null || account == null || q.isEmpty || aiSearchRunning) return;
    final gen = ++_aiSearchGen;
    final next = await service.nextHelper(account.id);
    if (!mounted || gen != _aiSearchGen || mail.activeId != account.id) return;
    setState(() {
      aiSearchRunning = true;
      aiSearchHelper = next?.name ?? '';
      aiSearchDest = next?.destination ?? '';
      aiSearchError = '';
      aiSearchSettingsLink = false;
    });
    try {
      final res = await withApproval(
        context,
        service,
        () => service.translateSearch(accountId: account.id, question: q),
      );
      if (!mounted || gen != _aiSearchGen || mail.activeId != account.id) return;
      aiSearchHelper = res.helperName;
      aiSearchDest = res.destination;
      aiSearchRunning = false;
      await _applySearchFilters(res.filters);
    } on Object catch (e) {
      if (!mounted || gen != _aiSearchGen || mail.activeId != account.id) return;
      final why = aiErrorText(e);
      setState(() {
        aiSearchRunning = false;
        aiSearchError = why.text.isEmpty ? tr('Cancelled.') : why.text;
        aiSearchSettingsLink = why.settings;
      });
    }
  }

  Future<void> _applySearchFilters(SearchFilters filters) async {
    final account = mail.account;
    if (account == null) return;
    if (filters.isEmpty) {
      _clearAiSearch();
      search.clear();
      await mail.search('');
      return;
    }
    final compiled = compileSearchQuery(filters, account.provider);
    setState(() {
      aiSearchFilters = filters;
      aiSearchUnsupported = compiled.unsupported;
      aiSearchError = '';
    });
    search.text = compiled.query;
    await mail.search(compiled.query);
  }

  void openSettings() => setState(() {
        page = SidePage.settings;
      });

  /// A start's words (the bar icon's menu; a second start's come through the runner's "open"):
  /// `--compose` a new message (the one being written stays and comes to the front), `--check`
  /// every account, `--page settings`.
  void openWords(List<String> words) {
    for (var i = 0; i < words.length; i++) {
      switch (words[i]) {
        case '--compose':
          if (session == null) {
            unawaited(compose());
          } else if (page != SidePage.none) {
            setState(() => page = SidePage.none);
          }
        case '--check':
          unawaited(mail.checkAccounts());
        case '--page' when i + 1 < words.length:
          final name = words[++i];
          if (name == 'settings') openSettings();
      }
    }
  }

  void openSetup() => setState(() => page = SidePage.setup);

  void _scrollReader(double by) {
    if (!readerScroll.hasClients) return;
    readerScroll.animateTo((readerScroll.offset + by).clamp(0, readerScroll.position.maxScrollExtent), duration: const Duration(milliseconds: 120), curve: Curves.easeOut);
  }

  // --- keys ----------------------------------------------------------------------------------
  static bool _inField() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    return context.widget is EditableText || context.findAncestorStateOfType<EditableTextState>() != null;
  }

  /// The mail keys (docs/KEYS.md): bare keys only in the list and reader contexts (never while
  /// typing, composing or on a side page); Alt+Z, F5, Ctrl+, everywhere on the main window.
  bool _key(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    if (!mounted) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false; // a dialog has the keys
    final keys = HardwareKeyboard.instance;
    final ctrl = keys.isControlPressed, alt = keys.isAltPressed, shift = keys.isShiftPressed;
    final key = event.logicalKey;
    // Everywhere.
    if (alt && !ctrl && key == LogicalKeyboardKey.keyZ) {
      unawaited(undoSend());
      return true;
    }
    if (key == LogicalKeyboardKey.f5 || (ctrl && !alt && key == LogicalKeyboardKey.keyR)) {
      unawaited(mail.refresh());
      return true;
    }
    if (ctrl && !alt && key == LogicalKeyboardKey.comma) {
      openSettings();
      return true;
    }
    if (ctrl && !alt && key == LogicalKeyboardKey.keyQ) {
      // A message being written: Esc/Send first (the runner refuses Quit while it is open).
      if (session == null) unawaited(_window.quit());
      return true;
    }
    if (ctrl && !alt && !shift && key == LogicalKeyboardKey.keyJ && page == SidePage.none && mail.account != null) {
      toggleAsk();
      return true;
    }
    if (page != SidePage.none || session != null || mail.account == null) return false;
    // Mailboxes and accounts by number (also from the search field).
    final digit = _digit(key);
    if (digit != null && ctrl && !alt && digit >= 1) {
      unawaited(mail.selectMailboxAt(digit - 1));
      return true;
    }
    if (digit != null && alt && !ctrl) {
      unawaited(mail.selectAccountAt(digit == 0 ? 9 : digit - 1));
      return true;
    }
    if (_inField()) return false;
    final reading = mail.reader != null;
    if (ctrl && !alt && key == LogicalKeyboardKey.keyA) {
      mail.checkAll();
      return true;
    }
    if (key == LogicalKeyboardKey.contextMenu || (shift && !ctrl && !alt && key == LogicalKeyboardKey.f10)) {
      _keyboardMenu();
      return true;
    }
    if (ctrl || alt || keys.isMetaPressed) return false;
    final char = event.character;
    if (char == '?') {
      unawaited(showDialog<void>(context: context, builder: (_) => const KeysDialog()));
      return true;
    }
    if (char == '/') {
      searchFocus.requestFocus();
      return true;
    }
    if (char == '[') {
      setState(() => sidebarHidden = !sidebarHidden);
      return true;
    }
    if (shift) {
      if (key == LogicalKeyboardKey.keyS && reading) {
        unawaited(summarize());
      } else if (key == LogicalKeyboardKey.keyI) {
        unawaited(mail.act(MailOperation.read));
      } else if (key == LogicalKeyboardKey.keyU) {
        unawaited(mail.act(MailOperation.unread));
      } else if (key == LogicalKeyboardKey.keyJ && reading) {
        _scrollReader(120);
      } else if (key == LogicalKeyboardKey.keyK && reading) {
        _scrollReader(-120);
      } else {
        return false;
      }
      return true;
    }
    if (key == LogicalKeyboardKey.keyJ || key == LogicalKeyboardKey.arrowDown) {
      unawaited(mail.moveCursor(1));
    } else if (key == LogicalKeyboardKey.keyK || key == LogicalKeyboardKey.arrowUp) {
      unawaited(mail.moveCursor(-1));
    } else if (key == LogicalKeyboardKey.keyO || key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter || (!reading && key == LogicalKeyboardKey.arrowRight)) {
      unawaited(mail.open());
    } else if (reading && (key == LogicalKeyboardKey.keyU || key == LogicalKeyboardKey.arrowLeft)) {
      mail.closeReader();
    } else if (reading && key == LogicalKeyboardKey.keyN) {
      unawaited(mail.openMember(next: true));
    } else if (reading && key == LogicalKeyboardKey.keyP) {
      unawaited(mail.openMember(next: false));
    } else if (key == LogicalKeyboardKey.keyE) {
      unawaited(mail.act(MailOperation.archive));
    } else if (key == LogicalKeyboardKey.keyD) {
      if (mail.canDeletePermanently) {
        unawaited(confirmDeletePermanently());
      } else {
        unawaited(mail.act(MailOperation.trash));
      }
    } else if (key == LogicalKeyboardKey.keyS) {
      unawaited(mail.toggleStar());
    } else if (key == LogicalKeyboardKey.keyV) {
      unawaited(moveDialog());
    } else if (key == LogicalKeyboardKey.keyX || key == LogicalKeyboardKey.space) {
      mail.toggleCheck();
    } else if (key == LogicalKeyboardKey.keyR) {
      unawaited(reply(DraftKind.reply));
    } else if (key == LogicalKeyboardKey.keyA) {
      unawaited(reply(DraftKind.replyAll));
    } else if (key == LogicalKeyboardKey.keyF) {
      unawaited(reply(DraftKind.forward));
    } else if (key == LogicalKeyboardKey.keyC) {
      unawaited(compose());
    } else if (key == LogicalKeyboardKey.keyZ) {
      mail.undoLast();
    } else {
      return false;
    }
    return true;
  }

  static int? _digit(LogicalKeyboardKey key) {
    const digits = [
      LogicalKeyboardKey.digit0, LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2, LogicalKeyboardKey.digit3, LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5, LogicalKeyboardKey.digit6, LogicalKeyboardKey.digit7, LogicalKeyboardKey.digit8, LogicalKeyboardKey.digit9,
    ];
    final i = digits.indexOf(key);
    return i < 0 ? null : i;
  }

  // --- layout --------------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: widget.listenable, builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    if (!mail.started) {
      return Scaffold(body: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [const CircularProgressIndicator(), const SizedBox(height: AppSpace.md), Text(tr('Starting the mail backend…'), style: text.bodyMedium)])));
    }
    if (mail.startError.isNotEmpty) {
      return Scaffold(
        body: EmptyState(icon: Icons.error_outline, title: tr('Maprisma Mail cannot start'), line: errorText(mail.startError), extra: SelectableText(mail.startError, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant))),
      );
    }
    final firstRun = mail.accounts.isEmpty;
    if (firstRun || page == SidePage.setup) {
      return Scaffold(
        body: SetupPage(
          key: setupPage,
          setup: widget.services.setup,
          openUrl: widget.openUrl,
          onBack: firstRun ? null : () => setState(() => page = SidePage.none),
          onAdded: (id) async {
            setState(() => page = SidePage.none);
            await mail.accountAdded(id);
          },
        ),
      );
    }
    if (page == SidePage.settings) {
      return Scaffold(
        body: MailSettingsPage(
          key: const ValueKey('settings-page'),
          services: widget.services,
          settings: widget.settings,
          onSetting: widget.onSetting,
          onAddAccount: openSetup,
          onBack: () => setState(() => page = SidePage.none),
          onRemoved: (id) => unawaited(mail.accountRemoved(id)),
          updater: widget.updater,
        ),
      );
    }
    return LayoutBuilder(builder: (context, box) {
      final layout = layoutFor(box.maxWidth);
      final Widget list = KeyedSubtree(key: const ValueKey('list-pane'), child: MessageList(
        key: listPane,
        mail: mail,
        onGrouping: (g) {
          mail.setGrouping(g);
          widget.onSetting('message_grouping', g.name);
        },
        onMenu: (id, at) => unawaited(rowMenu(id, at)),
        onMove: (ids) => unawaited(moveDialog(ids)),
        onDeletePermanently: (ids) => unawaited(confirmDeletePermanently(ids)),
        onOpen: (i) {
          mail.setCursor(i);
          unawaited(mail.open(mail.messages[i].id));
        },
        onRetry: () => unawaited(mail.load()),
      ));
      final content = _content(layout);
      Widget body;
      switch (layout) {
        case LayoutMode.wide || LayoutMode.medium:
          final rail = layout == LayoutMode.medium || sidebarHidden;
          body = Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MailSidebar(mail: mail, rail: rail, onMailbox: (k) => _mailbox(k), onAccount: (id) => unawaited(mail.selectAccount(id)), onAddAccount: openSetup, onSettings: openSettings),
              SizedBox(width: layout == LayoutMode.wide ? 380 : 320, child: list),
              VerticalDivider(width: 1, color: scheme.outlineVariant),
              Expanded(child: content),
            ],
          );
        case LayoutMode.compact:
          body = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (session == null && mail.reader == null) MailboxTabs(mail: mail, onMailbox: _mailbox),
              Expanded(child: session != null || mail.reader != null ? content : list),
            ],
          );
      }
      return Scaffold(
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(layout),
            Divider(height: 1, color: scheme.outlineVariant),
            if (aiSearchRunning || aiSearchFilters != null || aiSearchError.isNotEmpty)
              SearchFilterBar(
                filters: aiSearchFilters,
                unsupported: aiSearchUnsupported,
                helperName: aiSearchHelper,
                destination: aiSearchDest,
                running: aiSearchRunning,
                error: aiSearchError,
                settingsLink: aiSearchSettingsLink,
                onCancel: () => ai?.cancel(),
                onChanged: (f) => unawaited(_applySearchFilters(f)),
                onClear: () {
                  _clearAiSearch();
                  search.clear();
                  unawaited(mail.search(''));
                },
              ),
            Expanded(child: body),
            Divider(height: 1, color: scheme.outlineVariant),
            _statusBar(layout),
          ],
        ),
      );
    });
  }

  void _mailbox(String key) {
    _clearAiSearch(keepQuery: true);
    search.clear();
    unawaited(mail.selectMailbox(key));
  }

  Widget? _askSheet({required AskScope scope, String Function()? draftText}) {
    final service = ai;
    final account = mail.account;
    if (!askOpen || service == null || account == null) return null;
    final isDraft = scope == AskScope.draft;
    final ids = isDraft && session != null ? mail.threadIdsFor(session!.draft) : mail.threadIds();
    final threadKey = isDraft && session != null ? 'draft:${session!.draft.localId}' : mail.threadKey();
    final latestId = ids.isEmpty ? (isDraft && session != null ? session!.draft.localId : (mail.reader?.id ?? '')) : ids.last;
    return AskAiSheet(
      key: ValueKey('ask-sheet-$threadKey-${scope.name}'),
      ai: service,
      scope: scope,
      accountId: account.id,
      threadKey: threadKey,
      latestId: latestId,
      ids: ids,
      ownAddress: account.email,
      openView: mail.viewFor,
      draftText: draftText,
      knownFolders: isDraft ? const [] : askFolders,
      onClose: () => setState(() => askOpen = false),
      onCite: (id) => unawaited(mail.open(id, true)),
      onAction: _executeAskAction,
    );
  }

  Widget _content(LayoutMode layout) {
    final d = session;
    if (d != null) {
      final sheet = _askSheet(scope: AskScope.draft, draftText: () => d.body.text);
      final comp = Composer(
        key: composer,
        mail: mail,
        session: d,
        onClose: closeComposer,
        onSend: () => unawaited(sendDraft()),
        onSave: () => unawaited(saveDraft()),
        ai: ai,
        threadIds: mail.threadIdsFor(d.draft),
        defaultTone: tonePresetFrom(widget.settings['ai_tone']),
        stateHome: widget.services.stateHome,
      );
      return sheet == null ? comp : Column(children: [Expanded(child: comp), sheet]);
    }
    final r = mail.reader;
    if (r != null) {
      return ReaderView(
        key: const ValueKey('reader'),
        mail: mail,
        reader: r,
        mode: mode,
        onMode: (m) => widget.onSetting('reader_mode', m.name),
        onLink: openLink,
        onLinkTap: (url, anchor) => openLink(url, anchorText: anchor),
        onReply: (k) => unawaited(reply(k)),
        onEditDraft: () => unawaited(editDraft()),
        onDeleteDraft: () => unawaited(mail.deleteDraft(r.id)),
        onDeletePermanently: mail.canDeletePermanently ? () => unawaited(confirmDeletePermanently([r.id])) : null,
        onBack: mail.closeReader,
        onSummarize: ai == null ? null : () => unawaited(summarize()),
        onAsk: ai == null ? null : toggleAsk,
        onReportPhishing: (r.summary?.isSent == true || r.summary?.isDraft == true) ? null : () => unawaited(reportPhishing(r.id)),
        onUnsubscribe: (r.summary?.isSent == true || r.summary?.isDraft == true) ? null : () => unawaited(confirmUnsubscribe(r.id)),
        aiPanel: _summaryCard(),
        askSheet: _askSheet(scope: AskScope.thread),
        scroll: readerScroll,
        showBack: layout == LayoutMode.compact,
        attachmentApps: attachmentAppsFromSettings(widget.settings),
        onSaveAttachmentApp: _saveAttachmentApp,
        discoverApps: widget.services.discoverApps,
      );
    }
    return _blankSlate();
  }

  void _saveAttachmentApp(String typeKey, AttachmentApp? app) {
    final current = Map<String, AttachmentApp>.from(attachmentAppsFromSettings(widget.settings));
    if (app == null) {
      current.remove(typeKey);
    } else {
      current[typeKey] = app;
    }
    widget.onSetting('attachment_apps', attachmentAppsToSettings(current));
  }

  Widget? _summaryCard() {
    final req = summary;
    if (req == null || req.threadKey != mail.threadKey()) return null;
    final job = ai?.running;
    final thisJob = job != null && job.kind == AiKind.summary && job.key == req.threadKey ? job : null;
    String? nonEmpty(String? s) => s != null && s.isNotEmpty ? s : null;
    final helper = req.running
        ? (nonEmpty(thisJob?.helperName) ?? nonEmpty(req.helperName) ?? tr('the AI'))
        : (nonEmpty(req.helperName) ?? nonEmpty(req.result?.helperName) ?? tr('the AI'));
    final destination = req.running
        ? (nonEmpty(thisJob?.destination) ?? nonEmpty(req.destination))
        : (nonEmpty(req.destination) ?? nonEmpty(req.result?.destination));
    return SummaryCard(
      key: ValueKey('summary-${req.threadKey}'),
      request: req,
      helperName: helper,
      destination: destination,
      onCancel: () => ai?.cancel(),
      onRetry: () => unawaited(summarize(refresh: true)),
      onClose: () => setState(() => summary = null),
      onCite: (id) => unawaited(mail.open(id, true)),
      onDraftAction: (pt) => unawaited(_draftFromSummaryPoint(pt)),
      draftAllowed: ai?.rules.allows('mail.draft') ?? false,
    );
  }

  Widget _blankSlate() {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final hints = keyTable().where((k) => const {'j / k', 'o, Enter', 'e', 'd', 'x, Space', 'r / a / f', 'c'}.contains(k.$1));
    return EmptyState(
      key: const ValueKey('blank-slate'),
      icon: Icons.mail_outline,
      title: mail.query.isNotEmpty ? trf('Search: {0}', [mail.query]) : mailboxName(mail.mailbox),
      line: mail.messages.isEmpty ? null : tr('Pick a message to read it'),
      extra: Column(
        children: [
          for (final (k, what) in hints)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(width: 96, child: Text(k, textAlign: TextAlign.end, style: text.bodySmall?.copyWith(fontWeight: FontWeight.w600, color: scheme.primary))),
                const SizedBox(width: AppSpace.md),
                SizedBox(width: 220, child: Text(what, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant))),
              ]),
            ),
          const SizedBox(height: AppSpace.sm),
          Text(tr('? shows every key'), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
        ],
      ),
    );
  }

  Widget _header(LayoutMode layout) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final account = mail.account;
    final searchField = SizedBox(
      height: 36,
      child: TextField(
        key: const ValueKey('search'),
        controller: search,
        focusNode: searchFocus,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.search, size: 18),
          hintText: tr('Search mail  /'),
          contentPadding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (ai != null)
                IconButton(
                  key: const ValueKey('search-ai'),
                  tooltip: tr('Search in your own words'),
                  icon: Icon(Icons.auto_awesome_outlined, size: 16, color: aiSearchFilters != null ? scheme.primary : null),
                  onPressed: aiSearchRunning
                      ? null
                      : () {
                          searchFocus.unfocus();
                          unawaited(_runAiSearch(search.text));
                        },
                ),
              if (mail.query.isNotEmpty || aiSearchFilters != null)
                IconButton(
                  tooltip: tr('Clear the search'),
                  icon: const Icon(Icons.close, size: 16),
                  onPressed: () {
                    _clearAiSearch();
                    search.clear();
                    unawaited(mail.search(''));
                  },
                ),
            ],
          ),
        ),
        onSubmitted: (q) {
          searchFocus.unfocus();
          if (ai != null && q.trim().startsWith('?')) {
            unawaited(_runAiSearch(q));
          } else {
            _clearAiSearch();
            unawaited(mail.search(q));
          }
        },
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.sm, AppSpace.md, AppSpace.sm),
      child: Row(
        children: [
          Icon(Icons.mail_outline, color: scheme.primary),
          const SizedBox(width: AppSpace.sm),
          if (layout != LayoutMode.compact) ...[
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('Maprisma Mail'), style: text.titleMedium),
                if (account != null) Text(account.email, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ],
            ),
            const SizedBox(width: AppSpace.xl),
          ],
          Expanded(child: Align(alignment: Alignment.center, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: searchField))),
          const SizedBox(width: AppSpace.md),
          if (widget.updater != null) ...[
            UpdateHeaderButton(
              updater: widget.updater!,
              onOpenSettings: openSettings,
              language: currentLanguage,
              compact: layout == LayoutMode.compact,
            ),
            const SizedBox(width: AppSpace.xs),
          ],
          IconButton(key: const ValueKey('refresh'), tooltip: '${tr('Check for mail')} (F5)', onPressed: () => unawaited(mail.refresh()), icon: const Icon(Icons.refresh)),
          if (layout == LayoutMode.compact)
            IconButton(key: const ValueKey('compact-settings'), tooltip: tr('Settings'), onPressed: openSettings, icon: const Icon(Icons.settings_outlined)),
          const SizedBox(width: AppSpace.xs),
          FilledButton.icon(key: const ValueKey('compose'), onPressed: () => unawaited(compose()), icon: const Icon(Icons.edit_outlined, size: 18), label: Text(tr('Compose'))),
        ],
      ),
    );
  }

  Widget _statusBar(LayoutMode layout) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final account = mail.account;
    final error = account == null ? null : mail.checkErrors[account.id];
    final queued = mail.outbox.values.expand((e) => e).where((e) => e.queued || e.sending).length;
    final left = [
      if (account != null) account.title,
      if (error != null) trf('Checking failed: {0}', [errorText(error)]),
      if (queued > 0) trf('{0} waiting to be sent', [queued]),
    ].join('  ·  ');
    final hints = session != null
        ? [('Ctrl+Enter', tr('send')), if (ai != null) ('Ctrl+/', tr('AI')), if (ai != null) ('Ctrl+J', tr('Ask AI')), ('Esc', tr('close'))]
        : mail.reader != null
            ? [('j/k', tr('next')), ('u', tr('list')), ('r', tr('reply')), if (ai != null) ('Shift+S', tr('summary')), if (ai != null) ('Ctrl+J', tr('Ask AI')), ('e', tr('archive')), ('d', tr('trash')), ('?', tr('keys'))]
            : [('j/k', tr('move')), ('o', tr('open')), ('e', tr('archive')), ('d', tr('trash')), ('x', tr('select')), ('c', tr('compose')), ('?', tr('keys'))];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.xs),
      child: Row(
        children: [
          if (layout != LayoutMode.compact)
            IconButton(
              key: const ValueKey('sidebar-toggle'),
              tooltip: '${tr('Show or hide the sidebar')} ([)',
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              onPressed: () => setState(() => sidebarHidden = !sidebarHidden),
              icon: const Icon(Icons.view_sidebar_outlined),
            ),
          if (ai != null) AiPill(ai: ai!),
          Expanded(child: Text(left, key: const ValueKey('status-left'), maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(color: error != null ? scheme.error : scheme.onSurfaceVariant))),
          if (layout != LayoutMode.compact)
            Flexible(
              child: Text.rich(
                TextSpan(children: [
                  for (final (k, what) in hints) ...[
                    TextSpan(text: k, style: TextStyle(fontWeight: FontWeight.w600, color: scheme.onSurface)),
                    TextSpan(text: ' $what   '),
                  ],
                ]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }
}
