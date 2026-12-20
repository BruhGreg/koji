#!/usr/bin/env bash
# tests/cases/claude-dispatch.sh — koji-claude-exec, the Claude CLI adapter
# (Claude as an outside voice; 0.16.0). tests/fixtures/fake-claude plays one
# stream-json scenario on a PATH with no real claude, so the argv, the guards,
# the exit codes and the reply are asserted without a call.

CL_EXEC="$KOJI/bin/koji-claude-exec"
OUT_EXEC="$KOJI/bin/koji-outside-exec"
CLASSIFY="$KOJI/bin/koji-codex-classify"

unset CODEX_THREAD_ID CODEX_SANDBOX ANTIGRAVITY_CONVERSATION_ID ANTIGRAVITY_TRAJECTORY_ID \
  KOJI_CLAUDE_MODEL CLAUDECODE CLAUDE_CODE_SESSION_ID
export KOJI_STATE_DIR="$TMP/state"

_setup() {
  rm -rf "$TMP/fake" "$TMP/rec" "$TMP/state" "$TMP/run" "$TMP/repo"
  mkdir -p "$TMP/fake" "$TMP/rec" "$TMP/state" "$TMP/run" "$TMP/repo"
  cp "$KOJI/tests/fixtures/fake-claude" "$TMP/fake/claude"; chmod +x "$TMP/fake/claude"
  export FAKE_CLAUDE_DIR="$TMP/rec"
  unset FAKE_CLAUDE_MODE FAKE_CLAUDE_MODEL FAKE_CLAUDE_REPLY
  PATH_FAKE="$TMP/fake:$(_clean_sys_path)"
  printf 'REVIEW-PROMPT-HEAD\nReview the diff.\n' > "$TMP/prompt"
}

# _run <VAR=value ...> → RC, $TMP/out, $TMP/err. A Codex lead unless the call
# says otherwise (CODEX_THREAD_ID comes first, so a later one wins).
_run() {
  RC=0
  env CODEX_THREAD_ID=t "$@" PATH="$PATH_FAKE" "$CL_EXEC" "${TIMEOUT_S:-30}" high "$TMP/repo" \
    < "$TMP/prompt" > "$TMP/out" 2> "$TMP/err" || RC=$?
}
# _run_as <VAR=value ...>: no Codex marker at all, only the given variables.
_run_as() {
  RC=0
  env "$@" PATH="$PATH_FAKE" "$CL_EXEC" 30 high "$TMP/repo" < "$TMP/prompt" > "$TMP/out" 2> "$TMP/err" || RC=$?
}
_calls() { local n; n=$(grep -c . "$TMP/rec/calls" 2>/dev/null); echo "${n:-0}"; }

test_the_test_path_has_no_real_claude() {
  if PATH="$(_clean_sys_path)" command -v claude >/dev/null 2>&1; then _fail "a real claude is on the test PATH"; else _ok; fi
}

test_the_call_has_every_flag_and_no_model() {
  _setup
  _run
  assert_exit 0 "$RC"
  local argv f; argv=$(cat "$TMP/rec/argv.txt")
  for f in "-p" "--output-format stream-json" "--verbose" "--no-session-persistence" \
           "--tools Read,Grep,Glob,WebSearch,WebFetch" "--allowedTools WebSearch,WebFetch" \
           "--permission-mode dontAsk" "--restricted" "--strict-mcp-config" \
           "--disable-slash-commands" '--settings {"disableAllHooks":true,"autoMemoryEnabled":false}' \
           "--effort high"; do
    assert_contains "$f" "$argv" "flag"
  done
  assert_not_contains "--setting-sources" "$argv" "--restricted replaces it"
  assert_not_contains "--model" "$argv" "no model unless KOJI_CLAUDE_MODEL"
  assert_not_contains "--bare" "$argv" "never --bare"
  assert_eq "$(cd "$TMP/repo" && pwd -P)" "$(cat "$TMP/rec/cwd.txt")" "runs in the project root"
}

