# Moorings

[![Release](https://img.shields.io/github/v/release/AlexisSoto/moorings)](https://github.com/AlexisSoto/moorings/releases/latest)
[![CI](https://github.com/AlexisSoto/moorings/actions/workflows/ci.yml/badge.svg)](https://github.com/AlexisSoto/moorings/actions/workflows/ci.yml)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-lightgrey)](#install)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue)](LICENSE)

[Français](README.fr.md)

**See and control every dev server on your Mac, from the menu bar: which one runs, from which git worktree, on which port.**

<p align="center">
  <img src="docs/images/switch-worktree.gif" width="460" alt="In the menu, a click switches the “shop” project from its checkout worktree to its search worktree, on the same port 4000. Another click starts “api”.">
</p>

## Why

With git worktrees, several branches of a project are open at once, each in its own folder. Add coding agents (Claude Code, Codex) that each start a server, and simple questions become hard:

- What is running on port 3000, and from which branch?
- Is that server mine, or left behind by an agent that finished an hour ago?
- How do I look at another branch without hunting for the right terminal?

Moorings answers them in one place, and does the switching for you.

## What you can do with it

### See what runs, and switch branch in one click

Each project shows the worktree it serves, for how long, and its port: click the port to open the browser. **⇆** stops the server and starts the one of another worktree on the same port, so your bookmarks, cookies and callbacks keep working. Projects can also run several worktrees side by side, with a port each.

### Start a branch without the chores

Type a name. Moorings creates the branch and its worktree, links the files git ignores (`.env`, certificates), installs the dependencies and starts the server.

<p align="center">
  <img src="docs/images/new-worktree.gif" width="460" alt="“New worktree” is clicked, “feat/gift-cards” is typed, and the project runs from that new worktree.">
</p>

### Know when an agent needs you

A notification tells when Claude Code or Codex is done, or when Claude Code waits for your permission. A click takes you back to its window. Servers left by finished agents can be stopped together.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/agents-dark.png">
    <img src="docs/images/agents-light.png" width="420" alt="The menu lists two agents waiting: “Checkout in one page” needs a permission, “Typo-tolerant search” is done.">
  </picture>
</p>

### Follow each branch until it is merged

For each branch: the agents that worked on it, for how long, what they would cost at API prices, and the state of its PR or MR. Once it is merged, Moorings offers to delete the worktree, only when there is nothing to lose.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/activity-dark.png">
    <img src="docs/images/activity-light.png" width="420" alt="The activity page of “shop”: for each branch, the agents that worked on it, for how long and at what cost.">
  </picture>
</p>

### And also

- **Workers, databases and containers** started along with the project.
- **Claude and ChatGPT quotas** in the menu bar, if you want them.
- **A `moorings` command** that does the same in a terminal, for you and for your agents.

## How it works

1. **You follow a project.** Moorings works out its start command from the repository: Node, monorepos, Rails, Laravel, Django, Phoenix, `Procfile`, `Makefile`… Anything else takes one command to type.
2. **It looks at what runs.** Moorings asks macOS which processes listen on a port and from which folder, then matches the folder with a git worktree. That is why it also shows servers started in a terminal or by an agent: nothing to wrap, nothing to add to your project.
3. **It starts and stops for you**, with your own shell and versions (nvm, `.nvmrc`…). Servers live on their own: quitting Moorings does not stop them.

The [guide](docs/guide.md) covers everything in detail.

## Install

macOS 14 or later, Apple Silicon or Intel. In English, French, Spanish or Chinese: the one of your Mac, or the one picked in the settings.

**With Homebrew**: `brew install --cask AlexisSoto/tap/moorings`

**From a release**: download the DMG from the [releases page](https://github.com/AlexisSoto/moorings/releases) and drag Moorings to Applications.

**From source**, with Xcode 26 or later:

```sh
git clone https://github.com/AlexisSoto/moorings.git
cd moorings
./build.sh install
```

This replaces `/Applications/Moorings.app`, opens it, and links the `moorings` command into `~/.local/bin`.

## Getting started

1. Click the icon in the menu bar, then **+**: Moorings lists the repositories it finds. Click those you want to follow.
2. **▶** starts the server. The first time, choose which worktree.
3. **⌃⌥S** opens the menu from anywhere: type a name, then ↩.

Or in a terminal, from any worktree:

```sh
moorings follow          # follow this repository
moorings start           # start its server from this worktree
moorings logs -f
moorings new feat/cart   # new worktree on a new branch
```

## What it does on your Mac

- No server, no account, no telemetry. The only network calls go through tools you already signed in to, read-only: `gh`, `glab`, `claude` and `codex`.
- It never runs `git checkout`, `stash` or `fetch`, never deletes a branch, and never uses `--force` with git.
- Nothing a repository contains runs before you follow it, and settings a repository proposes apply only once you accept them.

Details: [guarantees](docs/guide.md#guarantees-for-agents), [files and network](docs/guide.md#files-and-network), [security policy](SECURITY.md).

## Contributing

Bug reports, ideas and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md). Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## Licence

[MIT](LICENSE). Moorings is an independent project, not affiliated with Anthropic, OpenAI, GitHub, GitLab or Docker.
