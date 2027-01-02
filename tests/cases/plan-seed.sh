#!/usr/bin/env bash
# tests/cases/plan-seed.sh — koji-plan-seed: /duet-plan started from a saved
# plan, and the agreed plan written back in place.

SEED="$KOJI/bin/koji-plan-seed"

_repo() {   # a fresh git repo at $TMP/repo with a committed plan, and an empty run dir
  rm -rf "$TMP/repo" "$TMP/run"; mkdir -p "$TMP/repo/plans" "$TMP/run"
  printf -- '---\nstatus: locked\nowner: team\nduet-setup: codex|max|max|inherit\nduet-rounds: 4\n---\n\n# Cache rewrite\n\nStep one.\n\n---\n\nStep two after a rule.\n' > "$TMP/repo/plans/cache.md"
  ( cd "$TMP/repo" && git init -q && git add . \
      && git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm init )
}
_phys() { printf '%s/%s' "$(cd "$TMP/repo/plans" && pwd -P)" "$1"; }   # the physical path the helper records
_fm() {   # the front matter Step 3 builds
  printf 'status: pending\norigin-session: 2026-12-01\ntarget: implementation\nduet-setup: both|high|high|inherit\nduet-rounds: 2\nduet-outside: r1=agy xhigh, r2=agy xhigh\n' > "$TMP/run/fm"
}

# --- init ---------------------------------------------------------------------------
test_init_splits_front_matter_and_seeds_round_one() {
  _repo
  local hint rc=0
  hint=$("$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run") || rc=$?
  assert_exit 0 "$rc"
  assert_eq "Cache rewrite" "$hint" "the topic hint is the first heading"
  assert_file_contains "owner: team" "$TMP/run/seed-frontmatter"
  assert_file_not_contains "Step one" "$TMP/run/seed-frontmatter" "the body is not front matter"
  assert_file_contains "Step two after a rule." "$TMP/run/seed-body.md" "a --- in the body stays in the body"
  assert_eq "VERDICT: AGREE" "$(tail -n1 "$TMP/run/round-1-draft.md")" "the saved plan is round 1's position"
  assert_eq "$(_phys cache.md)" "$(cat "$TMP/run/seed.path")"
  if [ -e "$TMP/run/keep" ]; then _fail "a tracked, clean plan got a keep marker"; else _ok; fi
}

test_init_keeps_an_original_git_does_not_hold() {
  _repo
  printf 'edited\n' >> "$TMP/repo/plans/cache.md"
  "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null
  if [ -e "$TMP/run/keep" ]; then _ok; else _fail "a dirty plan got no keep marker"; fi
  rm -rf "$TMP/run"; mkdir -p "$TMP/run"
  printf '# Loose\n\nbody\n' > "$TMP/repo/plans/loose.md"
  "$SEED" init "$TMP/repo/plans/loose.md" "$TMP/run" >/dev/null
  if [ -e "$TMP/run/keep" ]; then _ok; else _fail "an untracked plan got no keep marker"; fi
  rm -rf "$TMP/run" "$TMP/nogit"; mkdir -p "$TMP/run" "$TMP/nogit"
  printf 'no heading here\n' > "$TMP/nogit/notes.md"
  local hint; hint=$("$SEED" init "$TMP/nogit/notes.md" "$TMP/run")
  if [ -e "$TMP/run/keep" ]; then _ok; else _fail "a plan outside git got no keep marker"; fi
  assert_eq "notes" "$hint" "no heading: the file name"
}

test_init_refuses_a_missing_file_or_an_empty_body() {
  _repo
  local rc=0
  "$SEED" init "$TMP/repo/plans/nope.md" "$TMP/run" 2>"$TMP/e" || rc=$?
  assert_exit 2 "$rc" "a missing plan"
  assert_file_contains "not a readable plan file" "$TMP/e"
  printf -- '---\nstatus: pending\n---\n\n   \n' > "$TMP/repo/plans/empty.md"
  rc=0; "$SEED" init "$TMP/repo/plans/empty.md" "$TMP/run" 2>"$TMP/e" || rc=$?
  assert_exit 2 "$rc" "a front-matter-only plan"
  assert_file_contains "no body to review" "$TMP/e"
}

