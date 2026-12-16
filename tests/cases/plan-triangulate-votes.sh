#!/usr/bin/env bash
# tests/cases/plan-triangulate-votes.sh — /plan-triangulate-review's vote blocks,
# cut from its SKILL.md and run as an agent would (bash and zsh): the outside
# dispatch writes finding-N-rR-outside.md, the consensus reads the lead's own file
# (finding-N-rR-<lead cli>.md) next to it. Under a Codex lead the two votes must
# never share one file, or the consensus would lock on a single vote.

SKILL="$KOJI/plan-triangulate-review/SKILL.md"

_cut() {   # _cut <text inside the block> <out> [stub dir]: helpers → this checkout; koji-outside-exec → <stub dir>
  python3 -I - "$SKILL" "$1" "$2" "${3:-}" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index(sys.argv[2]); j = s.rindex("```bash\n", 0, i) + len("```bash\n"); k = s.index("\n```", i)
b = s[j:k]
if sys.argv[4]:
    b = b.replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/bin/koji-outside-exec", '"' + sys.argv[4] + '"/koji-outside-exec')
open(sys.argv[3], "w").write(b.replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
}

_vote() {   # _vote <shell> <lead marker VAR=value|-> <lead verdict> <outside verdict> → RC, OUT; run dir $R
  local sh="$1" marker="$2" lead
  R="$TMP/run"; rm -rf "$R" "$TMP/stub"; mkdir -p "$R" "$TMP/stub"
  cat > "$TMP/stub/koji-outside-exec" <<STUB
#!/usr/bin/env bash
cat > /dev/null; printf 'agy xhigh — ok\n' > "\$4"; printf 'VERDICT: $4\n'
STUB
  chmod +x "$TMP/stub/koji-outside-exec"
  printf 'xhigh|1800\n' > "$R/codex-settings"; printf '1\n' > "$R/finding-n"
  _cut 'OUTSIDE_PROMPT:?' "$TMP/dispatch.sh" "$TMP/stub"
  _cut 'koji-triangulate-review-consensus --names' "$TMP/consensus.sh"
  local envs=(); [ "$marker" = - ] || envs=("$marker")
  lead=$(env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u ANTIGRAVITY_CONVERSATION_ID -u KOJI_LEAD_FAMILY \
    KOJI_STATE_DIR="$TMP/state" ${envs[@]+"${envs[@]}"} "$KOJI/bin/koji-lead" cli)
  RC=0; OUT=$( env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u ANTIGRAVITY_CONVERSATION_ID -u KOJI_LEAD_FAMILY \
    KOJI_STATE_DIR="$TMP/state" ${envs[@]+"${envs[@]}"} KOJI="$KOJI" RUN_DIR="$R" PROJECT_ROOT="$TMP" \
    OUTSIDE_PROMPT="the finding" FINDING_N=1 ROUND=1 "$sh" "$TMP/dispatch.sh" 2>&1 ) || RC=$?
  assert_exit 0 "$RC" "$sh dispatch: $OUT"
  printf 'VERDICT: %s\n' "$3" > "$R/finding-1-r1-$lead.md"   # the lead's vote, written by the agent
  RC=0; OUT=$( env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u ANTIGRAVITY_CONVERSATION_ID -u KOJI_LEAD_FAMILY \
    KOJI_STATE_DIR="$TMP/state" ${envs[@]+"${envs[@]}"} KOJI="$KOJI" RUN_DIR="$R" FINDING_N=1 ROUND=1 \
    "$sh" "$TMP/consensus.sh" 2>&1 ) || RC=$?
  LEAD="$lead"
}

_each_shell() { local sh; for sh in bash zsh; do command -v "$sh" >/dev/null 2>&1 && "$@" "$sh"; done; }

_codex_lead() {
  _vote "$1" CODEX_THREAD_ID=t1 AGREE AGREE
  assert_eq codex "$LEAD"
  [ -f "$R/finding-1-r1-codex.md" ] && [ -f "$R/finding-1-r1-outside.md" ]; assert_exit 0 $? "$1: two vote files"
  assert_exit 0 "$RC" "$1: $OUT"
  assert_contains "votes: codex (lead) and agy (outside)" "$OUT" "$1: the line names who voted"
  assert_contains "consensus: both AGREE" "$OUT" "$1"
  # a split names both sides, the lead's CLI and the provider that answered
  _vote "$1" CODEX_THREAD_ID=t1 AGREE DISAGREE
  assert_exit 1 "$RC" "$1: a DISAGREE never locks"
  assert_contains "split: codex=AGREE agy=DISAGREE" "$OUT" "$1"
}
test_under_a_codex_lead_the_two_votes_are_two_files() { _each_shell _codex_lead; }

_claude_lead() {
  _vote "$1" - AGREE AGREE
  assert_eq claude "$LEAD"
  [ -f "$R/finding-1-r1-claude.md" ] && [ -f "$R/finding-1-r1-outside.md" ]; assert_exit 0 $? "$1: the 0.15 lead name is unchanged"
  assert_contains "consensus: both AGREE" "$OUT" "$1"
}
test_under_a_claude_lead_the_leads_file_keeps_its_0_15_name() { _each_shell _claude_lead; }

_agy_lead() {
  _vote "$1" ANTIGRAVITY_CONVERSATION_ID=c1 AGREE AGREE
  assert_eq agy "$LEAD"
  [ -f "$R/finding-1-r1-agy.md" ] && [ -f "$R/finding-1-r1-outside.md" ]; assert_exit 0 $? "$1: an agy lead and an agy answer stay two files"
  assert_contains "consensus: both AGREE" "$OUT" "$1"
}
test_under_an_agy_lead_the_two_votes_are_two_files() { _each_shell _agy_lead; }

test_the_provider_scan_reads_the_outside_records() {
  _cut "finding-*-outside.md.provider" "$TMP/scan.sh"
  R="$TMP/run"; rm -rf "$R"; mkdir -p "$R"
  printf 'agy xhigh — ok\n' > "$R/finding-1-r1-outside.md.provider"
  printf 'codex xhigh — ok\n' > "$R/finding-2-r1-outside.md.provider"
  assert_eq "outside voice(s) on record: agy codex" "$(RUN_DIR="$R" KEEP=1 bash "$TMP/scan.sh" | grep '^outside voice')"
}

# 0.16: the run dir is snapped at setup, KEEP=1 writes the keep file, the end finishes it.
_setup_ptr() {   # _setup_ptr <shell> [VAR=value…] → R: the run dir Step 1 made
  local sh="$1"; shift
  _cut 'ptr-XXXXXX' "$TMP/setup.sh"
  sed -i.bak 's|^.*koji-keepawake start.*$|:|' "$TMP/setup.sh"   # no caffeinate in a test
  mkdir -p "$TMP/t"; rm -rf "$TMP/t"/ptr-*
  env KOJI="$KOJI" TMPDIR="$TMP/t" KOJI_STATE_DIR="$TMP/state" "$@" "$sh" "$TMP/setup.sh" > "$TMP/out" 2>&1
  R=$(ls -d "$TMP/t"/ptr-* | head -n1)
}
_setup_snaps() {
  _setup_ptr "$1"
  [ -s "$R/snapshot" ] && [ -d "$R/work" ]; assert_exit 0 $? "$1: a snapshot and work/"
  assert_file_contains "koji-scratch: your own files go in" "$TMP/out" "$1: snap's line is shown"
  [ ! -e "$R/keep" ]; assert_exit 0 $? "$1: no keep file by default"
  _setup_ptr "$1" KEEP=1
  [ -f "$R/keep" ]; assert_exit 0 $? "$1: KEEP=1 writes the keep file"
}
test_step_1_snaps_the_run_dir_and_keep_writes_the_keep_file() { _each_shell _setup_snaps; }

_end_finishes() {
  _setup_ptr "$1"
  _cut 'finding-*-outside.md.provider' "$TMP/end.sh"
  sed -i.bak 's|^.*koji-keepawake stop.*$|:|' "$TMP/end.sh"
  local out; out=$(env KOJI="$KOJI" RUN_DIR="$R" KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/t" "$1" "$TMP/end.sh" 2>&1)
  [ ! -e "$R" ]; assert_exit 0 $? "$1: koji-done, then finish removed the run dir: $out"
  assert_contains "koji cleanup:" "$out" "$1: finish's line"
  _setup_ptr "$1" KEEP=1
  out=$(env KOJI="$KOJI" RUN_DIR="$R" KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/t" "$1" "$TMP/end.sh" 2>&1)
  [ -d "$R" ] && [ -f "$R/koji-done" ]; assert_exit 0 $? "$1: a kept run survives finish, marked done: $out"
}
test_step_8_finishes_the_run_and_a_kept_run_survives() { _each_shell _end_finishes; }

# 0.16: each block is a fresh shell, so the debate number lives in a file: two debates, two numbers.
_debates_count() {
  _cut 'once per debate, here only' "$TMP/debate.sh"
  R="$TMP/run"; rm -rf "$R"; mkdir -p "$R"
  _cut 'printf '"'"'0\n'"'"' > "$RUN_DIR/finding-n"' "$TMP/init.sh"
  sed -i.bak 's|^.*koji-keepawake start.*$|:|' "$TMP/init.sh"
  printf '0\n' > "$R/finding-n"
  env KOJI="$KOJI" RUN_DIR="$R" "$1" "$TMP/debate.sh"; assert_eq 1 "$(cat "$R/finding-n")" "$1: the first debate is 1"
  env KOJI="$KOJI" RUN_DIR="$R" "$1" "$TMP/debate.sh"; assert_eq 2 "$(cat "$R/finding-n")" "$1: the second debate is 2, not 1 again"
  printf 'VERDICT: AGREE\n' > "$R/finding-2-r1-codex.md"; [ ! -e "$R/finding-1-r1-codex.md" ]; assert_exit 0 $? "$1: no overwrite of debate 1"
}
test_two_debates_get_two_numbers() { _each_shell _debates_count; }

# 0.16: a lost or damaged counter stops the run; it never restarts at 1 over debate 1's files.
_counter_damaged() {
  _cut 'once per debate, here only' "$TMP/debate.sh"
  R="$TMP/run"; local how rc out
  for how in missing empty text zero; do
    rm -rf "$R"; mkdir -p "$R"; printf 'VERDICT: AGREE\n' > "$R/finding-1-r1-codex.md"
    case "$how" in empty) : > "$R/finding-n" ;; text) printf 'abc\n' > "$R/finding-n" ;; zero) printf '010\n' > "$R/finding-n" ;; esac
    rc=0; out=$(env KOJI="$KOJI" RUN_DIR="$R" "$1" "$TMP/debate.sh" 2>&1) || rc=$?
    if [ "$rc" -ne 0 ]; then _ok; else _fail "$1 $how: the counter did not stop the block"; fi
    assert_contains "finding-n is missing, empty or not a number" "$out" "$1 $how"
    assert_contains "VERDICT: AGREE" "$(cat "$R/finding-1-r1-codex.md")" "$1 $how: debate 1 is untouched"
    [ "$how" = missing ] && { [ ! -e "$R/finding-n" ]; assert_exit 0 $? "$1: nothing written for a missing counter"; }
  done
  rm -rf "$R"; mkdir -p "$R"; printf '4\n' > "$R/finding-n"; chmod 444 "$R/finding-n"
  if [ -w "$R/finding-n" ]; then _ok   # running as root: a read-only file still writes
  else
    rc=0; out=$(env KOJI="$KOJI" RUN_DIR="$R" "$1" "$TMP/debate.sh" 2>&1) || rc=$?
    if [ "$rc" -ne 0 ]; then _ok; else _fail "$1: a failed write-back did not stop the block"; fi
    assert_contains "could not write" "$out" "$1 write-back"
  fi
  chmod 644 "$R/finding-n"
}
test_a_damaged_counter_stops_the_block() { _each_shell _counter_damaged; }

