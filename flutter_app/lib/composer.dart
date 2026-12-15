import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'ai_widgets.dart';
import 'app_look.dart';
import 'attachments.dart';
import 'labels.dart';
import 'theme.dart';

/// The message being written, kept outside the composer widget: its fields live here, so
/// leaving for Settings (the composer leaves the tree) or a rebuild never loses a word, and the
/// send runs to its end even when the composer is not shown.
class DraftSession extends ChangeNotifier {
  DraftSession(this.draft, {this.edited = false})
      : to = TextEditingController(text: draft.to),
        cc = TextEditingController(text: draft.cc),
        bcc = TextEditingController(text: draft.bcc),
        subject = TextEditingController(text: draft.subject),
        body = TextEditingController(text: draft.body),
        account = draft.accountId,
        attachments = List.of(draft.attachments),
        showCc = draft.cc.isNotEmpty || draft.bcc.isNotEmpty {
    _start = _snapshot();
  }

  /// What it started from (its identity and reply headers).
  final Draft draft;
  final TextEditingController to, cc, bcc, subject, body;
  String account;
  bool showCc;

  /// The files going out with it (picked, dropped, or a forward's originals).
  final List<DraftAttachment> attachments;

  /// Files being read in right now (the paperclip waits).
  bool attaching = false;

  /// Counts as edited without a change (a message Alt+Z brought back, a failed send).
  bool edited;
  String problem = '';
  bool sending = false;
  bool saving = false;
  bool get busy => sending || saving;

  /// The send or draft save under way, if any.
  Future<bool>? inFlight;

  /// The AI bar and a pending AI change.
  final ai = DraftAi();
  late final String _start;
  bool _disposed = false;

  /// Closed (the message was sent or dropped): late AI answers are dropped.
  bool get closed => _disposed;

  String _snapshot() => [to.text, cc.text, bcc.text, subject.text, body.text, account, for (final a in attachments) a.key].join('\u0000');

  /// Something would be lost by closing it.
  bool get dirty => edited || _snapshot() != _start;

  Draft get current => Draft(
        accountId: account,
        to: to.text,
        cc: cc.text,
        bcc: bcc.text,
        subject: subject.text,
        body: body.text,
        inReplyTo: draft.inReplyTo,
        references: draft.references,
        threadId: draft.threadId,
        draftId: account == draft.accountId ? draft.draftId : '',
        kind: draft.kind,
        localId: draft.localId,
        attachments: List.of(attachments),
      );

  void changed() {
    if (!_disposed) notifyListeners();
  }

  /// Sends what is written now; the fields cannot change while it goes (they are read-only).
  /// True when it is in the outbox.
  Future<bool> send(MailController mail) {
    final running = inFlight;
    if (running != null) return running;
    if (attaching) {
      // The files being read in would be missing from the mail.
      problem = tr('Wait until the files are attached.');
      changed();
      return Future.value(false);
    }
    sending = true;
    problem = '';
    changed();
    final future = () async {
      try {
        await mail.send(current);
        return true;
      } on SendProblem catch (p) {
        problem = sendProblemText(p);
        edited = true;
        return false;
      } finally {
        sending = false;
        inFlight = null;
        changed();
      }
    }();
    inFlight = future;
    return future;
  }

  /// Saves what is written now to the account's Drafts folder without sending.
  /// True when the server accepted the draft.
  Future<bool> save(MailController mail) {
    final running = inFlight;
    if (running != null) return running;
    if (attaching) {
      problem = tr('Wait until the files are attached.');
      changed();
      return Future.value(false);
    }
    saving = true;
    problem = '';
    changed();
    final future = () async {
      try {
        await mail.saveDraft(current);
        return true;
      } on SendProblem catch (p) {
        problem = sendProblemText(p);
        edited = true;
        return false;
      } finally {
        saving = false;
        inFlight = null;
        changed();
      }
    }();
    inFlight = future;
    return future;
  }

  @override
  void dispose() {
    _disposed = true;
    ai.dispose();
    for (final c in [to, cc, bcc, subject, body]) {
      c.dispose();
    }
    super.dispose();
  }
}

