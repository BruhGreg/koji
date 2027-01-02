#!/usr/bin/env bash
# tests/cases/gate-critic.sh — critic=agy:MODEL:EFFORT at the gates of /duet-impl (0.22.2): agy makes the
# lead's own calls, first pass, cross, consult and substitute. The two callers are fakes.

_run_with() {   # _run_with <setup tuple> [VAR=value]: a run with one gate, prepared. R, G and S are set
  if [ ! -d "$TMP/k" ]; then
    _koji_tree "$TMP/k" koji-outside-exec koji-lead-exec koji-keepawake koji-outside-preflight
    local f; for f in koji-keepawake koji-outside-preflight; do printf '#!/bin/sh\nexit 0\n' > "$TMP/k/bin/$f"; done
    # An answer file holds one line per call: exit code, then the reply. The last one stays.
    cat > "$TMP/k/bin/koji-lead-exec" <<SH
#!/usr/bin/env bash
echo "\$*" >> "$TMP/lead-calls"; cat > "$TMP/lead-prompt"; [ ! -e "$TMP/during" ] || bash "$TMP/during"
a=\$(head -n1 "$TMP/lead"); sed 1d "$TMP/lead" > "$TMP/lead.new"; [ ! -s "$TMP/lead.new" ] || mv "$TMP/lead.new" "$TMP/lead"
echo "koji-used: high claude-opus-5-5" >&2; echo "\${a#* }"; exit "\${a%% *}"
SH
    cat > "$TMP/k/bin/koji-outside-exec" <<SH
#!/usr/bin/env bash
case " \$* " in *" --replay "*) exit 80 ;; esac
kind=""; p=""; for a in "\$@"; do [ "\$p" = --expect ] && kind="\$a"; p="\$a"; done; cat > /dev/null
[ ! -e "$TMP/during-outside" ] || bash "$TMP/during-outside"; echo "codex high — ok" > "\$4"; [ ! -e "$TMP/outside-down" ] || { echo "none - — down" > "\$4"; echo boom >&2; exit 1; }
cat "$TMP/outside-\$kind"
SH
    chmod +x "$TMP/k/bin/"*
  fi
  P="$TMP/proj"; rm -rf "$P" "$TMP/t" "$TMP"/lead* "$TMP"/outside-* "$TMP"/during*; mkdir -p "$P/.koji/plans" "$TMP/t" "$TMP/clis"; : > "$TMP/lead-calls"
  local c; for c in codex agy claude; do printf '#!/bin/sh\n' > "$TMP/clis/$c"; chmod +x "$TMP/clis/$c"; done
  ( cd "$P" && git init -q -b main && git config user.name t && git config user.email t@example.invalid && git config commit.gpgsign false
    printf 'docs_dir: .koji\n' > .koji.yaml; printf 'one\n' > a.txt; printf -- '---\nstatus: pending\n---\n\n# P\n<!-- gate: g -->\n' > .koji/plans/p.md; git add -A && git commit -qm init )
  export TMPDIR="$TMP/t" KOJI_STATE_DIR="$TMP/state" PATH="$TMP/clis:$(_clean_sys_path)"
  LEAD=(env "${2:-A=1}"); _g_start "$1"
}
_g_start() {
  _do env SETUP_RUN_ONLY=1 "$TMP/k/bin/koji-gate" start .koji/plans/p.md "$1"; assert_exit 0 "$RC" "$OUT"
  R=$(printf '%s\n' "$OUT" | sed -n 's/^RUN_DIR=//p'); _gate segment g; echo "Do it." > "$R/gate-$(cat "$R/gate")-phase.md"
  printf 'one\ntwo\n' > "$P/a.txt"; echo '0 []' > "$TMP/lead"; echo '[]' > "$TMP/outside-findings"; echo '[]' > "$TMP/outside-cross"
  _gate prepare; assert_exit 0 "$RC" "$OUT"; G="$R/gate-$(cat "$R/gate")-attempt-0"; S="$R/findings-$(cat "$R/gate")-attempt-0"
}
_do() { RC=0; OUT=$( cd "$P" && "${LEAD[@]}" "$@" 2>&1 ) || RC=$?; }
_gate() { local s="$1"; shift; _do "$TMP/k/bin/koji-gate" "$s" "$R" "$@"; }
_sent() { wc -l < "$TMP/lead-calls" | tr -d ' '; }
_high() { printf '[{"severity":"high","category":"%s","file":"a.txt","line":%s,"description":"bad","suggested_fix":{"kind":"code","details":"fix"},"confidence":0.9,"likelihood":"likely"}]' "$1" "$2"; }
# Where the array of a lead's call goes: the digest of its prompt is in the name.
_to() { local d; d=$(cksum < "$G-$1.prompt" | cut -d' ' -f1); case "$1" in *.cross|consult-*) echo "$G-$1.$d.json.tmp" ;; *) echo "$S-$1.$d.json.tmp" ;; esac; }
_array() { cp "$G-$1.out" "$(_to "$1")"; }   # the lead takes the array out of the reply
CRIT='critic=agy:claude-opus-5-5:high'

