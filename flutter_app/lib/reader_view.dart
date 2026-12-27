import 'package:flutter/material.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'app_look.dart';
import 'attachments.dart';
import 'document_view.dart';
import 'labels.dart';
import 'message_list.dart' show EmptyState;
import 'spam_widgets.dart';
import 'theme.dart';

/// The reader (omamail's DESIGN.md "Reader"): subject and state, sender, recipients and time,
/// notices (blocked pictures), the conversation rail, the body in the chosen mode (Reading,
/// Original, Plain: named, the window's choice), and the message's actions at the bottom edge.
class ReaderView extends StatelessWidget {
  const ReaderView({
    super.key,
    required this.mail,
    required this.reader,
    required this.mode,
    required this.onMode,
    required this.onLink,
    this.onLinkTap,
    required this.onReply,
    required this.onBack,
    this.scroll,
    this.showBack = false,
    this.onSummarize,
    this.onAsk,
    this.onReportPhishing,
    this.onUnsubscribe,
    this.onEditDraft,
    this.onDeleteDraft,
    this.onDeletePermanently,
    this.aiPanel,
    this.askSheet,
    this.attachmentApps = const {},
    this.onSaveAttachmentApp,
    this.discoverApps,
  });

  /// Shift+S (null: no AI).
  final VoidCallback? onSummarize;

  /// Ctrl+J (null: no AI).
  final VoidCallback? onAsk;

  /// Opens the external spam & phishing reporting dialog.
  final VoidCallback? onReportPhishing;

  /// Unsubscribes from the mailing list of the open message.
  final VoidCallback? onUnsubscribe;

  /// Opens a saved draft in the composer for editing.
  final VoidCallback? onEditDraft;

  /// Deletes the open saved draft from the server.
  final VoidCallback? onDeleteDraft;

  /// Permanently deletes the open message from Trash after confirmation.
  final VoidCallback? onDeletePermanently;

  /// The summary card, shown above the message.
  final Widget? aiPanel;

