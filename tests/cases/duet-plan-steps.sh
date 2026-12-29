#!/usr/bin/env bash
# tests/cases/duet-plan-steps.sh — /duet-plan's round-2+ drafter under a Codex
# or agy lead (0.16.0): the bash script (bin/koji-plan-draft) runs
# with a fake codex on PATH. A koji-lead-exec call is read-only, so the
# script inlines the inputs and writes the reply to the round file itself.

SKILL="$KOJI/duet-plan/SKILL.md"
export KOJI_STATE_DIR="$TMP/state"

_fake() {   # _fake <reply text>: a codex that answers with the text (empty: a blank reply)
  mkdir -p "$TMP/fake"
  cat > "$TMP/fake/codex" <<FAKE
#!/usr/bin/env bash
cat > "$TMP/fake-stdin.txt"
o=""; prev=""; for a in "\$@"; do [ "\$prev" = "-o" ] && o="\$a"; prev="\$a"; done
printf '%s\n' '{"type":"thread.started","thread_id":"t-1"}'
[ -z "\$o" ] || printf '%s' '$1' > "\$o"
printf '%s\n' '{"type":"turn.completed","usage":{}}'
FAKE
  chmod +x "$TMP/fake/codex"
}
_run_dir() {
  rm -rf "$TMP/run"; mkdir -p "$TMP/run"
  printf 'codex|high|high|inherit\n' > "$TMP/run/duet-setup"
  printf '# Plan\n\nStep A.\n\nVERDICT: PARTIAL: add B\n' > "$TMP/run/round-1-codex.md"
  printf 'Step B is missing.\n\nVERDICT: PARTIAL: add B\n' > "$TMP/run/round-1-critique.md"
  printf 'codex\n' > "$TMP/run/round-1-backend.txt"
  printf 'cache plan\n' > "$TMP/run/topic.txt"
}
_draft() {   # _draft <shell> [VAR=val…]: round 2 under a Codex lead
  local sh="$1"; shift
  RC=0
  ( export PATH="$TMP/fake:$PATH" CODEX_THREAD_ID=t1
    "$sh" "$KOJI/bin/koji-plan-draft" "$TMP/run" 2 "$KOJI" ) > "$TMP/out" 2>&1 || RC=$?
}

test_the_drafter_under_a_codex_lead_writes_its_round_file_from_stdout() {
  _run_dir; _fake '## Responses

- add B: accepted

# Plan

Step A. Step B.

VERDICT: AGREE'
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    rm -f "$TMP/run/round-2-codex.md"
    _draft "$sh"
    assert_exit 0 "$RC" "$sh"
    assert_contains "Step A. Step B." "$(cat "$TMP/run/round-2-codex.md" 2>/dev/null)" "$sh: the file is the reply"
    assert_eq AGREE "$("$KOJI/bin/koji-duet-verdict" "$TMP/run/round-2-codex.md")" "$sh: the vote reads back"
    assert_file_contains "Step B is missing." "$TMP/fake-stdin.txt" "$sh: the critique is inlined"
    assert_file_contains "Step A." "$TMP/fake-stdin.txt" "$sh: the previous plan is inlined"
  done
  if [ -e "$TMP/run/round-2-claude.md" ]; then _fail "a Codex lead wrote a claude-named file"; else _ok; fi
}

test_the_drafter_inlines_the_lead_family_critic_of_a_both_round() {
  _run_dir; _fake 'x
VERDICT: AGREE'
  printf 'both\n' > "$TMP/run/round-1-backend.txt"
  printf 'Own-family note.\n\nVERDICT: PARTIAL: n\n' > "$TMP/run/round-1-codex-critique.md"
  _draft bash
  assert_exit 0 "$RC"
  assert_file_contains "Codex critic" "$TMP/fake-stdin.txt"
  assert_file_contains "Own-family note." "$TMP/fake-stdin.txt"
}

