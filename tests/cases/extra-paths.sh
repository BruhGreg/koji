#!/usr/bin/env bash
EP="$KOJI/bin/koji-extra-paths"
_extra_fixture() {
  ROOT="$(cd "$TMP" && pwd -P)/$1"
  mkdir -p "$ROOT/project" "$ROOT/run" "$ROOT/other"
  PREFIX="$ROOT/run/gate-g1"
  FILE="$ROOT/other/file one"
  echo "$FILE" > "$PREFIX-extra-paths"
  echo 'before' > "$FILE"
}
_extra() { (cd "$ROOT/project" && "$EP" "$1" "$PREFIX" "${@:2}"); }

test_external_review_covers_edits_removals_and_fix_bases() {
  _extra_fixture review
  echo "$ROOT/new" >> "$PREFIX-extra-paths"
  echo "$ROOT/removed" >> "$PREFIX-extra-paths"; printf 'gone' > "$ROOT/removed"
  _extra start; assert_exit 0 $?
  echo after > "$FILE"; rm "$ROOT/removed"; printf 'new' > "$ROOT/new"
  _extra start; assert_exit 0 $? 'resume keeps the original baseline'
  _extra diff 0 > "$ROOT/patch"; assert_exit 0 $?
  for line in '-before' '+after' '-gone' '+new' 'No newline at end of file'; do
    assert_file_contains "$line" "$ROOT/patch"
  done
  _extra same 0; assert_exit 0 $?
  echo fixed > "$FILE"
  _extra same 0 2>/dev/null; assert_exit 1 $? 'reject moved content'
  touch "$PREFIX-attempt-1.base"
  cp "$PREFIX-attempt-0.extra" "$PREFIX-attempt-1.extra-base"
  _extra diff 1 > "$ROOT/patch"; assert_exit 0 $?
  assert_file_contains "-after" "$ROOT/patch"
  assert_file_not_contains "-before" "$ROOT/patch"
  assert_file_contains "+fixed" "$ROOT/patch"
  rm "$PREFIX-extra-paths"
  _extra same 1 2>/dev/null; assert_exit 1 $? 'missing manifest blocks pass'
}

test_extra_files_require_an_unchanged_explicit_baseline() {
  _extra_fixture refuse
  _extra diff 0 2>/dev/null; assert_exit 1 $? 'must first capture'
  _extra start; assert_exit 0 $?
  echo "$ROOT/more" >> "$PREFIX-extra-paths"
  _extra diff 0 2>/dev/null; assert_exit 1 $? 'manifest changed'
  echo "$FILE" > "$PREFIX-extra-paths"; rm "$FILE"; ln -s "$ROOT/private" "$FILE"
  _extra diff 0 2>/dev/null; assert_exit 1 $? 'no symlink'
  _extra_fixture binary; printf '\0' > "$FILE"
  _extra start 2>/dev/null; assert_exit 1 $? 'refuse binary'
  _extra_fixture local; echo "$ROOT/project/local" > "$PREFIX-extra-paths"
  _extra start 2>/dev/null; assert_exit 1 $? 'do not bypass checkout exclusions'
  _extra_fixture none; rm "$PREFIX-extra-paths"
  _extra diff 0; assert_exit 0 $? 'no manifest is a no-op'
}

test_deferred_externals_must_reach_the_cumulative_review() {
  _extra_fixture cumulative
  local run="$ROOT/run" final="$ROOT/review/diff.patch"
  mkdir -p "$ROOT/review"
  _extra start
  printf 'deferred\n' > "$FILE"
  _extra diff 0 > "$ROOT/gate"
  PREFIX="$run/gate-g2"
  echo "$FILE" > "$PREFIX-extra-paths"
  _extra start
  printf 'latest\n' > "$FILE"
  (cd "$ROOT/project" && "$EP" final "$run")
  assert_exit 0 $? 'freeze final scope'
  assert_file_contains '-before' "$run/external.patch"
  assert_file_contains '+latest' "$run/external.patch"
  assert_file_not_contains 'deferred' "$run/external.patch"
  cp "$run/external.final" "$ROOT/review/external.final"
  echo 'Git-only review' > "$final"
  (cd "$ROOT/project" && "$EP" verify "$run" "$final") 2>/dev/null
  assert_exit 1 $? 'embedded review missed an external edit'
  cat "$run/external.patch" >> "$final"
  (cd "$ROOT/project" && "$EP" verify "$run" "$final")
  assert_exit 0 $? 'exact patch covered'
  echo changed > "$FILE"
  (cd "$ROOT/project" && "$EP" verify "$run" "$final") 2>/dev/null
  assert_exit 1 $? 'external edit after last review'
  rm "$PREFIX-extra-paths"
  (cd "$ROOT/project" && "$EP" final "$run") 2>/dev/null
  assert_exit 1 $? 'lost manifest'
}