  /// The docked Ask AI sheet at the bottom of the reading column.
  final Widget? askSheet;
  final MailController mail;
  final ReaderState reader;
  final ReaderMode mode;
  final ValueChanged<ReaderMode> onMode;
  final void Function(String url) onLink;
  final void Function(String url, String anchorText)? onLinkTap;
  final void Function(DraftKind kind) onReply;
  final VoidCallback onBack;
  final ScrollController? scroll;
  final bool showBack;
  final Map<String, AttachmentApp> attachmentApps;
  final void Function(String typeKey, AttachmentApp? app)? onSaveAttachmentApp;
  final Future<List<AttachmentApp>> Function()? discoverApps;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    if (reader.error.isNotEmpty) {
      return EmptyState(
        icon: Icons.error_outline,
        title: tr('Could not open this message'),
        line: errorText(reader.error),
        action: TextButton(onPressed: () => mail.open(reader.id, true), child: Text(tr('Try again'))),
      );
    }
    final s = reader.summary ?? mail.messages.where((m) => m.id == reader.id).firstOrNull;
    if (reader.loading && s == null) return const Center(child: CircularProgressIndicator());
    final doc = reader.document(mode);
    // A message without HTML (or nothing drawable) falls back to its text; the choice stays.
    final fellBack = mode != ReaderMode.plain && doc == null && !reader.loading;
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.md, AppSpace.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showBack)
                Padding(
                  padding: const EdgeInsets.only(right: AppSpace.sm),
                  child: IconButton(
                    key: const ValueKey('reader-back'),
                    tooltip: '${tr('Back to the list')} (u)',
                    onPressed: onBack,
                    icon: const Icon(Icons.arrow_back),
                  ),
                ),
              Expanded(
                child: SelectableText(
                  s?.subject.isNotEmpty == true ? s!.subject : tr('(no subject)'),
                  key: const ValueKey('reader-subject'),
                  style: text.titleLarge,
                ),
              ),
              if (s != null && s.starred)
                Padding(
                  padding: const EdgeInsets.only(left: AppSpace.sm, top: AppSpace.xs),
                  child: Icon(Icons.star, size: 18, color: markColors(context).fresh),
                ),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
          if (s != null) _People(summary: s),
          const SizedBox(height: AppSpace.sm),
          Row(
            children: [
              SegmentedButton<ReaderMode>(
                key: const ValueKey('reader-mode'),
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                segments: [
                  ButtonSegment(value: ReaderMode.reading, label: Text(tr('Reading'))),
                  ButtonSegment(value: ReaderMode.original, label: Text(tr('Original'))),
                  ButtonSegment(value: ReaderMode.plain, label: Text(tr('Plain'))),
                ],
                selected: {mode},
                onSelectionChanged: (v) => onMode(v.first),
              ),
              const Spacer(),
              if (reader.loading) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            ],
          ),
        ],
      ),
    );
    final verdict = mail.spamVerdict(reader.id);
    final inSpam = mail.mailbox == 'spam';
    final showSpamBanner = (verdict != null && verdict.isThreat) || inSpam;
    final notices = <Widget>[
      if (showSpamBanner)
        SpamWarningBanner(
          verdict: verdict,
          inSpamMailbox: inSpam,
          senderEmail: s?.from.email ?? '',
          onMoveToSpam: !inSpam && mail.canDo(MailOperation.spam) ? () => mail.act(MailOperation.spam, ids: [reader.id]) : null,
          onNotSpam: (inSpam && mail.canMarkNotSpam) || (!inSpam && verdict != null && verdict.isThreat)
              ? () => mail.markNotSpam(ids: [reader.id])
              : null,
          onTrustSender: (s != null && !s.isSent && s.from.email.isNotEmpty && mail.spamFilter != null && !matchesSenderRules(s.from.email, mail.spamFilter!.trustedSenders))
              ? () => mail.trustSender(s.from.email, messageId: reader.id)
              : null,
          onReportPhishing: onReportPhishing,
          onDismiss: !inSpam && verdict != null && mail.spamFilter != null
              ? () => mail.spamFilter!.dismissWarning(mail.activeId, reader.id)
              : null,
        ),
      if (reader.blockedImages > 0 && !reader.imagesLoaded && mode != ReaderMode.plain)
        _Notice(
          key: const ValueKey('images-notice'),
          icon: Icons.image_not_supported_outlined,
          text: reader.blockedImages == 1
              ? tr('A picture from the internet is blocked: loading it tells the sender you opened the message.')
              : trf('{0} pictures from the internet are blocked: loading them tells the sender you opened the message.', [reader.blockedImages]),
          action: reader.imagesLoading
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : TextButton(key: const ValueKey('load-images'), onPressed: mail.loadImages, child: Text(tr('Load pictures'))),
        ),
      if (fellBack && reader.hasHtml) _Notice(icon: Icons.info_outline, text: tr('This message cannot be drawn this way; it is shown as text.')),
      if (onUnsubscribe != null &&
          !inSpam &&
          !(s?.isSent == true || s?.isDraft == true) &&
          (reader.unsubscribe.isNotEmpty || (mail.unsubscribeInfo(reader.id)?.isNotEmpty ?? false)))
        _Notice(
          key: const ValueKey('unsubscribe-notice'),
          icon: Icons.unsubscribe_outlined,
          text: tr('This message is from a mailing list.'),
          action: TextButton(key: const ValueKey('reader-unsubscribe'), onPressed: onUnsubscribe, child: Text(tr('Unsubscribe…'))),
        ),
    ];
    final rail = reader.showsRail ? _Rail(mail: mail, reader: reader) : null;
    final body = reader.loading && reader.view.isEmpty
        ? const Padding(
            padding: EdgeInsets.all(AppSpace.xl),
            child: Center(child: CircularProgressIndicator()),
          )
        : doc != null
        ? DocumentView(key: ValueKey('doc-${reader.id}-${mode.name}-${reader.imagesLoaded}'), root: doc, onLink: onLink, onLinkTap: onLinkTap)
        : SelectableText(
            reader.plainText.isEmpty ? (s?.snippet ?? '') : reader.plainText,
            key: const ValueKey('plain-body'),
            style: text.bodyMedium?.copyWith(height: 1.45, fontFamily: mode == ReaderMode.plain ? monoFont(context) : null),
          );
    final attachments = reader.attachments;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        head,
        Divider(height: 1, color: scheme.outlineVariant),
        Expanded(
          child: SingleChildScrollView(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.lg, AppSpace.lg),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                // Reading mode: a measure of about 70 characters, centred in a wide pane.
                constraints: BoxConstraints(maxWidth: mode == ReaderMode.reading ? 720 : double.infinity),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final n in notices)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpace.md),
                        child: n,
                      ),
                    ?rail,
                    ?aiPanel,
                    body,
                    if (attachments.isNotEmpty) ...[
                      const SizedBox(height: AppSpace.md),
                      ReaderAttachments(
                        mail: mail,
                        reader: reader,
                        attachmentApps: attachmentApps,
                        onSaveAttachmentApp: onSaveAttachmentApp,
                        discoverApps: discoverApps,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        Divider(height: 1, color: scheme.outlineVariant),
        _Actions(mail: mail, summary: s, onReply: onReply, onEditDraft: onEditDraft, onDeleteDraft: onDeleteDraft, onDeletePermanently: onDeletePermanently, onSummarize: onSummarize, onAsk: onAsk),
        ?askSheet,
      ],
    );
  }
}

