import 'package:flutter/services.dart';

/// The native window (linux/runner/my_application.cc, "maprisma-mail/window").
abstract final class AppWindow {
  static const _channel = MethodChannel('maprisma-mail/window');

  /// Calls from the runner: a second start's words ("open": `--compose`, `--page settings`,
  /// later mailto: links), "check" (`--check`, the window stays as it is) and the close
  /// button while [guard] is on ("close-request").
  static void listen({void Function(List<String> words)? onOpen, void Function()? onCheck, Future<void> Function()? onCloseRequest, Future<void> Function()? onQuitRequest}) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'open' && call.arguments is List) onOpen?.call([for (final w in call.arguments as List) '$w']);
      // `maprisma-mail --check` while the window runs (the bar icon's menu): shown or not.
      if (call.method == 'check') onCheck?.call();
      // The app is about to end (Quit, Ctrl+Q, the close button without Keep checking): the
      // actions waiting for Undo go to the server first, then "quit-now".
      if (call.method == 'quit-request') {
        await onQuitRequest?.call();
        await _call('quit-now');
      }
      if (call.method == 'close-request') {
        final handler = onCloseRequest;
        if (handler == null) {
          await close();
        } else {
          await handler();
        }
      }
      return null;
    });
  }

  /// A message is being written: the close button asks Dart first ("close-request") instead of
  /// ending the app, so its draft is never dropped without the discard question.
  static Future<void> guard(bool value) => _call('guard', value);

  /// Closes the window as its close button would without the guard: hidden while mail waits in
  /// the outbox, else the app ends.
  static Future<void> close() => _call('close');

  /// Esc on the main page: hidden as by `--toggle` (checks and sends go on).
  static Future<void> hide() => _call('hide');

  /// The saved size (rule 5a); the runner keeps it within the screen.
  static Future<void> resize(int width, int height) => _call('size', [width, height]);

  /// {width, height, free}: GTK's size; free = shown and neither maximized, fullscreen nor tiled.
  static Future<Object?> geometry() async {
    try {
      return await _channel.invokeMethod<Object?>('geometry');
    } on MissingPluginException {
      return null;
    }
  }

  /// The accounts are loaded: the runner runs the second-start commands that waited (a
  /// `--compose`, `--check` or `--toggle` while the window was starting).
  static Future<void> ready() => _call('ready');

  /// Mail waits in the outbox: the close button hides instead of quitting (and `--quit` waits).
  static Future<void> busy(bool value) => _call('busy', value);

  /// Ctrl+Q: Maprisma Mail ends (as Quit Maprisma Mail in the bar icon's menu); not while mail
  /// waits in the outbox or a message is being written (the window stays).
  static Future<void> quit() => _call('quit');

  /// Settings › Keep checking for mail when the window is closed: the close button hides the
  /// window instead of quitting, so the backend goes on checking and the bar icon shows new mail.
  static Future<void> keep(bool value) => _call('keep', value);

  /// The window title ("Maprisma Mail (3)").
  static Future<void> title(String text) => _call('title', text);

  /// The title bar follows the palette (dark or light).
  static Future<void> titlebar(bool dark) => _call('titlebar', dark);

  static Future<void> _call(String method, [Object? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // tests
    } on PlatformException {
      // ignore
    }
  }
}
