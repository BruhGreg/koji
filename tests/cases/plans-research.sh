# koji-plans-research --set-next-step + the symmetric quoted-scalar reader.

PR="$KOJI/bin/koji-plans-research"
export PROJECT_ROOT="$TMP/proj"
export PLANS_DIR="$PROJECT_ROOT/.koji/plans"
export RESEARCH_DIR="$PROJECT_ROOT/.koji/research"
mkdir -p "$PLANS_DIR" "$RESEARCH_DIR"

_plan() {   # _plan <name> <frontmatter lines...> → path (body is fixed)
  local f="$PLANS_DIR/$1.md"; shift
  { printf -- '---\n'; for l in "$@"; do printf '%s\n' "$l"; done; printf -- '---\n\n# Title\n\nbody line with $(not expanded) and `ticks`\n'; } > "$f"
  printf '%s' "$f"
}
_next() { "$PR" --get "$1" | cut -f7; }
_body() { awk 'f{print} /^---[[:space:]]*$/{c++; if(c==2)f=1}' "$1"; }

test_replaces_existing_next_step() {
  local f; f="$(_plan a "status: pending" "next-step: old text")"
  "$PR" --set-next-step "$f" "new text" >/dev/null
  assert_eq "new text" "$(_next "$f")"
  assert_eq 1 "$(grep -c '^next-step:' "$f")" "exactly one next-step line"
  assert_file_contains 'next-step: "new text"' "$f" "stored double-quoted"
}

test_inserts_when_absent_and_keeps_body() {
  local f before after; f="$(_plan b "status: pending")"
  before="$(_body "$f")"
  "$PR" --set-next-step "$f" "confirm issue #123: check quotes" >/dev/null
  after="$(_body "$f")"
  assert_eq "$before" "$after" "body untouched"
  assert_eq "confirm issue #123: check quotes" "$(_next "$f")" "# and : round-trip"
  assert_eq pending "$("$PR" --get "$f" | cut -f3)" "status still read"
}

test_quotes_and_backslashes_round_trip() {
  local f v; f="$(_plan c "status: pending")"
  v='say "hi" to C:\path\ and a \" literal'
  "$PR" --set-next-step "$f" "$v" >/dev/null
  assert_eq "$v" "$(_next "$f")"
}

test_rejects_multiline_and_empty() {
  local f rc=0; f="$(_plan d "status: pending" "next-step: keep")"
  "$PR" --set-next-step "$f" $'line1\nline2' >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "newline rejected"
  rc=0; "$PR" --set-next-step "$f" $'a\tb' >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "tab rejected"
  rc=0; "$PR" --set-next-step "$f" "" >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "empty rejected"
  assert_eq keep "$(_next "$f")" "file unchanged after rejections"
}

test_refuses_without_frontmatter() {
  local f="$PLANS_DIR/nofm.md" rc=0
  printf '# Just a title\n\nbody\n' > "$f"
  "$PR" --set-next-step "$f" "x" >/dev/null 2>&1 || rc=$?
  assert_exit 3 "$rc"
  assert_eq "# Just a title" "$(head -1 "$f")" "file untouched"
}

test_crlf_preserved() {
  local f="$PLANS_DIR/crlf.md"
  printf -- '---\r\nstatus: pending\r\nnext-step: old\r\n---\r\n\r\nbody\r\n' > "$f"
  "$PR" --set-next-step "$f" "new" >/dev/null
  assert_eq 6 "$(grep -c $'\r$' "$f")" "every line still CRLF"
  assert_eq new "$(_next "$f")"
}

test_windows_text_mode_does_not_change_plan_bytes() {
  local f="$PLANS_DIR/flags & spaces.md" v='verify --label A & B #123: run $job (one)'
  # A Windows text-mode grep sees LF for a CRLF pair.
  mkdir -p "$TMP/text-tools"
  cat > "$TMP/text-tools/grep" <<'SH'
#!/usr/bin/env bash
if [ "$#" = 2 ] && [ "$2" = $'\r$' ]; then
  tr -d '\r' | "$GREP_BIN" "$@"
else
  exec "$GREP_BIN" "$@"
fi
SH
  chmod +x "$TMP/text-tools/grep"
  printf -- '---\r\nstatus: pending\r\n---\r\n\r\nbody\r\n' > "$f"
  GREP_BIN="$(command -v grep)" PATH="$TMP/text-tools:$PATH" "$PR" --set-next-step "$f" "$v" >/dev/null
  printf -- '---\r\nstatus: pending\r\nnext-step: "%s"\r\n---\r\n\r\nbody\r\n' "$v" | cmp - "$f"
  assert_exit 0 $? 'insert with unchanged CRLF'
  printf 'title\r\n' > "$f"
  GREP_BIN="$(command -v grep)" PATH="$TMP/text-tools:$PATH" "$PR" --set-status "$f" pending >/dev/null
  assert_eq 6 "$(grep -c $'\r$' "$f")" 'prepend with unchanged CRLF'
}

