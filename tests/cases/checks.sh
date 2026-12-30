#!/usr/bin/env bash
# The commit gate of /wrap, the pre-push check, and the companion suggestions.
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
}

_gate() { out=$(cd "$REP" && env "$@" "$CHECK" gate 2>&1); rc=$?; last=$(printf '%s\n' "$out" | tail -n 1); }   # sets out, rc, last
_conf() { printf 'wrap:\n' > "$REP/.koji.yaml"; printf '  %s\n' "$@" >> "$REP/.koji.yaml"; }

test_gate_reports_duplicate_check_across_commit_without_skipping() {
  local out tree rc last
  _gate_setup repeat
  tree=$(git -C "$REP" write-tree)
  _gate; assert_exit 0 "$rc"; assert_eq 'Commit gate: pass' "$last"
  assert_contains "index tree $tree" "$out" "records the staged tree"
  assert_contains 'ms · exit 0' "$out"
  assert_not_contains 'repeated' "$out" 'unrelated checkouts have separate history'
  assert_not_contains 'never-persist' "$out" 'the check command is private'
  assert_not_contains hello "$out" 'a gate that passes shows no log'
  git -C "$REP" commit -qm staged
  rc=0
  out=$(cd "$REP" && CHECK_EXIT=14 "$CHECK" pre-push "$CMD" 2>&1) || rc=$?
  assert_exit 14 "$rc"
  assert_contains hello "$out" 'command output forwarded'
  assert_contains 'repeated wrap (' "$out"
  assert_contains 'ms, exit 0)' "$out"
  assert_contains "index tree $tree" "$out"
  assert_eq 2 "$(wc -l < "$KOJI_TEST_CALL_LOG" | tr -d ' ')" "both commands ran"
  _gate CHECK_EXIT=9
  assert_contains 'repeated pre-push (' "$out"
  assert_contains 'ms, exit 14)' "$out"
  assert_exit 1 "$rc"; assert_eq 'Commit gate: FAILED — exit 9' "$last" 'gate failure survives timing output'
  assert_contains hello "$out" 'a failed gate shows its log'
  assert_not_contains 'never-persist' "$(cat "$KOJI_STATE_DIR"/checks/*.json)"
}

test_gate_resolves_none_auto_and_a_command() {
  local out rc last; _checks_repo resolve; mkdir -p "$TMP/npm"
  printf '#!/bin/sh\necho "npm $*" > "%s"\n' "$TMP/npm.log" > "$TMP/npm/npm"; chmod +x "$TMP/npm/npm"
  _gate PATH="$TMP/npm:$PATH"; assert_exit 0 "$rc"; assert_eq 'Commit gate: none' "$last" "auto, no package.json"
  printf '{"scripts":{"lint":"x --fix"}}\n' > "$REP/package.json"
  _gate PATH="$TMP/npm:$PATH"; assert_eq 'Commit gate: none' "$last" "a lint script that may fix files is no gate"
  printf '{"scripts":{"lint:check":"x"}}\n' > "$REP/package.json"
  _gate PATH="$TMP/npm:$PATH"; assert_eq 'Commit gate: pass' "$last"; assert_eq "npm run lint:check" "$(cat "$TMP/npm.log")"
  _conf 'commit_gate: none'; _gate; assert_eq 'Commit gate: none' "$last"; assert_exit 0 "$rc"
  _conf 'commit_gate: pwd > where; test -f package.json'; mkdir -p "$REP/sub"
  out=$(cd "$REP/sub" && "$CHECK" gate 2>&1); assert_exit 0 $? "$out"; [ -f "$REP/where" ]; assert_exit 0 $? "the gate runs in the project folder"
}

