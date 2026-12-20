#!/usr/bin/env bash
# tests/cases/e2e-run-recovery.sh — M7 fixture-driven end-to-end release gate.
# Zero network, zero real Claude CLI; drives real skill blocks cut from
# duet-impl/SKILL.md and duet-review/SKILL.md in fresh shells with zero exported env vars.

export KOJI_STATE_DIR="$TMP/state"
G() { git -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }

_mk_fake_clis() {
  local d="$1"; rm -rf "$d"; mkdir -p "$d"
  cp "$KOJI/tests/fixtures/fake-agy" "$d/agy.real"
  cp "$KOJI/tests/fixtures/fake-claude" "$d/claude.real"
  chmod +x "$d/agy.real" "$d/claude.real"
  cat > "$d/agy" <<FAKE
#!/usr/bin/env bash
echo agy >> "$d/calls.log"
exec "$d/agy.real" "\$@"
FAKE
  cat > "$d/claude" <<FAKE
#!/usr/bin/env bash
echo claude >> "$d/calls.log"
exec "$d/claude.real" "\$@"
FAKE
  cat > "$d/codex" <<FAKE
#!/usr/bin/env bash
echo codex >> "$d/calls.log"
o=""; prev=""; for a in "\$@"; do [ "\$prev" = "-o" ] && o="\$a"; prev="\$a"; done
printf '%s\n' '{"type":"thread.started","thread_id":"t-1"}'
[ -z "\$o" ] || printf '%s' "\${FAKE_CODEX_REPLY:-[]}" > "\$o"
printf '%s\n' '{"type":"turn.completed","usage":{}}'
FAKE
  chmod +x "$d/agy" "$d/claude" "$d/codex"
}

_init_repo() {
  local r="$1"; rm -rf "$r"; mkdir -p "$r/.koji/plans" "$r/src"
  ( cd "$r" && git init -q -b main && printf 'docs_dir: .koji\n' > .koji.yaml \
    && printf 'init\n' > src/app.txt \
    && cat > .koji/plans/feat.md <<'EOF'
---
status: pending
origin-session: 2026-12-16
target: implementation
---
# Feature Plan

## Steps
1. Build core.
<!-- gate: core blocking -->
2. Finish.
EOF
    git add -A && G commit -qm init )
}

