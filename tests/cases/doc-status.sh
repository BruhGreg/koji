# koji-doc-status: the ## Load on Kick-Off bullet parser and the /kick-off
# lessons-focus signal (--kickoff-focus).

DS="$KOJI/bin/koji-doc-status"
export PROJECT_ROOT="$TMP/proj"
export DOCS_PATH="$PROJECT_ROOT/.koji"
export PLANS_DIR="$DOCS_PATH/plans"
export RESEARCH_DIR="$DOCS_PATH/research"
mkdir -p "$PLANS_DIR" "$RESEARCH_DIR"
SESSION="$DOCS_PATH/agent-session.md"

_loko_paths() { "$DS" --load-on-kickoff | cut -f1 | tr '\n' ' '; }
_focus() { "$DS" --kickoff-focus "$SESSION" ""; }

test_loko_skips_bullets_inside_html_comments() {
  # The comment is the one templates/default/agent-session.md ships.
  cat > "$SESSION" <<'EOF'
# Agent Session Log

## Load on Kick-Off

<!-- Optional. Bullets here are auto-loaded by /kick-off into agent context.
     Use markdown links or plain paths. Example:
       - [<label>](docs/FOO.md)
       - docs/BAR.md
     /wrap will offer to add tagged docs whose covers paths were touched this session. -->

- docs/real.md
<!-- a one-line comment closes on its own line -->
- docs/after.md
- [Spec](docs/spec.md) <!-- an inline note keeps its bullet -->

---

<!-- Active sessions below. Older sessions archived to sessions/ directory. -->

## Session: one [Claude]

- docs/not-loko.md
EOF
  assert_eq "docs/real.md docs/after.md docs/spec.md " "$(_loko_paths)"
}

test_kickoff_focus_reads_only_the_last_notes_block() {
  # /wrap appends sessions at the bottom. The two older blocks hold 28 lines,
  # more than the 20-line cap, so a reader that keeps every block never
  # reaches the newest one.
  {
    printf '# Agent Session Log\n\n'
    for s in one two three; do
      printf '## Session: %s [Claude]\n\n### Summary\n\nDid %s.\n\n### Notes for Next Session\n\n' "$s" "$s"
      for i in $(seq 1 12); do printf 'note-%s-%02d\n' "$s" "$i"; done
      printf '\n'
    done
  } > "$SESSION"
  local out; out="$(_focus)"
  assert_contains "note-three-01" "$out" "newest notes, first line"
  assert_contains "note-three-12" "$out" "newest notes, last line"
  assert_not_contains "note-one-" "$out" "oldest notes"
  assert_not_contains "note-two-" "$out" "older notes"
}

test_kickoff_focus_caps_the_last_block_at_20_lines() {
  {
    printf '## Session: one [Claude]\n\n### Notes for Next Session\n\n'
    for i in $(seq 1 30); do printf 'line-%02d\n' "$i"; done
  } > "$SESSION"
  # The 20 lines are the blank line under the heading and line-01..line-19.
  local out; out="$(_focus)"
  assert_contains "line-19" "$out" "line 20 of the block"
  assert_not_contains "line-20" "$out" "line 21 of the block"
}

# --- --lessons-relevant: the cap says when it cuts ---

_lessons() {   # _lessons <count>: that many dated one-line lessons, newest first, all naming "canvas"
  local n="$1" i
  : > "$DOCS_PATH/lessons.md"
  for i in $(seq 1 "$n"); do
    printf '2026-%02d-%02d [ui] canvas lesson number %d\n\n' $(( 12 - (i - 1) / 28 )) $(( 28 - (i - 1) % 28 )) "$i" >> "$DOCS_PATH/lessons.md"
  done
}

