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
    '# The plan' '## Steps' '1. do it' '' 'VERDICT: AGREE' > "$r/round-2-draft.md"
  "$KL" split "$r" 2
  assert_not_contains "point 1" "$(cat "$r/round-2-draft.md")" "replies leave the plan"
  assert_contains "# The plan" "$(cat "$r/round-2-draft.md")"
  assert_contains "VERDICT: AGREE" "$(cat "$r/round-2-draft.md")"
  assert_contains "### Round 2" "$(cat "$r/ledger.md")"
  assert_contains "point 2: rejected" "$(cat "$r/ledger.md")"
  "$KL" split "$r" 2
  assert_eq 1 "$(grep -c '### Round 2' "$r/ledger.md")" "a second split adds nothing"
}

test_split_refuses_a_draft_of_headings_and_votes() {
  local r="$TMP/s3" rc=0; mkdir -p "$r"
  printf '## Responses\n\nI agree.\n\n## Verdict\n\n> VERDICT: DISAGREE: add a rollback\n\nVERDICT: AGREE\n' > "$r/round-2-draft.md"; cp "$r/round-2-draft.md" "$r/before"
  "$KL" split "$r" 2 2> "$r/err" || rc=$?; assert_exit 79 "$rc"; assert_file_contains "holds no plan" "$r/err"; cmp -s "$r/before" "$r/round-2-draft.md"; assert_exit 0 $? "nothing is moved"
}

test_split_keeps_a_plan_s_own_responses_section() {
  local r="$TMP/s2"; mkdir -p "$r"
  printf '# API plan\n\n## Responses\n\nThe endpoint returns 200 or 404.\n\n## Steps\n\n1. Add it.\n' > "$r/round-1-draft.md"
  "$KL" split "$r" 1
  assert_contains "returns 200 or 404" "$(cat "$r/round-1-draft.md")" "a section further down is the plan's"
  assert_eq 0 "$([ -f "$r/ledger.md" ] && echo 1 || echo 0)" "no ledger entry"
  printf '## Responses\n\nA saved plan'"'"'s own section.\n\n## Steps\n' > "$r/round-1-draft.md"
  "$KL" split "$r" 1
  assert_contains "own section" "$(cat "$r/round-1-draft.md")" "round 1 answers no critique"
}

test_bad_calls() {
  local r="$TMP/b1" rc; mkdir -p "$r"
  rc=0; "$KL" get "$r" nope round 2>/dev/null || rc=$?; assert_exit 3 "$rc" "no such loop"
  rc=0; "$KL" start "$r" x weird 2>/dev/null || rc=$?; assert_exit 79 "$rc" "unknown kind"
  rc=0; "$KL" start "$r" ../x gate 2>/dev/null || rc=$?; assert_exit 79 "$rc" "a name cannot leave the run dir"
  rc=0; "$KL" get "$TMP/missing" x round 2>/dev/null || rc=$?; assert_exit 79 "$rc" "no run dir"
}

# --- v0.12.2: a drafter's sentence above the section, sizes, the unattended checkpoint, open notes ---

test_split_takes_a_sentence_above_the_section() {
  local r="$TMP/s3"; mkdir -p "$r"
  printf '%s\n' 'I have verified the load-bearing claims.' '' '## Responses' '- point 1: accepted' '' \
    '# The plan' '## Steps' '1. do it' '' 'VERDICT: AGREE' > "$r/round-2-draft.md"
  assert_eq "" "$("$KL" split "$r" 2)" "a clean split says nothing"
  assert_eq "# The plan" "$(head -n1 "$r/round-2-draft.md")" "the plan starts at its title"
  assert_not_contains "load-bearing" "$(cat "$r/round-2-draft.md")" "the sentence leaves the plan too"
  assert_contains "load-bearing" "$(cat "$r/ledger.md")" "and is kept in the ledger"
  assert_contains "point 1: accepted" "$(cat "$r/ledger.md")"
  assert_eq "" "$("$KL" split "$r" 2)" "a second split is silent"
  assert_eq 1 "$(grep -c '### Round 2' "$r/ledger.md")" "and adds nothing"
}

