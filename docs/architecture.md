# Maprisma Mail: architecture

```
flutter_app (window, Flutter/GTK runner com.maprisma.Mail)
  └─ maprisma_mail_core (pure Dart)
       ├─ MailController      orchestration (port of omamail's QML: MailAccount, SendQueue, BackendSync, Conversation)
       ├─ AccountSetup        IMAP/JMAP sign-in check, Google/Microsoft browser sign-in, keyring, accounts.save
       │                      (port of ImapAuth/JmapAuth/AuthManager/OutlookAuth/Accounts.js; oauth.dart)
       ├─ MailApi             typed RPCs
       ├─ RpcClient + wire    JSON-RPC 2.0, frames, chunks, uploads
       └─ BackendSupervisor   spawns `bin/omamail serve`, handshake, restart
             └─ omamail 0.11.0 (Rust, unchanged)  ── IMAP/SMTP, JMAP, Secret Service, cache, outbox
```

## Backend process

- One `omamail serve` per window process, started by `BackendSupervisor` with the parent
  environment plus `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, `XDG_STATE_HOME` pointing at
  `~/.config/maprisma-mail`, `~/.cache/maprisma-mail`, `~/.local/state/maprisma-mail` (omamail
  appends `omamail/`, src/platform/dirs.rs). `XDG_RUNTIME_DIR` stays (D-Bus, attachments temp).
- stdout: protocol only (bounded lines). stderr: kept as a 64 KiB ring for diagnostics, never
  shown or parsed; an unfinished line is bounded too (its tail), newline or not.
- A broken protocol stream (malformed or oversized frame) ends the client: the supervisor then
  kills that process (SIGTERM, SIGKILL after 3 s) and the usual restart follows.
- Handshake: `system.info` must say name `omamail`, protocol 1, apiVersion 7; a mismatch fails
  without restarts. A crash restarts after 0.5 s, 1, 2, 5, 10, 30 s (reset after a healthy
  minute; gives up after twelve quick failures). The controller re-registers its `mail.watch`es
  after a restart.
- The backend ends when its stdin closes (it drains accepted work), so it never outlives the app.

## Protocol (docs/BACKEND.md of omamail)

- Newline-delimited JSON-RPC 2.0, string ids `mm-<n>`, frames ≤ 1 MiB incl. newline (checked in
  UTF-8 bytes), batches ≤ 128 (larger ones split), replies matched by id in any order, unknown
  ids dropped, a broken frame ends the stream.
- `transport.chunk`: one transfer at a time, consecutive indexes, consistent metadata, ≤ 1025
  chunks, ≤ 64 Mi UTF-16 units, 30 s deadline (as omamail's ui/backend/Chunks.js).
- Parameters over one frame: `upload.begin` → `upload.append` (64 KiB base64url each) →
  `request.upload`.
- Notifications used: `mail.updated` (unread counts, quiet reload), `accounts.changed`,
  `outbox.changed` (sent/failed notices, busy state).

## Mail flows

- List: `mail.list` (account, mailbox key, query, page token). Mailboxes come from
  `providers.snapshot` queries; capabilities decide archive/star/spam/move.
- Read: `reader.open` (never marks read) → then `mail.act read`. Modes: Reading =
  `nativeRender.reader.document`, Original = `nativeRender.document`, Plain =
  `nativeContent.body.text`. Documents are omamail's sanitised node trees; the app draws them
  with its own widgets (no HTML engine, no remote fetches). "Load pictures": `public.image` per
  source (backend's checked public fetcher) → `reader.render` with `remoteImageData`.
- Conversations: provider threads (JMAP) or, for IMAP, a local thread by subject (with a
  Re:/Fwd: member) and In-Reply-To; `account.conversation` projects the rail and n/p
  navigation.
- Actions: `mail.act` with `execute: true`, shown optimistically, reverted on failure — only
  while the same account, mailbox and search are shown (a late failure never merges rows into
  another list; that list reloads when shown again). IMAP move: `imap.modify` (add folder,
  remove INBOX).
- Send: `message.compose` → `outbox.enqueue` (delay = Undo send) → Alt+Z `outbox.undo` restores
  the draft. Replies use `message.composeText` for the quote.
- No double delivery: an enqueue without a clear answer (lost reply, timeout, restart) keeps its
  send id and composed MIME for that draft (`Draft.localId`). The next Send asks
  `outbox.snapshot` (with `sendId`, `includePayloads`) first: the same message found → done; not
  found → the same id and bytes again (omamail's dedup; a changed text under the same id is
  refused as `outbox_send_id_conflict`, never sent twice); an older text still queued → taken
  back, then sent under a new id; an older text sending/sent/unknown → refused ("check Sent").
  Limitation: switching the From account after an uncertain failure starts a new id.
- Checks: `mail.watch` per account with the provider's unread query (IMAP also IDLE), plus
  `mail.check` on F5.

## Accounts and secrets

- `accounts.save` with optimistic revisions holds server settings only. The secret is checked
  first (IMAP: `imap.request` NOOP with the typed credential; JMAP: `jmap.verify`), then stored
  with `credentials.put` (Secret Service). The secret stored before (`credentials.get`) is put
  back, or the new one deleted, when `accounts.save` then fails.
- **A refused sign-in** (`mail_auth_failed`, `jmap_unauthorized`) shows our message and, under the
  password, why in our own words and the provider's hint (the preset's help text, e.g. t-online's
  separate e-mail password; else a general one). From the JSON-RPC error's `data`
  (`RpcError.data`) only an allowlisted IMAP response code is taken (`serverResponseCode`:
  AUTHENTICATIONFAILED, AUTHORIZATIONFAILED, UNAVAILABLE, EXPIRED, PRIVACYREQUIRED, CONTACTADMIN,
  LIMIT, INUSE) and said as a translated sentence: "secureimap.t-online.de says: the sign-in failed
  (AUTHENTICATIONFAILED)". The server's prose is never shown (Codex review: it can echo the user
  name or the password in any encoding); without a known code: "<host> gave no reason."
  **omamail 0.11.0 sends no `data`**: its IMAP LOGIN maps a tagged NO/BAD to the static
  `mail_auth_failed` (src/providers/imap/mod.rs `refused`, the error type is `&'static str`) and
  drops the line, so today the setup always says "<host> gave no reason." Showing the code needs
  an upstream change (the NO line, or its code, as error `data`); the app side is ready.
