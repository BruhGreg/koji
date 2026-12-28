#!/usr/bin/env bash
# tests/cases/codex-classify.sh — bin/koji-codex-classify state machine.
#
# Two modes under test:
#   default (JSON)  — extract a findings array, else quota/timeout/error/empty.
#   --prose         — /duet-plan's codex leg answers in prose ending in a
#                     `VERDICT:` line. Without --prose those critiques get
#                     substring-scanned for 'quota'/'rate limit'/'429' and come
#                     back QUOTA even when the review is perfectly healthy.

CLASSIFY="$KOJI/bin/koji-codex-classify"

# _run <name> <raw-content> <err-content> <exit> [extra args...]
# Writes the three positional fixture files under $TMP/<name>.* and echoes the
# state token. Extra args are passed through verbatim.
_run() {
  local n="$1" raw="$2" err="$3" code="$4"; shift 4
  printf '%s' "$raw" > "$TMP/$n.raw"
  printf '%s' "$err" > "$TMP/$n.err"
  printf '%s' "$code" > "$TMP/$n.exit"
  bash "$CLASSIFY" "$TMP/$n.raw" "$TMP/$n.err" "$TMP/$n.exit" "$@"
}

# --- the third argument: the status FILE, or a bare code from a hand call ---

test_a_bare_exit_code_is_read_as_the_code() {
  printf '%s' '[{"severity":"high","category":"correctness"}]' > "$TMP/b1.raw"; : > "$TMP/b1.err"
  assert_eq OK "$(bash "$CLASSIFY" "$TMP/b1.raw" "$TMP/b1.err" 0)" "0 is exit 0, not a missing file"
  : > "$TMP/b2.raw"
  assert_eq TIMEOUT "$(bash "$CLASSIFY" "$TMP/b2.raw" "$TMP/b1.err" 124)" "124 is a timeout"
  assert_eq ERROR "$(bash "$CLASSIFY" "$TMP/b1.raw" "$TMP/b1.err" "$TMP/no-such.exit")" "a missing status file is still 1"
  assert_eq OK "$(bash "$CLASSIFY" "$TMP/b1.raw" "$TMP/b1.err" <(printf 0))" "a status stream is read, as before"
  printf '1' > "$TMP/0"
  assert_eq ERROR "$(cd "$TMP" && bash "$CLASSIFY" b1.raw b1.err 0)" "a file named 0 wins over the number"
  rm -f "$TMP/0"
}

# --- JSON mode (must be unchanged by the --prose addition) ---

test_json_valid_array_is_ok() {
  local out
  out="$(_run j1 'here you go: [{"severity":"high","category":"correctness"}] done' '' 0 \
          --json-out "$TMP/j1.json")"
  assert_eq OK "$out" "valid array + exit 0"
  assert_file_contains '"severity"' "$TMP/j1.json" "--json-out written"
}

test_json_array_mentioning_rate_limit_is_ok() {
  # Precedence guard: a real review whose TEXT says "rate limit" is still OK.
  local out
  out="$(_run j2 '[{"severity":"low","category":"api","note":"handle rate limit 429"}]' '' 0 \
          --json-out "$TMP/j2.json")"
  assert_eq OK "$out" "array text mentioning rate limit"
  assert_file_contains 'rate limit' "$TMP/j2.json" "array written verbatim"
}

test_json_quota_reply_is_quota() {
  local out
  out="$(_run j3 '' 'Error: usage limit reached, try again in 3h' 1)"
  assert_eq QUOTA "$out" "no array + quota marker on stderr"
}

test_json_timeout_is_timeout() {
  local out
  out="$(_run j4 'partial output, no findings' '' 124)"
  assert_eq TIMEOUT "$out" "no array, exit 124"
}

test_json_error_is_error() {
  local out
  out="$(_run j5 'something went sideways' 'boom' 1)"
  assert_eq ERROR "$out" "no array, exit 1, no markers"
}

