#!/usr/bin/env bash
# tests/cases/diff-groups.sh — koji-diff-groups: a big diff cut into file groups,
# and the groups no reviewer read.

DG="$KOJI/bin/koji-diff-groups"
R="$TMP/run"

_sec() {   # _sec <name> <KB> — one file section of exactly that size
  python3 -c 'import sys
n, size = sys.argv[1], int(float(sys.argv[2]) * 1000)
head = "diff --git a/%s b/%s\n--- a/%s\n+++ b/%s\n@@ -0,0 +1 @@\n" % (n, n, n, n)
body = ("+" + "x" * 98 + "\n") * (size // 100 + 1)
sys.stdout.write(head + body[:size - len(head) - 1] + "\n")' "$1" "$2"
}
_diff() { rm -rf "$R"; mkdir -p "$R"; cat > "$R/diff.patch"; }
_j() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$R/diff.groups" "$1"; }

test_a_small_diff_or_a_single_file_is_not_cut() {
  { _sec a 150; _sec b 150; } | _diff
  assert_eq "" "$("$DG" "$R")" "300 KB is not above the limit"
  { _sec a 450; } | _diff; touch "$R/diff.groups" "$R/diff.group-4.patch"   # left by an earlier cut
  assert_eq "" "$("$DG" "$R")" "a file is never cut"
  assert_eq "diff.patch" "$(ls "$R")" "and no earlier group stays"
  assert_eq "" "$("$DG" unread "$R")" "no groups, nothing unread"
}

test_groups_keep_the_order_and_every_byte() {
  local i
  { for i in 1 2 3 4 5 6 7 8; do _sec "dir/f$i" 100; done; printf 'diff --git a/last b/last\n+no newline\rat the end'; } | _diff
  assert_eq 3 "$("$DG" "$R")" "800 KB"
  cat "$R"/diff.group-1.patch "$R"/diff.group-2.patch "$R"/diff.group-3.patch | cmp -s - "$R/diff.patch" && _ok || _fail "the groups are not the diff"
  assert_eq "300000" "$(wc -c < "$R/diff.group-1.patch" | tr -d ' ')" "filled to the limit"
  assert_eq "['dir/f1', 'dir/f2', 'dir/f3']" "$(_j 'd["groups"][0]["files"]')"
  assert_eq "['dir/f7', 'dir/f8', 'last']" "$(_j 'd["groups"][2]["files"]')"
}

test_no_cap_and_a_file_above_the_limit_is_its_own_group() {
  local i
  { for i in $(seq 1 11); do _sec "f$i" 200; done; } | _diff
  assert_eq 11 "$("$DG" "$R")" "as many as the size needs"
  for i in $(seq 1 11); do cat "$R/diff.group-$i.patch"; done | cmp -s - "$R/diff.patch" && _ok || _fail "eleven groups are not the diff"
  { _sec small 10; _sec huge 700; _sec tail 10; _sec end 10; } | _diff
  assert_eq 3 "$("$DG" "$R")"
  assert_eq "[['small'], ['huge'], ['tail', 'end']]" "$(_j '[g["files"] for g in d["groups"]]')"
  { _sec a 200; _sec b 200; } > "$R/diff.patch"   # the same run, a new diff
  assert_eq 2 "$("$DG" "$R")"; assert_eq "diff.group-1.patch diff.group-2.patch" "$(cd "$R" && echo diff.group-*)" "no group of the earlier cut stays"
}

test_the_two_halves_of_a_changed_file_type_stay_together() {
  { _sec aa 299.9
    printf 'diff --git a/link b/link\ndeleted file mode 100644\n--- a/link\n+++ /dev/null\n@@ -1 +0,0 @@\n-x\n'
    printf 'diff --git a/link b/link\nnew file mode 120000\n--- /dev/null\n+++ b/link\n@@ -0,0 +1 @@\n+aa\n'
    _sec zz 260; } | _diff
  assert_eq 2 "$("$DG" "$R")"
  assert_eq 1 "$(_j 'sum("link" in g["files"] for g in d["groups"])')" "one reader sees the whole change: $(_j '[g["files"] for g in d["groups"]]')"
}

test_names_come_from_the_lines_that_are_not_ambiguous() {
  { _sec big1 200
    printf 'diff --git a/old b/x.txt b/new b/y.txt\nsimilarity index 90%%\nrename from old b/x.txt\nrename to new b/y.txt\n'
    printf 'diff --git a/foo b/bar\nsimilarity index 100%%\ncopy from foo\ncopy to bar\n'
    printf 'diff --git a/my file b/my file\n--- a/my file\t\n+++ b/my file\t\n@@ -1 +1 @@\n--- a/not a name\n+x\n'
    printf 'diff --git "a/na\\303\\257ve\\tq\\"\\\\.txt" "b/na\\303\\257ve\\tq\\"\\\\.txt"\nnew file mode 100644\n--- /dev/null\n+++ "b/na\\303\\257ve\\tq\\"\\\\.txt"\n@@ -0,0 +1 @@\n+x\n'
    printf 'diff --git a/img b/1.png b/img b/1.png\nindex 1..2 100644\nBinary files a/img b/1.png and b/img b/1.png differ\n'
    printf 'diff --git a/gone b/gone\ndeleted file mode 100644\n--- a/gone\n+++ /dev/null\n@@ -1 +0,0 @@\n-x\n'
    printf 'diff --extra /etc/some file\nnew file\n--- /dev/null\n+++ /etc/some file\n@@ -0,0 +1 @@\n+x\n'
    _sec big2 200; } | _diff
  assert_eq 2 "$("$DG" "$R")"
  assert_eq "['big1', 'old b/x.txt', 'new b/y.txt', 'foo', 'bar', 'my file', 'na\\xefve\\tq\"\\\\.txt', 'img b/1.png', 'gone', '/etc/some file', 'big2']" \
    "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(ascii([f for g in d["groups"] for f in g["files"]]))' "$R/diff.groups")"
}

test_unread_counts_planned_calls_with_a_valid_reply() {
  local i
  { _sec a 200; _sec b 200; _sec c 200; } | _diff
  "$DG" "$R" >/dev/null
  printf 'claude single\nagy 1\nagy 2\nagy 3\ncodex 1\ncodex 2\ncodex 3\n' > "$R/calls"
  assert_eq "1,2,3" "$("$DG" unread "$R")"
  echo '[]' > "$R/agy-angle-1.json"; echo '[]' > "$R/codex-angle-3.json"; echo TIMEOUT > "$R/agy-angle-2.failed"
  echo '[]' > "$R/agy.json"   # a merged file is no proof: it hides the failed group
  assert_eq 2 "$("$DG" unread "$R")"
  echo '[]' > "$R/claude.json"
  assert_eq "" "$("$DG" unread "$R")" "one pass reads every group"
  assert_eq 2 "$("$DG" unread "$R" claude)" "but not when it is the lead's own"
  printf 'codex 1\ncodex-b 2\nagy 3\n' > "$R/calls"
  for i in codex-angle-1 codex-b-angle-2 agy-angle-3; do echo '[]' > "$R/$i.json"; done
  assert_eq "" "$("$DG" unread "$R")"; assert_eq "1,2" "$("$DG" unread "$R" codex)" "nor <lead>-b"
}

test_a_changed_group_or_a_bad_diff_is_an_error() {
  { _sec a 200; _sec b 200; } | _diff
  "$DG" "$R" >/dev/null; echo 'claude single' > "$R/calls"; echo '[]' > "$R/claude.json"
  cp "$R/diff.group-2.patch" "$TMP/keep"; echo x >> "$R/diff.group-2.patch"
  local rc=0; "$DG" unread "$R" > "$TMP/out" 2>&1 || rc=$?
  assert_exit 1 "$rc"; assert_file_contains "changed since the cut" "$TMP/out"
  cp "$TMP/keep" "$R/diff.group-2.patch"; echo x >> "$R/diff.patch"
  rc=0; "$DG" unread "$R" >/dev/null 2>&1 || rc=$?; assert_exit 1 "$rc" "another diff"
  { echo "junk"; _sec a 400; } | _diff
  rc=0; "$DG" "$R" >/dev/null 2>&1 || rc=$?; assert_exit 1 "$rc" "text in front of the first header is never dropped"
}

_sel() { RC=0; "$DG" select "$R/diff.patch" "$R/targets.json" "$R/cut.patch" > "$TMP/out" 2>&1 || RC=$?; }

test_select_keeps_only_the_files_the_findings_name() {
  { _sec src/a 150; _sec src/b 150; _sec src/c 100; printf 'diff --git a/new b/new\nnew file mode 100644\n--- /dev/null\n+++ b/new\n@@ -0,0 +1 @@\n+n\n'; } | _diff
  printf '%s' '[{"file":"src/b"},{"file":"./src/b"},{"file":".\\src\\b"},{"file":"b/new"},{"file":"src/gone"}]' > "$R/targets.json"; _sel
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "diff --git a/src/b b/src/b,diff --git a/new b/new," "$(grep '^diff ' "$R/cut.patch" | tr '\n' ',')" "in patch order, each file once"
  assert_file_contains "THIS DIFF IS CUT. The whole diff is 401 KB" "$TMP/out"
  assert_file_contains "the files that the findings name (src/b, new)" "$TMP/out"
  assert_file_contains "Named by a finding, but not changed by this diff: src/gone." "$TMP/out"
  assert_eq "M src/a,M src/c," "$(grep '^M ' "$TMP/out" | tr '\n' ',')" "the rest is listed"
  # The finding is about a file that the diff does not touch: no change to show, and the text says so.
  printf '[{"file":"src/gone"}]' > "$R/targets.json"; _sel
  assert_exit 0 "$RC"; [ -f "$R/cut.patch" ] && [ ! -s "$R/cut.patch" ]; assert_exit 0 $? "an empty cut"
  assert_file_contains "none of them is in the diff" "$TMP/out"
}

test_select_leaves_a_small_diff_whole() {
  { _sec a 150; _sec b 150; } | _diff
  printf '[{"file":"a"}]' > "$R/targets.json"; echo old > "$R/cut.patch"; _sel
  assert_exit 0 "$RC"; assert_eq "" "$(cat "$TMP/out")"; [ ! -e "$R/cut.patch" ]; assert_exit 0 $? "no cut of an earlier attempt stays"
  { _sec a 400; } | _diff; printf '[{"line":1}]' > "$R/targets.json"; _sel
  assert_exit 1 "$RC" "a finding without a file"
}

test_select_refuses_an_output_that_is_an_input_and_takes_no_other_file() {
  { _sec a 200; _sec b 200; } | _diff; cp "$R/diff.patch" "$TMP/patch"
  printf '[{"file":"a"}]' > "$R/targets.json"; cp "$R/targets.json" "$TMP/targets"
  local out rc
  for out in "$R/diff.patch" "$R/./targets.json"; do
    rc=0; "$DG" select "$R/diff.patch" "$R/targets.json" "$out" > /dev/null 2>&1 || rc=$?; assert_exit 2 "$rc" "$out"
  done
  cmp -s "$TMP/patch" "$R/diff.patch" && cmp -s "$TMP/targets" "$R/targets.json" && _ok || _fail "an input changed"
  echo mine > "$R/cut.patch.tmp"; _sel; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq mine "$(cat "$R/cut.patch.tmp" 2>/dev/null)" "a file beside the output stays"
}

test_select_finds_a_file_outside_the_project_by_its_relative_path() {
  local top; top="$(cd "$TMP" && pwd -P)/outer"; rm -rf "$top"; mkdir -p "$top/repo/sub"
  ( cd "$top/repo" && git init -q )
  { _sec a 301; printf 'diff --extra %s/thing\nnew file\n--- /dev/null\n+++ %s/thing\n@@ -0,0 +1 @@\n+x\n' "$top" "$top"; } | _diff
  local f; for f in ../thing b/../thing; do
  printf '[{"file":"%s"}]' "$f" > "$R/targets.json"
  RC=0; ( cd "$top/repo/sub" && "$DG" select "$R/diff.patch" "$R/targets.json" "$R/cut.patch" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "diff --extra $top/thing" "$R/cut.patch" "$f"
  assert_file_not_contains "not changed by this diff" "$TMP/out" "$f"
  done
}

test_select_names_the_omitted_files_without_sending_the_checker_to_the_checkout() {
  { _sec a 301
    printf 'diff --git a/link b/link\ndeleted file mode 100644\n--- a/link\n+++ /dev/null\n@@ -1 +0,0 @@\n-x\n'
    printf 'diff --git a/link b/link\nnew file mode 120000\n--- /dev/null\n+++ b/link\n@@ -0,0 +1 @@\n+aa\n'; } | _diff
  printf '[{"file":"a"}]' > "$R/targets.json"; _sel
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "T link" "$(grep '^[MADRTX] ' "$TMP/out")" "one changed file, not a deleted one"
  assert_file_contains "NEEDS-MORE-CONTEXT" "$TMP/out"
  assert_file_not_contains "Read them in the checkout" "$TMP/out"
}
