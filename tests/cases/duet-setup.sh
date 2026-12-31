#!/usr/bin/env bash
# tests/cases/duet-setup.sh — koji-duet-setup: the tuple's only parser.

DS="$KOJI/bin/koji-duet-setup"

_ds() { "$DS" "$@" 2>"$TMP/ds.err"; }

test_defaults() {
  assert_eq "codex|xhigh|xhigh|inherit|one|auto" "$(_ds defaults)" "defaults"
}

test_outside_choices_per_gate_and_final() {
  local gate='codex|max|max|opus|both|none|agy=gemini-4-carbon:high,arbiter=agy:gemini-4-carbon:high'
  local final='codex|xhigh|max|opus|both|agy:xhigh+codex:xhigh|agy=gemini-4-neon:xhigh,agy.all=high:600,agy.2=max:2400'
  assert_eq "$gate" "$(_ds validate "$gate")"
  assert_eq 'agy high gemini-4-carbon 1800' "$(_ds resolve "$gate" agy)"
  assert_eq 'codex max inherit 1800' "$(_ds resolve "$gate" codex)"
  assert_eq 'agy high gemini-4-carbon 1800' "$(_ds resolve "$gate" arbiter)"
  assert_eq 'lead max opus 1800' "$(_ds resolve "$final" arbiter)"
  assert_eq 'agy xhigh gemini-4-neon 1800' "$(_ds resolve "$final" agy single)"
  assert_eq 'agy high gemini-4-neon 600' "$(_ds resolve "$final" agy 1)"
  assert_eq 'agy max gemini-4-neon 2400' "$(_ds resolve "$final" agy 2)"
  assert_eq 'codex xhigh inherit 1800' "$(_ds resolve "$final" codex 2)"
  assert_eq 'agy high gemini-4-neon 600' "$(_ds resolve "$final" agy 12)" "file group 12: the .all option"
  _ds fixed-deadline "$final" agy 12; assert_exit 0 $?; _ds fixed-deadline "$final" codex 12; assert_exit 1 $? "no option for it"
  local n; for n in 0 01 1x ''; do _ds resolve "$final" agy "$n" >/dev/null 2>&1; assert_exit 2 $? "[$n]"; done
  assert_eq 'codex high gpt-5.5 900' "$(_ds resolve "$gate,codex=gpt-5.5:high" codex)"
  assert_eq 'claude high sonnet 900' "$(_ds resolve "$gate,claude=sonnet:high" claude)"
  assert_eq 'agy max gemini-4-neon 1800' "$(_ds resolve 'both|high|high|inherit|both|agy:max|agy=gemini-4-neon:high' agy 4)"
  assert_contains "overrides agy=gemini-4-carbon:high,arbiter=agy:gemini-4-carbon:high" "$(_ds summary "$gate")"
}

test_the_lead_arbiter_can_have_its_own_model() {
  local t='codex|max|max|sonnet|both|none|arbiter=lead:fable:xhigh' rc=0 v
  assert_eq "$t" "$(KOJI_LEAD_FAMILY=claude _ds validate "$t")"
  assert_eq 'lead xhigh fable 1800' "$(KOJI_LEAD_FAMILY=claude _ds resolve "$t" arbiter)" "not the reviewers' model"
  assert_eq 'lead xhigh inherit 1800' "$(KOJI_LEAD_FAMILY=gpt _ds resolve "$t" arbiter)" "the effort applies, the model cannot"
  assert_file_contains "only a Claude Code lead can pick the arbiter's model" "$TMP/ds.err"
  assert_contains "arbiter=lead:fable:xhigh" "$(KOJI_LEAD_FAMILY=claude _ds merge "$t" 'claude|||')" "a lead-only strategy resets an outside arbiter only"
  for v in lead:haiku:high lead:fable lead:fable:low lead::high lead:inherit:high; do
    rc=0; _ds validate "codex|max|max|opus|both|none|arbiter=$v" >/dev/null || rc=$?; assert_exit 1 "$rc" "$v"
  done
}

test_override_merge_and_clear() {
  local t='both|max|xhigh|inherit|both|codex|agy=gemini-4-neon:xhigh,arbiter=agy'
  assert_eq "$t" "$(_ds merge "$t" '|||')" "a legacy overlay keeps the saved reviewer choices"
  assert_eq 'agy xhigh gemini-4-neon 1800' "$(_ds resolve "$t" arbiter)"
  assert_eq 'agy high gemini-4-carbon 1800' "$(_ds resolve "$(_ds merge "$t" '||||||agy=gemini-4-carbon:high')" arbiter)"
  assert_eq 'both|max|xhigh|inherit|both|claude+codex|agy=gemini-4-neon:xhigh,arbiter=agy' "$(_ds merge "$t" '|||||+claude')"
  assert_eq 'both|max|xhigh|inherit|both|codex' "$(_ds merge "$t" '||||||clear')"
}