test_reader_still_handles_unquoted_and_single_quoted() {
  local f
  f="$(_plan e "status: pending" "next-step: do the thing  # trailing comment")"
  assert_eq "do the thing" "$(_next "$f")" "unquoted: comment stripped"
  f="$(_plan f "status: pending" "next-step: 'single # not a comment'")"
  assert_eq "single # not a comment" "$(_next "$f")" "single-quoted keeps #"
  f="$(_plan g "status: pending" 'next-step: "double # inside"  # outside')"
  assert_eq "double # inside" "$(_next "$f")" "double-quoted keeps inner #, drops outer comment"
}

test_set_status_still_works_alongside() {
  local f; f="$(_plan h "status: pending" "next-step: n")"
  "$PR" --set-status "$f" in-progress >/dev/null
  assert_eq in-progress "$("$PR" --get "$f" | cut -f3)"
  assert_eq n "$(_next "$f")"
}

_status() { "$PR" --get "$1" | cut -f3; }
_walk() { grep "^walk-$2:" "$1" | head -1; }

test_set_walk_records_the_walk_and_derives_the_status_from_a_block_list() {
  local f out; f="$(_plan w1 "status: in-progress" "walks:" "  - A" "  - B")"
  out="$("$PR" --set-walk "$f" A "PASS after 1 fix round(s)")"
  assert_file_contains "status=in-progress" <(printf '%s\n' "$out") "one walk of two"
  assert_eq in-progress "$(_status "$f")" "B has no outcome yet"
  assert_file_contains 'walk-A: "PASS after 1 fix round(s) ' "$f"
  "$PR" --set-walk "$f" B "PASS" >/dev/null
  assert_eq completed "$(_status "$f")" "every listed walk passed"
  "$PR" --set-walk "$f" B "REJECT" >/dev/null
  assert_eq pending "$(_status "$f")" "a walk that no longer passes reopens the plan"
  assert_eq 1 "$(grep -c '^walk-B:' "$f")" "one line per walk"
  assert_eq 1 "$(grep -c '^status:' "$f")"
  assert_eq "$(printf 'body line with $(not expanded) and `ticks`')" "$(_body "$f" | tail -n1)" "body untouched"
}

test_set_walk_reads_an_inline_list_and_a_map_and_an_empty_list() {
  local f
  f="$(_plan w2 "status: pending" "walks: [A, 'B']")"
  "$PR" --set-walk "$f" A PASS >/dev/null; assert_eq pending "$(_status "$f")"
  "$PR" --set-walk "$f" B PASS >/dev/null; assert_eq completed "$(_status "$f")"
  f="$(_plan w3 "status: pending" "walks:" "  A: Parts 1–4" "  B: Parts 5–7" "next-step: x")"
  "$PR" --set-walk "$f" A PASS >/dev/null; assert_eq pending "$(_status "$f")" "B is still open"
  "$PR" --set-walk "$f" B PASS >/dev/null; assert_eq completed "$(_status "$f")"
  f="$(_plan w4 "status: pending" "walks: []")"
  "$PR" --set-walk "$f" A PASS >/dev/null
  assert_eq pending "$(_status "$f")" "no listed walk, so nothing to complete"
  assert_file_contains 'walk-A: "PASS ' "$f"
}

test_a_walk_that_cannot_be_read_never_completes_a_plan() {
  local f rc list
  for list in "walks: [A, B.v2]" "$(printf 'walks:\n  A: Setup\n  B - migrate\n  C: deploy')" "$(printf 'walks:   # order\n  - A\n  - B')"; do
    f="$(_plan wu "status: in-progress" "$list" 'walk-C: "PASS 2026-12-30"')"
    "$PR" --set-walk "$f" A PASS > /dev/null 2>&1; assert_eq in-progress "$(_status "$f")" "$list"
    rc=0; "$PR" --set-status "$f" completed > "$TMP/o" 2>&1 || rc=$?; assert_exit 2 "$rc" "$list"
  done
  f="$(_plan wq "status: pending" 'pending-checks: ["check 1,000 rows", phone]' 'check-phone: "PASS 2026-12-30"')"; "$PR" --set-status "$f" completed > "$TMP/o" 2>&1; assert_exit 2 $?; assert_file_contains "check 1," "$TMP/o"; assert_file_not_contains "phone" "$TMP/o"
}

