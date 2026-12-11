#!/usr/bin/env bash
# tests/cases/duet-review-steps.sh — /duet-review's Step 3 and 4c blocks, cut
# from SKILL.md and run as an agent runs them.
#
# The contract: Claude's raw angle files never reach the synthesizer (Step 2e
# consolidates them first), and 4c never writes the final verdict while a
# cross leg is still out.

SKILL="$KOJI/duet-review/SKILL.md"

_cut() {   # _cut <heading> <nth bash block after it, from 1> <out>
  python3 -I - "$SKILL" "$1" "$2" "$3" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index(sys.argv[2])
for _ in range(int(sys.argv[3])):
    j = s.index("```bash", i) + len("```bash\n"); k = s.index("\n```", j); i = k + 4
open(sys.argv[4], "w").write(s[j:k].replace("~/.claude/skills/koji/", '"$KOJI"/') + "\n")
PY
}
_run() {   # _run <script> — the block's inputs, as an agent re-substitutes them
  RC=0
  ( export KOJI RUN_DIR="$TMP/run" BASE="" HEAD_SHA=""; cd "$TMP" && bash "$1" ) > "$TMP/out" 2>&1 || RC=$?
}
_f() {   # _f <severity> <line> <category>
  printf '{"fingerprint":"a.txt:%s:%s","severity":"%s","category":"%s","file":"a.txt","line":%s,"description":"%s at %s"}' \
    "$2" "$3" "$1" "$3" "$2" "$3" "$2"
}
_setup() {   # a run with three families: claude, agy, codex
  rm -rf "$TMP/run"; mkdir -p "$TMP/run"
  printf 'codex|max|xhigh|opus|both|claude+agy:high\n' > "$TMP/run/duet-setup"
  printf 'claude\nagy\ncodex\n' > "$TMP/run/legs"
  printf '900 2\n' > "$TMP/run/quota"   # Step 1 writes it: back-off seconds, the most waits
}

test_step_3_refuses_claudes_raw_angles() {
  _setup; _cut "## Step 3 — Synthesize" 1 "$TMP/s3.sh"
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/claude-angle-1.json"
  printf '[%s]' "$(_f medium 2 race)" > "$TMP/run/agy-angle-1.json"
  printf '[]' > "$TMP/run/codex.json"
  _run "$TMP/s3.sh"
  assert_exit 1 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "run Step 2e, then Step 3" "$TMP/out"
  [ ! -e "$TMP/run/verdict.json" ] && _ok || _fail "no verdict from unconsolidated Claude angles"
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/claude.json"   # Step 2e ran
  _run "$TMP/s3.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "claude=$TMP/run/claude.json" "$TMP/run/slots"
  assert_file_contains "agy=$TMP/run/agy-angle-1.json" "$TMP/run/slots" "an outside family's angles still merge mechanically"
  assert_file_not_contains "claude-angle" "$TMP/run/slots"
}

test_4c_waits_for_every_cross_leg() {
  _setup; _cut "### 4c. Collect, then re-synthesize" 1 "$TMP/c4.sh"
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/claude.json"
  printf '[%s]' "$(_f medium 2 race)" > "$TMP/run/agy.json"
  printf '[]' > "$TMP/run/codex.json"
  printf -- '--slot\nclaude=%s\n--slot\nagy=%s\n--slot\ncodex=%s\n' "$TMP/run/claude.json" "$TMP/run/agy.json" "$TMP/run/codex.json" > "$TMP/run/slots"
  _run "$TMP/c4.sh"
  assert_exit 1 "$RC" "no cross-calls list"
  assert_file_contains "run 4a first" "$TMP/out"
  printf 'agy cross\ncodex cross\n' > "$TMP/run/cross-calls"
  printf '[{"fingerprint":"a.txt:1:bug","verdict":"AGREE-MEDIUM","rationale":"yes"}]' > "$TMP/run/agy.cross.json"
  printf 'agy xhigh — ok (gemini-4-neon)\n' > "$TMP/run/agy.cross.provider"
  _run "$TMP/c4.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "WAIT: the codex cross leg is not done" "$TMP/out"
  [ ! -e "$TMP/run/verdict.json" ] && _ok || _fail "no final verdict while codex's cross leg is out"
  printf 'TIMEOUT\n' > "$TMP/run/codex.cross.failed"   # a failed leg is terminal: its targets stay solo
  _run "$TMP/c4.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "Post-cross-review verdict:" "$TMP/out"
  assert_eq "True" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["cross_review_done"])' "$TMP/run/verdict.json")"
}

