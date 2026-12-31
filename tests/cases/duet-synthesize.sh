#!/usr/bin/env bash
# tests/cases/duet-synthesize.sh — bin/koji-duet-synthesize (the family form,
# --slot FAMILY=FILE; the pre-0.13 two-slot form was removed in 0.16.0).

SYNTH="$KOJI/bin/koji-duet-synthesize"

# _field <json-file> <python-expr over `d`> — echo one value from the verdict.
_field() {
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print($2)" "$1"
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

test_family_two_answers_on_one_finding_keep_it_highest() {
  local pair want verdict; while read -r pair want verdict; do
    printf '[%s]\n' "$(_fd a.py 1 race high 'claude solo')" > "$TMP/c.json"; printf '[]\n' > "$TMP/x.json"
    printf '[{"fingerprint": "a.py:1:race", "verdict": "%s", "rationale": "r"}, {"fingerprint": "a.py:1:race", "verdict": "%s", "rationale": "r"}]\n' "${pair%,*}" "${pair#*,}" > "$TMP/xc.json"
    _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --slot "codex=$TMP/x.json" --cross "codex=$TMP/xc.json" --cross-review-done; assert_eq "$verdict" "$(cat "$TMP/nf.out")" "$pair"
    assert_eq "$want" "$(_field "$TMP/v.json" '(d["high_consensus"] + d["high_contested"])[0]["cross_review"]["verdict"]')" "$pair"
  done <<'T'
AGREE-HIGH,AGREE-LOW AGREE-HIGH REJECT
AGREE-LOW,AGREE-HIGH AGREE-HIGH REJECT
DISAGREE,AGREE-LOW DISAGREE CONTESTED
T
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
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --codex "$TMP/c.json"; assert_exit 64 "$RC" "an old flag with the family form"
  rc=0; "$SYNTH" --claude "$TMP/c.json" --codex "$TMP/c.json" --out "$TMP/v.json" >/dev/null 2>&1 || rc=$?; assert_exit 64 "$rc" "the old two-slot form is gone"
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
}

# The ring claude → claude-b → agy → agy-b → codex → codex-b → claude: each slot finds its checker.
# _ring <targets-prefix> <fam>... — each family raises one solo high; echoes "fam<checks>fp" pairs.
_ring_run() {
  local fam args=()
  for fam in "$@"; do
    printf '[%s]\n' "$(_fd "$fam.py" 1 race high "$fam solo")" > "$TMP/r-$fam.json"
    args+=(--slot "$fam=$TMP/r-$fam.json")
  done
  _nf "$TMP/v.json" "${args[@]}" --targets "$TMP/t-"
}

test_family_ring_codex_and_codex_b() {
  _ring_run codex codex-b
  assert_eq "codex.py:1:race" "$(_fps "$TMP/t-codex-b-cross-targets.json")" "codex-b checks codex"
  assert_eq "codex-b.py:1:race" "$(_fps "$TMP/t-codex-cross-targets.json")" "codex checks codex-b"
}

test_family_ring_codex_and_agy() {
  _ring_run codex agy
  assert_eq "codex.py:1:race" "$(_fps "$TMP/t-agy-cross-targets.json")" "agy checks codex"
  assert_eq "agy.py:1:race" "$(_fps "$TMP/t-codex-cross-targets.json")" "codex checks agy"
}

test_family_ring_codex_agy_and_claude() {
  _ring_run codex agy claude
  assert_eq "claude.py:1:race" "$(_fps "$TMP/t-agy-cross-targets.json")" "agy checks claude"
  assert_eq "agy.py:1:race" "$(_fps "$TMP/t-codex-cross-targets.json")" "codex checks agy"
  assert_eq "codex.py:1:race" "$(_fps "$TMP/t-claude-cross-targets.json")" "claude checks codex"
}

test_family_ring_agy_and_agy_b() {
  _ring_run agy agy-b
  assert_eq "agy.py:1:race" "$(_fps "$TMP/t-agy-b-cross-targets.json")" "agy-b checks agy"
  assert_eq "agy-b.py:1:race" "$(_fps "$TMP/t-agy-cross-targets.json")" "agy checks agy-b"
}

test_family_ring_claude_claude_b_agy_codex() {
  _ring_run claude claude-b agy codex
  assert_eq "claude.py:1:race" "$(_fps "$TMP/t-claude-b-cross-targets.json")" "claude-b checks claude"
  assert_eq "claude-b.py:1:race" "$(_fps "$TMP/t-agy-cross-targets.json")" "agy checks claude-b"
  assert_eq "agy.py:1:race" "$(_fps "$TMP/t-codex-cross-targets.json")" "codex checks agy"
  assert_eq "codex.py:1:race" "$(_fps "$TMP/t-claude-cross-targets.json")" "claude checks codex"
}

test_family_codex_b_cross_only_and_outside_are_accepted_where_named() {
  printf '[%s]\n' "$(_fd a.py 1 race high 'codex solo')" > "$TMP/x.json"
  printf '[{"fingerprint": "a.py:1:race", "verdict": "AGREE-HIGH"}]\n' > "$TMP/xc.json"
  _nf "$TMP/v.json" --slot "codex=$TMP/x.json" --cross "codex-b=$TMP/xc.json" --unavailable outside --cross-review-done
  assert_exit 1 "$RC" "a cross-only codex-b is accepted"
  assert_eq "codex,codex-b" "$(_field "$TMP/v.json" '",".join(d["high_consensus"][0]["agreed_by"])')"
}

test_family_an_unknown_slot_name_is_refused() {
  printf '[]\n' > "$TMP/c.json"
  _nf "$TMP/v.json" --slot "gemini-b=$TMP/c.json"; assert_exit 64 "$RC" "gemini-b"
  _nf "$TMP/v.json" --slot "outside=$TMP/c.json"; assert_exit 64 "$RC" "outside is no slot"
  _nf "$TMP/v.json" --slot "claude=$TMP/c.json" --unavailable gemini; assert_exit 64 "$RC" "unavailable gemini"
}

test_one_findings_file_for_two_reviewers_is_refused() {
  printf '[%s]\n' "$(_fd a.py 1 race high 'one reviewer')" > "$TMP/same.json"
  ln "$TMP/same.json" "$TMP/same-link.json" 2>/dev/null || cp "$TMP/same.json" "$TMP/same-link.json"
  _nf "$TMP/v-same.json" --slot "claude=$TMP/same.json" --slot "codex=$TMP/same.json"
  assert_exit 64 "$RC" "the same path: the call failed, not a verdict (2 is CONTESTED)"
  assert_contains "same findings file" "$(cat "$TMP/nf.err")"
  [ ! -e "$TMP/v-same.json" ] && _ok || _fail "a verdict was written"
  _nf "$TMP/v-same.json" --slot "claude=$TMP/same.json" --slot "agy=$TMP/same-link.json"
  if cmp -s "$TMP/same.json" "$TMP/same-link.json" && [ "$TMP/same.json" -ef "$TMP/same-link.json" ]; then
    assert_exit 64 "$RC" "a hard link: the same inode"
  else _ok; fi
}

test_yield_measured_flag_distinguishes_single_vs_multi_family() {
  # S2: keep integer agreed while marking single-reviewer runs measured=false.
  printf '[%s]\n' "$(_fd a.py 1 race high 'solo finding')" > "$TMP/solo.json"
  _nf "$TMP/v-solo.json" --slot "claude=$TMP/solo.json"
  assert_eq "1" "$(_field "$TMP/v-solo.json" 'd["yield"]["claude"]["raised"]')" "solo raised int"
  assert_eq "0" "$(_field "$TMP/v-solo.json" 'd["yield"]["claude"]["agreed"]')" "solo agreed stays int 0"
  assert_eq "False" "$(_field "$TMP/v-solo.json" 'd["yield"]["claude"]["measured"]')" "solo measured=False"

  printf '[%s]\n' "$(_fd a.py 1 race high 'pair finding')" > "$TMP/pair.json"
  _nf "$TMP/v-pair.json" --slot "claude=$TMP/solo.json" --slot "codex=$TMP/pair.json"
  assert_eq "True" "$(_field "$TMP/v-pair.json" 'd["yield"]["claude"]["measured"]')" "multi-family measured=True"
  assert_eq "True" "$(_field "$TMP/v-pair.json" 'd["yield"]["codex"]["measured"]')" "multi-family measured=True"
}

test_shared_locations_suggest_a_fix_without_changing_votes() {
  printf '[%s]\n' "$(_fd a.py 8 race high 'first' '"trigger":"concurrent writes", "caller":"close"')" > "$TMP/angle1"
  printf '[%s]\n' "$(_fd a.py 8 race high 'second' '"platform":"Linux"')" > "$TMP/angle2"
  printf '[%s,%s]\n' "$(_fd a.py 8 bug high 'other')" "$(_fd a.py 9 race low 'unrelated')" > "$TMP/other"
  _nf "$TMP/v" --slot "agy=$TMP/angle1" --slot "agy=$TMP/angle2" --slot "codex=$TMP/other"
  assert_exit 2 "$RC" 'two categories, no consensus'
  assert_eq 'a.py:8:bug,a.py:8:race' "$(_field "$TMP/v" '",".join(sorted(d["possible_duplicates"][0]))')"
  assert_eq '1' "$(_field "$TMP/v" 'len(d["possible_duplicates"])')"
  assert_eq 'close Linux' "$(_field "$TMP/v" 'd["high_contested"][0]["caller"]+" "+d["high_contested"][0]["platform"]')"
  assert_eq 'trigger,platform,caller' "$(_field "$TMP/v" '",".join(d["high_contested"][1]["missing_evidence"])')"
}
