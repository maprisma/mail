# Maprisma Mail: plan

The steps of [proposal.md](proposal.md) (decisions of 2026-11-13 at its top).

| Step | What | Status |
|---|---|---|
| 1 | Daily use with IMAP/JMAP and Gmail by app password: backend bundle, core + contract tests, accounts, three columns, threads, reader, keys, theme, composer with outbox and undo, 8 languages | **done** (2026-11-13, branch `main`) |
| 2 | Gmail OAuth, Outlook, HEY; invitations; phishing warning; unsubscribe; bar icon with unread count; import from omamail | open |
| 3 | AI on one thread (sanitiser, summary, reply/rewrite as diffs, my tone, AI log, per-account switch, mic) | open |
| 4 | Ask AI with chips; search in your own words | open |
| 5 | Family: Manager catalog entry, packaging, publishing `maprisma/mail` | open |

## Step 1 in detail

- `tools/build-backend`: omamail 0.11.0 unchanged, `--no-default-features --features standalone`,
  output under `build/`, `system.info` checked (protocol 1, API 7), copied into the bundle with
  its licence.
- `packages/maprisma_mail_core`: wire (1 MiB frames, batches ≤ 128, transport.chunk), client
  (string ids, deadlines, uploads), supervisor (stderr log only, handshake, restart with
  back-off), typed API (~40 RPCs), account setup, controller (list, reader, rail, actions,
  outbox, checks), settings, desktop look, i18n, screenshots.
- Tests: wire/client/supervisor units with a fake backend; omamail's 63 `backend-api.json`
  contract cases against the real binary; controller and accounts on an in-memory backend;
  end to end (real backend + private keyring + local IMAP/SMTP): add account → inbox → open →
  archive → send (undo, then sent).
- `flutter_app`: setup page (presets), three-column window with rail and tabs, reader modes,
  blocked pictures, composer, keys, settings (Language, Corners, F12, reader mode, undo,
  checks, accounts, About), Esc order, remembered size, title with unread count, close hides
  while mail waits in the outbox.

## Open issues after step 1

- **Keyring shared with omamail** (docs/architecture.md, "Keyring"): same address in both apps =
  same Secret Service item. Removing an account asks whether to delete the password (off by
  default when omamail's accounts.json exists). Needs an upstream option for a distinct
  `service` attribute.
- JMAP is covered by unit tests on the in-memory backend only (no local JMAP server); Fastmail
  live check by Uwe.
- IMAP lists carry no preview text (omamail fetches headers only); IMAP conversations are built
  locally by subject/In-Reply-To (omamail has no IMAP threads).
- "Move to" (v) only for IMAP from the inbox (mail.act has no move; JMAP move is off in omamail).
- No drafts saving to the server, no attachments in the composer, no search syntax help yet.
- No bar icon yet: Esc hides the window; starting the app again shows it.
- Stopping the app (or `tools/install-local`) while mail waits in the outbox cancels that mail
  (omamail cancels queued entries at shutdown); the close button therefore hides while busy.