_cut_block() {   # _cut_block <skill_file> <anchor> <out_file>
  python3 -I - "$1" "$2" "$3" <<'PY'
import re, sys, textwrap
s = open(sys.argv[1], encoding="utf-8").read()
pos = s.index(sys.argv[2])
j = s.rindex("```bash\n", 0, pos) + len("```bash\n")
k = re.compile(r"\n[ ]*```").search(s, pos).start()
open(sys.argv[3], "w", encoding="utf-8").write(textwrap.dedent(s[j:k]).replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
}

# --- Pillar 1: Cross-lead resume in fresh shells ------------------------------
test_e2e_cross_lead_resume_excludes_prior_author_in_fresh_shells() {
  local REPO="$TMP/p1-repo" FAKE="$TMP/p1-fake" RUN="$TMP/p1-run" REV="$TMP/p1-rev" AGYD="$TMP/p1-agy"
  _init_repo "$REPO"; _mk_fake_clis "$FAKE"
  mkdir -p "$RUN" "$REV" "$AGYD"
  local BASE_SHA; BASE_SHA="$(git -C "$REPO" rev-parse HEAD)"

  # 1. Claude lead records authoring family scoped to BASE_SHA before editing code.
  ( cd "$REPO" && env -i PATH="$FAKE:$(_clean_sys_path)" HOME="$TMP/h" KOJI_STATE_DIR="$TMP/state" \
      KOJI_LEAD_FAMILY=claude "$KOJI/bin/koji-plans-research" --add-author-family "$REPO/.koji/plans/feat.md" "claude@$BASE_SHA" ) >/dev/null
  assert_file_contains "claude@$BASE_SHA" "$REPO/.koji/plans/feat.md" "plan records claude authoring family"

  # 2. Switch to Codex lead in a fresh shell (zero exported KOJI_EXCLUDE_* vars!).
  printf 'codex|high|high|inherit|both|auto\n' > "$RUN/duet-setup"
  local SUM
  SUM="$(cd "$REPO" && env -i PATH="$FAKE:$(_clean_sys_path)" HOME="$TMP/h" KOJI_STATE_DIR="$TMP/state" \
    CODEX_THREAD_ID=t-resume "$KOJI/bin/koji-run-record" start "$RUN" \
      --skill duet-impl --plan .koji/plans/feat.md --base "$BASE_SHA" --branch main \
      --setup "$RUN/duet-setup" --setup-source saved)"
  assert_contains "excluded prior authors: claude" "$SUM" "run-start summary names excluded prior authoring family"
  assert_file_contains "claude" "$RUN/exclude-families" "exclude-families persists prior author"

  # 3. Fresh-shell Step 2c gate-legs drops BOTH claude (excluded) and codex (lead) without exit 78 -> single walk `outside`!
  local LEGS
  LEGS="$(cd "$REPO" && env -i PATH="$FAKE:$(_clean_sys_path)" HOME="$TMP/h" KOJI_STATE_DIR="$TMP/state" \
    CODEX_THREAD_ID=t-resume "$KOJI/bin/koji-duet-backend" gate-legs "$RUN/duet-setup" 2>/dev/null)"
  assert_eq "outside" "$LEGS" "gate-legs degrades pair to single walk when only agy remains"

  # 4. Embedded Step 3b review copies exclude-families via phrase -> review-legs drops both too!
  cp "$RUN/duet-setup" "$REV/duet-setup"
  cp "$RUN/exclude-families" "$REV/exclude-families"
  local RLEGS
  RLEGS="$(cd "$REPO" && env -i PATH="$FAKE:$(_clean_sys_path)" HOME="$TMP/h" KOJI_STATE_DIR="$TMP/state" \
    CODEX_THREAD_ID=t-resume "$KOJI/bin/koji-duet-backend" review-legs "$REV/duet-setup" 2>/dev/null)"
  assert_eq "outside" "$RLEGS" "embedded review-legs degrades pair cleanly when only agy remains"

  # 5. Fresh-shell outside dispatch invokes ONLY agy (never claude or codex).
  printf 'Review this.\n' > "$RUN/p.txt"
  local RC=0
  ( cd "$REPO" && env -i PATH="$FAKE:$(_clean_sys_path)" HOME="$TMP/h" KOJI_STATE_DIR="$TMP/state" \
      CODEX_THREAD_ID=t-resume FAKE_AGY_DIR="$AGYD" FAKE_AGY_REPLY='[]' \
      "$KOJI/bin/koji-outside-exec" 30 high "$REPO" "$RUN/g.provider" --expect findings --leg "$LEGS" \
      < "$RUN/p.txt" > "$RUN/g.raw" 2> "$RUN/g.err" ) || RC=$?
  assert_exit 0 "$RC" "fresh-shell dispatch succeeds without exit 78"
  assert_eq "agy" "$(sort -u "$FAKE/calls.log")" "only agy was called (never excluded claude or lead codex)"
}

# --- Pillar 2: Receipts + immutable verdicts + blocking gate ------------------
test_e2e_receipts_verdicts_and_blocking_gate_lifecycle() {
  local REPO="$TMP/p2-repo" RUN="$TMP/p2-run"
  _init_repo "$REPO"; mkdir -p "$RUN"
  local PLAN="$REPO/.koji/plans/feat.md"
  printf 'codex|high|high|inherit|one|auto\n' > "$RUN/duet-setup"

  # Capture tree for attempt 0, record a failing receipt then passing receipt on attempt 1.
  ( cd "$REPO" && "$KOJI/bin/koji-tree-snapshot" capture "$RUN/g-a0.tree" ) >/dev/null
  "$KOJI/bin/koji-run-record" receipt "$RUN" core --attempt 0 --tree "$RUN/g-a0.tree" \
    --cmd "pytest" --exit 1 --check unit >/dev/null
  local RC=0
  "$KOJI/bin/koji-run-record" gate-check "$RUN" core --attempt 0 --tree "$RUN/g-a0.tree" --require unit >/dev/null 2>&1 || RC=$?
  assert_exit 1 "$RC" "failed receipt does not satisfy gate-check"

  echo "fixed" >> "$REPO/src/app.txt"
  ( cd "$REPO" && "$KOJI/bin/koji-tree-snapshot" capture "$RUN/g-a1.tree" ) >/dev/null
  "$KOJI/bin/koji-run-record" receipt "$RUN" core --attempt 1 --tree "$RUN/g-a1.tree" \
    --cmd "pytest" --exit 0 --check unit --expected-tests --tests 12 >/dev/null
  RC=0
  "$KOJI/bin/koji-run-record" gate-check "$RUN" core --attempt 1 --tree "$RUN/g-a1.tree" --require unit >/dev/null 2>&1 || RC=$?
  assert_exit 0 "$RC" "passing receipt bound to attempt 1 + tree passes gate-check"
  # Stale tree must fail gate-check!
  RC=0
  "$KOJI/bin/koji-run-record" gate-check "$RUN" core --attempt 1 --tree "$RUN/g-a0.tree" --require unit >/dev/null 2>&1 || RC=$?
  assert_exit 1 "$RC" "receipt from tree a1 does not satisfy stale tree a0"
  # Failed attempt 0 receipt is preserved immutably alongside attempt 1!
  assert_eq "2" "$("$KOJI/bin/koji-py" -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$RUN/gate-core-receipts.json")" "both receipts retained immutably"

  # Immutable verdict history + pinned diff hash
  printf 'diff --git a/x b/x\n' > "$RUN/d.patch"
  printf '{"verdict":"FIX","high_consensus":[]}\n' > "$RUN/v.json"
  "$KOJI/bin/koji-run-record" verdict "$RUN" "$RUN/v.json" --tree "$RUN/g-a1.tree" --diff "$RUN/d.patch" --stage prelim >/dev/null
  printf '{"verdict":"PASS","high_consensus":[]}\n' > "$RUN/v.json"
  "$KOJI/bin/koji-run-record" verdict "$RUN" "$RUN/v.json" --tree "$RUN/g-a1.tree" --diff "$RUN/d.patch" --stage final >/dev/null
  assert_eq "2" "$(find "$RUN/verdict-history" -type f | wc -l | tr -d ' ')" "prelim and final verdicts both archived immutably"
  assert_file_contains "diff_sha256" "$RUN/v.json" "verdict pins diff_sha256"

  # Blocking gate: attended grant increments limit; unattended writes BLOCKED and Step 3c preserves it.
  "$KOJI/bin/koji-loop" start "$RUN" gate-core gate 1 >/dev/null
  "$KOJI/bin/koji-loop" next "$RUN" gate-core >/dev/null   # now at round 1 == limit 1
  RC=0; "$KOJI/bin/koji-loop" next "$RUN" gate-core >/dev/null 2>&1 || RC=$?
  assert_exit 1 "$RC" "at attempt cap before grant"
  "$KOJI/bin/koji-loop" grant "$RUN" gate-core >/dev/null
  local NR; NR="$("$KOJI/bin/koji-loop" next "$RUN" gate-core)"
  assert_eq "2" "$NR" "koji-loop grant unlocked attempt 2 cleanly"

  # Unattended BLOCKED preserved by real Step 3c Record block!
  printf 'BLOCKED (gate core)\n' > "$RUN/final-result"
  "$KOJI/bin/koji-loop" start "$RUN" final final 1 >/dev/null
  printf '[]\n' > "$RUN/final-open-1.json"
  : > "$RUN/gate-final-fixes-1-attempt-0.base"; : > "$RUN/final-fixes-1.unreviewed"   # step 3 marks a round whose review did not run
  _cut_block "$KOJI/duet-impl/SKILL.md" "preserved existing BLOCKED status" "$TMP/s3c.sh"
  RC=0
  ( export KOJI RUN_DIR="$RUN" PROJECT_ROOT="$REPO" CHOICE="" ; bash "$TMP/s3c.sh" ) > "$TMP/s3c.out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "$(cat "$TMP/s3c.out")"
  assert_file_contains "preserved existing BLOCKED status" "$TMP/s3c.out"
  assert_eq "BLOCKED (gate core)" "$(cat "$RUN/final-result")" "Step 3c never overwrites BLOCKED"

  # Blocking marker with regex punctuation (parentheses/brackets) detected cleanly by real cut Step 2b block! (Claude #1 + Codex H6)
  printf '\n<!-- gate: API (v2) blocking -->\n' >> "$PLAN"
  _cut_block "$KOJI/duet-impl/SKILL.md" "Literal match for explicit" "$TMP/s2b.sh"
  RC=0
  ( cd "$REPO" && env KOJI="$KOJI" KOJI_LEAD_FAMILY=claude RUN_DIR="$RUN" PLAN_FILE="$PLAN" \
      START_SHA="$(git -C "$REPO" rev-parse HEAD)" gate_name="API (v2)" bash "$TMP/s2b.sh" ) > "$TMP/s2b.out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "2b blocking detection: $(cat "$TMP/s2b.out")"
  local gid_api; gid_api="$(printf '%s' 'API (v2)' | tr -c 'A-Za-z0-9._-' '-')-$(printf '%s' 'API (v2)' | cksum | cut -d' ' -f1)"
  [ -f "$RUN/gate-${gid_api}.blocking" ] && _ok || _fail "blocking marker with parentheses was missed"

  # Step 2d PASS enforces gate-check when receipts exist: failed receipt blocks PASS! (Codex H5 + Claude #4)
  _cut_block "$KOJI/duet-impl/SKILL.md" "gate test/build receipt check failed" "$TMP/s2d.sh"
  "$KOJI/bin/koji-loop" start "$RUN" gate-recchk gate 1 >/dev/null
  ( cd "$REPO" && "$KOJI/bin/koji-tree-snapshot" capture "$RUN/gate-recchk-attempt-0.tree" ) >/dev/null
  printf '[]\n' > "$RUN/findings-recchk-attempt-0.json"
  printf '{"verdict":"PASS","high_consensus":[],"high_contested":[],"medium":[],"low":[],"reviewers":["agy"]}\n' > "$RUN/gate-recchk-attempt-0-verdict.json"
  printf 'agy\n' > "$RUN/gate-recchk-attempt-0-backend.txt"
  "$KOJI/bin/koji-run-record" receipt "$RUN" recchk --attempt 0 --tree "$RUN/gate-recchk-attempt-0.tree" \
    --check unit --cmd "pytest" --exit 1 >/dev/null
  RC=0
  ( cd "$REPO" && env KOJI="$KOJI" KOJI_LEAD_FAMILY=claude PROJECT_ROOT="$REPO" RUN_DIR="$RUN" \
      gate_id=recchk gate_name=recchk SEGMENT_START_SHA="$(git -C "$REPO" rev-parse HEAD)" bash "$TMP/s2d.sh" ) > "$TMP/s2d.out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "2d ran cleanly: $(cat "$TMP/s2d.out")"
  assert_file_contains "gate test/build receipt check failed" "$TMP/s2d.out" "failed receipt blocked PASS"
  assert_file_not_contains "Gate recchk: PASS" "$TMP/s2d.out" "must not print PASS when receipt failed"
}

