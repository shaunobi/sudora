# Sudora

Sudora is a keyboard-first mail client for macOS. The app has one Liquid Glass inbox with 18 fictional conversations. It runs locally without a mail account or third-party dependencies.

Use Xcode 26+ and macOS 26+ on an Apple silicon Mac with enough unified memory for small to medium local models in MLX. Run `swift test` and `swift run Sudora`.

## Inbox

Both panes show newest first. **Triage** starts at the oldest New arrival. **Read through** starts at the oldest message in the bottom thread and includes sent replies. Browsing preserves New and Unread independently. Every command is available by keyboard, through **⌘K** and by mouse.

| Keys | Action |
| --- | --- |
| K / J | Forward / back one message. Shift jumps a thread. |
| [ / ] · Esc | Browse replies in context. Esc restores your place. |
| Page Down / Up | Move two-thirds of a page, then cross messages at the edge. |
| ↑ / ↓ | Scroll the reader. Shift scrolls the list. |
| N / U | Clear New, mark read / leave unread and advance. |
| M · Space · ⌘Z | Toggle read in place, tag, undo. |
| I | Inspect the sending app estimate. Rendering stays consistent. |

## Local decisions

The user decides. Status and tag changes record an ID, time, message and thread IDs, available replies, navigation context, action and before/after flags. Undo references the original decision. `Decision.actuals(in:)` excludes retracted changes. Browsing and unchanged flags produce no labels.

Sudora restores flags from `~/Library/Application Support/Sudora/sample-decisions-v1.jsonl`. Resetting the sample inbox erases its history. The log omits text, subjects and addresses. Nothing is uploaded or trained.

## Product direction

- Connect directly over IMAP and SMTP using native Swift and system TLS. Keep input and state changes in memory. Load, parse and persist off the UI thread.
- Use four modes — Browse, Choose, Compose and Review. Review staged mailbox edits separately from sending. Recheck facts, recipients, attachments and new replies against the exact draft before confirmation.
- Filter one reader for recent deliveries, codes, links, spam, backlog and meeting documents. Suggest one or more labels per message, such as a client or project. The user applies them.
- Track tasks, snoozes and expected replies by person and deadline independently of unread status.
- Compose brief or illustrated long-form mail by keyboard. Preserve the author’s words, match figure labels to body text and include plain text.
- Keep scheduling and shared availability in Calendar.
- Predict decisions with a System 1 model, one that makes fast, intuitive judgments. Kev and Laya are two examples. Compare them and future models on the same real decisions, separate from sample data. Give each model only the context available before the action. Match predictions by decision ID and model version.
