#!/usr/bin/env bash
# tests/cases/verdict-consensus.sh — koji-duet-verdict and the consensus helper.
#
# One parser reads every vote: the wrapper's `--expect verdict` check, the
# classifier's --prose mode, and koji-triangulate-review-consensus. These tests
# pin the two ways the old in-file grep auto-locked a plan, and the markdown
# forms reviewers really write.

VERDICT="$KOJI/bin/koji-duet-verdict"
CONSENSUS="$KOJI/bin/koji-triangulate-review-consensus"

_v() {   # _v <text> — the token koji-duet-verdict reads from a file holding <text>
  printf '%s\n' "$1" > "$TMP/v.txt"
  "$VERDICT" "$TMP/v.txt"
}

test_plain_tokens() {
  assert_eq AGREE "$(_v 'VERDICT: AGREE')"
  assert_eq PARTIAL "$(_v 'VERDICT: PARTIAL')"
  assert_eq DISAGREE "$(_v 'verdict: disagree')" "case-folded"
}

test_markdown_forms_are_read() {
  assert_eq AGREE "$(_v '**VERDICT: AGREE**')" "bold line"
  assert_eq AGREE "$(_v '**VERDICT:** AGREE')" "bold label"
  assert_eq DISAGREE "$(_v 'VERDICT: **DISAGREE**: the plan skips X')" "bold token, then a reason"
  assert_eq PARTIAL "$(_v '**VERDICT: PARTIAL**: needs two fixes')" "a reason after the bold close"
  assert_eq AGREE "$(_v '- **VERDICT:** AGREE.')" "list item, trailing period"
  assert_eq AGREE "$(_v '## VERDICT: AGREE')" "heading"
}

test_only_exact_tokens_count() {
  assert_eq UNKNOWN "$(_v 'VERDICT: AGREEMENT IS NOT POSSIBLE')" "a word that starts with AGREE is not AGREE"
  assert_eq UNKNOWN "$(_v 'VERDICT: MOSTLY AGREE')"
  assert_eq UNKNOWN "$(_v 'VERDICT:')" "an empty vote"
  assert_eq UNKNOWN "$(_v 'The verdict is AGREE')" "no VERDICT: label"
  assert_eq UNKNOWN "$(_v 'Final VERDICT: AGREE')" "the label must open the line"
}

test_a_quoted_line_is_no_vote() {
  assert_eq UNKNOWN "$(_v '> VERDICT: AGREE')" "only a quote"
  assert_eq DISAGREE "$(_v "$(printf 'VERDICT: DISAGREE: drops data\n\nThe other critic wrote:\n\n> VERDICT: AGREE')")" "a quote after the vote"
  _consensus 'VERDICT: AGREE' "$(printf 'VERDICT: DISAGREE\n\n> VERDICT: AGREE')"; assert_exit 1 "$RC" "a quoted AGREE never locks"
  _consensus 'VERDICT: AGREE' "$(printf 'The draft says VERDICT: AGREE.\nVERDICT: AGREE\n\n> VERDICT: DISAGREE: drops the lock')"; assert_exit 1 "$RC" "an AGREE that a quoted vote contradicts never locks"
  _consensus 'VERDICT: AGREE' "$(printf 'VERDICT: DISAGREE: no lock\n\n```\nVERDICT: AGREE\n```')"; assert_exit 1 "$RC" "an example never locks"
}

test_windows_line_ends_and_a_reason_without_a_mark() {
  assert_eq AGREE "$(_v "$(printf 'fine\r\n\r\nVERDICT: AGREE\r')")" "CRLF"
  assert_eq DISAGREE "$(_v 'VERDICT: DISAGREE with the lock order')"; assert_eq PARTIAL "$(_v 'VERDICT: PARTIAL because step 2 waits')"
  assert_eq UNKNOWN "$(_v 'VERDICT: AGREE with the lock order')" "AGREE stays strict: it can lock"
  assert_eq UNKNOWN "$(_v 'VERDICT: PARTIALLY')"; assert_eq UNKNOWN "$(_v 'VERDICT: DISAGREEMENT remains')"
}

