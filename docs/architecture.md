# Maprisma Mail: architecture

```
flutter_app (window, Flutter/GTK runner com.maprisma.Mail)
  └─ maprisma_mail_core (pure Dart)
       ├─ MailController      orchestration (port of omamail's QML: MailAccount, SendQueue, BackendSync, Conversation)
       ├─ AccountSetup        IMAP/JMAP sign-in check, keyring, accounts.save (port of ImapAuth/JmapAuth/Accounts.js)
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
- Removing the last account deletes Maprisma Mail's own accounts.json (omamail refuses saving an
  empty registry and has no clear operation): under omamail's own registry lock (`flock` on
  `.accounts.lock`, taken via dart:ffi, registry_lock.dart) and only while `accounts.read`
  still reports the revision the removal was decided on — the guarantees of `accounts.save`.
  A changed registry retries as a normal checked save; a held lock says "busy".

### Keyring

omamail's Secret Service items have fixed attributes `{service: "omamail", kind:
"imap-password" | "jmap-secret", account: "<provider>:<address>"}` (src/credentials/mod.rs); no
environment variable or setting changes them. So **Maprisma Mail and an omamail install share the
item for the same address and provider**: adding the account in one app overwrites the other's
password (usually the same app password anyway), and deleting it in one signs the other out.
Mitigation without changing omamail: Remove asks whether to delete the password, and the box is
off when `~/.config/omamail/accounts.json` exists (only its existence is checked). A real fix needs
an upstream option (e.g. a `service` attribute from the environment) — a pull request to omamail.
OAuth refresh tokens (step 2) would collide worse (rotating tokens); decide before step 2.

## Window

- Look: `desktopLook` (COSMIC theme files, Maprisma Shell's scheme.json, kdeglobals) re-read every
  5 s and on focus; `appTheme` and `Corners` from the family (theme.dart).
- Esc order (EscFallback): dialog → text field → settings/setup (back to an open composer) →
  composer (asks if edited) → reader → selection → search → hide the window.
- The message being written is a `DraftSession` held by the home page, not by the composer
  widget: Settings and rebuilds keep it; Compose, mailto, r/a/f and Alt+Z ask before replacing
  an edited one; while it is sent its fields are read-only and the send closes it when queued.
- GTK runner: single instance, `--toggle`, `hide`, `size`/`geometry` (remembered size), `title`
  (unread count), `busy` (close hides while the outbox has mail), `guard` (a message is open: the
  close button sends `close-request` to Dart, which finishes a running send, asks before
  dropping an edited draft, then calls `close`).
- Layout modes: wide ≥ 1100 px, medium ≥ 720 px (icon rail), compact (tabs; list or reader).