test_checkout_case_alias_is_not_an_external_file() {
  _extra_fixture alias
  if [ "$ROOT/PROJECT" -ef "$ROOT/project" ]; then
    echo local > "$ROOT/project/local"
    echo "$ROOT/PROJECT/local" > "$PREFIX-extra-paths"
    _extra start 2>/dev/null; assert_exit 1 $? 'same checkout under a case alias'
    echo "$ROOT/PROJECT/not-yet-here/file" > "$PREFIX-extra-paths"
    _extra start 2>/dev/null; assert_exit 1 $? 'alias with missing child folders'
  else
    mkdir "$ROOT/PROJECT"
    echo "$ROOT/PROJECT/local" > "$PREFIX-extra-paths"
    _extra start; assert_exit 0 $? 'distinct directories on case-sensitive filesystems'
  fi
}

test_normalization_does_not_rename_selected_files() {
  _extra_fixture Mixed
  (cd "$ROOT/project" && "$KOJI/bin/koji-py" - "$EP" "$FILE" <<'PY'
import os, runpy, sys
mod = runpy.run_path(sys.argv[1])
os.path.normcase = str.lower  # simulate Windows normalization on any volume
assert list(mod["snapshot"]([sys.argv[2]])) == [sys.argv[2]]
PY
  )
  assert_exit 0 $? 'preserve the physical filename for later reads'
}

test_case_sensitive_external_files_across_gates() {
  _extra_fixture two
  (cd "$ROOT/project" && "$KOJI/bin/koji-py" - "$EP" "$ROOT" <<'PY'
import os, runpy, sys
from pathlib import Path
helper = runpy.run_path(sys.argv[1])
root = Path(sys.argv[2])
run = root / 'run'
# On a case-insensitive host, still simulate a pair of distinct manifest
# entries whose names compare equal under Windows path normalization.
one, two = root/'Config', root/'config'
one.write_text('upper')
two.write_text('lower')
if one.samefile(two):
    two = root/'config2'
    two.write_text('lower')
    os.path.normcase = lambda name: str(name).lower().replace('config2', 'config')
else:
    os.path.normcase = str.lower
for i, p in enumerate((one, two), 1):
    prefix = str(run / ('gate-g%d' % i))
    Path(prefix+'-extra-paths').write_text(str(p)+'\n')
    sys.argv = [sys.argv[0], 'start', prefix]
    helper['main']()
one.write_text('new first')
two.write_text('new second')
helper['final_scope'](run)
patch = (run/'external.patch').read_text()
assert '+new first' in patch and '+new second' in patch
PY
  )
  assert_exit 0 $? "preserve both physical names when case folding collides"
}

test_new_gate_run_preserves_earliest_baseline_or_stops() {
  _extra_fixture carry
  local prior="$ROOT/run" next="$ROOT/next" other="$ROOT/other-run" d
  mkdir "$next" "$other"
  for d in "$prior" "$next" "$other"; do
    printf '{"skill":"duet-impl","plan":"test.md","walk":"","base_sha":"abcdef","worktree":"%s"}\n' "$ROOT/project" > "$d/run-record.json"
  done
  _extra start
  echo deferred > "$FILE"
  _extra diff 0 >/dev/null
  (cd "$ROOT/project" && "$EP" carry "$next" "$prior" && "$EP" final "$next")
  assert_exit 0 $? 'fresh rerun carries previous gates'
  assert_file_contains '-before' "$next/external.patch"
  assert_file_contains '+deferred' "$next/external.patch"
  PREFIX="$next/gate-g1"
  echo "$FILE" > "$PREFIX-extra-paths"
  _extra start
  _extra diff 0 > "$next/first-attempt"
  assert_file_contains '-before' "$next/first-attempt" 'resumed gate retains its pre-edit baseline'
  assert_file_contains '+deferred' "$next/first-attempt" 'review changes made before interruption'
  echo current > "$FILE"
  (cd "$ROOT/project" && "$EP" final "$next")
  assert_file_contains '-before' "$next/external.patch"
  assert_file_contains '+current' "$next/external.patch"
  rm "$prior/gate-g1.extra-start"
  (cd "$ROOT/project" && "$EP" carry "$other" "$prior") 2>/dev/null
  assert_exit 1 $? 'do not skip lost baselines'
  (cd "$ROOT/project" && "$EP" carry "$other" '') 2>/dev/null
  assert_exit 1 $? 'no implicit Git-only fallback'
  (cd "$ROOT/project" && "$EP" carry "$other" --prior-run-git-only)
  assert_exit 0 $? 'confirmed Git-only work'
}

