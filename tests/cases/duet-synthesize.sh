#!/usr/bin/env bash
# tests/cases/duet-synthesize.sh — bin/koji-duet-synthesize, both forms.
#
# The old form (--claude/--codex/--b-backend, two slots named by role) stays
# for skills that were already running when koji was upgraded: it must give
# today's output byte for byte (tests/fixtures/synth-old-golden.txt, written by
# the 0.12.3 script). The family form (--slot FAMILY=FILE) is the 0.13.0 one.

SYNTH="$KOJI/bin/koji-duet-synthesize"

# Two minimal findings arrays: one shared fingerprint (consensus) + one solo
# each, so the synthesizer exercises a real merge rather than empty input.
_fixtures() {
  cat > "$TMP/claude.json" <<'JSON'
[
  {"file": "a.py", "line": 10, "category": "correctness", "severity": "medium",
   "title": "off-by-one", "detail": "loop overruns"},
  {"file": "b.py", "line": 3, "category": "style", "severity": "low",
   "title": "claude-only", "detail": "naming"}
]
JSON
  cat > "$TMP/codex.json" <<'JSON'
[
  {"file": "a.py", "line": 10, "category": "correctness", "severity": "medium",
   "title": "off-by-one", "detail": "loop overruns"},
  {"file": "c.py", "line": 7, "category": "security", "severity": "low",
   "title": "codex-only", "detail": "unescaped input"}
]
JSON
}

# _field <json-file> <python-expr over `d`> — echo one value from the verdict.
_field() {
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print($2)" "$1"
}

test_default_b_backend_is_codex() {
  _fixtures
  "$SYNTH" --claude "$TMP/claude.json" --codex "$TMP/codex.json" \
    --out "$TMP/v-default.json" >/dev/null 2>&1
  assert_eq codex  "$(_field "$TMP/v-default.json" 'd["reviewer_backends"]["b"]')" "default b"
  assert_eq claude "$(_field "$TMP/v-default.json" 'd["reviewer_backends"]["a"]')" "slot a"
}

test_b_backend_claude_is_recorded() {
  _fixtures
  "$SYNTH" --claude "$TMP/claude.json" --codex "$TMP/codex.json" \
    --out "$TMP/v-claude.json" --b-backend claude >/dev/null 2>&1
  assert_eq claude "$(_field "$TMP/v-claude.json" 'd["reviewer_backends"]["b"]')" "--b-backend claude"
  assert_eq claude "$(_field "$TMP/v-claude.json" 'd["reviewer_backends"]["a"]')" "slot a unchanged"
}

test_slot_identifiers_unchanged() {
  _fixtures
  "$SYNTH" --claude "$TMP/claude.json" --codex "$TMP/codex.json" \
    --out "$TMP/v-slots.json" --b-backend claude >/dev/null 2>&1
  assert_eq 'claude,codex' \
    "$(_field "$TMP/v-slots.json" '",".join(d["reviewers"])')" "reviewers stay A/B slots"
  # The consensus finding still says agreed_by ["claude","codex"] — slot names.
  assert_eq 'claude,codex' \
    "$(_field "$TMP/v-slots.json" '",".join((d["medium"]+d["low"])[0]["agreed_by"])')" \
    "agreed_by stays A/B slots"
}

test_rejects_unknown_backend() {
  _fixtures
  "$SYNTH" --claude "$TMP/claude.json" --codex "$TMP/codex.json" \
    --out "$TMP/v-bad.json" --b-backend gemini >/dev/null 2>&1
  assert_ne 0 "$?" "unknown --b-backend value is rejected"
}

test_b_backend_agy_and_none_are_recorded() {
  # The outside voice that answered (agy or codex) or `none` on a degraded run.
  local b
  for b in agy none; do
    _fixtures
    "$SYNTH" --claude "$TMP/claude.json" --codex "$TMP/codex.json" \
      --out "$TMP/v-$b.json" --b-backend "$b" >/dev/null 2>&1
    assert_eq "$b" "$(_field "$TMP/v-$b.json" 'd["reviewer_backends"]["b"]')" "--b-backend $b"
  done
}

