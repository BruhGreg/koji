#!/usr/bin/env bash
# tests/cases/kick-off-steps.sh — /kick-off's context tally, cut from SKILL.md
# and run as an agent runs it: each source appends "<label> <bytes>", and 2d
# prints one total that does not depend on Step 2c.

export HOME="$TMP/home" KOJI_STATE_DIR="$TMP/state"
mkdir -p "$HOME"

_cut() {   # _cut <anchor inside the block> <out>
  python3 -I - "$KOJI/kick-off/SKILL.md" "$1" "$2" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
pos = s.index(sys.argv[2])
j = s.rindex("```bash\n", 0, pos) + len("```bash\n"); k = s.index("\n```", pos)
open(sys.argv[3], "w").write(s[j:k].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
}
_repo() {
  rm -rf "$TMP/r" "$TMP/state"; mkdir -p "$TMP/r/docs"
  ( cd "$TMP/r" && git init -q && echo a > a && git add a && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm one )
  SZ=$(cd "$TMP/r" && eval "$("$KOJI/bin/koji-detect")" && mkdir -p "$SESSION_DIR" && printf %s "$SESSION_DIR/context-sizes")
}
_run() { ( export KOJI; cd "$TMP/r" && bash "$1" 2>&1 ); }

test_the_step_2_block_records_handoff_and_todo_sizes() {
  _repo; _cut "printf 'handoff %s" "$TMP/rec.sh"
  ( cd "$TMP/r" && eval "$("$KOJI/bin/koji-detect")" && mkdir -p "$DOCS_PATH" && printf 12345678 > "$DOCS_PATH/AI_HANDOFF.md" )
  _run "$TMP/rec.sh" >/dev/null
  assert_file_contains "handoff 8" "$SZ" "handoff bytes recorded"
}

test_the_step_2_block_records_the_last_session_entry_size() {
  _repo; _cut "printf 'handoff %s" "$TMP/rec.sh"
  ( cd "$TMP/r" && eval "$("$KOJI/bin/koji-detect")" && mkdir -p "$DOCS_PATH" && printf '## Session: old\nxxxxxxxxxx\n## Session: new\nabc\n' > "$DOCS_PATH/agent-session.md" )
  _run "$TMP/rec.sh" >/dev/null
  assert_file_contains "session-entry 20" "$SZ" "only the last entry's bytes"
}

test_blocks_that_use_detected_variables_source_koji_detect_first() {
  local a
  for a in 'mkdir -p "$SESSION_DIR"' 'OLD_BLOCK_DETECTED=false' 'NEW_BLOCK_FILE=$(mktemp)' 'claude_md_migration_declined_$SESSION_HASH" true' \
    'RC_BLOCK_DETECTED=false' 'claude_md_research_capture_declined_$SESSION_HASH" true' 'CBF_EXISTS=true' 'codebase_conventions_declined_$SESSION_HASH" true' \
    'bypass_migration_declined_$SESSION_HASH" true' 'STACK_FILE:'; do
    _cut "$a" "$TMP/blk.sh"
    case "$(sed -n 1p "$TMP/blk.sh" | sed 's/^ *//')" in
      "source ~/"*koji-source*koji-detect*|'source "$KOJI"/bin/koji-source koji-detect') _ok ;;
      *) _fail "block holding [$a] does not start with the koji-detect source: $(sed -n 1p "$TMP/blk.sh")" ;;
    esac
  done
}

