#!/usr/bin/env bash
# Real merge, decision, consult preparation and review barriers. Only fake providers.
export PATH="$(_clean_sys_path)"
RR="$KOJI/bin/koji-run-record"
B="$KOJI/bin"

_progress_setup() {
  P="$TMP/$1 worktree"; R="$TMP/$1 run"
  mkdir -p "$P" "$R"
  git -C "$P" init -q
  git -C "$P" config user.name Tester
  git -C "$P" config user.email t@example.invalid
  echo original > "$P/file"
  git -C "$P" add file
  git -C "$P" -c commit.gpgsign=false commit -qm initial
  BASE=$(git -C "$P" rev-parse HEAD)
  echo changed >> "$P/file"
  printf 'codex|high|high|inherit|one|auto\n' > "$R/duet-setup"
  if [ "$2" = duet-review ]; then git -C "$P" diff HEAD > "$R/diff.patch"; fi
  printf 'root=%s\nbase=%s\nhead=%s\n' "$P" "$BASE" "$BASE" > "$R/scope"
  ( cd "$P" && "$RR" start "$R" --skill "$2" --setup "$R/duet-setup" ) >/dev/null
}

_review_step() {   # _review_step <a text of the step> <label> <leg> — the step of koji-review, as a script
  local step
  case "$1" in
    'First-pass verdict:') step='synth "$RUN_DIR"' ;;
    'cross-calls.tmp') step='cross "$RUN_DIR"' ;;
    'Post-cross-review verdict:') step='final "$RUN_DIR"' ;;
    'BACKOFF $((WAITS+1))') step='check "$RUN_DIR" "$(echo "${CALLS:-}" | sed "s/.*cross-calls$/cross/; s/.*calls$//")"' ;;
    'A MISSING status file') step="collect \"\$RUN_DIR\" $3 $2" ;;
    'the review prompt could not be built'|'cross-review prompt missing (run 4a)') step="call \"\$RUN_DIR\" $3 $2" ;;
    *) _fail "no step for $1"; return 1 ;;
  esac
  printf '%s\n' "\"\$KOJI/bin/koji-review\" $step" > "$TMP/fragment.sh"
}
# _sent <leg> <single|cross> — a call that ended after its exit was recorded, and before it was published.
_sent() {
  local x="$R/$1" kind=findings; [ "$2" = single ] || { x="$x.cross"; kind=cross; }
  "$B/koji-leg" "$x" --expect "$kind" --root "$P" --leg "$1" --setup "$R/duet-setup" >/dev/null 2>&1; rm -f "$x.json.tmp"
}

_block() {
  if [ "$1" = duet-review ]; then _review_step "$2" "${3:-single}" "${5:-agy}" || return
  elif [ "$1" = duet-impl ]; then
    case "$2" in
      'The attempt number lives on disk') _gate_step "$TMP/fragment.sh" prepare ;;
      'the merged HIGHs failed the check') _gate_step "$TMP/fragment.sh" merge ;;
      'gate test/build receipt check failed') _gate_step "$TMP/fragment.sh" decide ;;
      'ask.setdefault(fam, []).append(f)') _gate_step "$TMP/fragment.sh" consult-ask ;;
      'Record a terminal lead consultation failure') _gate_step "$TMP/fragment.sh" reply '"$FAM" consult --failed "$CONSULT_FAILURE"' ;;
      *) _fail "no step for $2"; return ;;
    esac
  else "$B/koji-py" - "$KOJI/$1/SKILL.md" "$2" "$TMP/fragment.sh" "${3:-single}" "${5:-agy}" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
blocks = [b.split("\n```",1)[0] for b in text.split("```bash\n")[1:] if sys.argv[2] in b.split("\n```",1)[0]]
assert len(blocks) == 1, sys.argv[2]
block = blocks[0]
for key in ("<leg, or a cross leg's checker family>", "<outside | agy | codex | claude>", "<agy | codex | claude>"):
    block = block.replace(key, sys.argv[5])
block = block.replace("<single | N | cross>", sys.argv[4]).replace("<single | N>", sys.argv[4])
open(sys.argv[3],"w").write(block.replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
  fi
  local rc=0
  ( cd "$P" && RUN_DIR="$R" PROJECT_ROOT="$P" gate_id=core gate_name="Core API" attempt=0 \
    SEGMENT_START_SHA="$BASE" BASE="$BASE" HEAD_SHA="$BASE" "${4:-bash}" "$TMP/fragment.sh" ) > "$TMP/report" 2>&1 || rc=$?
  assert_exit 0 "$rc" "$(cat "$TMP/report")"
}

_rr() { ( cd "$P" && "$RR" "$@" ); }

_status() {
  local rc=0 out
  out=$(_rr "$1" "$R" 2>&1) || rc=$?
  assert_exit "$2" "$rc" "$out"
  shift 2
  for expected; do assert_contains "$expected" "$out"; done
}

