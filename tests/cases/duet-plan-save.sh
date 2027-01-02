#!/usr/bin/env bash
# tests/cases/duet-plan-save.sh — /duet-plan Step 3, the save (koji-plan save).
# Each case builds a fake run dir.

SEED="$KOJI/bin/koji-plan-seed"

_case() {   # _case — a fresh repo with a committed saved plan, and a run dir after round 1
  rm -rf "$TMP/c"; mkdir -p "$TMP/c/repo/plans" "$TMP/c/run" "$TMP/c/docs"
  printf -- '---\nstatus: locked\nowner: team\n---\n\n# Cache plan\n\nOriginal step.\n' > "$TMP/c/repo/plans/cache.md"
  ( cd "$TMP/c/repo" && git init -q && git add . \
      && git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm init )
  printf 'codex|high|high|inherit\n' > "$TMP/c/run/duet-setup"
  printf 'codex\n' > "$TMP/c/run/round-1-backend.txt"
  printf 'agy xhigh — ok (gemini-4-neon)\n' > "$TMP/c/run/round-1-critique.md.provider"
  printf 'cache plan\n' > "$TMP/c/run/topic.txt"
  "$KOJI/bin/koji-loop" start "$TMP/c/run" plan plan; echo consensus > "$TMP/c/run/decision"
  printf 'root=%s\ndocs=%s\n' "$TMP/c/repo" "$TMP/c/docs" > "$TMP/c/run/scope"
}
_seed() { "$SEED" init "$TMP/c/repo/plans/cache.md" "$TMP/c/run" >/dev/null && cp "$TMP/c/run/round-1-draft.md" "$TMP/c/run/round-1-claude.md"; }   # as prepare does
_save() {   # _save [--again <names>] → RC, $TMP/c/out
  RC=0
  local f n m=0   # every round up to the last draft has the backend record 2b writes, unless the case withholds them
  for f in "$TMP"/c/run/round-*-claude.md "$TMP"/c/run/round-*-codex.md "$TMP"/c/run/round-*-agy.md; do
    [ -f "$f" ] || continue; n="${f##*/round-}"; n="${n%%-*}"; [ "$n" -gt "$m" ] && m="$n"
  done
  n=1; while [ -z "${NO_FILL:-}" ] && [ "$n" -le "$m" ]; do
    [ -s "$TMP/c/run/round-$n-backend.txt" ] || printf 'claude\n' > "$TMP/c/run/round-$n-backend.txt"; n=$((n + 1))
  done
  "$KOJI/bin/koji-plan" save "$TMP/c/run" "$@" > "$TMP/c/out" 2>&1 || RC=$?
}
_plan() { cat "$TMP/c/repo/plans/cache.md"; }

test_a_seed_locked_unchanged_keeps_its_bytes_and_keys() {
  _case; _seed
  cp "$TMP/c/run/seed-body.md" "$TMP/c/body.orig"
  _save
  assert_exit 0 "$RC"
  assert_file_contains "(revised in place)" "$TMP/c/out"
  assert_contains "status: locked" "$(_plan)" "the seed's own keys stay"
  assert_contains "duet-note: revised from a saved plan" "$(_plan)"
  python3 -I -c 'import sys; sys.exit(0 if open(sys.argv[1],"rb").read().endswith(open(sys.argv[2],"rb").read()) else 1)' \
    "$TMP/c/repo/plans/cache.md" "$TMP/c/body.orig" && _ok || _fail "the unchanged body was rewritten"
}

test_a_built_plan_is_saved_when_it_is_said_what_to_build_again() {
  _case; printf -- '---\nstatus: completed\nwalks: [A, B]\nwalk-A: PASS 2026-12-20\nwalk-B: PASS 2026-12-20\n---\n\n# Cache plan\n\nOriginal step.\n' > "$TMP/c/repo/plans/cache.md"; _seed
  printf '# Cache plan\n\nRevised step.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  _save; assert_exit 1 "$RC"; assert_file_contains "Passed before: walk-A, walk-B" "$TMP/c/out"; assert_file_contains "save \"$TMP/c/run\" --again <names>|none" "$TMP/c/out"; assert_file_not_contains "SAVE" "$TMP/c/out"
  assert_contains "Original step." "$(_plan)"; [ ! -e "$TMP/c/run/saved" ]; assert_exit 0 $? "the run goes on"
  _save --again walk-B; assert_exit 0 "$RC" "$(cat "$TMP/c/out")"; assert_contains "Revised step." "$(_plan)"; assert_contains "walk-A: PASS 2026-12-20" "$(_plan)"; assert_contains 'walk-B: "REVISED ' "$(_plan)"; assert_contains "status: pending" "$(_plan)"
}

test_the_words_of_a_silent_critic_do_not_reopen_a_built_plan() {
  _case; printf -- '---\nstatus: completed\nwalks: [A]\nwalk-A: PASS 2026-12-20\n---\n\n# Cache plan\n\nOriginal step.\n' > "$TMP/c/repo/plans/cache.md"; _seed
  printf 'VERDICT: AGREE\n\nThe outside voice agy gave no verdict. Its words:\n\n> mind the lock\n' > "$TMP/c/run/round-1-critique.md"
  _save; assert_exit 0 "$RC" "$(cat "$TMP/c/out")"; assert_contains "> mind the lock" "$(_plan)"; assert_contains "status: completed" "$(_plan)"; assert_not_contains Erratum "$(_plan)"
}

test_a_deadlock_saves_the_last_real_draft_not_an_empty_body() {
  # At a deadlock ROUND is past the limit: round-3-claude.md does not exist.
  _case; _seed
  printf '# Cache plan\n\nRevised in round 2.\n\nVERDICT: PARTIAL: a gap\n' > "$TMP/c/run/round-2-claude.md"
  _save
  assert_exit 0 "$RC"
  assert_contains "Revised in round 2." "$(_plan)"
  assert_not_contains "VERDICT" "$(_plan)" "the vote is stripped"
  assert_contains "duet-rounds: 2" "$(_plan)" "the round the plan came from"
}

