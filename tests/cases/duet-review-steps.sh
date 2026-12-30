#!/usr/bin/env bash
# tests/cases/duet-review-steps.sh — /duet-review's Step 3 and 4c blocks, cut
# from SKILL.md and run as an agent runs them.
#
# The contract: Claude's raw angle files never reach the synthesizer (Step 2e
# consolidates them first), and 4c never writes the final verdict while a
# cross leg is still out.

SKILL="$KOJI/duet-review/SKILL.md"

_cut() {   # _cut <step of the skill> <n> <out> — a script that runs that step of koji-review
  local step
  case "$1 $2" in
    "**First, plan the calls.**"*) step='plan "$RUN_DIR" "${SESSION_MAX:-0}"' ;;
    "### 2a"*|"### 4b"*) step='call "$RUN_DIR" "$LEG" "$N"' ;;
    "### 2d"*" 2") step='check "$RUN_DIR" "$(echo "${CALLS:-}" | sed "s/.*cross-calls$/cross/")"' ;;
    "## Step 3"*) step='synth "$RUN_DIR"' ;;
    "### 4a"*) step='cross "$RUN_DIR"' ;;
    "### 4c"*) step='final "$RUN_DIR"' ;;
    "## Step 5"*) step='apply-check "$RUN_DIR"' ;;
    "## Step 6"*) step='report "$RUN_DIR"' ;;
    *) _fail "no step for [$1] $2"; return ;;
  esac
  # start writes scope. These fixtures build their run folder by hand.
  printf '%s\n' '[ -f "$RUN_DIR/scope" ] || printf "root=%s\nbase=%s\nhead=%s\n" "$PWD" "${BASE:-}" "${HEAD_SHA:-}" > "$RUN_DIR/scope"' \
    "\"\$KOJI/bin/koji-review\" $step" > "$3"
}
_run() {   # _run <script> — the block's inputs, as an agent re-substitutes them
  RC=0
  ( export KOJI RUN_DIR="$TMP/run" BASE="" HEAD_SHA=""; cd "$TMP" && bash "$1" ) > "$TMP/out" 2>&1 || RC=$?
}
_f() {   # _f <severity> <line> <category>
  printf '{"fingerprint":"a.txt:%s:%s","severity":"%s","category":"%s","file":"a.txt","line":%s,"description":"%s at %s"}' \
    "$2" "$3" "$1" "$3" "$2" "$3" "$2"
}
_setup() {   # a run with three families: claude, agy, codex
  rm -rf "$TMP/run"; mkdir -p "$TMP/run"
  printf 'codex|max|xhigh|opus|both|claude+agy:high\n' > "$TMP/run/duet-setup"
  printf 'claude\nagy\ncodex\n' > "$TMP/run/legs"
  printf '900 2\n' > "$TMP/run/quota"   # Step 1 writes it: back-off seconds, the most waits
}

test_step_3_refuses_claudes_raw_angles() {
  _setup; _cut "## Step 3 — Synthesize" 1 "$TMP/s3.sh"
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/claude-angle-1.json"
  printf '[%s]' "$(_f medium 2 race)" > "$TMP/run/agy-angle-1.json"
  printf '[]' > "$TMP/run/codex.json"
  printf 'claude 1\nagy 1\ncodex single\n' > "$TMP/run/calls"
  _run "$TMP/s3.sh"
  assert_exit 1 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "run Step 2e, then Step 3" "$TMP/out"
  [ ! -e "$TMP/run/verdict.json" ] && _ok || _fail "no verdict from unconsolidated Claude angles"
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/claude.json"   # Step 2e ran
  _run "$TMP/s3.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "claude=$TMP/run/claude.json" "$TMP/run/slots"
  assert_file_contains "agy=$TMP/run/agy-angle-1.json" "$TMP/run/slots" "an outside family's angles still merge mechanically"
  assert_file_not_contains "claude-angle" "$TMP/run/slots"
}

test_4c_waits_for_every_cross_leg() {
  _setup; _cut "### 4c. Collect, then re-synthesize" 1 "$TMP/c4.sh"; echo 'claude single' > "$TMP/run/calls"
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/claude.json"
  printf '[%s]' "$(_f medium 2 race)" > "$TMP/run/agy.json"
  printf '[]' > "$TMP/run/codex.json"
  printf -- '--slot\nclaude=%s\n--slot\nagy=%s\n--slot\ncodex=%s\n' "$TMP/run/claude.json" "$TMP/run/agy.json" "$TMP/run/codex.json" > "$TMP/run/slots"
  _run "$TMP/c4.sh"
  assert_exit 1 "$RC" "no cross-calls list"
  assert_file_contains "run 4a first" "$TMP/out"
  printf 'agy cross\ncodex cross\n' > "$TMP/run/cross-calls"
  printf '[{"fingerprint":"a.txt:1:bug","verdict":"AGREE-MEDIUM","rationale":"yes"}]' > "$TMP/run/agy.cross.json"
  printf 'agy xhigh — ok (gemini-4-neon)\n' > "$TMP/run/agy.cross.provider"
  _run "$TMP/c4.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "WAIT: the codex cross leg is not done" "$TMP/out"
  [ ! -e "$TMP/run/verdict.json" ] && _ok || _fail "no final verdict while codex's cross leg is out"
  printf 'TIMEOUT\n' > "$TMP/run/codex.cross.failed"   # a failed leg is terminal: its targets stay solo
  _run "$TMP/c4.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "Post-cross-review verdict:" "$TMP/out"
  assert_eq "True" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["cross_review_done"])' "$TMP/run/verdict.json")"
}

test_4c_waits_out_a_cross_quota_back_off() {
  # A quota on a cross leg is not final while the step check still has a
  # back-off to give it: 4c waits. Once the waits are spent, its targets stay solo.
  _setup; _cut "### 4c. Collect, then re-synthesize" 1 "$TMP/c4.sh"; echo 'claude single' > "$TMP/run/calls"
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/claude.json"
  printf '[]' > "$TMP/run/codex.json"
  printf -- '--slot\nclaude=%s\n--slot\ncodex=%s\n' "$TMP/run/claude.json" "$TMP/run/codex.json" > "$TMP/run/slots"
  printf 'codex cross\n' > "$TMP/run/cross-calls"
  printf 'QUOTA\n' > "$TMP/run/codex.cross.failed"
  _run "$TMP/c4.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "WAIT: the codex cross leg is not done" "$TMP/out" "a back-off is still due"
  [ ! -e "$TMP/run/verdict.json" ] && _ok || _fail "no final verdict while a quota back-off is due"
  printf '2\n' > "$TMP/run/cross-calls.waits"   # the step check spent both waits
  _run "$TMP/c4.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "Post-cross-review verdict:" "$TMP/out"
}

