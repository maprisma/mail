import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_ui/settings.dart';

import 'app_look.dart';
import 'labels.dart';
import 'theme.dart';

/// Compact accessible badge shown in [MessageRow] for flagged spam or phishing messages.
class SpamBadge extends StatelessWidget {
  const SpamBadge({super.key, required this.level});
  final ThreatLevel level;

  @override
  Widget build(BuildContext context) {
    if (!level.isThreat) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final phishing = level == ThreatLevel.phishing;
    final accent = phishing ? scheme.error : markColors(context).update;
    final label = phishing ? tr('Phishing') : tr('Spam');
    return Semantics(
      label: label,
      child: Container(
        key: ValueKey('spam-badge-${level.name}'),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: .16),
          borderRadius: BorderRadius.circular(cornerSizes(context).small),
          border: Border.all(color: accent.withValues(alpha: .5), width: 1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(phishing ? Icons.gpp_maybe_outlined : Icons.report_outlined, size: 12, color: accent),
            const SizedBox(width: 3),
            Text(
              label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(color: accent, fontWeight: FontWeight.w600, height: 1.1),
            ),
          ],
        ),
      ),
    );
  }
}

/// Prominent banner in [ReaderView] for flagged phishing/spam messages or messages in the Spam mailbox.
class SpamWarningBanner extends StatelessWidget {
  const SpamWarningBanner({
    super.key,
    this.verdict,
    required this.inSpamMailbox,
    required this.senderEmail,
    this.onMoveToSpam,
    this.onNotSpam,
    this.onTrustSender,
    this.onReportPhishing,
    this.onDismiss,
  });

  final SpamVerdict? verdict;
  final bool inSpamMailbox;
  final String senderEmail;
  final VoidCallback? onMoveToSpam;
  final VoidCallback? onNotSpam;
  final VoidCallback? onTrustSender;
  final VoidCallback? onReportPhishing;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final v = verdict;
    final phishing = v?.isPhishing == true;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final accent = phishing ? scheme.error : markColors(context).update;

    final title = phishing
        ? tr('Suspected phishing message')
        : (inSpamMailbox ? tr('This message is in Spam') : tr('Suspected spam message'));
    final subtitle = phishing
        ? tr('Be careful with links, attachments, and requests for passwords or payments.')
        : (inSpamMailbox
            ? tr('Links and pictures may be unsafe. Mark it as not spam if you recognise the sender.')
            : tr('Maprisma Mail flagged this message as likely spam.'));

