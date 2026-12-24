#!/usr/bin/env bash
# tests/cases/wrap-steps.sh — /wrap's bash blocks, cut from wrap/SKILL.md and run
# as an agent would: the session marker readers, the memory list, the guard
# before a commit, the cleanup, and the dropped-doc list.

export HOME="$TMP/home" KOJI_STATE_DIR="$TMP/state"
mkdir -p "$HOME"
G() { git -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }

_cut() {   # _cut <anchor text inside the block> <nth match, from 1> <out>
  python3 -I - "$KOJI/wrap/SKILL.md" "$1" "$2" "$3" <<'PY'
import re, sys
s = open(sys.argv[1], encoding="utf-8").read()
pos = -1
for _ in range(int(sys.argv[3])):
    pos = s.index(sys.argv[2], pos + 1)
j = s.rindex("```bash\n", 0, pos) + len("```bash\n"); k = re.compile(r"\n[ ]*```").search(s, pos).start()
import textwrap
b = textwrap.dedent(s[j:k]).replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/')
b = re.sub(r"(?m)^(\s*)source <\((.*)\)$", r'\1eval "$(\2)"', b)   # macOS bash 3.2 cannot `source <(...)`; zsh can
open(sys.argv[4], "w").write(b + "\n")
PY
}
_setup() {   # main repo M + linked worktree W; S = main's session dir, WS = the worktree's
  rm -rf "$TMP/m" "$TMP/w" "$TMP/state"; mkdir -p "$TMP/m"
  ( cd "$TMP/m" && git init -q && echo a > a && git add a && G commit -qm one && G worktree add -q "$TMP/w" -b side )
  M=$(cd "$TMP/m" && git rev-parse --show-toplevel); W=$(cd "$TMP/w" && git rev-parse --show-toplevel)
  S=$(cd "$M" && eval "$("$KOJI/bin/koji-detect")" && printf %s "$SESSION_DIR")
  WS=$(cd "$W" && eval "$("$KOJI/bin/koji-detect")" && printf %s "$SESSION_DIR")
}
_run() { ( cd "$1" && bash "$2" 2>&1 ); }

test_marker_readers_say_when_the_marker_is_the_mains() {
  _setup
  mkdir -p "$S"; git -C "$M" rev-parse HEAD > "$S/start"
  _cut 'ACTIVE_PLANS=$(' 1 "$TMP/2b.sh"
  _cut 'SESSION_START=$(cat' 2 "$TMP/2c.sh"
  for b in 2b 2c; do
    out=$(_run "$W" "$TMP/$b.sh")
    assert_contains "Session start: the main checkout's marker ($S/start)" "$out" "$b worktree"
    out=$(_run "$M" "$TMP/$b.sh")
    assert_not_contains "Session start:" "$out" "$b main checkout"
  done
  mkdir -p "$WS"; git -C "$W" rev-parse HEAD > "$WS/start"
  assert_not_contains "Session start:" "$(_run "$W" "$TMP/2c.sh")" "an own marker wins"
}

test_the_memory_list_in_step_5() {
  _setup; _cut 'NOTES=$(' 1 "$TMP/mem.sh"
  printf 'memory: repo\n' > "$M/.koji.yaml"
  mkdir -p "$M/docs/memory"
  printf -- '---\nname: a-rule\ndescription: be kind\nmetadata:\n  type: feedback\n---\nx\n' > "$M/docs/memory/a-rule.md"
  printf '# Memory\n- [a-rule](a-rule.md) — be kind\n' > "$M/docs/memory/MEMORY.md"
  out=$(_run "$M" "$TMP/mem.sh")
  assert_contains "Memory notes this session (committed with the docs):" "$out"
  assert_contains "A a-rule.md — be kind" "$out"
  rm "$M/.koji.yaml"
  assert_contains "Memory notes this session (not adopted: /wrap leaves them out of the commit):" "$(_run "$M" "$TMP/mem.sh")"
  # a linked worktree, not adopted: the same heading
  mkdir -p "$W/docs/memory"; cp "$M/docs/memory/a-rule.md" "$W/docs/memory/"
  assert_contains "not adopted: /wrap leaves them out" "$(_run "$W" "$TMP/mem.sh")"
  # a linked worktree of an ADOPTED project: this checkout's notes go with the docs here,
  # and the main checkout's uncommitted notes are listed apart
  printf 'memory: repo\n' > "$M/.koji.yaml"
  printf -- '---\nname: w-rule\ndescription: from the worktree\nmetadata:\n  type: feedback\n---\nx\n' > "$W/docs/memory/w-rule.md"
  out=$(_run "$W" "$TMP/mem.sh")
  assert_contains "Memory notes this session (committed with the docs here):" "$out"
  assert_contains "A w-rule.md — from the worktree" "$out"
  assert_contains "Memory notes saved in the main checkout (a /wrap there commits them):" "$out"
  assert_contains "A a-rule.md — be kind" "$out" "the main checkout's own notes"
  rm "$W/docs/memory/w-rule.md"
  # nothing changed: no output
  rm -rf "$M/docs"; assert_eq "" "$(_run "$M" "$TMP/mem.sh")"
}