test_single_pass_options() {
  local t='codex|xhigh|max|opus|both|agy+codex:high|agy=gemini-4-neon:xhigh,agy.single=high:3600,codex.all=max:2400'
  assert_eq "$t" "$(_ds validate "$t")"
  assert_eq 'agy high gemini-4-neon 3600' "$(_ds resolve "$t" agy)" "the provider's model, the pass's effort and seconds"
  assert_eq 'agy xhigh gemini-4-neon 1800' "$(_ds resolve "$t" agy 1)" "never an angle"
  assert_eq 'agy xhigh gemini-4-neon 1800' "$(_ds resolve "$t" agy base)" "base: the provider's own effort"
  assert_eq 'codex xhigh inherit 1800' "$(_ds resolve "$t" codex)" "angle options never reach a single pass"
  assert_eq 'codex max inherit 2400' "$(_ds resolve "$t" codex 1)"
  assert_eq 'agy high gemini-4-neon 3600' "$(_ds resolve "$t,arbiter=agy" arbiter)" "an arbiter without a pin is a single pass"
  assert_eq 'agy xhigh gemini-4-carbon 1800' "$(_ds resolve "$t,arbiter=agy:gemini-4-carbon:xhigh" arbiter)" "its own pin wins"
  assert_eq 'lead max opus 1800' "$(_ds resolve "$t,claude.single=high:60" arbiter)" "the native lead is not the Claude CLI"
  assert_eq 'codex high inherit 600' "$(_ds resolve "$(_ds merge "$t" '||||||codex.single=high:600')" codex)" "merged by key"
}

test_agy_with_another_family_names_the_right_choice() {
  local t='codex|xhigh|max|opus|one|none' rc=0
  _ds validate "$t|agy=gpt-6:high" >/dev/null || rc=$?
  assert_exit 1 "$rc"; assert_file_contains "agy reviews with Gemini models only, not 'gpt-6' — use codex=MODEL:EFFORT" "$TMP/ds.err"
  _ds merge "$t" '||||||agy=claude-opus-5:high' >/dev/null
  assert_file_contains "use strategy 'both' (a fresh reviewer of the lead's own family), with critic=agy:MODEL:EFFORT" "$TMP/ds.err" "a Claude lead, a Claude model"
  CODEX_THREAD_ID=x _ds validate "$t|agy=opus:high" >/dev/null
  assert_file_contains "use claude=MODEL:EFFORT" "$TMP/ds.err" "a Codex lead"
  CODEX_THREAD_ID=x _ds validate "$t|arbiter=agy:gpt-6:high" >/dev/null
  assert_file_contains "use strategy 'both'" "$TMP/ds.err" "a Codex lead, a GPT arbiter"
  _ds validate "$t|agy=gemini:high" >/dev/null
  assert_file_not_contains "Gemini models only" "$TMP/ds.err" "a bare Gemini word is only malformed"
}

test_refuse_invalid_overrides_and_deadlines() {
  local opt t='both|max|xhigh|inherit|both|agy' rc
  for opt in 'unknown=inherit:high' 'agy=gemini-4-neon:low' 'agy=claude-opus-5:high' 'codex=gemini-4-neon:max' \
    'agy=--model:high' 'codex=gpt-5;bad:max' 'arbiter=foo' 'arbiter=agy:gpt-5:high' 'arbiter=lead,arbiter=codex' \
    'agy=inherit:high,agy=inherit:high' 'agy=inherit:high,' 'agy.0=max:900' 'agy.6=max:900' 'agy.single=high' 'agy.single=low:900' 'agy.base=high:900' 'agy.all=xhigh:0' \
    'codex.3=high:-1' 'claude.4=high:1000000000' 'claude.4=high:1.5' 'agy.1=high:9:1'; do
    rc=0; _ds validate "$t|$opt" >/dev/null || rc=$?
    assert_exit 1 "$rc" "invalid setting [$opt]"
  done
}

test_validate_accepts_every_value() {
  assert_eq "both|max|max|inherit|one|auto"                "$(_ds validate 'both|max|max|inherit')"
  assert_eq "claude-then-codex|xhigh|high|sonnet|one|auto" "$(_ds validate 'claude-then-codex|xhigh|high|sonnet')"
  assert_eq "codex|high|inherit|fable|one|auto"            "$(_ds validate 'codex|high|inherit|fable')"
  assert_eq "claude|xhigh|xhigh|opus|one|auto"             "$(_ds validate 'claude|xhigh|xhigh|opus')"
  assert_eq "codex|max|xhigh|opus|both|claude+agy:high"    "$(_ds validate 'codex|max|xhigh|opus|both|claude+agy:high')" "the owners' setup"
  assert_eq "codex|max|xhigh|opus|both|none"               "$(_ds validate 'codex|max|xhigh|opus|both|none')"
}