    final reasons = [
      for (final s in (v?.signals ?? const <SpamSignal>[]).take(3)) spamSignalText(s),
    ];

    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        key: ValueKey(phishing ? 'phishing-banner' : 'spam-banner'),
        padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(cornerSizes(context).control),
        border: Border(left: BorderSide(color: accent, width: 4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(phishing ? Icons.gpp_bad_outlined : Icons.report_outlined, size: 20, color: accent),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: text.titleSmall?.copyWith(color: accent, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(subtitle, style: text.bodySmall),
                  ],
                ),
              ),
              if (onDismiss != null && !inSpamMailbox)
                IconButton(
                  key: const ValueKey('spam-banner-dismiss'),
                  tooltip: tr('Dismiss warning'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: onDismiss,
                  icon: const Icon(Icons.close),
                ),
            ],
          ),
          if (reasons.isNotEmpty) ...[
            const SizedBox(height: AppSpace.xs),
            for (final r in reasons)
              Padding(
                padding: const EdgeInsets.only(left: 28, top: 2),
                child: Text('• $r', style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ),
          ],
          const SizedBox(height: AppSpace.sm),
          Padding(
            padding: const EdgeInsets.only(left: 24),
            child: Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.xs,
              children: [
                if (!inSpamMailbox && onMoveToSpam != null)
                  FilledButton.tonalIcon(
                    key: const ValueKey('banner-move-spam'),
                    style: FilledButton.styleFrom(
                      backgroundColor: accent.withValues(alpha: .18),
                      foregroundColor: accent,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: onMoveToSpam,
                    icon: const Icon(Icons.report_outlined, size: 16),
                    label: Text(tr('Move to Spam')),
                  ),
                if (onNotSpam != null)
                  OutlinedButton.icon(
                    key: const ValueKey('banner-not-spam'),
                    style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                    onPressed: onNotSpam,
                    icon: const Icon(Icons.verified_user_outlined, size: 16),
                    label: Text(inSpamMailbox ? tr('Not spam (Move to Inbox)') : tr('Not spam')),
                  ),
                if (senderEmail.isNotEmpty && onTrustSender != null)
                  TextButton(
                    key: const ValueKey('banner-trust-sender'),
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    onPressed: onTrustSender,
                    child: Text(tr('Trust sender')),
                  ),
                if (onReportPhishing != null)
                  TextButton.icon(
                    key: const ValueKey('banner-report-phishing'),
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    onPressed: onReportPhishing,
                    icon: const Icon(Icons.flag_outlined, size: 16),
                    label: Text(tr('Report phishing…')),
                  ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }
}

/// Confirmation dialog shown before opening a suspicious or phishing link in the browser.
Future<bool> showLinkWarningDialog(
  BuildContext context,
  LinkInspection inspection, {
  VoidCallback? onReportLink,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final text = Theme.of(context).textTheme;
  var reportRequested = false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey('link-warning-dialog'),
      icon: Icon(Icons.gpp_maybe_outlined, color: scheme.error, size: 32),
      title: Text(tr('Suspicious link')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('This link may lead to a phishing or unsafe website. Check the real address before opening it.')),
            const SizedBox(height: AppSpace.md),
            if (inspection.reasons.isNotEmpty || inspection.fromFlaggedMessage) ...[
              for (final code in inspection.reasons)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('• ${linkReasonText(code)}', style: text.bodySmall?.copyWith(color: scheme.error)),
                ),
              if (inspection.fromFlaggedMessage && inspection.reasons.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('• ${tr('This link is inside a message flagged as spam or phishing.')}', style: text.bodySmall?.copyWith(color: scheme.error)),
                ),
              const SizedBox(height: AppSpace.sm),
            ],
            Text(tr('Destination address:'), style: text.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 4),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppSpace.sm),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(cornerSizes(context).control),
              ),
              child: SelectableText(
                inspection.url,
                key: const ValueKey('link-warning-url'),
                style: text.bodySmall?.copyWith(fontFamily: monoFont(context)),
              ),
            ),
          ],
        ),
      ),
      actions: [
        if (onReportLink != null)
          TextButton.icon(
            key: const ValueKey('link-warning-report'),
            onPressed: () {
              reportRequested = true;
              Navigator.pop(context, false);
            },
            icon: const Icon(Icons.flag_outlined, size: 16),
            label: Text(tr('Report link…')),
          ),
        FilledButton(
          key: const ValueKey('link-warning-cancel'),
          onPressed: () => Navigator.pop(context, false),
          child: Text(tr('Cancel')),
        ),
        TextButton(
          key: const ValueKey('link-warning-open'),
          style: TextButton.styleFrom(foregroundColor: scheme.error),
          onPressed: () => Navigator.pop(context, true),
          child: Text(tr('Open anyway')),
        ),
      ],
    ),
  );
  if (reportRequested) onReportLink?.call();
  return ok == true;
}

/// Dialog for reporting phishing links on the web or preparing a privacy-safe report draft.
Future<void> showReportPhishingDialog(
  BuildContext context, {
  required List<ReportableLink> links,
  String? initialUrl,
  required void Function(String url) onOpenUrl,
  required Draft? Function({
    required EmailReportTarget target,
    required bool redactOwnAddress,
    required bool includeHeaders,
    required bool stripLinkQueries,
  }) onBuildDraft,
  required Future<void> Function(Draft draft) onComposeDraft,
  Future<void> Function(String text)? onCopy,
}) =>
    showDialog<void>(
      context: context,
      builder: (_) => _ReportPhishingDialog(
        links: links,
        initialUrl: initialUrl,
        onOpenUrl: onOpenUrl,
        onBuildDraft: onBuildDraft,
        onComposeDraft: onComposeDraft,
        onCopy: onCopy ?? (text) => Clipboard.setData(ClipboardData(text: text)),
      ),
    );