test_split_leaves_a_section_under_another_heading_and_says_so() {
  local r="$TMP/s4" out; mkdir -p "$r"
  printf '# The plan\n\n## Responses\n\n- point 1: accepted\n\n## Steps\n\n1. do it\n\nVERDICT: AGREE\n' > "$r/round-2-draft.md"
  cp "$r/round-2-draft.md" "$r/before"
  out=$("$KL" split "$r" 2); assert_exit 0 $?
  assert_contains "no leading '## Responses' section" "$out" "round 2 with no replies is worth a line"
  cmp -s "$r/before" "$r/round-2-draft.md"; assert_exit 0 $? "the draft is untouched"
  assert_eq 0 "$([ -f "$r/ledger.md" ] && echo 1 || echo 0)" "no ledger entry"
  # Repaired by hand, the same round splits: a failed split leaves no marker.
  printf '## Responses\n\n- point 1: accepted\n\n# The plan\n\n## Steps\n\n1. do it\n\nVERDICT: AGREE\n' > "$r/round-2-draft.md"
  assert_eq "" "$("$KL" split "$r" 2)"
  assert_contains "point 1: accepted" "$(cat "$r/ledger.md")"
}

test_sizes_one_line_with_growth_since_round_one() {
  local r="$TMP/z1"; mkdir -p "$r"
  assert_eq "" "$("$KL" sizes "$r")" "no draft, no line"
  head -c 4096 /dev/zero | tr '\0' 'a' > "$r/round-1-claude.md"
  assert_eq "Plan size: r1 4 KB" "$("$KL" sizes "$r")" "one round has no growth to show"
  head -c 6144 /dev/zero | tr '\0' 'a' > "$r/round-2-claude.md"
  head -c 9216 /dev/zero | tr '\0' 'a' > "$r/round-3-claude.md"
  assert_eq "Plan size: r1 4 KB, r2 6 KB, r3 9 KB (2.3x round 1)" "$("$KL" sizes "$r")"
  : > "$r/round-1-claude.md"
  assert_eq "Plan size: r1 0 KB, r2 6 KB, r3 9 KB" "$("$KL" sizes "$r")" "an empty round 1 gives no ratio, and no crash"
}

test_an_unattended_plan_run_has_no_checkpoint() {
  local r="$TMP/u1" rc err; mkdir -p "$r"; : > "$r/unattended"
  "$KL" start "$r" plan plan
  "$KL" next "$r" plan >/dev/null; "$KL" next "$r" plan >/dev/null; "$KL" next "$r" plan >/dev/null
  rc=0; err=$("$KL" next "$r" plan 2>&1 >/dev/null) || rc=$?
  assert_exit 0 "$rc" "round 4 ended: no question, on to round 5"
  assert_contains "the checkpoint is not asked; round 5 is the last" "$err"
  assert_eq 5 "$("$KL" get "$r" plan round)"
  rc=0; "$KL" next "$r" plan >/dev/null 2>&1 || rc=$?; assert_exit 1 "$rc" "the limit still ends the loop"
}

_notes_run() {   # a run dir with a round-3 draft and an empty body file
  N="$TMP/n$1"; rm -rf "$N"; mkdir -p "$N/outside2"
  printf '# Plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$N/round-3-claude.md"
  printf '\n# Plan\n\nStep one.\n' > "$N/body"
}

test_notes_quote_each_open_critique_whole() {
  _notes_run 1
  printf '%s\n' '## Findings' '' '1. Step 2 has no owner. Fix: name one.' '2. The marker `<!-- gate: mid -->` sits too early.' '' \
    'VERDICT: PARTIAL: name the owner of step 2' > "$N/round-3-critique.md"
  "$KL" notes "$N" 3 "$N/body"; assert_exit 0 $?
  local b; b=$(cat "$N/body")
  assert_contains "- reviewer: name the owner of step 2" "$b" "the one-line note stays"
  assert_contains "### Open critique: reviewer" "$b"
  assert_contains "> 1. Step 2 has no owner. Fix: name one." "$b" "the fix a critique names is kept"
  assert_contains "> ## Findings" "$b" "a critique's heading is inside the quote, not a plan section"
  assert_not_contains "VERDICT" "$b" "no vote in the saved plan"
  assert_not_contains "<!-- gate" "$b" "a cited marker cannot add a gate"
  assert_contains '<\!-- gate: mid -->' "$b"
}

