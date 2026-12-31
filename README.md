# Sudora

Sudora is a keyboard-first mail and calendar client for macOS. It connects directly to your own IMAP and SMTP servers and to an ownCloud, Nextcloud or other CalDAV calendar, and keeps your mail and calendar on your Mac. It has no third-party dependencies.

## Build and run

Use Xcode 26+ and macOS 26+ on an Apple silicon Mac with FileVault turned on.

```bash
scripts/app.sh reading && open Sudora.app
```

There are two builds. They share the same mail and settings on the Mac.

| Build | What it can do |
| --- | --- |
| `reading` (default) | Reads mail. The code that changes or sends mail isn’t compiled in. |
| `full` | Everything, including changing and sending mail. |

The script signs the app with your Apple Development or Developer ID certificate if the Mac has one, so the Keychain recognizes each new build. Without one, macOS asks for access to the saved password after every build.

`swift run Sudora` also works. Set `SUDORA_STAGE` to choose the build and `SUDORA_HOME` to use a different data folder. “Look around with sample mail” opens 18 fictional conversations without an account.

## Install and update

Sudora needs macOS 26+ on Apple silicon with FileVault turned on. Install it with [Homebrew](https://brew.sh):

```bash
brew install --cask shaunobi/tap/sudora
```

About ten seconds after it opens, an installed copy runs the same two commands you would, in the background: `brew update`, then `brew upgrade --cask shaunobi/tap/sudora`. Sudora stays open while Homebrew replaces it, and the new version starts the next time you open it. Mail, drafts and unsaved changes stay. Homebrew’s output from the last check is in `updates.log`, next to the mail.

After an update, Sudora opens with a list of what’s new since you last read it and shows it each time until you choose Done. To see every note again, press ⌘K and choose “Show what’s new”.

Copies that Homebrew didn’t install never update themselves. That includes builds from `scripts/app.sh` and `Sudora.dmg` from the [latest release](https://github.com/shaunobi/sudora/releases/latest).

Every push to `main` that changes more than documents is tested, signed, checked by Apple and released by GitHub, which then puts the new version in `Casks/sudora.rb` in [shaunobi/homebrew-tap](https://github.com/shaunobi/homebrew-tap).

## Reading and changing mail

Sudora opens on **Unread**, at the top of the list. The thread with the newest message or unsent draft is on top. J and K, or the arrow keys, move down and up one thread at a time and stop at every one. A thread opens on its oldest unread message, or its newest message if everything is read. In lists that also hold read mail, ⇧J and ⇧K go to the next thread with unread mail. The open thread keeps its place in the list until you leave it, even when something new arrives in it. New mail and anything you write join Unread, and nothing leaves it until you sync with **$**, even after you read, archive or delete it. The number of unread messages in Unread is also on the Dock icon.

Sudora sorts your mail into inboxes by itself. **All** holds every thread, sent and archived ones included, except mail in Trash, Spam and Drafts. A thread that’s still in the inbox shows its inbox and sent messages there. **Unread** is the only one limited to unread mail. It also holds threads you started that nobody has answered by the date you set. **Sent** holds every thread you’ve written in. Each company you regularly exchange mail with gets its own inbox, named from its messages, until it has been quiet for 60 days. **Newsletters**, **Notifications** and **Other** hold the rest. These list all their mail in the inbox, read and unread, with the number unread. Tab stops at All, Unread, Sent and the inboxes that have a thread in the unread list. Click any other, or press G and type its name. Sorting happens on your Mac, follows fixed rules and changes nothing on the server.

Drag the space between the list and the reader to resize them. Double-click it to go back to the default.

Moving through mail never marks it read. Press U to mark a message read, or unread if it’s read. U then moves on: to another unread message in the thread if there is one, otherwise to the next thread in the direction you’re going. At the end of the list it stays put. A filled dot means unread, and an outlined dot means read. In the list, a thread’s name and subject are bold only while it has unread messages. The dot there shows the number of unread messages when there are two or more, and a plus sign above 9. Queueing a reply or forward also marks the message you answered or forwarded read.

Press P to push a thread to a later date. Pick a time or type one, such as “fri 2pm”, “3 days” or “jan 5”. It stays in the list with its date, and P takes it back, until you press **$**. It comes back on top, marked Returned, at that time, or earlier if someone replies. The date is saved right away, so if you quit first the thread is out of the list when you reopen Sudora. U takes the mark off. Dates without a time mean 8 AM. Pushed threads stay in the inbox on the server, so other Macs and mail apps still show them.

When the latest message in a thread is yours, sent or queued, P waits for a reply instead. Pick when you want to hear back by. The thread keeps its place, marked with the date it’s waiting until, and shows in All even if you’ve archived it. A reply ends the wait and arrives like any new mail. Out-of-office replies don’t count. If nobody has replied by then, the thread comes back on top of Unread, marked No reply. Press U when you’re done with it, or P to wait again.

Every message in a thread is shown in full. Text quoted from an earlier message in the thread is folded behind “•••”, unless someone changed it or wrote between its lines. Click “•••” or press . to show or hide it. The outlined message is the current one. Reply, forward and the other keys act on it, and clicking a message makes it current.

The map on the right shows the whole thread as you see it, with the current message outlined and the part on screen shaded. Click a message to go to it, or drag to scroll.

The mail server tells Sudora about new inbox mail right away if it supports IMAP IDLE. Sudora also checks every minute.

Changes to mail wait on your Mac, and threads to archive or delete carry a mark. The **$ sync** button counts everything that’s waiting. Press **$** to see the list and sync it with the mail server. The count turns into a spinner until it’s done. If changes are waiting when you quit, Sudora asks whether to sync first. Press Return to quit without syncing, and they stay on your Mac for next time. Delete moves mail to Trash, and Sudora never empties Trash. Spam moves to the server’s Junk folder. Marking a thread in Junk again moves it back to the inbox. Sudora never reports spam or unsubscribes.

Messages are written in the reader, as part of their thread, with bold, italic, underline, lists and links. Start a line with “- ” or “1. ” for a list. The original message keeps its look below your reply. Arrow down into it to trim it or write between its lines, or choose “Leave out” to send without it. ⌘V or dragging puts pictures and screenshots in the text at full quality. Every message also carries a plain text version. A reply or forward stays in the thread it came from. ↩ reopens a thread’s unsent draft from any of its messages. ⌘↩ puts a message in line to send and returns you to the message you were on, and you can still edit it. It’s sent only when you press **$** and confirm, after a last look at every recipient. Answers to invitations (Y, M for maybe, N) wait the same way, and an accepted meeting goes on your calendar when its reply is sent. Quitting never sends anything unless you choose to sync first and confirm.

| Keys | Action |
| --- | --- |
| J / K · ↓ / ↑ | Next thread down / up the list. Threads you’ve archived, deleted, pushed or marked as spam stay in the path until you sync. Hold to keep moving. |
| ⇧J / ⇧K · ⇧↓ / ⇧↑ | Next thread down / up with unread mail. |
| Tab / ⇧Tab | Next / previous inbox: All, Unread, Sent and those with unread mail. |
| Home / End | Newest / oldest thread in the list. |
| [ / ] · Esc | Older / newer message in the thread. Esc returns to your place. |
| Space / ⇧Space · Page Down / Up | Page down to older or up to newer messages in this thread, two-thirds of a page at a time. ⇧Page Down and ⇧Page Up jump a whole message. Option pages without leaving the message you’re on. |
| U | Mark read or unread, and move on. |
| E · D or Delete · ! | Archive, delete, or mark the thread as spam. The same key takes it back. |
| P · ⇧P | Push the thread to a later date, or wait for a reply if the latest message is yours. P again takes a push back. See pushed and waiting threads and bring one back. |
| ⌘Z | Undo. |
| $ | Review, then sync changes and send waiting messages. |
| C · R · A · F | New message, reply, reply all, forward. |
| ⌘↩ · ↩ · Esc | Queue the message to send, edit an unsent message, close it and keep the draft. |
| ⌘B · ⌘I · ⌘U · ⇧⌘X | Bold, italic, underline, strikethrough. |
| ⇧⌘7 · ⇧⌘8 · ⌘K | Numbered list, bulleted list, link. Tab and ⇧Tab change a list item’s level. |
| / · G · ⌘R | Search all mail, go to an inbox, folder or draft, check for mail. |
| V · ⇧V | Load images in this message, always load them from this sender. ⇧V again stops. |
| . | Show or hide quoted text. |
| O · I | Open the attachment, show the sending app. |
| Y · M · N | Answer an invitation yes, maybe or no. On a guest’s answer, Y updates the guest list. The same key takes it back. |
| ⌘K or ? | Every command you can use right now, with its keys. While writing, it’s ⇧⌘K. |

Designed email appears as it was designed, with scripts off and internet images blocked until you press V. ⇧V always loads them for that sender, except in Junk. The list of senders stays on your Mac.

## Calendar

⌘1 shows mail and ⌘2 shows the calendar, as a day, week, month or list. Each screen keeps its place while you use the other.

New events, edits, deletions and answers wait on your Mac like mail does. Press **$** to see each change and everyone who will be told, then sync and send. Sudora sends the invitations, updates and cancellations itself, from your mail account. Invitations, answers and cancellations that arrive by mail wait under **Updates** until you apply them. You can also apply an answer from its email: Y updates the guest list, and **$** in mail syncs calendar changes along with the rest.

When you invite people, the editor shows when each of them is busy that day and offers the next weekday time between 9 and 5 when everyone is free (⇧⌘F). It uses calendars they share with you and servers that answer busy-time requests. It says so when it can’t see someone’s schedule.

Use ⌘K, “Connect a calendar account…” to add more accounts.

If the server holds several copies of an event, Sudora shows it once. The copy saved last decides whether a date of a repeating event was removed or declined, and a removed date stays on the calendar crossed out. When the copies still disagree, the date shows a warning. Choose “Ignore the other copies” to go by the newest one. “Clean up duplicate copies…” removes extra copies whose dates and answers agree, after **$**.

| Keys | Action |
| --- | --- |
| J / K | Next / previous event. |
| ← / → · T · G | Earlier / later, today, go to a date. |
| 1 · 2 · 3 · 4 | Day, week, month, list. |
| C · ↩ · D or Delete | New event, edit, delete. |
| Y · M · N | Answer yes, maybe or no. |
| O · R | Open the event’s link, write to everyone invited. |
| U · / · L | Next update, search, show or hide calendars. |
| ⌘Z · $ | Undo, review and sync. |
| ⌘K or ? | Every command you can use right now, with its keys. |

## What is stored

Everything is in `~/Library/Application Support/Sudora`. Passwords are in the Keychain. Mail is downloaded in full except attachments, which are fetched when opened.

`decisions.jsonl` records what you did with each message, for training a model later: the action, time, status before and after, and scrambled message IDs. It has no text, subjects or addresses, and it’s never uploaded. “Remove account from this Mac” erases all of this.

## Tests

`swift test` runs against a practice mail and calendar server that starts on the Mac. Set `SUDORA_STAGE` to `full` to test syncing and sending.

## Product direction

None of this is built yet.

- Filter one reader for recent deliveries, codes, links, spam, backlog and meeting documents. Sort by project as well as by company.
- Track tasks, snoozes and expected replies by person and deadline independently of unread status.
- Compose brief or illustrated long-form mail by keyboard. Preserve the author’s words, match figure labels to body text and include plain text.
- Pass Google’s review. Until then Google shows an “unverified app” warning at sign-in, and only 100 people in total can connect a Google calendar.
- Support Google and Microsoft mail accounts.
- Predict decisions with a System 1 model, one that makes fast, intuitive judgments. Kev and Laya are two examples. Compare them and future models on the same real decisions, separate from sample data. Give each model only the context available before the action. Match predictions by decision ID and model version.