test_a_4_field_tuple_reads_as_6() {
  # Saved and embedded tuples from before 0.13.0 keep working.
  assert_eq "codex|xhigh|xhigh|inherit|one|auto" "$(_ds validate 'codex|xhigh|xhigh|inherit')"
  assert_eq "one"  "$(_ds field 'codex|xhigh|xhigh|inherit' 5)"
  assert_eq "auto" "$(_ds field 'codex|xhigh|xhigh|inherit' 6)"
  assert_eq "codex|max|max|opus|one|auto" "$(_ds validate 'codex|max|max|opus||')" "empty fields 5-6 take the defaults"
}

test_validate_normalizes_case_and_whitespace() {
  assert_eq "both|max|max|inherit|one|auto" "$(_ds validate ' Both | MAX |max| Inherit ')" "case + spaces"
  assert_eq "codex|max|xhigh|opus|both|claude:max+agy" "$(_ds validate 'codex|max|xhigh|opus| BOTH | Claude:MAX + AGY ')"
}

test_validate_rejects_bad_field_count() {
  local rc=0 out
  out="$(_ds validate 'both|max|max')" || rc=$?
  assert_exit 1 "$rc" "3 fields"
  assert_eq "" "$out" "nothing on stdout"
  assert_contains "expected 6 fields" "$(cat "$TMP/ds.err")"
  rc=0; _ds validate 'both|max|max|inherit|extra' >/dev/null || rc=$?
  assert_exit 1 "$rc" "5 fields"
  rc=0; _ds validate 'both|max|max|inherit|both' >/dev/null || rc=$?
  assert_exit 1 "$rc" "5 fields, even with a valid VOICES: a miscounted overlay fails loudly"
  rc=0; _ds validate 'both|max|max|inherit|one|auto|x' >/dev/null || rc=$?
  assert_exit 1 "$rc" "7 fields"
}

test_validate_rejects_unknown_values() {
  local rc
  rc=0; _ds validate 'gemini|max|max|inherit' >/dev/null || rc=$?
  assert_exit 1 "$rc" "strategy"; assert_contains "unknown strategy" "$(cat "$TMP/ds.err")"
  rc=0; _ds validate 'both|medium|max|inherit' >/dev/null || rc=$?
  assert_exit 1 "$rc" "outside effort"; assert_contains "unknown outside effort" "$(cat "$TMP/ds.err")"
  rc=0; _ds validate 'both|max|low|inherit' >/dev/null || rc=$?
  assert_exit 1 "$rc" "claude effort"
  rc=0; _ds validate 'both|max|max|haiku' >/dev/null || rc=$?
  assert_exit 1 "$rc" "claude model"
  rc=0; _ds validate 'both|max|max|inherit|three|auto' >/dev/null || rc=$?
  assert_exit 1 "$rc" "voices"; assert_contains "unknown voices" "$(cat "$TMP/ds.err")"
  # The old v0.8.0 name is not a strategy any more.
  rc=0; _ds validate 'claude-rounds+codex-final|xhigh|xhigh|inherit' >/dev/null || rc=$?
  assert_exit 1 "$rc" "renamed strategy rejected"
}

test_fanout_grammar() {
  local rc f
  assert_eq "claude+agy:high"           "$(_ds field 'codex|max|xhigh|opus|both|agy:high+claude' 6)" "canonical order: claude, agy, codex"
  assert_eq "claude:inherit+codex"      "$(_ds field 'codex|max|xhigh|opus|both|codex+claude:inherit' 6)" "claude may inherit"
  assert_eq "claude:high+agy:xhigh+codex:max" "$(_ds field 'codex|max|xhigh|opus|both|codex:max+agy:xhigh+claude:high' 6)"
  for f in 'agy:inherit' 'codex:medium' 'claude:low' 'agy:' 'gemini' 'auto+claude' 'none+agy' 'claude+' '+claude' 'claude++agy' 'agy+agy' 'claude+claude:max'; do
    rc=0; _ds validate "codex|max|xhigh|opus|both|$f" >/dev/null || rc=$?
    assert_exit 1 "$rc" "fan-out [$f] is refused"
  done
  assert_contains "names agy twice" "$("$DS" validate 'codex|max|xhigh|opus|both|agy+agy:max' 2>&1)"
}

test_one_voice_keeps_an_outside_fanout_saved() {
  local out
  out="$("$DS" validate 'codex|max|xhigh|opus|one|claude+agy:high' 2>"$TMP/ds.err")"
  assert_eq "codex|max|xhigh|opus|one|claude+agy:high" "$out" "kept: fanout ignores it under one voice"
  assert_eq "0" "$(grep -c . "$TMP/ds.err")" "no stderr line"
  assert_eq "codex|max|xhigh|opus|both|agy+codex:max" "$(_ds validate 'codex|max|xhigh|opus|both|agy+codex:max')" "kept with both voices"
  assert_contains "fan-out claude (file groups instead above 300 KB) ·" "$(_ds summary 'codex|max|xhigh|opus|one|claude+agy:high') ·" "the summary shows only what this run uses"
  assert_contains "no fan-out" "$(_ds summary 'claude|max|xhigh|opus|both|agy:high')" "an outside entry under strategy claude"
}

