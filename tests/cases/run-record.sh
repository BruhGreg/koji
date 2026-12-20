#!/usr/bin/env bash
# tests/cases/run-record.sh — bin/koji-run-record (R1, R2, R3, R6, I5, I7).

RR="$KOJI/bin/koji-run-record"
SNAP="$KOJI/bin/koji-tree-snapshot"

_mk_repo() {
  local d="$TMP/repo-$1"
  mkdir -p "$d/docs/plans" "$d/docs/research"
  (
    cd "$d" || exit 1
    git init -q
    printf 'hello\n' > a.txt
    cat > docs/plans/demo.md <<'EOF'
---
status: in-progress
author-families:
  - claude@BASE_PLACEHOLDER
---
# Demo plan
Promise: emit `ok_code` when ready.
EOF
    git add .
    git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm init
    local sha; sha="$(git rev-parse HEAD)"
    sed "s/BASE_PLACEHOLDER/$sha/" docs/plans/demo.md > docs/plans/demo.md.tmp
    mv docs/plans/demo.md.tmp docs/plans/demo.md
    git add docs/plans/demo.md
    git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm "pin base"
  )
  printf '%s\n' "$d"
}

_fake_bin() {
  local d="$TMP/fbin"
  mkdir -p "$d"
  for c in agy codex claude; do
    printf '#!/bin/sh\nexit 0\n' > "$d/$c"
    chmod +x "$d/$c"
  done
  printf '%s:%s' "$d" "$(_clean_sys_path)"
}

test_start_writes_record_summary_and_exclude_families() {
  local d; d="$(_mk_repo start)"
  local sha; sha="$(git -C "$d" rev-parse HEAD^)"
  local run="$TMP/run-start"; mkdir -p "$run"
  printf 'codex|xhigh|high|opus|both|auto\n' > "$run/duet-setup"
  printf 'codex|max|max|opus|both|agy:high\n' > "$run/duet-setup.final"
  local p; p="$(_fake_bin)"

  local out
  out="$(env CODEX_THREAD_ID=t PATH="$p" "$RR" start "$run" \
    --skill duet-impl --plan docs/plans/demo.md --base "$sha" \
    --setup "$run/duet-setup" --setup-source saved \
    --final-setup "$run/duet-setup.final" --final-source override \
    --worktree "$d")"
  assert_contains "setup: saved" "$out" "summary names setup source"
  assert_contains "final:" "$out" "summary names final override"
  assert_contains "excluded prior authors: claude" "$out" "summary names excluded prior author"
  [ -f "$run/exclude-families" ] && _ok || _fail "exclude-families written"
  assert_file_contains "claude" "$run/exclude-families" "claude excluded for Codex resume"

  # Under Codex with claude excluded, gate-legs must drop claude (fallback to outside, not pinned claude).
  local chk
  chk="$("$KOJI/bin/koji-py" -c '
import json, sys
r = json.load(open(sys.argv[1]))
assert r["lead"]["family"] == "gpt"
assert r["excluded_families"] == ["claude"]
assert r["setup"]["source"] == "saved"
assert r["setup"]["final_tuple"].startswith("codex|max|")
assert "claude" not in r["setup"]["gate_legs"]
print("ok")
' "$run/run-record.json")"
  assert_eq "ok" "$chk" "run-record.json schema & legs verified"
}

test_concurrent_updates_preserve_all_entries() {
  local d; d="$(_mk_repo conc)"
  local run="$TMP/run-conc"; mkdir -p "$run"
  ( cd "$d" && "$SNAP" capture "$run/g.tree" ) >/dev/null
  "$RR" start "$run" --skill duet-impl --worktree "$d" >/dev/null

  local i
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    "$RR" receipt "$run" g1 --attempt 1 --tree "$run/g.tree" --cmd "test-$i" --exit 0 --check "c$i" --tests "$i" >/dev/null &
  done
  wait

  local cnt
  cnt="$("$KOJI/bin/koji-py" -c '
import json, sys
r = json.load(open(sys.argv[1]))
g = json.load(open(sys.argv[2]))
assert len(r["receipts"]) == 12, len(r["receipts"])
assert len(g) == 12, len(g)
print("12")
' "$run/run-record.json" "$run/gate-g1-receipts.json")"
  assert_eq "12" "$cnt" "all 12 concurrent receipt writes preserved under file lock"
}

