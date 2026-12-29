# Changelog

All notable changes to this project are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and this project adheres
to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.3.0] - 2026-12-29

### Added
- **Selective backup**: `claude-backup --only <cat[,cat…]>` backs up just the
  chosen categories (same names as `claude-restore --only`). The archive is
  named `…_partial.tar.gz` and its manifest records the `categories:` line.
  `--only` refuses `--no-history` / `--include-env` rather than silently
  dropping data.
- **Interactive checklist**: `claude-backup --interactive` (`-i`) lists the
  categories and lets you tick them (arrow keys or `j`/`k`, space, `a` for
  all/none, Enter to back up, `q`/`Esc`/`Ctrl-C` to cancel). Ticking every box
  makes a complete backup. It needs a terminal; scripts keep using `--only`.
- New `memory` category (`~/.claude/projects/*/memory`) for backup and restore.
- Plugin: `/backup only=<a,b>` and `/backup pick` (Claude asks which categories
  you want, since a slash command has no terminal for the checklist).

### Changed
- The `claude-md` category now covers every top-level `~/.claude/*.md` (a global
  `CLAUDE.md` usually `@`-imports sibling files), not just `CLAUDE.md`.
- Restore checks every planned step before copying: the source must be inside
  the extracted archive and the destination inside `~` or the current project.
  Names matched by a category pattern that contain `|` or a control character
  are skipped with a warning (see `docs/restore-safety.md`).

## [0.2.0] - 2026-06-14

### Added
- **Integrity**: every backup now writes a `<archive>.sha256` sidecar, and a new
  `claude-backup verify [--from <archive>]` re-checks the gzip stream, the
  checksum and the archive's path safety (`--json` supported).
- **Off-site copy**: `--remote 'cmd:<command>'` (and a `claude-backup push`
  subcommand) push a finished backup through any command — `{}` is replaced by
  the archive path, otherwise it is appended. Honours `CLAUDE_BACKUP_REMOTE`.
  Pushes the `.sha256` too; a failed push never deletes the local backup.
- **Scheduling**: `claude-backup schedule [--daily|--weekly|--hourly] [--at HH:MM]`
  installs a recurring backup via launchd (macOS) or a systemd user timer with a
  crontab fallback (Linux); `--status` and `claude-backup unschedule` manage it.
  Options after `--` are passed to each scheduled run.
- **Selective restore**: `claude-restore --only <cat[,cat…]>` restores just the
  chosen categories (`settings agents commands hooks skills mcp claude-md
  history plugins`), and `--list-contents` shows what an archive holds.
- **curl | bash install**: `install.sh` now bootstraps its sources when piped
  (downloads the repo tarball); overridable via `CCB_REPO` / `CCB_REF`.

### Changed
- `_chk` status helper moved into `lib/common.sh` (shared by doctor, verify,
  schedule status and the selective-restore listing).
- Updated bash/zsh completions and `--help` for the new subcommands and flags.
- Test suite expanded with verify, remote, selective-restore and schedule suites.

## [0.1.1] - 2026-06-05

### Added
- Restore now warns when Claude Code appears to be running (quit it first).
- After a restore, `claude-restore` writes `<backup-dir>/restore-plugins.txt`
  with ready-to-paste `/plugin marketplace add …` + `/plugin install …` +
  `/reload-plugins` commands derived from the restored plugin manifests, so a
  new machine can recover its plugins (which aren't part of the backup).

### Changed
- Restore's pre-restore snapshot uses the fast symlink + `tar -czh` + pruning
  path (no multi-GB `cp -R`), matching the main backup.
- Restore plan distinguishes `overwrite:` (single files, a revert) from
  `merge into:` (directories) so the effect is clear.
- README trimmed to the essentials; full detail lives in `docs/`.

## [0.1.0] - 2026-06-05

First release.

### Added
- `claude-backup` CLI: back up global (`~/.claude`, `~/.claude.json`) and
  current-project (`.claude/`, `.mcp.json`, `CLAUDE.md`, `CLAUDE.local.md`)
  Claude Code config into a single `.tar.gz`. Subcommands: `list`, `doctor`,
  `banner`. Options include `--dest`, `--no-project`, `--no-history`, `--full`,
  `--include-env`, `--strict-secrets`, `--dry-run`, `--json`, `--quiet`.
- `claude-restore` CLI with a safety-first flow: archive-listing validation,
  temp-dir extraction, symlink-escape rejection, a shown plan, confirmation
  (interactive unless `--force`), and an automatic pre-restore backup. Supports
  `--from`, `--home-only`, `--project-only`, `--dry-run`, `--list`, `--json`.
- `claude-backup-banner`: compact two-line status line (project, environment,
  backup age, MCP status, secret check) with a configurable `banner.conf`.
- Default pruning of large/ephemeral directories (plugin code/caches,
  telemetry, venvs/`site-packages`, `node_modules`, …) at any depth, while
  keeping the small plugin manifests so restore knows what to reinstall;
  `--no-history` drops `projects/`, `--full` keeps everything.
- Heuristic secret scanner matching credential *formats* (provider key
  prefixes, JWTs, PEM headers, AWS keys) and `key = value` assignments;
  warns by default, aborts with `--strict-secrets`, never prints values.
- Live progress indicator while archiving; interrupt-safe (Ctrl-C/kill stops
  the in-flight tar and removes the partial archive + staging dir).
- Claude Code plugin with `/backup`, `/restore`, `/backup-status`,
  `/backup-doctor` slash commands (convenience layer over the CLI).
- `install.sh` / `uninstall.sh`, bash + zsh completions.
- Cross-platform: macOS (BSD tools) and Linux (GNU tools); runs under bash 3.2.
- GitHub Actions CI (ShellCheck + full test suite + install smoke test on
  Ubuntu and macOS); 57-test suite.
- Documentation: architecture, restore safety, banner, plugin; plus
  `SECURITY.md`, `CONTRIBUTING.md`.

[Unreleased]: https://github.com/dberuben/claude-code-backup/compare/v0.3.0...HEAD
[0.3.0]: https://github.com/dberuben/claude-code-backup/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/dberuben/claude-code-backup/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/dberuben/claude-code-backup/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/dberuben/claude-code-backup/releases/tag/v0.1.0