test_agy_makes_every_lead_call_of_a_gate() {
  _run_with "both|high|high|inherit|one|none|$CRIT"
  assert_contains "  claude: \"$TMP/k/bin/koji-gate\" call \"$R\" claude" "$OUT" "a command, no agent"; assert_not_contains "agent " "$OUT"
  _gate refresh; assert_contains "koji-gate\" call \"$R\" claude" "$OUT"
  _gate merge; assert_contains "the claude leg has no result yet, and nothing works on it — run it again now: \"$TMP/k/bin/koji-gate\" call" "$OUT"
  echo "0 $(_high bug 2)" > "$TMP/lead"; _gate call claude; assert_exit 0 "$RC" "$OUT"
  assert_contains "$G-claude.out" "$OUT"; assert_contains "$(_to claude)" "$OUT"; assert_contains "koji-gate\" reply \"$R\" claude" "$OUT"; assert_contains "agy high claude-opus-5-5" "$OUT" "who answered"; sed -i.bak 's,^name=.*,name=API / UI,' "$R/gate-$(cat "$R/gate").segment"; _gate call claude; assert_contains "Gate API / UI: the claude review ran on: agy high" "$OUT"; mv "$R/gate-$(cat "$R/gate").segment.bak" "$R/gate-$(cat "$R/gate").segment"
  assert_contains "--setup $R/duet-setup" "$(cat "$TMP/lead-calls")"; assert_file_contains "Do it." "$TMP/lead-prompt"; assert_file_contains "$(awk '/^### Read-only clause/{f=1;next} f&&/^> ?/{sub(/^> ?/,"");print;exit}' "$KOJI/references/reviewer-backend.md")" "$TMP/lead-prompt" "the read-only clause"
  _gate call claude; assert_contains "$G-claude.out" "$OUT"; assert_eq 1 "$(_sent)" "again: the reply that is there"
  _gate collect claude; assert_exit 0 "$RC"; assert_eq 1 "$(_sent)"; assert_contains "ran on: agy high" "$OUT"; assert_contains "reply \"$R\" claude" "$(printf '%s\n' "$OUT" | tail -n1)" "the last line is the next step"
  _gate call outside; assert_contains OK "$OUT"; _gate merge; assert_contains "the claude review has its reply in $G-claude.out" "$OUT" "nobody published it"; assert_not_contains "run it again" "$OUT"
  _array claude; _gate reply claude; assert_contains "claude leg = OK" "$OUT"; _gate call claude; assert_contains "there already" "$OUT"; assert_eq 1 "$(_sent)"
  # The cross leg and the consult go the same way.
  _high race 1 > "$TMP/outside-findings"; rm "$S-codex.json"; rm -f "$G-outside.exit" "$G-outside".provider*; _gate call outside; assert_contains OK "$OUT"
  _gate merge; assert_contains "claude: \"$TMP/k/bin/koji-gate\" call \"$R\" claude cross" "$OUT"
  echo '0 [{"fingerprint":"a.txt:1:race","verdict":"AGREE-HIGH","rationale":"yes"}]' > "$TMP/lead"; _gate call claude cross; _array claude.cross; _gate reply claude cross; assert_contains "cross leg = OK" "$OUT"
  echo '[{"fingerprint":"a.txt:2:bug","verdict":"AGREE-HIGH","rationale":"yes"}]' > "$TMP/outside-cross"; _gate call codex cross; assert_exit 0 "$RC" "$OUT"
  _gate merge; assert_contains "next: decide" "$OUT"; echo 0 > "$R/loop/gate-$(cat "$R/gate")/limit"; _gate decide; _gate consult-ask; assert_contains "claude (lead)" "$OUT"
  echo '{"a.txt:2:bug":"x","a.txt:1:race":"y"}' > "$G-consult-fixes.json"; _gate consult-prompts; assert_contains "claude: \"$TMP/k/bin/koji-gate\" call \"$R\" claude consult" "$OUT"
  _gate call claude consult; assert_exit 0 "$RC" "$OUT"; assert_contains "$(_to consult-claude)" "$OUT"; assert_eq 3 "$(_sent)"
  _gate after-consult; assert_contains "the claude consult has its reply in" "$OUT"
}

