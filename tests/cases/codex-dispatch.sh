#!/usr/bin/env bash
# tests/cases/codex-dispatch.sh — koji-codex-exec and koji-codex-preflight.
#
# A fake `codex` on PATH records the argv and stdin it was handed, so the
# dispatch contract can be asserted without spending a real call.

EXEC="$KOJI/bin/koji-codex-exec"
PRE="$KOJI/bin/koji-codex-preflight"   # the 0.11.0 forwarding shim → koji-outside-preflight
LIB="$KOJI/bin/koji-dispatch-lib"

# The harness guard fires before argument validation, so a suite run from inside
# a codex session would return 78 everywhere and the fake CLI would never run —
# 14 of these tests fail, and two pass for the wrong reason. The guard tests set
# these explicitly; everything else must start from a clean environment.
unset CODEX_THREAD_ID CODEX_SANDBOX ANTIGRAVITY_CONVERSATION_ID ANTIGRAVITY_TRAJECTORY_ID
export KOJI_STATE_DIR="$TMP/state"   # the preflight reads outside_order; never the user's real config

_fake_codex() {   # a PATH whose `codex` records what it received
  mkdir -p "$TMP/fake"
  cat > "$TMP/fake/codex" <<EOF
#!/usr/bin/env bash
# \`codex delete\`: log the args; FAKE_CODEX_DELETE_FAIL makes it fail.
if [ "\${1:-}" = delete ]; then printf '%s\n' "\$*" >> "$TMP/delete.log"; [ -z "\${FAKE_CODEX_DELETE_FAIL:-}" ]; exit; fi
printf '%s\n' "\$*" > "$TMP/argv.txt"
cat > "$TMP/stdin.txt"
# --json mode: events on stdout, the last agent message into the -o file.
o=""; prev=""; for a in "\$@"; do [ "\$prev" = "-o" ] && o="\$a"; prev="\$a"; done
printf '{"type":"thread.started","thread_id":"%s"}\n' "\${FAKE_CODEX_THREAD:-11111111-2222-4333-8444-555555555555}"
i=0; while [ "\$i" -lt "\${FAKE_CODEX_BUSY:-0}" ]; do printf '{"type":"item.started"}\n'; sleep 1; i=\$((i + 1)); done
[ -z "\$o" ] || printf '%s' "\${FAKE_CODEX_REPLY-[]}" > "\$o"
printf '%s\n' '{"type":"turn.completed","usage":{}}'
EOF
  chmod +x "$TMP/fake/codex"
  printf '%s' "$TMP/fake:$PATH"
}

# --- argument validation ------------------------------------------------------
# These are the fresh-shell failures: a dispatch block that never restored
# $TIMEOUT or $EFFORT. They must name the cause, not fail obscurely downstream.
#
# The code is 79, deliberately not 2: `codex exec --bad-flag` exits 2, and so
# does koji-timeout on a bad duration. Carrying "your dispatch block is
# malformed" on 2 would let a codex flag rename hard-stop every duet run.
test_refuses_unrestored_variables() {
  local rc=0
  printf 'p' | "$EXEC" "" xhigh "$KOJI" 2>"$TMP/e1" || rc=$?
  assert_exit 79 "$rc" "empty TIMEOUT"
  assert_file_contains 'did not restore $TIMEOUT' "$TMP/e1"
  rc=0; printf 'p' | "$EXEC" 60 "" "$KOJI" 2>"$TMP/e2" || rc=$?
  assert_exit 79 "$rc" "empty EFFORT"
  assert_file_contains 'did not restore $EFFORT' "$TMP/e2"
  rc=0; printf 'p' | "$EXEC" 60 xhigh /nonexistent-koji-root 2>/dev/null || rc=$?
  assert_exit 79 "$rc" "bad project root"
  # A closed domain, not merely non-empty: $EFFORT lands inside codex's -c TOML.
  rc=0; printf 'p' | "$EXEC" 60 'xhigh" foo="bar' "$KOJI" 2>/dev/null || rc=$?
  assert_exit 79 "$rc" "effort outside max|xhigh|high"
}

# --- the saved session is deleted after a usable reply -------------------------
test_a_reply_deletes_its_session_and_notes_it() {
  local path; path=$(_fake_codex); rm -f "$TMP/delete.log"
  printf 'P\n' | env PATH="$path" "$EXEC" 60 high "$KOJI" >/dev/null 2> "$TMP/err"
  assert_eq "delete 11111111-2222-4333-8444-555555555555 --force" "$(cat "$TMP/delete.log")" "one delete, with --force"
  assert_file_contains "koji-note: session deleted" "$TMP/err"
}