class _ReportPhishingDialog extends StatefulWidget {
  const _ReportPhishingDialog({
    required this.links,
    this.initialUrl,
    required this.onOpenUrl,
    required this.onBuildDraft,
    required this.onComposeDraft,
    required this.onCopy,
  });

  final List<ReportableLink> links;
  final String? initialUrl;
  final void Function(String url) onOpenUrl;
  final Draft? Function({
    required EmailReportTarget target,
    required bool redactOwnAddress,
    required bool includeHeaders,
    required bool stripLinkQueries,
  }) onBuildDraft;
  final Future<void> Function(Draft draft) onComposeDraft;
  final Future<void> Function(String text) onCopy;

  @override
  State<_ReportPhishingDialog> createState() => _ReportPhishingDialogState();
}

class _ReportPhishingDialogState extends State<_ReportPhishingDialog> {
  late int _selectedLinkIndex;
  bool _stripQuery = true;
  EmailReportTarget _target = EmailReportTarget.apwg;
  bool _redactOwnAddress = true;
  bool _includeHeaders = true;
  String _statusText = '';

  @override
  void initState() {
    super.initState();
    _selectedLinkIndex = 0;
    final initial = widget.initialUrl;
    if (initial != null && initial.isNotEmpty) {
      final normInitial = sanitizeReportUrl(initial, stripQuery: false);
      final idx = widget.links.indexWhere((l) => l.originalUrl == initial || (normInitial.isNotEmpty && l.urlFor(stripQuery: false) == normInitial));
      if (idx >= 0) _selectedLinkIndex = idx;
    }
  }

  static String _serviceLabel(WebReportService service) => switch (service) {
        WebReportService.googleSafeBrowsing => 'Google Safe Browsing',
        WebReportService.netcraft => 'Netcraft',
        WebReportService.microsoftSmartScreen => 'Microsoft SmartScreen',
        WebReportService.phishReport => 'Phish.report',
      };

  static String _targetLabel(EmailReportTarget target) => switch (target) {
        EmailReportTarget.apwg => 'APWG (${target.address})',
        EmailReportTarget.netcraft => 'Netcraft (${target.address})',
        EmailReportTarget.verbraucherzentrale => 'Verbraucherzentrale (${target.address})',
      };

  ReportableLink? get _selectedLink =>
      widget.links.isEmpty ? null : widget.links[_selectedLinkIndex.clamp(0, widget.links.length - 1)];

  Future<void> _openWebReport(WebReportService service) async {
    final link = _selectedLink;
    if (link == null) return;
    final urlToReport = link.urlFor(stripQuery: _stripQuery);
    if (urlToReport.isEmpty) return;
    try {
      await widget.onCopy(urlToReport);
    } on Object {
      // Clipboard may be unavailable on headless/Wayland sessions; still open the portal.
    }
    if (!mounted) return;
    widget.onOpenUrl(service.buildReportUrl(urlToReport));
    final name = _serviceLabel(service);
    setState(() {
      _statusText = service.supportsUrlParam
          ? trf('Opened {0} and copied the link to the clipboard.', [name])
          : trf('Opened {0} — paste the copied link into the form.', [name]);
    });
  }

  Future<void> _copySelectedUrl() async {
    final link = _selectedLink;
    if (link == null) return;
    final urlToReport = link.urlFor(stripQuery: _stripQuery);
    if (urlToReport.isEmpty) return;
    try {
      await widget.onCopy(urlToReport);
    } on Object {
      return;
    }
    if (!mounted) return;
    setState(() => _statusText = tr('Link copied to the clipboard.'));
  }

