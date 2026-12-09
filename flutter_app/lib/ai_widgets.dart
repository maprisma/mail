import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_ui/voice.dart';

import 'app_look.dart';
import 'theme.dart';

/// Opens Maprisma Settings › AI (where the shared helper and the Ask AI rules are set).
void openAiRules() => Process.start(rulesPageCommand.first, rulesPageCommand.sublist(1), mode: ProcessStartMode.detached).then((_) {}, onError: (_) {});

String aiKindName(AiKind k) => switch (k) {
      AiKind.summary => tr('Summary'),
      AiKind.reply => tr('Reply'),
      AiKind.rewrite => tr('Rewrite'),
      AiKind.tone => tr('My tone'),
      AiKind.ask => tr('Ask AI'),
      AiKind.search => tr('AI search'),
    };

String sizeText(int bytes) => bytes < 1024 ? trf('{0} B', [bytes]) : trf('{0} KB', [(bytes / 1024).toStringAsFixed(1)]);

/// A line with a link to Maprisma Settings › AI.
class RulesLink extends StatelessWidget {
  const RulesLink({super.key, required this.text});
  final String text;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.bodySmall;
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: '$text '),
        TextSpan(
          text: tr('Open Maprisma Settings › AI'),
          style: TextStyle(color: scheme.primary, decoration: TextDecoration.underline),
          recognizer: TapGestureRecognizer()..onTap = openAiRules,
        ),
      ]),
      style: style?.copyWith(color: scheme.onSurfaceVariant),
    );
  }
}

// --- where mail goes, and the approval before the first mail to a helper -------------------

/// "Sends to `destination`. `helper` may pass your question on to other services (for example a
/// cloud model); Maprisma Mail cannot check this." ([sent]: "Sent to …").
class DestinationLine extends StatelessWidget {
  const DestinationLine({super.key, required this.destination, required this.helperName, this.sent = false});
  final String destination, helperName;
  final bool sent;
  @override
  Widget build(BuildContext context) => Text(
        '${sent ? trf('Sent to {0}.', [destination]) : trf('Sends to {0}.', [destination])} ${forwardWarning(helperName)}',
        key: const ValueKey('ai-destination'),
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
      );
}

/// Asks whether mail may go to [helper] (its destination and the forwarding warning); a yes is
/// kept ([MailAi.approve]) until it is taken back in Settings › AI.
Future<bool> approveHelper(BuildContext context, MailAi ai, ReadyHelper helper) async {
  final yes = await showDialog<bool>(
    context: context,
    builder: (context) {
      final text = Theme.of(context).textTheme;
      return AlertDialog(
        key: const ValueKey('ai-approve'),
        title: Text(trf('Send mail to {0}?', [helper.name])),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(trf('Only when you ask, Maprisma Mail sends to {0}: the conversation or your draft, cleaned first (hidden text, quotes and signatures removed; codes, passwords and card numbers masked), and for My tone the pieces you pick.', [helper.destination])),
              const SizedBox(height: AppSpace.sm),
              Text(forwardWarning(helper.name), key: const ValueKey('ai-approve-warning'), style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: AppSpace.sm),
              Text(tr('You can take this back in Settings › AI in Maprisma Mail.'), style: text.bodySmall),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
          FilledButton(key: const ValueKey('ai-approve-yes'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Approve'))),
        ],
      );
    },
  );
  if (yes != true) return false;
  ai.approve(helper);
  return true;
}

/// Runs [send]; when mail would go to a helper that is not approved yet, asks first
/// ([approveHelper]) and after a yes runs [send] once more. A no sends nothing.
Future<T> withApproval<T>(BuildContext context, MailAi ai, Future<T> Function() send) async {
  try {
    return await send();
  } on AiNeedsApproval catch (e) {
    if (!context.mounted || !await approveHelper(context, ai, e.helper)) throw AiUnavailable(tr('Not approved: nothing was sent.'));
    return send();
  }
}

// --- the status-bar pill and the AI log ----------------------------------------------------

/// "1.3 KB → Claude Code": the last AI call; a click shows the log with the exact prompts.
class AiPill extends StatelessWidget {
  const AiPill({super.key, required this.ai});
  final MailAi ai;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final running = ai.running;
    final last = ai.log.firstOrNull;
    if (running == null && last == null) return const SizedBox.shrink();
    final label = running != null
        ? trf('{0} → {1}…', [aiKindName(running.kind), running.helperName.isEmpty ? tr('the AI') : running.helperName])
        : '${sizeText(last!.promptBytes)} → ${last.helperName}';
    return Padding(
      padding: const EdgeInsets.only(right: AppSpace.sm),
      child: ActionChip(
        key: const ValueKey('ai-pill'),
        visualDensity: VisualDensity.compact,
        avatar: running != null
            ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5))
            : Icon(Icons.auto_awesome, size: 14, color: scheme.primary),
        label: Text(label, style: text.bodySmall),
        tooltip: tr('What was sent to the AI'),
        onPressed: () => showDialog<void>(context: context, builder: (_) => AiLogDialog(ai: ai)),
      ),
    );
  }
}

