import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:maprisma_core_kit/process.dart' as kit show ProcessRunner;
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_ui/screenshot.dart';
import 'package:maprisma_ui/settings.dart' show TrayStrings, WindowsTrayClient;
import 'package:maprisma_ui/update.dart';
import 'package:maprisma_ui/window.dart';
import 'package:maprisma_ui/window_style.dart' show withWindowAlpha;
import 'package:path/path.dart' as p;

import 'home.dart';
import 'services.dart';
import 'skin.dart';
import 'theme.dart';
import 'window.dart';

/// The whole window, dialogs included, for F12's picture (MaterialApp.builder).
final windowShot = GlobalKey(debugLabel: 'window');

/// Maprisma Mail's window in the desktop's colours and corners (re-read while it runs), with
/// the family's Esc, F12, Language, Corners and remembered size.
class MailApp extends StatefulWidget {
  const MailApp({super.key, required this.services, this.look = const {}, this.relook = const Duration(seconds: 5), this.screenshots, this.words = const [], this.barState, this.updater, this.startUpdater = false, this.window, this.windowEnvironment, this.windowProcessRunner});
  final MailServices services;

  /// The start's words (`--compose`, `--check`, `--page settings`); a second start's come
  /// through the runner's "open" (and `--check` through its "check", which leaves the window
  /// as it is).
  final List<String> words;

  /// Where the bar icon reads the unread count and the accounts' state (null: no bar file).
  final BarStateFile? barState;
  final Map<String, dynamic> look;

  /// How often the look is read again; null: only on focus and a light/dark change.
  final Duration? relook;

  /// Where F12 saves its pictures (tests); null: ~/Pictures/Maprisma Mail.
  final String? screenshots;
  final Updater? updater;

  /// Whether the app's own updater checks for updates (main: true; tests: false).
  final bool startUpdater;

  /// The runner's window channel (tests: a FakeWindowChannel); null: [appWindow].
  final WindowChannelApi? window;

  /// The desktop the window's size and place follow (Maprisma Tiling's kwinrc, Hyprland) and
  /// how hyprctl runs; null: this process's environment and the real hyprctl (tests: a
  /// private home and a fake).
  final Map<String, String>? windowEnvironment;
  final kit.ProcessRunner? windowProcessRunner;
  @override
  State<MailApp> createState() => MailAppState();
}

class MailAppState extends State<MailApp> with WidgetsBindingObserver {
  late final WindowChannelApi window = widget.window ?? appWindow;
  late Map<String, dynamic> settings = widget.services.settings.read();
  late final MailListenable listenable = MailListenable(widget.services.mail);
  final _navigator = GlobalKey<NavigatorState>();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final home = GlobalKey<MailHomeState>();
  late final UpdaterStarter _updates;
  late final AppWindowEvents _events;

  /// The desktop's look (colours, fonts, corners), read again while the app runs, and
  /// Maprisma Settings › App windows (see-through windows for all Maprisma apps).
  late final _looks = LookRefresher(
    read: widget.services.readLook,
    initial: widget.look,
    every: widget.relook,
    onChanged: (_) {
      if (!mounted) return;
      setState(() {});
      _titlebar();
    },
  );
  Map<String, dynamic> get look => _looks.look;
  GlobalSkinWatcher? _globalSkin;
  String _title = '';
  bool _busy = false;
  /// What the runner was told about Settings › Keep checking … (null: nothing yet).
  bool? _keep;

  /// The start's words, kept until the mail has started (compose needs the accounts).
  List<String> _pendingWords = const [];

  /// The runner was told the accounts are loaded (it then runs the commands that waited).
  bool _toldReady = false;

  /// The bar icon's words go to the main window; before the mail has started they wait.
  void openWords(List<String> words) {
    final h = home.currentState;
    if (!widget.services.mail.started || h == null) {
      _pendingWords = [..._pendingWords, ...words];
    } else {
      h.openWords(words);
    }
  }

  /// Esc that nothing took (rule 5a): leave a field, then Back (help, composer, settings,
  /// reader), then hide the window as `--toggle` does.
  late final esc = EscFallback(
    onClose: () => unawaited(window.hide()),
    sidePage: () => home.currentState?.hasSidePage ?? false,
    onBack: () => home.currentState?.back(),
  );