test_gate_leaves_a_missing_tool_to_the_lead() {
  local out rc last; _checks_repo missing
  _conf 'commit_gate: no-such-linter-here'; _gate
  assert_exit 1 "$rc"; assert_eq 'Commit gate: FAILED — exit 127' "$last"; assert_contains "no-such-linter-here" "$out" "the lead can see why"
  # A Node gate without node_modules can find real errors.
  echo '{}' > "$REP/package.json"; _conf 'commit_gate: node() { echo "SyntaxError: x"; return 1; }; node --check a.js'; _gate
  assert_exit 1 "$rc"; assert_eq 'Commit gate: FAILED — exit 1' "$last"
}

test_gate_says_how_much_of_the_output_it_shows() {
  local out rc last; _checks_repo long
  _conf 'commit_gate: echo "a.js:1 real error"; seq 1 39; exit 1'; _gate; assert_contains '--- output of the gate (exit 1): all' "$out"; assert_contains 'real error' "$out"
  _conf 'commit_gate: echo "a.js:1 real error"; seq 1 40; exit 1'; _gate; assert_contains '--- output of the gate (exit 1): the last 40 lines' "$out"
  _conf 'commit_gate: echo "a.js:1 real error"; seq 1 39; printf "no newline"; exit 1'; _gate; assert_contains '--- output of the gate (exit 1): the last 40 lines' "$out" "41 lines, the last one open"
  assert_eq 'Commit gate: FAILED — exit 1' "$last"
}

test_gate_fails_when_git_cannot_read_the_tree() {
  local out rc last; _checks_repo badgit; mkdir -p "$TMP/badgit-bin"
  printf '#!/bin/sh\ncase " $* " in *" diff --binary "*) exit 128 ;; esac\nexec %s "$@"\n' "$(command -v git)" > "$TMP/badgit-bin/git"; chmod +x "$TMP/badgit-bin/git"
  _conf 'commit_gate: echo ran > ran'; _gate PATH="$TMP/badgit-bin:$PATH"
  assert_exit 1 "$rc"; assert_contains 'Commit gate: FAILED — git cannot read' "$last"; [ ! -e "$REP/ran" ]; assert_exit 0 $? "the gate did not start"
  _conf 'commit_gate: echo broken > .git/index'; echo a > "$REP/a"; git -C "$REP" add a; _gate; assert_exit 1 "$rc"; assert_contains 'Commit gate: FAILED — git cannot read' "$last" "nor after the gate"
}

test_gate_says_changed_and_stages_nothing() {
  local out rc last; _checks_repo fmt
  printf 'bad\n' > "$REP/code"; printf 'x\n' > "$REP/gone"; printf 'doc\n' > "$REP/doc"
  _conf 'commit_gate: if grep -q bad code; then echo good > code; exit 1; fi'
  git -C "$REP" add -A; git -C "$REP" commit -qm one
  printf 'bad 2\n' > "$REP/code"; git -C "$REP" add code; git -C "$REP" rm -q gone; printf 'more\n' >> "$REP/doc"
  # A fixer that exits 1 after its edit, as pre-commit does.
  _gate; assert_exit 1 "$rc"; assert_contains 'Commit gate: CHANGED — ' "$last"; assert_contains 'exit 1' "$last"
  assert_eq "bad 2" "$(git -C "$REP" show :code)" "the script stages nothing"
  git -C "$REP" add code; _gate; assert_eq 'Commit gate: pass' "$last" "after the lead staged the edit"
  assert_eq "code gone" "$(git -C "$REP" diff --cached --name-only | tr '\n' ' ' | sed 's/ $//')" "the unstaged doc stays out"
  _conf 'commit_gate: echo y >> code'; git -C "$REP" add .koji.yaml; _gate; assert_contains 'Commit gate: CHANGED — ' "$last" "exit 0 and an edit is no pass"
  _conf 'commit_gate: touch .cache-of-a-linter'; git -C "$REP" add .koji.yaml code; _gate; assert_eq 'Commit gate: pass' "$last" "an untracked cache is no change"
}

