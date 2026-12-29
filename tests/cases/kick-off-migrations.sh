#!/usr/bin/env bash
# tests/cases/kick-off-migrations.sh — koji-migrations, /kick-off step 0a: which
# one-time migration is due, its facts, the automatic ones and --after.

export HOME="$TMP/home" KOJI_STATE_DIR="$TMP/state"
export KOJI_CLAUDE_VERSION=2.1.300 KOJI_MANAGED_DIR="$TMP/managed"
mkdir -p "$HOME"
R="$TMP/r"
OLD_BLOCK='# p\n\n## Session Management (koji)\n\nOn session start: read x\n'

_repo() {   # a repo with nothing due
  rm -rf "$R" "$TMP/state"; mkdir -p "$R/docs"
  ( cd "$R" && git init -q )
  : > "$R/docs/CODEBASE_CONVENTIONS.md"
  R_REAL=$(cd "$R" && git rev-parse --show-toplevel)
}
_m() { ( cd "$R" && "$KOJI/bin/koji-migrations" "$@" 2>&1 ); }
_decline() { ( cd "$R" && eval "$("$KOJI/bin/koji-detect")" && "$KOJI/bin/koji-config" set "$1_$SESSION_HASH" true ); }
_bypass() { mkdir -p "$R/.claude"; printf '{"permissions":{"defaultMode":"bypassPermissions"}}\n' > "$R/.claude/settings.local.json"; }

test_nothing_due_prints_nothing() {
  local out rc
  _repo; out=$(_m); rc=$?
  assert_exit 0 $rc; assert_eq "" "$out"
}

test_0a_names_the_legacy_files() {
  local out
  _repo; printf 'docs_dir: .koji\n' > "$R/.koji.yaml"; : > "$R/docs/AI_HANDOFF.md"; : > "$R/docs/lessons.md"
  out=$(_m)
  assert_eq "MIGRATION 0a
legacy files: docs/AI_HANDOFF.md docs/lessons.md
project root: $R_REAL" "$out"
}

test_0b_names_both_paths() {
  local out
  _repo; : > "$R/docs/TODO.md"
  out=$(_m)
  assert_eq "MIGRATION 0b
todo file: TODO.md
from: $R_REAL/docs/TODO.md
to: $R_REAL/TODO.md
docs path: $R_REAL/docs" "$out"
}

test_0d_moves_the_section_and_goes_on() {
  local out
  _repo; printf '# h\n\n## Load on Kick-Off\n- a.md\n' > "$R/docs/AI_HANDOFF.md"
  printf '## Session: one\n' > "$R/docs/agent-session.md"; printf "$OLD_BLOCK" > "$R/CLAUDE.md"
  out=$(_m)
  assert_contains "Moved '## Load on Kick-Off' from AI_HANDOFF.md to agent-session.md" "$out"
  assert_contains "MIGRATION 0f" "$out" "the next check runs"
  assert_file_contains '- a.md' "$R/docs/agent-session.md"
  assert_file_not_contains 'Load on Kick-Off' "$R/docs/AI_HANDOFF.md"
}

test_0d_shows_the_conflict() {
  local out
  _repo; printf '## Load on Kick-Off\n- a.md\n' > "$R/docs/AI_HANDOFF.md"
  printf '## Load on Kick-Off\n- b.md\n' > "$R/docs/agent-session.md"
  out=$(_m)
  assert_contains "sections with DIFFERENT content. Refusing to auto-merge" "$out"
  assert_file_contains '- a.md' "$R/docs/AI_HANDOFF.md" "nothing is removed"
}

test_0f_and_0g_read_the_koji_block() {
  local out
  _repo; out=$(_m); assert_eq "" "$out" "no CLAUDE.md: no migration"
  printf "$OLD_BLOCK" > "$R/CLAUDE.md"
  out=$(_m); assert_eq "MIGRATION 0f
file: $R_REAL/CLAUDE.md" "$out" "the old block is reported"
  printf '# p\n\n## Session Management (koji)\n\nSession docs in docs/\n' > "$R/CLAUDE.md"
  out=$(_m); assert_eq "MIGRATION 0g
file: $R_REAL/CLAUDE.md" "$out" "a block without the pointer is reported"
  _decline claude_md_research_capture_declined
  out=$(_m); assert_eq "" "$out" "0g declined"
  rm "$TMP/state/config.yaml"
  printf '# p\n\n## Session Management (koji)\n\nsee research-capture-eval\n' > "$R/CLAUDE.md"
  out=$(_m); assert_eq "" "$out" "the pointer is present"
}

test_a_config_that_cannot_be_read_asks_nothing() {
  [ "$(id -u)" != 0 ] || return 0   # root reads everything
  local d="$TMP/unreadable" out rc; mkdir -p "$d"; echo 'a: 1' > "$d/config.yaml"; chmod 000 "$d/config.yaml"
  out=$(KOJI_STATE_DIR="$d" "$KOJI/bin/koji-config" get a 2>&1); rc=$?; chmod 600 "$d/config.yaml"
  assert_exit 1 "$rc"; assert_contains "cannot read" "$out"; assert_eq 1 "$(KOJI_STATE_DIR="$d" "$KOJI/bin/koji-config" get a)"
  out=$(KOJI_STATE_DIR="$d" "$KOJI/bin/koji-config" get b); assert_exit 0 $? "an absent key is no error"; assert_eq "" "$out"
}

