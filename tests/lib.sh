#!/usr/bin/env bash
# tests/lib.sh — tiny assertion helpers for koji helper-script fixtures.
# Sourced by tests/run.sh and every tests/cases/*.sh. No framework.
#
# Each case file defines functions named test_*; run.sh discovers and runs them.
# Use $KOJI (repo root) and $TMP (a fresh scratch dir per case file).

PASS=0; FAIL=0
_fail() { FAIL=$((FAIL+1)); printf '  FAIL %s: %s\n' "${CURRENT_TEST:-?}" "$*" >&2; }
_ok()   { PASS=$((PASS+1)); }

assert_eq() {            # assert_eq <expected> <actual> [label]
  if [ "$1" = "$2" ]; then _ok; else _fail "${3:-} expected [$1] got [$2]"; fi
}
assert_ne() { if [ "$1" != "$2" ]; then _ok; else _fail "${3:-} expected != [$1]"; fi; }
assert_contains() {      # assert_contains <needle> <haystack> [label]
  case "$2" in *"$1"*) _ok ;; *) _fail "${3:-} expected to contain [$1] in: $2" ;; esac
}
assert_not_contains() {
  case "$2" in *"$1"*) _fail "${3:-} expected NOT to contain [$1] in: $2" ;; *) _ok ;; esac
}
assert_exit() {          # assert_exit <expected-code> <actual-code> [label]
  if [ "$1" = "$2" ]; then _ok; else _fail "${3:-} expected exit $1 got $2"; fi
}
assert_file_contains() { # assert_file_contains <needle> <file> [label]
  if grep -qF -- "$1" "$2" 2>/dev/null; then _ok; else _fail "${3:-} $2 lacks [$1]"; fi
}
assert_file_not_contains() {
  if grep -qF -- "$1" "$2" 2>/dev/null; then _fail "${3:-} $2 unexpectedly has [$1]"; else _ok; fi
}

# A system PATH that holds no real agy or codex. Never add an interpreter's whole
# directory: on a Homebrew layout python3 and codex share /opt/homebrew/bin, and
# a "no provider installed" test would then spend a real call. Only a python3
# symlink is added, in a directory of its own.
_clean_sys_path() {
  local d="$TMP/.sysbin" py
  if [ ! -d "$d" ]; then
    mkdir -p "$d"
    py=$(command -v python3) && ln -sf "$py" "$d/python3"
  fi
  printf '%s' "/usr/bin:/bin:/usr/sbin:/sbin:$d"
}

# _live <record> — a dispatch that still runs, as koji-run-record sees one: a process
# named koji-outside-exec with the record on its command line, its journal and its
# reservation. 1 when this machine's ps cannot show a command line. _dead ends the
# process and keeps the files.
_live() {
  local n=0; mkdir -p "$TMP/live"; rm -f "$TMP/live/koji-outside-exec.stop"
  printf '#!/usr/bin/env bash\nwhile [ ! -e "$0.stop" ] && [ "$SECONDS" -lt 60 ]; do sleep .1; done\n' > "$TMP/live/koji-outside-exec"
  bash "$TMP/live/koji-outside-exec" 900 high /repo "$1" > /dev/null 2>&1 & LIVE_PID=$!
  printf '{"walk_done": false, "dispatch_id": "%s-%s-1"}\n' "$LIVE_PID" "$(date +%s)" > "$1.dispatch.json"
  mkdir -p "$1.1.active"
  until ps -ww -p "$LIVE_PID" -o command= 2>/dev/null | grep -q koji-outside-exec; do
    n=$((n + 1)); [ "$n" -lt 30 ] || { _dead; return 1; }; sleep .1
  done
}
_dead() { : > "$TMP/live/koji-outside-exec.stop"; wait "$LIVE_PID" 2>/dev/null || :; }

# _koji_tree <dir> [script ...] — a koji tree of links in which the named bin/ scripts
# are missing: the test puts its own there. The step scripts find their helpers beside
# themselves, so they are copies, not links.
_koji_tree() {
  local k="$1" f; shift
  rm -rf "$k"; mkdir -p "$k/bin"
  for f in "$KOJI"/*; do [ "${f##*/}" = bin ] || ln -s "$f" "$k/"; done
  for f in "$KOJI"/bin/*; do
    case " $* " in *" ${f##*/} "*) continue ;; esac
    case "${f##*/}" in koji-leg|koji-review|koji-gate|koji-final|koji-plan) cp "$f" "$k/bin/" ;; *) ln -s "$f" "$k/bin/" ;; esac
  done
}

# _code_of <skill> — the file that holds the skill's run setup: its step script, or SKILL.md.
_code_of() { case "$1" in duet-review) echo "$KOJI/bin/koji-review" ;; *) echo "$KOJI/$1/SKILL.md" ;; esac; }
