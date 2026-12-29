#!/usr/bin/env bash
# tests/cases/collect-running.sh — every skill block that collects an outside call,
# cut from its SKILL.md. While the call still runs it says PENDING (exit 2) and
# changes nothing, also when an old result file is in place. With no status and no
# reply there is nothing to collect: koji-leg exits 2, an older block 79, and the
# message says to wait for the notification first.
# (koji-plan-pair collect has its own test in plan-pair.sh.)
export PATH="$(_clean_sys_path)"

_block_with() {   # _block_with <skill> <text in the block> <out>
  python3 -I - "$KOJI/$1/SKILL.md" "$2" "$3" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
assert s.count(sys.argv[2]) == 1, sys.argv[2]
p = s.index(sys.argv[2]); j = s.rindex("```bash\n", 0, p) + 8; k = s.index("\n```", p)
b = s[j:k].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/')
for key in ("<leg, or a cross leg's checker family>", "<outside | agy | codex | claude>", "<agy | codex | claude>"):
    b = b.replace(key, "agy")
open(sys.argv[3], "w", encoding="utf-8").write(b.replace("<single | N | cross>", "single") + "\n")
PY
}

_collects() {   # _collects <skill> <text in the block> <the call's file stem in the run dir>
  local sh rc out R before want=79
  case "$2" in
    koji-*) want=2; printf '%s\n' "\"\$KOJI/bin/${2%% *}\" ${2#* }" > "$TMP/collect.sh" ;;
    *) _block_with "$1" "$2" "$TMP/collect.sh" || { _fail "$1: no single block with [$2]"; return; } ;;
  esac
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    R="$TMP/run"; rm -rf "$R"; mkdir -p "$R"
    _block_run() { rc=0; out=$( export KOJI RUN_DIR="$R" PROJECT_ROOT="$TMP" ROUND=1 LEG=agy FAM=agy N=single CALL=single gate_id=g1 attempt=0; "$sh" "$TMP/collect.sh" 2>&1 ) || rc=$?; }
    printf 'codex|high|high|inherit\n' > "$R/duet-setup"; printf 'codex\n' > "$R/round-1-backend.txt"
    _live "$R/$3.provider" || { _ok; return; }
    printf '0\n' > "$R/$3.exit"; printf '[]' > "$R/$3.raw"; : > "$R/$3.err"; printf 'prompt\n' > "$R/$3.prompt"
    printf 'root=%s\n' "$TMP" > "$R/scope"; echo 'agy single' > "$R/calls"; : > "$R/.run-record.lock"
    echo g1 > "$R/gate"; printf 'base=HEAD\nname=g1\n' > "$R/gate-g1.segment"; "$KOJI/bin/koji-loop" start "$R" gate-g1 gate 1 > /dev/null
    before=$(cd "$R" && find . -type f -exec cksum {} + | sort)
    _block_run
    assert_exit 2 "$rc" "$1 $3 ($sh): $out"; assert_contains "PENDING — this call is still running" "$out" "$1 $3 ($sh)"
    assert_eq "$before" "$(cd "$R" && find . -type f -exec cksum {} + | sort)" "$1 $3 ($sh): nothing changed"
    _dead
    rm "$R/$3.exit" "$R/$3.prompt"   # no status, and nothing to replay
    _block_run
    assert_exit "$want" "$rc" "$1 $3 ($sh): $out"
    assert_contains "If its background task is still open, wait for the notification" "$out" "$1 $3 ($sh)"
  done
}

test_the_gate_collector()         { _collects duet-impl 'koji-gate collect "$RUN_DIR" agy' gate-g1-attempt-0-agy; }
test_the_gate_cross_collector()   { _collects duet-impl 'koji-gate collect "$RUN_DIR" agy cross' gate-g1-attempt-0-agy.cross; }
test_the_gate_consult_collector() { _collects duet-impl 'koji-gate collect "$RUN_DIR" agy consult' gate-g1-attempt-0-consult-agy; }
test_the_plan_collector()         { _collects duet-plan "FATAL: the dispatch block never recorded a status" round-1-critique.md; }
test_the_review_collector()       { _collects duet-review 'koji-review collect "$RUN_DIR" agy single' agy; }
test_the_triangulate_collector()  { _collects triangulate "FATAL: the outside-voice dispatch block never recorded a status" round-1-agy.md; }