test_snapshot_stale_forces_reject() {
  # An embedded final review whose tree moved fails closed, whatever it found.
  printf '[]\n' > "$TMP/empty.json"
  "$SYNTH" --claude "$TMP/empty.json" --codex "$TMP/empty.json" \
    --out "$TMP/v-stale.json" --snapshot-stale >/dev/null 2>&1 || true
  assert_eq REJECT "$(_field "$TMP/v-stale.json" 'd["verdict"]')" "no findings, still REJECT"
  assert_eq 1 "$(_field "$TMP/v-stale.json" 'd["exit_code"]')"
  assert_eq True "$(_field "$TMP/v-stale.json" 'd["snapshot_stale"]')"
}

test_a_fresh_snapshot_is_recorded_as_not_stale() {
  printf '[]\n' > "$TMP/empty.json"
  "$SYNTH" --claude "$TMP/empty.json" --codex "$TMP/empty.json" \
    --out "$TMP/v-fresh.json" >/dev/null 2>&1 || true
  assert_eq PASS "$(_field "$TMP/v-fresh.json" 'd["verdict"]')"
  assert_eq False "$(_field "$TMP/v-fresh.json" 'd["snapshot_stale"]')"
}

test_a_stale_verdict_arms_no_cross_review() {
  # The fixtures hold solo findings at medium, which arm a cross-review — but a
  # stale verdict is already final, so dispatching one would cost a full
  # outside-voice call for nothing.
  _fixtures
  "$SYNTH" --claude "$TMP/claude.json" --codex "$TMP/codex.json" \
    --out "$TMP/v-armed.json" >/dev/null 2>&1 || true
  "$SYNTH" --claude "$TMP/claude.json" --codex "$TMP/codex.json" \
    --out "$TMP/v-stale-x.json" --snapshot-stale >/dev/null 2>&1 || true
  assert_eq REJECT "$(_field "$TMP/v-stale-x.json" 'd["verdict"]')"
  assert_eq False "$(_field "$TMP/v-stale-x.json" 'd["cross_review_required"]')" "no cross-review armed"
  assert_eq True "$(_field "$TMP/v-stale-x.json" 'd["cross_review_done"]')" "and the gate reads it as done"
}

test_consensus_keeps_the_likelihood_fields() {
  cat > "$TMP/claude.json" <<'JSON'
[{"file": "a.py", "line": 10, "category": "race", "severity": "high", "description": "d",
  "likelihood": "plausible"}]
JSON
  cat > "$TMP/codex.json" <<'JSON'
[{"file": "a.py", "line": 10, "category": "race", "severity": "high", "description": "d",
  "trigger": "a save while the sync runs", "likelihood": "expected"}]
JSON
  "$SYNTH" --claude "$TMP/claude.json" --codex "$TMP/codex.json" --base a --head b --out "$TMP/v.json" >/dev/null 2>&1 || true
  assert_eq "a save while the sync runs" "$(_field "$TMP/v.json" 'd["high_consensus"][0]["trigger"]')" "B's trigger fills A's gap"
  assert_eq expected "$(_field "$TMP/v.json" 'd["high_consensus"][0]["likelihood"]')" "the more likely of the two"
}

test_one_rare_and_one_unrated_is_not_rare() {
  printf '[{"file":"a.py","line":10,"category":"race","severity":"high","description":"d","likelihood":"rare"}]' > "$TMP/claude.json"
  printf '[{"file":"a.py","line":10,"category":"race","severity":"high","description":"d"}]' > "$TMP/codex.json"
  "$SYNTH" --claude "$TMP/claude.json" --codex "$TMP/codex.json" --base a --head b --out "$TMP/v.json" >/dev/null 2>&1 || true
  assert_eq plausible "$(_field "$TMP/v.json" 'd["high_consensus"][0]["likelihood"]')" "an unrated side counts as plausible"
}

