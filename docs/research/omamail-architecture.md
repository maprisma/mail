# omamail v0.11.0: what Maprisma Mail can reuse (survey, 2026-11-13)

The source is `/mnt/Data/Projects/omamail` (MIT, Jason Lee/huacnlee).

## The backend
- `omamail` is a Rust crate. The Omarchy build uses the `agent` feature; the Qt app builds it with `--no-default-features --features standalone`.
- **Protocol:** one long-running `omamail serve` process, speaking newline-delimited JSON-RPC 2.0 over stdin and stdout. Frames are at most 1 MiB, and batches at most 128.
  - Large uploads go through `upload.begin`, `upload.append` and `request.upload`.
  - Large replies come back as `transport.chunk` notifications.
  - `system.info` reports `protocolVersion` 1 and `apiVersion` 7. The exact version is pinned in `backend-version`.
- **`backend-api.json`:** 181 methods, plus 63 contract cases that can serve as client tests.
  - The groups are `system`, `credentials`, `accounts`, `account`, `providers`, `message`, `reader`, `cache`, `model`, `outbox`, `compose.recovery`, `mail.*` (list, read, act, send, watch, check, snapshot), `contacts`, `attachment`, `public.image`, `public.unsubscribe`, `calendar`, `auth`, `gmail`, `imap`, `smtp`, `jmap`, `hey`, `outlook` and `agent`.
  - Calls that change something are dry runs unless they pass `execute:true`.
- **Events:** `mail.updated`, `accounts.changed`, `outbox.changed`, `gmail.settled`, `transport.chunk`.
- **A Flutter client can drive it unchanged through `Process`,** exactly as the Qt host does (`app/src/process.cpp`). But QML currently holds the orchestration, and that has to be redone in Dart:
  - `ui/providers/*Client.qml`, `ui/account/*`, `ui/message/` (the ICS decoder), `ui/calendar/`.

## Providers and storage
- **Gmail:** the user's own Google OAuth client (PKCE with a loopback redirect).
- **Outlook:** the user's own Entra app ID, device-code sign-in, then IMAP and SMTP with XOAUTH2.
- **HEY:** through the official `hey` CLI.
- **JMAP:** native, with SSE push.
- **IMAP/SMTP:** native, with IDLE.
- **Several accounts,** combined by `model.unified`.
- **Cache:** private JSON files in `$XDG_CACHE_HOME/omamail`, limited to 256 MiB (LRU). State such as the outbox and assistant jobs is in `$XDG_STATE_HOME/omamail`.
- **Config:** `~/.config/omamail/{accounts.json,credentials.json}`.
- **Secrets:** Secret Service through the `secret-service` crate, under the service name "omamail".
- **Features:**
  - Search in each provider's own syntax.
  - Threads: `account.conversation`.
  - An outbox with undo-send, and compose recovery.
  - Attachments uploaded in chunks.
  - Meeting replies to RFC 5546.
  - Unsubscribe to RFC 8058.
  - Remote images blocked until allowed (`public.image`).
  - `mail.watch`.

## Its AI part
- `agent.context` collects at most 20 messages or 200k text units. `agent.jobStart` then starts a detached worker; the jobs are kept in `~/.local/state/omamail/assistant`.
- **Agents:** Claude, Codex or OpenCode.
  - Claude runs as `claude -p --tools "" --strict-mcp-config` with only `mcp__omamail__propose_draft` allowed.
  - Codex runs with `--sandbox read-only`.
  - Every proposal needs a person's approval.
- **Event extraction:** `src/agent/events.rs` turns a mail into calendar events as JSON.

## UI and keys to mirror
- **Layout:** three columns when wide; a narrow icon rail at medium width; tabs when compact.
- **Reader modes:** reading, original and plain.
- **Keys** (`docs/KEYS.md`):
  - **Move:** j/k, o or Enter opens, u goes back, n/p next and previous.
  - **Triage:** e archive, d trash, s star, v move, Shift+I/U read/unread, x select.
  - **Write:** r/a/f reply/reply all/forward, c compose, Ctrl+Enter send, Alt+Z undo send.
  - **Navigate:** / search, Ctrl+1–9 mailboxes, Alt+1–0 accounts.
  - **AI and calendar:** Alt+G Ask AI, Alt+C mail/calendar.
  - **General:** ? help, Esc back.

## Omarchy-only parts, to replace
- The theme from `~/.local/state/omarchy/current/theme/colors.toml`.
- `omarchy-shell`, `omarchy-default-agent`, `omarchy-file-select`, and the Hyprland bindings scripts.

The Rust backend itself is portable: XDG paths, Secret Service, native TLS.