test_a_new_plan_past_the_limit_saves_its_last_draft() {
  _case
  printf '# One\n\nV1.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-1-claude.md"
  printf '# Two\n\nV2.\n\nVERDICT: DISAGREE: x\n' > "$TMP/c/run/round-2-claude.md"
  _save
  assert_exit 0 "$RC"
  assert_file_contains "SAVED: $TMP/c/docs/plans/cache-plan.md" "$TMP/c/out"
  assert_file_contains "V2." "$TMP/c/docs/plans/cache-plan.md"
  assert_eq "---" "$(head -n1 "$TMP/c/docs/plans/cache-plan.md")"
}

test_an_empty_draft_is_never_saved() {
  local draft
  for draft in 'VERDICT: AGREE\n' '> VERDICT: DISAGREE: add a rollback\n\nVERDICT: AGREE\n'; do
    _case
    printf "$draft" > "$TMP/c/run/round-1-claude.md"
    _save
    assert_exit 1 "$RC"
    assert_file_contains "SAVE FAILED: no plan body to save" "$TMP/c/out"
    if [ -e "$TMP/c/docs/plans" ]; then _fail "a plan file was written"; else _ok; fi
  done
}

test_a_seed_edited_during_the_run_gets_a_sidecar() {
  _case; _seed
  printf 'user edit\n' >> "$TMP/c/repo/plans/cache.md"
  printf '# Cache plan\n\nRevised.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  _save
  assert_exit 0 "$RC"
  assert_file_contains "cache.duet.md (⚠ the plan changed during this run" "$TMP/c/out"
  assert_contains "user edit" "$(_plan)" "the edited plan is untouched"
}

# --- both outside voices: Step 3 names the second critic, and the YAML stays plain ---
_pair() {   # _pair <pair record> — pair mode on with codex; the main slot answered (agy)
  printf 'codex\n' > "$TMP/c/run/outside-pair"
  printf '%s\n' "$1" > "$TMP/c/run/round-1-pair.txt"
  mkdir -p "$TMP/c/run/outside2"
  printf 'codex high — ok\n' > "$TMP/c/run/outside2/round-1.md.provider"
}
_plain_yaml() {   # every front-matter value of <file> is free of ': '
  python3 -I - "$1" <<'PY'
import sys
lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
assert lines[0] == "---"
end = lines.index("---", 1)
bad = [l for l in lines[1:end] if ": " in l.split(": ", 1)[1]]
sys.exit(1 if bad else 0)
PY
}

test_a_counted_second_critic_is_named_in_the_header() {
  _case; _seed; _pair "counted codex"
  _save
  assert_exit 0 "$RC"
  assert_contains "duet-outside: r1=agy xhigh + codex high" "$(_plan)"
  assert_contains "both outside voices" "$(_plan)"
  _plain_yaml "$TMP/c/repo/plans/cache.md" && _ok || _fail "a front-matter value holds ': '"
}

test_a_skipped_second_critic_keeps_the_yaml_plain() {
  local rec
  for rec in "skipped — codex QUOTA" "skipped — codex ERROR" "skipped — codex timed out earlier in this run"; do
    _case; _pair "$rec"
    printf '# Plan\n\nV1.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-1-claude.md"
    _save
    assert_exit 0 "$RC" "$rec"
    assert_contains "(+codex $rec)" "$(cat "$TMP/c/docs/plans/cache-plan.md")" "$rec"
    _plain_yaml "$TMP/c/docs/plans/cache-plan.md" && _ok || _fail "a front-matter value holds ': ' ($rec)"
  done
}

test_open_notes_are_saved_with_the_plan() {
  _case
  printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-3-claude.md"
  printf 'Fine overall.\n\nVERDICT: PARTIAL: name the owner of step 2\n' > "$TMP/c/run/round-3-critique.md"
  printf 'codex\n' > "$TMP/c/run/round-3-backend.txt"
  _save
  assert_exit 0 "$RC" "$(cat "$TMP/c/out")"
  local saved; saved=$(cat "$TMP/c/docs/plans/"*.md 2>/dev/null)
  assert_contains "## Open notes" "$saved"
  assert_contains "- reviewer: name the owner of step 2" "$saved"
  assert_not_contains "VERDICT" "$saved" "no vote in the saved plan"
  assert_contains "### Open critique: reviewer" "$saved" "Step 5 deletes the run dir: the critique goes with the plan"
  assert_contains "> Fine overall." "$saved"
}

test_the_save_prints_the_report_and_never_overwrites_a_plan() {
  _case
  printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-1-claude.md"
  printf 'Good.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-1-critique.md"
  mkdir -p "$TMP/c/docs/plans"; echo mine > "$TMP/c/docs/plans/cache-plan.md"
  _save
  assert_exit 0 "$RC" "$(cat "$TMP/c/out")"
  assert_eq mine "$(cat "$TMP/c/docs/plans/cache-plan.md")" "another plan with that name stays"
  assert_file_contains "SAVED: $TMP/c/docs/plans/cache-plan-2.md" "$TMP/c/out"
  assert_file_contains "Rounds:   1 (limit was 5)" "$TMP/c/out"
  assert_file_contains "Outside:  r1=agy xhigh" "$TMP/c/out"
  assert_file_contains "Final verdicts: drafter=AGREE, reviewer=AGREE" "$TMP/c/out"
  assert_file_not_contains "same-model" "$TMP/c/out" "an outside voice reviewed the round"
  # A name that the owner gave, and a round that only the lead's own family reviewed.
  echo my-name > "$TMP/c/run/slug"; echo claude > "$TMP/c/run/round-1-backend.txt"; rm "$TMP/c/run/round-1-critique.md.provider"
  _save
  assert_file_contains "SAVED: $TMP/c/docs/plans/my-name.md" "$TMP/c/out"
  assert_file_contains "same-model round(s)" "$TMP/c/out"
  # … unless a second outside critic counted there.
  _pair "counted codex"; _save
  assert_file_not_contains "same-model" "$TMP/c/out"
}

