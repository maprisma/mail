import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_ui/voice.dart';

import 'ai_widgets.dart';
import 'app_look.dart';
import 'theme.dart';

/// Docked Ask AI sheet at the bottom of the reading column (or composer):
/// - Scope pill (`Thread` or `Draft`; no Inbox sweep in v1)
/// - Always-visible [DestinationLine] + expandable "See what's sent" preview
/// - Suggested prompt chips (fill input only — never auto-send)
/// - Voice input ([MicButton]), Cancel button, plain-text cited answer (`#n`)
/// - Action chips with fixed localized labels, 1-line reason + citation, `MailRules` gate, and
///   inline Confirm/Cancel for state-changing actions (`archive`, `flags`, `move`, `trash`).
class AskAiSheet extends StatefulWidget {
  const AskAiSheet({
    super.key,
    required this.ai,
    required this.scope,
    required this.accountId,
    required this.threadKey,
    required this.latestId,
    required this.ids,
    required this.ownAddress,
    required this.openView,
    required this.onClose,
    required this.onCite,
    required this.onAction,
    this.draftText,
    this.knownFolders = const [],
  });

  final MailAi ai;
  final AskScope scope;
  final String accountId;
  final String threadKey;
  final String latestId;
  final List<String> ids;
  final String ownAddress;
  final OpenView openView;
  final VoidCallback onClose;
  final ValueChanged<String> onCite;
  final Future<void> Function(AskAction action) onAction;
  final String Function()? draftText;
  final List<String> knownFolders;

  @override
  State<AskAiSheet> createState() => _AskAiSheetState();
}

