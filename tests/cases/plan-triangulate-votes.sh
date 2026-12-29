#!/usr/bin/env bash
# tests/cases/plan-triangulate-votes.sh — /plan-triangulate-review's votes (bin/koji-plan-votes),
# with a fake koji-outside-exec and koji-lead-exec. The outside vote is finding-N-rR-outside.md and
# the lead's own finding-N-rR-<lead cli>.md: under a Codex lead the two must never share one file,
# or the consensus would lock on a single vote.
export PATH="$(_clean_sys_path)"
SKILL="$KOJI/plan-triangulate-review/SKILL.md"

_each_shell() { local sh; for sh in bash zsh; do command -v "$sh" >/dev/null 2>&1 && "$@" "$sh"; done; }
_new() {   # _new [VAR=value …] — a run in $R; the calls are fakes, $TMP/answer-<outside|lead> says how one ends
  if [ ! -d "$TMP/k" ]; then
    _koji_tree "$TMP/k" koji-outside-exec koji-lead-exec koji-keepawake
    cat > "$TMP/k/bin/koji-outside-exec" <<SH
#!/usr/bin/env bash
echo "outside \$*" >> "$TMP/calls"; cat > "$TMP/stdin-outside"; echo "agy xhigh — ok" > "\$4"
a=\$(cat "$TMP/answer-outside" 2>/dev/null || echo AGREE)
case "\$a" in ERROR) echo "none - — agy: exit 75" > "\$4"; echo 'VERDICT: AGREE'; exit 75 ;; TIMEOUT) echo 'VERDICT: AGREE'; exit 124 ;; REFUSED) exit 78 ;; BROKEN) exit 79 ;; *) printf 'their reasons.\n\nVERDICT: %s\n' "\$a" ;; esac
SH
    cat > "$TMP/k/bin/koji-lead-exec" <<SH
#!/usr/bin/env bash
echo "lead \$*" >> "$TMP/calls"; cat > "$TMP/stdin-lead"
a=\$(cat "$TMP/answer-lead" 2>/dev/null || echo AGREE)
case "\$a" in ERROR) echo 'VERDICT: AGREE'; exit 1 ;; NONE) echo "no vote" ;; *) printf 'our reasons.\n\nVERDICT: %s\n' "\$a" ;; esac
SH
    printf '#!/bin/sh\necho "keepawake $1" >> "%s/calls"\n' "$TMP" > "$TMP/k/bin/koji-keepawake"
    chmod +x "$TMP/k/bin/koji-outside-exec" "$TMP/k/bin/koji-lead-exec" "$TMP/k/bin/koji-keepawake"
  fi
  rm -rf "$TMP/t" "$TMP/proj" "$TMP"/answer-*; mkdir -p "$TMP/t" "$TMP/proj" "$TMP/state"; : > "$TMP/calls"; ( cd "$TMP/proj" && git init -q )
  RC=0; OUT=$( cd "$TMP/proj" && env TMPDIR="$TMP/t" KOJI_STATE_DIR="$TMP/state" "$@" "$TMP/k/bin/koji-plan-votes" start 2>&1 ) || RC=$?
  R=$(printf '%s\n' "$OUT" | sed -n 's/^RUN_DIR=//p')
}
_step() { local s="$1"; shift; RC=0; OUT=$(cd / && KOJI_STATE_DIR="$TMP/state" "$TMP/k/bin/koji-plan-votes" "$s" "$R" "$@" 2>&1) || RC=$?; }
_ask() { _step open; printf 'FINDING: a port is shared\nPROPOSED RESOLUTION: %s\n' "${1:-one port for each}" > "$R/finding-$(cat "$R/finding-n")-r1.ask"; _step ask; }
_ours() { printf 'our reasons.\n\nVERDICT: %s\n' "$2" > "$R/$1-claude.md"; }   # the vote of a Claude lead, written by the lead
_calls() { grep -c "^$1" "$TMP/calls"; }

