#!/usr/bin/env bash
# tests/cases/duet-plan-pair-2c.sh — /duet-plan's second outside critic: `koji-plan start`
# turns it on from the setup's VOICES field. How a round counts it: duet-plan-round.sh.

SKILL="$KOJI/duet-plan/SKILL.md"
PAIR="$KOJI/bin/koji-plan-pair"

# --- Step 1: pair mode from VOICES (field 5), saved with the setup -------------------
_step1_pair() {   # _step1_pair <tuple> <installed CLIs…> → RC, $TMP/out; the run dir is $R
  local tuple="$1" c; shift
  rm -rf "$TMP/s" "$TMP/fake" "$TMP/state"; mkdir -p "$TMP/s" "$TMP/fake" "$TMP/state"
  for c in "$@"; do printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/fake/$c"; chmod +x "$TMP/fake/$c"; done
  RC=0
  ( cd "$KOJI" && KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/s" PATH="$TMP/fake:$(_clean_sys_path)" "$KOJI/bin/koji-plan" start "$tuple" topic ) > "$TMP/out" 2>&1 || RC=$?
  R=$(ls -d "$TMP/s"/duet-plan-* | head -n1); "$KOJI/bin/koji-keepawake" stop "$R/keepawake" >/dev/null 2>&1; :
}

test_step_1_turns_pair_mode_on_from_voices_both() {
  _step1_pair 'codex|high|high|inherit|both|auto' agy codex
  assert_exit 0 "$RC"
  assert_eq codex "$(cat "$R/outside-pair" 2>/dev/null)" "the second critic is the CLI the order does not start with"
  assert_file_contains "Both outside voices" "$TMP/out"
  assert_eq 'codex|high|high|inherit|both|auto' "$(cat "$R/duet-setup")" "the run keeps its pair"
}

test_step_1_leaves_pair_mode_off_for_one_voice() {
  local t
  for t in 'codex|high|high|inherit|one|auto' 'codex|high|high|inherit'; do
    _step1_pair "$t" agy codex
    assert_exit 0 "$RC" "$t"
    if [ -e "$R/outside-pair" ]; then _fail "$t turned pair mode on"; else _ok; fi
    assert_file_not_contains "oth outside voices" "$TMP/out" "$t: nothing to say"
  done
}

test_step_1_says_why_a_saved_pair_cannot_run() {
  _step1_pair 'codex|high|high|inherit|both|claude+agy:high' agy
  assert_exit 0 "$RC" "the block goes on"
  assert_file_contains "only agy is installed" "$TMP/out"
  if [ -e "$R/outside-pair" ]; then _fail "pair mode with one CLI"; else _ok; fi
  # The start line and the saved header summarize the run's tuple: one voice.
  assert_eq one "$("$KOJI/bin/koji-duet-setup" field "$(cat "$R/duet-setup")" 5)" "the run's tuple says one voice"
  assert_eq claude+agy:high "$("$KOJI/bin/koji-duet-setup" field "$(cat "$R/duet-setup")" 6)" "the rest of the setup is kept"
  assert_not_contains "agy + codex" "$("$KOJI/bin/koji-duet-setup" summary "$(cat "$R/duet-setup")")" "no label claims the pair"
  _step1_pair 'claude|high|high|inherit|both|auto' agy codex
  assert_exit 0 "$RC"
  assert_file_contains "strategy claude has no outside voice" "$TMP/out"
  if [ -e "$R/outside-pair" ]; then _fail "pair mode under strategy claude"; else _ok; fi
  assert_eq one "$("$KOJI/bin/koji-duet-setup" field "$(cat "$R/duet-setup")" 5)" "strategy claude: one voice"
}

test_step_1_keeps_a_named_provider_and_stops_without_it() {
  _step1_pair 'codex|high|high|inherit|codex|auto' agy codex
  assert_exit 0 "$RC" "codex only, installed"
  assert_eq codex "$("$KOJI/bin/koji-duet-setup" field "$(cat "$R/duet-setup")" 5)" "the run keeps its one provider, never the walk"
  [ ! -e "$R/outside-pair" ]; assert_exit 0 $? "no second critic"
  _step1_pair 'codex|high|high|inherit|codex|auto' agy
  assert_exit 1 "$RC" "codex only, not installed: stop before the first draft"
  assert_file_contains "codex only was asked, but it is not on PATH" "$TMP/out"
}

test_the_failure_row_quotes_both_messages_of_setup() {
  local m
  for m in "both outside voices asked —" "strategy claude has no outside voice — no second critic this run"; do
    assert_file_contains "$m" "$PAIR" "koji-plan-pair setup prints it"
    assert_file_contains "$m" "$SKILL" "the failure-mode row quotes it"
  done
}

test_the_per_run_pair_option_is_gone() {
  assert_file_not_contains "OUTSIDE_PAIR" "$SKILL" "VOICES replaces the per-run variable"
  assert_file_not_contains "Reuse, with both outside voices" "$SKILL"
  assert_file_not_contains 'echo " · both outside voices"' "$SKILL" "the summary names the voices now"
}
