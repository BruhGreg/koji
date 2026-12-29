#!/usr/bin/env bash
# tests/cases/plan-pair.sh — koji-plan-pair: /duet-plan's second outside critic.
# Every decision is a file in a fake run dir; no model is called.

PAIR="$KOJI/bin/koji-plan-pair"
unset CODEX_THREAD_ID CODEX_SANDBOX ANTIGRAVITY_CONVERSATION_ID ANTIGRAVITY_TRAJECTORY_ID
export KOJI_STATE_DIR="$TMP/state"   # outside_order comes from here, never the user's config

_run_dir() {   # a fresh run dir for strategy <s> (default codex), pair mode on with <p2> (default codex)
  rm -rf "$TMP/run" "$TMP/state"; mkdir -p "$TMP/run" "$TMP/state"
  printf '%s|high|high|inherit\n' "${1:-codex}" > "$TMP/run/duet-setup"
  [ "${2-codex}" = "off" ] || printf '%s\n' "${2:-codex}" > "$TMP/run/outside-pair"
}
_fakes() {   # a PATH with fake CLIs: _fakes agy codex | _fakes agy | _fakes
  rm -rf "$TMP/fake"; mkdir -p "$TMP/fake"
  local c; for c in "$@"; do printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/fake/$c"; chmod +x "$TMP/fake/$c"; done
  PATH_FAKE="$TMP/fake:$(_clean_sys_path)"
}
_main_done() {   # _main_done <round> <provider> — the main slot of <round> finished, answered by <provider>
  printf '%s high — ok\n' "$2" > "$TMP/run/round-$1-critique.md.provider"
  printf 'prompt\n' > "$TMP/run/round-$1-critique.md.prompt"
  printf '0\n' > "$TMP/run/round-$1-critique.md.exit"
}
_second_done() {   # _second_done <round> <exit> <reply text> [stderr text]
  mkdir -p "$TMP/run/outside2"
  printf '%s\n' "$2" > "$TMP/run/outside2/round-$1.md.exit"
  printf '%s\n' "$3" > "$TMP/run/outside2/round-$1.md.raw"
  printf '%s\n' "${4:-}" > "$TMP/run/outside2/round-$1.md.err"
  printf 'codex high — ok\n' > "$TMP/run/outside2/round-$1.md.provider"
}
_rec() { head -n1 "$TMP/run/round-$1-pair.txt" 2>/dev/null; }
_call() { RC=0; OUT=$(env PATH="${PATH_FAKE:-$PATH}" "$PAIR" "$@" 2>"$TMP/err") || RC=$?; }

# --- setup ----------------------------------------------------------------------------
test_setup_pairs_the_cli_the_order_does_not_start_with() {
  _run_dir codex off; _fakes agy codex
  _call setup "$TMP/run"
  assert_exit 0 "$RC"
  assert_eq codex "$(cat "$TMP/run/outside-pair")" "order agy,codex → codex is the second"
  _run_dir codex off; KOJI_STATE_DIR="$TMP/state" "$KOJI/bin/koji-config" set outside_order codex >/dev/null
  _call setup "$TMP/run"
  assert_exit 0 "$RC"
  assert_eq agy "$(cat "$TMP/run/outside-pair")" "order codex → agy, though agy is not in the order"
}

test_setup_says_no_with_one_cli_or_a_claude_only_setup() {
  _run_dir codex off; _fakes agy
  _call setup "$TMP/run"
  assert_exit 1 "$RC" "one CLI installed"
  assert_contains "only agy is installed" "$OUT"
  if [ -e "$TMP/run/outside-pair" ]; then _fail "pair mode was turned on"; else _ok; fi
  _run_dir claude off; _fakes agy codex
  _call setup "$TMP/run"
  assert_exit 1 "$RC" "strategy claude"
  assert_contains "no outside voice" "$OUT"
}

