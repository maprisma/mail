import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'app_look.dart';
import 'labels.dart';
import 'spam_widgets.dart';
import 'theme.dart';

/// Messages dragged from the list onto a mailbox in the sidebar: their ids, taken when the drag
/// starts (the checked rows when the dragged row is checked), and the view they belong to (a drop
/// after a switch of account, mailbox or search is refused).
class MailDrag {
  const MailDrag(this.ids, this.view);
  final List<String> ids;
  final int view;
}

/// The message list: sender and time, subject, a line of the text; unread in bold with a dot,
/// the cursor's row on the selection colour, checked rows with a tick. Loading, empty and error
/// states say what is going on (never a blank area).
class MessageList extends StatefulWidget {
  const MessageList({super.key, required this.mail, required this.onOpen, required this.onRetry, this.onMenu, this.onMove, this.onDeletePermanently, this.onGrouping});
  final MailController mail;
  final ValueChanged<int> onOpen;
  final VoidCallback onRetry;

  /// Right-click, the ⋮ of the bulk bar, the Menu key: the actions for [id]'s row (the
  /// selection when that row is checked; null: the selection) at a global [position].
  final void Function(String? id, Offset position)? onMenu;

  /// The bulk bar's Move: the folder picker for [ids].
  final void Function(List<String> ids)? onMove;

  /// Permanent delete from Trash (row hover button or bulk bar): asks confirmation and deletes [ids].
  final void Function(List<String> ids)? onDeletePermanently;

  /// Changes the list grouping mode (none, sender, subject).
  final ValueChanged<MessageGrouping>? onGrouping;

  static const rowHeight = 76.0;

  @override
  State<MessageList> createState() => MessageListState();
}

class MessageListState extends State<MessageList> {
  final scroll = ScrollController();
  final _listKey = GlobalKey();
  int _shownCursor = -1;
  final Set<String> _collapsedGroups = {};

