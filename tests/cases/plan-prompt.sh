#!/usr/bin/env bash
# tests/cases/plan-prompt.sh — bin/koji-plan-prompt deterministic prompt builder
# for /duet-plan reviewer and step-back rounds (modes: main, second, lead, gate, stepback).

PP="$KOJI/bin/koji-plan-prompt"
export KOJI_STATE_DIR="$TMP/state"

_setup_run() {
  R="$TMP/run"; rm -rf "$R" "$TMP/proj"; mkdir -p "$R/outside2" "$TMP/proj"
  printf 'Add OAuth login flow\n' > "$R/topic.txt"
  printf '### Round 1 responses\n- Kept JWT refresh short.\n' > "$R/ledger.md"
  printf '# Plan v1\n\nStep 1: auth.\n\nVERDICT: AGREE\n' > "$R/round-1-claude.md"
  printf '# Plan v2\n\nStep 1: auth.\nStep 2: token.\n\nVERDICT: AGREE\n' > "$R/round-2-claude.md"
  printf 'Outside critique r1.\n\nVERDICT: PARTIAL: add tests\n' > "$R/round-1-critique.md"
  printf 'Lead critique r1.\n\nVERDICT: PARTIAL: tighten scope\n' > "$R/round-1-claude-critique.md"
  printf 'Second outside critique r1.\n\nVERDICT: PARTIAL: add metrics\n' > "$R/outside2/round-1.md"
  printf 'codex\n' > "$R/round-1-backend.txt"
  printf 'codex\n' > "$R/round-2-backend.txt"
}

_pp() {
  RC=0
  ( env -u ANTIGRAVITY_CONVERSATION_ID -u CODEX_THREAD_ID KOJI_LEAD_FAMILY=claude \
    "$PP" "$@" ) > "$TMP/out" 2>"$TMP/err" || RC=$?
}

test_native_windows_asks_the_lead_through_bash() {
  _setup_run
  "$KOJI/bin/koji-py" - "$PP" "$R" <<'PY'
import ntpath, runpy, sys
from types import SimpleNamespace
from unittest.mock import patch
pp = runpy.run_path(sys.argv[1])
ns = pp["main"].__globals__
ns["KOJI_BIN"] = r"C:\My Tools\koji\bin"
ns["os"] = SimpleNamespace(path=SimpleNamespace(join=ntpath.join, isdir=ns["os"].path.isdir, abspath=ns["os"].path.abspath), environ={})
ns["shutil"] = SimpleNamespace(which=lambda name: r"C:\Git\usr\bin\bash.exe")
calls = []
def windows(args, **kwargs):
    calls.append(args)
    return SimpleNamespace(returncode=1, stdout="", stderr="")
sys.argv = ["koji-plan-prompt", "main", sys.argv[2], "1"]
with patch.object(ns["subprocess"], "run", side_effect=windows):
    try: pp["main"]()
    except SystemExit: pass
assert calls[0] == [r"C:\Git\usr\bin\bash.exe", "C:/My Tools/koji/bin/koji-lead", "cli"], calls
PY
  assert_exit 0 $? "a native Python cannot start koji-lead itself"
}

