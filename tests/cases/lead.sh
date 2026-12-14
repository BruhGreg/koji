#!/usr/bin/env bash
# tests/cases/lead.sh — koji under any lead (0.15.0): koji-lead, the guards,
# the family filter, koji-lead-exec routing, koji-source, and the lead-aware
# legs, fan-out and summary. Each case sets its own harness markers (run.sh
# clears them) and its own declaration store.

KL="$KOJI/bin/koji-lead"

# _lead <VAR=value…> -- <command…>: run with only the given markers set.
_lead() {
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u CODEX_SESSION_ID -u ANTIGRAVITY_CONVERSATION_ID \
    -u ANTIGRAVITY_TRAJECTORY_ID -u ANTIGRAVITY_ROOT_CONVERSATION_ID -u KOJI_LEAD_FAMILY \
    -u KOJI_ROLE -u KOJI_OUTSIDE_DEPTH KOJI_STATE_DIR="$TMP/state" ${envs[@]+"${envs[@]}"} "$@"
}

test_lead_resolution() {
  assert_eq "claude claude default" "$(_lead -- "$KL")" "no marker: Claude Code"
  assert_eq "codex gpt marker" "$(_lead CODEX_THREAD_ID=t1 -- "$KL")" "codex marker"
  assert_eq "codex gpt marker" "$(_lead CODEX_SANDBOX=seatbelt -- "$KL")" "codex sandbox marker"
  assert_eq "agy unknown none" "$(_lead ANTIGRAVITY_CONVERSATION_ID=c1 -- "$KL")" "agy, undeclared"
  assert_eq "env gpt env" "$(_lead KOJI_LEAD_FAMILY=gpt -- "$KL")" "ssh override"
  assert_eq "env unknown env" "$(_lead KOJI_LEAD_FAMILY=codex -- "$KL")" "a bad override is unknown, never Claude"
  assert_eq "Codex" "$(_lead CODEX_THREAD_ID=t1 -- "$KL" name)" "name"
}

test_markers_win_over_the_override_and_codex_is_always_gpt() {
  assert_eq "codex gpt marker" "$(_lead CODEX_THREAD_ID=t1 KOJI_LEAD_FAMILY=claude -- "$KL")" "override cannot relabel codex"
  _lead CODEX_THREAD_ID=t1 -- "$KL" set claude 2>/dev/null; assert_exit 2 $? "no declaration under codex"
  assert_eq "agy unknown none" "$(_lead ANTIGRAVITY_CONVERSATION_ID=c1 KOJI_LEAD_FAMILY=gemini -- "$KL")" "override cannot declare for agy"
}

test_agy_declaration_is_per_conversation() {
  _lead ANTIGRAVITY_CONVERSATION_ID=c1 ANTIGRAVITY_ROOT_CONVERSATION_ID=r1 -- "$KL" set gemini-4-neon-high 2>/dev/null
  assert_exit 0 $? "set"
  assert_eq "agy gemini declared" "$(_lead ANTIGRAVITY_CONVERSATION_ID=c9 ANTIGRAVITY_ROOT_CONVERSATION_ID=r1 -- "$KL")" "same root"
  assert_eq "gemini-4-neon-high" "$(_lead ANTIGRAVITY_CONVERSATION_ID=c9 ANTIGRAVITY_ROOT_CONVERSATION_ID=r1 -- "$KL" model)" "model kept"
  assert_eq "agy unknown none" "$(_lead ANTIGRAVITY_CONVERSATION_ID=c2 -- "$KL")" "another conversation"
  _lead -- "$KL" set gemini 2>/dev/null; assert_exit 2 $? "nothing to declare under Claude Code"
  _lead ANTIGRAVITY_CONVERSATION_ID=c1 -- "$KL" set some-model 2>/dev/null; assert_exit 2 $? "an unplaceable model"
}

test_family_of_is_strict() {
  local m want
  for m in gemini-4-neon:gemini gemini-pro-orchestrator-neon:unknown claude-opus-5-5:claude \
           claude-orchestrator:unknown gpt-5.2:gpt gpt-oss-120b:gpt o4-mini:gpt auto:unknown GPT:gpt; do
    want="${m##*:}"; m="${m%:*}"
    assert_eq "$want" "$("$KL" family-of "$m")" "family-of $m"
  done
}

