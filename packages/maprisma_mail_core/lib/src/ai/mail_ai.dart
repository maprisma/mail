/// Mail's AI (docs/proposal.md, "AI: rules"): every call is started by the user, runs in the
/// background, can be cancelled, is cancelled when another thread opens, and a summary is cached
/// per thread and latest message. The helper is the shared one (Maprisma Settings › AI), as the
/// account's switch and the shared rules (mail_rules.dart) allow, and only after the user approved
/// it for its destination (the helper and, on a model server, its address).
///
/// The AI log keeps the exact prompts **in memory**; the optional debug log (setting
/// `ai_debug_log`) keeps them for 24 hours in `~/.local/state/maprisma-mail/ai-log.jsonl` (0600).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/ai.dart' hide AskRunner, helperDestination;
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import '../i18n.dart';
import '../notifier.dart';
import '../settings.dart' show aiSettingsUnreadable;
import 'action_log.dart';
import 'ask_ai.dart';
import 'ask_thread.dart';
import 'mail_rules.dart';
import 'prompts.dart';
import 'sanitize.dart';
import 'tone.dart';

/// What an AI job does.
enum AiKind { summary, reply, rewrite, tone, ask, search }

/// One entry of the AI log.
final class AiLogEntry {
  AiLogEntry({required this.kind, required this.helperId, required this.helperName, required this.accountId, required this.prompt, required this.destination}) : time = DateTime.now();
  final DateTime time;
  final AiKind kind;
  final String helperId, helperName, accountId, prompt;

  /// Where it went ([MailAi.destinationOf]).
  final String destination;
  String result = 'running';
  int answerBytes = 0;
  int get promptBytes => utf8.encode(prompt).length;

  Map<String, dynamic> toJson() => {
        'time': time.toUtc().toIso8601String(),
        'kind': kind.name,
        'helper': helperId,
        'account': accountId,
        'destination': destination,
        'result': result,
        'prompt': prompt,
        'answer_bytes': answerBytes,
      };
}

/// Why an AI call can't run (shown as it is).
final class AiUnavailable implements Exception {
  AiUnavailable(this.message, {this.settings = false});
  final String message;

  /// The fix is in Maprisma Settings › AI.
  final bool settings;
  @override
  String toString() => message;
}

// Mail never decides by a "local" test (a same-user loopback server can still pass a question
// on): mail goes only to a helper the user approved for its destination (the helper and, on a
// model server, that server's address), after seeing that it may pass the question on to other
// services; approvals are kept per helper id in ai-approvals.json and can be taken back.

/// A helper that can answer, as the account may use it: its id, name and where mail to it goes
/// ([MailAi.destinationOf]).
typedef ReadyHelper = ({String id, String name, String destination});

/// Mail would go to [helper], which the user has not approved for its destination yet: the app
/// shows the destination with the forwarding warning, and only after a yes [MailAi.approve]s it
/// and asks again. Nothing was sent.
final class AiNeedsApproval implements Exception {
  AiNeedsApproval(this.helper);
  final ReadyHelper helper;
  @override
  String toString() => trf('{0} is not approved for mail yet.', [helper.destination]);
}

/// Reads one message for the AI: omamail's `reader.open` view (never marks read).
typedef OpenView = Future<Map<String, dynamic>> Function(String accountId, String messageId);

final class MailAi extends Notifier {
  MailAi({
    required this.home,
    required this.environment,
    required this.sharedSettingsFile,
    required this.stateDir,
    required this.accountSetting,
    required this.debugLog,
    AskRunner? runner,
    this.askOverride,
    this.statesOverride,
  }) : runner = runner ?? AskRunner(home: home, environment: environment);

  /// Tests: answers instead of a real helper, and helper states instead of looking.
  final Future<String> Function(String helperId, String prompt)? askOverride;
  final List<Map<String, dynamic>> Function()? statesOverride;

  final String home, sharedSettingsFile, stateDir;
  final Map<String, String> environment;
  final AskRunner runner;

  /// The account's own switch ('off' | 'local' | 'helper').
  final String Function(String accountId) accountSetting;

  /// Whether the 24-hour debug log is on.
  final bool Function() debugLog;