  /// The window's size (rule 5a) in settings.json's window_size; Maprisma Tiling on KDE sizes
  /// the window without GTK knowing.
  late final _windowSize = WindowSizeController(
    window: window,
    read: (key) => settings[key],
    write: widget.services.settings.set,
    tilingAppId: 'com.maprisma.Mail',
    environment: widget.windowEnvironment,
    processRunner: widget.windowProcessRunner,
  );

  /// Hyprland: the window's place (window_position), kept and put back each time it shows.
  late final _windowPlace = WindowPlaceController(
    read: (key) => settings[key],
    write: widget.services.settings.set,
    environment: widget.windowEnvironment,
    processRunner: widget.windowProcessRunner,
  );

  String get _effectiveSkin => resolveAppSkin(settings[skinKey] as String?, globalSkin: _globalSkin?.value);

  /// The title bar follows the palette (dark or light).
  late final _titlebarSync = TitlebarSync(
    window: window,
    theme: (platform) => appTheme(platform, look['colors'] as Map? ?? {}, 12, fonts: look['fonts'] as Map?, skin: _effectiveSkin),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    configureLanguage(settings['language'] as String?);
    if (Platform.isWindows) {
      final ts = TrayStrings(currentLanguage);
      unawaited(
        WindowsTrayClient.defaultClient.setLabels(
          open: '${ts.tr('Open')} – Maprisma Mail',
          quit: ts.tr('Quit'),
        ),
      );
    }
    _updates = UpdaterStarter(
      given: widget.updater,
      create: () => Updater(
        UpdateApp(
          id: 'mail',
          repo: 'maprisma/mail',
          assetPrefix: 'Maprisma-Mail',
          version: _installedAppVersion(),
        ),
        language: currentLanguage,
      ),
      startUpdater: widget.startUpdater,
    )..start();
    esc.attach();
    _pendingWords = List.of(widget.words);
    _events = AppWindowEvents(
      window,
      // The app is about to end (Quit, Ctrl+Q, the close button without Keep checking): the
      // actions waiting for Undo go to the server first; the kit then always sends quit-now.
      onQuitRequest: () async {
        await _windowSize.flush();
        // Up to 25 s: a backend that is restarting takes calls only once it is back (≤ 20 s).
        await widget.services.mail.flushPending().timeout(const Duration(seconds: 25), onTimeout: () {});
        widget.services.spamFilter?.flush();
      },
      onCloseRequest: () async {
        // a resize right before closing is saved first (the process may end)
        await _windowSize.flush();
        final h = home.currentState;
        if (h == null) {
          await window.close();
        } else {
          await h.windowCloseRequested();
        }
      },
      // `maprisma-mail --check` while the window runs (the bar icon's menu): shown or not.
      onOther: (call) {
        if (call.method != 'check') throw MissingPluginException('No handler for ${call.method}');
        openWords(const ['--check']);
        return null;
      },
    );
    _events.open.listen(openWords);
    _shots.attach();
    _windowPlace.start();
    _windowSize.start();
    listenable.addListener(_mailChanged);
    _looks.start();
    if (widget.relook != null) {
      _globalSkin = GlobalSkinWatcher()..addListener(_titlebar);
    }
    _titlebar();
    _mailChanged();
  }

  @override
  void didChangePlatformBrightness() {
    if (!mounted) return;
    setState(() {});
    if ((look['colors'] as Map?)?.isEmpty ?? true) _titlebar();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    esc.detach();
    _shots.detach();
    listenable.removeListener(_mailChanged);
    listenable.dispose();
    widget.barState?.clear();
    _windowSize.dispose();
    _windowPlace.dispose();
    _looks.dispose();
    _globalSkin?.removeListener(_titlebar);
    _globalSkin?.dispose();
    _updates.dispose();
    _events.dispose();
    super.dispose();
  }