test_gate_sees_a_file_staged_while_it_runs() {
  local out rc last
  _gate_setup staged
  printf '#!/bin/sh\necho later > late; git add late\n' > "$REP/verify"
  _gate; assert_exit 1 "$rc"; assert_contains 'Commit gate: CHANGED — ' "$last"
}

test_gate_fails_without_the_projects_settings() {
  local out rc last; _checks_repo nosettings; mkdir -p "$TMP/broken"
  cp "$KOJI"/bin/koji-* "$TMP/broken/"; printf '#!/bin/sh\nexit 3\n' > "$TMP/broken/koji-detect"
  out=$(cd "$REP" && "$TMP/broken/koji-checks" gate 2>&1); rc=$?
  assert_exit 1 "$rc"; assert_contains 'Commit gate: FAILED — koji cannot read' "$(printf '%s\n' "$out" | tail -n 1)"
  assert_not_contains "Commit gate: none" "$out" "no settings is not 'no gate'"
}

test_gate_that_times_out_fails_and_names_the_worktrees_inside_the_project() {
  local out rc last; _checks_repo slow; REP=$(cd "$REP" && git rev-parse --show-toplevel)
  echo a > "$REP/a"; git -C "$REP" add a; git -C "$REP" commit -qm one
  git -C "$REP" worktree add -q "$REP/.wt/gone" -b gone; rm -rf "$REP/.wt/gone"
  git -C "$REP" worktree add -q "$REP/.wt/in side" -b inside; git -C "$REP" worktree add -q "$REP/.wt/two" -b two; git -C "$REP" worktree add -q "$TMP/slow-outside" -b outside
  # It printed the text of a missing module and changed a file: the deadline still decides.
  _conf 'commit_gate: echo "Cannot find module x"; echo b > a; sleep 20' 'commit_gate_timeout: 1'; _gate
  assert_exit 1 "$rc"; assert_eq 'Commit gate: FAILED — timed out after 1s' "$last"; assert_contains "Cannot find module x" "$out"
  assert_contains "inside the project, so the gate may scan it too: $REP/.wt/in side" "$out"
  assert_eq 1 "$(printf '%s\n' "$out" | grep -c "Exclude it in the gate's own ignore list, or move it out of the project")" "what to do about it, once"
  assert_not_contains ".wt/gone" "$out" "its folder is gone"; assert_not_contains "slow-outside" "$out"
  _conf 'commit_gate: exit 1'; _gate; assert_not_contains "scan it too" "$out" "only for a timeout"
}

test_gate_tells_its_supervisor_from_a_command_that_exits_125() {
  local out rc last; _checks_repo super
  _conf 'commit_gate: exit 125'; _gate; assert_exit 1 "$rc"; assert_eq 'Commit gate: FAILED — exit 125' "$last"
  _conf 'commit_gate: echo "koji-timeout: an inner one"; echo "a.js:1 real error"; exit 125'; _gate; assert_exit 1 "$rc" "it ran"; assert_eq 'Commit gate: FAILED — exit 125' "$last"
  _conf 'commit_gate: exit 0'; _gate TMPDIR="$TMP/no-such-folder"
  assert_exit 0 "$rc" "$out"; assert_contains 'Commit gate: skipped — ' "$last" "no temp folder"
}

test_gate_does_not_wait_for_a_server_it_left_behind_and_keeps_no_log() {
  local out rc last t; _checks_repo server; mkdir -p "$TMP/gtmp"
  _conf "commit_gate: perl -MPOSIX -e 'fork and exit; POSIX::setsid(); sleep 15'; echo linted"
  t=$SECONDS; _gate TMPDIR="$TMP/gtmp"; assert_eq 'Commit gate: pass' "$last"; [ $((SECONDS - t)) -lt 12 ]; assert_exit 0 $? "took $((SECONDS - t)) s"
  assert_eq "" "$(ls "$TMP/gtmp")" "its temp files are gone"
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