test_notes_skip_a_vote_only_slot_a_copy_and_the_drafter_s_body() {
  _notes_run 2
  printf 'VERDICT: DISAGREE: reviewer returned no VERDICT after retry\n' > "$N/round-3-critique.md"
  printf 'Same text.\n\nVERDICT: PARTIAL: a\n' > "$N/round-3-claude-critique.md"
  printf 'Same text.\n\nVERDICT: DISAGREE: b\n' > "$N/outside2/round-3.md"
  printf '# Plan\n\nStep one.\n\nVERDICT: PARTIAL: my own doubt\n' > "$N/round-3-claude.md"
  "$KL" notes "$N" 3 "$N/body"
  local b; b=$(cat "$N/body")
  assert_contains "- reviewer: reviewer returned no VERDICT after retry" "$b"
  assert_not_contains "### Open critique: reviewer" "$b" "a slot with only a vote has nothing to quote"
  assert_contains "### Open critique: Claude critic" "$b"
  assert_not_contains "### Open critique: second outside critic" "$b" "the same critique is quoted once"
  assert_contains "- second outside critic: b" "$b" "its note line stays"
  assert_contains "- drafter: my own doubt" "$b"
  assert_not_contains "### Open critique: drafter" "$b" "the drafter's body is the plan"
}

test_notes_add_nothing_when_every_voice_agrees() {
  _notes_run 3
  printf 'Fine.\n\nVERDICT: AGREE\n' > "$N/round-3-critique.md"
  cp "$N/body" "$N/before"
  "$KL" notes "$N" 3 "$N/body"; assert_exit 0 $?
  cmp -s "$N/before" "$N/body"; assert_exit 0 $? "no open point, no section"
  local rc=0; "$KL" notes "$N" 3 "$N/no-such-body" 2>/dev/null || rc=$?
  assert_exit 79 "$rc" "a missing body file is a broken call"
}

test_split_refuses_a_draft_with_no_plan() {
  local r="$TMP/s5" rc out; mkdir -p "$r"
  printf '## Responses\n\n- point 1: accepted\n\nVERDICT: AGREE\n' > "$r/round-2-draft.md"
  cp "$r/round-2-draft.md" "$r/before"
  rc=0; out=$("$KL" split "$r" 2 2>&1) || rc=$?
  assert_exit 79 "$rc" "a critic must not get a vote with no plan"
  assert_contains "holds no plan after '## Responses'" "$out"
  cmp -s "$r/before" "$r/round-2-draft.md"; assert_exit 0 $? "the draft is untouched"
  [ ! -e "$r/.split-2" ] && [ ! -e "$r/ledger.md" ]; assert_exit 0 $? "no marker, no ledger: a new draft splits"
}

test_notes_survive_a_stray_byte() {
  _notes_run 4
  printf 'Step 2 has no owner \377.\n\nVERDICT: PARTIAL: owner\n' > "$N/round-3-critique.md"
  "$KL" notes "$N" 3 "$N/body"; assert_exit 0 $? "a bad byte in a critique must not fail the save"
  assert_contains "- reviewer: owner" "$(cat "$N/body")"
}