test_the_lead_family_critic_is_inlined_only_for_exactly_both() {
  local rec
  for rec in both:codex-unavailable both:claude-unavailable both:unavailable; do
    _run_dir; _fake 'x
VERDICT: AGREE'
    printf '%s\n' "$rec" > "$TMP/run/round-1-backend.txt"
    printf 'Own-family note.\n\nVERDICT: PARTIAL: n\n' > "$TMP/run/round-1-codex-critique.md"
    _draft bash
    assert_exit 0 "$RC" "$rec"
    if grep -q 'Own-family note.' "$TMP/fake-stdin.txt"; then _fail "$rec: the lead-family critic was inlined"; else _ok; fi
  done
}

test_an_empty_drafter_reply_is_refused_and_writes_nothing() {
  _run_dir; _fake ''
  _draft bash
  assert_exit 1 "$RC"
  assert_file_contains "drafter returned an empty reply" "$TMP/out"
  if [ -e "$TMP/run/round-2-codex.md" ]; then _fail "an empty reply was written"; else _ok; fi
}

test_the_drafter_block_stops_on_an_unknown_lead_and_a_missing_draft() {
  _run_dir; _fake 'x'
  RC=0; ( export PATH="$TMP/fake:$PATH" KOJI_LEAD_FAMILY=codex
    bash "$KOJI/bin/koji-plan-draft" "$TMP/run" 2 "$KOJI" ) >"$TMP/out" 2>&1 || RC=$?
  assert_exit 1 "$RC" "a bad override is an unknown lead, never claude"
  rm "$TMP/run/round-1-codex.md"
  _draft bash
  assert_exit 1 "$RC" "no previous draft"
  assert_file_contains "previous draft is missing" "$TMP/out"
}

test_the_drafter_passes_78_and_79_through_and_checks_its_usage() {
  _run_dir; _fake 'x'
  mkdir -p "$TMP/bin2"; for c in 78 79; do
    cp "$KOJI/bin/koji-plan-draft" "$TMP/bin2/"; for f in koji-lead koji-duet-setup koji-duet-verdict; do cp "$KOJI/bin/$f" "$TMP/bin2/"; done
    printf '#!/usr/bin/env bash\nexit %s\n' "$c" > "$TMP/bin2/koji-lead-exec"; chmod +x "$TMP/bin2/koji-lead-exec"
    RC=0; ( export CODEX_THREAD_ID=t1; bash "$TMP/bin2/koji-plan-draft" "$TMP/run" 2 "$KOJI" ) >"$TMP/out" 2>&1 || RC=$?
    assert_exit "$c" "$RC" "exit $c passes through"
  done
  RC=0; "$KOJI/bin/koji-plan-draft" "$TMP/run" 2 >/dev/null 2>&1 || RC=$?; assert_exit 2 "$RC" "missing arg"
  RC=0; "$KOJI/bin/koji-plan-draft" "$TMP/run" x "$KOJI" >/dev/null 2>&1 || RC=$?; assert_exit 2 "$RC" "bad round"
  RC=0; "$KOJI/bin/koji-plan-draft" "$TMP/nope" 2 "$KOJI" >/dev/null 2>&1 || RC=$?; assert_exit 2 "$RC" "bad run dir"
  rm "$TMP/run/topic.txt"
  RC=0; "$KOJI/bin/koji-plan-draft" "$TMP/run" 2 "$KOJI" >/dev/null 2>&1 || RC=$?; assert_exit 2 "$RC" "no topic"
}

_plan_run() {   # _plan_run <round> [limit] — the run dir as `start` leaves it, in that round
  _run_dir; local i=1
  printf 'root=%s\ndocs=%s\n' "$KOJI" "$TMP/docs" > "$TMP/run/scope"
  "$KOJI/bin/koji-loop" start "$TMP/run" plan plan "${2:-5}"
  while [ "$i" -lt "$1" ]; do "$KOJI/bin/koji-loop" next "$TMP/run" plan >/dev/null; i=$((i+1)); done
}
_plan() {   # _plan <VAR=val, or -> <step> [arg…] → OUT, RC
  local v="$1"; shift; RC=0; [ "$v" != - ] || v=T=1
  OUT=$(env "$v" PATH="$TMP/fake:$PATH" "$KOJI/bin/koji-plan" "$1" "$TMP/run" ${2:+"$2"} 2>&1) || RC=$?
}