  final log = <AiLogEntry>[];
  static const logMax = 50;

  _Job? _job;

  /// The running job: its kind and key (thread or draft), its helper and destination ('' while
  /// it is still being prepared), else null.
  ({AiKind kind, String key, String helperName, String destination})? get running {
    final j = _job;
    return j == null ? null : (kind: j.kind, key: j.key, helperName: j.helperName, destination: j.destination);
  }

  String lastError = '';
  ({AiKind kind, String key})? lastErrorFor;

  final _summaries = <String, ThreadSummary>{};
  final _proposals = <String, AskProposal>{};
  List<Map<String, dynamic>>? _states;
  DateTime _statesAt = DateTime.fromMillisecondsSinceEpoch(0);

  MailRules get rules => MailRules.read(sharedSettingsFile);

  /// Helper states (installed, signed in, local), at most once a minute.
  Future<List<Map<String, dynamic>>> helperStatesCached({bool fresh = false}) async {
    if (statesOverride != null) return statesOverride!();
    if (!fresh && _states != null && DateTime.now().difference(_statesAt) < const Duration(minutes: 1)) return _states!;
    _states = await helperStates(home, environment);
    _statesAt = DateTime.now();
    return _states!;
  }

  /// The helper this account may use now, or why none: [AiUnavailable], or [AiNeedsApproval]
  /// when it would be a helper the user has not approved yet for its current destination (the
  /// app asks, [approve]s and tries again). Nothing is ever sent without that approval.
  Future<ReadyHelper> helperFor(String accountId, {bool fresh = true}) async => (await _resolveHelper(accountId, fresh: fresh)).helper;

  Future<({ReadyHelper helper, LocalModel? localModel})> _resolveHelper(String accountId, {bool fresh = true}) async {
    final setting = accountSetting(accountId);
    if (setting == aiSettingsUnreadable) {
      throw AiUnavailable(tr('Maprisma Mail’s settings (~/.config/maprisma-mail/settings.json) can’t be read: no mail goes to an AI until they can.'));
    }
    final own = accountAiFrom(setting);
    if (own == AccountAi.off) throw AiUnavailable(tr('AI is off for this account (Settings › AI in Maprisma Mail).'));
    // One read of Maprisma's AI settings for the rules and the helper choice. Only a missing
    // file, no helper, "" or "auto" is Automatic: a file that can't be read (broken, a link,
    // refused) or a helper this version doesn't know never turns into Automatic.
    final shared = readSharedObject(sharedSettingsFile);
    if (shared == null) {
      throw AiUnavailable(tr('The AI settings of Maprisma Settings can’t be read (~/.config/maprisma-ai/settings.json): nothing is sent to an AI until they can.'), settings: true);
    }
    final r = MailRules.fromShared(shared);
    if (r.broken) {
      throw AiUnavailable(tr('The Ask AI rules in Maprisma Settings cannot be read: no mail goes to an AI until they can.'), settings: true);
    }
    final mode = effectiveAccountAi(own, r);
    final raw = shared['helper'];
    if (raw != null && raw != '' && raw != sharedHelperAuto && !validSharedHelperId(raw)) {
      throw AiUnavailable(tr('The AI helper chosen in Maprisma Settings › AI is not one Maprisma Mail knows: choose it again there.'), settings: true);
    }
    final choice = validSharedHelperId(raw) ? raw as String : sharedHelperAuto;
    // Automatic's order of every Maprisma app (llama-server / LM Studio, then Ollama, AI agents
    // last); resolveSharedHelper below picks in the same order.
    final states = automaticSharedOrder(await helperStatesCached(fresh: fresh));
    final ready = [
      for (final s in states)
        if (s['installed'] == true && s['signed_in'] == true) s,
    ];
    final approved = approvals();
    bool isApproved(Map s) => approved[s['id']] == destinationOf(s);
    // "Only helpers I approved" (or "Use online AI helpers" off): the helpers approved before;
    // otherwise every ready one, asking before the first mail to an unapproved one.
    final usable = [for (final s in ready) if (mode == AccountAi.helper || isApproved(s)) s];
    final usableIds = [for (final s in usable) '${s['id']}'];
    String onlyApproved() => r.online
        ? tr('This account sends mail only to helpers you approved (Settings › AI in Maprisma Mail).')
        : tr('Use online AI helpers is off in Maprisma Settings › AI: mail goes only to helpers you approved in Settings › AI in Maprisma Mail.');
    // A chosen helper is used only while it is ready (and approved where that is required),
    // never replaced by another one (that could send the mail to an AI the user didn't choose).
    if (choice.isNotEmpty && choice != sharedHelperAuto && !usableIds.contains(choice)) {
      final chosen = ready.where((s) => s['id'] == choice).firstOrNull;
      if (chosen != null) {
        throw AiUnavailable('${onlyApproved()} ${trf('{0}, the AI helper chosen in Maprisma Settings › AI, is not one of them.', [destinationOf(chosen)])}');
      }
      final known = states.where((s) => s['id'] == choice).firstOrNull;
      throw AiUnavailable(trf('{0}, the AI helper chosen in Maprisma Settings › AI, is not available.', [known == null ? choice : '${known['name']}']), settings: true);
    }
    if (ready.isEmpty) throw AiUnavailable(tr('No AI helper is installed and signed in (Maprisma Settings › AI).'), settings: true);
    if (usable.isEmpty) throw AiUnavailable('${onlyApproved()} ${tr('None is approved yet.')}');
    final id = resolveSharedHelper(choice, usableIds);
    if (id == null) throw AiUnavailable(tr('No AI helper is installed and signed in (Maprisma Settings › AI).'), settings: true);
    final s = usable.firstWhere((x) => x['id'] == id);
    final helper = (id: id, name: '${s['name']}', destination: destinationOf(s));
    if (!isApproved(s)) throw AiNeedsApproval(helper);
    final server = s['server'];
    return (helper: helper, localModel: server is LocalModel ? server : null);
  }