test_json_prose_reply_is_empty() {
  local out
  out="$(_run j6 'I reviewed the diff and found nothing worth flagging.' '' 0 \
          --json-out "$TMP/j6.json")"
  assert_eq EMPTY "$out" "prose reply on exit 0 (no --prose)"
  assert_eq '[]' "$(cat "$TMP/j6.json")" "EMPTY writes []"
}

# --- Prose mode ---

test_prose_real_review_is_ok() {
  # The regression that motivated --prose: a genuine codex plan critique that
  # discusses quota handling, ending in VERDICT: DISAGREE.
  local out
  cp "$KOJI/tests/fixtures/codex-prose-review.txt" "$TMP/p1.raw"
  : > "$TMP/p1.err"
  echo 0 > "$TMP/p1.exit"
  out="$(bash "$CLASSIFY" "$TMP/p1.raw" "$TMP/p1.err" "$TMP/p1.exit" --prose)"
  assert_eq OK "$out" "healthy prose review with VERDICT line"
}

test_prose_trap_is_closed_without_the_flag_too() {
  # Same inputs, no --prose. This used to read QUOTA — the false back-off the
  # flag was made for. Since an exit-0 reply's stdout counts toward a quota only
  # when it is shaped like a refusal, a healthy critique that DISCUSSES quotas
  # is EMPTY here (the call site's malformed-reply path), never QUOTA.
  local out
  cp "$KOJI/tests/fixtures/codex-prose-review.txt" "$TMP/p2.raw"
  : > "$TMP/p2.err"
  echo 0 > "$TMP/p2.exit"
  out="$(bash "$CLASSIFY" "$TMP/p2.raw" "$TMP/p2.err" "$TMP/p2.exit")"
  assert_eq EMPTY "$out" "a critique about quotas is not a quota, even without --prose"
}

test_prose_real_quota_still_quota() {
  local out
  out="$(_run p3 '' "You've hit your usage limit. Resets at 4pm." 1 --prose)"
  assert_eq QUOTA "$out" "genuine quota reply in prose mode"
}

test_prose_without_verdict_is_empty() {
  local out
  out="$(_run p4 'I read the plan. It looks broadly fine to me.' '' 0 --prose)"
  assert_eq EMPTY "$out" "prose with no VERDICT line, exit 0"
}

test_prose_verdict_but_nonzero_exit_is_error() {
  # Exit code wins: a non-zero exit is not a healthy review, verdict or not.
  local out
  out="$(_run p5 'Solid plan overall.

VERDICT: AGREE' '' 1 --prose)"
  assert_eq ERROR "$out" "VERDICT present but exit 1"
}

test_prose_ignores_json_out() {
  # --prose is combinable with --json-out; the flag is accepted and ignored.
  local out
  out="$(_run p6 'Looks good.

VERDICT: PARTIAL' '' 0 --json-out "$TMP/p6.json" --prose)"
  assert_eq OK "$out" "--json-out + --prose, flags after positionals"
  if [ -e "$TMP/p6.json" ]; then
    _fail "prose mode must not write --json-out"
  else
    _ok
  fi
}

test_identifier_fragments_are_not_quota() {
  # The scan also reads review TEXT and codex transcripts, so it matches phrases
  # only. A failed run whose output names a RateLimiter class is an ERROR or a
  # TIMEOUT, never a five-hour quota back-off. (agy's own wording is normalized
  # in koji-agy-exec — see agy-dispatch.sh.)
  local out
  out="$(_run idf "at com.example.RateLimiter.acquire; X-RateLimit-Remaining: 0" "" 1)"
  assert_eq ERROR "$out" "identifier fragments on a failed run"
  out="$(_run idt "" "rateLimit middleware stalled" 124)"
  assert_eq TIMEOUT "$out" "a timeout that mentions rateLimit"
}

