# Sudora

Sudora is a keyboard-first mail client for macOS. It connects directly to your own IMAP and SMTP servers, keeps your mail on your Mac, and adds meetings you accept to an ownCloud, Nextcloud or other CalDAV calendar. It has no third-party dependencies.

## Build and run

Use Xcode 26+ and macOS 26+ on an Apple silicon Mac with FileVault turned on.

```bash
scripts/app.sh reading && open Sudora.app
```

There are three builds. They share the same mail and settings on the Mac.

| Build | What it can do |
| --- | --- |
| `reading` (default) | Reads mail. The code that changes or sends mail isn’t compiled in. |
| `testing` | Saves read marks. Sends only to your own address, plus any listed one per line in `test-addresses.txt` in the data folder. Archives and deletes only mail from your own address. |
| `full` | Everything. |

The script signs the app with your Apple Development or Developer ID certificate if the Mac has one, so the Keychain recognizes each new build. Without one, macOS asks for access to the saved password after every build.

`swift run Sudora` also works. Set `SUDORA_STAGE` to choose the build and `SUDORA_HOME` to use a different data folder. “Look around with sample mail” opens 18 fictional conversations without an account.

## Reading and changing mail

Newest mail is always on top. Sudora opens on the oldest unread message, or on the newest message when everything is read. **Triage** works up from there through unread mail. **Read through** visits every message, including your replies.

A message is marked read when you move to it with K or J. Press U while you’re on it to mark it unread, and it stays unread when you move on. The message shown when the app opens is marked read once you step away from it.

To see only unread threads, choose “Filter to unread” from **⌘K**. Threads you read stay in the list until you stop filtering.

Changes to mail wait on your Mac, and each affected thread carries a mark. Press **$** to see the list and save it to the mail server. Delete moves mail to Trash. Sudora never empties Trash.

| Keys | Action |
| --- | --- |
| K / J | Next message up / previous message down. Shift jumps a thread. |
| [ / ] · Esc | Older / newer message in the thread. Esc returns to your place. |
| Page Down / Up | Page through the messages in this thread, two-thirds of a page at a time. Shift jumps a whole message. |
| ↑ / ↓ | Scroll the reader. Shift scrolls the list. |
| U · E · D · Space | Mark unread or read, archive thread, delete thread, tag. E or D again takes it back. |
| ⌘Z | Undo. |
| $ | Review and save changes to the mail server. |
| C · R · A · F | New message, reply, reply all, forward. |
| ⌘↩ | Review and send. |
| / · G · ⌘R | Search all mail, go to a folder or draft, check for mail. |
| V · O · I | Load images in this message, open the attachment, show the sending app. |
| ⌘K or ? | Every command. |

Designed email appears as it was designed, with scripts off and internet images blocked until you press V.

## What is stored

Everything is in `~/Library/Application Support/Sudora`. Passwords are in the Keychain. Mail is downloaded in full except attachments, which are fetched when opened. Tags stay on the Mac.

`decisions.jsonl` records what you did with each message, for training a model later: the action, time, status before and after, and scrambled message IDs. It has no text, subjects or addresses, and it’s never uploaded. “Remove account from this Mac” erases all of this.

## Tests

`swift test` runs against a practice mail and calendar server that starts on the Mac. Set `SUDORA_STAGE` to `testing` or `full` to test saving and sending.

## Product direction

None of this is built yet.

- Filter one reader for recent deliveries, codes, links, spam, backlog and meeting documents. Suggest one or more labels per message, such as a client or project. The user applies them.
- Track tasks, snoozes and expected replies by person and deadline independently of unread status.
- Compose brief or illustrated long-form mail by keyboard. Preserve the author’s words, match figure labels to body text and include plain text.
- Show the calendar itself, with shared availability.
- Support Google and Microsoft accounts, and package the app for download.
- Predict decisions with a System 1 model, one that makes fast, intuitive judgments. Kev and Laya are two examples. Compare them and future models on the same real decisions, separate from sample data. Give each model only the context available before the action. Match predictions by decision ID and model version.
