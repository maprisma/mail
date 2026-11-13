import 'package:flutter/material.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'app_look.dart';
import 'labels.dart';
import 'theme.dart';

/// The message list: sender and time, subject, a line of the text; unread in bold with a dot,
/// the cursor's row on the selection colour, checked rows with a tick. Loading, empty and error
/// states say what is going on (never a blank area).
class MessageList extends StatefulWidget {
  const MessageList({super.key, required this.mail, required this.onOpen, required this.onRetry});
  final MailController mail;
  final ValueChanged<int> onOpen;
  final VoidCallback onRetry;

  static const rowHeight = 76.0;

  @override
  State<MessageList> createState() => MessageListState();
}

class MessageListState extends State<MessageList> {
  final scroll = ScrollController();
  int _shownCursor = -1;

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  /// Keeps the cursor's row in view (j/k).
  void _follow() {
    final cursor = widget.mail.cursor;
    if (cursor == _shownCursor || !scroll.hasClients) return;
    _shownCursor = cursor;
    final top = cursor * MessageList.rowHeight;
    final view = scroll.position.viewportDimension;
    final offset = scroll.offset;
    if (top < offset) {
      scroll.jumpTo(top);
    } else if (top + MessageList.rowHeight > offset + view) {
      scroll.jumpTo((top + MessageList.rowHeight - view).clamp(0, scroll.position.maxScrollExtent));
    }
  }

  @override
  Widget build(BuildContext context) {
    final mail = widget.mail;
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    WidgetsBinding.instance.addPostFrameCallback((_) => _follow());
    final title = mail.query.isNotEmpty ? trf('Search: {0}', [mail.query]) : mailboxName(mail.mailbox);
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.md, AppSpace.sm),
      child: Row(
        children: [
          Expanded(child: Text(title, key: const ValueKey('list-title'), style: text.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (mail.loading)
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
          else if (mail.checked.isNotEmpty)
            Text(trf('{0} selected', [mail.checked.length]), style: text.bodySmall?.copyWith(color: scheme.primary))
          else if (mail.messages.isNotEmpty)
            Text('${mail.messages.length}${mail.nextPageToken.isNotEmpty ? '+' : ''}', style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()])),
        ],
      ),
    );
    Widget body;
    if (mail.listError.isNotEmpty && mail.messages.isEmpty) {
      body = EmptyState(icon: Icons.cloud_off_outlined, title: tr('Could not load the messages'), line: errorText(mail.listError), action: TextButton(onPressed: widget.onRetry, child: Text(tr('Try again'))));
    } else if (mail.messages.isEmpty && mail.loading) {
      body = const SizedBox.shrink();
    } else if (mail.messages.isEmpty) {
      body = EmptyState(
        icon: mailboxIcon(mail.mailbox),
        title: mail.query.isNotEmpty ? tr('Nothing found') : tr('No messages'),
        line: mail.query.isNotEmpty ? tr('Try other words.') : tr('This mailbox is empty.'),
      );
    } else {
      final more = mail.nextPageToken.isNotEmpty;
      body = ListView.builder(
        key: const ValueKey('message-list'),
        controller: scroll,
        itemExtent: MessageList.rowHeight,
        itemCount: mail.messages.length + (more ? 1 : 0),
        itemBuilder: (context, i) {
          if (i == mail.messages.length) {
            return Center(
              child: mail.loadingMore
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : TextButton(onPressed: mail.loadMore, child: Text(tr('Load more'))),
            );
          }
          final m = mail.messages[i];
          return MessageRow(
            key: ValueKey('row-${m.id}'),
            summary: m,
            cursor: i == mail.cursor,
            open: mail.reader?.id == m.id,
            checked: mail.checked.contains(m.id),
            checking: mail.checked.isNotEmpty,
            sent: mail.mailbox == 'sent' || mail.mailbox == 'drafts',
            onTap: () => widget.onOpen(i),
            onCheck: () => mail.toggleCheck(m.id),
            onStar: () {
              mail.setCursor(i);
              mail.act(m.starred ? MailOperation.unstar : MailOperation.star, ids: [m.id]);
            },
          );
        },
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [header, Expanded(child: body)]);
  }
}

class MessageRow extends StatelessWidget {
  const MessageRow({
    super.key,
    required this.summary,
    required this.cursor,
    required this.open,
    required this.checked,
    required this.checking,
    required this.onTap,
    required this.onCheck,
    required this.onStar,
    this.sent = false,
  });
  final Summary summary;
  final bool cursor, open, checked, checking, sent;
  final VoidCallback onTap, onCheck, onStar;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final unread = summary.unread;
    final who = sent ? (summary.to.isEmpty ? '' : trf('To: {0}', [summary.to.map((p) => p.label).join(', ')])) : summary.from.label;
    final background = cursor ? scheme.secondaryContainer : (checked ? scheme.primary.withValues(alpha: .10) : Colors.transparent);
    final strong = text.bodyMedium?.copyWith(fontWeight: unread ? FontWeight.w700 : FontWeight.w500);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: 2),
      child: Material(
        color: background,
        borderRadius: BorderRadius.circular(cornerSizes(context).control),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          canRequestFocus: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(AppSpace.sm, AppSpace.sm, AppSpace.sm, AppSpace.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 20,
                  child: checking
                      ? Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: SizedBox(height: 18, width: 18, child: Checkbox(value: checked, onChanged: (_) => onCheck(), visualDensity: VisualDensity.compact, materialTapTargetSize: MaterialTapTargetSize.shrinkWrap)),
                        )
                      : Padding(
                          padding: const EdgeInsets.only(top: 6, left: 4),
                          child: unread
                              ? Semantics(label: tr('Unread'), child: Container(width: 8, height: 8, decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle)))
                              : const SizedBox.shrink(),
                        ),
                ),
                const SizedBox(width: AppSpace.xs),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(child: Text(who, style: strong, maxLines: 1, overflow: TextOverflow.ellipsis)),
                          const SizedBox(width: AppSpace.sm),
                          Text(summary.time, style: text.bodySmall?.copyWith(color: unread ? scheme.primary : scheme.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()])),
                        ],
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: Text(summary.subject.isEmpty ? tr('(no subject)') : summary.subject,
                                style: text.bodyMedium?.copyWith(fontWeight: unread ? FontWeight.w600 : FontWeight.w400), maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                          InkResponse(
                            onTap: onStar,
                            canRequestFocus: false,
                            radius: 14,
                            child: Tooltip(
                              message: summary.starred ? tr('Unstar') : tr('Star'),
                              child: Icon(summary.starred ? Icons.star : Icons.star_border, size: 16, color: summary.starred ? (markColors(context).fresh) : scheme.onSurfaceVariant.withValues(alpha: .6)),
                            ),
                          ),
                        ],
                      ),
                      Text(summary.snippet, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A centred message, a muted line under it and an optional action.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.line, this.action, this.extra});
  final IconData icon;
  final String title;
  final String? line;
  final Widget? action;
  final Widget? extra;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: scheme.onSurfaceVariant.withValues(alpha: .7)),
            const SizedBox(height: AppSpace.md),
            Text(title, style: text.titleMedium, textAlign: TextAlign.center),
            if (line != null) ...[
              const SizedBox(height: AppSpace.xs),
              Text(line!, style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant), textAlign: TextAlign.center),
            ],
            if (action != null) ...[const SizedBox(height: AppSpace.md), action!],
            if (extra != null) ...[const SizedBox(height: AppSpace.lg), extra!],
          ],
        ),
      ),
    );
  }
}
