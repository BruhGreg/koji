# Run the lesson block as a fresh shell. Both the installation and state are private.
export HOME="$TMP/home" KOJI_STATE_DIR="$TMP/state"
INSTALL="$HOME/.claude/skills/koji"
mkdir -p "$INSTALL" "$TMP/project/docs" "$TMP/buffers"
cp -R "$KOJI/bin" "$INSTALL/"
BLOCK="$TMP/block"
awk '/^3\. \*\*Lessons\./ { found=1 }
     found && /```bash/ { copying=1; next }
     copying && /```/ { exit }
     copying { print }' "$KOJI/kick-off/SKILL.md" > "$BLOCK"
SHELLS=(bash)
if command -v zsh >/dev/null; then SHELLS+=(zsh); fi
TALLY=$(cd "$TMP/project" && source "$INSTALL/bin/koji-source" koji-detect && mkdir -p "$SESSION_DIR" && printf '%s' "$SESSION_DIR/context-sizes")
LESSONS="$TMP/project/docs/lessons.md"
PAYLOAD="$TMP/output"
WARN="$TMP/warn"

_deliver() {
  : > "$TALLY"
  (cd "$TMP/project" && TMPDIR="$TMP/buffers" "$1" "$BLOCK") > "$PAYLOAD" 2> "$WARN"
  assert_exit 0 $? "$1"
  local size
  size=$(wc -c < "$PAYLOAD" | tr -d ' ')
  [ "$size" -le 24576 ] && _ok || _fail "$1 delivered $size bytes"
  printf 'lessons %s\n' "$size" > "$TMP/expected"
  cmp -s "$TMP/expected" "$TALLY" && _ok || _fail "$1 tally differs from stdout"
  assert_eq "" "$(ls -A "$TMP/buffers")" 'no leftover lesson buffer'
}

test_1_the_ten_newest_in_full_then_one_line_each() {
  local shell
  assert_file_contains 'koji-kickoff-lessons' "$BLOCK"
  for shell in "${SHELLS[@]}"; do
    { printf '# Lessons\n\npreamble\n'; awk 'BEGIN {for(i=1;i<=45;i++) print "2026-01-01 — [ui] lesson " i "\n  more " i "\n"}'; } > "$LESSONS"
    _deliver "$shell"
    assert_file_contains '  more 10' "$PAYLOAD"; assert_file_not_contains '  more 11' "$PAYLOAD"; assert_file_not_contains 'preamble' "$PAYLOAD"
    assert_file_contains '- line 34: 2026-01-01 — [ui] lesson 11' "$PAYLOAD" "the line number in lessons.md"
    assert_eq '2026-01-01 — [ui] lesson 11' "$(sed -n 34p "$LESSONS")"
    assert_file_contains '> 10 lessons in full, 35 as one line. Open' "$PAYLOAD"
    assert_eq "" "$(cat "$WARN")"
    printf '2026-01-01 — a\n```\n2025-01-01 a log line\n```\n\n2025-12-31 — b\r\n' > "$LESSONS"; _deliver "$shell"
    assert_eq "$(printf '2026-01-01 — a\n```\n2025-01-01 a log line\n```\n\n2025-12-31 — b')" "$(cat "$PAYLOAD")" "a date in a fence starts no lesson; all in full: no note"
    rm "$LESSONS"
    _deliver "$shell"
    [ ! -s "$PAYLOAD" ] && [ ! -s "$WARN" ] && _ok || _fail 'absent file should be silent'
  done
}

test_1b_a_last_row_that_fits_is_shown() {
  python3 -I -c 'import sys
sys.stdout.write("".join("2026-01-01 %s\n\n" % ("x" * 2433) for i in range(10)) + "2026-01-01 last\n")' > "$LESSONS"
  _deliver bash; assert_file_contains "2026-01-01 last" "$PAYLOAD"; assert_file_contains "> 10 lessons in full, 1 as one line. Open" "$PAYLOAD" "room for the short note only"
}