test_a_pinned_model_is_passed() {
  _setup
  _run KOJI_CLAUDE_MODEL=claude-sonnet-5-5
  assert_contains "--model claude-sonnet-5-5" "$(cat "$TMP/rec/argv.txt")"
  _run KOJI_CLAUDE_MODEL=--evil
  assert_exit 79 "$RC" "a pin that looks like a flag"
}

test_the_prompt_has_the_boundary_the_body_and_the_clause() {
  _setup
  _run
  local s="$TMP/rec/stdin.txt"
  assert_file_contains "Read files only under the repository at $TMP/repo" "$s"
  assert_file_contains "REVIEW-PROMPT-HEAD" "$s"
  assert_file_contains "KOJI-NEEDS-TOOLS" "$s" "its own clause"
  assert_file_contains "use WebSearch and WebFetch" "$s" "the web tools are allowed"
  assert_file_not_contains "web tools are not available" "$s"
}

test_the_child_sees_no_lead_identity() {
  _setup
  _run CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=sess-9
  assert_exit 0 "$RC"
  assert_file_contains "CLAUDECODE=unset" "$TMP/rec/env.txt"
  assert_file_contains "CLAUDE_CODE_SESSION_ID=unset" "$TMP/rec/env.txt"
}

test_reply_model_and_effort_line() {
  _setup
  _run FAKE_CLAUDE_REPLY='the reply'
  assert_exit 0 "$RC"
  assert_eq "the reply" "$(cat "$TMP/out")" "the result text goes to stdout"
  assert_file_contains "koji-used: high claude-opus-5-5" "$TMP/err" "the model from init"
  _run FAKE_CLAUDE_MODEL=none
  assert_file_contains "koji-used: high claude-opus-5-5" "$TMP/err" "falls back to modelUsage"
}

