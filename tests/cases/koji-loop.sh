#!/usr/bin/env bash
# tests/cases/koji-loop.sh — bin/koji-loop: round state for every duet loop.

KL="$KOJI/bin/koji-loop"

test_gate_one_retry_by_default() {
  local r="$TMP/g1" rc; mkdir -p "$r"
  "$KL" start "$r" gate-a gate
  assert_eq 0 "$("$KL" get "$r" gate-a round)" "attempt 0"
  assert_eq 1 "$("$KL" get "$r" gate-a limit)"
  assert_eq 1 "$("$KL" next "$r" gate-a)" "one retry"
  rc=0; "$KL" next "$r" gate-a >/dev/null || rc=$?
  assert_exit 1 "$rc" "budget spent: consult"
  assert_eq 1 "$("$KL" get "$r" gate-a round)" "a spent budget does not advance"
}

test_gate_zero_retries_goes_straight_to_consult() {
  local r="$TMP/g2" rc; mkdir -p "$r"
  "$KL" start "$r" gate-final-fixes-1 gate 0
  rc=0; "$KL" next "$r" gate-final-fixes-1 >/dev/null || rc=$?
  assert_exit 1 "$rc" "one review only"
}

test_start_is_idempotent_and_state_survives_a_fresh_shell() {
  local r="$TMP/g3"; mkdir -p "$r"
  "$KL" start "$r" gate-c gate 1; "$KL" next "$r" gate-c >/dev/null
  "$KL" start "$r" gate-c gate 1
  assert_eq 1 "$(bash -c '"$0" get "$1" gate-c round' "$KL" "$r")" "kept, and read from a new shell"
}

test_plan_rounds_bar_checkpoint_limit() {
  local r="$TMP/p1" rc; mkdir -p "$r"
  "$KL" start "$r" plan plan
  assert_eq open "$("$KL" get "$r" plan mode)"
  assert_eq 2 "$("$KL" next "$r" plan)"; assert_eq open "$("$KL" get "$r" plan mode)"
  assert_eq 3 "$("$KL" next "$r" plan)"; assert_eq bar "$("$KL" get "$r" plan mode)" "the bar rises at round 3"
  rc=0; "$KL" next "$r" plan >/dev/null || rc=$?; assert_exit 0 "$rc" "round 3 → 4"
  assert_eq step-back "$("$KL" get "$r" plan mode)" "round 4 opens with a step back"
  rc=0; "$KL" next "$r" plan >/dev/null || rc=$?; assert_exit 2 "$rc" "round 4 ended: checkpoint"
  assert_eq 5 "$("$KL" get "$r" plan round)"
  assert_eq bar "$("$KL" get "$r" plan mode)" "one step back only"
  rc=0; "$KL" next "$r" plan >/dev/null || rc=$?; assert_exit 1 "$rc" "round 5 ended: the limit"
}

test_plan_small_limit_has_no_checkpoint() {
  local r="$TMP/p2" rc; mkdir -p "$r"
  "$KL" start "$r" plan plan 3
  rc=0; "$KL" next "$r" plan >/dev/null || rc=$?; assert_exit 0 "$rc"
  rc=0; "$KL" next "$r" plan >/dev/null || rc=$?; assert_exit 0 "$rc" "no checkpoint under limit 4"
  rc=0; "$KL" next "$r" plan >/dev/null || rc=$?; assert_exit 1 "$rc"
}

test_lockable_follows_the_bar() {
  local r="$TMP/p3" rc; mkdir -p "$r"
  "$KL" start "$r" plan plan
  rc=0; "$KL" lockable "$r" plan AGREE || rc=$?; assert_exit 0 "$rc" "AGREE locks"
  rc=0; "$KL" lockable "$r" plan PARTIAL || rc=$?; assert_exit 1 "$rc" "PARTIAL blocks in round 1"
  "$KL" next "$r" plan >/dev/null; "$KL" next "$r" plan >/dev/null
  rc=0; "$KL" lockable "$r" plan PARTIAL || rc=$?; assert_exit 0 "$rc" "PARTIAL is a note from round 3"
  rc=0; "$KL" lockable "$r" plan DISAGREE || rc=$?; assert_exit 1 "$rc" "DISAGREE never locks"
  "$KL" next "$r" plan >/dev/null
  rc=0; "$KL" lockable "$r" plan PARTIAL || rc=$?; assert_exit 0 "$rc" "and in the step-back round"
  rc=0; "$KL" lockable "$TMP" no-such-loop AGREE || rc=$?; assert_exit 0 "$rc" "AGREE needs no loop state"
  rc=0; "$KL" lockable "$r" plan UNKNOWN || rc=$?; assert_exit 1 "$rc"
}

test_final_has_no_limit() {
  local r="$TMP/f1"; mkdir -p "$r"
  "$KL" start "$r" final final
  assert_eq 1 "$("$KL" get "$r" final round)"
  assert_eq 2 "$("$KL" next "$r" final)"
  assert_eq 3 "$("$KL" next "$r" final)" "more rounds only when the owner picks them"
}

test_split_moves_responses_to_the_ledger() {
  local r="$TMP/s1"; mkdir -p "$r"
  printf '%s\n' '## Responses' '- point 1: accepted, step 3 fixed' '- point 2: rejected, out of scope' '' \
    '# The plan' '## Steps' '1. do it' '' 'VERDICT: AGREE' > "$r/round-2-claude.md"
  "$KL" split "$r" 2
  assert_not_contains "point 1" "$(cat "$r/round-2-claude.md")" "replies leave the plan"
  assert_contains "# The plan" "$(cat "$r/round-2-claude.md")"
  assert_contains "VERDICT: AGREE" "$(cat "$r/round-2-claude.md")"
  assert_contains "### Round 2" "$(cat "$r/ledger.md")"
  assert_contains "point 2: rejected" "$(cat "$r/ledger.md")"
  "$KL" split "$r" 2
  assert_eq 1 "$(grep -c '### Round 2' "$r/ledger.md")" "a second split adds nothing"
}

test_split_keeps_a_plan_s_own_responses_section() {
  local r="$TMP/s2"; mkdir -p "$r"
  printf '# API plan\n\n## Responses\n\nThe endpoint returns 200 or 404.\n\n## Steps\n\n1. Add it.\n' > "$r/round-1-claude.md"
  "$KL" split "$r" 1
  assert_contains "returns 200 or 404" "$(cat "$r/round-1-claude.md")" "a section further down is the plan's"
  assert_eq 0 "$([ -f "$r/ledger.md" ] && echo 1 || echo 0)" "no ledger entry"
  printf '## Responses\n\nA saved plan'"'"'s own section.\n\n## Steps\n' > "$r/round-1-claude.md"
  "$KL" split "$r" 1
  assert_contains "own section" "$(cat "$r/round-1-claude.md")" "round 1 answers no critique"
}

test_bad_calls() {
  local r="$TMP/b1" rc; mkdir -p "$r"
  rc=0; "$KL" get "$r" nope round 2>/dev/null || rc=$?; assert_exit 3 "$rc" "no such loop"
  rc=0; "$KL" start "$r" x weird 2>/dev/null || rc=$?; assert_exit 79 "$rc" "unknown kind"
  rc=0; "$KL" start "$r" ../x gate 2>/dev/null || rc=$?; assert_exit 79 "$rc" "a name cannot leave the run dir"
  rc=0; "$KL" get "$TMP/missing" x round 2>/dev/null || rc=$?; assert_exit 79 "$rc" "no run dir"
}