# --- the old form: byte for byte as 0.12.3 --------------------------------------------
# _old_inputs <dir> — the old form's fixture inputs: consensus, solos, in-file
# duplicates, likelihood, every cross label, junk entries, bad files.
_old_inputs() {
  local d="$1"; mkdir -p "$d"
  cat > "$d/a.json" <<'JSON'
[
  {"fingerprint": "src/a.py:10:correctness", "file": "src/a.py", "line": 10, "category": "correctness", "severity": "high", "description": "A: off-by-one", "likelihood": "rare", "suggested_fix": {"scope": "local", "patch": "x"}},
  {"file": "src/a.py", "line": 20, "category": "race", "severity": "high", "description": "A: solo high", "trigger": "two saves", "likelihood": "plausible"},
  {"file": "src/b.py", "line": 5, "category": "security", "severity": "medium", "description": "A: solo medium"},
  {"file": "src/b.py", "line": 7, "category": "style", "severity": "low", "description": "A: solo low"},
  {"file": "src/c.py", "line": 3, "category": "perf", "severity": "low", "description": "A: dup, first (low)"},
  {"file": "src/c.py", "line": 3, "category": "perf", "severity": "medium", "description": "A: dup, second (medium)"},
  {"file": "src/d.py", "line": 1, "category": "types", "severity": "medium", "description": "A: consensus medium"},
  {"file": "src/e.py", "line": 9, "category": "deadcode", "severity": "medium", "description": "A: solo medium that B rates high"},
  "not-a-dict",
  {"file": "src/x.py", "line": 1, "severity": "high", "description": "no category: dropped"}
]
JSON
  cat > "$d/b.json" <<'JSON'
[
  {"file": "src/a.py", "line": 10, "category": "correctness", "severity": "medium", "description": "B: off-by-one", "trigger": "an empty list", "likelihood": "expected"},
  {"file": "src/f.py", "line": 4, "category": "data-loss", "severity": "high", "description": "B: solo high"},
  {"file": "src/f.py", "line": 8, "category": "error-handling", "severity": "medium", "description": "B: solo medium"},
  {"file": "src/g.py", "line": 2, "category": "style", "severity": "low", "description": "B: solo low"},
  {"file": "src/h.py", "line": 6, "category": "race", "severity": "low", "description": "B: dup, first (low)"},
  {"file": "src/h.py", "line": 6, "category": "race", "severity": "high", "description": "B: dup, second (high)"},
  {"file": "src/d.py", "line": 1, "category": "types", "severity": "low", "description": "B: consensus medium"},
  {"file": "src/c.py", "line": 3, "category": "perf", "severity": "low", "description": "B: c.py:3 too"}
]
JSON
  cat > "$d/a-cross.json" <<'JSON'
[
  {"fingerprint": "src/f.py:4:data-loss", "verdict": "DISAGREE", "rationale": "no"},
  {"fingerprint": "src/f.py:8:error-handling", "verdict": "AGREE-HIGH", "rationale": "yes"},
  {"fingerprint": "src/h.py:6:race", "verdict": "AGREE-LOW", "rationale": "a nit"},
  {"fingerprint": "src/zzz.py:1:x", "verdict": "AGREE-HIGH"},
  {"fingerprint": "src/g.py:2:style", "verdict": "MAYBE"},
  "junk"
]
JSON
  cat > "$d/b-cross.json" <<'JSON'
[
  {"fingerprint": "src/a.py:20:race", "verdict": "AGREE-MEDIUM", "rationale": "should fix"},
  {"fingerprint": "src/b.py:5:security", "verdict": "NEEDS-MORE-CONTEXT", "rationale": "?"},
  {"fingerprint": "src/e.py:9:deadcode", "verdict": "AGREE-HIGH", "rationale": "blocking"},
  {"fingerprint": "src/b.py:7:style", "verdict": "AGREE-LOW"}
]
JSON
  printf '[]\n' > "$d/empty.json"
  printf 'this is not json\n' > "$d/bad.json"
  printf '{"a": 1}\n' > "$d/obj.json"
  printf '[{"file": "l.py", "line": 1, "category": "style", "severity": "low", "description": "a low only"}]\n' > "$d/lows.json"
}

# _old_transcript <synth> <dir> — run every old-form call in <dir> (relative
# paths) and print one transcript: exit code, stdout and the verdict file.
_old_transcript() {
  local synth="$1" d="$2" name rc out
  while IFS='|' read -r name args; do
    rm -f "$d/v-$name.json"
    rc=0
    # shellcheck disable=SC2086  # the args are plain words on purpose
    out=$(cd "$d" && "$synth" $args --out "v-$name.json" 2>/dev/null) || rc=$?
    printf '== %s ==\nexit: %s\nstdout: %s\n' "$name" "$rc" "$out"
    if [ -f "$d/v-$name.json" ]; then cat "$d/v-$name.json"; printf '\n'; else printf '(no verdict file)\n'; fi
  done <<'CALLS'
first|--claude a.json --codex b.json --base main --head abc123
agy|--claude a.json --codex b.json --b-backend agy
cross|--claude a.json --codex b.json --b-backend claude --claude-cross a-cross.json --codex-cross b-cross.json --cross-review-done --base main --head abc123
half|--claude a.json --codex b.json --codex-cross b-cross.json
stale|--claude a.json --codex b.json --b-backend none --snapshot-stale
empty|--claude empty.json --codex empty.json
missing|--claude nope.json --codex bad.json
obj|--claude obj.json --codex b.json --claude-cross bad.json --codex-cross nope-cross.json --cross-review-done
lows|--claude lows.json --codex empty.json
badbackend|--claude a.json --codex b.json --b-backend gemini
CALLS
}