test_origin_session_is_the_local_date() {
  # Two zones 26 hours apart never share a date; `date -u` gave both the same one.
  local a b
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-1-claude.md"
  TZ=AAA-14 _save; a=$(grep -h '^origin-session:' "$TMP/c/docs/plans/"*.md)
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-1-claude.md"
  TZ=AAA12 _save; b=$(grep -h '^origin-session:' "$TMP/c/docs/plans/"*.md)
  # POSIX zone strings: a zone NAME needs tzdata, and reads as UTC without it.
  assert_eq "origin-session: $(TZ=AAA-14 date +%Y-%m-%d)" "$a" "UTC+14"
  assert_eq "origin-session: $(TZ=AAA12 date +%Y-%m-%d)" "$b" "UTC-12"
  if [ "$a" != "$b" ]; then _ok; else _fail "both zones got $a: the date is not local"; fi
}

test_an_unattended_deadlock_is_named_in_the_plan() {
  _case
  printf '# New plan\n\nStep one.\n\nVERDICT: PARTIAL: my doubt\n' > "$TMP/c/run/round-2-claude.md"
  printf 'Step 2 has no owner.\n\nVERDICT: DISAGREE: no owner\n' > "$TMP/c/run/round-2-critique.md"
  printf 'codex\n' > "$TMP/c/run/round-2-backend.txt"
  : > "$TMP/c/run/no-consensus"
  _save
  assert_exit 0 "$RC" "$(cat "$TMP/c/out")"
  local saved; saved=$(cat "$TMP/c/docs/plans/"*.md 2>/dev/null)
  assert_contains "duet-note: locked without consensus (unattended)" "$saved"
  assert_not_contains "no outside verdict" "$saved" "the reviewer did answer this round"
  assert_contains "- reviewer: no owner" "$saved"
  assert_contains "> Step 2 has no owner." "$saved" "the plan carries what is still open"
}

test_a_lock_gate_that_never_answered_is_not_claimed() {
  # 2c armed the gate (it empties the slot), then the quota cap ended the run.
  _case
  printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf 'claude+lock-gate\n' > "$TMP/c/run/round-2-backend.txt"
  : > "$TMP/c/run/no-consensus"
  _save
  assert_exit 0 "$RC" "$(cat "$TMP/c/out")"
  local saved; saved=$(cat "$TMP/c/docs/plans/"*.md 2>/dev/null)
  assert_contains "locked without consensus (unattended), no outside verdict at the lock gate" "$saved"
  assert_contains "r2=claude" "$saved"
  assert_not_contains "lock-gate" "$saved" "the header claims no gate that never answered"
  # A gate that did answer keeps its record.
  _case
  printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf 'claude+lock-gate\n' > "$TMP/c/run/round-2-backend.txt"
  printf 'Good.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-critique.md"
  printf 'codex high — ok\n' > "$TMP/c/run/round-2-critique.md.provider"
  _save
  saved=$(cat "$TMP/c/docs/plans/"*.md 2>/dev/null)
  assert_contains "r2=claude+lock-gate" "$saved"
  assert_contains "r2=codex high" "$saved" "the outside record still reads the provider"
  # ERROR or TIMEOUT at the gate: koji wrote the slot's DISAGREE, no provider answered.
  _case
  printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf 'claude+lock-gate\n' > "$TMP/c/run/round-2-backend.txt"
  printf 'VERDICT: DISAGREE: outside voice ERROR at the lock gate\n' > "$TMP/c/run/round-2-critique.md"
  printf 'none - — codex: exit 1\n' > "$TMP/c/run/round-2-critique.md.provider"
  _save
  saved=$(cat "$TMP/c/docs/plans/"*.md 2>/dev/null)
  assert_not_contains "lock-gate" "$saved" "a gate no provider answered is not claimed"
  assert_contains "r2=none" "$saved"
  assert_contains "- reviewer: outside voice ERROR at the lock gate" "$saved" "the open note names the failure"
}

test_open_notes_read_any_verdict_shape() {
  _case
  printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-3-claude.md"
  printf 'Fine.\n\n**VERDICT: PARTIAL**: name the owner\n\nThanks.\n' > "$TMP/c/run/round-3-critique.md"
  printf 'Points above.\n\nVERDICT: PARTIAL.\n' > "$TMP/c/run/round-3-claude-critique.md"
  mkdir -p "$TMP/c/run/outside2"; printf 'VERDICT: PARTIAL: guard close()\n' > "$TMP/c/run/outside2/round-3.md"
  printf 'codex\n' > "$TMP/c/run/round-3-backend.txt"
  _save
  assert_exit 0 "$RC" "$(cat "$TMP/c/out")"
  local saved; saved=$(cat "$TMP/c/docs/plans/"*.md 2>/dev/null)
  assert_contains "- reviewer: name the owner" "$saved" "a decorated line, not the last line"
  assert_contains "- Claude critic: no reason on its verdict line" "$saved" "a bare PARTIAL still leaves a note"
  assert_contains "- second outside critic: guard close()" "$saved" "the reason keeps its own punctuation"
}

# 0.16: the saved round log says who led and who was the outside voice; the run files keep their tokens.
_log_save() {   # _log_save <lead env VAR=value> <lead cli> <round-1 record> <round-2 record> → the saved plan in $SAVED
  _case
  printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-$3.md"
  printf '%s\n' "$4" > "$TMP/c/run/round-1-backend.txt"; printf '%s\n' "$5" > "$TMP/c/run/round-2-backend.txt"
  RC=0
  local f n m=0   # every round up to the last draft has the backend record 2b writes, unless the case withholds them
  for f in "$TMP"/c/run/round-*-claude.md "$TMP"/c/run/round-*-codex.md "$TMP"/c/run/round-*-agy.md; do
    [ -f "$f" ] || continue; n="${f##*/round-}"; n="${n%%-*}"; [ "$n" -gt "$m" ] && m="$n"
  done
  n=1; while [ -z "${NO_FILL:-}" ] && [ "$n" -le "$m" ]; do
    [ -s "$TMP/c/run/round-$n-backend.txt" ] || printf 'claude\n' > "$TMP/c/run/round-$n-backend.txt"; n=$((n + 1))
  done
  ( export KOJI_STATE_DIR="$TMP/c/state"
    unset CODEX_THREAD_ID CODEX_SANDBOX ANTIGRAVITY_CONVERSATION_ID KOJI_LEAD_FAMILY; export "$1"
    "$KOJI/bin/koji-plan" save "$TMP/c/run" ) > "$TMP/c/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "$(cat "$TMP/c/out")"
  SAVED=$(cat "$TMP/c/docs/plans/"*.md 2>/dev/null)
}

