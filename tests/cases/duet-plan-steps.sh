#!/usr/bin/env bash
# tests/cases/duet-plan-steps.sh — /duet-plan's round-2+ drafter under a Codex
# or agy lead (0.16.0): the bash script (bin/koji-plan-draft) runs
# with a fake codex on PATH. A koji-lead-exec call is read-only, so the
# script inlines the inputs and writes the reply to the round file itself.

SKILL="$KOJI/duet-plan/SKILL.md"
export KOJI_STATE_DIR="$TMP/state"

_fake() {   # _fake <reply text>: a codex that answers with the text (empty: a blank reply)
  mkdir -p "$TMP/fake"
  cat > "$TMP/fake/codex" <<FAKE
#!/usr/bin/env bash
cat > "$TMP/fake-stdin.txt"
o=""; prev=""; for a in "\$@"; do [ "\$prev" = "-o" ] && o="\$a"; prev="\$a"; done
printf '%s\n' '{"type":"thread.started","thread_id":"t-1"}'
[ -z "\$o" ] || printf '%s' '$1' > "\$o"
printf '%s\n' '{"type":"turn.completed","usage":{}}'
FAKE
  chmod +x "$TMP/fake/codex"
}
_run_dir() {
  rm -rf "$TMP/run"; mkdir -p "$TMP/run"
  printf 'codex|high|high|inherit\n' > "$TMP/run/duet-setup"
  printf '# Plan\n\nStep A.\n\nVERDICT: PARTIAL: add B\n' > "$TMP/run/round-1-codex.md"
  printf 'Step B is missing.\n\nVERDICT: PARTIAL: add B\n' > "$TMP/run/round-1-critique.md"
  printf 'codex\n' > "$TMP/run/round-1-backend.txt"
  printf 'cache plan\n' > "$TMP/run/topic.txt"
}
_draft() {   # _draft <shell> [VAR=val…]: round 2 under a Codex lead
  local sh="$1"; shift
  RC=0
  ( export PATH="$TMP/fake:$PATH" CODEX_THREAD_ID=t1
    "$sh" "$KOJI/bin/koji-plan-draft" "$TMP/run" 2 "$KOJI" ) > "$TMP/out" 2>&1 || RC=$?
}

test_the_drafter_under_a_codex_lead_writes_its_round_file_from_stdout() {
  _run_dir; _fake '## Responses

- add B: accepted

# Plan

Step A. Step B.

VERDICT: AGREE'
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    rm -f "$TMP/run/round-2-codex.md"
    _draft "$sh"
    assert_exit 0 "$RC" "$sh"
    assert_contains "Step A. Step B." "$(cat "$TMP/run/round-2-codex.md" 2>/dev/null)" "$sh: the file is the reply"
    assert_eq AGREE "$("$KOJI/bin/koji-duet-verdict" "$TMP/run/round-2-codex.md")" "$sh: the vote reads back"
    assert_file_contains "Step B is missing." "$TMP/fake-stdin.txt" "$sh: the critique is inlined"
    assert_file_contains "Step A." "$TMP/fake-stdin.txt" "$sh: the previous plan is inlined"
  done
  if [ -e "$TMP/run/round-2-claude.md" ]; then _fail "a Codex lead wrote a claude-named file"; else _ok; fi
}

test_the_drafter_inlines_the_lead_family_critic_of_a_both_round() {
  _run_dir; _fake 'x
VERDICT: AGREE'
  printf 'both\n' > "$TMP/run/round-1-backend.txt"
  printf 'Own-family note.\n\nVERDICT: PARTIAL: n\n' > "$TMP/run/round-1-codex-critique.md"
  _draft bash
  assert_exit 0 "$RC"
  assert_file_contains "Codex critic" "$TMP/fake-stdin.txt"
  assert_file_contains "Own-family note." "$TMP/fake-stdin.txt"
}

test_the_lead_family_critic_is_inlined_only_for_exactly_both() {
  local rec
  for rec in both:codex-unavailable both:claude-unavailable both:unavailable; do
    _run_dir; _fake 'x
VERDICT: AGREE'
    printf '%s\n' "$rec" > "$TMP/run/round-1-backend.txt"
    printf 'Own-family note.\n\nVERDICT: PARTIAL: n\n' > "$TMP/run/round-1-codex-critique.md"
    _draft bash
    assert_exit 0 "$RC" "$rec"
    if grep -q 'Own-family note.' "$TMP/fake-stdin.txt"; then _fail "$rec: the lead-family critic was inlined"; else _ok; fi
  done
}

