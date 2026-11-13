**Design Principle:** Email is untrusted input and high-stakes output. In Maprisma Mail, AI is a keyboard-first power tool—never an autonomous agent with mailbox write access, never a floating popup that breaks Hyprland/COSMIC tiling, and never a cloud middleman.

### A) Top 9 Power-User AI Features (Ranked)

1. **Thread Summary**
   - **UI:** Collapsible banner at the top of Column 3 (`S` shortcut; auto-offered only on threads >5 messages).
   - **Minimum Context:** Deduplicated plain text of thread messages, sender display names, timestamps.
   - **Confirmation:** None (read-only); one click jumps to cited message `#3`.

2. **Draft Reply in My Tone**
   - **UI:** Composer bar (`R` then `Ctrl+G`) or inline intent box (*"decline politely, suggest Tuesday"*).
   - **How 'My Tone' Works Locally:** On setup and weekly while idle, Rust samples 50 user-authored Sent replies per account (stripping quotes/forwards) and runs one prompt to distill an editable, 150-word **Tone Profile** (greeting/sign-off habits, sentence length, directness, phrasing) plus 3 short exemplars stored in SQLite.
   - **Minimum Context:** Active thread text, user's intent note, and the 150-word Tone Profile.
   - **Confirmation:** Inserts as an unsent draft; user must review and manually hit Send.

3. **Action Items & Deadlines**
   - **UI:** Compact strip beneath the thread header when commitments, dates, or `.ics` invites are detected.
   - **Minimum Context:** Latest unread messages in the thread + parsed `.ics` summary + current local date.
   - **Confirmation:** Clicking `[Add Event]` or `[Set Reminder]` opens a pre-filled confirmation chip before writing to Maprisma Calendar/reminders.

4. **Rewrite / Shorten / Translate (Composer)**
   - **UI:** Inline selection menu (`Ctrl+/`) or slash command in the compose buffer.
   - **Minimum Context:** Selected draft text (or current paragraph), target command/language, and Tone Profile (for rewrites).
   - **Confirmation:** Inline word-level diff (`Tab` accept, `Esc` reject).

5. **Ask About This Mail / Thread**
   - **UI:** Docked **Ask AI** sheet in Column 3 (`Ctrl+J`).
   - **Minimum Context:** Sanitized plain text of the focused message/thread + user question.
   - **Confirmation:** Read-only inline answer; any proposed follow-up renders as an unexecuted Action Chip.

6. **Inbox Triage & Priority**
   - **UI:** Optional segmented filter at top of Column 2 (`Needs Reply` · `FYI` · `Low Priority`), refreshed on demand (`Ctrl+Shift+T`).
   - **Minimum Context:** Batched metadata only for unread inbox threads: sender, subject, first 160 chars, and local SQLite reply-rate stats (HEY-style Screener signals first, AI second).
   - **Confirmation:** Reorders view non-destructively; bulk archive/move requires clicking `[Apply Triage]`.

7. **Natural-Language Search**
   - **UI:** Existing search bar (`/`), activated when query starts with `?` or `Tab`.
   - **Minimum Context:** User's query string + list of account folder/label names (zero mail bodies sent in v1).
   - **Confirmation:** AI translates prose into visible, editable `omamail` filter chips (`from:sara has:attachment after:2026-09-01`) before running locally.

8. **Phishing & Spoofing Check**
   - **UI:** High-contrast warning banner in Column 3, triggered automatically only when Rust heuristics flag mismatches (`Reply-To` drift, lookalike domains, failed DMARC, urgency keywords) or manually via `P`.
   - **Minimum Context:** Distilled auth verdicts (`SPF/DKIM/DMARC`), `From`/`Reply-To` addresses, link domains (never fetched), and plain-text body.
   - **Confirmation:** Advisory verdict; `[Mark Spam & Block]` requires explicit click.

9. **Unsubscribe & Cleanup Suggestions**
   - **UI:** Monthly/on-demand `Cleanup` drawer in Column 1.
   - **Minimum Context:** Aggregated sender stats from SQLite (sender, 90-day volume, user open rate, `List-Unsubscribe` support) + sample subjects.
   - **Confirmation:** Per-sender checkboxes for `[1-Click Unsubscribe]` (RFC 8058 via `omamail`) and `[Archive Past Mail]`.

---

### B) The 'Ask AI' Panel for Mail

