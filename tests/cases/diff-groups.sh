#!/usr/bin/env bash
# tests/cases/diff-groups.sh — koji-diff-groups: a big diff cut into file groups,
# and the groups no reviewer read.

DG="$KOJI/bin/koji-diff-groups"
R="$TMP/run"

_sec() {   # _sec <name> <lines> — one file section with exactly that many lines
  printf 'diff --git a/%s b/%s\n--- a/%s\n+++ b/%s\n@@ -0,0 +1,%s @@\n' "$1" "$1" "$1" "$1" "$(($2 - 4))"
  python3 -c 'import sys; sys.stdout.write("+line\n" * int(sys.argv[1]))' "$(($2 - 4))"
}
_diff() { rm -rf "$R"; mkdir -p "$R"; cat > "$R/diff.patch"; }
_j() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$R/diff.groups" "$1"; }

test_a_small_diff_or_a_single_file_is_not_cut() {
  { _sec a 2500; _sec b 2500; } | _diff
  assert_eq "" "$("$DG" "$R")" "5,000 lines is not above the limit"
  { _sec a 9000; } | _diff; touch "$R/diff.groups" "$R/diff.group-4.patch"   # left by an earlier cut
  assert_eq "" "$("$DG" "$R")" "a file is never cut"
  assert_eq "diff.patch" "$(ls "$R")" "and no earlier group stays"
  assert_eq "" "$("$DG" unread "$R")" "no groups, nothing unread"
}

test_groups_keep_the_order_and_every_byte() {
  { for i in 1 2 3 4 5 6 7 8; do _sec "dir/f$i" 1500; done; printf 'diff --git a/last b/last\n+no newline\rat the end'; } | _diff
  assert_eq 3 "$("$DG" "$R")" "12,002 lines"
  cat "$R"/diff.group-1.patch "$R"/diff.group-2.patch "$R"/diff.group-3.patch | cmp -s - "$R/diff.patch" && _ok || _fail "the groups are not the diff"
  assert_eq "[4500, 3000, 4502]" "$(_j '[g["lines"] for g in d["groups"]]')" "about equal"
  assert_eq "['dir/f1', 'dir/f2', 'dir/f3']" "$(_j 'd["groups"][0]["files"]')"
  local i; { for i in $(seq 1 60); do _sec "f$i" 1000; done; } | _diff
  assert_eq 5 "$("$DG" "$R")" "five at most"
}

test_the_two_halves_of_a_changed_file_type_stay_together() {
  { _sec aa 2600
    printf 'diff --git a/link b/link\ndeleted file mode 100644\n--- a/link\n+++ /dev/null\n@@ -1 +0,0 @@\n-x\n'
    printf 'diff --git a/link b/link\nnew file mode 120000\n--- /dev/null\n+++ b/link\n@@ -0,0 +1 @@\n+aa\n'
    _sec zz 2600; } | _diff
  assert_eq 2 "$("$DG" "$R")"
  assert_eq 1 "$(_j 'sum("link" in g["files"] for g in d["groups"])')" "one reader sees the whole change: $(_j '[g["files"] for g in d["groups"]]')"
}

test_names_come_from_the_lines_that_are_not_ambiguous() {
  { _sec big1 3000
    printf 'diff --git a/old b/x.txt b/new b/y.txt\nsimilarity index 90%%\nrename from old b/x.txt\nrename to new b/y.txt\n'
    printf 'diff --git a/foo b/bar\nsimilarity index 100%%\ncopy from foo\ncopy to bar\n'
    printf 'diff --git a/my file b/my file\n--- a/my file\t\n+++ b/my file\t\n@@ -1 +1 @@\n--- a/not a name\n+x\n'
    printf 'diff --git "a/na\\303\\257ve\\tq\\"\\\\.txt" "b/na\\303\\257ve\\tq\\"\\\\.txt"\nnew file mode 100644\n--- /dev/null\n+++ "b/na\\303\\257ve\\tq\\"\\\\.txt"\n@@ -0,0 +1 @@\n+x\n'
    printf 'diff --git a/img b/1.png b/img b/1.png\nindex 1..2 100644\nBinary files a/img b/1.png and b/img b/1.png differ\n'
    printf 'diff --git a/gone b/gone\ndeleted file mode 100644\n--- a/gone\n+++ /dev/null\n@@ -1 +0,0 @@\n-x\n'
    printf 'diff --extra /etc/some file\nnew file\n--- /dev/null\n+++ /etc/some file\n@@ -0,0 +1 @@\n+x\n'
    _sec big2 3000; } | _diff
  assert_eq 2 "$("$DG" "$R")"
  assert_eq "['big1', 'old b/x.txt', 'new b/y.txt', 'foo', 'bar', 'my file', 'na\\xefve\\tq\"\\\\.txt', 'img b/1.png', 'gone', '/etc/some file', 'big2']" \
    "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(ascii([f for g in d["groups"] for f in g["files"]]))' "$R/diff.groups")"
}

test_unread_counts_planned_calls_with_a_valid_reply() {
  { _sec a 4000; _sec b 4000; _sec c 4000; } | _diff
  "$DG" "$R" >/dev/null
  printf 'claude single\nagy 1\nagy 2\nagy 3\ncodex 1\ncodex 2\ncodex 3\n' > "$R/calls"
  assert_eq "1,2,3" "$("$DG" unread "$R")"
  echo '[]' > "$R/agy-angle-1.json"; echo '[]' > "$R/codex-angle-3.json"; echo TIMEOUT > "$R/agy-angle-2.failed"
  echo '[]' > "$R/agy.json"   # a merged file is no proof: it hides the failed group
  assert_eq 2 "$("$DG" unread "$R")"
  echo '[]' > "$R/claude.json"
  assert_eq "" "$("$DG" unread "$R")" "one pass reads every group"
}

test_a_changed_group_or_a_bad_diff_is_an_error() {
  { _sec a 4000; _sec b 4000; } | _diff
  "$DG" "$R" >/dev/null; echo 'claude single' > "$R/calls"; echo '[]' > "$R/claude.json"
  cp "$R/diff.group-2.patch" "$TMP/keep"; echo x >> "$R/diff.group-2.patch"
  local rc=0; "$DG" unread "$R" > "$TMP/out" 2>&1 || rc=$?
  assert_exit 1 "$rc"; assert_file_contains "changed since the cut" "$TMP/out"
  cp "$TMP/keep" "$R/diff.group-2.patch"; echo x >> "$R/diff.patch"
  rc=0; "$DG" unread "$R" >/dev/null 2>&1 || rc=$?; assert_exit 1 "$rc" "another diff"
  { echo "junk"; _sec a 6000; } | _diff
  rc=0; "$DG" "$R" >/dev/null 2>&1 || rc=$?; assert_exit 1 "$rc" "text in front of the first header is never dropped"
}
