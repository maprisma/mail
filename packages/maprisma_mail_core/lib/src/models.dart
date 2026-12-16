/// Thin typed views over the backend's JSON (the maps stay the source of truth, so a summary
/// can go back to the backend unchanged, e.g. into account.conversation).
library;

import 'api.dart';

final class Person {
  const Person(this.name, this.email);
  factory Person.from(Object? v) {
    final m = asMap(v);
    final display = asText(m['display']).isNotEmpty ? asText(m['display']) : asText(m['name']);
    return Person(display, asText(m['email']));
  }
  final String name, email;
  String get label => name.isNotEmpty ? name : email;
  bool get isEmpty => name.isEmpty && email.isEmpty;

  /// `Name <email>` (or the address alone) for an address field.
  String get address => email.isEmpty ? name : (name.isEmpty || name == email ? email : '${name.contains(RegExp(r'[,;<>"]')) ? '"${name.replaceAll('"', '')}"' : name} <$email>');
}

/// One row of a message list (omamail's summary shape).
final class Summary {
  Summary(this.raw);
  final Map<String, dynamic> raw;

  String get id => asText(raw['id']);
  String get subject => asText(raw['subject']);
  String get snippet => asText(raw['snippet']);
  Person get from => Person.from(raw['from']);
  Person get replyTo => Person.from(raw['replyTo']);
  List<Person> get to => [for (final p in asList(raw['to'])) Person.from(p)];
  List<Person> get cc => [for (final p in asList(raw['cc'])) Person.from(p)];
  List<Person> get bcc => [for (final p in asList(raw['bcc'])) Person.from(p)];
  String get draftId => asText(raw['draftId']);
  String get time => asText(raw['time']);
  String get fullTime => asText(raw['fullTime']);
  String get date => asText(raw['date']);
  String get messageId => asText(raw['messageId']);
  String get inReplyTo => asText(raw['inReplyTo']);
  String get threadId => asText(raw['threadId']);
  List<String> get labelIds => [for (final l in asList(raw['labelIds'])) asText(l)];
  bool get unread => raw['unread'] == true || labelIds.contains('UNREAD');
  bool get starred => raw['starred'] == true || labelIds.contains('STARRED');
  bool get isDraft => raw['isDraft'] == true;
  bool get isSent => raw['isSent'] == true;
  bool get hasAttachments => raw['hasAttachments'] == true || asList(raw['attachments']).isNotEmpty;
  Map<String, dynamic> get thread => asMap(raw['thread']);
  List<String> get threadMembers => [for (final id in asList(thread['memberIds'])) asText(id)];
  int get threadCount => thread['count'] is int ? thread['count'] as int : threadMembers.length;

  /// A copy with labels changed the way an action changes them (optimistic display).
  Summary withFlags({bool? unread, bool? starred}) {
    final next = Map<String, dynamic>.from(raw);
    final labels = labelIds.toList();
    if (unread != null) {
      next['unread'] = unread;
      labels.remove('UNREAD');
      if (unread) labels.insert(0, 'UNREAD');
    }
    if (starred != null) {
      next['starred'] = starred;
      labels.remove('STARRED');
      if (starred) labels.add('STARRED');
    }
    next['labelIds'] = labels;
    return Summary(next);
  }

  @override
  bool operator ==(Object other) => other is Summary && other.id == id;
  @override
  int get hashCode => id.hashCode;
}

/// An account as accounts.list names it, with what the registry knows (sender name, provider
/// settings — never a secret).
final class MailAccount {
  const MailAccount({required this.id, required this.email, required this.provider, this.label = '', this.senderName = ''});
  final String id, email, provider, label, senderName;
  String get title => label.isNotEmpty ? label : email;
  @override
  bool operator ==(Object other) => other is MailAccount && other.id == id && other.label == label && other.senderName == senderName;
  @override
  int get hashCode => Object.hash(id, label, senderName);
}

/// A provider's capabilities (providers.snapshot).
final class ProviderInfo {
  ProviderInfo(this.raw);
  final Map<String, dynamic> raw;
  Map<String, dynamic> get capabilities => asMap(raw['capabilities']);
  bool can(String capability) => capabilities[capability] == true;
  Map<String, dynamic> get queries => asMap(raw['queries']);

  /// The mailboxes this provider has, in the sidebar's order.
  List<String> get mailboxes => [
        for (final key in standardMailboxes)
          if (queries.containsKey(key) && (key != 'spam' || queries[key] != null)) key,
      ];

  static final fallback = ProviderInfo({
    'capabilities': {'archive': true, 'star': true, 'search': true, 'send': true},
    'queries': {for (final k in standardMailboxes) k: k},
  });
}

/// One outbox entry (outbox.snapshot / outbox.changed).
final class OutboxEntry {
  OutboxEntry(this.raw);
  final Map<String, dynamic> raw;
  String get id => asText(raw['id']);
  String get accountId => asText(raw['accountId']);
  String get state => asText(raw['state']);
  String get error => asText(raw['error']);
  int get dueAt => raw['dueAt'] is int ? raw['dueAt'] as int : 0;
  bool get queued => state == 'queued';
  bool get sending => state == 'sending';
  bool get sent => state == 'sent';
  bool get failed => state == 'failed' || state == 'unknown';
}

/// What the composer holds.
final class Draft {
  Draft({
    required this.accountId,
    this.to = '',
    this.cc = '',
    this.bcc = '',
    this.subject = '',
    this.body = '',
    this.inReplyTo = '',
    this.references = '',
    this.threadId = '',
    this.draftId = '',
    this.kind = DraftKind.fresh,
    String? localId,
    List<DraftAttachment>? attachments,
  })  : localId = localId ?? 'draft-${DateTime.now().microsecondsSinceEpoch}-${_draftSerial++}',
        attachments = attachments ?? [];
  static int _draftSerial = 0;

  /// This message's identity while it is being written: a send that failed uncertainly is
  /// retried under the same outbox id only for the same draft (never for another message).
  final String localId;
  String accountId;
  String to, cc, bcc, subject, body, inReplyTo, references, threadId, draftId;
  final DraftKind kind;

  /// The files going out with it (a forward starts with the original's).
  final List<DraftAttachment> attachments;

  /// All attachments together, in bytes.
  int get attachmentBytes => attachments.fold<int>(0, (n, a) => n + a.size);

  bool get hasRecipients => '$to$cc$bcc'.trim().isNotEmpty;
  bool get isEmpty => '$to$cc$bcc$subject${body.trim()}'.isEmpty && attachments.isEmpty;

  Draft copy() => Draft(
      accountId: accountId,
      to: to,
      cc: cc,
      bcc: bcc,
      subject: subject,
      body: body,
      inReplyTo: inReplyTo,
      references: references,
      threadId: threadId,
      draftId: draftId,
      kind: kind,
      localId: localId,
      attachments: List.of(attachments));

  /// What the outgoing message is made of (two drafts with the same one compose the same mail).
  String get fingerprint => [accountId, to.trim(), cc.trim(), bcc.trim(), subject, body, inReplyTo, references, threadId, for (final a in attachments) a.key].join('\u0000');
}

/// A file going out with a draft: its bytes as base64, the shape `message.compose` takes.
final class DraftAttachment {
  const DraftAttachment({required this.filename, required this.mimeType, required this.size, required this.data});

  /// From `attachment.read` (a file the user picked or dropped).
  factory DraftAttachment.fromRead(Map<String, dynamic> m) => DraftAttachment(
        filename: asText(m['filename']).isEmpty ? 'attachment' : asText(m['filename']),
        mimeType: asText(m['mimeType']).isEmpty ? 'application/octet-stream' : asText(m['mimeType']),
        size: m['size'] is int ? m['size'] as int : 0,
        data: asText(m['data']),
      );

  final String filename, mimeType;
  final int size;
  final String data;

  /// Tells two attachments apart in a draft's fingerprint (same name and size, other bytes).
  String get key => '$filename:$size:${data.length}:${data.hashCode}';

  Map<String, Object?> toPayload() => {'filename': filename, 'mimeType': mimeType, 'size': size, 'data': data};
}

enum DraftKind { fresh, reply, replyAll, forward }

/// How a message is shown: the cleaned reading view, the original layout, or plain text.
enum ReaderMode { reading, original, plain }

/// How the message list is grouped: flat (none), by sender, or by normalized subject.
enum MessageGrouping { none, sender, subject }

/// Parsed `List-Unsubscribe` / `List-Unsubscribe-Post` metadata for a received message.
final class UnsubscribeInfo {
  const UnsubscribeInfo({this.urls = const [], this.mailto = const [], this.oneClick = false});

  factory UnsubscribeInfo.from(Object? value) {
    final m = asMap(value);
    if (m.isEmpty) return const UnsubscribeInfo();
    final urls = <String>[
      for (final u in asList(m['urls']))
        if (asText(u).trim().isNotEmpty) asText(u).trim(),
    ];
    final mailto = <String>[
      for (final addr in asList(m['mailto']))
        if (asText(addr).trim().isNotEmpty) asText(addr).trim(),
    ];
    return UnsubscribeInfo(
      urls: urls,
      mailto: mailto,
      oneClick: m['oneClick'] == true || m['one_click'] == true,
    );
  }

  final List<String> urls;
  final List<String> mailto;
  final bool oneClick;

  bool get isEmpty => urls.isEmpty && mailto.isEmpty;
  bool get isNotEmpty => !isEmpty;
  String get primaryUrl => urls.isNotEmpty ? urls.first : '';
  String get primaryMailto => mailto.isNotEmpty ? mailto.first : '';

  /// Human-readable destination for confirmation prompts (host for URLs, address for mailto).
  String get targetLabel {
    if (primaryUrl.isNotEmpty) {
      final host = Uri.tryParse(primaryUrl)?.host ?? '';
      return host.isNotEmpty ? host : primaryUrl;
    }
    if (primaryMailto.isNotEmpty) {
      return primaryMailto.replaceFirst(RegExp(r'^mailto:', caseSensitive: false), '').split('?').first;
    }
    return '';
  }
}

/// A node of the backend's safe document tree (root, element, text): no HTML ever reaches
/// the app; the tree only holds allowed elements and attributes.
final class DocNode {
  DocNode(this.raw);
  final Map<String, dynamic> raw;
  String get type => asText(raw['type']);
  bool get isText => type == 'text';
  String get text => asText(raw['text']);
  String get name => asText(raw['name']).toLowerCase();
  List<DocNode> get children => [for (final c in asList(raw['children'])) if (c is Map) DocNode(Map<String, dynamic>.from(c))];
  String attr(String key) {
    for (final a in asList(raw['attrs'])) {
      final m = asMap(a);
      if (asText(m['name']).toLowerCase() == key) return asText(m['value']);
    }
    return '';
  }
}

/// Splits an address field (`a@x, B <b@y>; c@z`) into its addresses.
List<String> splitAddresses(String field) {
  final out = <String>[];
  final buf = StringBuffer();
  var quoted = false, angle = false;
  for (final ch in field.split('')) {
    if (ch == '"') quoted = !quoted;
    if (ch == '<') angle = true;
    if (ch == '>') angle = false;
    if ((ch == ',' || ch == ';') && !quoted && !angle) {
      if (buf.toString().trim().isNotEmpty) out.add(buf.toString().trim());
      buf.clear();
    } else {
      buf.write(ch);
    }
  }
  if (buf.toString().trim().isNotEmpty) out.add(buf.toString().trim());
  return out;
}

/// The bare address of `Name <a@b>` or `a@b`, lower case.
String bareAddress(String entry) {
  final m = RegExp(r'<([^>]+)>').firstMatch(entry);
  return (m?.group(1) ?? entry).trim().toLowerCase();
}

final _emailPattern = RegExp(r'^[^\s@<>(),;:"\[\]]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$');
bool validEmail(String value) => _emailPattern.hasMatch(value.trim());