test_a_working_codex_gets_more_time_and_a_compaction_is_noted() {
  local path rc=0 h="$TMP/cxhome" id=11111111-2222-4333-8444-555555555555; path=$(_fake_codex)
  rm -rf "$h"; mkdir -p "$h/sessions/2026/12/20"
  # codex 0.178.0 says nothing in its events; its session file gets one such line per compaction.
  printf '%s\n' '{"type":"session_meta"}' '{"ordinal":5,"type":"compacted","payload":{}}' '{"type":"response_item","payload":{"text":"a \"type\":\"compacted\" line"}}' \
    '{"ordinal":9,"type":"compacted","payload":{}}' > "$h/sessions/2026/12/20/rollout-2026-12-20T10-00-00-$id.jsonl"
  printf '%s\n' '{"type":"compacted"}' > "$h/sessions/2026/12/20/rollout-2026-12-20T10-00-01-99999999-2222-4333-8444-555555555555.jsonl"
  printf 'P\n' | env PATH="$path" CODEX_HOME="$h" FAKE_CODEX_BUSY=3 "$EXEC" 2 high "$KOJI" > "$TMP/o" 2> "$TMP/err" || rc=$?
  assert_exit 0 "$rc" "$(cat "$TMP/err")"; assert_eq '[]' "$(cat "$TMP/o")"
  assert_file_contains "koji-note: codex was still working at its 2s deadline, so it got more time: it ended after" "$TMP/err"
  assert_file_not_contains "koji-timeout:" "$TMP/err" "the supervisor's own line is no error text"
  assert_file_contains "koji-note: ⚠ codex compacted its context 2 time(s)" "$TMP/err" "this call's session only, one per line"
  rm -f "$h/sessions/2026/12/20/"*"$id.jsonl"
  rc=0; printf 'P\n' | env PATH="$path" CODEX_HOME="$h" KOJI_HARD_DEADLINE=1 FAKE_CODEX_BUSY=3 "$EXEC" 2 high "$KOJI" > "$TMP/o" 2> "$TMP/err" || rc=$?
  assert_exit 124 "$rc" "a deadline the owner set is a hard limit"
  assert_file_not_contains "compacted" "$TMP/err" "another session's compaction is not this call's"
}

test_a_blank_reply_keeps_its_session_and_its_exit_code() {
  local path rc=0; path=$(_fake_codex); rm -f "$TMP/delete.log"
  printf 'P\n' | env PATH="$path" FAKE_CODEX_REPLY=" " "$EXEC" 60 high "$KOJI" >/dev/null 2>&1 || rc=$?
  assert_exit 0 "$rc" "a blank reply still exits 0"
  if [ -f "$TMP/delete.log" ]; then _fail "a blank reply's session was deleted"; else _ok; fi
}

test_a_failing_delete_keeps_exit_0_and_notes_it() {
  local path rc=0; path=$(_fake_codex); rm -f "$TMP/delete.log"
  printf 'P\n' | env PATH="$path" FAKE_CODEX_DELETE_FAIL=1 "$EXEC" 60 high "$KOJI" >/dev/null 2> "$TMP/err" || rc=$?
  assert_exit 0 "$rc" "still ok"
  assert_file_contains "koji-note: kept: 11111111-2222-4333-8444-555555555555 (delete failed)" "$TMP/err"
}

test_a_malformed_id_is_never_deleted() {
  local path; path=$(_fake_codex); rm -f "$TMP/delete.log"
  printf 'P\n' | env PATH="$path" FAKE_CODEX_THREAD=t-1 "$EXEC" 60 high "$KOJI" >/dev/null 2>&1
  if [ -f "$TMP/delete.log" ]; then _fail "a malformed id was deleted"; else _ok; fi
}

# --- the dispatch contract ----------------------------------------------------
test_fixes_the_sandbox_and_effort_flags() {
  local path; path=$(_fake_codex)
  printf 'PROMPT-BODY\n' | env PATH="$path" "$EXEC" 60 max "$KOJI" >/dev/null 2>&1
  local argv; argv=$(cat "$TMP/argv.txt")
  assert_contains "-s read-only" "$argv" "read-only cannot be dropped"
  assert_contains "-C $KOJI" "$argv" "project root"
  assert_contains 'model_reasoning_effort="max"' "$argv" "effort passed through"
  assert_contains "exec -" "$argv" "prompt read from stdin"
  assert_contains "--json -o " "$argv" "JSONL events, the reply from -o"
  assert_contains "--skip-git-repo-check" "$argv" "a plain folder can be reviewed: codex runs read-only"
  # No model pin on purpose: it resolves from ~/.codex/config.toml, so a new
  # model needs no koji change and nobody is broken by lacking a pinned one.
  assert_not_contains "-c model=" "$argv" "model stays unpinned"
}