  /// Ctrl held: every row shows its tick box (omamail's ctrlHeld), so a Ctrl+click aims at one.
  bool ctrlHeld = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_keys);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_keys);
    scroll.dispose();
    super.dispose();
  }

  bool _keys(KeyEvent event) {
    final held = HardwareKeyboard.instance.isControlPressed;
    if (held != ctrlHeld && mounted) setState(() => ctrlHeld = held);
    return false;
  }

  /// Where a menu for [id]'s row opens from the keyboard (Menu key, Shift+F10): below its
  /// sender line, in global coordinates; null when the row is not on screen.
  Offset? rowAnchor(String id) {
    final i = widget.mail.messages.indexWhere((m) => m.id == id);
    final box = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (i < 0 || box == null || !scroll.hasClients) return null;
    final y = i * MessageList.rowHeight - scroll.offset + MessageList.rowHeight / 2;
    if (y < 0 || y > box.size.height) return null;
    return box.localToGlobal(Offset(AppSpace.xl, y));
  }

  /// A row's archive / trash / star / middle-click: the selection when the row is checked, that
  /// row alone when not.
  void _rowAct(int i, MailOperation op) {
    final mail = widget.mail;
    final id = mail.messages[i].id;
    final ids = mail.rowTargets(id);
    if (!ids.contains(mail.reader?.id)) mail.setCursor(i);
    final run = op == MailOperation.star ? mail.starFor(ids) : op;
    if (!mail.canDo(run)) return;
    mail.act(run, ids: ids);
  }

  void _rowDeletePermanently(int i) {
    final mail = widget.mail;
    if (!mail.canDeletePermanently || widget.onDeletePermanently == null) return;
    final id = mail.messages[i].id;
    final ids = mail.rowTargets(id);
    if (!ids.contains(mail.reader?.id)) mail.setCursor(i);
    widget.onDeletePermanently!(ids);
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
    final header = mail.checked.isNotEmpty ? _bulkBar(context) : Padding(
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.md, AppSpace.sm),
      child: Row(
        children: [
          Expanded(child: Text(title, key: const ValueKey('list-title'), style: text.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (mail.loading)
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
          else if (mail.messages.isNotEmpty)
            Text('${mail.messages.length}${mail.nextPageToken.isNotEmpty ? '+' : ''}', style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()])),
          if (mail.messages.isNotEmpty) ...[
            const SizedBox(width: AppSpace.xs),
            IconButton(
              key: const ValueKey('list-select-all'),
              tooltip: '${tr('Select every message loaded, or none')} (Ctrl+A)',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 28, height: 28),
              iconSize: 18,
              onPressed: mail.checkAll,
              icon: Icon(Icons.select_all, size: 18, color: scheme.onSurfaceVariant),
            ),
          ],
          if (widget.onGrouping != null) ...[
            const SizedBox(width: AppSpace.xs),
            PopupMenuButton<MessageGrouping>(
              key: const ValueKey('list-grouping'),
              tooltip: tr('Group messages'),
              padding: EdgeInsets.zero,
              iconSize: 18,
              initialValue: mail.grouping,
              icon: Icon(
                Icons.layers_outlined,
                size: 18,
                color: mail.grouping == MessageGrouping.none ? scheme.onSurfaceVariant : scheme.primary,
              ),
              onSelected: (mode) {
                if (mode != mail.grouping) {
                  setState(() => _collapsedGroups.clear());
                  widget.onGrouping!(mode);
                }
              },
              itemBuilder: (context) => [
                for (final entry in [
                  (MessageGrouping.none, tr('No grouping')),
                  (MessageGrouping.sender, tr('Group by sender')),
                  (MessageGrouping.subject, tr('Group by subject')),
                ])
                  PopupMenuItem<MessageGrouping>(
                    key: ValueKey('group-${entry.$1.name}'),
                    value: entry.$1,
                    height: 36,
                    child: Row(
                      children: [
                        SizedBox(
                          width: 20,
                          child: mail.grouping == entry.$1 ? Icon(Icons.check, size: 16, color: scheme.primary) : null,
                        ),
                        const SizedBox(width: AppSpace.xs),
                        Text(entry.$2),
                      ],
                    ),
                  ),
              ],
            ),
          ],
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
    } else if (mail.grouping == MessageGrouping.none) {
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
          return _buildRow(mail, i);
        },
      );
      body = KeyedSubtree(key: _listKey, child: body);
    } else {
      final items = _buildGroupedItems(mail);
      final more = mail.nextPageToken.isNotEmpty;
      body = ListView.builder(
        key: const ValueKey('message-list'),
        controller: scroll,
        itemCount: items.length + (more ? 1 : 0),
        itemBuilder: (context, idx) {
          if (idx == items.length) {
            return SizedBox(
              height: MessageList.rowHeight,
              child: Center(
                child: mail.loadingMore
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : TextButton(onPressed: mail.loadMore, child: Text(tr('Load more'))),
              ),
            );
          }
          final entry = items[idx];
          if (entry.header != null) {
            final h = entry.header!;
            return _GroupHeaderRow(
              key: ValueKey('group-header-${h.key}'),
              label: h.label,
              count: h.count,
              collapsed: h.collapsed,
              onTap: () => setState(() {
                if (!_collapsedGroups.add(h.key)) _collapsedGroups.remove(h.key);
              }),
            );
          }
          return SizedBox(height: MessageList.rowHeight, child: _buildRow(mail, entry.index!));
        },
      );
      body = KeyedSubtree(key: _listKey, child: body);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [header, Expanded(child: body)]);
  }

  Widget _buildRow(MailController mail, int i) {
    final m = mail.messages[i];
    final verdict = mail.mailbox == 'spam' ? null : mail.spamVerdict(m.id);
    return MessageRow(
      key: ValueKey('row-${m.id}'),
      summary: m,
      threat: verdict != null && verdict.isThreat ? verdict.level : ThreatLevel.clean,
      cursor: i == mail.cursor,
      open: mail.reader?.id == m.id,
      checked: mail.checked.contains(m.id),
      checking: mail.checked.isNotEmpty || ctrlHeld,
      sent: mail.mailbox == 'sent' || mail.mailbox == 'drafts',
      canArchive: mail.canDo(MailOperation.archive),
      canTrash: mail.canDo(MailOperation.trash),
      canDeletePermanently: mail.canDeletePermanently,
      canStar: mail.canDo(MailOperation.star),
      onTap: () => widget.onOpen(i),
      onCheck: () => mail.toggleCheck(m.id),
      onRange: () => mail.checkRange(m.id),
      onStar: () => _rowAct(i, MailOperation.star),
      onArchive: () => _rowAct(i, MailOperation.archive),
      onTrash: () => _rowAct(i, MailOperation.trash),
      onDeletePermanently: () => _rowDeletePermanently(i),
      onMenu: widget.onMenu == null ? null : (at) => widget.onMenu!(m.id, at),
      drag: MailDrag(mail.rowTargets(m.id), mail.view),
    );
  }

  List<_GroupedItem> _buildGroupedItems(MailController mail) {
    final sent = mail.mailbox == 'sent' || mail.mailbox == 'drafts';
    final byKey = <String, ({String label, List<int> indices})>{};
    for (var i = 0; i < mail.messages.length; i++) {
      final m = mail.messages[i];
      final (key, label) = _groupKeyAndLabel(m, mail.grouping, sent: sent);
      final existing = byKey[key];
      if (existing != null) {
        existing.indices.add(i);
      } else {
        byKey[key] = (label: label, indices: [i]);
      }
    }
    final out = <_GroupedItem>[];
    for (final entry in byKey.entries) {
      final collapsed = _collapsedGroups.contains(entry.key);
      out.add(_GroupedItem.header(_GroupHeader(entry.key, entry.value.label, entry.value.indices.length, collapsed)));
      if (!collapsed) {
        for (final idx in entry.value.indices) {
          out.add(_GroupedItem.message(idx));
        }
      }
    }
    return out;
  }

  static final _subjectPrefix = RegExp(r'^(?:(?:re|fwd?|aw|wg)\s*:\s*)+', caseSensitive: false);

  static (String, String) _groupKeyAndLabel(Summary m, MessageGrouping mode, {required bool sent}) {
    if (mode == MessageGrouping.sender) {
      final person = sent ? (m.to.isNotEmpty ? m.to.first : m.from) : m.from;
      final email = person.email.trim().toLowerCase();
      final label = person.label.trim().isNotEmpty ? person.label.trim() : tr('(unknown sender)');
      final key = email.isNotEmpty ? email : label.toLowerCase();
      return (key, label);
    }
    final stripped = m.subject.replaceFirst(_subjectPrefix, '').trim();
    final label = stripped.isNotEmpty ? stripped : tr('(no subject)');
    final key = stripped.isNotEmpty ? stripped.toLowerCase() : '(no-subject)';
    return (key, label);
  }

  /// With rows checked the list header becomes the bulk bar (Gmail, Outlook): a tick box for all
  /// or none, the count, the actions on every checked row, ⋮ for the full menu, ✕ to clear.
  Widget _bulkBar(BuildContext context) {
    final mail = widget.mail;
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final ids = mail.checked.toList();
    final all = mail.checked.length == mail.messages.length;
    final star = mail.starFor(ids);
    final read = mail.readFor(ids);
    Widget button(String key, IconData icon, String tip, VoidCallback onTap) =>
        IconButton(key: ValueKey('bulk-$key'), tooltip: tip, iconSize: 18, style: IconButton.styleFrom(fixedSize: const Size(30, 32), minimumSize: const Size(30, 32), padding: EdgeInsets.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap), onPressed: onTap, icon: Icon(icon));
    return Padding(
      key: const ValueKey('bulk-bar'),
      padding: const EdgeInsets.fromLTRB(AppSpace.sm, AppSpace.xs, AppSpace.xs, AppSpace.xs),
      child: Row(
        children: [
          Tooltip(
            message: '${tr('Select every message loaded, or none')} (Ctrl+A)',
            child: Checkbox(key: const ValueKey('bulk-all'), tristate: true, value: all ? true : null, onChanged: (_) => mail.checkAll(), visualDensity: VisualDensity.compact, materialTapTargetSize: MaterialTapTargetSize.shrinkWrap),
          ),
          Expanded(child: Text(trf('{0} selected', [mail.checked.length]), key: const ValueKey('bulk-count'), maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleSmall?.copyWith(color: scheme.primary))),
          if (mail.canDo(MailOperation.archive)) button('archive', Icons.archive_outlined, '${tr('Archive')} (e)', () => mail.act(MailOperation.archive, ids: ids)),
          if (mail.canDo(MailOperation.trash)) button('trash', Icons.delete_outline, '${tr('Move to the trash')} (d)', () => mail.act(MailOperation.trash, ids: ids)),
          if (mail.canDeletePermanently && widget.onDeletePermanently != null)
            button('delete-forever', Icons.delete_forever_outlined, '${tr('Delete permanently')} (d)', () => widget.onDeletePermanently!(ids)),
          if (mail.canMove && widget.onMove != null) button('move', Icons.drive_file_move_outlined, '${tr('Move to…')} (v)', () => widget.onMove!(ids)),
          button('read', read == MailOperation.read ? Icons.mark_email_read_outlined : Icons.mark_email_unread_outlined,
              read == MailOperation.read ? '${tr('Mark as read')} (Shift+I)' : '${tr('Mark as unread')} (Shift+U)', () => mail.act(read, ids: ids)),
          if (mail.canDo(MailOperation.star)) button('star', star == MailOperation.star ? Icons.star_border : Icons.star, star == MailOperation.star ? '${tr('Star')} (s)' : '${tr('Unstar')} (s)', () => mail.act(star, ids: ids)),
          if (widget.onMenu != null)
            Builder(
              builder: (context) => button('more', Icons.more_vert, tr('More actions'), () {
                final box = context.findRenderObject() as RenderBox?;
                widget.onMenu!(null, box == null ? Offset.zero : box.localToGlobal(box.size.bottomLeft(Offset.zero)));
              }),
            ),
          button('clear', Icons.close, '${tr('Clear the selection')} (Esc)', () {
            mail.checked.clear();
            mail.notify();
          }),
        ],
      ),
    );
  }
}