test_session_id_follows_the_harness() {
  assert_eq "s1" "$(_lead CLAUDE_CODE_SESSION_ID=s1 -- "$KL" session)" "claude"
  assert_eq "t1" "$(env -u CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID=t1 "$KL" session)" "codex"
  assert_eq "r1" "$(env -u CLAUDE_CODE_SESSION_ID -u CODEX_THREAD_ID -u CODEX_SESSION_ID ANTIGRAVITY_ROOT_CONVERSATION_ID=r1 ANTIGRAVITY_CONVERSATION_ID=c1 "$KL" session)" "agy root"
}

test_guard_refuses_a_nested_review_and_an_undeclared_agy_lead() {
  local err
  err=$(printf 'x\n' | _lead CODEX_THREAD_ID=t KOJI_OUTSIDE_DEPTH=1 -- "$KOJI/bin/koji-agy-exec" 60 high "$TMP" 2>&1 >/dev/null)
  assert_exit 78 "$(printf 'x\n' | _lead CODEX_THREAD_ID=t KOJI_OUTSIDE_DEPTH=1 -- "$KOJI/bin/koji-agy-exec" 60 high "$TMP" >/dev/null 2>&1; echo $?)" "nested"
  assert_contains "KOJI_OUTSIDE_DEPTH" "$err" "names the reason"
  assert_exit 78 "$(_lead ANTIGRAVITY_CONVERSATION_ID=c1 -- "$KOJI/bin/koji-outside-preflight" >/dev/null 2>&1; echo $?)" "undeclared agy"
  assert_exit 78 "$(_lead ANTIGRAVITY_TRAJECTORY_ID=tr -- "$KOJI/bin/koji-outside-preflight" >/dev/null 2>&1; echo $?)" "trajectory marker"
}

test_codex_is_never_a_gpt_leads_outside_voice() {
  local rc
  printf 'x\n' | _lead CODEX_THREAD_ID=t -- "$KOJI/bin/koji-codex-exec" 60 high "$TMP" >/dev/null 2>&1; rc=$?
  assert_exit 78 "$rc" "codex adapter under a codex lead"
  mkdir -p "$TMP/rec"
  printf 'x\n' | _lead CODEX_THREAD_ID=t -- "$KOJI/bin/koji-outside-exec" 60 high "$TMP" "$TMP/rec/r" --expect prose --leg codex >/dev/null 2>&1; rc=$?
  assert_exit 78 "$rc" "a pinned codex"
  assert_contains "lead's own family" "$(cat "$TMP/rec/r")" "record says why"
}

test_available_and_preflight_drop_the_leads_own_cli() {
  local bin="$TMP/fakebin" err
  mkdir -p "$bin"; printf '#!/bin/sh\nexit 0\n' > "$bin/codex"; chmod +x "$bin/codex"
  _lead CODEX_THREAD_ID=t PATH="$bin:/usr/bin:/bin" -- "$KOJI/bin/koji-outside-exec" --available >/dev/null 2>&1
  assert_exit 1 $? "codex alone is no outside voice for a codex lead"
  assert_eq "codex" "$(_lead PATH="$bin:/usr/bin:/bin" -- "$KOJI/bin/koji-outside-exec" --available 2>/dev/null)" "but it is for Claude"
  err=$(_lead CODEX_THREAD_ID=t PATH="$bin:/usr/bin:/bin" -- "$KOJI/bin/koji-outside-preflight" 2>&1)
  assert_contains "lead: Codex (gpt)" "$err" "preflight names the lead"
  assert_contains "codex is the lead's own family" "$err" "and drops codex"
  err=$(_lead PATH="$bin:/usr/bin:/bin" -- "$KOJI/bin/koji-outside-preflight" 2>&1)
  assert_not_contains "lead:" "$err" "Claude output has no lead line"
}