test_prepends_the_boundary_before_the_prompt() {
  local path; path=$(_fake_codex)
  printf 'PROMPT-BODY\n' | env PATH="$path" "$EXEC" 60 xhigh "$KOJI" >/dev/null 2>&1
  assert_file_contains "Read files only under the repository at $KOJI" "$TMP/stdin.txt"
  # Filesystem-scoped, not a blanket reading ban: /triangulate invites web
  # research, and duet-plan critiques a plan rather than code.
  assert_file_contains "does not restrict web research" "$TMP/stdin.txt"
  assert_file_contains "PROMPT-BODY" "$TMP/stdin.txt"
  # Order matters: a boundary after the prompt is a footnote, not a constraint.
  local boundary_line prompt_line
  boundary_line=$(grep -n "Read files only under" "$TMP/stdin.txt" | head -1 | cut -d: -f1)
  prompt_line=$(grep -n "PROMPT-BODY" "$TMP/stdin.txt" | head -1 | cut -d: -f1)
  if [ "$boundary_line" -lt "$prompt_line" ]; then _ok; else _fail "boundary must precede the prompt"; fi
}

test_reply_and_status_pass_through_untouched() {
  local path; path=$(_fake_codex)
  local out rc=0
  out=$(printf 'p\n' | env PATH="$path" "$EXEC" 60 xhigh "$KOJI" 2>/dev/null) || rc=$?
  assert_exit 0 "$rc" "status"
  assert_eq "[]" "$out" "stdout is the reply, nothing prepended to it"
}

test_status_survives_a_codex_that_ignores_stdin() {
  # The regression this guards: as a pipeline under pipefail, a codex that
  # answers and exits without draining a large prompt gave `cat` a SIGPIPE and
  # the wrapper returned 141 with a complete reply on stdout — which the
  # classifier reads as ERROR and throws the review away.
  mkdir -p "$TMP/nodrain"
  cat > "$TMP/nodrain/codex" <<'EOF'
#!/usr/bin/env bash
o=""; prev=""; for a in "$@"; do [ "$prev" = "-o" ] && o="$a"; prev="$a"; done
printf '[]' > "$o"
exit 0
EOF
  chmod +x "$TMP/nodrain/codex"
  printf 'x%.0s' $(seq 1 200000) > "$TMP/bigprompt.txt"
  local out rc=0
  out=$(env PATH="$TMP/nodrain:$PATH" "$EXEC" 60 xhigh "$KOJI" < "$TMP/bigprompt.txt" 2>/dev/null) || rc=$?
  assert_exit 0 "$rc" "codex exit 0 without draining stdin"
  assert_eq "[]" "$out" "reply still intact"
}

test_large_prompt_is_not_rejected_as_empty() {
  # Every other test here uses a prompt of a few bytes, which is exactly why
  # this slipped through: the emptiness check was `tail -c +N | grep -q`, and
  # grep -q exits on the first match, SIGPIPEing tail. Under pipefail that
  # reports 141 and a valid 100KB prompt is refused as empty — but only above
  # the ~64KB pipe buffer, so small fixtures all passed.
  local path; path=$(_fake_codex)
  { printf 'REAL PROMPT HEADER\n'; printf 'x%.0s' $(seq 1 120000); printf '\nREAL PROMPT TAIL\n'; } > "$TMP/big.txt"
  local rc=0
  env PATH="$path" "$EXEC" 60 xhigh "$KOJI" < "$TMP/big.txt" >/dev/null 2>"$TMP/big.err" || rc=$?
  assert_exit 0 "$rc" "a large prompt must reach codex"
  assert_file_not_contains "prompt is empty" "$TMP/big.err" "large prompt misread as empty"
  assert_file_contains "REAL PROMPT TAIL" "$TMP/stdin.txt" "the whole prompt was delivered"
}

test_failed_prompt_transfer_fails_the_call() {
  local path; path=$(_fake_codex)
  rm -f "$TMP/argv.txt"
  # A DIRECTORY as stdin opens successfully and fails during read — a
  # nonexistent file would be rejected by the calling shell before the wrapper
  # ever ran, so the assertion would hold even with the wrapper replaced by
  # `true`. A producer in front of codex can otherwise swallow the read error
  # and hand back a clean exit with an empty reply: a false PASS manufactured by
  # the wrapper.
  local rc=0
  env PATH="$path" "$EXEC" 60 xhigh "$KOJI" < "$TMP" >/dev/null 2>/dev/null || rc=$?
  assert_ne "0" "$rc" "unreadable stdin must not read as success"
  if [ -f "$TMP/argv.txt" ]; then _fail "codex was started despite an unreadable prompt"; else _ok; fi
}

test_empty_prompt_is_refused() {
  local path; path=$(_fake_codex)
  rm -f "$TMP/argv.txt"
  # A dispatch block whose $CODEX_PROMPT was never restored writes a lone
  # newline. The boundary paragraph would make that non-empty, and codex would
  # answer a question it was never asked — an AGREE or [] that reads as a real
  # verdict.
  local rc=0
  printf '\n' | env PATH="$path" "$EXEC" 60 xhigh "$KOJI" >/dev/null 2>/dev/null || rc=$?
  assert_ne "0" "$rc" "empty prompt must not dispatch"
  if [ -f "$TMP/argv.txt" ]; then _fail "codex was started with an empty prompt"; else _ok; fi
}