test_start_makes_a_run_folder_and_finish_ends_it() {
  _new; assert_exit 0 "$RC" "$OUT"
  [ -s "$R/snapshot" ] && [ -d "$R/work" ] && [ ! -e "$R/keep" ]; assert_exit 0 $? "a snapshot, work/, and no keep file"
  assert_contains "koji-scratch: your own files go in" "$OUT"; assert_eq "xhigh|1800" "$(cat "$R/codex-settings")"; assert_eq 0 "$(cat "$R/finding-n")"; assert_eq 1 "$(_calls 'keepawake start')"
  _step finish; [ ! -e "$R" ]; assert_exit 0 $? "$OUT"; assert_contains "koji cleanup:" "$OUT"; assert_contains "none — nothing was debated" "$OUT"; assert_eq 1 "$(_calls 'keepawake stop')"
  _new; echo "agy gemini" > "$R/lead"; : > "$TMP/calls"; _step finish; assert_exit 1 "$RC" "another lead"; [ -d "$R" ]; assert_exit 0 $?; assert_eq 1 "$(_calls 'keepawake stop')" "the hold ends all the same"
  _new KEEP=1 EFFORT=high TIMEOUT=900; assert_contains "effort high, timeout 900s" "$OUT"; assert_eq "high|900" "$(cat "$R/codex-settings")"; _step finish; [ -d "$R" ] && [ -f "$R/koji-done" ]; assert_exit 0 $? "a kept run: $OUT"
}

test_two_agrees_lock_the_finding() {
  _new; _ask; assert_exit 0 "$RC" "$OUT"
  assert_contains "lead: agent general-purpose, prompt $R/finding-1-r1-claude.md.prompt; write its reply to $R/finding-1-r1-claude.md" "$OUT"; assert_contains 'call "'"$R"'" outside' "$OUT"
  local v; for v in claude outside; do assert_file_contains "PROPOSED RESOLUTION: one port for each" "$R/finding-1-r1-$v.md.prompt"; assert_file_contains "VERDICT: DISAGREE" "$R/finding-1-r1-$v.md.prompt"; done
  _step tally; assert_contains "outside: it does not run and has no vote" "$OUT"; assert_contains "lead: no reply yet" "$OUT"; assert_not_contains LOCKED "$OUT"
  _step call outside; assert_contains "outside = OK" "$OUT"; assert_file_contains "--expect verdict" "$TMP/calls"; _step tally; assert_not_contains "outside:" "$OUT"; assert_not_contains LOCKED "$OUT" "one vote never locks"
  _ours finding-1-r1 AGREE; _step tally; assert_exit 0 "$RC"; assert_contains "votes: claude (lead) and agy (outside)" "$OUT"; assert_contains "consensus: both AGREE" "$OUT"; assert_contains "LOCKED: finding 1, in round 1" "$OUT"; assert_contains "Read both votes: $R/finding-1-r1-claude.md and $R/finding-1-r1-outside.md" "$OUT" "who conceded is in them"; assert_contains "PROPOSED RESOLUTION: one port for each" "$OUT" "what both voted on"
  _step call outside; assert_eq 1 "$(_calls outside)" "again: no second call"; _step call lead; assert_exit 79 "$RC" "an Agent call"
  _ask "a second one"; assert_eq 2 "$(cat "$R/finding-n")"; assert_file_contains "VERDICT: AGREE" "$R/finding-1-r1-claude.md" "vote 1 is untouched"; [ -s "$R/finding-2-r1-outside.md.prompt" ]; assert_exit 0 $?
  echo "codex xhigh — ok" > "$R/finding-2-r1-outside.md.provider"
  _step finish; assert_contains "outside voice(s) on record: agy codex" "$OUT"
}