test_main_mode_round1_is_cold_and_round2_follows_backend_matrix() {
  _setup_run
  _pp main "$R" 1 --project-root "$TMP/proj"
  assert_exit 0 "$RC" "$(cat "$TMP/err")"
  assert_file_contains "TOPIC: Add OAuth login flow" "$TMP/out"
  assert_file_contains "REPOSITORY: $TMP/proj" "$TMP/out"
  assert_file_contains "Step 1: auth." "$TMP/out"
  assert_file_contains "(no prior critique)" "$TMP/out" "round 1 always has no prior"
  assert_file_contains "Kept JWT refresh short." "$TMP/out" "ledger included"
  assert_file_not_contains "You are a REVIEWER, not an implementer" "$TMP/out" "main mode has no read-only clause"

  # round 2 outside main after round 1 codex -> reads round-1-critique.md
  _pp main "$R" 2 --project-root "$TMP/proj"
  assert_exit 0 "$RC"
  assert_file_contains "Outside critique r1." "$TMP/out" "same outside family prior"
  assert_file_not_contains "Lead critique r1." "$TMP/out"

  # A replacement gets the actual prior slot with its author, never a stale archive.
  local prev
  for prev in claude codex-quota-substituted codex-error-substituted both:codex-unavailable; do
    printf '%s\n' "$prev" > "$R/round-1-backend.txt"
    _pp main "$R" 2 --project-root "$TMP/proj"
    assert_exit 0 "$RC" "prev=$prev"
    assert_file_contains "Round 1 (Claude)" "$TMP/out" "substitute identified"
    assert_file_contains "Outside critique r1." "$TMP/out" "prior slot survives provider change"
    assert_file_not_contains "Lead critique r1." "$TMP/out" "ignore stale archive"
  done
  printf 'both:unavailable\n' > "$R/round-1-backend.txt"
  _pp main "$R" 2 --project-root "$TMP/proj"
  assert_file_contains "(no prior critique)" "$TMP/out" "no reviewer answered"

  # round 2 outside main after both / both:claude-unavailable / claude+lock-gate -> reads slot
  for prev in both both:claude-unavailable claude+lock-gate; do
    printf '%s\n' "$prev" > "$R/round-1-backend.txt"
    _pp main "$R" 2 --project-root "$TMP/proj"
    assert_exit 0 "$RC" "prev=$prev"
    assert_file_contains "Outside critique r1." "$TMP/out" "outside main inherits outside slot from prev=$prev"
  done

  # round 2 lead-only main (cur_be=claude) reads lead family prior
  printf 'claude\n' > "$R/round-2-backend.txt"
  printf 'both\n' > "$R/round-1-backend.txt"
  _pp main "$R" 2 --project-root "$TMP/proj"
  assert_exit 0 "$RC"
  assert_file_contains "Lead critique r1." "$TMP/out" "lead main after both reads lead archive"

  printf 'claude+lock-gate\n' > "$R/round-1-backend.txt"
  _pp main "$R" 2 --project-root "$TMP/proj"
  assert_exit 0 "$RC"
  assert_file_contains "Lead critique r1." "$TMP/out" "lead main after lock-gate reads archived lead critique"

  printf 'codex\n' > "$R/round-1-backend.txt"
  _pp main "$R" 2 --project-root "$TMP/proj"
  assert_exit 0 "$RC"
  assert_file_contains "Outside critique r1." "$TMP/out" "outside critique survives lead substitution"
  printf 'agy high — ok\n' > "$R/round-1-critique.md.provider"
  printf 'codex\n' > "$R/round-2-backend.txt"
  _pp main "$R" 2 --project-root "$TMP/proj"
  assert_file_contains "Round 1 (agy)" "$TMP/out" "outside provider named when a different CLI may reply"
}

test_second_mode_honors_counted_pair_barrier_and_cold_lock_gate() {
  _setup_run
  # Without pair.txt -> cold
  _pp second "$R" 2 --project-root "$TMP/proj"
  assert_exit 0 "$RC"
  assert_file_contains "(no prior critique)" "$TMP/out" "no pair record -> cold"
  assert_file_not_contains "Second outside critique r1." "$TMP/out"

  # skipped -> cold
  printf 'skipped — timeout\n' > "$R/round-1-pair.txt"
  _pp second "$R" 2 --project-root "$TMP/proj"
  assert_exit 0 "$RC"
  assert_file_contains "(no prior critique)" "$TMP/out" "skipped pair -> cold"

  # counted -> includes outside2/round-1.md
  printf 'counted codex\n' > "$R/round-1-pair.txt"
  _pp second "$R" 2 --project-root "$TMP/proj"
  assert_exit 0 "$RC"
  assert_file_contains "Second outside critique r1." "$TMP/out" "counted pair -> includes prior"
  assert_file_not_contains "Outside critique r1." "$TMP/out"

  # At lock gate (*+lock-gate in round-2-backend.txt), BOTH main and second are cold!
  printf 'claude+lock-gate\n' > "$R/round-2-backend.txt"
  _pp second "$R" 2 --project-root "$TMP/proj"
  assert_exit 0 "$RC"
  assert_file_contains "(no prior critique)" "$TMP/out" "second is cold at lock gate"
  assert_file_not_contains "Second outside critique r1." "$TMP/out"

  _pp main "$R" 2 --project-root "$TMP/proj"
  assert_exit 0 "$RC"
  assert_file_contains "(no prior critique)" "$TMP/out" "main is cold at lock gate"
  assert_file_not_contains "Outside critique r1." "$TMP/out"

  # Explicit gate mode is always cold even when round-2-backend.txt is codex
  printf 'codex\n' > "$R/round-2-backend.txt"
  _pp gate "$R" 2 --project-root "$TMP/proj"
  assert_exit 0 "$RC"
  assert_file_contains "(no prior critique)" "$TMP/out" "explicit gate mode always cold"
}