test_a_list_of_checks_on_one_line_is_split_at_its_commas() {
  local f list want
  while IFS='|' read -r list want; do
    f="$(_plan wc "status: pending" "pending-checks: [$list] # by hand, 'today" 'check-phone: "PASS 2026-12-30"')"; "$PR" --set-status "$f" completed > "$TMP/o" 2>&1; assert_exit 2 $? "$list"
    assert_file_contains "malformed frontmatter ($want);" "$TMP/o" "$list"
  done <<'T'
, phone|<empty-pending-check>
phone,,windows|<empty-pending-check>, windows
test owner's iPhone, phone, verify user's settings|test owner's iPhone, verify user's settings
'it''s, still, one', phone|it's,  still,  one
"say \"hi, you\"", phone|say "hi,  you"
'it''s # one', phone|it's # one
owner's iPhone, phone|owner's iPhone
"review iOS, phone|<malformed-inline-pending-checks>
T
  for list in '""' "''" '[""]'; do   # one that says nothing blocks in every form; a list with nothing in it does not
    f="$(_plan wb "status: pending" "pending-checks: $list")"; "$PR" --set-status "$f" completed > "$TMP/o" 2>&1; assert_exit 2 $? "$list"; assert_file_contains "(<empty-pending-check>);" "$TMP/o" "$list"
  done
  for list in '[]' ''; do f="$(_plan wb "status: pending" "pending-checks: $list")"; "$PR" --set-status "$f" completed > "$TMP/o" 2>&1; assert_exit 0 $? "[$list] $(cat "$TMP/o")"; done
  f="$(_plan wg "status: pending" "pending-checks: [phone, ]" 'check-phone: "PASS 2026-12-30"')"; "$PR" --set-status "$f" completed > "$TMP/o" 2>&1; assert_exit 0 $? "$(cat "$TMP/o")"
  for list in 'pending-checks: "by hand' "$(printf 'pending-checks:\n  - "by hand')"; do
    f="$(_plan we "status: pending" "$list")"; "$PR" --set-status "$f" completed > "$TMP/o" 2>&1; assert_exit 2 $?; assert_file_contains "malformed frontmatter (<malformed-pending-check>);" "$TMP/o" "$list"
  done
  f="$(_plan wd "status: in-progress" "walks: [A, B, ]" 'walk-A: "PASS"')"; "$PR" --set-walk "$f" B PASS > /dev/null; assert_eq completed "$(_status "$f")" "a comma at the end of a list is no entry"
}

test_a_walk_s_scope_can_go_on_in_the_next_line() {
  local f t; t=$(printf '\t')
  _scopes() { local want="$1"; shift; f="$(_plan wl "status: pending" "walks:" "$@" "next-step: x")"; assert_eq "$(printf '%s' "$want" | tr '|' "$t")" "$("$PR" --walks "$f")"; }
  # One line is a value.
  _scopes $'A|Parts 1–4\nB|the # rest, it\'s\nC|a "b"\nD|"x" and y\nE|\nF|"open' '  A: Parts 1–4   # c' "  B: 'the # rest, it''s'  # c" '  C: "a \"b\""' '  D: "x" and y' "  E:   # c" '  F: "open'
  # More lines are kept as they are written: no word goes, and a comment still looks like one.
  _scopes $'A|Parts 1–4, see ⏎ https://example.org/docs   # c\nB|"Parts 5–7: ⏎ #124 and CI" # c\nC|> ⏎ - Part 8 of #124 ⏎ # Part 9\nD|' "  A: Parts 1–4, see" "    https://example.org/docs   # c" '  B: "Parts 5–7:' '    #124 and CI" # c' "  C: >" "    - Part 8 of #124" "" "    # Part 9" "  # a comment" "  - D"
  _scopes $'A|"#123": add rollback ⏎ - \'owner\'\'s #42\' ⏎ note: x\nB|' "  - A:" '      "#123": add rollback' "      - 'owner''s #42'" "      note: x" "  - B"
  # A list right below the name, no deeper: YAML allows it.
  _scopes $'API|- Build the API ⏎ - Write unit ⏎ tests\nUI|- Draw' "  API:" "  - Build the API" "  - Write unit" "    tests" "  UI:   # c" "  - Draw"
  _scopes $'API|- Build ⏎ # c ⏎ - Test\nUI|- Draw' "  API:" "  # first" "    # second" "  - Build" "    # c" "  - Test" "  UI: # c" "    # third" "    - Draw"
  _scopes $'A|Build it\nB|x' '- "A: Build it"   # c' '- "B": x'
  _scopes $'A|#778 Split the store # and CI\nB|one #2\nC|' '  - "A: #778 Split the store # and CI"   # c' "  - 'B: one #2'" '  - "C"  # c'
  _scopes $'A|Build #123 and ⏎ ship #124" # c\nB|x ⏎ y\'' '  - "A: Build #123 and' '    ship #124" # c' "  - 'B: x" "   y'"
  _scopes $'A|#123 fix the uploader ⏎ and test it" ⏎ # c\nB|say \\"no\\" ⏎ to \'it\'"' '  - "A:' '    #123 fix the uploader' '    and test it"' "      # c" '  - "B: say \"no\"' "    to 'it'\""
  _scopes $'A|- one ⏎ - two\nB|' "- A:" "  - one" "  - two" "- B"
}

test_a_doubled_quote_in_a_single_quoted_value_is_one_quote() {
  local f; f="$(_plan nq "status: in-progress" "next-step: 'Don''t ship until rollback passes'   # soon")"; assert_contains "Don't ship until rollback passes" "$("$PR" --filter open-plan)"
}

