# shellcheck shell=bash
#
# archive.sh - Build the backup plan, staging directory, manifest and tarball.
#
# The orchestration entrypoint is do_backup(), which reads OPT_* globals set by
# bin/claude-backup. It is written so that a missing Claude Code install or a
# missing project config degrade gracefully rather than aborting the backup.
#
# Sourced by bin/claude-backup. Do not run directly.

# Files collected for the archive, recorded as "absolute-source|archive-relpath".
CCB_PLAN_FILES=()
# Human-readable notes about plan entries that were absent (for the manifest).
CCB_SKIPPED=()

# State used by ccb_backup_cleanup so an interrupted/failed backup leaves nothing
# behind. Set as globals (not locals) so the signal trap can see them.
CCB_STAGE=""        # temporary staging directory
CCB_TAR_PID=""      # pid of a backgrounded tar (spinner mode)
CCB_PARTIAL=""      # archive path that is still being written (delete if abandoned)

# ccb_backup_cleanup - kill any in-flight tar, remove the staging dir, and delete
# a half-written archive. Idempotent, so it is safe on both the INT/TERM and EXIT
# traps. It deletes the archive ONLY while CCB_PARTIAL is set; do_backup clears
# CCB_PARTIAL once tar has finished successfully, so a completed backup is kept.
ccb_backup_cleanup() {
  if [ -n "${CCB_TAR_PID:-}" ]; then
    kill "$CCB_TAR_PID" 2>/dev/null || true
    wait "$CCB_TAR_PID" 2>/dev/null || true
    CCB_TAR_PID=""
  fi
  if [ -n "${CCB_PARTIAL:-}" ]; then
    rm -f "$CCB_PARTIAL" 2>/dev/null || true
    CCB_PARTIAL=""
  fi
  if [ -n "${CCB_STAGE:-}" ]; then
    rm -rf "$CCB_STAGE" 2>/dev/null || true
    CCB_STAGE=""
  fi
  return 0
}

# build_stage <stage> - symlink each planned entry into the staging dir at its
# top-level archive path. No data is copied and the source trees are NOT walked
# here: pruning of large/ephemeral subdirs is done by tar --exclude during
# archiving (see ccb_tar_excludes / archive_with_progress), which matches names
# at any depth in a single pass. tar -h dereferences these symlinks.
build_stage() {
  local stage="$1" entry src rel
  for entry in "${CCB_PLAN_FILES[@]}"; do
    src="${entry%%|*}"; rel="${entry##*|}"
    mkdir -p "$stage/$(dirname "$rel")"
    ln -s "$src" "$stage/$rel"
  done
}

# archive_with_progress <archive> <stage> <exclude-arg...> - tar+gzip the stage,
# dereferencing symlinks (-h) and applying the exclude args. Shows a live
# spinner with the growing archive size on a TTY; silent otherwise. Returns
# tar's exit status.
archive_with_progress() {
  local archive="$1" stage="$2"; shift 2
  # Remaining args ("$@") are the tar --exclude flags; there may be none (--full).
  # We use "$@" directly (safe when empty, even under bash 3.2 + set -u) rather
  # than an array, which would trip "unbound variable" on 3.2 when empty.
  if [ ! -t 2 ] || [ "${CCB_QUIET:-0}" = "1" ] || [ "${CCB_JSON:-0}" = "1" ]; then
    tar -czhf "$archive" -C "$stage" "$@" .
    return $?
  fi
  local frames=( '⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏' )
  local i=0 start sz el rc
  start="$(now_epoch)"
  tar -czhf "$archive" -C "$stage" "$@" . &
  # Publish the pid globally so an INT/TERM trap can kill this tar (it runs in
  # the background for the spinner, so it would otherwise outlive the script and
  # error on the staging dir the cleanup just removed).
  CCB_TAR_PID=$!
  while kill -0 "$CCB_TAR_PID" 2>/dev/null; do
    sz="$(human_size "$(file_size "$archive" 2>/dev/null || echo 0)")"
    el="$(( $(now_epoch) - start ))"
    printf '\r  %s  archiving… %s  (%ds)   ' "${frames[i % ${#frames[@]}]}" "$sz" "$el" >&2
    i=$((i + 1))
    sleep 1
  done
  if wait "$CCB_TAR_PID"; then rc=0; else rc=$?; fi
  CCB_TAR_PID=""
  printf '\r%60s\r' '' >&2   # clear the spinner line
  return "$rc"
}

