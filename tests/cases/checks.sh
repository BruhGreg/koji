#!/usr/bin/env bash
# Exercise the actual wrap block and an optional, caller-supplied pre-push check.
CHECK="$KOJI/bin/koji-checks"
export HOME="$TMP/home" KOJI_STATE_DIR="$TMP/state"
mkdir -p "$HOME"

_checks_repo() {
  REP="$TMP/$1"
  mkdir -p "$REP"
  git -C "$REP" init -q
  git -C "$REP" config user.name fixture
  git -C "$REP" config user.email check@example.invalid
  git -C "$REP" config commit.gpgsign false
  git -C "$REP" config core.hooksPath "$TMP/empty-hooks"
}

test_companion_suggestions_cover_staged_unstaged_new_and_committed_sources() {
  _checks_repo companions
  (
    cd "$REP" || exit
    mkdir -p lib tests/cases src bin
    touch lib/cart.dart tests/cart_test.dart src/Item.swift tests/ItemTests.swift \
      'src/Big Name.ts' 'src/Big Name.spec.ts' lib/parser.py tests/test_parser.py \
      tests/cases/watch.sh tests/test_other.py tests/other.txt tests/test_removed.py
    git add -A && git commit -qm base
    echo staged > lib/cart.dart; git add lib/cart.dart && git commit -qm work
    echo Swift > src/Item.swift; git add src/Item.swift
    echo TS > 'src/Big Name.ts'; echo Python > lib/parser.py
    echo bash > bin/koji-watch
    rm tests/test_removed.py; touch src/removed.py
  )
  local out base f
  base=$(git -C "$REP" rev-parse HEAD~1)
  out=$(cd "$REP/lib" && "$CHECK" suggest "$base")
  for f in tests/cart_test.dart tests/ItemTests.swift 'src/Big Name.spec.ts' tests/test_parser.py tests/cases/watch.sh; do
    assert_contains "$f" "$out"
  done
  assert_not_contains test_other "$out"
  assert_not_contains test_removed "$out"
  out=$(cd "$REP" && "$CHECK" suggest)
  assert_not_contains cart_test "$out" 'without a session marker, scope starts at HEAD'
  assert_contains ItemTests "$out"
  assert_eq 'src/Item.swift' "$(git -C "$REP" diff --cached --name-only)" 'suggest does not stage'
}

test_companion_suggestions_handle_first_commit_and_output_limit() {
  _checks_repo empty
  local i out
  mkdir -p "$REP/tests"
  for i in {1..13}; do touch "$REP/item$i.go" "$REP/tests/item${i}_test.go"; done
  git -C "$REP" add .
  out=$(cd "$REP" && "$CHECK" suggest --bad-ref)
  assert_contains 'Suggested companion tests' "$out"
  assert_contains '+3 more' "$out"
  git -C "$REP" commit -qm base
  echo edited > "$REP/tests/item1_test.go"
  assert_eq "" "$(cd "$REP" && "$CHECK" suggest)" 'only test files changed'
}

_gate_setup() {
  _checks_repo "$1"
  export KOJI_TEST_CALL_LOG="$TMP/calls-$1"
  CMD='FIXTURE_CHECK=never-persist-this-value ./verify'
  printf 'wrap:\n  commit_gate: "%s"\n' "$CMD" > "$REP/.koji.yaml"
  cat > "$REP/verify" <<'SH'
#!/bin/sh
echo ran >> "$KOJI_TEST_CALL_LOG"
echo hello
exit "${CHECK_EXIT:-0}"
SH
  chmod +x "$REP/verify"
  git -C "$REP" add -A
  python3 -I - "$KOJI/wrap/SKILL.md" "$TMP/gate.sh" <<'PY'
import sys, textwrap
s = open(sys.argv[1], encoding="utf-8").read()
pos = s.index('GATE_EXIT=$?')
i = s.rindex('''```bash\n''',0,pos) + len('''```bash\n''')
j = s.index('''```''',pos)
block = textwrap.dedent(s[i:j]).replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/')
open(sys.argv[2], 'w').write(block)
PY
}