/// What to do when leaving an edited draft.
enum DraftCloseAction { keep, discard, save }

/// "Save this draft?": keep writing, discard, or save to Drafts.
Future<DraftCloseAction> askCloseDraft(BuildContext context, {bool allowSave = true}) async =>
    await showDialog<DraftCloseAction>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(allowSave ? tr('Save this draft?') : tr('Discard this message?')),
        content: Text(allowSave ? tr('Save it to Drafts to finish later, or discard what you wrote.') : tr('What you wrote is not saved anywhere.')),
        actions: [
          TextButton(key: const ValueKey('discard-keep'), onPressed: () => Navigator.pop(context, DraftCloseAction.keep), child: Text(tr('Keep writing'))),
          TextButton(
            key: const ValueKey('discard-confirm'),
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(context, DraftCloseAction.discard),
            child: Text(tr('Discard')),
          ),
          if (allowSave)
            FilledButton(
              key: const ValueKey('discard-save'),
              onPressed: () => Navigator.pop(context, DraftCloseAction.save),
              child: Text(tr('Save draft')),
            ),
        ],
      ),
    ) ??
    DraftCloseAction.keep;

/// "Discard this message?": true when the user drops it.
Future<bool> askDiscard(BuildContext context) async => await askCloseDraft(context, allowSave: false) == DraftCloseAction.discard;

/// The basic composer: From (when there are several accounts), To, Cc, Bcc, Subject and the
/// text of a [DraftSession]. Ctrl+Enter sends (into the outbox: Alt+Z takes it back while it
/// waits); Ctrl+S saves a draft; Esc closes an untouched message at once and asks before dropping
/// an edited one. While it is being sent or saved the fields are read-only, so nothing typed then
/// is lost.
class Composer extends StatefulWidget {
  const Composer({super.key, required this.mail, required this.session, required this.onClose, required this.onSend, this.onSave, this.ai, this.threadIds = const [], this.defaultTone = TonePreset.mine, this.stateHome = ''});
  final MailController mail;
  final DraftSession session;
  final VoidCallback onClose;
  final VoidCallback onSend;
  final VoidCallback? onSave;

  /// Mail's AI (null: no AI bar).
  final MailAi? ai;

  /// The conversation the message answers (oldest first), for a reply from an intent.
  final List<String> threadIds;
  final TonePreset defaultTone;

  /// XDG_STATE_HOME, for the shared Ask AI log.
  final String stateHome;
  @override
  State<Composer> createState() => ComposerState();
}

class ComposerState extends State<Composer> {
  DraftSession get session => widget.session;
  final toFocus = FocusNode(), bodyFocus = FocusNode();

  /// Something was typed since it opened.
  bool get dirty => session.dirty;

