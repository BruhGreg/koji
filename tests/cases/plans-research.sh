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