test_wrapper_refuses_under_codex_even_without_the_preamble() {
  local path; path=$(_fake_codex)
  rm -f "$TMP/argv.txt"
  # Second line of defence: a dispatch reached directly — a resumed block, a
  # retry pasted on its own — must not be able to start codex as its own
  # outside voice.
  local rc=0
  printf 'a real prompt body\n' | env PATH="$path" CODEX_SANDBOX=1 "$EXEC" 60 xhigh "$KOJI" >/dev/null 2>/dev/null || rc=$?
  assert_exit 78 "$rc" "wrapper harness guard"
  if [ -f "$TMP/argv.txt" ]; then _fail "codex was started despite a harness mismatch"; else _ok; fi
}

# --- preflight ----------------------------------------------------------------
test_preflight_passes_in_a_normal_session() {
  local rc=0
  env -u CODEX_THREAD_ID -u CODEX_SANDBOX -u ANTIGRAVITY_CONVERSATION_ID -u ANTIGRAVITY_TRAJECTORY_ID "$PRE" >/dev/null 2>&1 || rc=$?
  assert_exit 0 "$rc" "clean session"
}

test_preflight_refuses_a_nested_review_and_an_undeclared_agy_lead() {
  local rc=0
  env KOJI_OUTSIDE_DEPTH=1 "$PRE" 2>"$TMP/pre.err" || rc=$?
  assert_exit 78 "$rc" "inside a review koji started"
  assert_file_contains "Missing coverage" "$TMP/pre.err"
  # The substitution ban is the whole point: a stand-in of the lead's family is
  # Reviewer A reviewing itself.
  assert_file_contains "NOT substitute" "$TMP/pre.err"
  rc=0; env ANTIGRAVITY_CONVERSATION_ID=abc KOJI_STATE_DIR="$TMP/lead-state" "$PRE" 2>"$TMP/pre2.err" >/dev/null || rc=$?
  assert_exit 78 "$rc" "an agy lead that has not declared its family"
  assert_file_contains "koji-lead set" "$TMP/pre2.err" "says how to declare"
  rc=0; env CODEX_THREAD_ID=abc "$PRE" >/dev/null 2>&1 || rc=$?
  assert_exit 0 "$rc" "a Codex lead passes (0.15.0)"
}

test_preflight_starts_no_codex_process_when_it_refuses() {
  local path; path=$(_fake_codex)
  rm -f "$TMP/argv.txt"
  env PATH="$path" CODEX_SANDBOX=1 "$PRE" >/dev/null 2>&1
  if [ -f "$TMP/argv.txt" ]; then _fail "codex was started despite a harness mismatch"; else _ok; fi
}

test_preflight_warns_on_known_bad_cli_versions() {
  mkdir -p "$TMP/badver"
  # The warning lands on stderr with the version on stdout, and a startup warning
  # ahead of it: `head -1` would parse the warning and miss the version entirely.
  cat > "$TMP/badver/codex" <<'EOF'
#!/usr/bin/env bash
echo "WARNING: proceeding, even though we could not create PATH aliases" >&2
echo "codex-cli 0.120.1"
EOF
  chmod +x "$TMP/badver/codex"
  local rc=0
  env -u CODEX_SANDBOX -u CODEX_THREAD_ID PATH="$TMP/badver:$PATH" "$PRE" 2>"$TMP/ver.err" || rc=$?
  assert_exit 0 "$rc" "version warning is non-blocking"
  assert_file_contains "stdin deadlock" "$TMP/ver.err"
  # Anchored so a later patch release is not swept up with the bad ones.
  cat > "$TMP/badver/codex" <<'EOF'
#!/usr/bin/env bash
echo "codex-cli 0.120.10"
EOF
  env -u CODEX_SANDBOX -u CODEX_THREAD_ID PATH="$TMP/badver:$PATH" "$PRE" 2>"$TMP/ver2.err"
  assert_file_not_contains "stdin deadlock" "$TMP/ver2.err" "0.120.10 is not a bad version"
}

