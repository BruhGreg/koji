#!/usr/bin/env bash
# tests/cases/triangulate-steps.sh — /triangulate's rounds (bin/koji-triangulate): start, call,
# check, round, finish, with a fake koji-outside-exec and koji-lead-exec.
export PATH="$(_clean_sys_path)"
Q='enum or `touch '"$TMP"'/ran1`, $(touch '"$TMP"'/ran2)?'

_tree_t() {   # a checkout whose calls are fakes: $TMP/answer-<leg> says how one ends
  [ -d "$TMP/k" ] && return
  _koji_tree "$TMP/k" koji-outside-exec koji-lead-exec koji-outside-preflight
  cat > "$TMP/k/bin/koji-outside-exec" <<SH
#!/usr/bin/env bash
if [ "\$1" = --available ]; then [ ! -e "$TMP/no-voice" ]; exit \$?; fi
leg="\${8:-outside}"; echo "\$leg \$1 \$2 model=\${KOJI_AGY_MODEL-unset} \$*" >> "$TMP/calls"; cat > "$TMP/stdin-\$leg"
a=\$(cat "$TMP/answer-\$leg" 2>/dev/null || echo OK); p="\$leg"; [ "\$leg" != outside ] || p=codex
case "\$a" in OK) echo "\$p xhigh — ok" > "\$4"; printf '## Position\n%s view.\n' "\$p" ;;
  TIMEOUT) echo "none - — \$p: exit 124" > "\$4"; exit 124 ;; REFUSED) exit 78 ;; BROKEN) exit 79 ;;
  *) echo "none - — \$p: exit 75" > "\$4"; echo boom >&2; exit 75 ;; esac
SH
  cat > "$TMP/k/bin/koji-lead-exec" <<SH
#!/usr/bin/env bash
echo "lead \$*" >> "$TMP/calls"; cat > "$TMP/stdin-lead"
case "\$(cat "$TMP/answer-lead" 2>/dev/null)" in ERROR) exit 1 ;; BLANK) echo ;; REFUSED) exit 78 ;; *) printf '## Position\nlead view.\n' ;; esac
SH
  chmod +x "$TMP/k/bin/koji-outside-exec" "$TMP/k/bin/koji-lead-exec"
}
_start() {   # _start [VAR=value …] → RC, OUT, R; the question is $Q
  _tree_t; rm -rf "$TMP/t" "$TMP/proj" "$TMP/calls" "$TMP"/answer-* "$TMP"/stdin-*; mkdir -p "$TMP/t" "$TMP/proj" "$TMP/state" "$TMP/fake"; : > "$TMP/calls"
  ( cd "$TMP/proj" && git init -q -b main ); local c
  for c in agy codex claude; do if [ -e "$TMP/no-$c" ]; then rm -f "$TMP/fake/$c"; else printf '#!/bin/sh\nexit 0\n' > "$TMP/fake/$c"; chmod +x "$TMP/fake/$c"; fi; done
  RC=0; OUT=$( cd "$TMP/proj" && printf '%s\n' "$Q" | env PATH="$TMP/fake:$PATH" TMPDIR="$TMP/t" KOJI_STATE_DIR="$TMP/state" "$@" "$TMP/k/bin/koji-triangulate" start 2>&1 ) || RC=$?
  R=$(printf '%s\n' "$OUT" | sed -n 's/^RUN_DIR=//p')
}
_step() { local s="$1"; shift; RC=0; OUT=$(cd / && KOJI_STATE_DIR="$TMP/state" "$TMP/k/bin/koji-triangulate" "$s" "$R" "$@" 2>&1) || RC=$?; }
_calls() { grep -c "^$1 " "$TMP/calls"; }
_lead_says() { printf '## Position\n%s\n' "$2" > "$R/round-$1-claude.md"; }