test_2_the_bytes_hold_for_every_size() {
  local n size
  for size in 40 900 2500 9000 60000; do
    for n in 3 12 400; do
      [ $((n * size)) -le 4000000 ] || continue
      python3 -I -c 'import sys
n, size = int(sys.argv[1]), int(sys.argv[2])
sys.stdout.buffer.write("".join("2026-01-01 — [t] lesson %d %s\n\n" % (i, "漢é"*(size//5)) for i in range(1, n + 1)).encode())' "$n" "$size" > "$LESSONS"
      _deliver bash; assert_eq "" "$(cat "$WARN")" "$n x $size"
      python3 -I - "$PAYLOAD" "$n" <<'PY'
import re, sys
raw = open(sys.argv[1], "rb").read(); text = raw.decode("utf-8"); n = int(sys.argv[2])   # no cut character
full = len(re.findall(r"(?m)^2026-", text)); rows = len(re.findall(r"(?m)^- line \d+: ", text))
note = re.search(r"> (\d+) lessons in full, (\d+) as one line(?:, (\d+) older ones left out \(search [^)]*\))?\.", text)
assert full <= 10 and (full == n or note), text[-200:]
if note:
    assert (int(note[1]), int(note[2])) == (full, rows) and full + rows + int(note[3] or 0) == n
    assert int(note[3] or 0) == 0 or len(raw) > 24576 - 700, "left out although there is room"
assert rows + full > 0
PY
      assert_exit 0 $? "$n lessons of $size bytes"
    done
  done
}

test_3_a_failed_selection_gives_a_bounded_excerpt() {
  local shell mode
  python3 -I -c 'import sys; sys.stdout.buffer.write(("a漢🚀é"*10000).encode())' > "$LESSONS"
  cp "$INSTALL/bin/koji-py" "$TMP/koji-py"
  printf '#!/usr/bin/env bash\necho partial; exit 127\n' > "$INSTALL/bin/koji-py"
  for shell in "${SHELLS[@]}"; do
    _deliver "$shell"
    assert_file_contains 'lesson selection failed (exit 127' "$WARN"
    python3 -I - "$LESSONS" "$PAYLOAD" <<'PY'
import pathlib, sys
source, out = (pathlib.Path(p).read_bytes() for p in sys.argv[1:])
marker = b"\n> Lesson excerpt truncated.\n"
assert out == source[:24576-len(marker)].decode("utf-8", "ignore").encode() + marker
PY
    assert_exit 0 $? 'one UTF-8 excerpt including the truncation marker'
  done
  cp "$TMP/koji-py" "$INSTALL/bin/koji-py"
  # Simulate a temp directory that cannot hold a buffer, even when run as root.
  rmdir "$TMP/buffers" && touch "$TMP/buffers"
  (cd "$TMP/project" && TMPDIR="$TMP/buffers" bash "$BLOCK") > "$PAYLOAD" 2> "$WARN"
  assert_file_contains 'could not create a lesson buffer' "$WARN"
  [ ! -s "$PAYLOAD" ] && _ok || _fail 'buffer failure emitted lessons'
  assert_eq 'lessons 0' "$(tail -1 "$TALLY")"
}

test_4_ten_long_lessons_stay_in_full_when_the_rest_fits() {
  python3 -I -c 'import sys
rows = ["2026-01-01 — [t] lesson %d %s\n\n" % (i, "x"*(1795 if i <= 10 else 20)) for i in range(1, 16)]
sys.stdout.buffer.write("".join(rows).encode())' > "$LESSONS"
  rm -f "$TMP/buffers"; mkdir -p "$TMP/buffers"   # test_3 leaves a file there
  _deliver bash
  assert_file_contains '> 10 lessons in full, 5 as one line. Open' "$PAYLOAD"
  assert_file_contains 'Record each one as `lesson:<line>` with its bytes' "$KOJI/kick-off/SKILL.md"
}

test_it_runs_without_a_kick_off_before_it() {
  printf '# Lessons\n\n2026-01-01 — [ui] one\n' > "$LESSONS"; rm -rf "${TALLY%/*}"
  ( cd "$TMP/project" && bash "$BLOCK" ) > "$PAYLOAD" 2> "$WARN"; assert_exit 0 $? "no session folder yet"
  assert_eq "" "$(cat "$WARN")"; assert_file_contains 'lessons ' "$TALLY"
}