test_one_guard_covers_every_entry_point() {
  # The guard used to be duplicated in each script, and a marker added to one
  # copy silently narrowed the others (round-1 review: koji-codex-exec missed
  # the agy markers). Now there is one list, in koji-dispatch-lib, and every
  # entry point must source it and call it before anything else.
  # Since 0.15.0 the one marker list is bin/koji-lead's; the lib reads the lead's
  # family from it (and keeps only the Codex no-network check).
  local vars m
  for m in CODEX_THREAD_ID CODEX_SANDBOX ANTIGRAVITY_CONVERSATION_ID ANTIGRAVITY_TRAJECTORY_ID; do
    assert_file_contains "\${$m:-}" "$KOJI/bin/koji-lead" "koji-lead knows $m"
  done
  vars=$(grep -oE '\$\{(CODEX|ANTIGRAVITY)_[A-Z_]+:-\}' "$LIB" | sort -u | tr '\n' ' ')
  assert_eq '${CODEX_SANDBOX_NETWORK_DISABLED:-} ' "$vars" "the lib keeps no marker list"
  local f
  for f in koji-codex-exec koji-agy-exec koji-outside-exec koji-outside-preflight; do
    assert_file_contains 'koji-dispatch-lib' "$KOJI/bin/$f" "$f sources the lib"
    assert_file_contains 'koji_harness_guard ' "$KOJI/bin/$f" "$f calls the guard"
    # No private copy of a marker list that could drift from the lib's.
    if grep -qE '\$\{(CODEX|ANTIGRAVITY)_[A-Z_]+:-\}' "$KOJI/bin/$f"; then _fail "$f carries its own marker list"; else _ok; fi
  done
}

test_wrapper_refuses_under_an_agy_agent_too() {
  local path; path=$(_fake_codex)
  rm -f "$TMP/argv.txt"
  local rc=0
  printf 'a real prompt body\n' | env PATH="$path" ANTIGRAVITY_CONVERSATION_ID=c1 "$EXEC" 60 xhigh "$KOJI" >/dev/null 2>/dev/null || rc=$?
  assert_exit 78 "$rc" "an agy agent session is a harness mismatch for codex as well"
  if [ -f "$TMP/argv.txt" ]; then _fail "codex was started under an agy agent"; else _ok; fi
}

test_old_preflight_name_forwards() {
  # Sessions that loaded a pre-0.11.0 SKILL.md still call koji-codex-preflight.
  local rc=0
  env KOJI_OUTSIDE_DEPTH=1 "$PRE" 2>"$TMP/shim.err" || rc=$?
  assert_exit 78 "$rc" "the shim reaches the new preflight's guard"
  assert_file_contains "KOJI_OUTSIDE_DEPTH" "$TMP/shim.err"
}

test_boundary_names_every_harness_dir() {
  local path; path=$(_fake_codex)
  printf 'PROMPT-BODY\n' | env PATH="$path" "$EXEC" 60 xhigh "$KOJI" >/dev/null 2>&1
  assert_file_contains "~/.gemini/" "$TMP/stdin.txt" "agy's config dir is off-limits like ~/.codex/"
}

test_boundary_names_the_memory_folders_of_a_plain_folder() {
  local path d="$TMP/plain" m; path=$(_fake_codex); rm -rf "$d"; mkdir -p "$d/docs/memory" "$d/.koji/memory" "$d/notes/memory"
  echo x > "$d/a.py"; echo private > "$d/docs/memory/MEMORY.md"
  _plain() { printf 'PROMPT-BODY\n' | env GIT_CEILING_DIRECTORIES="$TMP" PATH="$path" "$@" "$EXEC" 60 xhigh "$d" >/dev/null 2>&1; }
  _plain
  assert_file_contains "Do not open $d/docs/memory: it holds the owner's private memory notes" "$TMP/stdin.txt"
  assert_file_not_contains "Do not open $d/.koji/memory" "$TMP/stdin.txt" "a folder without notes is not named"
  echo private > "$d/.koji/memory/MEMORY.md"; echo private > "$d/notes/memory/MEMORY.md"; echo 'docs_dir: notes' > "$d/.koji.yaml"; _plain
  for m in docs/memory .koji/memory notes/memory; do assert_file_contains "Do not open $d/$m:" "$TMP/stdin.txt"; done
  _plain KOJI_MEMORY_EXCLUDE=private/notes; assert_file_contains "Do not open $d/private/notes:" "$TMP/stdin.txt" "an explicit folder"
}

test_dispatch_actually_runs_under_koji_timeout() {
  # The wrapper's headline guarantee is that codex is never unwrapped, but the
  # fake codex records the same argv either way — so deleting the koji-timeout
  # prefix passes every other test here. Prove the deadline is live instead.
  mkdir -p "$TMP/hang"
  printf '#!/usr/bin/env bash\nsleep 30\n' > "$TMP/hang/codex"
  chmod +x "$TMP/hang/codex"
  local rc=0
  printf 'a real prompt body\n' | env PATH="$TMP/hang:$PATH" "$EXEC" 1 xhigh "$KOJI" >/dev/null 2>&1 || rc=$?
  assert_exit 124 "$rc" "the dispatch is wrapped by koji-timeout"
}

