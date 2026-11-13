import 'dart:io';

import 'package:flutter/material.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'app_look.dart';
import 'labels.dart';
import 'theme.dart';

/// Adding an account: a provider (Gmail by app password, iCloud, Fastmail by JMAP, t-online,
/// any IMAP or JMAP server), the address, the name others see and the password; the servers
/// filled in from the preset and changeable. The password is checked by signing in once, then
/// kept in the keyring (Secret Service), never in a file.
class SetupPage extends StatefulWidget {
  const SetupPage({super.key, required this.setup, required this.onAdded, this.onBack, this.openUrl});
  final AccountSetup setup;
  final ValueChanged<String> onAdded;

  /// Null on the first start (no account yet: nothing to go back to).
  final VoidCallback? onBack;
  final void Function(String url)? openUrl;
  @override
  State<SetupPage> createState() => SetupPageState();
}

class SetupPageState extends State<SetupPage> {
  AccountPreset preset = accountPresets.first;
  final email = TextEditingController(), name = TextEditingController(), secret = TextEditingController();
  final user = TextEditingController(), imapHost = TextEditingController(), imapPort = TextEditingController();
  final smtpHost = TextEditingController(), smtpPort = TextEditingController(), jmapServer = TextEditingController();
  bool advanced = false, busy = false, showSecret = false, _presetChosen = false;
  String problem = '';

  @override
  void initState() {
    super.initState();
    _apply(preset);
    email.addListener(_guess);
  }

  @override
  void dispose() {
    for (final c in [email, name, secret, user, imapHost, imapPort, smtpHost, smtpPort, jmapServer]) {
      c.dispose();
    }
    super.dispose();
  }

  void _apply(AccountPreset p) {
    preset = p;
    imapHost.text = p.imapHost;
    imapPort.text = '${p.imapPort}';
    smtpHost.text = p.smtpHost;
    smtpPort.text = '${p.smtpPort}';
    jmapServer.text = p.jmapServer;
    advanced = p.id == 'imap' || p.id == 'jmap';
  }

  /// Typing an address of a known provider picks its preset (until one is chosen by hand).
  void _guess() {
    if (_presetChosen) return;
    final p = presetForAddress(email.text);
    if (p != null && p.id != preset.id) setState(() => _apply(p));
  }

  void _open(String url) {
    final open = widget.openUrl;
    if (open != null) {
      open(url);
    } else {
      Process.start('xdg-open', [url], mode: ProcessStartMode.detached).ignore();
    }
  }