# --- writeback ------------------------------------------------------------------------
test_writeback_keeps_the_seed_s_keys_and_replaces_duet_keys() {
  _repo; _fm
  "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null
  printf '\n# Cache rewrite\n\nRevised step.\n' > "$TMP/run/body"
  local out rc=0
  out=$("$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm") || rc=$?
  assert_exit 0 "$rc"
  assert_eq "$(_phys cache.md)" "$out" "written in place"
  local p="$TMP/repo/plans/cache.md"
  assert_file_contains "status: locked" "$p" "the seed's status stays"
  assert_file_contains "owner: team" "$p" "the seed's other keys stay"
  assert_file_contains "duet-setup: both|high|high|inherit" "$p" "duet keys are the run's"
  assert_file_not_contains "duet-rounds: 4" "$p" "the old duet keys are gone"
  assert_file_not_contains "status: pending" "$p" "the run's non-duet keys are not added"
  assert_file_contains "Revised step." "$p"
  if ls -a "$TMP/repo/plans" | grep -q '\.tmp$'; then _fail "a temp file was left"; else _ok; fi
}

test_a_built_plan_that_was_planned_again_is_work_again() {
  local p="$TMP/repo/plans/cache.md" key body want
  while read -r key body want; do
    _repo; [ "$key" = none ] || { { echo ---; echo "${key//=/: }"; tail -n +2 "$p"; } > "$TMP/n"; cp "$TMP/n" "$p"; }; _fm
    "$SEED" init "$p" "$TMP/run" > /dev/null; cp "$TMP/run/seed-body.md" "$TMP/run/body"; [ $body = same ] || echo "Step three." >> "$TMP/run/body"
    "$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" > /dev/null; assert_exit 0 $? "$key $body"
    assert_eq "$want" "$(grep -c '^duet-planned-after-build: yes$' "$p")" "$key $body"
  done <<'T'
implemented=2026-12-31 new 1
walk-A=PASS-WITH-NOTES same 0
walk-A="REJECT new 0
walk-A=PASS-WITH-NOTES-PRELIMINARY new 0
implemented= new 0
implemented="" new 0
implemented=null new 0
implemented-by=me new 0
implemented=2026-12-31 same 0
none new 0
T
}

_built() {   # _built <body change, sed> <front matter line>... — a built plan whose body a run changed
  local change="$1"; shift; _repo; _fm
  { echo ---; printf '%s\n' "$@"; printf -- '---\n\n# Cache\n\n## Store\n\nFiles.\n\n## Clean up\n\n```\n# a comment\n```\n\nDaily.\n'; } > "$TMP/repo/plans/cache.md"
  "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" > /dev/null; sed "$change" "$TMP/run/seed-body.md" > "$TMP/run/body"; cp "$TMP/repo/plans/cache.md" "$TMP/before"
}
_write() { RC=0; OUT=$("$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" "$@" 2>&1) || RC=$?; }

test_a_built_plan_that_is_revised_says_what_to_build_again() {
  local p="$TMP/repo/plans/cache.md" today; today=$(date +%Y-%m-%d)
  _built 's/Files/One table/' "status: completed # all done" "walks: [A, B]" "walk-A: \"PASS after 1 \\\"fix\\\" 2026-12-20\"" "walk-B: PASS 2026-12-21" "pending-checks: [phone, tablet]" "check-phone: 'PASS 2026-12-22, Ana''s'" "check-tablet: \"PASS 2026-12-22\""
  _write; assert_exit 4 "$RC"; cmp -s "$TMP/before" "$p"; assert_exit 0 $? "nothing is written yet"
  assert_contains "- changed: Store" "$OUT"; assert_not_contains "Clean up" "$OUT"; assert_contains "Passed before: walk-A, walk-B, check-phone, check-tablet" "$OUT"
  _write --again walk-C; assert_exit 4 "$RC"; assert_contains "walk-C did not pass before" "$OUT"; cmp -s "$TMP/before" "$p"; assert_exit 0 $?
  _write --again walk-A,check-phone; assert_exit 0 "$RC" "$OUT"
  assert_file_contains "walk-A: \"REVISED $today, was: PASS after 1 \\\"fix\\\" 2026-12-20\"" "$p"; assert_file_contains "walk-B: PASS 2026-12-21" "$p"
  assert_file_contains "check-phone: \"REVISED $today, was: PASS 2026-12-22, Ana's\"" "$p"; assert_file_contains 'check-tablet: "PASS 2026-12-22"' "$p"
  assert_file_contains "status: pending" "$p"; assert_file_not_contains "completed" "$p"; assert_file_contains "duet-planned-after-build: yes" "$p"
  assert_file_contains "## Erratum — $today, revised after it was built" "$p"; assert_file_contains "To build or to check again: walk-A, check-phone." "$p"
  # Revised once more before it was built again: the mark stays, and only what still has its PASS is asked for.
  rm -rf "$TMP/run"; mkdir "$TMP/run"; _fm; "$SEED" init "$p" "$TMP/run" > /dev/null; sed 's/Daily/Weekly/' "$TMP/run/seed-body.md" > "$TMP/run/body"
  _write; assert_exit 4 "$RC"; assert_contains "Passed before: walk-B, check-tablet" "$OUT"; assert_not_contains "Erratum" "$OUT" "koji's own section is no change of the plan"
  _write --again none; assert_exit 0 "$RC" "$OUT"; assert_file_contains "walk-B: PASS 2026-12-21" "$p"; assert_eq 1 "$(grep -c '^duet-planned-after-build: yes$' "$p")"; assert_eq 2 "$(grep -c '^## Erratum' "$p")"
}