# --- Pillar 3: Real cut Step 2c setup & dispatch/collection replay invariants -
test_e2e_replay_invariants_through_real_skill_blocks() {
  local REPO="$TMP/p3-repo" FAKE="$TMP/p3-fake" RUN="$TMP/p3-run" AGYD="$TMP/p3-agy"
  _init_repo "$REPO"; _mk_fake_clis "$FAKE"; mkdir -p "$RUN" "$AGYD"
  printf 'codex|high|high|inherit|one|auto\n' > "$RUN/duet-setup"
  printf '# Gate core\nStep 1.\n' > "$RUN/gate-core-phase.md"
  echo "work" >> "$REPO/src/app.txt"
  local START_SHA; START_SHA="$(git -C "$REPO" rev-parse HEAD)"

  _cut_block "$KOJI/duet-impl/SKILL.md" 'koji-gate-prompt "$RUN_DIR" "$gate_id"' "$TMP/s2c-setup.sh"
  _cut_block "$KOJI/duet-impl/SKILL.md" '--expect findings --leg "$LEG" --replay' "$TMP/s2c-disp.sh"
  _cut_block "$KOJI/duet-impl/SKILL.md" 'the dispatch block never recorded a status' "$TMP/s2c-coll.sh"

  # 1. Run Step 2c setup + outside dispatch -> agy stream called once (counter == 1).
  local RC=0
  ( cd "$REPO" && env -i PATH="$FAKE:$(_clean_sys_path)" HOME="$TMP/h" KOJI_STATE_DIR="$TMP/state" \
      KOJI="$KOJI" KOJI_LEAD_FAMILY=claude PROJECT_ROOT="$REPO" RUN_DIR="$RUN" \
      gate_id=core gate_name=core SEGMENT_START_SHA="$START_SHA" \
      bash "$TMP/s2c-setup.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "2c setup: $(cat "$TMP/out")"

  RC=0
  ( cd "$REPO" && env -i PATH="$FAKE:$(_clean_sys_path)" HOME="$TMP/h" KOJI_STATE_DIR="$TMP/state" \
      KOJI="$KOJI" KOJI_LEAD_FAMILY=claude PROJECT_ROOT="$REPO" RUN_DIR="$RUN" \
      gate_id=core attempt=0 LEG=outside FAKE_AGY_DIR="$AGYD" FAKE_AGY_REPLY='[]' \
      bash "$TMP/s2c-disp.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "2c dispatch: $(cat "$TMP/out")"
  local CALLS1; CALLS1="$(wc -l < "$FAKE/calls.log" | tr -d ' ')"
  assert_eq "1" "$(wc -l < "$AGYD/stream.calls" | tr -d ' ')" "initial dispatch invoked agy stream once"

  # 2. Simulate crash after walk_done: true + dirty derived artifacts left behind.
  local X="$RUN/gate-core-attempt-0-outside"
  rm -f "$X.exit" "$X.raw" "$X.provider"
  printf '[{"stale":true}]\n' > "$RUN/findings-core-attempt-0-agy.json"
  printf '{"verdict":"STALE"}\n' > "$RUN/gate-core-attempt-0-verdict.json"
  printf 'agy\n' > "$RUN/gate-core-attempt-0-cross.legs"
  : > "$X.unavailable"
  : > "$X.retried"

  # 3. Re-run Step 2c setup: MUST delete derived slots/verdicts/legs/.unavailable/.retried
  #    and PRESERVE *.provider.dispatch.json + *.provider.1.agy.*!
  RC=0
  ( cd "$REPO" && env -i PATH="$FAKE:$(_clean_sys_path)" HOME="$TMP/h" KOJI_STATE_DIR="$TMP/state" \
      KOJI="$KOJI" KOJI_LEAD_FAMILY=claude PROJECT_ROOT="$REPO" RUN_DIR="$RUN" \
      gate_id=core gate_name=core SEGMENT_START_SHA="$START_SHA" \
      bash "$TMP/s2c-setup.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "2c re-entry setup: $(cat "$TMP/out")"
  [ ! -e "$RUN/findings-core-attempt-0-agy.json" ] && _ok || _fail "stale slot not deleted"
  [ ! -e "$RUN/gate-core-attempt-0-verdict.json" ] && _ok || _fail "stale verdict not deleted"
  [ ! -e "$RUN/gate-core-attempt-0-cross.legs" ] && _ok || _fail "stale cross.legs not deleted"
  [ ! -e "$X.unavailable" ] && _ok || _fail "stale .unavailable not deleted"
  [ ! -e "$X.retried" ] && _ok || _fail "stale .retried not deleted"
  [ -f "$X.provider.dispatch.json" ] && _ok || _fail "dispatch journal was deleted by 2c setup"
  [ -f "$X.provider.1.agy.exit" ] && _ok || _fail "durable attempt .exit was deleted by 2c setup"

  # 4. Re-run Step 2c dispatch -> replays with ZERO CLI calls (total & stream counters unchanged)!
  RC=0
  ( cd "$REPO" && env -i PATH="$FAKE:$(_clean_sys_path)" HOME="$TMP/h" KOJI_STATE_DIR="$TMP/state" \
      KOJI="$KOJI" KOJI_LEAD_FAMILY=claude PROJECT_ROOT="$REPO" RUN_DIR="$RUN" \
      gate_id=core attempt=0 LEG=outside FAKE_AGY_DIR="$AGYD" FAKE_AGY_REPLY='[]' \
      bash "$TMP/s2c-disp.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "2c replay dispatch: $(cat "$TMP/out")"
  assert_eq "$CALLS1" "$(wc -l < "$FAKE/calls.log" | tr -d ' ')" "replay made ZERO agy CLI invocations (even lookups)"
  assert_eq "1" "$(wc -l < "$AGYD/stream.calls" | tr -d ' ')" "replay stream counter == 1"
  assert_eq "0" "$(cat "$X.exit")" "real exit 0 written to .exit"

  # 5. Simulate mid-walk crash (walk_done: false) + missing .exit:
  #    collection arm exits 79 and NEVER writes 80 to .exit; dispatch falls back to fresh call (stream counter == 2).
  rm -f "$X.exit"
  "$KOJI/bin/koji-py" -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["walk_done"]=False; json.dump(d,open(p,"w"))' "$X.provider.dispatch.json"
  RC=0
  ( cd "$REPO" && env -i PATH="$FAKE:$(_clean_sys_path)" HOME="$TMP/h" KOJI_STATE_DIR="$TMP/state" \
      KOJI="$KOJI" KOJI_LEAD_FAMILY=claude PROJECT_ROOT="$REPO" RUN_DIR="$RUN" \
      gate_id=core gate_name=core attempt=0 LEG=outside \
      bash "$TMP/s2c-coll.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 79 "$RC" "collection fails closed (79) when walk_done=false"
  [ ! -e "$X.exit" ] && _ok || _fail "collection must NEVER write 80/81 into .exit"

  RC=0
  ( cd "$REPO" && env -i PATH="$FAKE:$(_clean_sys_path)" HOME="$TMP/h" KOJI_STATE_DIR="$TMP/state" \
      KOJI="$KOJI" KOJI_LEAD_FAMILY=claude PROJECT_ROOT="$REPO" RUN_DIR="$RUN" \
      gate_id=core attempt=0 LEG=outside FAKE_AGY_DIR="$AGYD" FAKE_AGY_REPLY='[]' \
      bash "$TMP/s2c-disp.sh" ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 0 "$RC" "dispatch falls back cleanly from 80 to fresh call"
  assert_eq "2" "$(wc -l < "$AGYD/stream.calls" | tr -d ' ')" "fresh fallback ran agy stream a second time"
  assert_eq "0" "$(cat "$X.exit")" "fresh fallback wrote real exit 0 to .exit"
}

# --- Pillar 4: _resolve_kind escape + pending-checks + audit + keep + prune ---
test_e2e_pending_checks_audit_and_keep_prune_lifecycle() {
  local REPO="$TMP/p4-repo" RUN="$TMP/p4-run" REV="$TMP/p4-rev"
  _init_repo "$REPO"; mkdir -p "$RUN" "$REV"
  printf '0.17.0\n' > "$REPO/VERSION"
  # Note: .koji/research intentionally does NOT exist (tests _resolve_kind escape fix!)
  local RC=0
  ( cd "$REPO" && "$KOJI/bin/koji-plans-research" --get "$REPO/VERSION" ) >/dev/null 2>&1 || RC=$?
  [ "$RC" -ne 0 ] && _ok || _fail "_resolve_kind accepted VERSION when RESEARCH_DIR was absent"

  # Feature branch with pending-checks: [smoke]
  ( cd "$REPO" && git checkout -q -b feat/p4 \
    && cat > .koji/plans/feat.md <<'EOF'
---
status: pending
origin-session: 2026-12-16
target: implementation
pending-checks: [smoke]
---
# Feature Plan
1. Ship app.
EOF
    printf 'v2\n' > src/app.txt
    git add -A && G commit -qm wip )
  local BASE_SHA; BASE_SHA="$(git -C "$REPO" rev-parse main)"

  # pending-checks blocks completed (exit 2) until --clear-check!
  RC=0
  ( cd "$REPO" && "$KOJI/bin/koji-plans-research" --set-status "$REPO/.koji/plans/feat.md" completed ) >/dev/null 2>&1 || RC=$?
  assert_exit 2 "$RC" "open pending-checks blocks completed"
  ( cd "$REPO" && "$KOJI/bin/koji-plans-research" --clear-check "$REPO/.koji/plans/feat.md" smoke ) >/dev/null
  ( cd "$REPO" && "$KOJI/bin/koji-plans-research" --set-status "$REPO/.koji/plans/feat.md" completed ) >/dev/null
  assert_file_contains 'check-smoke: "PASS ' "$REPO/.koji/plans/feat.md" "check cleared via scalar"
  assert_file_contains "status: completed" "$REPO/.koji/plans/feat.md" "plan marked completed after check cleared"

  # Backend-aware promise audit prompt: Claude gets paths, Codex gets inline frozen plan + diff.
  cp "$REPO/.koji/plans/feat.md" "$RUN/plan.frozen.md"
  git -C "$REPO" diff "$BASE_SHA" > "$RUN/final-diff.patch"
  ( cd "$REPO" && "$KOJI/bin/koji-tree-snapshot" capture "$RUN/audit.tree" ) >/dev/null
  local RUN_ABS; RUN_ABS="$("$KOJI/bin/koji-py" -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$RUN")"
  local CLAUDE_P CODEX_P
  CLAUDE_P="$(env -i PATH="$(_clean_sys_path)" KOJI_STATE_DIR="$TMP/state" KOJI_LEAD_FAMILY=claude \
    "$KOJI/bin/koji-run-record" audit-prompt "$RUN")"
  assert_contains "PLAN FILE PATH: $RUN_ABS/plan.frozen.md" "$CLAUDE_P" "Claude lead gets paths"
  assert_contains "DIFF FILE PATH: $RUN_ABS/final-diff.patch" "$CLAUDE_P" "Claude lead gets diff path"
  CODEX_P="$(env -i PATH="$(_clean_sys_path)" KOJI_STATE_DIR="$TMP/state" CODEX_THREAD_ID=t1 \
    "$KOJI/bin/koji-run-record" audit-prompt "$RUN")"
  assert_contains "1. Ship app." "$CODEX_P" "Codex lead gets inlined plan"
  assert_contains "+v2" "$CODEX_P" "Codex lead gets inlined diff"

  # Immutable promise-audit.orig.json + staleness detection after post-audit edit!
  printf '[{"promise":"Ship app","plan_location":"1","evidence":"src/app.txt:1","confidence":"high"}]\n' > "$RUN/promise-audit.json"
  printf 'codex|high|high|inherit|one|auto\n' > "$RUN/duet-setup"
  ( cd "$REPO" && "$KOJI/bin/koji-run-record" start "$RUN" --skill duet-impl --plan .koji/plans/feat.md --base "$BASE_SHA" --branch feat/p4 --setup "$RUN/duet-setup" ) >/dev/null
  "$KOJI/bin/koji-run-record" audit "$RUN" "$RUN/promise-audit.json" --tree "$RUN/audit.tree" --diff "$RUN/final-diff.patch" >/dev/null
  [ -f "$RUN/promise-audit.orig.json" ] && _ok || _fail "promise-audit.orig.json saved"
  local ST1 ST2
  ST1="$(cd "$REPO" && "$KOJI/bin/koji-run-record" audit-stale "$RUN" --base "$BASE_SHA")"
  assert_eq "fresh" "$ST1" "audit is fresh before arbiter edit"
  printf 'v2-arbiter\n' > "$REPO/src/app.txt"
  ST2="$(cd "$REPO" && "$KOJI/bin/koji-run-record" audit-stale "$RUN" --base "$BASE_SHA")"
  assert_eq "stale" "$ST2" "audit detected as stale after post-audit edit"
  assert_file_not_contains "v2-arbiter" "$RUN/final-diff.patch" "final-diff.patch stayed immutable"

  # Finish + both-dir keep + prune stays off on unmerged feature branch, retires after merge to main!
  ( cd "$REPO" && git add -A && G commit -qm "arbiter + complete" )
  ( cd "$REPO" && "$KOJI/bin/koji-tree-snapshot" capture "$RUN/final.tree" ) >/dev/null
  printf 'PASS\n' > "$RUN/final-result"
  printf '{"verdict":"PASS"}\n' > "$REV/verdict.json"
  ( cd "$REPO" && "$KOJI/bin/koji-run-record" finish "$RUN" --result PASS --tree "$RUN/final.tree" --base "$BASE_SHA" ) >/dev/null
  local KEPT
  KEPT="$(cd "$REPO" && "$KOJI/bin/koji-run-keep" "$RUN" feat --review-dir "$REV")"
  [ -f "$REPO/$KEPT/.koji-keep-complete" ] && [ -f "$REPO/$KEPT/review/verdict.json" ] && _ok || _fail "both-dir keep failed"

  # Still on feature branch (not merged to main): prune keeps it!
  local POUT
  POUT="$(cd "$REPO" && "$KOJI/bin/koji-run-keep" prune --apply)"
  assert_contains "retired 0" "$POUT" "unmerged feature run is not retired"
  [ -d "$REPO/$KEPT" ] && _ok || _fail "unmerged run dir disappeared"

  # Merge feature branch into main: list-only prune reports 1 ready, --apply retires it!
  ( cd "$REPO" && git checkout -q main && G merge -q --no-ff feat/p4 -m "merge feat/p4" )
  POUT="$(cd "$REPO" && "$KOJI/bin/koji-run-keep" prune)"
  assert_contains "1 completed+merged run(s) ready to retire" "$POUT" "merged run listed as eligible"
  [ -d "$REPO/$KEPT" ] && _ok || _fail "list-only prune deleted kept dir"
  POUT="$(cd "$REPO" && "$KOJI/bin/koji-run-keep" prune --apply)"
  assert_contains "retired 1" "$POUT" "prune --apply retired merged run"
  [ ! -e "$REPO/$KEPT" ] && _ok || _fail "retired kept dir still exists"
}