test_start_records_the_voices_the_model_and_the_request() {
  rm -f "$TMP/state/config.yaml"
  _start VOICES=both AGY_MODEL=gemini-4-carbon UNATTENDED=1 STANCES=convention,principled EFFORT=high TIMEOUT=900 ROUNDS=3; assert_exit 0 "$RC" "$OUT"
  assert_eq "$(printf 'agy\ncodex')" "$(cat "$R/legs")"; assert_eq gemini-4-carbon "$(cat "$R/agy-model")"; assert_eq "high|900" "$(cat "$R/codex-settings")"; assert_eq 3 "$(cat "$R/limit")"
  [ -f "$R/unattended" ] && [ -f "$R/keep" ]; assert_exit 0 $? "an unattended run is marked and kept"
  assert_contains "Voices: claude agy codex (agy on gemini-4-carbon)" "$OUT"; assert_contains "Round limit: 3, effort: high, unattended" "$OUT"
  assert_contains "agy cannot search the web this run" "$OUT" "a pinned agy without bypass: said at the start"
  [ -s "$R/snapshot" ] && [ -d "$R/work" ]; assert_exit 0 $? "a snapshot and work/"; assert_contains "koji-scratch: your own files go in" "$OUT"
  local v; for v in claude agy codex; do
    assert_file_contains "You are one of 3 AI voices" "$R/round-1-$v.md.prompt"; assert_file_contains "$Q" "$R/round-1-$v.md.prompt" "the question as it was given"
    assert_file_contains "(repo: proj; branch: main)" "$R/round-1-$v.md.prompt"; assert_file_not_contains "This is round" "$R/round-1-$v.md.prompt"
  done
  [ ! -e "$TMP/ran1" ] && [ ! -e "$TMP/ran2" ]; assert_exit 0 $? "nothing in the question ran"
  assert_file_contains 'argue strongly for the "convention" position' "$R/round-1-claude.md.prompt"; assert_file_contains 'argue strongly for the "principled" position' "$R/round-1-codex.md.prompt"
  assert_file_contains "Also answering: agy and codex." "$R/round-1-claude.md.prompt"; assert_file_contains "Also answering: Claude and codex." "$R/round-1-agy.md.prompt"; assert_file_contains "Also answering: Claude and agy." "$R/round-1-codex.md.prompt"
  assert_contains "claude: agent general-purpose, prompt $R/round-1-claude.md.prompt; write its reply to $R/round-1-claude.md" "$OUT"
  assert_contains "call \"$R\" codex" "$OUT"; assert_contains "Stances: claude argues for convention, the outside voice(s) for principled" "$OUT"
}

test_one_voice_walks_the_order() {
  _start; assert_eq outside "$(cat "$R/legs")"; assert_contains "Voices: claude outside" "$OUT"; assert_not_contains "agy cannot search" "$OUT" "the walk goes on without agy"
  [ ! -e "$R/keep" ] && [ ! -e "$R/unattended" ] && [ ! -e "$R/agy-model" ]; assert_exit 0 $?
  assert_file_contains "You are one of 2 AI voices" "$R/round-1-outside.md.prompt"; assert_file_contains "Also answering: Claude." "$R/round-1-outside.md.prompt"; assert_file_contains "Pick the angle" "$R/round-1-outside.md.prompt"
  _step call outside; assert_contains "outside = OK" "$OUT"; assert_file_contains "codex view." "$R/round-1-outside.md"
  assert_file_contains "outside 1800 xhigh model= " "$TMP/calls" "the defaults, and agy's own model"; assert_file_contains "--expect prose --leg outside" "$TMP/calls"
  printf 'agy_bypass: yes\n' > "$TMP/state/config.yaml"; _start VOICES=both; assert_not_contains "agy cannot search" "$OUT" "bypass on"; rm "$TMP/state/config.yaml"
}

test_a_pair_or_a_named_voice_that_cannot_run() {
  : > "$TMP/no-agy"; _start VOICES=both; assert_eq outside "$(cat "$R/legs")"; assert_contains "not on PATH" "$OUT" "the line that says why"
  printf 'outside_order: agy\n' > "$TMP/state/config.yaml"; : > "$TMP/no-voice"   # the saved order knows only agy; codex was named
  _start VOICES=codex; assert_exit 0 "$RC" "$OUT"; assert_eq codex "$(cat "$R/legs")"; [ ! -e "$R/lead-only" ]; assert_exit 0 $?
  rm "$TMP/no-agy" "$TMP/no-voice" "$TMP/state/config.yaml"; : > "$TMP/no-codex"
  _start VOICES=codex; assert_exit 1 "$RC" "named and not installed: stop"; rm "$TMP/no-codex"
}

test_without_a_question_there_is_no_run() {
  local save="$Q"; Q='  '; _start; Q="$save"; assert_exit 1 "$RC"; assert_contains "no question" "$OUT"; assert_eq "" "$(ls "$TMP/t")" "and no folder"
}

test_lead_only_mode_says_what_it_is() {
  local how; for how in flag none; do
    if [ $how = flag ]; then _start NO_CODEX=1 VOICES=both; else : > "$TMP/no-voice"; _start; rm "$TMP/no-voice"; fi
    assert_contains "no triangulation" "$OUT" "$how"; assert_not_contains "call \"$R\"" "$OUT" "$how: no outside call"
    assert_file_contains "You are asked one question." "$R/round-1-claude.md.prompt"; assert_file_not_contains "other voices" "$R/round-1-claude.md.prompt"; assert_file_contains "What the user should ask next" "$R/round-1-claude.md.prompt"
    cp "$R/round-1-outside.md" "$TMP/placeholder"; rm "$R/round-1-outside.md"; _step call outside; assert_exit 79 "$RC" "$how: never an outside call"; assert_eq 0 "$(_calls outside)"; cp "$TMP/placeholder" "$R/round-1-outside.md"
    _step check; assert_contains "claude: no reply yet" "$OUT"; _lead_says 1 mine; _step check; assert_contains "every position is there" "$OUT"; assert_contains "round 1 outside voice: none -" "$OUT"
  done
}

