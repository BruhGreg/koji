#!/usr/bin/env bash
# tests/cases/keepawake.sh — koji-keepawake: a run's hold lasts while its
# record file exists, so a run ends only its own hold, removing the run dir
# ends it too, and nothing is ever killed. A fake caffeinate / systemd-inhibit
# comes first on PATH: it records its arguments, drops the tool's own options
# and runs the wait loop it was given, as the real tools do, so no real power
# assertion is taken. A fake uname picks the platform.

KA="$KOJI/bin/koji-keepawake"
export KOJI_STATE_DIR="$TMP/state"   # never the owner's real config: theirs may say keepawake off

_setup() {
  rm -rf "$TMP/fake" "$TMP/fail" "$TMP/darwin" "$TMP/linux" "$TMP/a" "$TMP/b"
  mkdir -p "$TMP/fake" "$TMP/fail" "$TMP/darwin" "$TMP/linux" "$TMP/a" "$TMP/b"
  cat > "$TMP/fake/caffeinate" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$(basename "$0") $*" > "$(dirname "$0")/last-tool"
while [ "${1#-}" != "$1" ]; do shift; done
exec "$@"
EOF
  chmod +x "$TMP/fake/caffeinate"; cp "$TMP/fake/caffeinate" "$TMP/fake/systemd-inhibit"
  printf '#!/bin/sh\nexit 1\n' > "$TMP/fail/systemd-inhibit"   # an inhibitor that is refused
  printf '#!/bin/sh\necho Darwin\n' > "$TMP/darwin/uname"; printf '#!/bin/sh\necho Linux\n' > "$TMP/linux/uname"
  chmod +x "$TMP/fail/systemd-inhibit" "$TMP/darwin/uname" "$TMP/linux/uname"
  unset XDG_CURRENT_DESKTOP
  _fake_sleep_tools
}
_fake_tool() {   # _fake_tool <name> <suffix: shell text that picks the output file>
  cat > "$TMP/fake/$1" <<FAKE
#!/bin/sh
d=\$(dirname "\$0")
echo "\$*" >> "\$d/$1.args"
[ -e "\$d/$1.hang" ] && exec sleep 30
[ -e "\$d/$1.fail" ] && exit 1
cat "\$d/$1$2.out" 2>/dev/null
exit 0
FAKE
  chmod +x "$TMP/fake/$1"
}
_fake_sleep_tools() {
  _fake_tool pmset ""; _fake_tool systemctl '.$2'; _fake_tool gsettings '.$3'
  _fake_tool busctl ""; _fake_tool powercfg '.$4'
  printf 'Battery Power:\n sleep                1\nAC Power:\n sleep                1\n' > "$TMP/fake/pmset.out"
  echo enabled > "$TMP/fake/systemctl.sleep.target.out"; echo enabled > "$TMP/fake/systemctl.suspend.target.out"
  echo "'suspend'" > "$TMP/fake/gsettings.sleep-inactive-ac-type.out"
  echo "'suspend'" > "$TMP/fake/gsettings.sleep-inactive-battery-type.out"
  echo 's "suspend"' > "$TMP/fake/busctl.out"
  _powercfg STANDBYIDLE 0x00000384 0x00000384; _powercfg HIBERNATEIDLE 0x00000000 0x00000000
}
_powercfg() {   # _powercfg <setting> <AC> <DC>: English labels
  printf '  Minimum Possible Setting: 0x00000000\n  Maximum Possible Setting: 0xffffffff\n  Current AC Power Setting Index: %s\n  Current DC Power Setting Index: %s\n' "$2" "$3" > "$TMP/fake/powercfg.$1.out"
}
_ka() {   # LINUX=1 or WINDOWS=1 selects the platform; DENIED=1 refuses a hold
  local os=darwin; [ -n "${LINUX:-}" ] && os=linux
  [ -n "${WINDOWS:-}" ] && os=windows
  env PATH="$TMP/$os:${DENIED:+$TMP/fail:}$TMP/fake:${ONLYPATH:-$PATH}" KOJI_KEEPAWAKE_BACKSTOP="${BACKSTOP:-30}" \
    KOJI_KEEPAWAKE_POLL=0.1 "$KA" "$@"
}
_pid() { printf '%s\n' "$1" | sed -n 's/.*pid \([0-9][0-9]*\).*/\1/p'; }
_alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }
_gone() {   # an empty pid is never "gone": the start it came from failed
  [ -n "$1" ] || return 1
  local i; for i in $(seq 1 50); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.1; done; return 1
}
_tool() { cat "$TMP/fake/last-tool" 2>/dev/null; }   # start waits a second: the fake has written it