test_old_form_matches_0_12_3_byte_for_byte() {
  # A skill that was running when koji was upgraded still calls the old form.
  # The golden was written by the 0.12.3 script from these same inputs.
  _old_inputs "$TMP/old"
  _old_transcript "$SYNTH" "$TMP/old" > "$TMP/old.txt"
  if cmp -s "$TMP/old.txt" "$KOJI/tests/fixtures/synth-old-golden.txt"; then _ok
  else _fail "the old form changed: diff $TMP/old.txt tests/fixtures/synth-old-golden.txt"; diff "$KOJI/tests/fixtures/synth-old-golden.txt" "$TMP/old.txt" | head -20 >&2; fi
}

# --- the family form ------------------------------------------------------------------
# _nf <verdict> <args...> — run the family form; RC, $TMP/nf.out (stdout), $TMP/nf.err
_nf() {
  local out="$1"; shift
  RC=0; "$SYNTH" "$@" --out "$out" > "$TMP/nf.out" 2> "$TMP/nf.err" || RC=$?
}
# _fd <file> <line> <category> <severity> <description> [more JSON members] — one finding
_fd() { printf '{"file": "%s", "line": %s, "category": "%s", "severity": "%s", "description": "%s"%s}' "$1" "$2" "$3" "$4" "$5" "${6:+, $6}"; }
_fps() { _field "$1" '",".join(f["fingerprint"] for f in d)'; }   # a targets file's fingerprints
# claude, agy (two angle files), codex: one fingerprint all three raised, one solo each.
_three() {
  printf '[%s, %s]\n' "$(_fd a.py 1 race high 'claude solo')" "$(_fd s.py 2 correctness medium 'shared: claude text')" > "$TMP/c.json"
  printf '[%s, %s]\n' "$(_fd s.py 2 correctness low 'shared: agy text')" "$(_fd g.py 3 perf medium 'agy solo, angle 1')" > "$TMP/g1.json"
  printf '[%s]\n' "$(_fd g.py 3 perf high 'agy solo, angle 2' '"trigger": "a cold cache"')" > "$TMP/g2.json"
  printf '[%s, %s]\n' "$(_fd s.py 2 correctness high 'shared: codex text')" "$(_fd x.py 4 security medium 'codex solo')" > "$TMP/x.json"
}
_three_args() { printf '%s\n' --slot "claude=$TMP/c.json" --slot "agy=$TMP/g1.json" --slot "agy=$TMP/g2.json" --slot "codex=$TMP/x.json"; }

test_family_three_families_and_the_ring() {
  _three
  local args=(); while IFS= read -r a; do args+=("$a"); done < <(_three_args)
  _nf "$TMP/v.json" "${args[@]}" --targets "$TMP/t-" --base main --head abc
  assert_exit 1 "$RC" "a high all three raised is REJECT"
  assert_eq "REJECT-PRELIMINARY" "$(cat "$TMP/nf.out")" "solo mediums and highs still need their checker"
  assert_eq "claude,agy,codex" "$(_field "$TMP/v.json" '",".join(d["reviewers"])')"
  assert_eq "claude,agy,codex" "$(_field "$TMP/v.json" '",".join(d["high_consensus"][0]["raised_by"])')"
  assert_eq "shared: codex text" "$(_field "$TMP/v.json" 'd["high_consensus"][0]["description"]')" "the highest severity keeps its own text"
  assert_eq "claude=medium agy=low codex=high" "$(_field "$TMP/v.json" '" ".join("%s=%s" % kv for kv in d["high_consensus"][0]["severities"].items())')"
  # the ring: claude → agy → codex → claude
  assert_eq "a.py:1:race" "$(_fps "$TMP/t-agy-cross-targets.json")" "agy checks claude"
  assert_eq "g.py:3:perf" "$(_fps "$TMP/t-codex-cross-targets.json")" "codex checks agy"
  assert_eq "x.py:4:security" "$(_fps "$TMP/t-claude-cross-targets.json")" "claude checks codex"
  assert_eq "False" "$(_field "$TMP/t-agy-cross-targets.json" '"raised_by" in d[0] or "agreed_by" in d[0]')" "a target names no family"
  assert_eq "True" "$(_field "$TMP/v.json" 'd["cross_review_required"]')"
}