test_a_split_goes_three_rounds_and_then_to_the_owner() {
  _new; echo DISAGREE > "$TMP/answer-outside"; _ask; _step again; assert_exit 1 "$RC" "the round is not over"
  local r; for r in 1 2 3; do
    _step call outside; _ours "finding-1-r$r" AGREE; _step tally; assert_contains "split: claude=AGREE agy=DISAGREE" "$OUT" "round $r"; assert_not_contains LOCKED "$OUT"
    [ $r = 3 ] && break
    assert_contains "SPLIT: finding 1, round $r of 3" "$OUT"; _step again; assert_exit 0 "$RC" "$OUT"; assert_contains "finding-1-r$((r + 1)).ask" "$OUT"
    _step again; assert_exit 1 "$RC" "twice opens one round"
    printf 'FINDING: a port is shared\nPROPOSED RESOLUTION: refined %s\n' "$r" > "$R/finding-1-r$((r + 1)).ask"; _step ask; assert_exit 0 "$RC" "$OUT"
    assert_file_contains "refined $r" "$R/finding-1-r$((r + 1))-outside.md.prompt"; assert_file_contains "concede now and say so plainly" "$R/finding-1-r$((r + 1))-outside.md.prompt"
    assert_eq "their reasons." "$(sed -n "/YOUR VOTE IN ROUND $r:/,/^THE OTHER/p" "$R/finding-1-r$((r + 1))-outside.md.prompt" | sed -n 3p)" "each voice reads its own vote as its own"
    assert_eq "our reasons." "$(sed -n "/YOUR VOTE IN ROUND $r:/,/^THE OTHER/p" "$R/finding-1-r$((r + 1))-claude.md.prompt" | sed -n 3p)"
  done
  assert_contains "STILL SPLIT after 3 rounds" "$OUT"; _step again; assert_exit 1 "$RC" "no fourth round"; assert_eq 3 "$(_calls outside)"
}

test_a_failed_call_is_never_an_agree() {
  local a; for a in ERROR TIMEOUT; do
    _new; echo $a > "$TMP/answer-outside"; _ask; _step call outside; assert_exit 0 "$RC" "$OUT"; assert_contains "it counts as DISAGREE" "$OUT" "$a"; _ours finding-1-r1 AGREE
    _step tally; assert_contains "SPLIT" "$OUT" "$a: its reply said AGREE before it failed"; assert_file_contains "not a real vote" "$R/finding-1-r1-outside.md"
  done
  local code; for a in REFUSED:78 BROKEN:79; do code="${a#*:}"
    _new; echo "${a%:*}" > "$TMP/answer-outside"; _ask; _step call outside; assert_exit "$code" "$RC" "$a"; [ ! -e "$R/finding-1-r1-outside.md" ]; assert_exit 0 $? "$a: no vote"; _step tally; assert_exit "$code" "$RC" "$a: tally stops"
  done
}

test_both_voices_vote_on_one_text() {
  _new; _step ask; assert_exit 1 "$RC" "no finding was opened"; _step open; _step ask; assert_exit 1 "$RC" "no text yet"
  printf 'FINDING: x\nPROPOSED RESOLUTION:\n' > "$R/finding-1-r1.ask"; _step ask; assert_exit 1 "$RC"; assert_contains "PROPOSED RESOLUTION" "$OUT" "no proposition, no vote"
  printf 'FINDING: x\nPROPOSED RESOLUTION: one\n' > "$R/finding-1-r1.ask"; _step ask; assert_exit 0 "$RC"; _step call outside
  printf 'FINDING: x\nPROPOSED RESOLUTION: two\n' > "$R/finding-1-r1.ask"; _step ask; assert_contains "votes on the first text" "$OUT"; assert_file_contains "RESOLUTION: one" "$R/finding-1-r1-claude.md.prompt"; assert_file_not_contains "RESOLUTION: two" "$R/finding-1-r1-claude.md.prompt"
}