test_the_round_log_keeps_claude_under_a_claude_lead() {
  _log_save CLAUDE_CODE_SESSION_ID=s1 claude claude codex 'claude'
  assert_contains "r1=outside r2=claude" "$SAVED"
  printf '%s\n' 'claude+lock-gate' > "$TMP/c/run/round-2-backend.txt"
  printf 'Good.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-critique.md"; printf 'codex high — ok\n' > "$TMP/c/run/round-2-critique.md.provider"
  rm -rf "$TMP/c/docs/plans"; _save
  SAVED=$(cat "$TMP/c/docs/plans/"*.md 2>/dev/null)
  assert_contains "duet-lead: claude" "$SAVED"
  assert_contains "r1=outside r2=claude+lock-gate" "$SAVED"
}

test_the_round_log_names_the_codex_lead_and_the_outside_voice() {
  _log_save CODEX_THREAD_ID=t1 codex codex claude 'codex'
  assert_contains "duet-lead: codex" "$SAVED"
  assert_contains "r1=codex r2=outside" "$SAVED" "a lead-family round reads the lead's name, an outside round reads outside"
  _log_save CODEX_THREAD_ID=t1 codex codex 'both:claude-unavailable' 'codex-quota-substituted'
  assert_contains "r1=both:codex-unavailable r2=outside-quota-substituted" "$SAVED"
  _log_save CODEX_THREAD_ID=t1 codex codex 'both:codex-unavailable' 'claude'
  assert_contains "r1=both:outside-unavailable r2=codex" "$SAVED"
  assert_file_contains "both:codex-unavailable" "$TMP/c/run/round-1-backend.txt" "the run file keeps its token"
}

test_a_missing_backend_record_stops_the_save_naming_the_round() {
  _case; _seed
  printf '# Cache plan\n\nRound two.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf 'claude\n' > "$TMP/c/run/round-2-backend.txt"
  printf '# Cache plan\n\nRound three.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-3-claude.md"
  NO_FILL=1 _save   # round 3 has no record
  assert_exit 1 "$RC"
  assert_contains "round-3-backend.txt is missing or empty" "$(cat "$TMP/c/out")"
  assert_not_contains "Round three" "$(_plan)" "nothing was saved"
: > "$TMP/c/run/round-3-backend.txt"
  NO_FILL=1 _save
  assert_exit 1 "$RC" "an empty record counts as missing"
  rm "$TMP/c/run/round-1-backend.txt"; printf 'claude\n' > "$TMP/c/run/round-3-backend.txt"
  NO_FILL=1 _save
  assert_contains "round-1-backend.txt is missing or empty" "$(cat "$TMP/c/out")" "a gap in the middle is named"
}

test_a_newline_only_backend_record_stops_the_save() {
  _case; _seed
  printf 'claude\n' > "$TMP/c/run/round-1-backend.txt"
  printf '\n' > "$TMP/c/run/round-2-backend.txt"
  printf '# Cache plan\n\nRound two.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  NO_FILL=1 _save
  assert_exit 1 "$RC" "a newline-only record is empty"
  assert_contains "round-2-backend.txt is missing or empty" "$(cat "$TMP/c/out")"
  assert_not_contains "r2=" "$(_plan)" "no empty r2= in the saved log"
  printf '  \t\n' > "$TMP/c/run/round-2-backend.txt"
  NO_FILL=1 _save
  assert_exit 1 "$RC" "whitespace only is empty too"
}

# The arbiter block of judge.md on a saved plan, with a fake koji-outside-exec.
test_the_arbiter_comes_from_the_saved_plan_and_keeps_its_own_model() {
  local d="$TMP/arb" sh out; mkdir -p "$d/koji/bin" "$d/run"
  ln -s "$KOJI/bin/koji-duet-setup" "$KOJI/bin/koji-lead" "$KOJI/bin/koji-py" "$d/koji/bin/" 2>/dev/null
  printf '#!/bin/sh\necho "$@ | $KOJI_AGY_MODEL" > "%s/call"\ncat > "%s/prompt"\necho ruling\n' "$d" "$d" > "$d/koji/bin/koji-outside-exec"; chmod +x "$d/koji/bin/koji-outside-exec"
  awk '/^```bash$/{f=1;next} /^```$/{f=0} f' "$KOJI/duet-plan/references/judge.md" > "$d/block"
  _arb() { rm -f "$d/call"; printf -- '---\nduet-setup: %s\n---\n\n# Plan\n\n## Open notes\n\n- reviewer: a gap\n' "$1" > "$d/plan.md"
    out=$(env KOJI_SKILLS="$d/koji" KOJI_STATE_DIR="$d/state" PLAN="$d/plan.md" RUN_DIR="$d/run" PROJECT_ROOT="$d" "$sh" "$d/block" 2>&1); RC=$?; }
  for sh in bash zsh; do
    command -v "$sh" >/dev/null || continue
    _arb 'codex|xhigh|max|opus|codex|none'; assert_exit 0 "$RC" "$out"
    assert_contains "a fresh lead reviewer, effort max, model opus, 1800 s" "$out"; [ ! -e "$d/call" ]; assert_exit 0 $? "no outside call"
    # The run allows codex only: the arbiter is its own choice, with its own model and effort.
    _arb 'codex|xhigh|max|opus|codex|none|arbiter=agy:gemini-4-carbon:high'; assert_exit 0 "$RC" "$out"
    assert_file_contains "1800 high $d $d/run/judge.provider --expect prose --only agy | gemini-4-carbon" "$d/call"
    assert_file_contains "a gap" "$d/prompt"; assert_eq ruling "$(cat "$d/run/judge.md")"
    printf '#!/bin/sh\necho "none - — quota" > "%s/run/judge.provider"\necho half a reply\nexit 75\n' "$d" > "$d/koji/bin/koji-outside-exec"
    _arb 'codex|xhigh|max|opus|codex|none|arbiter=agy:gemini-4-carbon:high'; assert_exit 1 "$RC"; assert_contains "Arbiter unavailable: none - — quota" "$out"
    [ ! -e "$d/run/judge.md" ]; assert_exit 0 $? "a failed call leaves no ruling"
    printf '#!/bin/sh\necho "$@ | $KOJI_AGY_MODEL" > "%s/call"\ncat > "%s/prompt"\necho ruling\n' "$d" "$d" > "$d/koji/bin/koji-outside-exec"
    _arb 'not a tuple'; assert_exit 1 "$RC" "no arbiter is guessed"
  done
}

