#!/usr/bin/env bash
# tests/cases/run-cleanup.sh — koji-scratch snap / mark / finish (0.16.0): a run removes
# only what it made, new, marked, not another run's and not in use.

SC="$KOJI/bin/koji-scratch"
TMP="$(cd "$TMP" && pwd -P)"   # the real path: lsof and the snapshots speak real paths

# A koji project $1 (default proj) under $TMP; build/, out/ and DerivedData/ are ignored.
_mkproj() {
  local d="$TMP/${1:-proj}"; rm -rf "$d"; mkdir -p "$d"
  git -C "$d" -c init.defaultBranch=main init -q
  printf 'docs_dir: .koji\n' > "$d/.koji.yaml"
  printf 'build/\nout/\nDerivedData/\n.koji/runs/\n' > "$d/.gitignore"
  mkdir -p "$d/src" "$d/.koji"; echo s > "$d/src/a"
  git -C "$d" add -A && git -C "$d" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm init
}
# The case's world: temp folder, state, a fake lsof that sees /dev/null open.
_proj() {
  rm -rf "$TMP/tmp" "$TMP/state" "$TMP/fakebin" "$TMP/lsof.mode" "$TMP/lsof.n"
  mkdir -p "$TMP/tmp" "$TMP/fakebin"
  _mkproj proj; P="$TMP/proj"; PR="$(cd "$P" && pwd -P)"
  cat > "$TMP/fakebin/lsof" <<'EOF'
#!/bin/sh
case "$(cat "$LSOF_MODE" 2>/dev/null)" in
  hang) sleep 30 ;;
  fail) exit 3 ;;
  empty) exit 0 ;;
  warn) echo p1; echo n/dev/null; [ -f "$LSOF_N" ] && cat "$LSOF_N"; exit 1 ;;
  *) echo p1; echo n/dev/null; [ -f "$LSOF_N" ] && cat "$LSOF_N"; exit 0 ;;
esac
EOF
  chmod +x "$TMP/fakebin/lsof"
}
_in() {   # _in <project dir> <args…>: koji-scratch in that checkout
  local d="$1"; shift
  ( cd "$d" && env KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/tmp" PATH="$TMP/fakebin:$PATH" LSOF_MODE="$TMP/lsof.mode" \
      LSOF_N="$TMP/lsof.n" KOJI_LSOF_TIMEOUT=${LSOF_T:-10} CLAUDE_CODE_SESSION_ID=s1 "$SC" "$@" )
}
_sc() { _in "$P" "$@"; }
_run() { mktemp -d "$TMP/tmp/run.XXXXXX"; }   # a run dir, snapped by the caller
_done() { : > "$1/koji-done"; }
_has_birth() {   # does this filesystem give birth times?
  : > "$TMP/.b"; local b
  b="$("$KOJI/bin/koji-py" -c 'import os,sys; print(os.lstat(sys.argv[1]).st_birthtime)' "$TMP/.b" 2>/dev/null)" || b="$(stat -c %W "$TMP/.b" 2>/dev/null)"
  case "$b" in ''|0|-*) return 1 ;; esac; return 0
}
_gone() { [ ! -e "$1" ] && [ ! -L "$1" ]; }