test_receipt_statuses_and_gate_check() {
  local d; d="$(_mk_repo rcpt)"
  local run="$TMP/run-rcpt"; mkdir -p "$run"
  ( cd "$d" && "$SNAP" capture "$run/a1.tree" ) >/dev/null
  "$RR" start "$run" --skill duet-impl --worktree "$d" >/dev/null

  # Failed command
  assert_contains "failed" "$("$RR" receipt "$run" g1 --attempt 1 --tree "$run/a1.tree" --cmd "make test" --exit 1 --check unit)"
  # Expected tests with missing count -> incomplete
  assert_contains "incomplete" "$("$RR" receipt "$run" g1 --attempt 1 --tree "$run/a1.tree" --cmd "pytest" --exit 0 --check unit --expected-tests)"
  # Zero tests -> incomplete
  assert_contains "incomplete" "$("$RR" receipt "$run" g1 --attempt 1 --tree "$run/a1.tree" --cmd "pytest" --exit 0 --check unit --tests 0)"
  # Required check skipped -> flagged
  assert_contains "flagged" "$("$RR" receipt "$run" g1 --attempt 1 --tree "$run/a1.tree" --cmd "go test" --exit 0 --check unit --tests 5 --required-skip TestOutsideMac)"

  local rc=0
  "$RR" gate-check "$run" g1 --attempt 1 --tree "$run/a1.tree" --require unit >/dev/null || rc=$?
  assert_exit 1 "$rc" "gate-check rejects flagged receipt"

  # Passing receipt on same attempt + tree clears gate-check
  assert_contains "passed" "$("$RR" receipt "$run" g1 --attempt 1 --tree "$run/a1.tree" --cmd "go test" --exit 0 --check unit --tests 5)"
  rc=0
  "$RR" gate-check "$run" g1 --attempt 1 --tree "$run/a1.tree" --require unit >/dev/null || rc=$?
  assert_exit 0 "$rc" "gate-check passes on matching attempt+tree"

  # Tree moves -> old receipt does NOT clear new tree
  printf 'edit\n' >> "$d/a.txt"
  ( cd "$d" && "$SNAP" capture "$run/a2.tree" ) >/dev/null
  rc=0
  "$RR" gate-check "$run" g1 --attempt 1 --tree "$run/a2.tree" --require unit >/dev/null || rc=$?
  assert_exit 1 "$rc" "gate-check rejects receipt from older tree"
}