test_keepawake_off_starts_nothing() {
  _setup
  KOJI_STATE_DIR="$TMP/off" "$KOJI/bin/koji-config" set keepawake off >/dev/null
  local out rc=0
  out=$(KOJI_STATE_DIR="$TMP/off" _ka start "$TMP/a/keepawake") || rc=$?
  assert_exit 0 "$rc" "off is not a failure"
  assert_contains "keep-awake: off (koji-config keepawake)" "$out"
  [ ! -e "$TMP/a/keepawake" ]; assert_exit 0 $? "no record"
  assert_eq "" "$(_tool)" "the platform tool never ran"
  assert_eq "keep-awake: released" "$(KOJI_STATE_DIR="$TMP/off" _ka stop "$TMP/a/keepawake")" "stop needs no hold"
  KOJI_STATE_DIR="$TMP/off" "$KOJI/bin/koji-config" set keepawake on >/dev/null
  out=$(KOJI_STATE_DIR="$TMP/off" _ka start "$TMP/a/keepawake")
  assert_contains "keep-awake: started" "$out" "only the exact word off turns it off"
  _ka stop "$TMP/a/keepawake" >/dev/null
}

test_start_then_stop_releases_the_hold() {
  _setup
  out=$(_ka start "$TMP/a/keepawake"); P=$(_pid "$out")
  assert_contains "keep-awake: started (pid $P, 30s backstop)" "$out"
  assert_contains "caffeinate -i bash -c" "$(_tool)" "Darwin: caffeinate -i runs the wait loop"
  _alive "$P"; assert_exit 0 $? "the hold runs"
  _ka status "$TMP/a/keepawake" >/dev/null; assert_exit 0 $? "status sees it"
  assert_eq "keep-awake: released (the hold ends within 0.1s)" "$(_ka stop "$TMP/a/keepawake")"
  [ ! -e "$TMP/a/keepawake" ]; assert_exit 0 $? "the record is gone"
  _gone "$P"; assert_exit 0 $? "the hold ends"
  _ka status "$TMP/a/keepawake" >/dev/null; assert_exit 1 $? "status: inactive"
}

test_overlapping_runs_end_only_their_own_hold() {
  # Run A starts, run B starts, A finishes first: B keeps its own hold. A run
  # that crashed is a run that never stops: the same.
  _setup
  PA=$(_pid "$(_ka start "$TMP/a/keepawake")"); PB=$(_pid "$(_ka start "$TMP/b/keepawake")")
  { _alive "$PA" && _alive "$PB"; }; assert_exit 0 $? "both runs hold"
  _ka stop "$TMP/a/keepawake" >/dev/null
  _gone "$PA"; assert_exit 0 $? "A's stop ends A's hold"
  _alive "$PB"; assert_exit 0 $? "B is still covered by its own hold"
  _ka stop "$TMP/b/keepawake" >/dev/null
  _gone "$PB"; assert_exit 0 $? "B's stop ends B's hold"
}

test_a_second_start_and_a_removed_run_dir_both_release() {
  _setup
  P1=$(_pid "$(_ka start "$TMP/a/keepawake")"); P2=$(_pid "$(_ka start "$TMP/a/keepawake")")
  { _alive "$P1" && _alive "$P2"; }; assert_exit 0 $? "two holds on one record"
  _ka stop "$TMP/a/keepawake" >/dev/null
  { _gone "$P1" && _gone "$P2"; }; assert_exit 0 $? "one stop ends every hold on the record"
  P3=$(_pid "$(_ka start "$TMP/a/keepawake")")
  _alive "$P3"; assert_exit 0 $? "a new hold"
  rm -rf "$TMP/a"
  _gone "$P3"; assert_exit 0 $? "removing the run dir ends the hold"
}