test_an_empty_drafter_reply_is_refused_and_writes_nothing() {
  _run_dir; _fake ''
  _draft bash
  assert_exit 1 "$RC"
  assert_file_contains "drafter returned an empty reply" "$TMP/out"
  if [ -e "$TMP/run/round-2-codex.md" ]; then _fail "an empty reply was written"; else _ok; fi
}

test_the_drafter_block_stops_on_an_unknown_lead_and_a_missing_draft() {
  _run_dir; _fake 'x'
  RC=0; ( export PATH="$TMP/fake:$PATH" KOJI_LEAD_FAMILY=codex
    bash "$KOJI/bin/koji-plan-draft" "$TMP/run" 2 "$KOJI" ) >"$TMP/out" 2>&1 || RC=$?
  assert_exit 1 "$RC" "a bad override is an unknown lead, never claude"
  rm "$TMP/run/round-1-codex.md"
  _draft bash
  assert_exit 1 "$RC" "no previous draft"
  assert_file_contains "previous draft is missing" "$TMP/out"
}

test_the_drafter_passes_78_and_79_through_and_checks_its_usage() {
  _run_dir; _fake 'x'
  mkdir -p "$TMP/bin2"; for c in 78 79; do
    cp "$KOJI/bin/koji-plan-draft" "$TMP/bin2/"; for f in koji-lead koji-duet-setup koji-duet-verdict; do cp "$KOJI/bin/$f" "$TMP/bin2/"; done
    printf '#!/usr/bin/env bash\nexit %s\n' "$c" > "$TMP/bin2/koji-lead-exec"; chmod +x "$TMP/bin2/koji-lead-exec"
    RC=0; ( export CODEX_THREAD_ID=t1; bash "$TMP/bin2/koji-plan-draft" "$TMP/run" 2 "$KOJI" ) >"$TMP/out" 2>&1 || RC=$?
    assert_exit "$c" "$RC" "exit $c passes through"
  done
  RC=0; "$KOJI/bin/koji-plan-draft" "$TMP/run" 2 >/dev/null 2>&1 || RC=$?; assert_exit 2 "$RC" "missing arg"
  RC=0; "$KOJI/bin/koji-plan-draft" "$TMP/run" x "$KOJI" >/dev/null 2>&1 || RC=$?; assert_exit 2 "$RC" "bad round"
  RC=0; "$KOJI/bin/koji-plan-draft" "$TMP/nope" 2 "$KOJI" >/dev/null 2>&1 || RC=$?; assert_exit 2 "$RC" "bad run dir"
  rm "$TMP/run/topic.txt"
  RC=0; "$KOJI/bin/koji-plan-draft" "$TMP/run" 2 "$KOJI" >/dev/null 2>&1 || RC=$?; assert_exit 2 "$RC" "no topic"
}