class MessageRow extends StatefulWidget {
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
    this.onRange,
    this.onArchive,
    this.onTrash,
    this.onDeletePermanently,
    this.onMenu,
    this.canArchive = true,
    this.canTrash = true,
    this.canDeletePermanently = false,
    this.canStar = true,
    this.sent = false,
    this.drag,
    this.threat = ThreatLevel.clean,
  });
  final Summary summary;
  final ThreatLevel threat;

  /// What a drag of this row carries onto the sidebar; null: the row is not dragged.
  final MailDrag? drag;
  final bool cursor, open, checked, checking, sent, canArchive, canTrash, canDeletePermanently, canStar;
  final VoidCallback onTap, onCheck, onStar;
  final VoidCallback? onRange, onArchive, onTrash, onDeletePermanently;
  final ValueChanged<Offset>? onMenu;

  @override
  State<MessageRow> createState() => _MessageRowState();
}

/// omamail's MessageRow: a plain click opens, Ctrl+click checks the row, Shift+click checks or
/// clears the range from the cursor, a middle click archives, a right click opens the menu.
/// Hovered, the row shows archive and trash beside the star, and its tick box.
class _MessageRowState extends State<MessageRow> {
  bool hot = false;

  /// The pointer is over the tick box or a row button: a press there is that control's, never a
  /// drag of the row (a mouse hovers before it presses).
  bool overControl = false;