test_the_arbiter_stops_the_run_when_its_call_is_refused() {
  local d="$TMP/arb2" rc out; mkdir -p "$d/koji/bin" "$d/run"
  ln -s "$KOJI/bin/koji-duet-setup" "$KOJI/bin/koji-lead" "$KOJI/bin/koji-py" "$d/koji/bin/"
  awk '/^```bash$/{f=1;next} /^```$/{f=0} f' "$KOJI/duet-plan/references/judge.md" > "$d/block"
  printf -- '---\nduet-setup: codex|xhigh|max|opus|codex|none|arbiter=agy\n---\n\n# Plan\n' > "$d/plan.md"
  for rc in 78 79; do
    printf '#!/bin/sh\nexit %s\n' "$rc" > "$d/koji/bin/koji-outside-exec"; chmod +x "$d/koji/bin/koji-outside-exec"
    RC=0; out=$(env KOJI_SKILLS="$d/koji" KOJI_STATE_DIR="$d/state" PLAN="$d/plan.md" RUN_DIR="$d/run" PROJECT_ROOT="$d" bash "$d/block" 2>&1) || RC=$?
    assert_exit "$rc" "$RC" "$out"; assert_not_contains "Arbiter unavailable" "$out"
  done
}

_reply() { cat "$d/run/rule/reply.path"; }   # the reply file of the last ask
_rule() { RC=0; out=$("$KOJI/bin/koji-plan-rule" "$@" 2>&1) || RC=$?; }

test_a_changed_rule_rewrites_the_saved_plan_with_an_erratum() {
  local d="$TMP/rule" out p; rm -rf "$d"; mkdir -p "$d/run"; p="$d/plan.md"
  printf -- '---\nstatus: pending\nowner: me\nduet-setup: codex|max|max|opus|both|none\nduet-note: revised from a saved plan\nduet-rounds: 2\n---\n\n# Plan\n\n1. Old step\n<!-- gate: one -->\n\n## Open notes\n\n- reviewer: a gap\n\n### Open critique: reviewer\n\n> ## Open notes\n> more\n' > "$p"
  cp "$p" "$d/first"
  _rule ask "$d/run" "$p"; assert_exit 2 "$RC" "no rule"; assert_contains "owner's words" "$out"
  printf 'Never touch the <!-- gate: x --> table.\nUse files.\n' > "$d/run/owner-rule.md"
  _rule ask "$d/run" "$p"; assert_exit 0 "$RC" "$out"
  assert_file_contains "Use files." "$d/run/rule.prompt.1"; assert_file_contains "1. Old step" "$d/run/rule.prompt.1"; assert_file_contains "a gap" "$d/run/rule.prompt.1"
  assert_file_contains "Write exactly this to $d/run/rule.reply.1.md" "$d/run/rule.prompt.1"
  _rule save "$d/run"; assert_exit 1 "$RC"; assert_contains "no reply" "$out"
  # Every reply that would lose something stops, and the plan stays as it was.
  printf '# Plan\n\n1. New\n' > "$(_reply)"; _rule save "$d/run"; assert_exit 1 "$RC" "no points"
  printf '\n---POINTS---\n- none\n' > "$(_reply)"; _rule save "$d/run"; assert_exit 1 "$RC" "no plan"
  printf '# Plan\n---POINTS---\n' > "$(_reply)"; _rule save "$d/run"; assert_exit 1 "$RC" "nothing on the points"
  printf '# Plan\n\n## Open notes\n\n- x\n---POINTS---\n- none\n' > "$(_reply)"; _rule save "$d/run"; assert_exit 1 "$RC" "the notes twice"
  cmp -s "$d/first" "$p"; assert_exit 0 $? "the plan is untouched"
  printf '# Plan\n\n1. New step\n<!-- gate: one -->\n\nVERDICT: AGREE\n\n---POINTS---\n- reviewer, a gap: solved by the rule, <!-- gate: y --> goes\n' > "$(_reply)"
  _rule save "$d/run"; assert_exit 0 "$RC" "$out"
  assert_file_contains "1. New step" "$p"; assert_file_not_contains "Old step" "$p"; assert_file_not_contains "VERDICT" "$p"
  assert_file_contains "## Erratum — $(date +%Y-%m-%d), the owner's rule" "$p"; assert_file_contains "> Use files." "$p"
  assert_eq 1 "$(grep -c '<!--' "$p")" "only the plan's own gate is live"
  assert_file_contains "- reviewer: a gap" "$p"; assert_file_contains "> more" "$p"
  assert_file_contains "owner: me" "$p"; assert_file_contains "duet-note: revised from a saved plan; rewritten on the owner's rule" "$p"
  assert_eq 1 "$(grep -c '^duet-setup: codex|max|max|opus|both|none$' "$p")"; assert_file_contains "duet-rounds: 2" "$p"
  # A second rule: the first attempt's reply never counts for it. An edit in between is never overwritten.
  _rule ask "$d/run" "$p"; assert_exit 0 "$RC" "$out"; [ -e "$d/run/rule.reply.1.md" ] && [ ! -e "$(_reply)" ] && _ok || _fail "the old reply stayed"
  echo late >> "$d/run/rule.reply.1.md"; _rule save "$d/run"; assert_exit 1 "$RC" "a late reply to the first rule"; assert_contains "no reply" "$out"
  echo "by hand" >> "$p"; cp "$p" "$d/edited"; printf '# Plan\n---POINTS---\n- none\n' > "$(_reply)"
  _rule save "$d/run"; assert_exit 3 "$RC"; cmp -s "$d/edited" "$p"; assert_exit 0 $? "untouched"; [ -s "$d/plan.duet.md" ] && _ok || _fail "no result beside it"
}

