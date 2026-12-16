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

test_kick_off_prints_the_lessons_it_asked_for() {
  # The block used to end on an assignment: the agent got nothing, the note included.
  _lessons 45
  printf '# Agent Session Log\n' > "$SESSION"
  python3 -I - "$KOJI/kick-off/SKILL.md" "$TMP/lessons-block.sh" <<'PY'
import sys, textwrap
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index("**Lessons (focus-filtered).**"); j = s.index("```bash", i) + len("```bash\n"); k = s.index("```", j)
b = textwrap.dedent(s[j:k]).replace("~/.claude/skills/koji/", '"$KOJI"/')
assert b.count('source "$KOJI"/bin/koji-source koji-detect\n') == 1
# The case exports the koji-detect variables itself (DOCS_PATH, HAS_TODO), so the block's detect line is a no-op here.
open(sys.argv[2], "w").write(b.replace('source "$KOJI"/bin/koji-source koji-detect\n', ':\n'))
PY
  local out; out=$(export KOJI; USER_FOCUS="canvas zoom" HAS_TODO=false bash "$TMP/lessons-block.sh" 2>&1)
  assert_contains "canvas lesson number 1" "$out" "the candidates reach the agent"
  assert_contains "> Note: 5 more candidate lesson(s) are not shown" "$out" "and so does the note"
  assert_not_contains "LESSONS_EXIT" "$out" "a clean run prints no status line"
  mkdir -p "$TMP/stub/bin"
  printf '#!/usr/bin/env bash\ncase "$1" in --kickoff-focus) exit 3 ;; *) exit 4 ;; esac\n' > "$TMP/stub/bin/koji-doc-status"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/stub/bin/koji-plans-research"
  chmod +x "$TMP/stub/bin/"*
  out=$(export KOJI="$TMP/stub"; USER_FOCUS="canvas" HAS_TODO=false bash "$TMP/lessons-block.sh" 2>&1)
  assert_contains "FOCUS_EXIT=3 LESSONS_EXIT=4" "$out" "a failed helper shows its status"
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

test_lessons_max_bytes_caps_bodies_and_lists_overflow_titles() {
  : > "$DOCS_PATH/lessons.md"
  local i pad
  pad=$(printf 'x%.0s' $(seq 1 220))
  for i in 1 2 3 4 5; do
    printf '2026-12-0%d [ui] canvas big lesson %d\n  detail line %s\n\n' "$((10 - i))" "$i" "$pad" >> "$DOCS_PATH/lessons.md"
  done
  local out; out=$("$DS" --lessons-relevant --focus "canvas" --limit 10 --max-bytes 600)
  assert_contains "canvas big lesson 1" "$out" "first match shown in full"
  assert_contains "detail line $pad" "$out" "full body included while under budget"
  assert_contains "- 2026-12-0" "$out" "overflow matches emitted as compact title lines"
  assert_contains "> Note:" "$out" "byte-budget note footer printed"
  assert_contains "budget 600 bytes" "$out" "footer names byte cap"
  assert_file_not_contains "first 3" "$KOJI/kick-off/SKILL.md" "stale first 3 wording removed"
  assert_file_contains "--max-bytes 24576" "$KOJI/kick-off/SKILL.md" "kick-off passes default 24 KB cap"

  # Cold-start (--focus "") also respects --max-bytes, and overflow is strictly one-way (Codex M13 + Claude #8)
  printf '2026-12-01 [ui] tiny tail lesson\n  tiny\n\n' >> "$DOCS_PATH/lessons.md"
  local cold; cold=$("$DS" --lessons-relevant --focus "" --limit 10 --max-bytes 600)
  assert_contains "### More matched lessons (titles only" "$cold" "cold start enforces --max-bytes"
  assert_contains "- 2026-12-01 [ui] tiny tail lesson" "$cold" "one-way overflow: tiny later entry stays title-only"
  assert_not_contains "  tiny" "$cold" "tiny later body not printed after titles-only header"
}
