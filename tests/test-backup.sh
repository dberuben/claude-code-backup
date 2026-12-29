#!/usr/bin/env bash
# Tests for `claude-backup`.
. "$(dirname "$0")/helper.sh"

echo "== test-backup =="

# --- backup creates an archive containing a manifest ----------------------
setup_sandbox
in_project "$BIN/claude-backup" --quiet >/dev/null 2>&1
archive="$(find "$CLAUDE_BACKUP_DIR" -name 'claude-code-backup-*.tar.gz' | head -n1)"
ASSERT_MSG="backup created an archive"; assert_true test -n "$archive"

contents="$(tar -tzf "$archive" 2>/dev/null)"
ASSERT_MSG="archive contains manifest.txt";        assert_true grep -q 'manifest.txt' <<<"$contents"
ASSERT_MSG="archive contains home/.claude/settings.json"; assert_true grep -q 'home/.claude/settings.json' <<<"$contents"
ASSERT_MSG="archive contains home/.claude.json";   assert_true grep -q 'home/.claude.json' <<<"$contents"
ASSERT_MSG="archive contains project/.mcp.json";   assert_true grep -q 'project/.mcp.json' <<<"$contents"

# manifest content sanity
tmpx="$(mktemp -d)"; tar -xzf "$archive" -C "$tmpx" manifest.txt ./manifest.txt 2>/dev/null
assert_grep "backup_tool_version" "$tmpx/manifest.txt"
assert_grep "platform:"           "$tmpx/manifest.txt"
rm -rf "$tmpx"
teardown_sandbox

# --- --no-project excludes project files ----------------------------------
setup_sandbox
in_project "$BIN/claude-backup" --no-project --quiet >/dev/null 2>&1
archive="$(find "$CLAUDE_BACKUP_DIR" -name 'claude-code-backup-*.tar.gz' | head -n1)"
contents="$(tar -tzf "$archive" 2>/dev/null)"
ASSERT_MSG="--no-project excludes project/.mcp.json"
assert_false grep -q 'project/.mcp.json' <<<"$contents"
ASSERT_MSG="--no-project still includes home config"
assert_true grep -q 'home/.claude.json' <<<"$contents"
teardown_sandbox

# --- --dry-run does not create an archive ---------------------------------
setup_sandbox
in_project "$BIN/claude-backup" --dry-run --quiet >/dev/null 2>&1
n="$(find "$CLAUDE_BACKUP_DIR" -name 'claude-code-backup-*.tar.gz' 2>/dev/null | wc -l | tr -d ' ')"
ASSERT_MSG="--dry-run writes no archive"; assert_true test "$n" = "0"
teardown_sandbox

# --- pruning: drop bulky/ephemeral dirs at any depth, keep manifests ------
setup_sandbox
# bulky/ephemeral entries (incl. one nested deep) + a small plugin manifest
mkdir -p "$HOME/.claude/plugins/cache/big" \
         "$HOME/.claude/security/venv/lib/py/site-packages" \
         "$HOME/.claude/telemetry"
printf 'BIG\n'         > "$HOME/.claude/plugins/cache/big/x"
printf 'SO\n'          > "$HOME/.claude/security/venv/lib/py/site-packages/lib.so"
printf 't\n'           > "$HOME/.claude/telemetry/t"
printf '{"i":["a"]}\n' > "$HOME/.claude/plugins/installed_plugins.json"
in_project "$BIN/claude-backup" --no-project --quiet >/dev/null 2>&1
archive="$(find "$CLAUDE_BACKUP_DIR" -name 'claude-code-backup-*.tar.gz' | head -n1)"
contents="$(tar -tzf "$archive" 2>/dev/null)"
ASSERT_MSG="prunes plugins/cache";              assert_false grep -q 'plugins/cache/' <<<"$contents"
ASSERT_MSG="prunes deeply-nested site-packages"; assert_false grep -q 'site-packages' <<<"$contents"
ASSERT_MSG="prunes telemetry";                  assert_false grep -q '/telemetry/' <<<"$contents"
ASSERT_MSG="keeps installed_plugins.json manifest"
assert_true grep -q 'plugins/installed_plugins.json' <<<"$contents"
teardown_sandbox