test_what_koji_adds_below_a_plan_is_no_change_of_it() {
  local p="$TMP/repo/plans/cache.md" e='\n## Erratum — 2026-12-30, revised after it was built\n\n- changed: Store\n\nTo build or to check again: nothing that passed before.\n'
  _built 's/x/x/' "status: completed" "walks: [A]" "walk-A: PASS"; cp "$TMP/run/body" "$TMP/run/body.plan"; printf '\n## Open notes\n\n- outside voice agy: x\n' >> "$TMP/run/body"; _write; assert_exit 0 "$RC" "$OUT"
  assert_file_contains "status: completed" "$p"; assert_file_not_contains Erratum "$p"; assert_file_contains "outside voice agy" "$p" "the notes are saved"
  rm "$TMP/run/body.plan"; _built 's/x/x/' "status: completed" "walks: [A]" "walk-A: PASS"; printf "$e" >> "$TMP/run/seed-body.md"; _write; assert_exit 0 "$RC" "the drafter left the erratum out"
  # A step that the drafter wrote below it is a step, with or without a heading.
  for add in '\n9. Delete the old table.\n' '\n## Step 9\n\nDelete it.\n'; do
    _built 's/x/x/' "status: completed" "walks: [A]" "walk-A: PASS"; printf "$e" | tee -a "$TMP/run/seed-body.md" >> "$TMP/run/body"; printf "$add" >> "$TMP/run/body"; _write; assert_exit 4 "$RC" "$add"
    _write --again none; assert_exit 0 "$RC" "$OUT"; assert_eq 2 "$(grep -c '^## Erratum' "$p")"; assert_eq 1 "$(sed -n '/^## Erratum/q;p' "$p" | grep -cE '^(9\. Delete the old table|Delete it)\.$')" "it stands above the errata, where a later rewrite sees it"
  done
}

test_a_step_inside_an_erratum_is_a_step() {
  local p="$TMP/repo/plans/cache.md" e='\n## Erratum — 2026-12-30, revised after it was built\n\n- changed: Store\n'
  _built 's/x/x/' "status: completed" "walks: [A]" "walk-A: PASS"; printf "$e\nTo build or to check again: walk-A.\n" >> "$TMP/run/seed-body.md"; printf "$e\n9. Delete the old table.\n\nTo build or to check again: walk-A.\n" >> "$TMP/run/body"
  _write; assert_exit 4 "$RC" "$OUT"; _write --again walk-A; assert_exit 0 "$RC"; assert_file_contains "status: pending" "$p"; assert_file_contains "9. Delete the old table." "$p"
}

test_an_example_of_an_erratum_is_the_plan_s_own_text() {
  local p="$TMP/repo/plans/cache.md" e='## Erratum — 2026-12-30, revised after it was built\n\n- changed: Store\n\nTo build or to check again: nothing.'
  _built "s/^# a comment/$e/" "status: completed" "walks: [A]" "walk-A: PASS"; _write; assert_exit 4 "$RC" "the example changed"
  _write --again none; assert_exit 0 "$RC" "$OUT"; assert_eq 2 "$(grep -c '^```' "$p")"; assert_eq "## Erratum — 2026-12-30, revised after it was built" "$(grep -A1 -m1 '^```' "$p" | tail -n1)" "it stays in its fence"; assert_eq 2 "$(grep -c '^## Erratum' "$p")"
}

