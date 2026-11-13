import 'dart:io';

import 'package:flutter/material.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'app_look.dart';
import 'labels.dart';
import 'services.dart';
import 'settings_widgets.dart';
import 'theme.dart';

/// Maprisma Mail's settings: the family's Window section (Language, Corners, F12), reading and
/// sending, the accounts (add, remove), and About with omamail's credit.
class MailSettingsPage extends StatelessWidget {
  const MailSettingsPage({super.key, required this.services, required this.settings, required this.onSetting, required this.onAddAccount, required this.onBack, required this.onRemoved});
  final MailServices services;
  final Map<String, dynamic> settings;
  final void Function(String key, Object? value) onSetting;
  final VoidCallback onAddAccount, onBack;
  final ValueChanged<String> onRemoved;

  Future<void> _remove(BuildContext context, MailAccount account) async {
    var deleteSecret = !services.omamailInstalled;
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
                  title: Text(tr('Also delete the saved password from the keyring')),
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
                ],
              ),
              SettingsSection(
                title: tr('Accounts'),
                note: tr('Passwords are kept in the keyring (Secret Service), never in a file.'),
                children: [
                  for (final a in mail.accounts)
                    SettingsItem(
                      key: ValueKey('settings-account-${a.id}'),
                      leading: Icon(a.provider == 'jmap' ? Icons.cloud_outlined : Icons.alternate_email, size: 20, color: scheme.onSurfaceVariant),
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

  String errorOrState(BackendState s) => s.ready ? trf('Running (omamail {0})', [s.version]) : errorText(s.reason.isEmpty ? 'backend_unavailable' : s.reason);
}