test_gate_reports_duplicate_check_across_commit_without_skipping() {
  local shell out tree rc
  for shell in bash zsh; do
    command -v "$shell" >/dev/null || continue
    _gate_setup "g-$shell"
    tree=$(git -C "$REP" write-tree)
    out=$(cd "$REP" && "$shell" "$TMP/gate.sh" 2>&1)
    assert_contains "index tree $tree" "$out" "$shell records staged tree"
    assert_contains 'ms · exit 0' "$out"
    assert_contains 'Gate exit: 0 | gate modified tracked files: no' "$out"
    assert_not_contains 'repeated' "$out" 'unrelated checkouts have separate history'
    assert_not_contains 'never-persist' "$out" 'the check command is private'
    git -C "$REP" commit -qm staged
    rc=0
    out=$(cd "$REP" && CHECK_EXIT=14 "$CHECK" pre-push "$CMD" 2>&1) || rc=$?
    assert_exit 14 "$rc"
    assert_contains hello "$out" 'command output forwarded'
    assert_contains 'repeated wrap (' "$out"
    assert_contains 'ms, exit 0)' "$out"
    assert_contains "index tree $tree" "$out"
    assert_eq 2 "$(wc -l < "$KOJI_TEST_CALL_LOG" | tr -d ' ')" "both commands ran"
    out=$(cd "$REP" && CHECK_EXIT=9 "$shell" "$TMP/gate.sh" 2>&1)
    assert_contains 'repeated pre-push (' "$out"
    assert_contains 'ms, exit 14)' "$out"
    assert_contains 'Gate exit: 9' "$out" 'gate failure survives timing output'
    assert_not_contains 'never-persist' "$(cat "$KOJI_STATE_DIR"/checks/*.json)"
  done
}

test_timing_never_claims_different_inputs_are_repeated() {
  _gate_setup differences
  local out rc
  (cd "$REP" && "$CHECK" pre-push "$CMD") >/dev/null 2>&1
  out=$(cd "$REP" && "$CHECK" pre-push ./verify 2>&1)
  assert_not_contains 'repeated' "$out" 'different command'
  echo new > "$REP/change"
  out=$(cd "$REP" && "$CHECK" pre-push "$CMD" 2>&1)
  assert_contains 'comparison skipped' "$out" 'unstaged new file'
  git -C "$REP" add change
  out=$(cd "$REP" && "$CHECK" pre-push "$CMD" 2>&1)
  assert_not_contains 'repeated' "$out" 'different tree'
  echo edit >> "$REP/change"
  out=$(cd "$REP" && "$CHECK" pre-push "$CMD" 2>&1)
  assert_contains 'comparison skipped' "$out" 'unstaged tracked change'
  git -C "$REP" add change
  out=$(cd "$REP" && "$CHECK" pre-push 'echo mutation >> change' 2>&1)
  assert_contains 'comparison skipped' "$out" 'command changed the worktree'
  git -C "$REP" add change
  : > "$TMP/file-state"
  rc=0
  out=$(cd "$REP" && KOJI_STATE_DIR="$TMP/file-state" CHECK_EXIT=19 "$CHECK" pre-push "$CMD" 2>&1) || rc=$?
  assert_exit 19 "$rc" 'unwritable timing history cannot mask a failure'
  assert_contains hello "$out"
  out=$(cd "$REP" && printf 'refs/heads/topic\n' | "$CHECK" pre-push 'cat' 2>&1)
  assert_contains 'refs/heads/topic' "$out" 'forward hook stdin to the command'
}

test_gate_sees_a_file_staged_while_it_runs() {
  local out
  _gate_setup staged
  printf '#!/bin/sh\necho later > late; git add late\n' > "$REP/verify"
  out=$(cd "$REP" && bash "$TMP/gate.sh" 2>&1); assert_contains "Gate exit: 0 | gate modified tracked files: yes" "$out"
  out=$(cd "$TMP" && PROJECT_ROOT="$TMP" WRAP_COMMIT_GATE_TIMEOUT=9 KOJI="$TMP/none" bash "$TMP/gate.sh" 2>&1); assert_exit 1 $?; assert_contains "Gate exit: 1" "$out"; assert_not_contains "Commit gate: none" "$out" "no settings is not 'no gate'"
}