test_only_the_plan_s_own_keys_are_rewritten() {
  local p="$TMP/repo/plans/cache.md"
  _built 's/Files/Rows/' "status: in-progress" "previous-run:" "  final-review: REJECT 1" "final-review: REJECT 2"; _write; assert_exit 0 "$RC"
  assert_file_contains "  final-review: REJECT 1" "$p"; assert_eq 1 "$(grep -c '^final-review: "REVISED .*REJECT 2"$' "$p")"
  # One part was walked before the whole plan was built: the build can be named too.
  _built 's/Files/Rows/' "status: completed" "walk-A: PASS" "implemented: 2026-12-20" "final-review: PASS"; _write; assert_contains "Passed before: walk-A, plan" "$OUT"
  _write --again plan; assert_exit 0 "$RC" "$OUT"; assert_file_contains "status: pending" "$p"; assert_file_contains "walk-A: PASS" "$p"
  # A key without walks is no list of walks.
  _built 's/Files/Rows/' "status: pending" "walks:" "implemented: 2026-12-20" "pending-checks: [phone, tablet]" "check-phone: PASS"; _write; assert_contains "Passed before: check-phone, plan" "$OUT"
  _write --again plan; assert_exit 0 "$RC" "$OUT"; assert_file_contains "duet-planned-after-build: yes" "$p"; assert_file_contains "check-phone: PASS" "$p"
}

test_a_second_revision_before_the_build_still_asks_for_a_check() {
  local p="$TMP/repo/plans/cache.md"
  _built 's/Files/Rows/' "status: pending" "duet-planned-after-build: yes" "walks: [A]" "walk-A: \"REVISED 2026-12-30, was: PASS\"" "pending-checks: [phone]" "check-phone: PASS"; _write; assert_exit 4 "$RC"; assert_contains "Passed before: check-phone" "$OUT"
  _write --again check-phone; assert_exit 0 "$RC"; assert_file_contains 'check-phone: "REVISED ' "$p"; assert_file_contains "duet-planned-after-build: yes" "$p" "the walk is still to be built"
  _built 's/Files/Rows/' "status: pending" "duet-planned-after-build: yes" "walks: [A]" "walk-A: \"REVISED 2026-12-30, was: PASS\""; _write; assert_exit 0 "$RC" "nothing that passed: no question"; assert_file_contains "- changed: Store" "$p"; assert_file_contains "duet-planned-after-build: yes" "$p"
}

test_sections_in_another_order_are_a_change() {
  local p="$TMP/repo/plans/cache.md"; _built 's/x/x/' "status: completed" "walks: [A]" "walk-A: PASS"
  printf '\n# Cache\n\n## Clean up\n\n```\n# a comment\n```\n\nDaily.\n\n## Store\n\nFiles.\n' > "$TMP/run/body"; _write; assert_exit 4 "$RC"; assert_contains "- moved: the sections have another order" "$OUT"
  _write --again walk-A; assert_exit 0 "$RC"; assert_file_contains "status: pending" "$p"
}

test_a_rejected_run_of_the_earlier_text_has_no_say_about_the_new_one() {
  local p="$TMP/repo/plans/cache.md"
  _built 's/Files/Rows/' "status: in-progress" "walks: [A, B]" "walk-A: \"REJECT 2026-12-20\"" "walk-B: PASS 2026-12-21"; _write --again none; assert_exit 0 "$RC"; assert_file_contains 'walk-A: "REVISED ' "$p"; assert_file_contains "was: REJECT 2026-12-20" "$p"; assert_file_contains "walk-B: PASS 2026-12-21" "$p"
  _built 's/Files/Rows/' "status: in-progress" "final-review: REJECT"; _write; assert_exit 0 "$RC"; assert_file_contains 'final-review: "REVISED ' "$p"; assert_file_not_contains Erratum "$p" "it was never built"; assert_file_not_contains planned-after "$p"; assert_file_contains "status: in-progress" "$p"
  _built 's/x/x/' "status: in-progress" "final-review: REJECT"; _write; assert_file_contains "final-review: REJECT" "$p" "the same text"
}