test_interrupted_gate_handoff() {
  _progress_setup gate duet-impl
  local g="$R/gate-core-attempt-0" f="$R/findings-core-attempt-0"
  "$B/koji-loop" start "$R" gate-core gate 0
  ( cd "$P" && "$B/koji-tree-snapshot" capture "$g.tree" ) >/dev/null
  git -C "$P" diff HEAD > "$R/diff-core-attempt-0.patch"
  printf 'claude\n' > "$g-backend.txt"
  echo '[{"file":"file","line":2,"severity":"high","category":"bug","description":"broken"}]' > "$f-claude.json"
  _rr receipt "$R" core --attempt 0 --tree "$g.tree" --cmd tests --check unit --exit 1 >/dev/null
  _status resume 1 "no verified checkpoint"
  # A fresh attempt preserves the previous consultation's provider journal.
  echo '{}' > "$g-consult-agy.provider.dispatch.json"
  echo '{}' > "$g-consult-agy.provider.1.agy.meta.json"
  _block duet-impl 'the merged HIGHs failed the check'
  _status resume 0 'Core API (core), attempt 0' 'Step 2d' "$BASE"
  echo '[]' > "$g-consult-agy-b.json"
  _status resume 1 'consult handoff not verified'
  rm "$g-consult-agy-b.json"
  _status progress 0 'unit failed' 'Elapsed:' 'Active process: none verified' 'Recent tool activity:'
  _block duet-impl 'gate test/build receipt check failed'
  assert_file_contains 'retry budget exhausted' "$TMP/report"
  _status resume 0 'Consult round: prepare the asks'
  echo '[]' > "$g-consult-ask-codex.json"
  _status resume 1 'consult handoff not verified'
  rm "$g-consult-ask-codex.json"
  mv "$R/gate-core-receipts.json" "$TMP/checks"
  _status resume 1 'missing gate receipts'
  mv "$TMP/checks" "$R/gate-core-receipts.json"
  [ ! -f "$R/gate-core-snapshot.txt" ] && _ok || _fail 'resume cannot accept a gate'
  echo changed >> "$P/file"
  _status resume 1 'tree or HEAD changed'
  printf 'original\nchanged\n' > "$P/file"
  cp "$f.json" "$TMP/original"; echo '[]' > "$f.json"
  _status resume 1 'incomplete gate merge'
  cp "$TMP/original" "$f.json"
  echo 1 > "$R/loop/gate-core/round"
  _status resume 1 'gate advanced'
  echo 0 > "$R/loop/gate-core/round"
  local at; [ ! -e "$R/gate" ] || at=$(cat "$R/gate"); echo ui > "$R/gate"
  _status resume 1 'the run has moved to another gate'
  if [ -n "${at:-}" ]; then echo "$at" > "$R/gate"; else rm "$R/gate"; fi
  CODEX_THREAD_ID=switched _status resume 1 'different or unknown lead'
  _block duet-impl 'ask.setdefault(fam, []).append(f)'
  _status resume 0 'Consult round' 'core-attempt-0-consult-claude (check job)'
  CONSULT_FAILURE=TIMEOUT FAM=claude _block duet-impl 'Record a terminal lead consultation failure'
  _status resume 0 'After the consult' 'claude failed'
  _rr consult "$R" core 0
  assert_file_contains TIMEOUT "$R/verdict-history/findings-core-attempt-0.consult-1.json"
  assert_file_contains broken "$f.json.tmp" 'a timeout cannot withdraw a HIGH'
  rm "$g-consult-claude.failed"
  echo '[{"fingerprint":"file:2:bug","verdict":"WITHDRAW"}]' > "$g-consult-claude.json"
  _status resume 1 'unverified result'
  _rr collected "$R" "$g-consult-claude.json"
  _status resume 0 'After the consult' 'validated'
  echo '[]' > "$g-consult-ask-claude.json"
  _status resume 1 'consult asks changed'
}

_review_setup() {
  _progress_setup "$1" duet-review
  printf 'claude\nagy\n' > "$R/legs"
  printf 'claude single\nagy single\n' > "$R/calls"
  printf '900 2\n' > "$R/quota"
  ( cd "$P" && "$B/koji-tree-fingerprint" ) > "$R/calls.fp"
  [ "${2:-}" = before-checkpoint ] || _rr checkpoint "$R" calls
}

test_review_slots_and_progress() {
  _review_setup calls
  local rc=0 pid
  _status resume 0 'claude (check job)' 'agy (check job)'
  echo 'changed after launch' >> "$P/file"
  _status resume 1 'checkpoint inputs changed'
  printf 'original\nchanged\n' > "$P/file"
  echo 78 > "$R/agy.exit"
  _status resume 1 'fatal dispatch'
  mv "$R/agy.exit" "$R/agy.out.exit"; _status resume 1 'fatal dispatch'; rm "$R/agy.out.exit"   # a call of the lead by its CLI
  echo 0 > "$R/agy.exit"
  _status resume 0 'agy (collect)'
  echo '["invalid"]' > "$R/claude.json"
  _rr collected "$R" "$R/claude.json" 2>/dev/null || rc=$?
  assert_exit 1 "$rc" "malformed replies cannot be recorded"
  echo '[]' > "$R/claude.json"
  _rr collected "$R" "$R/claude.json"
  echo QUOTA > "$R/agy.failed"
  _rr collected "$R" "$R/agy.failed"
  _block duet-review 'BACKOFF $((WAITS+1))'
  _status resume 0 'claude validated' 'agy failed' 'quota timer' '(target)'
  echo 'sensitive prompt content' > "$R/agy.provider.1.agy.events"
  printf '{"walk_done":false,"dispatch_id":"%s-1-1"}' "$$" > "$R/agy.provider.dispatch.json"
  mkdir "$R/agy.provider.1.active"
  local out; out=$(_rr progress "$R")
  assert_contains 'Active process: none verified' "$out" 'stale pid'
  assert_contains 'agy.provider.1.agy.events' "$out"
  assert_not_contains 'sensitive prompt content' "$out"
  printf '#!/bin/bash\nfor n in {1..100}; do [ -f "$1.stop" ] && exit 0; sleep .1; done\n' > "$TMP/koji-outside-exec"
  bash "$TMP/koji-outside-exec" "$R/agy.provider" &
  pid=$!
  printf '{"walk_done":false,"dispatch_id":"%s-1-1"}' "$pid" > "$R/agy.provider.dispatch.json"
  if ps -ww -p "$pid" -o command= 2>/dev/null | grep -qF "$R/agy.provider"; then
    _status progress 0 "Active process: pid $pid"
  else
    _status progress 0 'Active process: none verified'  # no process inspection support
  fi
  : > "$R/agy.provider.stop"
  wait "$pid"
  _status progress 0 'Active process: none verified'
  echo '[] ' > "$R/claude.json"
  _status resume 1 'unverified result'
  echo other >> "$R/diff.patch"
  _status resume 1 'checkpoint inputs changed'
}

test_a_plan_with_many_file_groups() {
  _review_setup groups before-checkpoint
  printf 'claude 12\nagy 12\n' > "$R/calls"; echo '{}' > "$R/diff.groups"; echo part > "$R/diff.group-7.patch"
  _rr checkpoint "$R" calls
  _status resume 0 'claude-angle-12 (check job)' 'agy-angle-12 (check job)'
  echo '[]' > "$R/claude-angle-12.json"; _rr collected "$R" "$R/claude-angle-12.json"
  _status resume 0 'claude-angle-12 validated'
  echo other > "$R/diff.group-7.patch"
  _status resume 1 'checkpoint inputs changed'
}

