#!/usr/bin/env bash
# tests/cases/review-diff.sh — koji-review-diff and koji-memory-path.
#
# The contract: a review diff never shows the memory notes, passes git's
# arguments through, and prints nothing when git fails.

RD="$KOJI/bin/koji-review-diff"
MP="$KOJI/bin/koji-memory-path"
export KOJI_MEMORY_EXCLUDE="docs/memory"
export KOJI_STATE_DIR="$TMP/state"   # keeps the user's global config out

_mkrepo() {
  local d="$TMP/$1"
  rm -rf "$d"; mkdir -p "$d/docs/memory"
  git -C "$d" -c init.defaultBranch=main init -q
  git -C "$d" config user.email "koji@test.local"
  git -C "$d" config user.name "Koji Test"
  printf 'code\n' > "$d/code.txt"
  printf 'note\n' > "$d/docs/memory/a.md"
  git -C "$d" add -A
  git -C "$d" -c commit.gpgsign=false commit -q -m init
  printf 'more\n' >> "$d/code.txt"
  printf 'more\n' >> "$d/docs/memory/a.md"
  printf '%s' "$d"
}

test_excludes_notes_keeps_code() {
  local d; d="$(_mkrepo r1)"
  local out; out="$(cd "$d" && "$RD" HEAD)"
  assert_contains "code.txt" "$out"
  assert_not_contains "memory" "$out" "no note in the diff"
  out="$(cd "$d" && "$RD" --numstat HEAD)"
  assert_not_contains "memory" "$out" "numstat"
  git -C "$d" add -A
  out="$(cd "$d" && "$RD" --cached --binary)"
  assert_contains "code.txt" "$out"
  assert_not_contains "memory" "$out" "--cached"
  git -C "$d" -c commit.gpgsign=false commit -q -m two
  out="$(cd "$d" && "$RD" HEAD~1...HEAD)"
  assert_not_contains "memory" "$out" "range"
  out="$(cd "$d" && "$RD" HEAD~1 HEAD)"
  assert_contains "code.txt" "$out" "two ids"
  assert_not_contains "memory" "$out" "two ids"
}

test_bad_ref_prints_nothing() {
  local d; d="$(_mkrepo r2)"
  local out rc=0
  out="$(cd "$d" && "$RD" nosuchref 2>/dev/null)" || rc=$?
  assert_ne 0 "$rc" "non-zero"
  assert_eq "" "$out" "empty stdout"
}

test_double_dash_is_refused() {
  local d; d="$(_mkrepo r3)"
  local rc=0
  ( cd "$d" && "$RD" HEAD -- code.txt ) >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc"
}

test_literal_pathspecs_and_dash_c() {
  local d; d="$(_mkrepo r4)"
  local out; out="$(cd "$TMP" && GIT_LITERAL_PATHSPECS=1 "$RD" -C "$d" HEAD)"
  assert_contains "code.txt" "$out"
  assert_not_contains "memory" "$out"
}

test_exclude_off_shows_notes() {
  local d; d="$(_mkrepo r5)"
  local out; out="$(cd "$d" && KOJI_MEMORY_EXCLUDE="" "$RD" HEAD)"
  assert_contains "docs/memory/a.md" "$out"
}

test_memory_path_checks() {
  local d; d="$(_mkrepo r6)"
  local v
  for v in "" "." "/abs/x" "../x" "a/../b" ".."; do
    assert_eq "" "$(cd "$d" && KOJI_MEMORY_EXCLUDE="$v" "$MP")" "rejects [$v]"
  done
  assert_eq "a/b" "$(cd "$d" && KOJI_MEMORY_EXCLUDE="a/b/" "$MP")" "strips the trailing slash"
  assert_eq "" "$(cd "$TMP" && mkdir -p nogit && cd nogit && "$MP")" "outside a repo"
}

test_memory_path_from_koji_yaml() {
  local d; d="$(_mkrepo r7)"
  printf 'docs_dir: .koji\n' > "$d/.koji.yaml"
  assert_eq ".koji/memory" "$(cd "$d" && unset KOJI_MEMORY_EXCLUDE && "$MP")" "docs_dir .koji"
  assert_eq ".koji/memory" "$(cd "$d/docs" && unset KOJI_MEMORY_EXCLUDE && "$MP")" "from a subdir"
}

test_an_override_is_normalized_and_a_glob_is_literal() {
  local R; R=$(_mkrepo norm)
  assert_eq "docs/memory" "$(cd "$R" && KOJI_MEMORY_EXCLUDE=./docs/memory "$MP")" "a leading ./ is dropped"
  local p
  for p in './.' 'docs//memory' 'docs/./memory' 'docs/memory/.'; do
    assert_eq "" "$(cd "$R" && KOJI_MEMORY_EXCLUDE="$p" "$MP")" "$p is refused"
  done
  printf 'x\n' > "$R/st*.md"; printf 'y\n' > "$R/start.md"; git -C "$R" add -A
  OUT=$(cd "$R" && KOJI_MEMORY_EXCLUDE='st*.md' "$RD" --cached --name-only)
  assert_contains "start.md" "$OUT" "a * in the path is not a glob"
  assert_not_contains "st*.md" "$OUT" "the literal path itself is excluded"
}

test_the_patch_format_ignores_the_users_diff_config() {
  local R; R=$(_mkrepo fmt)
  git -C "$R" config diff.noprefix true
  git -C "$R" config color.diff always
  OUT=$("$RD" -C "$R" HEAD)
  assert_contains "diff --git a/code.txt b/code.txt" "$OUT" "a/ and b/ prefixes, whatever diff.noprefix says"
  assert_not_contains $'\033[' "$OUT" "no color codes"
}