# Every line of the list is an entry, more of a scope, or stops the completion.
test_no_walk_of_a_list_is_left_out_in_silence() {
  local f lines walks; while IFS='|' read -r walks lines; do
    f="$(_plan wn "status: in-progress" "walks:" "$(printf -- "$lines")" 'walk-A: "PASS"' 'walk-B: "REJECT"')"
    assert_eq "$walks" "$("$PR" --walks "$f" | cut -f1 | paste -sd, -)" "$lines"
    "$PR" --set-status "$f" completed > "$TMP/o" 2>&1; assert_exit 2 $? "$lines"; "$PR" --check-complete "$f" > /dev/null 2>&1; assert_exit 1 $? "$lines"
  done <<'T'
A,B|  - A: Build\n    B: Ship
A,B|  - A\n    B: Ship
A,B|  - A\n      - B
A|  - A\n    and more
A|  - A: Build\n    and more
A,A|  - A: Build\n  - A: Ship
A,B|  A: Build\n  words\n  B: Ship
A,B|- A\n-\n- B
A,B|  A: Build\n  "B: Ship
A,B|- "A: Build\n  and ship\n- B
T
  # A quote over more lines: only a real closing quote closes it.
  f="$(_plan wq "status: in-progress" "walks:" '  - "A: Build' '    and say \"yes\"' "  - B" 'walk-A: "PASS"' 'walk-B: "PASS"')"; "$PR" --set-status "$f" completed > "$TMP/o" 2>&1; assert_exit 2 $?; assert_file_contains "<unreadable>" "$TMP/o"
  f="$(_plan wr "status: in-progress" "walks:" '  - "A: Build' '    and say \"yes\""' "      # c" "  - B" 'walk-A: "PASS"' 'walk-B: "PASS"')"; "$PR" --set-status "$f" completed > "$TMP/o" 2>&1; assert_exit 0 $? "$(cat "$TMP/o")"
  f="$(_plan wp "status: in-progress" 'walks: [A, "C]' 'walk-A: "PASS"' 'walk-C: "PASS"')"; "$PR" --set-status "$f" completed > "$TMP/o" 2>&1; assert_exit 2 $? "a quote that never closes"; f="$(_plan wp "status: in-progress" "walks: [A, 'C']" 'walk-A: "PASS"' 'walk-C: "PASS"')"; "$PR" --set-status "$f" completed > /dev/null 2>&1; assert_exit 0 $?
  assert_file_contains "<unreadable>" "$TMP/o"; f="$(_plan wo "status: in-progress" "walks: [A, A]" 'walk-A: "PASS"')"; "$PR" --set-status "$f" completed > "$TMP/o" 2>&1; assert_exit 2 $?; assert_file_contains "<A twice>" "$TMP/o"
}

test_set_walk_quotes_the_outcome_and_refuses_bad_input() {
  local f rc=0 v; f="$(_plan w5 "status: pending" "walks: [A]")"
  v='PASS "x" C:\p # not a comment'
  "$PR" --set-walk "$f" A "$v" >/dev/null
  assert_eq 'walk-A: "PASS \"x\" C:\\p # not a comment '"$(date +%Y-%m-%d)"'"' "$(_walk "$f" A)"
  assert_eq completed "$(_status "$f")"
  "$PR" --set-walk "$f" 'a b' PASS >/dev/null 2>&1 || rc=$?; assert_exit 2 "$rc" "a bad id"
  rc=0; "$PR" --set-walk "$f" A $'x\ny' >/dev/null 2>&1 || rc=$?; assert_exit 2 "$rc" "a multi-line outcome"
  rc=0; "$PR" --set-walk "$f" A "" >/dev/null 2>&1 || rc=$?; assert_exit 2 "$rc" "an empty outcome"
  rc=0; "$PR" --set-walk "$PLANS_DIR/none.md" A PASS >/dev/null 2>&1 || rc=$?; assert_exit 1 "$rc" "no such plan"
  rc=0; "$PR" --set-walk "$f" A >/dev/null 2>&1 || rc=$?; assert_exit 1 "$rc" "missing argument"
}

test_set_status_completed_is_refused_until_every_walk_passes() {
  local f rc=0; f="$(_plan w6 "status: in-progress" "walks: [A, B]")"
  "$PR" --set-status "$f" completed >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "no walk has a PASS"
  assert_eq in-progress "$(_status "$f")" "unchanged"
  "$PR" --set-walk "$f" A PASS >/dev/null
  rc=0; "$PR" --set-status "$f" completed >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "one walk of two"
  "$PR" --set-walk "$f" B PASS >/dev/null
  "$PR" --set-status "$f" archived >/dev/null; assert_eq archived "$(_status "$f")" "other statuses are free"
  rc=0; "$PR" --set-status "$f" completed >/dev/null 2>&1 || rc=$?
  assert_exit 0 "$rc" "all walks passed"
  local g; g="$(_plan w7 "status: in-progress")"
  rc=0; "$PR" --set-status "$g" completed >/dev/null 2>&1 || rc=$?
  assert_exit 0 "$rc" "a plan without walks is unaffected"
}