  void _prepareDraft() {
    final draft = widget.onBuildDraft(
      target: _target,
      redactOwnAddress: _redactOwnAddress,
      includeHeaders: _includeHeaders,
      stripLinkQueries: _stripQuery,
    );
    Navigator.pop(context);
    if (draft != null) unawaited(widget.onComposeDraft(draft));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final selected = _selectedLink;
    final previewUrl = selected?.urlFor(stripQuery: _stripQuery) ?? '';

    return AlertDialog(
      key: const ValueKey('report-phishing-dialog'),
      title: Row(
        children: [
          Icon(Icons.flag_outlined, color: scheme.error, size: 22),
          const SizedBox(width: AppSpace.sm),
          Expanded(child: Text(tr('Report spam or phishing'))),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr('Nothing is sent automatically. Choose whether to report a phishing link on the web or open a reviewable report draft.'),
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: AppSpace.md),
              Text(tr('Report a link on the web'), style: text.titleSmall),
              const SizedBox(height: AppSpace.xs),
              if (widget.links.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
                  child: Text(
                    tr('No web links were found in this message.'),
                    style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                )
              else ...[
                if (widget.links.length > 1)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 150),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < widget.links.length; i++)
                            Semantics(
                              inMutuallyExclusiveGroup: true,
                              selected: i == _selectedLinkIndex,
                              button: true,
                              child: InkWell(
                                key: ValueKey('report-link-$i'),
                                onTap: () => setState(() {
                                  _selectedLinkIndex = i;
                                  _statusText = '';
                                }),
                                borderRadius: BorderRadius.circular(cornerSizes(context).small),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs, vertical: 4),
                                  child: Row(
                                    children: [
                                      Icon(
                                        i == _selectedLinkIndex ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                                        size: 18,
                                        color: i == _selectedLinkIndex ? scheme.primary : scheme.onSurfaceVariant,
                                      ),
                                      const SizedBox(width: AppSpace.sm),
                                      Expanded(
                                        child: Text(
                                          widget.links[i].urlFor(stripQuery: _stripQuery),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: text.bodySmall?.copyWith(fontFamily: monoFont(context)),
                                        ),
                                      ),
                                      if (widget.links[i].suspicious) ...[
                                        const SizedBox(width: AppSpace.xs),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                          decoration: BoxDecoration(
                                            color: scheme.error.withValues(alpha: .14),
                                            borderRadius: BorderRadius.circular(cornerSizes(context).small),
                                          ),
                                          child: Text(
                                            tr('Suspicious'),
                                            style: text.labelSmall?.copyWith(color: scheme.error, fontWeight: FontWeight.w600),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: AppSpace.xs),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: AppSpace.xs),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(cornerSizes(context).control),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SelectableText(
                          previewUrl,
                          key: const ValueKey('report-url-preview'),
                          style: text.bodySmall?.copyWith(fontFamily: monoFont(context)),
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('report-copy-url'),
                        tooltip: tr('Copy'),
                        visualDensity: VisualDensity.compact,
                        iconSize: 18,
                        onPressed: () => unawaited(_copySelectedUrl()),
                        icon: const Icon(Icons.copy_outlined),
                      ),
                    ],
                  ),
                ),
                CheckboxListTile(
                  key: const ValueKey('report-strip-query'),
                  value: _stripQuery,
                  onChanged: (v) => setState(() {
                    _stripQuery = v ?? true;
                    _statusText = '';
                  }),
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(tr('Remove URL query parameters (hides tracking tokens)'), style: text.bodySmall),
                ),
                Wrap(
                  spacing: AppSpace.sm,
                  runSpacing: AppSpace.xs,
                  children: [
                    for (final service in WebReportService.values)
                      OutlinedButton.icon(
                        key: ValueKey('report-web-${service.name}'),
                        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: () => unawaited(_openWebReport(service)),
                        icon: const Icon(Icons.open_in_new, size: 15),
                        label: Text(_serviceLabel(service)),
                      ),
                  ],
                ),
                if (_statusText.isNotEmpty) ...[
                  const SizedBox(height: AppSpace.xs),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _statusText,
                      key: const ValueKey('report-web-status'),
                      style: text.bodySmall?.copyWith(color: scheme.primary),
                    ),
                  ),
                ],
              ],
              const Divider(height: AppSpace.lg),
              Text(tr('Forward report by e-mail'), style: text.titleSmall),
              const SizedBox(height: AppSpace.xs),
              Text(
                tr('Opens a draft in the composer so you can review or edit it before sending. Attachments are not included.'),
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: AppSpace.sm),
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.xs,
                children: [
                  for (final target in EmailReportTarget.values)
                    ChoiceChip(
                      key: ValueKey('report-target-${target.name}'),
                      label: Text(_targetLabel(target)),
                      selected: _target == target,
                      onSelected: (_) => setState(() => _target = target),
                    ),
                ],
              ),
              const SizedBox(height: AppSpace.xs),
              CheckboxListTile(
                key: const ValueKey('report-redact-own'),
                value: _redactOwnAddress,
                onChanged: (v) => setState(() => _redactOwnAddress = v ?? true),
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(tr('Redact my e-mail address'), style: text.bodySmall),
              ),
              CheckboxListTile(
                key: const ValueKey('report-include-headers'),
                value: _includeHeaders,
                onChanged: (v) => setState(() => _includeHeaders = v ?? true),
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(tr('Include mail headers (helps investigation)'), style: text.bodySmall),
              ),
              const SizedBox(height: AppSpace.xs),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonalIcon(
                  key: const ValueKey('report-create-draft'),
                  onPressed: _prepareDraft,
                  icon: const Icon(Icons.forward_to_inbox_outlined, size: 18),
                  label: Text(tr('Prepare report draft')),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('report-dialog-close'),
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Close')),
        ),
      ],
    );
  }
}

