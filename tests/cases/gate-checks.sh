#!/usr/bin/env bash
# tests/cases/gate-checks.sh — koji-gate-checks: which of .koji.yaml's checks a
# gate needs for the files it changed.

GC="$KOJI/bin/koji-gate-checks"

_repo() {   # a repository with one commit; BASE is its id
  P="$TMP/proj"; rm -rf "$P" "$TMP/run"; mkdir -p "$P" "$TMP/run"
  ( cd "$P" && git init -q && git config user.name t && git config user.email t@example.invalid && echo x > a.txt && git add . \
    && git -c commit.gpgsign=false commit -qm start ) || return 1
  BASE=$(git -C "$P" rev-parse HEAD)
}
_rules() { { echo "docs_dir: .koji"; echo "gate_checks:   # the list"; cat; echo "wrap:"; echo "  starter_prompt: true"; } > "$P/.koji.yaml"; }
_change() {   # _change <path>… — TREE is a tree with those files changed
  local f; for f in "$@"; do mkdir -p "$(dirname "$P/$f")"; echo y >> "$P/$f"; done
  TREE=$(cd "$P" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/run/t")
}
_gc() { RC=0; OUT=$(cd "$P" && "$GC" "$BASE" "$TREE" "$@" 2>"$TMP/err") || RC=$?; }
_three() { _rules <<'Y'
  - "*.md => none"
  # one part each
  - 'web/* => npm test --prefix web || exit 3'
  - server/* => make -C server "test"   # unquoted
  - "server/* => make lint"
Y
}

test_a_gate_runs_the_checks_of_its_files() {
  _repo; git -C "$P" config core.excludesFile "$TMP/ex"; echo .koji.yaml > "$TMP/ex"; _three
  _change web/src/deep/x.js docs/a.md; _gc
  assert_eq 'npm test --prefix web || exit 3' "$OUT" "* also matches /; a covered .md needs nothing"
  _change server/b.go; _gc
  assert_eq "$(printf 'npm test --prefix web || exit 3\nmake -C server "test"\nmake lint')" "$OUT" "every rule that matches counts, each command once"
  _repo; echo .koji.yaml > "$P/.git/info/exclude"; _three; _change docs/a.md; _gc
  assert_exit 0 "$RC"; assert_eq "" "$OUT" "documentation only: no check"
}

test_a_gap_in_the_list_never_skips_a_check() {
  _repo; echo .koji.yaml > "$P/.git/info/exclude"; _three
  _change docs/a.md tools/new.py; _gc
  assert_eq 3 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "a file no rule covers runs every command, never 'none'"
  assert_not_contains none "$OUT"
  _repo; echo .koji.yaml > "$P/.git/info/exclude"; _three
  ( cd "$P" && mkdir web && echo x > web/a.js && git add web && git -c commit.gpgsign=false commit -qm w ); BASE=$(git -C "$P" rev-parse HEAD)
  ( cd "$P" && mkdir docs && git mv web/a.js docs/a.md ); _change; _gc
  assert_eq 'npm test --prefix web || exit 3' "$OUT" "a file that moved away from web/ still changed web/"
}

test_the_list_is_read_whatever_the_editor_wrote() {
  local key
  for key in $'\xef\xbb\xbfgate_checks:' '"gate_checks":' "'gate_checks' :"; do
    _repo; echo .koji.yaml > "$P/.git/info/exclude"; printf '%s\n  - "web/* => npm test"\n' "$key" > "$P/.koji.yaml"
    _change web/a.js; _gc; assert_eq "npm test" "$OUT" "$key"
  done
  printf '  gate_checks:\n    - "web/* => false"\n' > "$P/.koji.yaml"; _gc
  assert_exit 1 "$RC" "an indented list is never 'no list'"; assert_file_contains "line 1: gate_checks must be at the start" "$TMP/err"
  echo '{"docs_dir": ".koji", "gate_checks": ["web/* => false"]}' > "$P/.koji.yaml"; _gc; assert_exit 1 "$RC" "nor one on a single line"
  printf 'docs_dir: .koji   # no gate_checks: here\n' > "$P/.koji.yaml"; _gc; assert_exit 0 "$RC" "a comment is not a list"
  printf 'gate_checks:\n  - "a => b"\nwrap:\n  x: y\ngate_checks:\n  - "c => d"\n' > "$P/.koji.yaml"
  _gc; assert_exit 1 "$RC" "two lists, with another key between them"; assert_file_contains "line 5: gate_checks is listed twice" "$TMP/err"
}

test_the_commands_not_needed_now_are_recorded() {
  _repo; echo .koji.yaml > "$P/.git/info/exclude"; _three; local g="$TMP/run/gate-g1"
  _change web/a.js; _gc --extra "$g" 0
  assert_eq "$(printf 'make -C server "test"\nmake lint')" "$(cat "$g-attempt-0.idle")"
  _change tools/x; _gc --extra "$g" 0; assert_eq "" "$(cat "$g-attempt-0.idle")" "a gap needs them all"
  rm "$P/.koji.yaml"; _gc --extra "$g" 0; [ ! -e "$g-attempt-0.idle" ]; assert_exit 0 $? "no list: nothing can retire"
}

test_a_changed_file_outside_git_runs_them_all() {
  _repo; echo .koji.yaml > "$P/.git/info/exclude"; _three; _change docs/a.md
  local x="$TMP/outside file" g="$TMP/run/gate-g1"
  echo one > "$x"; echo "$x" > "$g-extra-paths"; ( cd "$P" && "$KOJI/bin/koji-extra-paths" start "$g" && "$KOJI/bin/koji-extra-paths" diff "$g" 0 ) >/dev/null
  _gc --extra "$g" 0; assert_eq "" "$OUT" "$(cat "$TMP/err") an unchanged one adds nothing"
  echo two > "$x"; ( cd "$P" && "$KOJI/bin/koji-extra-paths" diff "$g" 0 ) >/dev/null
  _gc --extra "$g" 0; assert_eq 3 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')"
  _gc --extra "$TMP/run/gate-final-fixes-1" 0; assert_eq "" "$OUT" "a final fix round without an external patch"
  echo 'diff --extra x' > "$TMP/run/external.patch"
  _gc --extra "$TMP/run/gate-final-fixes-1" 0; assert_eq 3 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "and with one"
}

test_no_list_prints_nothing_and_a_bad_rule_stops() {
  _repo; _change b.txt; _gc; assert_exit 0 "$RC"; assert_eq "" "$OUT" "no .koji.yaml"
  echo "docs_dir: .koji" > "$P/.koji.yaml"; _gc; assert_eq "" "$OUT" "no gate_checks"
  local bad; for bad in '  - "*.py"' '  - "=> make"' '  - "* =>"' '  make: test' '  - "a => b" c'; do
    printf '%s\n' "$bad" | _rules; _gc
    assert_exit 1 "$RC" "$bad"; assert_contains "koji-gate-checks: line 3" "$(cat "$TMP/err")" "$bad"
  done
  echo 'gate_checks: ["* => make"]' > "$P/.koji.yaml"; _gc; assert_exit 1 "$RC" "a list on one line is not read as no list"
  printf '  - "* => make"\n' | _rules; BASE=0000000; _gc; assert_exit 1 "$RC" "no diff, no answer"
}