  /// The title shows the unread count; the runner hides instead of quitting while mail waits.
  void _mailChanged() {
    final mail = widget.services.mail;
    final count = mail.totalUnread;
    final title = count > 0 ? '${tr('Maprisma Mail')} ($count)' : tr('Maprisma Mail');
    if (title != _title) {
      _title = title;
      unawaited(window.title(title));
    }
    if (mail.sending != _busy) {
      _busy = mail.sending;
      unawaited(window.busy(_busy));
    }
    final keep = settings['keep_running'] != false;
    if (keep != _keep) {
      _keep = keep;
      unawaited(window.keep(keep));
    }
    // The bar icon: unread count and whether every account checks fine (written when it changed).
    if (mail.started) widget.barState?.write(unread: count, accounts: mail.accounts.length, accountsOk: mail.accountsOk);
    if (mail.started && !_toldReady) {
      _toldReady = true;
      unawaited(window.ready());
    }
    if (mail.started && _pendingWords.isNotEmpty) {
      final words = _pendingWords;
      _pendingWords = const [];
      WidgetsBinding.instance.addPostFrameCallback((_) => openWords(words));
    }
  }

  void _titlebar() => unawaited(_titlebarSync.sync());

  /// Settings › Language, Corners, App skin, F12 and the rest: saved, then shown at once.
  void setSetting(String key, Object? value) {
    try {
      widget.services.settings.set(key, value);
    } on Object {
      _toast(tr('Could not save the setting.'));
      return;
    }
    setState(() {
      settings = widget.services.settings.read();
      if (key == 'language') configureLanguage(settings['language'] as String?);
      final mail = widget.services.mail;
      mail.undoSeconds = settings['undo_seconds'] as int;
      mail.checkSeconds = settings['check_seconds'] as int;
      if (key.startsWith('spam_') || key.startsWith('phishing_')) {
        widget.services.spamFilter?.reloadConfig();
      }
    });
    if (key == skinKey) _titlebar();
    _title = '';
    _mailChanged();
  }

  // --- F12 ----------------------------------------------------------------------------------
  late final _shots = F12Screenshots(
    windowShot: windowShot,
    navigator: _navigator,
    messenger: _messenger,
    appName: 'Maprisma Mail',
    filePrefix: 'maprisma-mail',
    folder: () => widget.screenshots,
    enabled: () => settings['screenshot_key'] != false,
    language: () => currentLanguage,
  );

  /// F12's picture of the whole window with the note dialog (the kit's [F12Screenshots]).
  Future<void> takeScreenshot() => _shots.take();

  void _toast(String text) => _messenger.currentState?.showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context) {
    final radius = cornerRadius(settings['corners'] as String? ?? 'desktop', look['rounding'] as int?);
    final listenables = <Listenable>[?_looks.windowStyle, ?_globalSkin];
    if (listenables.isEmpty) return _app(context, radius, 1);
    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) => _app(context, radius, _looks.windowStyle?.value ?? 1),
    );
  }

  Widget _app(BuildContext context, double radius, double alpha) {
    return MaterialApp(
      title: tr('Maprisma Mail'),
      navigatorKey: _navigator,
      scaffoldMessengerKey: _messenger,
      navigatorObservers: [esc],
      builder: (context, child) => RepaintBoundary(key: windowShot, child: esc.wrap(child!)),
      locale: Locale(currentLanguage),
      supportedLocales: [for (final code in languageNames.keys) Locale(code)],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      debugShowCheckedModeBanner: false,
      theme: withWindowAlpha(
        appTheme(
          MediaQuery.platformBrightnessOf(context),
          look['colors'] as Map? ?? {},
          radius,
          fonts: look['fonts'] as Map?,
          skin: _effectiveSkin,
        ),
        alpha,
      ),
      home: MailHome(
        key: home,
        services: widget.services,
        listenable: listenable,
        settings: settings,
        onSetting: setSetting,
        openUrl: widget.services.openUrl,
        updater: _updates.updater,
        window: window,
      ),
    );
  }
}

/// Reads the installed app version from `data/flutter_assets/version.json` next to the
/// running executable (stripping any `+build` suffix), falling back for `flutter_tester`.
String _installedAppVersion() {
  if (Platform.isLinux) return readInstalledAppVersion(fallback: '0.0.0-dev');
  try {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final file = File(p.join(exeDir, 'data', 'flutter_assets', 'version.json'));
    if (file.existsSync()) {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map) {
        final raw = decoded['version'];
        if (raw is String && raw.trim().isNotEmpty) {
          return raw.trim().split('+').first;
        }
      }
    }
  } on Object {
    // Fall back to compile-time fallback below.
  }
  return '0.11.4';
}
