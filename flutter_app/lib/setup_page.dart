import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'app_look.dart';
import 'labels.dart';
import 'theme.dart';

typedef _Field = Widget Function(String key, String label, TextEditingController c, {String? hint, bool obscure, TextInputType? type, Widget? suffix, double? width, int maxLines});
typedef _Note = Widget Function(Key key, List<Widget> children, {Color? edge});
typedef _Link = Widget Function(String key, String label, String url);
typedef _Steps = Widget Function(String key, List<(String, List<Widget>)> items);
typedef _AccountCard = Widget Function({required String emailLabel, String? emailHint});

/// Adding an account: a provider (Gmail by app password, Google and Microsoft by signing in in
/// the browser, iCloud, Fastmail by JMAP, t-online, any IMAP or JMAP server), the address, the
/// name others see and the password; the servers filled in from the preset and changeable. The
/// password is checked by signing in once, then kept in the keyring (Secret Service), never in
/// a file. Google and Microsoft walk through their one-time app registration, then sign in in
/// the browser (omamail's SetupPage.qml / OutlookSetupPage.qml); Esc or Cancel stops it.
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
  final googleClient = TextEditingController(), microsoftClient = TextEditingController();
  bool advanced = false, busy = false, showSecret = false, _presetChosen = false;
  bool microsoftWork = false, graphSend = false, changeGoogleClient = false, showMicrosoftSteps = false;
  String problem = '';

  /// The server's answer behind [problem] (its own words, the host): shown under the password
  /// with the provider's hint while [problem] is still its text.
  SetupProblem? refusal;

  /// Whether [found] names the preset the address picked (not a lookup).
  bool _foundPreset = false;

  /// What the lookup by address found ('' = nothing or not looked up), and its generation.
  String found = '';
  bool looking = false;

  /// The address the shown servers were looked up for ('' = not from a lookup), whether they
  /// need the user's OK (found through plain DNS outside the address's domain), and whether the
  /// user changed a server field by hand (a lookup then never overwrites it).
  String _foundFor = '';
  bool _foundNeedsConfirm = false, _applying = false;

  /// Server fields the user typed in by hand (a lookup never overwrites them).
  final _edited = <TextEditingController>{};
  bool get _serversEdited => _edited.isNotEmpty;

  /// The hosts the last lookup put in (a password only goes to DNS-found ones after an OK).
  String _foundImap = '', _foundSmtp = '';
  int _lookup = 0;
  Timer? _lookupTimer;

  /// Tests: the lookup (default: [findServers], network).
  static Future<FoundServers?> Function(String address) lookup = findServers;

  /// The browser sign-in while it runs.
  SignInFlow? flow;

  bool get _oauth => preset.kind == AccountKind.google || preset.kind == AccountKind.microsoft;

  /// The Google client used last (a second account signs in with it), or null.
  GoogleClient? get rememberedGoogle {
    try {
      return widget.setup.clients.googleClient();
    } on Object {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    _apply(preset);
    email.addListener(_guess);
    for (final c in [imapHost, imapPort, smtpHost, smtpPort, user]) {
      c.addListener(_typed(c));
    }
    try {
      microsoftClient.text = widget.setup.clients.microsoftClientId;
    } on Object {
      // no settings yet
    }
  }

  bool _disposed = false;

  @override
  void dispose() {
    // Leaving the page (Back) ends a running sign-in.
    _disposed = true;
    _lookupTimer?.cancel();
    flow?.cancel();
    for (final c in [email, name, secret, user, imapHost, imapPort, smtpHost, smtpPort, jmapServer, googleClient, microsoftClient]) {
      c.dispose();
    }
    super.dispose();
  }

  void _apply(AccountPreset p) {
    preset = p;
    _applying = true;
    imapHost.text = p.imapHost;
    imapPort.text = '${p.imapPort}';
    smtpHost.text = p.smtpHost;
    smtpPort.text = '${p.smtpPort}';
    jmapServer.text = p.jmapServer;
    _applying = false;
    _edited.clear();
    advanced = p.id == 'imap' || p.id == 'jmap';
  }

  void Function() _typed(TextEditingController c) => () {
        if (!_applying) _edited.add(c);
      };

  void _choose(AccountPreset p) => setState(() {
        _presetChosen = true;
        _lookupTimer?.cancel();
        _lookup++;
        looking = false;
        found = '';
        _foundPreset = false;
        _foundFor = '';
        _foundNeedsConfirm = false;
        _apply(p);
        problem = '';
        refusal = null;
      });

  /// Typing an address of a known provider picks its preset (until one is chosen by hand).
  void _guess() {
    if (_presetChosen || busy) return;
    // Another address: what was found for the old one never goes with it.
    if (_foundFor.isNotEmpty && email.text.trim().toLowerCase() != _foundFor) {
      setState(() {
        _foundFor = '';
        _foundNeedsConfirm = false;
        _foundImap = _foundSmtp = '';
        found = '';
        // Every field the lookup filled goes; what the user typed stays.
        final blank = presetById('imap');
        _applying = true;
        if (!_edited.contains(imapHost)) imapHost.text = blank.imapHost;
        if (!_edited.contains(imapPort)) imapPort.text = '${blank.imapPort}';
        if (!_edited.contains(smtpHost)) smtpHost.text = blank.smtpHost;
        if (!_edited.contains(smtpPort)) smtpPort.text = '${blank.smtpPort}';
        if (!_edited.contains(user)) user.clear();
        _applying = false;
      });
    }
    final p = presetForAddress(email.text);
    if (p != null) {
      _lookupTimer?.cancel();
      _lookup++;
      // Found automatically, from the built-in list: said as a lookup's find is.
      final line = presetFoundText(p, domainOf(email.text));
      if (p.id != preset.id || !_foundPreset || found != line || looking) {
        setState(() {
          // The line is only what is shown; the preset's servers go in only when the provider
          // really changes, so servers changed by hand stay (Codex review).
          if (p.id != preset.id) _apply(p);
          found = line;
          _foundPreset = true;
          looking = false;
        });
      }
      return;
    }
    if (_foundPreset) {
      // the address no longer names that provider: its line goes (the servers stay until a lookup)
      setState(() {
        found = '';
        _foundPreset = false;
      });
    }
    // Another domain: look its servers up once typing pauses.
    _lookupTimer?.cancel();
    final address = email.text.trim();
    if (!validEmail(address)) {
      if (looking) setState(() => looking = false);
      _lookup++;
      return;
    }
    _lookupTimer = Timer(const Duration(milliseconds: 700), () => unawaited(_findServers(address)));
  }

  /// The servers of [address] (the provider's autoconfig, Thunderbird's ISPDB, MX, SRV).
  Future<void> _findServers(String address) async {
    final gen = ++_lookup;
    setState(() => looking = true);
    FoundServers? f;
    try {
      f = await lookup(address);
    } on Object {
      f = null;
    }
    if (_disposed || gen != _lookup || _presetChosen || busy || email.text.trim() != address) return;
    setState(() {
      looking = false;
      _foundPreset = false;
      if (f == null) {
        found = tr('No settings found for this address: enter the servers below.');
        if (!_serversEdited) {
          _apply(presetById('imap'));
          advanced = true;
        }
        return;
      }
      if (f.hint != SignInHint.none && _serversEdited) {
        found = tr('Servers were found, but you changed them by hand: yours stay.');
        return;
      }
      switch (f.hint) {
        case SignInHint.google:
          _apply(presetById('google'));
          found = trf('{0} is at Google Workspace: sign in with Google.', [domainOf(address)]);
        case SignInHint.microsoft:
          _apply(presetById('microsoft'));
          microsoftWork = true;
          found = trf('{0} is at Microsoft 365: sign in with Microsoft (work or school account).', [domainOf(address)]);
        case SignInHint.none:
          if (_serversEdited) {
            found = tr('Servers were found, but you changed them by hand: yours stay.');
            return;
          }
          _apply(presetById('imap'));
          _applying = true;
          imapHost.text = f.imapHost;
          imapPort.text = '${f.imapPort}';
          smtpHost.text = f.smtpHost;
          smtpPort.text = '${f.smtpPort}';
          user.text = f.username.toLowerCase() == address.toLowerCase() ? '' : f.username;
          _applying = false;
          _foundFor = address.toLowerCase();
          _foundNeedsConfirm = f.needsConfirm(address);
          _foundImap = f.imapHost;
          _foundSmtp = f.smtpHost;
          advanced = _foundNeedsConfirm;
          final from = switch (f.by) {
            FoundBy.provider => tr('the provider\'s own settings'),
            FoundBy.ispdb => tr('Thunderbird\'s provider list'),
            FoundBy.mx => tr('the domain\'s mail host'),
            FoundBy.srv => tr('the domain\'s DNS records'),
            FoundBy.preset => tr('Maprisma Mail\'s list'),
          };
          found = f.providerName.isEmpty ? trf('Servers found in {0}.', [from]) : trf('{0}: servers found in {1}.', [f.providerName, from]);
      }
    });
  }

  void _open(String url) {
    final open = widget.openUrl;
    if (open != null) {
      open(url);
    } else if (Platform.isWindows) {
      Process.start('rundll32.exe', ['url.dll,FileProtocolHandler', url], mode: ProcessStartMode.detached).ignore();
    } else {
      Process.start('xdg-open', [url], mode: ProcessStartMode.detached).ignore();
    }
  }

  /// A browser sign-in is running (Esc cancels it first).
  bool get signingIn => flow != null;

  /// Esc while a sign-in runs: it stops (true); else false (Esc goes on as usual).
  bool cancelSignIn() {
    final f = flow;
    if (f == null) return false;
    f.cancel();
    return true;
  }

  Future<void> submit() async {
    if (busy) return;
    switch (preset.kind) {
      case AccountKind.google:
        return _signInGoogle();
      case AccountKind.microsoft:
        return _signInMicrosoft();
      case AccountKind.imap || AccountKind.jmap:
        break;
    }
    if (looking) {
      setState(() => problem = tr('Wait a moment: the mail servers are still being looked up.'));
      return;
    }
    // A password goes to DNS-found hosts only after an OK, whatever else was edited.
    final dnsHostsKept = imapHost.text.trim().toLowerCase() == _foundImap || smtpHost.text.trim().toLowerCase() == _foundSmtp;
    if (_foundNeedsConfirm && _foundFor == email.text.trim().toLowerCase() && dnsHostsKept) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          key: const ValueKey('setup-confirm-servers'),
          title: Text(tr('Use these servers?')),
          content: Text(trf('They were found in DNS records and are not at {0}: IMAP {1}, SMTP {2}. Your password goes to them. Use them only if your provider names them.', [domainOf(email.text), imapHost.text.trim(), smtpHost.text.trim()])),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
            FilledButton(key: const ValueKey('setup-confirm-servers-ok'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Use them'))),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      _foundNeedsConfirm = false;
    }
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
      refusal = null;
    });
    try {
      final id = await widget.setup.add(form);
      secret.clear();
      if (mounted) widget.onAdded(id);
    } on SetupProblem catch (p) {
      if (mounted) {
        setState(() {
          problem = setupProblemText(p.code);
          refusal = p;
        });
      }
    } on Object catch (e) {
      if (mounted) setState(() => problem = setupProblemText('$e'));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// Runs [signIn] with a fresh [flow]: busy while it runs, its problem shown after.
  Future<T?> _run<T>(Future<T> Function(SignInFlow flow) signIn) async {
    final f = SignInFlow(onChange: () {
      if (mounted && !_disposed) setState(() {});
    });
    setState(() {
      flow = f;
      busy = true;
      problem = '';
    });
    try {
      return await signIn(f);
    } on SetupProblem catch (p) {
      if (mounted) setState(() => problem = setupProblemText(p.code));
    } on Object catch (e) {
      if (mounted) setState(() => problem = setupProblemText('$e'));
    } finally {
      if (mounted) {
        setState(() {
          flow = null;
          busy = false;
        });
      }
    }
    return null;
  }

  Future<void> _signInGoogle() async {
    final remembered = changeGoogleClient ? null : rememberedGoogle;
    GoogleClient client;
    try {
      client = remembered ?? parseGoogleClient(googleClient.text);
    } on SetupProblem catch (p) {
      setState(() => problem = setupProblemText(p.code));
      return;
    }
    final hint = email.text.trim();
    if (hint.isNotEmpty && !validEmail(hint)) {
      setState(() => problem = setupProblemText('email_invalid'));
      return;
    }
    final id = await _run((f) => widget.setup.addGoogle(client: client, flow: f, openBrowser: _open, loginHint: hint, senderName: name.text.trim()));
    if (id == null || !mounted) return;
    googleClient.clear();
    widget.onAdded(id);
  }

  Future<void> _signInMicrosoft() async {
    final address = email.text.trim();
    if (!validEmail(address)) {
      setState(() => problem = setupProblemText('email_invalid'));
      return;
    }
    if (!validMicrosoftClientId(microsoftClient.text)) {
      setState(() => problem = setupProblemText('microsoft_client_invalid'));
      return;
    }
    final added = await _run((f) => widget.setup.addMicrosoft(
          email: address,
          clientId: microsoftClient.text,
          work: microsoftWork,
          graphSend: microsoftWork && graphSend,
          senderName: name.text.trim(),
          flow: f,
          openBrowser: _open,
        ));
    if (added == null || !mounted) return;
    if (added.graphProblem.isNotEmpty) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          key: const ValueKey('setup-graph-problem'),
          title: Text(tr('The mailbox is signed in')),
          content: SizedBox(
            width: 460,
            child: Text('${graphProblemText(added.graphProblem)}\n\n${tr('Reading works. Sending through Microsoft Graph fails until it is allowed: add the account again with the same settings to ask once more.')}'),
          ),
          actions: [FilledButton(onPressed: () => Navigator.pop(context), child: Text(tr('OK')))],
        ),
      );
    }
    if (mounted) widget.onAdded(added.id);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    Widget field(String key, String label, TextEditingController c, {String? hint, bool obscure = false, TextInputType? type, Widget? suffix, double? width, int maxLines = 1}) {
      final f = TextField(
        key: ValueKey(key),
        controller: c,
        obscureText: obscure,
        enabled: !busy,
        keyboardType: type,
        autocorrect: false,
        enableSuggestions: false,
        minLines: maxLines > 1 ? 2 : null,
        maxLines: maxLines,
        decoration: InputDecoration(labelText: label, hintText: hint, suffixIcon: suffix),
        onSubmitted: maxLines > 1 ? null : (_) => submit(),
      );
      return Padding(padding: const EdgeInsets.only(bottom: AppSpace.sm), child: width == null ? f : SizedBox(width: width, child: f));
    }

    /// A note with an accent edge (the setup's help box).
    Widget note(Key key, List<Widget> children, {Color? edge}) => Container(
          key: key,
          padding: const EdgeInsets.all(AppSpace.md),
          decoration: BoxDecoration(
            color: scheme.surfaceContainer,
            borderRadius: BorderRadius.circular(cornerSizes(context).control),
            border: Border(left: BorderSide(color: edge ?? scheme.primary, width: 3)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
        );

    Widget link(String key, String label, String url) => Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: ValueKey(key),
            onPressed: () => _open(url),
            icon: const Icon(Icons.open_in_new, size: 16),
            label: Text(label),
          ),
        );

    /// The one-time registration as numbered steps, each with its page.
    Widget steps(String key, List<(String, List<Widget>)> items) => Column(
          key: ValueKey(key),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < items.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpace.sm),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 11,
                      backgroundColor: scheme.primaryContainer,
                      child: Text('${i + 1}', style: text.labelSmall?.copyWith(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [Text(items[i].$1, style: text.bodySmall), ...items[i].$2],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );

    Widget accountCard({required String emailLabel, String? emailHint}) => SectionCard(
          title: tr('Account'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              field('setup-email', emailLabel, email, type: TextInputType.emailAddress, hint: emailHint),
              ?_foundLine(context),
              field('setup-name', tr('Your name (shown to recipients)'), name),
            ],
          ),
        );

    final cards = switch (preset.kind) {
      AccountKind.google => _googleCards(context, accountCard, field, note, link, steps),
      AccountKind.microsoft => _microsoftCards(context, accountCard, field, note, link, steps),
      _ => _passwordCards(context, field, note),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WindowHeader(
          title: tr('Add an account'),
          subtitle: _oauth ? tr('You sign in on the provider’s own page in your browser. The sign-in stays in your keyring.') : tr('Mail by IMAP and SMTP, or JMAP. The password stays in your keyring.'),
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
                              label: Text(p.id == 'gmail' ? tr('Gmail with app password (IMAP)') : (p.id == 'imap' ? tr('Other (IMAP)') : (p.id == 'jmap' ? tr('Other (JMAP)') : p.name))),
                              selected: p.id == preset.id,
                              showCheckmark: false,
                              onSelected: busy ? null : (_) => _choose(p),
                            ),
                        ],
                      ),
                    ),
                    for (final c in cards) ...[const SizedBox(height: AppSpace.lg), c],
                  ],
                ),
              ),
            ),
          ),
        ),
        WindowFooter(
          leading: busy
              ? Row(children: [
                  const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: AppSpace.sm),
                  Flexible(child: Text(_progress(), key: const ValueKey('setup-progress'), style: text.bodySmall)),
                ])
              : (problem.isEmpty ? null : Text(problem, key: const ValueKey('setup-problem'), style: text.bodySmall?.copyWith(color: scheme.error))),
          children: [
            if (flow != null)
              TextButton(key: const ValueKey('setup-cancel-signin'), onPressed: cancelSignIn, child: Text(tr('Cancel')))
            else if (widget.onBack != null)
              TextButton(onPressed: busy ? null : widget.onBack, child: Text(tr('Cancel'))),
            FilledButton(
              key: const ValueKey('setup-add'),
              onPressed: busy ? null : submit,
              child: Text(switch (preset.kind) {
                AccountKind.google => tr('Sign in with Google…'),
                AccountKind.microsoft => tr('Sign in with Microsoft…'),
                _ => tr('Add account'),
              }),
            ),
          ],
        ),
      ],
    );
  }

  String _progress() {
    final f = flow;
    if (f == null) return tr('Signing in…');
    return switch (f.stage) {
      'browser' => tr('Waiting for the sign-in in your browser… (Esc cancels)'),
      'code' => tr('Waiting for the code on Microsoft’s page… (Esc cancels)'),
      'graph' => f.code == null ? tr('Checking Microsoft Graph…') : tr('Waiting for the second code… (Esc cancels)'),
      'checking' => tr('Checking the mailbox…'),
      'saving' => tr('Saving the account…'),
      _ => tr('Signing in…'),
    };
  }

  List<Widget> _passwordCards(BuildContext context, _Field field, _Note note) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final secretName = tr(preset.passwordName);
    return [
      SectionCard(
        title: tr('Account'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            field('setup-email', tr('E-mail address'), email, type: TextInputType.emailAddress, hint: 'name@example.org'),
            ?_foundLine(context),
            field('setup-name', tr('Your name (shown to recipients)'), name),
            field('setup-secret', secretName, secret,
                obscure: !showSecret,
                suffix: IconButton(
                  tooltip: showSecret ? tr('Hide') : tr('Show'),
                  onPressed: () => setState(() => showSecret = !showSecret),
                  icon: Icon(showSecret ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                )),
            if (preset.helpText.isNotEmpty || preset.helpUrl.isNotEmpty)
              note(const ValueKey('setup-help'), [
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
                if (preset.id == 'gmail') ...[
                  const SizedBox(height: AppSpace.xs),
                  Text(tr('This is the easy way: no Google Cloud project needed. To use the Gmail API with labels instead, choose “Google (Gmail)”.'), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                ],
              ]),
            ?_refusalNote(context, note),
          ],
        ),
      ),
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
    ];
  }

  /// Why the server said no, under the password: our message, the server's response code when
  /// it named an allowlisted one, in our words ("secureimap.t-online.de says: the sign-in failed
  /// (AUTHENTICATIONFAILED)"; never the server's own prose), and, for a refused
  /// password, the provider's hint again (t-online: the separate e-mail password).
  Widget? _refusalNote(BuildContext context, _Note note) {
    final r = refusal;
    if (r == null || problem != setupProblemText(r.code)) return null;
    final refused = r.code == 'auth_failed';
    if (!refused && r.responseCode.isEmpty) return null;
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final server = r.server.isEmpty ? tr('The server') : r.server;
    final hint = refused ? refusalHint(presetForAddress(email.text) ?? preset) : '';
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.sm),
      child: note(const ValueKey('setup-refused'), [
        Text(problem, style: text.bodySmall?.copyWith(color: scheme.error, fontWeight: FontWeight.w600)),
        const SizedBox(height: AppSpace.xs),
        if (r.responseCode.isNotEmpty)
          Text(trf('{0} says: {1} ({2})', [server, responseCodeText(r.responseCode), r.responseCode]), key: const ValueKey('setup-server-answer'), style: text.bodySmall)
        else
          Text(trf('{0} gave no reason.', [server]), key: const ValueKey('setup-server-answer'), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
        if (hint.isNotEmpty) ...[
          const SizedBox(height: AppSpace.xs),
          Text(hint, key: const ValueKey('setup-refused-hint'), style: text.bodySmall),
        ],
      ], edge: scheme.error),
    );
  }

  /// "Servers found in …" under the address (or a small spinner while looking).
  Widget? _foundLine(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    if (looking) {
      return Padding(
        key: const ValueKey('setup-looking'),
        padding: const EdgeInsets.only(bottom: AppSpace.sm),
        child: Row(children: [const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5)), const SizedBox(width: AppSpace.sm), Text(tr('Looking up the mail servers…'), style: style)]),
      );
    }
    if (found.isEmpty) return null;
    return Padding(
      key: const ValueKey('setup-found'),
      padding: const EdgeInsets.only(bottom: AppSpace.sm),
      child: Text(found, style: style),
    );
  }

  /// The card shown while the browser sign-in runs: the page it went to (to open it again) and,
  /// for Microsoft, the code, large and copyable.
  Widget? _waitingCard(BuildContext context) {
    final f = flow;
    if (f == null || f.url.isEmpty) return null;
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final code = f.code;
    return SectionCard(
      key: const ValueKey('setup-waiting'),
      title: code == null ? tr('Sign in in your browser') : (code.graph ? tr('One more code: allow Microsoft Graph') : tr('Enter this code at Microsoft')),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (code == null)
            Text(tr('Your browser opened Google’s sign-in. Choose the account, allow every permission asked for, then come back here. “Google hasn’t verified this app” is expected for your own client: choose Continue.'), style: text.bodySmall)
          else ...[
            Text(code.graph ? tr('Microsoft wants a separate consent for Graph (sending). Enter this code on the Microsoft page opened in your browser, with the same account:') : tr('Enter this code on the Microsoft page opened in your browser, then sign in with the mailbox’s account:'), style: text.bodySmall),
            const SizedBox(height: AppSpace.md),
            Row(
              children: [
                Expanded(
                  child: SelectableText(
                    code.userCode,
                    key: const ValueKey('setup-device-code'),
                    style: text.headlineMedium?.copyWith(fontFamily: monoFont(context), letterSpacing: 2, fontWeight: FontWeight.w600, color: scheme.primary),
                  ),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('setup-copy-code'),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: code.userCode));
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(tr('Code copied'))));
                  },
                  icon: const Icon(Icons.copy, size: 16),
                  label: Text(tr('Copy')),
                ),
              ],
            ),
          ],
          const SizedBox(height: AppSpace.sm),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppSpace.sm,
            children: [
              TextButton.icon(key: const ValueKey('setup-open-again'), onPressed: () => _open(f.url), icon: const Icon(Icons.open_in_new, size: 16), label: Text(tr('Open the page again'))),
              if (code != null) SelectableText(f.url, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _googleCards(BuildContext context, _AccountCard accountCard, _Field field, _Note note, _Link link, _Steps steps) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final remembered = rememberedGoogle;
    final useRemembered = remembered != null && !changeGoogleClient;
    return [
      accountCard(emailLabel: tr('Gmail address (optional: picks the Google account)'), emailHint: 'name@gmail.com'),
      ?_waitingCard(context),
      SectionCard(
        key: const ValueKey('setup-google-client-card'),
        title: tr('Your Google OAuth client'),
        trailing: remembered == null
            ? null
            : TextButton(
                key: const ValueKey('setup-google-change'),
                onPressed: busy ? null : () => setState(() => changeGoogleClient = !changeGoogleClient),
                child: Text(changeGoogleClient ? tr('Use the saved one') : tr('Change')),
              ),
        child: useRemembered
            ? Text(trf('The client you set up before is used ({0}). Nothing else to do: sign in.', [remembered.short]), key: const ValueKey('setup-google-remembered'), style: text.bodySmall)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(tr('Google gives Gmail API access per Cloud project, so you make your own client once (about five minutes):'), style: text.bodySmall),
                  const SizedBox(height: AppSpace.sm),
                  steps('setup-google-steps', [
                    (tr('In Google Cloud, create a project (or pick one) and enable the Gmail API.'), [link('setup-google-api', tr('Enable the Gmail API…'), googleGmailApiUrl)]),
                    (
                      tr('Set up the Google Auth Platform (app name, your address). Under Audience choose External and add your Gmail address as a test user, then press “Publish app”: while the app is in Testing, Google signs you out every 7 days.'),
                      [link('setup-google-consent', tr('Open the Google Auth Platform…'), googleConsentUrl)],
                    ),
                    (tr('Under Clients, create a client of type “Desktop app” and download its JSON.'), [link('setup-google-clients', tr('Create the client…'), googleClientsUrl)]),
                    (tr('Paste the JSON below (or the path of the downloaded file, or the client ID and secret).'), const []),
                  ]),
                  field('setup-google-client', tr('Google client: JSON, file path, or client ID and secret'), googleClient, maxLines: 4, hint: '{"installed": {"client_id": "…apps.googleusercontent.com", …}}'),
                  Text(tr('The client is kept in a private file (~/.config/maprisma-mail/omamail/credentials.json, readable only by you); the sign-in in the keyring.'), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                ],
              ),
      ),
      note(const ValueKey('setup-google-scopes'), [
        Text(tr('Signing in asks for: read, change and send mail (gmail.modify, gmail.send) and the calendar (calendar.events, calendar.calendarlist.readonly), which the mail backend asks for too. Leave every box ticked.'), style: text.bodySmall),
      ]),
      note(const ValueKey('setup-google-easier'), [
        Text(tr('Easier: “Gmail with app password (IMAP)” needs no Google Cloud project, only 2-Step Verification and an app password.'), style: text.bodySmall),
        const SizedBox(height: AppSpace.xs),
        TextButton(key: const ValueKey('setup-use-app-password'), onPressed: busy ? null : () => _choose(presetById('gmail')), child: Text(tr('Use an app password instead'))),
      ], edge: scheme.outline),
    ];
  }

  List<Widget> _microsoftCards(BuildContext context, _AccountCard accountCard, _Field field, _Note note, _Link link, _Steps steps) {
    final text = Theme.of(context).textTheme;
    final remembered = validMicrosoftClientId(microsoftClient.text);
    final showSteps = !remembered || showMicrosoftSteps;
    return [
      accountCard(emailLabel: tr('E-mail address'), emailHint: 'name@outlook.com'),
      ?_waitingCard(context),
      SectionCard(
        key: const ValueKey('setup-ms-card'),
        title: tr('Your Microsoft app'),
        trailing: remembered
            ? TextButton(
                key: const ValueKey('setup-ms-steps-toggle'),
                onPressed: () => setState(() => showMicrosoftSteps = !showMicrosoftSteps),
                child: Text(showMicrosoftSteps ? tr('Hide the steps') : tr('Show the steps')),
              )
            : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showSteps) ...[
              Text(tr('Microsoft needs an app registration of your own once (about five minutes, free):'), style: text.bodySmall),
              const SizedBox(height: AppSpace.sm),
              steps('setup-ms-steps', [
                (
                  tr('In Microsoft Entra, open App registrations › New registration. Supported account types: “Personal Microsoft accounts only” for Outlook.com and Hotmail; for Microsoft 365 your organisation (or “any organisation and personal accounts”). No redirect URI is needed.'),
                  [link('setup-ms-entra', tr('Open app registrations…'), microsoftAppRegistrationsUrl)],
                ),
                (tr('Under Authentication, set “Allow public client flows” to Yes and save.'), const []),
                (tr('Under API permissions, add the delegated permissions IMAP.AccessAsUser.All, SMTP.Send, offline_access and openid; for sending through Graph also Mail.Send and Calendars.ReadWrite (Microsoft Graph). At work an administrator may have to approve them.'), const []),
                (tr('Copy the Application (client) ID from the app’s Overview into the field below.'), const []),
              ]),
            ],
            field('setup-ms-client', tr('Application (client) ID'), microsoftClient, hint: '0a1b2c3d-…'),
            SettingRow(
              title: tr('Work or school account (Microsoft 365)'),
              subtitle: tr('Signs in to your organisation instead of personal Microsoft accounts.'),
              control: Switch(key: const ValueKey('setup-ms-work'), value: microsoftWork, onChanged: busy ? null : (v) => setState(() => microsoftWork = v)),
            ),
            if (microsoftWork)
              SettingRow(
                title: tr('Send through Microsoft Graph'),
                subtitle: tr('When your organisation switched SMTP sign-in off. Needs Mail.Send and a second code.'),
                control: Switch(key: const ValueKey('setup-ms-graph'), value: graphSend, onChanged: busy ? null : (v) => setState(() => graphSend = v)),
              ),
          ],
        ),
      ),
      note(const ValueKey('setup-ms-imap'), [
        Text(tr('Outlook.com has IMAP switched off at first: in Outlook on the web open Settings › Mail › Forwarding and IMAP, turn on “Let devices and apps use IMAP”, then Save. Signing in alone does not do it.'), style: text.bodySmall),
        link('setup-ms-imap-settings', tr('Open the Outlook setting…'), outlookImapSettingsUrl),
        link('setup-ms-imap-help', tr('Microsoft’s help on IMAP…'), outlookImapHelpUrl),
      ]),
    ];
  }
}
