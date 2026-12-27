# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [1.0] - 2026-12-27

First public version.

### Added

- Menu of every running dev server, by project and git worktree: start, stop, restart, switch, logs, browser, editor, keyboard shortcut.
- New worktrees from the menu or with `moorings new`, with shared files and dependencies.
- Projects recognised without setup: Node, monorepos, Rails, Laravel, Django, Phoenix, Deno, `Procfile`, `justfile`, `Taskfile.yml`, `Makefile`. Any other with its command.
- Several commands per project, and the containers of Docker Compose.
- Worktrees side by side despite a fixed port, each on its own.
- Settings shared in the repository with `.moorings.json`, used once accepted.
- Notifications for servers and for Claude Code and Codex agents, and a way back to them.
- Activity per branch: time and cost of agents, state of PRs and MRs, cleanup of finished worktrees.
- Claude and ChatGPT quotas in the menu and the menu bar.
- `moorings` command, and a skill that teaches agents to use it.
- Cursor, Gemini CLI, Antigravity, Qwen Code, Kimi Code, OpenCode, Copilot CLI and others: found on the Mac, never stopped, their servers marked as an agent's, and taught the skill.
- English, French, Spanish and Chinese, picked in the settings or from the Mac. Apple Silicon and Intel.