test_supervisor_failure_is_not_a_caller_error() {
  # An unusable TMPDIR is 125 (degrades as ERROR), never 79 (terminal, blames
  # the dispatch block) — the contract references/reviewer-backend.md states.
  local path; path=$(_fake_codex)
  local rc=0
  printf 'a real prompt body\n' | env PATH="$path" TMPDIR=/nonexistent-koji-dispatch "$EXEC" 60 xhigh "$KOJI" >/dev/null 2>&1 || rc=$?
  assert_exit 125 "$rc" "unusable TMPDIR degrades, not blames"
}

test_timeout_domain_is_bounded() {
  local path; path=$(_fake_codex)
  local rc=0
  printf 'p\n' | env PATH="$path" "$EXEC" 0 xhigh "$KOJI" >/dev/null 2>&1 || rc=$?
  assert_exit 79 "$rc" "zero timeout"
  rc=0; printf 'p\n' | env PATH="$path" "$EXEC" 99999999999999999999 xhigh "$KOJI" >/dev/null 2>&1 || rc=$?
  assert_exit 79 "$rc" "out-of-range timeout"
}

test_a_lost_stdin_redirect_fails_instead_of_stalling() {
  # Every call site redirects a regular file, which EOFs instantly. A block that
  # drops its `< "$PROMPT_TXT"` inherits the harness's stdin, which can be a
  # socket that never EOFs — uncapped, that hangs forever with no reply, no
  # CE=$?, and no .exit file, so the run never completes. It must fail fast.
  local path; path=$(_fake_codex)
  # A FIFO held open READ-WRITE by this shell. Two earlier fixtures were wrong:
  # /dev/zero never EOFs but floods the buffer with gigabytes, and a plain
  # `< fifo` blocks in the SHELL's open() before the wrapper is even spawned, so
  # the cap can never fire. O_RDWR on a FIFO returns immediately and never sees
  # EOF, which is the shape of the harness socket this guards against.
  mkfifo "$TMP/never" 2>/dev/null || true
  exec 9<> "$TMP/never"
  local rc=0
  env PATH="$path" KOJI_BUF_CAP=2 "$EXEC" 30 xhigh "$KOJI" <&9 >/dev/null 2>&1 || rc=$?
  exec 9>&-
  assert_ne "0" "$rc" "an unbounded stdin must not be dispatched"
  assert_ne "124" "$rc" "and it is reported as a caller error, not a raw timeout"
}

test_environment_failures_degrade_rather_than_blame_the_caller() {
  # grep exiting non-zero is not always "no match": 2 is a read error, 127 is
  # missing. Reporting those as 79 would hard-stop an unattended run for a
  # broken environment, where 125 degrades.
  mkdir -p "$TMP/nogrep"
  local b p
  # python3 stays: the adapter also needs it, and without it the test would
  # pass on that failure even if the grep guard were gone.
  for b in bash cat mktemp rm wc printf sleep kill python3; do
    p=$(command -v "$b" 2>/dev/null) && ln -sf "$p" "$TMP/nogrep/$b"
  done
  cat > "$TMP/nogrep/codex" <<'EOF'
#!/usr/bin/env bash
o=""; prev=""; for a in "$@"; do [ "$prev" = "-o" ] && o="$a"; prev="$a"; done
printf '[]' > "$o"
EOF
  chmod +x "$TMP/nogrep/codex"
  local rc=0
  printf 'a real prompt body\n' | env PATH="$TMP/nogrep" "$EXEC" 30 xhigh "$KOJI" >/dev/null 2>"$TMP/nogrep.err" || rc=$?
  assert_exit 125 "$rc" "a missing grep degrades, it does not blame the caller"
  assert_file_contains "cannot inspect the prompt buffer (grep exited" "$TMP/nogrep.err" "it is grep's failure that degrades"
}

test_a_lead_that_declares_gpt_while_the_prompt_is_written_is_refused() {
  # 0.15.0: an agy lead on Gemini may use codex. If it declares GPT before the
  # prompt is in, the launch would be GPT reviewing GPT.
  local path rc=0; path=$(_fake_codex); rm -f "$TMP/argv.txt"
  ANTIGRAVITY_CONVERSATION_ID=c-mid "$KOJI/bin/koji-lead" set gemini-4-neon 2>/dev/null
  { sleep 2; ANTIGRAVITY_CONVERSATION_ID=c-mid "$KOJI/bin/koji-lead" set gpt-5.5 2>/dev/null; printf 'p'; } \
    | ANTIGRAVITY_CONVERSATION_ID=c-mid KOJI_ROLE=outside PATH="$path" "$EXEC" 60 high "$KOJI" > /dev/null 2> "$TMP/e-mid" || rc=$?
  assert_exit 78 "$rc" "a GPT lead never gets codex"
  [ ! -e "$TMP/argv.txt" ]; assert_exit 0 $? "codex never launched"
}