test_review_verdict_and_cross() {
  _review_setup verdict
  echo '[{"file":"file","line":1,"severity":"medium","category":"bug","description":"broken"}]' > "$R/claude.json"
  echo '[]' > "$R/agy.json"
  echo 0 > "$R/agy.exit"
  echo 'agy high' > "$R/agy.provider"
  _rr collected "$R" "$R/claude.json"
  _rr collected "$R" "$R/agy.json"
  _block duet-review 'First-pass verdict:'
  _status resume 0 'Step 4a' 'required cross-review'
  cp "$R/slots" "$TMP/slots"
  echo changed >> "$R/slots"
  _status resume 1 'first-pass inputs changed'
  cp "$TMP/slots" "$R/slots"
  _block duet-review 'cross-calls.tmp'
  _status resume 0 'Step 4c' 'agy.cross (check job)'
  _retry_and_replay cross "$R/agy.cross" 'cross-review prompt missing (run 4a)'
  cp "$R/agy.cross.provider" "$TMP/provider"
  echo 'codex high' > "$R/agy.cross.provider"
  _status resume 1 'unverified result'
  cp "$TMP/provider" "$R/agy.cross.provider"
  _block duet-review 'Post-cross-review verdict:'
  _status resume 0 'Step 5' 'prior actions'
  echo '{}' > "$R/verdict.json"
  _status resume 1 'verdict changed'
  : > "$R/koji-done"
  _status resume 1 'run closed'
}

test_scope_bound_before_planning() {
  local rc=0
  _review_setup moved before-checkpoint
  git -C "$P" -c commit.gpgsign=false commit -qm moved --allow-empty
  _rr checkpoint "$R" calls >"$TMP/check" 2>&1 || rc=$?
  assert_exit 1 "$rc" 'a new HEAD cannot inherit a previous patch'
  _status resume 1 'no verified checkpoint'
  _review_setup patch before-checkpoint
  echo changed >> "$R/diff.patch"
  rc=0; _rr checkpoint "$R" calls >"$TMP/check" 2>&1 || rc=$?
  assert_exit 1 "$rc" 'a replaced patch cannot be checkpointed'
}

_retry_and_replay() {
  local n="$1" x="$2" block="$3"
  local PATH="$TMP/fake:$PATH" FAKE_AGY_DIR="$TMP/fake-$n" FAKE_AGY_REPLY='[]'
  export PATH FAKE_AGY_DIR FAKE_AGY_REPLY
  mkdir -p "$TMP/fake" "$FAKE_AGY_DIR"
  cp "$KOJI/tests/fixtures/fake-agy" "$TMP/fake/agy"; chmod +x "$TMP/fake/agy"
  cp "$x.prompt" "$TMP/base-$n"
  echo 0 > "$x.exit"; echo 'broken reply' > "$x.raw"; : > "$x.err"
  _block duet-review 'A MISSING status file' "$n"
  assert_file_contains 'RETRY' "$TMP/report"
  [ ! -e "$x.exit" ] && _ok || _fail "$n: prior exit still collectable"
  cmp -s "$x.prompt" "$TMP/base-$n" && _ok || _fail "$n: original prompt changed"
  _status resume 0 'retry pending'
  _block duet-review "$block" "$n"
  assert_eq 0 "$(cat "$x.exit")" "$n: $(cat "$x.err")"
  assert_file_contains 'Your last response' "$x.retry.prompt"
  cp "$x.provider.dispatch.json" "$TMP/journal-$n"
  rm "$x.exit" "$x.raw"   # interruption before the dispatch block recorded its exit
  local replay_shell=bash
  command -v zsh >/dev/null 2>&1 && replay_shell=zsh
  _block duet-review "$block" "$n" "$replay_shell"
  assert_eq 0 "$(cat "$x.exit")" "$n: replay exit"
  cmp -s "$x.provider.dispatch.json" "$TMP/journal-$n" && _ok || _fail "$n: duplicate provider dispatch"
  _block duet-review 'A MISSING status file' "$n"
  assert_file_contains ': OK' "$TMP/report"
  _status resume 0 "$(basename "$x") validated"
}

test_retry_and_replay_review() {
  _review_setup replay
  echo 'Review the patch' > "$R/agy.prompt"
  _retry_and_replay single "$R/agy" 'the review prompt could not be built'
}

test_native_windows_helpers_use_bash() {
  "$B/koji-py" - "$RR" <<'PY'
import ntpath, runpy, sys
from types import SimpleNamespace
from unittest.mock import patch
rr = runpy.run_path(sys.argv[1])
ns = rr["run_cmd"].__globals__
ns["os"] = SimpleNamespace(name="nt", path=ntpath)
ns["KOJI_BIN"] = r"C:\My Tools\koji\bin"
GIT_BASH = r"C:\Git\usr\bin\bash.exe"   # from PATH; plain `bash` would start WSL's in System32
ns["shutil"] = SimpleNamespace(which=lambda name: GIT_BASH if name == "bash" else None)
calls = []
def windows(args, **kwargs):
    calls.append(args)
    if args[0] not in (GIT_BASH, "git"):
        raise OSError(193, "not a Win32 executable")
    return SimpleNamespace(returncode=0, stdout="claude claude default" if len(args)==2 else "claude", stderr="")
with patch.object(ns["subprocess"], "run", side_effect=windows):
    assert rr["read_lead_info"]()["family"] == "claude", calls
    rr["run_cmd"]([ntpath.join(ns["KOJI_BIN"], "koji-tree-snapshot"), "same", r"C:\Run 1\gate.tree"])
    assert calls[-1] == [GIT_BASH, "C:/My Tools/koji/bin/koji-tree-snapshot", "same", "C:/Run 1/gate.tree"], calls[-1]
    rr["run_cmd"](["git", "status"])
    assert calls[-1] == ["git", "status"]
PY
  assert_exit 0 $? 'native Python must launch extensionless helpers through Git Bash'
}

