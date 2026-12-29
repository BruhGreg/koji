#!/usr/bin/env bash
# tests/cases/duet-impl-steps.sh — /duet-impl's audit count (a missing or malformed
# audit is never clean), its run folder and the cleanup at the end.

_count() {   # _count <audit json or "-" for none> <ran: 1|0> → OUT
  rm -rf "$TMP/run"; mkdir -p "$TMP/run"; _gate_step "$TMP/count.sh" audit-count
  [ "$1" = - ] || printf '%s' "$1" > "$TMP/run/promise-audit.json"
  [ "$2" = 0 ] || : > "$TMP/run/promise-audit.ran"
  OUT=$( export KOJI RUN_DIR="$TMP/run"; bash "$TMP/count.sh" 2>&1 )
}

test_a_real_empty_list_is_zero_gaps() {
  _count '[]' 1
  assert_eq "Promise audit: 0 promises checked, 0 gaps found" "$OUT"
}

test_entries_are_counted_and_gaps_found() {
  _count '[{"promise":"a","plan_location":"s1","evidence":"GAP","confidence":"high"},{"promise":"b","plan_location":"s2","evidence":"f:1","confidence":"low"}]' 1
  assert_eq "Promise audit: 2 promises checked, 1 gaps found" "$OUT"
}

test_malformed_entries_are_incomplete() {
  _count '[{"promise":"a"}]' 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT"
  _count '[{"promise":"a","plan_location":"s1","evidence":null,"confidence":"high"}]' 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT" "null evidence"
  _count '[{"promise":"a","plan_location":"s1","evidence":"f:1","confidence":"certain"}]' 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT" "confidence outside the set"
  _count '[{"promise":"a","plan_location":"s1","evidence":" ","confidence":"low"}]' 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT" "blank evidence"
  _count 'not json' 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT"
  _count '{"promise":"a"}' 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT" "not a list"
}

test_the_report_prints_the_audit_line_again() {
  local d; d="$TMP/audited"; rm -rf "$d"; mkdir "$d"; git -C "$d" init -q; git -C "$d" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m one
  _count '[{"promise":"a","plan_location":"s1","evidence":"GAP","confidence":"high"}]' 1; _gate_step "$TMP/rep.sh" report
  _rep() { OUT=$( export KOJI RUN_DIR="$TMP/run" PROJECT_ROOT="$d"; cd "$d" && bash "$TMP/rep.sh" 2>&1 ); }
  _rep; assert_contains "Promise audit: 1 promises checked, 1 gaps found" "$OUT"; assert_contains "Code delta: +0 / −0 (ratio 0:0)" "$OUT"; assert_not_contains "stale" "$OUT"
  echo stale > "$TMP/run/promise-audit.status"; _rep; assert_contains "historical" "$OUT"
  rm "$TMP/run/promise-audit.line"; _rep; assert_contains "Promise audit: INCOMPLETE" "$OUT" "an audit that nobody counted"
}

test_a_missing_file_is_incomplete_only_when_the_audit_ran() {
  _count - 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT"
  _count - 0
  assert_eq "" "$OUT" "an audit that was skipped prints nothing"
}

# --- 0.16: the run dir is snapped, Step 6 lists then finishes both run dirs ---