test_a_failed_critic_hands_the_call_to_the_lead_s_own_reviewer() {
  _run_with "both|high|high|inherit|one|none|$CRIT"; echo '1 no such model' > "$TMP/lead"; _gate call claude
  assert_exit 0 "$RC" "$OUT"; assert_contains "ended with exit 1" "$OUT"; assert_contains "claude: agent koji-reviewer-high, model inherit, prompt $G-claude.prompt; its array goes to $(_to claude)" "$OUT"
  _gate call claude; assert_contains "agent koji-reviewer-high" "$OUT" "asked again: the same line"; assert_eq 1 "$(_sent)"
  _gate merge; assert_contains "wait for its notification" "$OUT"; assert_contains "call \"$R\" claude" "$OUT" "an agent that never started can be found again"
  _gate refresh; assert_contains "claude: agent koji-reviewer-high" "$OUT" "a relisting does not go back to the critic"
  echo '[]' > "$(_to claude)"; _gate reply claude; assert_contains "claude leg = OK" "$OUT"; _gate call claude; assert_contains "there already" "$OUT"; _gate collect claude; assert_not_contains "agent " "$OUT" "nothing is left to start"; _gate refresh; assert_contains "has its reply there already" "$OUT"; assert_not_contains "agent " "$OUT"
  _run_with "both|high|high|inherit|one|none|$CRIT"; echo '1 no such model' > "$TMP/lead"; _gate call claude
  # It has two tries of its own, and no exit code of agy counts for it.
  echo '{}' > "$(_to claude)"; _gate reply claude; assert_contains "make the call once more" "$OUT"; echo '[]' > "$(_to claude)"; _gate reply claude; assert_contains "claude leg = OK" "$OUT"
  # Its two tries are used up: no more calls, and nothing to publish.
  _run_with "both|high|high|inherit|one|none|$CRIT"; echo '1 down' > "$TMP/lead"; _gate call claude; for i in 1 2; do echo '{}' > "$(_to claude)"; _gate reply claude; done; assert_contains "malformed twice" "$OUT"
  for i in collect call; do _gate $i claude; assert_exit 0 "$RC"; assert_contains "without a usable reply: MALFORMED" "$OUT"; assert_not_contains "agent " "$OUT"; done; assert_eq 1 "$(_sent)"
  _gate refresh; assert_contains "has ended without a usable reply: MALFORMED" "$OUT"; assert_not_contains "agent " "$OUT"
  # The step died after it handed the call over, with its claim: the reply of the lead's reviewer counts.
  _run_with "both|high|high|inherit|one|none|$CRIT"; echo '1 down' > "$TMP/lead"; _gate call claude; echo "999999 1" > "$G-claude.claim"; _gate refresh
  echo '[]' > "$(_to claude)"; _gate reply claude; assert_contains "claude leg = OK" "$OUT"; _gate merge; assert_not_contains "the claude leg has no result" "$OUT"
  # Under a Codex lead the takeover is a koji-lead-exec call of the lead, as without a critic.
  _run_with "both|high|high|inherit|one|none|critic=agy:gpt-6-astra:high" CODEX_THREAD_ID=t1; assert_contains "koji-gate\" call \"$R\" codex" "$OUT"
  echo '1 down' > "$TMP/lead"; _gate call codex; assert_contains "codex: effort high, prompt $G-codex.prompt" "$OUT"
  echo '[]' > "$(_to codex)"; _gate reply codex; assert_exit 1 "$RC" "that call has recorded nothing yet"; echo 0 > "$G-codex.out.exit"
  cp "$(_to codex)" "$TMP/array"; for i in refresh "call codex" merge; do _gate $i; assert_contains "has its reply in $G-codex.out — write its JSON array to $(_to codex)" "$OUT" "$i"; assert_not_contains "effort high, prompt" "$OUT"; done; cp "$TMP/array" "$(_to codex)"; _gate reply codex; assert_contains "codex leg = OK" "$OUT"
  # It timed out, and that is published: nothing to publish again.
  _run_with "both|high|high|inherit|one|none|critic=agy:gpt-6-astra:high" CODEX_THREAD_ID=t1; echo '1 down' > "$TMP/lead"; _gate call codex; echo 124 > "$G-codex.out.exit"
  _gate refresh; assert_contains "its result is not published — do that now: \"$TMP/k/bin/koji-gate\" reply \"$R\" codex" "$OUT"; _gate reply codex; assert_contains "TIMEOUT — unavailable" "$OUT"
  _gate refresh; assert_contains "without a usable reply: TIMEOUT" "$OUT"; assert_not_contains "reply \"$R\"" "$OUT"
}