test_the_backstop_ends_a_hold_nobody_stops() {
  _setup
  P=$(_pid "$(BACKSTOP=3 _ka start "$TMP/a/keepawake")")
  _alive "$P"; assert_exit 0 $? "the hold runs before its backstop"
  _gone "$P"; assert_exit 0 $? "the hold ends at its backstop"
  [ -e "$TMP/a/keepawake" ]; assert_exit 0 $? "with its record still there"
}

test_stop_leaves_a_named_process_running() {
  # A record that names some other process: stop removes the file and nothing else.
  _setup
  sleep 30 & F=$!
  printf '%s\n' "$F" > "$TMP/a/keepawake"
  _ka stop "$TMP/a/keepawake" >/dev/null
  _alive "$F"; assert_exit 0 $? "the other process lives"
  kill "$F" 2>/dev/null; wait "$F" 2>/dev/null
}

test_linux_holds_with_systemd_inhibit() {
  _setup
  P=$(_pid "$(LINUX=1 _ka start "$TMP/a/keepawake")")
  assert_contains "systemd-inhibit --what=idle:sleep --who=koji --why=koji autonomous session bash -c" "$(_tool)"
  _alive "$P"; assert_exit 0 $? "the hold runs"
  LINUX=1 _ka stop "$TMP/a/keepawake" >/dev/null
  _gone "$P"; assert_exit 0 $? "the hold ends"
}

_setup_windows() {
  _setup
  mkdir -p "$TMP/windows"
  printf '#!/bin/sh\necho MINGW64_NT-10.0\n' > "$TMP/windows/uname"
  cat > "$TMP/windows/cygpath" <<'EOF'
#!/bin/sh
[ "$#" = 2 ] && [ "$1" = -aw ] || exit 1
printf '%s\n' "$2"
EOF
  export KA_PYTHON="$(command -v python3)" KA_LOG="$TMP/windows/requests" AUTO_WAKE=0
  : > "$KA_LOG"
  # Run the real Python wait loop with just the kernel32 API replaced.
  cat > "$TMP/windows/python3" <<'EOF'
#!/bin/sh
if [ "$1" = --version ]; then exec "$KA_PYTHON" "$@"; fi
FAKE_API=$(cat <<'PY'
import ctypes, os, types
def request(flags):
    with open(os.environ["KA_LOG"], "a") as f:
        print(hex(flags), file=f)
    return int(not os.environ.get("DENIED"))
ctypes.windll = types.SimpleNamespace(kernel32=types.SimpleNamespace(SetThreadExecutionState=request,
    IsSystemResumeAutomatic=lambda: int(os.environ["AUTO_WAKE"])))
PY
)
if [ "$4" = -c ]; then exec "$KA_PYTHON" -c "$FAKE_API
$5"; fi
{ printf '%s\n' "$FAKE_API"; cat; } | "$KA_PYTHON" "$@"
EOF
  chmod +x "$TMP/windows/uname" "$TMP/windows/cygpath" "$TMP/windows/python3"
}

test_windows_holds_only_the_system_and_releases_it() {
  _setup_windows
  local rec="$TMP/a/run's file & [1]" pid
  pid=$(_pid "$(WINDOWS=1 _ka start "$rec")")
  _alive "$pid"; assert_exit 0 $? "Windows worker is running"
  assert_eq "0x80000001" "$(cat "$KA_LOG")" "continuous system request without the display"
  printf '%s\r\n' "$pid" > "$rec"
  _ka status "$rec" >/dev/null; assert_exit 0 $? "status reads a CRLF pid"
  _ka stop "$rec" >/dev/null
  _gone "$pid"; assert_exit 0 $? "the worker ends"
  assert_eq "$(printf '0x80000001\n0x80000000')" "$(cat "$KA_LOG")" "request cleared on the holding thread"
}

test_windows_reports_a_denied_request() {
  _setup_windows
  local rc=0 out
  out=$(WINDOWS=1 DENIED=1 _ka start "$TMP/a/keepawake" 2>&1) || rc=$?
  assert_exit 1 "$rc" "a Python process alone is not a successful power request"
  assert_contains "not held" "$out"
  assert_eq "" "$(ls -A "$TMP/a")" "no stale record or startup marker"
}

