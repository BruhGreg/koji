#!/usr/bin/env bash
# tests/cases/reopen.sh — a /duet-impl run that has ended goes on: koji-run-record reopen,
# koji-scratch reopen, and the two steps that call them (segment and bind).
export KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/t" KOJI_LEAD_FAMILY=claude
mkdir -p "$TMP/t"
RR="$KOJI/bin/koji-run-record"; KG="$KOJI/bin/koji-gate"; KF="$KOJI/bin/koji-final"; KS="$KOJI/bin/koji-scratch"

_ended() {   # _ended <name> [result] — a run whose final review ended with one fix round; its records are kept
  P="$TMP/p-$1"; rm -rf "$P"; mkdir -p "$P"; cd "$P" || return
  git init -q && git config user.name t && git config user.email t@example.invalid && echo one > a.txt && echo '# Plan' > plan.md
  git add . && git -c commit.gpgsign=false commit -qm start
  R="$TMP/t/duet-impl-$1"; V="$TMP/t/duet-review-$1"; rm -rf "$R" "$V"; mkdir -p "$R" "$V"
  "$KS" snap "$R" > /dev/null; "$KS" snap "$V" > /dev/null
  echo 'claude|high|high|inherit|both|auto' > "$R/duet-setup"; printf 'root=%s\nbase=%s\nplan=%s\n' "$P" "$(git rev-parse HEAD)" "$P/plan.md" > "$R/scope"
  "$RR" start "$R" --skill duet-impl --plan "$P/plan.md" --base "$(git rev-parse HEAD)" --setup "$R/duet-setup" > /dev/null
  echo 1 > "$R/retries"; echo two >> a.txt
  "$KOJI/bin/koji-loop" start "$R" final final > /dev/null; printf '{"scope":{}}' > "$R/final-scope.json"
  echo core-1 > "$R/gates"; echo final-fixes-1 > "$R/gate"; echo x > "$R/gate-final-fixes-1.segment"; echo '[]' > "$R/final-open-1.json"
  echo "${2:-PASS (as-is)}" > "$R/final-result"; echo fixes > "$R/final-fixes.md"; echo "1 0" > "$R/final-diff.numstat"
  echo "$V" > "$R/review-dir"; echo "$V" > "$R/review-dirs"; : > "$R/promise-audit.ran"; echo fresh > "$R/promise-audit.status"; echo '[]' > "$R/promise-audit.json"
  "$RR" finish "$R" > /dev/null; : > "$R/kept-dir"; : > "$R/koji-done"; : > "$V/koji-done"
}
_do() { RC=0; OUT=$("$@" 2>&1) || RC=$?; }
_get() { "$KOJI/bin/koji-py" -c 'import json,sys; r=json.load(open(sys.argv[1],encoding="utf-8")); print(eval(sys.argv[2]))' "$R/run-record.json" "$1"; }