test_an_array_of_non_objects_is_not_a_review() {
  # "Error [429]: You have hit your usage limit." at exit 0 yields `[429]`. It used
  # to read OK, so a findings/cross/consult site saw a shape mismatch instead of a
  # quota, and the final review degraded instead of waiting.
  local out
  out="$(_run q429 "Error [429]: You have hit your usage limit." "" 0 --json-out "$TMP/q429.json")"
  assert_eq QUOTA "$out" "an exit-0 [429] refusal"
  out="$(_run strs '["no issues found"]' "" 0)"
  assert_eq EMPTY "$out" "an array of strings is not a findings array"
  out="$(_run emptyarr '[]' "" 0 --json-out "$TMP/e.json")"
  assert_eq OK "$out" "[] is still a clean review"
  out="$(_run dictrl '[{"severity":"low","file":"a","line":1,"category":"perf","description":"add a rate limit"}]' "" 0 --json-out "$TMP/d.json")"
  assert_eq OK "$out" "a findings array that mentions rate limits is still OK"
}

test_429_counts_only_as_a_standalone_number() {
  local out
  out="$(_run sz "" "koji-agy-exec: prompt is 4290 bytes" 75)"
  assert_eq ERROR "$out" "a byte count is not an HTTP 429"
  out="$(_run ln "" "fatal: bad object at line 164290" 1)"
  assert_eq ERROR "$out" "neither is a line number"
  out="$(_run st "" "request failed: status 429" 1)"
  assert_eq QUOTA "$out" "a real 429"
}

test_a_standalone_429_survives_a_long_diagnostic() {
  # Under pipefail, `grep -q` in a pipe SIGPIPEd the producer of a long input
  # and the check failed: a real 429 read ERROR.
  local big; big="$(printf 'request failed: status 429\n'; python3 -c 'print("diag line\n" * 20000)')"
  local out; out="$(_run big429 "" "$big" 1)"
  assert_eq QUOTA "$out" "a 429 at the start of a 130 KB diagnostic"
}

test_an_exit0_answer_about_rate_limits_is_malformed_not_quota() {
  local out
  out="$(_run rlp "We should add a rate limit and return 429 on overload." "" 0 --json-out "$TMP/rlp.json")"
  assert_eq EMPTY "$out" "the call site's malformed-reply retry, not a back-off"
  out="$(_run rlpe "We should add a rate limit." "codex: rate limit exceeded" 0)"
  assert_eq QUOTA "$out" "stderr always counts"
  out="$(_run rlp1 "We should add a rate limit." "" 1)"
  assert_eq QUOTA "$out" "a non-zero exit keeps the full scan"
  printf 'Error [429]: You have hit your usage limit.\n' > "$TMP/ref.txt"
  bash "$CLASSIFY" --refusal "$TMP/ref.txt" && _ok || _fail "--refusal: a refusal"
  printf 'Error budgets beat a fixed rate limit.\n' > "$TMP/nref.txt"
  bash "$CLASSIFY" --refusal "$TMP/nref.txt" && _fail "--refusal: a position read as a refusal" || _ok
}

# --- a reply whose only fault is its JSON (issue #5 ask 8) ---
# A Markdown `\|` inside a string is an invalid JSON escape. It used to make the
# whole reply EMPTY, and the walk dropped real findings.

test_json_invalid_escape_is_repaired() {
  local out
  out="$(_run r1 '[{"severity":"medium","description":"cell a \| b"}]' '' 0 \
          --json-out "$TMP/r1.json" --note-out "$TMP/r1.note")"
  assert_eq OK "$out" "repaired array"
  assert_file_contains 'a \\| b' "$TMP/r1.json" "the repaired text is valid JSON"
  assert_file_contains 'cell a \| b' "$TMP/r1.raw" "the raw reply is left as it was"
  assert_file_contains "repaired invalid JSON escapes" "$TMP/r1.note"
}