_each_sh() { local sh; for sh in bash zsh; do command -v "$sh" >/dev/null 2>&1 && "$@" "$sh"; done; }
_e() { env KOJI="$KOJI" KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/t" "$@"; }
_mkrun() {   # _mkrun <name> → a snapped run dir $TMP/t/<name>
  mkdir -p "$TMP/t/$1"; _e "$KOJI/bin/koji-scratch" snap "$TMP/t/$1" > /dev/null
}

_setup_snaps() {
  { sed -n '/RUN_DIR=$(mktemp -d /,/koji-scratch snap /p' "$(_code_of duet-impl)"; echo 'echo "$RUN_DIR"'; } > "$TMP/setup.sh"
  mkdir -p "$TMP/t"; rm -rf "$TMP/t"/duet-impl-*
  local out; out=$(_e KB="$KOJI/bin" "$1" "$TMP/setup.sh" 2>&1); local R; R=$(ls -d "$TMP/t"/duet-impl-* | head -n1)
  [ -s "$R/snapshot" ] && [ -d "$R/work" ]; assert_exit 0 $? "$1: a snapshot and work/: $out"
  assert_contains "koji-scratch: your own files go in" "$out" "$1: snap's line is shown"
}
test_step_1_snaps_the_run_dir() { _each_sh _setup_snaps; }

test_run_setup_stops_when_temporary_parent_disappears() {
  local skill
  for skill in duet-impl duet-plan duet-review plan-triangulate-review triangulate; do
    sed -n '/RUN_DIR=$(mktemp -d /,/koji-scratch snap /p' "$(_code_of "$skill")" > "$TMP/allocate"
    echo 'exit 0' >> "$TMP/allocate"
    TMPDIR="$TMP/no-such-folder" KOJI_SKILLS="$TMP/unused" bash "$TMP/allocate" 2>/dev/null
    assert_exit 1 $? "$skill stops before writing into an absent run directory"
  done
}

test_build_folders_are_marked_not_added() {
  local s; s=$(cat "$KOJI/duet-impl/SKILL.md")
  assert_contains 'koji-scratch mark "$RUN_DIR" <dir>' "$s"
  assert_not_contains "koji-scratch add" "$s" "no registration with add any more"
  assert_not_contains "koji-scratch clean --run" "$s"
}

_end_finishes() {
  _gate_step "$TMP/e1.sh" cleanup-list; _gate_step "$TMP/e2.sh" cleanup
  local out
  # a finished run: kept-dir copied, every dir removed, also the folder of an earlier final review
  _mkrun a1; _mkrun a2; _mkrun a3; : > "$TMP/t/a1/kept-dir"; printf '%s\n' "$TMP/t/a3" "$TMP/t/a2" > "$TMP/t/a1/review-dirs"
  out=$(_e RUN_DIR="$TMP/t/a1" "$1" "$TMP/e1.sh" 2>&1)
  assert_contains "run a1" "$out" "--list names the runs"
  [ -f "$TMP/t/a1/koji-done" ] && [ -f "$TMP/t/a2/koji-done" ] && [ -f "$TMP/t/a3/koji-done" ]; assert_exit 0 $? "$1: all marked done: $out"
  [ -d "$TMP/t/a1" ] && [ -d "$TMP/t/a2" ]; assert_exit 0 $? "$1: --list removes nothing"
  out=$(_e RUN_DIR="$TMP/t/a1" "$1" "$TMP/e2.sh" 2>&1)
  [ ! -e "$TMP/t/a1" ] && [ ! -e "$TMP/t/a2" ] && [ ! -e "$TMP/t/a3" ]; assert_exit 0 $? "$1: finish removed them all: $out"
  assert_contains "koji cleanup:" "$out"
  # no kept-dir: the records were not copied, so nothing is removed
  _mkrun b1; _mkrun b2; echo "$TMP/t/b2" > "$TMP/t/b1/review-dirs"
  _e RUN_DIR="$TMP/t/b1" "$1" "$TMP/e1.sh" > /dev/null 2>&1; _e RUN_DIR="$TMP/t/b1" "$1" "$TMP/e2.sh" > /dev/null 2>&1
  [ -d "$TMP/t/b1" ] && [ -d "$TMP/t/b2" ]; assert_exit 0 $? "$1: no kept-dir: both stay"
  # a review folder that is gone was not kept: the run stays, and the end goes on
  _mkrun d1; echo "$TMP/t/gone" > "$TMP/t/d1/review-dirs"
  out=$(_e RUN_DIR="$TMP/t/d1" "$1" "$TMP/e1.sh" 2>&1); _e RUN_DIR="$TMP/t/d1" "$1" "$TMP/e2.sh" > /dev/null 2>&1; [ -d "$TMP/t/d1" ]; assert_exit 0 $? "$1: $out"
  # a keep file survives finish
  _mkrun c1; : > "$TMP/t/c1/kept-dir"; : > "$TMP/t/c1/keep"
  _e RUN_DIR="$TMP/t/c1" "$1" "$TMP/e1.sh" > /dev/null 2>&1; _e RUN_DIR="$TMP/t/c1" "$1" "$TMP/e2.sh" > /dev/null 2>&1
  [ -d "$TMP/t/c1" ]; assert_exit 0 $? "$1: a kept run survives finish"
}
test_step_6_lists_then_finishes_both_run_dirs() { _each_sh _end_finishes; }
