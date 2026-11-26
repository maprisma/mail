import 'package:maprisma_ui/window.dart';

/// The native window (linux/runner/my_application.cc, "maprisma-mail/window").
abstract final class AppWindow {
  static final _channel = WindowChannel('maprisma-mail/window');

  /// Calls from the runner: a second start's words ("open": `--compose`, `--page settings`,
  /// later mailto: links), "check" (`--check`, the window stays as it is) and the close
  /// button while [guard] is on ("close-request").
  static void listen({void Function(List<String> words)? onOpen, void Function()? onCheck, Future<void> Function()? onCloseRequest, Future<void> Function()? onQuitRequest}) {
    _channel.setHandler((call) async {
      if (call.method == 'open' && call.arguments is List) onOpen?.call([for (final w in call.arguments as List) '$w']);
      // `maprisma-mail --check` while the window runs (the bar icon's menu): shown or not.
      if (call.method == 'check') onCheck?.call();
      // The app is about to end (Quit, Ctrl+Q, the close button without Keep checking): the
      // actions waiting for Undo go to the server first, then "quit-now".
      if (call.method == 'quit-request') {
        await onQuitRequest?.call();
        await _channel.call('quit-now');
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
  static Future<void> guard(bool value) => _channel.guard(value);

  /// Closes the window as its close button would without the guard: hidden while mail waits in
  /// the outbox, else the app ends.
  static Future<void> close() => _channel.close();

  /// Esc on the main page: hidden as by `--toggle` (checks and sends go on).
  static Future<void> hide() => _channel.hide();

  /// The saved size (rule 5a); the runner keeps it within the screen.
  static Future<void> resize(int width, int height) => _channel.resize(width, height);

  /// {width, height, free}: GTK's size; free = shown and neither maximized, fullscreen nor tiled.
  static Future<Object?> geometry() => _channel.geometry();

  /// The accounts are loaded: the runner runs the second-start commands that waited (a
  /// `--compose`, `--check` or `--toggle` while the window was starting).
  static Future<void> ready() => _channel.ready();

  /// Mail waits in the outbox: the close button hides instead of quitting (and `--quit` waits).
  static Future<void> busy(bool value) => _channel.busy(value);

  /// Ctrl+Q: Maprisma Mail ends (as Quit Maprisma Mail in the bar icon's menu); not while mail
  /// waits in the outbox or a message is being written (the window stays).
  static Future<void> quit() => _channel.quit();

  /// Settings › Keep checking for mail when the window is closed: the close button hides the
  /// window instead of quitting, so the backend goes on checking and the bar icon shows new mail.
  static Future<void> keep(bool value) => _channel.keep(value);

  /// The window title ("Maprisma Mail (3)").
  static Future<void> title(String text) => _channel.title(text);

  /// The title bar follows the palette (dark or light).
  static Future<void> titlebar(bool dark) => _channel.titlebar(dark);
}