test_the_draft_step_makes_the_call_itself_under_a_codex_lead() {
  _plan_run 2; _fake '# Plan

Step A. Step B.

VERDICT: AGREE'
  _plan CODEX_THREAD_ID=t1 draft
  assert_exit 0 "$RC" "$OUT"
  assert_file_contains "Step A. Step B." "$TMP/run/round-2-codex.md"
  assert_contains 'prepare "' "$OUT" "it says what comes next"
  # A draft without a vote is asked for once more, and then the round goes on.
  rm "$TMP/run/round-2-codex.md"; _fake 'A plan with no vote.'
  sed -i.bak 's|^cat > .*|cat > /dev/null; echo call >> "'"$TMP"'/calls"|' "$TMP/fake/codex"
  _plan CODEX_THREAD_ID=t1 draft
  assert_exit 0 "$RC" "$OUT"; assert_eq 2 "$(grep -c call "$TMP/calls")"
}

test_the_drafter_prompt_names_every_input_by_path() {
  _plan_run 2; mv "$TMP/run/round-1-codex.md" "$TMP/run/round-1-claude.md"
  printf 'both\n' > "$TMP/run/round-1-backend.txt"; printf 'own view\n' > "$TMP/run/round-1-claude-critique.md"
  _plan - draft
  assert_exit 0 "$RC" "$OUT"
  local ask="$TMP/run/round-2-draft.prompt"
  assert_contains "agent general-purpose, prompt $ask" "$OUT"
  assert_file_contains "Your previous plan: $TMP/run/round-1-claude.md" "$ask"
  assert_file_contains "outside voice or reviewer: $TMP/run/round-1-critique.md" "$ask"
  assert_file_contains "Claude critic: $TMP/run/round-1-claude-critique.md" "$ask"
  assert_file_contains "whole output to $TMP/run/round-2-claude.md" "$ask"
  assert_file_not_contains "Step B is missing." "$ask" "paths, never contents"
  assert_file_not_contains "outside voice 2" "$ask"
  echo 'counted agy' > "$TMP/run/round-1-pair.txt"; _plan - draft
  assert_file_contains "outside voice 2 (agy): $TMP/run/outside2/round-1.md" "$ask"
  rm "$TMP/run/round-1-critique.md"; _plan - draft
  assert_exit 1 "$RC" "a round with no critique has nothing to answer"
}

test_round_4_opens_with_a_step_back() {
  _plan_run 4; echo plan > "$TMP/run/round-3-claude.md"; echo gap > "$TMP/run/round-3-critique.md"; echo codex > "$TMP/run/round-3-backend.txt"
  _plan - draft
  assert_contains "STEP BACK first, a fresh reader: agent koji-reviewer-high, model inherit, prompt $TMP/run/round-4-stepback.prompt" "$OUT"
  assert_not_contains "DRAFTER" "$OUT"
  echo "SIMPLER: one table" > "$TMP/run/round-4-stepback.md"; _plan - draft
  assert_contains "DRAFTER, round 4" "$OUT"
  assert_file_contains "A fresh reader stepped back" "$TMP/run/round-4-draft.prompt"
  assert_file_contains "$TMP/run/round-4-stepback.md" "$TMP/run/round-4-draft.prompt"
  : > "$TMP/run/round-4-stepback.md"; _plan - draft
  assert_contains "step back unavailable" "$OUT"
  assert_file_not_contains "A fresh reader stepped back" "$TMP/run/round-4-draft.prompt"
}