test_family_two_families_is_the_old_swap() {
  printf '[%s]\n' "$(_fd a.py 1 race high 'claude solo')" > "$TMP/c.json"
  printf '[%s]\n' "$(_fd b.py 2 race medium 'agy solo')" > "$TMP/g.json"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --slot "agy=$TMP/g.json" --targets "$TMP/t-"
  assert_exit 2 "$RC" "a solo high is CONTESTED"
  assert_eq "a.py:1:race" "$(_fps "$TMP/t-agy-cross-targets.json")"
  assert_eq "b.py:2:race" "$(_fps "$TMP/t-claude-cross-targets.json")"
}

test_family_claude_b_is_in_the_ring() {
  printf '[%s]\n' "$(_fd a.py 1 race high 'A')" > "$TMP/c.json"
  printf '[%s]\n' "$(_fd b.py 2 race high 'B')" > "$TMP/cb.json"
  _nf "$TMP/v.json" --slot "claude-b=$TMP/cb.json" --slot "claude=$TMP/c.json" --targets "$TMP/t-"
  assert_eq "claude,claude-b" "$(_field "$TMP/v.json" '",".join(d["reviewers"])')" "ring order, whatever the flag order"
  assert_eq "a.py:1:race" "$(_fps "$TMP/t-claude-b-cross-targets.json")"
  assert_eq "b.py:2:race" "$(_fps "$TMP/t-claude-cross-targets.json")"
}

test_family_one_family_has_no_cross_review() {
  printf '[%s]\n' "$(_fd a.py 1 race high 'codex solo')" > "$TMP/x.json"
  _nf "$TMP/v.json" --slot "codex=$TMP/x.json" --unavailable agy --targets "$TMP/t-"
  assert_exit 2 "$RC" "one family's high stays contested"
  assert_eq "CONTESTED" "$(cat "$TMP/nf.out")" "final at once: no PRELIMINARY"
  assert_eq "False" "$(_field "$TMP/v.json" 'd["cross_review_required"]')"
  assert_eq "[]" "$(cat "$TMP/t-codex-cross-targets.json")" "its targets file is empty"
  assert_eq "agy" "$(_field "$TMP/v.json" '",".join(d["unavailable"])')"
}

test_family_agy_and_codex_agree_by_exact_fingerprint() {
  printf '[%s, %s]\n' "$(_fd a.py 10 race high 'agy')" "$(_fd b.py 5 perf medium 'agy, line 5')" > "$TMP/g.json"
  printf '[%s, %s]\n' "$(_fd a.py 10 race high 'codex')" "$(_fd b.py 6 perf medium 'codex, line 6')" > "$TMP/x.json"
  _nf "$TMP/v.json" --slot "agy=$TMP/g.json" --slot "codex=$TMP/x.json"
  assert_exit 1 "$RC" "two outside families on one fingerprint is consensus"
  assert_eq "agy,codex" "$(_field "$TMP/v.json" '",".join(d["high_consensus"][0]["agreed_by"])')"
  assert_eq "2" "$(_field "$TMP/v.json" 'd["totals"]["medium"]')" "one line apart is two findings, never consensus"
}

test_family_angle_files_merge_into_one_slot() {
  _three
  _nf "$TMP/v.json" --slot "agy=$TMP/g1.json" --slot "agy=$TMP/g2.json"
  assert_eq "agy" "$(_field "$TMP/v.json" '",".join(d["reviewers"])')"
  assert_eq "1" "$(_field "$TMP/v.json" 'd["totals"]["high_contested"]')" "two angles of one family are one solo finding"
  assert_eq "agy solo, angle 2|a cold cache|agy" "$(_field "$TMP/v.json" '"|".join([d["high_contested"][0]["description"], d["high_contested"][0]["trigger"], ",".join(d["high_contested"][0]["agreed_by"])])')"
}