test_the_step_check_takes_a_preset_calls_list() {
  # 4c says: run the step check with CALLS="$RUN_DIR/cross-calls". Set before
  # the block, that list must hold: the first-pass list would read DONE.
  _setup; _cut "### 2d. On each notification: collect that call" 2 "$TMP/sc.sh"
  printf 'claude single\n' > "$TMP/run/calls"; printf '[]' > "$TMP/run/claude.json"
  printf 'codex cross\n' > "$TMP/run/cross-calls"; printf 'QUOTA\n' > "$TMP/run/codex.cross.failed"
  RC=0; ( export KOJI RUN_DIR="$TMP/run" CALLS="$TMP/run/cross-calls"; cd "$TMP" && bash "$TMP/sc.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "BACKOFF 1/2" "$TMP/out" "the cross list, with its quota"
  _run "$TMP/sc.sh"
  assert_file_contains "DONE: claude/single" "$TMP/out" "unset, the first-pass list"
}

test_4a_writes_the_cross_list_only_when_every_prompt_is_written() {
  # An interrupted 4a must leave no list: 4c would take part of one as all.
  _setup; _cut "### 4a. Write the cross legs" 1 "$TMP/c4a.sh"
  printf 'diff --git a/a.txt b/a.txt\n+x\n' > "$TMP/run/diff.patch"
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/agy-cross-targets.json"
  printf '[%s]' "$(_f medium 2 race)" > "$TMP/run/codex-cross-targets.json"
  mkdir "$TMP/run/codex.cross.prompt.tmp"   # its prompt cannot be written
  _run "$TMP/c4a.sh"
  assert_exit 1 "$RC" "$(cat "$TMP/out")"
  [ ! -e "$TMP/run/cross-calls" ] && _ok || _fail "no cross-calls list after a failed prompt write"
  rmdir "$TMP/run/codex.cross.prompt.tmp"
  _run "$TMP/c4a.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "agy cross
codex cross" "$(cat "$TMP/run/cross-calls")"
  [ ! -e "$TMP/run/cross-calls.tmp" ] && _ok || _fail "the temporary list is renamed, not left behind"
  assert_file_contains "agy checks 1 finding(s): \"$KOJI/bin/koji-review\" call \"$TMP/run\" agy cross" "$TMP/out"
  # 4a again: the same question keeps its answer, another one does not.
  echo '[]' > "$TMP/run/agy.cross.json"; echo 0 > "$TMP/run/agy.cross.exit"; _run "$TMP/c4a.sh"; [ -e "$TMP/run/agy.cross.json" ]; assert_exit 0 $?
  printf '[%s]' "$(_f high 1 bug)" > "$TMP/run/agy-cross-targets.json"; _run "$TMP/c4a.sh"; [ ! -e "$TMP/run/agy.cross.json" ] && [ ! -e "$TMP/run/agy.cross.exit" ]; assert_exit 0 $?
}

test_4a_cross_prompt_carries_the_rules_after_known_issues_and_the_disagree_label() {
  _setup; _cut "### 4a. Write the cross legs" 1 "$TMP/c4a.sh"
  printf 'diff --git a/a.txt b/a.txt\n+x\n' > "$TMP/run/diff.patch"
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/agy-cross-targets.json"
  printf 'KNOWN ISSUES:\n- slow start\n\n' > "$TMP/run/known-issues.md"
  _run "$TMP/c4a.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  cp "$TMP/run/agy.cross.prompt" "$TMP/base.prompt"
  : > "$TMP/run/rules.md"; _run "$TMP/c4a.sh"
  if cmp -s "$TMP/base.prompt" "$TMP/run/agy.cross.prompt"; then _ok; else _fail "an empty rules.md changed the cross prompt"; fi
  printf "PROJECT RULES (the owner's standing rules):\n- never add a lockfile\n" > "$TMP/run/rules.md"
  _run "$TMP/c4a.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  local P="$TMP/run/agy.cross.prompt" k r d
  assert_file_contains "it asks for what a PROJECT RULE forbids" "$P"
  k=$(grep -n "slow start" "$P" | cut -d: -f1); r=$(grep -n "never add a lockfile" "$P" | cut -d: -f1); d=$(grep -n "^DIFF:" "$P" | cut -d: -f1)
  if [ -n "$k" ] && [ "$k" -lt "$r" ] && [ "$r" -lt "$d" ]; then _ok; else _fail "order: known $k rules $r diff $d"; fi
}

# Step 1's rules lines: cut the block, hand it a stub koji-memory that records the revision it gets.
_step1() {   # _step1 [VAR=value ...] — a repo with two commits on main plus a branch commit
  local P="$TMP/proj"; rm -rf "$P" "$TMP/run" "$TMP/rev"; mkdir -p "$P"
  ( cd "$P" && git init -q -b main && printf 'a\n' > a.txt && git add . \
    && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm one \
    && git checkout -q -b feat && printf 'b\n' >> a.txt \
    && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qam two && printf 'c\n' >> a.txt && git add a.txt )
  printf '#!/bin/sh\nprintf "%%s" "$2" > "%s/rev"\nprintf "PROJECT RULES:\\n- a stub rule\\n"\n' "$TMP" > "$TMP/stub-memory"; chmod +x "$TMP/stub-memory"
  _koji_tree "$TMP/k1" koji-memory; ln -s "$TMP/stub-memory" "$TMP/k1/bin/koji-memory"
  printf '%s\n' 'if [ -n "${T_PARENT:-}" ]; then set -- --parent "$T_PARENT"; else set -- "${T_TUPLE:-codex|high|high|inherit|one|auto}"; fi' '"$TMPDIR/k1/bin/koji-review" start "$@"' > "$TMP/s1.sh"
  [ -z "${T_PARENT:-}" ] || { printf 'root=%s\nbase=main\nplan=\n' "$P" > "$T_PARENT/scope"; ( cd "$P" && "$KOJI/bin/koji-tree-snapshot" capture "$T_PARENT/final.tree" ) > /dev/null; }   # as bind does
  RC=0
  ( export KOJI TMPDIR="$TMP" KOJI_STATE_DIR="$TMP/state"; [ "$#" = 0 ] || export "$@"; cd "$P" && bash "$TMP/s1.sh" ) > "$TMP/out" 2>&1 || RC=$?
  RUN_DIR=$(sed -n 's/^.*Diff: .* → \(.*\)\/diff.patch$/\1/p' "$TMP/out")
}

_parent() {   # the run folder of a /duet-impl run, as koji-gate start leaves it → T_PARENT
  T_PARENT="$TMP/parent"; rm -rf "$T_PARENT"; mkdir -p "$T_PARENT" "$TMP/proj"
  echo '600 3' > "$T_PARENT/quota"; echo 'codex|high|high|inherit|one|none' > "$T_PARENT/duet-setup"
  printf 'PROJECT RULES:\n- from the parent\n' > "$T_PARENT/rules.md"
}

test_step_1_saves_the_setup_unless_it_is_for_this_run_only() {
  local saved='codex|max|max|opus|both|none'
  _cfg() { env KOJI_STATE_DIR="$TMP/state" "$KOJI/bin/koji-config" "$@"; }
  _cfg set duet_setup "$saved" >/dev/null
  T_TUPLE='codex|high|high|inherit|claude|none' _step1 STAGED=1   # the lead is Claude
  assert_exit 1 "$RC"; assert_file_contains "cannot be an outside voice of this run" "$TMP/out"
  assert_eq "$saved" "$(_cfg get duet_setup)" "a setup that cannot run replaces nothing"
  _step1 STAGED=1 SETUP_RUN_ONLY=1
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "$saved" "$(_cfg get duet_setup)" "this run only: the saved pick stays"
  assert_file_contains '"source": "run-only"' "$RUN_DIR/run-record.json"
  _parent; T_PARENT="$T_PARENT" _step1
  assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_eq "$saved" "$(_cfg get duet_setup)" "embedded: never saved"
  _step1 STAGED=1
  assert_eq 'codex|high|high|inherit|one|auto' "$(_cfg get duet_setup)" "an ordinary run saves it"
}

test_step_1_snaps_the_run_dir() {
  _step1 STAGED=1
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  [ -s "$RUN_DIR/snapshot" ] && [ -d "$RUN_DIR/work" ]; assert_exit 0 $? "a snapshot and work/"
  assert_file_contains "koji-scratch: your own files go in" "$TMP/out" "snap's line is shown"
  awk '/koji-scratch: your own files go in/{ready=1} /^Scope:/{exit !ready}' "$TMP/out"
  assert_exit 0 $? "protect the run before building its patch"
}

test_step_1_empty_review_releases_its_new_registration() {
  _step1 BASE=HEAD
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains 'No diff to review' "$TMP/out"
  assert_file_contains 'koji-scratch: your own files go in' "$TMP/out"
  [ -n "$RUN_DIR" ] && [ ! -e "$RUN_DIR" ] && _ok || _fail "empty review folder left behind"
}

test_step_2_refuses_a_head_change_after_step_1() {
  _step1 STAGED=1
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  _cut "**First, plan the calls.**" 1 "$TMP/stale.sh"
  git -C "$TMP/proj" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm moved
  RC=0
  ( export KOJI RUN_DIR KOJI_STATE_DIR="$TMP/state"; cd "$TMP/proj" && bash "$TMP/stale.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 1 "$RC" "$(cat "$TMP/out")"
  assert_file_contains 'checkpoint inputs changed since diff capture' "$TMP/out"
}

# A standalone review writes koji-done and nothing else about cleanup; /wrap's clean removes it later.
test_step_6_standalone_only_marks_the_run_done() {
  _cut "## Step 6 — Output" 1 "$TMP/s6.sh"
  assert_not_contains "koji-scratch finish" "$(sed -n '/^step_report()/,/^}/p' "$KOJI/bin/koji-review")" "no finish in a standalone review"
  local sh
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    rm -rf "$TMP/run"; mkdir -p "$TMP/run"; : > "$TMP/run/shapes"; echo claude > "$TMP/run/legs"
    echo '{"verdict":"PASS","cross_review_required":false,"cross_review_done":false,"reviewers":["claude"]}' > "$TMP/run/verdict.json"
    ( export KOJI RUN_DIR="$TMP/run"; cd "$TMP" && "$sh" "$TMP/s6.sh" ) > "$TMP/out" 2>&1
    [ -f "$TMP/run/koji-done" ]; assert_exit 0 $? "$sh: koji-done is written"
    : > "$TMP/run/embedded"; rm -f "$TMP/run/koji-done"
    ( export KOJI RUN_DIR="$TMP/run"; cd "$TMP" && "$sh" "$TMP/s6.sh" ) > "$TMP/out" 2>&1
    [ ! -e "$TMP/run/koji-done" ]; assert_exit 0 $? "$sh: an embedded review leaves it to /duet-impl"
  done
}

test_step_1_builds_rules_from_the_scope_revision() {
  _step1 STAGED=1
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "$(git -C "$TMP/proj" rev-parse HEAD)" "$(git -C "$TMP/proj" rev-parse "$(cat "$TMP/rev")")" "staged: HEAD"
  assert_file_contains "a stub rule" "$RUN_DIR/rules.md"
  _step1 BASE=main
  assert_eq "$(git -C "$TMP/proj" rev-parse main)" "$(cat "$TMP/rev")" "base..HEAD: the merge base"
  _step1 WORKTREE=1 SINCE=main
  assert_eq "main" "$(cat "$TMP/rev")" "worktree: SINCE"
}

test_a_final_review_takes_everything_from_its_parent() {
  mkdir -p "$TMP/voice"; printf '#!/bin/sh\nexit 0\n' > "$TMP/voice/agy"; chmod +x "$TMP/voice/agy"; local PATH="$TMP/voice:$PATH"   # a machine without agy
  local p f; _parent; p="$T_PARENT"
  echo 'codex|high|high|inherit|agy|none' > "$p/duet-setup.final"; echo '- a.txt: accepted' > "$p/known-issues.md"; echo gemini > "$p/exclude-families"
  T_PARENT="$p" _step1 BASE=HEAD STAGED=1 NO_AUTO_APPLY= QUOTA_BACKOFF=9 RUN_FANOUT=+claude
  assert_exit 1 "$RC" "the final setup names a family that wrote the code: $(cat "$TMP/out")"; [ ! -e "$p/review-dir" ]; assert_exit 0 $? "a review that did not start is not named"
  echo claude > "$p/exclude-families"
  T_PARENT="$p" _step1 BASE=HEAD STAGED=1 NO_AUTO_APPLY= QUOTA_BACKOFF=9 RUN_FANOUT=+claude
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  for f in rules.md known-issues.md exclude-families; do assert_eq "$(cat "$p/$f")" "$(cat "$RUN_DIR/$f")" "$f: copied verbatim"; done
  [ ! -e "$TMP/rev" ] && _ok || _fail "koji-memory is not called for an embedded review"
  assert_eq "600 3" "$(cat "$RUN_DIR/quota")"; assert_eq 'codex|high|high|inherit|agy|none' "$(cat "$RUN_DIR/duet-setup")" "the final setup, without depth words"
  assert_file_contains "base=main" "$RUN_DIR/scope"; assert_file_contains "+c" "$RUN_DIR/diff.patch" "the working tree"; [ -e "$RUN_DIR/no-auto-apply" ]; assert_exit 0 $?
  assert_eq "$p" "$(cat "$RUN_DIR/embedded")"; assert_eq "$RUN_DIR" "$(cat "$p/review-dir")"
  f="$RUN_DIR"; rm "$p/rules.md" "$p/known-issues.md"; T_PARENT="$p" _step1
  assert_exit 0 "$RC" "$(cat "$TMP/out")"; [ -f "$RUN_DIR/rules.md" ] && [ ! -s "$RUN_DIR/rules.md" ] && _ok || _fail "an unreadable parent file leaves an empty rules.md"
  assert_eq "$RUN_DIR" "$(cat "$p/review-dir")" "the last one"; assert_eq "$f $RUN_DIR" "$(paste -sd' ' "$p/review-dirs")" "every one"
}

test_a_final_review_starts_only_on_a_run_that_is_at_it() {
  local p f; _parent; p="$T_PARENT"
  for f in kept-dir koji-done final-result; do
    : > "$p/$f"; T_PARENT="$p" _step1; assert_exit 1 "$RC" "$f"; assert_file_contains "not at its final review" "$TMP/out"; rm "$p/$f"
  done
  echo '{"finished_at":"2026-01-01T00:00:00Z"}' > "$p/run-record.json"; T_PARENT="$p" _step1; assert_exit 1 "$RC" "ended, and nothing was kept"; assert_file_contains "not at its final review" "$TMP/out"; rm "$p/run-record.json"
  # The tree moved after bind, or bind never ran: a review of it could not count.
  for f in 'echo moved >> a.txt' 'rm "$p/final.tree"'; do
    T_PARENT="$p" _step1; ( cd "$TMP/proj" && eval "$f" ); RC=0
    ( export KOJI TMPDIR="$TMP" KOJI_STATE_DIR="$TMP/state" T_PARENT="$p"; cd "$TMP/proj" && bash "$TMP/s1.sh" ) > "$TMP/out" 2>&1 || RC=$?
    assert_exit 1 "$RC" "$f"; assert_file_contains "bind \"$p\"" "$TMP/out"
  done
  rm "$p/review-dir" "$p/review-dirs"
  # What bind has checked may be lost since: the review never falls back to other reviewers.
  printf '{"run_id":"x","setup":{"tuple":"%s","final_tuple":"codex|high|high|inherit|agy|none"},"excluded_families":["claude"]}' "$(cat "$p/duet-setup")" > "$p/run-record.json"
  T_PARENT="$p" _step1; assert_exit 1 "$RC"; assert_file_contains "final review setup changed" "$TMP/out"
  echo 'codex|high|high|inherit|agy|none' > "$p/duet-setup.final"; T_PARENT="$p" _step1; assert_exit 1 "$RC"; assert_file_contains "must name the authors of earlier parts: claude" "$TMP/out"
  echo '# claude' > "$p/exclude-families"; T_PARENT="$p" _step1; assert_exit 1 "$RC" "a comment excludes nobody"; assert_file_contains "must name the authors" "$TMP/out"
  [ ! -e "$p/review-dir" ]; assert_exit 0 $? "none of them is the run's review"
}

test_a_final_review_stops_for_another_lead_or_checkout() {
  local p; _parent; p="$T_PARENT"
  echo '{"lead": {"cli": "codex", "family": "gpt"}}' > "$p/run-record.json"
  T_PARENT="$p" _step1; assert_exit 1 "$RC"; assert_file_contains "the run started with the lead codex (gpt)" "$TMP/out"; assert_file_not_contains Traceback "$TMP/out"; [ ! -e "$p/review-dir" ]; assert_exit 0 $?
  RC=0; ( mkdir -p "$TMP/other"; cd "$TMP/proj" && "$KOJI/bin/koji-run-record" start "$TMP/other" --skill duet-review --parent "$p" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 2 "$RC" "koji-run-record says 2 for every error"; assert_file_contains "the run started with the lead codex (gpt)" "$TMP/out"; assert_file_not_contains Traceback "$TMP/out"
  rm "$p/run-record.json"; T_PARENT="$p" _step1; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  printf 'root=%s\nbase=main\n' "$TMP" > "$p/scope"; RC=0
  ( export TMPDIR="$TMP" KOJI_STATE_DIR="$TMP/state"; cd "$TMP/proj" && "$KOJI/bin/koji-review" start --parent "$p" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 1 "$RC"; assert_file_contains "another checkout" "$TMP/out"
  RC=0; ( cd "$TMP/proj" && "$KOJI/bin/koji-review" start --parent "$TMP" ) > "$TMP/out" 2>&1 || RC=$?; assert_exit 1 "$RC"; assert_file_contains "no run folder" "$TMP/out"
}

test_step_1_survives_a_failing_rules_helper() {
  _step1 STAGED=1
  printf '#!/bin/sh\nexit 1\n' > "$TMP/stub-memory"
  # a failing helper: rerun the cut block with the stub swapped
  RC=0; ( export KOJI TMPDIR="$TMP" STAGED=1; cd "$TMP/proj" && bash "$TMP/s1.sh" ) > "$TMP/out" 2>&1 || RC=$?
  RUN_DIR=$(sed -n 's/^.*Diff: .* → \(.*\)\/diff.patch$/\1/p' "$TMP/out")
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  [ -f "$RUN_DIR/rules.md" ] && [ ! -s "$RUN_DIR/rules.md" ] && _ok || _fail "a failing koji-memory leaves an empty rules.md"
}

# 0.16: under a Codex lead the lead's legs are `codex`, not `claude`.
_runl() {   # _runl <shell> <script> [VAR=value ...] — as _run, in that shell, with the Codex marker set
  local sh="$1" script="$2"; shift 2; RC=0
  ( export KOJI RUN_DIR="$TMP/run" BASE="" HEAD_SHA="" CODEX_THREAD_ID=t1; [ "$#" = 0 ] || export "$@"
    cd "$TMP/proj" && "$sh" "$script" ) > "$TMP/out" 2>&1 || RC=$?
}
_proj() { rm -rf "$TMP/proj"; mkdir -p "$TMP/proj"; ( cd "$TMP/proj" && git init -q && printf 'a\n' > a.txt ); }

_cut_plan() {
  _cut "**First, plan the calls.**" 1 "$TMP/plan-body.sh"
  # These fixtures supply a patch by hand. Bind it in the same checkout
  # and with the same lead that runs the call-planning block.
  cat > "$TMP/plan.sh" <<'SH'
"$KOJI/bin/koji-run-record" start "$RUN_DIR" --skill duet-review --setup "$RUN_DIR/duet-setup" >/dev/null || exit 1
SH
  cat "$TMP/plan-body.sh" >> "$TMP/plan.sh"
}

test_pair_plan_lists_per_angle_settings_and_a_single_lead() {
  local sh
  _proj; _cut_plan
  mkdir -p "$TMP/voices"
  for sh in agy claude codex; do
    printf '#!/bin/sh\nexit 1\n' > "$TMP/voices/$sh"; chmod +x "$TMP/voices/$sh"
  done
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    _setup
    printf 'diff --git a/a.txt b/a.txt\n+x\n' > "$TMP/run/diff.patch"
    echo 'codex|xhigh|max|opus|both|agy:xhigh+codex:xhigh|agy=gemini-4-neon:xhigh,agy.2=high:800' > "$TMP/run/duet-setup"
    RC=0
    ( export KOJI RUN_DIR="$TMP/run" PATH="$TMP/voices:$PATH"; cd "$TMP/proj" && "$sh" "$TMP/plan.sh" ) > "$TMP/out" 2>&1 || RC=$?
    assert_exit 0 "$RC" "$sh: $(cat "$TMP/out")"
    assert_eq 11 "$(wc -l < "$TMP/run/calls" | tr -d ' ')" "$sh: two sets of five and one lead"
    assert_file_contains "claude: one pass, agent koji-reviewer-max" "$TMP/run/shapes"
    assert_file_contains "agy: 5 angles, gemini-4-neon, 1 xhigh/1800s, 2 high/800s" "$TMP/run/shapes"
    assert_file_contains "codex: 5 angles, inherit, 1 xhigh/1800s" "$TMP/run/shapes"
  done
}

test_one_lead_angle_takes_its_own_effort() {
  local sh t
  _proj; _cut_plan; sed -i.bak 's/{SESSION_MAX:-0}/{SESSION_MAX:-1}/' "$TMP/plan.sh"
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    _plan() {   # _plan <tuple> [VAR=value ...]
      echo "$1" > "$TMP/run/duet-setup"; shift; RC=0
      ( export KOJI RUN_DIR="$TMP/run"; [ "$#" = 0 ] || export "$@"; cd "$TMP/proj" && "$sh" "$TMP/plan.sh" ) > "$TMP/out" 2>&1 || RC=$?
      assert_exit 0 "$RC" "$sh: $(cat "$TMP/out")"
    }
    _setup; printf 'diff --git a/a.txt b/a.txt\n+x\n' > "$TMP/run/diff.patch"
    _plan 'codex|xhigh|max|opus|one|claude|lead.4=high'
    assert_file_contains "claude: 5 angles, agent koji-reviewer-max (own effort: 4 high)" "$TMP/run/shapes" "$sh"
    assert_file_contains "claude 4: agent koji-reviewer-high, prompt $TMP/run/claude-angle-4.prompt" "$TMP/out"
    assert_file_contains "claude 5: agent koji-reviewer-max, prompt $TMP/run/claude-angle-5.prompt" "$TMP/out"
    assert_eq "claude 4 high" "$(sed -n 4p "$TMP/run/lead-calls")"; assert_eq "claude 4" "$(sed -n 4p "$TMP/run/calls")" "$sh: calls keeps its two columns"
    _plan 'codex|xhigh|inherit|opus|one|auto|lead.2=xhigh'
    assert_file_contains "claude: 5 angles, agent general-purpose (own effort: 2 xhigh)" "$TMP/run/shapes" "$sh: the session's effort for the rest"
    _plan 'codex|xhigh|max|opus|one|none|lead.4=high'
    assert_file_contains "claude: one pass, agent koji-reviewer-max" "$TMP/run/shapes"; assert_file_not_contains "own effort" "$TMP/run/shapes" "$sh: no fan-out, no angle"
    _plan 'codex|xhigh|max|inherit|one|claude|lead.4=high' CODEX_THREAD_ID=t1
    assert_file_contains "codex: 5 angles, effort max (own effort: 4 high)" "$TMP/run/shapes"
    assert_file_contains "codex 4: effort high, prompt $TMP/run/codex-angle-4.prompt" "$TMP/out" "$sh: a Codex lead gets the effort"
    # File groups: the option of group N, as for agy.N. Group 7 has none, and the second reviewer never fans out.
    _big 7; _plan 'claude|xhigh|max|opus|one|claude|lead.2=high'
    assert_file_contains "claude: 7 file groups, agent koji-reviewer-max (own effort: 2 high)" "$TMP/run/shapes"
    assert_file_contains "claude 7: agent koji-reviewer-max" "$TMP/out"
    assert_file_contains "claude-b: 7 file groups, agent koji-reviewer-max" "$TMP/run/shapes"
    assert_eq "claude-b 2 max" "$(grep '^claude-b 2 ' "$TMP/run/lead-calls")" "$sh"
  done
}

_off_plan() {   # _off_plan <shell> — the plan block with lead=off, both voices installed
  _setup; echo 'codex|xhigh|max|opus|both|none|lead=off' > "$TMP/run/duet-setup"
  if [ -n "${2:-}" ]; then _big "$2"; else printf 'diff --git a/a.txt b/a.txt\n+x\n' > "$TMP/run/diff.patch"; fi
  RC=0; ( export KOJI RUN_DIR="$TMP/run" PATH="$TMP/voices:$PATH"; cd "$TMP/proj" && "$1" "$TMP/plan.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "$1: $(cat "$TMP/out")"
}
_in() {   # _in <shell> <script> [VAR=value ...] — a later block, in the project (the tree must match calls.fp)
  local sh="$1" script="$2"; shift 2; RC=0
  ( export KOJI RUN_DIR="$TMP/run" BASE="" HEAD_SHA=""; [ "$#" = 0 ] || export "$@"; cd "$TMP/proj" && "$sh" "$script" ) > "$TMP/out" 2>&1 || RC=$?
}

_crossed() {   # as if Step 4c had run: the report waits for an owed cross-review
  python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["cross_review_done"]=True; json.dump(v,open(sys.argv[1],"w"))' "$TMP/run/verdict.json"
}

test_lead_off_runs_the_final_review_without_the_lead() {
  local sh
  _proj; _cut_plan; _cut "### 2d. On each notification: collect that call" 2 "$TMP/sc.sh"; _cut "## Step 3 — Synthesize" 1 "$TMP/s3.sh"
  _cut "### 4a. Write the cross legs" 1 "$TMP/c4a.sh"; _cut "## Step 6 — Output" 1 "$TMP/s6.sh"
  mkdir -p "$TMP/voices"; for sh in agy claude codex; do printf '#!/bin/sh\nexit 1\n' > "$TMP/voices/$sh"; chmod +x "$TMP/voices/$sh"; done
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    _off_plan "$sh"
    assert_eq "$(printf 'agy\ncodex')" "$(cat "$TMP/run/legs")" "$sh"; assert_eq "$(printf 'agy single\ncodex single')" "$(cat "$TMP/run/calls")" "$sh"
    assert_file_not_contains "claude" "$TMP/run/shapes"; [ ! -e "$TMP/run/claude.prompt" ]; assert_exit 0 $? "$sh: no lead prompt"
    # One voice on quota: the lead did not review, so the answer of the other voice covers nothing.
    printf '[%s]' "$(_f high 1 bug)" > "$TMP/run/agy.json"; echo QUOTA > "$TMP/run/codex.failed"
    _in "$sh" "$TMP/sc.sh"; assert_file_contains "BACKOFF 1/2" "$TMP/out" "$sh: $(cat "$TMP/out")"; assert_file_contains "re-run: codex/single" "$TMP/out"
    # Another failure is final: one voice is left, and it says so.
    rm "$TMP/run"/*.wake.* "$TMP/run/calls.waits"; echo ERROR > "$TMP/run/codex.failed"
    _in "$sh" "$TMP/sc.sh"; assert_file_contains "DONE: agy/single" "$TMP/out"
    _in "$sh" "$TMP/s3.sh"; assert_file_contains "First-pass verdict: CONTESTED" "$TMP/out" "$sh: no one else checks this HIGH"
    : > "$TMP/run/cross-calls"; _in "$sh" "$TMP/s6.sh"; assert_file_contains "Families: agy | unavailable: codex" "$TMP/out" "$sh: $(cat "$TMP/out")"
    # Both answer: each checks the other's findings, and the lead is in neither step.
    rm "$TMP/run/codex.failed" "$TMP/run/cross-calls" "$TMP/run/verdict.json"; printf '[%s]' "$(_f medium 2 race)" > "$TMP/run/codex.json"
    _in "$sh" "$TMP/sc.sh"; assert_file_contains "DONE: agy/single codex/single" "$TMP/out"
    _in "$sh" "$TMP/s3.sh"; assert_file_contains "(cross_review_required=true)" "$TMP/out"
    _in "$sh" "$TMP/c4a.sh"; assert_exit 0 "$RC" "$(cat "$TMP/out")"
    assert_eq "$(printf 'agy cross\ncodex cross')" "$(cat "$TMP/run/cross-calls")" "$sh"
    _crossed; _in "$sh" "$TMP/s6.sh"; assert_file_contains "Families: agy, codex | unavailable: none" "$TMP/out"
  done
}

test_lead_off_with_no_answer_names_the_way_back() {
  local sh
  _proj; _cut_plan; _cut "### 2d. On each notification: collect that call" 2 "$TMP/sc.sh"
  mkdir -p "$TMP/voices"; for sh in agy claude codex; do printf '#!/bin/sh\nexit 1\n' > "$TMP/voices/$sh"; chmod +x "$TMP/voices/$sh"; done
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    _off_plan "$sh"; echo TIMEOUT > "$TMP/run/agy.failed"; echo ERROR > "$TMP/run/codex.failed"
    _in "$sh" "$TMP/sc.sh"; assert_file_contains "NONE: no call answered" "$TMP/out"; assert_exit 1 "$RC" "$sh: no verdict"
    assert_file_contains "start a new review with lead=on" "$TMP/out"; assert_file_not_contains "final-setup" "$TMP/out"
    : > "$TMP/run/embedded"; _in "$sh" "$TMP/sc.sh"
    assert_file_contains '/bin/koji-run-record" final-setup "<the /duet-impl run' "$TMP/out" "$sh: inside /duet-impl"; assert_file_contains "repeat Step 3b" "$TMP/out"
    echo QUOTA > "$TMP/run/agy.failed"; echo 2 > "$TMP/run/calls.waits"
    _in "$sh" "$TMP/sc.sh"; assert_file_contains "NONE: no call answered" "$TMP/out" "$sh: the cap ends the wait"
    printf 'agy cross\n' > "$TMP/run/cross-calls"; echo ERROR > "$TMP/run/agy.cross.failed"; cp "$TMP/run/calls.fp" "$TMP/run/cross-calls.fp"
    _in "$sh" "$TMP/sc.sh" CALLS="$TMP/run/cross-calls"
    assert_file_contains "NONE: no call answered" "$TMP/out"; assert_file_not_contains "lead=" "$TMP/out" "$sh: a cross step has a first pass"
    echo claude >> "$TMP/run/legs"; _in "$sh" "$TMP/sc.sh"; assert_file_not_contains "lead=" "$TMP/out" "$sh: the lead was a reviewer"
  done
}

test_a_digit_in_the_run_path_starts_no_wait() {
  # A drive letter's colon and any 1 in the path once matched the wait's flag: hours lost.
  local d="$TMP/C:/test1/run"
  _setup; _cut "### 2d. On each notification: collect that call" 2 "$TMP/sc.sh"; mkdir -p "$d"
  cp "$TMP/run/legs" "$TMP/run/quota" "$TMP/run/duet-setup" "$d/"; printf 'claude single\nagy single\ncodex single\n' > "$d/calls"
  echo '[]' > "$d/claude.json"; echo '[]' > "$d/agy.json"; echo QUOTA > "$d/codex.failed"
  RC=0; ( export KOJI RUN_DIR="$d"; cd "$TMP" && bash "$TMP/sc.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_file_contains "DONE: claude/single agy/single" "$TMP/out" "agy answered, and the lead reviewed: $(cat "$TMP/out")"
}

test_lead_off_waits_for_each_file_group() {
  local sh n
  _proj; _cut_plan; _cut "### 2d. On each notification: collect that call" 2 "$TMP/sc.sh"; _cut "## Step 3 — Synthesize" 1 "$TMP/s3.sh"
  mkdir -p "$TMP/voices"; for sh in agy claude codex; do printf '#!/bin/sh\nexit 1\n' > "$TMP/voices/$sh"; chmod +x "$TMP/voices/$sh"; done
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    _off_plan "$sh" 3
    assert_eq "$(printf '%s\n' agy\ 1 agy\ 2 agy\ 3 codex\ 1 codex\ 2 codex\ 3)" "$(cat "$TMP/run/calls")" "$sh"
    for n in 1 2 3; do echo '[]' > "$TMP/run/agy-angle-$n.json"; echo '[]' > "$TMP/run/codex-angle-$n.json"; done
    rm "$TMP/run/codex-angle-2.json"; echo QUOTA > "$TMP/run/codex-angle-2.failed"
    _in "$sh" "$TMP/sc.sh"; assert_file_contains "BACKOFF 1/2" "$TMP/out" "$sh: agy read group 2, no one else did: $(cat "$TMP/out")"
    assert_file_contains "re-run: codex/2" "$TMP/out"
    rm "$TMP/run"/*.wake.*; echo 2 > "$TMP/run/calls.waits"; _in "$sh" "$TMP/sc.sh"; assert_file_contains "DONE:" "$TMP/out" "$sh: the cap"
    _in "$sh" "$TMP/s3.sh"; assert_file_contains "First-pass verdict: PASS" "$TMP/out" "$sh: $(cat "$TMP/out")"
    rm "$TMP/run/agy-angle-2.json" "$TMP/run/verdict.json"; echo ERROR > "$TMP/run/agy-angle-2.failed"; _in "$sh" "$TMP/s3.sh"; assert_file_contains "First-pass verdict: REJECT" "$TMP/out" "$sh: no one read group 2"
  done
}

test_a_big_diff_is_read_by_file_group_and_an_unread_group_rejects() {
  local sh
  _proj; _cut_plan; _cut "## Step 3 — Synthesize" 1 "$TMP/s3.sh"; _cut "### 4c." 1 "$TMP/4c.sh"; _cut "## Step 6 — Output" 1 "$TMP/s6.sh"
  mkdir -p "$TMP/voices"
  for sh in agy claude codex; do printf '#!/bin/sh\nexit 1\n' > "$TMP/voices/$sh"; chmod +x "$TMP/voices/$sh"; done
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    _setup; echo 'codex|xhigh|max|opus|both|agy:high+codex:high' > "$TMP/run/duet-setup"
    python3 -c 'print("".join("diff --git a/%s b/%s\n" % (n, n) + ("+" + "x" * 98 + "\n") * 2000 for n in "abc"), end="")' > "$TMP/run/diff.patch"
    RC=0
    ( export KOJI RUN_DIR="$TMP/run" PATH="$TMP/voices:$PATH"; cd "$TMP/proj" && "$sh" "$TMP/plan.sh" ) > "$TMP/out" 2>&1 || RC=$?
    assert_exit 0 "$RC" "$sh: $(cat "$TMP/out")"
    assert_eq "$(printf '%s\n' claude\ 1 claude\ 2 claude\ 3 agy\ 1 agy\ 2 agy\ 3 codex\ 1 codex\ 2 codex\ 3)" "$(cat "$TMP/run/calls")" "$sh: one call for each group"
    assert_file_contains "agy: 3 file groups, " "$TMP/run/shapes"
    assert_file_contains "claude: 3 file groups, agent koji-reviewer-max" "$TMP/run/shapes" "$sh: a family that does not fan out reads groups too"
    assert_file_contains "diff.group-2.patch" "$TMP/run/run-record.json" "$sh: the checkpoint pins the groups"
  done
  # The lead read every group, but no outside voice read group 2: a quota there is worth the wait, although outside calls answered.
  _cut "### 2d" 2 "$TMP/2d.sh"; printf '900 2\n' > "$TMP/run/quota"
  ( cd "$TMP" && "$KOJI/bin/koji-tree-fingerprint" ) > "$TMP/run/calls.fp" 2>/dev/null
  for sh in 1 2 3; do echo '[]' > "$TMP/run/claude-angle-$sh.json"; done; echo '[]' > "$TMP/run/agy-angle-1.json"; echo QUOTA > "$TMP/run/agy-angle-2.failed"
  for sh in agy-angle-3 codex-angle-1 codex-angle-2; do echo ERROR > "$TMP/run/$sh.failed"; done; echo '[]' > "$TMP/run/codex-angle-3.json"
  _run "$TMP/2d.sh"; assert_file_contains "BACKOFF 1/2" "$TMP/out" "$(cat "$TMP/out")"; assert_file_contains "re-run: agy/2" "$TMP/out"
  rm "$TMP/run"/*.wake.* "$TMP/run/calls.waits"; echo ERROR > "$TMP/run/agy-angle-2.failed"; echo QUOTA > "$TMP/run/codex-angle-1.failed"
  _run "$TMP/2d.sh"; assert_file_contains "DONE:" "$TMP/out" "a quota on a group that an outside voice read is not"
  _run "$TMP/s3.sh"; echo '[]' > "$TMP/run/codex-angle-2.json"   # a late reply again
  _crossed; _run "$TMP/s6.sh"; assert_file_contains "⚠ No outside voice read file group(s) 2 of" "$TMP/out" "the report names what the verdict lacks"
  assert_file_not_contains "NOT READ" "$TMP/out" "the lead read it"
  rm "$TMP/run/unread.outside" "$TMP/run/codex-angle-2.json"; _run "$TMP/s6.sh"   # Step 3 ran on an earlier koji
  assert_file_contains "⚠ No outside voice read file group(s) 2 of" "$TMP/out"
  rm "$TMP/run"/*.failed "$TMP/run"/*-angle-*.json
  echo '[]' > "$TMP/run/agy-angle-1.json"; printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/codex-angle-3.json"
  rm "$TMP/run/verdict.json"; _run "$TMP/s3.sh"   # another review
  assert_file_contains "First-pass verdict: REJECT  (cross_review_required=false)" "$TMP/out" "$(cat "$TMP/out")"
  assert_file_contains '"unread_groups": [' "$TMP/run/verdict.json"
  assert_eq "[]" "$(tr -d ' \n' < "$TMP/run/agy-cross-targets.json")" "no cross-review of a review that must run again"
  echo '[]' > "$TMP/run/agy-angle-2.json"   # a late reply: the verdict did not see it
  _cut "## Step 5 — " 2 "$TMP/s5.sh"; _run "$TMP/s5.sh"; assert_file_contains "File group(s) 2 not read — skipping the apply prompt" "$TMP/out"
  _run "$TMP/s6.sh"; assert_file_contains "⚠ NOT READ: no reviewer read file group(s) 2 of" "$TMP/out"; rm "$TMP/run/agy-angle-2.json"
  echo 'agy cross' > "$TMP/run/cross-calls"; echo '[]' > "$TMP/run/agy.cross.json"; echo 'agy high — ok' > "$TMP/run/agy.cross.provider"
  _run "$TMP/4c.sh"
  assert_file_contains "Post-cross-review verdict: REJECT" "$TMP/out" "a cross-review cannot clear it"
  echo '[]' > "$TMP/run/agy-angle-2.json"
  rm "$TMP/run/verdict.json"; _run "$TMP/s3.sh"   # and another
  assert_file_not_contains "verdict: REJECT" "$TMP/out" "all three groups are read"
  _crossed; _run "$TMP/s6.sh"; assert_file_not_contains "No outside voice" "$TMP/out"
  echo 'koji-note: ⚠ claude compacted its context 3 time(s)' > "$TMP/run/claude-angle-1.out.err"   # a lead call by CLI
  _run "$TMP/s6.sh"; assert_file_not_contains "NOT READ" "$TMP/out"
  assert_file_contains "claude compacted its context 3 time(s)" "$TMP/out"
}

test_the_plan_block_names_the_leads_legs() {
  local sh
  _proj; _cut_plan
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    _setup; printf 'claude|high|high|inherit|one|none\n' > "$TMP/run/duet-setup"
    printf 'diff --git a/a.txt b/a.txt\n+x\n' > "$TMP/run/diff.patch"
    _runl "$sh" "$TMP/plan.sh"
    assert_exit 0 "$RC" "$sh: $(cat "$TMP/out")"
    assert_eq "$(printf 'codex\ncodex-b')" "$(cat "$TMP/run/legs")" "$sh: strategy claude under a Codex lead"
    assert_eq "$(printf 'codex single\ncodex-b single')" "$(cat "$TMP/run/calls")" "$sh: the calls"
    assert_file_contains "codex: one pass, effort high" "$TMP/out" "$sh: a CLI lead runs effort, not an Agent"
    [ -s "$TMP/run/codex.prompt" ] && [ -s "$TMP/run/codex-b.prompt" ]; assert_exit 0 $? "$sh: a prompt file per lead leg"
    assert_file_contains 'a.txt' "$TMP/run/codex.prompt" "$sh: the diff is inline for a CLI lead"
    printf 'both|high|high|inherit|one|none\n' > "$TMP/run/duet-setup"
    _runl "$sh" "$TMP/plan.sh"
    assert_eq "$(printf 'codex\noutside')" "$(cat "$TMP/run/legs")" "$sh: the lead, then the outside leg"
  done
  # Under a Claude lead the legs file starts with claude, as in 0.15.
  _setup; printf 'both|high|high|inherit|one|none\n' > "$TMP/run/duet-setup"; printf 'diff --git a/a.txt b/a.txt\n+x\n' > "$TMP/run/diff.patch"
  RC=0; ( export KOJI RUN_DIR="$TMP/run"; cd "$TMP/proj" && bash "$TMP/plan.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "$(printf 'claude\noutside')" "$(cat "$TMP/run/legs")"
  assert_file_contains "claude: one pass, agent koji-reviewer-high" "$TMP/out"
}

test_step_3_names_a_codex_leads_slot_and_refuses_its_raw_angles() {
  local sh
  _proj; _cut "## Step 3 — Synthesize" 1 "$TMP/s3.sh"
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    _setup; printf 'codex\nagy\n' > "$TMP/run/legs"
    printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/codex-angle-1.json"; printf '[]' > "$TMP/run/agy.json"; printf 'codex 1\nagy single\n' > "$TMP/run/calls"
    _runl "$sh" "$TMP/s3.sh"
    assert_exit 1 "$RC" "$sh: $(cat "$TMP/out")"
    assert_file_contains "the lead's angles are not consolidated" "$TMP/out"
    printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/codex.json"   # Step 2e ran
    _runl "$sh" "$TMP/s3.sh"
    assert_exit 0 "$RC" "$sh: $(cat "$TMP/out")"
    assert_file_contains "codex=$TMP/run/codex.json" "$TMP/run/slots" "$sh: the lead's slot is named codex"
    assert_file_contains "agy=$TMP/run/agy.json" "$TMP/run/slots"
  done
}

test_the_step_check_and_the_cross_legs_follow_the_lead() {
  _proj; _cut "### 2d. On each notification: collect that call" 2 "$TMP/sc.sh"; _cut "### 4a. Write the cross legs" 1 "$TMP/c4a.sh"; _cut "### 4c. Collect, then re-synthesize" 1 "$TMP/c4.sh"
  # the lead's answer is not an outside answer: a quota on the outside leg backs off
  _setup; printf 'codex single\noutside single\n' > "$TMP/run/calls"; printf '[]' > "$TMP/run/codex.json"; printf 'QUOTA\n' > "$TMP/run/outside.failed"
  _runl bash "$TMP/sc.sh"
  assert_file_contains "BACKOFF 1/2" "$TMP/out" "codex is the lead, so outside = the other leg"
  # 4a: the lead's own checker gets the diff inline and the CLI-lead line
  _setup; echo 'codex single' > "$TMP/run/calls"; printf 'diff --git a/a.txt b/a.txt\n+x\n' > "$TMP/run/diff.patch"
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/codex-cross-targets.json"; printf '[%s]' "$(_f medium 2 race)" > "$TMP/run/agy-cross-targets.json"
  _runl bash "$TMP/c4a.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "$(printf 'agy cross\ncodex cross')" "$(cat "$TMP/run/cross-calls")"
  assert_file_contains "DIFF:" "$TMP/run/codex.cross.prompt" "a CLI lead's checker reads the diff inline"
  # 4c: the lead's cross leg is named by the lead; the outside one by its provider record
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/codex.json"; printf '[]' > "$TMP/run/agy.json"
  printf -- '--slot\ncodex=%s\n--slot\nagy=%s\n' "$TMP/run/codex.json" "$TMP/run/agy.json" > "$TMP/run/slots"
  printf '[{"fingerprint":"a.txt:1:bug","verdict":"AGREE-MEDIUM","rationale":"yes"}]' > "$TMP/run/agy.cross.json"
  printf 'agy xhigh — ok (gemini-4-neon)\n' > "$TMP/run/agy.cross.provider"
  printf '[]' > "$TMP/run/codex.cross.json"
  _runl bash "$TMP/c4.sh"
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "Post-cross-review verdict:" "$TMP/out"
}

test_2e_publishes_the_leads_own_list_only_when_it_passes_the_check() {
  _setup; printf 'root=%s\n' "$TMP" > "$TMP/run/scope"; printf 'claude 1\nagy single\n' > "$TMP/run/calls"
  _reply() { RC=0; "$KOJI/bin/koji-review" reply "$TMP/run" "$@" > "$TMP/out" 2>&1 || RC=$?; }
  echo '[{"severity":"high"}]' > "$TMP/run/claude.json.tmp"; _reply claude merged
  assert_exit 1 "$RC"; assert_file_contains "is your own list" "$TMP/out"; [ ! -e "$TMP/run/claude.json" ] && [ -e "$TMP/run/claude.json.tmp" ]; assert_exit 0 $? "nothing published, nothing lost"
  printf '[%s]' "$(_f medium 1 bug)" > "$TMP/run/claude.json.tmp"; _reply lead merged   # the skill cannot know the CLI's name in a fresh shell
  assert_exit 0 "$RC" "$(cat "$TMP/out")"; [ -s "$TMP/run/claude.json" ] && [ ! -e "$TMP/run/claude.json.tmp" ]; assert_exit 0 $?
}

test_a_lead_reply_gets_one_retry() {
  local x="$TMP/run/claude-angle-1"
  _setup; printf 'root=%s\n' "$TMP" > "$TMP/run/scope"; printf 'claude 1\nagy single\n' > "$TMP/run/calls"
  _reply() { RC=0; "$KOJI/bin/koji-review" reply "$TMP/run" "$@" > "$TMP/out" 2>&1 || RC=$?; }
  _reply claude 1; assert_exit 0 "$RC"; assert_file_contains "claude 1: RETRY" "$TMP/out" "no array was written"
  [ ! -e "$x.json" ] && [ ! -e "$x.failed" ]; assert_exit 0 $? "not done yet"
  printf '[%s]' "$(_f medium 1 bug)" > "$x.json.tmp"; _reply claude 1; assert_file_contains "claude 1: OK" "$TMP/out"; [ -s "$x.json" ]; assert_exit 0 $?
  rm "$x.json"; echo '["text"]' > "$x.json.tmp"; _reply claude 1; assert_eq MALFORMED "$(cat "$x.failed")" "the second bad reply ends it"
  rm "$x.failed" "$x.retried"; _reply claude 1 --failed "NO REPLY"; assert_eq "NO REPLY" "$(cat "$x.failed")"
  _reply claude 2; assert_exit 79 "$RC" "no such call in the plan"
  _reply agy single; assert_exit 79 "$RC" "an outside call publishes its own reply"
  RC=0; "$KOJI/bin/koji-review" call "$TMP/run" claude 1 > "$TMP/out" 2>&1 || RC=$?; assert_exit 79 "$RC"; [ ! -e "$x.exit" ]; assert_exit 0 $? "call on a lead line records nothing"
  _reply claude 1 --failed "timed out"; assert_exit 79 "$RC" "a reason that no later step knows"
  echo '[]' > "$TMP/run/agy.json.tmp"; _reply agy merged; assert_exit 79 "$RC"; [ ! -e "$TMP/run/agy.json" ]; assert_exit 0 $? "nor does the lead merge it"
  echo '[]' > "$x.json.tmp"; _reply claude 1 --fail TIMEOUT; assert_exit 79 "$RC" "an unknown word publishes nothing"
  _reply claude 1; [ -e "$x.json" ] && [ ! -e "$x.failed" ]; assert_exit 0 $? "a late reply replaces the failure"
  : > "$x.retried"; _reply claude 1; assert_exit 0 "$RC"; assert_file_contains "is there already" "$TMP/out"; [ -e "$x.json" ] && [ ! -e "$x.failed" ]; assert_exit 0 $? "the step twice"
}

test_a_lead_call_by_cli_needs_a_recorded_exit() {
  local x="$TMP/run/codex"
  _setup; printf 'root=%s\n' "$TMP" > "$TMP/run/scope"; printf 'codex single\nagy single\n' > "$TMP/run/calls"; echo '[]' > "$TMP/run/agy.json"
  _st() { RC=0; CODEX_THREAD_ID=t1 "$KOJI/bin/koji-review" "$@" > "$TMP/out" 2>&1 || RC=$?; }
  echo '[]' > "$x.json.tmp"; _st reply "$TMP/run" codex single
  assert_exit 1 "$RC"; assert_file_contains "has recorded no exit code" "$TMP/out"
  [ ! -e "$x.json" ] && [ ! -e "$x.failed" ] && [ ! -e "$x.retried" ]; assert_exit 0 $? "a cut-off call is no clean review"
  echo 0 > "$x.out.exit"; _st check "$TMP/run"; assert_file_contains "ENDED: codex/single" "$TMP/out"; assert_file_not_contains WAIT "$TMP/out"
  _st reply "$TMP/run" codex single; assert_file_contains "codex single: OK" "$TMP/out"
}

test_step_1_embedded_review_includes_parent_external_patch() {
  local parent="$TMP/parent" patch="$TMP/parent/external.patch" ep="$KOJI/bin/koji-extra-paths"; _parent
  local file="$(cd "$TMP" && pwd -P)/selected changes"
  echo "$file" > "$parent/gate-g1-extra-paths"
  (cd "$TMP/proj" && "$ep" start "$parent/gate-g1")
  echo 'covered outside Git' > "$file"
  (cd "$TMP/proj" && "$ep" final "$parent")
  T_PARENT="$parent" _step1
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains '+covered outside Git' "$RUN_DIR/diff.patch"
  assert_file_contains "diff --extra $file" "$RUN_DIR/review.evidence"
  cmp -s "$RUN_DIR/external.final" "$parent/external.final"
  assert_exit 0 $? 'embedded review pins its own copy'
  echo 'changed before dispatch' > "$file"
  T_PARENT="$parent" _step1
  assert_exit 1 "$RC" "changed after parent freeze"
  rm "$patch"
  T_PARENT="$parent" _step1
  assert_exit 1 "$RC" "missing parent patch"
}

_big() {   # _big <groups> — a diff that is cut into that many file groups
  python3 -c 'import sys; print("".join("diff --git a/f%s b/f%s\n" % (n, n) + ("+" + "x" * 98 + "\n") * 2000 for n in range(1, int(sys.argv[1]) + 1)), end="")' "$1" > "$TMP/run/diff.patch"
}

test_without_fan_out_every_family_reads_the_groups() {
  local sh
  _proj; _cut_plan; _cut "## Step 3 — Synthesize" 1 "$TMP/s3.sh"; _cut "### 4c." 1 "$TMP/4c.sh"
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    _setup; echo 'codex|xhigh|high|opus|one|none' > "$TMP/run/duet-setup"; _big 7
    RC=0; ( export KOJI RUN_DIR="$TMP/run" BASE="" HEAD_SHA=""; cd "$TMP/proj" && "$sh" "$TMP/plan.sh" ) > "$TMP/out" 2>&1 || RC=$?
    assert_exit 0 "$RC" "$sh: $(cat "$TMP/out")"
    assert_eq "$(for n in 1 2 3 4 5 6 7; do echo "claude $n"; done; for n in 1 2 3 4 5 6 7; do echo "outside $n"; done)" "$(cat "$TMP/run/calls")" "$sh"
    assert_file_contains "claude: 7 file groups, agent koji-reviewer-high" "$TMP/run/shapes"
    # Two providers answered the groups of the one-voice leg: each file goes under its own name.
    for n in 1 2 3 4 5 6 7; do echo '[]' > "$TMP/run/claude-angle-$n.json"; echo '[]' > "$TMP/run/outside-angle-$n.json"; echo 'codex xhigh — ok' > "$TMP/run/outside-angle-$n.provider"; done
    echo 'agy xhigh — ok' > "$TMP/run/outside-angle-1.provider"; printf '[%s]' "$(_f high 1 bug)" > "$TMP/run/outside-angle-1.json"
    RC=0; ( export KOJI RUN_DIR="$TMP/run" BASE="" HEAD_SHA=""; cd "$TMP/proj" && "$sh" "$TMP/s3.sh" ) > "$TMP/out" 2>&1 || RC=$?
    assert_exit 0 "$RC" "$sh: $(cat "$TMP/out")"
    assert_file_contains "agy=$TMP/run/outside-angle-1.json" "$TMP/run/slots"; assert_file_contains "codex=$TMP/run/outside-angle-7.json" "$TMP/run/slots"
    assert_file_contains "claude=$TMP/run/claude-angle-7.json" "$TMP/run/slots" "$sh: the lead's groups merge by script"
    assert_file_contains "(cross_review_required=true)" "$TMP/out"
  done
  mv "$TMP/run/calls" "$TMP/run/calls.gone"; _run "$TMP/s3.sh"; mv "$TMP/run/calls.gone" "$TMP/run/calls"
  assert_exit 1 "$RC" "without the plan no family may look unavailable"
  # A run started on 0.21.0 keeps what it consolidated.
  echo '[]' > "$TMP/run/claude.json"; rm "$TMP/run/verdict.json"; _run "$TMP/s3.sh"
  assert_file_contains "claude=$TMP/run/claude.json" "$TMP/run/slots"; assert_file_not_contains "claude-angle" "$TMP/run/slots"
  rm "$TMP/run/claude.json" "$TMP/run/verdict.json" "$TMP/run"/*-angle-6.json; _run "$TMP/s3.sh"
  assert_file_contains "First-pass verdict: REJECT" "$TMP/out" "no one read group 6"
  assert_file_contains '"unread_groups": [' "$TMP/run/verdict.json"
}

# 2a and 4b with a fake koji-outside-exec that records its arguments.
_fake_dispatch() {
  _koji_tree "$TMP/k" koji-outside-exec
  printf '#!/bin/sh\necho "$@" > "%s/args"\necho "[]"\n' "$TMP" > "$TMP/k/bin/koji-outside-exec"; chmod +x "$TMP/k/bin/koji-outside-exec"
}
_dispatch() {   # _dispatch <shell> <script> <leg or family> [n]
  local n="${4:-cross}" list=calls; [ "$n" != cross ] || list=cross-calls
  echo "$3 $n" >> "$TMP/run/$list"; rm -f "$TMP/args" "$TMP/run/$3"*.exit; RC=0
  ( export KOJI="$TMP/k" RUN_DIR="$TMP/run" LEG="$3" N="$n"; cd "$TMP/proj" && "$1" "$2" ) > "$TMP/out" 2>&1 || RC=$?
}

test_a_group_keeps_the_settings_of_its_leg() {
  local sh
  _proj; _cut "### 2a. An outside call" 1 "$TMP/2a.sh"; _fake_dispatch
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    _setup; _big 7; "$KOJI/bin/koji-diff-groups" "$TMP/run" >/dev/null
    echo 'codex|high|max|opus|one|none' > "$TMP/run/duet-setup"; _dispatch "$sh" "$TMP/2a.sh" outside 7
    assert_file_contains "900 high" "$TMP/args" "$sh: $(cat "$TMP/out")"; assert_file_contains "--angle single" "$TMP/args" "$sh: the walk takes no angle"
    assert_file_contains "You have group 7 of 7" "$TMP/run/outside-angle-7.prompt"; assert_eq 0 "$(cat "$TMP/run/outside-angle-7.exit")"
    echo 'codex|high|max|opus|both|agy:xhigh' > "$TMP/run/duet-setup"; _dispatch "$sh" "$TMP/2a.sh" codex 6
    assert_file_contains "900 high" "$TMP/args"; assert_file_contains "--angle single" "$TMP/args" "$sh: no fan-out for codex"
    _dispatch "$sh" "$TMP/2a.sh" agy 6
    assert_file_contains "1800 xhigh" "$TMP/args"; assert_file_contains "--angle 6" "$TMP/args" "$sh: agy fans out"
  done
}

test_the_finder_is_never_asked_to_check_itself() {
  local sh
  _proj; _cut "### 4b. Dispatch every cross leg" 1 "$TMP/4b.sh"; _fake_dispatch
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    _setup; printf 'claude\noutside\n' > "$TMP/run/legs"; echo 'codex|high|max|opus|one|none' > "$TMP/run/duet-setup"; echo x > "$TMP/run/codex.cross.prompt"
    printf -- '--slot\nclaude=%s/claude-angle-1.json\n--slot\ncodex=%s/outside-angle-1.json\n--slot\ncodex=%s/outside-angle-2.json\n' "$TMP/run" "$TMP/run" "$TMP/run" > "$TMP/run/slots"
    _dispatch "$sh" "$TMP/4b.sh" codex; assert_file_contains "--leg outside" "$TMP/args" "$sh: one provider: the walk stays open: $(cat "$TMP/out")"
    printf -- '--slot\nagy=%s/outside-angle-3.json\n' "$TMP/run" >> "$TMP/run/slots"
    _dispatch "$sh" "$TMP/4b.sh" codex; assert_file_contains "--leg codex" "$TMP/args" "$sh: two providers: the checker is pinned"
    printf 'claude\ncodex\nagy\n' > "$TMP/run/legs"; : > "$TMP/run/slots"
    _dispatch "$sh" "$TMP/4b.sh" codex; assert_file_contains "--leg codex" "$TMP/args" "$sh: the pair"
  done
}

test_strategy_claude_reads_the_groups_twice() {
  _proj; _cut_plan; _cut "## Step 3 — Synthesize" 1 "$TMP/s3.sh"; _cut "## Step 6 — Output" 1 "$TMP/s6.sh"
  _setup; echo 'claude|high|high|inherit|one|none' > "$TMP/run/duet-setup"; _big 3
  RC=0; ( export KOJI RUN_DIR="$TMP/run"; cd "$TMP/proj" && bash "$TMP/plan.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "$(printf 'claude 1\nclaude 2\nclaude 3\nclaude-b 1\nclaude-b 2\nclaude-b 3')" "$(cat "$TMP/run/calls")"
  local n; for n in 1 2 3; do echo '[]' > "$TMP/run/claude-angle-$n.json"; echo '[]' > "$TMP/run/claude-b-angle-$n.json"; done
  _run "$TMP/s3.sh"; assert_file_contains "First-pass verdict: PASS" "$TMP/out" "$(cat "$TMP/out")"
  assert_file_contains "claude-b=$TMP/run/claude-b-angle-3.json" "$TMP/run/slots"
  : > "$TMP/run/cross-calls"; _run "$TMP/s6.sh"; assert_file_not_contains "No outside voice" "$TMP/out" "no outside voice was asked"
}

test_a_refused_call_stops_every_deciding_step() {
  local f rc
  _setup; printf 'root=%s\n' "$TMP" > "$TMP/run/scope"; printf 'claude single\nagy single\n' > "$TMP/run/calls"; printf 'agy cross\n' > "$TMP/run/cross-calls"
  echo '[]' > "$TMP/run/claude.json"; echo '[]' > "$TMP/run/agy.json"; echo '[]' > "$TMP/run/agy.cross.json"
  _st() { RC=0; "$KOJI/bin/koji-review" "$@" > "$TMP/out" 2>&1 || RC=$?; }
  for f in agy.exit claude.out.exit; do for rc in 78 79; do   # an outside call, and one of the lead's by koji-lead-exec
    echo "$rc" > "$TMP/run/$f"
    _st check "$TMP/run"; assert_exit "$rc" "$RC" "check, $f"; assert_file_contains "do not substitute" "$TMP/out"
    _st synth "$TMP/run"; assert_exit "$rc" "$RC" "synth, $f"; [ ! -e "$TMP/run/verdict.json" ]; assert_exit 0 $? "no verdict"
    rm "$TMP/run/$f"
  done; done
  echo 79 > "$TMP/run/claude.out.exit"   # the first pass's call ends late
  _st check "$TMP/run" cross; assert_exit 79 "$RC" "a refusal of the first pass counts in the cross-review"; _st final "$TMP/run"; assert_exit 79 "$RC"
  rm "$TMP/run/claude.out.exit"; echo 78 > "$TMP/run/agy.cross.exit"; _st check "$TMP/run" cross; assert_exit 78 "$RC"; _st final "$TMP/run"; assert_exit 78 "$RC"
  rm "$TMP/run/agy.cross.exit" "$TMP/run/claude.json"; echo 124 > "$TMP/run/claude.out.exit"
  _st reply "$TMP/run" claude single; assert_eq TIMEOUT "$(cat "$TMP/run/claude.failed")" "a reply of a failed CLI call is not read"
}

test_a_lost_call_is_named_and_an_agent_call_is_waited_for() {
  _setup; printf 'root=%s\n' "$TMP" > "$TMP/run/scope"; printf 'claude single\nagy single\ncodex single\n' > "$TMP/run/calls"; echo '[]' > "$TMP/run/codex.json"
  _st() { RC=0; "$KOJI/bin/koji-review" "$@" > "$TMP/out" 2>&1 || RC=$?; }
  _st check "$TMP/run"; assert_file_contains "LOST: agy/single" "$TMP/out" "an outside call that nothing works on"
  assert_file_not_contains "claude/single" "$TMP/out" "an Agent call: only its notification tells"
  : > "$TMP/run/agy.retried"; _st check "$TMP/run"; assert_file_contains "LOST: agy/single" "$TMP/out" "a retry that was never sent"; rm "$TMP/run/agy.retried"
  echo "$(date +%s) 900" > "$TMP/run/agy.wake.1"; echo 1 > "$TMP/run/calls.waits"; echo QUOTA > "$TMP/run/agy.failed"
  _st check "$TMP/run"; assert_file_contains "WAIT: 2 call(s) still out" "$TMP/out" "a quota wait is not over"; assert_file_not_contains LOST "$TMP/out"
  echo "$(( $(date +%s) - 901 )) 900" > "$TMP/run/agy.wake.1"; _st check "$TMP/run"; assert_file_contains "LOST: agy/single" "$TMP/out" "its time is over and no retry runs"
  rm "$TMP/run/agy.wake.1" "$TMP/run/calls.waits" "$TMP/run/agy.failed"
  sleep 30 & local pid=$!; "$KOJI/bin/koji-run-record" claim "$TMP/run/agy" "$pid"
  _st check "$TMP/run"; assert_file_contains "WAIT: 2 call(s) still out" "$TMP/out" "its worker lives"
  echo '[]' > "$TMP/run/agy.json"; _st check "$TMP/run"; assert_file_contains "WAIT: 2 call(s) still out" "$TMP/out" "its result is there, its checkpoint is not"
  kill "$pid"; wait "$pid" 2>/dev/null; _st check "$TMP/run"; assert_file_contains "LOST: agy/single" "$TMP/out" "killed before the checkpoint"; rm "$TMP/run/agy.json"
  _st check "$TMP/run" --cross; assert_exit 79 "$RC" "an unknown word is no first pass"
  _st check "$TMP/run"; assert_exit 0 "$RC"; assert_file_contains "LOST: agy/single — no result, and nothing works on it" "$TMP/out"
}

test_there_is_no_report_while_a_cross_review_is_owed() {
  _setup; printf 'root=%s\n' "$TMP" > "$TMP/run/scope"; printf 'claude single\nagy single\n' > "$TMP/run/calls"; : > "$TMP/run/shapes"
  printf 'claude\nagy\n' > "$TMP/run/legs"; : > "$TMP/run/unread.outside"; echo '[]' > "$TMP/run/claude.json"; echo '[]' > "$TMP/run/agy.json"
  _st() { RC=0; "$KOJI/bin/koji-review" "$@" > "$TMP/out" 2>&1 || RC=$?; }
  _st report "$TMP/run"; assert_exit 1 "$RC" "no verdict"; assert_file_contains "Go back to Step 3" "$TMP/out"
  mv "$TMP/run/calls" "$TMP/calls"; _st synth "$TMP/run"; assert_exit 1 "$RC"; assert_file_contains "run state lost" "$TMP/out" "no list of calls: no one knows which of them was refused"; mv "$TMP/calls" "$TMP/run/calls"
  echo '{"verdict":"PASS-PRELIMINARY","cross_review_required":true,"cross_review_done":false,"reviewers":["claude","agy"]}' > "$TMP/run/verdict.json"
  _st report "$TMP/run"; assert_exit 1 "$RC"; assert_file_contains "Go back to Step 4" "$TMP/out"
  _st apply-check "$TMP/run"; assert_exit 1 "$RC"; assert_file_contains "Go back to Step 4" "$TMP/out"
  [ ! -e "$TMP/run/koji-done" ]; assert_exit 0 $? "an open review is not given up to the cleanup"
  echo '{"verdict":"PASS","cross_review_required":true,"cross_review_done":true,"reviewers":["claude","agy"],"yield":{"claude":{"raised":0,"agreed":0}}}' > "$TMP/run/verdict.json"
  _st report "$TMP/run"; assert_exit 0 "$RC" "$(cat "$TMP/out")"; [ -e "$TMP/run/koji-done" ]; assert_exit 0 $?
  _ended final
  # A late notification of the first pass: the final verdict stays as it is.
  cp "$TMP/run/verdict.json" "$TMP/verdict.before"; local s; for s in check synth; do _st $s "$TMP/run"; assert_exit 0 "$RC"; assert_file_contains "has its final verdict" "$TMP/out" "$s"; assert_file_not_contains DONE "$TMP/out"; done
  cmp -s "$TMP/verdict.before" "$TMP/run/verdict.json"; assert_exit 0 $?
}

# _ended [prelim|final] — the run record holds the verdict as it is now; none: the synthesis was cut off.
_ended() {
  local e=""; [ -z "${1:-}" ] || { cp "$TMP/run/verdict.json" "$TMP/run/recorded.json"; e=$(printf '{"file":"verdict.json","stage":"%s","history_file":"recorded.json"}' "$1"); }
  printf '{"verdicts":[%s]}' "$e" > "$TMP/run/run-record.json"
}

test_a_recorded_verdict_ends_the_pass() {
  local v s r="$TMP/run"
  _rs() { RC=0; "$KOJI/bin/koji-review" "$@" > "$TMP/out" 2>&1 || RC=$?; }
  for v in 'false:has its final verdict' 'true:a cross-review is owed'; do
    _setup; printf 'root=%s\n' "$TMP" > "$r/scope"; echo claude > "$r/legs"; printf 'claude single\n' > "$r/calls"; echo "NO REPLY" > "$r/claude.failed"; printf '[%s]' "$(_f high 1 late)" > "$r/claude.json.tmp"
    printf '{"verdict":"PASS","cross_review_required":%s,"cross_review_done":false}' "${v%%:*}" > "$r/verdict.json"; cp "$r/verdict.json" "$TMP/v"; _ended prelim
    for s in "reply $r claude single" "reply $r lead merged" "check $r" "synth $r"; do _rs $s; assert_exit 0 "$RC" "$s: $(cat "$TMP/out")"; assert_file_contains "${v#*:}" "$TMP/out" "$s"; done
    [ -e "$r/claude.failed" ] && [ ! -e "$r/claude.json" ] && cmp -s "$TMP/v" "$r/verdict.json"; assert_exit 0 $? "a late reply changes nothing that the verdict stands on"
    # A late refusal still stops the run.
    echo 79 > "$r/claude.out.exit"; for s in "reply $r claude single" "check $r"; do _rs $s; assert_exit 79 "$RC" "$s"; done; rm "$r/claude.out.exit"
    # Not recorded: the synthesis was cut off, whatever it had written, and the step runs again.
    printf '{"verdict":"REJECT","cross_review_required":false,"cross_review_done":true,"stage":"prelim"}' > "$r/verdict.json"; _ended
    _rs reply "$r" claude single; assert_exit 0 "$RC" "$(cat "$TMP/out")"; [ -e "$r/claude.json" ]; assert_exit 0 $?
    _rs check "$r"; assert_file_contains "DONE: claude/single" "$TMP/out"
  done
  # The cross pass: open until its verdict is recorded, and the first pass stays closed.
  printf '{"verdict":"PASS","cross_review_required":true,"cross_review_done":false}' > "$r/verdict.json"; _ended prelim
  # The final synthesis has written its verdict, and was cut off before the record.
  printf '{"verdict":"PASS","cross_review_required":false,"cross_review_done":true}' > "$r/verdict.json"; cp "$r/verdict.json" "$TMP/v"
  echo 'claude cross' > "$r/cross-calls"; echo '[]' > "$r/claude.cross.json.tmp"
  _rs synth "$r"; assert_exit 0 "$RC"; cmp -s "$TMP/v" "$r/verdict.json"; assert_exit 0 $?; assert_file_contains "4b and 4c" "$TMP/out"
  _rs reply "$r" claude cross; assert_exit 0 "$RC"; [ -e "$r/claude.cross.json" ]; assert_exit 0 $? "$(cat "$TMP/out")"
  _ended final; _rs check "$r" cross; assert_exit 0 "$RC"; assert_file_contains "has its final verdict" "$TMP/out"
  echo 78 > "$r/claude.cross.out.exit"; _rs check "$r" cross; assert_exit 78 "$RC" "a refused call that says so late"
}

test_a_setup_that_is_gone_stops_the_review() {
  _setup; printf 'root=%s\n' "$TMP" > "$TMP/run/scope"; printf 'agy single\n' > "$TMP/run/calls"; echo x > "$TMP/run/agy.prompt"; rm "$TMP/run/duet-setup"
  _st() { RC=0; "$KOJI/bin/koji-review" "$@" > "$TMP/out" 2>&1 || RC=$?; }
  _st call "$TMP/run" agy single; assert_exit 79 "$RC"; assert_eq 79 "$(cat "$TMP/run/agy.exit")"
  _st check "$TMP/run"; assert_exit 79 "$RC" "never ordered again and again"; assert_file_not_contains LOST "$TMP/out"
}
