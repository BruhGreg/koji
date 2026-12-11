#!/usr/bin/env bash
# tests/cases/duet-impl-loop.sh — /duet-impl's review loops, run from the
# skill's own text: a gate's fix review (2c, 2d) and the final review's one fix
# round (Step 3c). The bash blocks are cut out of duet-impl/SKILL.md.

SKILL="$KOJI/duet-impl/SKILL.md"
KL="$KOJI/bin/koji-loop"

_cut() {   # _cut <heading> <nth bash block after it, from 1> <out>
  python3 -I - "$SKILL" "$1" "$2" "$3" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index(sys.argv[2])
for _ in range(int(sys.argv[3])):
    j = s.index("```bash", i) + len("```bash\n"); k = s.index("\n```", j); i = k + 4
b = s[j:k].replace("~/.claude/skills/koji/", '"$KOJI"/')
b = b.replace('VERDICT_JSON="<Output JSON path captured from /duet-review\'s Step 6 summary>"', 'VERDICT_JSON="$TEST_VERDICT"')
open(sys.argv[4], "w").write(b + "\n")
PY
}
_repo() {   # a project with one commit; START is its sha
  P="$TMP/proj"; rm -rf "$P" "$TMP/run"; mkdir -p "$P" "$TMP/run"
  ( cd "$P" && git init -q && printf 'line one\n' > a.txt && git add . \
    && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm start )
  START=$(git -C "$P" rev-parse HEAD)
  printf 'codex|high|high|inherit\n' > "$TMP/run/duet-setup"
  printf '1\n' > "$TMP/run/retries"
  printf 'Review this gate.\n' > "$TMP/run/gate-g1-phase.md"   # 2b writes it
}
_run() {   # _run <script> — the block's inputs, as an agent re-substitutes them
  RC=0
  ( export KOJI RUN_DIR="$TMP/run" PROJECT_ROOT="$P" gate_id=g1 gate_name=g1 SEGMENT_START_SHA="$START" \
      TEST_VERDICT="$TMP/run/verdict.json" CHOICE="${CHOICE:-apply}"
    cd "$P" && bash "$1" ) > "$TMP/out" 2>&1 || RC=$?
}