test_gate_check_optional_and_the_checks_it_remembers() {
  local d run rc; d="$(_mk_repo opt)"; run="$TMP/run-opt"; mkdir -p "$run"
  ( cd "$d" && "$SNAP" capture "$run/t" ) >/dev/null
  _gc() { rc=0; OUT=$("$RR" gate-check "$run" "$@" --tree "$run/t" 2>&1) || rc=$?; }
  _rc() { "$RR" receipt "$run" "$1" --attempt "$2" --tree "$run/t" --check "$3" --cmd "make $3" --exit "$4" >/dev/null; }
  _gc g1 --attempt 0 --optional; assert_exit 0 "$rc" "no check at all is fine"; assert_eq "" "$OUT"
  _gc g1 --attempt 0; assert_exit 1 "$rc" "without --optional it is not"
  printf 'unit\n' > "$run/gate-g1-attempt-0.checks"
  _gc g1 --attempt 0 --optional; assert_exit 1 "$rc"; assert_contains "unit: missing" "$OUT" "a frozen check that never ran"
  _rc g1 0 unit 0; _rc g1 0 manual 1
  _gc g1 --attempt 0 --optional; assert_exit 1 "$rc"; assert_contains "manual: failed" "$OUT" "a check no one listed counts too"
  _gc g1 --attempt 1 --optional; assert_exit 1 "$rc"
  assert_contains "manual: missing" "$OUT" "a failed check is still owed by the next attempt"
  assert_contains "unit: missing" "$OUT" "so is a passed one: the fix changed the tree"
  _rc g1 1 manual 0; _rc g1 1 unit 0
  _gc g1 --attempt 1 --optional; assert_exit 0 "$rc" "$OUT"
  # Frozen, then interrupted before its receipt: the next attempt and the next final round still owe it.
  printf 'unit\n' > "$run/gate-g3-attempt-0.checks"; cp "$run/gate-g3-attempt-0.checks" "$run/gate-final-fixes-1-attempt-0.checks"
  _gc g3 --attempt 1 --optional; assert_exit 1 "$rc"; assert_contains "unit: missing" "$OUT"
  _gc final-fixes-2 --attempt 0 --optional; assert_exit 1 "$rc"; assert_contains "unit: missing" "$OUT"
  printf '{broken' > "$run/gate-g2-receipts.json"; cp "$run/gate-g2-receipts.json" "$run/gate-final-fixes-1-receipts.json"
  _gc g2 --attempt 0 --optional; assert_exit 1 "$rc" "an unreadable record is not a pass"
  _rc final-fixes-2 0 unit 0
  _gc final-fixes-2 --attempt 0 --optional; assert_exit 1 "$rc" "nor is an earlier round's"; assert_contains "cannot read the receipts" "$OUT"
  rc=0; _rc g2 0 unit 0 2>/dev/null || rc=$?; assert_exit 1 "$rc"; assert_eq '{broken' "$(cat "$run/gate-g2-receipts.json")" "and no new receipt replaces it"
}

test_gate_check_retires_a_listed_check_that_the_segment_no_longer_needs() {
  local d run rc; d="$(_mk_repo idle)"; run="$TMP/run-idle"; mkdir -p "$run"
  ( cd "$d" && "$SNAP" capture "$run/t" ) >/dev/null
  _gc() { rc=0; OUT=$("$RR" gate-check "$run" "$@" --tree "$run/t" 2>&1) || rc=$?; }
  _rc() { "$RR" receipt "$run" "$1" --attempt "$2" --tree "$run/t" --check "$3" --cmd "make $3" --exit "$4" ${5:-} >/dev/null; }
  printf 'web\n' > "$run/gate-g1-attempt-0.checks"; printf 'docs\n' > "$run/gate-g1-attempt-0.idle"; _rc g1 0 web 1 --listed; _rc g1 0 own 0
  : > "$run/gate-g1-attempt-1.checks"
  _gc g1 --attempt 1 --optional; assert_contains "web: missing" "$OUT" "no list any more: it stays owed"
  printf 'web\ndocs\n' > "$run/gate-g1-attempt-1.idle"
  _gc g1 --attempt 1 --optional; assert_not_contains "web" "$OUT" "its files are as they were"; assert_contains "own: missing" "$OUT" "a check that no list chose never retires"
  _rc g1 1 own 0; _gc g1 --attempt 1 --optional; assert_exit 0 "$rc" "$OUT"
  # Run by hand on this tree, because the plan wants it, and failed.
  _rc g1 1 web 2; _gc g1 --attempt 1 --optional; assert_exit 1 "$rc"; assert_contains "web: failed" "$OUT"
  # 2c again at the same attempt, after the files went back: the new list replaced the old one.
  _rc g4 0 web 1 --listed; : > "$run/gate-g4-attempt-0.checks"; printf 'web\n' > "$run/gate-g4-attempt-0.idle"
  _gc g4 --attempt 0 --optional; assert_exit 0 "$rc" "$OUT"
  # The same name, chosen by hand in the earlier attempt (no .idle): the list cannot retire it.
  printf 'web\n' > "$run/gate-g2-attempt-0.checks"; _rc g2 0 web 1; cp "$run/gate-g1-attempt-1.idle" "$run/gate-g2-attempt-1.idle"
  _gc g2 --attempt 1 --optional; assert_exit 1 "$rc"; assert_contains "web: missing" "$OUT"
  # An earlier final fix round, as above.
  cp "$run/gate-g1-attempt-0.checks" "$run/gate-final-fixes-1-attempt-0.checks"; cp "$run/gate-g1-attempt-0.idle" "$run/gate-final-fixes-1-attempt-0.idle"
  _gc final-fixes-2 --attempt 0 --optional; assert_exit 1 "$rc"
  cp "$run/gate-g1-attempt-1.idle" "$run/gate-final-fixes-2-attempt-0.idle"
  _gc final-fixes-2 --attempt 0 --optional; assert_exit 0 "$rc" "$OUT"
}