test_last_quota_wait_keeps_each_retry_until_dispatched() {
  local PATH="$TMP/retry-fake:$PATH" FAKE_AGY_DIR="$TMP/records" FAKE_AGY_REPLY
  local phase n suffix block f x shell=bash
  export PATH FAKE_AGY_DIR FAKE_AGY_REPLY
  mkdir -p "$TMP/retry-fake" "$FAKE_AGY_DIR"
  cp "$KOJI/tests/fixtures/fake-agy" "$TMP/retry-fake/agy"
  cat > "$TMP/retry-fake/codex" <<'SH'
#!/usr/bin/env bash
while [ "$#" -gt 0 ]; do
  if [ "$1" = -o ]; then printf '[]' > "$2"; break; fi
  shift
done
printf '%s\n' '{"type":"turn.completed","usage":{}}'
SH
  chmod +x "$TMP/retry-fake/agy" "$TMP/retry-fake/codex"
  command -v zsh >/dev/null 2>&1 && shell=zsh
  _review_setup lastwait before-checkpoint
  echo codex >> "$R/legs"; echo 'codex single' >> "$R/calls"
  echo '0 1' > "$R/quota"
  _rr checkpoint "$R" calls
  echo '[{"file":"file","line":1,"severity":"medium","category":"bug","description":"first"}]' > "$R/claude.json"
  _rr collected "$R" "$R/claude.json"
  for phase in calls cross-calls; do
    if [ "$phase" = calls ]; then
      n=single; suffix=""; block='the review prompt could not be built'
      FAKE_AGY_REPLY='[{"file":"file","line":2,"severity":"medium","category":"bug","description":"second"}]'
      echo review > "$R/agy.prompt"; echo review > "$R/codex.prompt"
    else
      n=cross; suffix=.cross; block='cross-review prompt missing (run 4a)'
      FAKE_AGY_REPLY='[]'
      _block duet-review 'First-pass verdict:'
      _block duet-review 'cross-calls.tmp'
      assert_file_contains 'agy cross' "$R/cross-calls"
      assert_file_contains 'codex cross' "$R/cross-calls"
    fi
    for f in agy codex; do
      x="$R/$f$suffix"
      echo 1 > "$x.exit"; echo quota > "$x.err"; : > "$x.raw"; echo 'none -' > "$x.provider"
      _block duet-review 'A MISSING status file' "$n" bash "$f"
      assert_file_contains 'QUOTA' "$TMP/report"
    done
    CALLS="$R/$phase" _block duet-review 'BACKOFF $((WAITS+1))' "$n" "$shell"
    assert_file_contains 'BACKOFF 1/1' "$TMP/report"
    _status resume 0 "retrying agy$suffix, codex$suffix" '(due)'
    _sent agy "$n"
    _status resume 0 "agy$suffix (collect)" "retrying codex$suffix" '(due)'
    _block duet-review 'A MISSING status file' "$n" bash agy
    assert_file_contains ': OK' "$TMP/report"
    _status resume 0 "agy$suffix validated" "retrying codex$suffix" '(due)'
    CALLS="$R/$phase" _block duet-review 'BACKOFF $((WAITS+1))' "$n" "$shell"
    assert_file_contains "LOST: codex/$n" "$TMP/report" 'its wait (0 seconds) is over and no retry runs'
    if [ "$phase" = cross-calls ]; then
      _block duet-review 'Post-cross-review verdict:'
      assert_file_contains 'WAIT:' "$TMP/report" 'the cross barrier cannot consume the old QUOTA'
      assert_file_contains '"stage": "prelim"' "$R/verdict.json"
    else
      _block duet-review 'First-pass verdict:'
      assert_file_contains 'WAIT:' "$TMP/report" 'a first-pass retry is still owed'
      [ ! -f "$R/verdict.json" ] && _ok || _fail 'the first pass ended early'
    fi
    _block duet-review "$block" "$n" bash codex
    _block duet-review 'A MISSING status file' "$n" bash codex
    assert_file_contains ': OK' "$TMP/report"
    _status resume 0 'Scheduled wake: none recorded' "codex$suffix validated"
    CALLS="$R/$phase" _block duet-review 'BACKOFF $((WAITS+1))' "$n" "$shell"
    assert_file_contains 'DONE:' "$TMP/report"
    assert_eq 1 "$(cat "$R/$phase.waits")"
  done
  _block duet-review 'Post-cross-review verdict:'
  _status resume 0 'Step 5'
}

test_gate_recovery_verifies_external_files() {
  _progress_setup external-resume duet-impl
  local file="$(cd "$TMP" && pwd -P)/outside review" gate="$R/gate-core"
  echo "$file" > "$gate-extra-paths"
  echo original > "$file"
  (cd "$P" && "$B/koji-extra-paths" start "$gate")
  echo reviewed > "$file"; echo 0 > "$R/retries"; echo 'Verify the change' > "$gate-phase.md"
  _block duet-impl "The attempt number lives on disk"
  echo claude > "$gate-attempt-0-backend.txt"
  echo '[{"file":"file","line":2,"severity":"high","category":"bug","description":"broken"}]' > "$R/findings-core-attempt-0-claude.json"
  _block duet-impl 'the merged HIGHs failed the check'
  _status resume 0 'Step 2d'
  echo moved > "$file"
  _status resume 1 'external'
  _status progress 0 'unverified' 'external'
  echo reviewed > "$file"
  _block duet-impl 'gate test/build receipt check failed'
  _block duet-impl 'ask.setdefault(fam, []).append(f)'
  _status resume 0 'Consult round'
  rm "$file"
  _status resume 1 'external'
}

