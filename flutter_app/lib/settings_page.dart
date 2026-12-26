import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_ui/settings.dart';
import 'package:maprisma_ui/update.dart';

import 'ai_widgets.dart';
import 'app_look.dart';
import 'attachments.dart';
import 'labels.dart';
import 'services.dart';
import 'skin.dart';
import 'spam_widgets.dart';
import 'theme.dart';

/// Maprisma Mail's settings: the family's Window section (Language, Corners, F12), reading and
/// sending, the accounts (add, remove), and About with omamail's credit.
class MailSettingsPage extends StatelessWidget {
  const MailSettingsPage({super.key, required this.services, required this.settings, required this.onSetting, required this.onAddAccount, required this.onBack, required this.onRemoved, this.updater});
  final MailServices services;
  final Map<String, dynamic> settings;
  final void Function(String key, Object? value) onSetting;
  final VoidCallback onAddAccount, onBack;
  final ValueChanged<String> onRemoved;
  final Updater? updater;

  Future<void> _remove(BuildContext context, MailAccount account) async {
    var deleteSecret = !services.omamailInstalled;
    final oauth = account.provider == 'gmail' || account.provider == 'outlook';
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(trf('Remove {0}?', [account.email])),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('The mail stays on the server. Maprisma Mail forgets the account and its cached messages.')),
                const SizedBox(height: AppSpace.md),
                CheckboxListTile(
                  key: const ValueKey('remove-secret'),
                  contentPadding: EdgeInsets.zero,
                  value: deleteSecret,
                  onChanged: (v) => setState(() => deleteSecret = v ?? false),
                  title: Text(oauth ? tr('Also sign out: delete the saved sign-in from the keyring') : tr('Also delete the saved password from the keyring')),
                  subtitle: services.omamailInstalled ? Text(tr('omamail is installed too and uses the same keyring entry for this address: leave it to keep omamail signed in.')) : null,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
            FilledButton(
              key: const ValueKey('remove-confirm'),
              style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error, foregroundColor: Theme.of(context).colorScheme.onError),
              onPressed: () => Navigator.pop(context, true),
              child: Text(tr('Remove')),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      await services.setup.remove(account.id, deleteSecret: deleteSecret);
      onRemoved(account.id);
    } on SetupProblem catch (p) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(setupProblemText(p.code))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final mail = services.mail;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WindowHeader(title: tr('Settings'), tr: tr, onBack: onBack, backKey: const ValueKey('settings-back')),
        Expanded(
          child: SettingsPage(
            title: '',
            children: [
              SettingsSection(
                title: tr('Window'),
                children: [
                  SettingsChoice<String>(
                    key: const ValueKey('settings-language'),
                    title: tr('Language'),
                    value: settings['language'] as String? ?? 'auto',
                    choices: [
                      ('auto', trf('System ({0})', [languageNames[systemLanguage(Platform.environment)]])),
                      for (final e in languageNames.entries) (e.key, e.value),
                    ],
                    onChanged: (v) => onSetting('language', v),
                  ),
                  SettingsChoice<String>(
                    key: const ValueKey('settings-corners'),
                    title: tr('Corners'),
                    value: settings['corners'] as String? ?? 'desktop',
                    choices: [
                      ('desktop', tr('Like the desktop')),
                      ('slight', trf('Slightly rounded ({0} px)', [slightRadius])),
                      ('rounded', trf('Rounded ({0} px)', [roundedRadius])),
                      ('square', tr('Square')),
                    ],
                    onChanged: (v) => onSetting('corners', v),
                  ),
                  SettingsChoice<String>(
                    key: const ValueKey('settings-skin'),
                    title: tr('App skin'),
                    description: tr('Visual accent for cards and borders; Native keeps your desktop theme untouched.'),
                    value: normalizeAppSkin(settings[skinKey] as String?),
                    choices: [for (final id in perAppSkins) (id, skinLabel(id, tr))],
                    leading: skinSwatchDot,
                    onChanged: (v) => onSetting(skinKey, v),
                  ),
                  SettingsToggle(
                    key: const ValueKey('settings-screenshot-key'),
                    title: tr('F12 saves a screenshot'),
                    description: tr('A picture of this window goes to ~/Pictures/Maprisma Mail; then you can add a note about what is wrong, saved next to it.'),
                    value: settings['screenshot_key'] != false,
                    onChanged: (v) => onSetting('screenshot_key', v),
                  ),
                ],
              ),
              SettingsSection(
                title: tr('Reading and sending'),
                children: [
                  SettingsChoice<String>(
                    key: const ValueKey('settings-reader-mode'),
                    title: tr('Show messages as'),
                    value: settings['reader_mode'] as String? ?? 'reading',
                    choices: [('reading', tr('Reading')), ('original', tr('Original')), ('plain', tr('Plain'))],
                    onChanged: (v) => onSetting('reader_mode', v),
                  ),
                  SettingsChoice<int>(
                    key: const ValueKey('settings-undo'),
                    title: tr('Undo send'),
                    description: tr('How long a sent message waits in the outbox; Alt+Z takes it back.'),
                    value: settings['undo_seconds'] as int? ?? 10,
                    choices: [for (final s in const [0, 5, 10, 20, 30, 60]) (s, s == 0 ? tr('Off') : trf('{0} seconds', [s]))],
                    onChanged: (v) => onSetting('undo_seconds', v),
                  ),
                  SettingsChoice<int>(
                    key: const ValueKey('settings-check'),
                    title: tr('Check for mail'),
                    description: tr('IMAP accounts also hear about new mail at once (IDLE).'),
                    value: settings['check_seconds'] as int? ?? 120,
                    choices: [for (final s in const [60, 120, 300, 900, 1800]) (s, s == 60 ? tr('Every minute') : trf('Every {0} minutes', [s ~/ 60]))],
                    onChanged: (v) => onSetting('check_seconds', v),
                  ),
                  if (!Platform.isWindows)
                    SettingsToggle(
                      key: const ValueKey('settings-keep-running'),
                      title: tr('Keep checking for mail when the window is closed'),
                      description: tr('Closing the window only hides it, and Maprisma Mail starts hidden when you log in, so the bar icon shows new mail. Ctrl+Q ends it (on KDE and Hyprland also Quit Maprisma Mail in the bar icon\'s menu).'),
                      value: settings['keep_running'] != false,
                      onChanged: (v) => onSetting('keep_running', v),
                    ),
                ],
              ),
              _attachmentsSection(context),
              SpamSettingsSection(
                mail: mail,
                settings: settings,
                onSetting: onSetting,
                filter: services.spamFilter,
              ),
              if (services.ai != null) _aiSection(context, services.ai!),
              SettingsSection(
                title: tr('Accounts'),
                note: tr('Passwords and sign-ins are kept in the keyring (Secret Service), never in a file; only a Google client’s ID and secret are in a private file.'),
                children: [
                  for (final a in mail.accounts)
                    SettingsItem(
                      key: ValueKey('settings-account-${a.id}'),
                      leading: Icon(switch (a.provider) { 'jmap' => Icons.cloud_outlined, 'gmail' || 'outlook' => Icons.login, _ => Icons.alternate_email }, size: 20, color: scheme.onSurfaceVariant),
                      title: a.title,
                      description: [providerName(a.provider), if (a.label.isNotEmpty) a.email, if (a.senderName.isNotEmpty) a.senderName].join(' · '),
                      trailing: TextButton(
                        key: ValueKey('remove-${a.id}'),
                        style: TextButton.styleFrom(foregroundColor: scheme.error),
                        onPressed: () => _remove(context, a),
                        child: Text(tr('Remove…')),
                      ),
                    ),
                  SettingsItem(
                    title: tr('Add an account'),
                    leading: Icon(Icons.person_add_alt, size: 20, color: scheme.onSurfaceVariant),
                    onTap: onAddAccount,
                    trailing: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
              if (updater != null)
                UpdateSettingsSection(
                  updater: updater!,
                  language: currentLanguage,
                ),
              WindowsTraySettingsSection(
                language: currentLanguage,
                appTitle: 'Maprisma Mail',
              ),
              SettingsSection(
                title: tr('About'),
                children: [
                  SettingsItem(title: tr('Maprisma Mail'), description: tr('Mail for COSMIC, KDE and Hyprland, in the Maprisma family.')),
                  SettingsItem(
                    title: tr('Built on omamail'),
                    description: trf('The mail backend is omamail {0} by Jason Lee (huacnlee), MIT licence, used unchanged: github.com/huacnlee/omamail', [services.backendVersion.isEmpty ? '0.11.0' : services.backendVersion]),
                  ),
                  if (services.backend != null)
                    SettingsItem(title: tr('Backend'), description: errorOrState(services.backend!.state)),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _attachmentsSection(BuildContext context) {
    final apps = attachmentAppsFromSettings(settings);
    final sortedKeys = apps.keys.toList()..sort();
    final scheme = Theme.of(context).colorScheme;
    void save(String typeKey, AttachmentApp? app) {
      final next = Map<String, AttachmentApp>.from(apps);
      if (app == null) {
        next.remove(typeKey);
      } else {
        next[typeKey] = app;
      }
      onSetting('attachment_apps', attachmentAppsToSettings(next));
    }

    Future<void> change(String typeKey, AttachmentApp current) async {
      final choice = await showAttachmentAppDialog(
        context,
        typeKey: typeKey,
        current: current,
        discoverApps: services.discoverApps,
        saveOnly: true,
      );
      if (choice == null) return;
      save(typeKey, choice.app);
    }

    return SettingsSection(
      title: tr('Attachments'),
      note: tr('Choose which app opens each attachment file type. You can also set this from any attachment\'s menu via Open with….'),
      children: [
        if (sortedKeys.isEmpty)
          SettingsItem(
            key: const ValueKey('settings-attachment-apps-empty'),
            leading: Icon(Icons.attach_file, size: 20, color: scheme.onSurfaceVariant),
            title: tr('Using desktop defaults for all file types'),
            description: tr('Open an attachment\'s menu and choose Open with… to pick a different app for that type.'),
          )
        else
          for (final typeKey in sortedKeys)
            SettingsItem(
              key: ValueKey('settings-attachment-app-$typeKey'),
              leading: Icon(fileIcon('', typeKey), size: 20, color: scheme.onSurfaceVariant),
              title: typeKey,
              description: '${apps[typeKey]!.name} · ${apps[typeKey]!.exec}',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    key: ValueKey('settings-attachment-app-change-$typeKey'),
                    onPressed: () => unawaited(change(typeKey, apps[typeKey]!)),
                    child: Text(tr('Change…')),
                  ),
                  IconButton(
                    key: ValueKey('settings-attachment-app-reset-$typeKey'),
                    tooltip: tr('Reset to system default'),
                    onPressed: () => save(typeKey, null),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  Widget _aiSection(BuildContext context, MailAi ai) {
    final rules = ai.rules;
    final modes = Map<String, Object?>.from(settings['ai_accounts'] as Map? ?? const {});
    final mail = services.mail;
    return SettingsSection(
      title: tr('AI'),
      note: tr('AI only runs when you ask (Shift+S, Ctrl+/). Mail is cleaned first: hidden text, quotes and signatures removed, codes, passwords, card numbers and link tokens masked.'),
      children: [
        SettingsItem(
          key: const ValueKey('settings-ai-helper'),
          title: tr('AI helper'),
          description: services.settings.aiAccountSetting('') == aiSettingsUnreadable
              ? tr('Maprisma Mail’s settings (~/.config/maprisma-mail/settings.json) can’t be read: no mail goes to an AI until they can.')
              : rules.broken
              ? tr('The Ask AI rules in Maprisma Settings cannot be read: no mail goes to an AI until they can.')
              : !rules.online
                  ? tr('Use online AI helpers is off in Maprisma Settings › AI: mail goes only to helpers you approved in Settings › AI in Maprisma Mail.')
                  : tr('The one chosen in Maprisma Settings › AI, shared by every Maprisma app. Mail goes to a helper only after you approved it here.'),
          trailing: TextButton(key: const ValueKey('settings-ai-open'), onPressed: openAiRules, child: Text(tr('Open'))),
        ),
        for (final a in mail.accounts)
          SettingsChoice<String>(
            key: ValueKey('settings-ai-account-${a.id}'),
            title: trf('AI for {0}', [a.title]),
            // 0.10.2's 'local' is shown (and works) as 'approved'; its approvals start empty
            value: switch (modes[a.id]) { 'off' => 'off', 'local' || 'approved' => 'approved', _ => 'helper' },
            choices: [('helper', tr('AI helper (asks before the first mail to it)')), ('approved', tr('Only helpers I approved')), ('off', tr('Off'))],
            onChanged: (v) => onSetting('ai_accounts', {...modes, a.id: v}),
          ),
        SettingsChoice<String>(
          key: const ValueKey('settings-ai-tone'),
          title: tr('Tone of AI drafts'),
          value: settings['ai_tone'] as String? ?? 'mine',
          choices: [('mine', tr('My tone')), ('direct', tr('Direct')), ('warm', tr('Warm')), ('formal', tr('Formal'))],
          onChanged: (v) => onSetting('ai_tone', v),
        ),
        _ApprovalsRow(ai: ai),
        if (mail.account != null) _ToneRow(key: ValueKey('settings-tone-${mail.account!.id}'), ai: ai, mail: mail, account: mail.account!),
        SettingsToggle(
          key: const ValueKey('settings-ai-debug'),
          title: tr('Keep a debug log for 24 hours'),
          description: tr('The exact prompts, in ~/.local/state/maprisma-mail/ai-log.jsonl (only you can read it). Off: they stay in memory and are gone when Mail closes.'),
          value: settings['ai_debug_log'] == true,
          onChanged: (v) {
            onSetting('ai_debug_log', v);
            if (!v) ai.pruneDebugLog();
          },
        ),
      ],
    );
  }

  String errorOrState(BackendState s) => s.ready ? trf('Running (omamail {0})', [s.version]) : errorText(s.reason.isEmpty ? 'backend_unavailable' : s.reason);
}

/// "My tone" of the active account: learn it from sent mail (on this PC), forget it, or refine
/// it once with AI after reviewing the snippets.
class _ToneRow extends StatefulWidget {
  const _ToneRow({super.key, required this.ai, required this.mail, required this.account});
  final MailAi ai;
  final MailController mail;
  final MailAccount account;
  @override
  State<_ToneRow> createState() => _ToneRowState();
}

class _ToneRowState extends State<_ToneRow> {
  bool busy = false;
  String error = '';

  String describe(Map<String, dynamic>? t) {
    final langs = t?['languages'];
    if (langs is! Map || langs.isEmpty) return tr('Not learned yet: Learn reads your sent mail on this PC (no AI) and keeps only greetings, sign-offs, length and form of address.');
    final parts = <String>[];
    for (final e in langs.entries) {
      final v = e.value as Map;
      final g = (v['greetings'] as List?)?.firstOrNull;
      final s = (v['signoffs'] as List?)?.firstOrNull;
      parts.add('${languageNames[e.key] ?? e.key}: ${[?g, ?s, trf('about {0} words', [v['median_words']])].join(' · ')}');
    }
    if (t?['style_notes'] is String) parts.add(tr('refined with AI'));
    return parts.join('  ·  ');
  }

  Future<void> learn() async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final texts = await widget.mail.sentTexts(widget.account.id);
      widget.ai.saveTone(widget.account.id, texts);
      if (texts.isEmpty) error = tr('No sent mail found.');
    } on Object catch (e) {
      error = aiErrorText(e).text;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> refine() async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final snippets = toneSnippets(await widget.mail.sentTexts(widget.account.id));
      if (!mounted) return;
      if (snippets.isEmpty) {
        error = tr('No sent mail found.');
        return;
      }
      final next = await widget.ai.nextHelper(widget.account.id);
      if (!mounted) return;
      final chosen = await reviewToneSnippets(context, snippets, helper: next);
      if (chosen == null || !mounted) return;
      await withApproval(context, widget.ai, () => widget.ai.refineTone(widget.account.id, chosen));
    } on Object catch (e) {
      error = aiErrorText(e).text;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tone = widget.ai.readTone(widget.account.id);
    return SettingsItem(
      title: trf('My tone ({0})', [widget.account.title]),
      description: error.isNotEmpty ? error : describe(tone),
      trailing: busy
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
          : Wrap(spacing: AppSpace.xs, children: [
              TextButton(key: const ValueKey('tone-learn'), onPressed: learn, child: Text(tone == null ? tr('Learn') : tr('Learn again'))),
              if (tone != null) TextButton(key: const ValueKey('tone-refine'), onPressed: refine, child: Text(tr('Refine with AI…'))),
              if (tone != null)
                TextButton(
                  key: const ValueKey('tone-forget'),
                  onPressed: () => setState(() => widget.ai.forgetTone(widget.account.id)),
                  child: Text(tr('Forget')),
                ),
            ]),
    );
  }
}

/// Settings › AI › Approved helpers: every ready helper with where mail to it goes and the
/// forwarding warning; Approve… asks (as before the first mail), Take back revokes.
class _ApprovalsRow extends StatefulWidget {
  const _ApprovalsRow({required this.ai});
  final MailAi ai;
  @override
  State<_ApprovalsRow> createState() => _ApprovalsRowState();
}

class _ApprovalsRowState extends State<_ApprovalsRow> {
  List<({ReadyHelper helper, bool approved})>? list;

  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  Future<void> load() async {
    final l = await widget.ai.approvalList();
    if (mounted) setState(() => list = l);
  }

  @override
  Widget build(BuildContext context) {
    final l = list;
    return Column(
      key: const ValueKey('settings-ai-approvals'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsItem(
          title: tr('Approved helpers'),
          description: l == null
              ? tr('Looking for helpers…')
              : l.isEmpty
              ? tr('No AI helper is installed and signed in (Maprisma Settings › AI).')
              : tr('Mail goes only to a helper you approved here, and only when you ask.'),
        ),
        for (final e in l ?? const <({ReadyHelper helper, bool approved})>[])
          SettingsItem(
            key: ValueKey('settings-ai-approval-${e.helper.id}-${e.approved ? 'approved' : 'ready'}'),
            title: e.helper.name,
            description: '${trf('Sends to {0}.', [e.helper.destination])} ${forwardWarning(e.helper.name)}',
            trailing: e.approved
                ? TextButton(
                    key: ValueKey('settings-ai-revoke-${e.helper.id}'),
                    onPressed: () {
                      widget.ai.revoke(e.helper.id);
                      unawaited(load());
                    },
                    child: Text(tr('Take back')),
                  )
                : TextButton(
                    key: ValueKey('settings-ai-approve-${e.helper.id}'),
                    onPressed: () async {
                      await approveHelper(context, widget.ai, e.helper);
                      unawaited(load());
                    },
                    child: Text(tr('Approve…')),
                  ),
          ),
      ],
    );
  }
}
