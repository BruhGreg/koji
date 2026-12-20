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
  assert_eq "" "$(cd "$d" && unset KOJI_MEMORY_EXCLUDE && "$MP")" "no MEMORY.md: not memory"
  mkdir -p "$d/.koji/memory"; printf '# M\n' > "$d/.koji/memory/MEMORY.md"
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
  git -C "$R" config diff.submodule log; git -C "$R" update-index --add --cacheinfo "160000,$(git -C "$R" rev-parse HEAD),aa-sub"
  OUT="$("$RD" -C "$R" --cached)"; git -C "$R" rm -q --cached aa-sub; git -C "$R" config --unset diff.submodule
  assert_contains "diff --git a/aa-sub b/aa-sub" "$OUT" "a submodule has its header, whatever diff.submodule says"
  git -C "$R" config diff.noprefix true
  git -C "$R" config color.diff always
  OUT=$("$RD" -C "$R" HEAD)
  assert_contains "diff --git a/code.txt b/code.txt" "$OUT" "a/ and b/ prefixes, whatever diff.noprefix says"
  assert_not_contains $'\033[' "$OUT" "no color codes"
}

# After a docs-dir move the old notes must not show as deleted lines: the
# configured folder is excluded, and so are docs/memory and .koji/memory.
test_the_usual_memory_homes_are_excluded_too() {
  local d="$TMP/homes"; rm -rf "$d"; mkdir -p "$d/docs/memory" "$d/.koji/memory"
  git -C "$d" -c init.defaultBranch=main init -q
  git -C "$d" config user.email "koji@test.local"; git -C "$d" config user.name "Koji Test"
  printf 'code\n' > "$d/code.txt"; printf 'n\n' > "$d/docs/memory/a.md"; printf 'n\n' > "$d/.koji/memory/b.md"
  printf '# M\n' > "$d/docs/memory/MEMORY.md"; printf '# M\n' > "$d/.koji/memory/MEMORY.md"
  printf 'docs_dir: elsewhere\n' > "$d/.koji.yaml"   # the docs dir moved; both old homes hold MEMORY.md at HEAD
  git -C "$d" add -A; git -C "$d" -c commit.gpgsign=false commit -q -m init
  printf 'more\n' >> "$d/code.txt"; rm "$d/docs/memory/a.md" "$d/docs/memory/MEMORY.md"; printf 'x\n' >> "$d/.koji/memory/b.md"
  mkdir -p "$d/elsewhere/memory"; printf '# M\n' > "$d/elsewhere/memory/MEMORY.md"
  local out; out="$(cd "$d" && env -u KOJI_MEMORY_EXCLUDE "$RD" HEAD)"
  assert_contains "code.txt" "$out"
  assert_not_contains "memory" "$out" "neither the moved-from nor the usual notes (MEMORY.md at HEAD)"
  assert_eq "$(printf 'elsewhere/memory\ndocs/memory\n.koji/memory')" "$(cd "$d" && env -u KOJI_MEMORY_EXCLUDE "$MP" --all)" "--all lists the configured folder and the two homes"
  assert_eq "elsewhere/memory" "$(cd "$d" && KOJI_MEMORY_EXCLUDE=elsewhere/memory "$MP" --all)" "an override prints only itself"
  assert_eq "docs/memory" "$(cd "$d" && KOJI_MEMORY_EXCLUDE=docs/memory "$MP" --all)" "override, no repeats"
  assert_eq "" "$(cd "$d" && KOJI_MEMORY_EXCLUDE= "$MP" --all)" "off prints nothing"
}