_preamble_declares() {
  local H="$TMP/home"; rm -rf "$H"; mkdir -p "$H/.claude/skills/gstack/plan-eng-review" "$TMP/emptybin"
  : > "$H/.claude/skills/gstack/plan-eng-review/SKILL.md"
  python3 -I - "$SKILL" "$TMP/pre.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index("# Hard dependencies, probed FIRST"); k = s.index("source \"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/bin/koji-source", i)
open(sys.argv[2], "w").write(s[i:k])
PY
  local out; out=$(env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u KOJI_LEAD_FAMILY ANTIGRAVITY_CONVERSATION_ID=a1 HOME="$H" KOJI_STATE_DIR="$TMP/nostate" PATH="/usr/bin:/bin" "$1" "$TMP/pre.sh" 2>&1)
  mkdir -p "$H/.claude/skills"; ln -s "$KOJI" "$H/.claude/skills/koji"
  out=$(env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u KOJI_LEAD_FAMILY ANTIGRAVITY_CONVERSATION_ID=a1 HOME="$H" KOJI_STATE_DIR="$TMP/nostate" PATH="/usr/bin:/bin" "$1" "$TMP/pre.sh" 2>&1)
  assert_contains "koji-lead set" "$out" "$1: an agy lead with no declared model is told to declare it"
  case "$out" in *"Install one"*) assert_exit 1 0 "$1: no install message for an unknown lead" ;; esac
}
test_an_unknown_lead_is_asked_to_declare_not_to_install() { _each_shell _preamble_declares; }

