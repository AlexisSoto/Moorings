# Security policy

## Reporting a vulnerability

Report it privately with [GitHub's form](https://github.com/AlexisSoto/moorings/security/advisories/new), not in a public issue. Say which version, what an attacker controls, and how to reproduce it.

You will get an answer as soon as possible. The fix is published with a release, and you are credited unless you would rather not be.

Only the latest release is supported.

## What Moorings defends against

Moorings runs with your rights, outside the macOS sandbox: it has to see processes, start commands and call git.

- **A hostile repository on your disk**, not followed yet. Finding it, listing it or reading its settings must run nothing it contains, freeze nothing, and hide nothing from you.
- **A hostile `.moorings.json`** in a repository you follow. Its commands must be shown in full, and must not run before you accept them.
- **Text written by others**: names of branches, folders, pull requests, logs. It must not drive your terminal or end up in a command.
- **Loss of work**: Moorings must not delete a worktree that holds something that exists nowhere else, nor stop a process that is not part of the server you chose.

## What it does not

- **The code of a project you follow.** Starting it runs its `dev` script as written in that worktree, exactly like `npm run dev`.
- **A program already running under your account**, which can do all that Moorings does. That includes an agent with a real terminal: do not allow `moorings *` in advance, only `moorings list`, `moorings logs` and `moorings activity`.