test_merge_overlay_wins_per_field() {
  assert_eq "both|xhigh|xhigh|inherit|one|auto"  "$(_ds merge 'codex|xhigh|xhigh|inherit' 'both|||')" "strategy only"
  assert_eq "codex|max|high|sonnet|one|auto"     "$(_ds merge 'codex|xhigh|xhigh|inherit' '|max|high|sonnet')" "three fields"
  assert_eq "codex|xhigh|xhigh|inherit|one|auto" "$(_ds merge 'codex|xhigh|xhigh|inherit' '|||')" "empty overlay"
  assert_eq "codex|xhigh|xhigh|inherit|one|none" "$(_ds merge 'codex|xhigh|xhigh|inherit' '|||||none')" "a fan-out phrase ('quick')"
}

test_a_4_field_overlay_keeps_a_saved_pair() {
  local saved='codex|max|xhigh|opus|both|claude+agy:high'
  assert_eq "both|max|xhigh|opus|both|claude+agy:high" "$(_ds merge "$saved" 'both|||')" "4 fields leave VOICES and FANOUT alone"
  assert_eq "$saved" "$(_ds merge "$saved" '|||||')" "an empty 6-field overlay too"
  assert_eq "codex|high|high|opus|both|claude+agy:high" "$(_ds merge "$saved" '|high|high|')" "an effort phrase"
  # A phrase that names one provider sets VOICES=one; the agy fan-out stays saved
  # (koji-duet-backend fanout ignores it), so a later pair phrase brings it back.
  assert_eq "codex|max|xhigh|opus|one|claude+agy:high" "$(_ds merge "$saved" '||||one|')"
  assert_eq "$saved" "$(_ds merge "$(_ds merge "$saved" '||||one|')" '||||both|')" "the pair comes back whole"
}

test_a_plus_overlay_adds_to_the_saved_fanout() {
  local saved='codex|max|xhigh|opus|both|claude:max+agy:high'
  assert_eq "$saved" "$(_ds merge "$saved" '|||||+claude')" "a bare entry keeps the saved one (no silent downgrade)"
  assert_eq "codex|max|xhigh|opus|both|claude:high+agy:high" "$(_ds merge "$saved" '|||||+claude:high')" "an effort replaces it"
  assert_eq "codex|max|xhigh|opus|both|claude+agy:high" "$(_ds merge 'codex|max|xhigh|opus|both|agy:high' '|||||+claude')" "added, in family order"
  assert_eq "codex|max|xhigh|opus|both|claude" "$(_ds merge 'codex|max|xhigh|opus|both|auto' '|||||+claude')" "auto counts as empty"
  assert_eq "codex|max|xhigh|opus|both|none" "$(_ds merge "$saved" '|||||none')" "none still replaces"
  local rc=0; _ds merge "$saved" '|||||+bogus' >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" "an added entry is validated"
  local o
  for o in '++claude' '+claude+' '+claude:max+claude:bogus' '+none' '+auto'; do
    for saved in 'codex|max|xhigh|opus|both|auto' 'codex|max|xhigh|opus|both|agy:high'; do
      rc=0; _ds merge "$saved" "|||||$o" >/dev/null || rc=$?
      assert_exit 1 "$rc" "'$o' on '${saved##*|}' is refused, never dropped in silence"
      assert_contains "koji-duet-setup:" "$(cat "$TMP/ds.err")"
    done
  done
}

test_merge_rejects_invalid_inputs() {
  local rc
  rc=0; _ds merge 'nope|xhigh|xhigh|inherit' '|||' >/dev/null || rc=$?
  assert_exit 1 "$rc" "invalid base"
  rc=0; _ds merge 'codex|xhigh|xhigh|inherit' 'both||' >/dev/null || rc=$?
  assert_exit 1 "$rc" "overlay with 3 fields"
  rc=0; _ds merge 'codex|xhigh|xhigh|inherit' '|banana||' >/dev/null || rc=$?
  assert_exit 1 "$rc" "overlay with bad value"
  rc=0; _ds merge 'codex|xhigh|xhigh|inherit' '|||||agy:low' >/dev/null || rc=$?
  assert_exit 1 "$rc" "overlay with a bad fan-out"
}

_with_fake_clis() {
  local d="$TMP/fake-clis" c
  mkdir -p "$d"
  for c in "$@"; do
    printf '#!/bin/sh\nexit 0\n' > "$d/$c"
    chmod +x "$d/$c"
  done
  printf '%s:%s' "$d" "$(_clean_sys_path)"
}