test_split_leaves_a_draft_whose_section_is_the_plan_s_own() {
  local r="$TMP/s6" out; mkdir -p "$r"
  # A title underlined with === is the first heading: the plan's own `## Responses` stays.
  printf '%s\n' 'API plan' '========' 'The contract.' '' '## Responses' '200 and 404.' '' '## Steps' '1. do it' '' 'VERDICT: AGREE' > "$r/round-3-draft.md"
  cp "$r/round-3-draft.md" "$r/before"
  out=$("$KL" split "$r" 3)
  assert_contains "no leading '## Responses' section" "$out"
  cmp -s "$r/before" "$r/round-3-draft.md"; assert_exit 0 $? "an underlined title is a heading: the draft is untouched"
  # So does a long opening: that is a plan's own text, not a drafter's sentence.
  { local i; for i in 1 2 3 4 5 6 7 8 9 10 11; do echo "Intro line $i."; done
    printf '%s\n' '' '## Responses' '200 and 404.' '' '## Steps' '1. do it' '' 'VERDICT: AGREE'; } > "$r/round-4-draft.md"
  cp "$r/round-4-draft.md" "$r/before"
  out=$("$KL" split "$r" 4)
  assert_contains "no leading '## Responses' section" "$out"
  cmp -s "$r/before" "$r/round-4-draft.md"; assert_exit 0 $? "eleven lines above the section: untouched"
  # After the replies, a plan may open with an underlined title, even one that starts with #.
  printf '%s\n' '## Responses' '- Accepted.' '' '#123 API contract' '====' 'Return 409 on conflict.' '' '## Steps' '1. Deploy.' 'VERDICT: AGREE' > "$r/round-5-draft.md"
  assert_eq "" "$("$KL" split "$r" 5)"
  assert_eq "#123 API contract" "$(head -n1 "$r/round-5-draft.md")" "the title stays with the plan"
  assert_contains "Return 409 on conflict." "$(cat "$r/round-5-draft.md")"
  # A fenced block with a list-item opener under the section does not stop the round.
  printf '%s\n' '## Responses' '- ```sh' '  make check' '  ```' '' '# Rollout' '1. Deploy.' 'VERDICT: AGREE' > "$r/round-6-draft.md"
  assert_eq "" "$("$KL" split "$r" 6)"
  assert_eq "# Rollout" "$(head -n1 "$r/round-6-draft.md")"
}

test_split_refuses_a_draft_that_is_only_headings_and_a_vote() {
  local r="$TMP/s7" rc; mkdir -p "$r"
  printf '%s\n' '## Responses' '- Accepted.' '' '## Verdict' 'VERDICT: AGREE' > "$r/round-2-draft.md"
  cp "$r/round-2-draft.md" "$r/before"
  rc=0; "$KL" split "$r" 2 >/dev/null 2>&1 || rc=$?
  assert_exit 79 "$rc" "a heading is not a plan"
  cmp -s "$r/before" "$r/round-2-draft.md"; assert_exit 0 $? "untouched"
  [ ! -e "$r/.split-2" ]; assert_exit 0 $? "no marker"
}

test_notes_escape_a_gate_marker_in_a_verdict_reason() {
  _notes_run 5
  printf 'Body.\n\nVERDICT: PARTIAL: move <!-- gate: verify --> up\n' > "$N/round-3-critique.md"
  "$KL" notes "$N" 3 "$N/body"
  assert_not_contains "<!-- gate" "$(cat "$N/body")" "a reason line cannot add a gate either"
  assert_contains '- reviewer: move <\!-- gate: verify --> up' "$(cat "$N/body")"
}