test_cumulative_review_distinguishes_case_aliases_from_hard_links() {
  _extra_fixture names
  (cd "$ROOT/project" && "$KOJI/bin/koji-py" - "$EP" "$ROOT" <<'PY'
import json, os, runpy, sys
from pathlib import Path
from unittest.mock import patch

helper = runpy.run_path(sys.argv[1])
root = Path(sys.argv[2])
run = root / "run"
first, second = root / "Config", root / "config"
first.write_text("original\n")
insensitive = second.exists()
# Both spellings now resolve to the same inode on either filesystem. Only
# the case-sensitive directory has two entries named Config and config.
other = root / "another-link" if insensitive else second
os.link(first, other)
assert first.samefile(second)
for n, name in enumerate((first, second), 1):
    prefix = str(run / ("gate-g%d" % n))
    Path(prefix + "-extra-paths").write_text(str(name) + "\n")
    sys.argv = [sys.argv[0], "start", prefix]
    helper["main"]()
    name.write_text("intermediate\n" if n == 1 else "latest\n")

def check(alias):
    helper["final_scope"](run)
    frozen = json.loads((run / "external.final").read_text())
    assert list(frozen) == ([str(first)] if alias else [str(first), str(second)]), list(frozen)
    diff = run / "external.patch"
    text = diff.read_text()
    assert text.count("diff --extra ") == (1 if alias else 2), text
    assert "-original" in text and "+latest" in text
    assert ("-intermediate" in text) == (not alias)
    helper["final_scope"](run, diff)

check(insensitive)
# Simulate the other volume type by changing only the directory listing.
listing = os.listdir
def opposite(parent):
    if not os.path.samefile(parent, root):
        return listing(parent)
    return ["Config", "config"] if insensitive else ["Config"]
with patch.object(os, "listdir", opposite):
    check(not insensitive)
PY
  )
  assert_exit 0 $? 'one cumulative diff per directory entry, with the first selected spelling and baseline'
}

test_external_case_alias_is_counted_once_in_size_limit() {
  _extra_fixture size
  local second="$ROOT/OTHER/CONFIG" run="$ROOT/run"
  FILE="$ROOT/other/Config"
  echo original > "$FILE"
  if [ ! "$FILE" -ef "$second" ]; then
    # The alias fixture above simulates case-insensitive lookup on this host.
    return 0
  fi
  echo "$FILE" > "$PREFIX-extra-paths"; _extra start
  echo intermediate > "$FILE"
  PREFIX="$run/gate-g2"; echo "$second" > "$PREFIX-extra-paths"; _extra start
  "$KOJI/bin/koji-py" -c 'import sys; open(sys.argv[1], "wb").write(b"x" * (1024 * 1024 + 1))' "$FILE"
  (cd "$ROOT/project" && "$EP" final "$run" && "$EP" verify "$run" "$run/external.patch")
  assert_exit 0 $? 'one large file through two case aliases still fits'
  echo changed > "$second"
  (cd "$ROOT/project" && "$EP" check "$run/external.final") 2>/dev/null
  assert_exit 1 $? 'editing through the other spelling still invalidates the review'
}

