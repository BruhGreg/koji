#!/usr/bin/env bash
# tests/cases/duet-plan-save.sh — /duet-plan Step 3, the save, run from the
# skill's own text: the bash block is cut out of duet-plan/SKILL.md, so the test
# exercises exactly what an agent runs. Each case builds a fake run dir.

SKILL="$KOJI/duet-plan/SKILL.md"
SEED="$KOJI/bin/koji-plan-seed"

_block() {   # the Step 3 bash block → $TMP/step3.sh
  python3 -I - "$SKILL" "$TMP/step3.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index("## Step 3 — Save the plan"); j = s.index("```bash", i) + len("```bash\n"); k = s.index("\n```", j)
# The block calls the installed path; point it at the checkout under test.
open(sys.argv[2], "w").write(s[j:k].replace("~/.claude/skills/koji/", '"$KOJI"/') + "\n")
PY
}
_case() {   # _case — a fresh repo with a committed saved plan, and a run dir after round 1
  rm -rf "$TMP/c"; mkdir -p "$TMP/c/repo/plans" "$TMP/c/run" "$TMP/c/docs"
  printf -- '---\nstatus: locked\nowner: team\n---\n\n# Cache plan\n\nOriginal step.\n' > "$TMP/c/repo/plans/cache.md"
  ( cd "$TMP/c/repo" && git init -q && git add . \
      && git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm init )
  printf 'codex|high|high|inherit\n' > "$TMP/c/run/duet-setup"
  printf 'codex\n' > "$TMP/c/run/round-1-backend.txt"
  printf 'agy xhigh — ok (gemini-4-neon)\n' > "$TMP/c/run/round-1-codex.md.provider"
  _block
}
_seed() { "$SEED" init "$TMP/c/repo/plans/cache.md" "$TMP/c/run" >/dev/null; }
_save() {   # _save <ROUND as the agent would carry it> → RC, $TMP/c/out
  RC=0
  ( export KOJI RUN_DIR="$TMP/c/run" DOCS_PATH="$TMP/c/docs" TOPIC="cache plan" ROUND="$1"
    cd "$TMP/c/repo" && bash "$TMP/step3.sh" ) > "$TMP/c/out" 2>&1 || RC=$?
}
_plan() { cat "$TMP/c/repo/plans/cache.md"; }

test_a_seed_locked_unchanged_keeps_its_bytes_and_keys() {
  _case; _seed
  cp "$TMP/c/run/seed-body.md" "$TMP/c/body.orig"
  _save 1
  assert_exit 0 "$RC"
  assert_file_contains "(revised in place)" "$TMP/c/out"
  assert_contains "status: locked" "$(_plan)" "the seed's own keys stay"
  assert_contains "duet-note: revised from a saved plan" "$(_plan)"
  python3 -I -c 'import sys; sys.exit(0 if open(sys.argv[1],"rb").read().endswith(open(sys.argv[2],"rb").read()) else 1)' \
    "$TMP/c/repo/plans/cache.md" "$TMP/c/body.orig" && _ok || _fail "the unchanged body was rewritten"
}

test_a_deadlock_saves_the_last_real_draft_not_an_empty_body() {
  # At a deadlock ROUND is past the limit: round-3-claude.md does not exist.
  _case; _seed
  printf '# Cache plan\n\nRevised in round 2.\n\nVERDICT: PARTIAL: a gap\n' > "$TMP/c/run/round-2-claude.md"
  _save 3
  assert_exit 0 "$RC"
  assert_contains "Revised in round 2." "$(_plan)"
  assert_not_contains "VERDICT" "$(_plan)" "the vote is stripped"
  assert_contains "duet-rounds: 2" "$(_plan)" "the round the plan came from"
}

test_option_two_saves_the_chosen_version() {
  _case; _seed
  printf '# Cache plan\n\nThe reviewer version.\n' > "$TMP/c/run/final-body.md"
  _save 2
  assert_contains "The reviewer version." "$(_plan)"
}

test_an_empty_option_two_version_fails_instead_of_saving_the_draft() {
  _case; _seed
  printf '# Cache plan\n\nThe author draft.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  : > "$TMP/c/run/final-body.md"
  local before; before=$(_plan)
  _save 3
  assert_exit 1 "$RC"
  assert_file_contains "SAVE FAILED: no plan body to save" "$TMP/c/out"
  assert_eq "$before" "$(_plan)" "the saved plan is untouched"
  if [ -e "$TMP/c/run/keep" ]; then _ok; else _fail "the run dir is not kept"; fi
}