test_a_changed_rule_marks_a_built_plan_once() {
  local d="$TMP/rule2" out i; rm -rf "$d"; mkdir -p "$d/run"; echo 'Use files.' > "$d/run/owner-rule.md"
  printf -- '---\nstatus: pending\nimplemented: 2026-12-31\nduet-rounds: 2\n---\n\n# Plan\n\n1. Old\n' > "$d/plan.md"
  for i in 1 2; do
    _rule ask "$d/run" "$d/plan.md"; assert_exit 0 "$RC" "$out"; printf '# Plan\n\n%s. New\n\n---POINTS---\n- none\n' $i > "$(ls "$d"/run/rule.prompt.* | tail -n1 | sed 's/prompt/reply/').md"
    _rule save "$d/run"; assert_exit 0 "$RC" "$out"; assert_eq 1 "$(grep -c '^duet-planned-after-build: yes$' "$d/plan.md")" "$i"
  done
}

test_a_changed_rule_asks_what_has_to_be_built_again() {
  local d="$TMP/rule3" out; rm -rf "$d"; mkdir -p "$d/run"; echo 'Use files.' > "$d/run/owner-rule.md"
  printf -- '---\nstatus: completed\nwalks: [A]\nwalk-A: PASS 2026-12-31\nduet-rounds: 2\n---\n\n# Plan\n\n1. Old\n<!-- gate: a blocking -->\n' > "$d/plan.md"; cp "$d/plan.md" "$d/before"
  _rule ask "$d/run" "$d/plan.md"; printf '# Plan\n\n1. New\n\n---POINTS---\n- none\n' > "$(ls "$d"/run/rule.prompt.* | tail -n1 | sed 's/prompt/reply/').md"
  _rule save "$d/run" --gates-checked; assert_exit 4 "$RC" "$out"; assert_contains "save \"$d/run\" --gates-checked --again <names>|none" "$out"; cmp -s "$d/before" "$d/plan.md"; assert_exit 0 $?
  _rule save "$d/run" --gates-checked --again walk-A; assert_exit 0 "$RC" "$out"; assert_file_contains 'walk-A: "REVISED ' "$d/plan.md"; assert_file_contains "status: pending" "$d/plan.md"
  _rule save "$d/run" --again; assert_exit 2 "$RC" "no names"
  # The rule confirms the plan as it is: the erratum is saved, and nothing has to be built again.
  cp "$d/before" "$d/plan.md"; echo 'Keep the old way.' > "$d/run/owner-rule.md"; _rule ask "$d/run" "$d/plan.md"; printf '# Plan\n\n1. Old\n<!-- gate: a blocking -->\n---POINTS---\n- none\n' > "$(ls -t "$d"/run/rule.prompt.* | head -n1 | sed 's/prompt/reply/').md"
  _rule save "$d/run"; assert_exit 0 "$RC" "$out"; assert_file_contains "status: completed" "$d/plan.md"; assert_file_contains "> Keep the old way." "$d/plan.md"; assert_file_contains "walk-A: PASS 2026-12-31" "$d/plan.md"
}

_rule_plan() {   # _rule_plan <dir> — a saved plan with a blocking gate and a review history
  rm -rf "$1"; mkdir -p "$1/run"
  printf -- '---\nduet-setup: codex|max|max|opus|both|none\n---\n\n# Plan\n\n1. Schema\n<!-- gate: schema blocking -->\n\n## Open notes\n\n- reviewer: first gap\n\n## Arbiter ruling — 2026-01-01, after round 2\n\n| one |\n\n## Open notes\n\n- reviewer: second gap\n' > "$1/plan.md"
  cp "$1/plan.md" "$1/first"; echo 'Use files.' > "$1/run/owner-rule.md"
  _rule ask "$1/run" "$1/plan.md"; assert_exit 0 "$RC" "$out"
}

test_a_rewrite_keeps_the_whole_review_history() {
  local d="$TMP/hist" out; _rule_plan "$d"
  printf '# Plan\n\n1. Files\n<!-- gate: schema blocking -->\n---POINTS---\n- none\n' > "$(_reply)"
  _rule save "$d/run"; assert_exit 0 "$RC" "$out"
  assert_file_contains "first gap" "$d/plan.md"; assert_file_contains "| one |" "$d/plan.md"; assert_file_contains "second gap" "$d/plan.md"
  assert_file_contains "also text above the first heading" "$d/run/rule.prompt.1"
  assert_file_contains "through its last section" "$d/run/rule.prompt.1"
  echo 'Use one table.' > "$d/run/owner-rule.md"; _rule ask "$d/run" "$d/plan.md"; printf '> VERDICT: PARTIAL\n---POINTS---\n- none\n' > "$(_reply)"
  _rule save "$d/run"; assert_exit 1 "$RC"; assert_contains "the reply holds no plan" "$out"
  # A second rule: the first erratum is history too.
  echo 'Use one table.' > "$d/run/owner-rule.md"; _rule ask "$d/run" "$d/plan.md"; assert_exit 0 "$RC" "$out"
  printf '# Plan\n\n1. Table\n<!-- gate: schema blocking -->\n---POINTS---\n- none\n' > "$(_reply)"
  _rule save "$d/run"; assert_exit 0 "$RC" "$out"
  assert_file_contains "> Use files." "$d/plan.md"; assert_file_contains "> Use one table." "$d/plan.md"; assert_file_contains "first gap" "$d/plan.md"
}