- **Layout:** **Docked bottom sheet inside Column 3** (max 35% height, resizable, `Ctrl+J`), pinning as a 4th right rail *only* above 1800px width. Side panels crush 3-column mail clients on laptops and half-tiled Hyprland windows; floating popups fight Wayland tiling.
- **Context Switching:** A prominent **Scope Pill** (`[Inbox · 14 unread]`, `[Thread · Q4 Budget]`, `[Draft to Sara]`) tracks keyboard focus across columns. Switching threads updates the pill for new prompts while keeping prior answers anchored to their original scope badge.
- **Suggested Prompts:**
  - *Inbox:* *"Which threads are waiting on me?"*, *"Find newsletters to clean up"*
  - *Thread:* *"Summarize decisions & open questions"*, *"Pull dates into calendar"*
  - *Composer:* *"Did I answer every question in the thread?"*, *"Cut this by 50%"*
- **Safe Answers-to-Actions:** Because the CLI runs read-only without tools, it emits prose plus structured proposal tags. Rust validates targets against local IDs and renders sibling-style **Action Chips** (`[Create Draft]`, `[Label: Tax]`, `[Archive 6]`, `[Add Event: Fri 10:00]`, `[Remind Tomorrow]`). Activating a chip (`Alt+1..5`) previews the exact parameters and executes via `omamail`—never the AI.

---

### C) Composer AI

- **Slash Commands & Presets:** Typing `/` at line start or `Ctrl+/` on highlighted text opens `/shorten`, `/polish`, `/translate`, `/bullets`, `/warmer`, `/firmer`. A header pill cycles tone presets (`My Tone` default, `Direct`, `Warm`, `Formal`).
- **Inline Diff Review:** Rewrites never overwrite user prose. Changes render inline as word-level deletions/insertions (`Tab` accepts hunk, `Ctrl+Enter` accepts all, `Esc` restores original).
- **Voice Dictation Flow:** Clicking the mic (`Ctrl+M`) streams audio to the shared local STT service, inserting italicized live text. Stopping triggers an optional one-shot AI cleanup (strips *"um/uh"*, fixes punctuation and lists, keeps user vocabulary) straight into the **same inline diff view**.
- **Never Auto-Send:** Hard invariant. AI handlers have zero code path to mail submission, and the `Send` shortcut locks for 800ms after accepting a diff to prevent muscle-memory accidental sends.

---

### D) Privacy & Trust

- **Never Sent:** OAuth/IMAP credentials, raw MIME headers, remote image/tracking URLs, unrequested attachments, PGP/S/MIME bodies (unless explicitly unlocked per message), or cross-account context.
- **Redaction:** Before spawning the CLI, Rust strips HTML/tracking markup, collapses already-quoted history, and masks OTPs, API keys, card numbers, and IBANs as `[REDACTED_n]`.
- **Per-Account Gate:** Hard Rust toggle per account (`Off`, `Local Model Only`, or `Named Agent CLI`)—e.g., Work Outlook = Off, Personal JMAP = Claude Code.
- **Visible Audit Log:** A subtle status-bar pill (`Sent 1.3 KB to claude · Log`) opens a local ring buffer showing exact redacted prompt text, byte size, runtime, and raw output.
- **Offline Behaviour:** Prompts are **never** queued to send when connectivity returns. Remote-backed CLIs immediately badge `Offline` (falling back to a local model only if explicitly enabled), while local STT and FTS search keep working.

---

### E) Mailbox Index vs. Per-Thread & v1/v2 Split

- **Stateless / Per-Thread (No Embeddings):** Thread summary, Ask about thread, Composer rewrites/dictation, Action items, Phishing check, Draft reply (uses pre-distilled Tone Profile), and Cleanup (uses SQLite header aggregates).
- **Needs Mailbox Index:** Semantic search, Inbox-wide Q&A, and dynamic recipient-matched tone examples.
- **Pragmatic Split:**
  - **v1 (Zero Vector DB):** Ship all per-thread/composer features, distilled Tone Profile, SQLite-header Cleanup/Triage, and NL Search via **NL-to-FTS5/JMAP query translation**. Fast, deterministic, zero background RAM/CPU tax.
  - **v2 (Opt-In Local Vectors):** Add an idle-throttled local Rust vector index (`usearch` + small local embedder) per opted-in account for fuzzy concept search, cross-thread *"Ask Inbox"* RAG, and recipient-matched few-shot replies.

---

### F) Three Competitor Mistakes to Avoid

1. **Auto-summarizing everything on open:** Wasting latency/quota on 3-line emails and hiding crucial caveats behind overconfident bullets. Keep summaries on-demand (`S`) or long-thread only.
2. **Giving chatbots live mailbox tools:** Letting an LLM read untrusted inbound email *and* search/send mail enables trivial prompt-injection exfiltration. Strict one-shot, tool-free CLIs + Rust-confirmed Action Chips neutralize this completely.
3. **Sparkle-button clutter & corporate "AI slop":** Floating icons ruin keyboard workflows and verbose defaults strip human warmth. Keep AI invisible until summoned (`Ctrl+J`, `/`) and bias outputs to **shorter, plain-text, user-voiced prose**.

---