# --- --full keeps everything (no pruning) ---------------------------------
setup_sandbox
mkdir -p "$HOME/.claude/plugins/cache"
printf 'B\n' > "$HOME/.claude/plugins/cache/x"
in_project "$BIN/claude-backup" --no-project --full --quiet >/dev/null 2>&1
archive="$(find "$CLAUDE_BACKUP_DIR" -name 'claude-code-backup-*.tar.gz' | head -n1)"
ASSERT_MSG="--full keeps plugins/cache"
assert_true grep -q 'plugins/cache/x' <<<"$(tar -tzf "$archive" 2>/dev/null)"
teardown_sandbox

# --- --only backs up just the chosen categories ---------------------------
setup_sandbox
mkdir -p "$HOME/.claude/skills/s1" "$HOME/.claude/projects/-p1/memory"
printf 'SKILL\n'  > "$HOME/.claude/skills/s1/SKILL.md"
printf 'MEM\n'    > "$HOME/.claude/projects/-p1/memory/MEMORY.md"
printf 'CHAT\n'   > "$HOME/.claude/projects/-p1/chat.jsonl"
printf '@RTK.md\n' > "$HOME/.claude/CLAUDE.md"
printf 'RTK\n'    > "$HOME/.claude/RTK.md"
in_project "$BIN/claude-backup" --only skills,memory,claude-md --quiet >/dev/null 2>&1
archive="$(find "$CLAUDE_BACKUP_DIR" -name 'claude-code-backup-*_partial.tar.gz' | head -n1)"
ASSERT_MSG="--only names the archive _partial"; assert_true test -n "$archive"
contents="$(tar -tzf "$archive" 2>/dev/null)"
ASSERT_MSG="--only keeps skills";   assert_true  grep -q 'home/.claude/skills/s1/SKILL.md' <<<"$contents"
ASSERT_MSG="--only keeps memory";   assert_true  grep -q 'projects/-p1/memory/MEMORY.md' <<<"$contents"
ASSERT_MSG="--only claude-md keeps imported *.md"; assert_true grep -q 'home/.claude/RTK.md' <<<"$contents"
ASSERT_MSG="--only memory leaves the transcripts out"; assert_false grep -q 'chat.jsonl' <<<"$contents"
ASSERT_MSG="--only leaves unselected settings out";    assert_false grep -q 'settings.json' <<<"$contents"
ASSERT_MSG="--only leaves unselected agents out";      assert_false grep -q '/agents/' <<<"$contents"

# round trip: the restore side expands the same memory glob
rm -rf "$HOME/.claude/projects"
"$BIN/claude-restore" --only memory --from "$archive" --home-only --force --no-backup-existing >/dev/null 2>&1
assert_file "$HOME/.claude/projects/-p1/memory/MEMORY.md"
teardown_sandbox

# --- --only with overlapping categories never writes into the real tree ---
setup_sandbox
mkdir -p "$HOME/.claude/projects/-p1/memory"
printf 'MEM\n'  > "$HOME/.claude/projects/-p1/memory/MEMORY.md"
printf 'CHAT\n' > "$HOME/.claude/projects/-p1/chat.jsonl"
before="$(find "$HOME" | sort)"
ASSERT_MSG="overlapping categories (history+memory, settings+mcp) still back up"
assert_status 0 in_project "$BIN/claude-backup" --only history,memory,settings,mcp --quiet
ASSERT_MSG="source tree untouched by a selective backup"
assert_true test "$before" = "$(find "$HOME" | sort)"
archive="$(find "$CLAUDE_BACKUP_DIR" -name 'claude-code-backup-*.tar.gz' | head -n1)"
contents="$(tar -tzf "$archive" 2>/dev/null)"
ASSERT_MSG="history+memory archives the whole projects tree"; assert_true grep -q 'chat.jsonl' <<<"$contents"
ASSERT_MSG="memory archived once, not twice"
assert_true test "$(grep -c 'memory/MEMORY.md$' <<<"$contents")" = "1"
teardown_sandbox

