/// Mail's AI (docs/proposal.md, "AI: rules"): every call is started by the user, runs in the
/// background, can be cancelled, is cancelled when another thread opens, and a summary is cached
/// per thread and latest message. The helper is the shared one (Maprisma Settings › AI) or a
/// local model, as the account's switch and the shared rules (mail_rules.dart) allow.
///
/// The AI log keeps the exact prompts **in memory**; the optional debug log (setting
/// `ai_debug_log`) keeps them for 24 hours in `~/.local/state/maprisma-mail/ai-log.jsonl` (0600).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/ai.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import '../i18n.dart';
import '../notifier.dart';
import 'ask_ai.dart';
import 'mail_rules.dart';
import 'prompts.dart';
import 'sanitize.dart';
import 'tone.dart';

/// What an AI job does.
enum AiKind { summary, reply, rewrite, tone }

/// One entry of the AI log.
final class AiLogEntry {
  AiLogEntry({required this.kind, required this.helperId, required this.helperName, required this.accountId, required this.prompt, required this.local}) : time = DateTime.now();
  final DateTime time;
  final AiKind kind;
  final String helperId, helperName, accountId, prompt;
  final bool local;
  String result = 'running';
  int answerBytes = 0;
  int get promptBytes => utf8.encode(prompt).length;