test_a_rewrite_names_the_text_below_the_history_that_it_left_alone() {
  local d="$TMP/below" out; _rule_plan "$d"; printf '# Plan\n\n1. Files\n<!-- gate: schema blocking -->\n---POINTS---\n- none\n' > "$(_reply)"
  _rule save "$d/run"; assert_exit 0 "$RC" "$out"; assert_not_contains "did not touch" "$out" "only the records of koji"
  printf '\n## Open notes\n\n- reviewer: a gap\n\n2. A late step\n<!-- gate: late -->\n\n### Open critique: reviewer\n\n1. A point of the critic\n\n```\n## In a fence\n```\n\n- ~~~sh\n  ls\n  ~~~\n\n### Rollback\n\n3. Restore it.\n\n### Erratum — 2026-12-30 (round 2)\n\n### Erratum — the undo\n\n## Errata, during the build\n\n### Part\n\nThe table stays.\n' >> "$d/plan.md"
  echo 'Use one table.' > "$d/run/owner-rule.md"; _rule ask "$d/run" "$d/plan.md"; printf '# Plan\n\n1. Table\n<!-- gate: schema blocking -->\n---POINTS---\n- none\n' > "$(_reply)"
  _rule save "$d/run"; assert_exit 0 "$RC" "$out"; assert_file_contains "2. A late step" "$d/plan.md"; assert_file_contains "The table stays." "$d/plan.md"
  assert_eq "$(printf '  2. A late step\n  <!-- gate: late -->\n  ### Rollback\n  ### Erratum — the undo\n  ## Errata, during the build')" "$(printf '%s\n' "$out" | sed -n '/did not touch/,$p' | grep '^  ')"
}

test_a_rewrite_that_loses_a_blocking_gate_stops_until_the_lead_checked() {
  local d="$TMP/gates" out; _rule_plan "$d"
  assert_file_contains 'keeps its `<!-- gate: NAME blocking -->` marker' "$d/run/rule.prompt.1"
  local mark
  for mark in '' '<!-- gate: schema -->'; do
    printf '# Plan\n\n1. Schema\n%s\n---POINTS---\n- none\n' "$mark" > "$(_reply)"
    _rule save "$d/run"; assert_exit 1 "$RC" "[$mark]"; assert_contains "schema" "$out"
  done
  cmp -s "$d/first" "$d/plan.md"; assert_exit 0 $? "nothing written"
  _rule save "$d/run" --gates-checked; assert_exit 0 "$RC" "$out"
}

test_a_heading_in_a_fenced_example_is_no_history() {
  local d="$TMP/fence" out ex='```md\n## Erratum — 2026-01-01\n```\n'; rm -rf "$d"; mkdir -p "$d/run"; echo 'Use files.' > "$d/run/owner-rule.md"
  printf -- '---\nduet-setup: codex|max|max|opus|both|none\n---\n\n# Plan\n\n'"$ex"'\n<!-- gate: late blocking -->\n\n## Open notes\n\n- reviewer: a gap\n' > "$d/plan.md"
  _rule ask "$d/run" "$d/plan.md"; assert_exit 0 "$RC" "$out"
  printf '# Plan\n---POINTS---\n- none\n' > "$(_reply)"; _rule save "$d/run"; assert_exit 1 "$RC"; assert_contains late "$out" "the gate after the example is a live one"
  printf '# Plan\n\n'"$ex"'\n<!-- gate: late blocking -->\n---POINTS---\n- none\n' > "$(_reply)"
  _rule save "$d/run"; assert_exit 0 "$RC" "$out"; assert_eq 2 "$(grep -c '^```' "$d/plan.md")" "the example once"; assert_file_contains "a gap" "$d/plan.md"
  # A fence inside a list item: the first note stays, and an example in the notes is one of theirs.
  for ex in '- ~~~sh\n  ls\n  ~~~\n' '10. ```\n    ls\n    ```\n' '- ~~~\n  never closed\n' '```x``` is code\n'; do
    printf -- '# Plan\n\n'"$ex"'\n## Open notes\n\n- reviewer: a gap\n\n~~~\n## Open notes\n~~~\n' > "$d/plan.md"
    _rule ask "$d/run" "$d/plan.md"; printf '# Plan\n---POINTS---\n- none\n' > "$(_reply)"
    _rule save "$d/run"; assert_exit 0 "$RC" "$ex $out"; assert_file_contains "a gap" "$d/plan.md" "$ex"
  done
  # A fence that nobody closed hides no history.
  printf -- '---\nduet-setup: codex|max|max|opus|both|none\n---\n\n# Plan\n\n```\nx\n\n## Open notes\n\n- reviewer: a gap\n' > "$d/plan.md"
  _rule ask "$d/run" "$d/plan.md"; printf '# Plan\n---POINTS---\n- none\n' > "$(_reply)"
  _rule save "$d/run"; assert_exit 0 "$RC" "$out"; assert_file_contains "a gap" "$d/plan.md"
}

test_a_rule_that_changed_after_ask_is_refused() {
  local d="$TMP/changed" out; _rule_plan "$d"
  printf '# Plan\n\n<!-- gate: schema blocking -->\n---POINTS---\n- none\n' > "$(_reply)"
  echo 'Another rule.' > "$d/run/owner-rule.md"
  _rule save "$d/run"; assert_exit 2 "$RC" "$out"; assert_contains "changed since ask" "$out"
  cmp -s "$d/first" "$d/plan.md"; assert_exit 0 $? "nothing written"
}

test_a_claude_lead_without_markers_tells_the_drafter_to_write_the_reply() {
  local d="$TMP/ssh" out; rm -rf "$d"; mkdir -p "$d/run"; printf '# Plan\n' > "$d/plan.md"; echo rule > "$d/run/owner-rule.md"
  RC=0; out=$(env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u ANTIGRAVITY_CONVERSATION_ID -u ANTIGRAVITY_TRAJECTORY_ID \
    KOJI_LEAD_FAMILY=claude "$KOJI/bin/koji-plan-rule" ask "$d/run" "$d/plan.md" 2>&1) || RC=$?
  assert_exit 0 "$RC" "$out"; assert_file_contains "Write exactly this to $d/run/rule.reply.1.md" "$d/run/rule.prompt.1"
}