test_finish_removes_the_scratch_files_of_a_slice_built_ahead() {
  _proj; local R A; R=$(_run); _sc snap "$R" > /dev/null
  ( cd "$P" && "$KOJI/bin/koji-loop" start "$R" gate-g1 gate 1 && "$KOJI/bin/koji-tree-snapshot" capture "$R/gate-g1-attempt-0.tree" ) > /dev/null
  A=$(cd "$P" && "$KOJI/bin/koji-slices" ahead "$R" g1 api 2>/dev/null) || { _fail "ahead"; return; }
  ( cd "$R"/work/*/api && mkdir db && echo big > db/data ); assert_exit 0 $? "its scratch folder is there"; ( cd "$P" && "$KOJI/bin/koji-slices" drop "$A" ) > /dev/null 2>&1
  _done "$R"; _sc finish "$R" > "$TMP/out" 2>&1; _gone "$R"; assert_exit 0 $? "$(cat "$TMP/out")"
}

test_snap_writes_the_snapshot_started_work_and_the_index() {
  _proj; echo x > "$P/loose.txt"; mkdir "$TMP/tmp/before"
  local R out; R=$(_run)
  out=$(_sc snap "$R"); assert_exit 0 $? "snap"
  assert_contains "$R/work" "$out"; assert_contains "koji-scratch mark" "$out"
  assert_eq 1 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "one line"
  assert_eq "# end" "$(tail -n 1 "$R/snapshot")" "end line"
  assert_file_contains "# root $PR" "$R/snapshot" "the checkout is a root"
  assert_file_contains "# root $(cd "$TMP/tmp" && pwd -P)" "$R/snapshot" "TMPDIR is a root"
  assert_file_contains "$PR/loose.txt" "$R/snapshot" "an untracked top-level file"
  assert_file_contains "$PR/src" "$R/snapshot" "a tracked top-level folder"
  assert_file_contains "$PR/.gitignore" "$R/snapshot" "every top-level entry"
  assert_file_contains "/before" "$R/snapshot" "a TMPDIR entry"
  [ -d "$R/work" ]; assert_exit 0 $? "work/"
  case "$(cat "$R/started")" in *.*) _ok ;; *) _fail "started is a float: $(cat "$R/started")" ;; esac
  assert_file_contains "$(cd "$R" && pwd -P)" "$(ls "$TMP"/state/runs/run-* | head -n 1)" "index entry"
  assert_contains "run" "$(_sc list)" "registered as a run"
  _sc snap "$P/src" 2>/dev/null; assert_exit 2 $? "a run dir that is not disposable"
  _sc snap "$TMP/nope" 2>/dev/null; assert_exit 2 $? "no such run dir"
}

test_marked_new_entries_go_and_the_line_says_so() {
  _proj
  local R tmpd out; R=$(_run); _sc snap "$R" >/dev/null
  tmpd=$(mktemp -d "$TMP/tmp/new.XXXXXX"); echo x > "$tmpd/f"
  mkdir -p "$P/out/o"; echo x > "$P/out/o/f"            # a new git-ignored top-level folder
  _sc mark "$R" "$tmpd" "$P/out"; assert_exit 0 $? "mark"
  assert_eq 2 "$(wc -l < "$R/made" | tr -d ' ')" "two lines in made"
  _done "$R"
  out=$(_sc finish "$R"); assert_exit 0 $? "finish"
  assert_contains "koji cleanup: removed 3" "$out"
  _gone "$tmpd" && _gone "$P/out"; assert_exit 0 $? "both gone"
  _gone "$R"; assert_exit 0 $? "and the run dir"
}

test_birth_time_paths_deeper_than_a_root_child() {
  _has_birth || { echo "  (skip: no birth time here)"; return; }
  _proj
  mkdir -p "$P/build/old"; local R out; R=$(_run); _sc snap "$R" >/dev/null
  mkdir -p "$P/build/new" "$TMP/dd/DerivedData/App"; echo x > "$P/build/new/f"
  _sc mark "$R" "$P/build/new" "$P/build/old" "$TMP/dd/DerivedData/App"
  _done "$R"; out=$(_sc finish "$R")
  assert_contains "removed 3" "$out"
  _gone "$P/build/new"; assert_exit 0 $? "new build output goes"
  _gone "$TMP/dd/DerivedData/App"; assert_exit 0 $? "a DerivedData child goes, on any volume"
  [ -d "$P/build/old" ]; assert_exit 0 $? "born before the run: stays"
  assert_contains "build/old" "$out"; assert_contains "born before the run started" "$out"
  rm -rf "$TMP/dd"
}

test_an_unmarked_new_entry_stays_and_is_named() {
  _proj
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  mkdir "$TMP/tmp/stray"; head -c 20000 /dev/zero > "$TMP/tmp/stray/big"
  _done "$R"; out=$(_sc finish "$R")
  assert_contains "new, not marked:" "$out"; assert_contains "$TMP/tmp/stray" "$out"
  [ -d "$TMP/tmp/stray" ]; assert_exit 0 $? "stays"
  # more than five: the top five and a count
  local i; for i in 1 2 3 4 5 6 7; do mkdir "$TMP/tmp/more$i"; done
  R=$(_run); _sc snap "$R" >/dev/null; for i in 1 2 3 4 5 6 7; do mkdir "$TMP/tmp/later$i"; done
  _done "$R"; out=$(_sc finish "$R")
  assert_contains "+" "$out"; assert_contains "more" "$out"
}

test_each_refusal_keeps_the_path_and_says_why() {
  _proj
  local R out arch own link used; R=$(_run); _sc snap "$R" >/dev/null
  echo x > "$P/untracked.txt"                                   # untracked, not ignored
  mkdir -p "$P/.koji/stuff"; echo x > "$P/.koji/stuff/f"          # the koji docs folder
  arch=$(mktemp -d "$TMP/tmp/arch.XXXXXX"); mkdir "$arch/App.xcarchive"
  mkdir -p "$TMP/tmp/Xcode/Archives/one"                          # an Xcode/Archives component
  own=$(mktemp -d "$TMP/tmp/own.XXXXXX"); ln -s "$P/src" "$TMP/tmp/lnk"
  used=$(mktemp -d "$TMP/tmp/used.XXXXXX"); echo x > "$used/open.txt"; echo "n$used/open.txt" > "$TMP/lsof.n"
  _sc mark "$R" "$P/untracked.txt" "$P/.koji/stuff" "$arch" "$TMP/tmp/Xcode/Archives/one" "$TMP/tmp/lnk" "$used" 2>/dev/null
  assert_exit 0 $? "mark takes them: the rules run at finish"
  _done "$R"; out=$(_sc finish "$R"); assert_exit 0 $? "finish"
  assert_contains "removed 1" "$out"
  assert_contains "not ignored by git" "$out"; assert_contains "koji docs" "$out"
  assert_contains "xcarchive" "$out"; assert_contains "Xcode/Archives" "$out"
  assert_contains "a symlink" "$out"; assert_contains "in use" "$out"
  [ -e "$P/untracked.txt" ] && [ -d "$P/.koji/stuff" ] && [ -d "$arch/App.xcarchive" ] && [ -d "$TMP/tmp/Xcode/Archives/one" ] \
    && [ -L "$TMP/tmp/lnk" ] && [ -f "$used/open.txt" ]; assert_exit 0 $? "all still there"
  _gone "$R"; assert_exit 0 $? "the finished run dir goes"
}

test_an_outside_path_is_kept_with_its_size() {
  _proj
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  mkdir -p "$TMP/elsewhere/thing"; echo x > "$TMP/elsewhere/thing/f"
  _sc mark "$R" "$TMP/elsewhere/thing"; _done "$R"; out=$(_sc finish "$R")
  assert_contains "outside" "$out"; assert_contains "KB" "$out"
  [ -d "$TMP/elsewhere/thing" ]; assert_exit 0 $? "stays"
}

test_a_path_through_a_symlinked_parent_is_resolved() {
  _proj
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  ln -s "$TMP/tmp" "$TMP/viaLink"; mkdir "$TMP/tmp/real-new"
  _sc mark "$R" "$TMP/viaLink/real-new"; assert_exit 0 $? "mark"
  assert_file_contains "$(cd "$TMP/tmp" && pwd -P)/real-new" "$R/made" "the real path is recorded"
  _done "$R"; out=$(_sc finish "$R"); assert_contains "removed 2" "$out"
  _gone "$TMP/tmp/real-new"; assert_exit 0 $? "gone"
  mkdir "$TMP/tmp/dirlink-target"; ln -s "$TMP/tmp/dirlink-target" "$TMP/tmp/thelink"
  R=$(_run); _sc snap "$R" >/dev/null
  _sc mark "$R" "$TMP/tmp/thelink/"; _done "$R"; out=$(_sc finish "$R")
  assert_contains "a symlink" "$out"; [ -L "$TMP/tmp/thelink" ] && [ -d "$TMP/tmp/dirlink-target" ]; assert_exit 0 $? "a symlink stays, and so does its target"
}

test_mark_refuses_only_malformed_input() {
  _proj
  local R; R=$(_run); _sc snap "$R" >/dev/null
  _sc mark "$R" "$TMP/tmp/nope" 2>"$TMP/err"; assert_exit 2 $? "a missing path"; assert_contains "does not exist" "$(cat "$TMP/err")"
  _sc mark "$R" "$(printf '%s/a\tb' "$TMP")" 2>/dev/null; assert_exit 2 $? "a tab"
  mkdir "$TMP/tmp/x"; _sc mark "$(_run)" "$TMP/tmp/x" 2>/dev/null; assert_exit 2 $? "a run dir with no snapshot"
  _sc mark "$R" "$TMP/tmp/x" "$TMP/tmp/nope" 2>/dev/null; assert_exit 2 $? "one bad path"
  [ ! -s "$R/made" ]; assert_exit 0 $? "marks nothing then"
  _sc mark "$R" "$TMP/tmp/x"; _sc mark "$R" "$TMP/tmp/x"
  assert_eq 1 "$(wc -l < "$R/made" | tr -d ' ')" "marked twice, recorded once"
}

test_two_checkouts_one_run_never_removes_the_others_files() {
  _proj; _mkproj proj2; local P2="$TMP/proj2"
  local A B out af holder; A=$(_run); B=$(_run)
  _in "$P" snap "$A" >/dev/null; _in "$P2" snap "$B" >/dev/null
  af=$(mktemp -d "$TMP/tmp/a-new.XXXXXX"); holder="$TMP/tmp/holder"; mkdir -p "$holder/af"; echo x > "$holder/af/f"
  _in "$P" mark "$A" "$af" "$holder/af"
  _in "$P2" mark "$B" "$af" "$holder"; _done "$B"
  out=$(_in "$P2" finish "$B")
  assert_contains "another run's" "$out"; assert_contains "removed 1" "$out"
  [ -d "$af" ] && [ -f "$holder/af/f" ]; assert_exit 0 $? "A's files and the folder holding them stay"
  _done "$A"; out=$(_in "$P" finish "$A")
  assert_contains "removed 3" "$out"; _gone "$af"; assert_exit 0 $? "A takes its own"
}

test_a_path_replaced_after_its_mark_stays() {
  _proj
  local R out d; R=$(_run); _sc snap "$R" >/dev/null
  d=$(mktemp -d "$TMP/tmp/swap.XXXXXX"); _sc mark "$R" "$d"
  rmdir "$d"; mkdir "$d"; echo mine > "$d/x"
  _done "$R"; out=$(_sc finish "$R")
  assert_contains "replaced since it was marked" "$out"; assert_file_contains mine "$d/x" "left alone"
}

test_a_folder_there_before_the_run_stays_even_when_ignored_later() {
  _proj
  mkdir -p "$P/early"; echo x > "$P/early/f"                    # untracked, not ignored, before the run
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  echo 'early/' >> "$P/.gitignore"
  _sc mark "$R" "$P/early"; _done "$R"; out=$(_sc finish "$R")
  assert_contains "was there before the run" "$out"; [ -d "$P/early" ]; assert_exit 0 $? "stays"
}

test_an_incomplete_snapshot_removes_nothing() {
  _proj
  local R out d; R=$(_run); _sc snap "$R" >/dev/null
  d=$(mktemp -d "$TMP/tmp/new.XXXXXX"); _sc mark "$R" "$d"
  grep -v '^# end$' "$R/snapshot" > "$R/s2"; mv "$R/s2" "$R/snapshot"
  _done "$R"; out=$(_sc finish "$R")
  assert_contains "no complete snapshot" "$out"; [ -d "$d" ]; assert_exit 0 $? "stays"
  R=$(_run); _sc snap "$R" >/dev/null; d=$(mktemp -d "$TMP/tmp/new.XXXXXX"); _sc mark "$R" "$d"; rm -f "$R/snapshot"; _done "$R"
  out=$(_sc finish "$R"); [ -d "$d" ]; assert_exit 0 $? "no snapshot at all: stays"
}

_pyscan() {   # _pyscan — a koji tree whose koji-py loads a sitecustomize: the entry named $SCAN_NAME fails its stat with $SCAN_EXC
  local f; rm -rf "$TMP/pk"; mkdir -p "$TMP/pk/bin" "$TMP/pk/site" "$TMP/pk/shim"
  for f in "$KOJI"/bin/*; do [ "${f##*/}" = koji-py ] || ln -s "$f" "$TMP/pk/bin/"; done
  cat > "$TMP/pk/site/sitecustomize.py" <<'PY'
import os
_scandir = os.scandir
class _E:
    def __init__(self, e): self._e = e; self.name = e.name
    def stat(self, follow_symlinks=True):
        if self.name == os.environ.get("SCAN_NAME"):
            raise getattr(__import__("builtins"), os.environ["SCAN_EXC"])(2, "injected")
        return self._e.stat(follow_symlinks=follow_symlinks)
class _It:
    def __init__(self, it): self._it = it
    def __enter__(self): return self
    def __exit__(self, *a): self._it.close()
    def __iter__(self): return self
    def __next__(self): return _E(next(self._it))
def scandir(p="."): return _It(_scandir(p))
os.scandir = scandir
PY
  printf '#!/bin/sh\n[ "$1" = -I ] && shift\nexec %s "$@"\n' "'$(command -v python3)'" > "$TMP/pk/shim/python3"
  printf '#!/bin/sh\nPYTHONPATH=%s; export PYTHONPATH; PATH=%s:$PATH; export PATH; exec %s "$@"\n' "'$TMP/pk/site'" "'$TMP/pk/shim'" "'$KOJI/bin/koji-py'" > "$TMP/pk/bin/koji-py"
  chmod +x "$TMP/pk/bin/koji-py" "$TMP/pk/shim/python3"
}