test_gate_check_knows_a_v019_receipt_and_the_head_it_ran_on() {
  local d run rc; d="$(_mk_repo v019)"; run="$TMP/run-v019"; mkdir -p "$run"
  ( cd "$d" && "$SNAP" capture "$run/t" ) >/dev/null
  _gc() { rc=0; OUT=$("$RR" gate-check "$run" "$1" --attempt "$2" --tree "$run/$3" --optional 2>&1) || rc=$?; }
  _rc() { "$RR" receipt "$run" "$1" --attempt "$2" --tree "$run/t" --check "$3" --cmd "$4" --exit "$5" >/dev/null; }
  _v019() { python3 -c 'import json, sys; p = sys.argv[1]; r = json.load(open(p)); [x.pop("listed") for x in r]; json.dump(r, open(p, "w"))' "$run/gate-$1-receipts.json"; }
  _rc g1 0 gate-check "make test" 1; _v019 g1; _gc g1 0 t; assert_exit 1 "$rc"
  _gc g1 1 t; assert_contains "make test: missing" "$OUT" "owed under its command"; assert_not_contains "gate-check: missing" "$OUT"
  _rc g1 1 "make test" "make test" 0; _gc g1 1 t; assert_exit 0 "$rc" "$OUT"
  _rc g1 1 gate-check "make lint" 0; printf 'gate-check\n' > "$run/gate-g1-attempt-1.checks"; _gc g1 1 t; assert_exit 0 "$rc" "$OUT"
  _rc g2 0 gate-check "make test" 1; _v019 g2; _rc g2 1 gate-check "make lint" 0; _gc g2 1 t
  assert_exit 1 "$rc" "another command, named gate-check by hand, does not clear it"; assert_contains "make test: missing" "$OUT"
  # The same tree on another commit: the reviewers do not get this result, so it is no pass.
  git -C "$d" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m later
  ( cd "$d" && "$SNAP" capture "$run/t2" ) >/dev/null; _gc g1 1 t2; assert_exit 1 "$rc"; assert_contains "make test: missing" "$OUT"
}

test_attempts_prints_one_line_per_attempt() {
  local d run; d="$(_mk_repo att)"; run="$TMP/run-att"; mkdir -p "$run"
  ( cd "$d" && "$SNAP" capture "$run/t" ) >/dev/null
  "$RR" start "$run" --skill duet-impl --worktree "$d" >/dev/null
  _vd() { printf '%s' "$2" > "$run/v.json"; "$RR" verdict "$run" "$run/v.json" --gate "$1" --attempt 0 --tree "$run/t" >/dev/null; }
  _vd g1 '{"verdict":"REJECT","reviewers":["claude"],"yield":{"claude":{"raised":1}},"medium":[{"agreed_by":["claude"]}]}'
  touch -t 202001010000 "$run/t"
  _vd g1 '{"verdict":"PASS-WITH-NOTES","reviewers":["claude","codex"],"yield":{"claude":{"raised":2},"codex":{"raised":1}},"high_consensus":[{"agreed_by":["claude","codex"]}],"medium":[{"raised_by":["codex"],"agreed_by":["claude","codex"]}],"low":[{"agreed_by":["claude"]}]}'
  rm "$run/t"
  _vd g2 '{"verdict":"PASS","reviewers":["agy"],"yield":{"agy":{"raised":0}}}'
  OUT=$("$RR" attempts "$run")
  assert_eq 2 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "the confirm's verdict replaces the first one"
  assert_contains "g1 #0: PASS-WITH-NOTES · " "$OUT"
  assert_contains " min · claude 2 (1 alone), codex 1 (1 alone)" "$OUT" "a cross-review that agrees did not raise it"
  assert_contains "g2 #0: PASS · agy 0" "$OUT" "no tree: no time; one family: nothing to compare"
  assert_eq "" "$("$RR" attempts "$TMP")" "no record, no lines"
}

