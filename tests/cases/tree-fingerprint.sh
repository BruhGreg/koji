#!/usr/bin/env bash
# tests/cases/tree-fingerprint.sh — koji-tree-fingerprint.
#
# The contract under test: the digest moves when the tree's CONTENT moves, and
# only then — and `--cached` moves only when the staged set moves.

FP="$KOJI/bin/koji-tree-fingerprint"

# A scratch repo with one commit. gpgsign is forced off so the suite still
# passes on a machine whose global gitconfig signs every commit.
_mkrepo() {
  local d="$TMP/$1"
  mkdir -p "$d"
  git -C "$d" -c init.defaultBranch=main init -q
  git -C "$d" config user.email "koji@test.local"
  git -C "$d" config user.name "Koji Test"
  printf 'hello\n' >"$d/a.txt"
  git -C "$d" add a.txt
  git -C "$d" -c commit.gpgsign=false commit -q -m "init"
  printf '%s' "$d"
}

_fp() { ( cd "$1" && "$FP" ); }

test_deterministic_on_unchanged_tree() {
  local d; d="$(_mkrepo det)"
  local a b
  a="$(_fp "$d")"
  b="$(_fp "$d")"
  assert_eq "$a" "$b" "two runs, unchanged tree"
  assert_ne "" "$a" "digest is non-empty"
  assert_ne "nogit" "$a" "digest is not the no-repo token"
}

test_tracked_edit_moves_default_not_cached() {
  local d; d="$(_mkrepo edit)"
  local before before_cached after after_cached
  before="$(_fp "$d")"
  before_cached="$( cd "$d" && "$FP" --cached )"
  printf 'changed\n' >>"$d/a.txt"
  after="$(_fp "$d")"
  after_cached="$( cd "$d" && "$FP" --cached )"
  assert_ne "$before" "$after"               "unstaged edit moves the default digest"
  assert_eq "$before_cached" "$after_cached" "unstaged edit leaves --cached alone"
}

test_staging_moves_cached() {
  local d; d="$(_mkrepo stage)"
  printf 'changed\n' >>"$d/a.txt"
  local before_cached after_cached
  before_cached="$( cd "$d" && "$FP" --cached )"
  git -C "$d" add a.txt
  after_cached="$( cd "$d" && "$FP" --cached )"
  assert_ne "$before_cached" "$after_cached" "git add moves --cached"
}

test_untracked_file_moves_default_not_cached() {
  local d; d="$(_mkrepo untracked)"
  local before before_cached after after_cached
  before="$(_fp "$d")"
  before_cached="$( cd "$d" && "$FP" --cached )"
  printf 'new file\n' >"$d/b.txt"
  after="$(_fp "$d")"
  after_cached="$( cd "$d" && "$FP" --cached )"
  assert_ne "$before" "$after"               "untracked file moves the default digest"
  assert_eq "$before_cached" "$after_cached" "untracked file leaves --cached alone"
}

# Ignored files must not move it — otherwise every build artifact would look
# like a reviewer writing to the tree.
test_ignored_file_does_not_move_digest() {
  local d; d="$(_mkrepo ignored)"
  printf 'junk/\n' >"$d/.gitignore"
  git -C "$d" add .gitignore
  git -C "$d" -c commit.gpgsign=false commit -q -m "ignore junk"
  local before after
  before="$(_fp "$d")"
  mkdir -p "$d/junk"
  printf 'build output\n' >"$d/junk/out.o"
  after="$(_fp "$d")"
  assert_eq "$before" "$after" "ignored file is invisible to the digest"
}

# Content, not metadata: `touch` alone must not move it.
test_touch_alone_does_not_move_digest() {
  local d; d="$(_mkrepo touched)"
  local before after
  before="$(_fp "$d")"
  touch "$d/a.txt"
  after="$(_fp "$d")"
  assert_eq "$before" "$after" "mtime bump is not a content change"
}

# Same repo, different cwd — the script resolves the toplevel itself.
test_digest_is_cwd_independent() {
  local d; d="$(_mkrepo cwd)"
  mkdir -p "$d/sub/deeper"
  printf 'tracked\n' >"$d/sub/c.txt"
  local top deep
  top="$(_fp "$d")"
  deep="$( cd "$d/sub/deeper" && "$FP" )"
  assert_eq "$top" "$deep" "digest does not depend on cwd"
}

test_non_repo_prints_nogit() {
  local d="$TMP/plain"
  mkdir -p "$d"
  local out rc=0
  out="$( cd "$d" && "$FP" )" || rc=$?
  assert_eq "nogit" "$out" "non-repo digest token"
  assert_exit 0 "$rc" "non-repo exit code"
}

test_unknown_option_is_usage_error() {
  local d; d="$(_mkrepo opt)"
  local rc=0
  ( cd "$d" && "$FP" --staged ) >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "unknown flag"
}

_fps() { ( cd "$1" && "$FP" --state ); }