test_deleted_case_aliases_keep_the_first_baseline_after_carry() {
  _extra_fixture deleted
  (cd "$ROOT/project" && "$KOJI/bin/koji-py" - "$EP" "$ROOT" <<'PY'
import contextlib, io, json, os, runpy, sys
from pathlib import Path
from unittest.mock import patch

helper = runpy.run_path(sys.argv[1])
root = Path(sys.argv[2])
listing = os.listdir

def command(*args):
    sys.argv = [sys.argv[0], *args]
    helper["main"]()

def exercise(label, names, original, alias):
    folder = root / label
    folder.mkdir()
    run, recovered = folder / "run", folder / "recovered"
    for directory in (run, recovered):
        directory.mkdir()
        (directory / "run-record.json").write_text(json.dumps(dict(
            skill="duet-impl", plan="plan", walk="", base_sha="abc", worktree=os.getcwd())))
    first, second = [folder / name for name in names]
    if original:
        first.write_text("original\n")
    for i, name in enumerate((first, second), 1):
        prefix = str(run / ("gate-g%d" % i))
        Path(prefix + "-extra-paths").write_text(str(name) + "\n")
        if i == 1:
            command("start", prefix)
            first.write_text("intermediate\n")
            continue
        # Both names resolve to one inode. Simulate the opposite volume
        # when needed by changing the count of matching directory entries.
        link = folder / "other-link" if second.exists() else second
        os.link(first, link)
        def entries(parent):
            if not os.path.samefile(parent, folder):
                return listing(parent)
            return list(names[:1] if alias else names)
        with patch.object(os, "listdir", entries):
            command("start", prefix)
        first.unlink()
        link.unlink()
        command("start", prefix)  # resume must preserve the alias evidence
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            command("diff", prefix, "0")
        assert "-intermediate" in out.getvalue(), out.getvalue()
        command("same", prefix, "0")
    command("carry", str(recovered), str(run))
    for directory in (run, recovered):
        command("final", str(directory))
        diff = directory / "external.patch"
        command("verify", str(directory), str(diff))
        contents = diff.read_text()
        if not original and alias:
            assert contents == "", contents
        else:
            assert contents.count("deleted file") == (1 if alias else 2), contents
            assert "-original" in contents and ("-intermediate" in contents) == (not alias), contents
        frozen = json.loads((directory / "external.final").read_text())
        assert list(frozen) == ([str(first)] if alias else [str(first), str(second)]), frozen

exercise("new-upper", ("Config", "config"), False, True)
exercise("new-lower", ("config", "Config"), False, True)
exercise("edited", ("Config", "config"), True, True)
exercise("two-links", ("Config", "config"), True, False)
PY
  )
  assert_exit 0 $? 'deletions respect verified aliases, separate hard links and carried baselines'
}

test_deleted_case_alias_in_parent_directory() {
  _extra_fixture parent-names
  local first="$ROOT/other/Config" second="$ROOT/OTHER/Config" run="$ROOT/run"
  echo original > "$first"
  # On a sensitive volume the two parent directories are distinct, even
  # when the files share an inode and the same basename.
  if [ ! "$first" -ef "$second" ]; then
    mkdir "$ROOT/OTHER"
    ln "$first" "$second"
  fi
  echo "$first" > "$PREFIX-extra-paths"; _extra start
  echo intermediate > "$first"
  PREFIX="$run/gate-g2"; echo "$second" > "$PREFIX-extra-paths"; _extra start
  rm "$second"
  if [ -e "$first" ]; then rm "$first"; fi
  (cd "$ROOT/project" && "$EP" final "$run" && "$EP" verify "$run" "$run/external.patch")
  assert_exit 0 $? 'parent identity survives deletion of the file'
  assert_file_contains '-original' "$run/external.patch"
  if [ "$ROOT/other" -ef "$ROOT/OTHER" ]; then
    assert_file_not_contains '-intermediate' "$run/external.patch"
  else
    assert_file_contains '-intermediate' "$run/external.patch"
  fi
}

test_external_review_requires_an_independent_copy_even_for_an_empty_patch() {
  _extra_fixture empty
  local r="$ROOT/run" review="$ROOT/review" diff="$ROOT/review/diff.patch"
  mkdir "$review"
  _extra start
  (cd "$ROOT/project" && "$EP" final "$r")
  echo "git changes" > "$diff"
  (cd "$ROOT/project" && "$EP" verify "$r" "$diff") 2>/dev/null
  assert_exit 1 $? 'missing embedded snapshot'
  ln -s "$r/external.final" "$review/external.final"
  (cd "$ROOT/project" && "$EP" verify "$r" "$diff") 2>/dev/null
  assert_exit 1 $? 'a moving link is not a frozen snapshot'
  rm "$review/external.final"
  echo '{}' > "$review/external.final"
  (cd "$ROOT/project" && "$EP" verify "$r" "$diff") 2>/dev/null
  assert_exit 1 $? 'a stale snapshot paired with the current empty patch'
  cp "$r/external.final" "$review/external.final"
  (cd "$ROOT/project" && "$EP" verify "$r" "$diff")
  assert_exit 0 $? 'the matching empty external review is valid'
  echo "diff --extra $FILE" >> "$diff"
  (cd "$ROOT/project" && "$EP" verify "$r" "$diff") 2>/dev/null
  assert_exit 1 $? 'a stale external patch paired with the current snapshot'
  rm "$diff"
  (cd "$ROOT/project" && "$EP" verify "$r" "$diff") 2>/dev/null
  assert_exit 1 $? 'missing review patch'
}