test_no_call_starts_before_both_prompts_are_there() {
  _new; echo DISAGREE > "$TMP/answer-outside"; _ask; _step call outside; _ours finding-1-r1 AGREE; _step tally; _step again
  # A late notification: the new round has no prompts yet, so no call can be ordered or made.
  _step tally; assert_exit 1 "$RC"; assert_contains "run ask" "$OUT"; assert_not_contains "Start it now" "$OUT"; _step call outside; assert_exit 1 "$RC"; assert_eq 1 "$(_calls outside)"
  # A step that stopped after it froze the text: the text it froze is the one that both voices get.
  _new; _step open; printf 'FINDING: x\nPROPOSED RESOLUTION: one\n' > "$R/finding-1-r1.ask.sent"; printf 'FINDING: x\nPROPOSED RESOLUTION: two\n' > "$R/finding-1-r1.ask"; _step ask; assert_exit 0 "$RC" "$OUT"; assert_contains "votes on the first text" "$OUT"
  local v; for v in claude outside; do assert_file_contains "RESOLUTION: one" "$R/finding-1-r1-$v.md.prompt"; done
}

test_ask_again_names_only_what_is_out_and_the_next_round_starts_from_the_sent_text() {
  _new; echo DISAGREE > "$TMP/answer-outside"; _ask; _ours finding-1-r1 DISAGREE; _step ask; assert_not_contains "write its reply to" "$OUT" "the lead has voted"; assert_contains "outside: it does not run" "$OUT"
  _step call outside; _step tally; assert_contains "Read both votes: $R/finding-1-r1-claude.md and $R/finding-1-r1-outside.md" "$OUT"
  echo "PROPOSED RESOLUTION: changed later" > "$R/finding-1-r1.ask"; _step again; assert_file_contains "one port for each" "$R/finding-1-r2.ask"
}

test_the_run_folder_may_have_the_name_of_a_round() {
  _new; mv "$R" "$TMP/work-r2-x"; R="$TMP/work-r2-x"; echo DISAGREE > "$TMP/answer-outside"; _ask; _step call outside; _ours finding-1-r1 AGREE; _step again; _step ask; assert_exit 0 "$RC" "$OUT"
  assert_file_contains "our reasons." "$R/finding-1-r2-outside.md.prompt"
}

test_another_lead_cannot_go_on_with_a_run() {
  _new; _ask; _step call outside; export CODEX_THREAD_ID=t1; _step call lead; assert_exit 1 "$RC" "$OUT"; assert_contains "began under the lead 'claude claude'" "$OUT"; assert_eq 0 "$(_calls lead)"; unset CODEX_THREAD_ID
}