  /// [child] as a control: no row drag starts on it.
  Widget _control(Widget child) => MouseRegion(
        onEnter: (_) => setState(() => overControl = true),
        onExit: (_) => setState(() => overControl = false),
        child: child,
      );

  void _tap() {
    final keys = HardwareKeyboard.instance;
    if (keys.isShiftPressed && widget.onRange != null) {
      widget.onRange!();
    } else if (keys.isControlPressed) {
      widget.onCheck();
    } else {
      widget.onTap();
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = widget.summary;
    final cursor = widget.cursor, checked = widget.checked, sent = widget.sent;
    final checking = widget.checking || hot;
    final onStar = widget.onStar, onCheck = widget.onCheck;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final unread = summary.unread;
    final who = sent ? (summary.to.isEmpty ? '' : trf('To: {0}', [summary.to.map((p) => p.label).join(', ')])) : summary.from.label;
    final background = cursor ? scheme.secondaryContainer : (checked ? scheme.primary.withValues(alpha: .10) : Colors.transparent);
    final strong = text.bodyMedium?.copyWith(fontWeight: unread ? FontWeight.w700 : FontWeight.w500);
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: 2),
      child: Material(
        color: background,
        borderRadius: BorderRadius.circular(cornerSizes(context).control),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _tap,
          onSecondaryTapUp: widget.onMenu == null ? null : (d) => widget.onMenu!(d.globalPosition),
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
                          child: _control(SizedBox(height: 18, width: 18, child: Checkbox(value: checked, onChanged: (_) => HardwareKeyboard.instance.isShiftPressed && widget.onRange != null ? widget.onRange!() : onCheck(), visualDensity: VisualDensity.compact, materialTapTargetSize: MaterialTapTargetSize.shrinkWrap))),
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
                          if (widget.threat.isThreat) ...[
                            const SizedBox(width: AppSpace.xs),
                            SpamBadge(level: widget.threat),
                          ],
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
                          if (hot && !widget.checking && widget.canArchive && widget.onArchive != null)
                            _control(_RowButton(key: const ValueKey('row-archive'), icon: Icons.archive_outlined, tip: '${tr('Archive')} · e', onTap: widget.onArchive!)),
                          if (hot && !widget.checking && widget.canTrash && widget.onTrash != null)
                            _control(_RowButton(key: const ValueKey('row-trash'), icon: Icons.delete_outline, tip: '${tr('Move to the trash')} · d', onTap: widget.onTrash!)),
                          if (hot && !widget.checking && widget.canDeletePermanently && widget.onDeletePermanently != null)
                            _control(_RowButton(key: const ValueKey('row-delete-forever'), icon: Icons.delete_forever_outlined, tip: '${tr('Delete permanently')} · d', color: scheme.error, onTap: widget.onDeletePermanently!)),
                          if (widget.canStar && (hot || summary.starred || !widget.checking))
                            _control(_RowButton(
                              key: const ValueKey('row-star'),
                              icon: summary.starred ? Icons.star : Icons.star_border,
                              tip: '${summary.starred ? tr('Unstar') : tr('Star')} · s',
                              color: summary.starred ? markColors(context).fresh : null,
                              onTap: onStar,
                            )),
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
    final drag = widget.drag;
    final draggable = drag == null
        ? row
        : Draggable<MailDrag>(
            data: drag,
            maxSimultaneousDrags: overControl ? 0 : 1,
            dragAnchorStrategy: pointerDragAnchorStrategy,
            feedback: _DragChip(count: drag.ids.length, subject: summary.subject),
            childWhenDragging: Opacity(opacity: .45, child: row),
            child: row,
          );
    return MouseRegion(
      onEnter: (_) => setState(() => hot = true),
      onExit: (_) => setState(() {
        hot = false;
        overControl = false;
      }),
      // A middle click archives (omamail): on a finished click only, never on a press that is
      // dragged away or cancelled.
      child: GestureDetector(
        onTertiaryTapUp: widget.canArchive && widget.onArchive != null ? (_) => widget.onArchive!() : null,
        child: draggable,
      ),
    );
  }
}

/// What follows the pointer while messages are dragged: the subject, or the count of several.
class _DragChip extends StatelessWidget {
  const _DragChip({required this.count, required this.subject});
  final int count;
  final String subject;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final label = count > 1 ? trf('{0} messages', [count]) : (subject.isEmpty ? tr('(no subject)') : subject);
    return Material(
      key: const ValueKey('drag-chip'),
      color: scheme.primary,
      elevation: 4,
      borderRadius: BorderRadius.circular(cornerSizes(context).control),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 260),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(count > 1 ? Icons.mark_email_unread_outlined : Icons.mail_outline, size: 16, color: scheme.onPrimary),
            const SizedBox(width: AppSpace.sm),
            Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: scheme.onPrimary, fontWeight: FontWeight.w600))),
          ]),
        ),
      ),
    );
  }
}