test_receipt_requires_the_selected_external_snapshot() {
  _progress_setup external-receipt duet-impl
  local file="$(cd "$TMP" && pwd -P)/outside check" gate="$R/gate-core"
  local g="$gate-attempt-0" prompt="$R/prompt-core-attempt-0.txt" rc=0
  echo 'Verify selected paths' > "$gate-phase.md"
  _block duet-impl "The attempt number lives on disk"
  _rr receipt "$R" core --attempt 0 --tree "$g.tree" --check manual --cmd plain --review-command plain-test --exit 0 >/dev/null
  "$B/koji-py" - "$gate-receipts.json" <<'PY'
import json, sys
path = sys.argv[1]
rows = json.load(open(path))
rows[0].pop("external_sha256", None)  # older Git-only receipt
json.dump(rows, open(path, "w"))
PY
  _rr gate-check "$R" core --attempt 0 --tree "$g.tree" >/dev/null
  assert_exit 0 $? 'no external manifest'
  (cd "$P" && "$B/koji-review-evidence" "$R" core 0) > "$TMP/old-evidence"
  assert_file_contains plain-test "$TMP/old-evidence"
  echo "$file" > "$gate-extra-paths"; echo original > "$file"
  (cd "$P" && "$B/koji-extra-paths" start "$gate")
  echo first > "$file"
  _block duet-impl "The attempt number lives on disk"
  assert_file_not_contains plain-test "$prompt" 'a Git-only receipt cannot cover a new external scope'
  _rr receipt "$R" core --attempt 0 --tree "$g.tree" --cmd manual --review-command first-test --exit 0 >/dev/null
  _rr gate-check "$R" core --attempt 0 --tree "$g.tree" --require manual >/dev/null
  assert_exit 0 $? 'receipt for this snapshot'
  _block duet-impl "The attempt number lives on disk"
  assert_file_contains first-test "$prompt" 'unchanged external scope'
  echo second > "$file"
  _rr gate-check "$R" core --attempt 0 --tree "$g.tree" >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" 'live external file changed'
  _block duet-impl "The attempt number lives on disk"
  assert_file_not_contains first-test "$prompt" 'old receipt after replaying the same attempt'
  rc=0; _rr gate-check "$R" core --attempt 0 --tree "$g.tree" >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" 'same Git state and attempt, different external snapshot'
  _rr receipt "$R" core --attempt 0 --tree "$g.tree" --cmd manual --review-command second-test --exit 0 >/dev/null
  _rr gate-check "$R" core --attempt 0 --tree "$g.tree" --require manual >/dev/null
  assert_exit 0 $? 'fresh check restores coverage'
  rm "$g.extra"
  rc=0; _rr gate-check "$R" core --attempt 0 --tree "$g.tree" >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" 'missing snapshot must not fall back to the Git-only receipt'
  rc=0; _rr receipt "$R" core --attempt 0 --tree "$g.tree" --cmd manual --exit 0 >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" 'never record a Git-only receipt for a gate with missing external evidence'
  rc=0; (cd "$P" && "$B/koji-review-evidence" "$R" core 0) > "$TMP/evidence" 2>&1 || rc=$?
  assert_exit 1 "$rc" 'missing snapshot blocks the evidence handoff'
  assert_file_not_contains plain-test "$TMP/evidence"
  assert_file_not_contains first-test "$TMP/evidence"
  assert_file_not_contains second-test "$TMP/evidence"
  rm "$gate-extra-paths" "$gate.extra-start"
  rc=0; _rr gate-check "$R" core --attempt 0 --tree "$g.tree" >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" 'a registered gate cannot lose all external evidence and revert to Git only'
  rc=0; (cd "$P" && "$B/koji-review-evidence" "$R" core 0) > "$TMP/evidence" 2>&1 || rc=$?
  assert_exit 1 "$rc" 'missing external gate records'
}

test_the_scope_file_is_part_of_the_evidence() {
  _review_setup scope before-checkpoint
  _rr checkpoint "$R" calls; _status resume 0 'claude (check job)'
  echo 'base=another' >> "$R/scope"; _status resume 1 'checkpoint inputs changed'
}

test_embedded_resume_checks_live_external_inputs() {
  _review_setup embedded before-checkpoint
  local file="$(cd "$TMP" && pwd -P)/external file"
  echo original > "$file"
  printf '{"%s": "original\\n"}\n' "$file" > "$R/external.final"
  : > "$R/embedded"
  (cd "$P" && "$B/koji-tree-snapshot" capture "$R/review.tree") >/dev/null
  _rr start "$R" --skill duet-review --setup "$R/duet-setup" >/dev/null
  _rr checkpoint "$R" calls
  _status resume 0 'claude (check job)'
  echo changed > "$file"
  _status resume 1 'external'
  rm "$R/external.final"
  _status resume 1 'checkpoint inputs changed'
}

_final_ready() {   # _final_ready <name> [final tuple] — a gate that waits for Step 2d
  _progress_setup "$1" duet-impl
  if [ -n "${2:-}" ]; then
    printf '%s\n' "$2" > "$R/duet-setup.final"
    _rr start "$R" --skill duet-impl --setup "$R/duet-setup" --final-setup "$R/duet-setup.final" >/dev/null
  fi
  _merged_gate
}
_merged_gate() {
  local g="$R/gate-core-attempt-0"
  "$B/koji-loop" start "$R" gate-core gate 0
  ( cd "$P" && "$B/koji-tree-snapshot" capture "$g.tree" ) >/dev/null
  git -C "$P" diff HEAD > "$R/diff-core-attempt-0.patch"
  printf 'claude\n' > "$g-backend.txt"; echo '[]' > "$R/findings-core-attempt-0-claude.json"
  _block duet-impl 'the merged HIGHs failed the check'
  _status resume 0 'Step 2d'
}

test_a_lost_final_setup_stops_the_resume() {
  _final_ready lost-final 'codex|high|high|inherit|codex|auto'
  mv "$R/duet-setup.final" "$TMP/kept"
  _status resume 1 "final review setup changed (recorded: codex|high|high|inherit|codex|auto)" "koji-run-record final-setup"
  sed 's/high/max/' "$TMP/kept" > "$R/duet-setup.final"
  _status resume 1 "final review setup changed"
}

OLD_FINAL='codex|high|high|inherit|codex|auto'; NEW_FINAL='codex|max|high|inherit|one|none'
_final() { RC=0; _rr final-setup "$@" > "$TMP/out" 2>&1 || RC=$?; }