test_setup_pairs_per_lead_row() {
  local c lead
  _run_dir codex off; _fakes agy codex claude
  # Claude Code: agy + codex; the order agy,codex,claude → main agy, second codex
  _call setup "$TMP/run"; assert_exit 0 "$RC"; assert_eq codex "$(cat "$TMP/run/outside-pair")" "Claude Code: second codex"
  # Codex: agy + claude; main agy, second claude
  _run_dir codex off; RC=0; OUT=$(env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$PAIR" setup "$TMP/run" 2>&1) || RC=$?
  assert_exit 0 "$RC" "$OUT"; assert_eq claude "$(cat "$TMP/run/outside-pair")" "Codex: second claude"
  # Codex with the order claude first: main claude, second agy
  _run_dir codex off; KOJI_STATE_DIR="$TMP/state" "$KOJI/bin/koji-config" set outside_order claude,agy >/dev/null
  RC=0; OUT=$(env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$PAIR" setup "$TMP/run" 2>&1) || RC=$?
  assert_eq agy "$(cat "$TMP/run/outside-pair")" "Codex, claude first: second agy"
  # Codex without the claude CLI: one voice, and the line names it
  _run_dir codex off; _fakes agy codex
  RC=0; OUT=$(env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$PAIR" setup "$TMP/run" 2>&1) || RC=$?
  assert_exit 1 "$RC"; assert_contains "only agy is installed" "$OUT"
  # agy on Gemini: codex + claude (the main walk starts at codex)
  _run_dir codex off; _fakes agy codex claude
  RC=0; OUT=$(env KOJI_LEAD_FAMILY=gemini PATH="$PATH_FAKE" "$PAIR" setup "$TMP/run" 2>&1) || RC=$?
  assert_exit 0 "$RC" "$OUT"; assert_eq claude "$(cat "$TMP/run/outside-pair")" "agy on Gemini: second claude"
  # agy on Claude / GPT: one eligible CLI, no pair
  for lead in claude-opus-5-5:codex gpt-5.5:claude; do
    _run_dir codex off
    env ANTIGRAVITY_CONVERSATION_ID="pp-${lead%%:*}" KOJI_STATE_DIR="$TMP/state" "$KOJI/bin/koji-lead" set "${lead%%:*}" >/dev/null 2>&1
    RC=0; OUT=$(env ANTIGRAVITY_CONVERSATION_ID="pp-${lead%%:*}" PATH="$PATH_FAKE" "$PAIR" setup "$TMP/run" 2>&1) || RC=$?
    assert_exit 1 "$RC"; assert_contains "only ${lead##*:} may serve" "$OUT"
    [ -e "$TMP/run/outside-pair" ] && _fail "pair written for $lead" || _ok
  done
}

# --- begin ----------------------------------------------------------------------------
test_begin_starts_a_fresh_round() {
  _run_dir
  _call begin "$TMP/run" 1
  assert_exit 0 "$RC" "launch both"
  assert_eq pending "$(_rec 1)"
  if [ -d "$TMP/run/outside2" ]; then _ok; else _fail "no outside2 dir"; fi
}

test_begin_waits_while_a_launched_leg_runs() {
  local w
  for w in outside2/round-1.md round-1-critique.md; do
    _run_dir; mkdir -p "$TMP/run/outside2"; printf 'pending\n' > "$TMP/run/round-1-pair.txt"
    _live "$TMP/run/$w.provider" || { _ok; return; }
    _call begin "$TMP/run" 1; assert_exit 2 "$RC" "$w still runs"; [ ! -e "$TMP/run/round-1-critique.md.fresh" ]; assert_exit 0 $? "nothing is promised"
    _dead
  done
  # Promised and never started: the promise is made again.
  _call begin "$TMP/run" 1; assert_exit 0 "$RC"; assert_eq pending "$(_rec 1)"
}

test_begin_promises_both_calls_and_an_old_exit_no_longer_counts() {
  _run_dir
  _main_done 1 agy; printf 'skipped — codex QUOTA\n' > "$TMP/run/round-1-pair.txt"
  _second_done 1 1 "" "rate limit"
  _call begin "$TMP/run" 1
  assert_exit 0 "$RC"
  [ -e "$TMP/run/round-1-critique.md.fresh" ] && [ -e "$TMP/run/outside2/round-1.md.fresh" ]; assert_exit 0 $? "koji-leg clears the old results when the calls start"
  assert_eq pending "$(_rec 1)"
  _call collect "$TMP/run" 1; assert_exit 2 "$RC" "the old reply is not collected"
  _call verdict "$TMP/run" 1; assert_eq PENDING "$OUT"
}

test_a_counted_critique_survives_a_retry_and_blocks_a_second_begin() {
  _run_dir
  _main_done 1 agy; _second_done 1 0 "$(printf 'Gaps.\nVERDICT: DISAGREE: a gap')"
  printf 'ok\n' > "$TMP/run/round-1-pair.txt"
  "$PAIR" verdict "$TMP/run" 1 >/dev/null
  assert_eq "counted codex" "$(_rec 1)"
  _call begin "$TMP/run" 1
  assert_exit 1 "$RC" "the main slot only"
  assert_eq "counted codex" "$(_rec 1)" "the counted DISAGREE is kept"
  [ -e "$TMP/run/round-1-critique.md.fresh" ]; assert_exit 0 $? "the main slot is asked again"
  _call verdict "$TMP/run" 1
  assert_eq DISAGREE "$OUT" "still counted against the round"
}

test_begin_counts_an_answered_critique_before_retrying() {
  _run_dir
  _main_done 1 agy; _second_done 1 0 "$(printf 'Fine.\nVERDICT: AGREE')"
  printf 'ok\n' > "$TMP/run/round-1-pair.txt"
  _call begin "$TMP/run" 1
  assert_exit 1 "$RC"
  assert_eq "counted codex" "$(_rec 1)" "counted, not thrown away"
}

test_begin_second_only_keeps_the_main_slot() {
  _run_dir
  _main_done 1 agy
  _call begin "$TMP/run" 1 --second-only
  assert_exit 0 "$RC"
  if [ -e "$TMP/run/round-1-critique.md.exit" ]; then _ok; else _fail "the main slot's .exit was cleared"; fi
  assert_eq pending "$(_rec 1)"
  _run_dir; _main_done 1 agy; printf 'counted codex\n' > "$TMP/run/round-1-pair.txt"
  _call begin "$TMP/run" 1 --second-only
  assert_exit 1 "$RC" "counted: launch nothing"
}

test_a_timed_out_provider_gets_one_more_try_in_a_later_round() {
  local R="$TMP/run"
  _run_dir; mkdir -p "$R/outside2"
  printf 'skipped — codex TIMEOUT\n' > "$R/round-1-pair.txt"; _main_done 1 agy
  : > "$R/outside2/.outside-timeout-codex"; : > "$R/.outside-timeout-agy"
  # The same round, and --second-only, never reset anything.
  _call begin "$R" 1
  assert_exit 1 "$RC" "a repeat begin in the round of the timeout"
  _main_done 1 agy; _call begin "$R" 1 --second-only
  assert_exit 1 "$RC"
  _call begin "$R" 2 --second-only
  assert_exit 1 "$RC" "--second-only in a new round"
  [ -e "$R/outside2/.outside-timeout-codex" ] && [ ! -e "$R/.outside-retried-codex" ]; assert_exit 0 $? "no retry was used"
  rm "$R/round-2-pair.txt"
  _call begin "$R" 2
  assert_exit 0 "$RC" "$OUT"; assert_eq pending "$(_rec 2)" "the next round tries codex again"
  assert_file_contains "codex timed out in an earlier round — it gets one more try" "$TMP/err"
  assert_file_contains "agy timed out in an earlier round — it gets one more try" "$TMP/err" "the main walk's provider too"
  [ -e "$R/.outside-timeout-agy" ] || [ -e "$R/outside2/.outside-timeout-codex" ]; assert_exit 1 $? "both marks are gone"
  # A second timeout is final, whichever slot it came from: the main walk must not call codex as its fallback.
  : > "$R/outside2/.outside-timeout-codex"; printf 'skipped — codex TIMEOUT\n' > "$R/round-2-pair.txt"; _main_done 2 agy
  _call begin "$R" 3
  assert_exit 1 "$RC" "no third try"; assert_contains "timed out earlier" "$(_rec 3)"
  [ -e "$R/.outside-timeout-codex" ] && _ok || _fail "the main walk could still call codex"
  _main_done 3 agy; _call begin "$R" 4
  assert_exit 1 "$RC" "and none later"
  # A lock gate begins the same round again: the spent retry holds there too.
  _run_dir; mkdir -p "$R/outside2"; _main_done 2 agy; printf 'skipped — codex TIMEOUT\n' > "$R/round-2-pair.txt"
  : > "$R/.outside-retried-codex"; : > "$R/outside2/.outside-timeout-codex"
  _call begin "$R" 2
  [ -e "$R/.outside-timeout-codex" ]; assert_exit 0 $? "same round: the gate's main walk may not call codex again"
  # The other way round: the main slot's second timeout ends the second slot's provider too.
  _run_dir; : > "$R/.outside-retried-codex"; : > "$R/.outside-timeout-codex"
  _call begin "$R" 3
  assert_exit 1 "$RC"; [ -e "$R/outside2/.outside-timeout-codex" ]; assert_exit 0 $? "copied to the second slot"
}

test_the_retry_limit_counts_real_calls() {
  # Three rounds with a codex that times out each time: one first try and one retry, in either slot.
  # It exits 124 at once, as at a deadline. A real 1 s deadline can end a new script before its first
  # line: macOS checks a file on its first start, for up to a second on a busy computer.
  local R="$TMP/run" n f
  _run_dir; mkdir -p "$R/outside2" "$TMP/repo"; git -C "$TMP/repo" init -q
  rm -rf "$TMP/hang"; mkdir -p "$TMP/hang"; : > "$TMP/hang/calls"
  printf '#!/usr/bin/env bash\necho call >> "%s"\nexit 124\n' "$TMP/hang/calls" > "$TMP/hang/codex"; chmod +x "$TMP/hang/codex"
  for n in 1 2 3; do
    if _call begin "$R" "$n" && [ "$RC" = 0 ]; then
      printf 'review\n' | env PATH="$TMP/hang:$(_clean_sys_path)" "$KOJI/bin/koji-outside-exec" 60 high "$TMP/repo" \
        "$R/outside2/round-$n.md.provider" --expect verdict --only codex > "$R/outside2/round-$n.md.raw" 2> "$R/outside2/round-$n.md.err"
      echo $? > "$R/outside2/round-$n.md.exit"; _main_done "$n" agy; _call collect "$R" "$n"
    fi
    # The main walk, with only codex left in its order.
    printf 'review\n' | env PATH="$TMP/hang:$(_clean_sys_path)" "$KOJI/bin/koji-outside-exec" 60 high "$TMP/repo" \
      "$R/round-$n-critique.md.provider" --expect verdict >/dev/null 2> "$R/main-$n.err" || true
  done
  # Round 1: both slots. Round 2: the retry, both slots. Round 3: none.
  for f in "$R/round-1-critique.md" "$R/outside2/round-1.md" "$R/round-2-critique.md" "$R/outside2/round-2.md"; do
    assert_eq 124 "$(cat "$f.provider.1.codex.exit" 2>&1)" "${f#"$R/"} called codex: $(cat "$R"/main-?.err "$R"/outside2/*.err)"
  done
  assert_eq 4 "$(grep -c call "$TMP/hang/calls")" "no codex call after its second timeout"
}

test_collect_says_pending_while_the_second_call_still_runs() {
  _run_dir; mkdir -p "$TMP/run/outside2"; printf 'pending\n' > "$TMP/run/round-1-pair.txt"
  _live "$TMP/run/outside2/round-1.md.provider" || { _ok; return; }
  _call collect "$TMP/run" 1
  assert_exit 2 "$RC" "$(cat "$TMP/err")"; assert_contains "PENDING" "$OUT"; assert_eq pending "$(_rec 1)" "nothing is decided"
  _dead
  _call collect "$TMP/run" 1
  assert_exit 2 "$RC" "ended with no status"; assert_file_contains "wait for the notification" "$TMP/err"
}

test_a_breaker_in_either_directory_skips_the_second_slot() {
  _run_dir
  : > "$TMP/run/.outside-timeout-codex"; : > "$TMP/run/.outside-retried-codex"
  _call begin "$TMP/run" 1
  assert_exit 1 "$RC" "the main walk's marker"
  assert_file_contains "⚠ the second outside critic (codex) is skipped this round" "$TMP/err"
  assert_contains "timed out earlier" "$(_rec 1)"
  _run_dir; mkdir -p "$TMP/run/outside2"; : > "$TMP/run/outside2/.outside-timeout-codex"
  _call begin "$TMP/run" 1 --second-only
  assert_exit 1 "$RC" "the second slot's own marker, --second-only"
  assert_contains "timed out earlier" "$(_rec 1)"
}

# --- pin ------------------------------------------------------------------------------
test_pin_reads_and_validates_the_provider() {
  _run_dir
  _call pin "$TMP/run"
  assert_exit 0 "$RC"; assert_eq codex "$OUT"
  printf 'gpt\n' > "$TMP/run/outside-pair"
  _call pin "$TMP/run"
  assert_exit 79 "$RC" "an invalid provider"
  rm -f "$TMP/run/outside-pair"
  _call pin "$TMP/run"
  assert_exit 79 "$RC" "no provider: never an unpinned dispatch"
}

# --- collect --------------------------------------------------------------------------
test_collect_applies_the_main_slot_s_guards() {
  _run_dir; printf 'pending\n' > "$TMP/run/round-1-pair.txt"; mkdir -p "$TMP/run/outside2"
  _call collect "$TMP/run" 1
  assert_exit 2 "$RC" "no result yet"
  printf '78\n' > "$TMP/run/outside2/round-1.md.exit"
  _call collect "$TMP/run" 1
  assert_exit 78 "$RC" "a harness mismatch"
  printf '79\n' > "$TMP/run/outside2/round-1.md.exit"
  _call collect "$TMP/run" 1
  assert_exit 79 "$RC" "a malformed block"
}

test_collect_classifies_the_reply() {
  _run_dir; printf 'pending\n' > "$TMP/run/round-1-pair.txt"
  _second_done 1 0 "$(printf 'Looks fine.\nVERDICT: AGREE')"
  _call collect "$TMP/run" 1
  assert_eq ok "$(_rec 1)"
  _run_dir; printf 'pending\n' > "$TMP/run/round-1-pair.txt"
  _second_done 1 1 "" "Error: you hit your usage limit"
  _call collect "$TMP/run" 1
  assert_eq "skipped — codex QUOTA" "$(_rec 1)"
  assert_file_contains "⚠ the second outside critic (codex) gave no usable critique (QUOTA)" "$TMP/err"
  _run_dir; printf 'pending\n' > "$TMP/run/round-1-pair.txt"
  _second_done 1 0 "no verdict line here"
  _call collect "$TMP/run" 1
  assert_eq "skipped — codex EMPTY" "$(_rec 1)"
  printf 'counted codex\n' > "$TMP/run/round-1-pair.txt"
  _call collect "$TMP/run" 1
  assert_eq "counted codex" "$(_rec 1)" "a counted record is kept"
}

# --- verdict --------------------------------------------------------------------------
test_verdict_off_and_nothing_launched_are_agree() {
  _run_dir codex off
  _call verdict "$TMP/run" 1
  assert_eq AGREE "$OUT" "pair mode off"
  _run_dir claude-then-codex
  _call verdict "$TMP/run" 1
  assert_exit 0 "$RC"; assert_eq AGREE "$OUT" "a Claude-only round launched nothing to wait for"
}

test_verdict_missing_and_pending() {
  _run_dir; printf 'prompt\n' > "$TMP/run/round-1-critique.md.prompt"
  _call verdict "$TMP/run" 1
  assert_exit 3 "$RC"; assert_eq MISSING "$OUT" "the main slot ran, the second never did"
  printf 'pending\n' > "$TMP/run/round-1-pair.txt"
  _call verdict "$TMP/run" 1
  assert_exit 2 "$RC"; assert_eq PENDING "$OUT"
  printf 'ok\n' > "$TMP/run/round-1-pair.txt"
  _call verdict "$TMP/run" 1
  assert_exit 2 "$RC" "answered, but the main slot is not terminal"
}

test_verdict_counts_a_different_provider_and_a_duplicate() {
  _run_dir; _main_done 1 agy; _second_done 1 0 "$(printf 'One gap.\nVERDICT: PARTIAL: one gap')"
  printf 'ok\n' > "$TMP/run/round-1-pair.txt"
  _call verdict "$TMP/run" 1
  assert_eq PARTIAL "$OUT"
  assert_eq "counted codex" "$(_rec 1)"
  assert_file_contains "One gap." "$TMP/run/outside2/round-1.md"
  _call verdict "$TMP/run" 1
  assert_eq PARTIAL "$OUT" "asked again in a new process: the same answer"
  _run_dir; _main_done 1 codex; _second_done 1 0 "$(printf 'x\nVERDICT: DISAGREE: y')"
  printf 'ok\n' > "$TMP/run/round-1-pair.txt"
  _call verdict "$TMP/run" 1
  assert_eq DISAGREE "$OUT" "the main walk fell back to codex: the duplicate's DISAGREE still counts"
  assert_eq "counted codex" "$(_rec 1)"
  assert_file_contains "⚠ the second outside critic duplicates the main slot" "$TMP/err" "said at once, on stderr"
  _call verdict "$TMP/run" 1
  assert_eq DISAGREE "$OUT" "asked again: the same answer"
}

# --- log ------------------------------------------------------------------------------
test_log_names_the_second_critic_without_breaking_yaml() {
  _run_dir; printf 'counted codex\n' > "$TMP/run/round-1-pair.txt"; _second_done 1 0 "x"
  printf 'codex high — ok\ncodex: ⚠ working tree changed during the codex attempt (codex or concurrent work)\n' > "$TMP/run/outside2/round-1.md.provider"
  _call log "$TMP/run" 1
  assert_contains " + codex high" "$OUT"
  assert_contains "note codex ⚠ working tree changed" "$OUT" "the note, with ': ' made a space"
  printf 'skipped — codex QUOTA\n' > "$TMP/run/round-1-pair.txt"
  _call log "$TMP/run" 1
  assert_eq " (+codex skipped — codex QUOTA)" "$(printf '%s\n' "$OUT" | head -n1)"
  assert_not_contains ": " "$OUT" "no ': ' anywhere in the log"
  _run_dir codex off
  _call log "$TMP/run" 1
  assert_eq "" "$OUT" "pair mode off: nothing"
}

# --- the breaker never crosses between the two slots ----------------------------------
test_a_second_slot_timeout_marks_only_its_own_directory() {
  _run_dir; mkdir -p "$TMP/run/outside2" "$TMP/repo"
  ( cd "$TMP/repo" && git init -q )
  rm -rf "$TMP/hang"; mkdir -p "$TMP/hang"
  printf '#!/usr/bin/env bash\nsleep 30\n' > "$TMP/hang/codex"; chmod +x "$TMP/hang/codex"
  printf 'review this\n' | env PATH="$TMP/hang:$(_clean_sys_path)" "$KOJI/bin/koji-outside-exec" 1 high "$TMP/repo" \
    "$TMP/run/outside2/round-1.md.provider" --expect verdict --only codex >/dev/null 2>&1 || true
  if [ -e "$TMP/run/outside2/.outside-timeout-codex" ]; then _ok; else _fail "no marker beside the second slot's record"; fi
  if [ -e "$TMP/run/.outside-timeout-codex" ]; then _fail "the second slot's timeout marked the main walk's directory"; else _ok; fi
}

test_second_only_waits_for_the_main_slot_and_keeps_a_collected_critique() {
  # A collected critique (ok) is counted against the main slot that ran with it. Until
  # that main slot has its result, --second-only keeps the critique: it never starts over.
  _run_dir
  printf 'prompt\n' > "$TMP/run/round-1-critique.md.prompt"   # the main slot is dispatched, not finished
  _second_done 1 0 "$(printf 'Fine.\nVERDICT: AGREE')"; printf 'ok\n' > "$TMP/run/round-1-pair.txt"
  _call begin "$TMP/run" 1 --second-only
  assert_exit 1 "$RC" "nothing to send"
  assert_eq ok "$(_rec 1)" "the collected critique is kept"
  if [ -e "$TMP/run/outside2/round-1.md.raw" ]; then _ok; else _fail "the collected critique was deleted"; fi
}

test_the_barrier_reads_the_critique_slot() {
  _run_dir; mkdir -p "$TMP/run/outside2"
  printf 'pending\n' > "$TMP/run/round-1-pair.txt"
  printf 'prompt\n' > "$TMP/run/round-1-critique.md.prompt"
  printf 'ok\n' > "$TMP/run/round-1-pair.txt"; printf 'x\n\nVERDICT: AGREE\n' > "$TMP/run/outside2/round-1.md.raw"
  local out rc=0
  out=$("$KOJI/bin/koji-plan-pair" verdict "$TMP/run" 1 2>&1) || rc=$?
  assert_exit 2 "$rc" "the slot is dispatched, its .exit is not there"
  assert_eq PENDING "$out"
  printf '0\n' > "$TMP/run/round-1-critique.md.exit"; : > "$TMP/run/round-1-critique.md.provider"
  rc=0; out=$("$KOJI/bin/koji-plan-pair" verdict "$TMP/run" 1 2>&1) || rc=$?
  assert_eq AGREE "$out" "round-1-critique.md.exit read: the barrier moves on"
}

test_a_saved_order_with_no_voice_for_the_lead_still_pairs() {
  # Codex lead, order `codex`: the main walk is agy,claude, the second critic claude.
  _run_dir codex off; _fakes agy codex claude
  KOJI_STATE_DIR="$TMP/state" "$KOJI/bin/koji-config" set outside_order codex >/dev/null
  RC=0; OUT=$(env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$PAIR" setup "$TMP/run" 2>&1) || RC=$?
  assert_exit 0 "$RC" "$OUT"
  assert_eq claude "$(cat "$TMP/run/outside-pair")" "second critic: claude"
  assert_contains "main walk (agy,claude) + claude" "$OUT" "the main slot walks agy first"
}

test_begin_never_throws_away_a_critique_that_is_not_counted_yet() {
  _run_dir; mkdir -p "$TMP/run/outside2"; printf 'pending\n' > "$TMP/run/round-1-pair.txt"; _second_done 1 0 "VERDICT: DISAGREE: x" ""
  _call begin "$TMP/run" 1; assert_exit 1 "$RC" "$OUT"; assert_eq ok "$(_rec 1)" "the main call was cut off, the second one was not"
  [ -e "$TMP/run/round-1-critique.md.fresh" ] && [ ! -e "$TMP/run/outside2/round-1.md.fresh" ]; assert_exit 0 $?
  _call begin "$TMP/run" 1; assert_exit 1 "$RC" "again: nothing runs, so the answer is the same: $OUT"
}