test_state_sees_a_commit_the_content_digest_misses() {
  # Edit + commit leaves `git diff HEAD` empty before and after, so the default
  # digest cannot see it. A reviewer with shell access can do exactly that.
  local d; d="$(_mkrepo st-commit)"
  local c1 s1 c2 s2
  c1="$(_fp "$d")"; s1="$(_fps "$d")"
  printf 'more\n' >>"$d/a.txt"
  git -C "$d" add a.txt; git -C "$d" -c commit.gpgsign=false commit -q -m "by the reviewer"
  c2="$(_fp "$d")"; s2="$(_fps "$d")"
  assert_eq "$c1" "$c2" "default digest blind to the commit (why --state exists)"
  assert_ne "$s1" "$s2" "--state moves on a commit"
}

test_state_sees_index_and_untracked_name_changes() {
  local d; d="$(_mkrepo st-index)"
  local s1 s2 s3
  printf 'x\n' >"$d/u1.txt"
  s1="$(_fps "$d")"
  mv "$d/u1.txt" "$d/u2.txt"
  s2="$(_fps "$d")"
  assert_ne "$s1" "$s2" "renaming an untracked file moves --state"
  printf 'staged\n' >>"$d/a.txt"; git -C "$d" add a.txt; printf 'unstaged\n' >>"$d/a.txt"
  s3="$(_fps "$d")"
  git -C "$d" reset -q a.txt
  assert_ne "$s3" "$(_fps "$d")" "unstaging moves --state"
}

test_state_is_deterministic() {
  local d; d="$(_mkrepo st-det)"
  assert_eq "$(_fps "$d")" "$(_fps "$d")" "two --state runs, unchanged tree"
}

test_state_sees_a_staged_mode_change() {
  # The index section is `git diff --cached --raw --no-abbrev`: modes and full
  # blob ids, not the patch text. A staged chmod must still move it.
  local d; d="$(_mkrepo st-mode)"
  local s1; s1="$(_fps "$d")"
  chmod +x "$d/a.txt"; git -C "$d" add a.txt
  assert_ne "$s1" "$(_fps "$d")" "a staged mode change moves --state"
}

test_state_sees_a_branch_switch() {
  local d; d="$(_mkrepo st-branch)"
  local s1; s1="$(_fps "$d")"
  git -C "$d" checkout -q -b other
  assert_ne "$s1" "$(_fps "$d")" "the same commit on another branch moves --state"
}

test_an_untracked_symlink_is_never_followed() {
  # A link to /dev/zero used to block `cat` forever, past every deadline.
  local d; d="$(_mkrepo symlink)"
  ln -s /dev/zero "$d/zero"
  local rc=0 a; a=$( cd "$d" && "$KOJI/bin/koji-timeout" 10 "$FP" ) || rc=$?
  assert_exit 0 "$rc" "finishes instead of reading /dev/zero"
  rm "$d/zero"; ln -s /dev/null "$d/zero"
  assert_ne "$a" "$( cd "$d" && "$FP" )" "a changed link target moves the digest"
}

# --- --manifest: names what moved, for koji-outside-exec's ⚠ note ---
test_manifest_lists_changed_and_untracked_files() {
  local r="$TMP/mf"; rm -rf "$r"; mkdir -p "$r"; cd "$r" || return
  git init -q && echo a > a.txt && echo k > keep.txt && git add . \
    && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm init
  assert_eq "" "$("$KOJI/bin/koji-tree-fingerprint" --manifest)" "a clean tree has an empty manifest"
  echo b >> a.txt; echo n > 'new file.txt'; rm keep.txt
  local m; m=$("$KOJI/bin/koji-tree-fingerprint" --manifest)
  assert_contains $'\ta.txt' "$m" "a modified file"
  assert_contains $'\tnew file.txt' "$m" "an untracked file, name with a space"
  assert_contains $'deleted\tkeep.txt' "$m" "a deleted file"
  assert_eq 3 "$(printf '%s\n' "$m" | wc -l | tr -d ' ')" "one line each"
  cd "$KOJI" || return
}

test_manifest_is_read_only() {
  local r="$TMP/mf2"; rm -rf "$r"; mkdir -p "$r"; cd "$r" || return
  git init -q && echo a > a.txt && git add . && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm init
  echo b >> a.txt
  local before; before=$(find .git/objects -type f ! -name '*.lock' | wc -l)   # git's own maintenance after a commit holds a lock there for a moment
  "$KOJI/bin/koji-tree-fingerprint" --manifest >/dev/null
  assert_eq "$before" "$(find .git/objects -type f ! -name '*.lock' | wc -l)" "no object written"
  cd "$KOJI" || return
}

test_manifest_survives_an_unreadable_file() {
  [ "$(id -u)" = 0 ] && return 0   # root reads a mode-000 file: nothing to test
  local r="$TMP/mf3"; rm -rf "$r"; mkdir -p "$r"; cd "$r" || return
  git init -q && echo a > a.txt && git add . && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm init
  echo z > z.txt; echo s > secret.txt; chmod 000 secret.txt
  local m; m=$("$KOJI/bin/koji-tree-fingerprint" --manifest)
  chmod 644 secret.txt
  assert_contains $'unreadable\tsecret.txt' "$m" "the unreadable file is marked"
  assert_contains $'\tz.txt' "$m" "the others keep their own lines"
  assert_not_contains $'unreadable\tz.txt' "$m" "and their own hashes"
  cd "$KOJI" || return
}