test_final_setup_records_new_reviewers_in_a_running_walk() {
  local how from why='codex has no quota; "agy" goes on'
  for how in same changed lost none; do
    from="$OLD_FINAL"; [ "$how" != none ] || from=""
    _final_ready "final-$how" "$from"
    case "$how" in changed) echo "$NEW_FINAL" > "$R/duet-setup.final" ;; lost) rm "$R/duet-setup.final" ;; esac
    cp "$R/run-record.json" "$TMP/before.json"
    _final "$R" "$NEW_FINAL" --reason "$why"
    assert_exit 0 "$RC" "$how: $(cat "$TMP/out")"; assert_file_contains "(changed)" "$TMP/out" "$how"
    assert_eq "$NEW_FINAL" "$(cat "$R/duet-setup.final")" "$how"
    _status resume 0 'Step 2d'
    _final "$R" --check; assert_exit 0 "$RC" "$how: the file and the record agree"
    cp "$R/run-record.json" "$TMP/after.json"
    _rr start "$R" --skill duet-impl --setup "$R/duet-setup" --final-setup "$R/duet-setup.final" >/dev/null
    "$B/koji-py" - "$TMP/before.json" "$TMP/after.json" "$R/run-record.json" "$from" "$NEW_FINAL" "$why" > "$TMP/out" 2>&1 <<'PY'
import json, sys
before, after, again = (json.load(open(p, encoding="utf-8")) for p in sys.argv[1:4])
old, new, why = sys.argv[4] or None, sys.argv[5], sys.argv[6]
s = after["setup"]
assert (s["final_tuple"], s["final_source"], s["review_legs"]) == (new, "changed", ["outside"]), s
assert s["final_summary"] and s["tuple"] == before["setup"]["tuple"], s
assert after["checkpoint"] == before["checkpoint"]
row, = after["final_setup_changes"]
assert (row["from"], row["to"], row["reason"], row["lead"]) == (old, new, why, "claude") and row["at"], row
assert again["final_setup_changes"] == [row], "a second start keeps it"
PY
    assert_exit 0 $? "$how: $(cat "$TMP/out")"
  done
}

test_a_review_without_the_lead_resumes() {
  _review_setup no-lead before-checkpoint
  printf 'agy\ncodex\n' > "$R/legs"; printf 'agy single\ncodex single\n' > "$R/calls"
  _rr checkpoint "$R" calls
  _status resume 0 'agy (check job)' 'codex (check job)'
  echo '[{"file":"file","line":1,"severity":"medium","category":"bug","description":"broken"}]' > "$R/agy.json"
  echo 0 > "$R/agy.exit"; echo 'agy high' > "$R/agy.provider"; _rr collected "$R" "$R/agy.json"
  echo 1 > "$R/codex.exit"; echo QUOTA > "$R/codex.failed"; _rr collected "$R" "$R/codex.failed"
  _status resume 0 'agy validated' 'codex failed' 'run the step check'
  _block duet-review 'BACKOFF $((WAITS+1))'; assert_file_contains 'BACKOFF 1/2' "$TMP/report"
  _status resume 0 'agy validated' 'quota timer' 'codex' '(target)'
  rm "$R/codex.failed" "$R/codex.wake.1"; echo '[]' > "$R/codex.json"; echo 0 > "$R/codex.exit"; echo 'codex high' > "$R/codex.provider"
  _rr collected "$R" "$R/codex.json"
  _block duet-review 'First-pass verdict:'
  _status resume 0 'Step 4a' 'required cross-review'
  _block duet-review 'cross-calls.tmp'
  _status resume 0 'Step 4c' 'codex.cross (check job)'
}

test_final_setup_brings_the_lead_back() {
  local t='codex|high|high|inherit|both|none'
  _final_ready lead-back "$t|lead=off"
  _final "$R" "$t|lead=on" --reason "no outside voice answered"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "$t" "$(cat "$R/duet-setup.final")"; assert_eq "$t" "$(_rec 'r["setup"]["final_tuple"]')"
  assert_eq "$t|lead=off" "$(_rec 'r["final_setup_changes"][0]["from"]')"
  _status resume 0 'Step 2d'
}

test_final_setup_refuses_and_changes_nothing() {
  local how
  for how in tuple blank noreason cannot closed lead branch skill; do
    _final_ready "refuse-$how" "$OLD_FINAL"
    case "$how" in closed) : > "$R/koji-done" ;; branch) git -C "$P" checkout -qb other ;;
      skill) sed 's/"skill": "duet-impl"/"skill": "duet-review"/' "$R/run-record.json" > "$TMP/r" && cp "$TMP/r" "$R/run-record.json" ;; esac
    _files > "$TMP/before"
    case "$how" in
      tuple) _final "$R" 'codex|loud|high|inherit|one|none' --reason why ;;
      blank) _final "$R" "$NEW_FINAL" --reason '  ' ;;
      noreason) _final "$R" "$NEW_FINAL" ;;
      cannot) _final "$R" 'codex|max|high|inherit|agy|none' --reason why; assert_file_contains "not on PATH" "$TMP/out" ;;
      lead) export KOJI_LEAD_FAMILY=gpt; _final "$R" "$NEW_FINAL" --reason why; unset KOJI_LEAD_FAMILY ;;
      *) _final "$R" "$NEW_FINAL" --reason why ;;
    esac
    assert_exit 1 "$RC" "$how: $(cat "$TMP/out")"; assert_file_not_contains Traceback "$TMP/out" "$how"
    _files > "$TMP/after"; cmp -s "$TMP/before" "$TMP/after"; assert_exit 0 $? "$how changed a file: $(diff "$TMP/before" "$TMP/after")"
  done
  _final "$TMP/no such run" "$NEW_FINAL" --reason why; assert_exit 1 "$RC"
  [ ! -e "$TMP/no such run" ]; assert_exit 0 $? "a missing run dir is not made"
}

test_final_setup_check_compares_the_file_with_the_record() {
  _final_ready check-final "$OLD_FINAL"
  _final "$R" --check; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  echo "$NEW_FINAL" > "$R/duet-setup.final"; _final "$R" --check
  assert_exit 1 "$RC" "changed"; assert_file_contains "recorded: $OLD_FINAL" "$TMP/out"
  rm "$R/duet-setup.final"; _final "$R" --check; assert_exit 1 "$RC" "lost"
  echo '{"receipts": []}' > "$R/run-record.json"; _final "$R" --check
  assert_exit 0 "$RC" "start never recorded a setup: $(cat "$TMP/out")"
  rm "$R/run-record.json"; _final "$R" --check; assert_exit 0 "$RC" "no record at all"
}

