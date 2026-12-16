#!/usr/bin/env bash
AREAS="$KOJI/bin/koji-gate-areas"

test_inventory_keeps_every_section_without_the_diff_body() {
  local repo="$TMP/repo" patch="$TMP/gate one.patch"
  mkdir -p "$repo"/{app,lib,"project files"}
  (
    cd "$repo" &&
      git init -q &&
      echo move > app/old &&
      echo text > app/delete &&
      git add . &&
      git -c user.name=test -c user.email=test@example.invalid commit -qm start &&
      git mv app/old lib/new &&
      rm app/delete &&
      printf 'diff --git a/fake b/fake\nNEVER_IN_REPORT\n' > "app/new file" &&
      printf 'binary\0' > app/bin &&
      touch README "project files/empty" $'app/odd\tname' &&
      git add -A &&
      "$KOJI/bin/koji-review-diff" -M HEAD
  ) > "$patch"
  assert_exit 0 $? "build gate diff"
  printf 'diff --extra /path with spaces\r\nnew file\r\n' >> "$patch"
  "$AREAS" "$patch" > "$TMP/report"
  assert_exit 0 $?
  assert_file_not_contains "NEVER_IN_REPORT" "$TMP/report"
  "$KOJI/bin/koji-py" - "$patch" "$TMP/report" <<'PY'
import hashlib, json, re, sys
patch = open(sys.argv[1], "rb").read()
report = json.load(open(sys.argv[2]))
groups = report["areas"]
assert report["sha256"] == hashlib.sha256(patch).hexdigest()
assert report["bytes"] == len(patch) == sum(g["bytes"] for g in groups.values())
assert report["sections"] == 8
assert set(groups) == {"app/", "project files/", "(external)", "(cross-area)", "(quoted or ambiguous)", "(top level)"}
sections = []
for group in groups.values():
    assert group["bytes"] == sum(f["bytes"] for f in group["files"])
    sections.extend((f["header"], f["bytes"]) for f in group["files"])
expected = re.split(rb"(?m)(?=^diff )", patch)[1:]
assert sorted(sections) == sorted((s.splitlines()[0].decode(), len(s)) for s in expected)
PY
  assert_exit 0 $? "exact section, folder and patch totals"
}

test_inventory_reports_empty_and_repeated_sections() {
  : > "$TMP/empty"
  "$AREAS" "$TMP/empty" > "$TMP/report"
  assert_exit 0 $?
  assert_file_contains '"sections": 0' "$TMP/report"
  printf 'diff --git a/src/one b/src/one\nold mode 100644\nnew mode 100755\n' > "$TMP/change"
  cat "$TMP/change" "$TMP/change" > "$TMP/duplicate"
  "$AREAS" "$TMP/duplicate" > "$TMP/report"
  assert_exit 0 $?
  assert_eq 2 "$(grep -c 'diff --git' "$TMP/report")"
}

test_unsupported_input_never_yields_a_partial_report() {
  printf 'diff --git a/src/one b/src/one\ndiff --cc src/two\n' > "$TMP/conflict"
  echo "unknown" > "$TMP/other"
  local name
  for name in missing conflict other; do
    "$AREAS" "$TMP/$name" > "$TMP/report" 2>/dev/null
    assert_exit 1 $?
    assert_eq "" "$(cat "$TMP/report")"
  done
}