test_family_a_higher_severity_duplicate_keeps_its_own_text() {
  printf '[%s, %s]\n' "$(_fd a.py 1 race low 'the low text' '"trigger": "two saves", "likelihood": "expected"')" \
    "$(_fd a.py 1 race high 'the high text' '"likelihood": "plausible", "suggested_fix": {"scope": "local"}')" > "$TMP/c.json"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json"
  assert_eq "high|the high text|local" "$(_field "$TMP/v.json" '"|".join([d["high_contested"][0]["severity"], d["high_contested"][0]["description"], d["high_contested"][0]["suggested_fix"]["scope"]])')" "its own description and fix"
  assert_eq "two saves|expected" "$(_field "$TMP/v.json" '"|".join([d["high_contested"][0]["trigger"], d["high_contested"][0]["likelihood"]])')" "plus the other's trigger and the more likely likelihood"
}

test_family_likelihood_across_families() {
  printf '[%s]\n' "$(_fd a.py 10 race high d '"likelihood": "rare"')" > "$TMP/c.json"
  printf '[%s]\n' "$(_fd a.py 10 race high d)" > "$TMP/x.json"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --slot "codex=$TMP/x.json"
  assert_eq plausible "$(_field "$TMP/v.json" 'd["high_consensus"][0]["likelihood"]')" "an unrated family counts as plausible"
}

test_family_cross_promotion_names_the_checker() {
  printf '[%s]\n' "$(_fd a.py 1 race medium 'claude solo')" > "$TMP/c.json"
  printf '[]\n' > "$TMP/x.json"
  printf '[{"fingerprint": "a.py:1:race", "verdict": "AGREE-HIGH", "rationale": "r"}]\n' > "$TMP/xc.json"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --slot "codex=$TMP/x.json" --cross "codex=$TMP/xc.json" --cross-review-done
  assert_exit 1 "$RC" "a medium the checker rates high is REJECT"
  assert_eq "REJECT" "$(cat "$TMP/nf.out")"
  assert_eq "claude,codex" "$(_field "$TMP/v.json" '",".join(d["high_consensus"][0]["agreed_by"])')"
  assert_eq "claude" "$(_field "$TMP/v.json" '",".join(d["high_consensus"][0]["raised_by"])')" "raised_by stays the first pass"
  assert_eq "codex:AGREE-HIGH" "$(_field "$TMP/v.json" '"%(by)s:%(verdict)s" % d["high_consensus"][0]["cross_review"]')"
  assert_eq "claude=medium codex=high" "$(_field "$TMP/v.json" '" ".join("%s=%s" % kv for kv in d["high_consensus"][0]["severities"].items())')"
}

test_family_a_disagree_stays_contested() {
  printf '[%s]\n' "$(_fd a.py 1 race high 'claude solo')" > "$TMP/c.json"
  printf '[]\n' > "$TMP/g.json"
  printf '[{"fingerprint": "a.py:1:race", "verdict": "DISAGREE", "rationale": "r"}]\n' > "$TMP/gc.json"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --slot "agy=$TMP/g.json" --cross "agy=$TMP/gc.json" --cross-review-done
  assert_exit 2 "$RC"
  assert_eq "claude|agy:DISAGREE" "$(_field "$TMP/v.json" '",".join(d["high_contested"][0]["agreed_by"]) + "|%(by)s:%(verdict)s" % d["high_contested"][0]["cross_review"]')"
}

test_family_a_cross_family_with_no_slot() {
  # One voice: agy answered the first pass, codex the cross leg (the walk fell back).
  printf '[%s]\n' "$(_fd a.py 1 race high 'claude solo')" > "$TMP/c.json"
  printf '[]\n' > "$TMP/g.json"
  printf '[{"fingerprint": "a.py:1:race", "verdict": "AGREE-HIGH", "rationale": "r"}]\n' > "$TMP/xc.json"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --slot "agy=$TMP/g.json" --cross "codex=$TMP/xc.json" --cross-review-done
  assert_exit 1 "$RC"
  assert_eq "claude,codex" "$(_field "$TMP/v.json" '",".join(d["high_consensus"][0]["agreed_by"])')" "agreed_by names who really agreed"
  assert_eq "claude,agy" "$(_field "$TMP/v.json" '",".join(d["reviewers"])')" "reviewers are the first-pass slots"
}