test_a_malformed_reply_of_the_critic_is_asked_for_once_more() {
  _run_with "both|high|high|inherit|one|none|$CRIT"; printf '0 [{}]\n0 []\n' > "$TMP/lead"; _gate call claude; _array claude; _gate reply claude
  assert_contains "MALFORMED" "$OUT"; assert_contains "koji-gate\" call \"$R\" claude" "$OUT"
  echo '[]' > "$(_to claude)"; _gate reply claude; assert_exit 1 "$RC" "no second call was made"; [ ! -e "$S-claude.json" ] && [ ! -e "$G-claude.unavailable" ]; assert_exit 0 $?
  # Only the array of the reply to come counts: one that was written meanwhile is of an earlier reply.
  echo '0 no array' > "$TMP/lead"; _gate call claude; [ ! -e "$(_to claude)" ]; assert_exit 0 $?; _gate reply claude; assert_contains "malformed twice" "$OUT"
  _run_with "both|high|high|inherit|one|none|$CRIT"; printf '0 [{}]\n0 []\n' > "$TMP/lead"; _gate call claude; _array claude; _gate reply claude
  _gate call claude; assert_eq 2 "$(_sent)"; assert_file_contains "re-output ONLY the array" "$TMP/lead-prompt"; _array claude; _gate reply claude; assert_contains "claude leg = OK" "$OUT"
  _run_with "both|high|high|inherit|one|none|$CRIT"; echo '0 no array' > "$TMP/lead"; _gate call claude; _gate reply claude --failed MALFORMED; assert_contains "MALFORMED — once more" "$OUT"
  _gate reply claude --failed MALFORMED; assert_exit 1 "$RC" "the second call was not made"; [ ! -e "$G-claude.unavailable" ]; assert_exit 0 $?; _gate call claude; _gate reply claude; assert_contains "malformed twice — unavailable" "$OUT"
}

test_a_closed_gate_is_not_refreshed() {
  _run_with "both|high|high|inherit|one|none"; echo '[]' > "$(_to claude)"; _gate reply claude; _gate call outside; _gate merge; _gate decide; assert_contains PASS "$OUT"
  echo "More." >> "$R/gate-$(cat "$R/gate")-phase.md"; _gate refresh; assert_exit 1 "$RC"; assert_contains "is closed: nothing to refresh" "$OUT"; [ -e "$S-claude.json" ]; assert_exit 0 $? "its review stays"
  _gate prepare; assert_exit 1 "$RC"; assert_contains "is closed: nothing to prepare" "$OUT"; [ -e "$S-claude.json" ]; assert_exit 0 $?
  _gate decide; assert_exit 0 "$RC"; assert_contains "closed already, and its result stands" "$OUT"; assert_contains "Next: segment" "$OUT"; assert_eq 0 "$("$KOJI/bin/koji-loop" get "$R" "gate-$(cat "$R/gate")" round)" "no retry is spent"
  # Another result that comes late takes nothing away, and is not passed over in silence. The same one again is fine.
  _gate reply claude; assert_exit 0 "$RC" "$OUT"; _high race 1 > "$(_to claude)"; _gate reply claude; assert_exit 1 "$RC"; assert_contains "This other result of claude is not used" "$OUT"; assert_eq '[]' "$(cat "$S-claude.json")"; [ -s "$G-verdict.json" ] && [ -s "$(_to claude)" ]; assert_exit 0 $?
  _gate reply claude --failed ERROR; assert_exit 1 "$RC"; [ ! -e "$G-claude.unavailable" ] && [ -s "$S-claude.json" ]; assert_exit 0 $?
  _high race 1 > "$TMP/outside-findings"; rm -f "$G-outside.exit" "$G-outside".provider*; _gate call outside; assert_exit 1 "$RC"; assert_contains "is closed" "$OUT"; [ -s "$G-verdict.json" ]; assert_exit 0 $?
  # A gate that ended the run is closed too, and has no next segment.
  _run_with "both|high|high|inherit|one|none"; _high race 1 > "$(_to claude)"; _gate reply claude; _gate call outside; _gate merge
  echo '[{"fingerprint":"a.txt:1:race","verdict":"AGREE-HIGH","rationale":"yes"}]' > "$TMP/outside-cross"; _gate call codex cross; _gate merge; assert_contains "next: decide" "$OUT"
  printf '## Gate: g\n' > "$R/deferred-findings.md"; echo "BLOCKED (gate g: 1 unresolved HIGH)" > "$R/final-result"; _gate decide; assert_exit 0 "$RC" "$OUT"; assert_not_contains "closed already" "$OUT"; assert_not_contains "Next: segment" "$OUT"
}

