#!/usr/bin/env bash
# tests/cases/arbiter-prompt.sh — koji-arbiter-prompt writes the arbiter's prompt
# from the template below its first `---` line, filling both slots in one pass.

AB="$KOJI/bin/koji-arbiter-prompt"

_run_dir() {
  R="$TMP/run"; rm -rf "$R"; mkdir -p "$R"
  printf '[{"fingerprint":"a.c:1:bug","severity":"high","description":"x {run_context} y"}]\n' > "$R/final-open-1.json"
}
_ab() { RC=0; "$AB" "$TMP/run" "${1:-1}" > "$TMP/out" 2>&1 || RC=$?; }

test_the_header_is_stripped_and_both_slots_are_filled() {
  _run_dir
  printf 'The owner asked for a small change; no refactor.\n' > "$R/arbiter-note.md"
  _ab
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "$R/arbiter-1.prompt" "$(cat "$TMP/out")" "the path is printed"
  local P="$R/arbiter-1.prompt"
  assert_file_contains "You are the arbiter for this run's final review" "$P"
  assert_file_not_contains "Arbiter prompt (/duet-impl Step 3c)" "$P" "the maintainer text above --- is gone"
  assert_file_not_contains "koji-arbiter-prompt" "$P"
  assert_file_contains "The owner asked for a small change; no refactor." "$P"
  assert_file_contains '"fingerprint":"a.c:1:bug"' "$P"
  assert_file_not_contains "{open_findings}" "$P"
}

test_no_note_means_none_and_placeholder_text_in_a_finding_is_not_refilled() {
  _run_dir; _ab
  local P="$R/arbiter-1.prompt"
  assert_file_contains "RUN CONTEXT" "$P"
  assert_eq "(none)" "$(grep -A1 '^RUN CONTEXT' "$P" | tail -n1)" "no note"
  assert_file_contains 'x {run_context} y' "$P" "text inside a finding is not filled again"
  printf '   \n' > "$R/arbiter-note.md"; _ab
  assert_eq "(none)" "$(grep -A1 '^RUN CONTEXT' "$R/arbiter-1.prompt" | tail -n1)" "a blank note"
}

test_a_missing_or_empty_open_list_writes_nothing() {
  _run_dir; : > "$R/final-open-1.json"; _ab
  assert_exit 1 "$RC"; assert_file_contains "never dispatched on nothing" "$TMP/out"
  [ ! -e "$R/arbiter-1.prompt" ] && _ok || _fail "nothing written for an empty list"
  _ab 2
  assert_exit 1 "$RC" "no list for round 2"
  [ ! -e "$R/arbiter-2.prompt" ] && _ok || _fail "nothing written for a missing list"
}

test_usage_errors() {
  RC=0; "$AB" > /dev/null 2>&1 || RC=$?; assert_exit 2 "$RC"
  RC=0; "$AB" "$TMP" x > /dev/null 2>&1 || RC=$?; assert_exit 2 "$RC" "N must be a number"
}

test_rules_follow_the_run_context_and_an_empty_file_changes_nothing() {
  _run_dir; _ab; cp "$R/arbiter-1.prompt" "$TMP/base"
  : > "$R/rules.md"; _ab
  assert_eq "$(cat "$TMP/base")" "$(cat "$R/arbiter-1.prompt")" "an empty rules.md leaves the prompt as it was"
  printf '  \n\n' > "$R/rules.md"; _ab
  assert_eq "$(cat "$TMP/base")" "$(cat "$R/arbiter-1.prompt")" "a blank rules.md too"
  printf 'PROJECT RULES\n- never touch {run_context}\n' > "$R/rules.md"; _ab
  local P="$R/arbiter-1.prompt"
  assert_file_contains "- never touch {run_context}" "$P" "the rules are verbatim"
  assert_eq "$(cat "$TMP/base")" "$(head -n "$(wc -l < "$TMP/base")" "$P")" "the base prompt comes first, unchanged"
  assert_eq "PROJECT RULES" "$(tail -n 2 "$P" | head -n 1)" "the rules come last"
}
