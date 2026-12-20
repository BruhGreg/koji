#!/usr/bin/env bash
# tests/cases/triangulate-persist.sh — koji-triangulate-persist's run-dir
# commands (positions, voices), and the /triangulate blocks around them: Step 1
# writes the legs, 2b dispatches and collects one leg at a time, Step 5 saves
# every voice, Step 6 keeps an unattended run. The blocks are cut out of
# triangulate/SKILL.md, so the tests exercise exactly what an agent runs.

SKILL="$KOJI/triangulate/SKILL.md"
TP="$KOJI/bin/koji-triangulate-persist"

_cut() {   # _cut <text before the block> <out> [stub dir]: helpers → this checkout; koji-outside-exec → <stub dir>
  python3 -I - "$SKILL" "$1" "$2" "${3:-}" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index(sys.argv[2]); j = s.index("```bash", i) + len("```bash\n"); k = s.index("\n```", j)
b = s[j:k]
if sys.argv[4]:
    b = b.replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/bin/koji-outside-exec", '"' + sys.argv[4] + '"/koji-outside-exec')
open(sys.argv[3], "w").write(b.replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
}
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

# --- Step 1: the legs, the agy model, the unattended marker ------------------------------
_step1() {   # _step1 "<VAR=value …>" <installed CLI…> → RC, OUT; the run dir is $R; koji-config reads $TMP/state
  local vars="$1" c; shift
  rm -rf "$TMP/t" "$TMP/fake"; mkdir -p "$TMP/t" "$TMP/fake" "$TMP/state"
  for c in "$@"; do printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/fake/$c"; chmod +x "$TMP/fake/$c"; done
  _cut "## Step 1 — Setup" "$TMP/step1.sh"
  # shellcheck disable=SC2086 # word splitting of the assignments is the point
  RC=0; OUT=$( export KOJI TMPDIR="$TMP/t" PROJECT_ROOT="$TMP" PATH="$TMP/fake:$(_clean_sys_path)" KOJI_STATE_DIR="$TMP/state"
    env $vars bash "$TMP/step1.sh" 2>&1 ) || RC=$?
  R=$(ls -d "$TMP/t"/triangulate-* 2>/dev/null | head -n1)
}

test_step_1_writes_the_pair_the_model_and_the_marker() {
  rm -f "$TMP/state/config.yaml"
  _step1 "VOICES=both AGY_MODEL=gemini-4-carbon UNATTENDED=1 STANCES=convention,principled" agy codex
  assert_exit 0 "$RC" "$OUT"
  assert_eq "$(printf 'agy\ncodex')" "$(cat "$R/legs")"
  assert_eq gemini-4-carbon "$(cat "$R/agy-model" 2>/dev/null)"
  [ -f "$R/unattended" ]; assert_exit 0 $? "Step 6 reads the marker in its own shell"
  assert_contains "Voices: claude agy codex (agy on gemini-4-carbon)" "$OUT"
  assert_contains ", unattended" "$OUT"
  assert_eq principled "$(sed -n 1p "$R/outside-context")" "2b's fresh shells get the outside stance from a file"
  assert_contains "(repo: $(basename "$TMP"); branch: " "$(sed -n 2p "$R/outside-context")" "and the project context"
  assert_contains "agy cannot search the web this run" "$OUT" "a pinned agy without bypass: said at Step 1, not after the round"
}

test_step_1_warns_about_agy_only_when_it_is_pinned_without_bypass() {
  printf 'agy_bypass: yes\n' > "$TMP/state/config.yaml"
  _step1 "VOICES=both" agy codex
  assert_not_contains "agy cannot search the web" "$OUT" "bypass on"
  rm -f "$TMP/state/config.yaml"
  _step1 "" agy codex
  assert_not_contains "agy cannot search the web" "$OUT" "the walk falls back to codex"
  assert_eq "" "$(head -n1 "$R/outside-context")" "no stance: an empty first line"
}

test_step_1_stops_before_a_run_dir_without_the_project_root() {
  _cut "## Step 1 — Setup" "$TMP/step1.sh"; rm -rf "$TMP/t"; mkdir -p "$TMP/t"
  local rc=0; ( export KOJI TMPDIR="$TMP/t"; unset PROJECT_ROOT; bash "$TMP/step1.sh" ) >/dev/null 2>&1 || rc=$?
  assert_ne 0 "$rc"
  assert_eq "" "$(ls "$TMP/t")" "no run dir with a context that names no repo"
}

test_step_1_defaults_to_one_voice_and_says_why_a_pair_cannot_run() {
  _step1 "" agy codex
  assert_eq outside "$(cat "$R/legs")" "no phrase: the walk"
  if [ -e "$R/agy-model" ] || [ -e "$R/unattended" ]; then _fail "a marker with no phrase"; else _ok; fi
  assert_contains "Voices: claude outside" "$OUT"
  _step1 "VOICES=both" codex
  assert_eq outside "$(cat "$R/legs")" "one CLI installed"
  assert_contains "not on PATH" "$OUT" "the line that says why"
  _step1 "VOICES=both NO_CODEX=1" agy codex
  assert_eq outside "$(cat "$R/legs")" "Claude-only mode keeps one placeholder leg"
}

test_a_named_provider_is_not_lost_to_the_saved_order() {
  # The saved order allows only agy, which is gone; codex is installed and the user named it.
  _step1 "" codex; printf 'outside_order: agy\n' > "$TMP/state/config.yaml"
  _cut "If no outside voice is installed" "$TMP/pre.sh"; echo 'echo "mode=${NO_CODEX:-0}"' >> "$TMP/pre.sh"
  _pre() { ( export KOJI PATH="$TMP/fake:$(_clean_sys_path)" KOJI_STATE_DIR="$TMP/state"; env "$@" bash "$TMP/pre.sh" ) 2>&1; }
  assert_contains "mode=0" "$(_pre VOICES=codex)"; assert_contains "mode=1" "$(_pre VOICES=one)" "without a name: lead-only, as before"
  _step1 "VOICES=codex" codex; assert_exit 0 "$RC" "$OUT"; assert_eq codex "$(cat "$R/legs")"
  _step1 "VOICES=codex" agy; assert_exit 1 "$RC" "named and not installed: stop"
  rm -f "$TMP/state/config.yaml"
}

# --- 2b: one block per leg, pinned, with the run's agy model ---------------------------
_dispatch() {   # _dispatch <LEG|-> <ROUND> → RC; the stub writes <record>.args/.model
  mkdir -p "$TMP/stub"
  cat > "$TMP/stub/koji-outside-exec" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$4.args"; printf '%s' "${KOJI_AGY_MODEL-unset}" > "$4.model"
cat > /dev/null; printf 'stub xhigh — ok\n' > "$4"; printf '## Position\nstub view.\n'
STUB
  chmod +x "$TMP/stub/koji-outside-exec"
  _cut "Otherwise dispatch normally:" "$TMP/dispatch.sh" "$TMP/stub"
  printf 'xhigh|1800\n' > "$R/codex-settings"
  [ -e "$R/outside-context" ] || printf '\n(repo: r; branch: b)\n' > "$R/outside-context"
  RC=0
  ( export KOJI RUN_DIR="$R" PROJECT_ROOT="$TMP" QUESTION="enum or hybrid?" ROUND="$2"
    [ "$1" = - ] || export LEG="$1"
    bash "$TMP/dispatch.sh" ) > "$TMP/out" 2>&1 || RC=$?
}

test_each_leg_is_its_own_pinned_dispatch() {
  _run_dir agy codex; printf 'gemini-4-carbon\n' > "$R/agy-model"
  _dispatch agy 2
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq 0 "$(cat "$R/round-2-agy.md.exit")"
  assert_file_contains "You are one of 3 AI voices" "$R/round-2-agy.md.prompt"
  assert_file_contains "Also answering: Claude and codex." "$R/round-2-agy.md.prompt"
  assert_eq "$(printf -- '--expect\nprose\n--leg\nagy')" "$(tail -n 4 "$R/round-2-agy.md.provider.args")" "pinned to its leg"
  assert_eq "$R/round-2-agy.md.provider" "$(sed -n 4p "$R/round-2-agy.md.provider.args")" "the leg's own record"
  assert_eq gemini-4-carbon "$(cat "$R/round-2-agy.md.provider.model")" "round N passes the run's agy model"
  _dispatch codex 2
  assert_file_contains "Also answering: Claude and agy." "$R/round-2-codex.md.prompt"
  assert_contains "--leg codex" "$(tr '\n' ' ' < "$R/round-2-codex.md.provider.args")"
}

test_one_voice_walks_the_order_without_a_model() {
  _run_dir outside
  _dispatch outside 1
  assert_exit 0 "$RC"
  assert_file_contains "You are one of 2 AI voices" "$R/round-1-outside.md.prompt"
  assert_file_contains "Also answering: Claude." "$R/round-1-outside.md.prompt"
  assert_contains "--leg outside" "$(tr '\n' ' ' < "$R/round-1-outside.md.provider.args")"
  assert_eq "" "$(cat "$R/round-1-outside.md.provider.model")" "no model named: agy's own"
}

test_the_stance_and_the_project_context_reach_every_leg() {
  _run_dir agy codex; printf 'principled\n(repo: proj; branch: main)\n' > "$R/outside-context"
  _dispatch codex 1
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains 'argue strongly for the "principled" position' "$R/round-1-codex.md.prompt"
  assert_file_contains "(repo: proj; branch: main)" "$R/round-1-codex.md.prompt"
  assert_file_not_contains "This is round" "$R/round-1-codex.md.prompt" "round 1 has no earlier positions"
  rm -f "$R/outside-context"   # the block _dispatch cut, run without the file it would write
  RC=0; ( export KOJI RUN_DIR="$R" PROJECT_ROOT="$TMP" QUESTION=q ROUND=1 LEG=agy; bash "$TMP/dispatch.sh" ) >/dev/null 2>&1 || RC=$?
  assert_exit 79 "$RC" "no outside-context: a broken block, never a prompt with a hole"
  assert_eq 79 "$(cat "$R/round-1-agy.md.exit")"
  if [ -e "$R/round-1-agy.md.provider.args" ]; then _fail "a provider was called"; else _ok; fi
}

test_round_n_adds_every_earlier_position_from_files() {
  _run_dir agy codex
  # A position is data: a backtick or $( ) in it must reach the prompt as text.
  printf '## Position\nRun `touch %s/ran1` and $(touch %s/ran2) on $HOME.\n' "$TMP" "$TMP" > "$R/round-1-claude.md"
  printf 'none - — codex: exit 75\n' > "$R/round-1-codex.md.provider"
  _dispatch agy 2
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  local p="$R/round-2-agy.md.prompt"
  assert_file_contains "This is round 2. Every voice's round-1 position follows." "$p"
  assert_file_contains '# Outside voice (codex)' "$p" "a failed pinned leg keeps its family's name"
  assert_file_contains 'Run `touch' "$p"
  assert_file_contains '$(touch' "$p"
  assert_file_contains 'on $HOME.' "$p"
  if [ -e "$TMP/ran1" ] || [ -e "$TMP/ran2" ]; then _fail "a position ran in the shell"; else _ok; fi
  rm -f "$R/round-1-codex.md" "$R"/round-2-agy.md.*
  _dispatch agy 2
  assert_exit 79 "$RC" "a missing earlier position stops the round"
  if [ -e "$R/round-2-agy.md.provider.args" ]; then _fail "a provider was called"; else _ok; fi
}

test_a_block_with_no_leg_never_dispatches() {
  _run_dir agy codex
  _dispatch - 1
  assert_ne 0 "$RC"
  assert_file_contains "LEG unset" "$TMP/out"
  if ls "$R"/*.args >/dev/null 2>&1; then _fail "a provider was called"; else _ok; fi
}

test_collection_reads_its_own_leg() {
  _run_dir agy codex
  _cut "When an outside leg's notification arrives" "$TMP/collect.sh"
  printf '0\n' > "$R/round-1-codex.md.exit"; printf '## Position\nfresh codex.\n' > "$R/round-1-codex.md.raw"
  printf '75\n' > "$R/round-1-agy.md.exit"; printf 'none - — agy: exit 75\n' > "$R/round-1-agy.md.provider"
  local rc l
  for l in codex agy; do
    rc=0; ( export KOJI RUN_DIR="$R" ROUND=1 LEG="$l"; bash "$TMP/collect.sh" ) > "$TMP/out" 2>&1 || rc=$?
    assert_exit 0 "$rc" "$l"
  done
  assert_file_contains "fresh codex." "$R/round-1-codex.md"
  assert_file_contains "(outside voice failed to respond)" "$R/round-1-agy.md" "the failed leg, and only it"
  printf '79\n' > "$R/round-1-agy.md.exit"
  rc=0; ( export KOJI RUN_DIR="$R" ROUND=1 LEG=agy; bash "$TMP/collect.sh" ) >/dev/null 2>&1 || rc=$?
  assert_exit 79 "$rc" "a malformed block stops the run"
}

test_collection_skips_a_leg_whose_placeholder_is_in_place() {
  _run_dir outside; rm "$R/round-1-outside.md" "$R/round-1-outside.md.provider"
  _cut "write a placeholder file so the synthesis" "$TMP/place.sh"
  local rc=0 l out; ( export KOJI RUN_DIR="$R" ROUND=1 NO_CODEX=1; bash "$TMP/place.sh" ) > /dev/null 2>&1 || rc=$?
  assert_exit 0 "$rc" "the placeholder"
  _cut "When an outside leg's notification arrives" "$TMP/collect.sh"
  rc=0; out=$( export KOJI RUN_DIR="$R" ROUND=1 LEG=outside; bash "$TMP/collect.sh" 2>&1 ) || rc=$?
  assert_exit 0 "$rc" "collection of a skipped leg: $out"
  assert_file_contains "lead-only triangulation" "$R/round-1-outside.md" "the placeholder is kept"
  assert_contains "outside voice: none" "$out" "the record line is still printed"
}

test_a_breaker_record_does_not_skip_collection() {
  # The skip needs BOTH the exact placeholder record and a non-empty .md; each guard is tested alone.
  # The breaker's real exit code is 124 (koji-outside-exec), so a falling-through leg writes the timeout line.
  _cut "When an outside leg's notification arrives" "$TMP/collect.sh"
  local rc out
  # 1. a breaker record with a .md already in place: not skipped
  _run_dir agy
  printf '## Position\nstale words.\n' > "$R/round-1-agy.md"
  printf '124\n' > "$R/round-1-agy.md.exit"; printf 'none - — skipped: agy timed out earlier in this run\n' > "$R/round-1-agy.md.provider"
  rc=0; out=$( export KOJI RUN_DIR="$R" ROUND=1 LEG=agy; bash "$TMP/collect.sh" 2>&1 ) || rc=$?
  assert_exit 0 "$rc" "$out"
  assert_file_contains "outside voice timeout" "$R/round-1-agy.md" "a breaker record with a .md is a failure, not a skip"
  assert_not_contains "stale words" "$(cat "$R/round-1-agy.md")" "the stale .md is replaced"
  # 2. the exact placeholder record but no .md: not skipped
  _run_dir agy; rm -f "$R/round-1-agy.md"
  printf '124\n' > "$R/round-1-agy.md.exit"; printf 'none - — skipped (NO_CODEX=1)\n' > "$R/round-1-agy.md.provider"
  rc=0; out=$( export KOJI RUN_DIR="$R" ROUND=1 LEG=agy; bash "$TMP/collect.sh" 2>&1 ) || rc=$?
  assert_exit 0 "$rc" "$out"
  assert_file_contains "outside voice timeout" "$R/round-1-agy.md" "a placeholder record without its .md is not a skip"
  # 3. both: the breaker record and no .md
  _run_dir agy; rm -f "$R/round-1-agy.md"
  printf '124\n' > "$R/round-1-agy.md.exit"; printf 'none - — skipped: agy timed out earlier in this run\n' > "$R/round-1-agy.md.provider"
  rc=0; out=$( export KOJI RUN_DIR="$R" ROUND=1 LEG=agy; bash "$TMP/collect.sh" 2>&1 ) || rc=$?
  assert_exit 0 "$rc" "$out"
  assert_file_contains "outside voice timeout" "$R/round-1-agy.md" "a real failure is written up, not skipped"
}

# --- Step 5: every write saves every voice -----------------------------------------------
_save_env() { export KOJI RUN_DIR="$R" ROUND=1 QUESTION="enum or hybrid?" SYNTHESIS_PARAGRAPH="Go hybrid." \
  PROJECT_ROOT="$TMP" PLANS_DIR="$TMP/plans" RESEARCH_DIR="$TMP/research"; }

test_a_new_file_saves_every_voice() {
  _run_dir agy codex; rm -rf "$TMP/plans" "$TMP/research"
  _cut "### Save-as-new write" "$TMP/save.sh"
  local rc=0; ( _save_env; export SAVE_AS=research/enum.md; bash "$TMP/save.sh" ) > "$TMP/out" 2>&1 || rc=$?
  assert_exit 0 "$rc" "$(cat "$TMP/out")"
  local f="$TMP/research/enum.md"
  assert_file_contains "## Voice positions" "$f"
  assert_file_contains "### Outside voice (agy)" "$f"
  assert_file_contains "### Outside voice (codex)" "$f"
  assert_file_contains "codex view." "$f"
  rm -rf "$TMP/research"; rm -f "$R/round-1-agy.md"
  rc=0; ( _save_env; export SAVE_AS=research/enum.md; bash "$TMP/save.sh" ) >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" "a missing position"
  if [ -e "$TMP/research/enum.md" ]; then _fail "a file without every voice was written"; else _ok; fi
}

test_an_append_and_a_fold_in_save_every_voice() {
  _run_dir agy codex; rm -rf "$TMP/plans" "$TMP/research"; mkdir -p "$TMP/plans" "$TMP/research"
  printf '# Topic\n\n## Decisions\n' > "$TMP/research/topic.md"
  _cut "### Append-to-topic-file write" "$TMP/append.sh"
  local rc=0; ( _save_env; export OVERLAP_TARGET=topic CONTENT_AREA_SLUG=topic; bash "$TMP/append.sh" ) > "$TMP/out" 2>&1 || rc=$?
  assert_exit 0 "$rc" "$(cat "$TMP/out")"
  assert_file_contains "#### Outside voice (agy)" "$TMP/research/topic.md"
  assert_file_contains "#### Outside voice (codex)" "$TMP/research/topic.md"
  printf '# Plan\n' > "$TMP/plans/p.md"
  _cut "### Branch A — anchored" "$TMP/fold.sh"
  grep -v '^ANCHOR="<' "$TMP/fold.sh" > "$TMP/fold2.sh"   # the agent fills the anchor; the test exports it
  rc=0; ( _save_env; export ANCHOR="$TMP/plans/p.md"; bash "$TMP/fold2.sh" ) > "$TMP/out" 2>&1 || rc=$?
  assert_exit 0 "$rc" "$(cat "$TMP/out")"
  assert_file_contains "### Outside voice (codex)" "$TMP/plans/p.md"
  assert_file_contains "</details>" "$TMP/plans/p.md"
}

# --- Step 6: an unattended run keeps its positions for the caller ----------------------
test_step_6_keeps_an_unattended_run() {
  _cut "## Step 6 — Cleanup" "$TMP/step6.sh"
  local sh out
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    _run_dir agy codex; : > "$R/unattended"
    out=$( export KOJI RUN_DIR="$R" KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP"; "$sh" "$TMP/step6.sh" 2>&1 )
    [ -d "$R" ]; assert_exit 0 $? "$sh: kept"
    assert_contains "Process artifacts kept at: $R" "$out" "$sh: the caller gets the path"
    assert_contains "round 1 outside voice: codex xhigh" "$out"
    [ -f "$R/koji-done" ]; assert_exit 0 $? "$sh: finished, and finish removed nothing"
    _run_dir agy codex
    out=$( export KOJI RUN_DIR="$R" KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP"; "$sh" "$TMP/step6.sh" 2>&1 )
    [ ! -e "$R" ]; assert_exit 0 $? "$sh: attended: finish removed the run dir: $out"
    assert_contains "koji cleanup:" "$out" "$sh: finish's line"
    _run_dir agy codex
    out=$( export KOJI RUN_DIR="$R" KEEP=1 KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP"; "$sh" "$TMP/step6.sh" 2>&1 )
    [ -d "$R" ]; assert_exit 0 $? "$sh: KEEP=1 still keeps"
    [ -f "$R/keep" ]; assert_exit 0 $? "$sh: and writes the keep file"
  done
}

test_step_1_snaps_and_writes_the_keep_file() {
  _step1 "" agy codex
  [ -s "$R/snapshot" ] && [ -d "$R/work" ]; assert_exit 0 $? "the run dir has a snapshot and work/: $OUT"
  [ ! -e "$R/keep" ]; assert_exit 0 $? "no keep file by default"
  _step1 "KEEP=1" agy codex
  [ -f "$R/keep" ]; assert_exit 0 $? "KEEP=1 writes the keep file"
  _step1 "UNATTENDED=1" agy codex
  [ -f "$R/keep" ]; assert_exit 0 $? "an unattended run is kept"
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

test_the_outside_prompt_names_the_lead_by_its_real_name() {
  _run_dir outside
  CODEX_THREAD_ID=t1 _dispatch outside 1
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_file_contains "Also answering: Codex." "$R/round-1-outside.md.prompt"
}