test_a_revision_that_touches_nothing_built_reopens_nothing() {
  local p="$TMP/repo/plans/cache.md"
  _built 's/Daily/Each day/' "status: completed" "walks: [A]" "walk-A: PASS 2026-12-20"; _write --again none
  assert_exit 0 "$RC" "$OUT"; assert_file_contains "status: completed" "$p"; assert_file_not_contains planned-after "$p"; assert_file_contains "walk-A: PASS 2026-12-20" "$p"; assert_file_contains "To build or to check again: nothing that passed before." "$p"
  # The same text, with other blanks at the end of its lines: nothing at all.
  _built 's/$/  /' "status: completed" "walks: [A]" "walk-A: PASS 2026-12-20"; _write; assert_exit 0 "$RC" "$OUT"; assert_file_contains "status: completed" "$p"; assert_file_not_contains Erratum "$p"
  _built 's/x/x/' "status: pending" "implemented: 2026-12-20" "duet-planned-after-build: yes"; _write; assert_exit 0 "$RC"; assert_file_contains "duet-planned-after-build: yes" "$p" "an older revision is still to be built"; assert_file_not_contains Erratum "$p"
}

test_a_plan_without_walks_is_built_again_as_a_whole() {
  local p="$TMP/repo/plans/cache.md"
  _built '/^## Clean up/,$d' "status: completed" "implemented: 2026-12-20" "final-review: PASS" "plan:" "  platform: iOS"; _write; assert_exit 0 "$RC" "one thing can be built again: no question"
  assert_eq "plan:   platform: iOS " "$(grep -A1 '^plan:' "$p" | tr '\n' ' ')" "a key of the owner"
  assert_file_contains "status: pending" "$p"; assert_file_contains "- gone: Clean up" "$p"; assert_file_contains "To build or to check again: the changed sections." "$p"; assert_file_contains "duet-planned-after-build: yes" "$p"
  _built 's/Files/Rows/' "status: completed" "implemented: 2026-12-20" "final-review: PASS" "pending-checks: [phone]" "check-phone: PASS"; _write; assert_exit 4 "$RC"; assert_contains "check-phone, plan (plan: the build itself)" "$OUT"
  _write --again check-phone; assert_exit 0 "$RC"; assert_file_contains "status: pending" "$p"; assert_file_not_contains planned-after "$p" "only a check is open: the plan waits for it"
}

test_writeback_without_seed_front_matter_writes_the_run_s() {
  _repo; _fm
  printf '# Bare plan\n\nbody\n' > "$TMP/repo/plans/bare.md"
  "$SEED" init "$TMP/repo/plans/bare.md" "$TMP/run" >/dev/null
  printf '\n# Bare plan\n\nnew body\n' > "$TMP/run/body"
  "$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" >/dev/null
  assert_eq "---" "$(head -n1 "$TMP/repo/plans/bare.md")"
  assert_file_contains "status: pending" "$TMP/repo/plans/bare.md" "the whole front matter"
  assert_file_contains "new body" "$TMP/repo/plans/bare.md"
}

test_a_plan_edited_during_the_run_is_never_overwritten() {
  _repo; _fm
  "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null
  printf 'my edit\n' >> "$TMP/repo/plans/cache.md"
  local before; before=$(cat "$TMP/repo/plans/cache.md")
  printf '\n# Cache rewrite\n\nRevised.\n' > "$TMP/run/body"
  : > "$TMP/repo/plans/cache.duet.md"   # a sidecar from an earlier run
  local out rc=0
  out=$("$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm") || rc=$?
  assert_exit 3 "$rc"
  assert_eq "$before" "$(cat "$TMP/repo/plans/cache.md")" "the edited plan is untouched"
  assert_eq "$(_phys cache.duet-2.md)" "$out" "the existing sidecar is not overwritten"
  assert_file_contains "Revised." "$out"
  assert_eq "" "$(cat "$TMP/repo/plans/cache.duet.md")" "the earlier sidecar is unchanged"
}

test_writeback_refuses_an_empty_body() {
  _repo; _fm
  "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null
  printf '\n  \n' > "$TMP/run/body"
  local before rc=0; before=$(cat "$TMP/repo/plans/cache.md")
  "$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc"
  assert_eq "$before" "$(cat "$TMP/repo/plans/cache.md")" "a saved plan is never blanked"
}

test_a_failed_write_leaves_the_plan_and_no_temp_file() {
  _repo; _fm
  "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null
  printf '\n# Cache rewrite\n\nRevised.\n' > "$TMP/run/body"
  local before rc=0; before=$(cat "$TMP/repo/plans/cache.md")
  chmod a-w "$TMP/repo/plans"
  "$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" >/dev/null 2>"$TMP/e" || rc=$?
  chmod u+w "$TMP/repo/plans"
  assert_exit 125 "$rc"
  assert_eq "$before" "$(cat "$TMP/repo/plans/cache.md")" "the plan is untouched"
  if ls -a "$TMP/repo/plans" | grep -q '\.tmp$'; then _fail "a temp file was left"; else _ok; fi
}

