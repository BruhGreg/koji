#!/usr/bin/env bash
# tests/cases/duet-impl-loop.sh — /duet-impl's review loops: a gate's fix review
# (2c, 2d: koji-gate) and the final review's one fix round (Step 3c: koji-final).

SKILL="$KOJI/duet-impl/SKILL.md"
KL="$KOJI/bin/koji-loop"
C2="### 2c. Gate review at this gate (background)"; D2="### 2d. Decide PASS / FIX / DEFER"

_cut() {   # _cut <heading> <nth step of it, from 1> <out> — the step of koji-gate or koji-final, as a script
  case "$1:$2" in
    "$C2:1") _gate_step "$3" prepare ;;
    "$C2:2") _gate_step "$3" call '"$LEG"' ;;
    "$C2:3") _gate_step "$3" shown ;;
    "$C2:6") _gate_step "$3" merge ;;
    "$D2:1") _gate_step "$3" decide ;;
    "$D2:2") _gate_step "$3" after-consult ;;
    "$D2:3") _gate_step "$3" consult-ask ;;
    "$D2:4") _gate_step "$3" consult-call ;;
    "$D2:5") _gate_step "$3" shown ;;
    "### Step 3b — Final:1") _gate_step "$3" bind ;;
    "### Step 3b-gate:1") _gate_step "$3" verify ;;
    "### Step 3c — One fix round:1") _gate_step "$3" fix-round ;;
    "### Step 3c — One fix round:2") _gate_step "$3" open ;;
    "### Step 3c — One fix round:3") _gate_step "$3" rulings ;;
    "### Step 3c — One fix round:4") _gate_step "$3" record '"$CHOICE"' ;;
    "If a final fix changes a selected external file:1") _gate_step "$3" verify-extra ;;
    "## Step 4 — Plan reconciliation:1") _gate_step "$3" keep ;;
    "## Step 6 — Report:2") _gate_step "$3" report ;;
    *) echo "no such step: $1 $2" >&2; exit 1 ;;
  esac
}
_repo() {   # a project with one commit; START is its sha
  P="$TMP/proj"; rm -rf "$P" "$TMP/run"; mkdir -p "$P" "$TMP/run"
  # Step 2d also creates a dangling commit with git commit-tree.
  ( cd "$P" && git init -q && git config user.name t && git config user.email t@example.invalid \
    && printf 'line one\n' > a.txt && git add . && git -c commit.gpgsign=false commit -qm start )
  START=$(git -C "$P" rev-parse HEAD)
  printf 'codex|high|high|inherit\n' > "$TMP/run/duet-setup"
  printf '1\n' > "$TMP/run/retries"
  printf 'Review this gate.\n' > "$TMP/run/gate-g1-phase.md"   # 2b writes it
}
_run() {   # _run <script> [VAR=value ...] — the block's inputs, as an agent re-substitutes them
  local script="$1"; shift; RC=0
  ( export KOJI RUN_DIR="$TMP/run" PROJECT_ROOT="$P" gate_id=g1 gate_name=g1 SEGMENT_START_SHA="$START" \
      TEST_VERDICT="$TMP/run/verdict.json" CHOICE="${CHOICE:-apply}"
    [ "$#" = 0 ] || export "$@"
    cd "$P" && bash "$script" ) > "$TMP/out" 2>&1 || RC=$?
}

# What merge writes beside the findings of an attempt: the verdict, here with their mediums.
_merged() {   # _merged <gate id> [attempt]
  python3 -c 'import json,sys; json.dump({"verdict":"PASS","reviewers":["codex"],"yield":{},"low":[],"medium":[f for f in json.load(open(sys.argv[1])) if f["severity"]=="medium"]}, open(sys.argv[2],"w"))' \
    "$TMP/run/findings-$1-attempt-${2:-0}.json" "$TMP/run/gate-$1-attempt-${2:-0}-verdict.json"
}

