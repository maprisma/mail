# Maprisma Mail

A mail app for the Maprisma desktops (COSMIC, KDE Plasma, Hyprland with Maprisma Shell), in
Flutter, with the family's look (the desktop's colours and corners), keys and settings.

Its mail engine is **[omamail](https://github.com/huacnlee/omamail)** by Jason Lee (huacnlee),
MIT licence: Maprisma Mail builds omamail's Rust backend from source **unchanged**, ships it as
`bin/omamail`, and talks to it over `omamail serve`'s JSON-RPC pipes. Thanks to omamail for the
IMAP/SMTP, JMAP, MIME, sanitising, outbox and caching work this app stands on. See
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Status: step 1 (daily use with IMAP/JMAP and Gmail by app password)

- Accounts: Gmail (IMAP with an app password), iCloud, Fastmail (JMAP), t-online.de, any IMAP/SMTP
  or JMAP server. Passwords live in the keyring (Secret Service), never in a file.
- Three columns (mailboxes and accounts · list · reader), an icon rail at medium width, mailbox
  tabs when narrow; conversations; reader modes Reading / Original / Plain; pictures from the
  internet blocked until "Load pictures".
- Composer (To, Cc, Bcc, Subject, text) sending through omamail's outbox: Ctrl+Enter sends,
  Alt+Z takes it back while it waits (Settings › Undo send).
- omamail's keys: j/k, o/Enter, u, n/p, e, d, s, v, Shift+I/U, x, r/a/f, c, /, Ctrl+1–9,
  Alt+1–0, ?, Esc (plus F5, Ctrl+, and F12).
- Mouse, as in omamail: right-click a message (or Menu / Shift+F10) for all its actions; hover
  shows archive, trash and star; a middle click archives; Ctrl+click checks a message,
  Shift+click a range. With messages checked the list header becomes a bulk bar (all/none,
  archive, trash, move, read/unread, star, ⋮, clear); a menu on a checked row acts on all of them.
- Drag messages (or all checked ones) onto Archive, Trash, Spam or Starred in the sidebar.
- Undo for archive, trash, spam and move (every account type): the action waits 5 s before it reaches
  the server; Undo in the snackbar or `z` cancels it. Quitting sends what waits first.
- Unread counts from omamail's background checks (IMAP IDLE), in the sidebar and window title.
- 8 languages, Settings › Language, Corners, F12 screenshots, remembered window size.
- Bar icon: a tray on KDE Plasma and Hyprland, a panel applet on COSMIC; a click shows or hides
  the window, the icon shows unread mail and accounts that could not be checked; the tray's menu
  has Compose, Check for mail and Settings (`maprisma-mail --compose | --check | --page settings`).

Not yet: HEY, invitations, unsubscribe, Maprisma Settings entry, import from omamail. See [docs/plan.md](docs/plan.md).

## Build and run

```sh
export PATH=/mnt/Data/flutter/bin:$PATH
tools/build-backend                    # omamail 0.11.0 from /mnt/Data/Projects/omamail (OMAMAIL_SRC), into build/backend
tools/gen-translations
cd flutter_app && flutter build linux --release && cd ..
tools/build-backend --check flutter_app/build/linux/x64/release/bundle   # copies bin/omamail into the bundle
flutter_app/build/linux/x64/release/bundle/maprisma-mail
```

`tools/install-local` does all of it and installs into `~/.local/lib/maprisma-mail` with a desktop
entry `com.maprisma.Mail`, plus the bar icon (`bar/`, `cargo build --release`):
`maprisma-mail-tray` (autostart on KDE and Hyprland) and `maprisma-mail-applet` (COSMIC). `MAPRISMA_MAIL_BACKEND` runs another backend build.

**Try it without a real account:** `tools/demo-sandbox` runs the built app in a throw-away home
with a private keyring and a local fake IMAP/SMTP server holding a few messages.

## Data

Maprisma Mail gives the backend its own folders, so an omamail install is never touched:
`~/.config/maprisma-mail/omamail` (accounts.json), `~/.cache/maprisma-mail/omamail`,
`~/.local/state/maprisma-mail/omamail` (outbox). The app's settings are
`~/.config/maprisma-mail/settings.json`. Keyring entries are shared with omamail for the same
address (see [docs/architecture.md](docs/architecture.md#keyring)).

## Tests

```sh
unset DISPLAY
(cd packages/maprisma_mail_core && dart test)   # unit, omamail's 63 contract cases, end to end
(cd flutter_app && flutter test)                # widgets, keys, languages
MAPRISMA_SHOTS=$PWD/shots flutter test test/screenshot_test.dart   # offscreen pictures (in flutter_app)
tools/i18n-keys --check
(cd bar && cargo test)                          # the bar icon's decisions (never starts the tray)
```

The end-to-end test runs the real backend against a private dbus + gnome-keyring and the local
fake server (`tests/fake_mail_server.py`); tests never use the real home, keyring or mail.

## Licence

MIT (Uwe Bruckhaus). omamail: MIT (Jason Lee).
