import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:maprisma_ui/update.dart';
import 'package:maprisma_ui/window.dart';
import 'package:maprisma_ui/window_style.dart';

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
  const MailApp({super.key, required this.services, this.look = const {}, this.relook = const Duration(seconds: 5), this.screenshots, this.words = const [], this.barState, this.updater, this.startUpdater = false});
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
  final bool startUpdater;
  @override
  State<MailApp> createState() => MailAppState();
}

class MailAppState extends State<MailApp> with WidgetsBindingObserver {
  late Map<String, dynamic> settings = widget.services.settings.read();
  late Map<String, dynamic> look = widget.look;
  late final MailListenable listenable = MailListenable(widget.services.mail);
  final _navigator = GlobalKey<NavigatorState>();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final home = GlobalKey<MailHomeState>();
  Timer? _relook, _lookCooling;
  /// Maprisma Settings › App windows: see-through windows for all Maprisma apps (window_style.dart).
  WindowStyleWatcher? _windowStyle;
  late final Updater _updater;
  late final bool _ownsUpdater;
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
    onClose: () => unawaited(AppWindow.hide()),
    sidePage: () => home.currentState?.hasSidePage ?? false,
    onBack: () => home.currentState?.back(),
  );

  late final _windowSize = WindowSizeKeeper(
    saved: parseWindowSize(settings['window_size']),
    geometry: AppWindow.geometry,
    save: (w, h) async => widget.services.settings.set('window_size', [w, h]),
    // Maprisma Tiling on KDE sizes the window without GTK knowing (window_size.dart)
    tiled: () => tiledByMaprismaTiling('com.maprisma.Mail'),
  );

  /// Hyprland: the window's place, kept and put back each time it shows (window_size.dart).
  late final _windowPlace = WindowPlaceKeeper(
    saved: parseWindowPosition(settings['window_position']),
    save: (x, y) async => widget.services.settings.set('window_position', [x, y]),
  );

  @override
  void initState() {
    super.initState();
    configureLanguage(settings['language'] as String?);
    _ownsUpdater = widget.updater == null;
    _updater = widget.updater ??
        Updater(
          UpdateApp(
            id: 'mail',
            repo: 'maprisma/mail',
            assetPrefix: 'Maprisma-Mail',
            version: '0.10.9',
          ),
          language: currentLanguage,
        );
    if (widget.startUpdater && !Platform.environment.containsKey('FLUTTER_TEST')) {
      unawaited(_updater.start());
    }
    WidgetsBinding.instance.addObserver(this);
    esc.attach();
    _pendingWords = List.of(widget.words);
    AppWindow.listen(onOpen: openWords, onCheck: () => openWords(const ['--check']), onQuitRequest: () async {
      await _windowSize.flush();
      // Up to 25 s: a backend that is restarting takes calls only once it is back (≤ 20 s).
      await widget.services.mail.flushPending().timeout(const Duration(seconds: 25), onTimeout: () {});
    }, onCloseRequest: () async {
      // a resize right before closing is saved first (the process may end)
      await _windowSize.flush();
      final h = home.currentState;
      if (h == null) {
        await AppWindow.close();
      } else {
        await h.windowCloseRequested();
      }
    });
    HardwareKeyboard.instance.addHandler(_f12);
    _windowPlace.start();
    listenable.addListener(_mailChanged);
    if (widget.relook case final every?) {
      _relook = Timer.periodic(every, (_) => _reloadLook());
      _windowStyle = WindowStyleWatcher();
    }
    _titlebar();
    _mailChanged();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    esc.detach();
    HardwareKeyboard.instance.removeHandler(_f12);
    listenable.removeListener(_mailChanged);
    listenable.dispose();
    widget.barState?.clear();
    _windowSize.dispose();
    _windowPlace.dispose();
    _relook?.cancel();
    _windowStyle?.dispose();
    if (_ownsUpdater) {
      _updater.dispose();
    }
    _lookCooling?.cancel();
    super.dispose();
  }

  /// The title shows the unread count; the runner hides instead of quitting while mail waits.
  void _mailChanged() {
    final mail = widget.services.mail;
    final count = mail.totalUnread;
    final title = count > 0 ? '${tr('Maprisma Mail')} ($count)' : tr('Maprisma Mail');
    if (title != _title) {
      _title = title;
      unawaited(AppWindow.title(title));
    }
    if (mail.sending != _busy) {
      _busy = mail.sending;
      unawaited(AppWindow.busy(_busy));
    }
    final keep = settings['keep_running'] != false;
    if (keep != _keep) {
      _keep = keep;
      unawaited(AppWindow.keep(keep));
    }
    // The bar icon: unread count and whether every account checks fine (written when it changed).
    if (mail.started) widget.barState?.write(unread: count, accounts: mail.accounts.length, accountsOk: mail.accountsOk);
    if (mail.started && !_toldReady) {
      _toldReady = true;
      unawaited(AppWindow.ready());
    }
    if (mail.started && _pendingWords.isNotEmpty) {
      final words = _pendingWords;
      _pendingWords = const [];
      WidgetsBinding.instance.addPostFrameCallback((_) => openWords(words));
    }
  }

  @override
  void didChangeMetrics() => _windowSize.resized();

  @override
  void didChangePlatformBrightness() => _reloadLook();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _windowPlace.lifecycle(AppLifecycleStateName.values.byName(state.name));
    if (state == AppLifecycleState.resumed && _lookCooling?.isActive != true) _reloadLook();
  }

  Future<void> _reloadLook() async {
    _lookCooling?.cancel();
    _lookCooling = Timer(const Duration(seconds: 2), () {});
    try {
      final fresh = await widget.services.readLook();
      if (!mounted || jsonEncode(fresh) == jsonEncode(look)) return;
      setState(() => look = fresh);
      _titlebar();
    } on Object {
      // the old look stays
    }
  }

  void _titlebar() {
    final platform = WidgetsBinding.instance.platformDispatcher.platformBrightness;
    AppWindow.titlebar(
      appTheme(platform, look['colors'] as Map? ?? {}, 12, fonts: look['fonts'] as Map?, skin: settings[skinKey] as String?).brightness == Brightness.dark,
    );
  }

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
    });
    if (key == skinKey) _titlebar();
    _title = '';
    _mailChanged();
  }

  // --- F12 ----------------------------------------------------------------------------------
  bool _shooting = false;

  bool _f12(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.f12) return false;
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isShiftPressed || keys.isAltPressed || keys.isMetaPressed) return false;
    if (settings['screenshot_key'] == false) return false;
    unawaited(takeScreenshot());
    return true;
  }

  void _toast(String text) => _messenger.currentState?.showSnackBar(SnackBar(content: Text(text)));

  static String _why(Object error) => switch (error) {
        FileSystemException(:final osError?) => osError.message,
        FileSystemException(:final message) => message,
        _ => '$error',
      };

  Future<void> takeScreenshot() async {
    if (_shooting) return;
    _shooting = true;
    String path;
    try {
      final boundary = windowShot.currentContext?.findRenderObject();
      if (boundary is! RenderRepaintBoundary || !boundary.hasSize || boundary.size.isEmpty) throw StateError(tr('The window drew nothing.'));
      final image = await boundary.toImage(pixelRatio: View.of(context).devicePixelRatio);
      final ByteData? png;
      try {
        png = await image.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        image.dispose();
      }
      if (png == null) throw StateError(tr('The window drew nothing.'));
      path = saveScreenshot(
        widget.screenshots ?? screenshotFolder(appName: 'Maprisma Mail'),
        png.buffer.asUint8List(),
        filePrefix: 'maprisma-mail',
      );
    } on Object catch (e) {
      _shooting = false;
      if (mounted) _toast(trf('The screenshot could not be saved: {0}', [_why(e)]));
      return;
    }
    try {
      final where = _navigator.currentContext;
      if (where != null && where.mounted) {
        final note = await showDialog<String>(context: where, builder: (_) => ScreenshotNoteDialog(path: path));
        try {
          saveScreenshotNote(path, note ?? '');
        } on Object catch (e) {
          if (mounted) _toast(trf('The note could not be saved: {0}', [_why(e)]));
        }
      }
    } finally {
      _shooting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final radius = cornerRadius(settings['corners'] as String? ?? 'desktop', look['rounding'] as int?);
    final style = _windowStyle;
    if (style == null) return _app(context, radius, 1);
    return ValueListenableBuilder<double>(valueListenable: style, builder: (context, alpha, _) => _app(context, radius, alpha));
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
          skin: settings[skinKey] as String?,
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
        updater: _updater,
      ),
    );
  }
}

/// "Screenshot saved": where, and a field for what is wrong (Done, Enter, Esc keep the text).
class ScreenshotNoteDialog extends StatefulWidget {
  const ScreenshotNoteDialog({super.key, required this.path});
  final String path;
  @override
  State<ScreenshotNoteDialog> createState() => _ScreenshotNoteDialogState();
}

class _ScreenshotNoteDialogState extends State<ScreenshotNoteDialog> {
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _done() => Navigator.pop(context, _note.text);

  @override
  Widget build(BuildContext context) => PopScope<String>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _done();
        },
        child: AlertDialog(
          title: Text(tr('Screenshot saved')),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(trf('Saved as {0}', [homeShort(widget.path)])),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('screenshot-note'),
                  controller: _note,
                  autofocus: true,
                  maxLength: screenshotNoteLimit,
                  decoration: InputDecoration(hintText: tr('What is wrong? (optional)'), counterText: ''),
                  onSubmitted: (_) => _done(),
                ),
              ],
            ),
          ),
          actions: [FilledButton(onPressed: _done, child: Text(tr('Done')))],
        ),
      );
}