  /// The helper [helperFor] would use, approved or not yet (for "Sends to …" before a send), or
  /// null with no helper for this account.
  Future<ReadyHelper?> nextHelper(String accountId) async {
    try {
      return await helperFor(accountId);
    } on AiNeedsApproval catch (e) {
      return e.helper;
    } on AiUnavailable {
      return null;
    }
  }

  // --- approvals: mail goes only to a destination the user approved -----------------------

  /// Where mail to helper state [s] goes: its `destination` (the helper and, on a model server,
  /// that server's address), else its name.
  static String destinationOf(Map s) => '${s['destination'] ?? s['name'] ?? s['id']}';

  String get approvalsFile => p.join(stateDir, 'ai-approvals.json');

  /// The approved helpers: id → the destination approved. A file that is missing, refused or
  /// unreadable means none (nothing of an older version counts: 0.10.2 had no approvals).
  Map<String, String> approvals() {
    final found = readOwnFile(approvalsFile, maxBytes: 64 * 1024);
    if (found.missing || found.bytes == null) return {};
    try {
      final v = jsonDecode(utf8.decode(found.bytes!));
      final list = v is Map ? v['approved'] : null;
      if (v is! Map || v['version'] != 1 || list is! Map) return {};
      return {
        for (final e in list.entries)
          if (e.key is String && validSharedHelperId(e.key) && e.value is Map && (e.value as Map)['destination'] is String)
            e.key as String: (e.value as Map)['destination'] as String,
      };
    } on FormatException {
      return {};
    }
  }

  /// Approves [helper] for its destination (the user said yes to it, with the warning shown).
  void approve(ReadyHelper helper) => _writeApprovals({...approvals(), helper.id: helper.destination});

  /// Takes the approval of [helperId] back.
  void revoke(String helperId) => _writeApprovals({...approvals()}..remove(helperId));