test_advance_enters_a_round_once() {
  _plan_run 1; mv "$TMP/run/round-1-codex.md" "$TMP/run/round-1-claude.md"
  rm "$TMP/run/round-1-critique.md"; _plan - advance
  assert_exit 1 "$RC" "a round that no critic settled does not end"; assert_contains "run check first" "$OUT"
  printf 'x\nVERDICT: DISAGREE: gap\n' > "$TMP/run/round-1-critique.md"
  _plan - advance; assert_exit 0 "$RC" "$OUT"; assert_contains "DRAFTER, round 2" "$OUT"
  _plan - advance; assert_contains "DRAFTER, round 2" "$OUT" "the same call again changes nothing"
  assert_eq 2 "$("$KOJI/bin/koji-loop" get "$TMP/run" plan round)"
}

test_the_checkpoint_and_the_limit() {
  _plan_run 3 4; echo plan > "$TMP/run/round-3-claude.md"; echo gap > "$TMP/run/round-3-critique.md"; echo codex > "$TMP/run/round-3-backend.txt"
  _plan - advance; assert_contains "CHECKPOINT: round 3 ended without a lock" "$OUT"; assert_not_contains "DRAFTER" "$OUT" "the owner decides first"
  _plan - advance; assert_contains "CHECKPOINT: round 3" "$OUT" "asked again, it says the same"
  echo plan > "$TMP/run/round-4-claude.md"; echo gap > "$TMP/run/round-4-critique.md"; echo codex > "$TMP/run/round-4-backend.txt"
  _plan - advance; assert_contains "DEADLOCK (limit): round 4 was the last" "$OUT"; assert_contains "Ask the owner once" "$OUT"
  assert_eq 5 "$("$KOJI/bin/koji-loop" get "$TMP/run" plan round)"
  _plan - advance --more; assert_contains "DRAFTER, round 5" "$OUT" "one more round, past the limit"
  _plan - advance --more; assert_eq 5 "$("$KOJI/bin/koji-loop" get "$TMP/run" plan limit)" "granted once"
}