test_windows_clears_a_hold_at_the_backstop() {
  _setup_windows
  local pid
  pid=$(_pid "$(WINDOWS=1 BACKSTOP=2 _ka start "$TMP/a/keepawake")")
  _gone "$pid"; assert_exit 0 $? "the backstop ends an unattended hold"
  assert_eq "0x80000000" "$(tail -n 1 "$KA_LOG")" "cleared on timeout"
  _ka status "$TMP/a/keepawake" >/dev/null; assert_exit 1 $? "expired hold is inactive"
}

test_a_refused_inhibitor_is_reported() {
  # Linux with no logind, or a denied inhibitor: the tool exits at once.
  _setup
  out=$(LINUX=1 DENIED=1 _ka start "$TMP/a/keepawake" 2>&1); rc=$?
  assert_eq 1 "$rc"
  assert_contains "not held — systemd-inhibit exited at once" "$out"
  [ ! -e "$TMP/a/keepawake" ]; assert_exit 0 $? "no record without a hold"
}

test_no_record_means_no_hold() {
  _setup
  out=$(_ka start "$TMP/missing/keepawake" 2>&1); rc=$?
  assert_eq 1 "$rc"
  assert_contains "not started — cannot write" "$out"
  sleep 0.3
  [ ! -e "$TMP/fake/last-tool" ]; assert_exit 0 $? "no hold was spawned"
  _ka >/dev/null 2>&1; assert_exit 2 $? "a call without a record is a usage error"
}

_pgid() { ps -o pgid= -p "$1" | tr -d ' '; }

test_a_setsid_on_path_starts_the_hold_in_its_own_session() {
  _setup
  printf '#!/bin/sh\necho "$*" > "$(dirname "$0")/setsid-args"\nexec "$@"\n' > "$TMP/fake/setsid"
  chmod +x "$TMP/fake/setsid"
  P=$(_pid "$(_ka start "$TMP/a/keepawake")")
  _alive "$P"; assert_exit 0 $? "the hold runs"
  assert_contains "caffeinate -i bash -c" "$(cat "$TMP/fake/setsid-args")" "setsid ran the tool"
  assert_eq "$P" "$(head -n 1 "$TMP/a/keepawake")" "the record holds the hold's pid"
  _ka stop "$TMP/a/keepawake" >/dev/null; _gone "$P"
}

test_perl_alone_starts_the_hold_in_its_own_session() {
  _setup
  command -v perl >/dev/null 2>&1 || { _ok; return 0; }
  _nosid_path
  P=$(ONLYPATH="$TMP/min:$(dirname "$(command -v perl)")" _ka start "$TMP/a/keepawake")
  P=$(_pid "$P")
  _alive "$P"; assert_exit 0 $? "the hold runs"
  assert_eq "$P" "$(head -n 1 "$TMP/a/keepawake")" "the record holds the hold's pid"
  assert_eq "$P" "$(_pgid "$P")" "the hold leads its own process group"
  _ka stop "$TMP/a/keepawake" >/dev/null; _gone "$P"
}

test_without_setsid_or_perl_the_hold_still_starts() {
  _setup
  _nosid_path
  P=$(_pid "$(ONLYPATH="$TMP/min" _ka start "$TMP/a/keepawake")")
  _alive "$P"; assert_exit 0 $? "the hold runs"
  assert_eq "$P" "$(head -n 1 "$TMP/a/keepawake")" "the record holds the hold's pid"
  _ka stop "$TMP/a/keepawake" >/dev/null; _gone "$P"
}

# $TMP/min: the tools the script needs, with no setsid and no perl.
_nosid_path() {
  rm -rf "$TMP/min"; mkdir -p "$TMP/min"
  local t p
  for t in bash env sh sleep dirname basename cat head rm mkdir ps tr sed awk grep uname; do
    p=$(command -v "$t" 2>/dev/null) && [ -x "$p" ] && ln -s "$p" "$TMP/min/$t"
  done
  return 0
}