test_a_claim_that_a_dead_step_left_never_holds_the_gate() {
  _run_with "both|high|high|inherit|one|none|$CRIT"; _gate call outside; _gate call claude; echo "999999 1" > "$G-claude.claim"
  _gate merge; assert_contains "has its reply in" "$OUT"; _array claude; _gate reply claude; assert_contains "claude leg = OK" "$OUT"; _gate merge; assert_contains "next: decide" "$OUT"
}

test_a_reply_to_an_older_prompt_never_counts() {
  _run_with "both|high|high|inherit|one|none|$CRIT"; _gate call claude; _array claude
  echo "More to read." >> "$R/gate-$(cat "$R/gate")-phase.md"; _gate refresh; assert_file_contains "More to read." "$G-claude.prompt"
  _gate reply claude; assert_exit 1 "$RC" "$OUT"; [ ! -e "$S-claude.json" ]; assert_exit 0 $?
  # The new reply has no array: the array of the old one is gone.
  echo '0 no array' > "$TMP/lead"; _gate call claude; assert_eq 2 "$(_sent)"; [ ! -e "$(_to claude)" ]; assert_exit 0 $?; _gate reply claude; assert_contains MALFORMED "$OUT"
  echo '0 []' > "$TMP/lead"; _gate call claude; _array claude; _gate reply claude; assert_contains "claude leg = OK" "$OUT"
  # Published, and then the prompt changes: that result does not count any more either.
  _gate call outside; echo "Still more." >> "$R/gate-$(cat "$R/gate")-phase.md"; _gate refresh; [ ! -e "$S-claude.json" ]; assert_exit 0 $?; _gate merge; assert_contains "the claude leg has no result yet, and nothing works on it" "$OUT"
  [ ! -e "$S-codex.json" ]; assert_exit 0 $? "the outside review neither"; assert_contains "the outside leg has no result yet" "$OUT"
  # The new prompt has two tries of its own, and nothing merges while its reply is not published.
  _run_with "both|high|high|inherit|one|none|$CRIT"; echo '0 no array' > "$TMP/lead"; for i in 1 2; do _gate call claude; _gate reply claude; done; assert_contains "malformed twice" "$OUT"
  echo "More." >> "$R/gate-$(cat "$R/gate")-phase.md"; _gate refresh; echo "0 $(_high bug 2)" > "$TMP/lead"; _gate call claude; _gate call outside; _gate merge; assert_contains "the claude review has its reply in" "$OUT"; assert_not_contains "next: decide" "$OUT"
  # So does the lead's own reviewer, after a takeover or without a critic.
  _run_with "both|high|high|inherit|one|none"; echo '[]' > "$(_to claude)"; _gate reply claude; _gate call outside; _gate refresh; _gate merge; assert_contains "next: decide" "$OUT" "the same prompt keeps its reviews"
  echo "More." >> "$R/gate-$(cat "$R/gate")-phase.md"; _gate refresh; assert_contains "claude: agent" "$OUT"; _gate merge; assert_contains "the claude leg has no result yet" "$OUT"; assert_contains "the outside leg has no result yet" "$OUT"; _gate decide; assert_exit 1 "$RC" "the old merge is void too"
  # A substitute reads the new prompt; the outside voice that failed before has no review to void.
  _run_with "codex|high|high|inherit|one|none"; : > "$TMP/outside-down"; _gate call outside; assert_contains unavailable "$OUT"; rm "$TMP/outside-down"; _gate merge; assert_contains "claude: agent" "$OUT"
  echo "More." >> "$R/gate-$(cat "$R/gate")-phase.md"; _gate refresh; assert_contains "claude: agent" "$OUT"; echo '[]' > "$(_to claude)"; _gate reply claude; _gate merge; assert_contains "next: decide" "$OUT"
  # After a confirm that failed there is nothing to refresh, and the pass on the lead's verdict stays.
  _run_with "claude-then-codex|high|high|inherit|one|none"; echo '[]' > "$(_to claude)"; _gate reply claude; _gate merge; _gate decide; _gate prepare; assert_contains "legs = outside" "$OUT"
  : > "$TMP/outside-down"; _gate call outside; _gate merge; assert_contains "passes on the lead's verdict alone" "$OUT"; echo "More." >> "$R/gate-$(cat "$R/gate")-phase.md"; _gate refresh; assert_exit 0 "$RC"; assert_contains "nothing to refresh" "$OUT"; assert_not_contains "call" "$OUT"
  _gate merge; assert_contains "next: decide" "$OUT"
  # The prompt changes while a call runs: its reply is about the earlier one.
  _run_with "both|high|high|inherit|one|none|$CRIT"; _gate call outside; echo "echo More. >> '$R/gate-$(cat "$R/gate")-phase.md'; '$TMP/k/bin/koji-gate' refresh '$R' > '$TMP/refreshed' 2>&1" > "$TMP/during"; _gate call claude; rm "$TMP/during"
  assert_file_contains "the claude review still works on an earlier question" "$TMP/refreshed"; _array claude; _gate reply claude; assert_contains "claude leg = OK" "$OUT"
  _gate merge; assert_contains "the claude leg answered an earlier prompt — run \"$TMP/k/bin/koji-gate\" refresh" "$OUT"; _gate refresh; _gate call claude; assert_eq 2 "$(_sent)"; assert_file_contains "More." "$TMP/lead-prompt"
}

