import 'dart:math';

import 'package:flutter/material.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'app_look.dart';
import 'labels.dart';
import 'message_list.dart';
import 'theme.dart';

/// The mailboxes and accounts, in Maprisma Settings' sidebar style (a rounded panel of entries,
/// the open one on a light pill with accent text). [rail]: the medium width's icon rail (the
/// names come back as tooltips).
class MailSidebar extends StatelessWidget {
  const MailSidebar({
    super.key,
    required this.mail,
    required this.onMailbox,
    required this.onAccount,
    required this.onAddAccount,
    required this.onSettings,
    this.rail = false,
  });
  final MailController mail;
  final ValueChanged<String> onMailbox, onAccount;
  final VoidCallback onAddAccount, onSettings;
  final bool rail;

  static const width = 232.0, railWidth = 56.0;

  /// What a drop of messages on [mailbox] does: Archive, Trash and Spam move them there, Starred
  /// stars them; other mailboxes take no drop (there is no "back to the inbox" in omamail's
  /// actions).
  static MailOperation? dropAction(String mailbox) => switch (mailbox) {
        'archive' => MailOperation.archive,
        'trash' => MailOperation.trash,
        'spam' => MailOperation.spam,
        'starred' => MailOperation.star,
        _ => null,
      };

  /// [mailbox]'s entry as a drop target for messages dragged from the list (only in the view they
  /// were dragged from, and only where the account can do it here).
  Widget _drop(String mailbox, Widget Function(bool over) entry) {
    final op = dropAction(mailbox);
    if (op == null) return entry(false);
    // Only the dragged messages still in the list: one archived or trashed meanwhile (a key during
    // the drag) is not sent again.
    List<String> present(MailDrag d) {
      final listed = {for (final m in mail.messages) m.id};
      return [for (final id in d.ids) if (listed.contains(id)) id];
    }

    return DragTarget<MailDrag>(
      onWillAcceptWithDetails: (d) => d.data.view == mail.view && present(d.data).isNotEmpty && mail.canDo(op) && mailbox != mail.mailbox,
      onAcceptWithDetails: (d) {
        final ids = present(d.data);
        if (d.data.view == mail.view && ids.isNotEmpty) mail.act(op, ids: ids);
      },
      builder: (context, candidates, _) => entry(candidates.isNotEmpty),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = cornerSizes(context);
    final pill = min(radius.radius, 16.0);
    final boxes = mail.mailboxes;
    final unread = mail.unread[mail.activeId] ?? 0;
    return Container(
      key: const ValueKey('sidebar'),
      width: rail ? railWidth : width,
      margin: const EdgeInsets.fromLTRB(AppSpace.sm, AppSpace.sm, 0, AppSpace.sm),
      padding: EdgeInsets.all(rail ? AppSpace.xs : AppSpace.sm),
      decoration: BoxDecoration(color: scheme.surfaceContainer, borderRadius: BorderRadius.circular(radius.control)),
      child: FocusTraversalGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ListView(
                children: [
                  for (var i = 0; i < boxes.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpace.xs),
                      child: _drop(
                        boxes[i],
                        (over) => SidebarEntry(
                          key: ValueKey('mailbox-${boxes[i]}'),
                          icon: mailboxIcon(boxes[i], on: boxes[i] == mail.mailbox),
                          label: mailboxName(boxes[i]),
                          badge: boxes[i] == 'inbox' && unread > 0 ? '$unread' : null,
                          shortcut: i < 9 ? 'Ctrl+${i + 1}' : null,
                          on: boxes[i] == mail.mailbox && mail.query.isEmpty,
                          drop: over,
                          radius: pill,
                          rail: rail,
                          onTap: () => onMailbox(boxes[i]),
                        ),
                      ),
                    ),
                  if (mail.accounts.length > 1 || rail) ...[
                    Divider(height: AppSpace.lg, color: scheme.outlineVariant.withValues(alpha: .6)),
                    if (!rail)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(AppSpace.md, AppSpace.xs, AppSpace.sm, AppSpace.xs),
                        child: Text(tr('Accounts'), style: Theme.of(context).textTheme.titleSmall?.copyWith(color: scheme.onSurfaceVariant)),
                      ),
                    for (var i = 0; i < mail.accounts.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpace.xs),
                        child: SidebarEntry(
                          key: ValueKey('account-${mail.accounts[i].id}'),
                          icon: mail.accounts[i].provider == 'jmap' ? Icons.cloud_outlined : Icons.alternate_email,
                          label: mail.accounts[i].title,
                          badge: (mail.unread[mail.accounts[i].id] ?? 0) > 0 ? '${mail.unread[mail.accounts[i].id]}' : null,
                          shortcut: i < 10 ? 'Alt+${(i + 1) % 10}' : null,
                          warning: mail.checkErrors.containsKey(mail.accounts[i].id),
                          on: mail.accounts[i].id == mail.activeId,
                          radius: pill,
                          rail: rail,
                          onTap: () => onAccount(mail.accounts[i].id),
                        ),
                      ),
                  ],
                ],
              ),
            ),
            Divider(height: AppSpace.sm + 1, color: scheme.outlineVariant.withValues(alpha: .6)),
            SidebarEntry(key: const ValueKey('add-account'), icon: Icons.person_add_alt, label: tr('Add an account'), on: false, radius: pill, rail: rail, onTap: onAddAccount),
            const SizedBox(height: AppSpace.xs),
            SidebarEntry(key: const ValueKey('nav-settings'), icon: Icons.settings_outlined, label: tr('Settings'), shortcut: 'Ctrl+,', on: false, radius: pill, rail: rail, onTap: onSettings),
          ],
        ),
      ),
    );
  }
}