class AiLogDialog extends StatelessWidget {
  const AiLogDialog({super.key, required this.ai});
  final MailAi ai;
  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    String result(String r) => switch (r) {
          'done' => tr('answered'),
          'failed' => tr('failed'),
          'cancelled' => tr('cancelled'),
          _ => tr('running'),
        };
    return AlertDialog(
      key: const ValueKey('ai-log'),
      title: Text(tr('AI log')),
      content: SizedBox(
        width: 680,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr('Exactly what Maprisma Mail sent, this session only (kept in memory; the 24-hour debug log is in Settings).'),
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: AppSpace.sm),
            Expanded(
              child: ai.log.isEmpty
                  ? Center(child: Text(tr('Nothing was sent yet.')))
                  : ListView(
                      children: [
                        for (final e in ai.log)
                          ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            title: Text('${aiKindName(e.kind)} · ${e.destination}', style: text.bodyMedium),
                            subtitle: Text(
                              '${TimeOfDay.fromDateTime(e.time).format(context)} · ${sizeText(e.promptBytes)} · ${result(e.result)}',
                              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                            children: [
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(AppSpace.sm),
                                decoration: BoxDecoration(color: scheme.surfaceContainerLow, borderRadius: BorderRadius.circular(cornerSizes(context).control)),
                                child: SelectableText(e.prompt, style: text.bodySmall?.copyWith(fontFamily: monoFont(context))),
                              ),
                            ],
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
      actions: [FilledButton(onPressed: () => Navigator.pop(context), child: Text(tr('Close')))],
    );
  }
}

// --- the thread summary ------------------------------------------------------------------

/// What the reading column shows for a summary the user asked for.
final class SummaryRequest {
  SummaryRequest(this.threadKey, this.ids);
  final String threadKey;
  final List<String> ids;
  ThreadSummary? result;
  String helperName = '';
  String destination = '';
  String error = '';
  bool settingsLink = false;
  bool running = true;
}

/// The summary card at the top of the reading column: decisions, open questions, questions to
/// me, action items with deadlines; each point's #n jumps to that message.
class SummaryCard extends StatelessWidget {
  const SummaryCard({
    super.key,
    required this.request,
    required this.helperName,
    this.destination,
    required this.onCancel,
    required this.onRetry,
    required this.onClose,
    required this.onCite,
    this.onDraftAction,
    this.draftAllowed = true,
  });
  final SummaryRequest request;
  final String helperName;

  /// Where the thread went (the AI log's entry): shown with the forwarding warning.
  final String? destination;
  final VoidCallback onCancel, onRetry, onClose;
  final ValueChanged<String> onCite;
  final ValueChanged<SummaryPoint>? onDraftAction;
  final bool draftAllowed;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final r = request.result;
    Widget head(String title, {List<Widget> actions = const []}) => Row(
          children: [
            Icon(Icons.auto_awesome, size: 16, color: scheme.primary),
            const SizedBox(width: AppSpace.sm),
            Expanded(child: Text(title, style: text.titleSmall)),
            ...actions,
          ],
        );
    final children = <Widget>[];
    if (request.running) {
      children.add(head(trf('Summarising with {0}…', [helperName]), actions: [
        const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
        const SizedBox(width: AppSpace.sm),
        TextButton(key: const ValueKey('summary-cancel'), onPressed: onCancel, child: Text(tr('Cancel'))),
      ]));
      if (destination != null) children.add(DestinationLine(destination: destination!, helperName: helperName));
    } else if (r == null) {
      children
        ..add(head(tr('No summary'), actions: [
          TextButton(key: const ValueKey('summary-retry'), onPressed: onRetry, child: Text(tr('Try again'))),
          IconButton(tooltip: tr('Close'), onPressed: onClose, icon: const Icon(Icons.close, size: 16)),
        ]))
        ..add(Padding(
          padding: const EdgeInsets.only(top: AppSpace.xs),
          child: request.settingsLink
              ? RulesLink(key: const ValueKey('summary-error'), text: request.error)
              : Text(request.error, key: const ValueKey('summary-error'), style: text.bodySmall?.copyWith(color: scheme.error)),
        ));
    } else {
      children.add(head(tr('Summary'), actions: [
        IconButton(key: const ValueKey('summary-refresh'), tooltip: tr('Summarise again'), onPressed: onRetry, icon: const Icon(Icons.refresh, size: 16)),
        IconButton(key: const ValueKey('summary-close'), tooltip: tr('Close'), onPressed: onClose, icon: const Icon(Icons.close, size: 16)),
      ]));
      if (r.summary.isNotEmpty) {
        children.add(Padding(padding: const EdgeInsets.only(top: AppSpace.xs), child: SelectableText(r.summary, key: const ValueKey('summary-text'), style: text.bodyMedium)));
      }
      void section(String title, List<SummaryPoint> points, {bool tasks = false}) {
        if (points.isEmpty) return;
        children.add(Padding(
          padding: const EdgeInsets.only(top: AppSpace.sm),
          child: Text(title, style: text.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
        ));
        for (final pt in points) {
          children.add(Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: AppSpace.xs,
              runSpacing: 2,
              children: [
                Text(tasks ? '☐ ' : '• ', style: text.bodyMedium),
                Text(pt.text, style: text.bodyMedium),
                if (tasks && pt.owner == 'me') _tag(context, tr('you')),
                if (tasks && pt.owner == 'them') _tag(context, tr('them')),
                if (pt.due.isNotEmpty) _tag(context, pt.due, strong: true),
                for (final n in pt.cite)
                  if (n - 1 < r.ids.length)
                    InkWell(
                      key: ValueKey('cite-$n'),
                      onTap: () => onCite(r.ids[n - 1]),
                      child: Text('#$n', style: text.bodySmall?.copyWith(color: scheme.primary, decoration: TextDecoration.underline)),
                    ),
                if (tasks && pt.owner == 'me' && onDraftAction != null)
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(tr('Create draft'), style: text.labelSmall),
                    tooltip: draftAllowed ? tr('Create draft') : tr('Switched off in Maprisma Settings › AI.'),
                    onPressed: draftAllowed ? () => onDraftAction!(pt) : null,
                  ),
              ],
            ),
          ));
        }
      }

      section(tr('Decisions'), r.decisions);
      section(tr('Questions to you'), r.questionsToMe);
      section(tr('Open questions'), r.openQuestions);
      section(tr('To do'), r.actions, tasks: true);
      children.add(Padding(
        padding: const EdgeInsets.only(top: AppSpace.sm),
        child: Text(trf('By {0}. AI can be wrong: check with the messages.', [helperName]), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
      ));
      if (destination != null) children.add(DestinationLine(destination: destination!, helperName: helperName, sent: true));
    }
    return Container(
      key: const ValueKey('summary-card'),
      margin: const EdgeInsets.only(bottom: AppSpace.md),
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(cornerSizes(context).radius),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );
  }