test_the_skill_2d_block_calls_koji_plan_draft() {
  python3 -I - "$SKILL" "$TMP/draft.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
pos = s.index('koji-plan-draft "$RUN_DIR"')
j = s.rindex("```bash\n", 0, pos) + len("```bash\n"); k = s.index("\n```", pos)
open(sys.argv[2], "w").write(s[j:k].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/bin/koji-plan-draft", '"$STUB"') + "\n")
PY
  printf '#!/usr/bin/env bash\necho "args: $*"\n' > "$TMP/stub"; chmod +x "$TMP/stub"
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    RC=0; ( export STUB="$TMP/stub" RUN_DIR=/r ROUND=3 PROJECT_ROOT=/p; "$sh" "$TMP/draft.sh" ) >"$TMP/out" 2>&1 || RC=$?
    assert_exit 0 "$RC" "$sh"
    assert_file_contains "args: /r 3 /p" "$TMP/out" "$sh"
  done
  RC=0; ( unset ROUND; export STUB="$TMP/stub" RUN_DIR=/r PROJECT_ROOT=/p; bash "$TMP/draft.sh" ) >"$TMP/out" 2>&1 || RC=$?
  if [ "$RC" -ne 0 ]; then _ok; else _fail "an unset ROUND was not refused"; fi
}

# 0.16: a missing backend record is lost run state, never an outside-voice round.
test_2c_stops_on_a_missing_backend_record() {
  python3 -I - "$SKILL" "$TMP/2c.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
pos = s.rindex('ROUND_BACKEND=$(cat "$RUN_DIR/round-${ROUND}-backend.txt"')
j = s.rindex("```bash\n", 0, pos) + len("```bash\n"); k = s.index("\n```", pos)
open(sys.argv[2], "w").write(s[j:k].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
  _run_dir; "$KOJI/bin/koji-loop" start "$TMP/run" plan plan 3 >/dev/null
  printf 'Fine.\n\nVERDICT: AGREE\n' > "$TMP/run/round-1-critique.md"
  rm "$TMP/run/round-1-backend.txt"
  RC=0; ( export KOJI RUN_DIR="$TMP/run" CODEX_THREAD_ID=t1; bash "$TMP/2c.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 1 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "backend.txt is missing" "$TMP/out"
}

# 0.16: collection stops on a missing or empty backend record; it never reads it as an ordinary round.
test_collection_stops_on_a_missing_or_empty_backend_record() {
  python3 -I - "$SKILL" "$TMP/coll.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
pos = s.index('outside-voice state: $CRITIQUE_STATE')
j = s.rindex("```bash\n", 0, pos) + len("```bash\n"); k = s.index("\n```", pos)
open(sys.argv[2], "w").write(s[j:k].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
  _run_dir
  local C="$TMP/run/round-1-critique.md" how
  printf '0\n' > "$C.exit"; printf 'Fine.\n\nVERDICT: AGREE\n' > "$C.raw"; : > "$C.err"
  for how in missing empty; do
    if [ "$how" = missing ]; then rm -f "$TMP/run/round-1-backend.txt"; else : > "$TMP/run/round-1-backend.txt"; fi
    RC=0; ( export KOJI RUN_DIR="$TMP/run" ROUND=1; bash "$TMP/coll.sh" ) > "$TMP/out" 2>&1 || RC=$?
    assert_exit 1 "$RC" "$how: $(cat "$TMP/out")"
    assert_file_contains "backend.txt is missing or empty" "$TMP/out" "$how"
  done
}

test_step_1_saves_the_setup_unless_it_is_for_this_run_only() {
  python3 -I - "$SKILL" "$TMP/setup.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
j = s.index('KDS="${KOJI_SKILLS'); end = 'config set duet_setup "$ASKED"'; k = s.index("\n", s.index(end, j)) + 1
open(sys.argv[2], "w").write(s[j:k].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/').replace("<EFFECTIVE tuple>", "${T_TUPLE:-codex|high|high|inherit|one|auto}"))
PY
  _run_dir; local cfg="$KOJI/bin/koji-config" saved='codex|max|max|opus|both|none' sh
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    "$cfg" set duet_setup "$saved" >/dev/null
    ( export KOJI RUN_DIR="$TMP/run" T_TUPLE='codex|high|high|inherit|claude|none'; "$sh" "$TMP/setup.sh" ) 2>/dev/null; assert_exit 1 $? "$sh: the lead is Claude"
    assert_eq "$saved" "$("$cfg" get duet_setup)" "$sh: a setup that cannot run replaces nothing"
    ( export KOJI RUN_DIR="$TMP/run" SETUP_RUN_ONLY=1; "$sh" "$TMP/setup.sh" ); assert_exit 0 $? "$sh"
    assert_eq "$saved" "$("$cfg" get duet_setup)" "$sh: this run only: the saved pick stays"
    assert_eq 'codex|high|high|inherit|one|auto' "$(cat "$TMP/run/duet-setup")" "$sh: the run has its own"
    ( export KOJI RUN_DIR="$TMP/run"; "$sh" "$TMP/setup.sh" )
    assert_eq 'codex|high|high|inherit|one|auto' "$("$cfg" get duet_setup)" "$sh: an ordinary run saves it"
  done
}

test_the_deadlock_offers_one_more_round_only_at_the_limit() {
  assert_file_contains '← offered only when 2d-0 printed LIMIT' "$SKILL"
  assert_file_contains 'koji-loop grant "$RUN_DIR" plan' "$SKILL"
}