test_a_walk_that_passed_with_notes_completes_the_plan() {
  local f rc=0
  f="$(_plan wn1 "status: in-progress" "walks: [A, B]")"
  "$PR" --set-walk "$f" A PASS-WITH-NOTES >/dev/null
  assert_eq in-progress "$(_status "$f")" "one walk of two"
  "$PR" --set-walk "$f" B "PASS after 1 fix round(s)" >/dev/null
  assert_eq completed "$(_status "$f")" "PASS-WITH-NOTES is a verdict of koji's own synthesizer"
  "$PR" --check-complete "$f" || rc=$?; assert_exit 0 "$rc" "--check-complete reads it the same way"
  f="$(_plan wn2 "status: in-progress" "walks: [A]" 'walk-A: "PASS-WITH-NOTES (2 low) 2026-12-27"')"
  rc=0; "$PR" --set-status "$f" completed >/dev/null 2>&1 || rc=$?; assert_exit 0 "$rc" "with a remark"
  local v
  for v in PASS-WITH-NOTES-PRELIMINARY PASS-PRELIMINARY CONTESTED "REJECT (PASS-WITH-NOTES before)"; do
    f="$(_plan wn3 "status: in-progress" "walks: [A]")"
    "$PR" --set-walk "$f" A "$v" >/dev/null
    rc=0; "$PR" --set-status "$f" completed >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "$v is not a pass"
  done
  # A pending check is cleared by --clear-check alone, never by a review's verdict.
  f="$(_plan wn4 "status: in-progress" "walks: [A]" "pending-checks: [phone]" 'check-phone: "PASS-WITH-NOTES 2026-12-27"')"
  "$PR" --set-walk "$f" A PASS-WITH-NOTES >/dev/null 2>&1
  assert_eq in-progress "$(_status "$f")" "the open check holds the plan back"
}

test_walks_prints_each_listed_walk_with_its_scope() {
  local f
  f="$(_plan x1 "status: pending" "walks:" "  A: Parts 1–4" "  B: 'Parts 5, 6'" "next-step: x")"
  assert_eq "$(printf 'A\tParts 1–4\nB\tParts 5, 6')" "$("$PR" --walks "$f")" "a map"
  f="$(_plan x2 "walks: [A, \"B\"]")"
  assert_eq "$(printf 'A\t\nB\t')" "$("$PR" --walks "$f")" "an inline list"
  f="$(_plan x3 "walks:" "- A" "  - B   # second" "status: pending")"
  assert_eq "$(printf 'A\t\nB\t')" "$("$PR" --walks "$f")" "a block list"
  f="$(_plan x4 "walks: []" "status: pending")"
  assert_eq "" "$("$PR" --walks "$f")" "an empty list"
  f="$(_plan x5 "status: pending")"
  assert_eq "" "$("$PR" --walks "$f")" "no walks key"
  local rc=0; "$PR" --walks "$TMP/none.md" >/dev/null 2>&1 || rc=$?; assert_exit 1 "$rc"
}

test_walks_keeps_a_hash_inside_a_quoted_scope_and_strips_a_trailing_comment() {
  local f
  f="$(_plan q1 "walks:" "  A: \"resolve #42 before shipping\"" "  B: Parts 1-4  # note" "  C: 'x # y'  # tail" "status: pending")"
  assert_eq "$(printf 'A\tresolve #42 before shipping\nB\tParts 1-4\nC\tx # y')" "$("$PR" --walks "$f")" "quoted # is data, unquoted # starts a comment"
}

test_front_matter_reads_reach_200_lines() {
  local f i lines=("status: pending")
  for i in $(seq 1 80); do lines+=("k$i: v"); done
  lines+=("walks: [A]")
  f="$(_plan far "${lines[@]}")"
  assert_eq "A" "$("$PR" --walks "$f" | cut -f1)" "walks past line 50"
  "$PR" --set-status "$f" in-progress >/dev/null
  assert_eq in-progress "$(_status "$f")" "set-status sees the closing fence past line 50"
  assert_eq 1 "$(grep -c '^status:' "$f")" "no second status line"
}

test_walks_unescapes_yaml_quoting_in_a_scope() {
  local f
  f="$(_plan e1 "walks:" "  A: 'Fix owner''s parser and ship #42'" '  B: "say \"hi\" #1 \\ x"  # c' "status: pending")"
  assert_eq "$(printf 'A\tFix owner'"'"'s parser and ship #42\nB\tsay "hi" #1 \\ x')" "$("$PR" --walks "$f")" "doubled quote, escaped quote and backslash"
}

test_resolve_kind_rejects_missing_dir_escape_and_symlinks() {
  # R6 security fix: when RESEARCH_DIR is missing, --get on an arbitrary repo file must NOT match `/*`.
  local root="$TMP/esc"; mkdir -p "$root/.koji/plans"
  printf '0.17.0\n' > "$root/VERSION"
  cat > "$root/.koji/plans/real.md" <<'EOF'
---
status: pending
---
# Real
EOF
  ln -s "$root/VERSION" "$root/.koji/plans/link.md"
  local rc=0
  env PROJECT_ROOT="$root" PLANS_DIR="$root/.koji/plans" RESEARCH_DIR="$root/.koji/no-such-research" \
    "$PR" --get VERSION >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "missing RESEARCH_DIR must not match VERSION via /*"
  rc=0
  env PROJECT_ROOT="$root" PLANS_DIR="$root/.koji/plans" RESEARCH_DIR="$root/.koji/no-such-research" \
    "$PR" --get .koji/plans/link.md >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "symlink inside plans dir is rejected"
}