test_both_readers_of_a_vote_say_the_same() {   # koji-duet-verdict, and koji-loop notes for the open notes of a plan
  local line want said r="$TMP/both"; mkdir -p "$r"; echo codex > "$r/lead"
  while IFS='|' read -r line want; do
    printf 'words.\n\n%b\n' "$line" > "$r/round-3-critique.md"; printf '# Plan\n' > "$r/body"
    assert_eq "$want" "$("$VERDICT" "$r/round-3-critique.md")" "$line"
    said=$("$KOJI/bin/koji-loop" notes "$r" 3 "$r/body")$(cat "$r/body")
    case "$want" in
      AGREE) assert_contains "agreed and left notes" "$said" "$line" ;;
      UNKNOWN) assert_contains "gave no verdict, see below" "$said" "$line" ;;
      *) assert_contains "- reviewer: " "$said" "$line"; assert_not_contains "no verdict" "$said" "$line" ;;
    esac
  done <<'T'
VERDICT: AGREE|AGREE
VERDICT: AGREE\r|AGREE
**VERDICT: AGREE** (nits)|AGREE
VERDICT: AGREE with the order|UNKNOWN
VERDICT: DISAGREE with the order|DISAGREE
VERDICT: DISAGREE\n\n> VERDICT: AGREE|DISAGREE
> VERDICT: AGREE|UNKNOWN
VERDICT: PARTIAL because it waits\r|PARTIAL
VERDICT: PARTIALLY|UNKNOWN
VERDICT: AGREE\n\n> VERDICT: DISAGREE: y|UNKNOWN
VERDICT: AGREE\n\n> VERDICT: AGREE|AGREE
VERDICT: DISAGREE: x\n\n```\nVERDICT: AGREE\n```|DISAGREE
VERDICT: AGREE\n\n- ~~~md\n  VERDICT: PARTIAL: z\n  ~~~\n\nDone.|UNKNOWN
```\nVERDICT: AGREE\n```\n\nVERDICT: DISAGREE: x|DISAGREE
```\nVERDICT: AGREE\n```\n\nStep 2 is wrong.|UNKNOWN
```\nVERDICT: AGREE\n```\n\n> VERDICT: DISAGREE: x|UNKNOWN
Fine.\n\n```\nVERDICT: AGREE\n```|AGREE
```markdown\nA gap.\n\n```sh\nls\n```\n\nVERDICT: PARTIAL: x\n```|PARTIAL
```\nnever closed\n\nVERDICT: PARTIAL: x|PARTIAL
```VERDICT: AGREE```|AGREE
VERDICT: AGREE — nits|AGREE
VERDICT: AGREE-ish|UNKNOWN
VERDICT: AGREE\n\nVERDICT\xc2\xa0: DISAGREE: drops data|DISAGREE
VERDICT:\xc2\xa0AGREE|AGREE
VERDICT: AGREE\n\n> 1. VERDICT: DISAGREE: data loss|UNKNOWN
VERDICT: AGREE\n\n2) **VERDICT: PARTIAL**: x|UNKNOWN
1. VERDICT: AGREE|UNKNOWN
VERDICT: PARTIAL: as in round 2.\n\nNow:\n\n```\nVERDICT: DISAGREE: step 2\n```|UNKNOWN
VERDICT: PARTIAL: x\n\n> VERDICT: AGREE|PARTIAL
Verdict:\n\nDISAGREE: step 2.\n\nNot yet:\n\n```\nVERDICT: AGREE\n```|UNKNOWN
```\nVERDICT: DISAGREE: step 2 drops\nthe table.\n```|DISAGREE
```\nVERDICT: AGREE\nbut not yet.\n```|UNKNOWN
```\nVERDICT: DISAGREE: x\n```\n\nNot yet:\n\n```\nVERDICT: PARTIAL\n```|UNKNOWN
```markdown\n```\nVERDICT: AGREE\n```\n\nVERDICT: DISAGREE: x\n\n```\nVERDICT: PARTIAL\n```\n```|UNKNOWN
> VERDICT: DISAGREE: round 1\n\nThat is fixed.\n\nVERDICT: AGREE|AGREE
Before:\n\n```\nVERDICT: DISAGREE: round 1\n```\n\nVERDICT: AGREE|AGREE
```markdown\n```sql\nDROP\n```\nVERDICT: DISAGREE: x\n```\n\n```\nVERDICT: AGREE\n```|UNKNOWN
**Verdict:**\n\n```\nVERDICT: DISAGREE: data loss\n```|DISAGREE
VERDICT: AGREE\n\n**Verdict:**\nDISAGREE|UNKNOWN
Fine.\n\n```\nVERDICT: AGREE\n```\n\nThe outside voice agy gave no verdict. Its words:\n\n> Words.|AGREE
VERDICT: AGREE\n\nThe outside voice agy gave no verdict. Its words:\n\n> > VERDICT: DISAGREE: old|AGREE
T
}

test_the_last_verdict_line_wins() {
  printf 'VERDICT: AGREE\nOn reflection, one blocker remains.\n**VERDICT: PARTIAL**\n' > "$TMP/v.txt"
  assert_eq PARTIAL "$("$VERDICT" "$TMP/v.txt")"
}

test_a_reply_that_is_fenced_whole() {
  assert_eq PARTIAL "$(_v "$(printf '```markdown\nA gap.\n\nVERDICT: PARTIAL: x\n```')")"
  assert_eq AGREE "$(_v "$(printf '```\nFine.\n\n**VERDICT: AGREE**\n```')")"
  # A fence of the same length inside it swaps inside and outside: no vote above is an example for sure.
  assert_eq UNKNOWN "$(_v "$(printf '```\n```\nVERDICT: AGREE\n```\n\nVERDICT: DISAGREE: x\n\n```\nVERDICT: PARTIAL\n```\n```')")"
  assert_eq UNKNOWN "$(_v "$(printf 'My review:\n\n```text\nVERDICT: DISAGREE: x\n\nNot yet:\n```\nVERDICT: AGREE\n```\n```')")"
  # On the last line, where the prompts ask for it, a vote is sure: examples and older votes above it change nothing.
  assert_eq AGREE "$(_v "$(printf '```\nVERDICT: DISAGREE: round 1\n```\n\nVERDICT: AGREE')")"
  assert_eq AGREE "$(_v "$(printf 'Closed:\n\n> VERDICT: DISAGREE: step 2\n\n```markdown\n## Step 4\n```\n\nVERDICT: AGREE\n\n')")"
}