test_gate_retry_writes_the_fix_review_inputs() {
  _repo; _cut "### 2d. Decide PASS / FIX / DEFER" 1 "$TMP/2d.sh"
  printf 'line two\n' >> "$P/a.txt"
  ( cd "$P" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/run/gate-g1-attempt-0.tree" >/dev/null )
  "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'codex\n' > "$TMP/run/gate-g1-attempt-0-backend.txt"
  printf '[{"severity":"high","file":"a.txt","line":2,"category":"bug","description":"line two is wrong"},{"severity":"medium","file":"a.txt","line":1,"category":"perf","description":"not fixed"},{"severity":"medium","file":"a.txt","line":1,"category":"style","description":"a comment with history"}]' > "$TMP/run/findings-g1-attempt-0.json"
  _run "$TMP/2d.sh"
  assert_file_contains "attempting fix (retry 1/1)" "$TMP/out"
  assert_file_contains "gate-g1-attempt-1.prior.json" "$TMP/out" "the echo names the list to fix"
  assert_file_not_contains "not fixed" "$TMP/run/gate-g1-attempt-1.prior.json" "a perf MEDIUM is not fixed in the round"
  assert_file_contains "a comment with history" "$TMP/run/gate-g1-attempt-1.prior.json" "a style MEDIUM is fixed with the HIGHs"
  assert_eq 1 "$("$KL" get "$TMP/run" gate-g1 round)" "the attempt advanced on disk"
  assert_eq "$(cat "$TMP/run/gate-g1-attempt-0.tree")" "$(cat "$TMP/run/gate-g1-attempt-1.base")" "the fix review diffs from the reviewed tree"
  assert_file_contains "line two is wrong" "$TMP/run/gate-g1-attempt-1.prior.json"
  # attempt 1 still finds a HIGH: the budget is spent
  printf 'codex\n' > "$TMP/run/gate-g1-attempt-1-backend.txt"
  cp "$TMP/run/findings-g1-attempt-0.json" "$TMP/run/findings-g1-attempt-1.json"
  _run "$TMP/2d.sh"
  assert_file_contains "retry budget exhausted, consulting" "$TMP/out"
}

_after() {   # _after <gate_id> — "After the consult" for that gate's deferred HIGH
  ( cd "$P" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/run/gate-$1-attempt-0.tree" >/dev/null )
  "$KL" start "$TMP/run" "gate-$1" gate 0
  printf '[{"severity":"high","file":"a.txt","line":1,"category":"bug","description":"still wrong"}]' > "$TMP/run/findings-$1-attempt-0.json"
  ( export KOJI RUN_DIR="$TMP/run" PROJECT_ROOT="$P" gate_id="$1" gate_name="$1" SEGMENT_START_SHA="$START"
    cd "$P" && bash "$TMP/after.sh" ) > "$TMP/out" 2>&1
}

test_a_deferred_high_gets_its_consult_guidance_but_not_in_step_3c() {
  _repo; _cut "### 2d. Decide PASS / FIX / DEFER" 2 "$TMP/after.sh"
  for g in g1 final-fixes-api-123 final-fixes-1; do
    printf '[{"fingerprint":"a.txt:1:bug","verdict":"RECONFIRM","guidance":"guard the empty line"},{"fingerprint":"b.txt:2:race","verdict":"RECONFIRM","guidance":"not deferred here"}]' \
      > "$TMP/run/gate-$g-attempt-0-consult-codex.json"
  done
  _after g1
  assert_file_contains "recording 1 unresolved high finding(s) as deferred" "$TMP/out"
  assert_file_contains "  - a.txt:1:bug: guard the empty line" "$TMP/out"
  assert_file_not_contains "not deferred here" "$TMP/out" "only this gate's deferred HIGHs"
  [ -s "$TMP/run/gate-g1-snapshot.txt" ]; assert_exit 0 $? "the snapshot is written"
  _after final-fixes-api-123
  assert_file_contains "guard the empty line" "$TMP/out" "a checkpoint whose name starts like Step 3c's"
  _after final-fixes-1
  assert_file_contains "recording 1 unresolved high finding(s) as deferred" "$TMP/out"
  assert_file_not_contains "consult guidance" "$TMP/out" "Step 3c's arbiter rules there"
  rm "$TMP/run/gate-g1-attempt-0-consult-codex.json"   # a failed consult: reconfirmed, no guidance
  _after g1
  assert_file_not_contains "consult guidance" "$TMP/out" "no guidance, nothing to apply"
}

test_an_embedded_review_never_asks_to_apply() {
  # /duet-review's Step 5 runs in a fresh shell, hours after Step 1 wrote the marker.
  _repo; SKILL="$KOJI/duet-review/SKILL.md" _cut "**Then, and only after that gate has passed" 1 "$TMP/r5.sh"
  : > "$TMP/run/no-auto-apply"
  _run "$TMP/r5.sh"
  assert_file_contains "skipping the apply prompt" "$TMP/out"
  rm "$TMP/run/no-auto-apply"
  _run "$TMP/r5.sh"
  assert_file_not_contains "skipping the apply prompt" "$TMP/out"
}

test_fix_review_prompt_holds_only_the_fix_and_the_earlier_findings() {
  _repo; _cut "### 2c. Gate review at this gate (background)" 1 "$TMP/2c.sh"
  printf 'line two\n' >> "$P/a.txt"
  ( cd "$P" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/run/gate-g1-attempt-0.tree" >/dev/null )
  "$KL" start "$TMP/run" gate-g1 gate 1; "$KL" next "$TMP/run" gate-g1 >/dev/null
  cp "$TMP/run/gate-g1-attempt-0.tree" "$TMP/run/gate-g1-attempt-1.base"
  printf '[{"severity":"high","file":"a.txt","line":2,"category":"bug","description":"line two is wrong"},{"severity":"medium","file":"a.txt","line":1,"category":"style","description":"a medium the owner sent back"}]' \
    > "$TMP/run/gate-g1-attempt-1.prior.json"
  printf 'line 2, fixed\n' > "$P/fix.txt"
  _run "$TMP/2c.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "fix.txt" "$TMP/run/diff-g1-attempt-1.patch"
  assert_file_not_contains "+line two" "$TMP/run/diff-g1-attempt-1.patch" "the reviewed change is not shown again"
  assert_file_contains "Review this gate." "$TMP/run/prompt-g1-attempt-1.txt"
  assert_file_contains "FIX REVIEW." "$TMP/run/prompt-g1-attempt-1.txt"
  assert_file_contains "- [high] a.txt:2:bug: line two is wrong" "$TMP/run/prompt-g1-attempt-1.txt"
  assert_file_contains "- [medium] a.txt:1:style: a medium the owner sent back" "$TMP/run/prompt-g1-attempt-1.txt" "every fixed finding is listed"
  assert_file_not_contains "appends this section" "$TMP/run/prompt-g1-attempt-1.txt" "the note to maintainers stays out"
  # an empty phase file stops a fix review too, before any leg is chosen
  rm -f "$TMP/run/prompt-g1-attempt-1.txt" "$TMP/run/gate-g1-attempt-1-backend.txt"
  : > "$TMP/run/gate-g1-phase.md"
  _run "$TMP/2c.sh"
  assert_exit 1 "$RC"
  assert_file_contains "missing or empty" "$TMP/out"
  [ ! -e "$TMP/run/prompt-g1-attempt-1.txt" ]; assert_exit 0 $? "no prompt is written"
}

test_first_attempt_is_a_full_segment_review() {
  _repo; _cut "### 2c. Gate review at this gate (background)" 1 "$TMP/2c.sh"
  printf 'line two\n' >> "$P/a.txt"
  _run "$TMP/2c.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq 0 "$("$KL" get "$TMP/run" gate-g1 round)" "2c started the loop"
  assert_file_contains "+line two" "$TMP/run/diff-g1-attempt-0.patch"
  assert_file_not_contains "FIX REVIEW." "$TMP/run/prompt-g1-attempt-0.txt"
}

_reviewed() {   # _reviewed <round> — that round's fix review checked the tree as it is now
  ( cd "$P" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/run/gate-final-fixes-$1-attempt-0.tree" >/dev/null )
}
_final_fixture() {
  _repo
  printf 'tree HEAD\n' > "$TMP/run/final.tree"
  cat > "$TMP/run/verdict.json" <<'JSON'
{"verdict": "REJECT",
 "high_consensus": [{"severity":"high","file":"a.txt","line":1,"category":"bug","description":"h1"}],
 "high_contested": [{"severity":"high","file":"b.txt","line":2,"category":"race","description":"h2"}],
 "medium": [{"severity":"medium","file":"c.txt","line":3,"category":"perf","description":"m1"}], "low": []}
JSON
  for n in 1 2 3 4; do _cut "### Step 3c — One fix round" "$n" "$TMP/3c-$n.sh"; done
}

test_final_round_one_fixes_the_highs_with_one_review() {
  _final_fixture
  _run "$TMP/3c-1.sh"
  assert_file_contains "fix 2 finding(s), then ONE review of the fixes as gate 'final-fixes-1'" "$TMP/out"
  assert_eq 2 "$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$TMP/run/gate-final-fixes-1-attempt-0.prior.json")"
  assert_eq "tree HEAD" "$(cat "$TMP/run/gate-final-fixes-1-attempt-0.base")"
  assert_eq 0 "$("$KL" get "$TMP/run" gate-final-fixes-1 limit)" "one review, no retry"
}

test_final_pass_has_nothing_to_fix() {
  _final_fixture
  printf '{"verdict":"PASS","high_consensus":[],"high_contested":[],"medium":[],"low":[]}' > "$TMP/run/verdict.json"
  _run "$TMP/3c-1.sh"
  assert_file_contains "nothing to fix" "$TMP/out"
  [ ! -e "$TMP/run/gate-final-fixes-1-attempt-0.base" ]; assert_exit 0 $? "no fix review is armed"
}

test_final_open_findings_rulings_and_record() {
  _final_fixture
  _run "$TMP/3c-1.sh"
  _reviewed 1
  printf '[{"severity":"high","file":"d.txt","line":4,"category":"bug","description":"h3"},{"severity":"medium","file":"c.txt","line":3,"category":"perf","description":"m1 again"}]' \
    > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  _run "$TMP/3c-2.sh"
  assert_file_contains "2 open finding(s)" "$TMP/out" "m1 and h3; the repeat of m1 is folded"
  printf '[{"fingerprint":"c.txt:3:perf","ruling":"accept","reason":"cold path"},{"fingerprint":"d.txt:4:bug","ruling":"fix","reason":"one line","fix":"guard it"}]' \
    > "$TMP/run/arbiter-1.json"
  _run "$TMP/3c-3.sh"
  assert_file_contains "- [accept] medium c.txt:3:perf: m1 (cold path)" "$TMP/out"
  assert_file_contains "- [fix] high d.txt:4:bug: h3 (one line)" "$TMP/out"
  assert_file_not_contains "Unattended run" "$TMP/out" "an attended run is asked"
  CHOICE=apply _run "$TMP/3c-4.sh"
  assert_file_contains "accepted risk" "$TMP/run/final-fixes.md"
  assert_file_contains "applied, not reviewed" "$TMP/run/final-fixes.md"
  assert_eq "PASS after 1 fix round(s)" "$(cat "$TMP/run/final-result")" "no HIGH left open"
  [ ! -e "$TMP/run/deferred-findings.md" ]; assert_exit 0 $? "gate deferrals stay HIGH-only"
  CHOICE=as-is _run "$TMP/3c-4.sh"
  assert_eq "REJECT" "$(cat "$TMP/run/final-result")" "an unapplied HIGH stays open"
}

test_final_unattended_run_takes_option_one_and_says_so() {
  _final_fixture
  _run "$TMP/3c-1.sh"
  _reviewed 1
  printf '[{"severity":"high","file":"d.txt","line":4,"category":"bug","description":"h3"}]' > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  _run "$TMP/3c-2.sh"
  printf '[{"fingerprint":"d.txt:4:bug","ruling":"fix","reason":"one line","fix":"guard it"}]' > "$TMP/run/arbiter-1.json"
  : > "$TMP/run/unattended"
  _run "$TMP/3c-3.sh"
  assert_file_contains "Unattended run: do not ask — take option 1, then Record with CHOICE=apply" "$TMP/out"
  CHOICE=apply _run "$TMP/3c-4.sh"
  assert_eq "PASS after 1 fix round(s) (unattended: no question asked)" "$(cat "$TMP/run/final-result")"
}

test_final_stale_review_fixes_nothing() {
  _final_fixture
  python3 -c 'import json,sys; v=json.load(open(sys.argv[1])); v["snapshot_stale"]=True; json.dump(v,open(sys.argv[1],"w"))' "$TMP/run/verdict.json"
  _run "$TMP/3c-1.sh"
  assert_exit 1 "$RC"
  assert_file_contains "STALE" "$TMP/out"
  [ ! -e "$TMP/run/gate-final-fixes-1-attempt-0.base" ]; assert_exit 0 $? "no fix review is armed"
}

test_final_second_round_after_a_round_with_nothing_to_fix() {
  _final_fixture
  printf '{"verdict":"PASS-WITH-NOTES","high_consensus":[],"high_contested":[],"medium":[{"severity":"medium","file":"c.txt","line":3,"category":"perf","description":"m1"}],"low":[]}' > "$TMP/run/verdict.json"
  _run "$TMP/3c-1.sh"
  _run "$TMP/3c-2.sh"
  printf '[{"fingerprint":"c.txt:3:perf","ruling":"fix","reason":"small","fix":"cache it"}]' > "$TMP/run/arbiter-1.json"
  _run "$TMP/3c-3.sh"
  "$KL" next "$TMP/run" final >/dev/null
  _run "$TMP/3c-1.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "tree HEAD" "$(cat "$TMP/run/gate-final-fixes-2-attempt-0.base")" "no round-1 review: the final review's tree"
}

test_final_record_keeps_earlier_rounds_rulings() {
  _final_fixture
  _run "$TMP/3c-1.sh"
  _reviewed 1
  printf '[{"severity":"high","file":"d.txt","line":4,"category":"bug","description":"h3"}]' > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  _run "$TMP/3c-2.sh"
  printf '[{"fingerprint":"c.txt:3:perf","ruling":"accept","reason":"cold path"}]' > "$TMP/run/arbiter-1.json"
  _run "$TMP/3c-3.sh"
  "$KL" next "$TMP/run" final >/dev/null
  _run "$TMP/3c-1.sh"
  _reviewed 2
  printf '[]' > "$TMP/run/findings-final-fixes-2-attempt-0.json"
  _run "$TMP/3c-2.sh"
  assert_file_contains "0 open finding(s)" "$TMP/out"
  CHOICE=as-is _run "$TMP/3c-4.sh"
  assert_file_contains "round 1 \`c.txt:3:perf\` [medium] accepted risk" "$TMP/run/final-fixes.md"
  assert_file_not_contains "d.txt:4:bug" "$TMP/run/final-fixes.md" "fixed in round 2, reviewed clean"
  assert_eq "PASS after 2 fix round(s)" "$(cat "$TMP/run/final-result")"
}

test_final_confirm_archive_reaches_the_open_list() {
  _final_fixture
  _run "$TMP/3c-1.sh"
  _reviewed 1
  printf '[]' > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  printf '[{"severity":"medium","file":"e.txt","line":5,"category":"style","description":"claude saw it"}]' > "$TMP/run/findings-final-fixes-1-attempt-0-claude.json"
  printf 'claude+codex-confirm\n' > "$TMP/run/gate-final-fixes-1-attempt-0-backend.txt"
  _run "$TMP/3c-2.sh"
  assert_file_contains "e.txt:5:style" "$TMP/run/final-open-1.json"
}

test_final_unreviewed_fixes_stay_open_as_a_high() {
  _final_fixture
  _run "$TMP/3c-1.sh"
  _run "$TMP/3c-2.sh"
  assert_file_contains "2 open finding(s)" "$TMP/out" "the medium, and the unreviewed fixes"
  assert_file_contains "the review of the fixes did not run" "$TMP/run/final-open-1.json"
  CHOICE=as-is _run "$TMP/3c-4.sh"
  assert_eq "REJECT" "$(cat "$TMP/run/final-result")" "never a PASS on unreviewed fixes"
  printf '[{"fingerprint":"final fixes 1:0:unreviewed","ruling":"accept","reason":"small fixes"},{"fingerprint":"c.txt:3:perf","ruling":"accept","reason":"cold path"}]' \
    > "$TMP/run/arbiter-1.json"
  _run "$TMP/3c-3.sh"
  CHOICE=apply _run "$TMP/3c-4.sh"
  assert_eq "PASS after 1 fix round(s)" "$(cat "$TMP/run/final-result")" "the owner saw the arbiter accept them"
  : > "$TMP/run/unattended"
  CHOICE=apply _run "$TMP/3c-4.sh"
  assert_eq "REJECT (unattended: no question asked)" "$(cat "$TMP/run/final-result")" "no one chose to ship them"
}

test_final_a_failed_step_stops_the_record() {
  _final_fixture
  _run "$TMP/3c-1.sh"; _run "$TMP/3c-2.sh"
  printf '{not json' > "$TMP/run/arbiter-1.json"
  : > "$TMP/run/unattended"
  _run "$TMP/3c-3.sh"
  assert_ne 0 "$RC" "a failed merge is not hidden by the unattended line"
  rm "$TMP/run/final-open-1.json"
  CHOICE=apply _run "$TMP/3c-4.sh"
  assert_ne 0 "$RC" "no open-findings file for the round: no verdict"
  [ ! -e "$TMP/run/final-result" ]; assert_exit 0 $? "nothing recorded"
}

test_final_tree_moved_after_the_fix_review_stays_open() {
  _final_fixture
  _run "$TMP/3c-1.sh"
  _reviewed 1
  printf '[]' > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  printf 'moved\n' >> "$P/a.txt"
  _run "$TMP/3c-2.sh"
  assert_file_contains "the tree changed after the review of the fixes" "$TMP/run/final-open-1.json"
}

test_final_a_reconfirmed_high_outranks_the_same_medium() {
  _final_fixture
  _run "$TMP/3c-1.sh"
  _reviewed 1
  printf '[{"severity":"high","file":"c.txt","line":3,"category":"perf","description":"worse now"}]' > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  _run "$TMP/3c-2.sh"
  assert_file_contains "worse now" "$TMP/run/final-open-1.json"
  assert_file_not_contains '"m1"' "$TMP/run/final-open-1.json"
}

test_final_clean_run_records_nothing() {
  _final_fixture
  printf '{"verdict":"PASS","high_consensus":[],"high_contested":[],"medium":[],"low":[]}' > "$TMP/run/verdict.json"
  _run "$TMP/3c-1.sh"; _run "$TMP/3c-2.sh"
  CHOICE=as-is _run "$TMP/3c-4.sh"
  assert_file_contains "verdict stands" "$TMP/out"
  [ ! -e "$TMP/run/final-result" ]; assert_exit 0 $? "no final-result: Step 4 reads the review's PASS"
}

test_final_second_round_takes_what_was_not_accepted() {
  _final_fixture
  _run "$TMP/3c-1.sh"
  _reviewed 1
  printf '[{"severity":"high","file":"d.txt","line":4,"category":"bug","description":"h3"}]' > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  _run "$TMP/3c-2.sh"
  printf '[{"fingerprint":"c.txt:3:perf","ruling":"accept","reason":"cold path"}]' > "$TMP/run/arbiter-1.json"
  _run "$TMP/3c-3.sh"
  "$KL" next "$TMP/run" final >/dev/null
  _run "$TMP/3c-1.sh"
  assert_file_contains "round 2: fix 1 finding(s)" "$TMP/out" "the accepted medium stays out"
  assert_eq "$(cat "$TMP/run/gate-final-fixes-1-attempt-0.tree")" "$(cat "$TMP/run/gate-final-fixes-2-attempt-0.base")" "diffs from the last reviewed tree"
}

test_confirm_reentry_takes_an_empty_patch() {
  _repo; _cut "### 2c. Gate review at this gate (background)" 1 "$TMP/2c.sh"
  "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'claude+codex-confirm\n' > "$TMP/run/gate-g1-attempt-0-backend.txt"
  : > "$TMP/run/diff-g1-attempt-0.patch"                     # a segment that changed nothing git sees
  printf 'Review this gate.\n' > "$TMP/run/prompt-g1-attempt-0.txt"
  printf '[]' > "$TMP/run/findings-g1-attempt-0-claude.json"
  _run "$TMP/2c.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "leg = codex" "$TMP/out" "the confirm runs on the same empty patch"
}

test_fix_list_reads_the_verdict_and_the_claude_archive() {
  _repo; _cut "### 2d. Decide PASS / FIX / DEFER" 1 "$TMP/2d.sh"
  ( cd "$P" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/run/gate-g1-attempt-0.tree" >/dev/null )
  "$KL" start "$TMP/run" gate-g1 gate 1
  # both: the slot holds the HIGHs, the merged verdict the MEDIUMs
  printf 'both|high|high|inherit\n' > "$TMP/run/duet-setup"; printf 'both\n' > "$TMP/run/gate-g1-attempt-0-backend.txt"
  printf '[{"severity":"high","file":"a.txt","line":1,"category":"bug","description":"h1"}]' > "$TMP/run/findings-g1-attempt-0.json"
  printf '{"medium":[{"severity":"medium","file":"a.txt","line":3,"category":"style","description":"from the verdict"},{"severity":"medium","file":"a.txt","line":4,"category":"perf","description":"left for later"}]}' \
    > "$TMP/run/gate-g1-attempt-0-verdict.json"
  _run "$TMP/2d.sh"
  assert_file_contains "from the verdict" "$TMP/run/gate-g1-attempt-1.prior.json"
  assert_file_not_contains "left for later" "$TMP/run/gate-g1-attempt-1.prior.json"
  # a confirm: Claude's archive holds its MEDIUMs; one fingerprint is listed once
  _repo; ( cd "$P" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/run/gate-g1-attempt-0.tree" >/dev/null )
  "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'claude-then-codex|high|high|inherit\n' > "$TMP/run/duet-setup"; printf 'claude+codex-confirm\n' > "$TMP/run/gate-g1-attempt-0-backend.txt"
  printf '[{"severity":"high","file":"a.txt","line":1,"category":"bug","description":"h1"},{"severity":"medium","file":"a.txt","line":3,"category":"style","description":"codex saw it"}]' > "$TMP/run/findings-g1-attempt-0.json"
  printf '[{"severity":"medium","file":"a.txt","line":3,"category":"style","description":"claude saw it"},{"severity":"medium","file":"a.txt","line":5,"category":"style","description":"only claude"}]' \
    > "$TMP/run/findings-g1-attempt-0-claude.json"
  _run "$TMP/2d.sh"
  assert_eq 3 "$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$TMP/run/gate-g1-attempt-1.prior.json")" "h1, a.txt:3 once, a.txt:5"
  assert_file_contains "only claude" "$TMP/run/gate-g1-attempt-1.prior.json"
}

test_final_round_one_fixes_the_agreed_mediums_too() {
  _final_fixture
  python3 - "$TMP/run/verdict.json" <<'PY'
import json, sys
v = json.load(open(sys.argv[1]))
v['medium'].append({"severity": "medium", "file": "e.txt", "line": 5, "category": "perf", "description": "m2", "agreed_by": ["claude", "codex"]})
json.dump(v, open(sys.argv[1], 'w'))
PY
  _run "$TMP/3c-1.sh"
  assert_file_contains "fix 3 finding(s)" "$TMP/out" "two HIGHs and the agreed MEDIUM"
  assert_file_contains '"m2"' "$TMP/run/gate-final-fixes-1-attempt-0.prior.json"
  assert_file_not_contains '"m1"' "$TMP/run/gate-final-fixes-1-attempt-0.prior.json" "one reviewer's MEDIUM goes to the arbiter"
  assert_file_contains "final review" "$TMP/run/gate-final-fixes-1-phase.md" "step 1 writes the fix review's phase file"
  _reviewed 1
  printf '[]' > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  _run "$TMP/3c-2.sh"
  assert_file_contains "1 open finding(s)" "$TMP/out" "m1 only: m2 was fixed and its fix reviewed"
}