test_the_notes_of_a_critic_that_agrees_are_named_before_the_folder_goes() {
  _case; mkdir -p "$TMP/c/run/outside2"
  printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf 'Step 2 drops data.\n\nVERDICT: PARTIAL: fix step 2\n' > "$TMP/c/run/round-2-critique.md"
  printf 'Ready to lock. One small note: name the file.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude-critique.md"
  printf 'VERDICT: AGREE (rename the flag)\n' > "$TMP/c/run/outside2/round-2.md"; echo both > "$TMP/c/run/round-2-backend.txt"
  _save; assert_exit 0 "$RC" "$(cat "$TMP/c/out")"
  assert_file_contains "The Claude critic agreed and left notes: $TMP/c/run/round-2-claude-critique.md" "$TMP/c/out"
  assert_file_contains "The second outside critic agreed and left notes: $TMP/c/run/outside2/round-2.md" "$TMP/c/out" "a reason on the vote line is a note"
  assert_file_not_contains "The reviewer agreed" "$TMP/c/out"; assert_file_not_contains "The drafter agreed" "$TMP/c/out" "its body is the plan"
  assert_not_contains "name the file" "$(cat "$TMP/c/docs/plans/"*.md)" "the lead decides what goes into the plan"
  assert_eq 1 "$(sed -n '/left notes/,$p' "$TMP/c/out" | grep -c '^duet-plan: locked')" "before the report, which is shown again after finish"
  # A bare vote says nothing, and one text is named once. Every decoration that counts as a vote counts here.
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf 'One note.\n\n__VERDICT: AGREE__\n' > "$TMP/c/run/round-2-critique.md"; _save; assert_file_contains "The reviewer agreed and left notes" "$TMP/c/out"
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf '**VERDICT: AGREE**\n' > "$TMP/c/run/round-2-critique.md"; _save; assert_file_not_contains "left notes" "$TMP/c/out"
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf 'One note.\n\nVERDICT: AGREE\n' | tee "$TMP/c/run/round-2-critique.md" > "$TMP/c/run/round-2-claude-critique.md"
  _save; assert_eq 1 "$(grep -c 'left notes' "$TMP/c/out")"
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf 'VERDICT: AGREE: rename x\n' | tee "$TMP/c/run/round-2-critique.md" > "$TMP/c/run/round-2-claude-critique.md"; _save; assert_eq 1 "$(grep -c 'left notes' "$TMP/c/out")" "a copy is named once, with its reason"
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf 'Verdict: AGREE — specify UTC for exports.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-critique.md"; _save; assert_file_contains "The reviewer agreed and left notes" "$TMP/c/out" "a note on an earlier vote line"
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  # An open point on an earlier vote line is quoted, without the vote: a later run reads the plan's lines.
  printf 'Verdict: PARTIAL — specify UTC for exports.\n\nVERDICT: PARTIAL\n' > "$TMP/c/run/round-2-critique.md"; _save; assert_contains "> PARTIAL — specify UTC for exports." "$(cat "$TMP/c/docs/plans/"*.md)"; assert_not_contains "erdict: P" "$(cat "$TMP/c/docs/plans/"*.md)"
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf 'Verdict: PARTIAL — exclude build/*\n**VERDICT:** PARTIAL — drop the prefix KOJI_\n**VERDICT: PARTIAL — name the zone**\n**VERDICT**: PARTIAL: keep src/**\n\nVERDICT: PARTIAL\n' > "$TMP/c/run/round-2-critique.md"; _save
  assert_contains "$(printf '> PARTIAL — exclude build/*\n> PARTIAL — drop the prefix KOJI_\n> PARTIAL — name the zone\n> PARTIAL: keep src/**\n')" "$(cat "$TMP/c/docs/plans/"*.md)" "the reason as it was written"
  local line want; while IFS='|' read -r line want; do
    _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"; printf 'A point.\n\n%s\n' "$line" > "$TMP/c/run/round-2-critique.md"; _save
    assert_eq "- reviewer: $want" "$(grep '^- reviewer: ' "$TMP/c/docs/plans/"*.md)" "$line"
  done <<'T'
**VERDICT**: PARTIAL: keep src/**|keep src/**
**VERDICT: PARTIAL: name the zone**|name the zone
**VERDICT:** **PARTIAL** — drop the prefix KOJI_|drop the prefix KOJI_
VERDICT: **PARTIAL: name the zone**|name the zone
VERDICT: `PARTIAL` (keep src/**)|keep src/**
**VERDICT: PARTIAL** — keep src/**|keep src/**
VERDICT: __PARTIAL__ — rename __init__|rename __init__
T
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  # The same words under another vote are an open point all the same.
  printf 'Use UTC for timestamps.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-critique.md"; printf 'Use UTC for timestamps.\n\nVERDICT: PARTIAL: see above\n' > "$TMP/c/run/round-2-claude-critique.md"
  _save; assert_contains "> Use UTC for timestamps." "$(cat "$TMP/c/docs/plans/"*.md)"
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf 'Not yet.\n\nVERDICT: AGREE is not possible until X lands\n' > "$TMP/c/run/round-2-critique.md"; _save; assert_file_not_contains "agreed" "$TMP/c/out" "that is no vote"
}

test_a_critique_without_a_verdict_is_kept_when_no_round_follows() {
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"; printf 'The rollback step is missing.\n\nVERDICT: maybe\n' > "$TMP/c/run/round-2-critique.md"
  echo limit > "$TMP/c/run/decision"; : > "$TMP/c/run/no-consensus"; _save; assert_exit 0 "$RC" "$(cat "$TMP/c/out")"
  local plan; plan=$(cat "$TMP/c/docs/plans/"*.md); assert_contains "- reviewer: gave no verdict, see below" "$plan"; assert_contains "> The rollback step is missing." "$plan"; assert_not_contains "VERDICT" "$plan" "no vote line in a plan"
  # Two critics with the same text: it is quoted, so nothing is said to be missing.
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"; printf 'Same point.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-critique.md"
  printf 'Same point.\n\nVERDICT: PARTIAL\n' > "$TMP/c/run/round-2-claude-critique.md"; _save; assert_file_not_contains "left notes" "$TMP/c/out"; assert_contains "> Same point." "$(cat "$TMP/c/docs/plans/"*.md)"
}
