#!/usr/bin/env bash
# Run real dispatch blocks with only fake provider CLIs on PATH.
export HOME="$TMP/home" KOJI_STATE_DIR="$TMP/state"
export RUN_DIR="$TMP/run" PROJECT_ROOT="$TMP/project" FAKE_AGY_DIR="$TMP/rec"
BIN="$KOJI/bin"

_fixture() {
  rm -rf "$RUN_DIR" "$FAKE_AGY_DIR"
  mkdir -p "$HOME" "$TMP/fake" "$RUN_DIR" "$FAKE_AGY_DIR" "$PROJECT_ROOT"
  cp "$KOJI/tests/fixtures/fake-agy" "$TMP/fake/agy"; chmod +x "$TMP/fake/agy"
  FPATH_TEST="$TMP/fake:$(_clean_sys_path)"
  printf '[{"fingerprint":"file:1:bug","severity":"high","description":"bad path"}]\n' > "$RUN_DIR/final-open-1.json"
  echo 'codex|max|max|opus|both|none|agy=gemini-4-neon:xhigh,arbiter=agy:gemini-4-carbon:high' > "$RUN_DIR/duet-setup"
  echo 'codex|high|max|opus|both|agy+codex|arbiter=lead' > "$RUN_DIR/duet-setup.final"
}

_arbiter() {
  RC=0
  env PATH="$FPATH_TEST" "$@" "$BIN/koji-arbiter" "$RUN_DIR" 1 "$PROJECT_ROOT" > "$TMP/out" 2>"$TMP/err" || RC=$?
}

test_arbiter_choice_is_pinned_and_independent_of_final() {
  _fixture
  _arbiter FAKE_AGY_REPLY='[{"fingerprint":"file:1:bug","ruling":"covered","reason":"already fixed"}]'
  assert_exit 0 "$RC" "$(cat "$TMP/err")"
  assert_file_contains 'rulings agy' "$TMP/out"
  assert_file_contains '--model gemini-4-carbon' "$FAKE_AGY_DIR/stream.argv"
  assert_file_contains '--effort high' "$FAKE_AGY_DIR/stream.argv"
  assert_file_contains 'already fixed' "$RUN_DIR/arbiter-1.json"
  echo gemini > "$RUN_DIR/exclude-families"
  _arbiter
  assert_exit 78 "$RC" "excluded even on a later attempt"
  [ ! -e "$RUN_DIR/arbiter-1.json" ] && _ok || _fail "stale rulings survived a refusal"
}

test_default_arbiter_prepares_a_fresh_lead_call() {
  _fixture
  echo 'both|max|high|opus' > "$RUN_DIR/duet-setup"
  _arbiter
  assert_exit 0 "$RC"
  assert_eq "lead koji-reviewer-high opus $RUN_DIR/arbiter-1.prompt" "$(cat "$TMP/out")"
  : > "$RUN_DIR/claude-effort-fallback"; _arbiter; assert_file_contains "lead general-purpose opus" "$TMP/out" "the agents are not installed"; rm "$RUN_DIR/claude-effort-fallback"
  echo 'both|max|inherit|inherit' > "$RUN_DIR/duet-setup"; _arbiter; assert_file_contains "lead general-purpose inherit" "$TMP/out"
  [ ! -e "$FAKE_AGY_DIR/stream.argv" ] && _ok || _fail "an outside provider ran"
}

test_malformed_arbiter_response_gets_one_retry_and_no_rulings() {
  _fixture
  _arbiter FAKE_AGY_REPLY='[{"fingerprint":"file:1:bug","ruling":"maybe"}]'
  assert_exit 75 "$RC"
  assert_eq 2 "$(ls "$RUN_DIR"/arbiter-1.provider.*.agy.exit | wc -l | tr -d ' ')"
  [ ! -e "$RUN_DIR/arbiter-1.json" ] && _ok || _fail "malformed rulings reached the owner block"
}