test_refusals_start_nothing() {
  _setup
  local pair name
  # name|env assignments (no Codex marker; _run_as passes only these)
  for pair in "a Claude Code lead|X=1" "KOJI_ROLE=lead inherited under a Claude lead|KOJI_ROLE=lead" \
              "KOJI_LEAD_FAMILY=claude|KOJI_LEAD_FAMILY=claude" "a nested call|KOJI_OUTSIDE_DEPTH=1 CODEX_THREAD_ID=t" \
              "an unknown lead|ANTIGRAVITY_CONVERSATION_ID=undeclared"; do
    name="${pair%%|*}"
    rm -f "$TMP/rec/calls"
    # shellcheck disable=SC2086
    _run_as ${pair#*|}
    assert_exit 78 "$RC" "$name"
    assert_eq 0 "$(_calls)" "$name: claude never started"
  done
  # agy on a Claude model
  ANTIGRAVITY_CONVERSATION_ID=c1 "$KOJI/bin/koji-lead" set claude-opus-5-5 2>/dev/null
  rm -f "$TMP/rec/calls"
  _run_as ANTIGRAVITY_CONVERSATION_ID=c1
  assert_exit 78 "$RC" "agy on Claude"
  assert_eq 0 "$(_calls)" "agy on Claude: claude never started"
  # under a Codex lead an inherited KOJI_ROLE=lead is forced back to outside
  _run KOJI_ROLE=lead
  assert_exit 0 "$RC" "a Codex lead may use claude"
}

test_other_leads_may_use_it() {
  _setup
  ANTIGRAVITY_CONVERSATION_ID=c2 "$KOJI/bin/koji-lead" set gemini-4-neon 2>/dev/null
  _run_as ANTIGRAVITY_CONVERSATION_ID=c2
  assert_exit 0 "$RC" "agy on Gemini"
  ANTIGRAVITY_CONVERSATION_ID=c3 "$KOJI/bin/koji-lead" set gpt-5.5 2>/dev/null
  _run_as ANTIGRAVITY_CONVERSATION_ID=c3
  assert_exit 0 "$RC" "agy on GPT"
}

test_each_mode_maps_to_its_exit_code() {
  _setup
  local pair m want
  for pair in ok:0 empty:75 needtools:75 iserror:75 auth:75 limit:75 limit429:75 error:75 badjson:75; do
    m="${pair%%:*}"; want="${pair##*:}"
    _run FAKE_CLAUDE_MODE="$m"
    assert_exit "$want" "$RC" "$m"
  done
  TIMEOUT_S=1 _run FAKE_CLAUDE_MODE=hang
  assert_exit 124 "$RC" "hang"
}

test_a_working_claude_gets_more_time_and_a_compaction_is_noted() {
  _setup
  TIMEOUT_S=2 _run FAKE_CLAUDE_BUSY=3 FAKE_CLAUDE_COMPACT=1
  assert_exit 0 "$RC" "$(cat "$TMP/err")"; assert_eq '[]' "$(cat "$TMP/out")"
  assert_file_contains "koji-note: claude was still working at its 2s deadline, so it got more time: it ended after" "$TMP/err"
  assert_file_contains "koji-note: ⚠ claude compacted its context 1 time(s)" "$TMP/err"
  _setup
  TIMEOUT_S=2 _run FAKE_CLAUDE_BUSY=3 KOJI_HARD_DEADLINE=1
  assert_exit 124 "$RC" "a deadline the owner set is a hard limit"
}

test_failures_are_classified() {
  _setup
  local m st
  for m in limit limit429; do
    _run FAKE_CLAUDE_MODE=$m
    echo "$RC" > "$TMP/exit"
    assert_contains "quota" "$(cat "$TMP/err")" "$m: the quota line"
    assert_eq QUOTA "$("$CLASSIFY" "$TMP/out" "$TMP/err" "$TMP/exit")" "$m reads as QUOTA"
  done
  for m in auth iserror empty needtools error badjson; do
    _run FAKE_CLAUDE_MODE=$m
    echo "$RC" > "$TMP/exit"
    st=$("$CLASSIFY" "$TMP/out" "$TMP/err" "$TMP/exit")
    assert_ne QUOTA "$st" "$m is no quota"
  done
  _run FAKE_CLAUDE_MODE=auth
  assert_file_contains "not logged in" "$TMP/err"
  _run FAKE_CLAUDE_MODE=needtools
  assert_file_contains "KOJI-NEEDS-TOOLS" "$TMP/err"
  assert_eq "" "$(cat "$TMP/out")" "no reply on stdout for a skip"
}

test_a_discussion_of_limits_in_a_good_reply_is_not_a_quota() {
  _setup
  _run FAKE_CLAUDE_REPLY='Add a rate limit and return 429 on overload; the usage limit is per tenant.'
  assert_exit 0 "$RC"
  assert_contains "429" "$(cat "$TMP/out")"
}

test_bad_arguments_are_caller_errors() {
  _setup
  RC=0; printf 'p' | env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$CL_EXEC" "" high "$TMP/repo" 2>/dev/null || RC=$?
  assert_exit 79 "$RC" "empty timeout"
  RC=0; printf 'p' | env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$CL_EXEC" 30 bogus "$TMP/repo" 2>/dev/null || RC=$?
  assert_exit 79 "$RC" "bad effort"
  RC=0; env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$CL_EXEC" 30 high "$TMP/repo" < /dev/null 2>/dev/null || RC=$?
  assert_exit 79 "$RC" "empty prompt"
  assert_eq 0 "$(_calls)" "claude never started"
}

test_outside_exec_numbers_attempts_and_keeps_the_stream() {
  _setup
  local r="$TMP/run/r"
  env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$OUT_EXEC" 30 high "$TMP/repo" "$r" --expect prose --only claude < "$TMP/prompt" >/dev/null 2>&1
  env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$OUT_EXEC" 30 high "$TMP/repo" "$r" --expect prose --leg claude < "$TMP/prompt" >/dev/null 2>&1
  if [ -e "$r.1.claude.err" ] && [ -e "$r.2.claude.err" ]; then _ok; else _fail "attempts 1 and 2 were not both kept"; fi
  assert_file_contains '"type": "result"' "$r.1.claude.events" "the raw stream is the events file"
  assert_contains "claude high — ok (claude-opus-5-5)" "$(head -1 "$r")" "line 1 names claude and the model"
}

test_an_older_claude_without_restricted_keeps_the_user_settings_flag() {
  _setup
  _run FAKE_CLAUDE_NO_RESTRICTED=1
  assert_exit 0 "$RC"
  local argv; argv=$(cat "$TMP/rec/argv.txt")
  assert_contains "--setting-sources user" "$argv"
  assert_not_contains "--restricted" "$argv"
  assert_contains "--strict-mcp-config" "$argv" "every other flag stays"
  assert_eq 1 "$(_calls)" "the help probe is no call"
}

test_a_good_result_with_a_non_zero_exit_is_not_accepted() {
  _setup
  _run FAKE_CLAUDE_MODE=exit1ok
  assert_exit 75 "$RC"
  assert_contains "exited 1" "$(cat "$TMP/err")"
  assert_eq "" "$(cat "$TMP/out")" "no reply on stdout"
}

test_an_auth_failure_wins_over_quota_words() {
  _setup
  _run FAKE_CLAUDE_MODE=authlimit
  assert_exit 75 "$RC"
  assert_contains "not logged in" "$(cat "$TMP/err")"
  assert_not_contains "quota" "$(cat "$TMP/err")" "not a back-off"
  echo "$RC" > "$TMP/exit"
  assert_ne QUOTA "$("$CLASSIFY" "$TMP/out" "$TMP/err" "$TMP/exit")" "does not classify as QUOTA"
}

test_a_result_with_u2028_in_it_is_accepted() {
  _setup
  _run FAKE_CLAUDE_RAW=1 FAKE_CLAUDE_REPLY="before"$'\xe2\x80\xa8'"after"
  assert_exit 0 "$RC"
  assert_contains "after" "$(cat "$TMP/out")"
}

test_a_long_help_still_gets_restricted() {
  _setup
  _run FAKE_CLAUDE_HELP_LINES=5000
  assert_exit 0 "$RC"
  assert_contains "--restricted" "$(cat "$TMP/rec/argv.txt")" "grep ending early must not drop the flag"
  assert_not_contains "--setting-sources" "$(cat "$TMP/rec/argv.txt")"
}

test_a_failing_help_probe_is_a_skip() {
  _setup
  _run FAKE_CLAUDE_HELP_FAIL=1
  assert_exit 75 "$RC"
  assert_contains "--help failed" "$(cat "$TMP/err")"
  assert_eq 0 "$(_calls)" "no call made, no weaker flags"
}

test_401_counts_as_auth_only_in_an_http_context() {
  _setup
  _run FAKE_CLAUDE_MODE=rate401
  assert_exit 75 "$RC"
  assert_not_contains "not logged in" "$(cat "$TMP/err")" "a number of seconds is no auth failure"
  assert_contains "quota" "$(cat "$TMP/err")"
  _run FAKE_CLAUDE_MODE=unauth401
  assert_exit 75 "$RC"
  assert_contains "not logged in" "$(cat "$TMP/err")"
}

test_a_proxy_url_holding_401_is_no_auth_failure() {
  _setup
  _run FAKE_CLAUDE_MODE=proxy429
  assert_exit 75 "$RC"
  assert_not_contains "not logged in" "$(cat "$TMP/err")" "a /401/ path segment is no auth failure"
  assert_contains "quota" "$(cat "$TMP/err")"
}