/// Dialog for managing trusted or blocked email addresses and `@domain` entries.
Future<void> showSenderRulesDialog(BuildContext context, {required bool trusted, required SpamFilterService filter}) =>
    showDialog<void>(
      context: context,
      builder: (_) => _SenderRulesDialog(trusted: trusted, filter: filter),
    );

class _SenderRulesDialog extends StatefulWidget {
  const _SenderRulesDialog({required this.trusted, required this.filter});
  final bool trusted;
  final SpamFilterService filter;

  @override
  State<_SenderRulesDialog> createState() => _SenderRulesDialogState();
}

class _SenderRulesDialogState extends State<_SenderRulesDialog> {
  final _controller = TextEditingController();
  String _errorText = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _add() {
    final raw = _controller.text.trim();
    final norm = normalizeRuleEntry(raw);
    if (norm.isEmpty) {
      setState(() => _errorText = tr('Enter an e-mail address or @domain.com (for example @example.org).'));
      return;
    }
    final existing = widget.trusted ? widget.filter.trustedSenders : widget.filter.blockedSenders;
    if (existing.contains(norm)) {
      _controller.clear();
      setState(() => _errorText = '');
      return;
    }
    final ok = widget.trusted ? widget.filter.addTrustedSender(raw) : widget.filter.addBlockedSender(raw);
    if (!ok) {
      setState(() => _errorText = tr('Enter an e-mail address or @domain.com (for example @example.org).'));
      return;
    }
    _controller.clear();
    setState(() => _errorText = '');
  }

