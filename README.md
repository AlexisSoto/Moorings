# Vigie

[![CI](https://github.com/AlexisSoto/vigie/actions/workflows/ci.yml/badge.svg)](https://github.com/AlexisSoto/vigie/actions/workflows/ci.yml)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue.svg)](LICENSE)

[Français](README.fr.md)

A macOS menu bar app that shows which dev servers are running, from which git worktree, for how long and on which ports. Start, stop, restart, or switch from one worktree to another.

Made for people who work on several branches at once, alone or with coding agents (Claude Code, Codex) that each start their own server.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-dark.png">
    <img src="docs/images/menu-light.png" width="420" alt="The menu: the “shop” project serves its checkout worktree on port 4000, with its other worktrees below; “blog” is running, “api” is stopped.">
  </picture>
</p>

## Features

- **Every server at a glance**, whoever started it: you, Vigie or an agent. One click opens the browser, the logs or the editor.
- **One worktree in place of another**, on the same port, or several side by side with a port each.
- **New worktree** from the menu or the terminal: branch, folder, `.env` and dependencies are taken care of.
- **No setup for common projects**: Node, monorepos, Rails, Laravel, Django, Phoenix, `Procfile`, `Makefile`… Anything else takes one command.
- **Agents**: a notification when one is done or waiting for you, and a click to go back to it. What they cost and how long they worked, per branch, with the state of the PRs and MRs.
- **Cleanup** of the worktrees that are done, only when there is nothing to lose.
- **Workers, databases and containers** along with the project.
- **Claude and ChatGPT quotas** in the menu bar, if you want them.
- **A `vigie` command** that does the same, for you and for your agents.

The [guide](docs/guide.md) covers all of it.

## Install

macOS 14 or later, Apple Silicon or Intel. In English, or in French on a Mac in French.

**From a release**: download the DMG from the [releases page](https://github.com/AlexisSoto/vigie/releases) and drag Vigie to Applications.

**From source**, with Xcode 26 or later:

```sh
git clone https://github.com/AlexisSoto/vigie.git
cd vigie
./build.sh install
```

This replaces `/Applications/Vigie.app`, opens it, and links the `vigie` command into `~/.local/bin`.

## Getting started

1. Click the icon in the menu bar, then **+**: Vigie lists the repositories it finds. Click those you want to follow.
2. **▶** starts the server. The first time, choose which worktree.
3. **⌃⌥S** opens the menu from anywhere: type a name, then ↩.

Or in a terminal, from any worktree:

```sh
vigie follow          # follow this repository
vigie start           # start its server from this worktree
vigie logs -f
vigie new feat/cart   # new worktree on a new branch
```

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/activity-dark.png">
    <img src="docs/images/activity-light.png" width="420" alt="The activity page of “shop”: for each branch, the agents that worked on it, for how long and at what cost.">
  </picture>
</p>

## What it does on your Mac

- No server, no account, no telemetry. The only network calls go through tools you already signed in to, read-only: `gh`, `glab`, `claude` and `codex`.
- It never runs `git checkout`, `stash` or `fetch`, never deletes a branch, and never uses `--force` with git.
- Nothing a repository contains runs before you follow it, and settings a repository proposes apply only once you accept them.

Details: [guarantees](docs/guide.md#guarantees-for-agents), [files and network](docs/guide.md#files-and-network), [security policy](SECURITY.md).

## Contributing

Bug reports, ideas and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md). Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## Licence

[MIT](LICENSE). Vigie is an independent project, not affiliated with Anthropic, OpenAI, GitHub, GitLab or Docker.