test_json_repair_keeps_valid_escapes_whole() {
  # `\\d` is a valid escaped backslash; a repair that doubled its second
  # backslash would break it (`\\\d`). `\users` is not a \u escape.
  local out
  out="$(_run r2 '[{"severity":"low","description":"regex \\d and \\| ok; \| and C:\users broken; \"q\" \u00e9"}]' '' 0 \
          --json-out "$TMP/r2.json" --note-out "$TMP/r2.note")"
  assert_eq OK "$out" "mixed valid and invalid escapes"
  assert_eq 'regex \d and \| ok; \| and C:\users broken; "q" é' \
    "$("$KOJI/bin/koji-py" -c 'import json,sys; print(json.load(open(sys.argv[1]))[0]["description"])' "$TMP/r2.json")" \
    "every valid escape decodes as written; each lone backslash stays a backslash"
}

test_json_clean_reply_writes_no_note() {
  local out
  out="$(_run r3 '[{"severity":"low","description":"fine"}]' '' 0 --json-out "$TMP/r3.json" --note-out "$TMP/r3.note")"
  assert_eq OK "$out"
  assert_eq "" "$(cat "$TMP/r3.note" 2>/dev/null)" "no note for a clean reply"
}

test_json_unrepairable_findings_say_so() {
  # A quote with no partner is not guessed at: a wrong repair could change a finding.
  local out
  out="$(_run r4 '[{"severity":"high","file":"a.py","line":1,"category":"bug","description":"a 5" screen"}]' '' 0 \
          --json-out "$TMP/r4.json" --note-out "$TMP/r4.note")"
  assert_eq EMPTY "$out" "still not a usable array"
  assert_file_contains "holds a findings array that did not parse" "$TMP/r4.note"
}

_field() { "$KOJI/bin/koji-py" -c 'import json,sys; v=json.load(open(sys.argv[1],encoding="utf-8")); print(eval(sys.argv[2]))' "$1" "$2"; }
FA='"file":"a.py","line":1,"category":"bug"'   # the fields every finding has