- The address picks a preset of the built-in list (`presetForAddress`) without a lookup, and the
  setup says so like a lookup's find: "t-online.de: servers found in Maprisma Mail's list."
  The line is display only: the preset's servers are applied only when the provider changes, so
  servers changed by hand stay when the address leaves the provider's domain and comes back.
- Removing the last account deletes Maprisma Mail's own accounts.json (omamail refuses saving an
  empty registry and has no clear operation): under omamail's own registry lock (`flock` on
  `.accounts.lock`, taken via dart:ffi, registry_lock.dart) and only while `accounts.read`
  still reports the revision the removal was decided on — the guarantees of `accounts.save`.
  A changed registry retries as a normal checked save; a held lock says "busy".

### Google and Microsoft (OAuth)

omamail's backend does the network, the PKCE loopback callback, the identity check and the keyring
(`auth.*`, src/auth); Mail ports only the orchestration its QML did (AuthManager.qml, OutlookAuth.qml,
Credentials.js, MicrosoftOAuth.js) to `AccountSetup.addGoogle` / `addMicrosoft` and `oauth.dart`.
A `SignInFlow` carries the page's state (stage, URL, device code) and its Cancel.

- **Google (provider `gmail`, id = the address):** the user's own Google Cloud OAuth client of type
  Desktop app (Google issues Gmail API access per project). `auth.begin` (client, secret, port 9481,
  the next free one up to 9490, omamail's four scopes incl. the two calendar ones the backend
  insists on, login hint) → the browser opens the URL → `auth.poll` every 0.5 s (180 s in the
  backend) → the backend has checked the grant's scopes, read the Gmail profile and stored the
  refresh token under the profile's address before it answers. The client then goes into omamail's
  `credentials.json` in the backend config folder (`{"version":2,"accounts":[{"id","installed"}]}`,
  0600 in the 0700 folder, written beside and renamed over; the entry used last first, which is
  also the backend's fallback for an account without its own entry), and the registry entry
  `{provider: gmail, email, clientId, senderName?, label?}` (no secret) is saved. The backend
  stores the token as soon as the browser comes back, over the shared keyring item, so what the
  item held for the typed address is read first (memory only): a sign-in that ends without a
  saved account (cancelled at any point before the save, client file or registry failing) puts it
  back, or deletes the new token when there was none; when the earlier state is unknown (no
  address typed, Google named another one, no keyring answer) the token is deleted only when no
  omamail install is found. Esc/Cancel polls once more (a flow finished meanwhile is undone),
  else `auth.cancel` (the listener closes).
- **Microsoft (provider `outlook`, id `outlook:<address>`):** a public client (Application ID from
  the user's Entra app registration, public client flows on), device code: `auth.form`
  (endpoint `device`, tenant `consumers` or `organizations`, mail scopes) → the code is shown and the
  browser sent to Microsoft's page (only Microsoft hosts are accepted) → `auth.form` (token,
  device-code grant) at Microsoft's interval (+5 s on slow_down) until the code expires → the
  scopes and the refresh token are checked → IMAP is tried with the access token (`imap.request`,
  `oauth: true`, XOAUTH2; a refusal means IMAP is off in Outlook.com) → the registry entry
  `{provider: outlook, email, clientId, imap: {fixed servers, username, tenant ('' personal |
  organizations), send ('' | graph)}}` is saved → `auth.store` (it reads that entry, so it comes
  after; on failure the entry and an earlier token go back). "Send through Microsoft Graph"
  (work or school only) then asks `auth.token` for Graph; `auth_consent_required` starts a
  second code with Graph's scopes, accepted only from the same account (id token's tid/oid, else
  the name). A Graph refusal keeps the account (reading works) and is reported.