test_an_entry_that_vanishes_during_snap_does_not_spoil_the_snapshot() {
  _proj
  local R; mkdir -p "$TMP/tmp/old" "$TMP/tmp/gone-soon"; _pyscan
  R=$(_run)
  ( cd "$P" && env SCAN_NAME=gone-soon SCAN_EXC=FileNotFoundError KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/tmp" CLAUDE_CODE_SESSION_ID=s1 "$TMP/pk/bin/koji-scratch" snap "$R" >/dev/null 2>&1 )
  assert_eq "# end" "$(tail -n 1 "$R/snapshot")" "the snapshot is still complete"
  grep -qF "$TMP/tmp/old" "$R/snapshot"; assert_exit 0 $? "the old entry is listed"
  grep -qF "$TMP/tmp/gone-soon" "$R/snapshot"; assert_exit 1 $? "the vanished entry is absent"
}

test_an_unreadable_entry_during_snap_leaves_no_end_line() {
  _proj
  local R; mkdir -p "$TMP/tmp/old" "$TMP/tmp/denied"; _pyscan
  R=$(_run)
  ( cd "$P" && env SCAN_NAME=denied SCAN_EXC=PermissionError KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/tmp" CLAUDE_CODE_SESSION_ID=s1 "$TMP/pk/bin/koji-scratch" snap "$R" >/dev/null 2>&1 )
  [ -f "$R/snapshot" ] && [ "$(tail -n 1 "$R/snapshot")" != "# end" ]; assert_exit 0 $? "no end line"
}

test_a_tmpdir_that_is_not_a_folder_leaves_no_end_line() {
  _proj
  local R; mkdir -p "$P/build"; R=$(mktemp -d "$P/build/run.XXXXXX")
  ( cd "$P" && env KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/no-such-tmp" CLAUDE_CODE_SESSION_ID=s1 "$SC" snap "$R" >/dev/null 2>&1 )
  [ -f "$R/snapshot" ] && [ "$(tail -n 1 "$R/snapshot")" != "# end" ]; assert_exit 0 $? "no end line"
}

test_an_interrupted_run_keeps_everything_at_finish_and_at_the_sweep() {
  _proj
  local R out d; R=$(_run); _sc snap "$R" >/dev/null
  d=$(mktemp -d "$TMP/tmp/new.XXXXXX"); _sc mark "$R" "$d"
  out=$(_sc finish "$R"); assert_contains "run not finished" "$out"
  [ -d "$d" ] && [ -d "$R" ]; assert_exit 0 $? "finish: all stay"
  # the 7-day sweep
  local reg; reg=$(ls "$TMP"/state/scratch/*.tsv); awk -F'\t' 'BEGIN{OFS="\t"} { $1 = 1; print }' "$reg" > "$reg.n" && mv "$reg.n" "$reg"
  out=$(_sc clean); assert_contains "unfinished run with marked paths" "$out"
  [ -d "$d" ] && [ -d "$R" ]; assert_exit 0 $? "sweep: all stay"
  : > "$R/made"                                                     # nothing marked: the old 7-day rule
  out=$(_sc clean); _gone "$R"; assert_exit 0 $? "with no marks the old run goes at 7 days: $out"
}

test_a_keep_file_keeps_everything() {
  _proj
  local R out d; R=$(_run); _sc snap "$R" >/dev/null
  d=$(mktemp -d "$TMP/tmp/new.XXXXXX"); _sc mark "$R" "$d"; echo plan > "$R/seed-original.md"
  : > "$R/keep"; _done "$R"
  out=$(_sc finish "$R"); assert_contains "keep" "$out"
  [ -d "$d" ] && [ -f "$R/seed-original.md" ]; assert_exit 0 $? "finish removes nothing"
  out=$(_sc clean); [ -f "$R/seed-original.md" ]; assert_exit 0 $? "a finished run with keep survives a sweep: $out"
  assert_contains "has a keep file" "$out"
  local reg; reg=$(ls "$TMP"/state/scratch/*.tsv); awk -F'\t' 'BEGIN{OFS="\t"} { $1 = 1; print }' "$reg" > "$reg.n" && mv "$reg.n" "$reg"
  rm -f "$R/koji-done"; : > "$R/made"
  out=$(_sc clean); [ -f "$R/seed-original.md" ]; assert_exit 0 $? "a kept seed older than 7 days survives: $out"
  assert_contains "$R" "$out" "and is named"
}

test_unattended_alone_does_not_keep() {
  _proj
  local R out d; R=$(_run); _sc snap "$R" >/dev/null
  d=$(mktemp -d "$TMP/tmp/new.XXXXXX"); _sc mark "$R" "$d"; : > "$R/unattended"; _done "$R"
  out=$(_sc finish "$R"); _gone "$d" && _gone "$R"; assert_exit 0 $? "cleaned up: $out"
}

test_finish_list_changes_nothing() {
  _proj
  local R out d; R=$(_run); _sc snap "$R" >/dev/null
  d=$(mktemp -d "$TMP/tmp/new.XXXXXX"); mkdir "$TMP/tmp/unmarked"; _sc mark "$R" "$d"; _done "$R"
  local before; before=$(cat "$R/made")
  out=$(_sc finish "$R" --list); assert_exit 0 $? "list"
  assert_contains "would remove" "$out"; assert_contains "$d" "$out"; assert_contains "$TMP/tmp/unmarked" "$out"
  [ -d "$d" ] && [ -d "$R" ] && [ -d "$TMP/tmp/unmarked" ]; assert_exit 0 $? "nothing removed"
  assert_eq "$before" "$(cat "$R/made")" "made unchanged"
}

test_an_unfinished_run_on_the_same_line_still_protects_what_it_marked() {
  _proj
  local A B A2 out x y; A=$(_run); B=$(_run); A2=$(_run)
  _sc snap "$A" >/dev/null; _sc snap "$B" >/dev/null; _sc snap "$A2" >/dev/null
  x="$B/work/x"; mkdir -p "$x"; y=$(mktemp -d "$TMP/tmp/new.XXXXXX")
  _sc mark "$A" "$x"; _sc mark "$A2" "$x" "$y"; _sc mark "$B" "$y"; _done "$A"; _done "$A2"
  out=$(_sc finish "$A"); assert_contains "another run's" "$out"; [ -d "$x" ]; assert_exit 0 $? "alone: kept (B is live and holds it)"
  assert_not_contains "would remove" "$(_sc finish "$A2" "$B" --list | grep marked)" "the list says the same"
  out=$(_sc finish "$A2" "$B"); assert_contains "removed 1" "$out" "only the run folder of A2"
  [ -d "$x" ] && [ -d "$y" ]; assert_exit 0 $? "with B on the line too: $out"
  [ -d "$B" ]; assert_exit 0 $? "B has no koji-done: stays"
  _done "$B"; out=$(_sc finish "$B"); _gone "$y" && _gone "$B"; assert_exit 0 $? "B finishes: both go: $out"
}

# The folder of a run is gone: its builds still wait 7 days, but the report does not call the run "not finished".
test_a_bare_clean_does_not_report_a_missing_run_folder() {
  local how R b out
  for how in alone build; do
    _proj; R=$(_run); _sc snap "$R" >/dev/null; b="$TMP/tmp/a-build"
    [ "$how" = alone ] || { mkdir "$b"; _sc add "$b" --run "$(basename "$R")"; }
    rm -r "$R"; out=$(_sc clean)
    assert_not_contains "$R" "$out" "$how"; assert_not_contains "run not finished" "$out" "$how"
    assert_contains "$R" "$(_sc list)" "$how: it stays registered"
    assert_contains "its folder is gone; its builds wait 7 days" "$(cat "$TMP"/state/scratch/*.log)" "$how: the record says why"
    if [ "$how" = alone ]; then assert_not_contains "kept" "$out"
    else
      [ -d "$b" ]; assert_exit 0 $? "its build stays: $out"
      assert_contains "kept 1: $b (its run is not finished or is kept, or its folder is gone)" "$out"
    fi
  done
}

# Two runs can have one folder name. A build names its run by that name only.
test_a_build_waits_until_every_run_with_its_name_is_done() {
  local how A B b out
  for how in finish clean; do
    _proj; A="$TMP/tmp/dup"; B="$TMP/tmp/sub/dup"; b="$TMP/tmp/dup-build"; mkdir -p "$A" "$B"
    _sc snap "$A" >/dev/null; _sc snap "$B" >/dev/null; mkdir "$b"
    _sc add "$b" --run dup; _sc mark "$A" "$b"; _done "$A"
    if [ "$how" = finish ]; then out=$(_sc finish "$A"); else out=$(_sc clean); fi
    [ -d "$b" ] && _gone "$A"; assert_exit 0 $? "$how: A goes, the build of B stays, also when A marked it: $out"
    _done "$B"; if [ "$how" = finish ]; then out=$(_sc finish "$B"); else out=$(_sc clean); fi
    _gone "$b" && _gone "$B"; assert_exit 0 $? "$how: both are done: $out"
  done
}

test_a_build_waits_while_its_run_stays() {
  local how why R A b out
  for how in finish clean; do for why in unfinished keep; do
    _proj; R=$(_run); _sc snap "$R" >/dev/null; b="$TMP/tmp/a-build"; mkdir "$b"; _sc add "$b" --run "$(basename "$R")"
    case "$why" in keep) _done "$R"; : > "$R/keep" ;; esac
    if [ "$how" = finish ]; then out=$(_sc finish "$R"; _sc clean --run "$(basename "$R")"); else out=$(_sc clean); fi
    [ -d "$b" ] && [ -d "$R" ]; assert_exit 0 $? "$how, $why: both stay: $out"
    _done "$R"; rm -f "$R/keep"; if [ "$how" = finish ]; then out=$(_sc finish "$R"); else out=$(_sc clean); fi
    _gone "$b" && _gone "$R"; assert_exit 0 $? "$how, $why: then both go: $out"
  done; done
  # Named by the owner, and nothing is left of its folder: nothing keeps the build.
  _proj; R=$(_run); _sc snap "$R" >/dev/null; b="$TMP/tmp/a-build"; mkdir "$b"; _sc add "$b" --run "$(basename "$R")"; rm -r "$R"
  out=$(_sc clean); [ -d "$b" ]; assert_exit 0 $? "a bare clean waits its 7 days: $out"
  out=$(_sc clean --run "$(basename "$R")"); _gone "$b"; assert_exit 0 $? "clean --run, its folder gone: $out"
  # Another folder has taken its place: it holds nothing of this name open, and it is never koji's to remove.
  for why in plain marks; do
    _proj; R="$TMP/tmp/dup"; A="$TMP/tmp/sub/dup"; b="$TMP/tmp/a-build"; mkdir -p "$R" "$A" "$TMP/tmp/new"
    _sc snap "$R" >/dev/null; _sc snap "$A" >/dev/null; mkdir "$b"; _sc add "$b" --run dup; [ "$why" = plain ] || _sc mark "$A" "$b"
    rm -r "$R"; mv "$TMP/tmp/new" "$R"; _done "$A"
    [ "$why" = plain ] || assert_contains "would remove"$'\t'"$b" "$(_sc finish --list "$A")" "the list says the same"
    out=$(_sc finish "$A"); _gone "$b" && _gone "$A" && [ -d "$R" ]; assert_exit 0 $? "the other folder replaced, $why: $out"
    assert_not_contains "kept" "$out" "$why: nothing is left for a later cleanup"
  done
  # The new folder is not a run of koji, also when it says that it is done: the marks of A free nothing of the gone one.
  _proj; R="$TMP/tmp/dup"; A=$(_run); b="$TMP/tmp/a-build"; mkdir -p "$R" "$TMP/tmp/new"; _sc snap "$R" >/dev/null; _sc snap "$A" >/dev/null
  mkdir "$b"; _sc add "$b" --run dup; _sc mark "$A" "$b"; rm -r "$R"; mv "$TMP/tmp/new" "$R"; _done "$R"; _done "$A"
  out=$(_sc finish "$A" "$R"); [ -d "$b" ] && _gone "$A" && [ -d "$R" ]; assert_exit 0 $? "a folder that only took the name: $out"
  # The folder of a run with another name is gone: a finished run that marked its build cannot remove it.
  _proj; R=$(_run); A=$(_run); _sc snap "$R" >/dev/null; _sc snap "$A" >/dev/null; b="$TMP/tmp/a-build"; mkdir "$b"; _sc add "$b" --run "$(basename "$R")"
  _sc mark "$A" "$b"; rm -r "$R"; _done "$A"; out=$(RUNS=" $(basename "$R") " _sc finish "$A"; _sc clean --run "$(basename "$A")"); [ -d "$b" ] && _gone "$A"; assert_exit 0 $? "another run's build, also with a RUNS from the caller's shell: $out"
  # An old run that has no records to lose expires, and its build goes with it. One with marks stays, and so does its build.
  for why in plain marks; do
    _proj; R=$(_run); _sc snap "$R" >/dev/null; b="$TMP/tmp/a-build"; mkdir "$b" "$TMP/tmp/m"; _sc add "$b" --run "$(basename "$R")"
    [ "$why" = plain ] || _sc mark "$R" "$TMP/tmp/m"
    for out in "$TMP/state/scratch"/*.tsv; do awk -F'\t' -v OFS='\t' '{ $1 -= 700000; print }' "$out" > "$TMP/reg" && cat "$TMP/reg" > "$out"; done
    out=$(_sc clean)
    if [ "$why" = plain ]; then _gone "$b" && _gone "$R"; else [ -d "$b" ] && [ -d "$R" ]; fi; assert_exit 0 $? "over 7 days, $why: $out"
  done
  # Only a bare clean lets it expire: the finish of another run does not.
  _proj; R=$(_run); A=$(_run); _sc snap "$R" >/dev/null; _sc snap "$A" >/dev/null; b="$TMP/tmp/a-build"; mkdir "$b"; _sc add "$b" --run "$(basename "$R")"; _sc mark "$A" "$b"
  for out in "$TMP/state/scratch"/*.tsv; do awk -F'\t' -v OFS='\t' '{ $1 -= 700000; print }' "$out" > "$TMP/reg" && cat "$TMP/reg" > "$out"; done
  _done "$A"; out=$(_sc finish "$A"); [ -d "$b" ] && [ -d "$R" ] && _gone "$A"; assert_exit 0 $? "over 7 days, the finish of another run: $out"
}

test_a_finished_runs_marks_go_through_the_rules_at_the_sweep() {
  _proj
  local R out d keepme; R=$(_run); _sc snap "$R" >/dev/null
  d=$(mktemp -d "$TMP/tmp/new.XXXXXX"); keepme=$(mktemp -d "$TMP/tmp/new.XXXXXX"); ln -s "$P/src" "$TMP/tmp/lk2"
  _sc mark "$R" "$d" "$TMP/tmp/lk2"; _done "$R"
  out=$(_sc clean); assert_contains "removed" "$out"
  _gone "$d" && _gone "$R"; assert_exit 0 $? "the new one and the run dir go"
  [ -L "$TMP/tmp/lk2" ]; assert_exit 0 $? "a symlink stays"; assert_contains "a symlink" "$out"
}

test_old_registrations_are_still_honored() {
  _proj
  local R bld; R=$(_run); bld=$(mktemp -d "$TMP/tmp/b.XXXXXX")
  _sc add "$R" --kind run --run "$(basename "$R")"; _sc add "$bld" --run "$(basename "$R")"; _done "$R"
  _sc finish "$R" >/dev/null
  _gone "$R" && _gone "$bld"; assert_exit 0 $? "a finish takes the run's old-style registrations"
}

# lsof: unknown answers keep everything; exit 1 with records is normal; none installed is said.
_lsof_case() {   # _lsof_case <mode> → prints finish's line; leaves $D
  _proj
  local R; R=$(_run); _sc snap "$R" >/dev/null
  D=$(mktemp -d "$TMP/tmp/new.XXXXXX"); _sc mark "$R" "$D"; _done "$R"
  printf '%s' "$1" > "$TMP/lsof.mode"
  printf '%s' "$D" > "$TMP/D"
  _sc finish "$R"
}
test_lsof_unknown_keeps_everything() {
  local out m D
  for m in fail empty; do
    out=$(_lsof_case $m); D=$(cat "$TMP/D"); assert_contains "open files unknown" "$out" "$m"; [ -d "$D" ]; assert_exit 0 $? "$m: stays"
  done
  LSOF_T=1; out=$(_lsof_case hang); unset LSOF_T; D=$(cat "$TMP/D")
  assert_contains "open files unknown" "$out" "hang"; [ -d "$D" ]; assert_exit 0 $? "hang: stays"
  out=$(_lsof_case warn); D=$(cat "$TMP/D"); assert_contains "removed 2" "$out" "exit 1 with records"; _gone "$D"; assert_exit 0 $? "warn: goes"
}
test_lsof_missing_is_said() {
  local bin="$TMP/nolsof" t out R
  _proj; rm -rf "$bin"; mkdir -p "$bin"
  for t in bash sh env git python3 python awk sed grep find ls stat du mkdir mv rm cat tail head sort tr wc date id dirname basename mktemp sleep uname rmdir sed tee cut xargs expr printf readlink cp ln touch kill ps cksum; do
    [ -x "$(command -v $t 2>/dev/null)" ] && ln -sf "$(command -v $t)" "$bin/$t"
  done
  R=$(_run); ( cd "$P" && env KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/tmp" PATH="$bin" CLAUDE_CODE_SESSION_ID=s1 "$SC" snap "$R" >/dev/null )
  D=$(mktemp -d "$TMP/tmp/new.XXXXXX"); ( cd "$P" && env KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/tmp" PATH="$bin" CLAUDE_CODE_SESSION_ID=s1 "$SC" mark "$R" "$D" )
  _done "$R"
  out=$( cd "$P" && env KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/tmp" PATH="$bin" CLAUDE_CODE_SESSION_ID=s1 "$SC" finish "$R" )
  assert_contains "no lsof" "$out"; _gone "$D"; assert_exit 0 $? "the check is skipped, the path goes"
}

# A state folder koji may not write (read-only, or Codex's workspace-write
# sandbox, probed 2026-12-14): snap fails at once, and finish still removes the
# run dir, as 0.15's `rm -r` did. Root ignores modes, so those runs skip.
_ro() { mkdir -p "$1"; chmod 555 "$1"; if [ -w "$1" ]; then chmod 755 "$1"; return 1; fi; }
test_a_read_only_state_dir_still_removes_the_run_dir() {
  _proj; _ro "$TMP/state" || { _ok; return; }
  local R out t; R=$(_run); t=$SECONDS
  out=$(_sc snap "$R" 2>&1); assert_exit 2 $? "snap cannot register"
  assert_contains "cannot write" "$out"; [ $((SECONDS - t)) -lt 5 ] && _ok || _fail "snap waited for a lock it can never take"
  _done "$R"; out=$(_sc finish "$R"); assert_exit 0 $? "finish"
  _gone "$R" && _ok || _fail "the run dir was left behind"
  assert_contains "removed 1 (" "$out"
  assert_not_contains "run dir not removed" "$out"
  chmod 755 "$TMP/state"
}
test_a_read_only_state_dir_says_why_a_run_dir_stays() {
  _proj; local R1 R2 R3 R4 R5 R6 R7 out; R1=$(_run); _sc snap "$R1" >/dev/null; _done "$R1"   # registered while it could write
  R2=$(_run); R3=$(_run)
  _ro "$TMP/state/scratch" || { _ok; return; }
  out=$(_sc finish "$R1"); [ -d "$R1" ]; assert_exit 0 $? "stays"
  assert_contains "(cannot write $TMP/state/scratch)" "$out"
  _sc snap "$R2" --allow-unregistered >/dev/null 2>&1; _sc snap "$R3" --allow-unregistered >/dev/null 2>&1
  mkdir -p "$R2/work"; git init -q "$R2/work/co"; _done "$R2"
  out=$(_sc finish "$R2"); assert_contains "(holds a git checkout: work/co (" "$out"
  mv "$R3" "$R3.old"; cp -R "$R3.old" "$R3"; _done "$R3"   # the marker came along, the folder is another one
  out=$(_sc finish "$R3"); [ -d "$R3" ]; assert_exit 0 $? "a copy stays"
  assert_contains "replaced since it was registered" "$out"
  # Replaced while lsof runs: the identity is read last, right before the removal.
  R4=$(_run); _sc snap "$R4" --allow-unregistered >/dev/null 2>&1; _done "$R4"
  cp "$TMP/fakebin/lsof" "$TMP/fakebin/lsof.real"
  printf '#!/bin/sh\n[ -e "%s.old" ] || { mv "%s" "%s.old"; cp -R "%s.old" "%s"; echo new > "%s/mine"; }\nexec "%s" "$@"\n' "$R4" "$R4" "$R4" "$R4" "$R4" "$R4" "$TMP/fakebin/lsof.real" > "$TMP/fakebin/lsof"
  out=$(_sc finish "$R4"); [ -f "$R4/mine" ]; assert_exit 0 $? "a folder that came during lsof stays: $out"
  # Another unregistered run of this checkout: its own marker matches its own folder.
  R5=$(_run); _sc snap "$R5" --allow-unregistered >/dev/null 2>&1; _done "$R5"
  R6=$(_run); _sc snap "$R6" --allow-unregistered >/dev/null 2>&1; echo new > "$R6/mine"
  printf '#!/bin/sh\n[ -e "%s.old" ] || { mv "%s" "%s.old"; mv "%s" "%s"; }\nexec "%s" "$@"\n' "$R5" "$R5" "$R5" "$R6" "$R5" "$TMP/fakebin/lsof.real" > "$TMP/fakebin/lsof"
  out=$(_sc finish "$R5"); [ -f "$R5/mine" ]; assert_exit 0 $? "another run that took the name during lsof stays: $out"
  # The same inode (Linux reuses them), but a run that is not done.
  R7=$(_run); _sc snap "$R7" --allow-unregistered >/dev/null 2>&1; _done "$R7"
  printf '#!/bin/sh\nrm -f "%s/koji-done"\nexec "%s" "$@"\n' "$R7" "$TMP/fakebin/lsof.real" > "$TMP/fakebin/lsof"
  out=$(_sc finish "$R7"); [ -d "$R7" ]; assert_exit 0 $? "an unfinished run on the same inode stays: $out"
  chmod 755 "$TMP/state/scratch"
}
test_a_read_only_registry_never_frees_the_build_around_a_run() {
  _proj; local R b D out; R="$TMP/tmp/dup"; b="$TMP/tmp/a-build"; D="$b/dup"; mkdir "$R"; _sc snap "$R" >/dev/null; mkdir "$b"; _sc add "$b" --run dup; rm -r "$R"
  _ro "$TMP/state/scratch" || { _ok; return; }
  mkdir "$D"; _sc snap "$D" --allow-unregistered >/dev/null 2>&1; _done "$D"
  out=$(_sc finish "$D"); [ -d "$D" ]; assert_exit 0 $? "its name frees nothing that the registry still holds"; assert_contains "another run's ($b)" "$out"
  chmod 755 "$TMP/state/scratch"
}
test_an_unwritable_registry_folder_fails_at_once() {
  _proj; local R0 R out t; R0=$(_run); _sc snap "$R0" >/dev/null   # registered while it can write
  _ro "$TMP/state/scratch" || { _ok; return; }
  R=$(_run); t=$SECONDS
  out=$(_sc snap "$R" 2>&1); assert_exit 2 $? "snap"
  assert_contains "cannot write" "$out"; [ $((SECONDS - t)) -lt 5 ] && _ok || _fail "snap waited 10 s"
  t=$SECONDS; out=$(_sc clean); assert_contains "skipped — cannot write" "$out"
  [ $((SECONDS - t)) -lt 5 ] && _ok || _fail "clean waited 30 s"
  chmod 755 "$TMP/state/scratch"
}
test_the_fallback_keeps_a_done_run_dir_outside_the_disposable_places() {
  _proj; _ro "$TMP/state" || { _ok; return; }
  local R out; R="$TMP/elsewhere/run.1"; mkdir -p "$R"; _done "$R"
  out=$(_sc finish "$R"); assert_exit 0 $? "finish"
  [ -d "$R" ] && _ok || _fail "a run dir outside TMPDIR, /tmp and the checkout was removed"
  assert_contains '(outside $TMPDIR, /tmp and this checkout)' "$out"
  chmod 755 "$TMP/state"
}

test_finished_runs_leave_no_index_entries() {
  _proj; local R1 R2; R1=$(_run); R2=$(_run)
  _sc snap "$R1" >/dev/null; _sc snap "$R2" >/dev/null
  assert_eq 2 "$(ls "$TMP/state/runs" | wc -l | tr -d ' ')" "two entries"
  _done "$R1"; _sc finish "$R1" >/dev/null   # nothing marked: _live_init never runs
  assert_eq 1 "$(ls "$TMP/state/runs" | wc -l | tr -d ' ')" "finish drops its own entry"
  _done "$R2"; _sc clean >/dev/null           # the sweep removes R2's dir
  _gone "$R2" && _ok || _fail "the sweep left a done run dir"
  assert_eq 0 "$(ls "$TMP/state/runs" | wc -l | tr -d ' ')" "the sweep drops it too"
}

# ---- review fixes (0.16.0) ---------------------------------------------------
test_a_huge_lsof_listing_still_sees_an_open_path() {
  _proj
  local R out d; R=$(_run); _sc snap "$R" >/dev/null
  d=$(mktemp -d "$TMP/tmp/new.XXXXXX"); echo x > "$d/open.txt"; _sc mark "$R" "$d"; _done "$R"
  { echo "n$d/open.txt"; awk 'BEGIN { for (i = 0; i < 200000; i++) print "n/nowhere/file" i }'; } > "$TMP/lsof.n"
  out=$(_sc finish "$R"); assert_contains "in use" "$out"; [ -d "$d" ]; assert_exit 0 $? "stays"
}

test_an_unreadable_root_leaves_no_complete_snapshot() {
  _proj
  local R out d; R=$(_run)
  chmod 300 "$TMP/tmp"; if [ -r "$TMP/tmp" ]; then chmod 755 "$TMP/tmp"; _ok; return; fi
  _sc snap "$R" >/dev/null 2>&1; chmod 755 "$TMP/tmp"
  [ "$(tail -n 1 "$R/snapshot" 2>/dev/null)" != "# end" ]; assert_exit 0 $? "no end line"
  d=$(mktemp -d "$TMP/tmp/new.XXXXXX"); _sc mark "$R" "$d" 2>/dev/null; _done "$R"
  out=$(_sc finish "$R"); assert_contains "no complete snapshot" "$out"; [ -d "$d" ]; assert_exit 0 $? "stays"
}

test_an_old_run_with_open_slices_is_kept() {
  _proj; local R out; R=$(_run); _sc add "$R" --kind run --run "$(basename "$R")" >/dev/null; _sc snap "$R" >/dev/null
  printf 'g1\t%s\n' "$TMP/gone/next" > "$R/ahead"; mkdir "$TMP/tmp/linked-build"; _sc add "$TMP/tmp/linked-build" --kind build --run "$(basename "$R")" >/dev/null
  python3 - "$TMP/state/scratch" <<'PY'
import glob, re, sys
for p in glob.glob(sys.argv[1] + "/*.tsv"):   # eight days ago
    s = open(p).read(); open(p, "w").write(re.sub(r"(?m)^\d+", lambda m: str(int(m.group()) - 8 * 86400), s))
PY
  out=$(_sc clean); assert_contains "has slices that have not landed" "$out"; [ -f "$R/ahead" ]; assert_exit 0 $? "land needs this record: $out"
  [ -d "$TMP/tmp/linked-build" ]; assert_exit 0 $? "its build waits too: $out"
  echo "$TMP/gone/next" > "$R/ahead.landed"; out=$(_sc clean); _gone "$R"; assert_exit 0 $? "all landed: $out"
}

test_a_case_insensitive_respelling_is_still_old() {
  _proj
  mkdir "$TMP/tmp/Output"; [ -e "$TMP/tmp/output" ] || { rmdir "$TMP/tmp/Output"; _ok; return; }
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  _sc mark "$R" "$TMP/tmp/output"; _done "$R"; out=$(_sc finish "$R")
  assert_contains "was there before the run" "$out"; [ -d "$TMP/tmp/Output" ]; assert_exit 0 $? "stays"
}

test_a_parent_turned_into_a_symlink_keeps_the_path() {
  _proj
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  mkdir -p "$TMP/tmp/a/b"; _sc mark "$R" "$TMP/tmp/a/b"
  mv "$TMP/tmp/a" "$TMP/tmp/a2"; ln -s a2 "$TMP/tmp/a"; _done "$R"
  out=$(_sc finish "$R"); assert_contains "path changed" "$out"; [ -d "$TMP/tmp/a2/b" ]; assert_exit 0 $? "stays"
}

test_a_protected_ancestor_keeps_a_new_file_inside() {
  _proj
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  mkdir -p "$TMP/tmp/x.xcarchive" "$TMP/tmp/r/.git" "$TMP/tmp/Xcode/Archives/k"
  echo x > "$TMP/tmp/x.xcarchive/f"; echo x > "$TMP/tmp/r/.git/f"; echo x > "$TMP/tmp/Xcode/Archives/k/f"
  _sc mark "$R" "$TMP/tmp/x.xcarchive/f" "$TMP/tmp/r/.git/f" "$TMP/tmp/Xcode/Archives/k/f"; _done "$R"
  out=$(_sc finish "$R"); assert_contains "removed 1" "$out"
  [ -f "$TMP/tmp/x.xcarchive/f" ] && [ -f "$TMP/tmp/r/.git/f" ] && [ -f "$TMP/tmp/Xcode/Archives/k/f" ]; assert_exit 0 $? "all stay"
}

test_a_tracked_file_in_derived_data_stays() {
  _proj
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  mkdir -p "$TMP/other/DerivedData"; git -C "$TMP/other" init -q
  echo '{}' > "$TMP/other/DerivedData/settings.json"; git -C "$TMP/other" add -f DerivedData/settings.json
  _sc mark "$R" "$TMP/other/DerivedData/settings.json"; _done "$R"
  out=$(_sc finish "$R"); assert_contains "a tracked file" "$out"
  [ -f "$TMP/other/DerivedData/settings.json" ]; assert_exit 0 $? "stays"
}

test_two_run_dirs_with_one_name_get_two_index_entries() {
  _proj
  local A B; A="$TMP/tmp/dup"; B="$TMP/tmp/sub/dup"; mkdir -p "$A" "$B"
  _sc snap "$A" >/dev/null; _sc snap "$B" >/dev/null
  assert_eq 2 "$(ls "$TMP/state/runs" | wc -l | tr -d ' ')" "two entries"
}

test_a_replaced_run_dir_is_never_processed() {
  _proj
  local R out d; R=$(_run); _sc snap "$R" >/dev/null
  d=$(mktemp -d "$TMP/tmp/new.XXXXXX"); _sc mark "$R" "$d"
  mv "$R" "$R.old"; mkdir "$R"; cp "$R.old/made" "$R/made"; cp "$R.old/snapshot" "$R/snapshot"; cp "$R.old/started" "$R/started"; _done "$R"
  out=$(_sc clean); [ -d "$d" ]; assert_exit 0 $? "the marks are not processed: $out"
  assert_contains "replaced since" "$out"
}

test_finish_keeps_a_run_dir_that_clean_refused_when_the_registry_writes() {
  _proj
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  mv "$R" "$R.old"; mkdir "$R"; _done "$R"
  out=$(_sc finish "$R"); [ -d "$R" ]; assert_exit 0 $? "stays: $out"
  assert_contains "$(cd "$R" && pwd -P) (replaced since it was registered)" "$out"
}

test_finish_names_the_nested_checkout_that_keeps_a_run_dir() {
  _proj
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  git init -q "$R/work/review"$'\t'"1"; _done "$R"
  out=$(_sc finish "$R"); [ -d "$R/work" ]; assert_exit 0 $? "a nested checkout is never deleted"
  assert_contains "(holds a git checkout: work/review 1 (" "$out" "named, and the tab is a space"
  assert_eq 8 "$(awk -F'\t' '/holds a git checkout/ { print NF; exit }' "$TMP/state/scratch/"*.log)" "the log keeps its columns"
  out=$(_sc clean); assert_contains "holds a git checkout: work/review 1" "$out" "clean says it too"
}

_g() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -C "$@"; }
_copy_run() {   # a finished run with a clean copy of the project at work/co; sets R and C
  R=$(_run); _sc snap "$R" >/dev/null; C="$R/work/co"; mkdir -p "$R/work"
  git clone -q "$P" "$C"; _g "$C" remote remove origin; _done "$R"
}

test_a_run_dir_goes_with_the_clean_copies_of_the_project_inside_it() {
  _proj; local out
  _g "$P" tag -a v1 -m one
  _copy_run; mkdir "$C/build"; echo o > "$C/build/out"   # ignored build output is not a loss
  cp -R "$C" "$R/second"; _g "$R/second" checkout -q --detach
  out=$(_sc finish --list "$R"); assert_not_contains "holds a git" "$out" "the list says the same"
  out=$(_sc finish "$R"); _gone "$R" && _ok || _fail "kept: $out"
  _copy_run; assert_not_contains "holds a git" "$(_sc clean --dry-run)" "nor does a dry run"
  out=$(_sc clean); _gone "$R" && _ok || _fail "clean kept it: $out"
  # A build path is not koji's own run folder: a checkout there always stays.
  local b; b="$TMP/tmp/marked"; R=$(_run); _sc snap "$R" >/dev/null; mkdir "$b"; _sc mark "$R" "$b"; git clone -q "$P" "$b/co"; _done "$R"
  out=$(_sc finish "$R"); [ -d "$b/co" ]; assert_exit 0 $? "marked build path: $out"
  b="$TMP/tmp/added"; mkdir "$b"; _sc add "$b"; git clone -q "$P" "$b/co"
  out=$(_sc clean); [ -d "$b/co" ]; assert_exit 0 $? "registered build path: $out"; assert_contains "holds a git checkout: co" "$out"
}

test_a_copy_that_holds_more_than_the_project_keeps_the_run_dir() {
  _proj; local c out n
  for c in "commit:commits or tags" "reflog:commits or tags" "detached:commits or tags" "stash:commits or tags" "tag:commits or tags" \
           "untracked:uncommitted" "staged:uncommitted" "hidden:index hides" "second:uncommitted" "below-ignored:uncommitted" \
           "gitfile:a file or a link" "worktree:another folder" "rebase:unfinished" "linked:linked worktrees" "archive:an archive" "marker:unregistered run"; do
    n="${c%%:*}"; _copy_run
    case "$n" in
      commit)    _g "$C" commit -q --allow-empty -m mine ;;
      reflog)    _g "$C" commit -q --allow-empty -m mine; _g "$C" reset -q --hard HEAD~1 ;;
      detached)  _g "$C" checkout -q --detach; _g "$C" commit -q --allow-empty -m mine ;;
      stash)     echo more >> "$C/src/a"; _g "$C" stash -q ;;
      tag)       _g "$C" tag -a mine -m "only here" ;;
      untracked) echo x > "$C/new" ;;
      staged)    echo x >> "$C/src/a"; _g "$C" add src/a ;;
      hidden)    _g "$C" update-index --assume-unchanged src/a; echo x >> "$C/src/a" ;;
      second)    cp -R "$C" "$R/zz"; echo x > "$R/zz/new" ;;
      below-ignored) mkdir "$C/build"; git clone -q "$P" "$C/build/inner"; echo x > "$C/build/inner/new" ;;
      gitfile)   mv "$C/.git" "$TMP/moved-$n"; printf 'gitdir: %s\n' "$TMP/moved-$n" > "$C/.git" ;;
      worktree)  _g "$C" config core.worktree "$P" ;;
      rebase)    mkdir "$C/.git/rebase-merge" ;;
      linked)    _g "$C" worktree add -q --detach "$TMP/tmp/linked-$$" ;;
      archive)   mkdir -p "$C/build/App.XCARCHIVE" ;;
      marker)    mkdir -p "$C/build/run"; echo x > "$C/build/run/.koji-unregistered" ;;
    esac
    out=$(_sc finish "$R"); [ -d "$R" ]; assert_exit 0 $? "$n stays: $out"
    assert_contains "${c#*:}" "$out" "$n says why"
  done
}

# A finished run with a package as SwiftPM leaves it: a bare mirror and a shared clone of it. Sets R and C; $1 = the folder of the build.
_package_run() {
  if [ ! -d "$TMP/pkg" ]; then
    git init -q "$TMP/pkg"; echo p > "$TMP/pkg/p"; _g "$TMP/pkg" add p; _g "$TMP/pkg" commit -qm one
    _g "$TMP/pkg" checkout -q -b release; _g "$TMP/pkg" commit -q --allow-empty -m "only a tag reaches this"; _g "$TMP/pkg" tag -a 1.0.0 -m one; _g "$TMP/pkg" checkout -q -; _g "$TMP/pkg" branch -q -D release
  fi
  R=$(_run); _sc snap "$R" >/dev/null; mkdir -p "$R/$1/checkouts"; C="$R/$1/checkouts/pkg"
  git clone -q --mirror "$TMP/pkg" "$R/$1/repositories/pkg-1a2b"; git clone -q --shared "$R/$1/repositories/pkg-1a2b" "$C"; _g "$C" checkout -q 1.0.0; _done "$R"
}

test_a_run_dir_goes_with_the_packages_that_a_build_fetched_into_it() {
  _proj; local out d
  for d in work/dd/SourcePackages work/.build; do
    _package_run "$d"; out=$(_sc finish "$R"); _gone "$R" && _ok || _fail "$d kept: $out"
  done
}

test_a_package_that_someone_worked_in_keeps_the_run_dir() {
  _proj; local c n out
  for c in "edit:uncommitted" "archive:an archive" commit pushed dropped stash tag packed linked unlinked elsewhere lender; do
    n="${c%%:*}"; [ "$n" != "$c" ] || c="$n:commits or tags that the project does not have"; _package_run work/.build
    case "$n" in
      edit)      echo x >> "$C/p" ;;
      commit)    _g "$C" commit -q --allow-empty -m mine ;;
      stash)     echo x >> "$C/p"; _g "$C" stash -q ;;
      tag)       _g "$C" tag -a mine -m "only here" ;;
      pushed)    _g "$C" checkout -q -b mine; _g "$C" commit -q --allow-empty -m mine; _g "$C" push -q origin mine ;;   # the mirror goes with the run
      dropped)   _g "$C" commit -q --allow-empty -m mine; _g "$C" reset -q --hard HEAD~1 ;;
      packed)    _g "$C" commit -q --allow-empty -m mine; _g "$C" gc -q ;;
      linked)    _g "$R/work/.build/repositories/pkg-1a2b" worktree add -q --detach "$TMP/tmp/linked-pkg" ;;
      unlinked)  _g "$R/work/.build/repositories/pkg-1a2b" worktree add -q -b mine "$TMP/tmp/unlinked-pkg"; _g "$TMP/tmp/unlinked-pkg" commit -q --allow-empty -m mine
                 _g "$R/work/.build/repositories/pkg-1a2b" worktree remove "$TMP/tmp/unlinked-pkg" ;;   # the commit is in the mirror only
      elsewhere) mv "$R/work/.build/checkouts" "$R/work/.build/copies" ;;
      lender)    echo "$TMP/pkg/.git/objects" > "$C/.git/objects/info/alternates" ;;
      archive)   echo "/out/" > "$C/.git/info/exclude"; mkdir -p "$C/out/App.xcarchive" ;;
    esac
    out=$(_sc finish "$R"); [ -d "$R" ]; assert_exit 0 $? "$n stays: $out"; assert_contains "${c#*:}" "$out" "$n says why"
  done
}

test_finish_gives_each_run_its_own_reason_when_two_share_a_name() {
  _proj
  local A B out; A="$TMP/tmp/dup"; B="$TMP/tmp/sub/dup"; mkdir -p "$A" "$B"
  _sc snap "$A" >/dev/null; _sc snap "$B" >/dev/null
  mv "$B" "$B.old"; mkdir "$B"; _done "$B"
  git init -q "$A/work/co"; _done "$A"
  out=$(_sc finish "$A" "$B"); A=$(cd "$A" && pwd -P); B=$(cd "$B" && pwd -P)
  assert_contains "$A (holds a git checkout: work/co (" "$out"
  assert_contains "$B (replaced since it was registered)" "$out"
  assert_eq "" "$(find "$TMP/state/scratch" -name '.why.*')" "its private file is gone"
}

test_a_git_file_itself_is_never_disposable() {
  _proj; git -C "$P" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m x 2>/dev/null
  git -C "$P" worktree add -q --detach "$TMP/tmp/wt" || { _fail "worktree"; return; }
  local out rc=0; out=$(_sc add "$TMP/tmp/wt/.git" 2>&1) || rc=$?
  assert_exit 2 "$rc" "refused"; assert_contains "a .git path" "$out"
  # Nothing inside one either, whichever checkout it belongs to.
  git init -q "$TMP/tmp/other"
  for rc in .git/HEAD .git/objects; do
    out=$(_sc add "$TMP/tmp/other/$rc" 2>&1) && _fail "$rc was registered" || assert_contains "a .git path" "$out"
  done
  out=$(_sc add "$TMP/tmp/wt" 2>&1) && _fail "a checkout was registered" || _ok
}

test_a_stale_lock_in_a_read_only_registry_does_not_hang() {
  _proj
  local R0 R t; R0=$(_run); _sc snap "$R0" >/dev/null
  mkdir "$TMP/state/scratch"*.lock 2>/dev/null
  local lock; lock="$(ls "$TMP"/state/scratch/*.tsv | head -n 1).lock"; mkdir "$lock"; touch -t 200001010000 "$lock"
  _ro "$TMP/state/scratch" || { rmdir "$lock"; _ok; return; }
  R=$(_run); t=$SECONDS
  "$KOJI/bin/koji-timeout" 30 env KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/tmp" CLAUDE_CODE_SESSION_ID=s1 bash -c 'cd "$1" && "$2" snap "$3"' _ "$P" "$SC" "$R" >/dev/null 2>&1
  assert_exit 2 $? "snap gives up"; [ $((SECONDS - t)) -lt 25 ] && _ok || _fail "snap waited too long"
  chmod 755 "$TMP/state/scratch"; rmdir "$lock"
}

test_mark_exits_2_when_made_cannot_be_written() {
  _proj
  local R; R=$(_run); _sc snap "$R" >/dev/null; mkdir "$R/made"; mkdir "$TMP/tmp/m1"
  _sc mark "$R" "$TMP/tmp/m1" 2>/dev/null; assert_exit 2 $? "mark"
}

test_snap_without_an_index_leaves_no_snapshot() {
  _proj
  local R; R=$(_run); mkdir -p "$TMP/state"; : > "$TMP/state/runs"
  _sc snap "$R" 2>/dev/null; assert_exit 2 $? "snap"
  [ ! -e "$R/snapshot" ]; assert_exit 0 $? "no snapshot"
}

test_finish_list_is_quiet_for_a_run_that_cannot_remove_and_prunes_nothing() {
  _proj
  local R out d gone; R=$(_run); _sc snap "$R" >/dev/null
  d=$(mktemp -d "$TMP/tmp/new.XXXXXX"); _sc mark "$R" "$d"
  out=$(_sc finish "$R" --list); assert_contains "no koji-done" "$out"; assert_not_contains "would remove" "$out"
  gone=$(_run); _sc snap "$gone" >/dev/null; rm -rf "$gone"
  : > "$R/keep"; _done "$R"; out=$(_sc finish "$R" --list); assert_not_contains "would remove" "$out"
  [ -n "$(grep -lF "$gone" "$TMP"/state/runs/run-* 2>/dev/null)" ]; assert_exit 0 $? "a dry run prunes no index entry"
}

# ---- review fixes, round 2 ---------------------------------------------------
test_a_root_that_cannot_be_resolved_leaves_no_complete_snapshot() {
  _proj
  local R; mkdir -p "$P/build" "$TMP/tmp2"; R=$(mktemp -d "$P/build/run.XXXXXX")
  chmod 600 "$TMP/tmp2"; if [ -x "$TMP/tmp2" ]; then chmod 755 "$TMP/tmp2"; _ok; return; fi
  ( cd "$P" && env KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/tmp2" CLAUDE_CODE_SESSION_ID=s1 "$SC" snap "$R" >/dev/null 2>&1 )
  chmod 755 "$TMP/tmp2"
  [ -f "$R/snapshot" ] && [ "$(tail -n 1 "$R/snapshot")" != "# end" ]; assert_exit 0 $? "no end line"
}

test_a_name_with_a_tab_is_left_out_of_the_snapshot() {
  _proj
  local R; mkdir "$TMP/tmp/plain"; : > "$TMP/tmp/tab	name"
  R=$(_run); _sc snap "$R" >/dev/null
  assert_eq "# end" "$(tail -n 1 "$R/snapshot")" "end line"
  assert_file_contains "/plain" "$R/snapshot" "a plain entry"
  assert_eq 0 "$(grep -c 'tab' "$R/snapshot")" "no tab name"
}

test_names_with_other_spellings_of_protected_parts_stay() {
  _proj
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  mkdir -p "$TMP/tmp/App.XCARCHIVE" "$TMP/tmp/r/.GIT" "$TMP/tmp/xcode/archives/k"
  echo x > "$TMP/tmp/App.XCARCHIVE/f"; echo x > "$TMP/tmp/r/.GIT/f"; echo x > "$TMP/tmp/xcode/archives/k/f"
  _sc mark "$R" "$TMP/tmp/App.XCARCHIVE/f" "$TMP/tmp/r/.GIT/f" "$TMP/tmp/xcode/archives/k/f"; _done "$R"
  out=$(_sc finish "$R"); assert_contains "removed 1" "$out"
  [ -f "$TMP/tmp/App.XCARCHIVE/f" ] && [ -f "$TMP/tmp/r/.GIT/f" ] && [ -f "$TMP/tmp/xcode/archives/k/f" ]; assert_exit 0 $? "all stay"
  # a new folder that holds one, spelled another way
  _proj; R=$(_run); _sc snap "$R" >/dev/null
  mkdir -p "$TMP/tmp/hold/App.XCARCHIVE" "$TMP/tmp/hold2/sub/.GIT"
  _sc mark "$R" "$TMP/tmp/hold" "$TMP/tmp/hold2"; _done "$R"
  out=$(_sc finish "$R"); assert_contains "removed 1" "$out"
  [ -d "$TMP/tmp/hold" ] && [ -d "$TMP/tmp/hold2" ]; assert_exit 0 $? "both stay"
}

test_a_tracked_file_in_derived_data_stays_in_another_spelling() {
  _proj
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  mkdir -p "$TMP/other/DerivedData"; git -C "$TMP/other" init -q
  echo '{}' > "$TMP/other/DerivedData/settings.json"; git -C "$TMP/other" add -f DerivedData/settings.json
  [ -e "$TMP/other/DerivedData/SETTINGS.JSON" ] || { echo "  (skip: a case-sensitive volume)"; return; }
  _sc mark "$R" "$TMP/other/DerivedData/SETTINGS.JSON"; _done "$R"
  out=$(_sc finish "$R"); assert_contains "a tracked file" "$out"
  [ -f "$TMP/other/DerivedData/settings.json" ]; assert_exit 0 $? "stays"
}

test_an_open_file_is_matched_in_any_spelling() {
  _proj
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  mkdir "$TMP/tmp/newdir"; echo x > "$TMP/tmp/newdir/f"
  [ -e "$TMP/tmp/NEWDIR" ] || { echo "  (skip: a case-sensitive volume)"; return; }
  _sc mark "$R" "$TMP/tmp/NEWDIR"; _done "$R"
  echo "n$TMP/tmp/newdir/f" > "$TMP/lsof.n"
  out=$(_sc finish "$R"); assert_contains "in use" "$out"; [ -d "$TMP/tmp/newdir" ]; assert_exit 0 $? "stays"
}

test_a_tracked_file_with_a_corrupt_git_index_stays() {
  _proj
  local R out; R=$(_run); _sc snap "$R" >/dev/null
  mkdir -p "$TMP/other/DerivedData"; git -C "$TMP/other" init -q
  echo '{}' > "$TMP/other/DerivedData/settings.json"; git -C "$TMP/other" add -f DerivedData/settings.json
  printf 'junk junk junk' > "$TMP/other/.git/index"
  _sc mark "$R" "$TMP/other/DerivedData/settings.json"; _done "$R"
  out=$(_sc finish "$R"); assert_contains "cannot tell if it is tracked" "$out"
  [ -f "$TMP/other/DerivedData/settings.json" ]; assert_exit 0 $? "stays"
}

test_two_live_runs_marking_one_folder_in_two_spellings_keep_it() {
  _proj
  local A B out; A=$(_run); B=$(_run); _sc snap "$A" >/dev/null; _sc snap "$B" >/dev/null
  mkdir "$TMP/tmp/Output"; echo x > "$TMP/tmp/Output/f"
  [ -e "$TMP/tmp/OUTPUT" ] || { echo "  (skip: a case-sensitive volume)"; return; }
  _sc mark "$A" "$TMP/tmp/Output"; _sc mark "$B" "$TMP/tmp/OUTPUT"; _done "$B"
  out=$(_sc finish "$B"); assert_contains "another run" "$out"
  [ -f "$TMP/tmp/Output/f" ]; assert_exit 0 $? "stays"
}

test_a_parent_swapped_for_a_symlink_while_measured_keeps_the_path() {
  _proj
  local R out realdu; R=$(_run); _sc snap "$R" >/dev/null
  mkdir -p "$TMP/tmp/a/b"; echo x > "$TMP/tmp/a/b/f"; _sc mark "$R" "$TMP/tmp/a/b"; _done "$R"
  realdu="$(command -v du)"
  printf '#!/bin/sh\nif [ -f "%s" ]; then rm -f "%s"; mv "%s" "%s"; ln -s a2 "%s"; fi\nexec "%s" "$@"\n' \
    "$TMP/swap" "$TMP/swap" "$TMP/tmp/a" "$TMP/tmp/a2" "$TMP/tmp/a" "$realdu" > "$TMP/fakebin/du"
  chmod +x "$TMP/fakebin/du"; : > "$TMP/swap"
  out=$(_sc finish "$R"); assert_contains "replaced while measured" "$out"
  [ -f "$TMP/tmp/a2/b/f" ]; assert_exit 0 $? "stays"
}

test_clean_keeps_a_path_replaced_while_measured() {
  _proj
  local d out realdu; d=$(mktemp -d "$TMP/tmp/b.XXXXXX"); echo x > "$d/f"
  _sc add "$d" --purpose t >/dev/null
  realdu="$(command -v du)"
  printf '#!/bin/sh\nif [ -f "%s" ]; then rm -f "%s"; mv "%s" "%s.old"; mkdir "%s"; echo y > "%s/g"; fi\nexec "%s" "$@"\n' \
    "$TMP/swap" "$TMP/swap" "$d" "$d" "$d" "$d" "$realdu" > "$TMP/fakebin/du"
  chmod +x "$TMP/fakebin/du"; : > "$TMP/swap"
  out=$(_sc clean); assert_contains "replaced while measured" "$out"
  [ -f "$d/g" ]; assert_exit 0 $? "the new folder stays"
}

test_the_run_index_entry_has_a_fixed_visible_name() {
  _proj
  local R n; R=$(mktemp -d "$TMP/tmp/.hidden.XXXXXX"); _sc snap "$R" >/dev/null
  n="$(ls "$TMP/state/runs")"
  case "$n" in run-????????????????) ;; *) _fail "name: $n" ;; esac
  case "$n" in *[!a-z0-9-]*) _fail "name: $n" ;; *) _ok ;; esac
  assert_file_contains "$R" "$TMP/state/runs/$n" "the entry holds the run dir"
  _done "$R"; _sc finish "$R" >/dev/null; assert_eq 0 "$(ls "$TMP/state/runs" | wc -l | tr -d ' ')" "dropped at finish"
}

test_koji_scratch_has_no_here_documents() {
  [ -z "$(grep -n '<<' "$KOJI/bin/koji-scratch")" ]; assert_exit 0 $? "a here-document needs a temp file in bash 3.2"
}

test_finish_list_says_keep_for_every_run_and_skips_unfinished_new_entries() {
  _proj
  local A B out; A=$(_run); B=$(_run); _sc snap "$A" >/dev/null; _sc snap "$B" >/dev/null
  mkdir "$TMP/tmp/fresh"; _done "$A"; _done "$B"; : > "$B/keep"
  out=$(_sc finish "$A" "$B" --list)
  assert_eq 2 "$(printf '%s\n' "$out" | grep -c 'keep file')" "both runs say keep"
  assert_not_contains "would remove" "$out"; assert_not_contains "new, not marked" "$out"
  rm -f "$B/keep"; rm -f "$A/koji-done"; rm "$B/koji-done"
  out=$(_sc finish "$A" "$B" --list); assert_not_contains "new, not marked" "$out" "unfinished runs"
  _done "$A"; out=$(_sc finish "$A" --list); assert_contains "new, not marked" "$out" "a finished run lists it"
}

test_finish_counts_the_run_folders_it_removes() {
  _proj
  local A B C out d; A=$(_run); B=$(_run); C=$(_run)
  for d in "$A" "$B" "$C"; do _sc snap "$d" >/dev/null; dd if=/dev/zero of="$d/data" bs=1024 count=2048 2>/dev/null; done
  d=$(mktemp -d "$TMP/tmp/new.XXXXXX"); _sc mark "$C" "$d"   # before A and B go: Linux gives a new folder their inode, and C's snapshot knows it
  _done "$A"; _done "$B"; _done "$C"
  out=$(_sc finish "$A" "$B"); _gone "$A" && _gone "$B"; assert_exit 0 $? "both go"
  assert_contains "removed 2 (4 MB)" "$out" "each run folder once, with its size"
  : > "$C/keep"
  assert_contains "kept everything" "$(_sc finish "$C")"; rm "$C/keep"
  assert_contains "removed 2 (2 MB)" "$(_sc finish "$C")" "a marked folder and the run folder"
}
