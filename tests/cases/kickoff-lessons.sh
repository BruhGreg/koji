# Run the lesson block as a fresh shell. Both the installation and state are private.
export HOME="$TMP/home" KOJI_STATE_DIR="$TMP/state"
INSTALL="$HOME/.claude/skills/koji"
mkdir -p "$INSTALL" "$TMP/project/docs" "$TMP/buffers"
cp -R "$KOJI/bin" "$INSTALL/"
BLOCK="$TMP/block"
awk '/^3\. \*\*Lessons \(focus-filtered\)/ { found=1 }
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
  (cd "$TMP/project" && TMPDIR="$TMP/buffers" USER_FOCUS=canvas MODE="$2" "$1" "$BLOCK") > "$PAYLOAD" 2> "$WARN"
  assert_exit 0 $? "$1 $2"
  local size
  size=$(wc -c < "$PAYLOAD" | tr -d ' ')
  [ "$size" -le 24576 ] && _ok || _fail "$1 $2 delivered $size bytes"
  printf 'lessons %s\n' "$size" > "$TMP/expected"
  cmp -s "$TMP/expected" "$TALLY" && _ok || _fail "$1 $2 tally differs from stdout"
  assert_eq "" "$(ls -A "$TMP/buffers")" 'no leftover lesson buffer'
}

test_1_lesson_block_delivers_candidates() {
  local shell
  assert_file_contains 'koji-kickoff-lessons' "$BLOCK"
  assert_file_not_contains 'lessons-fallback' "$KOJI/kick-off/SKILL.md"
  for shell in "${SHELLS[@]}"; do
    awk 'BEGIN {for(i=1;i<=45;i++) print "2026-01-01 canvas lesson " i}' > "$LESSONS"
    _deliver "$shell" normal
    assert_file_contains 'canvas lesson 40' "$PAYLOAD"
    assert_file_contains '40 full, 0 titles, 5 omitted' "$PAYLOAD"
    assert_eq "" "$(cat "$WARN")"
    rm "$LESSONS"
    _deliver "$shell" missing
    [ ! -s "$PAYLOAD" ] && [ ! -s "$WARN" ] && _ok || _fail 'absent file should be silent'
  done
}

test_2_lesson_block_handles_degraded_selection() {
  local shell mode
  cat > "$INSTALL/bin/koji-doc-status" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = --kickoff-focus ]; then
  printf ' discard-me'; exit 3
fi
case "$MODE" in
  keep) printf '%s\n\n' "$3" ;;
  empty) exit 0 ;;
  oversize) awk 'BEGIN {for(i=0;i<25000;i++) printf "J"}' ;;
  *) printf 'discard-me'; exit 4 ;;
esac
STUB
  cat > "$INSTALL/bin/koji-plans-research" <<'STUB'
#!/usr/bin/env bash
printf 'docs/plans/open-editor.md\tplan\n'
STUB
  python3 -I -c 'import sys; sys.stdout.buffer.write(("a漢🚀é"*10000).encode())' > "$LESSONS"
  for shell in "${SHELLS[@]}"; do
    _deliver "$shell" keep
    printf 'canvas open editor\n\n' > "$TMP/good"
    cmp -s "$TMP/good" "$PAYLOAD" && _ok || _fail 'lost other signals or final newlines'
    assert_file_contains 'focus extraction failed (exit 3)' "$WARN"
    _deliver "$shell" empty
    [ ! -s "$PAYLOAD" ] && _ok || _fail 'successful empty result triggered fallback'
    for mode in failed oversize; do
      _deliver "$shell" "$mode"
      assert_file_contains 'focus extraction failed' "$WARN"
      assert_file_contains 'lesson selection failed' "$WARN"
      python3 -I - "$LESSONS" "$PAYLOAD" <<'PY'
import pathlib, sys
source, out = (pathlib.Path(p).read_bytes() for p in sys.argv[1:])
marker = b"\n> Lesson excerpt truncated.\n"
assert out == source[:24576-len(marker)].decode("utf-8", "ignore").encode() + marker
PY
      assert_exit 0 $? 'one UTF-8 excerpt including the truncation marker'
    done
  done
  # Simulate a temp directory that cannot hold a buffer, even when run as root.
  rmdir "$TMP/buffers" && touch "$TMP/buffers"
  (cd "$TMP/project" && TMPDIR="$TMP/buffers" bash "$BLOCK") > "$PAYLOAD" 2> "$WARN"
  assert_file_contains 'could not create a lesson buffer' "$WARN"
  [ ! -s "$PAYLOAD" ] && _ok || _fail 'buffer failure emitted lessons'
  assert_eq 'lessons 0' "$(tail -1 "$TALLY")"
}