  Future<void> submit() async {
    if (busy) return;
    final form = AccountForm(
      kind: preset.kind,
      email: email.text.trim(),
      secret: secret.text,
      senderName: name.text.trim(),
      username: user.text.trim(),
      imapHost: imapHost.text.trim(),
      imapPort: int.tryParse(imapPort.text.trim()) ?? 0,
      smtpHost: smtpHost.text.trim(),
      smtpPort: int.tryParse(smtpPort.text.trim()) ?? 0,
      jmapServer: jmapServer.text.trim(),
    );
    final local = formProblem(form);
    if (local != null) {
      setState(() => problem = setupProblemText(local));
      return;
    }
    setState(() {
      busy = true;
      problem = '';
    });
    try {
      final id = await widget.setup.add(form);
      secret.clear();
      if (mounted) widget.onAdded(id);
    } on SetupProblem catch (p) {
      if (mounted) setState(() => problem = setupProblemText(p.code));
    } on Object catch (e) {
      if (mounted) setState(() => problem = setupProblemText('$e'));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    Widget field(String key, String label, TextEditingController c, {String? hint, bool obscure = false, TextInputType? type, Widget? suffix, double? width}) {
      final f = TextField(
        key: ValueKey(key),
        controller: c,
        obscureText: obscure,
        enabled: !busy,
        keyboardType: type,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(labelText: label, hintText: hint, suffixIcon: suffix),
        onSubmitted: (_) => submit(),
      );
      return Padding(padding: const EdgeInsets.only(bottom: AppSpace.sm), child: width == null ? f : SizedBox(width: width, child: f));
    }

    final secretName = tr(preset.passwordName);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WindowHeader(
          title: tr('Add an account'),
          subtitle: tr('Mail by IMAP and SMTP, or JMAP. The password stays in your keyring.'),
          tr: tr,
          onBack: widget.onBack,
          backKey: const ValueKey('setup-back'),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpace.lg),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SectionCard(
                      title: tr('Provider'),
                      child: Wrap(
                        spacing: AppSpace.sm,
                        runSpacing: AppSpace.sm,
                        children: [
                          for (final p in accountPresets)
                            ChoiceChip(
                              key: ValueKey('preset-${p.id}'),
                              label: Text(p.id == 'imap' ? tr('Other (IMAP)') : (p.id == 'jmap' ? tr('Other (JMAP)') : p.name)),
                              selected: p.id == preset.id,
                              showCheckmark: false,
                              onSelected: busy
                                  ? null
                                  : (_) => setState(() {
                                        _presetChosen = true;
                                        _apply(p);
                                        problem = '';
                                      }),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpace.lg),
                    SectionCard(
                      title: tr('Account'),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          field('setup-email', tr('E-mail address'), email, type: TextInputType.emailAddress, hint: 'name@example.org'),
                          field('setup-name', tr('Your name (shown to recipients)'), name),
                          field('setup-secret', secretName, secret,
                              obscure: !showSecret,
                              suffix: IconButton(
                                tooltip: showSecret ? tr('Hide') : tr('Show'),
                                onPressed: () => setState(() => showSecret = !showSecret),
                                icon: Icon(showSecret ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                              )),
                          if (preset.helpText.isNotEmpty || preset.helpUrl.isNotEmpty)
                            Container(
                              key: const ValueKey('setup-help'),
                              padding: const EdgeInsets.all(AppSpace.md),
                              decoration: BoxDecoration(
                                color: scheme.surfaceContainer,
                                borderRadius: BorderRadius.circular(cornerSizes(context).control),
                                border: Border(left: BorderSide(color: scheme.primary, width: 3)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(tr(preset.helpText), style: text.bodySmall),
                                  if (preset.helpUrl.isNotEmpty) ...[
                                    const SizedBox(height: AppSpace.xs),
                                    TextButton.icon(
                                      key: const ValueKey('setup-help-link'),
                                      onPressed: () => _open(preset.helpUrl),
                                      icon: const Icon(Icons.open_in_new, size: 16),
                                      label: Text(trf('Make an {0}…', [secretName.toLowerCase()])),
                                    ),
                                    SelectableText(preset.helpUrl, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                                  ],
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpace.lg),
                    SectionCard(
                      title: preset.kind == AccountKind.imap ? tr('Servers') : tr('Server'),
                      trailing: TextButton(
                        key: const ValueKey('setup-advanced'),
                        onPressed: () => setState(() => advanced = !advanced),
                        child: Text(advanced ? tr('Hide') : tr('Change')),
                      ),
                      child: !advanced
                          ? Text(
                              preset.kind == AccountKind.imap
                                  ? 'IMAP ${imapHost.text}:${imapPort.text} · SMTP ${smtpHost.text}:${smtpPort.text}'
                                  : (jmapServer.text.isEmpty ? tr('Found from the address') : jmapServer.text),
                              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: preset.kind == AccountKind.imap
                                  ? [
                                      Row(children: [Expanded(child: field('setup-imap-host', tr('IMAP server'), imapHost)), const SizedBox(width: AppSpace.sm), field('setup-imap-port', tr('Port'), imapPort, type: TextInputType.number, width: 96)]),
                                      Row(children: [Expanded(child: field('setup-smtp-host', tr('SMTP server'), smtpHost)), const SizedBox(width: AppSpace.sm), field('setup-smtp-port', tr('Port'), smtpPort, type: TextInputType.number, width: 96)]),
                                      field('setup-user', tr('User name (if not the address)'), user),
                                      Text(tr('Port 993 and 465 use TLS; 143 and 587 use STARTTLS. Unencrypted connections are refused.'), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                                    ]
                                  : [
                                      field('setup-jmap-server', tr('JMAP server (empty: found from the address)'), jmapServer, hint: 'https://'),
                                      field('setup-user', tr('User name (if not the address)'), user),
                                    ],
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        WindowFooter(
          leading: busy
              ? Row(children: [const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)), const SizedBox(width: AppSpace.sm), Flexible(child: Text(tr('Signing in…'), style: text.bodySmall))])
              : (problem.isEmpty ? null : Text(problem, key: const ValueKey('setup-problem'), style: text.bodySmall?.copyWith(color: scheme.error))),
          children: [
            if (widget.onBack != null) TextButton(onPressed: busy ? null : widget.onBack, child: Text(tr('Cancel'))),
            FilledButton(key: const ValueKey('setup-add'), onPressed: busy ? null : submit, child: Text(tr('Add account'))),
          ],
        ),
      ],
    );
  }
}