test_duet_calls_carry_setup_through_retries_and_replay() {
  local skill
  for skill in duet-plan duet-impl duet-review; do
    assert_eq '' "$(grep 'koji-outside-exec .*--expect' "$KOJI/$skill/SKILL.md" | grep -vF -- '--setup "$RUN_DIR/duet-setup"')" "$skill"
  done
  local f calls=0 line   # each call of koji-leg, with its continued lines
  for f in "$KOJI"/bin/koji-{review,gate,final,plan}; do
    [ -f "$f" ] || continue
    while IFS= read -r line; do
      calls=$((calls + 1)); assert_contains '--setup "$RUN_DIR/duet-setup"' "$line" "${f##*/}"
    done < <(sed -e ':a' -e '/\\$/{N;s/\\\n//;ba' -e '}' "$f" | grep '/koji-leg.* --expect')
  done
  [ "$calls" -ge 2 ]; assert_exit 0 $? "found the calls: $calls"
  assert_file_contains 'koji-arbiter "$RUN_DIR" "$N" "$PROJECT_ROOT"' "$KOJI/duet-impl/SKILL.md"
}

test_review_angle_deadline_reaches_the_cli() {
  _fixture
  echo 'codex|max|max|opus|both|agy:high|agy.3=xhigh:1' > "$RUN_DIR/duet-setup"
  echo 'review the diff' > "$RUN_DIR/agy-angle-3.prompt"
  printf 'root=%s\n' "$PROJECT_ROOT" > "$RUN_DIR/scope"; echo 'agy 3' > "$RUN_DIR/calls"
  echo '"$KOJI/bin/koji-review" call "$RUN_DIR" agy 3' > "$TMP/review.sh"
  env FAKE_AGY_MODE=hang PATH="$FPATH_TEST" "$BIN/koji-timeout" 20 bash "$TMP/review.sh" > "$TMP/out" 2>&1
  assert_exit 0 $? "$(cat "$TMP/out")"
  assert_eq 124 "$(cat "$RUN_DIR/agy-angle-3.exit")" "the angle's one-second budget stopped the call"
  assert_file_contains '--effort xhigh' "$FAKE_AGY_DIR/stream.argv"
  assert_file_contains 'timed out after 1s' "$RUN_DIR/agy-angle-3.err"
}

test_agy_gates_get_the_long_budget_without_changing_explicit_deadlines() {
  _fixture
  git -C "$PROJECT_ROOT" init -q
  printf 'codex|high|high|inherit|both|agy:high|agy.3=high:900\n' > "$RUN_DIR/duet-setup"
  # A koji tree whose koji-timeout logs agy's deadline, and "more" when a working call may go past it.
  local f; rm -rf "$TMP/kt"; mkdir -p "$TMP/kt/bin"
  for f in "$BIN"/*; do [ "${f##*/}" = koji-timeout ] || ln -s "$f" "$TMP/kt/bin/"; done
  cat > "$TMP/kt/bin/koji-timeout" <<SH
#!/bin/sh
if [ "\$2" = agy ] && [ "\$3" = --input-format ]; then echo "\$1\${KOJI_TIMEOUT_ACTIVE:+ more}" >> "$FAKE_AGY_DIR/deadlines"; fi
exec "$BIN/koji-timeout" "\$@"
SH
  chmod +x "$TMP/kt/bin/koji-timeout"
  local kind args
  for kind in inline file angle manual; do
    args=(--setup "$RUN_DIR/duet-setup")
    case "$kind" in angle) args+=(--angle 3) ;; manual) args=() ;; esac
    if [ "$kind" = inline ]; then echo 'review' > "$TMP/input"
    else python3 -c 'print("a" * (244*1024))' > "$TMP/input"; fi
    env FAKE_AGY_REPLY='[]' PATH="$FPATH_TEST" "$TMP/kt/bin/koji-outside-exec" 900 high "$PROJECT_ROOT" \
      "$RUN_DIR/$kind.provider" --expect findings --leg agy ${args[@]+"${args[@]}"} \
      < "$TMP/input" > "$TMP/out" 2> "$TMP/err"
    assert_exit 0 $? "$kind: $(head -c 150 "$TMP/err")"
  done
  assert_eq $'1800 more\n1800 more\n900\n900 more' "$(cat "$FAKE_AGY_DIR/deadlines")" 'inline, file, angle (the owner set its seconds: a hard limit), manual'
}