test_a_skipped_or_declined_0f_does_not_come_back_as_0g() {
  local out
  _repo; printf "$OLD_BLOCK" > "$R/CLAUDE.md"
  out=$(_m --after 0f); assert_eq "" "$out" "skipped"
  _decline claude_md_migration_declined
  out=$(_m); assert_eq "" "$out" "declined"
}

test_0h_lists_the_candidates_one_per_line() {
  local out
  _repo; rm "$R/docs/CODEBASE_CONVENTIONS.md"; : > "$R/CONTRIBUTING.md"; : > "$R/docs/code style.md"
  out=$(_m)
  assert_eq "MIGRATION 0h
candidate: CONTRIBUTING.md
candidate: docs/code style.md" "$out"
  [ ! -e "$R/docs/CODEBASE_CONVENTIONS.md" ]; assert_exit 0 $? "nothing is written before the answer"
  _decline codebase_conventions_declined
  out=$(_m); assert_eq "" "$out" "declined"
}

test_0h_without_candidates_scaffolds_once() {
  local out
  _repo; rm "$R/docs/CODEBASE_CONVENTIONS.md"
  out=$(_m); assert_eq "Set up CODEBASE_CONVENTIONS.md (codebase-fit). Sources: none." "$out"
  assert_file_contains 'sources: []' "$R/docs/CODEBASE_CONVENTIONS.md"
  out=$(_m); assert_eq "" "$out" "silent the second time"
}

test_0i_names_the_inert_mode() {
  local out
  _repo; _bypass
  out=$(_m)
  assert_eq "MIGRATION 0i
inert local mode: bypassPermissions
inert project mode: none
effective mode: default
mode source: default
settings root: $R_REAL" "$out"
  _decline bypass_migration_declined
  out=$(_m); assert_eq "" "$out" "declined"
}

test_the_order_and_after() {
  local out id next
  _repo; printf 'docs_dir: .koji\n' > "$R/.koji.yaml"
  mkdir -p "$R/.koji"; : > "$R/docs/lessons.md"; : > "$R/.koji/TODO.md"
  printf "$OLD_BLOCK" > "$R/CLAUDE.md"; : > "$R/CONTRIBUTING.md"; _bypass
  out=$(_m); assert_contains "MIGRATION 0a" "$out"
  for id in 0a:0b 0b:0f 0d:0f 0f:0h 0g:0h 0h:0i; do
    next=${id#*:}; id=${id%:*}
    out=$(_m --after "$id"); assert_eq "MIGRATION $next" "${out%%$'\n'*}" "after $id"
  done
  out=$(_m --after 0i); assert_eq "" "$out" "after the last"
}

test_a_bad_argument_exits_2() {
  local args rc out
  _repo
  for args in --after '--after 0z' --bogus 0a '--after 0a 0b'; do
    out=$(_m $args); rc=$?
    assert_exit 2 $rc "$args"; assert_contains "Usage: koji-migrations" "$out" "$args"
  done
}

test_a_failing_helper_is_named_and_the_next_check_runs() {
  local out rc
  _repo; rm "$R/docs/CODEBASE_CONVENTIONS.md"; _bypass
  mkdir -p "$TMP/broken"; cp -R "$KOJI/bin" "$TMP/broken/"
  printf '#!/bin/sh\nexit 1\n' > "$TMP/broken/bin/koji-scan-conventions"
  out=$(cd "$R" && "$TMP/broken/bin/koji-migrations" 2>&1); rc=$?
  assert_exit 0 $rc
  assert_contains "koji-scan-conventions failed" "$out"
  assert_contains "MIGRATION 0i" "$out"
  [ ! -e "$R/docs/CODEBASE_CONVENTIONS.md" ]; assert_exit 0 $? "no scaffold after a failed scan"
}

test_every_id_has_its_section() {
  local id
  for id in 0a 0b 0f 0g 0h 0i; do
    grep -qx "## $id" "$KOJI/kick-off/references/migrations.md"; assert_exit 0 $? "section $id"
  done
}

test_a_choice_that_cannot_be_read_asks_and_scaffolds_nothing() {
  _repo; _bypass; rm -rf "$TMP/noconf"; mkdir -p "$TMP/noconf"; cp -R "$KOJI/bin" "$TMP/noconf/"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/noconf/bin/koji-config"
  rm -f "$R"/docs/CODEBASE_CONVENTIONS.md "$R"/.koji/CODEBASE_CONVENTIONS.md
  local out; out=$(cd "$R" && "$TMP/noconf/bin/koji-migrations" 2>&1)
  assert_contains "koji-config failed" "$out"
  assert_not_contains "MIGRATION" "$out"; assert_not_contains "Set up CODEBASE_CONVENTIONS" "$out"
}