test_lessons_cap_says_how_many_older_matches_it_dropped() {
  _lessons 45
  local out; out=$("$DS" --lessons-relevant --focus "canvas zoom" --limit 40)
  assert_eq 40 "$(printf '%s\n' "$out" | grep -c '^2026-')" "the newest 40"
  assert_contains "> Note: 5 more candidate lesson(s) are not shown" "$out"
  assert_contains "lesson number 40" "$out"
  assert_not_contains "lesson number 41" "$out" "the oldest are the ones cut"
}

test_lessons_under_the_cap_print_no_note() {
  _lessons 10
  local out; out=$("$DS" --lessons-relevant --focus "canvas zoom" --limit 40)
  assert_eq 10 "$(printf '%s\n' "$out" | grep -c '^2026-')"
  assert_not_contains "Note:" "$out"
  out=$("$DS" --lessons-relevant --focus "" --limit 40)
  assert_not_contains "Note:" "$out" "the cold start is a top-10 by design, not a cut"
}


# --- kickoff focus: the first TODO section's items only ---

test_kickoff_focus_takes_the_first_todo_section_items_only() {
  printf '# Agent Session Log\n' > "$SESSION"
  cat > "$TMP/todo.md" <<'EOF'
# Project TODO

> Links and an audit note live here.

Some prose that says slimmed.

## Next

- [ ] fix zebra parser
- [x] finished ostrich work
  - [ ] nested kiwi step
### Grow llama

## Someday

- [ ] walrus
EOF
  local out; out="$("$DS" --kickoff-focus "$SESSION" "$TMP/todo.md")"
  assert_contains "zebra" "$out"
  assert_contains "llama" "$out"
  assert_contains "kiwi" "$out" "indented items count"
  assert_not_contains "audit" "$out" "blockquote"
  assert_not_contains "slimmed" "$out" "prose"
  assert_not_contains "walrus" "$out" "later section"
  assert_not_contains "ostrich" "$out" "checked item"
}

test_kickoff_focus_skips_a_done_section_and_caps_at_10() {
  printf '# Agent Session Log\n' > "$SESSION"
  {
    printf '## Done\n\n- [ ] olddone\n\n## Next\n\n'
    for i in $(seq 1 15); do printf -- '- [ ] item-%02d\n' "$i"; done
  } > "$TMP/todo.md"
  local out; out="$("$DS" --kickoff-focus "$SESSION" "$TMP/todo.md")"
  assert_not_contains "olddone" "$out" "Done section"
  assert_contains "item-10" "$out"
  assert_not_contains "item-11" "$out" "the cap"
}

# --- --lessons-relevant: baseline first, then most distinct tokens ---

test_lessons_order_is_baseline_then_distinct_token_count() {
  cat > "$DOCS_PATH/lessons.md" <<'EOF'
2026-12-10 [a] newest filler

2026-12-09 [a] second filler

2026-12-08 [a] third filler

2026-12-07 [a] alpha only, newer

2026-12-06 [a] alpha only, older

2026-12-05 [a] alpha and beta together
EOF
  local out order; out=$("$DS" --lessons-relevant --focus "[Alpha](x/beta.md)" --limit 5)
  order=$(printf '%s\n' "$out" | grep '^2026-' | cut -c1-10 | tr '\n' ' ')
  assert_eq "2026-12-10 2026-12-09 2026-12-08 2026-12-05 2026-12-07 " "$order" "baseline, then two hits, then one hit"
  assert_contains "> Note: 1 more candidate lesson(s) are not shown" "$out"
}

test_kickoff_focus_takes_a_flat_todo_and_drops_numbers_from_lessons() {
  printf '# TODO\n\n- [ ] fix the zebra parser\n- [x] done llama\n' > "$TMP/flat.md"
  OUT=$("$DS" --kickoff-focus "$SESSION" "$TMP/flat.md")
  assert_contains "zebra" "$OUT" "a TODO with no section heading still gives its items"
  assert_not_contains "llama" "$OUT" "a checked item is skipped"
  _lessons 10
  OUT=$("$DS" --lessons-relevant --focus "ship parser (due 2026-12-10)" --limit 5)
  assert_not_contains "Note:" "$OUT" "a date in the focus does not match every dated lesson"
}