# _plan_add <source> <archive-relpath> - add an existing path to the plan, or
# record it as skipped when it does not exist.
_plan_add() {
  local src="$1" rel="$2"
  if [ -e "$src" ]; then
    CCB_PLAN_FILES+=("$src|$rel")
  else
    CCB_SKIPPED+=("$rel (not present)")
  fi
}

# ccb_pick_categories - interactive checklist to choose what to back up. Sets
# CCB_PICKED to the chosen categories, comma-separated (empty when nothing is
# ticked). Returns 1 when cancelled. Call it in the main shell, NOT in $(…): it
# owns the terminal state for the duration of the menu.
#
# Echo is switched off for the whole menu, not only inside each `read -s`,
# otherwise a held-down arrow key prints ^[[B between two reads. The menu itself
# runs in a child ($(…)) so that Ctrl-C kills it at once; this parent then puts
# the terminal back from its trap. Doing both in one process does not work on
# bash 3.2 (macOS): it neither restores the terminal when `read -s` is killed,
# nor runs a trap before the next key press.
CCB_PICKED=""
CCB_TTY_STATE=""
ccb_pick_categories() {
  local rc=0
  CCB_PICKED=""; CCB_TTY_STATE=""
  [ -t 0 ] && CCB_TTY_STATE="$(stty -g 2>/dev/null || true)"
  if [ -n "$CCB_TTY_STATE" ]; then   # only touch the terminal if we can restore it
    trap 'stty "$CCB_TTY_STATE" 2>/dev/null; exit 130' INT TERM
    stty -echo 2>/dev/null || true
  fi
  CCB_PICKED="$(_ccb_pick_menu)" || rc=1
  if [ -n "$CCB_TTY_STATE" ]; then
    stty "$CCB_TTY_STATE" 2>/dev/null || true
    trap - INT TERM
  fi
  return "$rc"
}

# _ccb_pick_menu - the menu loop. Draws on stderr, reads keys from stdin, prints
# the chosen categories on stdout. Returns 1 when cancelled (q, Esc, or EOF).
# It only needs a key stream, which lets the test suite drive it from a pipe.
# ponytail: redraws the whole list on every key and leaves the cursor visible —
# 10 short lines with no fork per frame; hide the cursor if it ever flickers.
_ccb_pick_menu() {
  local cats=() desc=() sel=() c i n cur=0 key rest mark ptr out="" rc=0
  for c in $CCB_CATEGORIES; do
    cats+=("$c"); sel+=(0)
    if [ -n "$(ccb_category_entries "$c" "$HOME" "$PWD")" ]; then desc+=("$(ccb_category_desc "$c")")
    else desc+=("$(ccb_category_desc "$c")  (none found)"); fi
  done
  n="${#cats[@]}"
  printf '%s==>%s What do you want to back up?\n' "$C_BLUE$C_BOLD" "$C_RESET" >&2
  printf '%s    up/down: move   space: tick   a: all/none   enter: back up   q: cancel%s\n' "$C_DIM" "$C_RESET" >&2
  while :; do
    for ((i = 0; i < n; i++)); do
      if [ "${sel[$i]}" = "1" ]; then mark="${C_GREEN}[x]${C_RESET}"; else mark="[ ]"; fi
      if [ "$i" = "$cur" ]; then ptr="${C_CYAN}>${C_RESET}"; else ptr=" "; fi
      printf '\r\033[K  %s %s %-10s %s%s%s\n' "$ptr" "$mark" "${cats[$i]}" "$C_DIM" "${desc[$i]}" "$C_RESET" >&2
    done
    IFS= read -rsn1 key || { rc=1; break; }
    if [ "$key" = $'\033' ]; then
      # Arrow keys arrive as ESC [ A/B (or ESC O A/B); a bare Esc cancels.
      rest=""; IFS= read -rsn2 -t 1 rest || true
      case "$rest" in
        '[A'|'OA') key=k ;;
        '[B'|'OB') key=j ;;
        '')        key=q ;;
      esac
    fi
    case "$key" in
      k) cur=$(( (cur + n - 1) % n )) ;;
      j) cur=$(( (cur + 1) % n )) ;;
      ' ') sel[$cur]=$(( 1 - ${sel[$cur]} )) ;;
      a) case " ${sel[*]} " in *" 0 "*) c=1 ;; *) c=0 ;; esac
         for ((i = 0; i < n; i++)); do sel[$i]="$c"; done ;;
      '') break ;;   # Enter
      q|Q) rc=1; break ;;
    esac
    printf '\033[%dA' "$n" >&2   # back to the first row for the redraw
  done
  [ "$rc" = "0" ] || return 1
  for ((i = 0; i < n; i++)); do
    if [ "${sel[$i]}" = "1" ]; then out="${out:+$out,}${cats[$i]}"; fi
  done
  printf '%s\n' "$out"
}