test_the_line_of_the_vote() {
  printf 'a\x0bb\r\nVERDICT: PARTIAL: x\r\n\n```\nVERDICT: AGREE\n```\n' > "$TMP/v.txt"; assert_eq 2 "$("$VERDICT" --line "$TMP/v.txt")"
  printf 'no vote\n' > "$TMP/v.txt"; assert_eq 0 "$("$VERDICT" --line "$TMP/v.txt")"; assert_eq 0 "$("$VERDICT" --line "$TMP/does-not-exist")"
  # The open note has the reason of that line, and the example stays in the critique.
  local r="$TMP/line"; mkdir -p "$r"; echo codex > "$r/lead"; printf '# Plan\n' > "$r/body"; printf 'Words.\n\nVERDICT: DISAGREE: add a rollback\n\n```\nVERDICT: PARTIAL: an example\n```\n' > "$r/round-3-critique.md"
  "$KOJI/bin/koji-loop" notes "$r" 3 "$r/body"; assert_file_contains "- reviewer: add a rollback" "$r/body"; assert_file_contains "> PARTIAL: an example" "$r/body"; assert_file_not_contains "> DISAGREE" "$r/body"
}

test_a_missing_file_is_unknown() {
  assert_eq UNKNOWN "$("$VERDICT" "$TMP/does-not-exist")"
}

_consensus() {   # _consensus <lead-text> <outside-text>  →  RC, $TMP/c.out
  printf '%s\n' "$1" > "$TMP/c1.txt"; printf '%s\n' "$2" > "$TMP/c2.txt"
  RC=0; "$CONSENSUS" "$TMP/c1.txt" "$TMP/c2.txt" > "$TMP/c.out" 2>&1 || RC=$?
}