test_each_call_is_pinned_to_its_leg_with_the_model_of_the_run() {
  _start VOICES=both AGY_MODEL=gemini-4-carbon EFFORT=high TIMEOUT=900; _step call agy; assert_exit 0 "$RC" "$OUT"
  assert_file_contains "agy 900 high model=gemini-4-carbon" "$TMP/calls"; assert_file_contains "$R/round-1-agy.md.provider --expect prose --leg agy" "$TMP/calls"
  _step call agy; assert_eq 1 "$(_calls agy)" "again: no second call"; [ ! -e "$R/round-1-codex.md" ]; assert_exit 0 $? "and nothing for the other leg"
  _step call claude; assert_exit 79 "$RC" "the claude voice of a Claude lead is an Agent call"; _step call gemini; assert_exit 79 "$RC"
  _step check; assert_contains "codex: it does not run and has no position" "$OUT"; assert_contains "claude: no reply yet" "$OUT"; assert_not_contains "agy:" "$OUT"
  _step call codex; _lead_says 1 "own view."; _step check; assert_contains "Round 1 of 1: every position is there" "$OUT"; assert_contains "round 1 outside voice: agy xhigh" "$OUT"; assert_contains "$R/round-1-codex.md" "$OUT"
}

test_a_failed_voice_has_a_position_that_says_so_and_a_refused_one_stops() {
  _start VOICES=both; echo TIMEOUT > "$TMP/answer-agy"; echo ERROR > "$TMP/answer-codex"; _step call agy; assert_exit 0 "$RC"; assert_contains "agy = TIMEOUT" "$OUT"; _step call codex
  assert_file_contains "outside voice timeout" "$R/round-1-agy.md"; assert_file_contains "outside voice failed to respond" "$R/round-1-codex.md"
  local a code; for a in REFUSED:78 BROKEN:79; do code="${a#*:}"
    _start; echo "${a%:*}" > "$TMP/answer-outside"; _step call outside; assert_exit "$code" "$RC" "$a"; [ ! -e "$R/round-1-outside.md" ]; assert_exit 0 $? "$a: no position"
    _step check; assert_exit "$code" "$RC" "$a: check stops too"; _step round; assert_exit "$code" "$RC" "$a: and round"
  done
}

test_a_running_call_is_waited_for() {
  _start; _live "$R/round-1-outside.md.provider" || { _ok; return; }
  _step call outside; assert_exit 2 "$RC" "$OUT"; _step check; assert_contains "outside: still runs" "$OUT"; _dead
  _step check; assert_contains "it does not run and has no position" "$OUT"
}

test_a_round_puts_every_position_into_the_next_prompts() {
  _start VOICES=both ROUNDS=2; echo ERROR > "$TMP/answer-codex"; _step round; assert_contains "Round 1 is not over" "$OUT"; assert_eq 1 "$(cat "$R/round")"
  _step call agy; _step call codex; _lead_says 1 'Run `touch '"$TMP"'/ran1` on $HOME.'
  _step round; assert_exit 0 "$RC" "$OUT"; assert_eq 2 "$(cat "$R/round")"
  local v; for v in claude agy codex; do
    assert_file_contains "This is round 2. Every voice's round-1 position follows." "$R/round-2-$v.md.prompt"; assert_file_contains 'Run `touch' "$R/round-2-$v.md.prompt"
    assert_file_contains "# Outside voice (codex)" "$R/round-2-$v.md.prompt" "a failed leg keeps its name"; assert_file_contains "agy view." "$R/round-2-$v.md.prompt"
  done
  [ ! -e "$TMP/ran1" ]; assert_exit 0 $? "a position is text"
  _step round; assert_contains "Round 2 is not over" "$OUT" "twice opens one round"; assert_eq 2 "$(cat "$R/round")"
  rm "$TMP/answer-codex"; _step call agy; _step call codex; _lead_says 2 "still mine."; _step round; assert_contains "The round limit (2) is reached" "$OUT"; assert_eq 2 "$(cat "$R/round")"
  _step round --more; assert_eq 3 "$(cat "$R/round")"; assert_eq 4 "$(cat "$R/limit")"; assert_file_contains "still mine." "$R/round-3-agy.md.prompt"; assert_file_not_contains 'Run `touch' "$R/round-3-agy.md.prompt" "only the last round"
}