test_inherited_monitor_mode_still_gives_the_hold_its_own_session() {
  _setup
  local out P pg
  out=$(env SHELLOPTS=monitor PATH="$TMP/darwin:$TMP/fake:$PATH" KOJI_KEEPAWAKE_BACKSTOP=30 KOJI_KEEPAWAKE_POLL=0.1 "$KA" start "$TMP/a/keepawake"); P=$(_pid "$out")
  _alive "$P"; assert_exit 0 $? "the hold runs"
  assert_eq "$P" "$(head -n 1 "$TMP/a/keepawake")" "the record holds the hold's pid"
  pg=$(ps -o pgid= -p "$P" | tr -d ' ')
  assert_eq "$P" "$pg" "the hold leads its own group"
  if command -v python3 >/dev/null 2>&1; then
    assert_eq "$P" "$(python3 -c 'import os,sys; print(os.getsid(int(sys.argv[1])))' "$P")" "the hold leads its own session"
  fi
  _ka stop "$TMP/a/keepawake" >/dev/null; _gone "$P"
}

# --- skip when the computer never sleeps when idle ---

_pm() { printf '%b' "$1" > "$TMP/fake/pmset.out"; }   # _pm 'Battery Power:\n sleep 0\n'

_assert_never() {   # the start did nothing; stop says released. LINUX=1 / WINDOWS=1 carry over.
  local out rc=0
  out=$(_ka start "$TMP/a/keepawake" 2>&1) || rc=$?
  assert_exit 0 "$rc" "never sleeps is not a failure"
  assert_eq "keep-awake: not needed — this computer never sleeps when idle" "$out"
  [ ! -e "$TMP/a/keepawake" ]; assert_exit 0 $? "no record"
  assert_eq "" "$(_tool)" "the platform tool never ran"
  assert_eq "keep-awake: released" "$(_ka stop "$TMP/a/keepawake")" "stop says released"
}
_assert_holds() {
  local out P
  out=$(_ka start "$TMP/a/keepawake" 2>&1); P=$(_pid "$out")
  assert_contains "keep-awake: started" "$out"
  _alive "$P"; assert_exit 0 $? "the hold runs"
  _ka stop "$TMP/a/keepawake" >/dev/null; _gone "$P"
}

test_default_fakes_hold_on_every_platform() {
  _setup_windows
  _assert_holds
  LINUX=1 _assert_holds
  WINDOWS=1 _assert_holds
}

test_macos_never_one_section() {
  _setup; _pm 'Battery Power:\n Sleep On Power Button 1\n sleep                0\n displaysleep 10\n'
  _assert_never
  assert_eq "-g custom" "$(cat "$TMP/fake/pmset.args")" "only pmset -g custom"
}
test_macos_never_two_sections() {
  _setup; _pm 'Battery Power:\n sleep                0\nAC Power:\n sleep                0\n'
  _assert_never
}
test_macos_mixed_sections_hold() {
  _setup; _pm 'Battery Power:\n sleep                1\nAC Power:\n sleep                0\n'
  _assert_holds
}
test_macos_section_without_a_sleep_key_holds() {
  _setup; _pm 'Battery Power:\n sleep                0\nAC Power:\n displaysleep 0\n'
  _assert_holds
}
test_macos_only_other_sleep_keys_hold() {
  _setup; _pm 'AC Power:\n Sleep On Power Button 0\n displaysleep         0\n disksleep            0\n networkoversleep     0\n'
  _assert_holds
}
test_macos_no_section_holds() {
  _setup; _pm ' sleep                0\n'
  _assert_holds
}
test_macos_failing_or_missing_pmset_holds() {
  _setup; _pm 'AC Power:\n sleep                0\n'; touch "$TMP/fake/pmset.fail"
  _assert_holds
  _setup; _pm 'AC Power:\n sleep                0\n'; rm -f "$TMP/fake/pmset"; _nosid_path
  local out P; out=$(ONLYPATH="$TMP/min" _ka start "$TMP/a/keepawake" 2>&1); P=$(_pid "$out")
  assert_contains "keep-awake: started" "$out" "no pmset: hold"
  _ka stop "$TMP/a/keepawake" >/dev/null; _gone "$P"
}
test_plain_pmset_g_is_never_called() {
  _setup; _assert_holds
  assert_eq "-g custom" "$(sort -u "$TMP/fake/pmset.args")" "every call was pmset -g custom"
}

