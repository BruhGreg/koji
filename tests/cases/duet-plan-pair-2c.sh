#!/usr/bin/env bash
# tests/cases/duet-plan-pair-2c.sh — /duet-plan's second outside critic, run
# from the skill's own text: Step 1 turns it on from the setup's VOICES field,
# and the consensus check (2c) counts it. The bash is cut out of
# duet-plan/SKILL.md, so the test exercises exactly what an agent runs.

SKILL="$KOJI/duet-plan/SKILL.md"
PAIR="$KOJI/bin/koji-plan-pair"

# --- Step 1: pair mode from VOICES (field 5), saved with the setup -------------------
_step1_pair() {   # _step1_pair <tuple> <installed CLIs…> → RC, $TMP/out; the run dir is $TMP/s
  local tuple="$1" c; shift
  rm -rf "$TMP/s" "$TMP/fake" "$TMP/state"; mkdir -p "$TMP/s" "$TMP/fake" "$TMP/state"
  for c in "$@"; do printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/fake/$c"; chmod +x "$TMP/fake/$c"; done
  "$KOJI/bin/koji-duet-setup" validate "$tuple" > "$TMP/s/duet-setup"
  # The pair line, the line that makes the run's tuple say one voice when it is off, the check of a named provider.
  { grep -F 'koji-plan-pair setup "$RUN_DIR"' "$SKILL" | head -n1
    grep -F '[ -f "$RUN_DIR/outside-pair" ] || ' "$SKILL" | head -n1
    grep -F 'koji-duet-backend outside-legs "$RUN_DIR/duet-setup"' "$SKILL" | head -n1
  } | sed 's|"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/|"$KOJI"/|g' > "$TMP/pair.sh"
  RC=0
  ( export KOJI RUN_DIR="$TMP/s" KDS="$KOJI/bin/koji-duet-setup" TUPLE="$(cat "$TMP/s/duet-setup")" \
      KOJI_STATE_DIR="$TMP/state" PATH="$TMP/fake:$(_clean_sys_path)"
    bash "$TMP/pair.sh" ) > "$TMP/out" 2>&1 || RC=$?
}

test_step_1_turns_pair_mode_on_from_voices_both() {
  _step1_pair 'codex|high|high|inherit|both|auto' agy codex
  assert_exit 0 "$RC"
  assert_eq codex "$(cat "$TMP/s/outside-pair" 2>/dev/null)" "the second critic is the CLI the order does not start with"
  assert_file_contains "Both outside voices" "$TMP/out"
  assert_eq 'codex|high|high|inherit|both|auto' "$(cat "$TMP/s/duet-setup")" "the run keeps its pair"
}

test_step_1_leaves_pair_mode_off_for_one_voice() {
  local t
  for t in 'codex|high|high|inherit|one|auto' 'codex|high|high|inherit'; do
    _step1_pair "$t" agy codex
    assert_exit 0 "$RC" "$t"
    if [ -e "$TMP/s/outside-pair" ]; then _fail "$t turned pair mode on"; else _ok; fi
    assert_eq "" "$(cat "$TMP/out")" "$t: nothing to say"
  done
}

test_step_1_says_why_a_saved_pair_cannot_run() {
  _step1_pair 'codex|high|high|inherit|both|claude+agy:high' agy
  assert_exit 0 "$RC" "the block goes on"
  assert_file_contains "only agy is installed" "$TMP/out"
  if [ -e "$TMP/s/outside-pair" ]; then _fail "pair mode with one CLI"; else _ok; fi
  # The start line and the saved header summarize the run's tuple: one voice.
  assert_eq one "$("$KOJI/bin/koji-duet-setup" field "$(cat "$TMP/s/duet-setup")" 5)" "the run's tuple says one voice"
  assert_eq claude+agy:high "$("$KOJI/bin/koji-duet-setup" field "$(cat "$TMP/s/duet-setup")" 6)" "the rest of the setup is kept"
  assert_not_contains "agy + codex" "$("$KOJI/bin/koji-duet-setup" summary "$(cat "$TMP/s/duet-setup")")" "no label claims the pair"
  _step1_pair 'claude|high|high|inherit|both|auto' agy codex
  assert_exit 0 "$RC"
  assert_file_contains "strategy claude has no outside voice" "$TMP/out"
  if [ -e "$TMP/s/outside-pair" ]; then _fail "pair mode under strategy claude"; else _ok; fi
  assert_eq one "$("$KOJI/bin/koji-duet-setup" field "$(cat "$TMP/s/duet-setup")" 5)" "strategy claude: one voice"
}