test_lead_exec_routes_by_family() {
  local err
  err=$(printf 'x\n' | _lead -- "$KOJI/bin/koji-lead-exec" 60 inherit "$TMP" 2>&1);
  assert_contains "Agent tool" "$err" "Claude Code: 79"
  assert_exit 79 "$(printf 'x\n' | _lead -- "$KOJI/bin/koji-lead-exec" 60 inherit "$TMP" >/dev/null 2>&1; echo $?)" "rc"
  err=$(printf 'x\n' | _lead CODEX_THREAD_ID=t -- "$KOJI/bin/koji-lead-exec" 60 inherit /nonexistent-root 2>&1)
  assert_contains "koji-codex-exec" "$err" "gpt → codex adapter"
  assert_exit 78 "$(printf 'x\n' | _lead ANTIGRAVITY_CONVERSATION_ID=c -- "$KOJI/bin/koji-lead-exec" 60 high "$TMP" >/dev/null 2>&1; echo $?)" "undeclared agy"
}

test_child_env_drops_the_leads_identity() {
  local out
  out=$(bash -c '. "$1/bin/koji-dispatch-lib"; ANTIGRAVITY_CONVERSATION_ID=x KOJI_ROLE=lead KOJI_LEAD_FAMILY=gpt "${KOJI_CHILD_ENV[@]}" sh -c "echo \$KOJI_OUTSIDE_DEPTH/\${ANTIGRAVITY_CONVERSATION_ID:-}/\${KOJI_ROLE:-}/\${KOJI_LEAD_FAMILY:-}"' _ "$KOJI")
  assert_eq "1///" "$out"
}

test_backend_legs_and_fanout_follow_the_lead() {
  local B="$KOJI/bin/koji-duet-backend"
  printf 'both|xhigh|high|opus|both|codex:high+agy:high\n' > "$TMP/s1"
  printf 'both|xhigh|max|opus|both|codex+agy\n' > "$TMP/s2"
  printf 'both|xhigh|inherit|opus|one|auto\n' > "$TMP/s3"
  assert_eq "claude agy codex" "$(_lead -- "$B" gate-legs "$TMP/s1" 2>/dev/null | paste -sd' ' -)" "claude lead: both voices"
  assert_eq "claude outside" "$(_lead CODEX_THREAD_ID=t -- "$B" gate-legs "$TMP/s1" 2>/dev/null | paste -sd' ' -)" "codex lead: one voice"
  assert_eq "single" "$(_lead -- "$B" fanout "$TMP/s1" claude)" "claude lead ignores a codex entry for claude"
  assert_eq "high" "$(_lead CODEX_THREAD_ID=t -- "$B" fanout "$TMP/s1" claude)" "codex entry → the codex lead's review"
  assert_eq "max" "$(_lead CODEX_THREAD_ID=t -- "$B" fanout "$TMP/s2" claude)" "bare entry → the lead's effort"
  assert_eq "session" "$(_lead -- "$B" fanout "$TMP/s3" claude)" "auto+inherit under Claude"
  assert_eq "single" "$(_lead CODEX_THREAD_ID=t -- "$B" fanout "$TMP/s3" claude)" "no session check outside Claude Code"
}

test_summary_names_the_lead() {
  local S="$KOJI/bin/koji-duet-setup"
  assert_eq "both families · outside xhigh (agy + codex) · claude high/opus · fan-out agy:high+codex:high" \
    "$(_lead -- "$S" summary 'both|xhigh|high|opus|both|codex:high+agy:high')" "claude: unchanged"
  assert_eq "both families · outside xhigh (one voice: the lead is Codex) · codex lead high · fan-out codex:high" \
    "$(_lead CODEX_THREAD_ID=t -- "$S" summary 'both|xhigh|high|opus|both|codex:high+agy:high')" "codex lead"
  assert_eq "Codex only · outside xhigh · codex lead inherit · fan-out auto" \
    "$(_lead CODEX_THREAD_ID=t -- "$S" summary 'claude|xhigh|inherit|opus|one|auto')" "codex only"
}

