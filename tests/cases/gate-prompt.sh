#!/usr/bin/env bash
# tests/cases/gate-prompt.sh — koji-gate-prompt builds one gate review prompt
# from the run folder's files, in one pass.

GP="$KOJI/bin/koji-gate-prompt"

_run_dir() {   # a run folder with a phase file and a patch for gate g1, attempt 0
  R="$TMP/run"; rm -rf "$R"; mkdir -p "$R"
  printf 'Build the parser.\n' > "$R/gate-g1-phase.md"
  printf 'diff --git a/src/p.c b/src/p.c\n+int parse(void) { return 0; } /* {phase_text} {diff} */\n' > "$R/diff-g1-attempt-0.patch"
}
_gp() { RC=0; "$GP" "$TMP/run" g1 "${1:-0}" "parser" > "$TMP/out" 2>&1 || RC=$?; }

test_external_prompt_distinguishes_line_endings() {
  local ep="$KOJI/bin/koji-extra-paths" outside prefix prompt diff
  _run_dir
  prefix="$R/gate-g1"; prompt="$R/prompt-g1-attempt-0.txt"
  diff="$R/diff-g1-attempt-0.patch"
  outside="$(cd "$TMP" && pwd -P)/outside"
  printf '%s\n' "$outside" > "$prefix-extra-paths"
  printf 'before\n' > "$outside"
  "$ep" start "$prefix" || { _fail baseline; return; }
  printf 'updated\n' > "$outside"
  "$ep" diff "$prefix" 0 > "$diff"; _gp
  assert_exit 0 "$RC" 'first prompt'
  cp "$prompt" "$TMP/first"
  printf 'updated\r\n' > "$outside"
  "$ep" diff "$prefix" 0 > "$diff"; _gp
  assert_exit 0 "$RC" 'second prompt'
  assert_file_contains '+updated\r' "$prompt"
  assert_file_contains 'External snapshot SHA-256' "$prompt"
  cmp -s "$TMP/first" "$prompt"
  assert_exit 1 $? 'a new external snapshot cannot replay the prior approval'
  printf '[{"description":"check newlines"}]' > "$prefix-attempt-0-agy-cross-targets.json"
  "$GP" "$R" g1 0 parser --cross agy || { _fail cross; return; }
  assert_file_contains "$(grep 'External snapshot SHA-256' "$prompt")" "$prefix-attempt-0-agy.cross.prompt"
  assert_file_contains '+updated\r' "$prefix-attempt-0-agy.cross.prompt"
}

test_fills_every_placeholder_from_files() {
  _run_dir; _gp
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  P="$TMP/run/prompt-g1-attempt-0.txt"
  assert_file_contains 'The phase is named: "parser".' "$P"
  assert_file_contains "Build the parser." "$P"
  assert_file_contains "KNOWN ISSUES: (none)" "$P"
  assert_file_contains "IMPLEMENTER'S NOTE: (none)" "$P"
  assert_file_contains '/* {phase_text} {diff} */' "$P" "placeholder text inside the diff is not filled again"
  assert_file_not_contains "FIX REVIEW." "$P"
  assert_file_not_contains "{known_issues}" "$P"
  assert_file_not_contains "{implementer_note}" "$P"
}

test_known_issues_and_the_note_appear() {
  _run_dir
  printf 'KNOWN ISSUES:\n- the cache is cold on start\n' > "$TMP/run/known-issues.md"
  printf 'Never executed: src/p.c (needs the device)\n' > "$TMP/run/gate-g1-note.md"
  _gp
  P="$TMP/run/prompt-g1-attempt-0.txt"
  assert_file_contains "the cache is cold on start" "$P"
  assert_file_contains "IMPLEMENTER'S NOTE (the implementer's own words" "$P"
  assert_file_contains "Never executed: src/p.c" "$P"
}