class _AskAiSheetState extends State<AskAiSheet> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  ReadyHelper? _next;
  AskAnswer? _answer;
  AskAction? _confirming;
  String _error = '';
  bool _settingsLink = false;
  bool _running = false;
  bool _acting = false;
  bool _showSent = false;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshHelper());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void didUpdateWidget(covariant AskAiSheet old) {
    super.didUpdateWidget(old);
    if (old.accountId != widget.accountId ||
        old.threadKey != widget.threadKey ||
        old.latestId != widget.latestId ||
        old.scope != widget.scope) {
      if (_running && widget.ai.running?.kind == AiKind.ask) widget.ai.cancel();
      _gen++;
      _answer = null;
      _confirming = null;
      _error = '';
      _settingsLink = false;
      _running = false;
      _acting = false;
      _showSent = false;
      if (old.accountId != widget.accountId) unawaited(_refreshHelper());
    }
  }

  @override
  void dispose() {
    if (_running && widget.ai.running?.kind == AiKind.ask) widget.ai.cancel();
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _closeSheet() {
    if (_running && widget.ai.running?.kind == AiKind.ask) widget.ai.cancel();
    widget.onClose();
  }

  Future<void> _refreshHelper() async {
    final h = await widget.ai.nextHelper(widget.accountId);
    if (mounted) setState(() => _next = h);
  }

  List<String> _suggestions() => widget.scope == AskScope.draft
      ? [
          tr('Check clarity and tone'),
          tr('Anything missing?'),
          tr('Make it shorter'),
        ]
      : [
          tr('What do they need from me?'),
          tr('Dates and deadlines'),
          tr('Draft a short reply'),
          tr('Check for anything odd'),
        ];

  Future<void> _ask() async {
    final q = _input.text.trim();
    if (q.isEmpty || _running) return;
    final gen = ++_gen;
    setState(() {
      _running = true;
      _error = '';
      _settingsLink = false;
      _confirming = null;
    });
    try {
      final res = await withApproval(
        context,
        widget.ai,
        () => widget.ai.askThread(
          accountId: widget.accountId,
          threadKey: widget.threadKey,
          latestId: widget.latestId,
          ids: widget.ids,
          open: widget.openView,
          ownAddress: widget.ownAddress,
          question: q,
          scope: widget.scope,
          draftText: widget.draftText?.call() ?? '',
          knownFolders: widget.knownFolders,
        ),
      );
      if (!mounted || gen != _gen) return;
      setState(() {
        _answer = res;
        _running = false;
      });
    } on Object catch (e) {
      if (!mounted || gen != _gen) return;
      final why = aiErrorText(e);
      setState(() {
        _running = false;
        _error = why.text.isEmpty ? tr('Cancelled.') : why.text;
        _settingsLink = why.settings;
      });
    }
  }

  Future<void> _runAction(AskAction action) async {
    if (_acting) return;
    setState(() {
      _acting = true;
      _confirming = null;
      _error = '';
      _settingsLink = false;
    });
    try {
      await widget.onAction(action);
      if (!mounted) return;
      setState(() {
        _acting = false;
        final cur = _answer;
        if (cur != null) {
          _answer = AskAnswer(
            scope: cur.scope,
            question: cur.question,
            answer: cur.answer,
            cite: cur.cite,
            actions: [for (final a in cur.actions) if (a.proposalId != action.proposalId) a],
            ids: cur.ids,
            helperName: cur.helperName,
            destination: cur.destination,
            promptPreview: cur.promptPreview,
          );
        }
      });
    } on Object catch (e) {
      if (!mounted) return;
      final why = aiErrorText(e);
      setState(() {
        _acting = false;
        _error = why.text;
        _settingsLink = why.settings;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final scopeLabel = widget.scope == AskScope.draft ? tr('Draft') : tr('Thread');
    final sentScopeNote = widget.scope == AskScope.draft
        ? tr('Sends your draft text (cleaned and masked) and your question.')
        : trf('Sends up to {0} messages of this conversation (cleaned and masked) and your question.', [
            MailAi.promptIds(widget.ids).length,
          ]);
    final ans = _answer;
    final next = _next;

    return Container(
      key: const ValueKey('ask-sheet'),
      constraints: const BoxConstraints(maxHeight: 380),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(AppSpace.md, AppSpace.sm, AppSpace.md, AppSpace.sm),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.auto_awesome, size: 16, color: scheme.primary),
                const SizedBox(width: AppSpace.xs),
                Text(tr('Ask AI'), style: text.titleSmall),
                const SizedBox(width: AppSpace.sm),
                Container(
                  key: const ValueKey('ask-scope'),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(cornerSizes(context).control),
                  ),
                  child: Text(scopeLabel, style: text.labelSmall),
                ),
                const Spacer(),
                TextButton(
                  key: const ValueKey('ask-preview-toggle'),
                  onPressed: () => setState(() => _showSent = !_showSent),
                  child: Text(_showSent ? tr('Hide what is sent') : tr('See what is sent')),
                ),
                IconButton(
                  key: const ValueKey('ask-close'),
                  tooltip: '${tr('Close')} (Esc)',
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  onPressed: _closeSheet,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            if (_running)
              const Padding(
                padding: EdgeInsets.only(bottom: AppSpace.xs),
                child: LinearProgressIndicator(minHeight: 2),
              ),
            if (next != null)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpace.xs),
                child: DestinationLine(destination: next.destination, helperName: next.name),
              ),
            if (_showSent)
              Container(
                key: const ValueKey('ask-sent-preview'),
                margin: const EdgeInsets.only(bottom: AppSpace.xs),
                padding: const EdgeInsets.all(AppSpace.sm),
                decoration: BoxDecoration(
                  color: scheme.surface,
                  borderRadius: BorderRadius.circular(cornerSizes(context).control),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: SelectableText(
                  ans != null && ans.promptPreview.isNotEmpty ? ans.promptPreview : sentScopeNote,
                  maxLines: 6,
                  style: text.bodySmall?.copyWith(fontFamily: monoFont(context)),
                ),
              ),
            Wrap(
              spacing: AppSpace.xs,
              runSpacing: AppSpace.xs,
              children: [
                for (final s in _suggestions())
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(s, style: text.bodySmall),
                    onPressed: _running
                        ? null
                        : () {
                            _input.text = s;
                            _input.selection = TextSelection.collapsed(offset: s.length);
                            _focus.requestFocus();
                          },
                  ),
              ],
            ),
            const SizedBox(height: AppSpace.xs),
            Row(
              children: [
                Expanded(
                  child: CallbackShortcuts(
                    bindings: {const SingleActivator(LogicalKeyboardKey.escape): _closeSheet},
                    child: TextField(
                      key: const ValueKey('ask-input'),
                      controller: _input,
                      focusNode: _focus,
                      enabled: !_running,
                      textInputAction: TextInputAction.send,
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: widget.scope == AskScope.draft
                            ? tr('Ask about this draft…')
                            : tr('Ask about this conversation…'),
                      ),
                      onSubmitted: (_) => unawaited(_ask()),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpace.xs),
                MicButton(
                  key: const ValueKey('ask-mic'),
                  appId: 'com.maprisma.Mail',
                  tr: tr,
                  controller: _input,
                  focusNode: _focus,
                  enabled: !_running,
                ),
                const SizedBox(width: AppSpace.xs),
                if (_running)
                  OutlinedButton(
                    key: const ValueKey('ask-cancel'),
                    onPressed: widget.ai.cancel,
                    child: Text(tr('Cancel')),
                  )
                else
                  FilledButton(
                    key: const ValueKey('ask-send'),
                    onPressed: () => unawaited(_ask()),
                    child: Text(tr('Ask')),
                  ),
              ],
            ),
            if (_error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: AppSpace.xs),
                child: _settingsLink
                    ? RulesLink(key: const ValueKey('ask-error'), text: _error)
                    : Text(_error, key: const ValueKey('ask-error'), style: text.bodySmall?.copyWith(color: scheme.error)),
              ),
            if (ans != null) ...[
              const SizedBox(height: AppSpace.sm),
              Container(
                key: const ValueKey('ask-answer'),
                padding: const EdgeInsets.all(AppSpace.sm),
                decoration: BoxDecoration(
                  color: scheme.surface,
                  borderRadius: BorderRadius.circular(cornerSizes(context).control),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (ans.answer.isNotEmpty)
                      SelectableText(ans.answer, key: const ValueKey('ask-answer-text'), style: text.bodyMedium),
                    if (ans.cite.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpace.xs),
                        child: Wrap(
                          spacing: AppSpace.sm,
                          children: [
                            for (final n in ans.cite)
                              if (n - 1 < ans.ids.length)
                                InkWell(
                                  key: ValueKey('ask-cite-$n'),
                                  onTap: () => widget.onCite(ans.ids[n - 1]),
                                  child: Text(
                                    '#$n',
                                    style: text.bodySmall?.copyWith(
                                      color: scheme.primary,
                                      decoration: TextDecoration.underline,
                                    ),
                                  ),
                                ),
                          ],
                        ),
                      ),
                    if (ans.actions.isNotEmpty) ...[
                      const SizedBox(height: AppSpace.sm),
                      Wrap(
                        spacing: AppSpace.xs,
                        runSpacing: AppSpace.xs,
                        children: [
                          for (final a in ans.actions) _actionChip(context, a, ans.ids),
                        ],
                      ),
                      if (ans.actions.any((a) => !a.allowed))
                        Padding(
                          padding: const EdgeInsets.only(top: AppSpace.xs),
                          child: RulesLink(
                            key: const ValueKey('ask-rules-blocked'),
                            text: tr('Some suggested actions are switched off in Maprisma Settings › AI.'),
                          ),
                        ),
                    ],
                    if (_confirming != null) _confirmBar(context, _confirming!),
                    const SizedBox(height: AppSpace.xs),
                    DestinationLine(destination: ans.destination, helperName: ans.helperName, sent: true),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _actionChip(BuildContext context, AskAction a, List<String> ids) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final citeText = a.cite.isEmpty ? '' : ' ${a.cite.map((n) => '#$n').join(' ')}';
    final detail = a.reason.isEmpty ? citeText : ' · ${a.reason}$citeText';
    final chipKey = a.folder.isEmpty ? 'ask-action-${a.kind.name}' : 'ask-action-${a.kind.name}-${a.folder}';
    final needsConfirm = a.kind != AskActionKind.draft || widget.scope == AskScope.draft;
    return ActionChip(
      key: ValueKey(chipKey),
      visualDensity: VisualDensity.compact,
      avatar: Icon(_actionIcon(a.kind), size: 16, color: a.allowed ? scheme.primary : scheme.onSurfaceVariant),
      label: Text('${a.label}$detail', style: text.bodySmall),
      tooltip: a.allowed ? a.label : tr('Switched off in Maprisma Settings › AI.'),
      onPressed: !a.allowed || _acting
          ? null
          : () {
              if (!needsConfirm) {
                unawaited(_runAction(a));
              } else {
                setState(() => _confirming = a);
              }
            },
    );
  }

  Widget _confirmBar(BuildContext context, AskAction a) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Container(
      key: const ValueKey('ask-confirm-bar'),
      margin: const EdgeInsets.only(top: AppSpace.sm),
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: AppSpace.xs),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(cornerSizes(context).control),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              a.reason.isEmpty ? trf('Run "{0}"?', [a.label]) : trf('Run "{0}" ({1})?', [a.label, a.reason]),
              style: text.bodySmall,
            ),
          ),
          TextButton(
            key: const ValueKey('ask-confirm-cancel'),
            onPressed: _acting ? null : () => setState(() => _confirming = null),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            key: const ValueKey('ask-confirm'),
            onPressed: _acting ? null : () => unawaited(_runAction(a)),
            child: Text(tr('Confirm')),
          ),
        ],
      ),
    );
  }

  static IconData _actionIcon(AskActionKind kind) => switch (kind) {
        AskActionKind.draft => Icons.edit_outlined,
        AskActionKind.archive => Icons.archive_outlined,
        AskActionKind.markUnread => Icons.mark_email_unread_outlined,
        AskActionKind.markRead => Icons.mark_email_read_outlined,
        AskActionKind.star => Icons.star_border,
        AskActionKind.unstar => Icons.star,
        AskActionKind.move => Icons.drive_file_move_outlined,
        AskActionKind.trash => Icons.delete_outline,
      };
}

