# Working on Sudora

- Commit directly to `main`. The active agent is the sole committer to `main` at any given time.
- Target macOS 26 or newer on Apple silicon Macs capable of running small to medium local models with MLX.
- Keep the codebase small. Look for code to delete as actively as you look for code to write.
- Sudora has no third-party dependencies. Get explicit user approval before adding any dependency, including build or test tooling.
- Express behavior through code and tests. Only add code comments that cite a specific external source.
- Keep disk access, networking, parsing and model work off the UI thread. Test changes with `swift test` in both builds: set `SUDORA_STAGE` to `reading` and `full`.
- Code that changes or sends mail goes inside `#if CHANGES`, so the `reading` build can’t contain it.
- Add a note to `Sources/SudoraCore/Resources/whats-new.json` in the same commit as any change a person would notice. Put it under today’s date, with the newest date first, and say in plain words what they can do now. Skip fixes and internal work nobody would notice. If a change alters something already noted under today’s date, correct that note. Changing a note’s date or title shows it again to people who have read it.
- Actions and keys are separate. `Actions.swift` lists what can be done while reading mail, writing mail, in the calendar and editing an event. `Shortcuts.swift` holds one table of keys for each. To change a shortcut, change only its table. Menus, hints and the command palette read their keys from it, so never write a key anywhere else in the app. Every action belongs in the command palette when it can be used.
- Never put real mail, addresses or passwords in code, tests, logs or commits.

## Product rules

- Sudora is a general-purpose mail client for anyone to download. Keep names, accounts, clients, paths and habits specific to one person out of the app and its sample mail.
- Keep the interface a standard email interface, in the family of Superhuman, Mutt, Thunderbird and Outlook. Use plain, conventional email wording. No AI marketing language.
- Be opinionated. Offer one workflow instead of settings that accommodate others.
- AI is built in, with no on/off switch. Set minimum requirements instead: Apple silicon and the ability to run local models with MLX.
- The first version has no models. It records decisions on the Mac so later models have something to learn from.
- Threads are sorted by their newest message, unsent drafts included, with the newest on top. There is no other sorting. Lists open at the top. J and K move down and up one thread at a time and stop at every thread. Shift+J and Shift+K stop only at threads with unread mail. The arrow keys do the same. The open thread doesn’t move until it’s left. A thread that returns from a later date counts as new at that time.
- Moving through mail never marks it read. U does, or marks a read message unread. It always moves on: to another unread message in the thread, otherwise to the next thread in the direction the user is going. A filled dot means unread and an outlined dot means read, and nothing else marks mail as read except queueing a reply to it or a forward of it.
- Show every message in full. Fold quoted text only when it matches an earlier message in the thread exactly. When in doubt, show it.
- The current message is outlined in the reader and the map, because every action applies to it.
- The signature is added when a message is started, whether new, a reply or a forward, and never to answers to invitations. It sits below the writing and above the quoted message. A line with “-- ” comes before it only when nothing is quoted. A draft keeps the signature it started with, and “Leave out” removes it from one message. There is no setting for any of this.
- Think in threads. Replies and forwards stay in the thread they came from. Lists are always by date, with no title and no separate place for unsent mail.
- Mail is sorted into inboxes automatically, with no manual labels. All comes first and holds every thread, sent and archived ones included, except Trash, Spam and Drafts. Unread is next, is where Sudora opens, and is the only one limited to unread mail. Then come Sent, companies, Newsletters, Notifications and Other, which list all their mail. Tab and Shift+Tab move between All, Unread, Sent and those with unread mail. Sorting never changes mail on the server.
- Unread is fixed at launch. New mail and unsent messages join it, and nothing leaves until changes are synced.
- P pushes a thread to a later date. When the latest message is the user’s own, sent or queued, P waits for a reply instead: the thread keeps its place in All and comes back on top of Unread if nobody replies in time. Automatic replies don’t count.
- Changes, new messages and invitation replies reach the server only through **$** and a final confirmation that shows every recipient. Call this “sync” everywhere. Quitting with changes waiting asks whether to sync first, and Return quits without syncing. Delete always means move to Trash.
- Models only suggest. They never act on mail. The user takes every action.

## Color palette

| Role | Pantone TCX | Hex |
|---|---|---|
| Main, turquoise | 15-5519 Turquoise | `#45B5AA` |
| Rose | 17-1831 Carmine | `#BC4869` |
| Amber | 14-1045 Amber | `#EFAD55` |
| Violet | 18-3633 Deep Lavender | `#775496` |
| Dark turquoise, for text on white | 18-5020 Parasailing | `#00736C` |
| Pale turquoise, for backgrounds | 12-5409 Fair Aqua | `#B8E2DC` |
| Near-black | 19-5320 Ponderosa Pine | `#203B3D` |

- Use white text on rose and violet, and near-black text on turquoise and amber.
- Use mostly neutrals, some turquoise, and small touches of the rest.
- Pair color with a word or icon. Rose and violet look alike to people who have trouble seeing red.
- Hex values are screen approximations from a community list. Check a physical Pantone swatch before printing.