class _People extends StatelessWidget {
  const _People({required this.summary});
  final Summary summary;
  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final to = [...summary.to, ...summary.cc].map((p) => p.label).where((l) => l.isNotEmpty).join(', ');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CircleAvatar(
          radius: 16,
          backgroundColor: scheme.primary.withValues(alpha: .18),
          child: Text(
            summary.from.label.isEmpty ? '?' : summary.from.label.characters.first.toUpperCase(),
            style: text.labelLarge?.copyWith(color: scheme.primary),
          ),
        ),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: summary.from.name.isEmpty ? summary.from.email : summary.from.name,
                      style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    if (summary.from.name.isNotEmpty) TextSpan(text: '  <${summary.from.email}>', style: muted),
                  ],
                ),
              ),
              if (to.isNotEmpty) Text(trf('To: {0}', [to]), style: muted, maxLines: 2, overflow: TextOverflow.ellipsis),
            ],
          ),
        ),
        const SizedBox(width: AppSpace.sm),
        Text(summary.fullTime, style: muted?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
      ],
    );
  }
}

/// The conversation: its stops, newest at the top; n and p walk them.
class _Rail extends StatelessWidget {
  const _Rail({required this.mail, required this.reader});
  final MailController mail;
  final ReaderState reader;
  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.md),
      child: Column(
        key: const ValueKey('conversation-rail'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(trf('Conversation · {0} messages', [reader.stops.length]), style: text.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
          const SizedBox(height: AppSpace.xs),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.xs,
            children: [
              for (final stop in reader.stops)
                ChoiceChip(
                  key: ValueKey('stop-${stop['id']}'),
                  showCheckmark: false,
                  selected: stop['id'] == reader.id,
                  avatar: (mail.messages.where((m) => m.id == stop['id']).firstOrNull?.unread ?? (stop['unread'] == true && stop['id'] != reader.id))
                      ? Icon(Icons.circle, size: 8, color: scheme.primary)
                      : null,
                  label: Text([asText(stop['sender']), asText(stop['time'])].where((t) => t.isNotEmpty).join(' · ').ifEmpty(tr('Message'))),
                  onSelected: (_) => mail.open(asText(stop['id']), true),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

class _Notice extends StatelessWidget {
  const _Notice({super.key, required this.icon, required this.text, this.action});
  final IconData icon;
  final String text;
  final Widget? action;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(cornerSizes(context).control),
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.primary),
          const SizedBox(width: AppSpace.sm),
          Expanded(child: Text(text, style: Theme.of(context).textTheme.bodySmall)),
          if (action != null) ...[const SizedBox(width: AppSpace.sm), action!],
        ],
      ),
    );
  }
}

