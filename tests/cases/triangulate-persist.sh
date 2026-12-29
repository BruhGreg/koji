#!/usr/bin/env bash
# tests/cases/triangulate-persist.sh — koji-triangulate-persist's commands on a
# run folder of /triangulate: positions, voices, save. The rounds that make the
# folder are in triangulate-steps.sh.

TP="$KOJI/bin/koji-triangulate-persist"

_run_dir() {   # _run_dir <leg…> — round 1 answered by Claude and by each leg; the run dir is $R
  RUNN=$(( ${RUNN:-0} + 1 )); R="$TMP/run$RUNN"; mkdir -p "$R"   # a new dir each time: the run index keys on the name
  KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP" "$KOJI/bin/koji-scratch" snap "$R" > /dev/null   # Step 1 does it
  printf '%s\n' "$@" > "$R/legs"
  printf '## Position\nClaude view.\n' > "$R/round-1-claude.md"
  local l; for l in "$@"; do
    printf '## Position\n%s view.\n' "$l" > "$R/round-1-$l.md"
    printf '%s xhigh — ok\n' "$l" > "$R/round-1-$l.md.provider"
  done
}

# --- positions -------------------------------------------------------------------------
test_positions_name_every_voice_in_order() {
  _run_dir agy codex
  printf 'none - — codex: exit 75\n' > "$R/round-1-codex.md.provider"
  local out rc=0; out=$("$TP" positions "$R" 1 '###') || rc=$?
  assert_exit 0 "$rc"
  assert_eq "$(printf '### Claude\n\n## Position\nClaude view.\n\n### Outside voice (agy)\n\n## Position\nagy view.\n\n### Outside voice (codex)\n\n## Position\ncodex view.')" "$out" \
    "Claude first, then each leg; a pinned leg with no answer still names its family"
  out=$("$TP" positions "$R" 1 '####')
  assert_contains "#### Outside voice (agy)" "$out" "the heading level is the caller's"
}

test_positions_of_the_walk_name_who_answered() {
  _run_dir outside
  printf 'codex xhigh — ok\nagy: ⚠ a note\n' > "$R/round-1-outside.md.provider"
  assert_contains "### Outside voice (codex)" "$("$TP" positions "$R" 1 '###')" "the walk fell back to codex"
  printf 'none - — skipped (NO_CODEX=1)\n' > "$R/round-1-outside.md.provider"
  assert_contains "### Outside voice (none)" "$("$TP" positions "$R" 1 '###')" "no outside voice"
  rm -f "$R/round-1-outside.md.provider"
  assert_contains "### Outside voice (none)" "$("$TP" positions "$R" 1 '###')" "no record"
}

test_positions_print_nothing_when_a_position_is_missing() {
  local out rc
  _run_dir agy codex; rm -f "$R/round-1-codex.md"
  rc=0; out=$("$TP" positions "$R" 1 '###' 2>"$TMP/err") || rc=$?
  assert_exit 1 "$rc"; assert_eq "" "$out" "a save never writes half a section"
  assert_file_contains "round-1-codex.md is missing" "$TMP/err"
  _run_dir agy; rm -f "$R/legs"
  rc=0; out=$("$TP" positions "$R" 1 '###' 2>/dev/null) || rc=$?
  assert_exit 1 "$rc" "no legs file"
  _run_dir agy
  rc=0; "$TP" positions "$R" 1 'x' >/dev/null 2>&1 || rc=$?; assert_exit 1 "$rc" "a heading that is not a run of #"
  rc=0; "$TP" positions "$R" 1a '###' >/dev/null 2>&1 || rc=$?; assert_exit 1 "$rc" "a round that is not a number"
  printf 'gemini\n' > "$R/legs"
  rc=0; "$TP" positions "$R" 1 '###' >/dev/null 2>&1 || rc=$?; assert_exit 1 "$rc" "an unknown leg"
}