  Widget _tag(BuildContext context, String label, {bool strong = false}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: strong ? scheme.primary.withValues(alpha: .15) : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(cornerSizes(context).control),
      ),
      child: Text(label, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: strong ? scheme.primary : scheme.onSurfaceVariant)),
    );
  }
}

// --- the composer's AI bar and diff view ----------------------------------------------------

/// The AI part of a message being written, kept on its DraftSession.
final class DraftAi {
  /// The pending change (the user's own text vs the AI's), or null.
  WordDiff? diff;

  /// The body around the user's own text: what follows it (quote, signature) and the spacing
  /// before that.
  String gap = '', rest = '';

  /// The whole body when the diff was made (taking it needs the body unchanged).
  String base = '';
  String proposal = '';
  bool running = false;
  String error = '';
  bool errorSettings = false;
  bool barOpen = false;

  /// The helper the next Write goes to (looked up when the bar opens), for "Sends to …".
  ReadyHelper? next;
  final input = TextEditingController();
  final inputFocus = FocusNode();
  TonePreset? tone;

  void dispose() {
    input.dispose();
    inputFocus.dispose();
  }
}

/// The user's own text of a body and what follows it.
({String own, String gap, String rest}) splitBody(String body) {
  final at = quoteStart(body);
  final head = body.substring(0, at);
  final own = head.trimRight();
  var gap = head.substring(own.length);
  final rest = body.substring(at);
  if (rest.isNotEmpty && gap.length < 2) gap = '\n\n';
  return (own: own, gap: gap, rest: rest);
}