test_refused_and_interrupted_calls_of_the_critic() {
  local rc; for rc in 78 79; do
    _run_with "both|high|high|inherit|one|none|$CRIT"; echo "$rc x" > "$TMP/lead"; _gate call claude; assert_exit "$rc" "$RC"; assert_contains "do not substitute" "$OUT"
    _gate merge; assert_exit "$rc" "$RC"; _gate call claude; assert_exit "$rc" "$RC"; assert_eq 1 "$(_sent)" "never sent again by itself"
    _gate prepare; echo '0 []' > "$TMP/lead"; _gate call claude; assert_exit 0 "$RC" "$OUT"
  done
  _run_with "both|high|high|inherit|one|none|$CRIT"; _gate collect claude; assert_exit 0 "$RC"; assert_eq 0 "$(_sent)" "collect never sends"
  "$KOJI/bin/koji-run-record" claim "$G-claude" $$; _gate call claude; assert_exit 2 "$RC" "one worker for a call"; _do "$TMP/k/bin/koji-run-record" progress "$R"; assert_contains "Active process: pid $$ (the lead's review, by agy)" "$OUT"; _gate merge; assert_contains "wait for its notification" "$OUT"
  rm "$G-claude.claim"
  # A failure that was recorded just before the step stopped is not paid for again.
  echo 1 > "$G-claude.out.exit"; : > "$G-claude.out"; _gate collect claude; assert_contains "agent koji-reviewer-high" "$OUT"; assert_eq 0 "$(_sent)"
  _run_with "both|high|high|inherit|one|none|$CRIT"
  # A takeover that stopped halfway is finished by the next call.
  echo '1 x' > "$TMP/lead"; _gate call claude; : > "$G-claude.critic"; echo 0 > "$G-claude.out.exit"; _gate call claude; assert_contains "agent koji-reviewer-high" "$OUT"; [ ! -e "$G-claude.critic" ] && [ ! -e "$G-claude.out.exit" ]; assert_exit 0 $?
}

test_who_makes_a_call_that_began_before_or_without_a_critic() {
  _run_with "both|high|high|inherit|one|none"; assert_contains "claude: agent koji-reviewer-high" "$OUT"; _gate call claude; assert_exit 79 "$RC"; assert_contains "never an outside voice" "$OUT"
  # The same files as an open run of 0.22.1 whose setup has a critic: its agent works already.
  echo "both|high|high|inherit|one|none|$CRIT" > "$R/duet-setup"; _gate refresh; assert_contains "claude: agent koji-reviewer-high" "$OUT"; echo '[]' > "$(_to claude)"; _gate reply claude; assert_contains "claude leg = OK" "$OUT"
  # A substitute for an outside voice that is down.
  _run_with "codex|high|high|inherit|one|none|$CRIT"; assert_not_contains "claude:" "$OUT"; : > "$TMP/outside-down"; _gate call outside; _gate merge; assert_contains "claude: \"$TMP/k/bin/koji-gate\" call \"$R\" claude" "$OUT"
  _gate call claude; _array claude; _gate reply claude; _gate merge; assert_contains "next: decide" "$OUT"; assert_eq "['claude']" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["reviewers"])' "$G-verdict.json")"
}