test_plan_pair_pairs_nothing_under_a_gpt_lead() {
  local bin="$TMP/pp-bin" out rc
  mkdir -p "$bin" "$TMP/pp"; for c in agy codex; do printf '#!/bin/sh\nexit 0\n' > "$bin/$c"; chmod +x "$bin/$c"; done
  printf 'both|xhigh|high|opus|both|none\n' > "$TMP/pp/duet-setup"
  out=$(_lead CODEX_THREAD_ID=t PATH="$bin:$PATH" -- "$KOJI/bin/koji-plan-pair" setup "$TMP/pp" 2>&1); rc=$?
  assert_exit 1 "$rc" "one voice"
  assert_contains "the lead is Codex" "$out"
  [ ! -e "$TMP/pp/outside-pair" ]; assert_exit 0 $? "no pair written"
}

test_koji_source_sets_on_success_and_fails_loudly() {
  local sh out
  for sh in /bin/bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    out=$("$sh" -c 'k=$1; set -- a b; source "$k/bin/koji-source" koji-detect >/dev/null 2>&1; echo "rc=$? args=$#"' _ "$KOJI" 2>&1)
    assert_eq "rc=0 args=2" "$out" "$sh: the caller's arguments survive"
    out=$("$sh" -c 'source "$1/bin/koji-source" no-such-script 2>/dev/null; echo "rc=$?"' _ "$KOJI")
    assert_eq "rc=127" "$out" "$sh: a missing script is not silent"
    out=$("$sh" -c 'f() { source "$1/bin/koji-source" koji-detect; echo "root=${PROJECT_ROOT:+set} rc=$?"; }; f "$1"' _ "$KOJI")
    assert_eq "root=set rc=0" "$out" "$sh: sets variables, inside a function too"
  done
  "$KOJI/bin/koji-source" koji-detect >/dev/null 2>&1; assert_exit 2 $? "run directly: refuses"
}

test_an_agy_declaration_lapses_and_lead_exec_drops_an_outside_pin() {
  _lead ANTIGRAVITY_CONVERSATION_ID=c5 -- "$KL" set gemini-4-neon 2>/dev/null
  touch -t 202001010000 "$TMP/state/leads/agy-c5"
  assert_eq "agy unknown none" "$(_lead ANTIGRAVITY_CONVERSATION_ID=c5 -- "$KL")" "a 12-hour-old declaration lapses"
  assert_contains 'unset KOJI_AGY_MODEL' "$(cat "$KOJI/bin/koji-lead-exec")" "lead-exec never inherits an outside pin"
}

test_scratch_refuses_a_slash_suffixed_symlink_and_a_nested_checkout() {
  local real="$TMP/real-dir" P="$TMP/sp"; mkdir -p "$real" "$P"
  git -C "$P" init -q; printf 'build/\n' > "$P/.gitignore"
  ln -s "$real" "$TMP/link-dir"
  ( cd "$P" && KOJI_STATE_DIR="$TMP/state" "$KOJI/bin/koji-scratch" add "$TMP/link-dir/" 2>/dev/null ); assert_exit 2 $? "link-dir/ is still a symlink"
  mkdir -p "$P/build/clone"; git -C "$P/build/clone" init -q
  ( cd "$P" && KOJI_STATE_DIR="$TMP/state" "$KOJI/bin/koji-scratch" add "$P/build" 2>/dev/null ); assert_exit 2 $? "a clone inside build/"
}

test_an_agy_lead_on_a_claude_model_is_not_claude_code() {
  local B="$KOJI/bin/koji-duet-backend"
  _lead ANTIGRAVITY_CONVERSATION_ID=c7 -- "$KL" set claude-opus-5-5 2>/dev/null
  printf 'both|xhigh|inherit|opus|both|auto\n' > "$TMP/s7"
  assert_eq "claude outside" "$(_lead ANTIGRAVITY_CONVERSATION_ID=c7 -- "$B" gate-legs "$TMP/s7" 2>/dev/null | paste -sd' ' -)" "one voice under agy"
  assert_eq "single" "$(_lead ANTIGRAVITY_CONVERSATION_ID=c7 -- "$B" fanout "$TMP/s7" claude)" "no session check outside Claude Code"
  assert_contains "lead: agy (claude" "$(_lead ANTIGRAVITY_CONVERSATION_ID=c7 -- "$KOJI/bin/koji-outside-preflight" 2>&1)" "the preflight names the agy lead"
}

