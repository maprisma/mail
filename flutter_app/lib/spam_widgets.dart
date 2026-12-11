import 'dart:async';

import 'package:flutter/material.dart';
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
    this.onDismiss,
  });

  final SpamVerdict? verdict;
  final bool inSpamMailbox;
  final String senderEmail;
  final VoidCallback? onMoveToSpam;
  final VoidCallback? onNotSpam;
  final VoidCallback? onTrustSender;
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
Future<bool> showLinkWarningDialog(BuildContext context, LinkInspection inspection) async {
  final scheme = Theme.of(context).colorScheme;
  final text = Theme.of(context).textTheme;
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
  return ok == true;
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