test_pending_checks_block_completion_until_cleared_and_fail_closed() {
  local f rc
  f="$(_plan pc1 "status: in-progress" "pending-checks: [ios-smoke, e2e-device]")"
  assert_eq "$(printf 'ios-smoke\ne2e-device')" "$("$PR" --pending-checks "$f")" "lists both open checks"
  rc=0; "$PR" --set-status "$f" completed >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "completed refused while pending checks remain"
  assert_eq in-progress "$(_status "$f")" "status unchanged"

  "$PR" --clear-check "$f" ios-smoke >/dev/null
  assert_eq "e2e-device" "$("$PR" --pending-checks "$f")" "only second check remains"
  rc=0; "$PR" --set-status "$f" completed >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "still refused with one open check"

  "$PR" --clear-check "$f" e2e-device >/dev/null
  assert_eq "" "$("$PR" --pending-checks "$f")" "all checks cleared"
  "$PR" --set-status "$f" completed >/dev/null
  assert_eq completed "$(_status "$f")" "completed succeeds once all checks pass"
  rc=0; "$PR" --check-complete "$f" || rc=$?
  assert_exit 0 "$rc" "--check-complete passes on completed plan"

  # Free-text item fails closed (never silently dropped)
  f="$(_plan pc2 "status: in-progress" "pending-checks:" "  - run the real iPhone test")"
  assert_eq "run the real iPhone test" "$("$PR" --pending-checks "$f")" "free-text check stays pending"
  rc=0; "$PR" --set-status "$f" completed >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "free-text check blocks completion"

  # Duplicate key fails closed
  f="$(_plan pc3 "status: in-progress" "pending-checks: [a]" "pending-checks: []")"
  rc=0; "$PR" --set-status "$f" completed >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "duplicate key fails closed"
}

test_set_walk_exits_0_without_promoting_when_pending_checks_open_and_warns_missing_walks() {
  local f out err rc
  f="$(_plan pw1 "status: in-progress" "walks: [A]" "pending-checks: [device-check]")"
  rc=0
  out="$("$PR" --set-walk "$f" A PASS 2>"$TMP/pw1.err")" || rc=$?
  assert_exit 0 "$rc" "--set-walk exits 0 even when pending checks hold status back"
  assert_eq in-progress "$(_status "$f")" "status not promoted while check is pending"
  assert_file_contains "pending checks remain" "$TMP/pw1.err" "note explains why status stayed"

  # M8: plan without walks: emits clear warning
  f="$(_plan pw2 "status: pending")"
  "$PR" --set-walk "$f" A PASS >/dev/null 2>"$TMP/pw2.err"
  assert_file_contains "has no walks: map" "$TMP/pw2.err" "warns when walks: is absent"
}

test_add_author_family_rewrites_clean_inline_list() {
  local f
  f="$(_plan af1 "status: in-progress" "author-families:" "  - claude@abc123")"
  "$PR" --add-author-family "$f" "gpt@abc123" >/dev/null
  assert_eq "$(printf 'claude@abc123\ngpt@abc123')" "$("$PR" --author-families "$f")" "both families kept"
  # No orphaned block-list lines left behind
  assert_eq "0" "$(grep -c '^  - claude@abc123' "$f" || true)" "old block-list lines removed cleanly"
  # Idempotent
  "$PR" --add-author-family "$f" "gpt@abc123" >/dev/null
  assert_eq "2" "$("$PR" --author-families "$f" | wc -l | tr -d ' ')" "no duplicate entry"
}

test_review_regressions_strict_frontmatter_and_walks() {
  local f rc=0
  # 1. Zero-indent block list under walks: completes cleanly (Claude #3 / Codex M10)
  f="$(_plan zi1 "status: in-progress" "walks:" "- A" "- B" "walk-A: \"PASS 2026-12-16\"")"
  "$PR" --set-walk "$f" B "PASS" >/dev/null
  assert_file_contains "status: completed" "$f" "zero-indent walks list auto-completes"
  "$PR" --check-complete "$f" >/dev/null && _ok || _fail "--check-complete accepts zero-indent walks list"

  # 2. Indented list following inline pending-checks: [] fails closed (Codex H4)
  f="$(_plan badind "status: pending" "pending-checks: []" "  - rogue")"
  rc=0; "$PR" --set-status "$f" completed >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "indented line after pending-checks: [] rejected"

  # 3. PASS_PENDING does NOT clear a pending check (Codex H4)
  f="$(_plan passpfx "status: pending" "pending-checks: [device]" "check-device: PASS_PENDING")"
  rc=0; "$PR" --set-status "$f" completed >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "PASS_PENDING must not clear pending check"

  # 4. Quoted walk key "A": UI with walk-A: REJECT blocks completion (Codex H4)
  f="$(_plan qwalk "status: in-progress" "walks:" '  "A": UI' 'walk-A: "REJECT 2026-12-16"')"
  rc=0; "$PR" --set-status "$f" completed >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc" "quoted walk key with REJECT blocks completed"

  # 5. Unclosed frontmatter (>200 lines) refused without prepending second block (Codex M11)
  f="$PLANS_DIR/unclosed.md"
  { printf -- '---\nstatus: pending\n'; for i in $(seq 1 205); do printf 'k%d: v\n' "$i"; done; printf -- '---\n# Body\n'; } > "$f"
  rc=0; "$PR" --set-status "$f" completed >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] && _ok || _fail "overlong frontmatter must fail"
  assert_eq "2" "$(grep -c '^---$' "$f")" "no duplicate frontmatter block prepended"

  # 6. CRLF preserved by --add-author-family (Codex L1)
  f="$PLANS_DIR/crlf-af.md"
  printf -- '---\r\nstatus: pending\r\n---\r\n# Body\r\n' > "$f"
  "$PR" --add-author-family "$f" "claude@abc123" >/dev/null
  "$KOJI/bin/koji-py" -c 'import sys; b=open(sys.argv[1],"rb").read(); assert b"\r\n" in b and b"claude@abc123" in b' "$f" \
    && _ok || _fail "CRLF lost in --add-author-family"
}

