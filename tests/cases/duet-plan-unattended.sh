#!/usr/bin/env bash
# tests/cases/duet-plan-unattended.sh — what an unattended /duet-plan run leans on: the
# deadlock that decides without a question, the run marker, the preamble's update check, and
# the first and the last step.

SKILL="$KOJI/duet-plan/SKILL.md"
KL="$KOJI/bin/koji-loop"

_dir() { R="$TMP/$1"; rm -rf "$R"; mkdir -p "$R"; }

# --- Deadlock ---

_at_limit() {   # _at_limit <dir> <limit>: that last round ended with a critique and no lock
  _dir "$1"; "$KL" start "$R" plan plan "$2"; local i=1
  while [ "$i" -lt "$2" ]; do "$KL" next "$R" plan >/dev/null 2>&1; i=$((i+1)); done
  printf 'root=%s\ndocs=%s\n' "$KOJI" "$TMP/docs" > "$R/scope"; printf 'codex|high|high|inherit\n' > "$R/duet-setup"
  i=1; while [ "$i" -le "$2" ]; do head -c "$((i * 2048))" /dev/zero | tr '\0' 'a' > "$R/round-$i-claude.md"; i=$((i+1)); done
  printf 'Gap.\n\nVERDICT: DISAGREE: gap\n' > "$R/round-$2-critique.md"
}
_advance() { RC=0; OUT=$("$KOJI/bin/koji-plan" advance "$R" 2>&1) || RC=$?; }

test_deadlock_unattended_locks_without_a_question() {
  _at_limit d1 2; : > "$R/unattended"
  _advance
  assert_exit 0 "$RC" "$OUT"
  assert_contains "DEADLOCK (limit): round 2 was the last" "$OUT"
  assert_contains "Unattended run: do not ask" "$OUT"; assert_contains "koji-plan\" save" "$OUT"
  assert_contains "Plan size: r1 2 KB, r2 4 KB (2.0x round 1)" "$OUT"
  [ -f "$R/no-consensus" ]; assert_exit 0 $? "save reads this for the plan's duet-note"
}

test_deadlock_attended_still_asks() {
  _at_limit d2 2
  _advance
  assert_exit 0 "$RC" "$OUT"
  assert_not_contains "Unattended run" "$OUT"; assert_contains "Ask the owner once" "$OUT"
  [ ! -e "$R/no-consensus" ]; assert_exit 0 $? "an owner's choice is not a lock without consensus"
}

# --- the marker, and the preamble ---

_start() {   # _start [VAR=value…]: a run started from this checkout → OUT, RC, R
  mkdir -p "$TMP/t" "$TMP/fake"; printf '#!/bin/sh\nexit 0\n' > "$TMP/fake/codex"; chmod +x "$TMP/fake/codex"; RC=0
  OUT=$(cd "$KOJI" && env KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/t" PATH="$TMP/fake:$PATH" "$@" "$KOJI/bin/koji-plan" start 'codex|high|high|inherit|one|auto' topic 2>&1) || RC=$?
  R=$(printf '%s\n' "$OUT" | sed -n 's/^RUN_DIR=//p'); "$KOJI/bin/koji-keepawake" stop "$R/keepawake" >/dev/null 2>&1
}

test_the_start_line_shows_the_mode_and_only_the_exact_intent_sets_it() {
  _start UNATTENDED=1; assert_exit 0 "$RC" "$OUT"
  [ -f "$R/unattended" ]; assert_exit 0 $? "unattended"; assert_contains " · unattended" "$OUT" "an owner sees the mode at the start"
  local v; for v in UNATTENDED=0 UNATTENDED=; do
    _start "$v"; [ ! -e "$R/unattended" ]; assert_exit 0 $? "$v is attended"; assert_not_contains " · unattended" "$OUT"
  done
  assert_contains '$([ -f "$RUN_DIR/unattended" ] && echo " · unattended")' "$(grep -F 'Duet setup: $("$KDS" summary ' "$KOJI/bin/koji-gate")" "/duet-impl too"
}

_check_args() {   # _check_args <skill>: what its preamble gives koji-update-check, under the caller's UNATTENDED
  local line; line=$(grep -F 'bin/koji-update-check' "$KOJI/$1/SKILL.md" | head -n1)
  bash -c "echo check${line#*koji-update-check}"   # the line's own arguments, given to echo
}

test_the_preamble_never_asks_to_update_on_an_unattended_run() {
  local s
  for s in duet-plan duet-impl triangulate; do
    assert_eq "check --notice" "$(UNATTENDED=1 _check_args "$s")" "$s: a notice, not the question"
    assert_eq "check" "$(unset UNATTENDED; _check_args "$s")" "$s: attended asks as before"
    assert_eq "check" "$(UNATTENDED=0 _check_args "$s")" "$s: 0 is attended"
  done
}

# --- 0.16: the run dir is snapped, KEEP=1 is a file, Step 5 finishes the run ---

test_start_snaps_the_run_dir_and_keep_writes_the_keep_file() {
  _start; assert_exit 0 "$RC" "$OUT"
  [ -s "$R/snapshot" ] && [ -d "$R/work" ]; assert_exit 0 $? "a snapshot and work/"
  assert_contains "koji-scratch: your own files go in" "$OUT" "snap's line is shown"
  [ ! -e "$R/keep" ]; assert_exit 0 $? "no keep file by default"
  _start KEEP=1
  [ -f "$R/keep" ]; assert_exit 0 $? "KEEP=1 writes the keep file"
}

_finish() { RC=0; OUT=$(KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/t" "$KOJI/bin/koji-plan" finish "$R" 2>&1) || RC=$?; }
test_step_5_finishes_the_run_and_a_kept_run_survives() {
  _start; _finish
  [ ! -e "$R" ]; assert_exit 0 $? "koji-done, then finish removed the run dir: $OUT"
  assert_contains "koji cleanup:" "$OUT" "finish's line"
  _start KEEP=1; _finish
  [ -d "$R" ] && [ -f "$R/koji-done" ]; assert_exit 0 $? "a kept run survives finish, marked done: $OUT"
  assert_contains "Process artifacts kept at: $R" "$OUT"
}