# --- voices ----------------------------------------------------------------------------
test_voices_list_every_round_and_leg() {
  _run_dir agy codex
  local f; for f in claude.md agy.md codex.md codex.md.provider; do cp "$R/round-1-$f" "$R/round-2-$f"; done
  printf 'none - — agy: exit 75\n' > "$R/round-2-agy.md.provider"
  assert_eq "$(printf 'round 1 outside voice: agy xhigh\nround 1 outside voice: codex xhigh\nround 2 outside voice: agy -\nround 2 outside voice: codex xhigh')" \
    "$("$TP" voices "$R")" "two rounds, two legs; a leg with no answer has no effort"
  _run_dir outside; printf 'none - — skipped (NO_CODEX=1)\n' > "$R/round-1-outside.md.provider"
  assert_eq "round 1 outside voice: none -" "$("$TP" voices "$R")" "Claude-only mode"
  rm -f "$R"/round-1-*
  assert_eq "" "$("$TP" voices "$R")" "no round"
}

# --- save (/triangulate Step 5) ----------------------------------------------------------
_kept() {   # _kept <leg…> — a finished run in $R, its synthesis, and the project $P with plans/ and research/
  _run_dir "$@"; P="$TMP/proj"; rm -rf "$P"; mkdir -p "$P/docs/plans" "$P/docs/research" "$P/src"
  printf 'root=%s\nplans=%s\nresearch=%s\n' "$P" "$P/docs/plans" "$P/docs/research" > "$R/scope"
  printf 'enum or `hybrid`, $(touch %s/ran)?\n' "$TMP" > "$R/question.txt"; echo 1 > "$R/round"
  printf 'Go hybrid.\n\nWith `$HOME` as it is.\n' > "$R/synthesis.md"
}
_save() { RC=0; OUT=$( cd "$P" && "$TP" save "$R" "$@" 2>&1 ) || RC=$?; }
_nothing_written() { assert_exit 1 "$RC" "$1: $OUT"; assert_eq "$BEFORE" "$(cd "$P" && find . -type f -exec cksum {} + | sort)" "$1: nothing written"; }

test_a_new_file_saves_every_voice() {
  _kept agy codex; _save new research/enum.md; assert_exit 0 "$RC" "$OUT"
  local f="$P/docs/research/enum.md"
  assert_contains "Saved synthesis to: $f" "$OUT"
  assert_eq "status: unvalidated" "$(sed -n 2p "$f")"; assert_file_contains "target: validation" "$f"
  assert_file_contains '# enum or `hybrid`, $(touch' "$f"; assert_file_contains 'With `$HOME` as it is.' "$f"
  [ ! -e "$TMP/ran" ]; assert_exit 0 $? "no text of the run ran in a shell"
  assert_file_contains "## Voice positions" "$f"; assert_file_contains "### Claude" "$f"
  assert_file_contains "### Outside voice (agy)" "$f"; assert_file_contains "### Outside voice (codex)" "$f"; assert_file_contains "codex view." "$f"
  _save new research/enum.md; assert_contains "enum-2.md" "$OUT" "a taken name is never written over"
  _save new plans/enum.md; assert_file_contains "status: pending" "$P/docs/plans/enum.md"; assert_file_contains "target: implementation" "$P/docs/plans/enum.md"
  _save new plans/; assert_contains "/docs/plans/enum-or-hybrid-touch" "$OUT" "without a slug the question gives one"
}

test_a_save_adds_to_a_doc_and_changes_nothing_else_in_it() {
  _kept agy codex; printf -- '---\nstatus: locked\n---\n\n# Plan\n' > "$P/docs/plans/p.md"; cp "$P/docs/plans/p.md" "$TMP/before.md"
  _save into docs/plans/p.md; assert_exit 0 "$RC" "$OUT"
  assert_eq "$(cat "$TMP/before.md")" "$(head -n 5 "$P/docs/plans/p.md")"
  assert_file_contains "## Triangulated decision: $(date +%Y-%m-%d) — enum or" "$P/docs/plans/p.md"
  assert_file_contains "### Outside voice (codex)" "$P/docs/plans/p.md"; assert_file_contains "</details>" "$P/docs/plans/p.md"
  _save into "$P/docs/research/../plans/p.md"; assert_exit 1 "$RC" "dots, also when they lead back"
}