test_a_fix_review_lists_the_findings_with_severity() {
  _run_dir
  printf 'tree head\n' > "$TMP/run/gate-g1-attempt-1.base"
  cp "$TMP/run/diff-g1-attempt-0.patch" "$TMP/run/diff-g1-attempt-1.patch"
  printf '[{"severity":"high","file":"src/p.c","line":1,"category":"correctness","description":"returns 0 on error"},{"severity":"medium","file":"src/p.c","line":1,"category":"style","description":"comment names the plan"}]' \
    > "$TMP/run/gate-g1-attempt-1.prior.json"
  _gp 1
  P="$TMP/run/prompt-g1-attempt-1.txt"
  assert_file_contains "FIX REVIEW." "$P"
  assert_file_contains "FINDINGS TO FIX:" "$P"
  assert_file_contains "- [high] src/p.c:1:correctness: returns 0 on error" "$P"
  assert_file_contains "- [medium] src/p.c:1:style: comment names the plan" "$P"
  assert_file_not_contains "appends this section" "$P" "the note to maintainers stays out"
  assert_file_not_contains "  ARBITER:" "$P" "no arbiter ruled here"
  rm "$TMP/run/gate-g1-attempt-1.prior.json"; _gp 1
  assert_exit 1 "$RC" "a fix review with no list stops"
}

test_a_fix_review_shows_the_ruling_that_the_fix_follows() {
  _run_dir
  printf 'tree head\n' > "$TMP/run/gate-g1-attempt-1.base"
  cp "$TMP/run/diff-g1-attempt-0.patch" "$TMP/run/diff-g1-attempt-1.patch"
  cat > "$TMP/run/gate-g1-attempt-1.prior.json" <<'JSON'
[{"severity":"high","file":"a.js","line":1,"category":"logic","description":"one","ruling":"fix","reason":"the binding is read aloud","fix":"Add the label.\n- Keep the disabled binding.\n"},
 {"severity":"high","file":"a.js","line":2,"category":"logic","description":"two","ruling":"accept","reason":"flaky","fix":""},
 {"severity":"high","file":"a.js","line":3,"category":"logic","description":"three"}]
JSON
  _gp 1; P="$TMP/run/prompt-g1-attempt-1.txt"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  # A ruling that Step 3c did not take (`accept` on a finding still in the list) is not shown.
  assert_eq '- [high] a.js:1:logic: one
  ARBITER: Add the label.
    - Keep the disabled binding.
  Reason: the binding is read aloud
- [high] a.js:2:logic: two
- [high] a.js:3:logic: three' "$(sed -n '/^FINDINGS TO FIX:/,$p' "$P" | sed 1d)"
}

test_stops_without_a_phase_file_or_a_patch() {
  _run_dir; : > "$TMP/run/gate-g1-phase.md"; _gp
  assert_exit 1 "$RC"; assert_file_contains "missing or empty" "$TMP/out"
  [ ! -e "$TMP/run/prompt-g1-attempt-0.txt" ]; assert_exit 0 $? "nothing is written"
  _run_dir; rm "$TMP/run/diff-g1-attempt-0.patch"; _gp
  assert_exit 1 "$RC"; assert_file_contains "diff-g1-attempt-0.patch is missing" "$TMP/out"
}

test_warns_on_an_empty_or_docs_only_patch() {
  _run_dir; : > "$TMP/run/diff-g1-attempt-0.patch"; _gp
  assert_exit 0 "$RC"; assert_file_contains "the diff under review is empty" "$TMP/out"
  _run_dir; printf 'diff --git a/docs/a.md b/docs/a.md\n+x\ndiff --git a/README.md b/README.md\n+y\n' > "$TMP/run/diff-g1-attempt-0.patch"; _gp
  assert_exit 0 "$RC"; assert_file_contains "touches docs only (2 file(s))" "$TMP/out"
  _run_dir; _gp
  assert_file_not_contains "⚠" "$TMP/out" "a code diff gives no warning"
}

test_the_size_of_the_prompt_is_printed() {
  _run_dir; _gp
  assert_file_contains "gate parser: the prompt is " "$TMP/out"
  python3 -c 'print("+" + "x" * 400000)' >> "$R/diff-g1-attempt-0.patch"; _gp
  assert_exit 0 "$RC"; assert_file_contains "the prompt is 40" "$TMP/out"
  assert_file_not_contains "⚠" "$TMP/out" "a big gate is normal: no warning"
}

test_a_patch_without_a_b_prefixes_is_not_called_empty() {
  _run_dir; printf 'diff --git README.md README.md\n+x\n' > "$TMP/run/diff-g1-attempt-0.patch"; _gp
  assert_exit 0 "$RC"
  assert_file_not_contains "is empty" "$TMP/out" "a noprefix patch has content"
  assert_file_not_contains "docs only" "$TMP/out" "no docs-only claim when a path could not be read"
}