_more() { echo "$1" >> "$R/gate-$(cat "$R/gate")-phase.md"; _gate refresh; }   # the gate's prompt changes
_two_highs() {   # the lead has bug at 2, the outside voice race at 1, and both have checked the other's
  _run_with "both|high|high|inherit|one|none"; _high bug 2 > "$(_to claude)"; _gate reply claude; _high race 1 > "$TMP/outside-findings"; _gate call outside; _gate merge
  _cross race AGREE-HIGH; echo '[{"fingerprint":"a.txt:2:bug","verdict":"AGREE-HIGH","rationale":"yes"}]' > "$TMP/outside-cross"; _gate call codex cross; _gate merge; assert_contains "next: decide" "$OUT"
}
_cross() { printf '[{"fingerprint":"a.txt:1:%s","verdict":"%s","rationale":"so"}]' "$1" "$2" > "$(_to claude.cross)"; _gate reply claude cross; assert_contains "cross leg = OK" "$OUT"; }
_kind_of() { python3 -c 'import json,sys
v = json.load(open(sys.argv[1]))
print(" ".join(k for k in ("high_consensus", "high_contested", "medium", "low") for f in v.get(k) or [] if f["category"] == sys.argv[2]))' "$G-verdict.json" "$1"; }

test_an_array_that_answers_an_earlier_prompt_is_not_used() {
  local old; _run_with "both|high|high|inherit|one|none"; old=$(_to claude); _more "More to read."; [ "$old" != "$(_to claude)" ]; assert_exit 0 $?; assert_contains "$(_to claude)" "$OUT"
  _high bug 2 > "$old"; _gate reply claude; assert_exit 1 "$RC"; assert_contains "an answer to an earlier prompt of claude is not used" "$OUT"; assert_contains "$(_to claude)" "$OUT"
  [ ! -e "$S-claude.json" ] && [ ! -e "$G-claude.retried" ] && [ ! -e "$G-claude.unavailable" ]; assert_exit 0 $? "nothing changed"
  echo '[]' > "$(_to claude)"; _gate reply claude; assert_contains "claude leg = OK" "$OUT"
  # The second try of a malformed reply has a path of its own, and its prompt asks for the array.
  _run_with "both|high|high|inherit|one|none"; old=$(_to claude); echo '{}' > "$old"; _gate reply claude; assert_contains "$(_to claude)" "$OUT"; [ "$old" != "$(_to claude)" ]; assert_exit 0 $?
  assert_file_contains "re-output ONLY the array" "$G-claude.prompt"; _gate refresh; assert_eq 1 "$(grep -c 're-output ONLY the array' "$G-claude.prompt")"; assert_contains "$(_to claude)" "$OUT" "listed again: the same path"
  echo '[]' > "$old"; _gate reply claude; assert_exit 1 "$RC" "a second report of the first try"
  _gate reply claude; assert_exit 1 "$RC"; assert_contains "reply \"$R\" claude --call $(cksum < "$G-claude.prompt" | cut -d' ' -f1) --failed MALFORMED" "$OUT"; [ ! -e "$G-claude.unavailable" ]; assert_exit 0 $? "the step that ran twice does not end the call"
  _gate reply claude --failed MALFORMED; assert_contains "malformed twice — unavailable" "$OUT"
}

test_the_end_of_an_earlier_call_says_nothing_about_the_call_of_now() {
  local a b old; _run_with "both|high|high|inherit|one|none"; old=$(_to claude); a="--call $(cksum < "$G-claude.prompt" | cut -d' ' -f1)"; assert_contains "reply \"$R\" claude $a" "$OUT"
  _more "More to read."; b="--call $(cksum < "$G-claude.prompt" | cut -d' ' -f1)"; assert_contains "reply \"$R\" claude $b" "$OUT"; [ "$a" != "$b" ]; assert_exit 0 $?
  # The first review ends after the second has begun: without an array, with one, and as a failed call.
  # shellcheck disable=SC2086
  { _gate reply claude $a; assert_exit 1 "$RC"; assert_contains "the end of an earlier call of claude" "$OUT"
    _high bug 2 > "$old"; _gate reply claude $a; assert_exit 1 "$RC"; [ ! -e "$old" ]; assert_exit 0 $? "put aside"
    _gate reply claude $a --failed TIMEOUT; assert_exit 1 "$RC"
    [ ! -e "$S-claude.json" ] && [ ! -e "$G-claude.retried" ] && [ ! -e "$G-claude.unavailable" ]; assert_exit 0 $? "the second keeps both of its tries"
    echo '[]' > "$(_to claude)"; _gate reply claude $b; assert_exit 0 "$RC"; assert_contains "claude leg = OK" "$OUT"
    _gate reply claude $a; assert_exit 1 "$RC"; assert_eq '[]' "$(cat "$S-claude.json")" "its result stays"; }
  _gate reply claude --call; assert_exit 79 "$RC"; _gate reply claude --call x; assert_exit 79 "$RC"
}

test_a_malformed_reply_to_an_earlier_prompt_spends_no_try_of_the_new_one() {
  _run_with "both|high|high|inherit|one|none"; echo "no array" > "$TMP/outside-findings"; echo "echo More. >> '$R/gate-$(cat "$R/gate")-phase.md'; '$TMP/k/bin/koji-gate' refresh '$R'" > "$TMP/during-outside"
  _gate call outside; assert_contains MALFORMED "$OUT"; rm "$TMP/during-outside"; _gate refresh
  _gate call outside; assert_contains "run this call once more" "$OUT" "the new prompt has two tries"; [ ! -e "$G-outside.unavailable" ]; assert_exit 0 $?
  echo '[]' > "$TMP/outside-findings"; _gate call outside; assert_contains "outside leg = OK" "$OUT"
}

test_another_cross_answer_after_the_merge_counts() {
  _two_highs; assert_eq high_consensus "$(_kind_of race)"
  _cross race AGREE-HIGH; [ -s "$G-verdict.json" ]; assert_exit 0 $? "the same answer changes nothing"
  _cross race DISAGREE; [ ! -e "$G-verdict.json" ]; assert_exit 0 $?; _gate decide; assert_exit 1 "$RC"
  _gate merge; assert_contains "next: decide" "$OUT"; [ "$(_kind_of race)" != high_consensus ]; assert_exit 0 $? "$(_kind_of race)"; assert_eq high_consensus "$(_kind_of bug)" "the other answer stays"
  _gate reply claude cross --failed TIMEOUT; [ ! -e "$G-verdict.json" ]; assert_exit 0 $?; _gate merge; assert_contains "next: decide" "$OUT"
}

test_a_merge_after_a_consult_keeps_what_the_consult_withdrew() {
  _two_highs; echo 0 > "$R/loop/gate-$(cat "$R/gate")/limit"; _gate decide; _gate consult-ask; echo '{"a.txt:2:bug":"x","a.txt:1:race":"y"}' > "$G-consult-fixes.json"; _gate consult-prompts
  echo '[{"fingerprint":"a.txt:2:bug","verdict":"WITHDRAW","guidance":""},{"fingerprint":"a.txt:1:race","verdict":"WITHDRAW","guidance":""}]' | tee "$TMP/outside-consult" > "$(_to consult-claude)"
  _gate reply claude consult; assert_contains "consult = OK" "$OUT"; _gate call codex consult; _gate after-consult; assert_contains "every HIGH withdrawn" "$OUT"
  assert_eq '[]' "$(tr -d ' \n' < "$S.json")"; _gate merge; assert_exit 0 "$RC"; assert_contains "merged already" "$OUT"; assert_eq '[]' "$(tr -d ' \n' < "$S.json")" "they do not come back"
}

test_an_unattended_gate_that_ended_the_run_says_so_again() {
  _two_highs; : > "$R/unattended"; echo "BLOCKED (gate g: 1 unresolved HIGH)" > "$R/final-result"; _gate decide
  assert_exit 0 "$RC"; assert_contains "BLOCKED already" "$OUT"; assert_contains "Steps 4 & 6" "$OUT"; assert_not_contains "attempt 2" "$OUT"
  echo "BLOCKED (gate other: x)" > "$R/final-result"; _gate decide; assert_not_contains "BLOCKED already" "$OUT"
}
