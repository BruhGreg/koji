#!/usr/bin/env bash
# tests/run.sh — fixture runner for koji's bash/python helpers.
#
#   tests/run.sh            # everything
#   tests/run.sh <case>     # one file: tests/cases/<case>.sh
#
# Not wired into `setup` (koji-selfcheck is the install-time lint). Run before a
# release. Each tests/cases/*.sh gets a fresh $TMP and defines test_* functions.
# Parse the full command before waiting. An in-place edit must not change a running script.
{
set -uo pipefail

KOJI="$(cd "$(dirname "$0")/.." && pwd)"
export KOJI
cd "$KOJI"

# --- 1. Syntax: every bash-shebang file, one at a time (bash -n a b checks only a). ---
echo "== syntax =="
SYN_FAIL=0
while IFS= read -r f; do
  if ! bash -n "$f" 2>"${TMPDIR:-/tmp}/koji-syn-err"; then
    echo "  bash -n FAILED: $f"; cat "${TMPDIR:-/tmp}/koji-syn-err"; SYN_FAIL=1
  fi
done < <(grep -lE '^#!/usr/bin/env bash|^#!/bin/bash' bin/* setup tests/run.sh tests/lib.sh tests/cases/*.sh 2>/dev/null)
# Python files: a python3 shebang, or the sh/Python header that runs koji-py.
if bin/koji-py --version >/dev/null 2>&1; then
  while IFS= read -r f; do
    bin/koji-py -c 'import ast,sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])' "$f" || { echo "  python syntax FAILED: $f"; SYN_FAIL=1; }
  done < <(grep -lE "^#!/usr/bin/env python3|^''''exec .*koji-py" bin/* 2>/dev/null)
fi
[ "$SYN_FAIL" = 0 ] && echo "  ok"

# --- 2. Cases ---
TOTAL_PASS=0; TOTAL_FAIL=$SYN_FAIL
# No test may reach the real claude CLI (the suite's PATH holds it): a stub
# comes first, and a case that calls it fails. Tests use fakes on a clean PATH.
STUB="$(mktemp -d "${TMPDIR:-/tmp}/koji-test-stub.XXXXXX")" || exit 1
trap 'rm -rf "$STUB"' EXIT
printf '#!/bin/sh\n: > "%s/called"\necho "koji tests: the real claude CLI was called — use a fake" >&2\nexit 1\n' "$STUB" > "$STUB/claude"
chmod +x "$STUB/claude"
export PATH="$STUB:$PATH"
# run-cleanup passes "$TMP/tmp" to the helper as its disposable TMPDIR.
# Its sibling directories must also be outside the unconditional /tmp root.
_case_tmp() {
  local base physical
  for base in "${TMPDIR:-/tmp}" /var/tmp "${HOME:-}"; do
    [ -d "$base" ] || continue
    physical="$(cd "$base" && pwd -P)" || continue
    if [ "$1" = run-cleanup ]; then
      case "$physical/" in /tmp/*|/private/tmp/*) continue ;; esac
    fi
    mktemp -d "$physical/koji-test-$1.XXXXXX" 2>/dev/null && return 0
  done
  echo "cannot allocate a suitable test directory for $1" >&2
  return 1
}
for case_file in tests/cases/*.sh; do
  name="$(basename "$case_file" .sh)"
  [ -n "${1:-}" ] && [ "$1" != "$name" ] && continue
  echo "== $name =="
  TMP="$(_case_tmp "$name")" || exit 1
  export TMP
  # Run each case file in a subshell so a failing `set -e` or cd can't leak.
  (
    set -u
    # Every case starts as a Claude Code lead, whoever runs the suite: a case
    # that needs a Codex or agy lead sets the marker itself. Declarations live in
    # the state dir the case sets up.
    unset KOJI_SKILLS CODEX_THREAD_ID CODEX_SANDBOX CODEX_SESSION_ID CODEX_SANDBOX_NETWORK_DISABLED \
      ANTIGRAVITY_CONVERSATION_ID ANTIGRAVITY_TRAJECTORY_ID ANTIGRAVITY_ROOT_CONVERSATION_ID \
      KOJI_LEAD_FAMILY KOJI_ROLE KOJI_OUTSIDE_DEPTH KOJI_AGY_MODEL KOJI_CODEX_MODEL KOJI_CLAUDE_MODEL
    # No case may touch the owner's koji state (~/.config/koji): each starts with
    # its own, and a case that needs another sets it.
    export KOJI_STATE_DIR="$TMP/.koji-state"
    # Nor read the skills of this machine, which codex and agy open at their start.
    unset CODEX_HOME; export HOME="$TMP/.home"; mkdir -p "$HOME"
    . "$KOJI/tests/lib.sh"
    . "$case_file"
    for t in $(declare -F | awk '{print $3}' | grep '^test_'); do
      CURRENT_TEST="$t"
      "$t"
    done
    echo "  $PASS passed, $FAIL failed"
    echo "$PASS $FAIL" > "$TMP/.result"
  )
  read -r p f < "$TMP/.result" 2>/dev/null || { p=0; f=1; echo "  case crashed"; }
  if [ -e "$STUB/called" ]; then echo "  FAIL: a test called the real claude CLI"; f=$((f+1)); rm "$STUB/called"; fi
  TOTAL_PASS=$((TOTAL_PASS+p)); TOTAL_FAIL=$((TOTAL_FAIL+f))
  rm -rf "$TMP"
done

echo "== total: $TOTAL_PASS passed, $TOTAL_FAIL failed =="
[ "$TOTAL_FAIL" = 0 ]
exit $?
}