test_a_save_uses_no_file_beside_the_doc_and_keeps_the_lead_of_the_run() {
  local f; _kept agy codex; echo "# Plan" > "$P/docs/plans/p.md"; for f in p new; do echo mine > "$P/docs/plans/$f.md.koji-tmp"; done
  f=$(ls -i "$P/docs/plans/p.md"); _save into docs/plans/p.md; assert_exit 0 "$RC" "$OUT"; assert_eq "$f" "$(ls -i "$P/docs/plans/p.md")" "the same file: an edit of the owner at this moment stays"
  _save new plans/new.md; assert_exit 0 "$RC" "$OUT"; for f in p new; do assert_eq mine "$(cat "$P/docs/plans/$f.md.koji-tmp")"; done
  ( cd "$P" && : > ref ); assert_eq "$(ls -l "$P/ref" | cut -c1-10)" "$(ls -l "$P/docs/plans/new.md" | cut -c1-10)" "the usual rights"; rm "$P/ref"
  echo "claude claude" > "$R/lead"; _save into docs/plans/p.md; assert_exit 0 "$RC" "$OUT"
  f=$(cksum < "$P/docs/plans/p.md"); echo "codex gpt" > "$R/lead"; _save into docs/plans/p.md; assert_exit 1 "$RC"; assert_contains "began under the lead 'codex gpt'" "$OUT"; assert_eq "$f" "$(cksum < "$P/docs/plans/p.md")"
}

test_a_topic_gets_a_dated_section_on_top() {
  _kept agy codex; printf '# Topic\n\n## Decisions\n\n### 2020-01-01 — old\n\n## Open questions\n' > "$P/docs/research/topic.md"
  _save topic topic "a short headline"; assert_exit 0 "$RC" "$OUT"
  local f="$P/docs/research/topic.md"
  assert_file_contains "### $(date +%Y-%m-%d) — a short headline" "$f"; assert_file_contains "#### Outside voice (agy)" "$f"
  assert_eq "$(date +%Y-%m-%d)" "$(sed -n 's/^### \([0-9-]*\) .*/\1/p' "$f" | head -n1)" "the newest first"
  assert_file_contains "### 2020-01-01 — old" "$f"; assert_file_contains "## Open questions" "$f"
  # The file went away meanwhile: the synthesis still gets a home.
  _save topic gone; assert_exit 0 "$RC" "$OUT"; assert_contains "is gone" "$OUT"; [ -s "$P/docs/research/gone.md" ]; assert_exit 0 $?; assert_file_not_contains "####" "$P/docs/research/gone.md" "the headings of a new file"
}

test_a_save_that_cannot_be_whole_writes_nothing() {
  local BEFORE; _kept agy codex; echo "# Doc" > "$P/docs/plans/p.md"; echo code > "$P/src/a.md"; ln -s "$P/src" "$P/docs/plans/link"
  BEFORE=$(cd "$P" && find . -type f -exec cksum {} + | sort)
  local t; for t in "$P/src/a.md" src/a.md docs/plans/../../src/a.md docs/plans/link/a.md docs/plans/none.md docs/plans; do _save into "$t"; _nothing_written "into $t"; done
  for t in plans/a/b.md plans/../x.md plans/.hidden.md /tmp/x.md notes/x.md plans/x plans/.md; do _save new "$t"; _nothing_written "new $t"; done
  for t in "" a/b ../x; do _save topic "$t"; _nothing_written "topic $t"; done
  ln -s "$P/src/a.md" "$P/docs/plans/file-link.md"; for t in docs/plans/file-link.md 'docs/plans/sub\..\..\src\a.md'; do _save into "$t"; _nothing_written "into $t"; done; _save topic .hidden; _nothing_written "a hidden topic"
  ln -s "$P/src/created.md" "$P/docs/plans/taken.md"; _save new plans/taken.md; assert_exit 0 "$RC" "$OUT"; [ ! -e "$P/src/created.md" ] && [ -f "$P/docs/plans/taken-2.md" ]; assert_exit 0 $? "never through a link that leads nowhere"; rm "$P/docs/plans/taken-2.md"
  printf ' \n' > "$R/synthesis.md"; _save new plans/x.md; _nothing_written "a blank synthesis"; assert_contains "synthesis.md is missing or empty" "$OUT"
  echo text > "$R/synthesis.md"; rm "$R/round-1-agy.md"
  for t in "new plans/x.md" "topic p" "into docs/plans/p.md"; do _save $t; _nothing_written "$t, a missing position"; done
  sed '/^research=/d' "$R/scope" > "$TMP/scope"; cp "$TMP/scope" "$R/scope"; _save into docs/plans/p.md; _nothing_written "a damaged scope"
  _save; assert_exit 2 "$RC" "no target"; _save new; assert_exit 2 "$RC"
}