/// The diff of the user's text and the AI's: deletions struck through, insertions marked, the
/// change to decide next outlined. Tab takes it, Backspace keeps the user's, Ctrl+Shift+Enter
/// takes all, Esc keeps the rest as it was.
class DiffView extends StatelessWidget {
  const DiffView({super.key, required this.diff, required this.onTap});
  final WordDiff diff;
  final ValueChanged<Hunk> onTap;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final base = Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.45);
    final marks = markColors(context);
    final current = diff.nextOpen;
    final spans = <InlineSpan>[];
    for (final part in diff.parts) {
      if (part is String) {
        spans.add(TextSpan(text: part));
        continue;
      }
      final h = part as Hunk;
      final focus = identical(h, current);
      final tap = TapGestureRecognizer()..onTap = () => onTap(h);
      if (h.accepted == true) {
        spans.add(TextSpan(text: h.after, style: TextStyle(backgroundColor: marks.running.withValues(alpha: .12))));
      } else if (h.accepted == false) {
        spans.add(TextSpan(text: h.before));
      } else {
        final bg = focus ? scheme.primary.withValues(alpha: .18) : Colors.transparent;
        if (h.before.isNotEmpty) {
          spans.add(TextSpan(
            text: h.before,
            recognizer: tap,
            style: TextStyle(color: scheme.error, decoration: TextDecoration.lineThrough, backgroundColor: bg),
          ));
        }
        if (h.after.isNotEmpty) {
          spans.add(TextSpan(
            text: h.after,
            recognizer: tap,
            style: TextStyle(color: marks.running, decoration: TextDecoration.underline, backgroundColor: bg, fontWeight: focus ? FontWeight.w600 : null),
          ));
        }
      }
    }
    return Container(
      key: const ValueKey('ai-diff'),
      constraints: const BoxConstraints(minHeight: 200),
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.primary.withValues(alpha: .6)),
        borderRadius: BorderRadius.circular(cornerSizes(context).control),
      ),
      child: Text.rich(TextSpan(children: spans), style: base),
    );
  }
}

/// The AI bar of the composer: tone, what to write (or /shorten /polish /translate de /bullets
/// /warmer /firmer), the mic, and Write. Esc closes it.
class AiBar extends StatelessWidget {
  const AiBar({super.key, required this.state, required this.helperName, required this.onRun, required this.onCancel, required this.onClose, required this.onTone, required this.isReply});
  final DraftAi state;
  final String helperName;
  final VoidCallback onRun, onCancel, onClose;
  final ValueChanged<TonePreset> onTone;
  final bool isReply;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final tone = state.tone ?? TonePreset.mine;
    return Container(
      key: const ValueKey('ai-bar'),
      margin: const EdgeInsets.only(bottom: AppSpace.sm),
      padding: const EdgeInsets.all(AppSpace.sm),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(cornerSizes(context).radius),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome, size: 18, color: scheme.primary),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: CallbackShortcuts(
                  bindings: {const SingleActivator(LogicalKeyboardKey.escape): onClose},
                  child: TextField(
                    key: const ValueKey('ai-input'),
                    controller: state.input,
                    focusNode: state.inputFocus,
                    readOnly: state.running,
                    onSubmitted: (_) => onRun(),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: isReply ? tr('What should the reply say? Or /shorten /polish /translate de …') : tr('What should the message say? Or /shorten /polish /translate de …'),
                    ),
                  ),
                ),
              ),
              MicButton(appId: 'com.maprisma.Mail', tr: tr, controller: state.input, focusNode: state.inputFocus, enabled: !state.running),
              const SizedBox(width: AppSpace.xs),
              DropdownButtonHideUnderline(
                child: DropdownButton<TonePreset>(
                  key: const ValueKey('ai-tone'),
                  value: tone,
                  isDense: true,
                  borderRadius: BorderRadius.circular(cornerSizes(context).radius),
                  items: [
                    DropdownMenuItem(value: TonePreset.mine, child: Text(tr('My tone'))),
                    DropdownMenuItem(value: TonePreset.direct, child: Text(tr('Direct'))),
                    DropdownMenuItem(value: TonePreset.warm, child: Text(tr('Warm'))),
                    DropdownMenuItem(value: TonePreset.formal, child: Text(tr('Formal'))),
                  ],
                  onChanged: state.running ? null : (v) => v == null ? null : onTone(v),
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              state.running
                  ? OutlinedButton.icon(
                      key: const ValueKey('ai-cancel'),
                      onPressed: onCancel,
                      icon: const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                      label: Text(tr('Cancel')),
                    )
                  : FilledButton.tonal(key: const ValueKey('ai-run'), onPressed: onRun, child: Text(tr('Write'))),
            ],
          ),
          // Where Write sends to and the forwarding warning, always shown before a send.
          if (state.next != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.xs, left: 26),
              child: DestinationLine(destination: state.next!.destination, helperName: state.next!.name),
            ),
          if (state.running || state.error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.xs, left: 26),
              child: state.error.isNotEmpty
                  ? (state.errorSettings
                      ? RulesLink(key: const ValueKey('ai-error'), text: state.error)
                      : Text(state.error, key: const ValueKey('ai-error'), style: text.bodySmall?.copyWith(color: scheme.error)))
                  : Text(trf('Asking {0}… only this message and the conversation it answers are sent.', [helperName]), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ),
        ],
      ),
    );
  }
}

