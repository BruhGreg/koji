#!/usr/bin/env bash
# tests/cases/duet-plan-pair-2c.sh — /duet-plan's consensus check (2c) with the
# second outside critic, run from the skill's own text: the bash block is cut
# out of duet-plan/SKILL.md, so the test exercises exactly what an agent runs.

SKILL="$KOJI/duet-plan/SKILL.md"
PAIR="$KOJI/bin/koji-plan-pair"

_block() {   # 2c's bash block → $TMP/2c.sh, its helpers pointed at this checkout
  python3 -I - "$SKILL" "$TMP/2c.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index("#### 2c. Check consensus"); j = s.index("```bash", i) + len("```bash\n"); k = s.index("\n```", j)
open(sys.argv[2], "w").write(s[j:k].replace("~/.claude/skills/koji/", '"$KOJI"/') + "\n")
PY
}
_round() {   # _round <strategy> <backend record> — round 1 drafted (AGREE), pair mode on with codex
  rm -rf "$TMP/r"; mkdir -p "$TMP/r/outside2"
  printf '%s|high|high|inherit\n' "$1" > "$TMP/r/duet-setup"
  printf 'codex\n' > "$TMP/r/outside-pair"
  printf '%s\n' "$2" > "$TMP/r/round-1-backend.txt"
  printf '# Plan\n\nSteps.\n\nVERDICT: AGREE\n' > "$TMP/r/round-1-claude.md"
  "$KOJI/bin/koji-loop" start "$TMP/r" plan plan
  _block
}
_at_round() {   # _at_round <n> — the loop and this round's files at round <n>
  local i=1; while [ "$i" -lt "$1" ]; do "$KOJI/bin/koji-loop" next "$TMP/r" plan >/dev/null; i=$((i+1)); done
  for x in claude.md backend.txt pair.txt; do [ -f "$TMP/r/round-1-$x" ] && cp "$TMP/r/round-1-$x" "$TMP/r/round-$1-$x"; done
  for x in codex.md codex.md.provider codex.md.prompt codex.md.exit; do [ -f "$TMP/r/round-1-$x" ] && cp "$TMP/r/round-1-$x" "$TMP/r/round-$1-$x"; done
}
_main() {   # _main <verdict> — the main slot answered (agy), with <verdict>
  printf 'Critique.\n\nVERDICT: %s\n' "$1" > "$TMP/r/round-1-codex.md"
  printf 'agy high — ok\n' > "$TMP/r/round-1-codex.md.provider"
  printf 'prompt\n' > "$TMP/r/round-1-codex.md.prompt"
  printf '0\n' > "$TMP/r/round-1-codex.md.exit"
}
_second() {   # _second <pair record> [verdict] — the second critic's state
  printf '%s\n' "$1" > "$TMP/r/round-1-pair.txt"
  [ -z "${2:-}" ] || printf 'Second view.\n\nVERDICT: %s\n' "$2" > "$TMP/r/outside2/round-1.md"
}
_2c() {
  RC=0
  ( export KOJI RUN_DIR="$TMP/r"
    bash "$TMP/2c.sh" ) > "$TMP/out" 2>&1 || RC=$?
}

test_2c_waits_for_a_pending_second_critic() {
  _round codex codex; _main AGREE; _second pending
  _2c
  assert_exit 2 "$RC"
  assert_file_contains "2c not ready: the second outside critic is PENDING" "$TMP/out"
  assert_file_not_contains "CONSENSUS REACHED" "$TMP/out"
}

test_a_counted_disagreement_blocks_consensus() {
  _round codex codex; _main AGREE; _second "counted codex" DISAGREE
  _2c
  assert_exit 0 "$RC"
  assert_file_contains "outside-2=DISAGREE" "$TMP/out"
  assert_file_not_contains "CONSENSUS REACHED" "$TMP/out"
}

test_a_skipped_second_critic_does_not_block() {
  _round codex codex; _main AGREE; _second "skipped — codex QUOTA"
  _2c
  assert_file_contains "outside-2=AGREE" "$TMP/out"
  assert_file_contains "CONSENSUS REACHED at round 1" "$TMP/out"
}