GATE_OLD='codex|high|high|inherit|one|auto'; GATE_NEW='both|max|high|inherit|one|none'
_gate() { RC=0; _rr gate-setup "$@" > "$TMP/out" 2>&1 || RC=$?; }
_files() { ( cd "$R" && find . -type f ! -name .run-record.lock | LC_ALL=C sort | while IFS= read -r f; do echo "$f $(git hash-object "$f")"; done ); }
_rec() { "$B/koji-py" -c 'import json,sys; r=json.load(open(sys.argv[1],encoding="utf-8")); print(eval(sys.argv[2]))' "$R/run-record.json" "$1"; }
_open_attempt() {   # _open_attempt <gate id> [round]
  "$B/koji-loop" start "$R" "gate-$1" gate 1; printf 'outside\n' > "$R/gate-$1-attempt-${2:-0}-backend.txt"
}

test_gate_setup_changes_the_gates_between_attempts() {
  local how
  for how in none between retry deferred unreviewed; do
    _progress_setup "gates-$how" duet-impl
    case "$how" in
      between) _open_attempt core; echo sha > "$R/gate-core-snapshot.txt" ;;
      retry) _open_attempt core; "$B/koji-loop" next "$R" gate-core ;;
      deferred) _open_attempt "core-$(printf core | cksum | cut -d' ' -f1)"; printf '## Gate: core\n' > "$R/deferred-findings.md" ;;   # no snapshot
      unreviewed) _open_attempt final-fixes-1; echo '[]' > "$R/final-open-1.json" ;;
    esac
    _gate "$R" "$GATE_NEW" --reason "codex  at max"
    assert_exit 0 "$RC" "$how: $(cat "$TMP/out")"
    assert_file_contains "was: $GATE_OLD" "$TMP/out" "$how"; assert_file_contains "The final review uses this setup too." "$TMP/out" "$how"
    assert_eq "$GATE_NEW" "$(cat "$R/duet-setup")" "$how"; _gate "$R" --check; assert_exit 0 "$RC" "$how"
    assert_eq "['$GATE_NEW', 'changed', ['claude', 'outside'], ['outside']]" "$(_rec '[r["setup"][k] for k in ("tuple","source","gate_legs","review_legs")]')" "$how"
    assert_eq "[('$GATE_OLD', '$GATE_NEW', 'codex at max', 'claude')]" "$(_rec '[(x["from"],x["to"],x["reason"],x["lead"]) for x in r["gate_setup_changes"]]')" "$how"
  done
}

test_a_gate_after_gate_setup_resumes() {
  _progress_setup gates-then-merge duet-impl
  _gate "$R" "$GATE_NEW" --reason why; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  _merged_gate
}

test_gate_setup_leaves_a_separate_final_setup_alone() {
  _progress_setup gates-final duet-impl
  printf '%s\n' "$OLD_FINAL" > "$R/duet-setup.final"
  _rr start "$R" --skill duet-impl --setup "$R/duet-setup" --final-setup "$R/duet-setup.final" >/dev/null
  local before; before=$(_rec '[r["setup"][k] for k in ("final_tuple","final_source","review_legs")]')
  _gate "$R" "$GATE_NEW" --reason why; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_not_contains "The final review uses" "$TMP/out"; assert_eq "$OLD_FINAL" "$(cat "$R/duet-setup.final")"
  assert_eq "$before" "$(_rec '[r["setup"][k] for k in ("final_tuple","final_source","review_legs")]')"
}

test_gate_setup_refuses_and_changes_nothing() {
  local how
  for how in open confirm tuple noreason voice arbiter closed; do
    _progress_setup "gates-refuse-$how" duet-impl
    case "$how" in open) _open_attempt core ;; closed) : > "$R/koji-done" ;;
      confirm) _open_attempt core; "$B/koji-loop" next "$R" gate-core; printf 'claude+codex-confirm\n' > "$R/gate-core-attempt-1-backend.txt" ;; esac
    _files > "$TMP/before"
    case "$how" in
      tuple) _gate "$R" 'codex|loud|high|inherit|one|none' --reason why ;;
      noreason) _gate "$R" "$GATE_NEW" ;;
      voice) _gate "$R" 'codex|max|high|inherit|agy|none' --reason why; assert_file_contains "not on PATH" "$TMP/out" ;;
      arbiter) _gate "$R" "$GATE_NEW|arbiter=agy" --reason why; assert_file_contains "not on PATH" "$TMP/out" ;;
      *) _gate "$R" "$GATE_NEW" --reason why ;;
    esac
    assert_exit 1 "$RC" "$how: $(cat "$TMP/out")"; assert_file_not_contains Traceback "$TMP/out" "$how"
    case "$how" in open) assert_file_contains "gate core, attempt 0 is open" "$TMP/out" ;; confirm) assert_file_contains "gate core, attempt 1 is open" "$TMP/out" ;; esac
    _files > "$TMP/after"; cmp -s "$TMP/before" "$TMP/after"; assert_exit 0 $? "$how changed a file: $(diff "$TMP/before" "$TMP/after")"
  done
}

test_the_recorded_gate_setup_repairs_the_file_in_an_open_attempt() {
  local how
  _final_ready gates-repair; cp "$R/run-record.json" "$TMP/before.json"
  for how in edited deleted; do
    case "$how" in edited) echo "$GATE_NEW" > "$R/duet-setup" ;; deleted) rm "$R/duet-setup" ;; esac
    _status resume 1 "setup changed (recorded: $GATE_OLD)" "koji-run-record gate-setup"
    _gate "$R" --check; assert_exit 1 "$RC" "$how"; _final "$R" --check; assert_exit 1 "$RC" "$how: the final review would read this file"
    _gate "$R" "$GATE_NEW" --reason why; assert_exit 1 "$RC" "$how: the attempt is open"
    _gate "$R" "$GATE_OLD" --reason back; assert_exit 0 "$RC" "$how: $(cat "$TMP/out")"; assert_file_not_contains "was:" "$TMP/out"
    cmp -s "$TMP/before.json" "$R/run-record.json"; assert_exit 0 $? "$how: the record stays as it is"
    _status resume 0 'Step 2d'
  done
  _progress_setup gates-crash duet-impl; echo "$GATE_NEW" > "$R/duet-setup"   # it stopped between the file and the record
  _gate "$R" "$GATE_NEW" --reason why; assert_exit 0 "$RC" "$(cat "$TMP/out")"; _gate "$R" --check; assert_exit 0 "$RC"
  echo '{"receipts": []}' > "$R/run-record.json"; echo x > "$R/duet-setup"; _gate "$R" --check; assert_exit 0 "$RC" "start never recorded a setup"
}