test_step_1_keeps_a_named_provider_and_stops_without_it() {
  _step1_pair 'codex|high|high|inherit|codex|auto' agy codex
  assert_exit 0 "$RC" "codex only, installed"
  assert_eq codex "$("$KOJI/bin/koji-duet-setup" field "$(cat "$TMP/s/duet-setup")" 5)" "the run keeps its one provider, never the walk"
  [ ! -e "$TMP/s/outside-pair" ]; assert_exit 0 $? "no second critic"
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

_block() {   # 2c's bash block → $TMP/2c.sh, its helpers pointed at this checkout
  python3 -I - "$SKILL" "$TMP/2c.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index("#### 2c. Check consensus"); j = s.index("```bash", i) + len("```bash\n"); k = s.index("\n```", j)
open(sys.argv[2], "w").write(s[j:k].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
}
_round() {   # _round <strategy> <backend record> — round 1 drafted (AGREE), pair mode on with codex
  rm -rf "$TMP/r"; mkdir -p "$TMP/r/outside2"
  printf '%s|high|high|inherit\n' "$1" > "$TMP/r/duet-setup"
  printf 'codex\n' > "$TMP/r/outside-pair"
  printf '%s\n' "$2" > "$TMP/r/round-1-backend.txt"
  printf '# Plan\n\nSteps.\n\nVERDICT: AGREE\n' > "$TMP/r/round-1-claude.md"
  "$KOJI/bin/koji-loop" start "$TMP/r" plan plan
  _block
}
_at_round() {   # _at_round <n> — the loop and this round's files at round <n>
  local i=1; while [ "$i" -lt "$1" ]; do "$KOJI/bin/koji-loop" next "$TMP/r" plan >/dev/null; i=$((i+1)); done
  for x in claude.md backend.txt pair.txt; do [ -f "$TMP/r/round-1-$x" ] && cp "$TMP/r/round-1-$x" "$TMP/r/round-$1-$x"; done
  for x in critique.md critique.md.provider critique.md.prompt critique.md.exit; do [ -f "$TMP/r/round-1-$x" ] && cp "$TMP/r/round-1-$x" "$TMP/r/round-$1-$x"; done
}
_main() {   # _main <verdict> — the main slot answered (agy), with <verdict>
  printf 'Critique.\n\nVERDICT: %s\n' "$1" > "$TMP/r/round-1-critique.md"
  printf 'agy high — ok\n' > "$TMP/r/round-1-critique.md.provider"
  printf 'prompt\n' > "$TMP/r/round-1-critique.md.prompt"
  printf '0\n' > "$TMP/r/round-1-critique.md.exit"
}
_second() {   # _second <pair record> [verdict] — the second critic's state
  printf '%s\n' "$1" > "$TMP/r/round-1-pair.txt"
  [ -z "${2:-}" ] || printf 'Second view.\n\nVERDICT: %s\n' "$2" > "$TMP/r/outside2/round-1.md"
}
_2c() {
  RC=0
  ( export KOJI RUN_DIR="$TMP/r"
    bash "$TMP/2c.sh" ) > "$TMP/out" 2>&1 || RC=$?
}

test_2c_waits_for_a_pending_second_critic() {
  _round codex codex; _main AGREE; _second pending
  _2c
  assert_exit 2 "$RC"
  assert_file_contains "2c not ready: the second outside critic is PENDING" "$TMP/out"
  assert_file_not_contains "CONSENSUS REACHED" "$TMP/out"
}

test_a_counted_disagreement_blocks_consensus() {
  _round codex codex; _main AGREE; _second "counted codex" DISAGREE
  _2c
  assert_exit 0 "$RC"
  assert_file_contains "outside-2=DISAGREE" "$TMP/out"
  assert_file_not_contains "CONSENSUS REACHED" "$TMP/out"
}

test_a_skipped_second_critic_does_not_block() {
  _round codex codex; _main AGREE; _second "skipped — codex QUOTA"
  _2c
  assert_file_contains "outside-2=AGREE" "$TMP/out"
  assert_file_contains "CONSENSUS REACHED at round 1" "$TMP/out"
}

test_a_counted_agreement_joins_the_lock() {
  _round codex codex; _main AGREE; _second "counted codex" AGREE
  _2c
  assert_file_contains "CONSENSUS REACHED at round 1" "$TMP/out"
}

test_a_claude_round_reaches_the_lock_gate() {
  # claude-then-codex: an ordinary round launches no outside voice, so there is
  # nothing to wait for — the round goes to its gate, never PENDING forever.
  _round claude-then-codex claude
  printf 'Fine.\n\nVERDICT: AGREE\n' > "$TMP/r/round-1-critique.md"   # the Claude critic in the slot
  _2c
  assert_file_not_contains "not ready" "$TMP/out"
  assert_file_contains "running the outside-voice lock gate" "$TMP/out"
  assert_eq "claude+lock-gate" "$(cat "$TMP/r/round-1-backend.txt")"
}

test_a_gate_retry_keeps_a_counted_disagreement() {
  # The second critic disagreed at the gate; the main slot hit QUOTA and is
  # retried. begin keeps the counted DISAGREE, so the retried round cannot lock.
  _round claude-then-codex "claude+lock-gate"; _main AGREE; _second "counted codex" DISAGREE
  local rc=0; "$PAIR" begin "$TMP/r" 1 >/dev/null || rc=$?
  assert_exit 1 "$rc" "the main slot only"
  _main AGREE   # the retried main slot agrees
  _2c
  assert_file_contains "outside-2=DISAGREE" "$TMP/out"
  assert_file_not_contains "CONSENSUS REACHED" "$TMP/out"
}

test_the_second_block_never_dispatches_without_a_draft() {
  # Cut 2b's second block out of SKILL.md: with no round draft it aborts (79)
  # before any provider is called.
  python3 -I - "$SKILL" "$TMP/second.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index("2. **The second block**"); j = s.index("```bash", i) + len("```bash\n"); k = s.index("\n   ```", j)
block = "\n".join(l[3:] if l.startswith("   ") else l for l in s[j:k].split("\n"))
open(sys.argv[2], "w").write(block.replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
  rm -rf "$TMP/r"; mkdir -p "$TMP/r/outside2"; printf 'codex\n' > "$TMP/r/outside-pair"
  local rc=0
  ( export KOJI RUN_DIR="$TMP/r" PROJECT_ROOT="$TMP" ROUND=1; bash "$TMP/second.sh" ) > "$TMP/out" 2>&1 || rc=$?
  assert_eq 79 "$(cat "$TMP/r/outside2/round-1.md.exit" 2>/dev/null)" "aborted with 79"
  assert_file_contains "plan draft missing or empty" "$TMP/out"
  if [ -e "$TMP/r/outside2/round-1.md.provider" ]; then _fail "a provider was called"; else _ok; fi
}

test_a_critic_partial_blocks_before_round_3() {
  _round codex codex; _main "PARTIAL: tighten the wording of step 2"; _second skipped
  _at_round 2
  _2c
  assert_file_not_contains "CONSENSUS REACHED" "$TMP/out" "round 2: a PARTIAL still loops"
}

test_a_critic_partial_locks_from_round_3() {
  _round codex codex; _main "PARTIAL: tighten the wording of step 2"; _second skipped
  _at_round 3
  _2c
  assert_file_contains "CONSENSUS REACHED at round 3" "$TMP/out" "round 3: the PARTIAL is a note"
}

test_a_disagree_never_locks() {
  _round codex codex; _main "DISAGREE: step 2 drops data"; _second skipped
  _at_round 4
  _2c
  assert_file_not_contains "CONSENSUS REACHED" "$TMP/out"
}

test_the_drafter_must_agree_even_past_the_bar() {
  _round codex codex; _main AGREE; _second skipped
  printf '# Plan\n\nVERDICT: PARTIAL: unsure about step 3\n' > "$TMP/r/round-1-claude.md"
  _at_round 3
  _2c
  assert_file_not_contains "CONSENSUS REACHED" "$TMP/out"
}