test_an_inherited_lead_role_does_not_open_codex_for_another_lead() {
  # KOJI_ROLE=lead is for the lead's own CLI. An agy lead on GPT must not reach codex through it.
  local path rc=0; path=$(_fake_codex); rm -f "$TMP/argv.txt"
  ANTIGRAVITY_CONVERSATION_ID=c-role "$KOJI/bin/koji-lead" set gpt-5.5 2>/dev/null
  printf 'p' | ANTIGRAVITY_CONVERSATION_ID=c-role KOJI_ROLE=lead PATH="$path" "$EXEC" 60 high "$KOJI" > /dev/null 2> "$TMP/e-role" || rc=$?
  assert_exit 78 "$rc" "outside rules apply: GPT lead, GPT voice"
  [ ! -e "$TMP/argv.txt" ]; assert_exit 0 $? "codex never launched"
}

test_the_preflight_warns_once_when_the_state_dir_is_not_writable() {
  local d="$TMP/ro-state" out
  mkdir -p "$d"; chmod 555 "$d"
  out=$(env KOJI_STATE_DIR="$d" PATH="$(_clean_sys_path)" "$PRE" 2>&1 >/dev/null)
  chmod 755 "$d"
  assert_contains "koji: cannot write $d — settings, run records and the cleanup registry will not be saved" "$out" "read-only: the warning"
  assert_contains "sandbox_workspace_write.writable_roots" "$out"
  assert_eq 1 "$(printf '%s\n' "$out" | grep -c 'cannot write')" "once"
  out=$(env KOJI_STATE_DIR="$TMP/rw-state" PATH="$(_clean_sys_path)" "$PRE" 2>&1 >/dev/null)
  assert_not_contains "cannot write" "$out" "writable: no warning"
  [ -z "$(ls -A "$TMP/rw-state")" ]; assert_exit 0 $? "the probe file is removed"
}

# --- a skill that does not answer ------------------------------------------------
# A FIFO never answers an open: the silent disk of these tests.
_skill() { mkdir -p "$1"; printf -- '---\nname: x\n---\n' > "$1/SKILL.md"; }
test_a_skill_that_does_not_answer_stops_codex_before_it_starts() {
  local path rc=0 t H="$TMP/skillhome"; path=$(_fake_codex); rm -rf "$H" "$TMP/disk 429"; rm -f "$TMP/argv.txt"
  _skill "$H/.agents/skills/good"; mkdir -p "$TMP/disk 429/team/review" "$H/.codex/skills"; mkfifo "$TMP/disk 429/team/review/SKILL.md"
  ln -s "$TMP/disk 429" "$H/.codex/skills/linked"
  t=$SECONDS; printf 'P\n' | env PATH="$path" HOME="$H" "$EXEC" 60 high "$KOJI" > "$TMP/o" 2> "$TMP/err" || rc=$?
  assert_exit 125 "$rc" "$(cat "$TMP/err")"; [ $((SECONDS - t)) -lt 15 ]; assert_exit 0 $? "took $((SECONDS - t)) s"
  [ -f "$TMP/argv.txt" ]; assert_exit 1 $? "codex never started"
  assert_contains "koji-note: ⚠ a skill does not answer" "$(cat "$TMP/err")"; assert_contains "$H/.codex/skills/linked/team/review/SKILL.md (→ " "$(cat "$TMP/err")" "two folders deep, behind a link"
  echo "$rc" > "$TMP/exit"; grep -v '^koji-note: ' "$TMP/err" > "$TMP/err.plain"
  assert_not_contains 429 "$(cat "$TMP/err.plain")"; assert_eq ERROR "$("$KOJI/bin/koji-codex-classify" "$TMP/o" "$TMP/err.plain" "$TMP/exit")" "a path with 429 is no quota"
  # The preflight says it too, starts no codex, and stops nothing.
  rc=0; env PATH="$path" HOME="$H" KOJI_STATE_DIR="$TMP/state" "$PRE" > /dev/null 2> "$TMP/pre.err" || rc=$?
  assert_exit 0 "$rc"; assert_contains "koji: ⚠ a skill does not answer, so codex would hang" "$(cat "$TMP/pre.err")"; [ -f "$TMP/argv.txt" ]; assert_exit 1 $? "not even codex --version"
}