test_family_a_family_never_checks_itself() {
  printf '[%s]\n' "$(_fd a.py 1 race high 'agy solo')" > "$TMP/g.json"
  printf '[]\n' > "$TMP/x.json"
  printf '[{"fingerprint": "a.py:1:race", "verdict": "AGREE-HIGH"}]\n' > "$TMP/gc.json"
  _nf "$TMP/v.json" --slot "agy=$TMP/g.json" --slot "codex=$TMP/x.json" --cross "agy=$TMP/gc.json"
  assert_exit 2 "$RC" "agy's verdict on its own finding is not an agreement"
  assert_eq "False" "$(_field "$TMP/v.json" '"cross_review" in d["high_contested"][0]')"
}

test_family_yield_counts_raised_and_agreed() {
  _three
  printf '[{"fingerprint": "a.py:1:race", "verdict": "AGREE-MEDIUM"}]\n' > "$TMP/gc.json"
  local args=(); while IFS= read -r a; do args+=("$a"); done < <(_three_args)
  _nf "$TMP/v.json" "${args[@]}" --cross "agy=$TMP/gc.json" --cross-review-done
  # claude: a.py (agreed by agy) + s.py (all three) · agy: s.py + g.py (solo) · codex: s.py + x.py (solo)
  assert_eq "claude 2,2 agy 2,1 codex 2,1" "$(_field "$TMP/v.json" '" ".join("%s %d,%d" % (k, v["raised"], v["agreed"]) for k, v in d["yield"].items())')"
}

test_family_unavailable_names_families_and_outside() {
  printf '[]\n' > "$TMP/c.json"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --unavailable outside --unavailable codex --unavailable codex
  assert_exit 0 "$RC"
  assert_eq "codex,outside" "$(_field "$TMP/v.json" '",".join(d["unavailable"])')"
  assert_eq "PASS" "$(_field "$TMP/v.json" 'd["verdict"]')"
}

test_family_stale_rejects_and_arms_nothing() {
  _three
  local args=(); while IFS= read -r a; do args+=("$a"); done < <(_three_args)
  _nf "$TMP/v.json" "${args[@]}" --snapshot-stale --targets "$TMP/t-"
  assert_exit 1 "$RC"
  assert_eq "REJECT|False|True|True" "$(_field "$TMP/v.json" '"|".join(str(x) for x in (d["verdict"], d["cross_review_required"], d["cross_review_done"], d["snapshot_stale"]))')"
  assert_eq "[] [] []" "$(cat "$TMP/t-claude-cross-targets.json") $(cat "$TMP/t-agy-cross-targets.json") $(cat "$TMP/t-codex-cross-targets.json")"
}

test_family_targets_never_leave_a_stale_file() {
  printf '[%s]\n' "$(_fd a.py 1 race high 'claude solo')" > "$TMP/c.json"
  printf '[]\n' > "$TMP/g.json"
  printf '[{"old": 1}]\n' > "$TMP/t-codex-cross-targets.json"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --slot "agy=$TMP/g.json" --targets "$TMP/t-"
  if [ -e "$TMP/t-codex-cross-targets.json" ]; then _fail "codex has no slot: its old targets file must go"; else _ok; fi
  assert_eq "a.py:1:race" "$(_fps "$TMP/t-agy-cross-targets.json")"
}

test_family_output_names_families_never_roles() {
  printf '[%s]\n' "$(_fd a.py 1 race high 'x' '"agreed_by": ["codex"], "claude_severity": "low"')" > "$TMP/c.json"
  printf '[%s]\n' "$(_fd a.py 1 race high 'y')" > "$TMP/x.json"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --slot "codex=$TMP/x.json"
  assert_eq "False" "$(_field "$TMP/v.json" '"reviewer_backends" in d')" "no reviewer_backends"
  assert_eq "False" "$(_field "$TMP/v.json" 'any(k in f for f in d["high_consensus"] for k in ("claude_severity", "codex_severity"))')" "no role severities"
  assert_eq "claude,codex" "$(_field "$TMP/v.json" '",".join(d["high_consensus"][0]["agreed_by"])')" "an input's own agreed_by is replaced"
  assert_eq "a.py:1:race" "$(_field "$TMP/v.json" 'd["high_consensus"][0]["fingerprint"]')" "the fingerprint is the synthesizer's"
}