# --- the lead's file name (0.16.0) ---------------------------------------------------
test_split_sizes_and_notes_read_the_lead_cli_file() {
  local r="$TMP/lead" lead cli name
  for lead in "CODEX_THREAD_ID=t1:codex:Codex" "ANTIGRAVITY_CONVERSATION_ID=c1:agy:agy"; do
    cli="${lead#*:}"; name="${cli#*:}"; cli="${cli%%:*}"
    rm -rf "$r"; mkdir -p "$r"
    printf '%s\n' '## Responses' '- point 1: accepted' '' '# The plan' '## Steps' '1. do it' '' 'VERDICT: PARTIAL: own doubt' > "$r/round-2-draft.md"
    printf '# First\n\nVERDICT: AGREE\n' > "$r/round-1-$cli.md"
    env "${lead%%:*}" "$KL" split "$r" 2 >/dev/null; cp "$r/round-2-draft.md" "$r/round-2-$cli.md"   # as prepare does
    assert_not_contains "point 1" "$(cat "$r/round-2-$cli.md")" "$cli: the replies leave the draft"
    assert_file_contains "point 1: accepted" "$r/ledger.md" "$cli: they reach the ledger"
    assert_contains "r2" "$(env "${lead%%:*}" "$KL" sizes "$r")" "$cli: sizes reads the lead's files"
    printf 'Own-family note.\n\nVERDICT: PARTIAL: a\n' > "$r/round-2-$cli-critique.md"
    printf 'Slot text.\n\nVERDICT: DISAGREE: b\n' > "$r/round-2-critique.md"
    printf '# Body\n' > "$r/body.md"
    env "${lead%%:*}" "$KL" notes "$r" 2 "$r/body.md"
    assert_file_contains "- reviewer: b" "$r/body.md" "$cli: the slot is the reviewer"
    assert_file_contains "- $name critic: a" "$r/body.md" "$cli: the lead-family critic carries the lead's name"
    assert_file_contains "- drafter: own doubt" "$r/body.md" "$cli: the drafter is the lead's file"
  done
  # An unknown lead stops the three commands: never a default to claude.
  local rc=0; KOJI_LEAD_FAMILY=codex "$KL" sizes "$r" >/dev/null 2>&1 || rc=$?
  assert_exit 79 "$rc" "unknown lead"
}

test_grant_extends_gate_limit_and_records_grants() {
  # P4: blocking-gate attended retry grants +1 attempt cleanly.
  local r="$TMP/gr"; mkdir -p "$r"
  "$KL" start "$r" g1 gate 1
  "$KL" next "$r" g1 >/dev/null
  local rc=0
  "$KL" next "$r" g1 >/dev/null || rc=$?
  assert_exit 1 "$rc" "exhausted at cap 1"
  assert_eq "2" "$("$KL" grant "$r" g1)" "grant raises limit to 2"
  assert_eq "2" "$("$KL" get "$r" g1 limit)" "persisted limit is 2"
  [ -s "$r/loop/g1/grants" ] && _ok || _fail "grant logged"
  assert_eq "2" "$("$KL" next "$r" g1)" "next advances into attempt 2 after grant"
  rc=0; "$KL" next "$r" g1 >/dev/null || rc=$?
  assert_exit 1 "$rc" "exhausted again at cap 2"
}

test_grant_gives_a_plan_loop_one_more_round() {
  # /duet-plan's "One more round": at the limit, next has already advanced the round.
  local r="$TMP/gp" rc=0; mkdir -p "$r"
  "$KL" start "$r" plan plan 3
  "$KL" next "$r" plan >/dev/null; "$KL" next "$r" plan >/dev/null
  "$KL" next "$r" plan >/dev/null || rc=$?
  assert_exit 1 "$rc" "round 3 was the last"
  assert_eq 4 "$("$KL" grant "$r" plan)"
  assert_eq "4 step-back 4" "$("$KL" get "$r" plan round) $("$KL" get "$r" plan mode) $("$KL" get "$r" plan limit)" "the round to run, its mode, the new limit"
  rc=0; "$KL" next "$r" plan >/dev/null || rc=$?
  assert_exit 1 "$rc" "one round, not two"
  rc=0; "$KL" bogus "$r" plan 2> "$TMP/usage" || rc=$?
  assert_file_contains "grant <run-dir> <name>" "$TMP/usage"
}

test_unattended_open_notes_are_dated_before_cleanup() {
  _notes_run erratum
  touch "$N/unattended"
  printf 'Verify the migration.\nVERDICT: PARTIAL: check step 2\n' > "$N/round-3-critique.md"
  "$KL" notes "$N" 3 "$N/body"; assert_exit 0 $?
  assert_file_contains "### Erratum — $(date +%F) (round 3)" "$N/body"
  assert_file_contains "FIX-IN-PLAN, WALK-NOTE or REJECT" "$N/body"
  assert_file_contains "> Verify the migration." "$N/body"
  _notes_run green
  touch "$N/unattended"
  "$KL" notes "$N" 3 "$N/body"; assert_exit 0 $?
  assert_file_not_contains 'Erratum' "$N/body"
}
