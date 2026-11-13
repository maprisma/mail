# Maprisma Mail: proposal (draft 2, 2026-11-13)

**Decided (Uwe, 2026-11-13):**
- Data: (b) own folders, with an import from omamail.
- Scope: v1 as proposed below.
- Publishing: public as `maprisma/mail`.
- Accounts first: **Gmail** (app password and IMAP; OAuth later) and **iCloud/Fastmail/IMAP/JMAP**. Gmail moves into step 1 through IMAP.

Maprisma Mail is a Flutter mail app for the Maprisma family (COSMIC, KDE, Hyprland). It is built on the **omamail** Rust backend (MIT, Jason Lee/huacnlee), and its AI help works through the user's **shared AI helper**.

The sources:
- [omamail-architecture.md](research/omamail-architecture.md);
- [web-ai-in-mail.md](research/web-ai-in-mail.md);
- Antigravity's design ([round 1](research/antigravity-round1.md)) and its critique of draft 1 ([round 2](research/antigravity-round2.md)).

Draft 2 takes most of round 2 on board. Where it differs, the reason is given.

## Building blocks
- **The backend:** omamail's `omamail serve` (JSON-RPC 2.0 over stdin and stdout, apiVersion 7).
  - Built from source unchanged (`--no-default-features --features standalone`) and pinned to 0.11.0.
  - Shipped inside Maprisma Mail, with the MIT notice and credit in About.
  - Changes go upstream as pull requests rather than into a fork.
- **A core without Flutter:** the package `maprisma_mail_core` holds:
  - backend supervision: logs only on stderr, the apiVersion check, restart after a crash;
  - the JSON-RPC client: frames, chunks, uploads, events;
  - the orchestration that omamail keeps in QML today, rewritten in Dart.

  RPCs are wrapped **step by step** (about 40 for the first slice). omamail's 63 contract cases run as `dart test`. Calendar invitations use a Dart iCalendar library instead of porting the QML code.
- **The Flutter app:** family look and rules (the `maprisma-app` and `maprisma-layout` skills); three columns, an icon rail or tabs; reader modes reading, original and plain; omamail's keyboard set; a bar icon with the unread count; 8 languages.
- **Data, recommended (b): separate.** Maprisma Mail gives the backend its own XDG folders (`~/.config/maprisma-mail/omamail`, and the same under cache and state), plus a one-time **import** from omamail; OAuth accounts are signed in again.
  - Why not shared: where omamail also runs (on Omarchy), two backends would work on the same outbox (risking double sends) and the same rotating OAuth refresh tokens, and different backend versions would touch the same files.
  - Secrets go through the freedesktop Secret Service (KWallet here; gnome-keyring or KeePassXC elsewhere), as omamail does.
- **Signing in:** for Gmail, an app password with IMAP is the easy way in, documented clearly. Your own OAuth client is optional, with the warning that a Google client still in "Testing" expires its tokens every 7 days.

## AI: rules
1. **Mail is untrusted.** The AI only proposes; Maprisma Mail acts, after a click.
2. **Who answers:** the AI helper from Manager → AI (one-shot, read-only, no tools) or a local model. omamail's own agent feature stays off.
3. **Never automatic.** Every AI call is started by you. It runs in the background, can be cancelled, is cancelled when you move to another thread, and is **cached** per thread and latest message. Nothing is summarised automatically when a thread opens; a CLI takes 5–30 s and costs tokens. Short edits can go to a faster local model, if one is set.
4. **What gets sent:**
   - The **`text/plain` part** if there is one; otherwise HTML turned into text with an allowlist (only visible text; no `alt` text, hidden or transparent elements, or positioned-away content).
   - Removed: quoted history, signatures, tracking.
   - Masked: one-time codes, API keys, card numbers, IBANs, and **tokens in URLs** (`token=`, `sig=`, login and unsubscribe links).
   - The mail is marked as untrusted data in the prompt.
   - **Never sent:** passwords and tokens, raw headers, attachments you didn't pick, decrypted PGP or S/MIME mail, other accounts.
5. **Drafts the AI writes may only change the body text.** They never set To, Cc, Bcc or attachments; those stay what the reply gives or what you type. Action chips are a **closed JSON schema**, checked against local IDs.
6. **Per account:** AI Off, Local model only, or AI helper.
7. **AI log:** **in memory** by default. A status-bar pill ("1.3 KB → Claude Code") shows the exact prompt. An optional debug log keeps it for 24 h under `~/.local/state`.
8. **Keys:** Ctrl+Enter only sends. Accepting all diffs is **Ctrl+Shift+Enter**. Chip keys don't collide with Alt+1–0.

## AI features
### v1
1. **Thread summary (S):** decisions, open questions, questions to me, **action items and deadlines**. Each point cites its message (jumps to #3). [Add event] and [Remind me] each open a confirmation.
2. **Reply and rewrite:**
   - A reply from a short intent ("decline politely, suggest Tuesday").
   - Ctrl+/ and slash commands: /shorten /polish /translate /bullets /warmer /firmer.
   - Tone presets: My tone, Direct, Warm, Formal.
   - The result is a **word-level diff**: Tab accepts a change, Ctrl+Shift+Enter accepts all, Esc keeps the original.
3. **"My tone":** greetings, sign-offs and typical length are **calculated on your PC** from your sent mail, per language (Du or Sie, for example), with no AI. An optional **[Refine with AI]** step lets you preview and untick 20–30 shortened snippets with names masked before they go to the AI once. Nothing is sent again automatically.
4. **Ask AI about this thread (Ctrl+J):** a sheet at the bottom of the reading column, with a scope pill (Thread or Draft; **no Inbox in v1**) and suggested prompts. Answers can carry action chips ([Create draft], [Label], [Archive], [Add event], [Remind me]), each previewed before Maprisma Mail runs it.
5. **Search in your own words:** the AI turns the question into **Maprisma filter chips** (`from:`, `to:`, `after:`, `before:`, `has:attachment`, `label:`, words). You see and can edit them; Dart maps them to each provider's syntax.
6. **Voice:** the shared mic in the composer, the intent field and the Ask sheet. Dictated text goes into the intent field ("tell him Tuesday works"), and the reply comes back as a diff.

### Not AI, also in v1
- A **phishing warning** from facts: Reply-To differs, lookalike domains, DMARC failed. Advice only.
- Unsubscribe in one click (RFC 8058).
- Calendar invitations shown as invitations.
- Remote images blocked until allowed.

### v1.1
- **Triage with reasons:** Needs reply, FYI or Low; on demand; preferably with a local model.
- **Cleanup:** senders by volume, open rate and unsubscribe support. It is computed, not AI.

### v2
- A local index per account, opt-in (embeddings while idle): "ask my inbox", semantic search, examples matched to each recipient.
- Newsletter digest; follow-up reminders.

## Steps (vertical slices: something usable early)
1. **Daily use with IMAP/JMAP and Gmail by app password:**
   - Backend bundle, the core package and its contract tests.
   - IMAP and JMAP accounts.
   - Three columns, threads, reader, keys, the theme.
   - A basic composer with outbox and undo.
2. **More providers and the basics:** Gmail (app password, then OAuth), Outlook, HEY; invitations; the phishing warning; unsubscribe; remote images; bar icon with the unread count; import from omamail.
3. **AI on one thread:** the sanitiser (with tests against hidden-HTML attacks), summary, reply and rewrite as diffs, "my tone", AI log, the per-account switch, the mic.
4. **Ask AI with chips and search in your own words.**
5. **Family:** Manager catalog entry and Mail page, 8 languages, packaging, publishing (public `maprisma/mail`). Then v1.1.