test_summary() {
  local p; p="$(_with_fake_clis agy codex claude)"
  # Order-neutral on purpose: which outside voice runs (agy, codex) is the
  # outside_order setting, so one voice is never named.
  assert_eq "both families · outside max (one voice) · claude max/inherit · fan-out auto"                         "$(PATH="$p" _ds summary 'both|max|max|inherit')"
  assert_eq "Claude reviews, outside voice confirms · outside xhigh (one voice) · claude high/opus · fan-out auto" "$(PATH="$p" _ds summary 'claude-then-codex|xhigh|high|opus')"
  assert_eq "outside voice only · outside max (agy + codex) · claude xhigh/opus · fan-out claude+agy:high (file groups instead above 300 KB)"        "$(PATH="$p" _ds summary 'codex|max|xhigh|opus|both|claude+agy:high')"
  assert_eq "Claude only · outside high · claude inherit/sonnet · no fan-out"                                     "$(PATH="$p" _ds summary 'claude|high|inherit|sonnet|both|none')"
}

test_one_named_provider() {
  local p v t; p="$(_with_fake_clis agy codex claude)"
  for v in agy codex claude; do
    assert_eq "codex|max|max|opus|$v|auto" "$(_ds validate "codex|max|max|opus|$v|auto")" "$v"
  done
  t='both|max|xhigh|opus|codex|claude+agy:max+codex:high'
  assert_eq "both families · outside max (codex only) · claude xhigh/opus · fan-out claude+codex:high (file groups instead above 300 KB)" "$(PATH="$p" _ds summary "$t")" "its own fan-out entry runs, agy's waits"
  assert_contains "fan-out claude:max+claude-cli:high" "$(PATH="$p" KOJI_LEAD_FAMILY=gpt "$DS" summary 'both|max|xhigh|opus|claude|claude:max+agy+claude-cli:high')" "the same under a Codex lead"
  # "codex only" over a saved lead-only setup must bring an outside review back.
  assert_eq 'codex|high|high|opus|codex|auto' "$(_ds merge 'claude|high|high|opus|one|auto' '||||codex|')"
  assert_eq 'claude|high|high|opus|both|auto' "$(_ds merge 'claude|high|high|opus|one|auto' '||||both|')" "a pair phrase names no strategy"
  assert_eq 'claude|high|high|opus|codex|auto' "$(_ds merge 'codex|high|high|opus|codex|auto' 'claude|||||')" "a stated strategy wins"
  assert_eq 'both|high|high|opus|codex|auto' "$(_ds merge 'both|high|high|opus|one|auto' '||||codex|')" "any other strategy stays"
}

test_critic_option() {
  local b='both|high|high|opus|one|auto' o
  assert_eq "agy xhigh claude-opus-5-5 1800" "$(KOJI_LEAD_FAMILY=claude _ds resolve "$b|critic=agy:claude-opus-5-5:xhigh,agy.single=high:60" critic)" "its own pin, not a single-pass option"
  assert_eq "" "$(KOJI_LEAD_FAMILY=claude _ds resolve "$b" critic)" "none set"
  assert_eq "" "$(KOJI_LEAD_FAMILY=claude _ds resolve "$b|critic=agy:gemini-4-neon:high" critic)" "another family than the lead's: not used"
  assert_contains "not of the lead's family (claude)" "$(KOJI_LEAD_FAMILY=claude "$DS" resolve "$b|critic=agy:gemini-4-neon:high" critic 2>&1)" "and says why"
  assert_eq "lead high opus 900" "$(_ds resolve "$b|critic=agy:claude-opus-5-5:xhigh" arbiter)" "the arbiter never reads it"
  assert_eq "agy high gemini-helium 1800" "$(KOJI_LEAD_FAMILY=gemini _ds resolve "$b|critic=agy:gemini-helium:high" critic)" "a Gemini model with no number in its name"
  for o in agy:opus:high agy:claude:high agy:inherit:high agy:claude-opus-5-5 agy:claude-opus-5-5:low agy:claude-router-5:high agy:claude-opus:high agy:gemini-pro:high agy:gemini-helium-router:high codex:gpt-5.5:high lead 'agy:claude-opus-5-5;x:high'; do
    _ds validate "$b|critic=$o" >/dev/null && _fail "critic=$o was accepted" || _ok
  done
}

test_field() {
  local t='claude-then-codex|max|high|opus|both|agy:high'
  assert_eq "claude-then-codex" "$(_ds field "$t" 1)"
  assert_eq "max"      "$(_ds field "$t" 2)"
  assert_eq "high"     "$(_ds field "$t" 3)"
  assert_eq "opus"     "$(_ds field "$t" 4)"
  assert_eq "both"     "$(_ds field "$t" 5)"
  assert_eq "agy:high" "$(_ds field "$t" 6)"
  local rc=0; _ds field 'both|max|max|inherit' 7 >/dev/null || rc=$?
  assert_exit 2 "$rc" "index out of range"
}