# 0.16: the re-reading blocks (dispatch, consensus) stop on an empty, zero-padded or non-number counter,
# so a file is never named finding--r1-outside.md and 010 is never 8 in one shell and 10 in another.
_counter_reread() {
  local R="$TMP/run" which blk how rc out
  _cut 'OUTSIDE_PROMPT:?' "$TMP/dispatch.sh" "$TMP/stub"; _cut 'koji-triangulate-review-consensus --names' "$TMP/consensus.sh"
  for which in dispatch consensus; do
    for how in empty text zero; do
      rm -rf "$R"; mkdir -p "$R"; printf 'xhigh|1800\n' > "$R/codex-settings"
      case "$how" in empty) : > "$R/finding-n" ;; text) printf 'abc\n' > "$R/finding-n" ;; zero) printf '010\n' > "$R/finding-n" ;; esac
      rc=0; out=$(env KOJI="$KOJI" RUN_DIR="$R" PROJECT_ROOT="$TMP" OUTSIDE_PROMPT=x ROUND=1 "$1" "$TMP/$which.sh" 2>&1) || rc=$?
      if [ "$rc" -ne 0 ]; then _ok; else _fail "$1 $which $how: the counter did not stop the block"; fi
      assert_contains "finding-n is missing, empty or not a number" "$out" "$1 $which $how"
      [ -z "$(ls "$R" | grep '^finding-.*-r')" ]; assert_exit 0 $? "$1 $which $how: no vote file written"
    done
  done
}
test_a_bad_counter_stops_the_reading_blocks() { _each_shell _counter_reread; }