test_verdict_history_and_review_tree_autodiscovery() {
  local d; d="$(_mk_repo verd)"
  local run="$TMP/run-verd"; mkdir -p "$run"
  ( cd "$d" && "$SNAP" capture "$run/review.tree" ) >/dev/null
  printf 'diff --git a/a.txt b/a.txt\n' > "$run/diff.patch"
  printf '{"verdict":"CONTESTED","totals":{"high_contested":1}}\n' > "$run/verdict.json"
  "$RR" start "$run" --skill duet-review --worktree "$d" >/dev/null

  # First pass (Step 3 preliminary): reads review.tree from disk automatically
  "$RR" verdict "$run" "$run/verdict.json" --diff "$run/diff.patch" --stage prelim >/dev/null
  [ -f "$run/verdict-history/verdict.v1.json" ] && _ok || _fail "v1 history saved"

  # Second pass (Step 4c post-cross-review): preserves v1 immutably and creates v2
  printf '{"verdict":"PASS","totals":{"high_contested":0}}\n' > "$run/verdict.json"
  "$RR" verdict "$run" "$run/verdict.json" --diff "$run/diff.patch" --stage final >/dev/null
  [ -f "$run/verdict-history/verdict.v2.json" ] && _ok || _fail "v2 history saved"

  local chk
  chk="$("$KOJI/bin/koji-py" -c '
import json, sys
v1 = json.load(open(sys.argv[1]))
v2 = json.load(open(sys.argv[2]))
assert v1["verdict"] == "CONTESTED" and v1["verdict_version"] == "v1"
assert v2["verdict"] == "PASS" and v2["verdict_version"] == "v2"
assert v1["tree_sha"] == v2["tree_sha"] and len(v1["tree_sha"]) == 40
assert v1["diff_sha256"] == v2["diff_sha256"] and len(v1["diff_sha256"]) == 64
print("ok")
' "$run/verdict-history/verdict.v1.json" "$run/verdict-history/verdict.v2.json")"
  assert_eq "ok" "$chk" "v1 preserved immutably alongside v2 with tree+diff hashes"
}