test_voices_can_name_one_round() {
  _run_dir agy codex; local f; for f in claude.md agy.md codex.md codex.md.provider agy.md.provider; do cp "$R/round-1-$f" "$R/round-2-$f"; done
  assert_eq "$(printf 'round 2 outside voice: agy xhigh\nround 2 outside voice: codex xhigh')" "$("$TP" voices "$R" 2)"
}

# --- 0.16: the lead's file and heading carry the lead's own CLI ----------------------------
_lead_env() {   # _lead_env <VAR=value…> -- <command…>: only the given lead marker set
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u CODEX_SESSION_ID -u ANTIGRAVITY_CONVERSATION_ID \
    -u ANTIGRAVITY_TRAJECTORY_ID -u ANTIGRAVITY_ROOT_CONVERSATION_ID -u KOJI_LEAD_FAMILY \
    -u KOJI_ROLE -u KOJI_OUTSIDE_DEPTH KOJI_STATE_DIR="$TMP/state" ${envs[@]+"${envs[@]}"} "$@"
}

test_persist_reads_the_leads_own_file_and_names_the_lead() {
  local lead name marker
  for lead in codex agy; do
    if [ "$lead" = codex ]; then name=Codex; marker=CODEX_THREAD_ID=t1; else name=agy; marker=ANTIGRAVITY_CONVERSATION_ID=c1; fi
    _run_dir outside
    mv "$R/round-1-claude.md" "$R/round-1-$lead.md"
    out=$(_lead_env "$marker" -- "$TP" positions "$R" 1 '###')
    assert_eq "$(printf '### %s\n\n## Position\nClaude view.\n\n### Outside voice (none)\n\n## Position\noutside view.' "$name")" "$out" "$lead lead"
    assert_contains "round 1 outside voice: none -" "$(_lead_env "$marker" -- "$TP" voices "$R")" "$lead: voices sees the round by the lead's file"
    # the Claude-named file is not the lead's under this lead
    rm "$R/round-1-$lead.md"; printf 'x\n' > "$R/round-1-claude.md"
    RC=0; _lead_env "$marker" -- "$TP" positions "$R" 1 '###' > "$TMP/o" 2>&1 || RC=$?
    assert_exit 1 "$RC" "$lead: round-1-claude.md is not the lead's file"
    assert_contains "round-1-$lead.md is missing" "$(cat "$TMP/o")"
  done
}

test_persist_accepts_a_pinned_claude_leg_and_stops_on_an_unknown_lead() {
  _run_dir outside; printf 'claude\n' > "$R/legs"; printf '## Position\nc view.\n' > "$R/round-1-claude.md"
  printf 'claude max — ok\n' > "$R/round-1-claude.md.provider"
  # a pinned claude leg under a Codex lead: the outside leg's file is round-1-claude.md
  printf 'lead\n' > "$R/round-1-codex.md"
  out=$(_lead_env CODEX_THREAD_ID=t1 -- "$TP" positions "$R" 1 '###')
  assert_contains "### Outside voice (claude)" "$out"
  assert_contains "### Codex" "$out"
  RC=0; _lead_env KOJI_LEAD_FAMILY=bogus -- "$TP" positions "$R" 1 '###' > "$TMP/o" 2>&1 || RC=$?
  assert_exit 1 "$RC" "an unknown lead names no file"
}