test_a_finished_run_goes_on_with_a_new_segment() {
  local h ts; _ended ok; ts=$(awk -F'\t' -v p="$(cd "$R" && pwd -P)" '$4 == p { print $1 }' "$TMP/state/scratch"/*.tsv); sleep 1.1
  _do "$KG" segment "$R" "one more"; assert_exit 0 "$RC" "$OUT"; assert_contains "The run is open again" "$OUT"; assert_contains "Gate 'one more'" "$OUT"
  "$KOJI/bin/koji-keepawake" stop "$R/keepawake" > /dev/null 2>&1 || :
  for f in koji-done kept-dir final-result final-fixes.md final-diff.numstat review-dir final-scope.json loop/final gate-final-fixes-1.segment; do [ ! -e "$R/$f" ]; assert_exit 0 $? "$f is no more the run's"; done
  [ ! -e "$V/koji-done" ] && [ -s "$R/review-dirs" ]; assert_exit 0 $? "its review folder is open too, and still known"
  h=$(ls -d "$R/verdict-history/replaced-"*); assert_eq "PASS (as-is)" "$(cat "$h/final-result")" "nothing is lost"; [ -e "$h/final-fixes.md" ] && [ -d "$h/loop/final" ]; assert_exit 0 $?
  assert_eq "[None, 1, 'PASS (as-is)']" "$(_get '[r.get("finished_at"), len(r["earlier_ends"]), r["earlier_ends"][0]["final_result"]]')"
  assert_eq stale "$(cat "$R/promise-audit.status")"
  [ "$(awk -F'\t' -v p="$(cd "$R" && pwd -P)" '$4 == p { print $1 }' "$TMP/state/scratch"/*.tsv)" -gt "$ts" ]; assert_exit 0 $? "registered as of today"
  "$KS" clean > /dev/null; "$KS" finish "$R" "$V" > /dev/null; [ -d "$R" ] && [ -d "$V" ]; assert_exit 0 $? "no cleanup takes an open run"
  _do "$KG" segment "$R" "one more"; assert_exit 0 "$RC"; assert_not_contains "open again" "$OUT" "once"
  "$KOJI/bin/koji-keepawake" stop "$R/keepawake" > /dev/null 2>&1 || :
}

test_the_final_review_opens_it_too_but_not_a_run_without_one() {
  _ended bind; _do "$KF" bind "$R"; assert_exit 0 "$RC" "$OUT"; assert_contains "The run is open again" "$OUT"; [ -s "$R/final.tree" ]; assert_exit 0 $? "and freezes the tree for the new review"
  _ended none; : > "$R/no-final-review"; _do "$KF" bind "$R"; assert_contains "Skipping final /duet-review" "$OUT"; [ -e "$R/koji-done" ]; assert_exit 0 $? "nothing was opened"
}

test_outside_files_that_changed_only_need_the_review_again() {
  _ended ext "BLOCKED: external files changed after final review"; "$KOJI/bin/koji-py" -c 'import json,sys; p=sys.argv[1]; r=json.load(open(p)); [r.pop(k) for k in ("finished_at","final_result")]; json.dump(r, open(p,"w"))' "$R/run-record.json"
  _do "$KF" bind "$R"; assert_exit 1 "$RC" "it has ended (its records are kept)"; rm "$R/koji-done" "$R/kept-dir"
  _do "$KF" bind "$R"; assert_exit 0 "$RC" "$OUT"; [ ! -e "$R/final-result" ]; assert_exit 0 $? "Step 3b goes on"
}

test_what_cannot_go_on_stops_and_changes_nothing() {
  local how before
  for how in blocked recorded lead branch gone; do
    _ended "no-$how"
    case "$how" in
      blocked) echo 'BLOCKED (gate core: 1 unresolved HIGH)' > "$R/final-result" ;;
      recorded) rm "$R/final-result"; "$KOJI/bin/koji-py" -c 'import json,sys; p=sys.argv[1]; r=json.load(open(p)); r["final_result"]="BLOCKED (x)"; json.dump(r, open(p,"w"))' "$R/run-record.json" ;;
      branch) git checkout -q -b other ;; gone) rm -r "$V" ;;
    esac
    before=$(cd "$R" && find . -type f ! -name .run-record.lock -exec cksum {} + | sort)
    if [ "$how" = lead ]; then _do env -u KOJI_LEAD_FAMILY CODEX_THREAD_ID=t1 "$KG" segment "$R" more; else _do "$KG" segment "$R" more; fi
    assert_exit 1 "$RC" "$how: $OUT"
    case "$how" in blocked|recorded) assert_contains "ended as BLOCKED" "$OUT" ;; gone) assert_contains "is gone" "$OUT" ;; branch) assert_contains "branch changed" "$OUT" ;; lead) assert_contains "different or unknown lead" "$OUT" ;; esac
    assert_eq "$before" "$(cd "$R" && find . -type f ! -name .run-record.lock -exec cksum {} + | sort)" "$how"
  done
}

test_an_interrupted_reopen_goes_on() {
  _ended cut; rm "$R/koji-done" "$R/kept-dir" "$V/koji-done"; mkdir -p "$R/verdict-history/replaced-a"; mv "$R/final-result" "$R/verdict-history/replaced-a/"
  printf '{"scope":{},"rotating_through":1}' > "$R/final-scope.json"
  _do "$RR" reopen "$R"; assert_exit 0 "$RC" "$OUT"; [ ! -e "$R/loop/final" ] && [ ! -e "$R/final-open-1.json" ] && [ -e "$R/verdict-history/replaced-a/final-result" ]; assert_exit 0 $?
  assert_eq "[None, 1]" "$(_get '[r.get("finished_at"), len(r["earlier_ends"])]')"
  # The result itself was cut off while it was written: the run is not open, and reopen says how to go on.
  _ended half; rm "$R/koji-done" "$R/kept-dir" "$V/koji-done"; : > "$R/final-result"
  "$KOJI/bin/koji-py" -c 'import json,sys; p=sys.argv[1]; r=json.load(open(p)); r.pop("finished_at"); r.pop("final_result",None); json.dump(r,open(p,"w"))' "$R/run-record.json"
  _do "$RR" is-open "$R"; assert_exit 1 "$RC"; _do "$RR" reopen "$R"; assert_exit 0 "$RC" "$OUT"; _do "$RR" is-open "$R"; assert_exit 0 "$RC" "$OUT"
}

test_the_command_under_a_lock_keeps_it_when_its_parent_is_killed() {
  local pid i=0; mkdir -p "$TMP/lk"; rm -f "$TMP/lk"/*
  "$RR" locked "$TMP/lk" sh -c 'echo $PPID > "$1/parent.tmp"; mv "$1/parent.tmp" "$1/parent"; while [ ! -e "$1/go" ]; do sleep 0.1; done; echo first >> "$1/order"' sh "$TMP/lk" > /dev/null 2>&1 &
  while [ ! -e "$TMP/lk/parent" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
  kill -9 "$(cat "$TMP/lk/parent")"
  "$RR" locked "$TMP/lk" sh -c 'echo second >> "$1/order"' sh "$TMP/lk" & pid=$!
  sleep 1; [ ! -e "$TMP/lk/order" ]; assert_exit 0 $? "the second command waits for the first one"
  : > "$TMP/lk/go"; wait "$pid"; assert_eq "first second" "$(tr '\n' ' ' < "$TMP/lk/order" | sed 's/ $//')"
}

test_a_closed_gate_name_is_not_used_again() {
  local id; _ended closed; rm "$R/koji-done"; id="core-$(printf core | cksum | cut -d' ' -f1)"; echo sha > "$R/gate-$id-snapshot.txt"
  _do "$KG" segment "$R" core; assert_exit 1 "$RC"; assert_contains "the gate 'core' is closed" "$OUT"; [ -e "$R/final-result" ]; assert_exit 0 $? "and the run stays ended"
}

test_an_audit_that_gave_no_answer_does_not_show_the_earlier_one() {
  _ended audit; echo '[{"promise":"p","plan_location":"1","evidence_in_diff":"a.txt:1"}]' > "$R/promise-audit.json"; echo "Promise audit: 1" > "$R/promise-audit.line"
  _do "$KF" bind "$R"; _do "$KF" audit "$R"; assert_exit 0 "$RC" "$OUT"; [ ! -e "$R/promise-audit.json" ] && [ -s "$R/verdict-history/promise-audit-1.json" ]; assert_exit 0 $? "it is history"
  _do "$KF" audit-count "$R"; assert_contains INCOMPLETE "$OUT"; assert_file_not_contains "Promise audit: 1" "$R/promise-audit.line" "a timeout is no clean audit"
}

test_a_run_with_a_result_only_is_checked_too() {   # Step 3c wrote the result, and Step 4 never ran
  local how; for how in ok branch gone; do
    _ended "early-$how"; rm "$R/kept-dir" "$R/koji-done" "$V/koji-done"
    "$KOJI/bin/koji-py" -c 'import json,sys; p=sys.argv[1]; r=json.load(open(p)); r.pop("finished_at"); r.pop("final_result"); json.dump(r, open(p,"w"))' "$R/run-record.json"
    case $how in branch) git checkout -q -b other ;; gone) rm -r "$V" ;; esac
    _do "$RR" reopen "$R"
    if [ $how = ok ]; then assert_exit 0 "$RC" "$OUT"; [ ! -e "$R/final-result" ] && [ ! -e "$R/final-scope.json" ]; assert_exit 0 $?
    else assert_exit 1 "$RC" "$how"; [ -e "$R/final-result" ]; assert_exit 0 $? "$how: nothing changed"; fi
  done
}

test_a_reopen_that_stopped_while_it_moved_the_rounds_is_finished() {
  _ended half; rm "$R/kept-dir" "$R/koji-done" "$V/koji-done"; mkdir -p "$R/verdict-history/replaced-a"; mv "$R/final-result" "$R/verdict-history/replaced-a/"
  "$KOJI/bin/koji-py" -c 'import json,sys; p=sys.argv[1]; r=json.load(open(p)); r.pop("finished_at"); r.pop("final_result"); json.dump(r, open(p,"w"))' "$R/run-record.json"
  printf '{"scope":{},"rotating_through":1}' > "$R/final-scope.json"
  _do "$RR" reopen "$R"; assert_exit 0 "$RC" "$OUT"; [ ! -e "$R/loop/final" ] && [ ! -e "$R/final-scope.json" ] && [ ! -e "$R/review-dir" ]; assert_exit 0 $?
  _do "$RR" reopen "$R"; assert_eq "" "$OUT" "once"
}

test_an_audit_opens_the_run_first_and_stays_fresh() {
  _ended first; _do "$KF" audit "$R"; assert_exit 0 "$RC" "$OUT"; assert_contains "open again" "$OUT"
  [ ! -e "$R/koji-done" ] && [ ! -e "$V/koji-done" ]; assert_exit 0 $? "no cleanup takes it while the auditor reads"
  echo fresh > "$R/promise-audit.status"; _do "$KF" bind "$R"; assert_eq fresh "$(cat "$R/promise-audit.status")" "bind has nothing to open"
  _ended blocked "BLOCKED (gate core)"; _do "$KF" audit "$R"; assert_exit 1 "$RC"; [ -e "$R/promise-audit.json" ]; assert_exit 0 $? "a run that cannot go on keeps its audit"
}

test_a_registry_that_cannot_be_written_opens_nothing() {
  _ended ro; chmod 555 "$TMP/state/scratch"
  if [ -w "$TMP/state/scratch" ]; then chmod 755 "$TMP/state/scratch"; echo "  (skip: writable despite mode)"; return; fi
  _do "$RR" reopen "$R"; chmod 755 "$TMP/state/scratch"
  assert_exit 1 "$RC" "$OUT"; assert_contains "cannot write" "$OUT"; [ -e "$R/koji-done" ] && [ -e "$V/koji-done" ] && [ -e "$R/final-result" ]; assert_exit 0 $? "an old registration would let the next clean delete it"
}

test_marks_of_a_cleanup_never_stay_on_a_run_that_goes_on() {
  _ended marks; rm "$R/koji-done" "$V/koji-done"
  _do "$KF" cleanup-list "$R"; [ -e "$R/koji-done" ]; assert_exit 0 $? "a kept run is marked"
  # Another session reopens it while the marks are written: a pipe holds the second one back. The reopen waits.
  rm "$R/koji-done" "$V/koji-done" 2>/dev/null; mkfifo "$V/koji-done"
  ( "$KF" cleanup-list "$R" > /dev/null 2>&1 ) & sleep 1; ( "$RR" reopen "$R" > /dev/null 2>&1 ) & sleep 1
  [ -e "$R/koji-done" ]; assert_exit 0 $? "it waits for the marks"; "$(command -v cat)" "$V/koji-done" > /dev/null; wait
  [ ! -e "$R/koji-done" ] && [ ! -e "$V/koji-done" ]; assert_exit 0 $? "reopened between the marks"
}

test_a_folder_lock_lets_one_command_in() {
  local i; mkdir -p "$TMP/lk"; echo 0 > "$TMP/lk/n"
  for i in 1 2 3 4 5 6; do "$RR" locked "$TMP/lk" sh -c 'n=$(cat "$1"); sleep 0.1; echo $((n + 1)) > "$1"' sh "$TMP/lk/n" & done; wait
  assert_eq 6 "$(cat "$TMP/lk/n")"; _do "$RR" locked "$TMP/lk" sh -c 'exit 7'; assert_exit 7 "$RC" "its exit code"
}