- **Remembered:** the Google client (credentials.json) and the last Microsoft client ID
  (`microsoft_client_id` in settings.json: a public client, no secret), so a second account
  signs in without the walk-through.
- **Remove:** the registry entry goes first (a failed save leaves the account signed in); then
  `auth.invalidate` / `gmail.invalidate` and, with "delete the saved sign-in", `credentials.delete`
  of the exact item (outlook-refresh-token / google-refresh-token with the client ID; not
  `auth.clear`, which needs the entry — with the entry gone no refresh can write the token back).
  The client stays in credentials.json for the next account.
- Gmail works through the backend's Gmail API routes behind the same `mail.*`, `reader.*`,
  `outbox.*` calls (providers.snapshot: labels, threads, no Archive mailbox; archive removes
  INBOX). Outlook is IMAP/SMTP (or Graph) underneath, so `v` (move to a folder) works for it too.

### Keyring

omamail's Secret Service items have fixed attributes `{service: "omamail", kind:
"imap-password" | "jmap-secret", account: "<provider>:<address>"}` (src/credentials/mod.rs); no
environment variable or setting changes them. So **Maprisma Mail and an omamail install share the
item for the same address and provider**: adding the account in one app overwrites the other's
password (usually the same app password anyway), and deleting it in one signs the other out.
Mitigation without changing omamail: Remove asks whether to delete the password, and the box is
off when `~/.config/omamail/accounts.json` exists (only its existence is checked). A real fix needs
an upstream option (e.g. a `service` attribute from the environment) — a pull request to omamail.
OAuth refresh tokens share it the same way (attributes `{service: omamail, kind: refresh-token,
client-id, account, grant: calendar-events-v1}` for Google, `{service: omamail, kind:
outlook-refresh-token, client-id, account: outlook:<address>}` for Microsoft): only when both apps
sign in the same address **with the same client**. Google refresh tokens do not rotate, so either
app's sign-in serves both. Microsoft's rotate: each refresh writes the new token back to the shared
item, and both backends read the item before every refresh, so they follow each other; a refresh of
both at the same moment can still leave one with a token Microsoft has replaced (Microsoft keeps the
older one valid for a while, so this has not been seen to sign anyone out, but it is untested).
Remove's box ("Also sign out") follows the same omamail rule as the password.

## Window

- Look: `desktopLook` (COSMIC theme files, Maprisma Shell's scheme.json, kdeglobals) re-read every
  5 s and on focus; `appTheme` and `Corners` from the family (theme.dart).
- Esc order (EscFallback): dialog → text field → settings/setup (back to an open composer) →
  composer (asks if edited) → reader → selection → search → hide the window.
- The message being written is a `DraftSession` held by the home page, not by the composer
  widget: Settings and rebuilds keep it; Compose, mailto, r/a/f and Alt+Z ask before replacing
  an edited one; while it is sent its fields are read-only and the send closes it when queued.
- GTK runner: single instance, `--toggle`, a second start's words to Dart (`open`: `--compose`,
  `--page settings`; the window comes up), `--check` alone to Dart's `check` (every account is
  checked, the window stays as it is). Second-start commands (toggle, open, check) wait in the
  runner until Dart calls `ready` (once, after the accounts are loaded; 20 s after the first
  frame they run anyway), so none is lost during the start and a click while the window starts
  closes it once it is up. `hide`, `size`/`geometry` (remembered size), `title`
  (unread count), `busy` (close hides while the outbox has mail), `guard` (a message is open: the
  close button sends `close-request` to Dart, which finishes a running send, asks before
  dropping an edited draft, then calls `close`).
- Layout modes: wide ≥ 1100 px, medium ≥ 720 px (icon rail), compact (tabs; list or reader).

## Bar icon (bar/, Rust)

The family's bar icon (maprisma-app §1 rule 4, §2): `maprisma-mail-tray` (SNI, KDE Plasma and
Maprisma Shell on Hyprland; autostart `OnlyShowIn=KDE;Hyprland;`) and `maprisma-mail-applet`
(COSMIC panel applet `io.github.ubruckhaus.CosmicMaprismaMail`), structured as Maprisma Price
Watch's `bar/` crate.

- **Clicks:** left = `maprisma-mail --toggle` (the runner's single instance: shown → hidden,
  else shown and raised); tray middle = `--compose`; tray menu: Open Maprisma Mail, Compose,
  Check for mail (`--check`), Settings… (`--page settings`), Quit tray. The applet's click toggles.
  Programs are found next to the bar binary, then in ~/.local/bin, then on PATH; argv only.
- **State:** the window writes `$XDG_RUNTIME_DIR/maprisma-mail/state.json`
  (`{"version":1,"pid","start","unread","accounts","accounts_ok"}`, `start` = field 22 of
  `/proc/self/stat`, folder 0700, file 0600, replaced
  atomically, only when a value changed; `BarStateFile`, core bar_state.dart) and removes it when
  the app widget goes. `accounts_ok` = the backend started and no account's last check failed.
  The bar reads it every 2 s (a tiny file in memory) and trusts it only while the process with
  that pid has that start time and the name `maprisma-mail` (a crash leaves the file, and its pid
  can be reused later); otherwise the window counts as closed. Another program of the same user
  could still write a false count: it is only an icon (no signal, no command uses the pid).
- **Icons** (packaging/bar, symbolic, `currentColor` + KDE `ColorScheme-Text`): plain
  (`…CosmicMaprismaMail-symbolic`, closed or nothing unread), unread (`-unread-active-symbolic`,
  a dot, in the accent: KDE `ColorScheme-Highlight`, Maprisma Shell colours `-active-symbolic` icons;
  the applet adds the count, the tray's tooltip says it), problem (`-problem-symbolic`, an account
  could not be checked; the tray's SNI status is then NeedsAttention).
- **In the background** (Settings › Keep checking for mail when the window is closed, `keep_running`,
  on by default): the close button hides the window like Esc; the backend keeps checking, so the
  icon shows new mail. The tray (KDE, Hyprland) and the COSMIC applet start `maprisma-mail
  --hidden` once when they start (at login) if Mail is not running, the setting is on and an
  account exists (accounts.json lists one that is not pending). Ctrl+Q in the window and, on KDE and
  Hyprland, Quit Maprisma Mail in the tray's menu (`--quit`) end it: only once Dart is ready (the
  outbox of every account is read before that), and not while mail waits in the outbox or a message
  is being written (the window comes up instead). `--hidden` with other words shows the window.
- **Texts:** the bar's own (tooltip, menu) are in translations/*.json, built into the binaries
  (bar/src/i18n.rs); tools/i18n-keys reads bar/src too. Language from Mail's settings.json.

## Undo for archive, trash, spam and move (0.8.0)

The action waits `actionDelay` (5 s) in the controller before `mail.act` / `imap.move` is called;
the rows leave the list at once, the snackbar offers Undo (also `z`). Undo cancels the waiting
call and puts the rows back into the list as it is now. Chosen over reversing the action: an
IMAP move gives the message a new UID (mail.act returns only the old ids), and a reversed Gmail or
JMAP archive of a conversation would also put its sent messages into the inbox (JMAP untrash always
lands in the inbox). Reloads meanwhile hide the waiting ids. Quitting (Ctrl+Q, the tray's Quit, the
close button without Keep checking) goes through Dart: the runner sends "quit-request", Dart sends
what waits (`flushPending`, at most 4 s) and answers "quit-now"; the runner quits anyway after 6 s.
A crash or kill loses only what waited: those messages stay where they were.