test_a_counted_agreement_joins_the_lock() {
  _round codex codex; _main AGREE; _second "counted codex" AGREE
  _2c
  assert_file_contains "CONSENSUS REACHED at round 1" "$TMP/out"
}

test_a_claude_round_reaches_the_lock_gate() {
  # claude-then-codex: an ordinary round launches no outside voice, so there is
  # nothing to wait for — the round goes to its gate, never PENDING forever.
  _round claude-then-codex claude
  printf 'Fine.\n\nVERDICT: AGREE\n' > "$TMP/r/round-1-codex.md"   # the Claude critic in the slot
  _2c
  assert_file_not_contains "not ready" "$TMP/out"
  assert_file_contains "running the outside-voice lock gate" "$TMP/out"
  assert_eq "claude+codex-final" "$(cat "$TMP/r/round-1-backend.txt")"
}

test_a_gate_retry_keeps_a_counted_disagreement() {
  # The second critic disagreed at the gate; the main slot hit QUOTA and is
  # retried. begin keeps the counted DISAGREE, so the retried round cannot lock.
  _round claude-then-codex "claude+codex-final"; _main AGREE; _second "counted codex" DISAGREE
  local rc=0; "$PAIR" begin "$TMP/r" 1 >/dev/null || rc=$?
  assert_exit 1 "$rc" "the main slot only"
  _main AGREE   # the retried main slot agrees
  _2c
  assert_file_contains "outside-2=DISAGREE" "$TMP/out"
  assert_file_not_contains "CONSENSUS REACHED" "$TMP/out"
}

test_the_second_block_never_dispatches_without_a_draft() {
  # Cut 2b's second block out of SKILL.md: with no round draft it aborts (79)
  # before any provider is called.
  python3 -I - "$SKILL" "$TMP/second.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index("2. **The second block**"); j = s.index("```bash", i) + len("```bash\n"); k = s.index("\n   ```", j)
block = "\n".join(l[3:] if l.startswith("   ") else l for l in s[j:k].split("\n"))
open(sys.argv[2], "w").write(block.replace("~/.claude/skills/koji/", '"$KOJI"/') + "\n")
PY
  rm -rf "$TMP/r"; mkdir -p "$TMP/r/outside2"; printf 'codex\n' > "$TMP/r/outside-pair"
  local rc=0
  ( export KOJI RUN_DIR="$TMP/r" PROJECT_ROOT="$TMP" ROUND=1; bash "$TMP/second.sh" ) > "$TMP/out" 2>&1 || rc=$?
  assert_eq 79 "$(cat "$TMP/r/outside2/round-1.md.exit" 2>/dev/null)" "aborted with 79"
  assert_file_contains "plan draft missing or empty" "$TMP/out"
  if [ -e "$TMP/r/outside2/round-1.md.provider" ]; then _fail "a provider was called"; else _ok; fi
}

test_a_critic_partial_blocks_before_round_3() {
  _round codex codex; _main "PARTIAL: tighten the wording of step 2"; _second skipped
  _at_round 2
  _2c
  assert_file_not_contains "CONSENSUS REACHED" "$TMP/out" "round 2: a PARTIAL still loops"
}

test_a_critic_partial_locks_from_round_3() {
  _round codex codex; _main "PARTIAL: tighten the wording of step 2"; _second skipped
  _at_round 3
  _2c
  assert_file_contains "CONSENSUS REACHED at round 3" "$TMP/out" "round 3: the PARTIAL is a note"
}

test_a_disagree_never_locks() {
  _round codex codex; _main "DISAGREE: step 2 drops data"; _second skipped
  _at_round 4
  _2c
  assert_file_not_contains "CONSENSUS REACHED" "$TMP/out"
}

test_the_drafter_must_agree_even_past_the_bar() {
  _round codex codex; _main AGREE; _second skipped
  printf '# Plan\n\nVERDICT: PARTIAL: unsure about step 3\n' > "$TMP/r/round-1-claude.md"
  _at_round 3
  _2c
  assert_file_not_contains "CONSENSUS REACHED" "$TMP/out"
}
