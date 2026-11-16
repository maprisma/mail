/// A minimal listenable for the pure-Dart core (the Flutter side wraps it in a ChangeNotifier).
abstract class Notifier {
  final _listeners = <void Function()>[];
  bool _disposed = false;

  void addListener(void Function() listener) => _listeners.add(listener);
  void removeListener(void Function() listener) => _listeners.remove(listener);

  void notify() {
    if (_disposed) return;
    for (final l in List.of(_listeners)) {
      l();
    }
  }

  bool get disposed => _disposed;

  void dispose() {
    _disposed = true;
    _listeners.clear();
  }
}

/// Something to tell the user, by code (translated by the UI) with its values.
final class Notice {
  Notice(this.serial, this.code, [this.values = const [], this.error = false, this.undo = false]);
  final int serial;

  /// The snackbar offers Undo (an archive, trash, spam or move that has not reached the server).
  final bool undo;
  final String code;
  final List<Object?> values;
  final bool error;
  @override
  String toString() => 'Notice($code)';
}
