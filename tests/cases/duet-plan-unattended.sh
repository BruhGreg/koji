#!/usr/bin/env bash
# tests/cases/duet-plan-unattended.sh — the blocks an unattended /duet-plan run
# leans on, run from the skill's own text: the deadlock block that decides
# without a question, 2b's stop on a missing draft (the drafter writes its own
# round file now), the run marker, and the preamble's update check.

SKILL="$KOJI/duet-plan/SKILL.md"
KL="$KOJI/bin/koji-loop"

_cut() {   # _cut <heading> <out>: the first bash block under that heading
  python3 -I - "$SKILL" "$1" "$2" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index(sys.argv[2]); j = s.index("```bash", i) + len("```bash\n"); k = s.index("\n```", j)
open(sys.argv[3], "w").write(s[j:k].replace("~/.claude/skills/koji/", '"$KOJI"/') + "\n")
PY
}
_run() {   # _run <script> → OUT (stdout+stderr), RC; RUN_DIR is $R
  RC=0; OUT=$( export KOJI RUN_DIR="$R"; bash "$1" 2>&1 ) || RC=$?
}
_dir() { R="$TMP/$1"; rm -rf "$R"; mkdir -p "$R"; }

# --- Deadlock ---

test_deadlock_unattended_takes_option_one_without_a_question() {
  _cut "### Deadlock at round limit" "$TMP/deadlock.sh"
  _dir d1; : > "$R/unattended"
  head -c 2048 /dev/zero | tr '\0' 'a' > "$R/round-1-claude.md"
  head -c 4096 /dev/zero | tr '\0' 'a' > "$R/round-2-claude.md"
  _run "$TMP/deadlock.sh"
  assert_exit 0 "$RC" "$OUT"
  assert_contains "Unattended run: do not ask — take option 1" "$OUT"
  assert_contains "Plan size: r1 2 KB, r2 4 KB (2.0x round 1)" "$OUT" "two deadlock routes skip 2d-0"
  [ -f "$R/no-consensus" ]; assert_exit 0 $? "Step 3 reads this for the plan's duet-note"
}

test_deadlock_attended_still_asks() {
  _cut "### Deadlock at round limit" "$TMP/deadlock.sh"
  _dir d2
  _run "$TMP/deadlock.sh"
  assert_exit 0 "$RC" "$OUT"
  assert_not_contains "Unattended run" "$OUT"
  [ ! -e "$R/no-consensus" ]; assert_exit 0 $? "an owner's choice is not a lock without consensus"
  RC=0; ( unset RUN_DIR; export KOJI; bash "$TMP/deadlock.sh" ) >/dev/null 2>&1 || RC=$?
  if [ "$RC" != 0 ]; then _ok; else _fail "the block ran with no RUN_DIR"; fi
}

# --- 2b: no critique of a draft that is not there ---

_2b() {   # a run in round 1 with a setup, and the 2b common block → $TMP/2b.sh
  _cut "#### 2b. Reviewer critiques (background)" "$TMP/2b.sh"
  _dir "$1"; printf 'claude|high|high|inherit\n' > "$R/duet-setup"
  "$KL" start "$R" plan plan
}

test_2b_stops_when_the_drafter_wrote_no_file() {
  _2b b1
  _run "$TMP/2b.sh"
  assert_exit 1 "$RC"
  assert_contains "FATAL: plan draft missing or empty" "$OUT"
  [ ! -e "$R/round-1-backend.txt" ]; assert_exit 0 $? "nothing was recorded for a round with no draft"
}

test_2b_stops_on_a_blank_draft() {
  _2b b2; printf '\n  \n\t\n' > "$R/round-1-claude.md"
  _run "$TMP/2b.sh"
  assert_exit 1 "$RC"
  assert_contains "FATAL: plan draft missing or empty" "$OUT"
}

test_2b_goes_on_with_a_real_draft() {
  _2b b3; printf '# Plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$R/round-1-claude.md"
  _run "$TMP/2b.sh"
  assert_exit 0 "$RC" "$OUT"
  assert_contains "Round 1 reviewer: claude (lock gate: 0)" "$OUT"
}

# --- the marker, and the preamble ---

test_step_1_and_duet_impl_show_the_mode() {
  local s line
  for s in duet-plan duet-impl; do
    line=$(grep -F 'Duet setup: $("$KDS" summary "$TUPLE")' "$KOJI/$s/SKILL.md" | head -n1)
    assert_contains '$([ -f "$RUN_DIR/unattended" ] && echo " · unattended")' "$line" "$s: an owner sees the mode at the start"
  done
}

test_step_1_writes_the_marker_only_for_the_exact_intent() {
  local line; line=$(grep -F ': > "$RUN_DIR/unattended"' "$SKILL" | head -n1)
  assert_contains 'if [ "${UNATTENDED:-}" = "1" ]' "$line" "Step 1 holds the line"
  _dir m1; ( export RUN_DIR="$R" UNATTENDED=1; bash -c "$line" )
  [ -f "$R/unattended" ]; assert_exit 0 $? "unattended"
  _dir m2; ( export RUN_DIR="$R" UNATTENDED=0; bash -c "$line" )
  [ ! -e "$R/unattended" ]; assert_exit 0 $? "0 is attended"
  _dir m3; ( export RUN_DIR="$R"; unset UNATTENDED; bash -c "$line" )
  [ ! -e "$R/unattended" ]; assert_exit 0 $? "unset is attended"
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