# build_plan - populate CCB_PLAN_FILES / CCB_SKIPPED from the current options.
build_plan() {
  CCB_PLAN_FILES=()
  CCB_SKIPPED=()

  # --- Selective backup (--only <categories>) -------------------------------
  if [ -n "${OPT_ONLY:-}" ]; then
    local cats cat src rel found cand=() i j ri rj keep
    cats="$(ccb_parse_only "$OPT_ONLY")" || exit 1
    for cat in $cats; do
      found=0
      while IFS='|' read -r src rel; do
        case "$rel" in project/*) [ "${OPT_INCLUDE_PROJECT:-1}" = "1" ] || continue ;; esac
        found=1; cand+=("$src|$rel")
      done < <(ccb_category_entries "$cat" "$HOME" "$PWD")
      if [ "$found" = "0" ]; then CCB_SKIPPED+=("$cat (nothing found)"); fi
    done
    [ "${#cand[@]}" -gt 0 ] || return 0
    # Keep each path once, and never a path nested under another planned one
    # (memory sits inside history; settings and mcp share ~/.claude.json).
    # This is a safety guard, not tidiness: build_stage would otherwise `ln -s`
    # THROUGH the already-staged parent symlink, into the user's real directory.
    for i in "${!cand[@]}"; do
      ri="${cand[$i]#*|}"; keep=1
      for j in "${!cand[@]}"; do
        [ "$i" = "$j" ] && continue
        rj="${cand[$j]#*|}"
        case "$ri" in "$rj"/*) keep=0; break ;; esac
        if [ "$ri" = "$rj" ] && [ "$j" -lt "$i" ]; then keep=0; break; fi
      done
      if [ "$keep" = "1" ]; then CCB_PLAN_FILES+=("${cand[$i]}"); fi
    done
    return 0
  fi

  # --- Global (home) config -------------------------------------------------
  _plan_add "$HOME/.claude"      "home/.claude"
  _plan_add "$HOME/.claude.json" "home/.claude.json"

  # --- Project config (current working directory) ---------------------------
  if [ "${OPT_INCLUDE_PROJECT:-1}" = "1" ]; then
    _plan_add "$PWD/.claude"          "project/.claude"
    _plan_add "$PWD/.mcp.json"        "project/.mcp.json"
    _plan_add "$PWD/CLAUDE.md"        "project/CLAUDE.md"
    _plan_add "$PWD/CLAUDE.local.md"  "project/CLAUDE.local.md"

    # Environment files may hold secrets; only include with --include-env.
    if [ "${OPT_INCLUDE_ENV:-0}" = "1" ]; then
      _plan_add "$PWD/.env.claude" "project/.env.claude"
      _plan_add "$PWD/.envrc"      "project/.envrc"
    else
      [ -e "$PWD/.env.claude" ] && CCB_SKIPPED+=(".env.claude (use --include-env)") || true
      [ -e "$PWD/.envrc" ]      && CCB_SKIPPED+=(".envrc (use --include-env)")      || true
    fi
  else
    CCB_SKIPPED+=("project config (--no-project)")
  fi
  return 0  # never let a trailing test's exit status trip `set -e`
}

# git_info - print "repo-path|branch" for the current directory, empty fields
# when not inside a git repository.
git_info() {
  local root="" branch=""
  if command -v git >/dev/null 2>&1; then
    root="$(git rev-parse --show-toplevel 2>/dev/null || true)"
    if [ -n "$root" ]; then
      branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    fi
  fi
  printf '%s|%s\n' "$root" "$branch"
}

# write_manifest <path> <warnings> - generate the manifest file.
write_manifest() {
  local out="$1" warnings="$2" gi git_root git_branch entry
  gi="$(git_info)"; git_root="${gi%%|*}"; git_branch="${gi##*|}"

  {
    printf 'claude-code-backup manifest\n'
    printf '===========================\n'
    printf 'backup_tool_version: %s\n' "$CCB_VERSION"
    printf 'timestamp_utc:       %s\n' "$(utc_timestamp)"
    printf 'timestamp_local:     %s\n' "$(date +"%Y-%m-%d %H:%M:%S %Z")"
    printf 'hostname:            %s\n' "$(hostname 2>/dev/null || echo unknown)"
    printf 'username:            %s\n' "$(id -un 2>/dev/null || echo "${USER:-unknown}")"
    printf 'platform:            %s\n' "${CCB_PLATFORM:-unknown}"
    printf 'os_version:          %s\n' "$(os_version)"
    printf 'shell:               %s\n' "${SHELL:-unknown}"
    printf 'claude_code_version: %s\n' "$(claude_version)"
    printf 'git_repository:      %s\n' "${git_root:-not in a git repo}"
    printf 'git_branch:          %s\n' "${git_branch:-n/a}"
    printf 'working_directory:   %s\n' "$PWD"
    printf 'categories:          %s\n' "${OPT_ONLY:-all}"
    printf '\nincluded_files:\n'
    for entry in "${CCB_PLAN_FILES[@]}"; do
      printf '  - %s\n' "${entry##*|}"
    done
    printf '\nskipped_files:\n'
    if [ "${#CCB_SKIPPED[@]}" -eq 0 ]; then
      printf '  (none)\n'
    else
      for entry in "${CCB_SKIPPED[@]}"; do
        printf '  - %s\n' "$entry"
      done
    fi
    printf '\npruned (large/ephemeral dir names, not backed up):\n'
    if [ "${OPT_FULL:-0}" = "1" ]; then
      printf '  (none — --full)\n'
    else
      printf '  %s\n' "$CCB_EXCLUDE_NAMES"
      [ "${OPT_NO_HISTORY:-0}" = "1" ] && printf '  projects (--no-history)\n'
      printf '  (use --full to include everything)\n'
    fi
    printf '\nwarnings:\n'
    if [ -z "$warnings" ]; then
      printf '  (none)\n'
    else
      printf '%s\n' "$warnings" | sed 's/^/  - /'
    fi
  } >"$out"
}

# do_backup - main backup routine. Reads OPT_* globals. Prints the archive path
# on stdout (or a JSON object with --json). Returns 0 on success.
do_backup() {
  require_cmd tar
  require_cmd gzip

  local backup_dir; backup_dir="$(resolve_backup_dir "${OPT_DEST:-}")"
  build_plan

  # Fail clearly (not with an "unbound variable") when there is nothing to back
  # up; also keeps every "${CCB_PLAN_FILES[@]}" loop below non-empty on bash 3.2.
  if [ "${#CCB_PLAN_FILES[@]}" -eq 0 ]; then
    [ -z "${OPT_ONLY:-}" ] || die "nothing to back up for --only $OPT_ONLY (none of these exist here)"
    die "nothing to back up: no Claude config found (~/.claude, ~/.claude.json, or project files)"
  fi

  # --- Secret scan ----------------------------------------------------------
  local secret_hits="" warnings=""
  [ "$CCB_JSON" = "1" ] || log_step "Scanning for secrets…"
  secret_hits="$(scan_plan_for_secrets || true)"
  if [ -n "$secret_hits" ]; then
    warnings="archive may contain secrets (see scanned files below)"
    if [ "$CCB_JSON" != "1" ]; then
      if [ "${CCB_QUIET:-0}" = "1" ]; then
        # Minimal: one line, no per-file list.
        log_warn "Potential secrets detected ($(printf '%s\n' "$secret_hits" | grep -c .) files); see 'claude-backup doctor'."
      else
        log_warn "Potential secrets detected in files queued for backup:"
        printf '%s\n' "$secret_hits" | summarize_secret_hits >&2
        log_warn "Backups may contain Claude credentials, MCP tokens, OAuth state,"
        log_warn "API keys, local paths and private project instructions."
        log_warn "NEVER commit backups to git. Store them in encrypted storage."
      fi
    fi
    if [ "${OPT_STRICT:-0}" = "1" ]; then
      die "strict-secrets: aborting because likely secrets were detected"
    fi
  fi

  # --- Build the staging tree (top-level symlinks only) ---------------------
  CCB_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/ccb-stage.XXXXXX")" \
    || die "cannot create temporary staging directory"
  local stage="$CCB_STAGE"
  # On Ctrl-C/kill we must kill the (possibly backgrounded) tar AND remove the
  # staging dir + any half-written archive, then exit. EXIT covers normal/`die`
  # exits; INT/TERM additionally stop and re-signal.
  trap 'ccb_backup_cleanup; exit 130' INT
  trap 'ccb_backup_cleanup; exit 143' TERM
  trap 'ccb_backup_cleanup' EXIT
  build_stage "$stage"

  # tar --exclude flags that prune large/ephemeral subdirs at any depth.
  local excludes=() line
  while IFS= read -r line; do [ -n "$line" ] && excludes+=("$line"); done < <(ccb_tar_excludes)

  # --- Dry run --------------------------------------------------------------
  if [ "${OPT_DRY_RUN:-0}" = "1" ]; then
    print_backup_plan "$backup_dir" "$secret_hits"
    ccb_backup_cleanup; trap - INT TERM EXIT
    return 0
  fi

  # --- Archive --------------------------------------------------------------
  mkdir -p "$backup_dir" || die "cannot create backup directory: $backup_dir"
  [ -w "$backup_dir" ] || die "backup directory not writable: $backup_dir"

  write_manifest "$stage/manifest.txt" "$warnings"

  local stamp host archive
  stamp="$(local_timestamp)"
  host="$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo host)"
  # A selective backup is tagged in its name so `list` shows it is not complete.
  archive="$backup_dir/claude-code-backup-${stamp}_${host}${OPT_ONLY:+_partial}.tar.gz"

  # Mark the archive as "in progress" so an interruption/failure deletes the
  # partial file instead of leaving a corrupt backup behind.
  CCB_PARTIAL="$archive"

  # -h dereferences the staged symlinks so real file contents are archived;
  # -C makes paths relative (home/…, project/…, manifest.txt) with no absolute
  # or parent components.
  # ${excludes[@]+...} so an empty array (under --full) is safe on bash 3.2.
  archive_with_progress "$archive" "$stage" ${excludes[@]+"${excludes[@]}"} || die "tar failed"

  # tar succeeded: the archive is complete and must be kept.
  CCB_PARTIAL=""
  ccb_backup_cleanup
  trap - INT TERM EXIT

  # --- Checksum sidecar -----------------------------------------------------
  # Write "<hash>  <basename>" next to the archive so integrity can be checked
  # later (claude-backup verify) and by standard `shasum -c` / `sha256sum -c`.
  local sum=""
  if ccb_have_sha256; then
    sum="$(ccb_sha256 "$archive")"
    if [ -n "$sum" ]; then
      printf '%s  %s\n' "$sum" "$(basename "$archive")" >"$archive.sha256"
    fi
  fi

  # --- Optional push to a remote -------------------------------------------
  # Never fatal: a failed upload must not invalidate a good local backup.
  if [ -n "${OPT_REMOTE:-}" ]; then
    ccb_push_remote "$archive" "$OPT_REMOTE" || log_warn "remote push failed; local backup kept"
  fi

  if [ "$CCB_JSON" = "1" ]; then
    emit_backup_json "$archive" "$secret_hits" "$sum"
  else
    log_ok "Backup created: $archive ($(human_size "$(file_size "$archive")"))"
    [ -n "$sum" ] && log_info "  checksum: $archive.sha256"
    [ -n "${OPT_ONLY:-}" ] && log_info "  partial backup: only $OPT_ONLY"
    [ "${#excludes[@]}" -gt 0 ] && \
      log_info "  pruned large/ephemeral dirs (caches, plugin code, venvs…); use --full to keep them"
    printf '%s\n' "$archive"
  fi
  return 0
}

# scan_plan_for_secrets - run the secret scanner over every planned source path.
scan_plan_for_secrets() {
  local entry srcs=()
  for entry in "${CCB_PLAN_FILES[@]}"; do
    srcs+=("${entry%%|*}")
  done
  [ "${#srcs[@]}" -gt 0 ] || return 1
  scan_paths "${srcs[@]}"
}


# print_backup_plan <backup_dir> <secret_hits> - human/JSON dry-run output.
print_backup_plan() {
  local backup_dir="$1" secret_hits="$2" entry
  if [ "$CCB_JSON" = "1" ]; then
    emit_plan_json "$backup_dir" "$secret_hits"
    return 0
  fi
  log_step "Dry run - no archive will be written"
  log_info "Destination: $backup_dir"
  log_info "Would include:"
  for entry in "${CCB_PLAN_FILES[@]}"; do
    log_info "  + ${entry##*|}"
  done
  if [ "${#CCB_SKIPPED[@]}" -gt 0 ]; then
    log_info "Would skip (absent):"
    for entry in "${CCB_SKIPPED[@]}"; do
      log_info "  - $entry"
    done
  fi
  if [ "${OPT_FULL:-0}" != "1" ]; then
    log_info "Would prune these dir names at any depth: $CCB_EXCLUDE_NAMES"
    [ "${OPT_NO_HISTORY:-0}" = "1" ] && log_info "  and projects/ (--no-history)"
    log_info "  (--full keeps everything)"
  fi
  [ -n "$secret_hits" ] && log_warn "Potential secrets detected (see 'doctor' for details)"
  return 0
}

# emit_backup_json <archive> <secret_hits> [sha256]
emit_backup_json() {
  local archive="$1" secret_hits="$2" sum="${3:-}" has_secrets="false"
  [ -n "$secret_hits" ] && has_secrets="true"
  printf '{"status":"ok","archive":"%s","size_bytes":%s,"sha256":"%s","secrets_detected":%s,"version":"%s"}\n' \
    "$(json_escape "$archive")" \
    "$(file_size "$archive")" \
    "$(json_escape "$sum")" \
    "$has_secrets" \
    "$CCB_VERSION"
}

# emit_plan_json <backup_dir> <secret_hits>
emit_plan_json() {
  local backup_dir="$1" secret_hits="$2" has_secrets="false" entry first=1
  [ -n "$secret_hits" ] && has_secrets="true"
  printf '{"status":"dry-run","destination":"%s","included":[' "$(json_escape "$backup_dir")"
  for entry in "${CCB_PLAN_FILES[@]}"; do
    [ "$first" = "1" ] || printf ','
    printf '"%s"' "$(json_escape "${entry##*|}")"
    first=0
  done
  printf '],"skipped":['
  first=1
  for entry in "${CCB_SKIPPED[@]}"; do
    [ "$first" = "1" ] || printf ','
    printf '"%s"' "$(json_escape "$entry")"
    first=0
  done
  printf '],"secrets_detected":%s,"version":"%s"}\n' "$has_secrets" "$CCB_VERSION"
}