  void _writeApprovals(Map<String, String> all) {
    final now = DateTime.now().toUtc().toIso8601String();
    writePrivateFile(approvalsFile, '${const JsonEncoder.withIndent('  ').convert({
      'version': 1,
      'approved': {for (final e in all.entries) e.key: {'destination': e.value, 'at': now}},
    })}\n');
    notify();
  }

  /// Every ready helper and whether it is approved for its current destination, plus any
  /// persisted approvals not matched by a ready helper (e.g. signed out, uninstalled, or moved
  /// to another address) so every stored approval stays visible and revocable in Settings › AI.
  Future<List<({ReadyHelper helper, bool approved})>> approvalList() async {
    final states = automaticSharedOrder(await helperStatesCached(fresh: true));
    final approved = approvals();
    final matched = <String>{};
    final out = <({ReadyHelper helper, bool approved})>[];
    for (final s in states) {
      if (s['installed'] != true || s['signed_in'] != true) continue;
      final id = '${s['id']}';
      final dest = destinationOf(s);
      final isApproved = approved[id] == dest;
      if (isApproved) matched.add(id);
      out.add((helper: (id: id, name: '${s['name']}', destination: dest), approved: isApproved));
    }
    final names = {for (final s in states) '${s['id']}': '${s['name']}'};
    for (final e in approved.entries) {
      if (matched.contains(e.key)) continue;
      out.add((helper: (id: e.key, name: names[e.key] ?? e.key, destination: e.value), approved: true));
    }
    return out;
  }

  /// The cached summary of [threadKey] at its latest message [latestId].
  ThreadSummary? cachedSummary(String threadKey, String latestId) => _summaries['$threadKey|$latestId'];

  bool isRunning(AiKind kind, String key) => running?.kind == kind && running?.key == key;

  /// Stops the job, also while it is still being prepared (nothing is sent then).
  void cancel() {
    final j = _job;
    if (j == null) return;
    j.cancelled = true;
    runner.cancel();
  }

  /// Cancels a summary or thread Ask that isn't about [threadKey] (another thread was opened).
  void threadChanged(String? threadKey) {
    final j = _job;
    if (j != null && (j.kind == AiKind.summary || j.kind == AiKind.ask) && j.key != threadKey) cancel();
  }

  /// Takes the one job slot at once (before any await), or refuses.
  _Job _begin(AiKind kind, String key) {
    if (_job != null) throw AiUnavailable(tr('Another AI request is still running.'));
    final j = _job = _Job(kind, key);
    lastError = '';
    lastErrorFor = null;
    notify();
    return j;
  }

  void _end(_Job j) {
    if (!identical(_job, j)) return;
    _job = null;
    notify();
  }

  static void _check(_Job j) {
    if (j.cancelled) throw AskError('cancelled');
  }

  Future<({ReadyHelper helper, LocalModel? localModel})> _helper(_Job j, String accountId) async {
    final resolved = await _resolveHelper(accountId, fresh: true);
    _check(j);
    j
      ..helperName = resolved.helper.name
      ..destination = resolved.helper.destination;
    notify();
    return resolved;
  }

  /// Sends [prompt] (the last check for a cancel comes right before).
  Future<String> _ask(_Job j, ({ReadyHelper helper, LocalModel? localModel}) target, String accountId, String prompt) async {
    _check(j);
    final helper = target.helper;
    final entry = AiLogEntry(kind: j.kind, helperId: helper.id, helperName: helper.name, accountId: accountId, prompt: prompt, destination: helper.destination);
    log.insert(0, entry);
    if (log.length > logMax) log.removeRange(logMax, log.length);
    notify();
    try {
      final answer = askOverride != null
          ? await askOverride!(helper.id, prompt)
          : await runner.run(helper.id, prompt, localModel: (model: target.localModel));
      _check(j);
      entry
        ..result = 'done'
        ..answerBytes = utf8.encode(answer).length;
      return answer;
    } on AskError catch (e) {
      entry.result = e.message == 'cancelled' || j.cancelled ? 'cancelled' : 'failed';
      if (entry.result == 'failed') {
        lastError = e.message;
        lastErrorFor = (kind: j.kind, key: j.key);
      }
      rethrow;
    } finally {
      _writeDebug(entry);
    }
  }

  /// The newest 12 of [ids] (oldest first): the messages a prompt numbers #1… .
  static List<String> promptIds(List<String> ids) => ids.length > 12 ? ids.sublist(ids.length - 12) : ids;

  /// The messages of a thread as the AI sees them ([ids] oldest first; at most the newest 12).
  Future<List<AiMessage>> threadMessages(String accountId, List<String> ids, OpenView open, {required String ownAddress, void Function()? check}) async {
    final take = promptIds(ids);
    final out = <AiMessage>[];
    for (var i = 0; i < take.length; i++) {
      final view = await open(accountId, take[i]);
      check?.call();
      final s = view['nativeSummary'] is Map ? Map<String, dynamic>.from(view['nativeSummary'] as Map) : const <String, dynamic>{};
      final from = s['from'] is Map ? s['from'] as Map : const {};
      final email = '${from['email'] ?? ''}';
      final name = '${from['name'] ?? ''}';
      out.add(AiMessage(
        number: i + 1,
        id: take[i],
        from: name.isNotEmpty && name != email ? '$name <$email>' : email,
        date: '${s['fullTime'] ?? ''}',
        subject: '${s['subject'] ?? ''}',
        text: cleanMessageText(view),
        mine: ownAddress.isNotEmpty && email.toLowerCase() == ownAddress.toLowerCase(),
      ));
    }
    return out;
  }

  /// Shift+S: the summary of a thread (cached per thread and latest message); its [ThreadSummary.ids]
  /// are the messages its #n cite. Throws [AskError] or [AiUnavailable].
  Future<ThreadSummary> summarize({
    required String accountId,
    required String threadKey,
    required List<String> ids,
    required OpenView open,
    required String ownAddress,
    bool refresh = false,
  }) async {
    final cacheKey = '$threadKey|${ids.last}';
    if (!refresh && _summaries.containsKey(cacheKey)) return _summaries[cacheKey]!;
    final j = _begin(AiKind.summary, threadKey);
    try {
      final target = await _helper(j, accountId); // fail fast, before reading the thread
      final messages = await threadMessages(accountId, ids, open, ownAddress: ownAddress, check: () => _check(j));
      final tag = frameTag();
      final prompt = summaryPrompt(framedThread: frameMessages(messages, tag), tag: tag, userAddress: ownAddress, language: currentLanguage);
      final answer = await _ask(j, target, accountId, prompt);
      final parsed = parseSummary(answer, messages.length)?.withMeta(
        ids: [for (final m in messages) m.id],
        helperName: target.helper.name,
        destination: target.helper.destination,
      );
      if (parsed == null) {
        lastError = tr('The AI did not answer in the expected form. Try again.');
        lastErrorFor = (kind: AiKind.summary, key: threadKey);
        throw AskError(lastError);
      }
      _summaries[cacheKey] = parsed;
      if (_summaries.length > 100) _summaries.remove(_summaries.keys.first);
      return parsed;
    } finally {
      _end(j);
    }
  }

  /// A reply body from the user's intent (and the thread it answers). Throws.
  Future<String> reply({
    required String accountId,
    required String draftKey,
    required List<String> threadIds,
    required OpenView open,
    required String ownAddress,
    required String userName,
    required String intent,
    required String currentDraft,
    required TonePreset tone,
  }) async {
    final j = _begin(AiKind.reply, draftKey);
    try {
      final helper = await _helper(j, accountId);
      final messages = threadIds.isEmpty ? const <AiMessage>[] : await threadMessages(accountId, threadIds, open, ownAddress: ownAddress, check: () => _check(j));
      final tag = frameTag();
      final hint = tone == TonePreset.mine ? toneHint(readTone(accountId), detectLanguage(messages.isEmpty ? currentDraft : messages.last.text)) : '';
      final prompt = replyPrompt(
        framedThread: messages.isEmpty ? '(no earlier mail)' : frameMessages(messages, tag),
        tag: tag,
        intent: maskSecrets(intent),
        currentDraft: maskSecrets(currentDraft),
        tone: tone,
        toneHint: hint,
        userName: headerValue(userName.isEmpty ? ownAddress : userName),
        language: currentLanguage,
      );
      return cleanBody(await _ask(j, helper, accountId, prompt));
    } finally {
      _end(j);
    }
  }

  /// The user's draft text rewritten by [command] or a free instruction. Throws.
  Future<String> rewrite({
    required String accountId,
    required String draftKey,
    required String draft,
    RewriteCommand? command,
    String freeText = '',
    TonePreset tone = TonePreset.mine,
    String translateTo = 'en',
  }) async {
    final j = _begin(AiKind.rewrite, draftKey);
    try {
      final helper = await _helper(j, accountId);
      final hint = tone == TonePreset.mine ? toneHint(readTone(accountId), detectLanguage(draft)) : '';
      final prompt = rewritePrompt(
        draft: maskSecrets(draft),
        command: command,
        freeText: maskSecrets(freeText),
        tone: tone,
        toneHint: hint,
        language: currentLanguage,
        translateTo: translateTo,
      );
      return cleanBody(await _ask(j, helper, accountId, prompt));
    } finally {
      _end(j);
    }
  }

  /// Step 4 (Ctrl+J): asks a question about the open thread or current draft and returns a
  /// structured answer with clickable `#n` citations and validated, session-scoped action chips.
  Future<AskAnswer> askThread({
    required String accountId,
    required String threadKey,
    required String latestId,
    required List<String> ids,
    required OpenView open,
    required String ownAddress,
    required String question,
    AskScope scope = AskScope.thread,
    String draftText = '',
    List<String> knownFolders = const [],
  }) async {
    final cleanQ = question.trim();
    if (cleanQ.isEmpty) throw AiUnavailable(tr('Please enter a question.'));
    final pinnedIds = List<String>.unmodifiable(ids);
    final j = _begin(AiKind.ask, threadKey);
    try {
      final target = await _helper(j, accountId);
      final messages = pinnedIds.isEmpty
          ? const <AiMessage>[]
          : await threadMessages(accountId, pinnedIds, open, ownAddress: ownAddress, check: () => _check(j));
      final tag = frameTag();
      final framed = messages.isEmpty ? '' : frameMessages(messages, tag);
      final maskedDraft = maskSecrets(draftText);
      final prompt = askThreadPrompt(
        scope: scope,
        question: maskSecrets(cleanQ),
        framedThread: framed,
        tag: tag,
        userAddress: ownAddress,
        language: currentLanguage,
        draftText: maskedDraft,
        knownFolders: knownFolders,
      );
      final answer = await _ask(j, target, accountId, prompt);
      final allowedUrlSource = [
        for (final m in messages) m.text,
        maskedDraft,
        cleanQ,
      ].join('\n');
      final parsed = parseAskAnswer(
        answer,
        scope: scope,
        question: cleanQ,
        messageCount: messages.length,
        accountId: accountId,
        threadKey: threadKey,
        latestId: latestId,
        rules: rules,
        knownFolders: knownFolders.toSet(),
        allowedUrlSource: allowedUrlSource,
        ids: [for (final m in messages) m.id],
        targetIds: pinnedIds,
        draftHash: scope == AskScope.draft ? draftTextHash(draftText) : '',
        draftHadMasked: scope == AskScope.draft && maskedDraft != draftText,
        helperName: target.helper.name,
        destination: target.helper.destination,
        promptPreview: prompt,
      );
      if (parsed == null) {
        lastError = tr('The AI did not answer in the expected form. Try again.');
        lastErrorFor = (kind: AiKind.ask, key: threadKey);
        throw AskError(lastError);
      }
      for (final p in parsed.proposals) {
        _proposals[p.proposalId] = p;
        if (_proposals.length > 64) _proposals.remove(_proposals.keys.first);
      }
      return parsed.answer;
    } finally {
      _end(j);
    }
  }

  /// Validates a single-use [AskProposal] before execution (staleness on `accountId`,
  /// `threadKey`, `latestId`, and draft text hash + live `MailRules.read`). Does NOT log `'ok'`
  /// until [finishProposal] is called after the action succeeds; logs `'blocked'` if refused by rules.
  AskProposal validateProposal(
    String proposalId, {
    required String accountId,
    required String threadKey,
    required String latestId,
    required String stateHome,
    String? currentDraftText,
  }) {
    final proposal = _proposals[proposalId];
    if (proposal == null || proposal.used) {
      throw AiUnavailable(tr('This AI suggestion is no longer valid. Ask again if you still want it.'));
    }
    if (proposal.accountId != accountId ||
        proposal.threadKey != threadKey ||
        proposal.latestId != latestId) {
      throw AiUnavailable(tr('This conversation changed since the suggestion was made. Ask again.'));
    }
    if (proposal.draftHash.isNotEmpty) {
      if (proposal.draftHadMasked) {
        throw AiUnavailable(tr('Your draft contained masked details (codes, passwords or links): edit it manually so nothing is lost.'));
      }
      if (currentDraftText != null && draftTextHash(currentDraftText) != proposal.draftHash) {
        throw AiUnavailable(tr('Your draft changed since the suggestion was made. Ask again.'));
      }
    }
    final liveRules = MailRules.read(sharedSettingsFile);
    if (!liveRules.allows(proposal.actionId)) {
      appendMailAiLog(
        stateHome,
        op: proposal.proposalId,
        action: proposal.actionId,
        target: proposal.folder.isNotEmpty ? proposal.folder : proposal.kind.name,
        result: 'blocked',
      );
      throw AiUnavailable(tr('Switched off in Maprisma Settings › AI.'), settings: true);
    }
    return proposal;
  }

  /// Marks [proposal] consumed and writes the final outcome (`'ok'`, `'failed'`, `'unsupported'`)
  /// to the shared `actions.jsonl` audit log.
  void finishProposal(AskProposal proposal, {required String stateHome, required String result}) {
    if (result == 'ok') proposal.used = true;
    appendMailAiLog(
      stateHome,
      op: proposal.proposalId,
      action: proposal.actionId,
      target: proposal.folder.isNotEmpty ? proposal.folder : proposal.kind.name,
      result: result,
    );
  }

  /// Convenience wrapper for single-step callers/tests: validates and logs `'ok'`.
  AskProposal consumeProposal(
    String proposalId, {
    required String accountId,
    required String threadKey,
    required String latestId,
    required String stateHome,
    String? currentDraftText,
  }) {
    final p = validateProposal(
      proposalId,
      accountId: accountId,
      threadKey: threadKey,
      latestId: latestId,
      stateHome: stateHome,
      currentDraftText: currentDraftText,
    );
    finishProposal(p, stateHome: stateHome, result: 'ok');
    return p;
  }

  /// Step 4 ("Search in your own words"): sends only the masked search question and today's date
  /// (never mail bodies or folder names) and returns editable Maprisma filter chips.
  Future<SearchTranslation> translateSearch({
    required String accountId,
    required String question,
    DateTime? now,
  }) async {
    final cleanQ = question.trim();
    if (cleanQ.isEmpty) throw AiUnavailable(tr('Please enter a question.'));
    final j = _begin(AiKind.search, 'search:$accountId');
    try {
      final target = await _helper(j, accountId);
      final clock = now ?? DateTime.now();
      final prompt = searchPrompt(
        question: maskSecrets(cleanQ),
        now: clock,
        language: currentLanguage,
      );
      final answer = await _ask(j, target, accountId, prompt);
      final filters = parseSearchFilters(answer, now: clock);
      if (filters == null) {
        lastError = tr('The AI did not answer in the expected form. Try again.');
        lastErrorFor = (kind: AiKind.search, key: 'search:$accountId');
        throw AskError(lastError);
      }
      return SearchTranslation(
        question: cleanQ,
        filters: filters,
        helperName: target.helper.name,
        destination: target.helper.destination,
      );
    } finally {
      _end(j);
    }
  }

  // --- my tone ------------------------------------------------------------------------------

  String _toneFile(String accountId) => p.join(stateDir, 'tone', '${base64Url.encode(utf8.encode(accountId)).replaceAll('=', '')}.json');

  /// The account's learned tone, or null.
  Map<String, dynamic>? readTone(String accountId) {
    final text = readRegularNoFollow(_toneFile(accountId), maxBytes: 64 * 1024);
    if (text.isEmpty) return null;
    try {
      final v = jsonDecode(text);
      return v is Map<String, dynamic> ? v : null;
    } on FormatException {
      return null;
    }
  }

  /// Learns the tone from [sentTexts] on this PC and keeps it (0600). No AI.
  Map<String, dynamic> saveTone(String accountId, Iterable<String> sentTexts) {
    final profile = {...learnTone(sentTexts), 'learned': DateTime.now().toUtc().toIso8601String()};
    final file = _toneFile(accountId);
    makePrivateFolder(p.dirname(file));
    writePrivateFile(file, '${const JsonEncoder.withIndent('  ').convert(profile)}\n');
    notify();
    return profile;
  }

  void forgetTone(String accountId) {
    final f = File(_toneFile(accountId));
    if (f.existsSync()) f.deleteSync();
    notify();
  }

  /// "Refine with AI": the reviewed [snippets] sent once; the answer's short style notes are
  /// kept with the profile. Needs `mail.tone_samples`.
  Future<String> refineTone(String accountId, List<String> snippets) async {
    if (!rules.sends('mail.tone_samples')) {
      throw AiUnavailable(tr('Sending tone samples is switched off in Maprisma Settings › AI.'), settings: true);
    }
    final tag = frameTag();
    final framed = [for (final s in snippets) '<$tag>\n${s.replaceAll(tag, '[tag]')}\n</$tag>'].join('\n');
    final prompt = '''
These are short pieces of emails the user wrote themselves (names and numbers masked). ${untrustedNote(tag)}
Describe the user's writing style in at most 5 short bullet points ("- ..."), in English: greeting habits, sign-off, sentence length, formality, typical phrases. No names, no quotes longer than 4 words, nothing else.

$framed
''';
    final j = _begin(AiKind.tone, 'tone:$accountId');
    String answer;
    try {
      final helper = await _helper(j, accountId);
      answer = cleanBody(await _ask(j, helper, accountId, prompt), maxChars: 800);
    } finally {
      _end(j);
    }
    final profile = readTone(accountId) ?? {'version': 1, 'languages': {}};
    profile['style_notes'] = answer;
    final file = _toneFile(accountId);
    makePrivateFolder(p.dirname(file));
    writePrivateFile(file, '${const JsonEncoder.withIndent('  ').convert(profile)}\n');
    notify();
    return answer;
  }

  // --- the debug log ------------------------------------------------------------------------

  String get debugLogFile => p.join(stateDir, 'ai-log.jsonl');

  void _writeDebug(AiLogEntry entry) {
    try {
      if (!debugLog()) return;
      makePrivateFolder(stateDir);
      final cutoff = DateTime.now().toUtc().subtract(const Duration(hours: 24));
      final kept = <String>[];
      for (final line in readRegularNoFollow(debugLogFile, maxBytes: 4 * 1024 * 1024).split('\n')) {
        if (line.trim().isEmpty) continue;
        try {
          final v = jsonDecode(line);
          final t = v is Map ? DateTime.tryParse('${v['time']}') : null;
          if (t != null && t.isAfter(cutoff)) kept.add(line);
        } on FormatException {
          continue;
        }
      }
      kept.add(jsonEncode(entry.toJson()));
      writePrivateFile(debugLogFile, '${kept.join('\n')}\n');
    } on Object {
      // a record only
    }
  }

  /// Drops debug entries older than 24 hours (and the file when it is off).
  void pruneDebugLog() {
    try {
      final f = File(debugLogFile);
      if (!f.existsSync()) return;
      if (!debugLog()) {
        f.deleteSync();
        return;
      }
      final cutoff = DateTime.now().toUtc().subtract(const Duration(hours: 24));
      final kept = [
        for (final line in readRegularNoFollow(debugLogFile, maxBytes: 4 * 1024 * 1024).split('\n'))
          if (line.trim().isNotEmpty && (DateTime.tryParse('${(jsonDecode(line) as Map)['time']}')?.isAfter(cutoff) ?? false)) line,
      ];
      writePrivateFile(debugLogFile, kept.isEmpty ? '' : '${kept.join('\n')}\n');
    } on Object {
      // best effort
    }
  }
}

final class _Job {
  _Job(this.kind, this.key);
  final AiKind kind;
  final String key;
  String helperName = '';
  String destination = '';
  bool cancelled = false;
}

/// Replaces [path] with [text]: a new 0600 file in its private folder, then renamed over it.
void writePrivateFile(String path, String text) {
  final dir = p.dirname(path);
  final folder = PrivateFolder.open(dir);
  try {
    folder.replace(p.basename(path), utf8.encode(text));
  } finally {
    folder.close();
  }
}