# --- --only skips a name it cannot stage safely, and says so --------------
setup_sandbox
mkdir -p "$HOME/.claude/projects/A|B/memory" "$HOME/.claude/projects/-ok/memory"
printf 'x\n'  > "$HOME/.claude/projects/A|B/memory/MEMORY.md"
printf 'OK\n' > "$HOME/.claude/projects/-ok/memory/MEMORY.md"
err="$(in_project "$BIN/claude-backup" --only memory 2>&1 >/dev/null)"
ASSERT_MSG="a '|' in a matched name is reported, not silently dropped"
assert_true grep -q "skipped an entry" <<<"$err"
archive="$(find "$CLAUDE_BACKUP_DIR" -name 'claude-code-backup-*.tar.gz' | head -n1)"
contents="$(tar -tzf "$archive" 2>/dev/null)"
ASSERT_MSG="the other memory dirs are still backed up"
assert_true grep -q 'projects/-ok/memory/MEMORY.md' <<<"$contents"
ASSERT_MSG="nothing lands outside home/ and manifest.txt in the archive"
assert_false grep -Ev '^(\./)?(home(/|$)|manifest\.txt$|$)' <<<"$contents"
teardown_sandbox

# --- --only rejects bad input instead of writing a wrong backup -----------
setup_sandbox
ASSERT_MSG="unknown category exits non-zero"
assert_status 1 in_project "$BIN/claude-backup" --only nonsense --quiet
ASSERT_MSG="--only + --no-history is refused (would silently drop memory)"
assert_status 1 in_project "$BIN/claude-backup" --only memory --no-history --quiet
ASSERT_MSG="--only with nothing matching exits non-zero"
assert_status 1 in_project "$BIN/claude-backup" --only skills --quiet
n="$(find "$CLAUDE_BACKUP_DIR" -name 'claude-code-backup-*.tar.gz' 2>/dev/null | wc -l | tr -d ' ')"
ASSERT_MSG="rejected --only runs write no archive"; assert_true test "$n" = "0"
teardown_sandbox

# --- --interactive: the checklist, driven from a pipe (no terminal needed) --
# pick <keys> - feed key presses to the picker, print the categories it returns.
pick() {
  ( export CCB_LIB_DIR="$REPO_DIR/lib"
    . "$CCB_LIB_DIR/common.sh"; . "$CCB_LIB_DIR/restore.sh"; . "$CCB_LIB_DIR/archive.sh"
    printf '%b' "$1" | _ccb_pick_menu 2>/dev/null )
}
setup_sandbox
ASSERT_MSG="picker: space ticks, arrows move, enter confirms"
assert_true test "$(pick ' \033[B\033[B \n')" = "settings,commands"
ASSERT_MSG="picker: up from the first row wraps to the last"
assert_true test "$(pick '\033[A \n')" = "plugins"
ASSERT_MSG="picker: j/k move too"
assert_true test "$(pick 'jjk \n')" = "agents"
ASSERT_MSG="picker: a ticks everything"
assert_true test "$(pick 'a\n')" = "settings,agents,commands,hooks,skills,mcp,claude-md,memory,history,plugins"
ASSERT_MSG="picker: a twice unticks everything"
assert_true test -z "$(pick 'aa\n')"
ASSERT_MSG="picker: q cancels (non-zero, nothing chosen)"
assert_false pick ' q'
ASSERT_MSG="picker: end of input cancels instead of confirming"
assert_false pick ' '
ASSERT_MSG="--interactive without a terminal is refused"
assert_status 1 in_project "$BIN/claude-backup" --interactive --quiet
ASSERT_MSG="--interactive + --only is refused"
assert_status 1 in_project "$BIN/claude-backup" --interactive --only skills --quiet
n="$(find "$CLAUDE_BACKUP_DIR" -name 'claude-code-backup-*.tar.gz' 2>/dev/null | wc -l | tr -d ' ')"
ASSERT_MSG="refused --interactive runs write no archive"; assert_true test "$n" = "0"
teardown_sandbox

# --- strict secrets aborts when a (realistic) secret is present -----------
setup_sandbox
# A realistic-length key; the tightened scanner ignores short fake tokens.
printf '{"ANTHROPIC_API_KEY":"sk-ant-api03-AbCdEf0123456789ghIjkl"}\n' > "$HOME/.claude.json"
assert_status 1 in_project "$BIN/claude-backup" --strict-secrets --no-project
teardown_sandbox

finish
