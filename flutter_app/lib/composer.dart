import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'app_look.dart';
import 'labels.dart';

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
        showCc = draft.cc.isNotEmpty || draft.bcc.isNotEmpty {
    _start = _snapshot();
  }

  /// What it started from (its identity and reply headers).
  final Draft draft;
  final TextEditingController to, cc, bcc, subject, body;
  String account;
  bool showCc;

  /// Counts as edited without a change (a message Alt+Z brought back, a failed send).
  bool edited;
  String problem = '';
  bool sending = false;

  /// The send under way, if any.
  Future<bool>? inFlight;
  late final String _start;
  bool _disposed = false;

  String _snapshot() => [to.text, cc.text, bcc.text, subject.text, body.text, account].join('\u0000');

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
        kind: draft.kind,
        localId: draft.localId,
      );

  void changed() {
    if (!_disposed) notifyListeners();
  }

  /// Sends what is written now; the fields cannot change while it goes (they are read-only).
  /// True when it is in the outbox.
  Future<bool> send(MailController mail) {
    final running = inFlight;
    if (running != null) return running;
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

  @override
  void dispose() {
    _disposed = true;
    for (final c in [to, cc, bcc, subject, body]) {
      c.dispose();
    }
    super.dispose();
  }
}

/// "Discard this message?": true when the user drops it.
Future<bool> askDiscard(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Discard this message?')),
        content: Text(tr('What you wrote is not saved anywhere.')),
        actions: [
          TextButton(key: const ValueKey('discard-keep'), onPressed: () => Navigator.pop(context, false), child: Text(tr('Keep writing'))),
          FilledButton(
            key: const ValueKey('discard-confirm'),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error, foregroundColor: Theme.of(context).colorScheme.onError),
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Discard')),
          ),
        ],
      ),
    ) ==
    true;

/// The basic composer: From (when there are several accounts), To, Cc, Bcc, Subject and the
/// text of a [DraftSession]. Ctrl+Enter sends (into the outbox: Alt+Z takes it back while it
/// waits); Esc closes an untouched message at once and asks before dropping an edited one.
/// While it is being sent the fields are read-only, so nothing typed then is lost.
class Composer extends StatefulWidget {
  const Composer({super.key, required this.mail, required this.session, required this.onClose, required this.onSend});
  final MailController mail;
  final DraftSession session;
  final VoidCallback onClose;
  final VoidCallback onSend;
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
    super.dispose();
  }

  void send() {
    if (!session.sending) widget.onSend();
  }

  /// Esc / Back: an untouched message closes; an edited one asks first; none while it is sent.
  Future<void> close() async {
    if (session.sending) return;
    if (!dirty) {
      widget.onClose();
      return;
    }
    if (await askDiscard(context) && mounted) widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final title = switch (session.draft.kind) {
      DraftKind.reply => tr('Reply'),
      DraftKind.replyAll => tr('Reply all'),
      DraftKind.forward => tr('Forward'),
      DraftKind.fresh => tr('New message'),
    };
    final accounts = widget.mail.accounts;
    final sending = session.sending;
    final account = session.account;
    Widget field(String key, String label, TextEditingController c, {FocusNode? focus, TextInputType? type}) => Padding(
          padding: const EdgeInsets.only(bottom: AppSpace.sm),
          child: TextField(
            key: ValueKey(key),
            controller: c,
            focusNode: focus,
            keyboardType: type,
            readOnly: sending,
            decoration: InputDecoration(labelText: label),
          ),
        );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, control: true): send,
        const SingleActivator(LogicalKeyboardKey.numpadEnter, control: true): send,
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WindowHeader(
            title: title,
            subtitle: tr('Ctrl+Enter sends · Alt+Z takes it back while it waits'),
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
                        onChanged: sending
                            ? null
                            : (v) {
                                session.account = v ?? session.account;
                                session.changed();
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
                  TextField(
                    key: const ValueKey('compose-body'),
                    controller: session.body,
                    focusNode: bodyFocus,
                    readOnly: sending,
                    minLines: 12,
                    maxLines: null,
                    keyboardType: TextInputType.multiline,
                    style: text.bodyMedium?.copyWith(height: 1.45),
                    decoration: InputDecoration(hintText: tr('Write your message')),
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
              // As omamail's: the bottom Discard leaves at once (Esc and Back ask first).
              TextButton(key: const ValueKey('compose-discard'), onPressed: sending ? null : widget.onClose, child: Text(tr('Discard'))),
              FilledButton.icon(
                key: const ValueKey('compose-send'),
                onPressed: sending ? null : send,
                icon: sending ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send, size: 18),
                label: Text(tr('Send')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