test_scratch_run_ids_and_unnamed_runs() {
  local P="$TMP/sp2" d; mkdir -p "$P"; git -C "$P" init -q
  d=$(mktemp -d "${TMPDIR:-/tmp}/koji-scratch-test.XXXXXX")
  ( cd "$P" && KOJI_STATE_DIR="$TMP/state2" "$KOJI/bin/koji-scratch" add "$d" --run "x a" 2>/dev/null ); assert_exit 2 $? "a run id with a space"
  ( cd "$P" && KOJI_STATE_DIR="$TMP/state2" "$KOJI/bin/koji-scratch" add "$d" --kind run ); : > "$d/koji-done"
  ( cd "$P" && KOJI_STATE_DIR="$TMP/state2" "$KOJI/bin/koji-scratch" clean >/dev/null )
  [ ! -e "$d" ]; assert_exit 0 $? "a run dir with no run id still goes once done"
}

test_fix_round_two() {
  assert_eq "env unknown env" "$(_lead KOJI_LEAD_FAMILY= -- "$KL")" "an empty override is unknown"
  assert_eq "Claude" "$(_lead KOJI_LEAD_FAMILY=claude -- "$KL" name)" "an ssh Claude lead is Claude to the prompt builders"
  # an agy lead on a GPT model: its own CLI is agy, so an agy entry is its review's
  _lead ANTIGRAVITY_CONVERSATION_ID=c8 -- "$KL" set gpt-oss-120b 2>/dev/null
  printf 'both|xhigh|high|opus|one|agy:high\n' > "$TMP/s8"
  assert_eq "high" "$(_lead ANTIGRAVITY_CONVERSATION_ID=c8 -- "$KOJI/bin/koji-duet-backend" fanout "$TMP/s8" claude)" "agy entry → the agy lead's review"
  # koji-scratch: `file/` is not a directory; clean refuses an ambiguous run id
  local P="$TMP/sp3" f out; mkdir -p "$P"; git -C "$P" init -q
  f=$(mktemp "${TMPDIR:-/tmp}/koji-scratch-file.XXXXXX")
  ( cd "$P" && KOJI_STATE_DIR="$TMP/state3" "$KOJI/bin/koji-scratch" add "$f/" 2>/dev/null ); assert_exit 2 $? "file/ is refused"
  out=$( cd "$P" && KOJI_STATE_DIR="$TMP/state3" "$KOJI/bin/koji-scratch" clean --run "A B" )
  assert_contains "is not a run id" "$out" "clean --run 'A B'"
  out=$( cd "$P" && KOJI_STATE_DIR="$TMP/state3" "$KOJI/bin/koji-scratch" clean --run - )
  assert_contains "is not a run id" "$out" "clean --run -"
  rm -f "$f"
}

test_an_entry_with_an_effort_wins_for_the_lead() {
  _lead ANTIGRAVITY_CONVERSATION_ID=c10 -- "$KL" set gpt-oss-120b 2>/dev/null
  printf 'both|xhigh|max|opus|one|claude+agy:high\n' > "$TMP/s10"
  assert_eq "high" "$(_lead ANTIGRAVITY_CONVERSATION_ID=c10 -- "$KOJI/bin/koji-duet-backend" fanout "$TMP/s10" claude)" "agy:high beats a bare claude"
  assert_contains "fan-out agy:high" "$(_lead ANTIGRAVITY_CONVERSATION_ID=c10 -- "$KOJI/bin/koji-duet-setup" summary "$TMP/s10")" "the summary shows the entry used"
  # a Claude lead: one entry per family, as before
  printf 'both|xhigh|max|opus|both|claude+agy:high\n' > "$TMP/s11"
  assert_eq "max" "$("$KOJI/bin/koji-duet-backend" fanout "$TMP/s11" claude)" "a Claude lead's claude entry"
  assert_eq "high" "$("$KOJI/bin/koji-duet-backend" fanout "$TMP/s11" agy)" "and its agy entry"
}
