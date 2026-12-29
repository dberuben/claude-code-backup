---
name: backup
description: Back up Claude Code config with the claude-backup CLI
argument-hint: "[dry-run] [pick] [only=skills,plugins,memory] [no-project] [no-history] [full] [strict-secrets] [include-env]"
allowed-tools: Bash(claude-backup:*)
---

You are running the `claude-backup` CLI. It is a standalone tool; do not assume
anything about Claude Code's internal state.

The user's arguments are: `$ARGUMENTS`

Map each space-separated keyword to a flag (ignore unknown words):

| keyword          | flag               |
|------------------|--------------------|
| `dry-run`        | `--dry-run`        |
| `no-project`     | `--no-project`     |
| `no-history`     | `--no-history`     |
| `full`           | `--full`           |
| `strict-secrets` | `--strict-secrets` |
| `include-env`    | `--include-env`    |
| `only=<a,b,…>`   | `--only <a,b,…>`   |

`only=` takes a comma-separated list among: `settings agents commands hooks
skills mcp claude-md memory history plugins`. It cannot be combined with
`no-history` or `include-env`.

If the arguments contain `pick`, do not run a backup yet. Ask the user which
categories they want, showing this list, and let them choose several:

- `settings` — settings.json and ~/.claude.json
- `agents` — their custom agents
- `commands` — their slash commands
- `hooks` — their hook scripts
- `skills` — their skills
- `mcp` — MCP servers (~/.claude.json, .mcp.json)
- `claude-md` — CLAUDE.md and the files it imports
- `memory` — what Claude remembers, per project
- `history` — past conversations (can be several GB)
- `plugins` — the list of installed plugins

Then run `claude-backup --only <their choice>`. If they want everything, run a
plain `claude-backup`. Never run `claude-backup --interactive` yourself: it
needs a real terminal and fails here.

Then run `claude-backup` with the mapped flags via the Bash tool, for example:

- `/backup` → `claude-backup`
- `/backup dry-run` → `claude-backup --dry-run`
- `/backup no-history` → `claude-backup --no-history`
- `/backup only=skills,plugins,memory` → `claude-backup --only skills,plugins,memory`
- `/backup pick` → ask which categories, then `claude-backup --only <choice>`
- `/backup dry-run strict-secrets` → `claude-backup --dry-run --strict-secrets`

Report the resulting archive path and surface any secret warnings the tool
prints. If the `claude-backup` command is not found, tell the user to run the
project's `install.sh` and ensure `~/.local/bin` is on their PATH.
