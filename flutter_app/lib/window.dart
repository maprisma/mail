import 'package:flutter/services.dart';

/// The native window (linux/runner/my_application.cc, "maprisma-mail/window").
abstract final class AppWindow {
  static const _channel = MethodChannel('maprisma-mail/window');

  /// A second start's words (later: mailto: links).
  static void onOpen(void Function(List<String> words) handler) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'open' && call.arguments is List) handler([for (final w in call.arguments as List) '$w']);
      return null;
    });
  }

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

  /// Mail waits in the outbox: the close button hides instead of quitting.
  static Future<void> busy(bool value) => _call('busy', value);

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