  @override
  Widget build(BuildContext context) {
    final trusted = widget.trusted;
    final filter = widget.filter;
    final entries = trusted ? filter.trustedSenders : filter.blockedSenders;
    return AlertDialog(
      key: ValueKey(trusted ? 'trusted-senders-dialog' : 'blocked-senders-dialog'),
      title: Text(trusted ? tr('Trusted senders and domains') : tr('Blocked senders and domains')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              trusted
                  ? tr('Messages from these addresses or domains are never marked as spam or phishing.')
                  : tr('Messages from these addresses or domains are always treated as spam.'),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: AppSpace.md),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('sender-rule-input'),
                    controller: _controller,
                    decoration: InputDecoration(
                      hintText: tr('alice@example.org or @example.org'),
                      errorText: _errorText.isEmpty ? null : _errorText,
                      isDense: true,
                    ),
                    onSubmitted: (_) => _add(),
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                FilledButton.tonal(
                  key: const ValueKey('sender-rule-add'),
                  onPressed: _add,
                  child: Text(tr('Add')),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.md),
            if (entries.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
                child: Text(
                  trusted ? tr('No trusted senders yet.') : tr('No blocked senders yet.'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < entries.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(entries[i].startsWith('@') ? Icons.domain_outlined : Icons.person_outline, size: 18),
                          title: Text(entries[i]),
                          trailing: IconButton(
                            key: ValueKey('remove-rule-${entries[i]}'),
                            tooltip: tr('Remove'),
                            icon: const Icon(Icons.delete_outline, size: 18),
                            onPressed: () {
                              if (trusted) {
                                filter.removeTrustedSender(entries[i]);
                              } else {
                                filter.removeBlockedSender(entries[i]);
                              }
                              setState(() {});
                            },
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Done'))),
      ],
    );
  }
}

/// Maprisma Mail Settings › Spam and phishing section.
class SpamSettingsSection extends StatefulWidget {
  const SpamSettingsSection({
    super.key,
    required this.mail,
    required this.settings,
    required this.onSetting,
    this.filter,
  });

  final MailController mail;
  final Map<String, dynamic> settings;
  final void Function(String key, Object? value) onSetting;
  final SpamFilterService? filter;

  @override
  State<SpamSettingsSection> createState() => _SpamSettingsSectionState();
}

class _SpamSettingsSectionState extends State<SpamSettingsSection> {
  bool _scanning = false;
  String _scanResult = '';

  @override
  void initState() {
    super.initState();
    widget.filter?.addListener(_changed);
    widget.mail.addListener(_changed);
  }

  @override
  void didUpdateWidget(SpamSettingsSection old) {
    super.didUpdateWidget(old);
    if (old.filter != widget.filter) {
      old.filter?.removeListener(_changed);
      widget.filter?.addListener(_changed);
    }
    if (old.mail != widget.mail) {
      old.mail.removeListener(_changed);
      widget.mail.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.filter?.removeListener(_changed);
    widget.mail.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _scanNow() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _scanResult = '';
    });
    try {
      final res = await widget.mail.scanInboxNow();
      if (!mounted) return;
      final threats = res.spam + res.phishing;
      setState(() {
        _scanResult = threats == 0
            ? trf('Scanned {0} messages: no spam or phishing found.', [res.scanned])
            : trf('Scanned {0} messages: {1} spam, {2} phishing ({3} moved to Spam).', [res.scanned, res.spam, res.phishing, res.moved]);
      });
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _resetLearned(SpamFilterService filter) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Reset learned filter?')),
        content: Text(tr('This clears what the filter learned from “Report spam” and “Not spam” and rescans incoming messages. Your trusted and blocked lists stay.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
          FilledButton(
            key: const ValueKey('spam-reset-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Reset')),
          ),
        ],
      ),
    );
    if (ok == true) {
      filter.resetLearned();
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(tr('Learned spam data was reset.'))));
        setState(() => _scanResult = '');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cfg = SpamConfig.fromSettings(widget.settings);
    final filter = widget.filter;
    final accountsMap = Map<String, Object?>.from(widget.settings['spam_accounts'] as Map? ?? const {});
    final mail = widget.mail;

    return SettingsSection(
      title: tr('Spam and phishing'),
      note: tr('Checks incoming messages locally on this computer (authentication headers, lookalike domains, deceptive links, risky attachments, and your own feedback). Nothing is sent to external services.'),
      children: [
        SettingsToggle(
          key: const ValueKey('settings-spam-enabled'),
          title: tr('Automatic spam and phishing filter'),
          description: tr('Scans incoming messages without marking them read.'),
          value: cfg.enabled,
          onChanged: (v) => widget.onSetting('spam_filter_enabled', v),
        ),
        if (cfg.enabled) ...[
          SettingsChoice<String>(
            key: const ValueKey('settings-spam-sensitivity'),
            title: tr('Filter strength'),
            description: tr('Higher strength catches more junk; lower strength reduces false alarms.'),
            value: cfg.sensitivity.name,
            choices: [
              ('low', tr('Low (fewer false alarms)')),
              ('medium', tr('Medium (balanced)')),
              ('high', tr('High (strict)')),
            ],
            onChanged: (v) => widget.onSetting('spam_sensitivity', v),
          ),
          SettingsChoice<String>(
            key: const ValueKey('settings-spam-action'),
            title: tr('When spam is detected'),
            value: cfg.spamAction.name,
            choices: [
              ('move', tr('Move to Spam automatically')),
              ('warn', tr('Keep in Inbox and show warning')),
            ],
            onChanged: (v) => widget.onSetting('spam_action', v),
          ),
          SettingsChoice<String>(
            key: const ValueKey('settings-phishing-action'),
            title: tr('When phishing is detected'),
            value: cfg.phishingAction.name,
            choices: [
              ('move', tr('Move to Spam automatically')),
              ('warn', tr('Keep in Inbox and show warning')),
            ],
            onChanged: (v) => widget.onSetting('phishing_action', v),
          ),
          SettingsToggle(
            key: const ValueKey('settings-spam-server-headers'),
            title: tr('Trust mail server spam headers'),
            description: tr('Honours SpamAssassin, Rspamd, and provider spam flags added by your mail server.'),
            value: cfg.trustServerHeaders,
            onChanged: (v) => widget.onSetting('spam_trust_server_headers', v),
          ),
          SettingsToggle(
            key: const ValueKey('settings-spam-auto-learn'),
            title: tr('Learn from “Report spam” and “Not spam”'),
            description: filter == null
                ? tr('Adapts a local word model to your mail over time.')
                : (filter.bayesReady
                    ? trf('Active · learned {0} spam and {1} normal messages.', [filter.learnedSpamCount, filter.learnedHamCount])
                    : trf('Learning · {0} spam and {1} normal messages so far (activates at 5 each).', [filter.learnedSpamCount, filter.learnedHamCount])),
            value: cfg.autoLearn,
            onChanged: (v) => widget.onSetting('spam_auto_learn', v),
          ),
          SettingsToggle(
            key: const ValueKey('settings-spam-link-warning'),
            title: tr('Warn before opening suspicious links'),
            description: tr('Shows the real destination address when a link looks deceptive or sits inside a flagged message.'),
            value: cfg.warnSuspiciousLinks,
            onChanged: (v) => widget.onSetting('spam_link_warning', v),
          ),
          for (final a in mail.accounts)
            SettingsToggle(
              key: ValueKey('settings-spam-account-${a.id}'),
              title: trf('Filter incoming mail for {0}', [a.title]),
              value: cfg.accounts[a.id] ?? true,
              onChanged: (v) => widget.onSetting('spam_accounts', {...accountsMap, a.id: v}),
            ),
        ],
        if (filter != null) ...[
          SettingsItem(
            key: const ValueKey('settings-spam-trusted'),
            title: tr('Trusted senders and domains'),
            description: filter.trustedSenders.isEmpty
                ? tr('None yet — trusted senders are never flagged.')
                : trf('{0} entries', [filter.trustedSenders.length]),
            trailing: TextButton(
              key: const ValueKey('settings-spam-trusted-manage'),
              onPressed: () => unawaited(showSenderRulesDialog(context, trusted: true, filter: filter)),
              child: Text(tr('Manage…')),
            ),
          ),
          SettingsItem(
            key: const ValueKey('settings-spam-blocked'),
            title: tr('Blocked senders and domains'),
            description: filter.blockedSenders.isEmpty
                ? tr('None yet — blocked senders are always treated as spam.')
                : trf('{0} entries', [filter.blockedSenders.length]),
            trailing: TextButton(
              key: const ValueKey('settings-spam-blocked-manage'),
              onPressed: () => unawaited(showSenderRulesDialog(context, trusted: false, filter: filter)),
              child: Text(tr('Manage…')),
            ),
          ),
          SettingsItem(
            key: const ValueKey('settings-spam-activity'),
            title: tr('Filter activity'),
            description: _scanResult.isNotEmpty
                ? _scanResult
                : trf('Scanned: {0}  ·  Spam: {1}  ·  Phishing: {2}  ·  Moved: {3}', [
                    filter.stats.scannedTotal,
                    filter.stats.spamCaught,
                    filter.stats.phishingCaught,
                    filter.stats.autoMoved,
                  ]),
            trailing: Wrap(
              spacing: AppSpace.xs,
              children: [
                if (mail.account != null && cfg.enabledFor(mail.account!.id))
                  OutlinedButton(
                    key: const ValueKey('settings-spam-scan-now'),
                    onPressed: (_scanning || mail.scanningSpam) ? null : _scanNow,
                    child: Text((_scanning || mail.scanningSpam) ? tr('Scanning…') : tr('Scan inbox now')),
                  ),
                if (filter.learnedSpamCount > 0 || filter.learnedHamCount > 0)
                  TextButton(
                    key: const ValueKey('settings-spam-reset'),
                    onPressed: () => unawaited(_resetLearned(filter)),
                    child: Text(tr('Reset')),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
