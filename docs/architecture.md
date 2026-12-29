# Architecture

`claude-code-backup` is a set of small Bash programs with no third-party
dependencies. It is split into thin executables (`bin/`) and a library of
sourced functions (`lib/`).

## Layering

```
bin/claude-backup          bin/claude-restore        bin/claude-backup-banner
   │  (arg parsing,            │  (arg parsing)            │  (renders banner)
   │   dispatch, doctor)       │                           │
   └──────────────┬───────────┴───────────────┬───────────┘
                  │ sources                    │
        ┌─────────▼─────────┐                  │
        │   lib/common.sh   │  version, logging, JSON, time/size,
        │                   │  backup-dir resolution, confirm()
        └───┬───────┬───────┘
            │       │ sources at load
   ┌────────▼─┐  ┌──▼──────────┐
   │platform. │  │ security.sh │   (always loaded by common.sh)
   │   sh     │  └─────────────┘
   └──────────┘
   lib/archive.sh   lib/restore.sh   lib/banner.sh  (loaded per entrypoint)
```

- **`lib/common.sh`** is sourced first by every entrypoint. It pulls in
  `platform.sh` and `security.sh` and defines shared state (`CCB_VERSION`,
  output mode, colors), logging (`log_*`, `die`), JSON escaping, time/size
  formatting, backup-directory resolution and `confirm()`.
- **`lib/platform.sh`** isolates every BSD-vs-GNU difference: `detect_platform`
  sets `CCB_PLATFORM` from `uname -s`, and `file_mtime` / `file_size` /
  `os_version` branch on it. **All** platform conditionals live
  here so the rest of the code stays portable.
- **`lib/security.sh`** is the heuristic secret scanner. It never prints secret
  values — only file paths and which pattern matched.
- **`lib/archive.sh`** builds the backup *plan*, stages files, writes the
  manifest, and creates the tarball. Entry point: `do_backup`. It also holds
  the interactive checklist (`ccb_pick_categories`).
- **`lib/restore.sh`** lists backups and performs the safety-checked restore.
  Entry points: `do_list`, `do_restore`. See [restore-safety.md](restore-safety.md).
  It also owns the **category table** (`CCB_CATEGORIES`,
  `ccb_category_relpaths`) shared by `claude-backup --only` and
  `claude-restore --only`, so both sides agree on what `skills` or `memory` mean.
- **`lib/verify.sh`** checks an archive (gzip stream, checksum, path safety).
- **`lib/remote.sh`** pushes a finished archive through a user command.
- **`lib/schedule.sh`** installs the recurring backup (launchd / systemd / cron).
- **`lib/banner.sh`** renders the status line. Entry point: `render_banner`.

## How a binary finds its libraries

Each `bin/` script begins with a small bootstrap that resolves its own location
(following symlinks portably, since macOS has no `readlink -f`) and then probes,
in order:

1. `$CLAUDE_BACKUP_LIB` (explicit override, used by the test suite)
2. `<self>/../lib` — running straight from a repo checkout
3. `<self>/../share/claude-code-backup/lib` — installed layout
4. `$HOME/.local/share/claude-code-backup/lib` — default install fallback

This is why the same binary works unmodified whether you run it from the cloned
repo or after `install.sh`.

## Archive format

A backup is a gzip-compressed tar with **relative** paths only:

```
manifest.txt
home/.claude/...
home/.claude.json
project/.claude/...
project/.mcp.json
project/CLAUDE.md
project/CLAUDE.local.md
```

Filename: `claude-code-backup-YYYY-MM-DD_HH-MM-SS_HOSTNAME.tar.gz`
(`…_HOSTNAME_partial.tar.gz` for a selective backup, see below).

**Staging without copying.** A real `~/.claude` can be multiple gigabytes, so
the backup never copies data to a temp dir. Instead `build_stage` creates a
`mktemp -d` containing only **symlinks** to the top-level sources
(`home/.claude -> ~/.claude`, etc.), then archives with `tar -czh -C <stage> .`.
The `-h` flag dereferences the symlinks so real contents are stored under
relative paths (`home/…`, `project/…`, `manifest.txt`) — no absolute or `..`
components, and the data is read+compressed exactly once.

**Pruning (`lib/common.sh: CCB_EXCLUDE_NAMES`, `archive.sh: ccb_tar_excludes`).**
Large/ephemeral directory names (plugin `cache`/`marketplaces`, `telemetry`,
`site-packages`, `node_modules`, …) are pruned via `tar --exclude` patterns
(`NAME` for bsdtar's basename match plus `*/NAME` for GNU tar's nested match),
which prune at *any depth* in tar's single pass — no manual tree walk.
`projects/` (history) is kept by default and dropped with `--no-history`;
`--full` disables all pruning. The small plugin manifests are always kept so a
restore knows which plugins/marketplaces to reinstall.

The manifest records timestamps (UTC + local), host/user, platform, OS version,
shell, Claude Code version (or `not found`), git repo/branch, the `categories:`
that were asked for (`all` for a complete backup), and the
included/skipped/pruned/warning lists.

## Selective backups (`--only`, `--interactive`)

A category is a short name for a list of archive paths, defined once in
`lib/restore.sh: ccb_category_relpaths`:

| category | paths (under `home/` = `~`, `project/` = current directory) |
|----------|--------------------------------------------------------------|
| `settings` | `.claude/settings.json`, `.claude/settings.local.json`, `~/.claude.json` |
| `agents`, `commands`, `hooks`, `skills` | `.claude/<name>/` (home and project) |
| `mcp` | `~/.claude.json`, `project/.mcp.json` |
| `claude-md` | `~/.claude/*.md`, `project/CLAUDE.md`, `project/CLAUDE.local.md` |
| `memory` | `~/.claude/projects/*/memory/` |
| `history` | `~/.claude/projects/` |
| `plugins` | `~/.claude/plugins/` (pruned like any backup unless `--full`) |

A path may contain one `*`; `ccb_category_entries` expands it and returns only
what exists. Backup looks under `$HOME` / `$PWD`, restore under the extracted
archive, so the same table drives both.

With `--only`, `build_plan` stages each selected path instead of the whole
`~/.claude`. Two rules keep that safe:

- **No path twice, no path inside another.** `settings` and `mcp` share
  `~/.claude.json`, and `memory` lives inside `history`. The planner keeps the
  outermost path only. Without this, staging would create a symlink *through*
  an already-staged parent symlink, that is, inside your real `~/.claude`.
- **No silent gaps.** `--only` refuses `--no-history` (it would also drop
  `memory`, which sits under `projects/`) and `--include-env` (env files are
  not a category). An unknown category, or a selection that matches nothing,
  stops before any archive is written.

`--interactive` is the same thing with a checklist: it fills in the `--only`
list. Ticking every box runs a normal complete backup, because a complete
backup also keeps the files that belong to no category (key bindings, status
line script, plans…).

The checklist is plain Bash (`read -rsn1` plus a few cursor escapes). Echo is
switched off for the whole menu so that a held-down arrow key leaves no `^[[B`
on screen. The menu loop runs in a child process and the parent restores the
terminal, including on `Ctrl-C`: bash 3.2 does not restore it by itself when
`read -s` is killed.

## Design rules

- The CLI must work with Claude Code absent or broken; `claude --version`
  failing is recorded as `not found`, never fatal.
- No network calls, no uploads, no telemetry, no auto-update.
- POSIX-friendly Bash; runs under bash 3.2 (the macOS system bash).
- All variables quoted; paths-with-spaces safe; temp dirs cleaned via `trap`.
