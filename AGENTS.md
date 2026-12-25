# Working on Sudora

- Commit directly to `main`. The active agent is the sole committer to `main` at any given time.
- Target macOS 26 or newer on Apple silicon Macs capable of running small to medium local models with MLX.
- Keep the codebase small. Look for code to delete as actively as you look for code to write.
- Sudora has no third-party dependencies. Get explicit user approval before adding any dependency, including build or test tooling.
- Express behavior through code and tests. Only add code comments that cite a specific external source.
- Keep disk access, networking, parsing and model work off the UI thread. Test changes to inbox behavior with `swift test`.

## Product rules

- Sudora is a general-purpose mail client for anyone to download. Keep names, accounts, clients, paths and habits specific to one person out of the app and its sample mail.
- Keep the interface a standard email interface, in the family of Superhuman, Mutt, Thunderbird and Outlook. Use plain, conventional email wording. No AI marketing language.
- Be opinionated. Offer one workflow instead of settings that accommodate others.
- AI is built in, with no on/off switch. Set minimum requirements instead: Apple silicon and the ability to run local models with MLX.
- Models only suggest. They never act on mail. The user takes every action.