test_another_lead_runs_its_own_voice_as_a_call() {
  export CODEX_THREAD_ID=t1; _start VOICES=both; assert_eq "$(printf 'agy\nclaude')" "$(cat "$R/legs")"
  assert_contains "call \"$R\" codex" "$OUT"; assert_not_contains "agent general-purpose" "$OUT"; assert_not_contains "return control" "$OUT"; assert_file_contains "Also answering: Codex and claude." "$R/round-1-agy.md.prompt"
  _step call codex; assert_contains "codex = OK" "$OUT"; assert_file_contains "lead 1800 inherit $TMP/proj" "$TMP/calls"; assert_file_contains "lead view." "$R/round-1-codex.md"
  _step call claude; _step call agy; _step check; assert_contains "every position is there" "$OUT"; _step round --more; assert_exit 0 "$RC"
  echo BLANK > "$TMP/answer-lead"; _step call codex; assert_contains "codex = EMPTY" "$OUT"; assert_file_contains "the lead's own voice failed to respond" "$R/round-2-codex.md"
  _start; echo REFUSED > "$TMP/answer-lead"; _step call codex; assert_exit 78 "$RC"; [ ! -e "$R/round-1-codex.md" ]; assert_exit 0 $?
  _start; printf '## Position\nkept.\n' > "$R/round-1-codex.md.out"; echo 0 > "$R/round-1-codex.md.out.exit"; _step call codex; assert_eq 0 "$(_calls lead)" "a reply that is there is used"; assert_file_contains "kept." "$R/round-1-codex.md"
  unset CODEX_THREAD_ID
}

test_a_damaged_run_or_request_stops() {
  local f; for f in voices stances question.txt limit; do _start; rm "$R/$f"; _step check; assert_exit 1 "$RC" "$f"; assert_contains "run state lost" "$OUT"; done
  _start STANCES=a,b; printf 'a\n' > "$R/stances"; _step check; assert_exit 1 "$RC" "half of the stances"
  _start; : > "$R/voices"; _step check; assert_exit 1 "$RC" "no voice is no round"
  _start; : > "$R/round"; _step check; assert_exit 1 "$RC" "no number"; _step finish; assert_exit 0 "$RC"; [ ! -e "$R" ]; assert_exit 0 $? "a run that never began can be cleared: $OUT"
  for f in 08 two 0; do _start ROUNDS=$f; assert_exit 1 "$RC" "ROUNDS=$f"; assert_contains "a number from 1" "$OUT"; done
}

test_a_synthesis_that_was_not_saved_stays() {
  _start; _step call outside; _lead_says 1 x; echo text > "$R/synthesis.md"; _step finish; assert_contains "the synthesis was not saved" "$OUT"; [ -s "$R/synthesis.md" ]; assert_exit 0 $?
  _start; _step call outside; _lead_says 1 x; echo text > "$R/synthesis.md"; ( cd "$TMP/proj" && "$TMP/k/bin/koji-triangulate-persist" save "$R" new plans/a.md ) > /dev/null; _step finish; [ ! -e "$R" ]; assert_exit 0 $? "saved: $OUT"
}

test_finish_names_the_voices_and_keeps_what_was_asked_for() {
  _start; _step call outside; _lead_says 1 x; _step finish; assert_contains "round 1 outside voice: codex xhigh" "$OUT"; assert_contains "koji cleanup:" "$OUT"; [ ! -e "$R" ]; assert_exit 0 $? "$OUT"
  local v; for v in KEEP=1 UNATTENDED=1; do _start $v; _step finish; assert_contains "Process artifacts kept at: $R" "$OUT" "$v"; [ -f "$R/koji-done" ]; assert_exit 0 $? "$v"; done
}

test_a_run_of_another_skill_is_left_alone() {
  local s; _start; printf 'by=koji-gate\nroot=%s\nbase=x\nplan=p.md\n' "$TMP/proj" > "$R/scope"
  for s in finish check; do _step $s; assert_exit 1 "$RC" "$s"; assert_contains "is a run of koji-gate, not of koji-triangulate" "$OUT"; done
  [ -d "$R" ] && [ ! -e "$R/koji-done" ]; assert_exit 0 $? "nothing is marked or removed"
  for s in koji-plan koji-plan-votes; do RC=0; OUT=$("$TMP/k/bin/$s" finish "$R" 2>&1) || RC=$?; assert_exit 1 "$RC" "$s finish: $OUT"; done
  RC=0; OUT=$("$TMP/k/bin/koji-final" cleanup "$R" 2>&1) || RC=$?; assert_not_contains "is a run of" "$OUT" "the two scripts of /duet-impl share a run"
}

test_a_lead_that_koji_cannot_place_starts_nothing() {
  export ANTIGRAVITY_CONVERSATION_ID=c-none; _start; unset ANTIGRAVITY_CONVERSATION_ID
  assert_exit 1 "$RC" "$OUT"; assert_contains "koji-lead\" set gemini" "$OUT"; assert_eq "" "$R" "no run folder that no one could go on with"; assert_eq "" "$(ls "$TMP/t")"
}
