#!/usr/bin/env bash
# tests/cases/kick-off-sentinel.sh — /kick-off Step 0e, the session-start
# marker, run from the skill's own text: the bash block is cut out of
# kick-off/SKILL.md, so the test exercises exactly what an agent runs.
# First write wins, except for a marker that is no longer in HEAD's history.

SKILL="$KOJI/kick-off/SKILL.md"

_block() {   # the 0e bash block → $TMP/0e.sh
  python3 -I - "$SKILL" "$TMP/0e.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index("### 0e. Record session start"); j = s.index("```bash", i) + len("```bash\n"); k = s.index("\n```", j)
# the block sources koji-detect for SESSION_DIR; the test sets SESSION_DIR itself
block = s[j:k].replace("source \"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/bin/koji-source koji-detect\n", ":\n", 1)
open(sys.argv[2], "w").write(block.replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
}
_g() { git -C "$TMP/r" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
_repo() {   # _repo [commits]: a fresh repo with that many commits (default 2), and no marker
  rm -rf "$TMP/r" "$TMP/s"; mkdir -p "$TMP/r"
  git -C "$TMP/r" init -q
  local i=1   # a while loop: BSD `seq 1 0` counts down, and an empty repo needs no commit
  while [ "$i" -le "${1:-2}" ]; do echo "$i" > "$TMP/r/f"; _g add f; _g commit -qm "c$i"; i=$((i + 1)); done
  _block
}
_0e() {   # → OUT, RC; the marker is $TMP/s/start
  RC=0
  OUT=$( cd "$TMP/r" && SESSION_DIR="$TMP/s" SESSION_START_FILE="$TMP/s/start" bash "$TMP/0e.sh" 2>&1 ) || RC=$?
}
_head() { git -C "$TMP/r" rev-parse HEAD; }

test_no_marker_writes_head() {
  _repo; _0e
  assert_exit 0 "$RC"; assert_eq "" "$OUT"
  assert_eq "$(_head)" "$(cat "$TMP/s/start")"
}

test_an_ancestor_marker_is_kept() {
  _repo; _0e
  local first; first=$(cat "$TMP/s/start")
  echo 3 > "$TMP/r/f"; _g add f; _g commit -qm c3
  _0e
  assert_eq "$first" "$(cat "$TMP/s/start")" "first write wins: a second kick-off keeps the real start"
  assert_eq "" "$OUT" "and says nothing"
}

test_a_marker_amended_out_of_history_is_reset() {
  _repo; _0e
  local old; old=$(cat "$TMP/s/start")
  echo 2b > "$TMP/r/f"; _g add f; _g commit -q --amend -m c2b
  _0e
  assert_exit 0 "$RC"
  assert_eq "$(_head)" "$(cat "$TMP/s/start")" "the dropped commit is no session start"
  assert_contains "Session start reset to HEAD" "$OUT"
  assert_contains "$old" "$OUT" "the line names the old marker"
}

test_a_marker_that_names_no_object_is_reset() {
  _repo; mkdir -p "$TMP/s"; echo 0123456789abcdef0123456789abcdef01234567 > "$TMP/s/start"
  _0e
  assert_eq "$(_head)" "$(cat "$TMP/s/start")"
  assert_contains "Session start reset to HEAD" "$OUT"
}

test_an_empty_repo_writes_no_marker() {
  _repo 0; _0e
  assert_exit 0 "$RC"
  [ ! -e "$TMP/s/start" ]; assert_exit 0 $? "no HEAD, no marker"
}

test_a_marker_ahead_of_head_is_kept() {
  # An older checkout: HEAD is behind the marker. Resetting would keep the old
  # commit as the start once HEAD is at the tip again.
  _repo 3; _0e
  local tip; tip=$(cat "$TMP/s/start")
  _g checkout -q HEAD~2
  _0e
  assert_eq "$tip" "$(cat "$TMP/s/start")" "kept"
  assert_eq "" "$OUT"
}

test_the_session_id_goes_in_its_own_file() {
  _repo
  OUT=$( cd "$TMP/r" && CLAUDE_CODE_SESSION_ID=sess-1 SESSION_DIR="$TMP/s" bash "$TMP/0e.sh" 2>&1 )
  assert_eq "$(_head)" "$(cat "$TMP/s/start")" "the marker keeps one line, the rev"
  assert_eq 1 "$(wc -l < "$TMP/s/start" | tr -d ' ')" "exactly one line"
  assert_eq "sess-1" "$(cat "$TMP/s/start-session")"
  # a reset marker is rewritten, and a missing id removes the stale one
  echo 2b > "$TMP/r/f"; _g add f; _g commit -q --amend -m c2b
  OUT=$( cd "$TMP/r" && env -u CLAUDE_CODE_SESSION_ID SESSION_DIR="$TMP/s" bash "$TMP/0e.sh" 2>&1 )
  [ ! -e "$TMP/s/start-session" ]; assert_exit 0 $? "no id: no stale ownership"
}

test_a_worktree_writes_its_own_marker_never_the_session_start_file() {
  _repo
  _g worktree add -q "$TMP/wt" -b side
  mkdir -p "$TMP/main-s"; printf 'main-marker\n' > "$TMP/main-s/start"
  OUT=$( cd "$TMP/wt" && SESSION_DIR="$TMP/wt-s" SESSION_START_FILE="$TMP/main-s/start" bash "$TMP/0e.sh" 2>&1 )
  assert_eq "main-marker" "$(cat "$TMP/main-s/start")" "the main checkout's marker is untouched"
  assert_eq "$(git -C "$TMP/wt" rev-parse HEAD)" "$(cat "$TMP/wt-s/start")" "its own marker is written"
}