test_a_cross_prompt_holds_the_targets_the_diff_and_known_issues() {
  _run_dir
  printf 'KNOWN ISSUES:\n- the cache is cold on start\n' > "$TMP/run/known-issues.md"
  printf '[{"severity":"medium","file":"src/p.c","line":1,"category":"correctness","description":"never parses"}]' \
    > "$TMP/run/gate-g1-attempt-0-agy-cross-targets.json"
  RC=0; "$GP" "$TMP/run" g1 0 parser --cross agy > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  P="$TMP/run/gate-g1-attempt-0-agy.cross.prompt"
  assert_file_contains 'named "parser"' "$P"
  assert_file_contains '"description": "never parses"' "$P"
  assert_file_contains "the cache is cold on start" "$P"
  assert_file_contains '/* {phase_text} {diff} */' "$P" "the diff is inline, never filled again"
  assert_file_contains "NEEDS-MORE-CONTEXT" "$P"
  [ ! -e "$TMP/run/prompt-g1-attempt-0.txt" ]; assert_exit 0 $? "the gate prompt is not touched"
  [ ! -e "$TMP/run/gate-g1-attempt-0-agy.cross.patch" ]; assert_exit 0 $? "a small patch is not cut"
  local patch="$TMP/run/diff-g1-attempt-0.patch"; cp "$patch" "$TMP/small"
  python3 -c 'print("diff --git a/other b/other\n--- a/other\n+++ b/other\n@@ -0,0 +1 @@\n" + ("+" + "x" * 98 + "\n") * 3100, end="")' >> "$patch"
  printf '[{"severity":"medium","file":"other","line":1,"category":"bug","description":"d"}]' > "$TMP/run/gate-g1-attempt-0-agy-cross-targets.json"
  RC=0; "$GP" "$TMP/run" g1 0 parser --cross agy > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "THIS DIFF IS CUT" "$P"; assert_file_not_contains '/* {phase_text} {diff} */' "$P" "the other file is not shown"
  assert_file_contains "M src/p.c" "$P" "but it is listed"
  cp "$TMP/small" "$patch"
  printf '[]' > "$TMP/run/gate-g1-attempt-0-agy-cross-targets.json"; rm "$P"
  RC=0; "$GP" "$TMP/run" g1 0 parser --cross agy > "$TMP/out" 2>&1 || RC=$?
  assert_exit 1 "$RC"; assert_file_contains "a cross-review of nothing" "$TMP/out"
  [ ! -e "$P" ]; assert_exit 0 $? "nothing is written for empty targets"
  # 0.16: the six family names are accepted (a Codex lead's own checker is `codex`)
  local f
  for f in claude claude-b agy-b codex codex-b; do
    printf '[{"severity":"medium","file":"s.c","line":1,"category":"bug","description":"d"}]' > "$TMP/run/gate-g1-attempt-0-$f-cross-targets.json"
    RC=0; "$GP" "$TMP/run" g1 0 parser --cross "$f" > /dev/null 2>&1 || RC=$?
    assert_exit 0 "$RC" "--cross $f"
    [ -s "$TMP/run/gate-g1-attempt-0-$f.cross.prompt" ] && _ok || _fail "--cross $f wrote no prompt"
  done
  RC=0; "$GP" "$TMP/run" g1 0 parser --cross gemini > /dev/null 2>&1 || RC=$?
  assert_exit 2 "$RC" "a family the gate does not have"
}

_RULES='PROJECT RULES (the owner'"'"'s standing rules; a finding that asks for what a rule forbids is a false positive):
- never add a lockfile'

