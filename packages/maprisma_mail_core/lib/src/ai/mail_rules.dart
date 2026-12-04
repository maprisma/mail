/// Maprisma Mail's part of the shared Ask AI rules (Maprisma Settings' docs/ask-ai-rules.md):
/// the `ask_ai` key of `maprisma-ai/settings.json`, read here and enforced in Mail's core. Only
/// Settings writes it.
///
/// - actions (`mail.*`): need `level` "review"; `mail.move` and `mail.trash` are off unless
///   switched on (`true`), the others on unless switched off (`false`);
/// - data (`mail.online`, `mail.attachments`, `mail.tone_samples`): apply to every call,
///   answers too, at any level; `mail.attachments` is off unless switched on;
/// - malformed is restrictive: an unreadable file or an `ask_ai` that isn't an object = answers
///   only and every data id off (Mail then sends nothing to any AI); a kind that isn't an object = all of it off.
library;

import 'package:maprisma_core_kit/ai.dart';

const mailActions = ['mail.draft', 'mail.label', 'mail.archive', 'mail.flags', 'mail.move', 'mail.trash', 'mail.event', 'mail.reminder'];
const mailData = ['mail.online', 'mail.attachments', 'mail.tone_samples'];
const mailDefaultOff = {'mail.move', 'mail.trash', 'mail.attachments'};

/// Where a switched-off rule is changed.
const rulesPageCommand = ['maprisma-settings', '--page', 'ai'];

final class MailRules {
  const MailRules({required this.level, required this.actions, required this.data, this.broken = false});

  /// Defaults: review, nothing stored.
  static const defaults = MailRules(level: 'review', actions: {}, data: {});

  final String level;
  final Map<String, bool> actions, data;
  final bool broken;

  bool _on(Map<String, bool> stored, String id) => mailDefaultOff.contains(id) ? stored[id] == true : stored[id] != false;

  /// Whether Ask AI may run this step (after the user's click).
  bool allows(String action) => level != 'answers' && _on(actions, action);

  /// Whether this data may go to the AI.
  bool sends(String id) => _on(data, id);

  /// Mail text may go to an online helper.
  bool get online => sends('mail.online');

  factory MailRules.read(String sharedSettingsFile) => MailRules.fromShared(readSharedObject(sharedSettingsFile));

  /// The rules from an already read `settings.json` object ([readSharedObject]; null: it could
  /// not be read), so one read serves the rules and the helper choice.
  factory MailRules.fromShared(Map<String, dynamic>? whole) {
    if (whole == null) {
      return const MailRules(level: 'answers', actions: {}, data: {'mail.online': false, 'mail.tone_samples': false}, broken: true);
    }
    if (!whole.containsKey('ask_ai')) return defaults;
    final raw = whole['ask_ai'];
    if (raw is! Map) {
      return const MailRules(level: 'answers', actions: {}, data: {'mail.online': false, 'mail.tone_samples': false}, broken: true);
    }
    var broken = false;
    Map<String, bool> kind(String key, List<String> known) {
      if (!raw.containsKey(key)) return {};
      final v = raw[key];
      if (v is! Map) {
        broken = true;
        return {for (final id in known) id: false};
      }
      final out = <String, bool>{};
      for (final id in known) {
        if (!v.containsKey(id)) continue;
        final b = v[id];
        if (b is bool) {
          out[id] = b;
        } else {
          broken = true;
          out[id] = false;
        }
      }
      return out;
    }

    final level = raw['level'];
    final actions = kind('actions', mailActions), data = kind('data', mailData);
    final lv = !raw.containsKey('level') ? 'review' : (level == 'review' || level == 'answers' ? level as String : 'answers');
    if (raw.containsKey('level') && lv != level) broken = true;
    return MailRules(level: lv, actions: actions, data: data, broken: broken);
  }
}

/// How AI may be used for one account (Mail's own switch, Settings › AI on top): off; only
/// helpers the user approved in Mail's Settings › AI (never asks while writing); or the shared
/// helper, asking for approval the first time mail would go to it. Mail never decides by a
/// "local" test: every helper needs the user's approval of its destination first.
enum AccountAi { off, approved, helper }

/// 'helper' (or no entry) → helper; 'approved' and 0.10.2's 'local' → approved (with no
/// approvals yet: re-asked); anything else (an unreadable settings file too) → off.
AccountAi accountAiFrom(Object? v) => switch (v) {
      null || 'helper' => AccountAi.helper,
      'approved' || 'local' => AccountAi.approved,
      _ => AccountAi.off,
    };

/// The account's switch combined with the rules (deny wins): without `mail.online` ("Use online
/// AI helpers" off) mail goes only to helpers the user approved.
AccountAi effectiveAccountAi(AccountAi own, MailRules rules) => own == AccountAi.helper && !rules.online ? AccountAi.approved : own;
