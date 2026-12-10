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
}
_ka() {   # LINUX=1 _ka … runs the Linux branch; DENIED=1 refuses its inhibitor
  local os=darwin; [ -n "${LINUX:-}" ] && os=linux
  env PATH="$TMP/$os:${DENIED:+$TMP/fail:}$TMP/fake:$PATH" KOJI_KEEPAWAKE_BACKSTOP="${BACKSTOP:-30}" \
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