test_consensus_locks_only_on_two_exact_agrees() {
  _consensus 'VERDICT: AGREE' '**VERDICT: AGREE**'
  assert_exit 0 "$RC" "two AGREE votes lock"
  assert_file_contains "consensus: both AGREE" "$TMP/c.out"
}

test_codex_probes_never_lock() {
  # Both were reproduced against the old in-file grep: each printed
  # "consensus: both AGREE" and auto-locked the plan.
  _consensus 'VERDICT: AGREEMENT IS NOT POSSIBLE' 'VERDICT: AGREE'
  assert_exit 1 "$RC" "a word that starts with AGREE does not lock"
  _consensus 'VERDICT: AGREE' "$(printf 'VERDICT: AGREE\nVERDICT: PARTIAL')"
  assert_exit 1 "$RC" "a later PARTIAL overrides an earlier AGREE"
  assert_file_contains "outside=PARTIAL" "$TMP/c.out"
}

test_a_missing_vote_never_locks() {
  _consensus 'No verdict line here.' 'VERDICT: AGREE'
  assert_exit 1 "$RC" "no vote"
  assert_file_contains "lead=NONE" "$TMP/c.out"
  RC=0; "$CONSENSUS" "$TMP/c1.txt" "$TMP/nope.txt" > "$TMP/c.out" 2>&1 || RC=$?
  assert_exit 1 "$RC" "a missing file never locks"
}

test_inline_code_forms_are_read() {
  # The prompt templates show the line in backticks; models copy that form.
  assert_eq AGREE "$(_v '`VERDICT: AGREE`')" "the whole line in backticks"
  assert_eq PARTIAL "$(_v 'VERDICT: `PARTIAL`')" "the token in backticks"
  assert_eq DISAGREE "$(_v '`VERDICT:` **DISAGREE**: missing X')" "mixed"
}

test_prose_about_a_vote_is_not_a_vote() {
  assert_eq UNKNOWN "$(_v 'VERDICT: AGREE is not possible until X lands')"
  assert_eq UNKNOWN "$(_v '**VERDICT: AGREE** would be my vote after that change')"
  assert_eq PARTIAL "$(_v 'VERDICT: PARTIAL: needs X')" "a reason after a colon"
  assert_eq DISAGREE "$(_v 'VERDICT: DISAGREE — skips X')" "a reason after a dash"
  assert_eq AGREE "$(_v 'VERDICT: AGREE (minor nits)')" "a reason in brackets"
  _consensus 'VERDICT: AGREE' '**VERDICT: AGREE** would be my vote after that change'
  assert_exit 1 "$RC" "prose about a vote never auto-locks"
}

test_the_split_line_names_both_sides() {
  printf 'VERDICT: AGREE\n' > "$TMP/c1.txt"; printf 'VERDICT: DISAGREE\n' > "$TMP/c2.txt"
  RC=0; OUT=$("$CONSENSUS" --names codex agy "$TMP/c1.txt" "$TMP/c2.txt") || RC=$?
  assert_exit 1 "$RC"
  assert_eq "split: codex=AGREE agy=DISAGREE" "$OUT" "the lead's CLI and the provider that answered"
}

test_one_file_twice_is_never_a_consensus() {
  printf 'VERDICT: AGREE\n' > "$TMP/c1.txt"
  RC=0; "$CONSENSUS" "$TMP/c1.txt" "$TMP/c1.txt" > "$TMP/c.out" 2>&1 || RC=$?
  assert_exit 2 "$RC" "the same path"
  assert_file_not_contains "consensus: both AGREE" "$TMP/c.out"
  ln -s c1.txt "$TMP/c1-link.txt"
  RC=0; "$CONSENSUS" "$TMP/c1.txt" "$TMP/c1-link.txt" > "$TMP/c.out" 2>&1 || RC=$?
  assert_exit 2 "$RC" "the same file by another path"
  RC=0; "$CONSENSUS" --names codex > "$TMP/c.out" 2>&1 || RC=$?
  assert_exit 2 "$RC" "bad usage"
}