  Map<String, dynamic> toJson() => {
        'time': time.toUtc().toIso8601String(),
        'kind': kind.name,
        'helper': helperId,
        'account': accountId,
        'local': local,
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

// "Local" is maprisma-kit 0.3.3's isLocalServerHelperId: only a llama-server (`llama:`) or LM
// Studio (`lmstudio:`) model server an app talks to itself over loopback. Never Ollama
// (`ollama:`: it can forward a question to a cloud model, and its /api/chat takes a bare model
// name with no local-only switch) and never an AI agent (pi, Hermes, a CLI), whatever model it
// runs (`pi:<provider>/<model>` included). A local-only account (or every account while
// `mail.online` is off) never sends mail to anything else. Maprisma Mail has no direct llama.cpp
// / LM Studio client yet and lists no such server, so these accounts have no AI for now and say
// why (fail closed).

/// A helper that can answer, as the account may use it.
typedef ReadyHelper = ({String id, String name, bool local});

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

  /// The running job: its kind and key (thread or draft) and its helper ('' while it is still
  /// being prepared), else null.
  ({AiKind kind, String key, String helperName})? get running {
    final j = _job;
    return j == null ? null : (kind: j.kind, key: j.key, helperName: j.helperName);
  }

  String lastError = '';
  ({AiKind kind, String key})? lastErrorFor;

  final _summaries = <String, ThreadSummary>{};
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

  /// The helper this account may use now, or why none.
  Future<ReadyHelper> helperFor(String accountId) async {
    final r = rules;
    final mode = effectiveAccountAi(accountAiFrom(accountSetting(accountId)), r);
    if (mode == AccountAi.off) throw AiUnavailable(tr('AI is off for this account (Settings › AI in Maprisma Mail).'));
    // Automatic's order of every Maprisma app (llama-server / LM Studio, then Ollama, AI agents
    // last); resolveSharedHelper below picks in the same order.
    final states = automaticSharedOrder(await helperStatesCached());
    final ready = [
      for (final s in states)
        if (s['installed'] == true && s['signed_in'] == true && (mode == AccountAi.helper || isLocalServerHelperId('${s['id']}'))) s,
    ];
    // A chosen helper is used only while it is ready for this account, never replaced by another
    // one (that could send the mail to an AI the user didn't choose). Checked here, so it holds
    // whichever maprisma-kit resolves the choice.
    // Only a missing file, no helper, "" or "auto" is Automatic: a settings file that can't be
    // read (broken, a link, refused) or a helper this version doesn't know never turns into
    // Automatic (that could send the mail to an AI the user didn't choose).
    final shared = readSharedObject(sharedSettingsFile);
    if (shared == null) {
      throw AiUnavailable(tr('The AI settings of Maprisma Settings can’t be read (~/.config/maprisma-ai/settings.json): nothing is sent to an AI until they can.'), settings: true);
    }
    final raw = shared['helper'];
    if (raw != null && raw != '' && raw != sharedHelperAuto && !validSharedHelperId(raw)) {
      throw AiUnavailable(tr('The AI helper chosen in Maprisma Settings › AI is not one Maprisma Mail knows: choose it again there.'), settings: true);
    }
    final choice = validSharedHelperId(raw) ? raw as String : sharedHelperAuto;
    final readyIds = [for (final s in ready) '${s['id']}'];
    if (choice.isNotEmpty && choice != sharedHelperAuto && !readyIds.contains(choice)) {
      final chosen = states.where((s) => s['id'] == choice).firstOrNull;
      final name = chosen == null ? choice : '${chosen['name']}';
      if (mode == AccountAi.local && chosen != null && chosen['installed'] == true && chosen['signed_in'] == true) {
        throw AiUnavailable(trf('{0}, the AI helper chosen in Maprisma Settings › AI, is not a local model server, and this account may only use one.', [name]), settings: true);
      }
      throw AiUnavailable(trf('{0}, the AI helper chosen in Maprisma Settings › AI, is not available.', [name]), settings: true);
    }
    if (ready.isEmpty) {
      if (mode == AccountAi.local) {
        throw AiUnavailable(
          r.online
              ? tr('This account may only use a local model server (llama.cpp or LM Studio, talked to by Maprisma Mail itself), and Maprisma Mail has no such connection yet, so it has no AI for now. Ollama and AI agents such as pi or Hermes never count as local: they can pass a question on to a cloud model.')
              : tr('Sending mail to online AI is switched off in Maprisma Settings › AI. Only a local model server (llama.cpp or LM Studio, talked to by Maprisma Mail itself) could be used, and Maprisma Mail has no such connection yet, so there is no AI for now. Ollama and AI agents such as pi or Hermes never count as local: they can pass a question on to a cloud model.'),
          settings: !r.online,
        );
      }
      throw AiUnavailable(tr('No AI helper is installed and signed in (Maprisma Settings › AI).'), settings: true);
    }
    final id = resolveSharedHelper(choice, readyIds);
    if (id == null) throw AiUnavailable(tr('No AI helper is installed and signed in (Maprisma Settings › AI).'), settings: true);
    final s = ready.firstWhere((x) => x['id'] == id);
    return (id: id, name: '${s['name']}', local: isLocalServerHelperId(id));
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

  /// Cancels a summary that isn't about [threadKey] (another thread was opened).
  void threadChanged(String? threadKey) {
    final j = _job;
    if (j != null && j.kind == AiKind.summary && j.key != threadKey) cancel();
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

  Future<ReadyHelper> _helper(_Job j, String accountId) async {
    final h = await helperFor(accountId);
    _check(j);
    j.helperName = h.name;
    notify();
    return h;
  }

  /// Sends [prompt] (the last check for a cancel comes right before).
  Future<String> _ask(_Job j, ReadyHelper helper, String accountId, String prompt) async {
    _check(j);
    final entry = AiLogEntry(kind: j.kind, helperId: helper.id, helperName: helper.name, accountId: accountId, prompt: prompt, local: helper.local);
    log.insert(0, entry);
    if (log.length > logMax) log.removeRange(logMax, log.length);
    notify();
    try {
      final answer = askOverride != null ? await askOverride!(helper.id, prompt) : await runner.run(helper.id, prompt);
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
      final helper = await _helper(j, accountId); // fail fast, before reading the thread
      final messages = await threadMessages(accountId, ids, open, ownAddress: ownAddress, check: () => _check(j));
      final tag = frameTag();
      final prompt = summaryPrompt(framedThread: frameMessages(messages, tag), tag: tag, userAddress: ownAddress, language: currentLanguage);
      final answer = await _ask(j, helper, accountId, prompt);
      final parsed = parseSummary(answer, messages.length)?.withIds([for (final m in messages) m.id]);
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
  bool cancelled = false;
}

/// Replaces [path] with [text]: a new 0600 file in its private folder, then renamed over it.
void writePrivateFile(String path, String text) {
  final dir = p.dirname(path);
  makePrivateFolder(dir);
  final folder = PrivateFolder.open(dir);
  final tmp = '.${p.basename(path)}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp';
  try {
    folder.writeNew(tmp, utf8.encode(text));
  } finally {
    folder.close();
  }
  File(p.join(dir, tmp)).renameSync(path);
}
