#!/usr/bin/env bash
# tests/cases/fixed-later.sh — koji-final after: a run ended as REJECT, a later session fixed what
# it left open, and the plan says so.

_git() { git -C "$P" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
_rejected() {   # _rejected <front matter line>... — a project with the kept folder of a rejected run: P, K, and the commits BASE and FIX
  P="$TMP/proj"; rm -rf "$P"; mkdir -p "$P/.koji/plans" "$P/.koji/runs"; K="$P/.koji/runs/2026-12-30-duet-impl-cache"
  printf 'docs_dir: .koji\n' > "$P/.koji.yaml"; printf '*\n' > "$P/.koji/runs/.gitignore"
  { echo ---; printf '%s\n' "$@"; printf -- '---\n\n# Cache\n'; } > "$P/.koji/plans/cache.md"
  git init -q -b main "$P"; _git add -A; _git commit -qm init; BASE=$(git -C "$P" rev-parse HEAD)
  echo fix > "$P/a.txt"; _git add -A; _git commit -qm "fix the race"; FIX=$(git -C "$P" rev-parse HEAD); _kept "$K" run-1 2026-12-30T10:00:00Z
  printf '# Final review: REJECT\n\n- round 1 `a.txt:1:race` [high] open: two writers\n  on one row\n\n- round 1 `a.txt:9:name` [medium] open: unclear\n- round 1 `b.txt:2:x` [high] accepted risk: fine\n- round 1 `c.txt:3:loss` [high] applied, not reviewed: drops a row (why)\n' > "$K/final-fixes.md"
}
_kept() {   # _kept <folder> <run id> <start> [walk]
  mkdir -p "$1"; echo "REJECT (1 applied fix(es) not reviewed)" > "$1/final-result"; [ -z "${4:-}" ] || printf '%s\nthe parts\n' "$4" > "$1/walk"
  printf '{"run_id": "%s", "plan": "%s/.koji/plans/cache.md", "worktree": "%s", "base_sha": "%s", "started_at": "%s"}' "$2" "$P" "$P" "$BASE" "$3" > "$1/run-record.json"
}
_after() { RC=0; OUT=$( cd "$P" && "$KOJI/bin/koji-final" after "$@" 2>&1 ) || RC=$?; }
_key() { sed -n "s/^$1: //p" "$P/.koji/plans/cache.md"; }
_same() { git -C "$P" diff --quiet && [ ! -e "$K/later-fixes.md" ] && [ ! -e "$K/later-fixes.md.tmp" ]; assert_exit 0 $? "$1: nothing is written"; }

test_the_fixes_of_a_rejected_run_reach_the_plan() {
  local short; _rejected "status: in-progress" "executed: 2026-12-30" "final-review: REJECT (1 applied fix(es) not reviewed)"; short=$(git -C "$P" rev-parse --short "$FIX")
  _after .koji/runs/2026-12-30-duet-impl-cache; assert_exit 0 "$RC" "$OUT"
  assert_contains "1. [high] a.txt:1:race: two writers on one row" "$OUT"; assert_contains "2. [medium]" "$OUT"; assert_contains "3. [high] c.txt:3:loss" "$OUT"; assert_not_contains "b.txt" "$OUT"; assert_contains "1=<commit>" "$OUT"; _same list
  _after "$K" --read-by "codex high" 1=HEAD "3=$FIX"; assert_exit 0 "$RC" "$OUT"
  assert_eq "\"REJECT, fixed later in $short (read by codex high)\"" "$(_key final-review)"; assert_eq completed "$(_key status)"; assert_eq "$(date +%Y-%m-%d)" "$(_key implemented)"
  assert_file_contains "- \`a.txt:1:race\` [high] fixed in $short (fix the race): two writers on one row" "$K/later-fixes.md"; assert_file_contains "[medium] still open: unclear" "$K/later-fixes.md"; assert_file_contains "read by codex high" "$K/later-fixes.md"
  assert_eq "" "$(cd "$P" && source "$KOJI/bin/koji-source" koji-detect && "$KOJI/bin/koji-plans-research" --filter open-plan)" "no work is left in it"
  _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 1 "$RC"; assert_contains "has it already" "$OUT"
}

test_the_numbers_belong_to_the_list_that_was_shown() {
  local l; _rejected "status: in-progress" "final-review: REJECT"; _after "$K"; l=$(printf '%s\n' "$OUT" | sed -n 's/.*--read-by <who> \(--list [0-9a-f]*\) 1=<commit>.*/\1/p'); assert_contains "--list " "$l"
  # The run is finished again, and another finding has the number 1.
  cp "$K/final-fixes.md" "$TMP/fixes"; sed 's/`a.txt:1:race`/`d.txt:4:leak`/' "$TMP/fixes" > "$K/final-fixes.md"
  # shellcheck disable=SC2086
  { _after "$K" --read-by me $l 1=HEAD 3=HEAD; assert_exit 1 "$RC"; assert_contains "its list has changed" "$OUT"; _same "another list"
    cp "$TMP/fixes" "$K/final-fixes.md"; _after "$K" --read-by me $l; assert_exit 79 "$RC" "no commits"; _after "$K" --read-by me --list; assert_exit 79 "$RC" "no list"
    _after "$K" --read-by me $l 1=HEAD 3=HEAD; assert_exit 0 "$RC" "$OUT"; assert_eq completed "$(_key status)"; }
}

test_what_is_refused() {
  local a; _rejected "status: in-progress" "final-review: REJECT"; git -C "$P" checkout -q -b side "$BASE"; echo x > "$P/s.txt"; _git add -A; _git commit -qm side; git -C "$P" checkout -q main
  while IFS='|' read -r a want; do
    # shellcheck disable=SC2086
    _after "$K" --read-by me $a; assert_exit 1 "$RC" "$a"; assert_contains "$want" "$OUT" "$a"; _same "$a"
  done <<T
1=HEAD|a HIGH of the list has no commit: 3. c.txt:3:loss
1=HEAD 3=$BASE|is older than the run
1=HEAD 3=side|is not in the history of HEAD
1=HEAD 3=nothing|there is no commit 'nothing'
1=HEAD 3=--all|there is no commit
1=HEAD 4=HEAD|is not <number of the list>=<commit>
1=HEAD 3|is not <number of the list>=<commit>
T
  _after "$K" --read-by " " 1=HEAD 3=HEAD; assert_exit 1 "$RC"; assert_contains "who has read the fixes" "$OUT"
  _after "$K" --read-by me; assert_exit 79 "$RC" "no commits"; _after "$K" 1=HEAD; assert_exit 79 "$RC" "no reader"
  for a in "PASS" "BLOCKED (gate g: x)"; do echo "$a" > "$K/final-result"; _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 1 "$RC" "$a"; assert_contains "only what a REJECT left open" "$OUT"; done
  _rejected "status: completed" "final-review: PASS"; _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 1 "$RC"; assert_contains "does not say that this run ended as REJECT (final-review: PASS)" "$OUT"; _same "a plan that passed since"
  _rejected "status: in-progress" "final-review: REJECT"; _kept "$P/.koji/runs/2026-12-31-duet-impl-cache" run-2 2026-12-31T10:00:00Z; _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 1 "$RC"; assert_contains "a later run has the say about this plan: $P/.koji/runs/2026-12-31" "$OUT"; _same "a later run"
}

test_runs_and_checkouts_are_not_mixed_up() {
  local o="$TMP/other" r="$TMP/run" k2
  # The folder of a run in another checkout, where a later run of the same plan is kept too.
  _rejected "status: in-progress" "final-review: REJECT"; rm -rf "$o"; mkdir -p "$o/runs"; cp -R "$K" "$o/runs/2026-12-30-a"; _kept "$o/runs/2026-12-31-b" run-2 2026-12-31T10:00:00Z
  _after "$o/runs/2026-12-30-a" --read-by me 1=HEAD 3=HEAD; assert_exit 1 "$RC"; assert_contains "a later run has the say" "$OUT"
  # A later run whose record has the same place by another name (/tmp is a link on a Mac).
  _rejected "status: in-progress" "final-review: REJECT"; ln -sfn "$P" "$TMP/link"; _kept "$P/.koji/runs/2026-12-31-b" run-2 2026-12-31T10:00:00Z; sed -i.bak "s,\"plan\": \"$P/,\"plan\": \"$TMP/link/," "$P/.koji/runs/2026-12-31-b/run-record.json"
  _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 1 "$RC"; assert_contains "a later run has the say" "$OUT" "the same plan"
  # The run that began first was reopened and ended last: it has the say, and the other one has not.
  _rejected "status: in-progress" "final-review: REJECT"; k2="$P/.koji/runs/2026-12-31-b"; cp -R "$K" "$k2"; _kept "$k2" run-2 2026-12-31T10:00:00Z
  sed -i.bak 's,{,{"finished_at": "2027-01-01T09:00:00Z"\, ,' "$K/run-record.json"; sed -i.bak 's,{,{"finished_at": "2026-12-31T12:00:00Z"\, ,' "$k2/run-record.json"
  _after "$k2" --read-by me 1=HEAD 3=HEAD; assert_exit 1 "$RC"; assert_contains "a later run has the say" "$OUT"; _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 0 "$RC" "$OUT"
  # The same run, reopened and kept once more in a second folder.
  _rejected "status: in-progress" "final-review: REJECT"; _kept "$k2" run-1 2026-12-30T10:00:00Z; sed -i.bak 's,{,{"finished_at": "2026-12-31T12:00:00Z"\, ,' "$k2/run-record.json"; sed -i.bak 's,{,{"finished_at": "2026-12-30T12:00:00Z"\, ,' "$K/run-record.json"
  _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 1 "$RC" "$OUT"; assert_contains "a later run has the say" "$OUT"
  # A plan whose name differs in its case is one file on a Mac. Here it is a second name of it.
  _rejected "status: in-progress" "final-review: REJECT"; ln "$P/.koji/plans/cache.md" "$P/.koji/plans/Cache.md" 2>/dev/null; _kept "$k2" run-2 2026-12-31T10:00:00Z; sed -i.bak 's,plans/cache,plans/Cache,' "$k2/run-record.json"
  _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 1 "$RC" "$OUT"; assert_contains "a later run has the say" "$OUT"
  # A later run in another worktree: its records are not here, and the plan's note of it is.
  _rejected "status: in-progress" "final-review: REJECT"; printf '\n> See .koji/runs/2026-12-30-duet-impl-cache-2/final-fixes.md.\n' >> "$P/.koji/plans/cache.md"; _git commit -qam note
  _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 1 "$RC"; assert_contains "the plan names another run (2026-12-30-duet-impl-cache-2) and not 2026-12-30-duet-impl-cache" "$OUT"; _same "another run"
  printf '\n> See .koji/runs/2026-12-30-duet-impl-cache.\n' >> "$P/.koji/plans/cache.md"; _git commit -qam "its own"; _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 0 "$RC" "$OUT"
  # The note of another walk names its run, and the record of that one is here.
  _rejected "status: in-progress" "walks: [A, B]" "walk-A: PASS 2026-12-29" "walk-B: REJECT 2026-12-30"; echo B > "$K/walk"; _kept "$P/.koji/runs/2026-12-29-duet-impl-cache" run-0 2026-12-29T10:00:00Z A
  printf '\n> Walk A: see .koji/runs/2026-12-29-duet-impl-cache.\n' >> "$P/.koji/plans/cache.md"; _git commit -qam note; _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 0 "$RC" "$OUT"
  # The run folder is left, and the kept copy that the plan names went with its worktree.
  _rejected "status: in-progress" "final-review: REJECT"; mkdir -p "$TMP/left"; cp "$K"/* "$TMP/left/"; echo "$K" > "$TMP/left/kept-dir"; mv "$K" "$TMP/gone.$$"; printf '\n> See .koji/runs/2026-12-30-duet-impl-cache.\n' >> "$P/.koji/plans/cache.md"; _git commit -qam note
  _after "$TMP/left" --read-by me 1=HEAD 3=HEAD; assert_exit 0 "$RC" "$OUT"
  # Run folders that were not kept stand beside those of other projects.
  _rejected "status: in-progress" "final-review: REJECT"; rm -rf "$o"; mkdir -p "$o"; cp -R "$K" "$o/duet-impl-a"; rm -rf "$K"; _kept "$o/duet-impl-b" run-7 2026-12-31T10:00:00Z; sed -i.bak "s,$P,/another/project,g" "$o/duet-impl-b/run-record.json"
  _after "$o/duet-impl-a" --read-by me 1=HEAD 3=HEAD; assert_exit 0 "$RC" "$OUT"
  # kept-dir is a path in the run's own checkout. Here another run has that name.
  _rejected "status: in-progress" "final-review: REJECT"; rm -rf "$r" "$o"; cp -R "$K" "$r"; echo ".koji/runs/2026-12-30-duet-impl-cache" > "$r/kept-dir"; mkdir -p "$o/.koji/runs"; cp -R "$K" "$o/.koji/runs/"; sed -i.bak "s,\"worktree\": \"$P\",\"worktree\": \"$o\",; s,$P/.koji/plans,$o/.koji/plans," "$r/run-record.json"
  printf '{"run_id": "run-9"}' > "$K/run-record.json"; _after "$r" --read-by me 1=HEAD 3=HEAD; assert_exit 0 "$RC" "$OUT"; [ -s "$o/.koji/runs/2026-12-30-duet-impl-cache/later-fixes.md" ] && [ ! -e "$K/later-fixes.md" ]; assert_exit 0 $?
  # A commit that the run made is no later fix of it.
  _rejected "status: in-progress" "final-review: REJECT"; sed -i.bak "s,{,{\"head_sha\": \"$FIX\"\, ," "$K/run-record.json"; _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 1 "$RC"; assert_contains "is of the run itself" "$OUT"
  echo more > "$P/b.txt"; _git add -A; _git commit -qm "fix both"; _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 0 "$RC" "$OUT"
  # The start commit is not here (a squash merge, another clone): nobody can say that a commit is newer.
  _rejected "status: in-progress" "final-review: REJECT"; sed -i.bak "s,$BASE,1111111111111111111111111111111111111111," "$K/run-record.json"; _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 1 "$RC"; assert_contains "start commit of the run is not in this repository" "$OUT"
}

test_the_same_run_recorded_on_two_branches_keeps_both_reports() {
  _rejected "status: in-progress" "final-review: REJECT"; _after "$K" --read-by first 1=HEAD 3=HEAD; git -C "$P" checkout -q -- .koji/plans; _after "$K" --read-by second 1=HEAD 3=HEAD; assert_exit 0 "$RC" "$OUT"
  assert_file_contains "read by first" "$K/later-fixes.md"; assert_file_contains "read by second" "$K/later-fixes.md"
}

test_a_walk_and_open_checks() {
  _rejected "status: in-progress" "walks: [A, B]" "walk-A: \"REJECT 2026-12-30\"" "walk-B: PASS 2026-12-29" "pending-checks: [phone]"; printf 'A\nthe parts\n' > "$K/walk"
  _kept "$P/.koji/runs/2026-12-31-duet-impl-cache-b" run-2 2026-12-31T10:00:00Z B   # a later run, of another walk
  _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 0 "$RC" "$OUT"; assert_contains "REJECT, fixed later in " "$(_key walk-A)"; assert_eq in-progress "$(_key status)" "a check is open"
  _rejected "status: in-progress" "final-review: REJECT" "pending-checks: [phone]"; _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 0 "$RC" "$OUT"; assert_eq in-progress "$(_key status)"; assert_contains "the status stays: " "$OUT"; assert_contains phone "$OUT"; assert_not_contains ERROR "$OUT"
  OUT=$(cd "$P" && source "$KOJI/bin/koji-source" koji-detect && "$KOJI/bin/koji-plans-research" --waiting); assert_contains "waits only for: phone" "$OUT"
}

test_the_record_goes_to_the_kept_copy() {
  local r="$TMP/run"; _rejected "status: in-progress" "final-review: REJECT"; rm -rf "$r"; cp -R "$K" "$r"; echo ".koji/runs/2026-12-30-duet-impl-cache" > "$r/kept-dir"
  _after "$r" --read-by me 1=HEAD 3=HEAD; assert_exit 0 "$RC" "$OUT"; [ -s "$K/later-fixes.md" ] && [ ! -e "$r/later-fixes.md" ]; assert_exit 0 $? "a cleanup removes the run folder"
  # The plan stands in another checkout now: its path below the checkout is the same.
  _rejected "status: in-progress" "final-review: REJECT"; sed -i.bak "s,$P,/gone/tree,g" "$K/run-record.json"; rm "$K/run-record.json.bak"; _after "$K" --read-by me 1=HEAD 3=HEAD; assert_exit 0 "$RC" "$OUT"; assert_eq completed "$(_key status)"
}