test_usage_errors() {
  local rc=0; _ds >/dev/null || rc=$?
  assert_exit 2 "$rc" "no subcommand"
  rc=0; _ds validate >/dev/null || rc=$?
  assert_exit 2 "$rc" "validate without tuple"
}

test_usage_prints_the_whole_header() {
  local first last args rc
  first=$(sed -n 2p "$DS" | sed 's/^# \{0,1\}//')
  last=$(awk 'NR > 1 && !/^#/ { print prev; exit } { prev = $0 }' "$DS" | sed 's/^# \{0,1\}//')
  for args in "" "bogus" "merge only-one"; do
    rc=0
    # shellcheck disable=SC2086
    "$DS" $args > "$TMP/usage.out" 2> "$TMP/usage.err" || rc=$?
    assert_exit 2 "$rc" "usage for '$args'"
    assert_eq "" "$(cat "$TMP/usage.out")" "help goes to stderr only"
    assert_eq "$first" "$(head -n1 "$TMP/usage.err")" "starts at the header's first line"
    assert_eq "$last" "$(tail -n1 "$TMP/usage.err")" "ends at the header's last line"
    assert_file_not_contains "set -euo pipefail" "$TMP/usage.err"
  done
}

test_output_is_one_line() {
  assert_eq "1" "$(_ds validate 'both|max|max|inherit' | wc -l | tr -d ' ')"
  assert_eq "1" "$(_ds summary 'codex|max|xhigh|opus|both|claude+agy:high' | wc -l | tr -d ' ')"
}

test_summary_names_the_voices_the_lead_allows() {
  local p; p="$(_with_fake_clis agy codex claude)"
  local t='codex|max|xhigh|opus|both|auto' e=(env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u ANTIGRAVITY_CONVERSATION_ID -u KOJI_LEAD_FAMILY KOJI_STATE_DIR="$TMP/state" PATH="$p")
  assert_contains "(agy + codex)" "$("${e[@]}" "$DS" summary "$t")" "Claude Code"
  assert_contains "(agy + claude)" "$("${e[@]}" CODEX_THREAD_ID=t "$DS" summary "$t")" "Codex"
  assert_contains "(codex + claude)" "$("${e[@]}" KOJI_LEAD_FAMILY=gemini "$DS" summary "$t")" "agy on Gemini"
  "${e[@]}" ANTIGRAVITY_CONVERSATION_ID=ds-c "$KOJI/bin/koji-lead" set claude-opus-5-5 >/dev/null 2>&1
  assert_contains "(one voice: under the agy lead only codex may serve)" "$("${e[@]}" ANTIGRAVITY_CONVERSATION_ID=ds-c "$DS" summary "$t")" "agy on Claude"
  "${e[@]}" ANTIGRAVITY_CONVERSATION_ID=ds-g "$KOJI/bin/koji-lead" set gpt-5.5 >/dev/null 2>&1
  assert_contains "(one voice: under the agy lead only claude may serve)" "$("${e[@]}" ANTIGRAVITY_CONVERSATION_ID=ds-g "$DS" summary "$t")" "agy on GPT"
}

test_lead_angle_efforts() {
  local t='codex|xhigh|max|opus|both|claude+agy:high' o p
  assert_eq "$t|lead.4=high,lead.1=xhigh" "$(_ds validate "$t|lead.4=high,LEAD.1=xhigh")"
  assert_eq high "$(_ds resolve "$t|lead.4=high" lead 4)"
  assert_eq "" "$(_ds resolve "$t|lead.4=high" lead 3)" "no option: nothing, the caller keeps the fan-out effort"
  assert_eq "" "$(_ds resolve "$t|lead.4=high" lead 7)" "file group 7 has no option of its own"
  assert_eq "$t|lead.1=max,lead.4=xhigh" "$(_ds merge "$t|lead.4=high,lead.1=max" '||||||lead.4=xhigh')"
  assert_eq "lead max opus 1800" "$(_ds resolve "$t|lead.4=high" arbiter)" "the arbiter never reads it"
  for o in lead.0=high lead.6=high lead.4=low lead.4=inherit lead.4=high:900 lead.all=high lead.single=high lead=high lead.4=high,lead.4=max; do
    _ds validate "$t|$o" >/dev/null && _fail "$o was accepted" || _ok
  done
  for o in '' 0 single base x; do _ds resolve "$t" lead "$o" >/dev/null 2>&1; assert_exit 2 $? "lead [$o]"; done
  _ds resolve "$t" lead >/dev/null 2>&1; assert_exit 2 $? "lead needs an angle"
}