test_rules_ride_after_known_issues_and_before_the_note_and_the_diff() {
  _run_dir
  printf 'KNOWN ISSUES:\n- the cache is cold on start\n' > "$TMP/run/known-issues.md"
  printf 'a note\n' > "$TMP/run/gate-g1-note.md"
  printf '%s\n' "$_RULES" > "$TMP/run/rules.md"
  _gp
  P="$TMP/run/prompt-g1-attempt-0.txt"
  assert_file_contains "- never add a lockfile" "$P"
  local k r n d
  k=$(grep -n "the cache is cold" "$P" | head -1 | cut -d: -f1); r=$(grep -n "never add a lockfile" "$P" | head -1 | cut -d: -f1)
  n=$(grep -n "IMPLEMENTER'S NOTE" "$P" | head -1 | cut -d: -f1); d=$(grep -n "^diff --git" "$P" | head -1 | cut -d: -f1)
  if [ "$k" -lt "$r" ] && [ "$r" -lt "$n" ] && [ "$n" -lt "$d" ]; then _ok; else _fail "order: known $k rules $r note $n diff $d"; fi
  # the rules also reach a cross prompt, and its DISAGREE label names them
  printf '[{"severity":"medium","file":"src/p.c","line":1,"category":"correctness","description":"x"}]' \
    > "$TMP/run/gate-g1-attempt-0-agy-cross-targets.json"
  "$GP" "$TMP/run" g1 0 parser --cross agy > "$TMP/out" 2>&1
  C="$TMP/run/gate-g1-attempt-0-agy.cross.prompt"
  assert_file_contains "- never add a lockfile" "$C"
  assert_file_contains "it asks for what a PROJECT RULE forbids" "$C"
  k=$(grep -n "the cache is cold" "$C" | head -1 | cut -d: -f1); r=$(grep -n "never add a lockfile" "$C" | head -1 | cut -d: -f1)
  d=$(grep -n "^The diff under review" "$C" | head -1 | cut -d: -f1)
  if [ "$k" -lt "$r" ] && [ "$r" -lt "$d" ]; then _ok; else _fail "cross order: known $k rules $r diff $d"; fi
}

test_an_empty_or_missing_rules_file_changes_nothing() {
  _run_dir
  printf 'KNOWN ISSUES:\n- slow\n' > "$TMP/run/known-issues.md"
  printf '[{"severity":"medium","file":"a","line":1,"category":"x","description":"x"}]' > "$TMP/run/gate-g1-attempt-0-codex-cross-targets.json"
  _gp; "$GP" "$TMP/run" g1 0 parser --cross codex >/dev/null 2>&1
  cp "$TMP/run/prompt-g1-attempt-0.txt" "$TMP/a1"; cp "$TMP/run/gate-g1-attempt-0-codex.cross.prompt" "$TMP/a2"
  : > "$TMP/run/rules.md"; _gp; "$GP" "$TMP/run" g1 0 parser --cross codex >/dev/null 2>&1
  if cmp -s "$TMP/a1" "$TMP/run/prompt-g1-attempt-0.txt" && cmp -s "$TMP/a2" "$TMP/run/gate-g1-attempt-0-codex.cross.prompt"; then _ok; else _fail "an empty rules.md changed a prompt"; fi
  printf '\n\n' > "$TMP/run/rules.md"; _gp
  if cmp -s "$TMP/a1" "$TMP/run/prompt-g1-attempt-0.txt"; then _ok; else _fail "a blank rules.md changed the prompt"; fi
  assert_file_not_contains "PROJECT RULES (the" "$TMP/a1"
}

test_evidence_is_frozen_and_scoped_to_the_reviewed_attempt() {
  _run_dir
  local root="$TMP/tree" record="$R/gate-g1-attempt-0.tree" ev="$R/gate-g1-attempt-0.evidence"
  mkdir "$root"; git -C "$root" init -q
  echo '{}' > "$root/package.json"
  git -C "$root" add .
  git -C "$root" -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm base
  git -C "$root" -c tag.gpgsign=false tag v1
  (cd "$root" && "$KOJI/bin/koji-tree-snapshot" capture "$record") >/dev/null
  rm "$root/package.json"
  echo 'Use a local cache — ADR 12, 2026-01-01' > "$R/gate-g1-decisions.md"
  "$KOJI/bin/koji-run-record" receipt "$R" g1 --tree "$record" --attempt 0 --cmd 'private arguments' \
    --review-command 'npm test' --target 'mobile' --tests 2 --skips 1 --exit 0 >/dev/null
  "$KOJI/bin/koji-run-record" receipt "$R" g1 --tree "$record" --attempt 1 --cmd 'later' \
    --review-command 'wrong revision' --exit 0 >/dev/null
  (cd "$root" && "$KOJI/bin/koji-review-evidence" "$R" g1 0) > "$ev"; assert_exit 0 $?
  _gp; assert_exit 0 "$RC"
  for expected in 'Frozen tree' 'src/p.c' 'package.json' 'v1' 'npm test' '"skips": 1' mobile 'ADR 12' 'combined states' 'reachable caller'; do
    assert_file_contains "$expected" "$R/prompt-g1-attempt-0.txt"
  done
  assert_file_not_contains 'private arguments' "$ev"
  assert_file_not_contains 'wrong revision' "$ev"
}
