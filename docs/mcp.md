# Maprisma Mail MCP Server

Maprisma Mail ships a pure-Dart stdio Model Context Protocol (MCP) server (`maprisma-mail-mcp`, also runnable via `maprisma-mail --mcp` or `maprisma-mail mcp`) speaking newline-delimited JSON-RPC 2.0 (`2025-06-18`, `2025-03-26`, `2024-11-05`).

## Security & Privacy Model

- **Read-only by default:** Only read-only tools are exposed unless the server is explicitly started with `--allow-changes`.
- **Hard-excluded actions (never exposed):** Sending or scheduling mail, forwarding, permanent deletion, unsubscribing, reading raw attachment binary contents, or reading/modifying accounts, passwords, OAuth credentials, or settings.
- **Per-account opt-out:** Reads `~/.config/maprisma-mail/settings.json` live on every request (fails closed if corrupt or symlinked). Accounts whose AI switch is `off` are completely hidden and refused with `account_not_available`.
- **Prompt-injection & secret protection:** Message bodies are sanitized through `cleanMessageText()` (hidden HTML/CSS dropped, quotes and signatures stripped, OTPs, passwords, API keys, card numbers, IBANs, PGP blocks, and URL auth tokens masked) before truncation. Headers, snippets, folder names, attachment names, and bodies are wrapped in a per-response random `<mail-xxxxxx>` untrusted-data tag.
- **Shared `ask_ai` rules & audit log:** With `--allow-changes`, mutating tools are gated live by `MailRules` (`~/.config/maprisma-ai/settings.json`: `mail.flags`, `mail.archive`, `mail.move` [default off], `mail.trash` [default off]), require `confirm: true` (otherwise returning a dry-run preview), and append every executed/blocked/failed call to `~/.local/state/maprisma-ai/actions.jsonl` without mail content.
- **Client-side risk notice:** Because inbound mail is untrusted external data, combining this MCP server with high-privilege tools (shell, web fetch, external APIs) in the same AI client session still carries indirect prompt-injection risk; keep the server read-only and review tool approvals in your MCP client.

## Tools

### Read-only (default)
- `mail_list_accounts` — Lists AI-enabled accounts.
- `mail_list_messages` — Lists sanitized message headers (`account_id`, `mailbox`, `query`, `limit`, opaque server-side `page_token` bound to account + mailbox + query). Never marks messages read.
- `mail_search_messages` — Structured search (`from`, `to`, `after`, `before`, `has_attachment`, `unread`, `starred`, `words`, `page_token`) compiled per provider (`gmail`, `jmap`, `imap`, `outlook`).
- `mail_read_message` — Reads one sanitized, secret-masked message via `reader.open` (never marks read) plus attachment metadata (MIME type allowlisted to safe type/subtype syntax).
- `mail_read_thread` — Reads up to 12 sanitized messages (24 KiB cap) without marking read.
- `mail_list_folders` — Lists IMAP/Outlook folders as opaque `folder_id` tokens paired with untrusted-tagged display names.

### Mutating (only with `--allow-changes`, live `MailRules`, and `confirm: true`)
- `mail_set_flags` (`mail.flags`) — Mark read/unread/star/unstar.
- `mail_archive` (`mail.archive`) — Archive messages.
- `mail_move` (`mail.move`, default off) — Move IMAP/Outlook messages to an existing folder using `folder_id` from `mail_list_folders` (Gmail refused).
- `mail_trash` (`mail.trash`, default off) — Move messages to Trash (never permanent delete).

### Resources
- `mail://accounts` — AI-enabled accounts summary.
- `mail://status` — Server mode (`read_only` / `allow_changes`) and active `MailRules`.

## Client Configuration

Read-only (recommended):

```json
{
  "mcpServers": {
    "maprisma-mail": {
      "command": "/home/uwe/.local/bin/maprisma-mail-mcp",
      "args": []
    }
  }
}
```

With MailRules-gated changes enabled:

```json
{
  "mcpServers": {
    "maprisma-mail": {
      "command": "/home/uwe/.local/bin/maprisma-mail-mcp",
      "args": ["--allow-changes"]
    }
  }
}
```
