import 'package:maprisma_ui/window.dart';

/// The native window (linux/runner/my_application.cc, "maprisma-mail/window").
///
/// To the runner: `guard` (a message is being written: the close button asks Dart first, so
/// its draft is never dropped without the discard question), `close` (as the close button
/// without the guard: hidden while mail waits in the outbox, else the app ends), `hide` (Esc on
/// the main page, as `--toggle`; checks and sends go on), `size` (the saved size, rule 5a),
/// `geometry` ({width, height, free}), `ready` (the accounts are loaded: the runner runs the
/// second-start commands that waited), `busy` (mail waits in the outbox: the close button hides
/// instead of quitting and `--quit` waits), `quit` (Ctrl+Q; not while mail waits or a message is
/// being written), `keep` (Settings › Keep checking for mail when the window is closed: the
/// close button hides instead of quitting), `title` ("Maprisma Mail (3)") and `titlebar` (dark
/// or light).
///
/// From the runner ([AppWindowEvents]): `open` (a second start's words: `--compose`, `--page
/// settings`), `check` (`maprisma-mail --check` while the window runs, through `onOther`: the
/// window stays as it is), `close-request` (the close button while the guard is on) and
/// `quit-request` (Quit, Ctrl+Q, the close button without Keep checking: the actions waiting
/// for Undo go to the server first, then always `quit-now`).
final WindowChannelApi appWindow = WindowChannel('maprisma-mail/window');