test_linux_masked_targets_never_sleep() {
  _setup; echo masked > "$TMP/fake/systemctl.sleep.target.out"; echo masked > "$TMP/fake/systemctl.suspend.target.out"
  LINUX=1 _assert_never
}
test_linux_one_masked_target_holds() {
  _setup; echo masked > "$TMP/fake/systemctl.sleep.target.out"
  LINUX=1 _assert_holds
}
_gnome() {   # _gnome <desktop> <ac> <battery> <idle action>
  export XDG_CURRENT_DESKTOP="$1"
  echo "'$2'" > "$TMP/fake/gsettings.sleep-inactive-ac-type.out"
  echo "'$3'" > "$TMP/fake/gsettings.sleep-inactive-battery-type.out"
  echo "s \"$4\"" > "$TMP/fake/busctl.out"
}
test_linux_gnome_never_sleeps() {
  _setup; _gnome ubuntu:GNOME nothing nothing ignore
  LINUX=1 _assert_never
  unset XDG_CURRENT_DESKTOP
}
test_linux_gnome_battery_suspend_holds() {
  _setup; _gnome ubuntu:GNOME nothing suspend ignore
  LINUX=1 _assert_holds
  unset XDG_CURRENT_DESKTOP
}
test_linux_gnome_idle_action_suspend_holds() {
  _setup; _gnome GNOME nothing nothing suspend
  LINUX=1 _assert_holds
  unset XDG_CURRENT_DESKTOP
}
test_linux_other_desktop_holds() {
  _setup; _gnome KDE nothing nothing ignore
  LINUX=1 _assert_holds
  unset XDG_CURRENT_DESKTOP
}
test_linux_no_systemctl_holds() {
  _setup; echo masked > "$TMP/fake/systemctl.sleep.target.out"; echo masked > "$TMP/fake/systemctl.suspend.target.out"
  rm -f "$TMP/fake/systemctl"; _nosid_path
  local out P; out=$(LINUX=1 ONLYPATH="$TMP/min" _ka start "$TMP/a/keepawake" 2>&1); P=$(_pid "$out")
  assert_contains "keep-awake: started" "$out"
  LINUX=1 _ka stop "$TMP/a/keepawake" >/dev/null; _gone "$P"
}

test_windows_all_zero_never_sleeps() {
  _setup_windows; _powercfg STANDBYIDLE 0x00000000 0x00000000
  WINDOWS=1 _assert_never
}
test_windows_holds_after_an_automatic_wake() {
  _setup_windows; _powercfg STANDBYIDLE 0x00000000 0x00000000
  AUTO_WAKE=1; WINDOWS=1 _assert_holds   # Windows then sleeps again after two minutes, whatever powercfg says
  AUTO_WAKE=unknown; WINDOWS=1 _assert_holds
}
test_windows_crlf_and_translated_labels_never_sleep() {
  _setup_windows
  local v
  for v in STANDBYIDLE HIBERNATEIDLE; do
    printf '  Aktueller Wechselstromeinstellungsindex: 0x00000000\r\n  Aktueller Gleichstromeinstellungsindex: 0x00000000\r\n' > "$TMP/fake/powercfg.$v.out"
  done
  WINDOWS=1 _assert_never
  assert_contains "/q SCHEME_CURRENT SUB_SLEEP STANDBYIDLE" "$(cat "$TMP/fake/powercfg.args")"
}
test_windows_one_nonzero_value_holds() {
  _setup_windows; _powercfg STANDBYIDLE 0x00000000 0x00000384
  WINDOWS=1 _assert_holds
}
test_windows_hibernate_nonzero_holds() {
  _setup_windows; _powercfg STANDBYIDLE 0x00000000 0x00000000; _powercfg HIBERNATEIDLE 0x00000000 0x00000e10
  WINDOWS=1 _assert_holds
}
test_windows_too_few_hex_values_hold() {
  _setup_windows; _powercfg STANDBYIDLE 0x00000000 0x00000000
  echo "  Current AC Power Setting Index: 0x00000000" > "$TMP/fake/powercfg.HIBERNATEIDLE.out"
  WINDOWS=1 _assert_holds
}

test_a_hanging_probe_does_not_block_the_start() {
  _setup; _pm 'AC Power:\n sleep                0\n'; touch "$TMP/fake/pmset.hang"
  local t0=$SECONDS
  _assert_holds
  [ $((SECONDS - t0)) -le 8 ]; assert_exit 0 $? "the start waits about 5 s, not 30 s"
}