class SidebarEntry extends StatelessWidget {
  const SidebarEntry({
    super.key,
    required this.icon,
    required this.label,
    required this.on,
    required this.radius,
    required this.onTap,
    this.badge,
    this.shortcut,
    this.rail = false,
    this.warning = false,
    this.drop = false,
  });

  /// Messages are dragged over the entry and may be dropped on it.
  final bool drop;
  final IconData icon;
  final String label;
  final String? badge, shortcut;
  final bool on, rail, warning;
  final double radius;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = on ? scheme.primary : scheme.onSurface;
    final text = Theme.of(context).textTheme;
    final count = badge == null
        ? null
        : Text(badge!, style: text.labelSmall?.copyWith(color: on ? scheme.primary : scheme.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()], fontWeight: FontWeight.w600));
    final entry = Material(
      color: drop ? scheme.primary.withValues(alpha: .22) : (on ? scheme.onSurface.withValues(alpha: .12) : Colors.transparent),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius), side: drop ? BorderSide(color: scheme.primary, width: 1.5) : BorderSide.none),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        canRequestFocus: false,
        hoverColor: scheme.onSurface.withValues(alpha: .08),
        child: SizedBox(
          height: 32,
          child: rail
              ? Stack(
                  alignment: Alignment.center,
                  children: [
                    Icon(icon, size: 18, color: color),
                    if (badge != null) Positioned(right: 2, top: 2, child: _Dot(color: scheme.primary)),
                    if (warning) Positioned(right: 2, bottom: 2, child: _Dot(color: scheme.error)),
                  ],
                )
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
                  child: Row(
                    children: [
                      Icon(icon, size: 16, color: color),
                      const SizedBox(width: AppSpace.sm),
                      Expanded(
                        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: color, fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
                      ),
                      if (warning) ...[Icon(Icons.error_outline, size: 14, color: scheme.error), const SizedBox(width: AppSpace.xs)],
                      ?count,
                    ],
                  ),
                ),
        ),
      ),
    );
    final tip = [label, ?badge, ?shortcut].join(' · ');
    return Semantics(selected: on, button: true, label: label, child: Tooltip(message: tip, waitDuration: const Duration(milliseconds: 600), child: entry));
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color});
  final Color color;
  @override
  Widget build(BuildContext context) => Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle));
}

/// The compact width's mailbox tabs above the list.
class MailboxTabs extends StatelessWidget {
  const MailboxTabs({super.key, required this.mail, required this.onMailbox});
  final MailController mail;
  final ValueChanged<String> onMailbox;

  @override
  Widget build(BuildContext context) {
    final boxes = mail.mailboxes;
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: AppSpace.xs),
        children: [
          for (final b in boxes)
            Padding(
              padding: const EdgeInsets.only(right: AppSpace.xs),
              child: ChoiceChip(
                key: ValueKey('tab-$b'),
                avatar: Icon(mailboxIcon(b, on: b == mail.mailbox), size: 16),
                label: Text(b == 'inbox' && (mail.unread[mail.activeId] ?? 0) > 0 ? '${mailboxName(b)} ${mail.unread[mail.activeId]}' : mailboxName(b)),
                selected: b == mail.mailbox,
                showCheckmark: false,
                onSelected: (_) => onMailbox(b),
              ),
            ),
        ],
      ),
    );
  }
}