test_the_guard_before_a_commit() {
  _setup; _cut 'guard-staged; GUARD=$?' 1 "$TMP/guard.sh"
  mkdir -p "$M/docs/memory"
  printf 'owner is someone@example.com\n' > "$M/docs/memory/leak.md"
  printf '# Memory\n' > "$M/docs/memory/MEMORY.md"   # a folder with an index is memory; this project is not adopted
  git -C "$M" add -A
  out=$(_run "$M" "$TMP/guard.sh")
  assert_contains "left out: docs/memory/leak.md" "$out"
  assert_contains "Nothing left staged after the memory guard — commit skipped." "$out"
  assert_not_contains "Memory guard failed" "$out"
  printf 'code\n' > "$M/b.txt"; git -C "$M" add b.txt
  out=$(_run "$M" "$TMP/guard.sh")
  assert_eq "" "$out" "a clean stage prints nothing"
}

test_the_cleanup_deletes_only_what_the_session_owns() {
  _setup; _cut 'rm "$SESSION_DIR/start" "$SESSION_DIR/start-session"' 1 "$TMP/clean.sh"
  mkdir -p "$S" "$WS"
  git -C "$M" rev-parse HEAD > "$S/start"; echo sess-1 > "$S/start-session"
  # the worktree has no marker of its own and the session id differs: main's files stay
  ( cd "$W" && CLAUDE_CODE_SESSION_ID=other bash "$TMP/clean.sh" >/dev/null 2>&1 )
  [ -f "$S/start" ] && [ -f "$S/start-session" ] && _ok || _fail "a not-owned marker was deleted"
  # the same session: both of main's files go
  ( cd "$W" && CLAUDE_CODE_SESSION_ID=sess-1 bash "$TMP/clean.sh" >/dev/null 2>&1 )
  [ ! -e "$S/start" ] && [ ! -e "$S/start-session" ] && _ok || _fail "an owned marker stayed"
  # an own marker and the memory-seen record
  git -C "$W" rev-parse HEAD > "$WS/start"; echo s > "$WS/start-session"
  ( cd "$W" && bash "$TMP/clean.sh" >/dev/null 2>&1 )
  [ ! -e "$WS/start" ] && [ ! -e "$WS/start-session" ] && _ok || _fail "own marker stayed"
  assert_file_contains "$(git -C "$W" rev-parse HEAD)" "$WS/memory-seen" "seen is recorded after a commit"
}

test_the_dropped_docs_block() {
  _cut 'loko-dropped 3' 1 "$TMP/drop.sh"
  PR="$TMP/lkw"; rm -rf "$PR"; mkdir -p "$PR/docs"; git -C "$PR" init -q
  for v in "a b" "a"; do
    { printf '## Load on Kick-Off\n\n'; for d in $v; do printf -- '- docs/%s.md\n' "$d"; done; printf '\n## Session: x\n'; } > "$PR/docs/agent-session.md"
    git -C "$PR" add -A && G -C "$PR" commit -qm "w" 2>/dev/null || ( cd "$PR" && G commit -qm w )
  done
  out=$(cd "$PR" && PROJECT_ROOT="$PR" DOCS_PATH="$PR/docs" PLANS_DIR="$PR/docs/plans" RESEARCH_DIR="$PR/docs/research" bash "$TMP/drop.sh" 2>&1)
  assert_eq "docs/b.md" "$out"
}

test_the_guard_block_says_a_failure_whatever_the_exit_code() {
  _setup; _cut 'guard-staged; GUARD=$?' 1 "$TMP/guard.sh"
  grep -q 'GUARD" = 0 \] || echo "Memory guard failed (exit \$GUARD)' "$TMP/guard.sh" && _ok || _fail "the block does not report every non-zero exit"
  # a guard that exits 2 (here: a stub standing in for koji-memory) is reported
  mkdir -p "$TMP/fakek/bin"; printf '#!/bin/sh\nexit 2\n' > "$TMP/fakek/bin/koji-memory"; chmod +x "$TMP/fakek/bin/koji-memory"
  sed "s|\"\$KOJI\"/bin/koji-memory|$TMP/fakek/bin/koji-memory|" "$TMP/guard.sh" > "$TMP/guard2.sh"
  out=$(_run "$M" "$TMP/guard2.sh")
  assert_contains "Memory guard failed (exit 2) — nothing committed; changes remain staged." "$out"
}

