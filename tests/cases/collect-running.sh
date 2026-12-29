#!/usr/bin/env bash
# tests/cases/collect-running.sh — every skill block that collects an outside call,
# cut from its SKILL.md. While the call still runs it says PENDING (exit 2) and
# changes nothing, also when an old result file is in place. With no status and no
# reply there is nothing to collect: koji-leg exits 2, an older block 79, and the
# message says to wait for the notification first.
# (/duet-plan collects in `koji-plan check`: duet-plan-round.sh.)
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
test_the_review_collector()       { _collects duet-review 'koji-review collect "$RUN_DIR" agy single' agy; }
test_the_triangulate_collector()  { _collects triangulate "FATAL: the outside-voice dispatch block never recorded a status" round-1-agy.md; }

test_a_retry_leaves_no_old_status_behind() {
  # An early collect of the second call must not read the first call's result.
  assert_file_contains 'mv "$X.exit" "$X.retried"' "$KOJI/bin/koji-gate"
  assert_file_contains 'mv "$X.exit" "$X.retried"' "$KOJI/bin/koji-review"
}