# 0.16: a missing backend record is lost run state, never an outside-voice round.
test_2c_stops_on_a_missing_backend_record() {
  python3 -I - "$SKILL" "$TMP/2c.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
pos = s.rindex('ROUND_BACKEND=$(cat "$RUN_DIR/round-${ROUND}-backend.txt"')
j = s.rindex("```bash\n", 0, pos) + len("```bash\n"); k = s.index("\n```", pos)
open(sys.argv[2], "w").write(s[j:k].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
  _run_dir; "$KOJI/bin/koji-loop" start "$TMP/run" plan plan 3 >/dev/null
  printf 'Fine.\n\nVERDICT: AGREE\n' > "$TMP/run/round-1-critique.md"
  rm "$TMP/run/round-1-backend.txt"
  RC=0; ( export KOJI RUN_DIR="$TMP/run" CODEX_THREAD_ID=t1; bash "$TMP/2c.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 1 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "backend.txt is missing" "$TMP/out"
}

# 0.16: collection stops on a missing or empty backend record; it never reads it as an ordinary round.
test_collection_stops_on_a_missing_or_empty_backend_record() {
  python3 -I - "$SKILL" "$TMP/coll.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
pos = s.index('outside-voice state: $CRITIQUE_STATE')
j = s.rindex("```bash\n", 0, pos) + len("```bash\n"); k = s.index("\n```", pos)
open(sys.argv[2], "w").write(s[j:k].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
  _run_dir
  local C="$TMP/run/round-1-critique.md" how
  printf '0\n' > "$C.exit"; printf 'Fine.\n\nVERDICT: AGREE\n' > "$C.raw"; : > "$C.err"
  for how in missing empty; do
    if [ "$how" = missing ]; then rm -f "$TMP/run/round-1-backend.txt"; else : > "$TMP/run/round-1-backend.txt"; fi
    RC=0; ( export KOJI RUN_DIR="$TMP/run" ROUND=1; bash "$TMP/coll.sh" ) > "$TMP/out" 2>&1 || RC=$?
    assert_exit 1 "$RC" "$how: $(cat "$TMP/out")"
    assert_file_contains "backend.txt is missing or empty" "$TMP/out" "$how"
  done
}

_start() {   # _start [VAR=val …] -- <args of start> → OUT, RC, R (its run folder)
  local env=(); while [ "$1" != -- ]; do env+=("$1"); shift; done; shift
  mkdir -p "$TMP/t"; RC=0
  OUT=$(cd "$KOJI" && env TMPDIR="$TMP/t" PATH="$TMP/fake:$PATH" ${env[@]+"${env[@]}"} "$KOJI/bin/koji-plan" start "$@" 2>&1) || RC=$?
  R=$(printf '%s\n' "$OUT" | sed -n 's/^RUN_DIR=//p'); [ -z "$R" ] || "$KOJI/bin/koji-keepawake" stop "$R/keepawake" >/dev/null 2>&1
}

test_start_saves_the_setup_unless_it_is_for_this_run_only() {
  _fake x; local cfg="$KOJI/bin/koji-config" saved='codex|max|max|opus|both|none'
  "$cfg" set duet_setup "$saved" >/dev/null
  _start -- 'codex|high|high|inherit|claude|none' topic; assert_exit 1 "$RC" "the lead is Claude"
  assert_eq "$saved" "$("$cfg" get duet_setup)" "a setup that cannot run replaces nothing"
  _start SETUP_RUN_ONLY=1 -- 'codex|high|high|inherit|one|auto' topic; assert_exit 0 "$RC" "$OUT"
  assert_eq "$saved" "$("$cfg" get duet_setup)" "this run only: the saved pick stays"
  assert_eq 'codex|high|high|inherit|one|auto' "$(cat "$R/duet-setup")" "the run has its own"
  _start -- 'codex|high|high|inherit|one|auto' topic
  assert_eq 'codex|high|high|inherit|one|auto' "$("$cfg" get duet_setup)" "an ordinary run saves it"
}

test_start_records_the_run_and_asks_for_the_first_draft() {
  _fake x
  _start ROUNDS=3 SLUG=my-plan -- 'codex|high|high|inherit|one|auto' 'how "we" cache'
  assert_exit 0 "$RC" "$OUT"
  assert_eq 'how "we" cache' "$(cat "$R/topic.txt")"; assert_eq my-plan "$(cat "$R/slug")"; assert_eq "900 20" "$(cat "$R/quota")"
  assert_eq 3 "$("$KOJI/bin/koji-loop" get "$R" plan limit)"
  assert_contains "DRAFTER, round 1: agent general-purpose, prompt $R/round-1-draft.prompt. It writes $R/round-1-claude.md itself." "$OUT"
  assert_file_contains 'TOPIC: how "we" cache' "$R/round-1-draft.prompt"; assert_file_contains "(repo: ${KOJI##*/}; branch: " "$R/round-1-draft.prompt"
  _start CODEX_THREAD_ID=t1 -- 'codex|high|high|inherit|one|auto' topic
  assert_contains "you write the draft yourself" "$OUT" "a Codex lead has no Agent tool"
  _start -- 'codex|high|high|inherit|one|auto'; assert_exit 1 "$RC"; assert_contains "no topic" "$OUT"
}

test_a_seeded_start_goes_straight_to_the_critics() {
  _fake x; printf '# Saved plan\n\nStep one.\n' > "$TMP/saved.md"
  _start SEED_PLAN="$TMP/saved.md" -- 'codex|high|high|inherit|one|auto' ''
  assert_exit 0 "$RC" "$OUT"
  assert_eq "Saved plan" "$(cat "$R/topic.txt")" "the plan's heading is the topic"
  assert_contains "Round 1: the draft is there." "$OUT"; assert_not_contains "DRAFTER" "$OUT"
  _start SEED_PLAN="$TMP/none.md" -- 'codex|high|high|inherit|one|auto' ''
  assert_exit 1 "$RC"; assert_contains "is not a readable plan file" "$OUT"; assert_eq "" "$R" "no run was started"
}

test_the_deadlock_offers_one_more_round_only_at_the_limit() {
  assert_file_contains '← offered only for `limit`: any other route did not advance the round' "$SKILL"
  assert_file_contains 'koji-plan advance "$RUN_DIR" --more' "$SKILL"
}
