# Maprisma Mail: plan

The steps of [proposal.md](proposal.md) (decisions of 2026-11-13 at its top).

| Step | What | Status |
|---|---|---|
| 1 | Daily use with IMAP/JMAP and Gmail by app password: backend bundle, core + contract tests, accounts, three columns, threads, reader, keys, theme, composer with outbox and undo, 8 languages | **done** (2026-11-13, branch `main`) |
| 2 | Gmail OAuth, Outlook, HEY; invitations; phishing warning; unsubscribe; bar icon with unread count; import from omamail | **partly** — Gmail OAuth and Outlook/Microsoft 365 done (2026-11-15, branch `google-microsoft`); bar icon with unread count done (2026-11-15, branch `bar-icon`); the rest open |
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
- ~~No bar icon yet~~ — done 2026-11-15 (branch `bar-icon`): tray for KDE/Hyprland, COSMIC applet,
  unread count and problem state from the window's state file (docs/architecture.md, "Bar icon").
- Stopping the app (or `tools/install-local`) while mail waits in the outbox cancels that mail
  (omamail cancels queued entries at shutdown); the close button therefore hides while busy.

## Bar icon and sign-in reasons (2026-11-15, branch `bar-icon`)

- Uwe: "why the server refused. you should find the right server by email address automatically,
  and add a bar icon to toggle Mail".
- Setup: a refused password shows "<host> says: the sign-in failed (AUTHENTICATIONFAILED)" (only an
  allowlisted IMAP response code, in our words; never the server's prose) or "<host> gave no
  reason." plus the provider's hint (t-online: the separate e-mail password of the Telekom e-mail
  center). omamail 0.11.0 drops the server's NO line, so the code needs an upstream change; until
  then the second form shows.
- Codex review (5 findings, all fixed): server prose not shown at all (redaction can't be
  trusted), preset servers applied only on a provider change, second-start commands queued in the
  runner until Dart's `ready`, the state file carries the process start time.
- Setup: a known provider's address says "t-online.de: servers found in Maprisma Mail's list."
  (Google/Microsoft: "…found in Maprisma Mail's list: sign in in your browser.").
- Bar icon: `bar/` crate (tray + applet), state file, `--compose`, `--check`, `--page settings`;
  tools/install-local builds and installs it (tray, applet, icons, applet entry, tray autostart).
- Maprisma Settings' catalog entry for Mail still needs its `BarIcon(...)` (not done here: another
  repo).

## Step 3 in detail (2026-11-15)

- **Helper:** Maprisma Theme's `AskRunner` copied into `packages/maprisma_mail_core/lib/src/ai/` (shared helper
  from Maprisma Settings › AI, pi/Hermes on a loopback model server (agents, never "local" for the rules below), Codex in bubblewrap, no tools, private work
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
  Mail never decides by a "local" test (2026-12-04, no-locality rule): mail goes to a helper only after the
  user approved it for its destination (the helper and, for pi/Hermes on a loopback model server, that
  server's address), with the warning that it may pass the question on to other services (for example a
  cloud model), which Mail cannot check. Approvals are kept per helper id with the destination in
  `~/.local/state/maprisma-mail/ai-approvals.json` (0600; a broken or linked file approves nothing; a new
  address asks again) and can be taken back in Settings › AI › Approved helpers. Per account: "AI helper"
  (asks before the first mail to an unapproved helper), "Only helpers I approved" (never asks; 0.10.2's
  "Local model only" reads as this, with no approvals yet) or "Off". `mail.online` off ("Use online AI
  helpers") = approved helpers only; rules or Mail's own settings that can't be read = no AI at all. The
  AI bar ("Sends to …"), the summary card ("Sent to …"), the tone review and the approval dialog always
  show the destination with the warning. A helper chosen in Maprisma Settings › AI that isn't ready or
  approved is an error, never replaced; Automatic picks in the kit's order (llama-server / LM Studio,
  then Ollama, AI agents last). Model servers are never started for an Ask (down: "Ollama is not
  running"), a question is sent once.
  The other `mail.*` actions are for step 4's chips.
- Not yet: Ask AI sheet and chips (step 4), [Add event]/[Remind me] from a summary (step 4, needs the
  calendar hand-off), attachments (`mail.attachments`, off by default).

## Step 2, part 1: Google and Microsoft (2026-11-15)

- **Core:** typed `auth.*` RPCs; `oauth.dart` (Google client input: the console's JSON, its path, or
  ID and secret; omamail's credentials.json, 0600; Microsoft device code, token answers, scopes, id
  token; Outlook settings); `AccountSetup.addGoogle` / `addMicrosoft` with `SignInFlow` (stage, URL,
  code, Cancel); Graph consent as a second code; restore on failure; Remove signs out (`auth.clear`
  before the entry goes). Outlook moves by IMAP folders. See architecture.md, "Google and Microsoft".
- **Setup page:** presets "Google (Gmail)" and "Microsoft (Outlook, Hotmail, Microsoft 365)" with the
  one-time registration as numbered steps and links; "Gmail with app password (IMAP)" stays the easy
  way and says so. Waiting card (open the page again), the device code large with Copy, Esc/Cancel
  stops the flow; the saved Google client and Microsoft client ID are reused.
- **Tests:** core on the fake backend (which now speaks `auth.*` in Google's and Microsoft's answer
  shapes); against the real backend offline: the loopback flow (URL, forged callback refused,
  Cancel closes the listener, next port when taken), the form gate, the refresh-token calls bound
  to the entry, the clients file read by the backend's Gmail, the XOAUTH2 IMAP request, the
  registry entries; widget tests for both flows; shots 13/14.

### What the user does once

- **Google:** Google Cloud project → enable the Gmail API → Google Auth Platform: External, own
  address as test user, then **Publish app** → Clients: create "Desktop app", download the JSON →
  paste it (or its path) in Mail → Sign in with Google, leave every box ticked ("unverified app":
  Continue).
- **Microsoft:** Entra → App registrations → New registration (personal accounts only, or the
  organisation / any organisation for Microsoft 365) → Authentication: "Allow public client flows" =
  Yes → API permissions (delegated): IMAP.AccessAsUser.All, SMTP.Send, offline_access, openid (Graph
  sending: Mail.Send, Calendars.ReadWrite; an admin may have to approve at work) → copy the
  Application (client) ID into Mail. Outlook.com: Settings › Mail › Forwarding and IMAP › "Let
  devices and apps use IMAP" on.

### Open issues

- Not tried against the real Google and Microsoft (no network in tests); a live sign-in by Uwe is
  the check. Everything up to the HTTP request is tested against the real backend.
- A Google client left in **Testing** gets refresh tokens that expire after 7 days (the setup says
  to publish it; an "unverified app" warning stays, as the user is the developer).
- The backend insists on the two calendar scopes for Google (omamail's calendar); Mail asks for
  them though it has no calendar yet. The Calendar API need not be enabled for mail.
- Graph consent refused or cancelled: the account stays (reading works); asking again means adding
  the account again — no "Allow Microsoft Graph" button in Settings yet, and no "Check connection"
  (omamail's `outlook.connectionCheck`).
- Gmail labels are not shown as mailboxes and `v` (move) is IMAP/Outlook only; Gmail's own search
  syntax works in the search field.
- An expired or revoked sign-in says so in the list ("Remove the account and add it again"); there
  is no "Sign in again" button yet.
- Keyring items shared with omamail for the same address and client (architecture.md, "Keyring").
