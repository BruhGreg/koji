#!/usr/bin/env bash
# tests/cases/duet-plan-round.sh — one round of /duet-plan: koji-plan prepare, call, reply,
# check and retry. koji-outside-exec and koji-lead-exec are fakes that answer from files, so
# every pair of results is played through: who reviewed the round, which critique decides,
# and exactly which call comes next.

R="$TMP/run"
_tree() {   # koji with the two calls replaced; the step scripts find their helpers beside themselves
  [ ! -d "$TMP/k" ] || return 0
  _koji_tree "$TMP/k" koji-outside-exec koji-lead-exec
  cat > "$TMP/k/bin/koji-outside-exec" <<SH
#!/usr/bin/env bash
case " \$* " in *" --replay "*) [ -e "$TMP/replay" ] || exit 80 ;; esac
case "\$4" in */outside2/*) who=second; p=codex ;; *) who=main; p=agy ;; esac
echo "\$who \$*" >> "$TMP/calls"; cat > "$TMP/stdin-\$who"
a=\$(cat "$TMP/answer-\$who" 2>/dev/null || echo AGREE)
case "\$a" in QUOTA|ERROR|TIMEOUT|REFUSED|BROKEN) echo "none - — \$a" > "\$4" ;; *) echo "\$p high — ok" > "\$4" ;; esac
case "\$a" in
  QUOTA) echo "Error: you hit your usage limit" >&2; exit 1 ;; ERROR) echo boom >&2; exit 1 ;;
  TIMEOUT) exit 124 ;; REFUSED) exit 78 ;; BROKEN) exit 79 ;; EMPTY) echo "a critique with no vote" | tee "\$4.1.\$p.out"; echo 0 > "\$4.1.\$p.exit" ;; BLANK) echo ;;
  *) printf '%s view.\n\nVERDICT: %s\n' "\$who" "\$a" ;;
esac
SH
  cat > "$TMP/k/bin/koji-lead-exec" <<SH
#!/usr/bin/env bash
echo "lead \$*" >> "$TMP/calls"; cat > "$TMP/stdin-lead"; [ ! -e "$TMP/while-lead" ] || { mv "$TMP/while-lead" "$TMP/while-lead.sh"; . "$TMP/while-lead.sh"; } > /dev/null 2>&1
a=\$(head -n1 "$TMP/answer-lead"); sed 1d "$TMP/answer-lead" > "$TMP/answer-lead.new"; [ ! -s "$TMP/answer-lead.new" ] || mv "$TMP/answer-lead.new" "$TMP/answer-lead"
case "\$a" in ERROR) echo "no such model" >&2; exit 1 ;; EMPTY) echo "no vote" ;; *) printf 'lead view.\n\nVERDICT: %s\n' "\$a" ;; esac
SH
  mkdir -p "$TMP/sb"; printf '#!/bin/sh\necho "$1 $([ -e "%s" ] && echo promised)" >> "%s/slept"\n[ ! -e "%s/while-asleep" ] || . "%s/while-asleep"\n[ "$(wc -l < "%s/slept")" -lt 3 ] || for w in "%s"/round-*.wake.*; do echo "0 0" > "$w"; done   # the third sleep ends the wait\n' "$R/round-1-critique.md.fresh" "$TMP" "$TMP" "$TMP" "$TMP" "$R" > "$TMP/sb/sleep"
  chmod +x "$TMP/k/bin/koji-outside-exec" "$TMP/k/bin/koji-lead-exec" "$TMP/sb/sleep"
}
_new() {   # _new <strategy> [pair] — round 1 with a draft that agrees
  _tree; rm -rf "$R" "$TMP"/answer-* "$TMP/calls" "$TMP/proj" "$TMP/docs"; mkdir -p "$R" "$TMP/proj"; : > "$TMP/calls"
  ( cd "$TMP/proj" && git init -q ); [ "${2:-}" != pair ] || { mkdir -p "$R/outside2"; echo codex > "$R/outside-pair"; }
  printf '%s|high|high|inherit\n' "$1" > "$R/duet-setup"; echo topic > "$R/topic.txt"; echo "900 20" > "$R/quota"
  printf 'root=%s\ndocs=%s\n' "$TMP/proj" "$TMP/docs" > "$R/scope"
  "$KOJI/bin/koji-loop" start "$R" plan plan; : > "$R/rounds-default"; _draft 1 AGREE
}
_draft() { printf '# Plan\n\nSteps.\n\nVERDICT: %s\n' "$2" > "$R/round-$1-draft.md"; }
_at() {   # _at <round> — the run is in that round, with a draft that agrees
  local i=1; while [ "$i" -lt "$1" ]; do echo codex > "$R/round-$i-backend.txt"; "$KOJI/bin/koji-loop" next "$R" plan > /dev/null 2>&1; i=$((i+1)); done; _draft "$1" AGREE
}
_ans() { echo "$2" > "$TMP/answer-$1"; }
_step() { RC=0; OUT=$(PATH="$TMP/sb:$PATH" "$TMP/k/bin/koji-plan" "$1" "$R" ${2:+"$2"} ${3:+"$3"} 2>&1) || RC=$?; }
_send() { local w; for w in "$@"; do _step call "$w"; done; }
_lead() { printf 'own view.\n\nVERDICT: %s\n' "$2" > "$R/round-$1-lead.out"; _step reply; }   # the Agent's reply, by the lead
_calls() { grep -c "^$1 " "$TMP/calls"; }
_rec() { cat "$R/round-${1:-1}-backend.txt"; }

# --- the outside voice alone ---------------------------------------------------------------

test_an_outside_round_locks_loops_and_waits() {
  _new codex; _step prepare
  assert_exit 0 "$RC" "$OUT"; assert_contains "Round 1 reviewer: codex" "$OUT"
  assert_contains "main: start it now, in the background: \"$TMP/k/bin/koji-plan\" call \"$R\" main" "$OUT"; assert_not_contains " lead" "$OUT"
  _step check; assert_contains "start it now" "$OUT" "nothing was sent yet"; assert_not_contains "verdicts" "$OUT"
  _send main; assert_exit 0 "$RC" "$OUT"; assert_contains "Round 1, main: OK" "$OUT"
  _step check; assert_contains "CONSENSUS REACHED at round 1" "$OUT"; assert_contains 'save "' "$OUT"
  assert_contains "Round 1 verdicts: drafter=AGREE reviewer=AGREE (reviewer: codex)" "$OUT" "a critic that this run does not have casts no vote on the screen"
  _step check; assert_contains "CONSENSUS REACHED at round 1" "$OUT" "asked again: the same answer"; assert_eq 1 "$(_calls main)"
  _new codex; _step prepare; _ans main "DISAGREE: step 2 drops data"; _send main; _step check
  assert_contains "No consensus at round 1." "$OUT"; assert_contains 'advance "' "$OUT"
  _new codex; _draft 1 "PARTIAL: unsure"; _step prepare; _send main; _step check
  assert_contains "No consensus" "$OUT" "the drafter must agree too"
}

test_a_partial_locks_from_round_3() {
  local n
  for n in 2 3 4; do
    _new codex; _at $n; _step prepare; _ans main "PARTIAL: wording"; _send main; _step check
    if [ "$n" = 2 ]; then assert_contains "No consensus at round 2" "$OUT"; else assert_contains "CONSENSUS REACHED at round $n" "$OUT"; fi
  done
}

test_a_reply_without_a_vote_cannot_lock_and_stays_for_the_drafter() {
  _new codex; _step prepare; _ans main EMPTY; _send main; _step check
  assert_contains "it cannot lock this round" "$OUT"; assert_contains "No consensus" "$OUT"
  assert_eq codex "$(_rec)"; assert_file_contains "a critique with no vote" "$R/round-1-critique.md"
}

# --- the substitute, and the one call at the lock gate ----------------------------------------

test_an_outside_error_gets_a_substitute_and_then_exactly_one_gate_call() {
  local how tok
  for how in QUOTA:quota ERROR:error TIMEOUT:error; do
    tok="codex-${how##*:}-substituted"
    _new codex; _step prepare; _ans main "${how%%:*}"; _send main; _step check
    assert_contains "outside voice ${how%%:*} — round 1 reviewed by a fresh-context claude reviewer" "$OUT"
    assert_eq "$tok" "$(_rec)"; assert_contains "lead: agent koji-reviewer-high, model inherit, prompt $R/round-1-lead.prompt" "$OUT"
    [ ! -e "$R/round-1-critique.md" ]; assert_exit 0 $? "no critique decides yet"
    _step check; assert_contains "lead: no reply yet" "$OUT"
    _lead 1 AGREE; _step check
    assert_contains "running the outside-voice lock gate before locking" "$OUT"; assert_eq "$tok+lock-gate" "$(_rec)"
    assert_contains "main: start it now" "$OUT"; [ ! -e "$R/round-1-critique.md" ]; assert_exit 0 $? "only the gate's verdict can fill the slot"
    assert_file_contains "own view." "$R/round-1-claude-critique.md" "the substitute's critique is kept"
    _step check; assert_contains "main: start it now" "$OUT" "the old failure is no result of the gate"; assert_eq 1 "$(_calls main)"
    _ans main AGREE; _send main; _step check
    assert_contains "CONSENSUS REACHED at round 1" "$OUT"; assert_eq 2 "$(_calls main)" "one call for the round, one for the gate"
    assert_file_not_contains "own view." "$TMP/stdin-main" "the gate reads the plan cold"
  done
}

test_a_substitute_that_disagrees_needs_no_gate() {
  _new codex; _step prepare; _ans main ERROR; _send main; _step check; _lead 1 "DISAGREE: no"; _step check
  assert_contains "No consensus" "$OUT"; assert_eq codex-error-substituted "$(_rec)"; assert_eq 1 "$(_calls main)"
}

test_the_strategy_with_a_gate_and_the_one_without() {
  _new claude-then-codex; _step prepare; assert_contains "Round 1 reviewer: claude" "$OUT"; assert_not_contains "main:" "$OUT"
  _lead 1 AGREE; _step check; assert_eq claude+lock-gate "$(_rec)"
  _ans main "DISAGREE: a gap"; _send main; _step check
  assert_contains "No consensus" "$OUT"; assert_eq claude+lock-gate "$(_rec)"; assert_eq 1 "$(_calls main)"
  _new claude; _step prepare; _lead 1 AGREE; _step check
  assert_contains "CONSENSUS REACHED at round 1 (claude-only)" "$OUT"; assert_eq 0 "$(_calls main)"
}

test_the_gate_s_own_failures_never_lock() {
  local how
  for how in ERROR TIMEOUT EMPTY; do
    _new claude-then-codex; _step prepare; _lead 1 AGREE; _step check; _ans main $how; _send main; _step check
    assert_contains "No consensus" "$OUT" "$how"; assert_file_contains "VERDICT: DISAGREE" "$R/round-1-critique.md"
    if [ $how = EMPTY ]; then assert_file_contains "a critique with no vote" "$R/round-1-critique.md"; else assert_file_contains "outside voice $how at the lock gate" "$R/round-1-critique.md"; fi
    assert_eq claude+lock-gate "$(_rec)" "never a substitute"
    _add; _step check; assert_contains "No consensus" "$OUT" "$how"; [ $how != EMPTY ] || assert_file_contains "a critique with no vote" "$R/round-1-critique.md" "also after new words"
  done
}

test_the_gate_waits_for_quota_counts_and_can_be_retried() {
  _new claude-then-codex; echo "0 2" > "$R/quota"; _step prepare; _lead 1 AGREE; _step check; _ans main QUOTA
  _send main; _step check; assert_contains "BACKOFF 1/2" "$OUT"; assert_contains "main: start it now" "$OUT"
  _step check; assert_not_contains BACKOFF "$OUT" "asked again before the retry"; [ ! -e "$R/lock-waits" ]; assert_exit 0 $? "a wait counts when it is over"
  _send main; _step check; assert_contains "BACKOFF 2/2" "$OUT"
  _send main; _step check
  assert_contains "DEADLOCK (gate): outside-voice quota at the lock gate after 2 waits" "$OUT"; [ ! -e "$R/round-1-critique.md" ]; assert_exit 0 $? "no verdict is made up"
  assert_eq 3 "$(_calls main)"
  _step retry; assert_contains "main: start it now" "$OUT"; _step retry; assert_contains "main: start it now" "$OUT"
  _ans main AGREE; _send main; _step check; assert_contains "CONSENSUS REACHED" "$OUT"
  _step retry; assert_exit 1 "$RC" "a gate with its verdict is not open"
  # A verdict that came after the retry is never asked for again.
  _new claude-then-codex; echo "0 0" > "$R/quota"; _step prepare; _lead 1 AGREE; _step check; _ans main QUOTA; _send main; _step check; assert_contains "DEADLOCK (gate)" "$OUT"
  _step retry; _ans main "DISAGREE: late"; _send main; _step retry; assert_not_contains "start it now" "$OUT"; _step check; assert_contains "No consensus" "$OUT"; assert_eq 2 "$(_calls main)"
}

test_the_quota_wait_is_in_the_call_itself() {
  local at; _new claude-then-codex; echo "900 20" > "$R/quota"; _step prepare; _lead 1 AGREE; _step check; _ans main QUOTA; _send main; _step check
  rm -f "$TMP/slept"
  _ans main AGREE; _step call main
  assert_exit 0 "$RC" "$OUT"; at=$(sort -u "$TMP/slept"); assert_eq "60 promised" "$at" "it sleeps with the retry still promised"; assert_eq 3 "$(wc -l < "$TMP/slept" | tr -d ' ')" "until the time is over"
  _step check; assert_contains "CONSENSUS REACHED" "$OUT"
}

# --- both families: every pair of results -----------------------------------------------------

test_both_families_every_pair_of_results() {
  local main lead rec next slot before
  while read -r main lead rec next slot; do
    _new both; _step prepare; assert_contains "main: start" "$OUT"; assert_contains "lead: agent" "$OUT"
    _ans main $main; _send main; _step check; assert_contains "lead: no reply yet" "$OUT" "$main:$lead: one is still out"; assert_eq both "$(_rec)" "a call writes only its own result"
    if [ $lead = none ]; then _step reply --failed TIMEOUT; assert_contains "make the same call once more" "$OUT"; _step check; assert_contains "lead: no reply yet" "$OUT"; _step reply --failed TIMEOUT; else _lead 1 $lead; fi
    _step check
    assert_eq "$rec" "$(_rec)" "$main:$lead"; assert_contains "$next" "$OUT" "$main:$lead"
    case "$slot" in none) [ ! -e "$R/round-1-critique.md" ]; assert_exit 0 $? "$main:$lead: empty slot" ;; *) assert_file_contains "$slot" "$R/round-1-critique.md" "$main:$lead" ;; esac
    assert_eq 1 "$(_calls main)" "$main:$lead"
    before="$OUT"; _step check   # once more changes nothing
    assert_eq "$rec" "$(_rec)" "$main:$lead, again"; case "$next" in lock) assert_contains "main: start it now" "$OUT" ;; *) assert_contains "$next" "$OUT" "$main:$lead, again" ;; esac
    [ "$next" = lock ] || continue
    # The lock gate, to its end: quota waits, and then its verdict decides.
    echo "0 5" > "$R/quota"; _ans main QUOTA; _send main; _step check; assert_contains "BACKOFF 1/5" "$OUT" "$main:$lead"
    _ans main "$( [ "$main" = ERROR ] && echo "DISAGREE: a gap" || echo AGREE)"; _send main; _step check
    if [ "$main" = ERROR ]; then assert_contains "No consensus" "$OUT"; else assert_contains "CONSENSUS REACHED at round 1" "$OUT"; fi
    assert_eq "$rec" "$(_rec)"; assert_file_contains "own view." "$R/round-1-claude-critique.md"
  done <<'T'
AGREE AGREE both CONSENSUS main
AGREE DISAGREE both No main
DISAGREE AGREE both No main
AGREE none both:claude-unavailable CONSENSUS main
DISAGREE none both:claude-unavailable No main
QUOTA AGREE both:codex-unavailable+lock-gate lock none
ERROR AGREE both:codex-unavailable+lock-gate lock none
EMPTY AGREE both:codex-unavailable+lock-gate lock none
TIMEOUT DISAGREE both:codex-unavailable No own
QUOTA none both:unavailable DEADLOCK DISAGREE
ERROR none both:unavailable DEADLOCK DISAGREE
T
}

test_a_check_that_stopped_after_the_record_is_finished_by_the_next() {
  _new both; _step prepare; _ans main QUOTA; _send main; _lead 1 "DISAGREE: x"
  echo both:codex-unavailable > "$R/round-1-backend.txt"   # written, and the slot not yet
  _step check; assert_contains "No consensus" "$OUT"; assert_file_contains "own view." "$R/round-1-critique.md"
  # The gate was armed and the slot emptied, and the record not yet changed: it is armed once more, not sent twice.
  _new claude-then-codex; _step prepare; _lead 1 AGREE; _step check
  local pair; for pair in one pair; do
    _new claude-then-codex $pair; _step prepare; _lead 1 AGREE; _step check
    echo claude > "$R/round-1-backend.txt"; : > "$R/round-1-gate"
    if [ $pair = one ]; then _step check; else _step prepare; fi   # either step ends the change
    assert_eq claude+lock-gate "$(_rec)" "$pair"; assert_contains "main: start it now" "$OUT"
    _send main; [ $pair = one ] || _send second; assert_eq 1 "$(_calls main)"; _step check; assert_contains "CONSENSUS" "$OUT" "$pair"
  done
  # A quota wait was counted and dated, and the call not armed yet: it still waits.
  _new claude-then-codex; _step prepare; _lead 1 AGREE; _step check; _ans main QUOTA; _send main; _step check
  rm "$R/round-1-critique.md.fresh"; : > "$TMP/slept"; _step check; assert_contains "main: start it now" "$OUT"
  _ans main AGREE; _send main; [ -s "$TMP/slept" ]; assert_exit 0 $? "not at once"; assert_eq 1 "$(cat "$R/lock-waits")"
}

test_the_critics_and_the_plan_have_one_draft() {
  _new codex; _step prepare; printf '# Another plan\n\nVERDICT: AGREE\n' > "$R/round-1-draft.md"; _send main; assert_file_contains "Steps." "$TMP/stdin-main"; assert_file_not_contains "Another plan" "$TMP/stdin-main"
  _step prepare; _step check; assert_contains CONSENSUS "$OUT"; assert_contains "round-1-draft.md changed after the review began" "$OUT"
  # A later round that no critic has read is not the plan that was decided on.
  printf '# Another plan\n\nVERDICT: AGREE\n' > "$R/round-2-draft.md"; _step save; assert_exit 0 "$RC" "$OUT"
  assert_file_contains "Steps." "$TMP/docs/plans/topic.md" "the plan that was reviewed is the one that is saved"
}

test_a_plan_is_saved_only_on_a_decision() {
  _new codex; _step prepare; _step save; assert_exit 1 "$RC"; assert_contains "no decision to save on" "$OUT"
  _ans main "DISAGREE: x"; _send main; _step check; _step save; assert_exit 1 "$RC" "no consensus is no decision either"
  _new codex; _step prepare; _send main; _step check; _step save; assert_exit 0 "$RC" "$OUT"; assert_contains "SAVED:" "$OUT"
  assert_contains "First what the owner asked for after the lock" "$OUT" "the run folder is still needed"
}

test_a_blank_outside_reply_still_leads_to_the_next_round() {
  _new codex; _step prepare; echo BLANK > "$TMP/answer-main"; _send main; _step check
  assert_contains "No consensus" "$OUT"; assert_file_contains "reply was empty" "$R/round-1-critique.md"; _step advance; assert_exit 0 "$RC" "$OUT"; assert_contains "Round 2" "$OUT"
  _step advance; assert_exit 0 "$RC" "again: the same round"; assert_contains "Round 2" "$OUT"; assert_eq 2 "$("$KOJI/bin/koji-loop" get "$R" plan round)"; assert_not_contains "No such file" "$OUT"
}

test_an_advance_that_stopped_after_the_count_says_the_same_again() {
  local n want; for n in 5 6; do
    _new codex; _at 4; "$KOJI/bin/koji-loop" next "$R" plan > /dev/null 2>&1; [ $n = 5 ] || "$KOJI/bin/koji-loop" next "$R" plan > /dev/null 2>&1
    want="CHECKPOINT"; [ $n = 5 ] || want="DEADLOCK (limit)"
    _step advance; assert_contains "$want" "$OUT"; assert_eq $n "$("$KOJI/bin/koji-loop" get "$R" plan round)"
  done
  assert_contains 'advance "'"$R"'" --more' "$OUT" "the command of the option"
}

test_only_a_critic_that_the_round_asks_is_called() {
  _new claude; _step prepare; _send main; assert_exit 79 "$RC"; assert_contains "asks no critic 'main'" "$OUT"; assert_eq 0 "$(_calls main)"
  _new codex; _step prepare; _send second; assert_exit 79 "$RC"; _send lead; assert_exit 79 "$RC"
}

# --- the lead critic ----------------------------------------------------------------------------

test_a_lead_reply_without_a_vote_is_asked_for_once() {
  _new claude; _step prepare; echo "just text" > "$R/round-1-lead.out"; _step reply
  assert_contains "make the same call once more" "$OUT"; _step check; assert_contains "no reply yet" "$OUT"
  _step reply; assert_exit 1 "$RC" "the same reply is not counted twice"; assert_contains "no new reply" "$OUT"
  echo "text again" > "$R/round-1-lead.out"; _step reply; assert_contains "lead: unavailable" "$OUT"
  _step check; assert_contains "DEADLOCK (reviewer)" "$OUT"; assert_file_contains "reviewer returned no VERDICT after retry" "$R/round-1-critique.md"
  _new claude; _step prepare; _step reply; assert_exit 1 "$RC" "no file at all is no reply"
  _lead 1 AGREE; assert_contains "lead: OK" "$OUT"
}

test_the_words_of_a_critic_without_a_vote_are_kept_under_its_own_name() {
  local plan; _new codex pair; _step prepare; _ans second EMPTY; _send main second; _step check; _step check; assert_contains "CONSENSUS REACHED" "$OUT"
  assert_eq AGREE "$("$KOJI/bin/koji-duet-verdict" "$R/round-1-critique.md")" "the words decide nothing"
  assert_eq 1 "$(grep -c '^> a critique with no vote$' "$R/round-1-critique.md")" "once, also when the check runs again"
  _step save; assert_exit 0 "$RC" "$OUT"; plan=$(cat "$R/saved")
  assert_file_contains "- outside voice codex: gave no verdict, see below" "$plan"; assert_file_contains "### Open critique: outside voice codex" "$plan"; assert_file_contains "> a critique with no vote" "$plan"
  _new claude; _step prepare; echo "step 2 drops a table" > "$R/round-1-lead.out"; _step reply; echo "and step 3 too" > "$R/round-1-lead.out"; _step reply; _step check
  assert_eq DISAGREE "$("$KOJI/bin/koji-duet-verdict" "$R/round-1-critique.md")"
  assert_file_contains "> step 2 drops a table" "$R/round-1-critique.md"; assert_file_contains "> and step 3 too" "$R/round-1-critique.md"
  _new claude; _step prepare; echo "step 2 drops a table" > "$R/round-1-lead.out"; _step reply; _lead 1 AGREE; _step check
  assert_file_not_contains "drops a table" "$R/round-1-critique.md" "the second try voted"
  _new codex pair; _step prepare; _send main second; echo "Error [429]: usage limit reached. Try again at 5pm." > "$R/outside2/round-1.md.provider.9.agy.out"; echo 0 > "$R/outside2/round-1.md.provider.9.agy.exit"; _step check
  assert_file_not_contains 429 "$R/round-1-critique.md" "a refusal is no critique"
  _new codex; _step prepare; _ans main EMPTY; _send main; _step check; assert_eq 1 "$(grep -c 'a critique with no vote' "$R/round-1-critique.md")" "the critique that stands there already is not repeated"
}

test_a_quoted_vote_is_no_vote_of_the_lead_critic() {
  _new claude; _step prepare; printf 'The draft ends with:\n\n> VERDICT: AGREE\n\nBut step 2 deletes the table first.\n' > "$R/round-1-lead.out"; _step reply
  assert_contains "make the same call once more" "$OUT"; [ ! -e "$R/round-1-lead.md" ]; assert_exit 0 $?
  _new claude; _step prepare; printf 'We cannot approve. The draft incorrectly says:\n\n> VERDICT: AGREE\n' > "$R/round-1-lead.out"; _step reply; assert_contains "make the same call once more" "$OUT" "a quote at the end"
  _new claude; _step prepare; printf 'The draft says:\nVERDICT: AGREE\n\n> VERDICT: DISAGREE: step 2\n' > "$R/round-1-lead.out"; _step reply; assert_contains "make the same call once more" "$OUT" "nobody can tell which one is its own"
  printf 'It says `VERDICT: AGREE`.\n\n```\nVERDICT: DISAGREE: step 2\n```\n\n' > "$R/round-1-lead.out"; _step reply; assert_contains "lead: OK" "$OUT"
  _step check; assert_contains "No consensus" "$OUT"
  _new both; _step prepare; _send main; printf 'VERDICT: DISAGREE: step 2\n\n> VERDICT: AGREE\n' > "$R/round-1-lead.out"; _step reply; assert_contains "lead: OK" "$OUT" "a quote below the vote"
  _step check; assert_contains "No consensus" "$OUT"
  _new claude; _step prepare; printf '````md\nThe step:\n\n```sql\nDROP TABLE x;\n```\n\nVERDICT: DISAGREE: step 2\n````\n' > "$R/round-1-lead.out"; _step reply; assert_contains "lead: OK" "$OUT" "the whole reply in a fence of four"
}

test_a_lost_setup_ends_a_round_that_disagrees_too() {
  _new codex; _step prepare; _ans main "DISAGREE: x"; _send main; echo badsetup > "$R/duet-setup"; _step check; assert_exit 1 "$RC"; assert_not_contains "No consensus" "$OUT"
}

test_a_tree_that_changed_under_a_lead_critic_is_noted_for_the_plan() {
  _new claude; _step prepare; _lead 1 AGREE; assert_not_contains "working tree changed" "$OUT"; [ ! -e "$R/tree-changed" ]; assert_exit 0 $?
  _new claude; _step prepare; echo x > "$TMP/proj/new"; _lead 1 AGREE
  assert_contains "working tree changed while a read-only reviewer was in flight" "$OUT"; [ -e "$R/tree-changed" ]; assert_exit 0 $?
  # Cut off between the note and the result: a check cannot lock without the note.
  _new claude; _step prepare; echo y > "$TMP/proj/new2"; mkdir -p "$R/round-1-lead.md.tmp/round-1-lead.out"; _lead 1 AGREE
  [ -e "$R/tree-changed" ] && [ ! -e "$R/round-1-lead.md" ]; assert_exit 0 $?
}

test_a_codex_lead_and_the_agy_critic_run_as_a_call() {
  _new claude; export CODEX_THREAD_ID=t1
  _step prepare; assert_contains "call \"$R\" lead" "$OUT"
  printf 'EMPTY\nAGREE\n' > "$TMP/answer-lead"; _step call lead
  assert_exit 0 "$RC" "$OUT"; assert_eq 2 "$(_calls lead)" "a reply with no vote is asked for once more"; assert_file_contains "missing the VERDICT line" "$TMP/stdin-lead"
  _step check; assert_contains "CONSENSUS REACHED at round 1 (claude-only)" "$OUT"
  _step reply; assert_exit 79 "$RC" "its call publishes it"
  _new claude; _step prepare; echo ERROR > "$TMP/answer-lead"; _step call lead
  assert_contains "unavailable: exit 1" "$OUT"; assert_file_not_contains "missing the VERDICT" "$TMP/stdin-lead" "a failed call gets the same prompt again"; _step check; assert_contains "DEADLOCK (reviewer)" "$OUT"
  : > "$TMP/calls"; _new claude; _step prepare; printf 'ERROR\nAGREE\n' > "$TMP/answer-lead"; _step call lead; assert_contains "lead: OK" "$OUT"; assert_eq 2 "$(_calls lead)" "one failure is tried again"
  # Cut off after its reply: the reply is used, and not paid for twice.
  : > "$TMP/calls"; _new claude; _step prepare; printf 'own view.\n\nVERDICT: AGREE\n' > "$R/round-1-lead.out"; echo 0 > "$R/round-1-lead.out.exit"
  _step call lead; assert_contains "lead: OK" "$OUT"; assert_eq 0 "$(_calls lead)"
  # The critic of the setup failed: the lead's own reviewer takes the round, here in the same call.
  _new claude; echo 'claude|high|high|inherit|one|auto|critic=agy:gpt-6-neon:max' > "$R/duet-setup"
  _step prepare; printf 'EMPTY\nERROR\nAGREE\n' > "$TMP/answer-lead"; _step call lead; assert_contains "the lead's own reviewer" "$OUT"; assert_contains "lead: OK" "$OUT"
  assert_eq 2 "$(grep '^lead ' "$TMP/calls" | grep -c -- --setup)" "the last call names no setup"
  assert_file_not_contains "missing the VERDICT" "$TMP/stdin-lead" "the reminder was for the other reviewer"
  # Cut off while it hands the round over: agy's failure is not one of the two tries of the other reviewer.
  _new claude; echo 'claude|high|high|inherit|one|auto|critic=agy:gpt-6-neon:max' > "$R/duet-setup"; _step prepare
  printf '#!/bin/sh\ncase "$*" in *lead.agent|*lead.retried) kill -9 $PPID; exit 1 ;; esac\nexec /bin/mv "$@"\n' > "$TMP/sb/mv"; chmod +x "$TMP/sb/mv"
  printf 'EMPTY\nERROR\nERROR\nAGREE\n' > "$TMP/answer-lead"; _step call lead; rm "$TMP/sb/mv"; assert_ne 0 "$RC" "it was cut off"
  _step prepare; _step call lead; assert_contains "lead: OK" "$OUT" "the second try of the other reviewer"
  # A call that never began because the setup could not be read: prepare lets it start anew.
  _new claude; _step prepare; cp "$R/duet-setup" "$TMP/setup"; : > "$R/duet-setup"; echo AGREE > "$TMP/answer-lead"
  : > "$TMP/calls"; _step call lead; assert_exit 79 "$RC"; cp "$TMP/setup" "$R/duet-setup"; _step call lead; assert_exit 79 "$RC"; assert_eq 0 "$(_calls lead)" "no call before prepare says so"
  _step prepare; _step call lead; assert_contains "lead: OK" "$OUT"
  _new claude; _step prepare; echo 78 > "$R/round-1-lead.out.exit"; _step call lead; assert_exit 78 "$RC"; assert_eq 0 "$(_calls lead)" "a refused call is not sent again"
  unset CODEX_THREAD_ID
  # Under Claude Code a critic that fails gives the round to the lead's own reviewer.
  _new claude; echo 'claude|high|high|inherit|one|auto|critic=agy:claude-opus-4-8:max' > "$R/duet-setup"
  _step prepare; assert_contains "call \"$R\" lead" "$OUT"; _step reply; assert_exit 79 "$RC"
  echo ERROR > "$TMP/answer-lead"; _step call lead; assert_contains "no such model" "$OUT"; assert_contains "lead: agent koji-reviewer-high" "$OUT"
  _step check; assert_contains "no reply yet" "$OUT"; _lead 1 AGREE; _step check; assert_contains "CONSENSUS" "$OUT"
}

# --- refused and broken calls, a missing draft --------------------------------------------------

test_a_refused_or_broken_call_stops_and_can_start_anew() {
  local how code
  for how in REFUSED:78 BROKEN:79; do
    code=${how##*:}; _new codex; _step prepare; _ans main ${how%%:*}; _send main; assert_exit $code "$RC"
    _step check; assert_exit $code "$RC" "$OUT"; assert_eq codex "$(_rec)" "no substitute"; assert_contains "do not substitute" "$OUT"
    _step prepare; assert_exit 0 "$RC"; assert_contains "an earlier try ended with exit $code" "$OUT"; assert_contains "main: start it now" "$OUT"; _ans main AGREE; _send main; _step check; assert_contains CONSENSUS "$OUT"
  done
}

test_no_critic_sees_a_missing_draft_and_none_runs_before_prepare() {
  _new codex; _step call main; assert_exit 79 "$RC"; assert_contains "run prepare first" "$OUT"; _step check; assert_exit 1 "$RC"
  printf '\n  \n' > "$R/round-1-draft.md"; _step prepare
  assert_exit 1 "$RC"; assert_contains "plan draft missing or empty" "$OUT"; [ ! -e "$R/round-1-backend.txt" ]; assert_exit 0 $? "nothing was recorded"
  assert_contains "make its call once more" "$OUT"; _step prepare; assert_exit 1 "$RC"; assert_contains "asked twice" "$OUT" "a drafter that writes nothing ends the run"; assert_not_contains "once more" "$OUT"; [ -e "$R/keep" ]; assert_exit 0 $? "finish keeps the earlier drafts"
  echo "# A plan with no vote" > "$R/round-1-draft.md"; _step prepare; assert_exit 1 "$RC" "a missing vote is another question"; assert_contains "no VERDICT line" "$OUT"
  _draft 1 AGREE; _step prepare; rm "$R/round-1-draft.md"; _send main; assert_exit 0 "$RC" "the reviewed draft is still there"; assert_file_contains "Steps." "$TMP/stdin-main"
  _new codex; echo "# A plan with no vote" > "$R/round-1-draft.md"
  _step prepare; assert_exit 1 "$RC"; assert_contains "no VERDICT line" "$OUT"
  _step prepare; assert_exit 0 "$RC" "asked once"; assert_contains "this round cannot lock" "$OUT"; _send main; _step check; assert_contains "No consensus" "$OUT"
  # The draft that was made again has its own answers: they go to the ledger, not into the plan.
  _new codex; _at 2; printf '## Responses\n\nfirst answer\n\n# Plan\n\nSteps.\n' > "$R/round-2-draft.md"; _step prepare; assert_exit 1 "$RC"
  printf '## Responses\n\nsecond answer\n\n# Plan\n\nSteps.\n\nVERDICT: AGREE\n' > "$R/round-2-draft.md"; _step prepare; assert_exit 0 "$RC" "$OUT"
  assert_file_contains "second answer" "$R/ledger.md"; assert_file_not_contains "second answer" "$R/round-2-claude.md"; assert_file_not_contains "first answer" "$R/ledger.md"
}

test_a_critic_that_the_round_does_not_ask_is_never_called_or_published() {
  local b
  _new codex; _step prepare; printf 'x\n\nVERDICT: AGREE\n' > "$R/round-1-lead.out"; _step reply; assert_exit 79 "$RC" "$OUT"; [ ! -e "$R/round-1-lead.md" ] && [ ! -e "$R/tree-changed" ]; assert_exit 0 $?
  for b in both:claude-unavailable both:unavailable; do _new both; _step prepare; echo $b > "$R/round-1-backend.txt"; _step call lead; assert_exit 79 "$RC" "$b"; done
  _new codex pair; _step prepare; echo "skipped — codex timed out earlier in this run" > "$R/round-1-pair.txt"; _step call second; assert_exit 79 "$RC"; assert_eq 0 "$(_calls second)"
}

# --- pair mode ------------------------------------------------------------------------------------

test_the_second_outside_critic_joins_the_round() {
  local a b next
  while read -r a b next; do
    _new codex pair; _step prepare; assert_contains "main: start" "$OUT"; assert_contains "second: start" "$OUT"
    _ans main $a; _ans second $b; _send main; _step check; assert_contains "second: start" "$OUT" "$a:$b: one is still out"
    _send second; _step check; assert_contains "$next" "$OUT" "$a:$b"; assert_eq 1 "$(_calls second)"
    case "$a:$b" in QUOTA:*) assert_not_contains "verdicts" "$OUT" ;; *:AGREE|*:DISAGREE) assert_contains "second-outside=$b" "$OUT" ;; *) assert_not_contains "second-outside=" "$OUT" ;; esac
  done <<'T'
AGREE AGREE CONSENSUS
AGREE DISAGREE No
AGREE QUOTA CONSENSUS
AGREE EMPTY CONSENSUS
DISAGREE AGREE No
QUOTA AGREE reviewed
T
  assert_file_contains "--only codex" "$TMP/calls" "the second critic is pinned"
}

test_a_pair_at_the_gate_and_its_quota() {
  # The second critic blocks: the gate does not wait out the main slot's quota.
  _new claude-then-codex pair; _step prepare; assert_not_contains "second" "$OUT" "a round of the lead's family starts no outside voice"
  _lead 1 AGREE; _step check; assert_contains "second: start" "$OUT"
  _ans main QUOTA; _ans second "DISAGREE: y"; _send main second; _step check
  assert_not_contains BACKOFF "$OUT"; assert_contains "No consensus" "$OUT"; assert_file_contains "not waiting out the main slot's quota" "$R/round-1-critique.md"
  # It agrees: only the main slot is asked again, and the second critique is kept.
  _new claude-then-codex pair; echo "0 5" > "$R/quota"; _step prepare; _lead 1 AGREE; _step check; _ans main QUOTA; _send main second; _step check
  assert_contains "BACKOFF 1/5" "$OUT"; assert_contains "main: start it now" "$OUT"; assert_not_contains "second: start" "$OUT"
  _ans main AGREE; _send main; _step check; assert_contains "CONSENSUS" "$OUT"; assert_eq "2 1" "$(_calls main) $(_calls second)"
  # It gave no vote, and the quota ends the run: its words are in the plan, and no verdict of the gate is claimed.
  _new claude-then-codex pair; echo "0 0" > "$R/quota"; : > "$R/unattended"; _step prepare; _lead 1 AGREE; _step check; _ans main QUOTA; _ans second EMPTY; _send main second; _step check; assert_contains "DEADLOCK (gate)" "$OUT"
  _step save; assert_exit 0 "$RC" "$OUT"; OUT=$(cat "$TMP"/docs/plans/*.md); assert_contains "### Open critique: outside voice codex" "$OUT"; assert_contains "> a critique with no vote" "$OUT"; assert_contains "no outside verdict at the lock gate" "$OUT"; assert_not_contains "usage limit" "$OUT"
  # It failed: it goes again with the retry, and an old exit code of either is no result.
  _new claude-then-codex pair; echo "0 5" > "$R/quota"; _step prepare; _lead 1 AGREE; _step check; _ans main QUOTA; _ans second ERROR; _send main second; _step check
  assert_contains "main: start it now" "$OUT"; assert_contains "second: start it now" "$OUT"
  _step check; assert_contains "main: start it now" "$OUT"; assert_contains "second: start it now" "$OUT"
}

# --- 0.22.2: the owner adds to the topic, or goes away, during the run -----------------------------

_add() { printf '%s\n' "${1-also export CSV}" > "$TMP/words"; _step topic --add "$TMP/words"; }
_loop() { "$KOJI/bin/koji-loop" get "$R" plan "$1"; }

test_words_that_every_critic_reads_change_nothing_else() {
  _new codex; _add; assert_exit 0 "$RC" "$OUT"; assert_contains 'prepare "' "$OUT" "the draft is there, no critic was asked"
  _step prepare; _add "and import it"; assert_contains 'check "' "$OUT"; assert_not_contains "cannot lock" "$OUT" "its prompt is not written yet"
  _send main; assert_file_contains "also export CSV" "$TMP/stdin-main"; assert_file_contains "and import it" "$TMP/stdin-main"
  _step check; assert_contains "CONSENSUS REACHED at round 1" "$OUT"
  _step save; assert_exit 0 "$RC" "$OUT"; assert_contains "SAVED: $TMP/docs/plans/topic.md" "$OUT" "the first topic names the file"
  assert_file_not_contains "Open notes" "$TMP/docs/plans/topic.md"
  _add late; assert_exit 1 "$RC"; assert_contains "saved already: $TMP/docs/plans/topic.md" "$OUT"
}

test_a_round_whose_critic_was_asked_before_never_locks() {
  local how
  for how in answered consensus; do
    _new codex; _step prepare; _send main; [ $how = answered ] || { _step check; assert_contains CONSENSUS "$OUT"; }
    _add; assert_exit 0 "$RC" "$OUT"; assert_contains "cannot lock" "$OUT" "$how"; assert_contains 'check "' "$OUT"
    _step save; assert_exit 1 "$RC" "$how: that consensus is taken back"
    _step check; assert_contains "No consensus at round 1" "$OUT" "$how"; assert_contains "added to the topic" "$OUT"; assert_eq 1 "$(_calls main)" "$how: nothing is paid twice"
    _step advance; assert_contains "DRAFTER, round 2" "$OUT" "$how"; assert_file_contains "also export CSV" "$R/round-2-draft.prompt"
    _draft 2 AGREE; _step prepare; _send main; _step check; assert_contains "CONSENSUS REACHED at round 2" "$OUT" "$how"
  done
  # Both critics count, and no lock gate is paid for a round that cannot lock.
  _new both; _step prepare; _add; _lead 1 AGREE; _send main; _step check; assert_contains "No consensus" "$OUT" "the lead critic's prompt is older"
  _new claude-then-codex; _step prepare; _add; _lead 1 AGREE; _step check; assert_contains "No consensus" "$OUT"; assert_eq 0 "$(_calls main)"
  # Under a pair the second outside critic counts too.
  _new codex pair; _step prepare; _send main second; _add; _step check; assert_contains "No consensus" "$OUT"
}

test_words_at_the_lock_gate_or_with_no_reviewer_go_to_the_next_round() {
  _new claude-then-codex; echo "0 0" > "$R/quota"; _step prepare; _lead 1 AGREE; _step check; _ans main QUOTA; _send main; _step check; assert_contains "DEADLOCK (gate)" "$OUT"
  _add; assert_contains 'check "' "$OUT"; _step check; assert_contains "No consensus" "$OUT" "no quota wait for a round that cannot lock"
  _step advance; assert_contains "DRAFTER, round 2" "$OUT"
  _new claude; _step prepare; _step reply --failed x; _step reply --failed x; _step check; assert_contains "DEADLOCK (reviewer)" "$OUT"
  _add; _step check; assert_exit 0 "$RC" "$OUT"; assert_contains "No consensus" "$OUT"; _step advance; assert_contains "DRAFTER, round 2" "$OUT"
}

test_no_lock_gate_is_paid_or_waited_for_after_new_words() {
  _new claude-then-codex; _step prepare; _lead 1 "PARTIAL: name the owner"; _step check; assert_contains "No consensus" "$OUT"
  _new claude-then-codex; _at 3; _step prepare; _lead 3 "PARTIAL: name the owner"; _step check; assert_contains "lock gate" "$OUT"
  _add; _step check; assert_contains "No consensus at round 3" "$OUT" "the gate was not asked yet"; _step check; assert_contains "No consensus at round 3" "$OUT" "again: the same"; _send main; assert_eq 0 "$(_calls main)" "$OUT"
  "$KOJI/bin/koji-loop" grant "$R" plan > /dev/null; _step advance; : > "$R/round-4-stepback.md"; _step draft; assert_file_contains "$R/round-3-claude-critique.md" "$R/round-4-draft.prompt" "the drafter reads the notes of the lead critic too"
  assert_file_contains "name the owner" "$R/round-4-stepback.prompt"
  # A call that waits out the quota finds the new words when it wakes up.
  _new claude-then-codex; _step prepare; _lead 1 AGREE; _step check; _ans main QUOTA; _send main; _step check; assert_contains "BACKOFF 1/20" "$OUT"
  _add; rm "$TMP/answer-main"; _send main; assert_exit 0 "$RC"; assert_contains "no call was made" "$OUT"; assert_eq 1 "$(_calls main)"
  # They come while it sleeps: it stops at once, and that wait does not count.
  _new claude-then-codex; _step prepare; _lead 1 AGREE; _step check; _ans main QUOTA; _send main; _step check; rm -f "$TMP/slept"
  printf 'also export CSV\n' > "$TMP/words"; echo "[ -e '$TMP/added' ] || { : > '$TMP/added'; '$TMP/k/bin/koji-plan' topic '$R' --add '$TMP/words' > /dev/null; }" > "$TMP/while-asleep"
  _send main; rm "$TMP/while-asleep"; assert_contains "no call was made" "$OUT"; assert_eq "1 1" "$(_calls main) $(wc -l < "$TMP/slept" | tr -d ' ')"; [ ! -e "$R/lock-waits" ]; assert_exit 0 $?
  _step check; assert_contains "No consensus" "$OUT"; _step advance; assert_contains "DRAFTER, round 2" "$OUT"
}

test_a_reply_that_was_cut_off_is_kept_when_words_end_the_lock_gate() {
  _new claude-then-codex; _step prepare; _lead 1 AGREE; _step check; _ans main "PARTIAL: name the table"; _send main
  rm "$R/round-1-critique.md.exit"; echo '{}' > "$R/round-1-critique.md.provider.dispatch.json"; : > "$TMP/replay"
  _add; _send main; assert_contains "no call was made" "$OUT"; _step check; rm "$TMP/replay"; assert_contains "No consensus" "$OUT"; assert_file_contains "name the table" "$R/round-1-critique.md"
}

test_a_second_critique_is_kept_when_words_end_the_lock_gate() {
  _new claude-then-codex pair; echo "0 5" > "$R/quota"; _step prepare; _lead 1 AGREE; _step check; _ans main QUOTA; _ans second ERROR; _send main second; _step check; assert_contains "second: start it now" "$OUT"
  _ans second "PARTIAL: name the table"; _send second; _add; _step check; assert_contains "No consensus" "$OUT"; assert_contains "second-outside=PARTIAL" "$OUT"
  assert_file_contains "name the table" "$R/outside2/round-1.md"; assert_file_contains "the owner added to the topic" "$R/round-1-critique.md"; assert_eq 1 "$(_calls main)"
  _step advance; assert_file_contains "outside2/round-1.md" "$R/round-2-draft.prompt" "the drafter reads it"
}

test_words_before_the_lock_gate_s_calls_start_end_both() {
  local sent
  for sent in none main; do
    _new claude-then-codex pair; _step prepare; _lead 1 AGREE; _step check; assert_contains "second: start it now" "$OUT"
    [ $sent = none ] || { _ans main AGREE; _send main; }; _add; _step check; assert_contains "No consensus" "$OUT" "$sent"; assert_not_contains "start it now" "$OUT" "$sent"
    assert_eq 0 "$(_calls second)"; _step advance; assert_exit 0 "$RC" "$OUT"; assert_contains 'round-2-draft' "$OUT"
  done
}

test_words_never_break_a_round_limit_that_the_owner_set() {
  local who
  for who in here away; do
    _new codex; "$KOJI/bin/koji-loop" get "$R" plan limit > /dev/null; echo 2 > "$R/loop/plan/limit"; rm "$R/rounds-default";   # also a run that an older koji started
    [ $who = here ] || : > "$R/unattended"
    _at 2; _step prepare; _send main; _add; _step check; _step advance; assert_contains "DEADLOCK (limit)" "$OUT" "$who"; assert_eq 2 "$(_loop limit)"
    [ $who = away ] || assert_contains "One more round" "$OUT" "the owner decides"
    _add "one more thing"; assert_contains 'advance "' "$OUT" "$who"; _step advance; assert_contains "DEADLOCK (limit)" "$OUT" "$who"; _step save; assert_exit 0 "$RC" "$OUT"
    assert_eq 2 "$(cat "$TMP/docs/plans/"topic*.md | grep -cE '^> (also export CSV|one more thing)$')" "$who"
  done
}

test_words_are_compared_as_text() {
  _new codex; printf 'topic  \r\nwith two spaces  \r\n' > "$R/topic.txt"; printf 'line one  \r\n\r\n- line *two*  \r\n' > "$TMP/words"; _step topic --add "$TMP/words"
  _step prepare; _send main; _step check; assert_contains "CONSENSUS REACHED" "$OUT" "$(cat "$R/topic.txt")"
}

test_words_in_the_last_round_or_past_it_get_a_round() {
  _new codex; : > "$R/unattended"; _at 5; _step prepare; _send main; _add; _step check; _step check; assert_contains "No consensus" "$OUT"
  _step advance; assert_contains "DRAFTER, round 6" "$OUT"; _step advance; assert_eq "6 6" "$(_loop round) $(_loop limit)" "granted once"
  _new codex; : > "$R/unattended"; _at 5; _step prepare; _ans main "DISAGREE: x"; _send main; _step check; _step advance; assert_contains "DEADLOCK (limit)" "$OUT"
  _add; assert_contains 'draft "' "$OUT"; assert_eq "6 6" "$(_loop round) $(_loop limit)"; _step save; assert_exit 1 "$RC" "the run goes on"
  _step draft; assert_contains "DRAFTER, round 6" "$OUT"; assert_file_contains "also export CSV" "$R/round-6-draft.prompt"; rm "$TMP/answer-main"
  _draft 6 AGREE; _step prepare; _send main; _step check; _step save; assert_contains "duet-plan: locked" "$OUT"; assert_not_contains "without consensus" "$OUT"
}

test_words_that_the_plan_was_not_written_for_are_saved_with_it() {
  _new codex; _at 4; _step prepare; _ans main "DISAGREE: x"; _send main; _step check; _step advance; assert_contains CHECKPOINT "$OUT"
  _add; assert_contains 'draft "' "$OUT"; _step save; assert_exit 0 "$RC" "$OUT"
  local saved; saved=$(cat "$TMP/docs/plans/topic.md"); assert_contains "### Words of the owner that this plan was not written for" "$saved"; assert_contains "> also export CSV" "$saved"
  assert_eq 1 "$(printf '%s\n' "$saved" | grep -c '^## Open notes$')"; assert_contains "- reviewer: x" "$saved"
  # A second correction that begins like the first is another one.
  _new codex; _at 4; _add "Cap retries at 10"; cp "$R/topic.txt" "$R/round-4-draft.prompt"   # the drafter was asked with the first one
  _add "Cap retries at 1"; _step prepare; _ans main "DISAGREE: x"; _send main; _step check; _step advance; _step save; assert_file_contains "> Cap retries at 1" "$TMP/docs/plans/topic.md"; assert_file_not_contains "> Cap retries at 10" "$TMP/docs/plans/topic.md"
  # The owner goes back to an earlier word: the last addition counts, though the drafter knew its text.
  _new codex; _at 4; _add "Ship Friday"; _add "Ship Monday"; cp "$R/topic.txt" "$R/round-4-draft.prompt"
  _add "Ship Friday"; _step prepare; _ans main "DISAGREE: x"; _send main; _step check; _step advance; _step save; assert_file_contains "> Ship Friday" "$TMP/docs/plans/topic.md"; assert_file_not_contains "> Ship Monday" "$TMP/docs/plans/topic.md"
  # The words came while the first draft was written, and the second call, which had them, failed: the first draft stays.
  _new codex; export CODEX_THREAD_ID=t1; : > "$R/unattended"; _at 4; _step prepare; _ans main "DISAGREE: x"; _send main; _step check; _step advance; rm -f "$R/round-5-draft.md"
  echo "also export CSV" > "$TMP/words"; printf '"%s" topic "%s" --add "%s"\n' "$TMP/k/bin/koji-plan" "$R" "$TMP/words" > "$TMP/while-lead"
  printf 'EMPTY\nERROR\n' > "$TMP/answer-lead"; _step draft; assert_contains "the first draft stays" "$OUT"; assert_file_contains "also export CSV" "$TMP/stdin-lead"; assert_file_contains "also export CSV" "$R/topic.txt"
  assert_file_not_contains "also export CSV" "$R/round-5-draft.prompt" "the prompt of the draft that counts"
  printf 'AGREE\n' > "$TMP/answer-lead"; rm "$R/round-5-draft.md"; _step draft; assert_file_contains "also export CSV" "$R/round-5-draft.prompt"; unset CODEX_THREAD_ID
  # The same for a drafter that is an agent, when its call is printed again: the first one may be the one that answers.
  _new codex; _at 4; _step prepare; _ans main "DISAGREE: x"; _send main; _step check; _step advance; rm -f "$R/round-5-draft.md"; _step draft; assert_contains "prompt $R/round-5-draft.prompt." "$OUT"
  _add; _step draft; assert_contains "prompt $R/round-5-draft.prompt.again." "$OUT"; assert_file_contains "also export CSV" "$R/round-5-draft.prompt.again"; assert_file_not_contains "also export CSV" "$R/round-5-draft.prompt"
  # The drafter had them: the plan was written for them.
  _new codex; _at 4; _step prepare; _ans main "DISAGREE: x"; _send main; _add; _step check; _step advance; _step draft; _draft 5 AGREE; _step prepare; _send main; _step check; _step advance; _step save
  assert_exit 0 "$RC" "$OUT"; assert_not_contains "not written for" "$(cat "$TMP/docs/plans/topic.md")"
}

test_the_topic_step_takes_the_words_once_and_whole() {
  _new codex; rm "$R/round-1-draft.md"; _add; assert_contains 'draft "' "$OUT" "no drafter was asked yet"; _add; assert_contains "already" "$OUT"
  assert_eq 1 "$(grep -c 'also export CSV' "$R/topic.txt")"; assert_eq topic "$(head -n1 "$R/topic.txt")"; assert_eq topic "$(cat "$R/slug")"
  _step draft; _add "a third thing"; assert_contains "drafter" "$OUT"; assert_contains "send it" "$OUT"; assert_contains 'prepare "' "$OUT"
  # Words that the critics had, said again: the consensus stays, and no round is granted.
  _new codex; _add; _step prepare; _send main; _step check; assert_contains CONSENSUS "$OUT"; _add; assert_contains "Nothing changes" "$OUT"; _step save; assert_exit 0 "$RC" "$OUT"
  _new codex; _at 5; _add; _step prepare; _ans main "DISAGREE: x"; _send main; _step check; _step advance; assert_contains "DEADLOCK" "$OUT"; _add; assert_contains "Nothing changes" "$OUT"; assert_eq 5 "$(_loop limit)"; _step save; assert_exit 0 "$RC" "$OUT"
  # Cut off before the words are written: no consensus is left that does not know of them.
  _new codex; _step prepare; _send main; _step check; assert_contains CONSENSUS "$OUT"; mkdir "$R/topic.txt.tmp"; _add; assert_exit 1 "$RC"; [ ! -e "$R/decision" ]; assert_exit 0 $?; rmdir "$R/topic.txt.tmp"
  _add; assert_contains "Added" "$OUT"; _step check; assert_contains "No consensus" "$OUT"
  # The last line of an addition is not that addition.
  _new codex; _add "$(printf 'Cancel this requirement:\nShip Friday')"; _add "Ship Friday"; assert_contains "Added to the topic" "$OUT"; _add "Ship Friday"; assert_contains "already" "$OUT"
  _add " "; assert_exit 1 "$RC"; assert_eq 0 "$(grep -c '^ $' "$R/topic.txt")"; _step topic --add "$TMP/none"; assert_exit 1 "$RC"; _step topic; assert_exit 79 "$RC"; _step topic --drop x; assert_exit 79 "$RC"
  _new codex; printf '缓存计划\n' > "$R/topic.txt"; _add; assert_eq untitled-plan "$(cat "$R/slug")" "the words never name the file"
  ( cd "$TMP" && echo relative > w2 && "$TMP/k/bin/koji-plan" topic "$R" --add w2 ) > /dev/null; assert_file_contains relative "$R/topic.txt" "a path from where the lead stands"
}

test_the_owner_goes_away_during_the_run() {
  _new codex; _step prepare; _step unattended; assert_exit 0 "$RC" "$OUT"; [ -e "$R/unattended" ]; assert_exit 0 $?; assert_not_contains Next "$OUT" "the round goes on as it is"
  _new codex; _at 4; _step prepare; _ans main "DISAGREE: x"; _send main; _step check; _step advance; assert_contains CHECKPOINT "$OUT"
  _step unattended; assert_contains 'draft "' "$OUT" "the checkpoint is not asked"; _step draft; _step unattended; assert_not_contains 'draft "' "$OUT" "it was answered: no second drafter"
  _draft 5 AGREE; _step prepare; _send main; _step check; rm "$R/unattended"; _step advance; assert_contains "Ask the owner once" "$OUT"
  _step unattended; assert_contains "do not ask" "$OUT"; assert_contains 'save "' "$OUT"; _step save; assert_contains "locked without consensus" "$OUT"
  rm "$R/unattended"; _step unattended; assert_contains "saved already" "$OUT"; [ ! -e "$R/unattended" ]; assert_exit 0 $? "nothing is left to decide"
  _new claude-then-codex; echo "0 0" > "$R/quota"; _step prepare; _lead 1 AGREE; _step check; _ans main QUOTA; _send main; _step check; _step unattended; assert_contains "do not ask" "$OUT"
  # The question was answered, and the run is a round further: an old decision says nothing.
  _new claude; _step prepare; _step reply --failed x; _step reply --failed x; _step check; _add; _step check; _step advance; _step unattended; assert_not_contains DEADLOCK "$OUT"
}
