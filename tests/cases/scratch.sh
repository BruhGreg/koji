#!/usr/bin/env bash
# tests/cases/scratch.sh — koji-scratch: only registered, disposable paths go,
# and only when they are done with (0.15.0).

SC="$KOJI/bin/koji-scratch"

# A koji project under $TMP whose docs live in .koji; build/ is ignored.
_proj() {
  P="$TMP/proj"; rm -rf "$P"; mkdir -p "$P"
  git -C "$P" -c init.defaultBranch=main init -q
  printf 'docs_dir: .koji\n' > "$P/.koji.yaml"
  printf 'build/\n.koji/runs/\n' > "$P/.gitignore"
  mkdir -p "$P/.koji/runs/kept" "$P/src"; echo k > "$P/.koji/runs/kept/final-result"; echo s > "$P/src/a"
  git -C "$P" add -A && git -C "$P" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm init
  mkdir -p "$P/build/out"; echo b > "$P/build/out/f"
}
# _sc <session> <args…>: koji-scratch as that session, in the project.
_sc() { local s="$1"; shift; ( cd "$P" && env KOJI_STATE_DIR="$TMP/state" CLAUDE_CODE_SESSION_ID="$s" "$SC" "$@" ); }
_tmpd() { mktemp -d "${TMPDIR:-/tmp}/koji-scratch-test.XXXXXX"; }

test_add_refuses_what_is_not_disposable() {
  _proj
  local p why
  for p in "$P" "$P/src" "$P/.git" "$P/.koji/runs/kept" "$HOME" /; do
    why=$(_sc s1 add "$p" 2>&1); assert_exit 2 $? "refused: $p"
    assert_contains "not registered" "$why" "$p says why"
  done
  ln -s "$P/build/out" "$TMP/link"; _sc s1 add "$TMP/link" 2>/dev/null; assert_exit 2 $? "a symlink"
  _sc s1 add "$(printf '%s/a\tb' "$TMP")" 2>/dev/null; assert_exit 2 $? "a tab in the path"
  local held; held=$(_tmpd); git -C "$held" init -q; echo x > "$held/t"; git -C "$held" add t
  _sc s1 add "$held" 2>/dev/null; assert_exit 2 $? "another checkout in TMPDIR"
  rm -rf "$held"
}

test_session_owns_its_build_paths() {
  _proj
  local mine theirs out
  mine=$(_tmpd); theirs=$(_tmpd)
  _sc s1 add "$mine"; _sc s1 add "$P/build/out"; _sc s2 add "$theirs"
  out=$(_sc s1 clean)
  assert_contains "removed 2" "$out" "s1 takes its own"
  [ ! -e "$mine" ] && [ ! -e "$P/build/out" ]; assert_exit 0 $? "s1's paths gone"
  [ -d "$theirs" ]; assert_exit 0 $? "s2's path stays"
  assert_not_contains "$theirs" "$out" "another session's wait is quiet"
  _sc s2 clean >/dev/null; [ ! -e "$theirs" ]; assert_exit 0 $? "s2 takes it at its own wrap"
}

test_a_run_dir_waits_for_koji_done_and_its_build_paths_wait_with_it() {
  _proj
  local run bld out
  run=$(_tmpd); bld=$(_tmpd)
  _sc s1 add "$run" --kind run --run "$(basename "$run")"
  _sc s1 add "$bld" --run "$(basename "$run")" --purpose signing
  out=$(_sc s1 clean)
  assert_contains "run not finished" "$out"; assert_contains "its run is not finished" "$out"
  [ -d "$run" ] && [ -d "$bld" ]; assert_exit 0 $? "both stay"
  : > "$run/koji-done"
  out=$(_sc s2 clean)   # any session's wrap: a finished run is finished
  [ ! -e "$run" ] && [ ! -e "$bld" ]; assert_exit 0 $? "both go once the run is done"
}

test_clean_run_takes_only_that_run() {
  _proj
  local r1 r2 b1
  r1=$(_tmpd); r2=$(_tmpd); b1=$(_tmpd)
  _sc s1 add "$r1" --kind run --run A; : > "$r1/koji-done"; _sc s1 add "$b1" --run A
  _sc s1 add "$r2" --kind run --run B; : > "$r2/koji-done"
  _sc s1 clean --run A >/dev/null
  [ ! -e "$r1" ] && [ ! -e "$b1" ] && [ -d "$r2" ]; assert_exit 0 $? "only run A"
  rm -rf "$r2"
}

test_a_folder_made_later_at_the_same_path_is_left_alone() {
  _proj
  local d out
  d=$(_tmpd); _sc s1 add "$d"; rmdir "$d"; mkdir "$d"; echo keep > "$d/x"
  out=$(_sc s1 clean)
  assert_contains "replaced since registered" "$out"
  assert_file_contains keep "$d/x" "never removed"
  assert_contains "nothing registered" "$(_sc s1 clean)" "and dropped from the registry"
  rm -rf "$d"
}

test_linux_reused_inode_with_a_different_birth_time_is_left_alone() {
  case "$OSTYPE" in linux*) ;; *) return 0 ;; esac
  _proj
  local r d m legacy out
  r=$(_tmpd); _sc s1 snap "$r" >/dev/null
  d=$(_tmpd); m=$(_tmpd); legacy=$(_tmpd)
  echo '4102444800.200000000' > "$r/started"
  # Hold device and inode fixed. Simulate a replacement just one nanosecond
  # later, including on filesystems that do not recycle inodes in this test.
  mkdir "$TMP/stat-bin"
  cat > "$TMP/stat-bin/stat" <<'SH'
#!/bin/sh
if [ "$2" = '%.9W' ] && { [ "$3" = "$BUILD_PATH" ] || [ "$3" = "$MARK_PATH" ] || [ "$3" = "$LEGACY_PATH" ]; }; then
  echo "4102444800.80000000$GENERATION"
else
  exec /usr/bin/stat "$@"
fi
SH
  chmod +x "$TMP/stat-bin/stat"
  local -x PATH="$TMP/stat-bin:$PATH" BUILD_PATH="$d" MARK_PATH="$m" LEGACY_PATH="$legacy" GENERATION=1
  _sc s1 add "$d"; _sc s1 mark "$r" "$m" "$legacy"; : > "$r/koji-done"
  # An unfinished 0.18 run has only device, inode and path in its mark.
  awk -F '\t' 'BEGIN { OFS = FS } NR == 2 { NF = 3 } { print }' "$r/made" > "$r/legacy"
  mv "$r/legacy" "$r/made"
  assert_contains "would remove" "$(_sc s1 finish --list "$r" | grep -F "$m")"
  GENERATION=2
  echo keep > "$d/x"; echo keep > "$m/x"; echo keep > "$legacy/x"
  out=$(_sc s1 finish "$r")
  assert_contains "replaced since it was marked" "$out"
  assert_file_contains keep "$m/x"
  assert_file_contains keep "$legacy/x"
  out=$(_sc s1 clean)
  assert_contains "replaced since registered" "$out"
  assert_file_contains keep "$d/x"
  rm -rf "$d" "$m" "$legacy" "$r"
}

test_dry_run_removes_nothing_and_clean_always_exits_0() {
  _proj
  local d out
  d=$(_tmpd); _sc s1 add "$d"
  out=$(_sc s1 clean --dry-run); assert_exit 0 $? "dry run"
  assert_contains "dry run" "$out"; [ -d "$d" ]; assert_exit 0 $? "still there"
  _sc s1 clean >/dev/null; assert_exit 0 $? "clean"
  _sc s1 clean >/dev/null; assert_exit 0 $? "clean with nothing registered"
}