test_4c_waits_out_a_cross_quota_back_off() {
  # A quota on a cross leg is not final while the step check still has a
  # back-off to give it: 4c waits. Once the waits are spent, its targets stay solo.
  _setup; _cut "### 4c. Collect, then re-synthesize" 1 "$TMP/c4.sh"
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/claude.json"
  printf '[]' > "$TMP/run/codex.json"
  printf -- '--slot\nclaude=%s\n--slot\ncodex=%s\n' "$TMP/run/claude.json" "$TMP/run/codex.json" > "$TMP/run/slots"
  printf 'codex cross\n' > "$TMP/run/cross-calls"
  printf 'QUOTA\n' > "$TMP/run/codex.cross.failed"
  _run "$TMP/c4.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "WAIT: the codex cross leg is not done" "$TMP/out" "a back-off is still due"
  [ ! -e "$TMP/run/verdict.json" ] && _ok || _fail "no final verdict while a quota back-off is due"
  printf '2\n' > "$TMP/run/cross-calls.waits"   # the step check spent both waits
  _run "$TMP/c4.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "Post-cross-review verdict:" "$TMP/out"
}

test_the_step_check_takes_a_preset_calls_list() {
  # 4c says: run the step check with CALLS="$RUN_DIR/cross-calls". Set before
  # the block, that list must hold: the first-pass list would read DONE.
  _setup; _cut "### 2d. On each notification: collect that call" 2 "$TMP/sc.sh"
  printf 'claude single\n' > "$TMP/run/calls"; printf '[]' > "$TMP/run/claude.json"
  printf 'codex cross\n' > "$TMP/run/cross-calls"; printf 'QUOTA\n' > "$TMP/run/codex.cross.failed"
  RC=0; ( export KOJI RUN_DIR="$TMP/run" CALLS="$TMP/run/cross-calls"; cd "$TMP" && bash "$TMP/sc.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "BACKOFF 1/2" "$TMP/out" "the cross list, with its quota"
  _run "$TMP/sc.sh"
  assert_file_contains "DONE: claude/single" "$TMP/out" "unset, the first-pass list"
}

test_4a_writes_the_cross_list_only_when_every_prompt_is_written() {
  # An interrupted 4a must leave no list: 4c would take part of one as all.
  _setup; _cut "### 4a. Write the cross legs" 1 "$TMP/c4a.sh"
  printf 'diff --git a/a.txt b/a.txt\n+x\n' > "$TMP/run/diff.patch"
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/agy-cross-targets.json"
  printf '[%s]' "$(_f medium 2 race)" > "$TMP/run/codex-cross-targets.json"
  mkdir "$TMP/run/codex.cross.prompt"   # its prompt cannot be written
  _run "$TMP/c4a.sh"
  assert_exit 1 "$RC" "$(cat "$TMP/out")"
  [ ! -e "$TMP/run/cross-calls" ] && _ok || _fail "no cross-calls list after a failed prompt write"
  rmdir "$TMP/run/codex.cross.prompt"
  _run "$TMP/c4a.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "agy cross
codex cross" "$(cat "$TMP/run/cross-calls")"
  [ ! -e "$TMP/run/cross-calls.tmp" ] && _ok || _fail "the temporary list is renamed, not left behind"
}