test_lead_and_stepback_modes_append_readonly_clause_and_exact_critiques() {
  _setup_run
  printf 'both\n' > "$R/round-1-backend.txt"
  printf 'both\n' > "$R/round-2-backend.txt"
  _pp lead "$R" 2 --project-root "$TMP/proj"
  assert_exit 0 "$RC"
  assert_file_contains "Lead critique r1." "$TMP/out"
  assert_eq "You are a REVIEWER, not an implementer." "$(tail -n1 "$TMP/out" | cut -c1-39)" "lead mode ends with the read-only clause, not with a warning"

  # stepback on round 2 (reads round 1 draft + critiques): both + counted pair -> all 3 critiques
  printf 'counted codex\n' > "$R/round-1-pair.txt"
  _pp stepback "$R" 2 --project-root "$TMP/proj" --out "$R/stepback.prompt"
  assert_exit 0 "$RC"
  assert_file_contains "Step 1: auth." "$R/stepback.prompt" "stepback reads round-(N-1) draft"
  assert_file_contains "Outside critique r1." "$R/stepback.prompt"
  assert_file_contains "Lead critique r1." "$R/stepback.prompt" "included under prev=both"
  assert_file_contains "Second outside critique r1." "$R/stepback.prompt" "included under counted pair"
  assert_eq "You are a REVIEWER, not an implementer." "$(tail -n1 "$R/stepback.prompt" | cut -c1-39)" "stepback ends with it too"
  # A heading whose clause was deleted must not borrow the next quote in its section.
  rm -rf "$TMP/k"; mkdir -p "$TMP/k/references" "$TMP/k/duet-plan"; cp -R "$KOJI/bin" "$TMP/k/bin"; cp -R "$KOJI/duet-plan/references" "$TMP/k/duet-plan/"
  sed '/^> You are a REVIEWER/d' "$KOJI/references/reviewer-backend.md" > "$TMP/k/references/reviewer-backend.md"
  local real="$PP"; PP="$TMP/k/bin/koji-plan-prompt"; _pp lead "$R" 2 --project-root "$TMP/proj"; PP="$real"
  assert_exit 79 "$RC" "no clause under its heading"; assert_file_contains "no quote under" "$TMP/err"

  # stepback when prev=both:codex-unavailable must NOT duplicate lead critique (slot already holds it)
  printf 'both:codex-unavailable\n' > "$R/round-1-backend.txt"
  rm -f "$R/round-1-pair.txt"
  _pp stepback "$R" 2 --project-root "$TMP/proj"
  assert_exit 0 "$RC"
  assert_file_not_contains "Lead critique r1." "$TMP/out" "no duplicate lead archive on both:codex-unavailable"
  assert_file_not_contains "Second outside critique r1." "$TMP/out"
}

test_literal_placeholders_in_plan_and_critique_are_preserved_verbatim() {
  _setup_run
  cat > "$R/round-2-claude.md" <<'EOF'
# Plan quoting template tokens

This plan documents `{prior_critique_or_empty}`, `{settled_points}`, and `{unknown_brace_token}`.

VERDICT: AGREE
EOF
  printf 'Critique also quotes `{lead_plan}` and `{bogus_var}`.\nVERDICT: PARTIAL: ok\n' > "$R/round-1-critique.md"
  _pp main "$R" 2 --project-root "$TMP/proj"
  assert_exit 0 "$RC" "$(cat "$TMP/err")"
  assert_file_contains 'documents `{prior_critique_or_empty}`, `{settled_points}`, and `{unknown_brace_token}`' "$TMP/out"
  assert_file_contains 'Critique also quotes `{lead_plan}` and `{bogus_var}`.' "$TMP/out"
}

test_unknown_template_placeholder_and_missing_inputs_exit_79() {
  _setup_run
  # Unknown placeholder in template itself -> exit 79
  cat > "$TMP/bad-tpl.md" <<'EOF'
## REVIEWER — bad

```
TOPIC: {topic}
BROKEN: {not_a_real_token}
```
EOF
  _pp main "$R" 1 --project-root "$TMP/proj" --templates "$TMP/bad-tpl.md"
  assert_exit 79 "$RC" "unknown template token exits 79"
  assert_file_contains "unrecognized template placeholder" "$TMP/err"

  # Placeholder with digits or uppercase fails closed too (Codex L5)
  cat > "$TMP/bad-tpl2.md" <<'EOF'
## REVIEWER — bad2

```
TOPIC: {topic}
BROKEN: {lead_plan2}
```
EOF
  _pp main "$R" 1 --project-root "$TMP/proj" --templates "$TMP/bad-tpl2.md"
  assert_exit 79 "$RC" "alphanumeric unknown token {lead_plan2} exits 79"

  # Missing topic.txt -> exit 79
  rm -f "$R/topic.txt"
  _pp main "$R" 1 --project-root "$TMP/proj"
  assert_exit 79 "$RC" "missing topic exits 79"

  # Missing draft -> exit 79
  _setup_run
  rm -f "$R/round-1-claude.md"
  _pp main "$R" 1 --project-root "$TMP/proj"
  assert_exit 79 "$RC" "missing draft exits 79"

  # stepback on round 1 -> exit 79
  _setup_run
  _pp stepback "$R" 1 --project-root "$TMP/proj"
  assert_exit 79 "$RC" "stepback round 1 exits 79"

  # stepback with zero critique files -> exit 79
  rm -f "$R/round-1-critique.md" "$R/round-1-claude-critique.md" "$R/outside2/round-1.md"
  _pp stepback "$R" 2 --project-root "$TMP/proj"
  assert_exit 79 "$RC" "stepback with no critiques exits 79"
}