test_the_scratch_clean_runs_in_sub_step_7_not_8() {
  # sub-step 8 is skipped after a failed gate or commit; the leftover cleanup must not be
  local n7 n8
  n7=$(grep -n '^7\. \*\*After committing' "$KOJI/wrap/SKILL.md" | cut -d: -f1)
  n8=$(grep -n '^8\. \*\*Delete the session-start sentinel' "$KOJI/wrap/SKILL.md" | cut -d: -f1)
  c=$(grep -n 'koji-scratch clean' "$KOJI/wrap/SKILL.md" | cut -d: -f1)
  assert_eq "1" "$(printf '%s\n' "$c" | grep -c .)" "one clean line"
  [ "$c" -gt "$n7" ] && [ "$c" -lt "$n8" ] && _ok || _fail "clean is not in sub-step 7 (7=$n7 clean=$c 8=$n8)"
}

test_k5_merged_branch_line() {
  _setup; _cut 'is already merged into' 1 "$TMP/k5.sh"
  local R="$TMP/k5r"; rm -rf "$R"; mkdir -p "$R"
  ( cd "$R" && git init -q -b main && echo a > a && git add a && G commit -qm one )
  # a fresh branch: silent
  git -C "$R" checkout -q -b fresh
  out=$(_run "$R" "$TMP/k5.sh"); assert_eq "" "$out" "a fresh branch"
  # a branch with its own commit, merged into main: fires
  git -C "$R" checkout -q -b feat; echo b > "$R/b"; git -C "$R" add b; G -C "$R" commit -qm two
  git -C "$R" checkout -q main; G -C "$R" merge -q --ff-only feat
  git -C "$R" checkout -q feat
  out=$(_run "$R" "$TMP/k5.sh")
  assert_contains "⚠ feat is already merged into main — this wrap's commit lands on feat, where a kick-off on main will not see it." "$out"
  # a stale local main, but origin/main holds HEAD: fires
  git -C "$R" update-ref refs/remotes/origin/main "$(git -C "$R" rev-parse feat)"
  git -C "$R" update-ref refs/heads/main "$(git -C "$R" rev-parse main~1)"
  out=$(_run "$R" "$TMP/k5.sh")
  assert_contains "⚠ feat is already merged into main" "$out" "stale local default, remote holds HEAD"
  git -C "$R" update-ref refs/heads/main "$(git -C "$R" rev-parse feat)"
  # no origin/HEAD: a stale local main must not beat origin/master, the only remote default
  git -C "$R" update-ref -d refs/remotes/origin/main
  git -C "$R" update-ref refs/remotes/origin/master "$(git -C "$R" rev-parse feat)"
  git -C "$R" update-ref refs/heads/main "$(git -C "$R" rev-parse main~1)"
  out=$(_run "$R" "$TMP/k5.sh")
  assert_contains "⚠ feat is already merged into master" "$out" "origin/master wins over a stale local main"
  git -C "$R" update-ref -d refs/remotes/origin/master
  git -C "$R" update-ref refs/remotes/origin/main "$(git -C "$R" rev-parse feat)"
  git -C "$R" update-ref refs/heads/main "$(git -C "$R" rev-parse feat)"
  # the default branch, with a child branch holding HEAD: silent
  git -C "$R" checkout -q main
  out=$(_run "$R" "$TMP/k5.sh"); assert_eq "" "$out" "on the default branch"
  # detached: silent
  git -C "$R" checkout -q --detach
  out=$(_run "$R" "$TMP/k5.sh"); assert_eq "" "$out" "detached HEAD"
}

test_wrap_blocks_that_use_detected_variables_source_koji_detect_first() {
  local a
  for a in 'HANDOFF_LINES=$(' 'UNARCHIVED=$('; do
    _cut "$a" 1 "$TMP/blk.sh"
    case "$(sed -n 1p "$TMP/blk.sh")" in
      'source "$KOJI"/bin/koji-source koji-detect') _ok ;;
      *) _fail "block holding [$a] does not start with the koji-detect source: $(sed -n 1p "$TMP/blk.sh")" ;;
    esac
  done
}