/// A small icon button on a row (archive, trash, star), with the key in its tooltip.
class _RowButton extends StatelessWidget {
  const _RowButton({super.key, required this.icon, required this.tip, required this.onTap, this.color});
  final IconData icon;
  final String tip;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkResponse(
      onTap: onTap,
      canRequestFocus: false,
      radius: 14,
      child: Tooltip(
        message: tip,
        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 3), child: Icon(icon, size: 16, color: color ?? scheme.onSurfaceVariant.withValues(alpha: .75))),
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

final class _GroupHeader {
  const _GroupHeader(this.key, this.label, this.count, this.collapsed);
  final String key;
  final String label;
  final int count;
  final bool collapsed;
}

final class _GroupedItem {
  const _GroupedItem.header(this.header) : index = null;
  const _GroupedItem.message(this.index) : header = null;
  final _GroupHeader? header;
  final int? index;
}

class _GroupHeaderRow extends StatelessWidget {
  const _GroupHeaderRow({super.key, required this.label, required this.count, required this.collapsed, required this.onTap});
  final String label;
  final int count;
  final bool collapsed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpace.sm, AppSpace.xs, AppSpace.sm, 2),
      child: Material(
        color: scheme.surfaceContainerHighest.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(cornerSizes(context).control),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          canRequestFocus: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: 6),
            child: Row(
              children: [
                Icon(collapsed ? Icons.chevron_right : Icons.expand_more, size: 18, color: scheme.onSurfaceVariant),
                const SizedBox(width: AppSpace.xs),
                Expanded(
                  child: Text(
                    label,
                    style: text.labelLarge?.copyWith(color: scheme.onSurface),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                Text(
                  '$count',
                  style: text.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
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
