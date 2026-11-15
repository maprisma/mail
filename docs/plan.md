# Maprisma Mail: plan

The steps of [proposal.md](proposal.md) (decisions of 2026-11-13 at its top).

| Step | What | Status |
|---|---|---|
| 1 | Daily use with IMAP/JMAP and Gmail by app password: backend bundle, core + contract tests, accounts, three columns, threads, reader, keys, theme, composer with outbox and undo, 8 languages | **done** (2026-11-13, branch `main`) |
| 2 | Gmail OAuth, Outlook, HEY; invitations; phishing warning; unsubscribe; bar icon with unread count; import from omamail | open |
| 3 | AI on one thread (sanitiser, summary, reply/rewrite as diffs, my tone, AI log, per-account switch, mic) | **done** (2026-11-15, branch `step-3-ai`) |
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

## Step 3 in detail (2026-11-15)

- **Helper:** Maprisma Theme's `AskRunner` copied into `packages/maprisma_mail_core/lib/src/ai/` (shared helper
  from Maprisma Settings › AI, local models through pi/Hermes, Codex in bubblewrap, no tools, private work
  folder, time/size limits). `tools/gen-helpers` refreshes the built-in helpers catalog.
- **Sanitiser** (`ai/sanitize.dart`): the plain part, else the visible text of omamail's tree (omamail's
  `body.text` for HTML is a naive tag strip that keeps hidden text, so it is not used); hidden-HTML tricks,
  quotes and signatures dropped; codes, passwords, keys, cards (Luhn), IBANs (mod 97), PGP blocks and link
  tokens masked; each prompt frames mail in a random tag as untrusted data.
- **Summary** (Shift+S or the ✦ button in the reader): closed JSON schema (decisions, questions to me, open
  questions, to-dos with owner and date), each point's #n opens that message; cached per thread and latest
  message; cancelled when another conversation opens.
- **Composer** (Ctrl+/ or AI in the footer): an intent (reply from intent, or a new message) or
  /shorten /polish /translate xx /bullets /warmer /firmer; tone My tone/Direct/Warm/Formal; the mic. The AI
  only changes the user's own text above the quote; the answer is a word diff: Tab takes a change,
  Backspace keeps yours, Ctrl+Shift+Enter takes all, Esc keeps the rest. Sending waits until it is decided.
- **My tone** (Settings › AI): learned on this PC from up to 40 sent mails (greetings with {name},
  sign-offs, length, formal/informal per language); kept in `~/.local/state/maprisma-mail/tone/` (0600).
  "Refine with AI…" shows the masked snippets to untick, then sends them once.
- **AI log:** the status-bar pill shows the last call ("1.3 KB → Claude Code"); the log dialog shows the
  exact prompts (memory only); optional 24-hour debug log `ai-log.jsonl` (0600).
- **Rules:** Mail's part of Maprisma Settings' docs/ask-ai-rules.md (`ai/mail_rules.dart`): `mail.draft`
  gates taking AI text (checked again when the text changes, logged to the shared actions log);
  `mail.online` off or an account set to "Local model only" = local models only; "Off" = no AI.
  The other `mail.*` actions are for step 4's chips.
- Not yet: Ask AI sheet and chips (step 4), [Add event]/[Remind me] from a summary (step 4, needs the
  calendar hand-off), attachments (`mail.attachments`, off by default).