test_gate_retry_writes_the_fix_review_inputs() {
  _repo; _cut "### 2d. Decide PASS / FIX / DEFER" 1 "$TMP/2d.sh"
  printf 'line two\n' >> "$P/a.txt"
  ( cd "$P" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/run/gate-g1-attempt-0.tree" >/dev/null )
  "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'codex\n' > "$TMP/run/gate-g1-attempt-0-backend.txt"
  printf '[{"severity":"high","file":"a.txt","line":2,"category":"bug","description":"line two is wrong"},{"severity":"medium","file":"a.txt","line":1,"category":"perf","description":"not fixed"},{"severity":"medium","file":"a.txt","line":1,"category":"style","description":"a comment with history"}]' > "$TMP/run/findings-g1-attempt-0.json"
  _run "$TMP/2d.sh"; assert_exit 1 "$RC"; assert_file_contains "has no merged review" "$TMP/out" "a list with no verdict is not a review"; _merged g1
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
  _merged g1 1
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
  _repo; echo '"$KOJI/bin/koji-review" apply-check "$RUN_DIR"' > "$TMP/r5.sh"
  : > "$TMP/run/no-auto-apply"; echo '{"cross_review_required": false, "cross_review_done": false}' > "$TMP/run/verdict.json"
  printf 'root=%s\n' "$P" > "$TMP/run/scope"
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

test_a_fix_review_names_the_files_a_slice_built_ahead_changed_too() {
  local a; _repo; _cut "$C2" 1 "$TMP/2c.sh"; printf 'line two\n' >> "$P/a.txt"
  _run "$TMP/2c.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_file_not_contains "both the lead" "$TMP/out"
  a=$(cd "$P" && "$KOJI/bin/koji-slices" ahead "$TMP/run" g1 next 2>"$TMP/err") || { _fail "$(cat "$TMP/err")"; return; }
  echo ahead >> "$a/a.txt"; echo "the fix" >> "$P/a.txt"
  cp "$TMP/run/gate-g1-attempt-0.tree" "$TMP/run/gate-g1-attempt-1.base"; echo '[]' > "$TMP/run/gate-g1-attempt-1.prior.json"; "$KL" next "$TMP/run" gate-g1 > /dev/null
  _run "$TMP/2c.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_file_contains "⚠ both the lead and the slice $a changed: a.txt" "$TMP/out"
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
 "high_consensus": [{"fingerprint":"a.txt:1:bug","severity":"high","file":"a.txt","line":1,"category":"bug","description":"h1"}],
 "high_contested": [{"fingerprint":"b.txt:2:race","severity":"high","file":"b.txt","line":2,"category":"race","description":"h2"}],
 "medium": [{"fingerprint":"c.txt:3:perf","severity":"medium","file":"c.txt","line":3,"category":"perf","description":"m1"}], "low": []}
JSON
  for n in 1 2 3 4; do _cut "### Step 3c — One fix round" "$n" "$TMP/3c-$n.sh"; done
}

FB="$KOJI/bin/koji-final-bound"
_final_tree() { ( cd "$P" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/run/final.tree" >/dev/null ); }

test_final_review_without_fixes_still_binds_the_result_to_its_tree() {
  _final_fixture; _final_tree
  printf '{"verdict":"PASS-WITH-NOTES","high_consensus":[],"high_contested":[],"medium":[{"fingerprint":"c.txt:3:perf","severity":"medium","file":"c.txt","line":3,"category":"perf","description":"m1"}],"low":[]}' > "$TMP/run/verdict.json"
  _run "$TMP/3c-1.sh"; assert_file_contains "nothing to fix" "$TMP/out"; _run "$TMP/3c-2.sh"
  printf '[{"fingerprint":"c.txt:3:perf","ruling":"accept","reason":"cold path"}]' > "$TMP/run/arbiter-1.json"; _run "$TMP/3c-3.sh"
  cp "$P/a.txt" "$TMP/a.before"; echo unseen >> "$P/a.txt"
  CHOICE=as-is _run "$TMP/3c-4.sh"; assert_exit 1 "$RC"; assert_file_contains "Repeat Step 3b, the final review" "$TMP/out"
  CHOICE=apply _run "$TMP/3c-4.sh"; assert_exit 1 "$RC" "no fix ruling: nothing may move it"
  cp "$TMP/a.before" "$P/a.txt"; CHOICE=as-is _run "$TMP/3c-4.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_eq PASS "$(cat "$TMP/run/final-result")"
  ( cd "$P" && "$KOJI/bin/koji-run-record" receipt "$TMP/run" final-fixes-0 --attempt 0 --tree "$TMP/run/final.tree" --check unit --cmd unit --exit 1 ) >/dev/null
  CHOICE=as-is _run "$TMP/3c-4.sh"; assert_exit 1 "$RC" "a check that failed since"; assert_file_contains "unit: failed" "$TMP/out"
  _cut '### Step 3b — Final' 1 "$TMP/3b.sh"; _run "$TMP/3b.sh" START_SHA="$START" NO_FINAL_REVIEW=; _run "$TMP/3c-1.sh"
  assert_file_contains "unit: failed" "$TMP/out" "no list has it, so the next final review owes it too"; assert_file_contains "fix 1 finding(s)" "$TMP/out"
}

test_final_round_after_accepted_unverified_fixes_can_still_finish() {
  _final_fixture; _final_tree
  _run "$TMP/3c-1.sh"; echo fixed >> "$P/a.txt"; _run "$TMP/3c-2.sh"   # its fix review never ran
  python3 - "$TMP/run" <<'PY'
import json, sys
items = json.load(open(sys.argv[1] + "/final-open-1.json"))
json.dump([{"fingerprint": f["fingerprint"], "ruling": "accept", "reason": "looked at it"} for f in items], open(sys.argv[1] + "/arbiter-1.json", "w"))
PY
  _run "$TMP/3c-3.sh"; "$KL" next "$TMP/run" final >/dev/null; _run "$TMP/3c-1.sh"; assert_file_contains "round 2: nothing to fix" "$TMP/out"
  _run "$TMP/3c-2.sh"; CHOICE=as-is _run "$TMP/3c-4.sh"; assert_exit 0 "$RC" "no reviewed tree to compare with: $(cat "$TMP/out")"
}

test_a_gate_and_the_arbiter_stop_on_an_edited_setup() {
  _repo; _cut "### 2c. Gate review at this gate (background)" 1 "$TMP/2c.sh"; _cut "### 2d. Decide PASS / FIX / DEFER" 1 "$TMP/2d.sh"
  printf 'claude-then-codex|high|high|inherit|one|auto\n' > "$TMP/run/duet-setup"; echo two >> "$P/a.txt"
  ( cd "$P" && "$KOJI/bin/koji-run-record" start "$TMP/run" --skill duet-impl --setup "$TMP/run/duet-setup" ) >/dev/null
  _run "$TMP/2c.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "legs = claude | setup: Claude reviews, outside voice confirms" "$TMP/out"
  # The lead found nothing. With the edited strategy the gate would pass with no outside confirm.
  echo '[]' > "$TMP/run/findings-g1-attempt-0-claude.json"; echo '[]' > "$TMP/run/findings-g1-attempt-0.json"; _merged g1
  cp "$TMP/run/duet-setup" "$TMP/setup"; printf 'codex|high|high|inherit|one|auto\n' > "$TMP/run/duet-setup"
  _run "$TMP/2d.sh"; assert_exit 1 "$RC"; assert_file_contains "setup changed (recorded: claude-then-codex|" "$TMP/out"; assert_file_not_contains "PASS" "$TMP/out"
  _run "$TMP/2c.sh"; assert_exit 1 "$RC"; assert_file_contains "setup changed" "$TMP/out"
  ( cd "$P" && "$KOJI/bin/koji-arbiter" "$TMP/run" 1 "$P" ) > "$TMP/out" 2>&1; assert_exit 1 $?; assert_file_contains "setup changed" "$TMP/out"
  cp "$TMP/setup" "$TMP/run/duet-setup"; _run "$TMP/2d.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_file_contains "the outside voice confirms" "$TMP/out"
  # The gate is over: the next one runs with the reviewers of gate-setup.
  echo "$START" > "$TMP/run/gate-g1-snapshot.txt"; echo 'Review it.' > "$TMP/run/gate-g2-phase.md"
  ( cd "$P" && "$KOJI/bin/koji-run-record" gate-setup "$TMP/run" 'both|max|max|opus|one|none' --reason why ) > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"
  _run "$TMP/2c.sh" gate_id=g2 gate_name=g2; assert_file_contains "legs = claude outside | setup: both families · outside max (one voice) · claude max/opus" "$TMP/out" "$(cat "$TMP/out")"
}

test_the_final_review_does_not_start_on_a_lost_final_setup() {
  _final_fixture; _cut '### Step 3b — Final' 1 "$TMP/3b.sh"
  printf 'codex|high|high|inherit|one|auto\n' > "$TMP/run/duet-setup"; printf 'codex|max|max|opus|one|none\n' > "$TMP/run/duet-setup.final"
  ( cd "$P" && "$KOJI/bin/koji-run-record" start "$TMP/run" --skill duet-impl --setup "$TMP/run/duet-setup" --final-setup "$TMP/run/duet-setup.final" ) >/dev/null
  _run "$TMP/3b.sh" START_SHA="$START" NO_FINAL_REVIEW=; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_file_contains "duet setup: codex|max|max|opus|one|none" "$TMP/out"
  rm "$TMP/run/duet-setup.final"
  _run "$TMP/3b.sh" START_SHA="$START" NO_FINAL_REVIEW=; assert_exit 1 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "final review setup changed" "$TMP/out"; assert_file_not_contains "the skill duet-review" "$TMP/out" "never on the gates' reviewers"
}

test_final_review_runs_the_listed_checks_for_the_last_segment() {
  _final_fixture; _cut '### Step 3b — Final' 1 "$TMP/3b.sh"
  printf '{"verdict":"PASS","high_consensus":[],"high_contested":[],"medium":[],"low":[]}' > "$TMP/run/verdict.json"
  echo .koji.yaml > "$P/.git/info/exclude"; mkdir "$P/web"; echo x > "$P/web/client.ts"
  printf 'gate_checks:\n  - "web/* => echo bad && exit 3"\n  - "*.md => exit 9"\n' > "$P/.koji.yaml"
  _run "$TMP/3b.sh" START_SHA="$START" NO_FINAL_REVIEW=; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  _run "$TMP/3c-1.sh"; assert_file_contains "fix 1 finding(s)" "$TMP/out" "a pass by the reviewers does not hide it"
  assert_file_contains "echo bad && exit 3: failed" "$TMP/out"; assert_file_not_contains "exit 9" "$TMP/out"
  assert_file_contains "gate-final-fixes-0-receipts.json" "$TMP/run/gate-final-fixes-1-attempt-0.prior.json"; assert_file_not_contains "exit 3" "$TMP/run/gate-final-fixes-1-attempt-0.prior.json" "reviewers read this: no command"
  _reviewed 1; echo '[]' > "$TMP/run/findings-final-fixes-1-attempt-0.json"; _run "$TMP/3c-2.sh"
  assert_file_contains "echo bad && exit 3: missing" "$TMP/out" "the fix round owes it too"
  # The command itself was wrong: the final review runs again, and the old command is not owed any more.
  printf 'gate_checks:\n  - "web/* => test -e %s/up"\n' "$TMP" > "$P/.koji.yaml"; echo y >> "$P/web/client.ts"
  _run "$TMP/3b.sh" START_SHA="$START" NO_FINAL_REVIEW=; _run "$TMP/3c-1.sh"; assert_file_contains "fix 1 finding(s)" "$TMP/out"; assert_file_not_contains "exit 3" "$TMP/out"
  _run "$TMP/3c-2.sh"; [ -e "$TMP/run/final-fixes-1.unreviewed" ]; assert_exit 0 $? "its fix review never ran"
  # It failed only for a moment: the same tree and verdict, and no fix round that waits for a review.
  : > "$TMP/up"; _run "$TMP/3b.sh" START_SHA="$START" NO_FINAL_REVIEW=; _run "$TMP/3c-1.sh"; assert_file_contains "nothing to fix" "$TMP/out" "$(cat "$TMP/out")"
  _run "$TMP/3c-2.sh"; assert_file_contains "0 open finding(s)" "$TMP/out"
  echo unseen >> "$P/a.txt"; CHOICE=as-is _run "$TMP/3c-4.sh"; assert_exit 1 "$RC" "the mark of the earlier round does not switch this off"
  sed '$d' "$P/a.txt" > "$TMP/a" && cp "$TMP/a" "$P/a.txt"; CHOICE=as-is _run "$TMP/3c-4.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"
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
  assert_file_contains "Recommended: option 2" "$TMP/out" "a HIGH to fix: one more reviewed round"
  CHOICE=apply _run "$TMP/3c-4.sh"
  assert_file_contains "accepted risk" "$TMP/run/final-fixes.md"
  assert_file_contains "applied, not reviewed" "$TMP/run/final-fixes.md"
  assert_eq "PASS after 1 fix round(s) (1 applied fix(es) not reviewed)" "$(cat "$TMP/run/final-result")" "no HIGH left open"
  [ ! -e "$TMP/run/deferred-findings.md" ]; assert_exit 0 $? "gate deferrals stay HIGH-only"
  CHOICE=as-is _run "$TMP/3c-4.sh"
  assert_eq "REJECT" "$(cat "$TMP/run/final-result")" "an unapplied HIGH stays open"
}

_unattended_round_one() {   # _unattended_round_one <findings json> <rulings json>: round 1, up to its rulings
  _final_fixture
  : > "$TMP/run/unattended"
  _run "$TMP/3c-1.sh"
  _reviewed 1
  printf '%s' "$1" > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  _run "$TMP/3c-2.sh"
  printf '%s' "$2" > "$TMP/run/arbiter-1.json"
  _run "$TMP/3c-3.sh"
}
H3='{"severity":"high","file":"d.txt","line":4,"category":"bug","description":"h3"}'
H3_FIX='{"fingerprint":"d.txt:4:bug","ruling":"fix","reason":"one line","fix":"guard it"}'
M1_OK='{"fingerprint":"c.txt:3:perf","ruling":"accept","reason":"cold path"}'

test_final_unattended_run_reviews_its_fix_rulings_in_one_more_round() {
  _unattended_round_one "[$H3]" "[$H3_FIX,$M1_OK]"
  assert_file_contains "Unattended run: do not ask — take option 2, one more fix round" "$TMP/out"
  "$KL" next "$TMP/run" final >/dev/null
  _run "$TMP/3c-1.sh"
  assert_file_contains "round 2: fix 1 finding(s)" "$TMP/out"
  _reviewed 2; printf '[]' > "$TMP/run/findings-final-fixes-2-attempt-0.json"
  _run "$TMP/3c-2.sh"
  _run "$TMP/3c-3.sh"
  assert_file_contains "take option 3, then record as-is" "$TMP/out"
  CHOICE=as-is _run "$TMP/3c-4.sh"
  assert_eq "PASS after 2 fix round(s) (unattended: no question asked)" "$(cat "$TMP/run/final-result")"
}

test_final_unattended_fix_rulings_of_round_two_are_not_applied() {
  _unattended_round_one "[$H3]" "[$H3_FIX,$M1_OK]"
  "$KL" next "$TMP/run" final >/dev/null
  _run "$TMP/3c-1.sh"
  _reviewed 2; printf '[%s]' "$H3" > "$TMP/run/findings-final-fixes-2-attempt-0.json"
  _run "$TMP/3c-2.sh"
  printf '[%s]' "$H3_FIX" > "$TMP/run/arbiter-2.json"
  _run "$TMP/3c-3.sh"
  assert_file_contains "take option 3, then record as-is" "$TMP/out" "two rounds are the limit"
  assert_file_not_contains "record apply" "$TMP/out" "a HIGH: applying it cannot help"
  CHOICE=apply _run "$TMP/3c-4.sh"
  assert_eq "REJECT (1 applied fix(es) not reviewed) (unattended: no question asked)" "$(cat "$TMP/run/final-result")" "a HIGH fix no one reviewed never passes, whatever CHOICE says"
  assert_file_contains '`d.txt:4:bug` [high] applied, not reviewed' "$TMP/run/final-fixes.md" "but the record says what was done"
}

test_final_unattended_applied_mediums_are_recorded_as_applied() {
  local m='{"severity":"medium","file":"d.txt","line":4,"category":"perf","description":"m4"}'
  _unattended_round_one "[$H3]" "[$H3_FIX,$M1_OK]"
  assert_file_not_contains "record apply" "$TMP/out" "round 1: one more reviewed round comes first"
  "$KL" next "$TMP/run" final >/dev/null
  _run "$TMP/3c-1.sh"
  _reviewed 2; printf '[%s]' "$m" > "$TMP/run/findings-final-fixes-2-attempt-0.json"
  _run "$TMP/3c-2.sh"
  printf '[{"fingerprint":"d.txt:4:perf","ruling":"fix","reason":"cheap","fix":"cache it"}]' > "$TMP/run/arbiter-2.json"
  _run "$TMP/3c-3.sh"
  assert_file_contains "take option 3, then record as-is" "$TMP/out" "the default stays"
  assert_file_contains "Only if the owner asked in advance to apply such rulings: option 1, then record apply" "$TMP/out"
  CHOICE=as-is _run "$TMP/3c-4.sh"
  assert_file_contains '`d.txt:4:perf` [medium] open' "$TMP/run/final-fixes.md" "not applied: open"
  ( cd "$P" && "$KOJI/bin/koji-final-bound" "$TMP/run" before-apply ) > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"
  printf 'cached\n' >> "$P/a.txt"
  CHOICE=apply _run "$TMP/3c-4.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains '`d.txt:4:perf` [medium] applied, not reviewed' "$TMP/run/final-fixes.md"
  assert_eq "PASS after 2 fix round(s) (1 applied fix(es) not reviewed) (unattended: no question asked)" "$(cat "$TMP/run/final-result")"
}

test_final_unattended_unreviewed_fixes_stay_open_whatever_the_ruling() {
  _final_fixture
  _run "$TMP/3c-1.sh"
  _run "$TMP/3c-2.sh"   # the review of the fixes did not run
  : > "$TMP/run/unattended"
  printf '[{"fingerprint":"final fixes 1:0:unreviewed","ruling":"fix","reason":"x","fix":"y"},%s]' "$M1_OK" > "$TMP/run/arbiter-1.json"
  _run "$TMP/3c-3.sh"
  CHOICE=apply _run "$TMP/3c-4.sh"
  assert_file_contains '[high] open: The fixes are not verified' "$TMP/run/final-fixes.md" "a ruling cannot verify them"
  assert_eq "REJECT (unattended: no question asked)" "$(cat "$TMP/run/final-result")"
}

test_final_unattended_high_without_a_ruling_stays_open() {
  local h4='{"severity":"high","file":"e.txt","line":5,"category":"race","description":"h4"}'
  _unattended_round_one "[$H3,$h4]" "[$H3_FIX,$M1_OK]"
  "$KL" next "$TMP/run" final >/dev/null
  _run "$TMP/3c-1.sh"
  assert_file_contains "round 2: fix 1 finding(s)" "$TMP/out" "only the fix ruling"
  _reviewed 2; printf '[]' > "$TMP/run/findings-final-fixes-2-attempt-0.json"
  _run "$TMP/3c-2.sh"
  CHOICE=as-is _run "$TMP/3c-4.sh"
  assert_file_contains '`e.txt:5:race` [high] open' "$TMP/run/final-fixes.md" "no one fixed it, so no one reviewed it"
  assert_file_not_contains "d.txt:4:bug" "$TMP/run/final-fixes.md" "fixed and reviewed in round 2"
  assert_eq "REJECT (unattended: no question asked)" "$(cat "$TMP/run/final-result")"
}

_check() {   # _check <round> <name> <exit> — one check's receipt on that round's tree
  ( cd "$P" && "$KOJI/bin/koji-run-record" receipt "$TMP/run" "final-fixes-$1" --attempt 0 \
      --tree "$TMP/run/gate-final-fixes-$1-attempt-0.tree" --check "$2" --cmd "make $2" --exit "$3" ) > /dev/null
}
test_final_a_failed_check_is_an_open_high() {
  _final_fixture
  _run "$TMP/3c-1.sh"; _reviewed 1
  printf '[]' > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  _check 1 unit 1
  _run "$TMP/3c-2.sh"
  assert_file_contains "a required check has no passed result on the fixed tree" "$TMP/run/final-open-1.json"
  assert_file_contains "unit: failed" "$TMP/out"; assert_file_not_contains "unit" "$TMP/run/final-open-1.json" "the arbiter reads this: no command"
  : > "$TMP/run/unattended"
  printf '[%s,{"fingerprint":"final fixes 1:0:unreviewed","ruling":"accept","reason":"flaky"}]' "$M1_OK" > "$TMP/run/arbiter-1.json"
  _run "$TMP/3c-3.sh"
  CHOICE=as-is _run "$TMP/3c-4.sh"
  assert_eq "REJECT (unattended: no question asked)" "$(cat "$TMP/run/final-result")" "an arbiter cannot accept a failed check"
  _check 1 unit 0   # the same check passes on the same tree: the old failure no longer counts
  _run "$TMP/3c-2.sh"
  assert_file_not_contains "unreviewed" "$TMP/run/final-open-1.json"
  _check 1 unit 1   # and Record looks again, although this round was once unverified
  CHOICE=as-is _run "$TMP/3c-4.sh"; assert_exit 1 "$RC"; assert_file_contains "Repeat from step 3" "$TMP/out"
}

test_final_a_check_that_fails_after_step_3_stops_the_record() {
  _final_fixture
  _run "$TMP/3c-1.sh"; _reviewed 1
  printf '[]' > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  _check 1 unit 0
  _run "$TMP/3c-2.sh"
  CHOICE=as-is _run "$TMP/3c-4.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  rm "$TMP/run/final-result"; _check 1 unit 1
  CHOICE=as-is _run "$TMP/3c-4.sh"; assert_exit 1 "$RC"; assert_file_contains "Repeat from step 3" "$TMP/out"
  CHOICE=apply _run "$TMP/3c-4.sh"; assert_exit 1 "$RC" "apply does not hide it"
  _check 1 unit 0; printf 'moved\n' >> "$P/a.txt"
  CHOICE=as-is _run "$TMP/3c-4.sh"; assert_exit 1 "$RC" "as is, but not as reviewed"
  [ ! -e "$TMP/run/final-result" ]; assert_exit 0 $? "nothing recorded"
  CHOICE=apply _run "$TMP/3c-4.sh"; assert_exit 1 "$RC" "no fix ruling: nothing was applied, so nothing may move it"
  printf '[{"fingerprint":"c.txt:3:perf","ruling":"fix","reason":"cheap","fix":"cache it"}]' > "$TMP/run/arbiter-1.json"; _run "$TMP/3c-3.sh"
  CHOICE=apply _run "$TMP/3c-4.sh"; assert_exit 1 "$RC" "someone else's edit, while the owner was asked"
  ( cd "$P" && "$FB" "$TMP/run" before-apply ) > "$TMP/out"; assert_exit 1 $? "so nothing is applied on top of it"
  sed '$d' "$P/a.txt" > "$TMP/a" && cp "$TMP/a" "$P/a.txt"
  ( cd "$P" && "$FB" "$TMP/run" before-apply ) > "$TMP/out"; assert_exit 0 $? "$(cat "$TMP/out")"; printf 'moved\n' >> "$P/a.txt"
  CHOICE=apply _run "$TMP/3c-4.sh"; assert_exit 0 "$RC" "the owner's applied fixes move the tree: $(cat "$TMP/out")"
  # Step 3 again: what moved is an open HIGH, and Record then runs.
  _run "$TMP/3c-2.sh"; CHOICE=as-is _run "$TMP/3c-4.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_eq REJECT "$(cat "$TMP/run/final-result")"
}

test_final_round_two_reviews_the_fixes_round_one_did_not() {
  _final_fixture; : > "$TMP/run/unattended"
  _run "$TMP/3c-1.sh"
  _run "$TMP/3c-2.sh"   # the fix review of round 1 never ran
  printf '[{"fingerprint":"c.txt:3:perf","ruling":"fix","reason":"cheap","fix":"cache it"}]' > "$TMP/run/arbiter-1.json"
  _run "$TMP/3c-3.sh"; "$KL" next "$TMP/run" final >/dev/null
  _run "$TMP/3c-1.sh"
  assert_eq "final fixes 1:unreviewed: c.txt:perf: a.txt:bug:ALREADY FIXED, NOT VERIFIED b.txt:race:ALREADY FIXED, NOT VERIFIED" \
    "$(python3 -c 'import json,sys; print(" ".join("%s:%s:%s" % (f["file"], f["category"], f["description"].split(": ")[0] if "ALREADY" in f["description"] else "") for f in json.load(open(sys.argv[1]))))' "$TMP/run/gate-final-fixes-2-attempt-0.prior.json")" \
    "the reviewers get the HIGHs whose fixes no one verified"
  assert_eq "tree HEAD" "$(cat "$TMP/run/gate-final-fixes-2-attempt-0.base")" "and the diff of both rounds"
}

test_final_a_high_that_the_fix_review_repeats_is_never_called_fixed() {
  local h1='{"severity":"high","file":"a.txt","line":1,"category":"bug","description":"h1"}'   # as the fixture's verdict has it
  _unattended_round_one "[$h1,$H3]" "[$H3_FIX,$M1_OK]"
  _check 1 unit 1; _run "$TMP/3c-2.sh"; _run "$TMP/3c-3.sh"
  "$KL" next "$TMP/run" final >/dev/null
  _run "$TMP/3c-1.sh"; printf 'fixed\n' >> "$P/a.txt"; _reviewed 2; _check 2 unit 0
  printf '[]' > "$TMP/run/findings-final-fixes-2-attempt-0.json"
  _run "$TMP/3c-2.sh"; CHOICE=as-is _run "$TMP/3c-4.sh"
  assert_file_contains '`a.txt:1:bug` [high] open' "$TMP/run/final-fixes.md" "no one fixed it in round 2"
  assert_eq "REJECT (unattended: no question asked)" "$(cat "$TMP/run/final-result")"
}

test_final_round_two_repeats_the_checks_of_round_one() {
  _unattended_round_one "[$H3]" "[$H3_FIX,$M1_OK]"
  _check 1 unit 1
  "$KL" next "$TMP/run" final >/dev/null
  _run "$TMP/3c-1.sh"
  printf 'fixed\n' >> "$P/a.txt"; _reviewed 2
  printf '[]' > "$TMP/run/findings-final-fixes-2-attempt-0.json"
  _run "$TMP/3c-2.sh"
  assert_file_contains "unit: missing for this attempt/tree" "$TMP/out" "the check of round 1 did not run"
  _check 2 unit 0
  _run "$TMP/3c-2.sh"
  assert_file_contains "0 open finding(s)" "$TMP/out"
}

test_a_gate_passes_only_with_the_checks_it_froze() {
  _repo; _cut "$C2" 1 "$TMP/2c.sh"; _cut "### 2d. Decide PASS / FIX / DEFER" 1 "$TMP/2d.sh"
  printf 'line two\n' >> "$P/a.txt"
  _run "$TMP/2c.sh" GATE_CHECK_CMD=true GATE_CHECK_NAME=unit
  assert_eq unit "$(cat "$TMP/run/gate-g1-attempt-0.checks")"
  assert_file_contains "receipts clean (1 check(s) passed" "$TMP/out"
  printf 'codex\n' > "$TMP/run/gate-g1-attempt-0-backend.txt"; printf '[]' > "$TMP/run/findings-g1-attempt-0.json"; _merged g1
  mv "$TMP/run/gate-g1-receipts.json" "$TMP/kept"
  _run "$TMP/2d.sh"
  assert_file_contains "receipt check failed" "$TMP/out" "no result of a frozen check: no pass"
  [ ! -e "$TMP/run/gate-g1-snapshot.txt" ]; assert_exit 0 $?
  "$KL" get "$TMP/run" gate-g1 round > "$TMP/round"; assert_eq 1 "$(cat "$TMP/round")"
  mv "$TMP/kept" "$TMP/run/gate-g1-receipts.json"
  printf '0\n' > "$TMP/run/loop/gate-g1/round"
  _run "$TMP/2d.sh"
  assert_file_contains "Gate g1: PASS" "$TMP/out"
}

test_final_stale_review_fixes_nothing() {
  _final_fixture
  python3 -c 'import json,sys; v=json.load(open(sys.argv[1])); v["snapshot_stale"]=True; json.dump(v,open(sys.argv[1],"w"))' "$TMP/run/verdict.json"
  _run "$TMP/3c-1.sh"
  assert_exit 1 "$RC"
  assert_file_contains "STALE" "$TMP/out"
  [ ! -e "$TMP/run/gate-final-fixes-1-attempt-0.base" ]; assert_exit 0 $? "no fix review is armed"
}

test_final_unread_file_group_fixes_nothing() {
  _final_fixture
  python3 -c 'import json,sys; v=json.load(open(sys.argv[1])); v["unread_groups"]=[2]; json.dump(v,open(sys.argv[1],"w"))' "$TMP/run/verdict.json"
  _run "$TMP/3c-1.sh"
  assert_exit 1 "$RC"; assert_file_contains "NOT READ: no reviewer read file group(s) [2]" "$TMP/out"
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
  _final_fixture; _final_tree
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
  assert_file_contains "legs = outside" "$TMP/out" "the confirm runs on the same empty patch"
  assert_eq "$(printf 'claude+codex-confirm\noutside')" "$(cat "$TMP/run/gate-g1-attempt-0-backend.txt")" "the token, then the legs"
  [ -s "$TMP/run/findings-g1-attempt-0-claude.json" ]; assert_exit 0 $? "Claude's slot stays: it is the archive"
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
  _merged g1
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

# --- the family model (0.13.0): legs, slots, one verdict, consult by agreed_by --------
_g() { printf '%s' "$TMP/run/gate-g1-attempt-0-$1"; }       # a leg's file of attempt 0
_s() { printf '%s' "$TMP/run/findings-g1-attempt-0-$1"; }   # a family's slot of attempt 0
_a() {   # where the array of a lead's call goes: the digest of its prompt is in the name
  printf '%s' "$(_s "$1.$(cksum < "$(_g "$1.prompt")" | cut -d' ' -f1).json.tmp")"
}
_f() {   # _f <sev> <line> <category> [agreed_by,...] — one finding on a.txt
  printf '{"severity":"%s","file":"a.txt","line":%s,"category":"%s","description":"%s at %s"%s}' "$1" "$2" "$3" "$3" "$2" \
    "$([ -n "${4:-}" ] && printf ',"agreed_by":["%s"]' "$(printf '%s' "$4" | sed 's/,/","/g')")"
}
_fk() {   # a koji tree whose koji-outside-exec is a stub: it logs its arguments and answers $TMP/oe.reply
  rm -f "$TMP/oe.args"; _koji_tree "$TMP/fk" koji-outside-exec
  { printf '#!/bin/sh\nT=%s\n' "'$TMP'"; cat <<'SH'
printf '%s\n' "$*" >> "$T/oe.args"; cat > /dev/null
p=agy; prev=; for a in "$@"; do case "$prev" in --leg|--only) [ "$a" = outside ] || p=$a ;; esac; prev=$a; done
printf '%s xhigh — test stub\n' "$p" > "$4"; cat "$T/oe.reply"
SH
  } > "$TMP/fk/bin/koji-outside-exec"; chmod +x "$TMP/fk/bin/koji-outside-exec"
}
_pyk() {   # _pyk <<'PY' … PY — a koji tree whose koji-py loads that Python first, as a sitecustomize
  _koji_tree "$TMP/pk" koji-py; mkdir -p "$TMP/pk/site" "$TMP/pk/shim"
  cat > "$TMP/pk/site/sitecustomize.py"
  # The real koji-py runs Python isolated (-I), which ignores PYTHONPATH: a python3 shim drops -I so the stub loads.
  printf '#!/bin/sh\n[ "$1" = -I ] && shift\nexec %s "$@"\n' "'$(command -v python3)'" > "$TMP/pk/shim/python3"
  printf '#!/bin/sh\nPYTHONPATH=%s; export PYTHONPATH; PATH=%s:$PATH; export PATH; exec %s "$@"\n' "'$TMP/pk/site'" "'$TMP/pk/shim'" "'$KOJI/bin/koji-py'" > "$TMP/pk/bin/koji-py"
  chmod +x "$TMP/pk/bin/koji-py" "$TMP/pk/shim/python3"
}
_clis() {   # _clis <agy|codex ...> — a PATH with fakes of just those CLIs (command -v is the check)
  local d="$TMP/clis-$(printf '%s' "$*" | tr ' ' '-')" c
  rm -rf "$d"; mkdir -p "$d"
  for c in "$@"; do printf '#!/bin/sh\nexit 0\n' > "$d/$c"; chmod +x "$d/$c"; done
  printf '%s' "$d:$(_clean_sys_path)"
}
_v() { python3 -c 'import json,sys; v=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$(_g verdict.json)" "$1"; }

test_the_record_holds_the_gate_legs() {
  local tuple want
  _repo; _cut "$C2" 1 "$TMP/2c.sh"; printf 'line two\n' >> "$P/a.txt"
  while read -r tuple want; do
    printf '%s\n' "$tuple" > "$TMP/run/duet-setup"
    _run "$TMP/2c.sh" PATH="$(_clis agy codex)"
    assert_exit 0 "$RC" "$(cat "$TMP/out")"
    assert_eq "$(printf '%s' "$want" | tr , '\n')" "$(cat "$(_g backend.txt)")" "$tuple"
  done <<'TABLE'
codex|high|high|inherit outside
codex|high|high|inherit|both|auto agy,codex
both|high|high|inherit|both|auto claude,agy,codex
both|high|high|inherit claude,outside
claude-then-codex|high|high|inherit|both|auto claude
claude|high|high|inherit claude
TABLE
  printf 'both|high|high|inherit|both|auto\n' > "$TMP/run/duet-setup"
  _run "$TMP/2c.sh" PATH="$(_clis agy)"
  assert_eq "$(printf 'claude\noutside')" "$(cat "$(_g backend.txt)")" "no codex on PATH: one outside voice"
  assert_file_contains "codex is not on PATH" "$TMP/out" "the fallback says why"
}

test_a_fresh_attempt_deletes_what_an_old_one_left() {
  local f
  _repo; _cut "$C2" 1 "$TMP/2c.sh"; printf 'line two\n' >> "$P/a.txt"
  "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'claude\nagy\ncodex\n' > "$(_g backend.txt)"
  for f in "$(_s agy.json)" "$(_s claude.json)" "$TMP/run/findings-g1-attempt-0.json" "$(_g verdict.json)" \
           "$(_g agy.unavailable)" "$(_g claude.retried)" "$(_g cross.legs)" "$(_g consult-agy.json)"; do printf '[]' > "$f"; done
  printf '[]' > "$TMP/run/findings-g1-attempt-1-agy.json"
  _run "$TMP/2c.sh" PATH="$(_clis agy codex)"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  for f in "$(_s agy.json)" "$(_s claude.json)" "$TMP/run/findings-g1-attempt-0.json" "$(_g verdict.json)" \
           "$(_g agy.unavailable)" "$(_g claude.retried)" "$(_g cross.legs)" "$(_g consult-agy.json)"; do
    [ ! -e "$f" ]; assert_exit 0 $? "${f##*/} is gone"
  done
  [ -e "$TMP/run/findings-g1-attempt-1-agy.json" ]; assert_exit 0 $? "another attempt's slot stays"
  [ -s "$TMP/run/gate-g1-attempt-0.tree" ]; assert_exit 0 $? "the attempt's tree is captured again"
  assert_eq outside "$(cat "$(_g backend.txt)")"
}

test_an_outside_leg_names_its_slot_and_retries_once() {
  _repo; _fk; _cut "$C2" 2 "$TMP/leg.sh"; _cut "$C2" 3 "$TMP/collect.sh"
  "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'Review the gate.\n' > "$TMP/run/prompt-g1-attempt-0.txt"
  printf '[{"file":"a.txt"}]' > "$TMP/oe.reply"   # an array, but not of findings
  _run "$TMP/leg.sh" KOJI="$TMP/fk" attempt=0 LEG=outside
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "--expect findings --leg outside" "$TMP/oe.args"
  _run "$TMP/collect.sh" KOJI="$TMP/fk" attempt=0 LEG=outside
  assert_file_contains "run this call once more" "$TMP/out"
  [ -e "$(_g outside.retried)" ] && [ ! -e "$(_s agy.json)" ]; assert_exit 0 $? "a marker per leg, no slot"
  [ ! -e "$(_g outside.exit)" ]; assert_exit 0 $? "the first call's status is gone: an early collect cannot read it"
  printf '[%s]' "$(_f medium 2 perf)" > "$TMP/oe.reply"
  _run "$TMP/leg.sh" KOJI="$TMP/fk" attempt=0 LEG=outside
  assert_file_contains "re-output ONLY the array" "$(_g outside.prompt)" "the retry asks for the array again"
  _run "$TMP/collect.sh" KOJI="$TMP/fk" attempt=0 LEG=outside
  assert_file_contains "outside leg = OK" "$TMP/out"
  assert_file_contains "perf at 2" "$(_s agy.json)" "an outside leg's slot is named after the provider that answered"
  # a pinned leg of the pair, malformed twice: unavailable, never []
  printf '[{"file":"a.txt"}]' > "$TMP/oe.reply"
  _run "$TMP/leg.sh" KOJI="$TMP/fk" attempt=0 LEG=codex
  assert_file_contains "--expect findings --leg codex" "$TMP/oe.args"
  _run "$TMP/collect.sh" KOJI="$TMP/fk" attempt=0 LEG=codex
  _run "$TMP/leg.sh" KOJI="$TMP/fk" attempt=0 LEG=codex
  _run "$TMP/collect.sh" KOJI="$TMP/fk" attempt=0 LEG=codex
  assert_file_contains "codex leg = MALFORMED — unavailable" "$TMP/out"
  assert_file_contains MALFORMED "$(_g codex.unavailable)"
  [ ! -e "$(_s codex.json)" ]; assert_exit 0 $? "no slot for a reply that failed twice"
}

test_a_malformed_reply_is_never_collected_twice() {
  local d="$TMP/twice"; _repo; _gate_step "$TMP/call.sh" call '"$LEG"'; _gate_step "$TMP/coll.sh" collect '"$LEG"'
  printf 'codex|high|high|inherit|agy|auto\n' > "$TMP/run/duet-setup"; "$KL" start "$TMP/run" gate-g1 gate 1; echo 'Review the gate.' > "$TMP/run/prompt-g1-attempt-0.txt"
  mkdir -p "$d/home"; cp "$KOJI/tests/fixtures/fake-agy" "$d/agy"; chmod +x "$d/agy"
  local -a E=(attempt=0 LEG=agy "PATH=$d:$(_clean_sys_path)" "HOME=$d/home" "FAKE_AGY_DIR=$d" FAKE_AGY_MODE=success)
  _run "$TMP/call.sh" "${E[@]}" 'FAKE_AGY_REPLY=[{"file":"a.txt"}]'; assert_file_contains "run this call once more" "$TMP/out"
  [ -s "$(_g agy.provider.dispatch.json)" ]; assert_exit 0 $? "a real journal of the first answer"
  _run "$TMP/coll.sh" "${E[@]}"; assert_exit 2 "$RC" "$(cat "$TMP/out")"; [ ! -e "$(_g agy.unavailable)" ]; assert_exit 0 $? "the first answer is not the second one"
  _run "$TMP/call.sh" "${E[@]}" "FAKE_AGY_REPLY=[$(_f medium 1 bug)]"; assert_file_contains "agy leg = OK" "$TMP/out"
  assert_eq 2 "$(grep -c call "$d/stream.calls")" "the retry was sent"
}

test_a_call_that_cannot_be_made_leaves_no_claim() {
  _repo; _gate_step "$TMP/call.sh" call '"$LEG"'; "$KL" start "$TMP/run" gate-g1 gate 1
  _run "$TMP/call.sh" attempt=0 LEG=agy; assert_exit 79 "$RC" "no prompt"; assert_eq 79 "$(cat "$(_g agy.exit)")"
  [ ! -e "$(_g agy.claim)" ]; assert_exit 0 $? "nothing works on it"
}

test_prepare_never_takes_the_files_of_a_call_that_runs() {
  mkdir -p "$TMP/voice"; printf '#!/bin/sh\nexit 0\n' > "$TMP/voice/agy"; chmod +x "$TMP/voice/agy"; local PATH="$TMP/voice:$PATH"   # a machine without agy
  local X; _repo; _gate_step "$TMP/p.sh" prepare; echo 'codex|high|high|inherit|agy|auto' > "$TMP/run/duet-setup"; echo two >> "$P/a.txt"
  _run "$TMP/p.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  for X in agy agy.cross consult-agy; do   # also when the confirm keeps the lead's part
    echo '[]' > "$(_s agy.json)"; echo old > "$(_g backend.txt)"; "$KOJI/bin/koji-run-record" claim "$(_g "$X")" $$
    _run "$TMP/p.sh"; assert_exit 2 "$RC" "$X: $(cat "$TMP/out")"; assert_file_contains "$X still runs" "$TMP/out"
    [ -e "$(_s agy.json)" ] && [ "$(cat "$(_g backend.txt)")" = old ]; assert_exit 0 $? "$X: nothing was changed"; rm "$(_g "$X.claim")"
  done
  echo 79 > "$(_g agy.exit)"; _run "$TMP/p.sh"; assert_exit 0 "$RC" "a broken call that is corrected can start again: $(cat "$TMP/out")"
  [ ! -e "$(_s agy.json)" ] && [ ! -e "$(_g agy.exit)" ]; assert_exit 0 $?
}

test_a_later_reply_of_the_same_call_replaces_the_first() {
  _repo; "$KL" start "$TMP/run" gate-g1 gate 1; _gate_step "$TMP/ok.sh" reply claude; _gate_step "$TMP/no.sh" reply claude --failed ERROR
  echo '[]' > "$(_s claude.json.tmp)"; _run "$TMP/ok.sh" attempt=0; [ -e "$(_s claude.json)" ]; assert_exit 0 $? "$(cat "$TMP/out")"
  _run "$TMP/no.sh" attempt=0; [ ! -e "$(_s claude.json)" ] && [ -e "$(_g claude.unavailable)" ]; assert_exit 0 $? "a call that failed keeps no slot"
  echo '[]' > "$(_s claude.json.tmp)"; _run "$TMP/ok.sh" attempt=0; [ -e "$(_s claude.json)" ] && [ ! -e "$(_g claude.unavailable)" ]; assert_exit 0 $? "one result"
  echo '{"no": "array"}' > "$(_s claude.json.tmp)"; _run "$TMP/ok.sh" attempt=0; assert_file_contains '"no"' "$(_g claude.malformed)" "a reply that failed the check can be read later"
}

test_another_result_of_a_call_takes_the_merge_away() {
  local v; _repo; echo 'claude|high|high|inherit' > "$TMP/run/duet-setup"; echo x >> "$P/a.txt"; : > "$TMP/run/gate-g1.blocking"
  _gate_step "$TMP/prep.sh" prepare; _gate_step "$TMP/ok.sh" reply claude; _gate_step "$TMP/no.sh" reply claude --failed ERROR; _gate_step "$TMP/merge.sh" merge; _gate_step "$TMP/dec.sh" decide
  _run "$TMP/prep.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"; v="$(_g claude.x)"; v="${v%-claude.x}-verdict.json"
  _run "$TMP/prep.sh"; assert_file_contains "the earlier claude call has no reply yet" "$TMP/out" "prepared again with that call still out"
  echo '[]' > "$(_a claude)"; _run "$TMP/ok.sh" attempt=0; _run "$TMP/merge.sh"; [ -s "$v" ]; assert_exit 0 $? "$(cat "$TMP/out")"
  echo '[]' > "$(_a claude)"; _run "$TMP/ok.sh" attempt=0; [ -s "$v" ]; assert_exit 0 $? "the same reply again changes nothing"
  _run "$TMP/no.sh" attempt=0; [ ! -e "$v" ]; assert_exit 0 $? "a clean merge of a review that has failed since"
  _run "$TMP/merge.sh"; assert_file_contains 'prepare "' "$TMP/out" "there is nothing to decide on"; assert_file_not_contains "decide \"" "$TMP/out"
  _run "$TMP/dec.sh"; assert_exit 1 "$RC"; assert_file_contains "has no merged review" "$TMP/out"
  _run "$TMP/prep.sh"; assert_file_not_contains "has no reply yet" "$TMP/out" "that one has a result"
}

test_a_blocking_gate_prints_a_grant_that_runs() {
  assert_eq 1 "$(grep -c 'grant \\"$RUN_DIR\\" gate-$gate_id, one time' "$KOJI/bin/koji-gate")" "no word of the sentence is an argument"
}

test_a_reply_takes_only_the_words_it_knows() {
  local w; _repo; "$KL" start "$TMP/run" gate-g1 gate 1
  for w in consut '--fail TIMEOUT' '--failed' 'cross extra'; do
    _gate_step "$TMP/r.sh" reply claude $w; echo '[]' > "$(_s claude.json.tmp)"; _run "$TMP/r.sh" attempt=0
    assert_exit 79 "$RC" "[$w]"; [ ! -e "$(_s claude.json)" ]; assert_exit 0 $? "[$w] publishes nothing"
  done
}

test_a_late_consult_reply_replaces_the_failure() {
  _repo; _gate_step "$TMP/bad.sh" reply claude consult --failed TIMEOUT; _gate_step "$TMP/ok.sh" reply claude consult; _gate_step "$TMP/after.sh" after-consult
  "$KL" start "$TMP/run" gate-g1 gate 0; printf '[%s]' "$(_f high 1 bug claude)" | tee "$TMP/run/findings-g1-attempt-0.json" > "$(_g consult-ask-claude.json)"
  _run "$TMP/bad.sh" attempt=0; [ -e "$(_g consult-claude.failed)" ]; assert_exit 0 $? "$(cat "$TMP/out")"
  echo '[{"fingerprint":"a.txt:1:bug","verdict":"WITHDRAW","guidance":""}]' > "$(_g consult-claude.json.tmp)"; _run "$TMP/ok.sh" attempt=0
  [ ! -e "$(_g consult-claude.failed)" ]; assert_exit 0 $? "one result"; _run "$TMP/after.sh" attempt=0; assert_file_contains "every HIGH withdrawn" "$TMP/out"
}

test_the_fix_round_is_the_gate_that_the_next_steps_work_on() {
  _final_fixture; _final_tree; _run "$TMP/3c-1.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  ( cd "$P" && KOJI_LEAD_FAMILY=claude "$KOJI/bin/koji-gate" prepare "$TMP/run" ) > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"
  assert_file_contains "Gate final fixes 1 attempt 1: legs" "$TMP/out"; [ -s "$TMP/run/gate-final-fixes-1-attempt-0-backend.txt" ]; assert_exit 0 $? "with nothing but the run folder"
}

test_an_empty_outside_reply_is_retried_once() {
  _repo; _fk; _cut "$C2" 2 "$TMP/leg.sh"; _cut "$C2" 3 "$TMP/collect.sh"
  "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'Review the gate.\n' > "$TMP/run/prompt-g1-attempt-0.txt"
  printf 'Looks fine to me.\n' > "$TMP/oe.reply"   # exit 0 and no array: EMPTY
  _run "$TMP/leg.sh" KOJI="$TMP/fk" attempt=0 LEG=agy
  _run "$TMP/collect.sh" KOJI="$TMP/fk" attempt=0 LEG=agy
  assert_file_contains "run this call once more" "$TMP/out" "an empty reply is retried, as a malformed one is"
  [ ! -e "$(_g agy.unavailable)" ] && [ ! -e "$(_s agy.json)" ]; assert_exit 0 $? "not unavailable yet, and never []"
  _run "$TMP/leg.sh" KOJI="$TMP/fk" attempt=0 LEG=agy
  _run "$TMP/collect.sh" KOJI="$TMP/fk" attempt=0 LEG=agy
  assert_file_contains "agy leg = MALFORMED — unavailable" "$TMP/out"
  [ ! -e "$(_s agy.json)" ]; assert_exit 0 $? "no slot for a reply that was empty twice"
}

test_one_family_verdict_blocks_on_its_highs() {
  _repo; _cut "$C2" 6 "$TMP/merge.sh"; _cut "$D2" 1 "$TMP/2d.sh"
  printf 'claude|high|high|inherit\n' > "$TMP/run/duet-setup"; "$KL" start "$TMP/run" gate-g1 gate 1
  ( cd "$P" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/run/gate-g1-attempt-0.tree" >/dev/null )
  printf 'claude\n' > "$(_g backend.txt)"
  printf '[%s,%s]' "$(_f high 1 bug)" "$(_f medium 2 style)" > "$(_s claude.json)"
  _run "$TMP/merge.sh" attempt=0
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "1 high (0 consensus, 1 contested), 1 medium, from claude" "$TMP/out"
  assert_file_contains "next: decide" "$TMP/out"
  assert_eq "['claude']" "$(_v "v['reviewers']")"
  [ ! -e "$(_g cross.legs)" ]; assert_exit 0 $? "one family: no cross-review"
  _run "$TMP/2d.sh"
  assert_file_contains "1 high finding(s), attempting fix" "$TMP/out" "a contested HIGH blocks"
  assert_file_contains "style at 2" "$TMP/run/gate-g1-attempt-1.prior.json" "the style MEDIUM comes from the verdict"
}

test_the_pair_merges_and_cross_reviews_once() {
  _repo; _cut "$C2" 6 "$TMP/merge.sh"
  printf 'codex|high|high|inherit|both|auto\n' > "$TMP/run/duet-setup"; "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'diff --git a/a.txt b/a.txt\n+line two\n' > "$TMP/run/diff-g1-attempt-0.patch"
  printf 'agy\ncodex\n' > "$(_g backend.txt)"
  printf '[%s,%s]' "$(_f high 1 bug)" "$(_f medium 2 perf)" > "$(_s agy.json)"
  printf '[%s,%s]' "$(_f high 1 bug)" "$(_f high 3 race)" > "$(_s codex.json)"
  _run "$TMP/merge.sh" attempt=0
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "cross-review: run one cross leg per family, in parallel: agy codex" "$TMP/out"
  assert_file_contains "race at 3" "$(_g agy.cross.prompt)" "agy checks codex's solo finding"
  assert_file_contains "perf at 2" "$(_g codex.cross.prompt)" "codex checks agy's solo finding"
  assert_file_contains "+line two" "$(_g codex.cross.prompt)"
  [ ! -e "$TMP/run/findings-g1-attempt-0.json" ]; assert_exit 0 $? "no HIGHs for 2d before the cross legs"
  _run "$TMP/merge.sh" attempt=0
  assert_file_contains "the agy cross leg has no result yet" "$TMP/out"
  printf '[{"fingerprint":"a.txt:3:race","verdict":"AGREE-HIGH","rationale":"yes"}]' > "$(_g agy.cross.json)"
  printf 'agy xhigh\n' > "$(_g agy.cross.provider)"
  printf '[{"fingerprint":"a.txt:2:perf","verdict":"DISAGREE","rationale":"no"}]' > "$(_g codex.cross.json)"
  printf 'codex xhigh\n' > "$(_g codex.cross.provider)"
  _run "$TMP/merge.sh" attempt=0
  assert_file_contains "next: decide" "$TMP/out"
  assert_eq "['agy', 'codex'] True" "$(_v "'%s %s' % (v['reviewers'], v['cross_review_done'])")"
  assert_eq "2" "$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$TMP/run/findings-g1-attempt-0.json")" "the shared HIGH and the agreed one"
  assert_file_contains '"agreed_by": ["agy", "codex"]' "$TMP/run/findings-g1-attempt-0.json" "agreed_by rides along for the consult"
}

test_a_refused_or_lost_gate_call_is_named_before_any_merge() {
  _repo; _cut "$C2" 6 "$TMP/merge.sh"
  printf 'codex|high|high|inherit|both|auto\n' > "$TMP/run/duet-setup"; "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'claude\nagy\ncodex\n' > "$(_g backend.txt)"; printf '[]' > "$(_s codex.json)"
  _run "$TMP/merge.sh" attempt=0; assert_exit 0 "$RC"
  assert_file_contains "the agy leg has no result yet, and nothing works on it — run it again now: \"$KOJI/bin/koji-gate\" call" "$TMP/out"
  assert_file_contains "the claude leg was never started — run \"$KOJI/bin/koji-gate\" refresh" "$TMP/out"
  echo x > "$(_g claude.prompt)"; _run "$TMP/merge.sh" attempt=0
  assert_file_contains 'the claude leg has no result yet — wait for its notification' "$TMP/out" "only the harness knows an Agent call"
  printf '[]' > "$(_s claude.json)"; printf '[]' > "$(_s agy.json)"
  local rc; for rc in 78 79; do   # a shell that starts several calls and waits for them returns 0 all the same
    echo "$rc" > "$(_g agy.exit)"; _run "$TMP/merge.sh" attempt=0; assert_exit "$rc" "$RC"; assert_file_contains "do not substitute" "$TMP/out"
    [ ! -e "$(_g verdict.json)" ]; assert_exit 0 $? "no verdict"
  done
  rm "$(_s claude.json)"; _run "$TMP/merge.sh" attempt=0; assert_exit 79 "$RC"; assert_file_not_contains "claude leg" "$TMP/out" "a refusal is said before anything to do"
  rm "$(_g agy.exit)"; echo agy > "$(_g cross.legs)"; echo 78 > "$(_g agy.cross.exit)"; _run "$TMP/merge.sh" attempt=0; assert_exit 78 "$RC" "of a cross leg too"
}

test_an_empty_record_reviews_nothing() {
  _repo; _cut "$C2" 6 "$TMP/merge.sh"; "$KL" start "$TMP/run" gate-g1 gate 1; : > "$(_g backend.txt)"
  _run "$TMP/merge.sh" attempt=0; assert_exit 1 "$RC"; assert_file_contains "this attempt has no legs" "$TMP/out"; assert_eq "" "$(cat "$(_g backend.txt)")" "no substitute for a voice that nobody asked"
}

test_a_retry_of_the_lead_records_an_exit_of_its_own() {
  _repo; _gate_step "$TMP/reply.sh" reply codex; "$KL" start "$TMP/run" gate-g1 gate 1
  echo x > "$(_g codex.prompt)"; echo '{}' > "$(_a codex)"; echo 0 > "$(_g codex.out.exit)"
  _run "$TMP/reply.sh" CODEX_THREAD_ID=t1 attempt=0; assert_file_contains "make the call once more" "$TMP/out"
  echo '[]' > "$(_a codex)"; _run "$TMP/reply.sh" CODEX_THREAD_ID=t1 attempt=0
  assert_exit 1 "$RC"; assert_file_contains "has recorded no exit code" "$TMP/out"; [ ! -e "$(_s codex.json)" ]; assert_exit 0 $? "the exit of the first call does not count"
  echo 0 > "$(_g codex.out.exit)"; _run "$TMP/reply.sh" CODEX_THREAD_ID=t1 attempt=0; [ -e "$(_s codex.json)" ]; assert_exit 0 $? "$(cat "$TMP/out")"
}

test_a_failed_cross_leg_takes_its_earlier_answer_back() {
  _repo; _gate_step "$TMP/ok.sh" reply claude cross; _gate_step "$TMP/bad.sh" reply claude cross --failed TIMEOUT; "$KL" start "$TMP/run" gate-g1 gate 1
  printf '[{"fingerprint":"a.txt:1:bug","verdict":"AGREE-LOW","rationale":"no"}]' | tee "$TMP/x" > "$(_g claude.cross.json.tmp)"
  _run "$TMP/ok.sh" attempt=0; [ -e "$(_g claude.cross.json)" ]; assert_exit 0 $? "$(cat "$TMP/out")"
  _run "$TMP/bad.sh" attempt=0; [ ! -e "$(_g claude.cross.json)" ] && [ -e "$(_g claude.cross.failed)" ]; assert_exit 0 $? "$(cat "$TMP/out")"
  cp "$TMP/x" "$(_g claude.cross.json.tmp)"; _run "$TMP/ok.sh" attempt=0; [ -e "$(_g claude.cross.json)" ] && [ ! -e "$(_g claude.cross.failed)" ]; assert_exit 0 $? "and the other way round"
}

test_an_interrupted_segment_still_joins_the_list_of_gates() {
  local r="$TMP/run" id; _repo; _gate_step "$TMP/seg.sh" segment B; : > "$P/plan.md"
  _run "$TMP/seg.sh" PLAN_FILE="$P/plan.md" gate_id=; assert_exit 0 "$RC" "$(cat "$TMP/out")"; id=$(cat "$r/gate"); rm "$r/gates"
  _run "$TMP/seg.sh" PLAN_FILE="$P/plan.md" gate_id=; assert_eq "$id" "$(cat "$r/gates")" "the next gate finds its snapshot by this list"
  _run "$TMP/seg.sh" PLAN_FILE="$P/plan.md" gate_id=; assert_eq "$id" "$(cat "$r/gates")" "once"
}

test_a_deferral_names_the_highs_that_its_review_was_to_verify_and_says_it_once() {
  local d="$TMP/run/deferred-findings.md"; _repo; _gate_step "$TMP/defer.sh" defer '"tree changed during review"'; "$KL" start "$TMP/run" gate-g1 gate 1
  echo '[]' > "$TMP/run/findings-g1-attempt-0.json"; printf '[%s]' "$(_f high 1 bug)" > "$(_g prior.json | sed 's/-prior/.prior/')"
  _run "$TMP/defer.sh" attempt=0; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_file_contains "Findings (1)" "$d" "a clean review of another tree verified nothing"
  _run "$TMP/defer.sh" attempt=0; assert_eq 1 "$(grep -c '^## Gate' "$d")" "again after an interruption"
}

test_a_failed_cross_leg_checked_nothing() {
  _repo; _fk; _cut "$C2" 6 "$TMP/merge.sh"; _gate_step "$TMP/cross.sh" call '"$LEG" cross'
  printf 'codex|high|high|inherit|both|auto\n' > "$TMP/run/duet-setup"; "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'diff --git a/a.txt b/a.txt\n+line two\n' > "$TMP/run/diff-g1-attempt-0.patch"
  printf 'agy\ncodex\n' > "$(_g backend.txt)"; printf '[%s]' "$(_f high 1 bug)" > "$(_s agy.json)"; printf '[]' > "$(_s codex.json)"
  _run "$TMP/merge.sh" attempt=0; assert_eq codex "$(cat "$(_g cross.legs)")"
  printf 'No list.\n' > "$TMP/oe.reply"; _run "$TMP/cross.sh" KOJI="$TMP/fk" attempt=0 LEG=codex
  assert_eq EMPTY "$(cat "$(_g codex.cross.failed)")" "$(cat "$TMP/out")"; [ ! -e "$(_g codex.cross.json)" ]; assert_exit 0 $? "a failed check is not an empty one"
  _run "$TMP/merge.sh" attempt=0; assert_file_contains "1 high (0 consensus, 1 contested)" "$TMP/out"
}

test_after_consult_waits_for_every_family_asked() {
  _repo; _cut "$D2" 2 "$TMP/after.sh"; "$KL" start "$TMP/run" gate-g1 gate 0
  printf '[%s]' "$(_f high 1 bug agy,claude)" > "$TMP/run/findings-g1-attempt-0.json"
  cp "$TMP/run/findings-g1-attempt-0.json" "$(_g consult-ask-agy.json)"; cp "$TMP/run/findings-g1-attempt-0.json" "$(_g consult-ask-claude.json)"
  printf '[{"fingerprint":"a.txt:1:bug","verdict":"WITHDRAW","guidance":""}]' > "$(_g consult-claude.json)"
  # Stopped between consult-ask and consult-prompts: no call could have started.
  _run "$TMP/after.sh" attempt=0; assert_file_contains "the agy consult leg was never started" "$TMP/out"; assert_file_contains 'koji-gate" consult-prompts' "$TMP/out"
  _gate_step "$TMP/call.sh" call agy consult; _run "$TMP/call.sh" attempt=0; assert_exit 1 "$RC"; [ ! -e "$(_g consult-agy.exit)" ]; assert_exit 0 $? "a call before its prompt records no exit code"
  echo ask > "$(_g consult-agy.prompt)"; _run "$TMP/after.sh" attempt=0
  assert_file_contains "the agy consult leg has no result yet" "$TMP/out"; assert_file_not_contains "deferred" "$TMP/out"
  [ ! -e "$TMP/run/deferred-findings.md" ]; assert_exit 0 $? "nothing is decided yet"
  echo TIMEOUT > "$(_g consult-agy.failed)"; _run "$TMP/after.sh" attempt=0
  assert_file_contains "recording 1 unresolved high finding(s)" "$TMP/out" "a family that failed does not withdraw"
}

test_a_check_that_reads_the_index_sees_the_frozen_files() {
  _repo; _cut "$C2" 1 "$TMP/2c.sh"; printf 'blank at the end \n' > "$P/new.txt"
  _run "$TMP/2c.sh" "GATE_CHECK_CMD=git diff --cached --check" GATE_CHECK_NAME=blanks
  assert_file_contains "[blanks]: failed" "$TMP/out"; assert_file_contains "new.txt" "$TMP/out"
  # The last freeze too: a final fix may not be staged yet.
  _repo; printf 'codex|high|high|inherit|both|auto\n' > "$TMP/run/duet-setup"; printf 'gate_checks:\n  - "* => git diff --cached --check"\n' > "$P/.koji.yaml"; printf 'blank at the end \n' > "$P/new.txt"
  _gate_step "$TMP/bind.sh" bind; _run "$TMP/bind.sh"; assert_file_contains "new.txt:1" "$TMP/out"; assert_file_contains "[git diff --cached --check]: failed" "$TMP/out"
}

test_a_failed_cross_prompt_is_written_again_on_the_next_merge() {
  _repo; _cut "$C2" 6 "$TMP/merge.sh"
  printf 'codex|high|high|inherit|both|auto\n' > "$TMP/run/duet-setup"; "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'agy\ncodex\n' > "$(_g backend.txt)"
  printf '[%s]' "$(_f high 1 bug)" > "$(_s agy.json)"; printf '[]' > "$(_s codex.json)"
  _run "$TMP/merge.sh" attempt=0   # no diff file: the cross prompt cannot be written
  [ ! -e "$(_g cross.legs)" ]; assert_exit 0 $? "no cross list before its prompts exist"
  printf 'diff --git a/a.txt b/a.txt\n+line two\n' > "$TMP/run/diff-g1-attempt-0.patch"
  _run "$TMP/merge.sh" attempt=0
  assert_file_contains "cross-review: run one cross leg per family, in parallel: codex" "$TMP/out" "the next run starts over"
  assert_file_contains "bug at 1" "$(_g codex.cross.prompt)"; assert_file_contains "codex" "$(_g cross.legs)"
}

test_an_answer_about_other_findings_never_counts_after_a_new_merge() {
  _repo; _gate_step "$TMP/merge.sh" merge; printf 'codex|high|high|inherit|both|auto\n' > "$TMP/run/duet-setup"; "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'diff --git a/a.txt b/a.txt\n+line two\n' > "$TMP/run/diff-g1-attempt-0.patch"; printf 'agy\ncodex\n' > "$(_g backend.txt)"
  printf '[%s]' "$(_f medium 1 bug)" > "$(_s agy.json)"; printf '[]' > "$(_s codex.json)"; _run "$TMP/merge.sh" attempt=0; assert_file_contains "cross leg per family" "$TMP/out"
  echo 0 > "$(_g codex.cross.exit)"; printf '[{"fingerprint":"a.txt:1:bug","verdict":"AGREE-MEDIUM","rationale":"r"}]' | tee "$(_g codex.cross.json)" > "$(_g codex.cross.raw)"
  # The agy reply is corrected: the finding is a HIGH now, and the merge starts over.
  rm "$(_g cross.legs)" "$(_g verdict.json)"; printf '[%s]' "$(_f high 1 bug)" > "$(_s agy.json)"; _run "$TMP/merge.sh" attempt=0
  assert_file_contains "cross leg per family" "$TMP/out"; [ ! -e "$(_g codex.cross.exit)" ] && [ ! -e "$(_g codex.cross.json)" ]; assert_exit 0 $? "the checker is asked about the HIGH"
  assert_file_contains high "$(_g codex.cross.prompt)"
  rm "$(_g cross.legs)"; echo 78 > "$(_g codex.cross.exit)"; _run "$TMP/merge.sh" attempt=0; assert_exit 78 "$RC" "a refusal is never cleared this way"
}

test_an_answer_about_other_findings_never_withdraws_the_new_ones() {
  _repo; "$KL" start "$TMP/run" gate-g1 gate 0; printf 'codex|high|high|inherit|both|auto\n' > "$TMP/run/duet-setup"; printf 'claude\nagy\n' > "$(_g backend.txt)"
  _gate_step "$TMP/ask.sh" consult-ask; _gate_step "$TMP/prompts.sh" consult-prompts; _gate_step "$TMP/ok.sh" reply claude; _gate_step "$TMP/after.sh" after-consult
  printf 'diff --git a/a.txt b/a.txt\n+line two\n' > "$TMP/run/diff-g1-attempt-0.patch"
  printf '[%s]' "$(_f high 1 bug agy)" > "$TMP/run/findings-g1-attempt-0.json"; echo '{}' > "$(_g verdict.json)"
  _run "$TMP/ask.sh" attempt=0; echo '{"a.txt:1:bug": "guard it"}' > "$(_g consult-fixes.json)"; _run "$TMP/prompts.sh" attempt=0; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  printf '[{"fingerprint":"a.txt:1:bug","verdict":"WITHDRAW","guidance":""}]' > "$(_g consult-agy.json)"; echo 0 > "$(_g consult-agy.exit)"
  # Both steps again: the same questions, so the answer stays. An answer is about the fix that was asked.
  _run "$TMP/ask.sh" attempt=0; assert_exit 0 "$RC" "$(cat "$TMP/out")"; cp "$(_g consult-agy.prompt)" "$TMP/p"
  echo '{"a.txt:1:bug": "delete it"}' > "$(_g consult-fixes.json)"; _run "$TMP/prompts.sh" attempt=0; assert_exit 0 "$RC"; assert_file_contains "they stay" "$TMP/out"
  cmp -s "$TMP/p" "$(_g consult-agy.prompt)" && [ -e "$(_g consult-agy.json)" ]; assert_exit 0 $? "the prompt that was answered"
  # The first pass gets another result: the consult about it is void, and what a cut left goes with the next one.
  printf '[%s]' "$(_f high 1 bug)" > "$(_s claude.json.tmp)"; _run "$TMP/ok.sh" attempt=0; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  [ ! -e "$(_g consult-ask-agy.json)" ] && [ ! -e "$(_g consult-agy.json)" ]; assert_exit 0 $?
  printf '[{"fingerprint":"a.txt:1:bug","verdict":"WITHDRAW","guidance":""}]' > "$(_g consult-agy.json)"
  printf '[%s]' "$(_f high 2 leak agy)" > "$TMP/run/findings-g1-attempt-0.json"; _run "$TMP/ask.sh" attempt=0; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  [ ! -e "$(_g consult-agy.json)" ] && [ ! -e "$(_g consult-agy.exit)" ] && [ ! -e "$(_g consult.asked)" ] && [ ! -e "$(_g consult-agy.prompt)" ]; assert_exit 0 $? "nothing of the earlier consult is left"
  _run "$TMP/after.sh" attempt=0; assert_file_contains "was never started" "$TMP/out" "cut off before consult-prompts"
  _run "$TMP/prompts.sh" attempt=0; assert_exit 1 "$RC"; assert_file_contains "no planned fix for: a.txt:2:leak" "$TMP/out"
  echo '{"a.txt:2:leak": "close it"}' > "$(_g consult-fixes.json)"; _run "$TMP/prompts.sh" attempt=0; assert_exit 0 "$RC"; assert_file_contains "close it" "$(_g consult-agy.prompt)"
}

test_the_leads_consult_answer_survives_a_second_list() {
  _repo; "$KL" start "$TMP/run" gate-g1 gate 0; printf 'codex|high|high|inherit|both|auto\n' > "$TMP/run/duet-setup"; _gate_step "$TMP/ask.sh" consult-ask; _gate_step "$TMP/prompts.sh" consult-prompts
  printf 'diff --git a/a.txt b/a.txt\n+line two\n' > "$TMP/run/diff-g1-attempt-0.patch"; printf '[%s]' "$(_f high 1 bug claude)" > "$TMP/run/findings-g1-attempt-0.json"
  _run "$TMP/ask.sh" attempt=0; echo '{"a.txt:1:bug": "guard it"}' > "$(_g consult-fixes.json)"; _run "$TMP/prompts.sh" attempt=0; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  echo '[]' > "$(_g consult-claude.json.tmp)"; cp "$(_g consult-claude.prompt)" "$TMP/p"
  _run "$TMP/ask.sh" attempt=0; _run "$TMP/prompts.sh" attempt=0; [ -e "$(_g consult-claude.json.tmp)" ] && cmp -s "$TMP/p" "$(_g consult-claude.prompt)"; assert_exit 0 $?
  # Cut off before the checkpoint: the second reply still asks for it (this run has none, so it says so).
  _gate_step "$TMP/ok.sh" reply claude consult; mv "$(_g consult-claude.json.tmp)" "$(_g consult-claude.json)"
  _run "$TMP/ok.sh" attempt=0; assert_exit 0 "$RC"; assert_file_contains "is there already" "$TMP/out"; assert_file_contains "consult result not checkpointed" "$TMP/out"
}

test_a_reply_step_that_runs_twice_changes_nothing() {
  _repo; "$KL" start "$TMP/run" gate-g1 gate 1; _gate_step "$TMP/ok.sh" reply claude; echo '[]' > "$(_s claude.json.tmp)"; _run "$TMP/ok.sh" attempt=0
  _run "$TMP/ok.sh" attempt=0; assert_exit 0 "$RC"; assert_file_contains "is there already" "$TMP/out"
  [ -e "$(_s claude.json)" ] && [ ! -e "$(_g claude.unavailable)" ] && [ ! -e "$(_g claude.retried)" ]; assert_exit 0 $?
}

test_the_cross_list_reads_clean_from_windows_python() {
  _repo; _cut "$C2" 6 "$TMP/merge.sh"
  _pyk <<'PY'
import builtins
_open = builtins.open
def _open_crlf(file, mode='r', buffering=-1, encoding=None, errors=None, newline=None, *a):   # native Windows Python
    if newline is None and 'b' not in mode and any(c in mode for c in 'wax'):
        newline = '\r\n'
    return _open(file, mode, buffering, encoding, errors, newline, *a)
builtins.open = _open_crlf
PY
  "$TMP/pk/bin/koji-py" -c 'import sys; open(sys.argv[1], "w").write("x\n")' "$TMP/crlf"
  assert_eq 3 "$(wc -c < "$TMP/crlf" | tr -d ' ')" "the stub writes a text line as Windows does: x\\r\\n"
  printf 'codex|high|high|inherit|both|auto\n' > "$TMP/run/duet-setup"; "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'diff --git a/a.txt b/a.txt\n+line two\n' > "$TMP/run/diff-g1-attempt-0.patch"
  printf 'agy\ncodex\n' > "$(_g backend.txt)"
  printf '[%s]' "$(_f high 1 bug)" > "$(_s agy.json)"; printf '[%s]' "$(_f high 3 race)" > "$(_s codex.json)"
  _run "$TMP/merge.sh" KOJI="$TMP/pk" attempt=0
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "$(printf 'agy\ncodex')" "$(cat "$(_g cross.legs)")" "bash reads the list: no family ends in \\r"
  printf '[]' > "$(_g agy.cross.json)"; printf 'agy xhigh\n' > "$(_g agy.cross.provider)"
  printf '[]' > "$(_g codex.cross.json)"; printf 'codex xhigh\n' > "$(_g codex.cross.provider)"
  _run "$TMP/merge.sh" KOJI="$TMP/pk" attempt=0
  assert_file_contains "next: decide" "$TMP/out" "the second pass finds every cross leg"
}

test_one_unavailable_leg_leaves_the_verdict_to_the_others() {
  _repo; _cut "$C2" 6 "$TMP/merge.sh"
  "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'claude\nagy\ncodex\n' > "$(_g backend.txt)"
  printf '[%s]' "$(_f high 1 bug)" > "$(_s claude.json)"; printf '[%s]' "$(_f high 1 bug)" > "$(_s codex.json)"
  _run "$TMP/merge.sh" attempt=0
  assert_file_contains "the agy leg has no result yet" "$TMP/out" "a pending leg is not unavailable"
  printf 'QUOTA\n' > "$(_g agy.unavailable)"
  _run "$TMP/merge.sh" attempt=0
  assert_file_contains "next: decide" "$TMP/out"
  assert_eq "['claude', 'codex'] ['agy']" "$(_v "'%s %s' % (v['reviewers'], v['unavailable'])")"
  assert_eq "$(printf 'claude\nagy\ncodex')" "$(cat "$(_g backend.txt)")" "no substitution while a family answered"
}

test_no_family_answered_substitutes_once_then_defers() {
  _repo; _cut "$C2" 6 "$TMP/merge.sh"
  "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'agy\ncodex\n' > "$(_g backend.txt)"
  printf 'QUOTA\n' > "$(_g agy.unavailable)"; printf 'ERROR\n' > "$(_g codex.unavailable)"
  _run "$TMP/merge.sh" attempt=0; assert_exit 1 "$RC" "no prompt: the substitute was not started"
  _run "$TMP/merge.sh" attempt=0; assert_file_contains "the claude leg was never started" "$TMP/out" "a merge that was cut off here names it"
  printf 'agy\ncodex\n' > "$(_g backend.txt)"; echo x > "$TMP/run/prompt-g1-attempt-0.txt"; _run "$TMP/merge.sh" attempt=0; assert_exit 0 "$RC"
  assert_file_contains "reviewed by a fresh-context reviewer of your own family" "$TMP/out"
  assert_eq codex-quota-substituted "$(cat "$(_g backend.txt)")"
  _run "$TMP/merge.sh" attempt=0
  assert_file_contains "the claude leg has no result yet" "$TMP/out" "the substitute is a Claude leg"
  printf '[]' > "$(_s claude.json)"
  _run "$TMP/merge.sh" attempt=0
  assert_eq "['claude'] ['agy', 'codex']" "$(_v "'%s %s' % (v['reviewers'], v['unavailable'])")" "the substitute's verdict names the legs that failed"
  rm "$(_s claude.json)"; printf 'MALFORMED\n' > "$(_g claude.unavailable)"
  _run "$TMP/merge.sh" attempt=0
  assert_file_contains "defer \"$TMP/run\" 'reviewer unavailable — agy: QUOTA codex: ERROR claude: MALFORMED'" "$TMP/out" "never substitute twice; every failed leg is named"
  printf 'claude\n' > "$(_g backend.txt)"
  _run "$TMP/merge.sh" attempt=0
  assert_file_contains "no family answered" "$TMP/out" "a Claude leg that failed is not substituted"
}

test_a_confirm_with_the_pair_keeps_claudes_mediums() {
  _repo; _cut "$C2" 1 "$TMP/2c.sh"; _cut "$C2" 6 "$TMP/merge.sh"; _cut "$D2" 1 "$TMP/2d.sh"
  printf 'line two\n' >> "$P/a.txt"
  printf 'claude-then-codex|high|high|inherit|both|auto\n' > "$TMP/run/duet-setup"
  _run "$TMP/2c.sh" PATH="$(_clis agy codex)"
  assert_file_contains "legs = claude" "$TMP/out"
  printf '[%s]' "$(_f medium 5 style)" > "$(_s claude.json)"
  _run "$TMP/merge.sh" attempt=0; assert_file_contains "next: decide" "$TMP/out"
  _run "$TMP/2d.sh"
  assert_file_contains "the outside voice confirms on the same snapshot" "$TMP/out"
  [ ! -e "$TMP/run/findings-g1-attempt-0.json" ] && [ ! -e "$(_g verdict.json)" ] && [ -s "$(_s claude.json)" ]
  assert_exit 0 $? "arming drops the HIGHs and the verdict, and keeps Claude's slot as the archive"
  assert_file_contains '"claude"' "$(_g claude-verdict.json)" "Claude's stage verdict is kept for Step 6's Yield"
  _run "$TMP/merge.sh" attempt=0
  assert_file_contains "the confirm is armed but not dispatched — run prepare" "$TMP/out" "never a wait for a leg that has no name"
  _run "$TMP/2c.sh" PATH="$(_clis agy codex)"
  assert_file_contains "legs = agy codex" "$TMP/out"
  printf '[%s]' "$(_f medium 6 perf)" > "$(_s agy.json)"; printf '[%s]' "$(_f medium 6 perf)" > "$(_s codex.json)"
  _run "$TMP/merge.sh" attempt=0
  assert_file_contains "from agy+codex" "$TMP/out" "the confirm merges the outside slots only"
  _run "$TMP/2d.sh"
  assert_file_contains "PASS (2 medium noted)" "$TMP/out" "the verdict's medium and Claude's archived one"
  assert_file_contains "style at 5" "$(_g fix.json)" "Claude's style MEDIUM is fixed on the spot"
}

test_a_confirm_with_no_outside_answer_passes_on_the_archive() {
  _repo; _cut "$C2" 6 "$TMP/merge.sh"; _cut "$D2" 1 "$TMP/2d.sh"; _cut "## Step 6 — Report" 2 "$TMP/s6.sh"
  printf 'claude-then-codex|high|high|inherit\n' > "$TMP/run/duet-setup"; "$KL" start "$TMP/run" gate-g1 gate 1
  ( cd "$P" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/run/gate-g1-attempt-0.tree" >/dev/null )
  printf 'claude+codex-confirm\noutside\n' > "$(_g backend.txt)"
  printf '[%s]' "$(_f medium 5 style)" > "$(_s claude.json)"; printf 'ERROR\n' > "$(_g outside.unavailable)"
  printf '{"reviewers":["claude"],"yield":{"claude":{"raised":1,"agreed":0}}}' > "$(_g claude-verdict.json)"   # 2d set it aside when it armed the confirm
  _run "$TMP/merge.sh" attempt=0
  assert_file_contains "passes on the lead's verdict alone" "$TMP/out"
  assert_eq claude+codex-unavailable "$(cat "$(_g backend.txt)")"
  [ ! -e "$(_g claude-verdict.json)" ]; assert_exit 0 $? "the verdict holds Claude's review now: no second copy"
  _run "$TMP/merge.sh" attempt=0
  assert_eq "['claude'] ['outside']" "$(_v "'%s %s' % (v['reviewers'], v['unavailable'])")" "run again, the merge still names the outside leg"
  _run "$TMP/2d.sh"
  assert_file_contains "PASS (1 medium noted)" "$TMP/out" "one medium, not counted twice"
  _run "$TMP/s6.sh"
  assert_file_contains "Yield:     claude 1 raised, agreement unmeasured in 1 review(s)" "$TMP/out" "Claude's review counts once"
}

# 0.16: under a Codex lead the lead's own legs are `codex`: its slot, verdict and
# archive carry that name, and the confirm clears only the OUTSIDE slots.
test_a_codex_lead_confirms_and_keeps_its_own_archive() {
  local L=CODEX_THREAD_ID=t1
  _repo; _cut "$C2" 1 "$TMP/2c.sh"; _cut "$C2" 6 "$TMP/merge.sh"; _cut "$D2" 1 "$TMP/2d.sh"
  printf 'line two\n' >> "$P/a.txt"
  printf 'claude-then-codex|high|high|inherit|both|auto\n' > "$TMP/run/duet-setup"
  _run "$TMP/2c.sh" "$L" PATH="$(_clis agy)"
  assert_file_contains "legs = codex" "$TMP/out" "the lead's leg carries the lead's CLI"
  printf '[%s]' "$(_f medium 5 style)" > "$(_s codex.json)"
  _run "$TMP/merge.sh" "$L" attempt=0; assert_file_contains "next: decide" "$TMP/out"
  _run "$TMP/2d.sh" "$L"
  assert_file_contains "the outside voice confirms on the same snapshot" "$TMP/out" "a Codex lead's pass is confirmed too"
  assert_eq "claude+codex-confirm" "$(head -n1 "$(_g backend.txt)")"
  [ -s "$(_g codex-verdict.json)" ] && [ -s "$(_s codex.json)" ]; assert_exit 0 $? "the lead's verdict is set aside, its slot kept"
  printf '[]' > "$(_s agy.json)"; printf '[]' > "$(_s claude.json)"; printf 'QUOTA\n' > "$(_g agy.unavailable)"; printf 'x\n' > "$(_g codex.retried)"
  printf '75\n' > "$(_g agy.exit)"; printf '75\n' > "$(_g outside.exit)"; printf '75\n' > "$(_g agy.cross.exit)"; printf '0\n' > "$(_g codex.exit)"; : > "$(_g outside.retried)"
  _run "$TMP/2c.sh" "$L" PATH="$(_clis agy)"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "legs = outside" "$TMP/out"
  [ ! -e "$(_s agy.json)" ] && [ ! -e "$(_s claude.json)" ] && [ ! -e "$(_g agy.unavailable)" ]; assert_exit 0 $? "the outside slots are cleared"
  [ -s "$(_s codex.json)" ] && [ -e "$(_g codex.retried)" ]; assert_exit 0 $? "the lead's archive (codex) survives the re-entry"
  [ ! -e "$(_g agy.exit)" ] && [ ! -e "$(_g outside.exit)" ] && [ ! -e "$(_g agy.cross.exit)" ] && [ -e "$(_g codex.exit)" ]
  assert_exit 0 $? "no old outside status: a finished call is replayed, never read as the new one"
  [ -e "$(_g outside.retried)" ]; assert_exit 0 $? "a spent retry stays: its prompt carries the reminder, and a replay must match it"
  printf 'ERROR\n' > "$(_g outside.unavailable)"
  _run "$TMP/merge.sh" "$L" attempt=0
  assert_file_contains "passes on the lead's verdict alone" "$TMP/out"
  assert_eq "['codex'] ['outside']" "$(_v "'%s %s' % (v['reviewers'], v['unavailable'])")" "the archive stands in as the codex slot"
}

test_a_codex_lead_substitutes_its_own_family_once() {
  local L=CODEX_THREAD_ID=t1
  _repo; _cut "$C2" 6 "$TMP/merge.sh"
  "$KL" start "$TMP/run" gate-g1 gate 1
  printf 'outside\n' > "$(_g backend.txt)"; printf 'QUOTA\n' > "$(_g outside.unavailable)"; echo x > "$TMP/run/prompt-g1-attempt-0.txt"
  _run "$TMP/merge.sh" "$L" attempt=0
  assert_file_contains "reviewed by a fresh-context reviewer of your own family" "$TMP/out"
  _run "$TMP/merge.sh" "$L" attempt=0
  assert_file_contains "the codex leg has no result yet" "$TMP/out" "the substitute is the lead's own leg"
  printf '[]' > "$(_s codex.json)"
  _run "$TMP/merge.sh" "$L" attempt=0
  assert_eq "['codex'] ['outside']" "$(_v "'%s %s' % (v['reviewers'], v['unavailable'])")"
}

test_consult_replay_checks_external_files_on_the_same_attempt() {
  _repo; _cut "$C2" 1 "$TMP/2c.sh"; _cut "$D2" 4 "$TMP/consult.sh"
  local r="$TMP/run" external="$(cd "$TMP" && pwd -P)/external" leg reply
  leg="$r/gate-g1-attempt-0-consult-agy"
  mkdir -p "$TMP/consult-fake/home"
  cp "$KOJI/tests/fixtures/fake-agy" "$TMP/consult-fake/agy"
  chmod +x "$TMP/consult-fake/agy"
  local -a call=("$TMP/consult.sh" attempt=0 FAM=agy
    "PATH=$TMP/consult-fake:$(_clean_sys_path)" "HOME=$TMP/consult-fake/home"
    "FAKE_AGY_DIR=$TMP/consult-fake" FAKE_AGY_MODE=success)
  printf '%s\n' "$external" > "$r/gate-g1-extra-paths"
  echo original > "$external"
  (cd "$P" && "$KOJI/bin/koji-extra-paths" start "$r/gate-g1") || { _fail baseline; return; }
  echo first > "$external"; _run "$TMP/2c.sh"; assert_exit 0 "$RC"
  reply='[{"fingerprint":"a.txt:1:bug","verdict":"WITHDRAW","guidance":"ok"}]'
  _run "${call[@]}" "FAKE_AGY_REPLY=$reply"
  assert_file_contains WITHDRAW "$leg.raw"
  [ -s "$leg.provider.dispatch.json" ] || { _fail journal; return; }
  rm "$leg.exit"
  reply='[{"fingerprint":"a.txt:1:bug","verdict":"RECONFIRM","guidance":"still wrong"}]'
  _run "${call[@]}" "FAKE_AGY_REPLY=$reply"
  assert_file_contains WITHDRAW "$leg.raw" "unchanged inputs replay the completed consult"
  echo second > "$external"; _run "$TMP/2c.sh"; assert_exit 0 "$RC"
  _run "${call[@]}" "FAKE_AGY_REPLY=$reply"
  assert_file_contains RECONFIRM "$leg.raw" "a changed external file requires a new consult"
  assert_eq 2 "$(grep -c call "$TMP/consult-fake/stream.calls")"
  echo third > "$external"; _run "${call[@]}" "FAKE_AGY_REPLY=$reply"
  assert_exit 79 "$RC" "do not consult on a stale snapshot"
}

test_the_consult_never_names_the_lead_as_an_outside_voice() {
  local L=CODEX_THREAD_ID=t1
  _repo; _fk; _cut "$D2" 3 "$TMP/ask.sh"; _cut "$D2" 4 "$TMP/consult.sh"
  "$KL" start "$TMP/run" gate-g1 gate 0
  printf '[%s,%s]' "$(_f high 1 bug agy,codex)" "$(_f high 2 race codex-b)" > "$TMP/run/findings-g1-attempt-0.json"
  printf '{"yield": {}}' > "$TMP/run/gate-g1-attempt-0-verdict.json"
  _run "$TMP/ask.sh" "$L" attempt=0
  assert_file_contains "codex (lead) 1 HIGH(s)" "$TMP/out" "the lead's family is marked"
  rm -f "$TMP/oe.args"
  _run "$TMP/consult.sh" "$L" KOJI="$TMP/fk" attempt=0 FAM=codex
  assert_exit 79 "$RC" "the lead is asked by a lead call, never koji-outside-exec"
  [ ! -e "$TMP/oe.args" ]; assert_exit 0 $? "nothing was dispatched"
  _run "$TMP/consult.sh" "$L" KOJI="$TMP/fk" attempt=0 FAM=agy
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "--only agy" "$TMP/oe.args"
}

test_a_high_withdrawn_before_the_confirm_stays_withdrawn() {
  local A=(gate_id=final-fixes-1 "gate_name=final fixes 1" attempt=0)
  local F="$TMP/run/findings-final-fixes-1-attempt-0" G="$TMP/run/gate-final-fixes-1-attempt-0"
  _final_fixture; _cut "$C2" 6 "$TMP/merge.sh"; _cut "$D2" 1 "$TMP/2d.sh"; _cut "$D2" 2 "$TMP/after.sh"
  printf 'claude-then-codex|high|high|inherit\n' > "$TMP/run/duet-setup"
  _run "$TMP/3c-1.sh"; _reviewed 1   # Step 3c's one review of the fixes: no retry, a HIGH goes to the consult
  printf 'claude\n' > "$G-backend.txt"; printf '[%s,%s]' "$(_f high 1 bug)" "$(_f medium 5 style)" > "$F-claude.json"
  _run "$TMP/merge.sh" "${A[@]}"; _run "$TMP/2d.sh" "${A[@]}"
  assert_file_contains "retry budget exhausted, consulting" "$TMP/out"
  printf '[{"fingerprint":"a.txt:1:bug","verdict":"WITHDRAW","guidance":""}]' > "$G-consult-claude.json"
  _run "$TMP/after.sh" "${A[@]}"
  assert_file_contains "every HIGH withdrawn at consult — run decide again" "$TMP/out" "the consult never passes the gate itself: 2d arms the confirm"
  _run "$TMP/2d.sh" "${A[@]}"
  assert_file_contains "the outside voice confirms on the same snapshot" "$TMP/out"
  assert_file_not_contains "bug at 1" "$F-claude.json" "the archive keeps the consult's result"
  assert_file_contains "style at 5" "$F-claude.json" "and Claude's mediums"
  printf 'claude+codex-confirm\noutside\n' > "$G-backend.txt"; printf 'ERROR\n' > "$G-outside.unavailable"
  _run "$TMP/merge.sh" "${A[@]}"; _run "$TMP/2d.sh" "${A[@]}"
  assert_file_contains "PASS (1 medium noted)" "$TMP/out" "on the archive, the withdrawn HIGH does not stand again"
  _run "$TMP/3c-2.sh"
  assert_file_not_contains "bug at 1" "$TMP/run/final-open-1.json" "nor is it open again in Step 3c"
}

test_the_consult_asks_each_family_in_agreed_by() {
  _repo; _fk; _cut "$D2" 3 "$TMP/ask.sh"; _cut "$D2" 4 "$TMP/consult.sh"; _cut "$D2" 5 "$TMP/kcollect.sh"
  "$KL" start "$TMP/run" gate-g1 gate 0
  printf '[%s,%s,%s]' "$(_f high 1 bug agy,codex)" "$(_f high 2 race claude)" "$(_f high 3 leak)" > "$TMP/run/findings-g1-attempt-0.json"
  _run "$TMP/ask.sh" attempt=0
  assert_file_contains "consult: claude (lead) 1 HIGH(s), agy 1 HIGH(s), codex 1 HIGH(s)" "$TMP/out"
  assert_file_contains "bug at 1" "$(_g consult-ask-agy.json)"; assert_file_not_contains "race at 2" "$(_g consult-ask-agy.json)"
  assert_file_contains "race at 2" "$(_g consult-ask-claude.json)"
  assert_eq "" "$(grep -l 'leak at 3' "$TMP/run"/gate-g1-attempt-0-consult-ask-*.json)" "a HIGH with no family is asked of no one"
  printf '[{"fingerprint":"a.txt:1:bug","verdict":"WITHDRAW","guidance":"x"}]' > "$TMP/oe.reply"
  _run "$TMP/consult.sh" KOJI="$TMP/fk" attempt=0 FAM=codex
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "--expect consult --only codex" "$TMP/oe.args" "pinned to the family asked"
  assert_file_contains "the planned fix" "$(_g consult-codex.prompt)"
  _run "$TMP/kcollect.sh" KOJI="$TMP/fk" attempt=0 FAM=codex
  assert_file_contains "WITHDRAW" "$(_g consult-codex.json)" "the reply is filed per family"
  printf '[%s]' "$(_f high 3 leak)" > "$TMP/run/findings-g1-attempt-0.json"
  _run "$TMP/ask.sh" attempt=0
  assert_file_contains "no family to ask" "$TMP/out"
}

test_a_high_goes_only_when_every_family_in_agreed_by_withdrew_it() {
  _repo; _cut "$D2" 2 "$TMP/after.sh"
  ( cd "$P" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/run/gate-g1-attempt-0.tree" >/dev/null )
  "$KL" start "$TMP/run" gate-g1 gate 0
  printf '[%s,%s,%s,%s]' "$(_f high 1 bug agy,codex)" "$(_f high 2 race claude)" "$(_f high 3 leak)" \
    '{"severity":"high","file":"a.txt","line":4,"category":"io","description":"io at 4","agreed_by":[]}' > "$TMP/run/findings-g1-attempt-0.json"
  local w='"verdict":"WITHDRAW","guidance":""'
  printf '[{"fingerprint":"a.txt:1:bug",%s},{"fingerprint":"a.txt:3:leak",%s},{"fingerprint":"a.txt:4:io",%s}]' "$w" "$w" "$w" > "$(_g consult-agy.json)"
  printf '[{"fingerprint":"a.txt:1:bug","verdict":"RECONFIRM","guidance":"guard it"},{"fingerprint":"a.txt:1:bug",%s}]' "$w" > "$(_g consult-codex.json)"   # both answers: it stands
  printf '[{"fingerprint":"a.txt:2:race",%s}]' "$w" > "$(_g consult-claude.json)"
  _run "$TMP/after.sh" attempt=0
  assert_file_contains "withdrawn by claude: a.txt:2:race" "$TMP/out"
  assert_file_contains "recording 3 unresolved high finding(s)" "$TMP/out" "bug (codex reconfirmed), leak and io (no family)"
  assert_file_contains "  - a.txt:1:bug: guard it" "$TMP/out" "codex's guidance is read"
  printf '[{"fingerprint":"a.txt:1:bug",%s}]' "$w" > "$(_g consult-codex.json)"
  _run "$TMP/after.sh" attempt=0
  assert_file_contains "withdrawn by agy+codex: a.txt:1:bug" "$TMP/out"
  assert_file_contains "leak at 3" "$TMP/run/findings-g1-attempt-0.json" "an empty agreed_by never withdraws"
  assert_file_contains "io at 4" "$TMP/run/findings-g1-attempt-0.json"
}

test_final_a_withdrawn_high_stays_out_of_the_open_list() {
  _final_fixture; _cut "$D2" 2 "$TMP/after.sh"
  _run "$TMP/3c-1.sh"; _reviewed 1
  printf '[{"severity":"high","file":"d.txt","line":4,"category":"bug","description":"h3","agreed_by":["agy"]}]' > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  printf '{"verdict":"REJECT","reviewers":["agy"],"yield":{},"high_consensus":[],"high_contested":[{"severity":"high","file":"d.txt","line":4,"category":"bug","description":"h3","agreed_by":["agy"]}],"medium":[{"severity":"medium","file":"f.txt","line":6,"category":"perf","description":"m3"}],"low":[]}' \
    > "$TMP/run/gate-final-fixes-1-attempt-0-verdict.json"
  printf '[{"fingerprint":"d.txt:4:bug","verdict":"WITHDRAW","guidance":""}]' > "$TMP/run/gate-final-fixes-1-attempt-0-consult-agy.json"
  _run "$TMP/after.sh" gate_id=final-fixes-1 gate_name="final fixes 1" attempt=0
  assert_file_contains "every HIGH withdrawn at consult" "$TMP/out"
  _run "$TMP/3c-2.sh"
  assert_file_not_contains '"h3"' "$TMP/run/final-open-1.json" "the verdict's HIGH was withdrawn: it stays out"
  assert_file_contains '"m3"' "$TMP/run/final-open-1.json" "the verdict's mediums are open"
}

test_step_6_reads_new_and_old_gates() {
  _repo; _cut "## Step 6 — Report" 2 "$TMP/s6.sh"
  printf 'claude\nagy\ncodex\n' > "$TMP/run/gate-n1-attempt-0-backend.txt"
  printf 'agy xhigh\n' > "$TMP/run/gate-n1-attempt-0-agy.provider"; printf 'codex xhigh\n⚠ codex: a note\n' > "$TMP/run/gate-n1-attempt-0-codex.provider"
  printf '{"reviewers":["claude","agy","codex"],"yield":{"claude":{"raised":2,"agreed":1},"agy":{"raised":1,"agreed":1}},"medium":[%s]}' "$(_f medium 2 perf)" > "$TMP/run/gate-n1-attempt-0-verdict.json"
  printf 'codex-error-substituted\n' > "$TMP/run/gate-n2-attempt-0-backend.txt"
  printf '{"reviewers":["claude"],"yield":{"claude":{"raised":1,"agreed":0}},"medium":[]}' > "$TMP/run/gate-n2-attempt-0-verdict.json"
  printf 'both:claude-only\n' > "$TMP/run/gate-o1-attempt-0-backend.txt"   # before 0.13.0: slot ids, no yield
  printf '{"reviewers":["claude","codex"],"medium":[%s]}' "$(_f medium 3 style)" > "$TMP/run/gate-o1-attempt-0-verdict.json"
  printf 'codex\n' > "$TMP/run/gate-o2-attempt-0-backend.txt"; printf 'agy high\n' > "$TMP/run/codex-o2-attempt-0.raw.provider"
  printf '[%s,%s]' "$(_f high 1 bug)" "$(_f medium 4 deadcode)" > "$TMP/run/findings-o2-attempt-0.json"
  _run "$TMP/s6.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "n1=claude+agy+codex[agy xhigh, codex xhigh]" "$TMP/out"
  assert_file_contains "o1=both:claude-only[none]" "$TMP/out" "an old record prints as it is"
  assert_file_contains "o2=codex[agy high]" "$TMP/out"
  assert_file_contains "  ⚠ codex: a note" "$TMP/out"
  assert_file_contains "same-model review at n2, o1 —" "$TMP/out" "from the verdict, else the old record"
  assert_file_contains "Yield:     claude 3 raised, 1 agreed in 1/2 multi-family review(s) · agy 1 raised, 1 agreed in 1 review(s)" "$TMP/out"
  assert_file_contains "n1: 1 (perf ×1); o1: 1 (style ×1); o2: 1 (deadcode ×1)" "$TMP/out"
  # Files written in one clock tick can be returned in either directory order.
  touch -r "$TMP/run/gate-n2-attempt-0-backend.txt" "$TMP/run/gate-o1-attempt-0-backend.txt"
  touch -t 202001010000 "$TMP/run/gate-o2-attempt-0-backend.txt"
  assert_file_contains "Attempts (gate #attempt: verdict · time · findings per family):" "$TMP/out"
  _pyk <<'PY'
import glob, os, sys
_glob = glob.glob
glob.glob = lambda *a, **kw: sorted(_glob(*a, **kw), reverse=True)
_listdir = os.listdir
def _listdir_logged(*a):   # a call the report itself makes, not one inside a module it imports
    if sys._getframe(1).f_globals.get('__name__') == '__main__':
        sys.stderr.write('os.listdir\n')
    return _listdir(*a)
os.listdir = _listdir_logged
PY
  _run "$TMP/s6.sh" KOJI="$TMP/pk"
  assert_eq 1 "$(grep -c '^os.listdir$' "$TMP/out")" "the run dir is listed once, not once per gate"
  assert_file_contains "Reviewers: o2=" "$TMP/out" "earlier gates keep their place"
  assert_file_contains "same-model review at n2, o1 —" "$TMP/out" "tied timestamps have a stable order"
}

_low() { printf '{"severity":"low","file":"%s","line":%s,"category":"%s","description":"%s"}' "$1" "$2" "$3" "$4"; }

test_final_chosen_lows_come_from_every_verdict_and_the_archive() {
  _final_fixture
  python3 - "$TMP/run/verdict.json" "$(_low f1.txt 1 nit from-final)" <<'PY'
import json, sys
v = json.load(open(sys.argv[1])); v['low'] = [json.loads(sys.argv[2])]; json.dump(v, open(sys.argv[1], 'w'))
PY
  _run "$TMP/3c-1.sh"
  _reviewed 1
  printf '[]' > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  printf '{"medium": [], "low": [%s]}' "$(_low f2.txt 2 nit from-fix-verdict)" > "$TMP/run/gate-final-fixes-1-attempt-0-verdict.json"
  printf '{"medium": [], "low": [%s]}' "$(_low f3.txt 3 nit from-claude-verdict)" > "$TMP/run/gate-final-fixes-1-attempt-0-claude-verdict.json"
  printf '[%s,%s]' "$(_low f4.txt 4 nit from-archive)" "$(_low c.txt 3 perf archive-low-of-an-open-medium)" > "$TMP/run/findings-final-fixes-1-attempt-0-claude.json"
  printf 'f1.txt:1:nit\nf2.txt:2:nit\nf3.txt:3:nit\nf4.txt:4:nit\nc.txt:3:perf\nzz.txt:9:ghost\n' > "$TMP/run/final-lows-1.txt"
  _run "$TMP/3c-2.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  local O="$TMP/run/final-open-1.json" w
  for w in from-final from-fix-verdict from-claude-verdict from-archive; do assert_file_contains "$w" "$O"; done
  assert_file_contains "chosen LOW zz.txt:9:ghost" "$TMP/out" "an unmatched fingerprint is named"
  assert_file_contains '"m1"' "$O" "the medium keeps its place"
  assert_file_not_contains "archive-low-of-an-open-medium" "$O" "dedup by severity: the medium beats the low"
  assert_eq 5 "$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$O")" "m1, four lows"
}

test_final_without_a_lows_file_no_low_reaches_the_open_list() {
  _final_fixture
  python3 - "$TMP/run/verdict.json" "$(_low f1.txt 1 nit from-final)" <<'PY'
import json, sys
v = json.load(open(sys.argv[1])); v['low'] = [json.loads(sys.argv[2])]; json.dump(v, open(sys.argv[1], 'w'))
PY
  _run "$TMP/3c-1.sh"; _reviewed 1
  printf '[]' > "$TMP/run/findings-final-fixes-1-attempt-0.json"
  _run "$TMP/3c-2.sh"
  assert_file_not_contains "from-final" "$TMP/run/final-open-1.json"
}

_step1() {   # _step1 <plan front matter lines…> — Step 1's block, run as an agent runs it; sets RUN1 (the run dir it made)
  _repo; rm -rf "$TMP/t1"; mkdir -p "$TMP/t1"
  { printf -- '---\n'; for l in "$@"; do printf '%s\n' "$l"; done; printf -- '---\n\n# Plan\n'; } > "$P/plan.md"
  cat > "$TMP/s1.sh" <<'SH'
export WALK="${T_WALK:-}" WALK_SCOPE="${T_SCOPE:-}" FINAL_SETUP="${T_FINAL:-}"
"$KOJI/bin/koji-gate" start plan.md "${T_TUPLE:-codex|high|high|inherit|one|auto}"
SH
  RC=0; ( export KOJI TMPDIR="$TMP/t1"; cd "$P" && bash "$TMP/s1.sh" ) > "$TMP/out" 2>&1 || RC=$?
  RUN1=$(sed -n 's/^Start SHA: [0-9a-f]* | Run dir: \([^ ]*\) |.*$/\1/p' "$TMP/out")
}

test_the_lead_that_starts_a_run_is_the_only_one_that_goes_on() {
  ANTIGRAVITY_CONVERSATION_ID=c-none _step1 "status: pending"; assert_exit 1 "$RC"; assert_file_contains 'koji-lead" set gemini' "$TMP/out"
  assert_eq 0 "$(find "$TMP/t1" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" "no run dir is made"
  T_TUPLE='claude|high|high|inherit|one|none' _step1 "status: pending"; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  RC=0; ( cd "$P" && CODEX_THREAD_ID=t1 "$KOJI/bin/koji-gate" segment "$RUN1" g1 ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 1 "$RC"; assert_file_contains "began under the lead 'claude claude'" "$TMP/out"; [ ! -e "$RUN1/gate" ]; assert_exit 0 $? "nothing was opened"
}

test_step_1_refuses_a_walked_plan_without_a_listed_walk_name() {
  _step1 "status: pending" "walks:" "  A: Parts 1–4" "  B: Parts 5–7"
  assert_exit 1 "$RC"
  assert_file_contains "walked in parts (walks: A, B) — name the walk" "$TMP/out"
  assert_eq 0 "$(find "$TMP/t1" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" "no run dir is made"
  T_WALK=C _step1 "status: pending" "walks: [A, B]"
  assert_exit 1 "$RC" "a walk the plan does not list"
  assert_file_contains "name the walk" "$TMP/out"
  T_WALK='a b' _step1 "walks: [A]"
  assert_exit 1 "$RC" "a bad id"
}

test_step_1_stops_for_a_final_setup_that_cannot_run() {
  # The lead is Claude, so `claude only` can never be the final review's outside voice.
  T_FINAL='codex|max|max|opus|claude|auto' _step1 "status: pending"
  assert_exit 1 "$RC" "$(cat "$TMP/out")"; assert_file_contains "cannot be an outside voice of this run" "$TMP/out"
  NO_FINAL_REVIEW=1 T_FINAL='codex|max|max|opus|claude|auto' _step1 "status: pending"
  assert_exit 0 "$RC" "no final review: nothing to check"
  T_FINAL='codex|max|max|opus|one|auto' _step1 "status: pending"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_file_contains "codex|max" "$RUN1/duet-setup.final"
}

test_step_1_names_the_open_slices_of_an_earlier_run() {
  local old slice; _step1 "status: pending"; old=$RUN1; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  slice=$(cd "$P" && "$KL" start "$old" gate-g1 gate 1 >/dev/null && "$KOJI/bin/koji-tree-snapshot" capture "$old/gate-g1-attempt-0.tree" >/dev/null &&
    "$KOJI/bin/koji-slices" ahead "$old" g1 next 2>/dev/null)
  RC=0; ( export KOJI TMPDIR="$TMP/t1" FROM_GATE=g2 PREVIOUS_RUN=--prior-run-git-only; cd "$P" && bash "$TMP/s1.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_file_contains "built ahead by an earlier run and not in this checkout: $slice" "$TMP/out"
  RUN1=$(sed -n 's/^Start SHA: [0-9a-f]* | Run dir: \([^ ]*\) |.*$/\1/p' "$TMP/out")
  assert_eq "" "$("$KOJI/bin/koji-slices" left "$RUN1")" "this run skips gate g1, so nothing of it may stop Step 3"
}

test_step_1_saves_the_setup_unless_it_is_for_this_run_only() {
  local cfg="$KOJI/bin/koji-config" saved='codex|max|max|opus|both|none'
  "$cfg" set duet_setup "$saved" >/dev/null
  T_TUPLE='codex|high|high|inherit|claude|none' _step1 "status: pending"   # the lead is Claude
  assert_exit 1 "$RC"; assert_eq "$saved" "$("$cfg" get duet_setup)" "a setup that cannot run replaces nothing"
  T_FINAL='codex|max|max|opus|claude|auto' _step1 "status: pending"
  assert_exit 1 "$RC"; assert_eq "$saved" "$("$cfg" get duet_setup)" "nor one whose final review cannot"
  SETUP_RUN_ONLY=1 _step1 "status: pending"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "$saved" "$("$cfg" get duet_setup)" "this run only: the saved pick stays"
  assert_eq 'codex|high|high|inherit|one|auto' "$(cat "$RUN1/duet-setup")" "the run has its own"
  assert_file_contains '"source": "run-only"' "$RUN1/run-record.json"
  _step1 "status: pending"
  assert_eq 'codex|high|high|inherit|one|auto' "$("$cfg" get duet_setup)" "an ordinary run saves it"
}

test_step_1_names_the_arbiter() {
  _step1 "status: pending"
  assert_file_contains "| Arbiter: lead high inherit | Gate legs:" "$TMP/out" "the lead has no deadline"
  T_TUPLE='codex|high|high|inherit|one|auto|agy=gemini-4-carbon:xhigh,arbiter=agy' _step1 "status: pending"
  assert_file_contains "| Arbiter: agy xhigh gemini-4-carbon 1800s | Gate legs:" "$TMP/out"
}

test_step_1_records_the_walk_and_its_scope() {
  T_WALK=B _step1 "status: pending" "walks:" "  A: Parts 1–4" "  B: Parts 5–7"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "$(printf 'B\nParts 5–7')" "$(cat "$RUN1/walk")" "the scope comes from the plan's map"
  assert_file_contains "Walk B: Parts 5–7 — checkpoints, segments and the promise audit cover only this scope" "$TMP/out"
  T_WALK=A T_SCOPE="only the parser" _step1 "walks: [A, B]"
  assert_eq "$(printf 'A\nonly the parser')" "$(cat "$RUN1/walk")" "a plan with no scope for the walk: the phrase's scope is used"
  T_WALK=B T_SCOPE="only Part 5" _step1 "walks:" "  A: Parts 1–4" "  B: Parts 5–7"
  assert_eq "$(printf 'B\nParts 5–7')" "$(cat "$RUN1/walk")" "the plan's scope wins over the phrase's"
  assert_file_contains "walk B: the plan's scope is used — Parts 5–7" "$TMP/out" "the difference is printed"
  T_WALK=B T_SCOPE="Parts 5–7" _step1 "walks:" "  A: Parts 1–4" "  B: Parts 5–7"
  assert_file_not_contains "the plan's scope is used" "$TMP/out" "no line when the two agree"
  T_WALK=Z _step1 "status: pending"
  assert_exit 0 "$RC" "a walk named for a plan without walks:"
  assert_eq "Z" "$(head -n1 "$RUN1/walk")"
  _step1 "status: pending"
  assert_exit 0 "$RC"; [ ! -e "$RUN1/walk" ] && _ok || _fail "no walk file for a plain run"
  [ -f "$RUN1/rules.md" ] && _ok || _fail "Step 1 leaves a rules.md (empty when koji-memory has nothing)"
}

test_step_4_keeps_the_run_records_and_names_the_path() {
  _repo; mkdir -p "$P/.koji"; printf 'docs_dir: .koji\n' > "$P/.koji.yaml"
  printf 'PASS\n' > "$TMP/run/final-result"; printf '{"verdict":"PASS"}\n' > "$TMP/verdict.json"
  _cut "## Step 4 — Plan reconciliation" 1 "$TMP/s4.sh"
  _run "$TMP/s4.sh" TEST_VERDICT="$TMP/verdict.json" PLAN_FILE="$P/my-plan.md"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  local K=".koji/runs/$(date +%Y-%m-%d)-duet-impl-my-plan"
  assert_file_contains "Kept run records: $K" "$TMP/out"
  assert_eq "$K" "$(cat "$TMP/run/kept-dir")"
  [ -f "$P/$K/final-result" ] && [ -f "$P/$K/verdict.json" ] && _ok || _fail "records and the final verdict.json are kept"
  rm -f "$P/.koji.yaml" "$TMP/run/kept-dir"; rm -rf "$P/.koji"
  _run "$TMP/s4.sh" TEST_VERDICT="$TMP/verdict.json" PLAN_FILE="$P/my-plan.md"
  assert_exit 0 "$RC" "a non-koji project: the block never fails"
  assert_file_contains "Kept run records: none" "$TMP/out"
  [ ! -e "$TMP/run/kept-dir" ] && _ok || _fail "no kept-dir"
}

test_external_text_moves_with_a_fix_and_cannot_change_before_pass() {
  _repo; _cut "$C2" 1 "$TMP/2c.sh"; _cut "$D2" 1 "$TMP/2d.sh"
  local r="$TMP/run" file="$(cd "$TMP" && pwd -P)/outside text"
  printf '%s\n' "$file" > "$r/gate-g1-extra-paths"
  printf 'before\n' > "$file"
  ( cd "$P" && "$KOJI/bin/koji-extra-paths" start "$r/gate-g1" ) || { _fail 'missing external baseline'; return; }
  printf 'first\n' > "$file"
  _run "$TMP/2c.sh" "GATE_CHECK_CMD=true private-label" "GATE_REVIEW_COMMAND=smoke-test"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "smoke-test" "$r/prompt-g1-attempt-0.txt"
  assert_file_not_contains "private-label" "$r/prompt-g1-attempt-0.txt"
  assert_file_contains "+first" "$r/prompt-g1-attempt-0.txt"
  printf '[%s]' "$(_f high 1 bug)" > "$r/findings-g1-attempt-0.json"; _merged g1
  _run "$TMP/2d.sh"
  assert_file_contains "attempting fix" "$TMP/out"
  printf 'fixed\n' > "$file"
  _run "$TMP/2c.sh" GATE_CHECK_CMD=true
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "-first" "$r/diff-g1-attempt-1.patch"
  assert_file_not_contains "-before" "$r/diff-g1-attempt-1.patch"
  assert_file_contains "+fixed" "$r/diff-g1-attempt-1.patch"
  printf '[]\n' > "$r/findings-g1-attempt-1.json"; _merged g1 1
  printf 'concurrent\n' > "$file"
  _run "$TMP/2d.sh"
  assert_file_contains "extra files changed" "$TMP/out"
  assert_file_not_contains "PASS (" "$TMP/out"
  [ ! -e "$r/gate-g1-snapshot.txt" ] && _ok || _fail 'advanced despite a changed file'
}

test_granted_consult_retry_uses_the_normal_fix_handoff() {
  _repo; _cut "$D2" 1 "$TMP/2d.sh"; _cut "$D2" 2 "$TMP/after.sh"
  local r="$TMP/run" g="$TMP/run/gate-g1-attempt-0"
  touch "$r/gate-g1.blocking"
  echo codex > "$g-backend.txt"
  echo '{"example":"old text"}' > "$g.extra"
  _after g1
  assert_file_contains 'once, then decide again before you edit' "$TMP/out"
  "$KL" grant "$r" gate-g1 >/dev/null; _merged g1
  _run "$TMP/2d.sh"
  assert_file_contains 'attempting fix' "$TMP/out"
  assert_eq "$(cat "$g.extra")" "$(cat "$r/gate-g1-attempt-1.extra-base")" 'same reviewed external base'
  assert_file_contains 'still wrong' "$r/gate-g1-attempt-1.prior.json"
}

test_replacement_final_verdict_restarts_the_fix_round() {
  _final_fixture
  local r="$TMP/run"
  _run "$TMP/3c-1.sh"
  _reviewed 1
  echo '[]' > "$r/findings-final-fixes-1-attempt-0.json"
  _run "$TMP/3c-2.sh"
  "$KL" next "$r" final >/dev/null
  _run "$TMP/3c-1.sh"
  assert_eq 2 "$("$KL" get "$r" final round)" "same review retains progress"
  mkdir -p "$r/next-review"
  "$KOJI/bin/koji-py" -c 'import json,sys; print(json.dumps(dict(json.load(open(sys.argv[1])), verdict_version="v3")))' "$r/verdict.json" > "$r/next-review/verdict.json"
  "$KOJI/bin/koji-run-record" final-scope "$r" "$r/next-review/verdict.json"
  assert_eq 2 "$("$KL" get "$r" final round)" "same verdict in new temporary directory retains progress"
  mkdir -p "$r/verdict-history"
  echo 'before consult' > "$r/verdict-history/findings-final-fixes-1-attempt-0.pre-consult.json"
  echo 'ordinary' > "$r/gate-final-fixes-123456-extra-paths"
  echo 'PASS OLD' > "$r/final-result"
  printf '{"verdict":"REJECT","high_consensus":[{"severity":"high","file":"new","line":5,"category":"bug","description":"new blocker"}]}\n' > "$r/verdict.json"
  _run "$TMP/3c-1.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq 1 "$("$KL" get "$r" final round)" "replacement review begins at 1"
  assert_file_contains "new blocker" "$r/gate-final-fixes-1-attempt-0.prior.json"
  [ ! -e "$r/findings-final-fixes-1-attempt-0.json" ] && [ ! -e "$r/final-result" ] && _ok || _fail "reused old verdict"
  find "$r/verdict-history" -name final-result -exec cat {} \; > "$TMP/history"
  assert_file_contains 'PASS OLD' "$TMP/history" 'preserve earlier outcomes'
  assert_file_contains ordinary "$r/gate-final-fixes-123456-extra-paths"
  local saved
  saved=$(find "$r/verdict-history" -name final-scope.json | head -1)
  assert_file_contains h1 "$saved" 'retain original HIGHs even if the child is gone'
  assert_file_contains 'before consult' "$(dirname "$saved")/verdict-history/findings-final-fixes-1-attempt-0.pre-consult.json"
}

test_an_unnamed_check_is_named_after_its_command() {
  _repo; _cut "$C2" 1 "$TMP/2c.sh"; printf 'line two\n' >> "$P/a.txt"
  _run "$TMP/2c.sh" "GATE_CHECK_CMD=exit 3"
  assert_file_contains "receipt g1 attempt 0 [exit 3]: failed" "$TMP/out"
  _run "$TMP/2c.sh" GATE_CHECK_CMD=true
  assert_file_contains "exit 3: failed" "$TMP/out" "another command that passes does not stand in for it"
  rm "$TMP/run/gate-g1-receipts.json"
  _run "$TMP/2c.sh" GATE_CHECK_CMD=true; assert_file_not_contains '"listed": true' "$TMP/run/gate-g1-receipts.json"
  rm "$TMP/run/gate-g1-receipts.json"
  _run "$TMP/2c.sh" "GATE_CHECK_CMD=echo smoke
false"
  assert_eq "echo smoke ⏎ false" "$(cat "$TMP/run/gate-g1-attempt-0.checks")" "one name, one line"
  _run "$TMP/2c.sh" "GATE_CHECK_CMD=echo smoke false"
  assert_file_contains "echo smoke ⏎ false: failed" "$TMP/out" "two lines are not the same command on one line"
}

test_gate_checks_of_the_config_get_one_receipt_each() {
  _repo; _cut "$C2" 1 "$TMP/2c.sh"; _cut "### 2d. Decide PASS / FIX / DEFER" 1 "$TMP/2d.sh"
  echo .koji.yaml > "$P/.git/info/exclude"
  printf 'gate_checks:\n  - "*.txt => false || exit 4"\n  - "*.txt => cat; cat <&3; echo ran >> ../ran"\n  - "*.txt => echo last >> ../ran"\n  - "*.md => none"\n' > "$P/.koji.yaml"
  printf 'line two\n' >> "$P/a.txt"
  _run "$TMP/2c.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "ran last" "$(tr '\n' ' ' < "$TMP/ran" | sed 's/ $//')" "a failed check does not stop the next one, and none reads the list as its input"
  assert_file_contains "receipt g1 attempt 0 [false || exit 4]: failed (exit 4)" "$TMP/out"
  assert_eq 3 "$(grep -c '"listed": true' "$TMP/run/gate-g1-receipts.json")" "each is marked as a check of the list"
  assert_file_contains "receipt g1 attempt 0 [cat; cat <&3; echo ran >> ../ran]: passed" "$TMP/out"
  printf 'codex\n' > "$TMP/run/gate-g1-attempt-0-backend.txt"; printf '[]' > "$TMP/run/findings-g1-attempt-0.json"; _merged g1
  _run "$TMP/2d.sh"
  assert_file_contains "receipt check failed" "$TMP/out" "a later pass does not hide the earlier failure"
  # The fix changes documentation only, but the segment still holds a.txt.
  cp "$TMP/run/gate-g1-attempt-0.tree" "$TMP/run/gate-g1-attempt-1.base"; echo '[]' > "$TMP/run/gate-g1-attempt-1.prior.json"; echo doc > "$P/b.md"
  _run "$TMP/2c.sh"
  assert_file_contains "receipt g1 attempt 1 [false || exit 4]: failed" "$TMP/out" "$(cat "$TMP/out")"
  echo 'gate_checks: nonsense' > "$P/.koji.yaml"
  _run "$TMP/2c.sh"; assert_exit 1 "$RC" "a list koji cannot read starts no review"
}

# A formatter among the checks: the reviewers must read the tree that the checks saw.
_checks() { { echo gate_checks:; printf '  - "*.txt => %s"\n' "$@"; } > "$P/.koji.yaml"; }
_no_gate_review() {   # _no_gate_review <label> — no receipt, no prompt, no legs
  [ ! -e "$TMP/run/gate-g1-receipts.json" ] && [ ! -e "$TMP/run/prompt-g1-attempt-0.txt" ] && [ ! -e "$TMP/run/gate-g1-attempt-0-backend.txt" ]
  assert_exit 0 $? "$1: $(cat "$TMP/out")"
}
test_a_gate_check_that_changes_files_stops_before_the_review() {
  local c f=a.txt; _cut "$C2" 1 "$TMP/2c.sh"
  for c in "grep -q tidy a.txt || echo tidy >> a.txt" "echo tidy > tidy.txt"; do
    _repo; echo .koji.yaml > "$P/.git/info/exclude"; printf 'line two\n' >> "$P/a.txt"; _checks "$c" "test -e a.txt"
    _run "$TMP/2c.sh"; assert_exit 1 "$RC" "$c"; _no_gate_review "$c"
    assert_file_contains "the check '$c' changed files" "$TMP/out"; assert_file_contains "run this block again" "$TMP/out"
    assert_file_contains "  $f" "$TMP/out" "it names the file"; f=tidy.txt
    _run "$TMP/2c.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_eq 2 "$(grep -c '"status": "passed"' "$TMP/run/gate-g1-receipts.json")" "both passed on the new tree"
    assert_file_contains "+tidy" "$TMP/run/diff-g1-attempt-0.patch" "the reviewers read what the check wrote"
  done
}

test_a_gate_check_that_changes_files_on_every_run_defers_the_gate() {
  _cut "$C2" 1 "$TMP/2c.sh"
  _repo; echo .koji.yaml > "$P/.git/info/exclude"; _checks "echo more >> a.txt"; echo x >> "$P/a.txt"
  _run "$TMP/2c.sh"; assert_exit 1 "$RC"
  _run "$TMP/2c.sh"; assert_exit 0 "$RC"; _no_gate_review "twice"
  assert_file_contains "NO review is dispatched: run \"$KOJI/bin/koji-gate\" defer \"$TMP/run\" 'reviewed tree not recorded'" "$TMP/out"; [ ! -e "$TMP/run/gate-g1-attempt-0.tree" ]; assert_exit 0 $? "2d cannot pass it"
  : > "$TMP/run/gate-g1.blocking"; : > "$TMP/run/unattended"; _run "$TMP/2c.sh"
  assert_eq "BLOCKED (gate g1: reviewed tree not recorded)" "$(cat "$TMP/run/final-result")" "a blocking gate, with nobody to ask"
  # Two checks that undo each other never settle either.
  _repo; echo .koji.yaml > "$P/.git/info/exclude"; _checks "echo a > a.txt" "echo b > a.txt"; echo a > "$P/a.txt"
  _run "$TMP/2c.sh"; assert_exit 1 "$RC"; _run "$TMP/2c.sh"; assert_exit 1 "$RC"; _run "$TMP/2c.sh"; assert_exit 0 "$RC"; assert_file_contains "NO review is dispatched" "$TMP/out"
}

test_a_check_that_changes_files_stops_the_final_review() {
  _final_fixture; _cut '### Step 3b — Final' 1 "$TMP/3b.sh"; echo .koji.yaml > "$P/.git/info/exclude"; echo new >> "$P/a.txt"
  _final() { _run "$TMP/3b.sh" START_SHA="$START" NO_FINAL_REVIEW=; }
  _checks "echo tidy > tidy.txt"; _final
  assert_exit 1 "$RC"; assert_file_contains "the check 'echo tidy > tidy.txt' changed files" "$TMP/out"; assert_file_not_contains "the skill duet-review" "$TMP/out"
  [ ! -e "$TMP/run/gate-final-fixes-0-receipts.json" ] && [ ! -e "$TMP/run/final-diff.numstat" ]; assert_exit 0 $? "nothing is recorded for a review that did not start"
  echo "9 9" > "$TMP/run/final-diff.numstat"   # 3a counted before the check wrote its file
  _final; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_file_contains "the skill duet-review" "$TMP/out"
  assert_file_contains "+tidy" "$TMP/run/final-diff.patch" "a file no one staged"; assert_eq "2 0" "$(cat "$TMP/run/final-diff.numstat")" "the counts are of the tree under review"
  _checks "echo more >> a.txt"; _final; assert_exit 1 "$RC"; _final; assert_exit 1 "$RC"; assert_file_contains "on every run" "$TMP/out"
  [ ! -e "$TMP/run/final-result" ]; assert_exit 0 $? "attended: the owner decides"
  : > "$TMP/run/unattended"; _final; assert_exit 1 "$RC"
  assert_eq "BLOCKED (final review: a check changes files on every run)" "$(cat "$TMP/run/final-result")"; rm "$TMP/run/unattended" "$TMP/run/final-result"
}

test_a_check_that_changes_a_selected_external_file_stops_too() {
  _final_fixture; _cut "$C2" 1 "$TMP/2c.sh"; _cut '### Step 3b — Final' 1 "$TMP/3b.sh"; echo .koji.yaml > "$P/.git/info/exclude"
  local file="$(cd "$TMP" && pwd -P)/outside"; echo before > "$file"; printf '%s\n' "$file" > "$TMP/run/gate-g1-extra-paths"
  ( cd "$P" && "$KOJI/bin/koji-extra-paths" start "$TMP/run/gate-g1" ) || { _fail baseline; return; }
  echo x >> "$P/a.txt"; echo edit > "$file"; _checks "echo more >> '$file'"
  _run "$TMP/2c.sh"; assert_exit 1 "$RC"; _no_gate_review "external"; assert_file_contains "changed files" "$TMP/out"; assert_file_contains "outside the checkout" "$TMP/out"
  _run "$TMP/2c.sh"; assert_exit 0 "$RC"; _no_gate_review "external, twice"; assert_file_contains "NO review is dispatched" "$TMP/out"
  _checks "grep -q tidy '$file' || echo tidy >> '$file'"
  _run "$TMP/3b.sh" START_SHA="$START" NO_FINAL_REVIEW=; assert_exit 1 "$RC"; assert_file_not_contains "the skill duet-review" "$TMP/out"
  _run "$TMP/3b.sh" START_SHA="$START" NO_FINAL_REVIEW=; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_file_contains "+tidy" "$TMP/run/final-diff.patch"
}

test_manual_receipt_follows_the_freeze_and_rejects_concurrent_changes() {
  _repo; _cut "$C2" 1 "$TMP/2c.sh"
  local r="$TMP/run" file="$(cd "$TMP" && pwd -P)/manual file"
  echo "$file" > "$r/gate-g1-extra-paths"
  echo before > "$file"
  (cd "$P" && "$KOJI/bin/koji-extra-paths" start "$r/gate-g1")
  echo reviewed > "$file"
  _run "$TMP/2c.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains 'Never credit results from before the freeze' "$SKILL"
  echo concurrent > "$file"
  (cd "$P" && "$KOJI/bin/koji-run-record" receipt "$r" g1 --attempt 0 \
    --tree "$r/gate-g1-attempt-0.tree" --cmd manual --exit 0) 2>/dev/null
  assert_exit 1 $? "a manual check cannot go on a different snapshot"
  [ ! -e "$r/gate-g1-receipts.json" ] && _ok || _fail 'recorded a stale check'
}

test_consults_retain_decisions_before_slots_are_cleared() {
  _repo; _cut "$D2" 2 "$TMP/after.sh"
  local g="$TMP/run/gate-final-fixes-1-attempt-0"
  echo '[{"fingerprint":"a.txt:1:bug","verdict":"WITHDRAW","guidance":"first opinion"}]' > "$g-consult-claude.json"
  _after final-fixes-1
  rm "$g-consult-claude.json"
  echo 'TIMEOUT' > "$g-consult-agy.failed"
  _after final-fixes-1
  cat "$TMP/run/verdict-history/"*.json > "$TMP/history"
  assert_file_contains 'first opinion' "$TMP/history"
  assert_file_contains 'TIMEOUT' "$TMP/history"
}

test_only_the_review_of_this_run_and_tree_counts() {
  _repo; _gate_step "$TMP/bind.sh" bind; _gate_step "$TMP/ok.sh" verify; echo change >> "$P/a.txt"
  local r="$TMP/run" v="$TMP/rev"; rm -rf "$v"; mkdir "$v"
  _run "$TMP/bind.sh" TEST_VERDICT="$v/verdict.json"; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_file_contains "parent run: $r" "$TMP/out"
  [ ! -e "$r/review-dir" ]; assert_exit 0 $? "a review of an earlier tree does not count"
  _run "$TMP/ok.sh" TEST_VERDICT=; assert_exit 1 "$RC"; assert_file_contains "no review started on this run" "$TMP/out"
  echo '{"cross_review_required":false,"cross_review_done":false,"exit_code":2}' > "$v/verdict.json"
  _run "$TMP/ok.sh" TEST_VERDICT="$v/verdict.json"; assert_exit 1 "$RC" "a standalone review"; assert_file_contains "did not read the tree" "$TMP/out"
  echo "$TMP/other" > "$v/embedded"; cp "$r/final.tree" "$v/review.tree"
  _run "$TMP/ok.sh" TEST_VERDICT="$v/verdict.json"; assert_exit 1 "$RC" "the review of another run"
  echo "$r" > "$v/embedded"; _run "$TMP/ok.sh" TEST_VERDICT="$v/verdict.json"; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  echo "tree HEAD" > "$v/review.tree"; _run "$TMP/ok.sh" TEST_VERDICT="$v/verdict.json"; assert_exit 1 "$RC" "another tree"
}

test_restarting_final_review_rejects_a_delayed_external_verdict() {
  _repo
  _cut '### Step 3b — Final' 1 "$TMP/refreeze.sh"
  _cut '### Step 3b-gate' 1 "$TMP/accept.sh"
  _cut "If a final fix changes a selected external file" 1 "$TMP/recheck.sh"
  local r="$TMP/run" review="$TMP/delayed" first="$TMP/A" last="$TMP/B" block file
  mkdir "$review"
  echo 'Git edit' >> "$P/a.txt"
  printf '%s\n' "$first" "$last" > "$r/gate-g1-extra-paths"
  (cd "$P" && "$KOJI/bin/koji-extra-paths" start "$r/gate-g1")
  echo first > "$first"; echo last > "$last"
  _run "$TMP/refreeze.sh" START_SHA="$START" NO_FINAL_REVIEW=
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  cp "$r/external.final" "$review/external.final"
  cp "$r/final-diff.patch" "$review/diff.patch"
  echo '{"cross_review_required":true,"cross_review_done":true,"exit_code":0}' > "$review/verdict.json"
  echo "$r" > "$review/embedded"; cp "$r/final.tree" "$review/review.tree"   # as koji-review start --parent leaves them
  _run "$TMP/accept.sh" TEST_VERDICT="$review/verdict.json" NO_FINAL_REVIEW=
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  # Reverting A leaves B as a suffix of the old patch. Reverting B leaves
  # an empty external patch. Neither is the input the old verdict reviewed.
  for file in "$first" "$last"; do
    rm "$file"
    _run "$TMP/refreeze.sh" START_SHA="$START" NO_FINAL_REVIEW=
    assert_exit 0 "$RC" "$(cat "$TMP/out")"
    for block in accept recheck; do
      _run "$TMP/$block.sh" TEST_VERDICT="$review/verdict.json" NO_FINAL_REVIEW=
      assert_exit 1 "$RC" "$block rejected outdated review after reverting $file"
      assert_file_contains 'BLOCKED' "$TMP/out"
    done
  done
  cp "$r/external.final" "$review/external.final"
  cp "$r/final-diff.patch" "$review/diff.patch"
  _run "$TMP/accept.sh" TEST_VERDICT="$review/verdict.json" NO_FINAL_REVIEW=
  assert_exit 0 "$RC" "current review with no net external changes"
  rm "$r/external.final"
  _run "$TMP/recheck.sh" TEST_VERDICT="$review/verdict.json" NO_FINAL_REVIEW=
  assert_exit 1 "$RC" "losing the parent snapshot cannot skip the final check"
}

FILE="$TMP/outside.txt"
_final_outside() {   # Step 3b has read $FILE, outside the project; then the fix round 1 begins
  _repo; _cut "$C2" 1 "$TMP/2c.sh"; _cut "$D2" 1 "$TMP/2d.sh"; _cut '### Step 3b — Final' 1 "$TMP/3b.sh"
  local r="$TMP/run"; echo .koji.yaml > "$P/.git/info/exclude"
  printf '%s\n' "$FILE" > "$r/gate-g1-extra-paths"; echo before > "$FILE"
  ( cd "$P" && "$KOJI/bin/koji-extra-paths" start "$r/gate-g1" ); echo reviewed > "$FILE"; echo work >> "$P/a.txt"
  _run "$TMP/3b.sh" START_SHA="$START" NO_FINAL_REVIEW=; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  cp "$r/final.tree" "$r/gate-final-fixes-1-attempt-0.base"; echo '[]' > "$r/gate-final-fixes-1-attempt-0.prior.json"
  echo "Final fixes." > "$r/gate-final-fixes-1-phase.md"; "$KL" start "$r" gate-final-fixes-1 gate 0; echo fixed >> "$P/a.txt"
}
_fx() { _run "$TMP/$1.sh" gate_id=final-fixes-1 "gate_name=final fixes 1"; }
_no_leg() { [ ! -e "$TMP/run/gate-final-fixes-1-attempt-0-backend.txt" ]; assert_exit 0 $? "$1: no review is paid for"; }

test_a_final_fix_round_stops_before_the_review_when_a_file_outside_the_project_changed() {
  local r="$TMP/run" bad
  _final_outside; echo "a fix" > "$FILE"
  _fx 2c; assert_exit 1 "$RC" "a fix changed it"; assert_file_contains "is not as the final review read it" "$TMP/out"; _no_leg "a fix"
  [ ! -e "$r/final-result" ] && [ ! -e "$r/keep" ]; assert_exit 0 $? "the lead can still undo it"
  echo reviewed > "$FILE"; _fx 2c; assert_exit 0 "$RC" "after the undo: $(cat "$TMP/out")"; [ -s "$r/prompt-final-fixes-1-attempt-0.txt" ]; assert_exit 0 $?
  # The review runs now. A change under it stops 2d, whatever the reviewers say.
  echo '[]' > "$r/findings-final-fixes-1-attempt-0.json"; _merged final-fixes-1; echo "a reviewer" > "$FILE"
  _fx 2d; assert_exit 1 "$RC"; assert_file_contains "is not as the final review read it" "$TMP/out"; assert_file_not_contains "PASS" "$TMP/out"
  echo reviewed > "$FILE"; _fx 2d; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_file_contains "PASS" "$TMP/out"
  # After it (a consult, the owner's time to decide): no arbiter is paid for, and no result is recorded.
  "$KL" start "$r" final final; echo late > "$FILE"
  ( cd "$TMP" && "$KOJI/bin/koji-arbiter" run 1 "$P" ) > "$TMP/out" 2>&1; assert_exit 1 $? "not 79, a call that koji refused: $(cat "$TMP/out")"; assert_file_contains "is not as the final review read it" "$TMP/out"
  for bad in as-is before-apply; do ( cd "$P" && "$FB" "$r" "$bad" ) > "$TMP/out"; assert_exit 1 $? "$bad"; assert_file_contains "is not as the final review read it" "$TMP/out"; done
  # The owner's rulings are applied, and one changed the file. An undo and Record again would call it applied.
  ( cd "$P" && "$FB" "$r" apply ) > "$TMP/out"; assert_exit 1 $?; assert_file_contains "ask the owner again" "$TMP/out"; assert_file_not_contains "run this block again" "$TMP/out"
  echo reviewed > "$FILE"; ( cd "$P" && "$FB" "$r" as-is ) > "$TMP/out"; assert_exit 0 $? "$(cat "$TMP/out")"
}

test_a_check_of_a_final_fix_round_that_changes_a_file_outside_the_project_is_named() {   # alone, or with a file in Git
  local bad
  for bad in "echo check > $FILE" "echo check > $FILE; echo check >> a.txt"; do
    _final_outside; printf 'gate_checks:\n  - "* => %s"\n' "$bad" > "$P/.koji.yaml"
    _fx 2c; assert_exit 1 "$RC" "$bad"; assert_file_contains "the check '$bad' changed a selected file" "$TMP/out"; assert_file_contains "Correct the check" "$TMP/out" "an undo alone repeats this forever"; _no_leg "$bad"
    _fx 2c; assert_exit 1 "$RC" "$bad, kept"; assert_file_contains "is not as the final review read it" "$TMP/out"; _no_leg "$bad, kept"
    echo reviewed > "$FILE"; rm "$P/.koji.yaml"; _fx 2c; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  done
}

test_a_final_fix_round_without_a_sound_record_of_the_files_outside_stops_too() {
  local r="$TMP/run"
  _final_outside; mv "$r/external.final" "$r/moved"; _fx 2c; assert_exit 1 "$RC" "no record"; _no_leg "no record"
  assert_file_contains "cannot be compared" "$TMP/out"; assert_file_not_contains "Undo the change" "$TMP/out" "no change to undo"
  "$KL" start "$r" final final; ( cd "$P" && "$FB" "$r" apply ) > "$TMP/out"; assert_exit 1 $?; assert_file_contains "ask the owner again" "$TMP/out" "after the rulings, for each reason"
  ln -s "$r/moved" "$r/external.final"; _fx 2c; assert_exit 1 "$RC" "a link"; _no_leg "a link"
  # Unattended: the run ends here, and its records stay.
  _final_outside; : > "$r/unattended"; : > "$r/promise-audit.ran"; echo "a fix" > "$FILE"; _fx 2c; assert_exit 1 "$RC"; _no_leg unattended
  assert_file_not_contains "Undo the change" "$TMP/out" "one instruction, not two"; assert_eq stale "$(cat "$r/promise-audit.status")" "Record, which writes this, is skipped"
  assert_file_contains "BLOCKED (final fixes 1: a selected file outside the project changed)" "$r/final-result"; assert_file_contains "Finish via Steps 4 & 6" "$TMP/out"
  [ -s "$r/keep" ]; assert_exit 0 $? "the folder with the only copy stays"
  echo "BLOCKED (gate one: 1 unresolved HIGH)" > "$r/final-result"; _fx 2c; assert_exit 1 "$RC"; assert_eq "BLOCKED (gate one: 1 unresolved HIGH)" "$(cat "$r/final-result")" "the first reason stays"
  # Another gate has its own list, and a run with files in Git only has nothing to compare.
  _final_outside; echo "the next segment" > "$FILE"; echo "Gate 2." > "$r/gate-g2-phase.md"; _run "$TMP/2c.sh" gate_id=g2 gate_name=g2; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  _repo; echo fixed >> "$P/a.txt"; echo "Final fixes." > "$r/gate-final-fixes-1-phase.md"; _fx 2c; assert_exit 0 "$RC" "Git only: $(cat "$TMP/out")"
}

test_blocked_final_review_names_and_holds_its_private_run() {
  _final_fixture
  _cut "If a final fix changes a selected external file" 1 "$TMP/verify-final.sh"
  echo '{}' > "$TMP/run/external.final"
  echo '["gate-g1"]' > "$TMP/run/external-gates.json"
  _run "$TMP/verify-final.sh"
  assert_exit 1 "$RC" "incomplete external review"
  assert_file_contains 'BLOCKED' "$TMP/run/final-result"
  assert_file_contains "$TMP/run" "$TMP/out" 'show the recovery path'
  [ -f "$TMP/run/keep" ] && _ok || _fail 'missing recovery marker'
  echo "owner choice" > "$TMP/run/keep"
  _run "$TMP/verify-final.sh"
  assert_file_contains 'owner choice' "$TMP/run/keep"
}

test_gate_names_are_safe_for_positional_arguments() {
  _repo
  local name id
  printf '# Plan\n' > "$P/plan.md"; _gate_step "$TMP/segment.sh" segment '"$gate_name"'
  for name in '[API]' '資料庫' 'final fixes'; do
    _run "$TMP/segment.sh" gate_id= gate_name="$name" PLAN_FILE=plan.md; assert_exit 0 "$RC" "$(cat "$TMP/out")"; id=$(cat "$TMP/run/gate")
    case "$id" in ''|-*|final-fixes-*) _fail "reserved or unsafe id $id" ;; *) _ok ;; esac
  done
}
