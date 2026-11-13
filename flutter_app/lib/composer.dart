import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'app_look.dart';
import 'labels.dart';

/// The basic composer: From (when there are several accounts), To, Cc, Bcc, Subject and the
/// text. Ctrl+Enter sends (into the outbox: Alt+Z takes it back while it waits); Esc closes an
/// untouched message at once and asks before dropping an edited one.
class Composer extends StatefulWidget {
  const Composer({super.key, required this.mail, required this.draft, required this.onClose, required this.onSent});
  final MailController mail;
  final Draft draft;
  final VoidCallback onClose;
  final VoidCallback onSent;
  @override
  State<Composer> createState() => ComposerState();
}

class ComposerState extends State<Composer> {
  late final to = TextEditingController(text: widget.draft.to);
  late final cc = TextEditingController(text: widget.draft.cc);
  late final bcc = TextEditingController(text: widget.draft.bcc);
  late final subject = TextEditingController(text: widget.draft.subject);
  late final body = TextEditingController(text: widget.draft.body);
  late String account = widget.draft.accountId;
  late bool showCc = widget.draft.cc.isNotEmpty || widget.draft.bcc.isNotEmpty;
  final toFocus = FocusNode(), bodyFocus = FocusNode();
  String problem = '';
  bool sending = false;
  late final String _start;

  String _snapshot() => [to.text, cc.text, bcc.text, subject.text, body.text, account].join('\u0000');

  /// Something was typed since it opened.
  bool get dirty => _snapshot() != _start;

  @override
  void initState() {
    super.initState();
    _start = _snapshot();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // A reply starts in the text, a new message in To.
      if (widget.draft.kind == DraftKind.reply || widget.draft.kind == DraftKind.replyAll) {
        bodyFocus.requestFocus();
        body.selection = const TextSelection.collapsed(offset: 0);
      } else {
        toFocus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    for (final c in [to, cc, bcc, subject, body]) {
      c.dispose();
    }
    toFocus.dispose();
    bodyFocus.dispose();
    super.dispose();
  }

  Draft get current => Draft(
        accountId: account,
        to: to.text,
        cc: cc.text,
        bcc: bcc.text,
        subject: subject.text,
        body: body.text,
        inReplyTo: widget.draft.inReplyTo,
        references: widget.draft.references,
        threadId: widget.draft.threadId,
        kind: widget.draft.kind,
      );

  Future<void> send() async {
    if (sending) return;
    setState(() {
      sending = true;
      problem = '';
    });
    try {
      await widget.mail.send(current);
      if (mounted) widget.onSent();
    } on SendProblem catch (p) {
      if (mounted) setState(() => problem = sendProblemText(p));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  /// Esc / Back: an untouched message closes; an edited one asks first.
  Future<void> close() async {
    if (!dirty) {
      widget.onClose();
      return;
    }
    final drop = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Discard this message?')),
        content: Text(tr('What you wrote is not saved anywhere.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Keep writing'))),
          FilledButton(
            key: const ValueKey('discard-confirm'),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error, foregroundColor: Theme.of(context).colorScheme.onError),
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Discard')),
          ),
        ],
      ),
    );
    if (drop == true && mounted) widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final title = switch (widget.draft.kind) {
      DraftKind.reply => tr('Reply'),
      DraftKind.replyAll => tr('Reply all'),
      DraftKind.forward => tr('Forward'),
      DraftKind.fresh => tr('New message'),
    };
    final accounts = widget.mail.accounts;
    Widget field(String key, String label, TextEditingController c, {FocusNode? focus, TextInputType? type}) => Padding(
          padding: const EdgeInsets.only(bottom: AppSpace.sm),
          child: TextField(
            key: ValueKey(key),
            controller: c,
            focusNode: focus,
            keyboardType: type,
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
                        onChanged: (v) => setState(() => account = v ?? account),
                      ),
                    ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: field('compose-to', tr('To'), to, focus: toFocus, type: TextInputType.emailAddress)),
                      if (!showCc)
                        Padding(
                          padding: const EdgeInsets.only(left: AppSpace.sm, top: AppSpace.xs),
                          child: TextButton(key: const ValueKey('show-cc'), onPressed: () => setState(() => showCc = true), child: Text(tr('Cc, Bcc'))),
                        ),
                    ],
                  ),
                  if (showCc) ...[
                    field('compose-cc', tr('Cc'), cc, type: TextInputType.emailAddress),
                    field('compose-bcc', tr('Bcc'), bcc, type: TextInputType.emailAddress),
                  ],
                  field('compose-subject', tr('Subject'), subject),
                  TextField(
                    key: const ValueKey('compose-body'),
                    controller: body,
                    focusNode: bodyFocus,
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
            leading: problem.isEmpty
                ? null
                : Text(problem, key: const ValueKey('compose-problem'), style: text.bodySmall?.copyWith(color: scheme.error)),
            children: [
              // As omamail's: the bottom Discard leaves at once (Esc and Back ask first).
              TextButton(key: const ValueKey('compose-discard'), onPressed: widget.onClose, child: Text(tr('Discard'))),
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