test_wrap_commit_gate_timeout_config_and_prune_list_only() {
  _setup
  # Default is 1800
  local t; t=$(cd "$M" && eval "$("$KOJI/bin/koji-detect")" && printf '%s' "$WRAP_COMMIT_GATE_TIMEOUT")
  assert_eq "1800" "$t" "default WRAP_COMMIT_GATE_TIMEOUT"
  # Configured positive int overrides default
  printf 'wrap:\n  commit_gate_timeout: 450\n' > "$M/.koji.yaml"
  t=$(cd "$M" && eval "$("$KOJI/bin/koji-detect")" && printf '%s' "$WRAP_COMMIT_GATE_TIMEOUT")
  assert_eq "450" "$t" "configured WRAP_COMMIT_GATE_TIMEOUT"
  # Invalid values fall back to 1800
  local bad
  for bad in 0 00 -5 abc 99999999999999999999; do
    printf 'wrap:\n  commit_gate_timeout: %s\n' "$bad" > "$M/.koji.yaml"
    t=$(cd "$M" && eval "$("$KOJI/bin/koji-detect")" && printf '%s' "$WRAP_COMMIT_GATE_TIMEOUT")
    assert_eq "1800" "$t" "invalid ($bad) falls back to 1800"
  done
  assert_file_contains 'WRAP_COMMIT_GATE_TIMEOUT' "$KOJI/wrap/SKILL.md" "wrap uses configured timeout"
  assert_file_contains 'koji-run-keep prune || true' "$KOJI/wrap/SKILL.md" "wrap runs list-only prune"
  assert_file_not_contains 'koji-run-keep prune --apply' "$KOJI/wrap/SKILL.md" "wrap never auto-deletes kept runs"
}

test_a_gate_that_times_out_names_the_worktrees_inside_the_project() {
  _setup
  ( cd "$M" && G worktree add -q "$M/.wt/gone" -b gone && rm -rf .wt/gone && G worktree add -q "$M/.wt/in side" -b inside && G worktree add -q "$M/.wt/two" -b two )   # $W is next to the project, not in it
  _cut 'TREE_BEFORE=$(' 1 "$TMP/gate.sh"
  printf 'wrap:\n  commit_gate: sleep 20\n  commit_gate_timeout: 1\n' > "$M/.koji.yaml"
  out=$(_run "$M" "$TMP/gate.sh")
  assert_contains "Commit gate TIMED OUT after 1s" "$out"
  assert_contains "inside the project, so the gate may scan it too: $M/.wt/in side" "$out"
  assert_eq 1 "$(printf '%s\n' "$out" | grep -c "Exclude it in the gate's own ignore list, or move it out of the project")" "what to do about it, once"
  assert_not_contains ".wt/gone" "$out" "its folder is gone"; assert_not_contains "scan it too: $W" "$out"; assert_not_contains "scan it too: $M"$'\n' "$out"
  printf 'wrap:\n  commit_gate: exit 1\n' > "$M/.koji.yaml"
  assert_not_contains "scan it too" "$(_run "$M" "$TMP/gate.sh")" "only for a timeout"
  ( cd "$M" && G worktree remove --force "$M/.wt/in side" && G worktree remove --force "$M/.wt/two" ); printf 'wrap:\n  commit_gate: sleep 20\n  commit_gate_timeout: 1\n' > "$M/.koji.yaml"
  out=$(_run "$M" "$TMP/gate.sh"); assert_contains "TIMED OUT" "$out"; assert_not_contains "Exclude it" "$out" "no worktree in the project"
}

test_a_deadline_is_decided_before_a_log_line_can_make_the_gate_unavailable() {
  # A gate that timed out can have printed ENOENT too. "Unavailable" would commit an unverified tree.
  local s="$KOJI/wrap/SKILL.md" deadline skip
  deadline=$(grep -n -- '- `GATE_EXIT=124`' "$s" | cut -d: -f1); skip=$(grep -n 'gate unavailable — skipped' "$s" | cut -d: -f1)
  [ -n "$deadline" ] && [ -n "$skip" ] && [ "$deadline" -lt "$skip" ]; assert_exit 0 $? "line $deadline before line $skip"
  assert_contains "whatever the log shows" "$(sed -n "${deadline}p" "$s")"
}

test_failed_wrap_preserves_the_watch_until_session_cleanup() {
  _setup
  _cut 'koji-scratch clean' 1 "$TMP/sweep.sh"
  _cut 'rm "$SESSION_DIR/start" "$SESSION_DIR/start-session"' 1 "$TMP/retire.sh"
  mkdir -p "$S"; git -C "$M" rev-parse HEAD > "$S/start"
  echo '/out/' > "$M/.gitignore"
  ( cd "$M" && "$KOJI/bin/koji-scratch" watch )
  _run "$M" "$TMP/sweep.sh" >/dev/null  # a failed commit executes 7 but skips 8
  mkdir "$M/out"
  assert_contains "$M/out" "$(_run "$M" "$TMP/sweep.sh")" "the retry reports outputs made during repair"
  _run "$M" "$TMP/retire.sh" >/dev/null
  assert_not_contains "$M/out" "$(_run "$M" "$TMP/sweep.sh")" "success retires the baseline"
}