# A product folder named docs/memory (no MEMORY.md) is real code: it stays in the diff.
test_a_product_docs_memory_folder_is_not_hidden() {
  local d="$TMP/prod"; rm -rf "$d"; mkdir -p "$d/docs/memory"
  git -C "$d" -c init.defaultBranch=main init -q
  git -C "$d" config user.email "koji@test.local"; git -C "$d" config user.name "Koji Test"
  printf 'docs_dir: .koji\n' > "$d/.koji.yaml"; printf 'code\n' > "$d/code.txt"
  printf 'a\n' > "$d/docs/memory/alloc.md"
  git -C "$d" add -A; git -C "$d" -c commit.gpgsign=false commit -q -m init
  printf 'more\n' >> "$d/docs/memory/alloc.md"
  local out; out="$(cd "$d" && env -u KOJI_MEMORY_EXCLUDE "$RD" HEAD)"
  assert_contains "docs/memory/alloc.md" "$out" "the product file is reviewed"
  assert_eq "" "$(cd "$d" && env -u KOJI_MEMORY_EXCLUDE "$MP" --all)" "no MEMORY.md anywhere: nothing is memory"
  assert_eq "" "$(cd "$d" && env -u KOJI_MEMORY_EXCLUDE "$MP")" "plain mode too"
  # no .koji.yaml at all
  rm "$d/.koji.yaml"; git -C "$d" add -A; git -C "$d" -c commit.gpgsign=false commit -q -m n
  printf 'more\n' >> "$d/docs/memory/alloc.md"
  out="$(cd "$d" && env -u KOJI_MEMORY_EXCLUDE "$RD" HEAD)"
  assert_contains "docs/memory/alloc.md" "$out" "a product folder in a repo with no config is reviewed"
}

# A committed move docs/memory -> .koji/memory, reviewed against the pre-move base.
test_a_committed_move_keeps_the_old_notes_out_of_a_three_dot_review() {
  local d="$TMP/mv"; rm -rf "$d"; mkdir -p "$d/docs/memory"
  git -C "$d" -c init.defaultBranch=main init -q
  git -C "$d" config user.email "koji@test.local"; git -C "$d" config user.name "Koji Test"
  printf 'code\n' > "$d/code.txt"; printf 'n\n' > "$d/docs/memory/a.md"; printf '# M\n' > "$d/docs/memory/MEMORY.md"
  git -C "$d" add -A; git -C "$d" -c commit.gpgsign=false commit -q -m base
  git -C "$d" tag base
  git -C "$d" mv docs/memory .koji_memory_tmp; mkdir -p "$d/.koji"; git -C "$d" mv .koji_memory_tmp .koji/memory
  printf 'docs_dir: .koji\n' > "$d/.koji.yaml"; printf 'more\n' >> "$d/code.txt"
  git -C "$d" add -A; git -C "$d" -c commit.gpgsign=false commit -q -m move
  local out; out="$(cd "$d" && env -u KOJI_MEMORY_EXCLUDE "$RD" base...HEAD)"
  assert_contains "code.txt" "$out"
  assert_not_contains "memory" "$out" "neither the old nor the new notes"
  out="$(cd "$d" && env -u KOJI_MEMORY_EXCLUDE "$RD" base HEAD)"
  assert_not_contains "memory" "$out" "two ids"
  assert_eq ".koji/memory" "$(cd "$d" && env -u KOJI_MEMORY_EXCLUDE "$MP" --all)" "HEAD alone: only the new home"
  assert_eq "$(printf '.koji/memory\ndocs/memory')" "$(cd "$d" && env -u KOJI_MEMORY_EXCLUDE "$MP" --all --ref base)" "--ref brings the old home back"
}

# A docs_dir move handbook -> docs: the base's .koji.yaml names the old home.
test_the_base_docs_dir_names_the_old_memory_home() {
  local d="$TMP/hb"; rm -rf "$d"; mkdir -p "$d/handbook/memory"
  git -C "$d" -c init.defaultBranch=main init -q
  git -C "$d" config user.email "koji@test.local"; git -C "$d" config user.name "Koji Test"
  printf 'docs_dir: handbook\n' > "$d/.koji.yaml"; printf 'code\n' > "$d/code.txt"
  printf 'n\n' > "$d/handbook/memory/a.md"; printf '# M\n' > "$d/handbook/memory/MEMORY.md"
  git -C "$d" add -A; git -C "$d" -c commit.gpgsign=false commit -q -m base; git -C "$d" tag base
  git -C "$d" rm -rq handbook; printf 'docs_dir: docs\n' > "$d/.koji.yaml"; printf 'more\n' >> "$d/code.txt"
  git -C "$d" add -A; git -C "$d" -c commit.gpgsign=false commit -q -m move
  local out; out="$(cd "$d" && env -u KOJI_MEMORY_EXCLUDE "$RD" base...HEAD)"
  assert_contains "code.txt" "$out"
  assert_not_contains "handbook/memory" "$out" "the old docs dir's notes stay out"
}