test_a_retry_leaves_no_old_status_behind() {
  # An early collect of the second call must not read the first call's result.
  assert_file_contains 'mv "$X.exit" "$X.retried"' "$KOJI/bin/koji-gate"
  assert_file_contains 'mv "$X.exit" "$X.retried"' "$KOJI/bin/koji-review"
}

test_the_plan_dispatch_clears_the_old_status_and_then_waits() {
  # A quota retry at the lock gate, in pair mode too: koji-plan-pair begin reads the
  # old status, so nothing may remove it before the dispatch block itself.
  local R="$TMP/run" k="$TMP/fk" f rc=0
  rm -rf "$k" "$R"; mkdir -p "$k/bin" "$R"
  for f in "$KOJI"/*; do [ "${f##*/}" = bin ] || ln -s "$f" "$k/"; done
  for f in "$KOJI"/bin/*; do case "${f##*/}" in koji-outside-exec|koji-plan-prompt) ;; *) ln -s "$f" "$k/bin/" ;; esac; done
  printf '#!/bin/sh\nwhile [ $# -gt 0 ]; do [ "$1" = --out ] && echo prompt > "$2"; shift; done\n' > "$k/bin/koji-plan-prompt"
  printf '#!/bin/sh\n[ -e "%s.exit" ] && echo STALE > "%s/seen" || echo clear > "%s/seen"\ncat >/dev/null; echo "VERDICT: AGREE"\n' "$R/round-2-critique.md" "$R" "$R" > "$k/bin/koji-outside-exec"
  printf '#!/bin/sh\necho "$1 $([ -e "%s.exit" ] && echo stale)" > "%s/slept"\n' "$R/round-2-critique.md" "$R" > "$TMP/sleep"; chmod +x "$k/bin/koji-plan-prompt" "$k/bin/koji-outside-exec" "$TMP/sleep"
  mkdir -p "$TMP/sleepbin"; mv "$TMP/sleep" "$TMP/sleepbin/sleep"
  _block_with duet-plan 'an early collect must not read an older call' "$TMP/dispatch.sh"
  printf 'codex|high|high|inherit\n' > "$R/duet-setup"; echo plan > "$R/round-2-claude.md"; echo codex > "$R/round-2-backend.txt"
  # Pair mode, after the main slot's QUOTA: begin lets the retry go.
  echo codex > "$R/outside-pair"; echo 'counted codex' > "$R/round-2-pair.txt"; echo 75 > "$R/round-2-critique.md.exit"
  "$KOJI/bin/koji-plan-pair" begin "$R" 2 >/dev/null || rc=$?
  assert_exit 1 "$rc" "counted: only the main slot goes again, and it is not PENDING"
  echo 75 > "$R/round-2-critique.md.exit"   # one voice: no begin cleared it
  rc=0; ( export KOJI="$k" RUN_DIR="$R" PROJECT_ROOT="$TMP" ROUND=2 WAIT=900 PATH="$TMP/sleepbin:$PATH"; bash "$TMP/dispatch.sh" ) >/dev/null 2>"$TMP/err" || rc=$?
  assert_exit 0 "$rc" "$(cat "$TMP/err")"
  assert_eq "900 " "$(cat "$R/slept" 2>/dev/null)" "it waits, and the old status is gone by then"
  assert_eq clear "$(cat "$R/seen" 2>/dev/null)"; assert_eq 0 "$(cat "$R/round-2-critique.md.exit")"
  rm "$R/slept"
  ( export KOJI="$k" RUN_DIR="$R" PROJECT_ROOT="$TMP" ROUND=2 PATH="$TMP/sleepbin:$PATH"; bash "$TMP/dispatch.sh" ) >/dev/null 2>&1
  [ ! -e "$R/slept" ]; assert_exit 0 $? "an ordinary dispatch does not wait"
}