  @override
  void initState() {
    super.initState();
    session.addListener(_changed);
    if (ai.barOpen) {
      ai.next = null;
      unawaited(_lookUpNext());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // A reply starts in the text, a new message in To.
      if (session.draft.kind == DraftKind.reply || session.draft.kind == DraftKind.replyAll) {
        bodyFocus.requestFocus();
        if (!session.dirty) session.body.selection = const TextSelection.collapsed(offset: 0);
      } else {
        toFocus.requestFocus();
      }
    });
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    session.removeListener(_changed);
    toFocus.dispose();
    bodyFocus.dispose();
    diffFocus.dispose();
    super.dispose();
  }

  void send() {
    if (session.busy) return;
    if (session.attaching) {
      session.problem = tr('Wait until the files are attached.');
      session.changed();
      return;
    }
    if (session.ai.diff != null) {
      session.problem = tr('Decide the AI changes first: Tab takes one, Esc keeps your text.');
      session.changed();
      return;
    }
    widget.onSend();
  }

  void save() {
    final onSave = widget.onSave;
    if (onSave == null || session.busy) return;
    if (session.attaching) {
      session.problem = tr('Wait until the files are attached.');
      session.changed();
      return;
    }
    if (session.ai.diff != null) {
      session.problem = tr('Decide the AI changes first: Tab takes one, Esc keeps your text.');
      session.changed();
      return;
    }
    onSave();
  }

  // --- AI -------------------------------------------------------------------------------------
  DraftAi get ai => session.ai;
  bool get isReply => session.draft.kind == DraftKind.reply || session.draft.kind == DraftKind.replyAll;

  int _nextLookup = 0;

  /// Ctrl+/: opens the AI bar (or focuses it), a second time closes it.
  void toggleAiBar() {
    if (widget.ai == null || session.busy) return;
    if (ai.barOpen && ai.inputFocus.hasFocus && !ai.running) {
      closeAiBar();
      return;
    }
    ai.barOpen = true;
    ai.next = null;
    session.changed();
    unawaited(_lookUpNext());
    WidgetsBinding.instance.addPostFrameCallback((_) => ai.inputFocus.requestFocus());
  }

  /// "Sends to …" in the AI bar: the helper the next Write goes to.
  Future<void> _lookUpNext() async {
    final session = this.session;
    final account = session.account;
    final serial = ++_nextLookup;
    final next = await widget.ai?.nextHelper(account);
    if (session.closed || !mounted || serial != _nextLookup || session.account != account) return;
    session.ai.next = next;
    session.changed();
  }

  void closeAiBar() {
    if (ai.running) return;
    ai.barOpen = false;
    ai.error = '';
    session.changed();
    bodyFocus.requestFocus();
  }

  void cancelAi() => widget.ai?.cancel();

  /// Write: the AI writes or rewrites the user's own text; the result comes back as a diff.
  Future<void> runAi() async {
    final service = widget.ai;
    // The session, not this widget: Settings may replace the composer while the AI writes.
    final session = this.session;
    final ai = session.ai;
    if (service == null || ai.running || ai.diff != null) return;
    final input = ai.input.text.trim();
    final parts = splitBody(session.body.text);
    final own = parts.own;
    RewriteCommand? command;
    var free = input;
    var translateTo = currentLanguage;
    if (input.startsWith('/')) {
      final words = input.split(RegExp(r'\s+'));
      command = rewriteCommandFrom(words.first);
      if (command == null) {
        ai.error = trf('Unknown command {0}: use /shorten, /polish, /translate, /bullets, /warmer or /firmer.', [words.first]);
        session.changed();
        return;
      }
      if (command == RewriteCommand.translate && words.length > 1 && languageEnglishNames.containsKey(words[1].toLowerCase())) translateTo = words[1].toLowerCase();
      free = '';
      if (own.isEmpty) {
        ai.error = tr('Write something first: the commands change your own text.');
        session.changed();
        return;
      }
    } else if (input.isEmpty) {
      ai.error = isReply ? tr('Say in a few words what the reply should say.') : tr('Say in a few words what the message should say.');
      session.changed();
      return;
    }
    ai
      ..running = true
      ..error = ''
      ..errorSettings = false;
    session.changed();
    final account = widget.mail.accounts.where((a) => a.id == session.account).firstOrNull;
    final tone = ai.tone ?? widget.defaultTone;
    final before = session.body.text;
    try {
      String result;
      if (command == null && (isReply || own.isEmpty)) {
        result = await withApproval(context, service, () => service.reply(
          accountId: session.account,
          draftKey: session.draft.localId,
          threadIds: widget.threadIds,
          open: widget.mail.viewFor,
          ownAddress: account?.email ?? '',
          userName: account?.senderName ?? '',
          intent: input,
          currentDraft: own,
          tone: tone,
        ));
      } else {
        result = await withApproval(context, service, () => service.rewrite(accountId: session.account, draftKey: session.draft.localId, draft: own, command: command, freeText: free, tone: tone, translateTo: translateTo));
      }
      if (session.closed || session.busy) return;
      if (session.body.text != before) {
        ai.error = tr('The text changed meanwhile: ask again.');
      } else if (result.trim().isEmpty) {
        ai.error = tr('The AI gave no text back.');
      } else {
        final diff = WordDiff.of(own, result);
        if (diff.unchanged) {
          ai.error = tr('The AI suggests no changes.');
        } else {
          ai
            ..diff = diff
            ..gap = own.isEmpty ? (parts.rest.isEmpty ? '' : '\n\n') : parts.gap
            ..rest = parts.rest
            ..base = before
            ..proposal = newProposalId();
        }
      }
    } on Object catch (e) {
      final why = aiErrorText(e);
      ai
        ..error = why.text
        ..errorSettings = why.settings;
    } finally {
      if (!session.closed) {
        ai.running = false;
        session.changed();
        unawaited(_lookUpNext()); // an approval or another helper since
      }
    }
  }

  bool get draftAllowed => widget.ai?.rules.allows('mail.draft') ?? false;

  void acceptHunk([Hunk? h]) {
    final d = ai.diff;
    if (d == null || !draftAllowed) return;
    (h ?? d.nextOpen)?.accepted = true;
    _maybeFinish();
  }

  void keepHunk() {
    final d = ai.diff;
    if (d == null) return;
    d.nextOpen?.accepted = false;
    _maybeFinish();
  }

  void acceptAll() {
    final d = ai.diff;
    if (d == null || !draftAllowed) return;
    d.acceptAll();
    _maybeFinish();
  }

  /// Esc: the rest stays as the user wrote it (what was taken already stays taken).
  void discardDiff() {
    final d = ai.diff;
    if (d == null) return;
    d.keepRest();
    _maybeFinish();
  }

  void _maybeFinish() {
    final d = ai.diff;
    if (d == null) return;
    if (d.decided) {
      final taken = d.hunks.where((h) => h.accepted == true).length;
      if (taken > 0) {
        // The rules are checked again when the text actually changes.
        if (!draftAllowed) {
          ai.diff = null;
          session.changed();
          return;
        }
        final text = d.result();
        // The whole body must still be what the AI answered (own text, spacing, quote).
        if (session.body.text != ai.base) {
          ai
            ..diff = null
            ..error = tr('The text changed meanwhile: ask again.');
          session.changed();
          return;
        }
        session.body.text = '$text${text.isEmpty ? '' : ai.gap}${ai.rest}';
        session.body.selection = TextSelection.collapsed(offset: text.length);
        appendMailAiLog(widget.stateHome, op: ai.proposal, action: 'mail.draft', target: trf('{0} of {1} changes taken ({2})', [taken, d.hunks.length, session.draft.kind.name]), result: 'done');
      }
      ai.diff = null;
      ai.input.clear();
      ai.barOpen = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => bodyFocus.requestFocus());
    }
    session.changed();
  }

  /// The diff's keys; true when handled.
  KeyEventResult _diffKey(FocusNode _, KeyEvent event) {
    if (ai.diff == null || (event is! KeyDownEvent && event is! KeyRepeatEvent)) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final k = event.logicalKey;
    if (k == LogicalKeyboardKey.tab && !keys.isShiftPressed) {
      acceptHunk();
    } else if (k == LogicalKeyboardKey.backspace || k == LogicalKeyboardKey.delete) {
      keepHunk();
    } else if ((k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) && keys.isControlPressed && keys.isShiftPressed) {
      acceptAll();
    } else if (k == LogicalKeyboardKey.escape) {
      discardDiff();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  final diffFocus = FocusNode();

  /// Esc / Back: an untouched message closes; an edited one asks first; none while busy.
  Future<void> close() async {
    if (session.busy) return;
    if (ai.diff != null) {
      discardDiff();
      return;
    }
    if (ai.running) {
      cancelAi();
      return;
    }
    if (ai.barOpen) {
      closeAiBar();
      return;
    }
    if (!dirty) {
      widget.onClose();
      return;
    }
    final action = await askCloseDraft(context, allowSave: widget.onSave != null && !session.current.isEmpty);
    if (!mounted) return;
    if (action == DraftCloseAction.discard) {
      widget.onClose();
    } else if (action == DraftCloseAction.save) {
      save();
    }
  }

  /// A file is dragged over the composer (it shows where to drop).
  bool dropping = false;

  /// The paperclip / Ctrl+Shift+A: files from the desktop's file dialog.
  Future<void> attach() async {
    if (session.busy || session.attaching) return;
    final files = await openFiles(confirmButtonText: tr('Attach'));
    if (files.isEmpty || !mounted) return;
    await attachPaths([for (final f in files) f.path]);
  }

  /// Files dropped or picked: read in (the backend reads them, at most 20 MB together).
  Future<void> attachPaths(List<String> paths) async {
    final local = [for (final p in paths) if (p.startsWith('/')) p];
    if (local.isEmpty || session.busy || session.attaching) return;
    session.attaching = true;
    session.changed();
    try {
      await widget.mail.attachFiles(session.attachments, local);
    } finally {
      session.attaching = false;
      if (session.problem == tr('Wait until the files are attached.')) session.problem = '';
      session.changed();
    }
  }

  void removeAttachment(int index) {
    if (index < 0 || index >= session.attachments.length || session.busy) return;
    session.attachments.removeAt(index);
    session.changed();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final title = session.draft.draftId.isNotEmpty
        ? tr('Edit draft')
        : switch (session.draft.kind) {
            DraftKind.reply => tr('Reply'),
            DraftKind.replyAll => tr('Reply all'),
            DraftKind.forward => tr('Forward'),
            DraftKind.fresh => tr('New message'),
          };
    final accounts = widget.mail.accounts;
    final sending = session.sending;
    final saving = session.saving;
    final busy = session.busy;
    final account = session.account;
    Widget field(String key, String label, TextEditingController c, {FocusNode? focus, TextInputType? type}) => Padding(
          padding: const EdgeInsets.only(bottom: AppSpace.sm),
          child: TextField(
            key: ValueKey(key),
            controller: c,
            focusNode: focus,
            keyboardType: type,
            readOnly: busy,
            decoration: InputDecoration(labelText: label),
          ),
        );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, control: true): send,
        const SingleActivator(LogicalKeyboardKey.numpadEnter, control: true): send,
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): save,
        const SingleActivator(LogicalKeyboardKey.slash, control: true): toggleAiBar,
        const SingleActivator(LogicalKeyboardKey.keyA, control: true, shift: true): () => unawaited(attach()),
      },
      child: DropTarget(
        onDragEntered: (_) => setState(() => dropping = true),
        onDragExited: (_) => setState(() => dropping = false),
        onDragDone: (detail) {
          setState(() => dropping = false);
          unawaited(attachPaths([for (final f in detail.files) f.path]));
        },
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WindowHeader(
            title: title,
            subtitle: tr('Ctrl+Enter sends · Ctrl+S saves draft · Alt+Z takes it back while it waits'),
            tr: tr,
            onBack: close,
            backKey: const ValueKey('composer-back'),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(AppSpace.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (accounts.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpace.sm),
                      child: DropdownButtonFormField<String>(
                        key: const ValueKey('compose-from'),
                        initialValue: accounts.any((a) => a.id == account) ? account : accounts.first.id,
                        decoration: InputDecoration(labelText: tr('From')),
                        items: [for (final a in accounts) DropdownMenuItem(value: a.id, child: Text(a.senderName.isEmpty ? a.email : '${a.senderName} <${a.email}>'))],
                        onChanged: busy
                            ? null
                            : (v) {
                                if (v == null || v == session.account) return;
                                session.account = v;
                                session.ai.next = null;
                                session.changed();
                                if (ai.barOpen) unawaited(_lookUpNext());
                              },
                      ),
                    ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: field('compose-to', tr('To'), session.to, focus: toFocus, type: TextInputType.emailAddress)),
                      if (!session.showCc)
                        Padding(
                          padding: const EdgeInsets.only(left: AppSpace.sm, top: AppSpace.xs),
                          child: TextButton(key: const ValueKey('show-cc'), onPressed: () {
                            session.showCc = true;
                            session.changed();
                          }, child: Text(tr('Cc, Bcc'))),
                        ),
                    ],
                  ),
                  if (session.showCc) ...[
                    field('compose-cc', tr('Cc'), session.cc, type: TextInputType.emailAddress),
                    field('compose-bcc', tr('Bcc'), session.bcc, type: TextInputType.emailAddress),
                  ],
                  field('compose-subject', tr('Subject'), session.subject),
                  if (widget.ai != null && ai.barOpen && ai.diff == null)
                    AiBar(
                      state: ai,
                      isReply: isReply,
                      helperName: (widget.ai!.running?.helperName.isNotEmpty ?? false) ? widget.ai!.running!.helperName : tr('the AI'),
                      onRun: () => unawaited(runAi()),
                      onCancel: cancelAi,
                      onClose: closeAiBar,
                      onTone: (t) {
                        ai.tone = t;
                        session.changed();
                      },
                    ),
                  if (ai.diff != null) ...[
                    DiffBar(diff: ai.diff!, allowed: draftAllowed, onAccept: acceptHunk, onKeep: keepHunk, onAcceptAll: acceptAll, onDiscard: discardDiff),
                    Focus(
                      focusNode: diffFocus,
                      autofocus: true,
                      onKeyEvent: _diffKey,
                      child: DiffView(diff: ai.diff!, onTap: (h) => acceptHunk(h)),
                    ),
                    if (ai.rest.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpace.sm),
                        child: Text(ai.rest, maxLines: 6, overflow: TextOverflow.fade, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                      ),
                  ] else
                  TextField(
                    key: const ValueKey('compose-body'),
                    controller: session.body,
                    focusNode: bodyFocus,
                    // While the AI writes, the text it answers stays as it was.
                    readOnly: busy || ai.running,
                    minLines: 12,
                    maxLines: null,
                    keyboardType: TextInputType.multiline,
                    style: text.bodyMedium?.copyWith(height: 1.45),
                    decoration: InputDecoration(hintText: tr('Write your message')),
                  ),
                  if (session.attachments.isNotEmpty || dropping)
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpace.md),
                      child: dropping
                          ? Container(
                              key: const ValueKey('drop-zone'),
                              padding: const EdgeInsets.all(AppSpace.lg),
                              decoration: BoxDecoration(
                                color: scheme.primary.withValues(alpha: .08),
                                borderRadius: BorderRadius.circular(cornerSizes(context).control),
                                border: Border.all(color: scheme.primary),
                              ),
                              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                                Icon(Icons.attach_file, color: scheme.primary),
                                const SizedBox(width: AppSpace.sm),
                                Text(tr('Drop to attach'), style: text.bodyMedium?.copyWith(color: scheme.primary)),
                              ]),
                            )
                          : DraftAttachments(files: session.attachments, onRemove: removeAttachment, enabled: !busy),
                    ),
                ],
              ),
            ),
          ),
          WindowFooter(
            leading: session.problem.isEmpty
                ? null
                : Text(session.problem, key: const ValueKey('compose-problem'), style: text.bodySmall?.copyWith(color: scheme.error)),
            children: [
              Tooltip(
                message: '${tr('Attach')} (Ctrl+Shift+A)',
                child: TextButton.icon(
                  key: const ValueKey('compose-attach'),
                  onPressed: busy || session.attaching ? null : () => unawaited(attach()),
                  icon: session.attaching ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.attach_file, size: 16),
                  label: Text(tr('Attach')),
                ),
              ),
              if (widget.ai != null)
                Tooltip(
                  message: '${tr('AI')} (Ctrl+/)',
                  child: TextButton.icon(
                    key: const ValueKey('compose-ai'),
                    onPressed: busy || ai.diff != null ? null : toggleAiBar,
                    icon: const Icon(Icons.auto_awesome, size: 16),
                    label: Text(tr('AI')),
                  ),
                ),
              // As omamail's: the bottom Discard leaves at once (Esc and Back ask first).
              TextButton(key: const ValueKey('compose-discard'), onPressed: busy ? null : widget.onClose, child: Text(tr('Discard'))),
              if (widget.onSave != null)
                Tooltip(
                  message: '${tr('Save draft')} (Ctrl+S)',
                  child: OutlinedButton.icon(
                    key: const ValueKey('compose-save-draft'),
                    onPressed: busy || session.attaching ? null : save,
                    icon: saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.save_outlined, size: 16),
                    label: Text(tr('Save draft')),
                  ),
                ),
              FilledButton.icon(
                key: const ValueKey('compose-send'),
                onPressed: busy || session.attaching ? null : send,
                icon: sending ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send, size: 18),
                label: Text(tr('Send')),
              ),
            ],
          ),
        ],
      ),
      ),
    );
  }
}