test_audit_prompt_claude_path_vs_cli_inline_and_staleness() {
  local d; d="$(_mk_repo aud)"
  local run="$TMP/run-aud"; mkdir -p "$run"
  cp "$d/docs/plans/demo.md" "$run/plan.frozen.md"
  printf 'diff --git a/a.txt b/a.txt\n+ok_code\n' > "$run/final-diff.patch"
  ( cd "$d" && "$SNAP" capture "$run/audit.tree" ) >/dev/null
  "$RR" start "$run" --skill duet-impl --plan docs/plans/demo.md --worktree "$d" >/dev/null

  # Claude Code lead -> file paths
  local run_norm; run_norm="$("$KOJI/bin/koji-py" -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$run")"
  local p_claude="$run/audit-claude.prompt"
  "$RR" audit-prompt "$run" --out "$p_claude" >/dev/null
  assert_file_contains "PLAN FILE PATH: $run_norm/plan.frozen.md" "$p_claude" "Claude gets plan path"
  assert_file_contains "DIFF FILE PATH: $run_norm/final-diff.patch" "$p_claude" "Claude gets diff path"
  assert_file_contains "DIFF SHA-256:" "$p_claude" "Claude gets diff SHA-256"

  # Codex lead -> inline frozen inputs (no $RUN_DIR path)
  local p_codex="$run/audit-codex.prompt"
  env CODEX_THREAD_ID=t "$RR" audit-prompt "$run" --out "$p_codex" >/dev/null
  assert_file_contains "Promise: emit \`ok_code\` when ready." "$p_codex" "Codex gets inline frozen plan"
  assert_file_contains "+ok_code" "$p_codex" "Codex gets inline diff"
  assert_file_not_contains "PLAN FILE PATH:" "$p_codex" "Codex does not get RUN_DIR path"

  # Audit recording + orig preservation + staleness detection (including untracked file)
  printf '[{"promise":"emit ok_code","plan_location":"S1","evidence":"GAP","confidence":"high","notes":""}]\n' > "$run/promise-audit.json"
  assert_eq "1 1" "$("$RR" audit "$run" "$run/promise-audit.json" --diff "$run/final-diff.patch" --tree "$run/audit.tree" --phase 3a)"
  [ -f "$run/promise-audit.orig.json" ] && _ok || _fail "orig audit preserved"
  assert_eq "fresh" "$("$RR" audit-stale "$run" --root "$d")" "fresh before edits"

  printf 'untracked\n' > "$d/new-file.txt"
  local rc=0 stale_out=""
  stale_out="$("$RR" audit-stale "$run" --root "$d")" || rc=$?
  assert_exit 1 "$rc" "stale exits 1 after untracked change"
  assert_eq "stale" "$stale_out" "detects untracked file staleness"

  # Re-audit preserves orig gap count (1) while recording current (0)
  printf '[{"promise":"emit ok_code","plan_location":"S1","evidence":"a.txt:2","confidence":"high","notes":""}]\n' > "$run/promise-audit.json"
  assert_eq "1 0 orig:1" "$("$RR" audit "$run" "$run/promise-audit.json" --diff "$run/final-diff.patch" --phase 3c)"
}

test_finish_records_final_tree_and_touched_paths() {
  local d; d="$(_mk_repo fin)"
  local base; base="$(git -C "$d" rev-parse HEAD)"
  local run="$TMP/run-fin"; mkdir -p "$run"
  "$RR" start "$run" --skill duet-impl --plan docs/plans/demo.md --base "$base" --worktree "$d" >/dev/null
  printf 'changed\n' >> "$d/a.txt"
  printf 'added\n' > "$d/b.txt"
  printf 'PASS after 1 fix round(s)\n' > "$run/final-result"
  "$RR" finish "$run" --root "$d" >/dev/null

  local chk
  chk="$("$KOJI/bin/koji-py" -c '
import json, sys
r = json.load(open(sys.argv[1]))
assert r["final_result"] == "PASS after 1 fix round(s)"
assert len(r["final_tree"]) == 40
assert sorted(r["touched_paths"]) == ["a.txt", "b.txt"], r["touched_paths"]
print("ok")
' "$run/run-record.json")"
  assert_eq "ok" "$chk" "finish captures final_tree, touched_paths (tracked+untracked), and final_result"
}

