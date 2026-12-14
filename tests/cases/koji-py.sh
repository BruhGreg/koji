#!/usr/bin/env bash
# tests/cases/koji-py.sh — bin/koji-py picks the first real Python 3.
#
# On Windows the official installer gives `python` (or the `py` launcher), and
# WindowsApps\python3 is a Store stub that exits 49. Each case builds a PATH
# that holds only the shims it names, plus the few tools the script needs.
#
# Shims are wrapper scripts around the real interpreter, never symlinks: on
# stock macOS /usr/bin/python3 is an Xcode stub that looks up its own NAME, and
# a link to it named `python` opens the Command Line Tools installer.

KPY="$KOJI/bin/koji-py"
REAL_PY="$("$KPY" -c 'import sys; print(sys.executable)')"

_path_with() {   # _path_with <dir> — a PATH of <dir> and the basic tools only
  local d="$1" b p
  mkdir -p "$d"
  for b in bash sh cat tr dirname; do p=$(command -v "$b") && ln -sf "$p" "$d/$b"; done
  printf '%s' "$d"
}
_shim() {        # _shim <path> — a wrapper that runs the real interpreter
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$REAL_PY" > "$1"; chmod +x "$1"
}

test_uses_python3_when_it_is_real() {
  local d; d=$(_path_with "$TMP/p1"); _shim "$d/python3"
  assert_eq ok "$(env PATH="$d" "$KPY" -c 'print("ok")')" "python3 on PATH"
}

test_falls_back_to_python() {
  local d; d=$(_path_with "$TMP/p2"); _shim "$d/python"
  assert_eq ok "$(env PATH="$d" "$KPY" -c 'print("ok")')" "only python on PATH"
}

test_skips_the_windows_store_stub() {
  local d; d=$(_path_with "$TMP/p3")
  printf '#!/bin/sh\nexit 49\n' > "$d/python3"; chmod +x "$d/python3"
  _shim "$d/python"
  assert_eq ok "$(env PATH="$d" "$KPY" -c 'print("ok")')" "a python3 that exits 49 is skipped"
}

test_uses_the_py_launcher_with_dash_3() {
  local d; d=$(_path_with "$TMP/p4")
  printf '#!/bin/sh\n[ "$1" = -3 ] || exit 2\nshift\nexec "%s" "$@"\n' "$REAL_PY" > "$d/py"; chmod +x "$d/py"
  assert_eq ok "$(env PATH="$d" "$KPY" -c 'print("ok")')" "py -3"
}

test_no_python_is_a_clear_error() {
  local d out rc=0; d=$(_path_with "$TMP/p5")
  out=$(env PATH="$d" "$KPY" -c 'print(1)' 2>&1) || rc=$?
  assert_exit 127 "$rc" "no Python 3"
  assert_contains "no Python 3 found" "$out"
}

test_utf8_io_is_forced_even_in_isolated_mode() {
  assert_eq 1 "$("$KPY" -c 'import sys; print(sys.flags.utf8_mode)')" "default"
  assert_eq 1 "$("$KPY" -I -c 'import sys; print(sys.flags.utf8_mode)')" "-I ignores PYTHONUTF8, so koji-py passes -X utf8"
}

test_git_bash_crlf_is_stripped() {
  # Native Windows Python prints \r\n; under Git Bash (OSTYPE msys) koji-py
  # strips the \r so [ "$n" = 0 ] works, and keeps the exit code and stdin.
  local out rc=0
  out=$(OSTYPE=msys "$KPY" -c 'import sys; sys.stdout.write("0\r\n")')
  assert_eq 0 "$out" "the \\r is gone"
  OSTYPE=msys "$KPY" -c 'import sys; sys.exit(3)' || rc=$?
  assert_exit 3 "$rc" "the exit code survives the pipe"
  assert_eq hi "$(echo hi | OSTYPE=msys "$KPY" -c 'import sys; print(sys.stdin.read().strip())')" "stdin reaches Python"
}

test_the_header_scripts_run_through_koji_py() {
  # The two Python helpers start with a sh line that execs koji-py on the file.
  local d; d=$(_path_with "$TMP/p6"); _shim "$d/python"
  echo '[]' > "$TMP/empty.json"
  local rc=0; env PATH="$d" "$KOJI/bin/koji-duet-findings-check" "$TMP/empty.json" >/dev/null 2>&1 || rc=$?
  assert_exit 0 "$rc" "findings-check runs with only python on PATH"
}

test_isolated_mode_ignores_a_planted_module() {
  mkdir -p "$TMP/plant"
  printf 'open("%s/marker","w").write("x")\n' "$TMP/plant" > "$TMP/plant/json.py"
  ( cd "$TMP/plant" && "$KPY" -c 'import json' )
  [ ! -e "$TMP/plant/marker" ] || _fail "a json.py in the current folder ran"
}