test_family_a_slot_file_that_cannot_be_read_fails_the_call() {
  local bad
  printf '{' > "$TMP/broken.json"; printf '{"a": 1}' > "$TMP/obj.json"
  for bad in "$TMP/missing.json" "$TMP/broken.json" "$TMP/obj.json"; do
    rm -f "$TMP/v.json"
    _nf "$TMP/v.json" --slot "claude=$bad"
    assert_exit 64 "$RC" "$(basename "$bad")"
    if [ -e "$TMP/v.json" ]; then _fail "$(basename "$bad"): a verdict was written"; else _ok; fi
    assert_file_contains "no verdict written" "$TMP/nf.err"
  done
}

test_family_usage_errors_exit_64() {
  printf '[]\n' > "$TMP/c.json"
  local rc
  _nf "$TMP/v.json" --unavailable agy;                               assert_exit 64 "$RC" "zero slots"
  _nf "$TMP/v.json" --slot "gemini=$TMP/c.json";                     assert_exit 64 "$RC" "unknown family"
  _nf "$TMP/v.json" --slot "$TMP/c.json";                            assert_exit 64 "$RC" "no FAMILY="
  _nf "$TMP/v.json" --slot "claude=";                                assert_exit 64 "$RC" "no file"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --codex "$TMP/c.json"; assert_exit 64 "$RC" "an old flag in the new form"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --help;              assert_exit 64 "$RC" "--help is not a PASS"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --unavailable claude; assert_exit 64 "$RC" "a slot and unavailable"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --cross "outside=$TMP/c.json"; assert_exit 64 "$RC" "outside never checks"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --targets "";        assert_exit 64 "$RC" "an empty targets prefix"
  rc=0; "$SYNTH" --slot "claude=$TMP/c.json" >/dev/null 2>&1 || rc=$?; assert_exit 64 "$rc" "no --out"
  _nf "$TMP/v.json" "--slot=claude=$TMP/c.json";                     assert_exit 0 "$RC" "--slot=FAMILY=FILE is one argument"
}

test_a_non_string_likelihood_is_unrated_not_a_crash() {
  # findings-check lets an unknown optional likelihood through; a list must not
  # stop the whole verdict (exit 64) when two slots merge on one fingerprint.
  printf '[{"file":"a.py","line":10,"category":"race","severity":"high","description":"d","likelihood":["rare"]}]' > "$TMP/c.json"
  printf '[{"file":"a.py","line":10,"category":"race","severity":"high","description":"d","likelihood":"expected"}]' > "$TMP/x.json"
  local rc=0; "$SYNTH" --slot "claude=$TMP/c.json" --slot "codex=$TMP/x.json" --base a --head b --out "$TMP/v.json" >/dev/null 2>"$TMP/e" || rc=$?
  [ "$rc" -lt 64 ] && _ok || _fail "a verdict, not exit $rc: $(cat "$TMP/e")"
  assert_eq expected "$(_field "$TMP/v.json" 'd["high_consensus"][0]["likelihood"]')" "the rated side wins"
  # A solo finding with no rating at all: the list never reaches the verdict or a checker's targets.
  printf '[{"file":"b.py","line":3,"category":"bug","severity":"medium","description":"d","likelihood":[]}]' > "$TMP/c.json"
  printf '[]' > "$TMP/x.json"
  rc=0; "$SYNTH" --slot "claude=$TMP/c.json" --slot "codex=$TMP/x.json" --targets "$TMP/t-" --base a --head b --out "$TMP/v.json" >/dev/null 2>"$TMP/e" || rc=$?
  [ "$rc" -lt 64 ] && _ok || _fail "a verdict, not exit $rc: $(cat "$TMP/e")"
  assert_eq False "$(_field "$TMP/v.json" '"likelihood" in d["medium"][0]')" "no list in the verdict"
  assert_eq False "$(_field "$TMP/t-codex-cross-targets.json" '"likelihood" in d[0]')" "nor in the checker's targets"
  # The old form, still used by runs begun before 0.13.0, merges without a crash too.
  printf '[{"file":"a.py","line":10,"category":"race","severity":"high","description":"d","likelihood":["rare"]}]' > "$TMP/c.json"
  printf '[{"file":"a.py","line":10,"category":"race","severity":"high","description":"d","likelihood":"expected"}]' > "$TMP/x.json"
  rc=0; "$SYNTH" --claude "$TMP/c.json" --codex "$TMP/x.json" --base a --head b --out "$TMP/v.json" >/dev/null 2>"$TMP/e" || rc=$?
  [ "$rc" -lt 64 ] && _ok || _fail "the old form gives a verdict, not exit $rc: $(cat "$TMP/e")"
}