test_kickoff_focus_skips_a_fenced_block_in_todo() {
  printf '# TODO\n\n## Next\n\n```md\n## Example\n- [ ] not a task\n```\n- [ ] real zebra task\n## Someday\n- [ ] walrus\n' > "$TMP/fenced.md"
  OUT=$("$DS" --kickoff-focus "$SESSION" "$TMP/fenced.md")
  assert_contains "real zebra task" "$OUT" "a heading inside a fence does not end the section"
  assert_not_contains "not a task" "$OUT"
  assert_not_contains "walrus" "$OUT"
}

# --- --loko-dropped: paths that left Load on Kick-Off within the last N wraps ---
_loko_repo() {   # a scripted history of agent-session.md; PR is the project
  PR="$TMP/lk"; rm -rf "$PR"; mkdir -p "$PR/docs"
  git -C "$PR" init -q
  local v
  for v in "a b" "a" "a c"; do
    { printf '# Log\n\n## Load on Kick-Off\n\n'; for d in $v; do printf -- '- docs/%s.md\n' "$d"; done; printf '\n## Session: x\n'; } > "$PR/docs/agent-session.md"
    git -C "$PR" add -A && git -C "$PR" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm "wrap $v"
  done
}
_dropped() {   # _dropped [N...] → the paths, space-joined
  ( export PROJECT_ROOT="$PR" DOCS_PATH="$PR/docs" PLANS_DIR="$PR/docs/plans" RESEARCH_DIR="$PR/docs/research"
    "$DS" --loko-dropped "$@" | tr '\n' ' ' )
}

test_loko_dropped_over_a_scripted_history() {
  _loko_repo
  assert_eq "docs/b.md " "$(_dropped)" "b left in the second wrap: within the default 3"
  assert_eq "docs/b.md " "$(_dropped 2)" "N=2: three versions are read"
  assert_eq "" "$(_dropped 1)" "N=1: only the last two versions, b is older"
  assert_eq "docs/b.md " "$(_dropped abc)" "a bad N falls back to 3"
}

test_loko_dropped_counts_an_uncommitted_drop() {
  _loko_repo
  printf '# Log\n\n## Load on Kick-Off\n\n- docs/a.md\n\n## Session: x\n' > "$PR/docs/agent-session.md"
  assert_eq "docs/b.md docs/c.md " "$(_dropped | tr ' ' '\n' | sort | tr '\n' ' ')" "c is dropped in the working tree"
}

test_loko_dropped_without_history_is_empty() {
  PR="$TMP/lk2"; rm -rf "$PR"; mkdir -p "$PR/docs"; git -C "$PR" init -q
  printf '## Load on Kick-Off\n- docs/a.md\n' > "$PR/docs/agent-session.md"
  assert_eq "" "$(_dropped)"
}

test_scan_tagged_leaves_the_memory_folder_out() {
  PR="$TMP/sc"; rm -rf "$PR"; mkdir -p "$PR/docs/memory" "$PR/src"
  git -C "$PR" init -q
  printf -- '---\ncovers: src\n---\nreal doc\n' > "$PR/docs/real.md"
  printf -- '---\nname: n\ncovers: src\n---\nnote\n' > "$PR/docs/memory/n.md"
  echo x > "$PR/src/a"
  git -C "$PR" add -A && git -C "$PR" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm c
  out=$( export PROJECT_ROOT="$PR" DOCS_PATH="$PR/docs" PLANS_DIR="$PR/docs/plans" RESEARCH_DIR="$PR/docs/research"; "$DS" --scan-tagged | cut -f1 )
  assert_contains "docs/real.md" "$out"
  assert_not_contains "memory" "$out"
}