/// The bar above a pending diff: what the keys do, and the buttons.
class DiffBar extends StatelessWidget {
  const DiffBar({super.key, required this.diff, required this.allowed, required this.onAccept, required this.onKeep, required this.onAcceptAll, required this.onDiscard});
  final WordDiff diff;
  final bool allowed;
  final VoidCallback onAccept, onKeep, onAcceptAll, onDiscard;
  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final open = diff.hunks.where((h) => h.accepted == null).length;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(trf('{0} changes to decide', [open]), key: const ValueKey('diff-open'), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              FilledButton.tonal(key: const ValueKey('diff-accept'), onPressed: allowed ? onAccept : null, child: Text('${tr('Take')}  Tab')),
              OutlinedButton(key: const ValueKey('diff-keep'), onPressed: onKeep, child: Text('${tr('Keep mine')}  ⌫')),
              OutlinedButton(key: const ValueKey('diff-accept-all'), onPressed: allowed ? onAcceptAll : null, child: Text('${tr('Take all')}  Ctrl+Shift+Enter')),
              TextButton(key: const ValueKey('diff-discard'), onPressed: onDiscard, child: Text('${tr('Keep my text')}  Esc')),
            ],
          ),
          if (!allowed)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.xs),
              child: RulesLink(key: const ValueKey('diff-blocked'), text: tr('Writing drafts with AI is switched off in Maprisma Settings › AI.')),
            ),
        ],
      ),
    );
  }
}

// --- my tone: the review before refining with AI ------------------------------------------

/// Shows the masked snippets that would go to the AI once; the user unticks any. Returns the
/// chosen ones, or null.
Future<List<String>?> reviewToneSnippets(BuildContext context, List<String> snippets, {ReadyHelper? helper}) => showDialog<List<String>>(
      context: context,
      builder: (context) {
        final keep = List<bool>.filled(snippets.length, true);
        return StatefulBuilder(
          builder: (context, setState) => AlertDialog(
            key: const ValueKey('tone-review'),
            title: Text(tr('Refine my tone with AI')),
            content: SizedBox(
              width: 620,
              height: 420,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(tr('These pieces of your sent mail go to the AI once, names, addresses and numbers masked. Untick any you would rather not send.'), style: Theme.of(context).textTheme.bodySmall),
                  if (helper != null) ...[const SizedBox(height: AppSpace.xs), DestinationLine(destination: helper.destination, helperName: helper.name)],
                  const SizedBox(height: AppSpace.sm),
                  Expanded(
                    child: ListView(
                      children: [
                        for (var i = 0; i < snippets.length; i++)
                          CheckboxListTile(
                            key: ValueKey('tone-snippet-$i'),
                            dense: true,
                            value: keep[i],
                            onChanged: (v) => setState(() => keep[i] = v ?? false),
                            title: Text(snippets[i], style: Theme.of(context).textTheme.bodySmall),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
              FilledButton(
                key: const ValueKey('tone-send'),
                onPressed: keep.contains(true) ? () => Navigator.pop(context, [for (var i = 0; i < snippets.length; i++) if (keep[i]) snippets[i]]) : null,
                child: Text(tr('Send to the AI')),
              ),
            ],
          ),
        );
      },
    );

/// The AI's or the rules' reason as the user reads it.
({String text, bool settings}) aiErrorText(Object e) {
  if (e is AiUnavailable) return (text: e.message, settings: e.settings);
  if (e is AiNeedsApproval) return (text: tr('Not approved: nothing was sent.'), settings: false);
  if (e is AskError) return (text: e.message == 'cancelled' ? '' : trf('The AI could not answer: {0}', [e.message]), settings: false);
  if (e is RpcError) return (text: trf('Could not read the conversation: {0}', [e.message]), settings: false);
  return (text: '$e', settings: false);
}