test_a_plan_that_only_waits_for_checks_is_not_open_work() {
  local open waiting
  rm -f "$PLANS_DIR"/*.md
  _plan w-walks "status: in-progress" "walks: [A, B]" 'walk-A: "PASS 2026-12-30"' 'walk-B: "PASS-WITH-NOTES 2026-12-31"' "pending-checks: [phone, windows]" 'check-phone: "PASS 2026-12-31"' "next-step: ask for a Windows run" > /dev/null
  _plan w-plain "status: pending" "implemented: 2026-12-31" 'final-review: "PASS after 1 fix round(s)"' "pending-checks:" "  - try it on a real phone" "  - read the 1,000-row export" > /dev/null
  _plan o-walk "status: in-progress" "walks: [A, B]" 'walk-A: "PASS 2026-12-30"' "pending-checks: [phone]" > /dev/null
  _plan o-wrapped "status: in-progress" "walks:" "  A: the parts" "    one to four" "  B: the rest" 'walk-A: "PASS 2026-12-30"' "pending-checks: [phone]" > /dev/null
  _plan o-unread "status: in-progress" "walks:" "  A: Setup" "  B - migrate" "  C: deploy" 'walk-A: "PASS 2026-12-30"' "pending-checks: [phone]" > /dev/null
  _plan o-inline "status: in-progress" "walks: [A, B.v2]" 'walk-A: "PASS 2026-12-30"' "pending-checks: [phone]" > /dev/null
  _plan o-blank "status: in-progress" "walks:" "- A" "-" "- B" 'walk-A: "PASS 2026-12-30"' "pending-checks: [phone]" > /dev/null
  _plan o-quotes "status: in-progress" 'walks: [A, ""]' 'walk-A: "PASS 2026-12-30"' "pending-checks: [phone]" > /dev/null
  _plan o-cut "status: in-progress" "walks: [A," 'walk-A: "PASS 2026-12-30"' "pending-checks: [phone]" > /dev/null
  _plan o-dash "status: in-progress" "walks:" "- A" "  -" 'walk-A: "PASS 2026-12-30"' "pending-checks: [phone]" > /dev/null
  _plan o-null "status: in-progress" "implemented: null" "final-review: PASS" "pending-checks: [phone]" > /dev/null
  _plan o-open "status: in-progress" "implemented: 2026-12-30" 'final-review: "PASS' "pending-checks: [phone]" > /dev/null
  _plan o-opened "status: in-progress" "walks: [A]" 'walk-A: "PASS' "pending-checks: [phone]" > /dev/null
  _plan o-checked "status: in-progress" "walks: [A]" 'walk-A: "PASS"' "pending-checks: [phone, windows]" 'check-phone: "PASS 2026-12-31' > /dev/null
  _plan o-remark "status: in-progress" "walks: # release order" "  A: Setup" "  B: deploy" 'walk-A: "PASS 2026-12-30"' "pending-checks: [phone]" > /dev/null
  _plan o-named "status: in-progress" "walks:" "  - A" "  - the second one" 'walk-A: "PASS 2026-12-30"' "pending-checks: [phone]" > /dev/null
  _plan o-revised "status: pending" "implemented: 2026-12-31" "final-review: PASS" "duet-planned-after-build: yes" "pending-checks: [phone]" > /dev/null
  _plan o-reject "status: pending" "implemented: 2026-12-31" "final-review: REJECT" "pending-checks: [phone]" > /dev/null
  _plan o-passing "status: pending" "implemented: 2026-12-31" "final-review: PASSING-SOON" "pending-checks: [phone]" > /dev/null
  _plan o-review "status: pending" "implemented: 2026-12-31" "final-review: PASS" "pending: review" "pending-checks: [phone]" > /dev/null
  _plan o-reviews "status: pending" "implemented: 2026-12-31" "final-review: PASS" "pending:" "  - review" "pending-checks: [phone]" > /dev/null
  _plan o-new "status: pending" "pending-checks: [phone]" > /dev/null
  _plan o-cleared "status: in-progress" "walks: [A]" 'walk-A: "PASS 2026-12-30"' "pending-checks: [phone]" 'check-phone: "PASS 2026-12-31"' > /dev/null
  _plan o-broken "status: in-progress" "walks: [A]" 'walk-A: "PASS 2026-12-30"' "pending-checks: [phone" > /dev/null
  _plan o-twice "status: in-progress" "walks: [A]" 'walk-A: "PASS 2026-12-30"' "pending-checks: [phone]" "pending-checks: [a]" > /dev/null
  # Built again after that: only its check is open now. A plan in walks keeps its mark, because an old PASS can be there.
  _plan w-again "status: pending" "duet-planned-after-build: yes" "implemented: 2026-12-31" "final-review: PASS" "pending-checks: [phone]" > /dev/null
  _plan o-rewalk "status: pending" "duet-planned-after-build: yes" "walks: [A]" 'walk-A: "PASS"' "pending-checks: [phone]" > /dev/null
  for open in w-again o-rewalk; do cp "$PLANS_DIR/$open.md" "$TMP/before"
    "$PR" --set-status "$PLANS_DIR/$open.md" completed > /dev/null 2>&1; assert_exit 2 $? "$open"; cmp -s "$PLANS_DIR/$open.md" "$TMP/before"; assert_exit 0 $? "$open: a refusal writes nothing"
    "$PR" --set-status "$PLANS_DIR/$open.md" completed --built > /dev/null 2>&1; assert_exit 2 $? "$open"
  done
  assert_file_contains planned-after "$PLANS_DIR/o-rewalk.md"; assert_file_not_contains planned-after "$PLANS_DIR/w-again.md"; assert_file_contains "final-review: PASS" "$PLANS_DIR/w-again.md"
  open=$("$PR" --filter open-plan | cut -f1 | sed 's,.*/,,' | sort | tr '\n' ' ')
  assert_eq "o-blank.md o-broken.md o-checked.md o-cleared.md o-cut.md o-dash.md o-inline.md o-named.md o-new.md o-null.md o-open.md o-opened.md o-passing.md o-quotes.md o-reject.md o-remark.md o-review.md o-reviews.md o-revised.md o-rewalk.md o-twice.md o-unread.md o-walk.md o-wrapped.md " "$open"
  assert_eq 27 "$("$PR" --count active-plan)" "/wrap still sees all of them"; assert_eq 24 "$("$PR" --count open-plan)"
  assert_eq 7 "$("$PR" --filter open-plan | awk -F'\t' '{ print NF }' | sort -u)"
  assert_eq "o-revised.md o-rewalk.md " "$("$PR" --filter open-plan | awk -F'\t' '$3 == "pending (revised)" { print $1 }' | sed 's,.*/,,' | tr '\n' ' ')" "a built plan with work again"
  assert_not_contains "(revised)" "$("$PR" --filter active-plan)"
  "$PR" --set-walk "$PLANS_DIR/o-rewalk.md" A REJECT > /dev/null; assert_file_contains planned-after "$PLANS_DIR/o-rewalk.md"
  "$PR" --set-walk "$PLANS_DIR/o-rewalk.md" A PASS > /dev/null 2>&1; assert_file_not_contains planned-after "$PLANS_DIR/o-rewalk.md" "every walk passed again"; rm "$PLANS_DIR/o-rewalk.md"
  waiting=$("$PR" --waiting); assert_exit 0 $?
  assert_contains ".koji/plans/w-walks.md waits only for: windows — next: ask for a Windows run" "$waiting"
  assert_contains ".koji/plans/w-plain.md waits only for: try it on a real phone, read the 1,000-row export" "$waiting"
  assert_contains "w-again.md waits only for: phone" "$waiting"; assert_eq 4 "$(printf '%s\n' "$waiting" | wc -l | tr -d ' ')"; assert_contains "--clear-check" "$(printf '%s\n' "$waiting" | tail -n 1)"
  # The path is printed as the curated list has it, and --clear-check takes it.
  waiting=$(PLANS_DIR="$PROJECT_ROOT/./.koji//plans" "$PR" --waiting); assert_contains "$(printf '\n').koji/plans/w-walks.md waits" "$(printf '\n')$waiting"; assert_not_contains "/./" "$waiting"
  PLANS_DIR="$PROJECT_ROOT/./.koji//plans" "$PR" --clear-check .koji/plans/w-walks.md windows > /dev/null; assert_exit 0 $?
  assert_file_contains "status: completed" "$PLANS_DIR/w-walks.md" "its last check: the plan is done"
  # One check of two, a plan that was never built, and an archived one keep their status.
  local f; f=$(_plan w-two "status: pending" "implemented: 2026-12-20" "final-review: PASS" "pending-checks: [phone, tablet]"); "$PR" --clear-check "$f" phone > /dev/null; assert_eq pending "$(_status "$f")"
  "$PR" --clear-check "$f" tablet > /dev/null; assert_eq completed "$(_status "$f")"
  f=$(_plan w-not "status: in-progress" "pending-checks: [phone]"); "$PR" --clear-check "$f" phone > /dev/null; assert_eq in-progress "$(_status "$f")"
  f=$(_plan w-old "status: archived" "implemented: 2026-12-20" "final-review: PASS" "pending-checks: [phone]"); "$PR" --clear-check "$f" phone > /dev/null; assert_eq archived "$(_status "$f")"
  rm "$PLANS_DIR"/w-*.md; assert_eq "" "$("$PR" --waiting)" "nothing waits: silent"
}