test_2c_counts_sections_and_previously_loaded_plans_in_fresh_shells() {
  local shell block="$TMP/sizes.sh" out
  _repo; _cut 'TOTAL_CHARS=$(' "$TMP/load.sh"
  mkdir -p "$TMP/r/docs/research"
  printf '## Load on Kick-Off\n- [Topic](docs/long doc.md#topic)\n' > "$TMP/r/docs/agent-session.md"
  printf '# Intro\n## Topic\n123456\n## More\nignore\n' > "$TMP/r/docs/long doc.md"
  printf '12345678' > "$TMP/r/docs/research/note.md"
  sed -e 's|^loaded_paths=()|loaded_paths=("docs/long doc.md")|' \
      -e 's|^working_doc_paths=()|working_doc_paths=("docs/research/note.md")|' "$TMP/load.sh" > "$block"
  for shell in bash zsh; do
    command -v "$shell" >/dev/null 2>&1 || continue
    printf 'plan:docs/plans/auto.md 12\n' > "$SZ"
    out=$(cd "$TMP/r" && "$shell" "$block" 2>&1)
    assert_contains 'Counted: ~4 tokens | working docs: ~5 tokens' "$out" "$shell totals"
    assert_file_contains 'load-on-kick-off 16' "$SZ" "$shell section bytes"
    assert_file_contains 'plan:docs/research/note.md 8' "$SZ" "$shell working bytes"
    # One plan recorded three times, in three spellings: its last size counts, once.
    printf 'plan:docs/plans/my auto.md 4000\nplan:docs/plans/./my auto.md 400\nplan:%s/docs/plans/my auto.md 40\n' "$TMP/r" > "$SZ"
    out=$(cd "$TMP/r" && "$shell" "$block" 2>&1)
    assert_contains 'working docs: ~12 tokens' "$out" "$shell: one size per plan"
    : > "$SZ"
    out=$(cd "$TMP/r" && "$shell" "$TMP/load.sh" 2>&1)
    assert_contains 'Counted: ~0 tokens | working docs: ~0 tokens' "$out" "$shell empty"
  done
}

test_2d_prints_one_total_with_the_three_largest() {
  _repo; _cut "Context loaded: ~%d tokens" "$TMP/tot.sh"
  printf 'handoff 4000\nlessons 8000\nplan:a.md 2000\ntodo 400\nplan:a.md 6000\n' > "$SZ"
  out=$(_run "$TMP/tot.sh")
  # plan:a.md counted once (last line wins): 4000+8000+6000+400 = 18400 bytes = 4600 tokens (18.0 KB)
  assert_eq "Context loaded: ~4600 tokens (18.0 KB; largest: lessons ~2000, plan:a.md ~1500, handoff ~1000)" "$out"
}

test_2d_normalizes_dot_paths_and_project_root() {
  # P6 #3: docs/plans/./x.md and docs/plans/x.md deduplicate to one plan entry.
  _repo; _cut "Context loaded: ~%d tokens" "$TMP/tot.sh"
  printf 'plan:docs/plans/x.md 4000\nplan:docs/plans/./x.md 4000\nplan:%s/docs/plans/x.md 4000\n' "$TMP/r" > "$SZ"
  out=$(_run "$TMP/tot.sh")
  assert_eq "Context loaded: ~1000 tokens (3.9 KB; largest: plan:docs/plans/x.md ~1000)" "$out"
}

test_2d_is_silent_with_no_tally() {
  _repo; _cut "Context loaded: ~%d tokens" "$TMP/tot.sh"; rm -f "$SZ"
  out=$(_run "$TMP/tot.sh"); assert_eq "" "$out"
}

test_the_preamble_starts_a_fresh_tally() {
  assert_file_contains ': > "$SESSION_DIR/context-sizes"' "$KOJI/kick-off/SKILL.md"
}

test_the_migration_detect_blocks_print_their_decision() {
  local out
  _repo
  _cut 'OLD_BLOCK_DETECTED=false' "$TMP/d1.sh"; _cut 'RC_BLOCK_DETECTED=false' "$TMP/d2.sh"
  out=$(_run "$TMP/d1.sh"); assert_contains "MIGRATE_NEEDED=false DECLINED=false" "$out" "no CLAUDE.md: no migration"
  printf '# p\n\n## Session Management (koji)\n\nOn session start: read x\n' > "$TMP/r/CLAUDE.md"
  out=$(_run "$TMP/d1.sh"); assert_contains "MIGRATE_NEEDED=true DECLINED=false" "$out" "the old block is reported"
  out=$(_run "$TMP/d2.sh"); assert_contains "MIGRATE_NEEDED=true DECLINED=false" "$out" "a block without the pointer is reported"
  ( cd "$TMP/r" && eval "$("$KOJI/bin/koji-detect")" && "$KOJI/bin/koji-config" set "claude_md_migration_declined_$SESSION_HASH" true )
  out=$(_run "$TMP/d1.sh"); assert_contains "MIGRATE_NEEDED=true DECLINED=true" "$out" "a decline is reported"
  printf '# p\n\n## Session Management (koji)\n\nsee research-capture-eval\n' > "$TMP/r/CLAUDE.md"
  out=$(_run "$TMP/d2.sh"); assert_contains "MIGRATE_NEEDED=false DECLINED=false" "$out" "the pointer is present"
}