test_a_refused_lead_vote_is_not_sent_again() {
  export CODEX_THREAD_ID=t1; _new; _ask; echo 78 > "$R/finding-1-r1-codex.md.out.exit"; _step call lead; assert_exit 78 "$RC"; assert_eq 0 "$(_calls lead)"
  # The CLI of a step that was killed still writes: its text never reaches the reply of the next call.
  _new; _ask; cp "$TMP/k/bin/koji-lead-exec" "$TMP/lead-exec"; printf '#!/bin/sh\ncat > /dev/null; echo "$PPID" > "%s/step"; sleep 1; printf "a long text of the call that was cut off\\n\\nVERDICT: AGREE\\n"\n' "$TMP" > "$TMP/k/bin/koji-lead-exec"
  ( "$TMP/k/bin/koji-plan-votes" call "$R" lead > /dev/null 2>&1 & ); local i=0; while [ ! -s "$TMP/step" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; kill -9 "$(cat "$TMP/step")"
  cp "$TMP/lead-exec" "$TMP/k/bin/koji-lead-exec"; echo DISAGREE > "$TMP/answer-lead"; _step call lead; assert_exit 0 "$RC" "$OUT"; sleep 1.2
  assert_file_not_contains "cut off" "$R/finding-1-r1-codex.md.out"; assert_file_contains "VERDICT: DISAGREE" "$R/finding-1-r1-codex.md.out"; unset CODEX_THREAD_ID
}

test_under_another_lead_the_two_votes_are_two_files() {
  local lead marker; for lead in codex agy; do
    marker=CODEX_THREAD_ID=t1; [ $lead = codex ] || marker=ANTIGRAVITY_CONVERSATION_ID=c1; export "${marker?}"
    [ $lead = codex ] || KOJI_STATE_DIR="$TMP/state" "$KOJI/bin/koji-lead" set gemini 2>/dev/null
    _new; _ask; assert_contains 'call "'"$R"'" lead' "$OUT" "$lead"; assert_not_contains "agent general-purpose" "$OUT"
    _step call lead; assert_contains "lead = OK" "$OUT"; _step tally; assert_not_contains LOCKED "$OUT" "$lead: one vote"; _step call outside; _step tally; assert_contains "votes: $lead (lead) and agy (outside)" "$OUT"; assert_contains LOCKED "$OUT" "$lead"
    [ -f "$R/finding-1-r1-$lead.md" ] && [ -f "$R/finding-1-r1-outside.md" ]; assert_exit 0 $? "$lead: two files"
    local a; for a in ERROR NONE; do _new; echo $a > "$TMP/answer-lead"; _ask; _step call lead; assert_contains "counts as DISAGREE" "$OUT" "$lead $a"; _step call outside; _step tally; assert_contains SPLIT "$OUT" "$lead $a"; done
    unset "${marker%%=*}"
  done
}

test_a_running_vote_is_waited_for() {
  _new; _ask; _live "$R/finding-1-r1-outside.md.provider" || { _ok; return; }
  _step call outside; assert_exit 2 "$RC" "$OUT"; _step tally; assert_contains "outside: still runs" "$OUT"; _dead; _step tally; assert_contains "it does not run and has no vote" "$OUT"
}

test_a_damaged_counter_stops_every_step() {   # it never starts at 1 again, over the files of vote 1
  local how s; for how in missing empty text zero; do
    _new; _ask; _step call outside; _ours finding-1-r1 AGREE
    case "$how" in missing) rm "$R/finding-n" ;; empty) : > "$R/finding-n" ;; text) echo abc > "$R/finding-n" ;; zero) echo 010 > "$R/finding-n" ;; esac
    for s in open ask "call outside" tally again; do _step $s; assert_exit 1 "$RC" "$how $s"; assert_contains "finding-n is missing, empty or not a number" "$OUT" "$how $s"; done
    assert_file_contains "VERDICT: AGREE" "$R/finding-1-r1-claude.md" "$how"; [ "$(_calls outside)" = 1 ]; assert_exit 0 $? "$how"
  done
  _new; chmod 444 "$R/finding-n"; if [ -w "$R/finding-n" ]; then _ok; else _step open; assert_exit 1 "$RC"; assert_contains "could not write" "$OUT"; fi; chmod 644 "$R/finding-n"
  _ask; echo x > "$R/finding-1.round"; _step tally; assert_exit 1 "$RC"; assert_contains "damaged" "$OUT"
}

_preamble_declares() {
  local H="$TMP/home"; rm -rf "$H"; mkdir -p "$H/.claude/skills/gstack/plan-eng-review" "$TMP/emptybin"
  : > "$H/.claude/skills/gstack/plan-eng-review/SKILL.md"
  python3 -I - "$SKILL" "$TMP/pre.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index("# Hard dependencies, probed FIRST"); k = s.index("source \"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/bin/koji-source", i)
open(sys.argv[2], "w").write(s[i:k])
PY
  local out; out=$(env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u KOJI_LEAD_FAMILY ANTIGRAVITY_CONVERSATION_ID=a1 HOME="$H" KOJI_STATE_DIR="$TMP/nostate" PATH="/usr/bin:/bin" "$1" "$TMP/pre.sh" 2>&1)
  mkdir -p "$H/.claude/skills"; ln -s "$KOJI" "$H/.claude/skills/koji"
  out=$(env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u KOJI_LEAD_FAMILY ANTIGRAVITY_CONVERSATION_ID=a1 HOME="$H" KOJI_STATE_DIR="$TMP/nostate" PATH="/usr/bin:/bin" "$1" "$TMP/pre.sh" 2>&1)
  assert_contains "koji-lead set" "$out" "$1: an agy lead with no declared model is told to declare it"
  case "$out" in *"Install one"*) assert_exit 1 0 "$1: no install message for an unknown lead" ;; esac
}
test_an_unknown_lead_is_asked_to_declare_not_to_install() { _each_shell _preamble_declares; }
