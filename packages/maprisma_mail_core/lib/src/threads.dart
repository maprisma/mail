/// Conversations for providers without server threads (IMAP): omamail lists IMAP folders flat
/// (capabilities `threads: false`), so the reader's conversation rail is built here from the
/// messages loaded, then projected by `account.conversation` like any other thread.
library;

import 'models.dart';

final _prefix = RegExp(r'^\s*((re|aw|sv|fw|fwd|wg|tr|rif|odp|antw|doorst|vs)(\[\d+\])?\s*:\s*)+', caseSensitive: false);

/// The subject without reply/forward prefixes (Re:, AW:, Fwd:, WG:, …), lower case, spaces
/// folded.
String threadSubject(String subject) => subject.replaceFirst(_prefix, '').trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

bool _isReply(String subject) => _prefix.hasMatch(subject);

/// A thread block `{id, memberIds, count, unread, flagged}` for [selected] among [loaded]
/// (newest first, as listed): the messages with the same subject, when at least one of them is
/// a reply or a forward (two unrelated "Hello" mails stay apart), or linked by In-Reply-To.
/// Null when [selected] stands alone.
Map<String, Object?>? localThread(Summary selected, List<Summary> loaded) {
  final key = threadSubject(selected.subject);
  final members = <Summary>[];
  if (key.isNotEmpty) {
    final same = [for (final s in loaded) if (threadSubject(s.subject) == key) s];
    if (same.length >= 2 && same.any((s) => _isReply(s.subject))) members.addAll(same);
  }
  // In-Reply-To links (either way), when the subject was changed.
  for (final s in loaded) {
    final linked = (selected.inReplyTo.isNotEmpty && s.messageId == selected.inReplyTo) || (s.inReplyTo.isNotEmpty && s.inReplyTo == selected.messageId);
    if (linked && !members.contains(s)) members.add(s);
  }
  if (members.isNotEmpty && !members.contains(selected)) members.add(selected);
  if (members.length < 2) return null;
  // Oldest first, as a server thread lists its members.
  members.sort((a, b) => a.date.compareTo(b.date));
  return {
    'id': 'local:${members.first.id}',
    'memberIds': [for (final m in members) m.id],
    'count': members.length,
    'unread': members.any((m) => m.unread),
    'flagged': members.any((m) => m.starred),
  };
}