test_review_regressions_negative_tests_stage_downgrade_and_fresh_finish() {
  local d; d="$(_mk_repo reg)"
  local base; base="$(git -C "$d" rev-parse HEAD)"
  local run="$TMP/run-reg"; mkdir -p "$run"
  ( cd "$d" && "$KOJI/bin/koji-tree-snapshot" capture "$run/t.tree" ) >/dev/null

  # 1. Negative --tests rejected (Codex M12)
  local rc=0
  "$RR" receipt "$run" g1 --attempt 0 --tree "$run/t.tree" --cmd "pytest" --exit 0 --expected-tests --tests -1 >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "negative --tests exits 2"

  # 2. Delayed prelim verdict cannot overwrite final verdict (Codex M4)
  printf '{"verdict":"PASS"}\n' > "$run/v.json"
  "$RR" verdict "$run" "$run/v.json" --stage final >/dev/null
  printf '{"verdict":"REJECT"}\n' > "$run/v.json"
  rc=0; "$RR" verdict "$run" "$run/v.json" --stage prelim >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" "stage downgrade prelim after final refused"

  # 3. finish captures fresh post-3c tree (ignoring stale final.tree) & preserves trailing-space filename (Codex H2, H3)
  ( cd "$d" && "$KOJI/bin/koji-tree-snapshot" capture "$run/final.tree" ) >/dev/null
  printf 'post-3c fix\n' > "$d/report "
  "$RR" start "$run" --skill duet-impl --plan docs/plans/demo.md --base "$base" --worktree "$d" >/dev/null
  "$RR" finish "$run" --root "$d" >/dev/null
  local chk
  chk="$("$KOJI/bin/koji-py" -c '
import json, sys
r = json.load(open(sys.argv[1]))
old_tree = open(sys.argv[2]).read().split()[0]
assert r["final_tree"] != old_tree, "finish must capture fresh post-3c tree"
assert "report " in r["touched_paths"], r["touched_paths"]
print("ok")
' "$run/run-record.json" "$run/final.tree")"
  assert_eq "ok" "$chk" "finish captures fresh tree and preserves trailing whitespace"
}

test_rechecks_link_a_fix_to_multiple_findings_across_trees() {
  local d run="$TMP/rechecks" n
  d=$(_mk_repo rechecks); mkdir "$run"
  "$RR" start "$run" --skill duet-impl --worktree "$d" >/dev/null
  for n in 1 2; do
    echo "$n" >> "$d/a.txt"
    (cd "$d" && "$SNAP" capture "$run/tree") >/dev/null
    "$RR" receipt "$run" g --attempt "$n" --tree "$run/tree" --cmd verify --exit 0 \
      --fix-id one --finding a.txt:1:bug --finding a.txt:2:race >/dev/null
    assert_exit 0 $?
  done
  python3 - "$run" <<'PY'
import json, sys
for path, key in (("gate-g-receipts.json", None), ("run-record.json", "receipts")):
    data = json.load(open(sys.argv[1]+"/"+path))
    rows = data[key] if key else data
    assert len({r["tree_sha"] for r in rows}) == 2
    assert all(r["fix_id"] == "one" and r["findings"] == ["a.txt:1:bug","a.txt:2:race"] for r in rows)
PY
  assert_exit 0 $? "test evidence remains tied to each revision"
  "$RR" receipt "$run" g --attempt 2 --tree "$run/tree" --cmd verify --exit 0 --fix-id orphan >/dev/null 2>&1
  assert_exit 2 $?
}

test_external_audit_staleness_survives_a_new_final_snapshot() {
  local d run="$TMP/run-outside" ep="$KOJI/bin/koji-extra-paths" file
  d="$(_mk_repo outside)"
  mkdir -p "$run"
  file="$(cd "$TMP" && pwd -P)/selected"
  echo "$file" > "$run/gate-first-extra-paths"
  ( cd "$d" && "$ep" start "$run/gate-first" && "$SNAP" capture "$run/audit.tree" >/dev/null )
  "$RR" start "$run" --skill duet-impl --plan docs/plans/demo.md --worktree "$d" >/dev/null
  echo 'audited version' > "$file"
  (cd "$d" && "$ep" final "$run")
  cp "$run/external.patch" "$run/final-diff.patch"
  echo '[]' > "$run/promise-audit.json"
  "$RR" audit "$run" "$run/promise-audit.json" --tree "$run/audit.tree" --diff "$run/final-diff.patch" >/dev/null
  assert_eq fresh "$("$RR" audit-stale "$run" --root "$d")" "original bytes"
  echo 'new version' > "$file"
  assert_eq stale "$("$RR" audit-stale "$run" --root "$d")" "file changed"
  (cd "$d" && "$ep" final "$run")
  cp "$run/external.patch" "$run/final-diff.patch"
  assert_eq stale "$("$RR" audit-stale "$run" --root "$d")" "refreshing final scope does not refresh the audit"
}