test_the_projects_skills_and_codex_home_are_looked_at_and_the_rest_is_no_news() {
  local path rc=0 H="$TMP/skillhome2" P="$TMP/skillproj"; path=$(_fake_codex); rm -rf "$H" "$P" "$TMP/cx"
  _skill "$H/.agents/skills/good"; ln -s "$TMP/not-there" "$H/.agents/skills/dead"; ln -s "$H/.agents/skills" "$H/.agents/skills/loop"
  mkdir -p "$H/.agents/skills/.hidden" "$H/.agents/skills/locked" "$H/.gemini/skills/other" "$P/.agents/skills/mine" "$TMP/cx/skills/own"
  mkfifo "$H/.agents/skills/.hidden/SKILL.md" "$H/.gemini/skills/other/SKILL.md"; _skill "$H/.agents/skills/locked"; chmod 000 "$H/.agents/skills/locked/SKILL.md"
  printf 'P\n' | env PATH="$path" HOME="$H" "$EXEC" 60 high "$P" > /dev/null 2> "$TMP/err" || rc=$?
  assert_exit 0 "$rc" "a dead link, a loop, a hidden folder, an unreadable file, agy's folder: $(cat "$TMP/err")"; assert_not_contains "does not answer" "$(cat "$TMP/err")"
  mkfifo "$P/.agents/skills/mine/SKILL.md"; rc=0; printf 'P\n' | env PATH="$path" HOME="$H" "$EXEC" 60 high "$P" > /dev/null 2> "$TMP/err" || rc=$?
  assert_exit 125 "$rc" "the project's own skills"; rm "$P/.agents/skills/mine/SKILL.md"
  mkfifo "$TMP/cx/skills/own/SKILL.md"; rc=0; printf 'P\n' | env PATH="$path" HOME="$H" CODEX_HOME="$TMP/cx" "$EXEC" 60 high "$P" > /dev/null 2> "$TMP/err" || rc=$?
  assert_exit 125 "$rc" "CODEX_HOME"; rm "$TMP/cx/skills/own/SKILL.md"
  local d; for d in "$P/.codex/skills/x/SKILL.md" "$TMP/cx/skills/.system/x/SKILL.md" "$H/.agents/skills/good/agents/openai.yaml"; do
    mkdir -p "${d%/*}"; mkfifo "$d"; rc=0; printf 'P\n' | env PATH="$path" HOME="$H" CODEX_HOME="$TMP/cx" "$EXEC" 60 high "$P" > /dev/null 2> "$TMP/err" || rc=$?
    assert_exit 125 "$rc" "$d"; rm "$d"
  done
}

test_the_walk_is_read_live_where_koji_py_filters_its_output() {
  local out H="$TMP/winhome"; mkdir -p "$H/.gemini/skills/x"; mkfifo "$H/.gemini/skills/x/SKILL.md"   # Git Bash: koji-py pipes Python through tr
  out=$(export OSTYPE=msys HOME="$H"; source "$KOJI/bin/koji-dispatch-lib"; KOJI_BIN="$KOJI/bin"; koji_skills_stuck agy "$TMP"); assert_contains "$H/.gemini/skills/x/SKILL.md" "$out"
  assert_eq "a" "$(OSTYPE=msys "$KOJI/bin/koji-py" -c 'print("a", end="\r\n")')" "every other caller keeps the filter"
}

test_a_walk_that_cannot_be_ended_does_not_hold_the_call() {
  # A call that hangs in the kernel ignores every signal. This stand-in ignores them too, and goes on for 40 s.
  local t out B="$TMP/walkbin"; rm -rf "$B"; mkdir "$B"
  printf '#!/bin/bash\ntrap "" TERM INT HUP PIPE ALRM\necho /silent/disk/SKILL.md\nfor i in 1 2 3 4 5 6 7 8; do sleep 5; done\n' > "$B/koji-py"; chmod +x "$B/koji-py"
  t=$SECONDS; out=$(source "$KOJI/bin/koji-dispatch-lib"; KOJI_BIN="$B"; set -eu; x=$(koji_skills_stuck codex "$TMP"); echo "$x")
  assert_contains "would hang at its start: /silent/disk/SKILL.md." "$out"; [ $((SECONDS - t)) -lt 15 ]; assert_exit 0 $? "took $((SECONDS - t)) s"
  printf '#!/bin/bash\necho /a/path; exit 1\n' > "$B/koji-py"; assert_eq "" "$(source "$KOJI/bin/koji-dispatch-lib"; KOJI_BIN="$B"; koji_skills_stuck agy "$TMP")" "a walk that dies: no news"
  printf '#!/bin/bash\nexit 1\n' > "$B/koji-py"; assert_eq "" "$(source "$KOJI/bin/koji-dispatch-lib"; KOJI_BIN="$B"; koji_skills_stuck agy "$TMP")" "no Python: no news"
}

test_a_missing_codex_is_said_before_any_skill_is_opened() {
  local rc=0 H="$TMP/skillhome3"; mkdir -p "$H/.agents/skills/x"; mkfifo "$H/.agents/skills/x/SKILL.md"
  printf 'P\n' | env PATH="$(_clean_sys_path)" HOME="$H" "$EXEC" 60 high "$KOJI" > /dev/null 2> "$TMP/err" || rc=$?
  assert_exit 75 "$rc"; assert_contains "codex is not on PATH" "$(cat "$TMP/err")"
}