test_lessons_byte_ceiling_includes_labels_notices_and_newlines() {
  # Keep stdout as bytes. Shell command substitution would drop newlines.
  python3 -I - "$DS" "$DOCS_PATH/lessons.md" <<'PY'
from pathlib import Path
import re, subprocess, sys
ds, path = sys.argv[1], Path(sys.argv[2])

def select(cap=None, focus="canvas", limit=40):
    args = [ds, "--lessons-relevant", "--focus", focus, "--limit", str(limit)]
    if cap is not None:
        args.extend(["--max-bytes", str(cap)])
    raw = subprocess.check_output(args)
    assert not cap or len(raw) <= cap, (cap, len(raw))
    raw.decode("utf-8")
    assert b"lessons.md" not in raw
    return raw

def counts(raw, expected):
    note = re.findall(rb"^> Note: (\d+) full, (\d+) titles, (\d+) omitted\.$", raw, re.M)
    assert len(note) == 1, raw[-200:]
    full, titles, omitted = map(int, note[0])
    assert full + titles + omitted == expected
    assert full == len(re.findall(rb"^2026-", raw, re.M))
    assert titles == len(re.findall(rb"^- 2026-", raw, re.M))
    return full, titles, omitted

def lessons(n, size):
    rows = [f"2026-01-01 canvas #{i:02}\n  {'x'*size}\n".encode() for i in range(n)]
    path.write_bytes(b"".join(rows))
    return [r + b"\n" for r in rows]

rows = lessons(45, 220)
assert select() == select(0)
assert counts(select(24576), 45) == (40, 0, 5)
raw = select(600)
full, titles, omitted = counts(raw, 45)
assert full == 2 and titles and omitted and raw.startswith(b"".join(rows[:2]))
assert len(b"".join(rows[:3])) > 600
assert b"- 2026-01-01 canvas #02" in raw
assert counts(select(600, ""), 10)[:2] == (full, titles)
assert counts(select(600, "", 2), 10) == (2, 0, 8)
assert counts(select(600, limit=3), 45) == (2, 1, 42)

rows = lessons(20, 2020)
assert len(path.read_bytes()) >= 40000
full, titles, omitted = counts(select(24576), 20)
assert 0 < full < 20 and titles > 0
# Once labels start, even a later body small enough to fit stays out.
path.write_bytes(b"2026-01-01 canvas\n" + b"x"*5000 + b"\n2026-01-02 canvas\n  tiny\n")
raw = select(600, "")
assert counts(raw, 2) == (0, 2, 0) and b"tiny" not in raw

rows = lessons(2, 120)
whole = b"".join(rows)
assert select(len(whole)) == whole
assert counts(select(len(whole)-1), 2)[0] == 1
edge = len(rows[0]) + len(b"> Note: 1 full, 0 titles, 1 omitted.\n")
assert counts(select(edge), 2) == (1, 0, 1)
assert counts(select(edge-1), 2)[0] == 0

path.write_text("2026-01-01 canvas " + "漢🚀é"*12000, encoding="utf-8")
assert select(1) == b"" and select(3) == b"+1\n"
for cap in [2, 9, 12, 32, 36, 37, *range(55, 67), 600, 24576]:
    raw = select(cap)
    if cap >= 55:
        assert counts(raw, 1) == (0, 1, 0) and b"..." in raw
PY
  assert_exit 0 $? 'bounded selector'
}

test_lessons_invalid_max_bytes_is_a_usage_error() {
  local value
  for value in "" -1 1.5 2bad; do
    "$DS" --lessons-relevant --max-bytes "$value" > "$TMP/output" 2> "$TMP/error"
    assert_exit 2 $? "invalid budget [$value]"
    assert_file_contains '--max-bytes' "$TMP/error"
    [ ! -s "$TMP/output" ] && _ok || _fail 'invalid input printed lessons'
  done
  "$DS" --lessons-relevant --max-bytes > "$TMP/output" 2> "$TMP/error"
  assert_exit 2 $? 'missing byte count'
}