/// Slim bar below the header showing editable AI-translated search filter chips.
class SearchFilterBar extends StatelessWidget {
  const SearchFilterBar({
    super.key,
    required this.filters,
    required this.unsupported,
    required this.helperName,
    required this.destination,
    required this.onChanged,
    required this.onClear,
    this.running = false,
    this.error = '',
    this.settingsLink = false,
    this.onCancel,
  });

  final SearchFilters? filters;
  final List<String> unsupported;
  final String helperName;
  final String destination;
  final ValueChanged<SearchFilters> onChanged;
  final VoidCallback onClear;
  final bool running;
  final String error;
  final bool settingsLink;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final f = filters;
    return Container(
      key: const ValueKey('search-ai-bar'),
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.xs),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (running) ...[
            Row(
              children: [
                const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: AppSpace.sm),
                Expanded(child: Text(tr('Building search filters with AI…'), style: text.bodySmall)),
                if (onCancel != null)
                  TextButton(key: const ValueKey('search-ai-cancel'), onPressed: onCancel, child: Text(tr('Cancel'))),
              ],
            ),
            if (destination.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '${tr('Search text only — no mail was sent.')} ${trf('Sends to {0}.', [destination])} ${forwardWarning(helperName)}',
                  style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
          ] else if (error.isNotEmpty)
            Row(
              children: [
                Expanded(
                  child: settingsLink
                      ? RulesLink(key: const ValueKey('search-ai-error'), text: error)
                      : Text(error, key: const ValueKey('search-ai-error'), style: text.bodySmall?.copyWith(color: scheme.error)),
                ),
                IconButton(
                  tooltip: tr('Close'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: onClear,
                  icon: const Icon(Icons.close),
                ),
              ],
            )
          else if (f != null) ...[
            Wrap(
              spacing: AppSpace.xs,
              runSpacing: AppSpace.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(Icons.auto_awesome, size: 14, color: scheme.primary),
                if (f.from.isNotEmpty)
                  InputChip(
                    key: const ValueKey('filter-from'),
                    visualDensity: VisualDensity.compact,
                    label: Text(trf('From: {0}', [f.from]), style: text.bodySmall),
                    onDeleted: () => onChanged(f.copyWith(from: '')),
                  ),
                if (f.to.isNotEmpty)
                  InputChip(
                    key: const ValueKey('filter-to'),
                    visualDensity: VisualDensity.compact,
                    label: Text(trf('To: {0}', [f.to]), style: text.bodySmall),
                    onDeleted: () => onChanged(f.copyWith(to: '')),
                  ),
                if (f.after.isNotEmpty)
                  InputChip(
                    key: const ValueKey('filter-after'),
                    visualDensity: VisualDensity.compact,
                    label: Text(trf('After: {0}', [f.after]), style: text.bodySmall),
                    onDeleted: () => onChanged(f.copyWith(after: '')),
                  ),
                if (f.before.isNotEmpty)
                  InputChip(
                    key: const ValueKey('filter-before'),
                    visualDensity: VisualDensity.compact,
                    label: Text(trf('Before: {0}', [f.before]), style: text.bodySmall),
                    onDeleted: () => onChanged(f.copyWith(before: '')),
                  ),
                if (f.hasAttachment)
                  InputChip(
                    key: const ValueKey('filter-attachment'),
                    visualDensity: VisualDensity.compact,
                    label: Text(tr('Has attachment'), style: text.bodySmall),
                    onDeleted: () => onChanged(f.copyWith(hasAttachment: false)),
                  ),
                if (f.unread)
                  InputChip(
                    key: const ValueKey('filter-unread'),
                    visualDensity: VisualDensity.compact,
                    label: Text(tr('Unread'), style: text.bodySmall),
                    onDeleted: () => onChanged(f.copyWith(unread: false)),
                  ),
                if (f.starred)
                  InputChip(
                    key: const ValueKey('filter-starred'),
                    visualDensity: VisualDensity.compact,
                    label: Text(tr('Starred'), style: text.bodySmall),
                    onDeleted: () => onChanged(f.copyWith(starred: false)),
                  ),
                for (final w in f.words)
                  InputChip(
                    key: ValueKey('filter-word-$w'),
                    visualDensity: VisualDensity.compact,
                    label: Text(w, style: text.bodySmall),
                    onDeleted: () => onChanged(f.copyWith(words: [for (final x in f.words) if (x != w) x])),
                  ),
                for (final u in unsupported)
                  Chip(
                    key: ValueKey('filter-unsupported-$u'),
                    visualDensity: VisualDensity.compact,
                    label: Text(trf('{0} (not supported here)', [u]), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ),
                TextButton(
                  key: const ValueKey('search-ai-clear'),
                  onPressed: onClear,
                  child: Text(tr('Clear')),
                ),
              ],
            ),
            if (destination.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '${tr('Search text only — no mail was sent.')} ${trf('Sent to {0}.', [destination])} ${forwardWarning(helperName)}',
                  style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