class _Actions extends StatelessWidget {
  const _Actions({required this.mail, required this.summary, required this.onReply, this.onEditDraft, this.onDeleteDraft, this.onDeletePermanently, this.onSummarize, this.onAsk});
  final MailController mail;
  final Summary? summary;
  final void Function(DraftKind kind) onReply;
  final VoidCallback? onEditDraft;
  final VoidCallback? onDeleteDraft;
  final VoidCallback? onDeletePermanently;
  final VoidCallback? onSummarize;
  final VoidCallback? onAsk;
  @override
  Widget build(BuildContext context) {
    Widget icon(String key, IconData icon, String tip, VoidCallback? onTap) =>
        IconButton(key: ValueKey(key), tooltip: tip, onPressed: onTap, icon: Icon(icon, size: 20));
    final s = summary;
    final isDraft = mail.mailbox == 'drafts' || ((mail.mailbox != 'trash' || mail.query.isNotEmpty) && s?.isDraft == true);
    return LayoutBuilder(
      builder: (context, box) {
        // Narrow panes: the answers as icons too, so the row stays one row.
        final narrow = box.maxWidth < 720;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
          child: Wrap(
            spacing: AppSpace.xs,
            runSpacing: AppSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (isDraft && onEditDraft != null) ...[
                if (narrow)
                  IconButton.filledTonal(
                    key: const ValueKey('edit-draft'),
                    tooltip: tr('Edit draft'),
                    onPressed: onEditDraft,
                    icon: const Icon(Icons.edit_outlined, size: 20),
                  )
                else
                  FilledButton.tonalIcon(
                    key: const ValueKey('edit-draft'),
                    onPressed: onEditDraft,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: Text(tr('Edit draft')),
                  ),
                if (onDeleteDraft != null)
                  icon('delete-draft', Icons.delete_outline, tr('Delete draft'), onDeleteDraft),
              ] else ...[
                if (narrow) ...[
                  IconButton.filledTonal(
                    key: const ValueKey('reply'),
                    tooltip: '${tr('Reply')} (r)',
                    onPressed: () => onReply(DraftKind.reply),
                    icon: const Icon(Icons.reply, size: 20),
                  ),
                  icon('reply-all', Icons.reply_all, '${tr('Reply all')} (a)', () => onReply(DraftKind.replyAll)),
                  icon('forward', Icons.forward, '${tr('Forward')} (f)', () => onReply(DraftKind.forward)),
                ] else ...[
                  FilledButton.tonalIcon(
                    key: const ValueKey('reply'),
                    onPressed: () => onReply(DraftKind.reply),
                    icon: const Icon(Icons.reply, size: 18),
                    label: Text('${tr('Reply')}  r'),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('reply-all'),
                    onPressed: () => onReply(DraftKind.replyAll),
                    icon: const Icon(Icons.reply_all, size: 18),
                    label: Text('${tr('Reply all')}  a'),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('forward'),
                    onPressed: () => onReply(DraftKind.forward),
                    icon: const Icon(Icons.forward, size: 18),
                    label: Text('${tr('Forward')}  f'),
                  ),
                ],
                const SizedBox(width: AppSpace.sm),
                if (mail.canDo(MailOperation.archive)) icon('archive', Icons.archive_outlined, '${tr('Archive')} (e)', () => mail.act(MailOperation.archive)),
                if (mail.canDo(MailOperation.trash)) icon('trash', Icons.delete_outline, '${tr('Move to the trash')} (d)', () => mail.act(MailOperation.trash)),
                if (mail.canDeletePermanently && onDeletePermanently != null)
                  icon('reader-delete-forever', Icons.delete_forever_outlined, '${tr('Delete permanently')} (d)', onDeletePermanently),
                if (mail.canDo(MailOperation.spam)) icon('spam', Icons.report_outlined, tr('Report spam'), () => mail.act(MailOperation.spam)),
                if (mail.canMarkNotSpam) icon('not-spam', Icons.verified_user_outlined, tr('Not spam'), () => mail.markNotSpam()),
                if (mail.canDo(MailOperation.star))
                  icon('star', s?.starred == true ? Icons.star : Icons.star_border, '${s?.starred == true ? tr('Unstar') : tr('Star')} (s)', mail.toggleStar),
                icon('unread', Icons.mark_email_unread_outlined, '${tr('Mark unread')} (Shift+U)', () => mail.act(MailOperation.unread)),
                if (onSummarize != null) icon('summarize', Icons.auto_awesome_outlined, '${tr('Summarise with AI')} (Shift+S)', onSummarize),
                if (onAsk != null)
                  TextButton.icon(
                    key: const ValueKey('reader-ask'),
                    onPressed: onAsk,
                    icon: const Icon(Icons.auto_awesome, size: 16),
                    label: Text('${tr('Ask AI')}  Ctrl+J'),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }
}
