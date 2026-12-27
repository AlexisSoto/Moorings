# Moorings guide

[Français](guide.fr.md) · [Project home](../README.md)

- [Menu](#menu)
- [Quotas](#quotas)
- [Activity and cleanup](#activity-and-cleanup)
- [Config](#config)
- [Recognised projects](#recognised-projects)
- [Monorepos](#monorepos)
- [Several commands](#several-commands)
- [One port per worktree](#one-port-per-worktree)
- [Containers](#containers)
- [Shared settings](#shared-settings)
- [Skill for agents](#skill-for-agents)
- [Guarantees for agents](#guarantees-for-agents)
- [Terminal](#terminal)
- [Files and network](#files-and-network)

## Menu

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/menu-dark.png">
    <img src="images/menu-light.png" width="420" alt="The menu: the “shop” project serves its checkout worktree on port 4000, with its other worktrees below; “blog” is running, “api” is stopped.">
  </picture>
</p>

- The number in the menu bar counts every running server, in a followed project or not. The tooltip has the details. The percentage is that of the subscription quota (see [Quotas](#quotas)).
- **⌃⌥S** opens the menu from anywhere: type a name (project, app, worktree, branch), ↑ ↓ to choose, ↩ to start or open. The shortcut can be changed in the settings.
- A running project takes two lines: the worktree being served, for how long, and its ports, to click to open the browser. A stopped project takes one.
- **▶** starts the last choice made for the project (worktree and app), or opens the list the first time; **■** stops. Clicking the name of the worktree opens the list to change it.
- The name of the project expands it: memory, **Logs** (those of the previous run included), editor, other worktrees. **⇆** switches to another worktree in place of the running one.
- **New worktree** (expanded project, or right-click): type the name of a branch. If it does not exist, it is created from the working branch (`develop`, `main`, `master`…, or its copy on `origin` when that one is ahead); otherwise the worktree takes it over, remote ones included. Shared files are linked, then, if you want, the server is started and the editor opened. The folder goes with the other worktrees of the project, or in `<repository>-worktrees`, next to the main checkout.
- The main checkout is shown under the name of its branch. The search and the `moorings` command also know it as `main`.
- Right-click a port: copy its address, or its address on the local network to test from a phone. The latter is offered only when the server listens beyond `localhost`.
- Unusually high memory and CPU are shown in orange, even when the project is collapsed.
- Notification when a server is ready or crashes while the menu is closed, with “Show logs” and “Start again”.
- Notification when an agent, Claude Code or Codex, is done after 30 s of work or more, and when Claude Code has been waiting for your permission or your answer for 10 s, with “Go there”. An orange dot stays on the icon until the menu is opened, which lists these agents, blocked ones first: a click brings back the editor window or the terminal the session runs in, on the tab of the conversation in VS Code and its derivatives (Cursor, Windsurf…). An agent leaves the list when you go there, when you answer it, or after 12 h; **✕** empties the list. Codex writes nowhere that it is waiting for a permission: it then looks like it is working. For Codex, “Go there” brings back the window, not the conversation.
- Dependencies: when the lockfile has changed since the last installation, starting offers to reinstall.
- Servers left by agents that are done: one button stops them all.
- After a restart of the Mac, the menu offers to start again the servers that were running.
- The **+** of a server outside any project offers to follow its folder or to attach it to an existing project.

## Quotas

At the top of the menu, one line per subscription, Claude and ChatGPT: session and week, with the percentage used, a bar and the time it resets. The mark on the bar shows where use at a steady pace would be.

- **Blue**: below that pace. **Orange**: above it, the limit would be reached before the reset. **Red**: 90% or more.
- On hover: the estimate at the reset or the time the limit would be reached, the time left, limits specific to a model, the age of the figures.
- In the settings: which subscriptions the menu shows and, independently, what the menu bar shows: nothing, Claude, ChatGPT or the average of both.
- The menu bar gives the session, or the week if it is closer to its limit. In the average, each subscription counts for half, pace included: one that runs out is offset by the other. If only one answered, its figure is shown.

The figures come from the `claude` (`/usage`) and `codex` (`app-server`) commands, with the account they are signed in to: Moorings reads no credentials. Reading them uses no quota. It happens every 2 min while the menu is open; when it is closed, every 10 min if an agent is working, every 30 min otherwise. Neither source is guaranteed by its vendor: if one changes, the line keeps the last figures, greyed out after an hour, and hovering tells why.

## Activity and cleanup

Last line of an expanded project, or right-click a project or a worktree. One line per worktree or branch: current and past agents, cost, time worked, state of the PRs and MRs.

- **Cost**: the tokens at the public price of the API ([Anthropic](https://platform.claude.com/docs/en/about-claude/pricing), [OpenAI](https://developers.openai.com/api/docs/pricing)), cache reads included. It is a measure, not a bill: with a subscription, none of it is charged. `> $12`: the price of some of the models is not known. Prices are in [`Prices.swift`](../Sources/MooringsCore/Prices.swift). The tooltip breaks the tokens down.
- **Time**: how long the agents worked, long pauses left out.
- A session is counted by the folder and branch it works in. An agent started from the main checkout that edits another worktree is therefore counted on the main checkout.
- **PRs and MRs**: draft, open, checks, approval, conflicts, merged, for the project and its attached folders. A click opens the page.
- An agent is “waiting for you” when it handed back less than 12 h ago.
- Costs, times and agents come from the Claude Code and Codex sessions of this Mac. The index stays local, in `~/Library/Application Support/Moorings/`, and keeps the history of the sessions these tools delete.

PRs and MRs are read with `gh` (GitHub) and `glab` (GitLab), depending on the remote. These tools must be installed and signed in. With several `gh` accounts, Moorings tries the active one and then the others, and remembers the one that has access to the repository, without ever changing the active account. Moorings writes no token to disk. Along with reading the quotas, these are its only network calls, read-only.

A worktree is said to be **done** when its branch is merged (squash included, if its PR or MR says so) or its remote branch was deleted. Expanded, it shows what would be lost, or that nothing would. Two ways to clean up:

- **Delete**: offered only when there is nothing to lose, with a confirmation. Only folders that can be regenerated (`node_modules`, `dist`…) and `.log` files ignored by git go without being reported. The branch and its commits are kept.
- **Copy for an agent**: a message ready to paste, with the list, the state of each worktree and the rules to follow.

## Config

**+** button: the repositories found in the project folders (two levels deep), those an agent is working in first, then the ones last used with Claude Code. A click follows or unfollows. Command, installation, ports and files to link are worked out from the repository (see [Recognised projects](#recognised-projects)); unfollowing a project keeps its settings.

**Choose a folder…** follows any repository: if nothing in it tells how to start it, Moorings asks for the command.

**Settings** (gear, or right-click a project): everything can be changed there and is saved as you type. An invalid value is reported and not saved.

The file behind that window is `~/.config/moorings/config.json`, reloaded on the fly when edited by hand.

| Field | Role |
| --- | --- |
| `path` | Main checkout. Its worktrees are found with `git worktree list`. |
| `subfolder` | Folder of the repository to start and install in, when it is not the root (`web`). |
| `command` | Command run at the root of the worktree, or in `subfolder`, through the login shell (nvm, `.nvmrc`). Always in `sh` syntax, even with fish. |
| `port` | Fixed port: one worktree at a time, starting another one switches. Without `port`: worktrees side by side. |
| `parallel` | `true`: worktrees side by side despite a fixed `port`, each on its own (see [One port per worktree](#one-port-per-worktree)). |
| `ports` | Usual ports of a project with several servers: starting a worktree replaces those of the other one that hold them. |
| `url` | Address to open, `{port}` and `{worktree}` are replaced. Default: `http://localhost:{port}`. With a fixed `port`, it applies to that one only. |
| `links` | Files ignored by git, linked from the main checkout when missing (`.env`, `certs`). |
| `install` | Run once per worktree (if `node_modules`, `vendor`, `.venv`… is missing), then on request when the lockfile has changed. |
| `commands` | Other commands of the project, started one by one or along with it (see [Several commands](#several-commands)). |
| `shared` | Version of `.moorings.json` already accepted or ignored, written by Moorings (see [Shared settings](#shared-settings)). |
| `folders` | Other folders of the same product (a back end in a separate repository, for example): their servers and the activity of agents appear in this project. |
| `hidden` | Project no longer followed. |
| `scanRoots` | Folders in which to look for projects to follow. Servers found below them appear in “Other servers”. |

## Recognised projects

| Files at the root | Command |
| --- | --- |
| Rails (`Gemfile`, `bin/rails`) | `bin/dev` or `bin/rails server`, port 3000 |
| Laravel (`artisan`) | `composer run dev` or `php artisan serve` |
| Django (`manage.py`) | `runserver` with uv, Poetry, Pipenv or a `venv`, port 8000 |
| Phoenix (`mix.exs`) | `mix phx.server`, port 4000 |
| `package.json` | `dev`, `start` or `serve` script, with npm, pnpm, yarn or bun |
| `Procfile.dev`, `deno.json`, `justfile`, `Taskfile.yml`, `Makefile` | `dev`, `start` or `serve` task |
| `Procfile` | `foreman start` |

The first one in the list wins. If the root tells nothing, choose the subfolder of the repository that holds the app: it is started there. For any other project, or another choice, the command is typed when following it, or in the settings.

Recognised shells: zsh, bash, ksh and fish. With another one, commands go through zsh.

**Settings → General → Editor**: VS Code, Cursor, Windsurf, Antigravity, VSCodium, Zed, Sublime Text, Nova, the JetBrains IDEs, Android Studio or Xcode, among those installed.

## Monorepos

The apps of the repository can be started one by one or all together, each from the worktree you want. They are the packages declared in `workspaces` (`package.json`) or `pnpm-workspace.yaml`, `apps/*` otherwise, that have a `dev` script. Those whose script only recompiles (`tsc --watch`, `tsup`…) are left out: they are libraries. Starting `play` from another worktree only stops the server that holds the port of `play`.

A server started from any subfolder of the repository or of one of its worktrees belongs to the project, even if the worktree was deleted since. A separate repository is attached with `folders`.

## Several commands

A worker, a database, a second server: **Settings → Other commands**, or `commands` in the config.

```json
"commands": [
  { "name": "worker", "command": "npm run worker", "together": true },
  { "name": "db", "command": "docker compose up db", "port": 5432, "together": true },
  { "name": "studio", "command": "npm run studio", "port": 4983 }
]
```

- Each can be started alone, from the menu or by name (`moorings start shop:worker`), in the same folder and with the same linked files as the project. It has its own log.
- Without a `port`, it is a worker: Moorings expects no address, and one runs per worktree.
- `together`: started and stopped with the project, and moved along with it when switching. If its port is already held by a server of the project, that one is kept.
- A command with the name of an app of the monorepo replaces it.

## One port per worktree

A project with a fixed port serves one worktree at a time. To compare several: **Settings → Worktrees → Side by side, a fixed port each**, or `parallel` in the config.

```json
"command": "npm run dev -- --port {port}",
"port": 5173,
"parallel": true,
"url": "http://{worktree}.localhost:{port}"
```

- The main checkout keeps `port`. Every other worktree has its own, between 20000 and 29999, derived from its path: its address stays the same from one start to the next.
- The command receives it in the `PORT` variable, which Next.js, Rails, Express and others read. For those that ignore it, like Vite, put `{port}` in the command.
- `{worktree}` in `url`, optional, is replaced by the name of the folder. Cookies ignore the port: on `localhost`, signing in to one worktree often signs you out of the other, which a name each avoids. The server must accept that name (`allowedHosts`, `allowedDevOrigins`…).
- Whatever expects a precise address (OAuth redirect, CORS) works from the main checkout only, unless you allow the others.
- The other commands and the usual `ports` keep their ports: a database is shared between worktrees.

## Containers

An expanded project also shows the containers started by Docker Compose from one of its worktrees or attached folders, with their ports: those of Docker Desktop, OrbStack or any local engine behind the `docker` command. A click stops them, after a confirmation; their data stays. A container started by hand (`docker run`) does not tell its project and is not shown.

For a container to follow the project, make it one of its [commands](#several-commands) (`docker compose up db`, without `-d`) with its port. Stopping it leaves Compose the time to stop its containers.

## Shared settings

A repository can tell by itself how to work in it, in a `.moorings.json` committed at its root:

```json
{
  "command": "pnpm dev",
  "install": "pnpm install",
  "port": 5173,
  "links": [".env"],
  "commands": [{ "name": "worker", "command": "pnpm worker", "together": true }]
}
```

- Possible fields, all optional: `command`, `subfolder`, `install`, `port`, `parallel`, `ports`, `url`, `links` and `commands`, with the same meaning as in the config. **Settings → Shared settings** writes it from yours; reading it over and committing it is up to you.
- It is only a proposal. Moorings shows in the menu everything that would change, commands in full, and uses nothing before **Use**. **Ignore** keeps your settings. If the file changes, the question is asked again.
- What the file does not mention stays as you set it.
- A file is refused if a path leaves the repository, or if a text holds a line break or an invisible character. The reason is shown in the settings of the project.
- In a terminal, `moorings follow` prints the proposal and `moorings follow --shared` accepts it.

## Skill for agents

**Settings → General → Agents** lists the coding agents found on the Mac, all turned on until you turn one off: Claude Code, Codex, Cursor, Gemini CLI, Antigravity, Qwen Code, Kimi Code, OpenCode, GitHub Copilot CLI, CodeBuddy, Qoder, iFlow, Crush, Goose and Aider. Notifications, activity and costs exist for Claude Code and Codex only. Moorings never stops the process of an agent, on or off.

**Skill for agents**, in the same place, teaches them to go through the `moorings` command: look at what is running before starting a server, read its logs, not take the port of another worktree without asking, not use `--force` on their own.

It is written to `~/.claude/skills/moorings` for Claude Code and `~/.agents/skills/moorings`, the folder the others share, only for those turned on, and never replaces a `moorings` skill you wrote yourself. To remove it, delete these folders.

**Permissions**: you can allow `moorings list`, `moorings logs` and `moorings activity` in advance, which start nothing. Not `moorings *`: `start`, `restart` and `new --start` run the `dev` script as it is written in the worktree, which an agent or a remote branch may have changed. It is the same trust as for `npm run dev`. `follow --command` and `follow --shared`, which choose the commands, are refused outside a terminal; an agent that has a real terminal can get around it.

## Guarantees for agents

- No `checkout`, `stash` or branch deletion. Two git writes, without `--force` and only when you ask: `git worktree add`, with the new branch if it does not exist, and `git worktree remove`, after a confirmation. No `fetch`. Reads use `GIT_OPTIONAL_LOCKS=0`: no `index.lock` taken during the commit of an agent.
- Stopping targets the exact tree of the server (pid + start time), never a process group: agents share that of VS Code.
- Switching only stops the servers of the same project that hold the ports to take over. The other servers of agents stay in place.
- A confirmation is asked if the server was started by a Claude session that is still active.
- No command of a `.moorings.json` is run before you have accepted it.
- Looking for projects runs nothing of what they contain. Their files are read up to a size limit, and an app whose name holds an apostrophe, a backslash or an invisible character is not offered: that name is part of the command.
- A link (`.env`…) is never created if git does not ignore it in that worktree.

## Terminal

```sh
moorings list [--json]
moorings start [project][:app] [worktree] [--install] [--force]
moorings restart [project][:app] [worktree] [--force]
moorings stop [project][:app] [worktree]     # leaves the servers of an active agent
moorings open [project][:app] [worktree]
moorings logs [project][:app] [worktree] [-f] [-n lines]
moorings new [project][:app] <branch> [--from base] [--start]
moorings discover                            # projects found, ✓ = followed
moorings follow [folder] [--command command] [--shared]
moorings unfollow [project]
moorings activity [project] [worktree] [--days days] [--json]
```

Without a project, the command targets that of the current folder, and its worktree: `moorings start` is enough from a worktree, `moorings start :play` for a single app. `start` does not relaunch a server that is already running, it prints its address. `--force` also replaces the server of an agent that is still active.

`moorings new` creates a worktree like the menu does and prints its folder: `cd "$(moorings new feat/cart)"`. With `--start`, it also starts the server.

`moorings activity` gives everything Moorings knows: open agents, then cost, tokens, time, PRs and MRs of each branch. Without a project: all of them, even from the folder of one. `--days 7` keeps to the last seven days. `--json` adds the sessions, the models, the detail per day and what prevents a worktree from being deleted, enough for an agent or a script to write a report.

## Files and network

| Where | What |
| --- | --- |
| `~/.config/moorings/config.json` | Projects and settings. `MOORINGS_CONFIG` points to another file. |
| `~/Library/Application Support/Moorings/` | Index of the activity, dependencies installed per worktree, last quotas read, name of the `gh` account that has access to each repository. |
| `~/Library/Logs/Moorings/` | Logs of the servers, that of the previous run included. |
| `~/.local/bin/moorings` | Link to the app, if the command is installed. |
| `~/.claude/skills/moorings`, `~/.agents/skills/moorings` | Skill for agents, if installed. |

Moorings has no server, no account and no telemetry. Its only network calls go through tools already signed in on the Mac, read-only: `gh` and `glab` for PRs and MRs, `claude` and `codex` for the quotas.

The app used to be called Vigie: config, logs and preferences are taken over at the first start.

To uninstall: quit Moorings, then delete the app and the files above.