test_lead_off() {
  local p t='codex|xhigh|max|opus|both|none' o; p="$(_with_fake_clis agy codex claude)"
  assert_eq "$t|agy=gemini-4-neon:high,lead=off" "$(_ds validate "$t|agy=gemini-4-neon:high,lead=off")"
  assert_eq "$t" "$(_ds validate "$t|lead=on")" "on is the default"
  assert_eq "$t|agy=gemini-4-neon:high,lead.4=high" "$(_ds validate "$t|agy=gemini-4-neon:high,lead=on,lead.4=high")"
  assert_eq "$t|agy=gemini-4-neon:high" "$(_ds merge "$t|lead=off,agy=gemini-4-neon:high" '||||||lead=on')" "on removes a saved off"
  assert_eq "$t|agy=gemini-4-neon:high,lead=off" "$(_ds merge "$t|agy=gemini-4-neon:high" '||||||lead=off')"
  for o in lead= lead=no lead=opus:high lead=off,lead=on; do _ds validate "$t|$o" >/dev/null && _fail "$o was accepted" || _ok; done
  assert_eq "lead max opus 1800" "$(_ds resolve "$t|lead=off" arbiter)" "the lead still rules"
  assert_eq "lead max opus 1800" "$(_ds resolve "$t|lead=off,arbiter=lead" arbiter)"
  assert_eq "agy high gemini-4-neon 1800" "$(_ds resolve "$t|lead=off,arbiter=agy:gemini-4-neon:high" arbiter)"
  assert_contains "· final review without the lead · overrides lead=off" "$(PATH="$p" _ds summary "$t|lead=off")"
  assert_contains "· final review without the lead" "$(PATH="$p" KOJI_LEAD_FAMILY=gpt _ds summary "$t|lead=off")"
  assert_not_contains "without the lead" "$(PATH="$p" _ds summary "$t")"
  # The fan-out it shows is what will run: the lead has none.
  assert_contains "· no fan-out · final review without the lead" "$(PATH="$p" _ds summary 'codex|xhigh|max|opus|both|auto|lead=off')"
  assert_contains "· no fan-out · final review without the lead" "$(PATH="$p" _ds summary 'codex|xhigh|max|opus|both|claude|lead=off')"
  assert_contains "fan-out agy:high (file" "$(PATH="$p" _ds summary 'codex|xhigh|max|opus|both|claude+agy:high|lead=off')"
  assert_contains "fan-out claude (file" "$(PATH="$p" _ds summary 'codex|xhigh|max|opus|one|claude|lead=off')" "not used: the lead fans out"
  assert_contains "fan-out agy:high (file" "$(PATH="$p" KOJI_LEAD_FAMILY=gpt _ds summary 'codex|xhigh|max|opus|both|claude:max+agy:high|lead=off')" "a Codex lead"
  # Asking for the lead's angles over a saved lead=off brings the lead back.
  assert_eq 'codex|xhigh|max|opus|both|claude' "$(_ds merge "$t|lead=off" '|||||claude')"
  assert_eq 'codex|xhigh|max|opus|both|claude:max+agy|agy=gemini-4-neon:high' "$(_ds merge "$t|lead=off,agy=gemini-4-neon:high" '|||||claude:max+agy')"
  assert_eq 'codex|xhigh|max|opus|both|codex:high' "$(KOJI_LEAD_FAMILY=gpt _ds merge "$t|lead=off" '|||||codex:high')" "a Codex lead, by its own name"
  assert_eq 'codex|xhigh|max|opus|both|codex:high|lead=off' "$(_ds merge "$t|lead=off" '|||||codex:high')" "an outside voice under a Claude lead"
  # "lead=off, deep review": the depth words come as a second overlay and must not undo the first.
  assert_eq 'codex|xhigh|max|opus|both|claude|lead=off' "$(_ds merge "$(_ds merge "$t" '||||||lead=off')" '|||||+claude')"
  assert_eq 'codex|xhigh|max|opus|both|claude+agy|lead=off' "$(_ds merge 'codex|xhigh|max|opus|both|claude|lead=off' '|||||+agy')" "agy alone was asked for"
  assert_eq 'codex|xhigh|max|opus|both|claude-cli|lead=off' "$(_ds merge "$t|lead=off" '|||||claude-cli')" "the outside Claude CLI is not the lead"
  assert_eq 'codex|xhigh|max|opus|both|claude|lead=off' "$(_ds merge "$t|lead=off" '|||||claude|lead=off')" "an explicit lead=off wins"
  for o in 'codex|xhigh|max|opus|one|none' 'codex|xhigh|max|opus|agy|none' 'claude|xhigh|max|opus|both|none'; do
    assert_contains "lead=off not used (it needs two outside voices)" "$(PATH="$p" _ds summary "$o|lead=off")" "$o"
  done
  mkdir -p "$TMP/off-excl"; echo "$t|lead=off" > "$TMP/off-excl/duet-setup"; echo gpt > "$TMP/off-excl/exclude-families"
  assert_contains "lead=off not used" "$(PATH="$p" _ds summary "$TMP/off-excl/duet-setup")" "an excluded family, as final-legs"
}