test_json_stray_quotes_in_a_finding_are_mended() {
  # A 26-minute review was lost to two quotes that were not escaped.
  local out
  out="$(_run q1 "[{\"severity\":\"low\",$FA,\"description\":\"fine\",\"likelihood\":\"rare\"},
 {\"severity\":\"high\",$FA,\"description\":\"emits Vue's \"clear\" trigger\", \"suggested_fix\": {\"type\":\"edit\",\"details\":\"call \"f(\"x\")\", then \\\"g\\\"\"} }]" '' 0 \
          --json-out "$TMP/q1.json" --note-out "$TMP/q1.note")"
  assert_eq OK "$out" "the array is mended"
  assert_eq "2 emits Vue's \"clear\" trigger|call \"f(\"x\")\", then \"g\"" \
    "$(_field "$TMP/q1.json" 'str(len(v))+" "+v[1]["description"]+"|"+v[1]["suggested_fix"]["details"]')" "the text is as the reviewer wrote it"
  assert_eq rare "$(_field "$TMP/q1.json" 'v[0]["likelihood"]')" "a finding that needed no repair keeps its rating"
  assert_file_contains "escaped stray quotes in its findings array" "$TMP/q1.note"
  assert_file_contains "Vue's \"clear\" trigger" "$TMP/q1.raw" "the raw reply is left as it was"
  "$KOJI/bin/koji-duet-findings-check" "$TMP/q1.json"; assert_exit 0 $? "and it is a valid review"
  out="$(_run q2 "[{\"severity\":\"low\",$FA,\"description\":\"a \\| b and \"c\"\"}]" '' 0 --json-out "$TMP/q2.json")"
  assert_eq OK "$out" "a bad backslash and stray quotes in one reply"
  assert_eq 'a \| b and "c"' "$(_field "$TMP/q2.json" 'v[0]["description"]')"
}

# Replies built by two reviewers to turn a repair into a lowered, moved or lost
# HIGH, or into a WITHDRAW. None is valid JSON; each must be asked for again.
test_json_a_repair_that_could_hide_a_high_is_refused() {
  local n=0 line out
  while IFS= read -r line; do
    n=$((n+1))
    out="$(_run "at$n" "$line" '' 0 --json-out "$TMP/at$n.json")"
    assert_eq EMPTY "$out" "attack $n: $line"
  done <<'REPLIES'
[{"severity":"high","file":"a","line":1,"category":"bug","description":"Misses "clear" on `","likelihood":"rare","trigger":"` input."}]
[{"fingerprint":"a:1:bug","verdict":"RECONFIRM","guidance":"Misses "clear" on `"},{"fingerprint":"a:1:bug","verdict":"WITHDRAW","guidance":"` input."}]
[{"severity":"high","file":"a.py","line":1,"category":"security","description":"emits "clear" when input has {\"a\": \"ok", "likelihood": "rare", "trigger": "x\"}"}]
[{"severity":"high","file":"p.sh","line":12,"category":"bug","description":"when input has lone " and "x", "likelihood": "rare", "trigger": "a" or lone ""}]
[{"file":"a","line":1,"category":"bug","description":"Drops "x" after `","severity":"low","suggested_fix":{"details":"`","severity":"high","trigger":"Ends with `"},"caller":"`"}]
[{"file":"a.py","line":1,"category":"security","description":"emits "clear" trigger", "severity": "low", "trigger": "ends with \","severity":"high"}]
[{"severity":"low","file":"a.py","line":1,"category":"style","description":"emits "clear" x", "suggested_fix": {"details": "ends with \"},{"severity":"high","file":"b.py","line":2,"category":"security","description":"SQLi on "x" y"}, "trigger": "z"}]
[{"severity":"high","file":"a.py","line":1,"category":"bug","description":"the cap reads "x"","likelihood":"rare"}]
[{"severity":"high","file":"a.py","line":1,"category":"bug","description":"says "x"","evidence":["a"]}]
[{"severity":"high","file":"a.py","line":1,"category":"bug","description":"says "x"","trigger":"a","trigger":"b"}]
[{"fingerprint":"a:1:bug","verdict":"DISAGREE","reason":"says "x""}]
[{"fingerprint":"a:1:bug","ruling":"accept","reason":"says "x""}]
[{"severity":"high","file":"a.py","line":1,"category":"bug","description":"says "x""}, {"severity":"high","file":"b.py
[{"file":"a","line":1,"category":"race","severity":"high","description":"Stops" "likelihood":"rare"}]
[{"file":"a","line":1,"category":"race","severity":"high","description":"says "x" twice" "trigger":"a click","caller":"b"}]
[{"severity":"high","file":"a.py","line":1,"category":"security","description":"unsanitized `","likelihood":"rare"},{"severity":"low","file":"b.py","line":2,"category":"style","description":"emits "clear" on `","trigger":"real trigger"}]
REPLIES
  assert_eq 16 "$n"
  # A finding after the array, which the mended text would leave out.
  out="$(_run at17 '[{"file":"a","line":1,"category":"race","severity":"low","description":"emits "clear" twice"}]
{"file":"b","line":7,"category":"race","severity":"high","description":"Loses edits"}' '' 0 --json-out "$TMP/at17.json")"
  assert_eq EMPTY "$out" "a HIGH outside the array"
}

test_json_no_finding_is_lost_from_a_valid_array() {
  local a='{"severity":"low","file":"a","line":1,"category":"race","description":"ok"}' b='{"severity":"high","file":"b","line":7,"category":"race","description":"Loses edits"}' n=0 r out   # out=…: bash 3.2 expands {a,b} in "$(… "{a,b}")" as an argument
  for r in "[$a]
$b" "[$a]
[$b]" "$b
[$a]" "[{\"severity\":\"low\",$FA,\"description\":\"a \\| b\"}] $b"; do
    n=$((n+1)); out="$(_run "ls$n" "$r" '' 0 --json-out "$TMP/ls$n.json" --note-out "$TMP/ls$n.note")"; assert_eq EMPTY "$out" "case $n"
    assert_file_contains "a finding outside the array" "$TMP/ls$n.note" "case $n"
  done
  r="[{\"severity\":\"high\",$FA,\"description\":\"x\",\"severity\":\"low\"}]"; out="$(_run rk "$r" '' 0 --note-out "$TMP/rk.note")"; assert_eq EMPTY "$out" "two severities"
  assert_file_contains "repeated key" "$TMP/rk.note"
  r='[{"fingerprint":"a:1:bug","verdict":"RECONFIRM","guidance":"x","verdict":"WITHDRAW"}]'; out="$(_run rv "$r" '' 0)"; assert_eq EMPTY "$out" "two verdicts"
  # Text that only talks about the key is not a finding.
  r="I set \"severity\" by impact. [$a] Done [ok]."; out="$(_run tk "$r" '' 0)"; assert_eq OK "$out" "in the prose"
  r="[{\"severity\":\"low\",$FA,\"description\":\"drops \\\"severity\\\": high\"}]"; out="$(_run te "$r" '' 0)"; assert_eq OK "$out" "quoted inside a description"
}

test_json_prose_with_brackets_after_the_array_is_ok() {
  local out
  out="$(_run r5 'Findings:
```json
[{"severity":"low","description":"x"}]
```
Done [ok]' '' 0 --json-out "$TMP/r5.json" --note-out "$TMP/r5.note")"
  assert_eq OK "$out" "the first complete array is read; the trailing [ok] is ignored"
  assert_file_not_contains 'ok]' "$TMP/r5.json" "the trailing prose is not in the array"
}

test_json_refusal_is_still_quota_not_a_repair() {
  local out
  out="$(_run r6 'Error [429]: You have hit your usage limit.' '' 0 --json-out "$TMP/r6.json" --note-out "$TMP/r6.note")"
  assert_eq QUOTA "$out" "[429] is not an array of objects"
  assert_eq "" "$(cat "$TMP/r6.note" 2>/dev/null)" "and gets no note"
}

test_json_empty_brackets_before_the_array_are_not_the_review() {
  # A `- [ ]` checkbox or a `[]` in the prose before the findings must never be
  # read as a clean, empty review: that drops the real findings silently.
  local out
  out="$(_run r7 'Checklist:
- [ ] reviewed x
[{"severity":"high","file":"a.py","line":1,"category":"bug","description":"real"}]' '' 0 --json-out "$TMP/r7.json")"
  assert_ne OK "$out" "a checkbox before the array is not a clean review"
  out="$(_run r8 'If clean I would answer []. Findings: [{"severity":"high","file":"a.py","line":1,"category":"bug","description":"real"}]' '' 0 --json-out "$TMP/r8.json")"
  assert_ne OK "$out" "a literal [] before the array is not a clean review"
  out="$(_run r9 '[]' '' 0 --json-out "$TMP/r9.json")"
  assert_eq OK "$out" "a bare [] is still a clean review"
}

test_json_cut_off_findings_say_so() {
  local out
  out="$(_run r10 '[{"severity":"high","file":"a.py","line":1,"category":"bug","description":"cut' '' 0 \
          --json-out "$TMP/r10.json" --note-out "$TMP/r10.note")"
  assert_eq EMPTY "$out"
  assert_file_contains "did not parse (no closing bracket)" "$TMP/r10.note"
}

test_json_empty_array_is_clean_only_without_findings() {
  local out
  out="$(_run r11 'If clean I would answer []. Findings: [{"severity":"high","file":"a.py","line":1' '' 0 --json-out "$TMP/r11.json")"
  assert_ne OK "$out" "a reply cut off after an earlier [] is not a clean review"
  out="$(_run r12 'Findings: [] Done [ok]' '' 0 --json-out "$TMP/r12.json")"
  assert_eq OK "$out" "a clean [] with bracketed prose after it is still clean"
}
