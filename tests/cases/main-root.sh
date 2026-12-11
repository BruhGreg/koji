#!/usr/bin/env bash
# tests/cases/main-root.sh — koji-main-root: the main checkout's top level, from
# a main checkout, a linked worktree, a submodule, a Windows-form common dir,
# and from outside git.

MR="$KOJI/bin/koji-main-root"
G() { git -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c protocol.file.allow=always "$@"; }

_mkrepo() {   # _mkrepo <dir>
  rm -rf "$1"; mkdir -p "$1"
  ( cd "$1" && git init -q && echo a > a.txt && git add . && G commit -qm one )
}

test_main_checkout_prints_itself() {
  _mkrepo "$TMP/m"
  top=$(cd "$TMP/m" && git rev-parse --show-toplevel)
  assert_eq "$top" "$(cd "$TMP/m" && "$MR")" "top"
  mkdir -p "$TMP/m/sub/dir"
  assert_eq "$top" "$(cd "$TMP/m/sub/dir" && "$MR")" "from a subdirectory"
}

test_linked_worktree_prints_the_main_checkout() {
  _mkrepo "$TMP/m2"
  top=$(cd "$TMP/m2" && git rev-parse --show-toplevel)
  ( cd "$TMP/m2" && G worktree add -q "$TMP/wt2" -b side )
  assert_eq "$top" "$(cd "$TMP/wt2" && "$MR")" "worktree to main"
  # the same string koji-detect gives the main checkout as PROJECT_ROOT
  pr=$(cd "$TMP/m2" && eval "$("$KOJI/bin/koji-detect")" && printf %s "$PROJECT_ROOT")
  assert_eq "$pr" "$(cd "$TMP/wt2" && "$MR")" "same form as PROJECT_ROOT"
}

test_submodule_prints_itself() {
  _mkrepo "$TMP/sub1"
  _mkrepo "$TMP/sup"
  ( cd "$TMP/sup" && G submodule -q add "$TMP/sub1" child && G commit -qm sm )
  want=$(cd "$TMP/sup/child" && git rev-parse --show-toplevel)
  assert_eq "$want" "$(cd "$TMP/sup/child" && "$MR")" "submodule is its own root"
}

test_outside_git_prints_nothing() {
  mkdir -p "$TMP/plain"
  out=$(cd "$TMP/plain" && GIT_CEILING_DIRECTORIES="$TMP" "$MR"); rc=$?
  assert_eq "" "$out" "nothing"
  assert_exit 0 "$rc"
}

test_settings_root_is_ignored() {
  _mkrepo "$TMP/m3"
  want=$(cd "$TMP/m3" && git rev-parse --show-toplevel)
  assert_eq "$want" "$(cd "$TMP/m3" && KOJI_SETTINGS_ROOT=/some/where "$MR")" "repo identity ignores the settings override"
}

test_windows_form_common_dir() {
  _mkrepo "$TMP/m4"
  ( cd "$TMP/m4" && G worktree add -q "$TMP/wt4" -b side4 )
  # A directory literally named "C:" in the CURRENT dir (not the top) stands in
  # for drive C: if the path were joined to the top it would not be found.
  mkdir -p "$TMP/wt4/sub/C:"
  ( cd "$TMP/wt4/sub/C:" && mkdir proj && cd proj && git init -q )
  want=$(cd "$TMP/wt4/sub/C:/proj" && git rev-parse --show-toplevel)
  got=$(cd "$TMP/wt4/sub" && KOJI_MAIN_ROOT_COMMON='C:/proj/.git' "$MR")
  assert_eq "$want" "$got" "a C:/ common dir is taken as absolute"
  got=$(cd "$TMP/wt4/sub" && KOJI_MAIN_ROOT_COMMON='C:\proj\.git' "$MR")
  assert_eq "$want" "$got" "backslashes too"
}

test_relative_common_dir() {
  _mkrepo "$TMP/m5"
  top=$(cd "$TMP/m5" && git rev-parse --show-toplevel)
  assert_eq "$top" "$(cd "$TMP/m5" && KOJI_MAIN_ROOT_COMMON='.git' "$MR")" "relative common dir"
}