test_an_unchanged_crlf_seed_comes_back_byte_for_byte() {
  # Locked in round 1, the body is seed-body.md itself: CRLF, its own VERDICT
  # line and trailing blank lines all survive; kept front-matter lines too.
  _repo; _fm
  printf -- '---\r\nowner: team\r\nduet-rounds: 3\r\n---\r\n\r\n# Old plan\r\n\r\nVERDICT: AGREE\r\n\r\n' > "$TMP/repo/plans/crlf.md"
  "$SEED" init "$TMP/repo/plans/crlf.md" "$TMP/run" >/dev/null
  "$SEED" writeback "$TMP/run" "$TMP/run/seed-body.md" "$TMP/run/fm" >/dev/null
  python3 -I - "$TMP/repo/plans/crlf.md" "$TMP/run/seed-body.md" <<'PY' > "$TMP/check"
import sys
out = open(sys.argv[1], "rb").read(); body = open(sys.argv[2], "rb").read()
print("body-ok" if out.endswith(body) else "body-changed")
print("crlf-ok" if out.startswith(b"---\r\nowner: team\r\n") else "crlf-changed")
print("duet-crlf-ok" if b"duet-setup: both|high|high|inherit\r\n" in out else "duet-crlf-changed")
PY
  # Exact lines: a substring match on "crlf-ok" would also hit "duet-crlf-ok".
  assert_eq "$(printf 'body-ok\ncrlf-ok\nduet-crlf-ok')" "$(cat "$TMP/check")" "body bytes, kept CRLF lines, new duet lines in CRLF"
}

test_writeback_keeps_the_plan_s_file_mode() {
  _repo; _fm
  chmod 644 "$TMP/repo/plans/cache.md"
  "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null
  printf '\n# Cache rewrite\n\nRevised.\n' > "$TMP/run/body"
  "$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" >/dev/null
  assert_eq "644" "$(python3 -I -c 'import os, stat, sys; print(oct(stat.S_IMODE(os.stat(sys.argv[1]).st_mode))[2:])' "$TMP/repo/plans/cache.md")" "a temp file's 600 mode does not leak"
}

test_every_key_shape_after_a_duet_key_is_kept() {
  # A duet-* entry ends at the next top-level line, whatever its key looks like:
  # a quoted or dotted key is a user field, never a continuation to drop.
  _repo; _fm
  printf -- '---\nduet-rounds: 4\n"owner": team\nreview.owner: ana\nduet-outside:\n# reviewers\n  - r1=agy\n  - r2=agy\n# a comment\nstatus: locked\n---\n\n# Plan\n\nbody\n' > "$TMP/repo/plans/keys.md"
  "$SEED" init "$TMP/repo/plans/keys.md" "$TMP/run" >/dev/null
  printf '\n# Plan\n\nnew body\n' > "$TMP/run/body"
  "$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" >/dev/null
  local p="$TMP/repo/plans/keys.md"
  assert_file_contains '"owner": team' "$p" "a quoted key after a duet key"
  assert_file_contains "review.owner: ana" "$p" "a dotted key after a duet key"
  assert_file_contains "# a comment" "$p" "a comment"
  assert_file_contains "status: locked" "$p"
  assert_file_not_contains "  - r1=agy" "$p" "a duet value's continuation lines go with it, past a comment"
  assert_file_not_contains "duet-rounds: 4" "$p"
  assert_file_contains "duet-outside: r1=agy xhigh, r2=agy xhigh" "$p" "the run's duet lines"
}

test_a_symlinked_seed_revises_the_file_it_points_at() {
  _repo; _fm
  ln -s cache.md "$TMP/repo/plans/link.md"
  "$SEED" init "$TMP/repo/plans/link.md" "$TMP/run" >/dev/null
  assert_eq "$(_phys cache.md)" "$(cat "$TMP/run/seed.path")" "the real file is recorded"
  printf '\n# Cache rewrite\n\nRevised through the link.\n' > "$TMP/run/body"
  "$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" >/dev/null
  if [ -L "$TMP/repo/plans/link.md" ]; then _ok; else _fail "the symlink was replaced"; fi
  assert_file_contains "Revised through the link." "$TMP/repo/plans/cache.md" "the target is revised"
}