test_receipt_in_parent_and_replaced_round_metadata() {
  _progress_setup receipts duet-impl
  local file="$(cd "$TMP" && pwd -P)/sibling file" gate="$R/gate-core"
  local tree="$gate-attempt-0.tree"
  echo "$file" > "$gate-extra-paths"
  echo original > "$file"
  (cd "$P" && "$B/koji-extra-paths" start "$gate" &&
    "$B/koji-extra-paths" diff "$gate" 0 && "$B/koji-tree-snapshot" capture "$tree") >/dev/null
  (cd "$TMP" && "$RR" receipt "$R" core --attempt 0 --tree "$tree" --cmd unit --exit 0) >/dev/null
  assert_exit 0 $? 'record from a parent directory'
  (cd "$TMP" && "$RR" gate-check "$R" core --attempt 0 --tree "$tree" --require unit) >/dev/null
  assert_exit 0 $? 'verify from a parent directory'
  echo '{"verdict":"REJECT"}' > "$R/verdict.json"
  _rr final-scope "$R" "$R/verdict.json"
  "$B/koji-loop" start "$R" final final
  _rr receipt "$R" final-fixes-1 --attempt 0 --tree "$tree" --cmd old --exit 0 >/dev/null
  _rr verdict "$R" "$R/verdict.json" --gate core --attempt 0 --tree "$tree" >/dev/null
  _rr verdict "$R" "$R/verdict.json" --gate final-fixes-1 --attempt 0 --tree "$tree" >/dev/null
  "$B/koji-py" -c 'import json,sys; p=sys.argv[1]; r=json.load(open(p)); r["checkpoint"]={"gate":"final-fixes-1"}; json.dump(r,open(p,"w"))' "$R/run-record.json"
  echo '{"verdict":"CONTESTED"}' > "$R/verdict.json"
  _rr final-scope "$R" "$R/verdict.json" >/dev/null
  "$B/koji-py" - "$R/run-record.json" <<'PY'
import json,sys
record=json.load(open(sys.argv[1]))
assert "checkpoint" not in record
assert [r["gate_id"] for r in record["receipts"]] == ["core"]
assert [r["gate_id"] for r in record["replaced_receipts"]] == ["final-fixes-1"]
PY
  assert_exit 0 $? 'do not require a stale receipt in a replacement round'
  assert_eq "  core #0" "$(_rr attempts "$R" | cut -d: -f1)" 'nor report its verdict'
}

test_running_knows_a_live_call_from_a_dead_one() {
  local d="$TMP/running" r out rc; r="$d/x.provider"; mkdir -p "$d/nops"
  _running() { rc=0; out=$(env PATH="${1:-$PATH}" "$RR" running "$r" 2>&1) || rc=$?; }
  _running; assert_exit 1 "$rc" "no journal yet"; assert_eq "" "$out"
  _live "$r" || { _ok; return; }
  _running; assert_exit 0 "$rc"; assert_contains "PENDING — this call is still running (" "$out"
  assert_contains "Do not dispatch it again." "$out"; assert_eq 1 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "one line"
  # macOS's TMPDIR ends in "/": a path with "//" is the same record.
  rc=0; "$RR" running "$d//x.provider" >/dev/null || rc=$?; assert_exit 0 "$rc" "a doubled slash in the argument"
  _dead; rc=0; ( cd "$d" && _live "./y.provider" && "$RR" running "./y.provider" >/dev/null; s=$?; _dead; exit "$s" ) || rc=$?
  assert_exit 0 "$rc" "a relative record, spelled as the call spelled it"
  _live "$d//x.provider"; _running; assert_exit 0 "$rc" "a doubled slash on the call's own command line"; _dead
  _live "$r"
  printf '#!/bin/sh\nexit 126\n' > "$d/nops/ps"; chmod +x "$d/nops/ps"
  _running "$d/nops:$PATH"; assert_exit 0 "$rc" "ps blocked, as in a Codex sandbox: the process still exists"
  rmdir "$r.1.active"; _running; assert_exit 1 "$rc" "no reservation: the walk ended"; mkdir "$r.1.active"
  printf '{"walk_done": true, "dispatch_id": "%s-1-1"}' "$LIVE_PID" > "$r.dispatch.json"
  _running; assert_exit 1 "$rc" "a finished walk"
  printf '{"walk_done": false, "dispatch_id": "%s-1-1"}' "$$" > "$r.dispatch.json"
  _running; assert_exit 1 "$rc" "a reused process id: alive, but another program"
  printf '{"walk_done": false, "dispatch_id": "%s-1-1"}' "$LIVE_PID" > "$r.dispatch.json"
  _running; assert_exit 0 "$rc" "ps shows the call itself: its age does not matter"
  _running "$d/nops:$PATH"; assert_exit 1 "$rc" "ps blocked, and older than any walk: the pid may be another program's"
  printf '{"walk_done": false, "dispatch_id": "%s-%s-1"}' "$LIVE_PID" "$(date +%s)" > "$r.dispatch.json"
  _dead
  _running; assert_exit 1 "$rc" "dead"
  _running "$d/nops:$PATH"; assert_exit 1 "$rc" "dead, and ps blocked"
  # A live process of another user answers "not permitted", and that is not "gone".
  if [ "$(id -u)" != 0 ] && ! kill -0 1 2>/dev/null; then
    printf '{"walk_done": false, "dispatch_id": "1-%s-1"}' "$(date +%s)" > "$r.dispatch.json"
    _running "$d/nops:$PATH"; assert_exit 0 "$rc" "not permitted means alive when ps is blocked"
    _running; assert_exit 1 "$rc" "with ps, process 1 is another program"
  fi
  printf 'not json' > "$r.dispatch.json"; _running; assert_exit 1 "$rc" "a broken journal"; assert_eq "" "$out" "quiet"
}