test_a_new_plan_past_the_limit_saves_its_last_draft() {
  _case
  printf '# One\n\nV1.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-1-claude.md"
  printf '# Two\n\nV2.\n\nVERDICT: DISAGREE: x\n' > "$TMP/c/run/round-2-claude.md"
  _save 3
  assert_exit 0 "$RC"
  assert_file_contains "SAVED: $TMP/c/docs/plans/cache-plan.md" "$TMP/c/out"
  assert_file_contains "V2." "$TMP/c/docs/plans/cache-plan.md"
  assert_eq "---" "$(head -n1 "$TMP/c/docs/plans/cache-plan.md")"
}

test_an_empty_draft_is_never_saved() {
  _case
  printf 'VERDICT: AGREE\n' > "$TMP/c/run/round-1-claude.md"
  _save 1
  assert_exit 1 "$RC"
  assert_file_contains "SAVE FAILED: no plan body to save" "$TMP/c/out"
  if [ -e "$TMP/c/docs/plans" ]; then _fail "a plan file was written"; else _ok; fi
}

test_a_seed_edited_during_the_run_gets_a_sidecar() {
  _case; _seed
  printf 'user edit\n' >> "$TMP/c/repo/plans/cache.md"
  printf '# Cache plan\n\nRevised.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  _save 2
  assert_exit 0 "$RC"
  assert_file_contains "cache.duet.md (⚠ the plan changed during this run" "$TMP/c/out"
  assert_contains "user edit" "$(_plan)" "the edited plan is untouched"
}

test_the_block_runs_this_checkout_s_helpers() {
  _case
  assert_file_not_contains "~/.claude/skills/koji/" "$TMP/step3.sh" "no installed path left"
  assert_file_contains '"$KOJI"/bin/koji-plan-seed writeback' "$TMP/step3.sh" "a quoted reference: a checkout path with spaces still works"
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
  _save 1
  assert_exit 0 "$RC"
  assert_contains "duet-outside: r1=agy xhigh + codex high" "$(_plan)"
  assert_contains "both outside voices" "$(_plan)"
  _plain_yaml "$TMP/c/repo/plans/cache.md" && _ok || _fail "a front-matter value holds ': '"
}

test_a_skipped_or_duplicate_second_critic_keeps_the_yaml_plain() {
  local rec
  for rec in "skipped — codex QUOTA" "skipped — duplicate of the main slot (it fell back to codex)" "skipped — codex timed out earlier in this run"; do
    _case; _pair "$rec"
    printf '# Plan\n\nV1.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-1-claude.md"
    _save 1
    assert_exit 0 "$RC" "$rec"
    assert_contains "(+codex $rec)" "$(cat "$TMP/c/docs/plans/cache-plan.md")" "$rec"
    _plain_yaml "$TMP/c/docs/plans/cache-plan.md" && _ok || _fail "a front-matter value holds ': ' ($rec)"
  done
}

test_open_notes_are_saved_with_the_plan() {
  _case
  printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-3-claude.md"
  printf 'Fine overall.\n\nVERDICT: PARTIAL: name the owner of step 2\n' > "$TMP/c/run/round-3-codex.md"
  printf 'codex\n' > "$TMP/c/run/round-3-backend.txt"
  _save 3
  assert_exit 0 "$RC" "$(cat "$TMP/c/out")"
  local saved; saved=$(cat "$TMP/c/docs/plans/"*.md 2>/dev/null)
  assert_contains "## Open notes" "$saved"
  assert_contains "- reviewer: name the owner of step 2" "$saved"
  assert_not_contains "VERDICT" "$saved" "no vote in the saved plan"
  assert_contains "### Open critique: reviewer" "$saved" "Step 5 deletes the run dir: the critique goes with the plan"
  assert_contains "> Fine overall." "$saved"
}