test_manifest_hashes_a_quoted_name_as_itself() {
  local r="$TMP/mf4"; rm -rf "$r"; mkdir -p "$r"; cd "$r" || return
  git init -q && echo a > a.txt && git add . && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm init
  echo one > README.md; echo two > '"README.md"'
  local m; m=$("$KOJI/bin/koji-tree-fingerprint" --manifest)
  assert_contains "$(git hash-object --no-filters -- '"README.md"')"$'\t"README.md"' "$m" "the quoted name gets its own hash"
  cd "$KOJI" || return
}

# --- memory notes never move a fingerprint ---
export KOJI_MEMORY_EXCLUDE="docs/memory"

_all_fp() { ( cd "$1" && "$FP"; "$FP" --cached; "$FP" --state; "$FP" --manifest ) 2>&1; }

_memrepo() {
  local d; d="$(_mkrepo "$1")"
  mkdir -p "$d/docs/memory"
  printf 'one\n' >"$d/docs/memory/a.md"
  git -C "$d" add -A
  git -C "$d" -c commit.gpgsign=false commit -q -m notes
  printf '%s' "$d"
}

test_memory_notes_do_not_move_any_mode() {
  local d; d="$(_memrepo mem)"
  local base; base="$(_all_fp "$d")"
  printf 'edit\n' >>"$d/docs/memory/a.md"
  assert_eq "$base" "$(_all_fp "$d")" "note edit"
  printf 'new\n' >"$d/docs/memory/b.md"
  assert_eq "$base" "$(_all_fp "$d")" "new note"
  git -C "$d" add docs/memory
  assert_eq "$base" "$(_all_fp "$d")" "staged note"
  assert_eq "$base" "$(cd "$d" && GIT_LITERAL_PATHSPECS=1 _all_fp .)" "literal pathspecs"
  printf 'code\n' >>"$d/a.txt"
  assert_ne "$base" "$(_all_fp "$d")" "code edit moves it"
  assert_ne "$(cd "$d" && "$FP")" "$(cd "$d" && KOJI_MEMORY_EXCLUDE="" "$FP")" "exclude off sees notes"
}

test_memory_untracked_code_still_counts() {
  local d; d="$(_memrepo memu)"
  local base; base="$(_all_fp "$d")"
  printf 'x\n' >"$d/new.txt"
  assert_ne "$base" "$(_all_fp "$d")" "untracked code"
  assert_contains "new.txt" "$(cd "$d" && "$FP" --manifest)" "manifest lists it"
}

test_the_usual_memory_homes_never_move_a_fingerprint() {
  local d; d="$(_mkrepo homes)"
  mkdir -p "$d/docs/memory" "$d/.koji/memory"
  printf 'one\n' >"$d/docs/memory/a.md"; printf 'one\n' >"$d/.koji/memory/b.md"
  printf '# M\n' >"$d/docs/memory/MEMORY.md"; printf '# M\n' >"$d/.koji/memory/MEMORY.md"
  printf 'docs_dir: elsewhere\n' >"$d/.koji.yaml"   # the docs dir moved: the old homes hold MEMORY.md at HEAD
  git -C "$d" add -A; git -C "$d" -c commit.gpgsign=false commit -q -m notes
  unset KOJI_MEMORY_EXCLUDE
  local base; base="$(_all_fp "$d")"
  printf 'edit\n' >>"$d/docs/memory/a.md"; rm "$d/.koji/memory/b.md"; printf 'new\n' >"$d/.koji/memory/c.md"
  assert_eq "$base" "$(_all_fp "$d")" "notes in the usual homes"
  printf 'code\n' >>"$d/a.txt"
  assert_ne "$base" "$(_all_fp "$d")" "code edit moves it"
  export KOJI_MEMORY_EXCLUDE="docs/memory"
}

test_the_manifest_names_the_commit_of_a_submodule() {
  local r="$TMP/subm" a b; mkdir -p "$r"; ( cd "$r" && git init -q && git init -q up && cd up && _commit_all one ) > /dev/null 2>&1
  ( cd "$r" && git -c advice.addEmbeddedRepo=false add up && _commit_all base && cd up && _commit_all two ) > /dev/null 2>&1
  a=$(cd "$r" && "$KOJI/bin/koji-tree-fingerprint" --manifest); ( cd "$r/up" && _commit_all three ) > /dev/null 2>&1; b=$(cd "$r" && "$KOJI/bin/koji-tree-fingerprint" --manifest)
  assert_contains "commit:" "$a"; assert_ne "$a" "$b" "a second move shows"
  echo x > "$r/up/f"; a=$(cd "$r" && "$KOJI/bin/koji-tree-fingerprint" --manifest); assert_contains "-dirty" "$a" "and an edit in it"
}
_commit_all() { echo "$1" > f; git add f && git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -qm "$1"; }