test_summary_names_the_options_this_lead_cannot_use() {
  # 2026-12-27: claude.4=high:1800 under a Claude lead looked accepted and did nothing.
  local p; p="$(_with_fake_clis agy codex claude)"
  local t='codex|max|xhigh|opus|both|claude+agy|claude.4=high:1800,agy.2=high:900,claude.all=max:1800'
  local e=(env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u ANTIGRAVITY_CONVERSATION_ID -u KOJI_LEAD_FAMILY KOJI_STATE_DIR="$TMP/state" PATH="$p")
  assert_contains "· not used under this lead: claude.4 (use lead.4), claude.all" "$("${e[@]}" "$DS" summary "$t")" "a Claude lead"
  assert_not_contains "not used" "$("${e[@]}" CODEX_THREAD_ID=t "$DS" summary "$t")" "a Codex lead uses all three"
  assert_contains "· not used under this lead: codex.3 (use lead.3)" "$("${e[@]}" CODEX_THREAD_ID=t "$DS" summary "$t,codex.3=high:900")"
  assert_not_contains "not used" "$("${e[@]}" "$DS" summary 'codex|max|xhigh|opus|both|claude|lead.4=high,arbiter=agy,agy=gemini-4-neon:high')"
  assert_eq "$t" "$(_ds validate "$t")" "named, not refused: a saved setup can serve another lead"
}

test_summary_shows_an_active_outside_fanout_entry_under_a_codex_lead() {
  local p; p="$(_with_fake_clis agy codex claude)"
  local e=(env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u ANTIGRAVITY_CONVERSATION_ID -u KOJI_LEAD_FAMILY KOJI_STATE_DIR="$TMP/state" PATH="$p")
  assert_contains "fan-out agy:high" "$("${e[@]}" CODEX_THREAD_ID=t "$DS" summary 'both|xhigh|high|opus|both|agy:high')" "Codex lead, both voices: agy's entry runs"
  assert_contains "no fan-out" "$("${e[@]}" CODEX_THREAD_ID=t "$DS" summary 'both|xhigh|high|opus|one|agy:high')" "one voice: the entry waits"
}

test_summary_respects_path_and_exclude_families() {
  # P6 #2: under Codex when claude is missing from PATH, pair collapses to one voice and drops agy fan-out.
  rm -rf "$TMP/fake-only-agy"; mkdir -p "$TMP/fake-only-agy"
  printf '#!/bin/sh\nexit 0\n' > "$TMP/fake-only-agy/agy"; chmod +x "$TMP/fake-only-agy/agy"
  local p_agy="$TMP/fake-only-agy:$(_clean_sys_path)"
  local e=(env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u ANTIGRAVITY_CONVERSATION_ID -u KOJI_LEAD_FAMILY KOJI_STATE_DIR="$TMP/state" PATH="$p_agy")
  local out
  out="$("${e[@]}" CODEX_THREAD_ID=t "$DS" summary 'both|xhigh|high|opus|both|agy:high')"
  assert_contains "(one voice: under the Codex lead only agy may serve)" "$out" "missing claude collapses pair in summary"
  assert_contains "no fan-out" "$out" "missing claude suppresses phantom agy fan-out"

  # exclude-families next to setup file narrows eligible voices too.
  local p_all; p_all="$(_with_fake_clis agy codex claude)"
  mkdir -p "$TMP/run-excl"
  printf 'codex|max|xhigh|opus|both|agy:high\n' > "$TMP/run-excl/duet-setup"
  printf 'claude\n' > "$TMP/run-excl/exclude-families"
  out="$(env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u ANTIGRAVITY_CONVERSATION_ID -u KOJI_LEAD_FAMILY KOJI_STATE_DIR="$TMP/state" PATH="$p_all" CODEX_THREAD_ID=t "$DS" summary "$TMP/run-excl/duet-setup")"
  assert_contains "(one voice: under the Codex lead only agy may serve)" "$out" "exclude-families excludes claude in summary"
}

test_lead_only_drops_an_inherited_outside_arbiter() {
  local t='both|max|xhigh|inherit|both|codex|agy=gemini-4-neon:xhigh,arbiter=agy'
  assert_eq 'lead xhigh inherit 1800' "$(_ds resolve "$(_ds merge "$t" 'claude|||')" arbiter)"
  assert_eq 'agy xhigh gemini-4-neon 1800' "$(_ds resolve "$(_ds merge "$t" 'claude||||||arbiter=agy')" arbiter)" "explicit independent arbiter"
  assert_eq 'lead high inherit 900' "$(_ds resolve "$(_ds merge "$t" 'claude||high||||clear')" arbiter)"
}