test_origin_session_is_the_local_date() {
  # Two zones 26 hours apart never share a date; `date -u` gave both the same one.
  local a b
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-1-claude.md"
  TZ=AAA-14 _save 1; a=$(grep -h '^origin-session:' "$TMP/c/docs/plans/"*.md)
  _case; printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-1-claude.md"
  TZ=AAA12 _save 1; b=$(grep -h '^origin-session:' "$TMP/c/docs/plans/"*.md)
  # POSIX zone strings: a zone NAME needs tzdata, and reads as UTC without it.
  assert_eq "origin-session: $(TZ=AAA-14 date +%Y-%m-%d)" "$a" "UTC+14"
  assert_eq "origin-session: $(TZ=AAA12 date +%Y-%m-%d)" "$b" "UTC-12"
  if [ "$a" != "$b" ]; then _ok; else _fail "both zones got $a: the date is not local"; fi
}

test_an_unattended_deadlock_is_named_in_the_plan() {
  _case
  printf '# New plan\n\nStep one.\n\nVERDICT: PARTIAL: my doubt\n' > "$TMP/c/run/round-2-claude.md"
  printf 'Step 2 has no owner.\n\nVERDICT: DISAGREE: no owner\n' > "$TMP/c/run/round-2-codex.md"
  printf 'codex\n' > "$TMP/c/run/round-2-backend.txt"
  : > "$TMP/c/run/no-consensus"
  _save 3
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
  printf 'claude+codex-final\n' > "$TMP/c/run/round-2-backend.txt"
  : > "$TMP/c/run/no-consensus"
  _save 3
  assert_exit 0 "$RC" "$(cat "$TMP/c/out")"
  local saved; saved=$(cat "$TMP/c/docs/plans/"*.md 2>/dev/null)
  assert_contains "locked without consensus (unattended), no outside verdict at the lock gate" "$saved"
  assert_contains "r2=claude" "$saved"
  assert_not_contains "codex-final" "$saved" "the header claims no gate that never answered"
  # A gate that did answer keeps its record.
  _case
  printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf 'claude+codex-final\n' > "$TMP/c/run/round-2-backend.txt"
  printf 'Good.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-codex.md"
  printf 'codex high — ok\n' > "$TMP/c/run/round-2-codex.md.provider"
  _save 2
  saved=$(cat "$TMP/c/docs/plans/"*.md 2>/dev/null)
  assert_contains "r2=claude+codex-final" "$saved"
  assert_contains "r2=codex high" "$saved" "the outside record still reads the provider"
  # ERROR or TIMEOUT at the gate: koji wrote the slot's DISAGREE, no provider answered.
  _case
  printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-2-claude.md"
  printf 'claude+codex-final\n' > "$TMP/c/run/round-2-backend.txt"
  printf 'VERDICT: DISAGREE: outside voice ERROR at the lock gate\n' > "$TMP/c/run/round-2-codex.md"
  printf 'none - — codex: exit 1\n' > "$TMP/c/run/round-2-codex.md.provider"
  _save 3
  saved=$(cat "$TMP/c/docs/plans/"*.md 2>/dev/null)
  assert_not_contains "codex-final" "$saved" "a gate no provider answered is not claimed"
  assert_contains "r2=none" "$saved"
  assert_contains "- reviewer: outside voice ERROR at the lock gate" "$saved" "the open note names the failure"
}

test_open_notes_read_any_verdict_shape() {
  _case
  printf '# New plan\n\nStep one.\n\nVERDICT: AGREE\n' > "$TMP/c/run/round-3-claude.md"
  printf 'Fine.\n\n**VERDICT: PARTIAL**: name the owner\n\nThanks.\n' > "$TMP/c/run/round-3-codex.md"
  printf 'Points above.\n\nVERDICT: PARTIAL.\n' > "$TMP/c/run/round-3-claude-critique.md"
  mkdir -p "$TMP/c/run/outside2"; printf 'VERDICT: PARTIAL: guard close()\n' > "$TMP/c/run/outside2/round-3.md"
  printf 'codex\n' > "$TMP/c/run/round-3-backend.txt"
  _save 3
  assert_exit 0 "$RC" "$(cat "$TMP/c/out")"
  local saved; saved=$(cat "$TMP/c/docs/plans/"*.md 2>/dev/null)
  assert_contains "- reviewer: name the owner" "$saved" "a decorated line, not the last line"
  assert_contains "- Claude critic: no reason on its verdict line" "$saved" "a bare PARTIAL still leaves a note"
  assert_contains "- second outside critic: guard close()" "$saved" "the reason keeps its own punctuation"
}
