#!/usr/bin/env bash
# tests/cases/duet-impl-steps.sh — /duet-impl's Step 3a count block, cut from
# SKILL.md and run as an agent runs it: a missing or malformed audit is never clean.

_cut() {   # the count block (the one that reads promise-audit.ran) → $TMP/count.sh
  python3 -I - "$KOJI/duet-impl/SKILL.md" "$TMP/count.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index('if [ -f "$RUN_DIR/promise-audit.ran" ]'); j = s.rindex("```bash\n", 0, i) + len("```bash\n"); k = s.index("\n```", i)
open(sys.argv[2], "w").write(s[j:k].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
}
_count() {   # _count <audit json or "-" for none> <ran: 1|0> → OUT
  rm -rf "$TMP/run"; mkdir -p "$TMP/run"; _cut
  [ "$1" = - ] || printf '%s' "$1" > "$TMP/run/promise-audit.json"
  [ "$2" = 0 ] || : > "$TMP/run/promise-audit.ran"
  OUT=$( export KOJI RUN_DIR="$TMP/run"; bash "$TMP/count.sh" 2>&1 )
}

test_a_real_empty_list_is_zero_gaps() {
  _count '[]' 1
  assert_eq "Promise audit: 0 promises checked, 0 gaps found" "$OUT"
}

test_entries_are_counted_and_gaps_found() {
  _count '[{"promise":"a","plan_location":"s1","evidence":"GAP","confidence":"high"},{"promise":"b","plan_location":"s2","evidence":"f:1","confidence":"low"}]' 1
  assert_eq "Promise audit: 2 promises checked, 1 gaps found" "$OUT"
}

test_malformed_entries_are_incomplete() {
  _count '[{"promise":"a"}]' 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT"
  _count '[{"promise":"a","plan_location":"s1","evidence":null,"confidence":"high"}]' 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT" "null evidence"
  _count '[{"promise":"a","plan_location":"s1","evidence":"f:1","confidence":"certain"}]' 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT" "confidence outside the set"
  _count '[{"promise":"a","plan_location":"s1","evidence":" ","confidence":"low"}]' 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT" "blank evidence"
  _count 'not json' 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT"
  _count '{"promise":"a"}' 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT" "not a list"
}

test_a_missing_file_is_incomplete_only_when_the_audit_ran() {
  _count - 1
  assert_eq "Promise audit: INCOMPLETE — not counted as clean" "$OUT"
  _count - 0
  assert_eq "" "$OUT" "an audit that was skipped prints nothing"
}

# --- 0.16: the run dir is snapped, Step 6 lists then finishes both run dirs ---

_each_sh() { local sh; for sh in bash zsh; do command -v "$sh" >/dev/null 2>&1 && "$@" "$sh"; done; }
_cutn() {   # _cutn <heading text> <nth bash block after it, from 1> <out>
  python3 -I - "$KOJI/duet-impl/SKILL.md" "$1" "$2" "$3" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index(sys.argv[2])
for _ in range(int(sys.argv[3])):
    j = s.index("```bash", i) + len("```bash\n"); k = s.index("\n```", j); i = k + 4
open(sys.argv[4], "w").write(s[j:k].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
}
_e() { env KOJI="$KOJI" KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/t" "$@"; }
_mkrun() {   # _mkrun <name> → a snapped run dir $TMP/t/<name>
  mkdir -p "$TMP/t/$1"; _e "$KOJI/bin/koji-scratch" snap "$TMP/t/$1" > /dev/null
}

_setup_snaps() {
  python3 -I - "$KOJI/duet-impl/SKILL.md" "$TMP/setup.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index('RUN_DIR=$(mktemp -d "${T%/}/duet-impl-XXXXXX")'); i = s.rindex("\n", 0, i) + 1
j = s.index("\n", s.index("koji-scratch snap", i)) + 1
open(sys.argv[2], "w").write(s[i:j].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + 'echo "$RUN_DIR"\n')
PY
  mkdir -p "$TMP/t"; rm -rf "$TMP/t"/duet-impl-*
  local out; out=$(_e "$1" "$TMP/setup.sh" 2>&1); local R; R=$(ls -d "$TMP/t"/duet-impl-* | head -n1)
  [ -s "$R/snapshot" ] && [ -d "$R/work" ]; assert_exit 0 $? "$1: a snapshot and work/: $out"
  assert_contains "koji-scratch: your own files go in" "$out" "$1: snap's line is shown"
}
test_step_1_snaps_the_run_dir() { _each_sh _setup_snaps; }

test_run_setup_stops_when_temporary_parent_disappears() {
  local skill
  for skill in duet-impl duet-plan duet-review plan-triangulate-review triangulate; do
    sed -n '/RUN_DIR=$(mktemp -d /,/koji-scratch snap /p' "$KOJI/$skill/SKILL.md" > "$TMP/allocate"
    echo 'exit 0' >> "$TMP/allocate"
    TMPDIR="$TMP/no-such-folder" KOJI_SKILLS="$TMP/unused" bash "$TMP/allocate" 2>/dev/null
    assert_exit 1 $? "$skill stops before writing into an absent run directory"
  done
}

test_build_folders_are_marked_not_added() {
  local s; s=$(cat "$KOJI/duet-impl/SKILL.md")
  assert_contains 'koji-scratch mark "$RUN_DIR" <dir>' "$s"
  assert_not_contains "koji-scratch add" "$s" "no registration with add any more"
  assert_not_contains "koji-scratch clean --run" "$s"
}

_end_finishes() {
  _cutn "Last, clear the run's leftovers" 1 "$TMP/e1.sh"; _cutn "Last, clear the run's leftovers" 2 "$TMP/e2.sh"
  assert_contains 'finish --list "$RUN_DIR"' "$(cat "$TMP/e1.sh")"
  local VJ out
  # a finished run: kept-dir copied, both dirs removed
  _mkrun a1; _mkrun a2; : > "$TMP/t/a1/kept-dir"; mkdir -p "$TMP/t/a2"; VJ="$TMP/t/a2/verdict.json"
  sed -i.bak "s|^VJ=.*|VJ=\"$VJ\"|" "$TMP/e1.sh" "$TMP/e2.sh"
  out=$(_e RUN_DIR="$TMP/t/a1" "$1" "$TMP/e1.sh" 2>&1)
  assert_contains "run a1" "$out" "--list names the runs"
  [ -f "$TMP/t/a1/koji-done" ] && [ -f "$TMP/t/a2/koji-done" ]; assert_exit 0 $? "$1: both marked done: $out"
  [ -d "$TMP/t/a1" ] && [ -d "$TMP/t/a2" ]; assert_exit 0 $? "$1: --list removes nothing"
  out=$(_e RUN_DIR="$TMP/t/a1" "$1" "$TMP/e2.sh" 2>&1)
  [ ! -e "$TMP/t/a1" ] && [ ! -e "$TMP/t/a2" ]; assert_exit 0 $? "$1: finish removed both dirs: $out"
  assert_contains "koji cleanup:" "$out"
  # no kept-dir: the records were not copied, so nothing is removed
  _mkrun b1; _mkrun b2; mkdir -p "$TMP/t/b2"; sed -i.bak "s|^VJ=.*|VJ=\"$TMP/t/b2/verdict.json\"|" "$TMP/e1.sh" "$TMP/e2.sh"
  _e RUN_DIR="$TMP/t/b1" "$1" "$TMP/e1.sh" > /dev/null 2>&1; _e RUN_DIR="$TMP/t/b1" "$1" "$TMP/e2.sh" > /dev/null 2>&1
  [ -d "$TMP/t/b1" ] && [ -d "$TMP/t/b2" ]; assert_exit 0 $? "$1: no kept-dir: both stay"
  # a keep file survives finish
  _mkrun c1; : > "$TMP/t/c1/kept-dir"; : > "$TMP/t/c1/keep"; sed -i.bak 's|^VJ=.*|VJ=""|' "$TMP/e1.sh" "$TMP/e2.sh"
  _e RUN_DIR="$TMP/t/c1" "$1" "$TMP/e1.sh" > /dev/null 2>&1; _e RUN_DIR="$TMP/t/c1" "$1" "$TMP/e2.sh" > /dev/null 2>&1
  [ -d "$TMP/t/c1" ]; assert_exit 0 $? "$1: a kept run survives finish"
}
test_step_6_lists_then_finishes_both_run_dirs() { _each_sh _end_finishes; }
