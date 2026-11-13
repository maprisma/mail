# AI in mail clients: web research (2026-11-13)

This research was done by an agent. Most sources are reviews or summaries by third parties. **[unverified]** means one source only, or sources that disagree.

## State of the art
- **Gmail with Gemini:**
  - An "AI Overview" card at the top of a thread, free.
  - "Help me write" and proofreading.
  - "Ask your inbox" questions across the whole mailbox (paid).
  - An "AI Inbox" briefing with priorities and to-dos [status unverified].
  - Sources: blog.google (Gmail is entering the Gemini era), Fortune 2026-01-08.
- **Outlook with Copilot:**
  - A Summarize button at the top of the thread, with citations that jump to the messages it used.
  - "Draft with Copilot".
  - "Coaching" on your own drafts: tone, sentiment and clarity.
  - "Prioritize my inbox": high, normal or low, each **with a reason**. The topics it watches are set in Settings.
  - "Voice catch-up" on mobile only saves drafts; it never sends.
- **Apple Mail with Apple Intelligence:**
  - A Priority Messages section.
  - Summaries in place of the preview line.
  - Smart Reply chips that ask follow-up questions first.
  - Categories sorted on the device.
- **Superhuman:**
  - Auto Labels, including labels the user writes as a prompt.
  - Instant Reply in your own voice.
  - Ask AI over mail, calendar and the web.
  - Auto Drafts, reminders and archiving.
- **Shortwave:**
  - A chat assistant in a side panel that searches the mailbox and acts on it.
  - Ghostwriter, which learns your style from your sent mail.
  - AI filters written in plain English.
- **HEY:** the Screener: a first-time sender needs a yes or no before their mail arrives. It is manual, not AI, and still a pattern worth copying (the AI could suggest the yes or no).
- **Notion Mail:**
  - Auto labels described in plain words, each creating a view.
  - "Auto label similar".
  - Space in an empty composer opens an AI prompt.
  - Ask AI on a thread.
- **Zero (0.email, MIT):** priorities, summaries, drafts, chat search, auto labels. An open-source reference.
- **Thunderbird Assist** (Flower Intelligence): on the device first, with a cloud fallback only after asking. It is alpha [unverified].

## Use cases by value
"Per thread" means one call on the open thread works. "Index" means it needs the whole mailbox.

1. **Draft a reply in my tone.** Per thread, with 5–20 of my sent replies to that person as style examples.
2. **Thread summary, action items, deadlines and questions to me.** Per thread, structured, with each point citing its message.
3. **Triage and priority with a reason.** Per mail, but too slow and costly through a CLI agent, so batch it on a local model.
4. **Rewrite, shorten, formalise, fix.** Per selection.
5. **Translate,** both incoming mail and my own drafts.
6. **Natural-language search.** Needs an index. The cheap version: the AI turns the question into the provider's search syntax and summarises the top hits. The full version uses local embeddings.
7. **Rules in plain English.** The AI turns them into a fixed filter, which is lasting and auditable.
8. **Follow-up reminders.** Mostly not AI; the AI only spots "I asked a question".
9. **Phishing check.** Advice only, next to the SPF, DKIM and DMARC results.
10. **Meeting to calendar event / ICS.**
11. **Unsubscribe, cleanup and newsletter digest.** A batch job over many mails.
12. **Attachment summary.** Convert to text on the PC first.

## Privacy and safety
- Say where each AI action runs ("local model" or "Claude Code → Anthropic"), and get consent per action, or once per provider.
- Send the minimum: only the open thread, with quoted history, signatures and disclaimers stripped. Addresses can be replaced with placeholders. Attachments only after asking.
- **Prompt injection is real:** hidden HTML (zero-size text, white text, zero-width characters) has planted fake security alerts in Gemini and Copilot summaries. Send only the visible text, mark the mail as untrusted data in the prompt, and style AI output clearly apart from the mail. Run CLI agents read-only, without tools.
- **Never send automatically.** Automatic labels or archiving only if they can be undone and are logged.
- Every AI result gets a "view prompt" link.

## Voice
- Outlook has a Dictate button. Willow-style tools offer two modes:
  - **Verbatim:** speech to text.
  - **Intent:** "tell him Tuesday works" becomes a full draft in your tone, shown as a diff to accept.
- Voice should also work for "Ask about this thread".

## UX patterns
- A summary card at the top of the thread, loaded on demand.
- A side panel for "Ask about this thread" or the inbox, with citations.
- Slash commands or Space in the composer: /reply /shorten /formal /translate /fix.
- Rewrites as a diff with Accept, Reject and Retry. Tone presets: Formal, Friendly, Concise, Firm, and "my voice".
- Quick-reply chips that only open a draft.
- A priority badge with its reason. AI label suggestions as chips you can remove.
- Background jobs (digest, cleanup, triage) show progress and can be cancelled.
