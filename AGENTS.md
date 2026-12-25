# Working on Sudora

- Commit directly to `main`. The active agent is the sole committer to `main` at any given time.
- Target macOS 26 or newer on Apple silicon Macs capable of running small to medium local models with MLX.
- Keep the codebase small. Look for code to delete as actively as you look for code to write.
- Sudora has no third-party dependencies. Get explicit user approval before adding any dependency, including build or test tooling.
- Express behavior through code and tests. Only add code comments that cite a specific external source.
- Keep disk access, networking, parsing and model work off the UI thread. Test changes to inbox behavior with `swift test`.
