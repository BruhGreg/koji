#!/usr/bin/env bash
# tests/cases/agy-dispatch.sh — koji-agy-exec, the agy (Antigravity CLI) adapter.
#
# tests/fixtures/fake-agy answers the free lookups and plays one stream-json
# scenario, so the adapter's contract is asserted without a real call: exit 0
# only for a real reply, 75 for every kind of "agy gave nothing usable", the
# model rule, the effort clamp, the bypass flags, and the tree fingerprint.

AGY_EXEC="$KOJI/bin/koji-agy-exec"
CLASSIFY="$KOJI/bin/koji-codex-classify"

# Harness markers would make every call here return 78 before the fake runs.
unset CODEX_THREAD_ID CODEX_SANDBOX ANTIGRAVITY_CONVERSATION_ID ANTIGRAVITY_TRAJECTORY_ID
export KOJI_STATE_DIR="$TMP/state"   # never read the user's real koji config
# A temp HOME for every test: koji_forget_session removes $HOME/.gemini/antigravity-cli/brain/<id>, never a real one.
export HOME="$TMP/home"; mkdir -p "$HOME"

_setup() {
  rm -f "$TMP/state/config.yaml"   # bypass off unless a test opts in (_bypass_on)
  mkdir -p "$TMP/fake" "$TMP/rec"
  cp "$KOJI/tests/fixtures/fake-agy" "$TMP/fake/agy"; chmod +x "$TMP/fake/agy"
  rm -rf "$TMP/repo"; mkdir -p "$TMP/repo"
  ( cd "$TMP/repo" && git init -q && printf 'original\n' > existing.txt && git add . \
      && git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm init )
  rm -f "$TMP/rec/"*
  rm -rf "$TMP/att"; mkdir -p "$TMP/att"   # KOJI_ATTEMPT_EVENTS files, as koji-outside-exec names them
  export FAKE_AGY_DIR="$TMP/rec"
  unset FAKE_AGY_MODE FAKE_AGY_MODEL FAKE_AGY_EFFORTS FAKE_AGY_USAGE FAKE_AGY_USAGE_3P FAKE_AGY_LOOKUP_FAIL FAKE_AGY_REPLY \
    FAKE_AGY_LOOKUP_FAIL_ONCE FAKE_AGY_LOOKUP_SLOW FAKE_AGY_NET_ERR FAKE_AGY_NET_TOOL FAKE_AGY_NET_DENIED FAKE_AGY_ON_EFFORT FAKE_AGY_CONV FAKE_AGY_CLEAN_FAIL
  PATH_FAKE="$TMP/fake:$(_clean_sys_path)"
  printf 'REVIEW-PROMPT-HEAD\nReview the diff.\nREVIEW-PROMPT-TAIL\n' > "$TMP/prompt"
}

_run() {   # _run <effort> [VAR=value ...]  →  RC, $TMP/out, $TMP/err
  local eff="$1"; shift
  RC=0
  env "$@" PATH="$PATH_FAKE" "$AGY_EXEC" "${TIMEOUT_S:-30}" "$eff" "$TMP/repo" \
    < "$TMP/prompt" > "$TMP/out" 2> "$TMP/err" || RC=$?
}

_classify() {   # the state a collection site would see for the last _run
  echo "$RC" > "$TMP/exit"
  "$CLASSIFY" "$TMP/out" "$TMP/err" "$TMP/exit" "$@"
}

_lookups() {   # _lookups <model|effort|usage> — how many of those lookups the fake answered or failed
  local n; n=$(grep -c "^$1\$" "$TMP/rec/lookups" 2>/dev/null); echo "${n:-0}"
}
_calls() {   # how many main (stream) calls agy got
  local n; n=$(grep -c . "$TMP/rec/stream.calls" 2>/dev/null); echo "${n:-0}"
}

test_the_test_path_has_no_real_cli() {
  # Every assertion below depends on the FAKE agy answering. A real agy or codex
  # on this PATH would make the suite spend real calls and pass for the wrong reason.
  if PATH="$(_clean_sys_path)" command -v agy >/dev/null 2>&1 || PATH="$(_clean_sys_path)" command -v codex >/dev/null 2>&1; then
    _fail "a real agy/codex is on the system test PATH — the fakes cannot be trusted"
  else _ok; fi
}

# --- the happy path -------------------------------------------------------------
test_a_real_reply_passes_through() {
  _setup
  _run xhigh FAKE_AGY_REPLY='[{"severity":"low"}]'
  assert_exit 0 "$RC" "success"
  assert_eq '[{"severity":"low"}]' "$(cat "$TMP/out")" "stdout is exactly the response"
}

test_stream_flags_bypass_and_deny_rules() {
  _setup; _bypass_on
  _run high
  local argv; argv=$(cat "$TMP/rec/stream.argv")
  assert_contains "--input-format stream-json" "$argv" "stdin is stream-json"
  assert_contains "--output-format stream-json" "$argv" "stdout is stream-json"
  assert_contains "--dangerously-skip-permissions" "$argv" "bypass, the user's choice"
  assert_contains "--disable-slash-commands" "$argv" "a prompt can never run a slash command"
  assert_contains "--model gemini-4-neon " "$argv" "the BASE model is pinned (no effort suffix)"
  # The deny rules are one argv JSON object; parse it rather than grep it.
  local deny
  deny=$(python3 -c 'import json,re,sys
a = open(sys.argv[1]).read()
m = re.search(r"--settings (\{.*\}) --disable-slash-commands", a)
d = json.loads(m.group(1))["permissions"]["deny"]
print(" ".join(r for r in d if r in ("write_file(/)", "command(sh)", "command(bash)", "command(python3)", "command(gh)", "execute_url(*)", "mcp(*)")))' "$TMP/rec/stream.argv" 2>/dev/null)
  assert_eq "write_file(/) execute_url(*) mcp(*) command(sh) command(bash) command(python3) command(gh)" "$deny" "core deny rules present and valid JSON"
  assert_eq "$(cd "$TMP/repo" && pwd -P)" "$(cat "$TMP/rec/stream.cwd")" "agy runs in the project root"
}

test_prompt_is_one_ndjson_line_boundary_first_clause_last() {
  _setup
  _run xhigh
  local lines; lines=$(wc -l < "$TMP/rec/stream.stdin" | tr -d ' ')
  assert_eq 1 "$lines" "exactly one NDJSON message"
  python3 -c 'import json,sys
m = json.loads(open(sys.argv[1]).read())
assert m["event"] == "user"
t = m["message"]["content"]
b, h, c = t.find("filesystem scope"), t.find("REVIEW-PROMPT-HEAD"), t.find("Do not modify the repository")
assert 0 <= b < h < c, (b, h, c)
assert "REVIEW-PROMPT-TAIL" in t
# Task-neutral: the wrapper also carries votes and debate positions, so the
# clause must not say the task is a review; it says only what is blocked.
assert "REVIEWER" not in t and "review text" not in t
assert "Shell commands and web tools are not available in this session" in t   # bypass off: the default
assert "Reply with only the output the task above asks for" in t' "$TMP/rec/stream.stdin" && _ok || _fail "boundary → prompt → task-neutral guard clause"
}

test_a_large_prompt_arrives_intact() {
  _setup
  { printf 'BIG-HEAD\n'; printf 'x%.0s' $(seq 1 150000); printf '\nBIG-TAIL\n'; } > "$TMP/prompt"
  _run xhigh
  assert_exit 0 "$RC" "150 KB prompt"
  python3 -c 'import json,sys
t = json.loads(open(sys.argv[1]).read())["message"]["content"]
assert "BIG-HEAD" in t and "BIG-TAIL" in t and t.count("x") >= 150000' "$TMP/rec/stream.stdin" \
    && _ok || _fail "the whole prompt reached agy"
}

test_a_banner_line_before_the_stream_is_skipped() {
  _setup
  _run xhigh FAKE_AGY_MODE=banner
  assert_exit 0 "$RC" "non-JSON update notice on stdout"
  assert_eq "[]" "$(cat "$TMP/out")" "reply still found"
}

# --- effort clamp ---------------------------------------------------------------
test_max_clamps_to_xhigh_with_a_note() {
  _setup
  _run max
  assert_contains "--effort xhigh" "$(cat "$TMP/rec/stream.argv")" "max → xhigh on Neon"
  assert_file_contains "koji-note: agy runs gemini-4-neon at xhigh — max is not offered" "$TMP/err"
  assert_file_contains "koji-used: xhigh gemini-4-neon" "$TMP/err"
}

test_an_offered_effort_is_silent() {
  _setup
  _run high
  assert_contains "--effort high" "$(cat "$TMP/rec/stream.argv")" "high stays high"
  assert_file_not_contains "is not offered" "$TMP/err" "no note when nothing was clamped"
}

test_models_without_xhigh_clamp_to_high() {
  _setup
  _run max FAKE_AGY_MODEL=gemini-4-carbon-high FAKE_AGY_EFFORTS=low,medium,high
  assert_contains "--model gemini-4-carbon --effort high" "$(cat "$TMP/rec/stream.argv")" "max → high on Carbon"
}

test_a_failed_effort_lookup_never_fails_the_run() {
  _setup
  _run max FAKE_AGY_LOOKUP_FAIL=effort
  assert_exit 0 "$RC" "the run still happens"
  assert_not_contains "--effort" "$(cat "$TMP/rec/stream.argv")" "no --effort at all, not an empty one"
  assert_file_contains "default effort" "$TMP/err"
  assert_eq 1 "$(_lookups effort)" "only /model is tried twice"
}

# --- the model rule: the outside voice is never Claude ----------------------------
test_non_gemini_models_are_refused_before_any_stream() {
  _setup
  local m
  for m in claude-opus-5-5-high claude-sonnet-5-5-medium gpt-oss-120b-medium gemini-pro-orchestrator-neon; do
    rm -f "$TMP/rec/stream.argv"
    _run xhigh FAKE_AGY_MODEL="$m"
    assert_exit 75 "$RC" "$m refused"
    if [ -f "$TMP/rec/stream.argv" ]; then _fail "$m: a stream run was started"; else _ok; fi
  done
}

test_a_failed_model_lookup_skips_agy() {
  _setup
  _run xhigh FAKE_AGY_LOOKUP_FAIL=model
  assert_exit 75 "$RC" "never run unpinned"
  if [ -f "$TMP/rec/stream.argv" ]; then _fail "a stream run was started without a model"; else _ok; fi
  assert_eq 2 "$(_lookups model)" "the /model lookup is tried twice"
  assert_file_contains "koji-agy-exec: agy /model lookup failed — no call made" "$TMP/err" "a failure that is no timeout keeps its wording"
}

test_a_slow_model_lookup_is_named_as_a_timeout() {
  _setup
  _run xhigh KOJI_AGY_LOOKUP_CAP=1 FAKE_AGY_LOOKUP_SLOW=model
  assert_exit 75 "$RC" "75, not 124: a 124 would set koji-outside-exec's timeout breaker"
  assert_file_contains "koji-note: agy skipped — agy's /model lookup took longer than 1s (tried twice)" "$TMP/err"
  assert_file_contains "koji-agy-exec: agy /model lookup timed out after 1s" "$TMP/err"
  assert_eq 2 "$(_lookups model)" "tried twice"
  if [ -f "$TMP/rec/stream.argv" ]; then _fail "a stream run was started without a model"; else _ok; fi
}

test_a_model_lookup_that_fails_once_is_tried_again() {
  _setup
  _run xhigh FAKE_AGY_LOOKUP_FAIL_ONCE=model
  assert_exit 0 "$RC" "the second lookup answered"
  assert_eq 2 "$(_lookups model)"
  assert_contains "--model gemini-4-neon " "$(cat "$TMP/rec/stream.argv")" "the model is pinned from the second lookup"
}

# --- nothing usable is never a reply ------------------------------------------------
test_an_empty_reply_is_75_and_classifies_as_error() {
  _setup
  _run xhigh FAKE_AGY_MODE=empty
  assert_exit 75 "$RC" "SUCCESS + empty response (antigravity-cli#650)"
  assert_eq ERROR "$(_classify --json-out "$TMP/j")" "an empty reply is not EMPTY → [] → PASS"
  assert_file_contains "denied: command" "$TMP/err"
}

test_a_quota_error_is_visible_to_the_classifier() {
  _setup
  _run xhigh FAKE_AGY_MODE=quota
  assert_exit 75 "$RC" "agy exit 1 becomes 75"
  assert_eq QUOTA "$(_classify --json-out "$TMP/j")" "RESOURCE_EXHAUSTED in result.error reaches stderr"
}

test_usage_at_zero_names_the_window_and_reads_as_quota() {
  _setup
  _run xhigh FAKE_AGY_MODE=error FAKE_AGY_USAGE=0
  assert_file_contains "agy quota exhausted (5h window" "$TMP/err"
  assert_eq QUOTA "$(_classify --json-out "$TMP/j")" "empty bucket → QUOTA"
  _run xhigh FAKE_AGY_MODE=error FAKE_AGY_USAGE=0.5
  assert_eq ERROR "$(_classify --json-out "$TMP/j")" "an auth error with quota left stays ERROR"
}

test_no_result_event_is_75() {
  _setup
  _run xhigh FAKE_AGY_MODE=noresult
  assert_exit 75 "$RC" "a stream that never finished"
}

test_a_hang_is_a_timeout() {
  _setup
  TIMEOUT_S=2 _run xhigh FAKE_AGY_MODE=hang
  assert_exit 124 "$RC" "koji-timeout bounds agy"
  # Slow or stuck? The note says when the output last changed, and only a note carries numbers.
  grep -Eq '^koji-note: agy was cut off after 1 events; its output last changed [0-2]s before that$' "$TMP/err" && _ok \
    || _fail "no timeout note: $(cat "$TMP/err")"
  assert_ne QUOTA "$(_classify --json-out "$TMP/j")" "a timeout note is never a quota"
  _setup
  TIMEOUT_S=1 _run xhigh FAKE_AGY_MODE=silent
  assert_exit 124 "$RC"
  assert_file_contains "koji-note: agy gave no output before the deadline" "$TMP/err"
}

test_a_working_agy_gets_more_time_and_a_compaction_is_noted() {
  _setup
  TIMEOUT_S=2 _run xhigh FAKE_AGY_BUSY=3 FAKE_AGY_COMPACT=2 FAKE_AGY_REPLY='[]'
  assert_exit 0 "$RC" "$(cat "$TMP/err")"
  assert_eq '[]' "$(cat "$TMP/out")" "the reply of the extra time is used"
  assert_file_contains "koji-note: agy was still working at its 2s deadline, so it got more time: it ended after" "$TMP/err"
  assert_file_contains "koji-note: ⚠ agy compacted its context 2 time(s)" "$TMP/err"
  assert_file_not_contains "koji-timeout:" "$TMP/err" "the supervisor's own line is no error text"
  _setup
  TIMEOUT_S=2 _run xhigh FAKE_AGY_BUSY=3 KOJI_HARD_DEADLINE=1
  assert_exit 124 "$RC" "a deadline the owner set is a hard limit"
  _setup
  _run xhigh
  assert_file_not_contains "compacted" "$TMP/err"; assert_file_not_contains "still working" "$TMP/err"
}

test_notes_never_mention_quota_without_a_quota() {
  # A note that merely says "quota" would turn a timeout into a 5-hour back-off.
  _setup
  _run max FAKE_AGY_LOOKUP_FAIL=effort
  assert_file_not_contains "quota" "$TMP/err" "clamp/lookup notes are quota-free"
}

# --- the saved conversation is deleted after a usable reply -----------------------
test_a_reply_deletes_its_one_conversation() {
  _setup
  _run xhigh
  assert_exit 0 "$RC" "answered"
  assert_eq "conversations clean --yes aaaaaaaa-0000-4000-8000-000000000001" "$(cat "$TMP/rec/clean.log")" "one clean, with --yes"
  assert_file_contains "koji-note: session deleted" "$TMP/err"
  assert_eq OK "$(_classify --json-out "$TMP/j")" "a success with a note line is OK"
}

test_no_conversation_is_deleted_without_a_usable_reply() {
  local m
  for m in error empty quota noresult hang; do
    _setup
    TIMEOUT_S=2 _run xhigh FAKE_AGY_MODE="$m"
    if [ -f "$TMP/rec/clean.log" ]; then _fail "agy $m: a conversation was deleted"; else _ok; fi
  done
}

test_after_a_retry_only_the_usable_tries_conversation_goes() {
  _setup
  TIMEOUT_S=300 _run xhigh FAKE_AGY_MODE=neterr-once
  assert_exit 0 "$RC" "the fresh call answered"
  assert_eq "conversations clean --yes aaaaaaaa-0000-4000-8000-000000000002" "$(cat "$TMP/rec/clean.log")" "the second try's id only"
}

test_a_failing_clean_keeps_exit_0_and_notes_it() {
  _setup
  _run xhigh FAKE_AGY_CLEAN_FAIL=1
  assert_exit 0 "$RC" "still ok"
  assert_file_contains "koji-note: kept: aaaaaaaa-0000-4000-8000-000000000001 (delete failed)" "$TMP/err"
}

test_a_clean_also_removes_the_brain_folder() {
  local b="$TMP/bhome/.gemini/antigravity-cli/brain" id=aaaaaaaa-0000-4000-8000-000000000001
  _setup; rm -rf "$TMP/bhome"; mkdir -p "$b/$id" "$b/other"; echo t > "$b/$id/log.txt"; echo t > "$b/other/log.txt"
  _run xhigh HOME="$TMP/bhome"
  assert_exit 0 "$RC"
  assert_file_contains "koji-note: session deleted" "$TMP/err"
  [ -e "$b/$id" ] && _fail "the brain folder stayed" || _ok
  [ -e "$b/other/log.txt" ] && _ok || _fail "another folder was touched"
}

test_a_failed_clean_keeps_the_brain_folder() {
  local b="$TMP/bhome/.gemini/antigravity-cli/brain" id=aaaaaaaa-0000-4000-8000-000000000001
  _setup; rm -rf "$TMP/bhome"; mkdir -p "$b/$id"; echo t > "$b/$id/log.txt"
  _run xhigh HOME="$TMP/bhome" FAKE_AGY_CLEAN_FAIL=1
  assert_exit 0 "$RC"
  assert_file_contains "(delete failed)" "$TMP/err"
  [ -e "$b/$id/log.txt" ] && _ok || _fail "the brain folder was removed after a failed clean"
}

test_the_tests_run_under_a_temp_home() {
  case "$HOME" in "$TMP"/*) _ok ;; *) _fail "HOME is not under the test TMP: $HOME" ;; esac
}

test_an_unremovable_brain_folder_is_named_in_the_note() {
  local b="$TMP/bhome/.gemini/antigravity-cli/brain" id=aaaaaaaa-0000-4000-8000-000000000001
  _setup; rm -rf "$TMP/bhome"; mkdir -p "$b/$id"; echo t > "$b/$id/log.txt"
  chmod 555 "$b/$id" "$b"   # read-only folder and parent: nothing can be unlinked
  _run xhigh HOME="$TMP/bhome"
  chmod 755 "$b" "$b/$id"
  assert_exit 0 "$RC"
  assert_file_contains "koji-note: session deleted; transcript kept: $b/$id" "$TMP/err"
  [ -e "$b/$id/log.txt" ] && _ok || _fail "the folder went despite the read-only parent"
}

test_a_symlinked_brain_folder_is_left_alone() {
  local b="$TMP/bhome/.gemini/antigravity-cli/brain" id=aaaaaaaa-0000-4000-8000-000000000001
  _setup; rm -rf "$TMP/bhome" "$TMP/elsewhere"; mkdir -p "$b" "$TMP/elsewhere"; echo t > "$TMP/elsewhere/keep.txt"
  ln -s "$TMP/elsewhere" "$b/$id"
  _run xhigh HOME="$TMP/bhome"
  assert_exit 0 "$RC"
  [ -L "$b/$id" ] && [ -e "$TMP/elsewhere/keep.txt" ] && _ok || _fail "a symlinked brain folder was followed or removed"
}

test_a_malformed_or_lead_id_is_never_cleaned() {
  local v
  for v in FAKE_AGY_CONV=not-a-uuid FAKE_AGY_CONV=cccccccc-0000-4000-8000-000000000009; do
    _setup
    _run xhigh "$v" CODEX_THREAD_ID=cccccccc-0000-4000-8000-000000000009
    assert_exit 0 "$RC" "ok with $v"
    if [ -f "$TMP/rec/clean.log" ]; then _fail "a clean ran with $v"; else _ok; fi
  done
}

# --- one fresh call on a transient network error; the stream kept by the record -----
# A fresh call needs at least 120 s of the deadline left, so these runs pass 300.
test_a_network_error_gets_one_fresh_call() {
  _setup
  TIMEOUT_S=300 _run xhigh FAKE_AGY_MODE=neterr-once KOJI_ATTEMPT_EVENTS="$TMP/att/x.1.agy.events"
  assert_exit 0 "$RC" "the fresh call answered"
  assert_eq "[]" "$(cat "$TMP/out")" "stdout is the fresh call's reply"
  assert_eq 2 "$(_calls)" "two main calls"
  assert_file_contains "koji-note: agy hit a transient network error — one fresh call" "$TMP/err"
  assert_file_contains "network issue" "$TMP/att/x.1.agy.try1.events" "the first try's stream is kept"
  assert_file_contains "dial tcp" "$TMP/att/x.1.agy.try1.stderr" "and its raw stderr"
  assert_file_contains '"SUCCESS"' "$TMP/att/x.1.agy.events" "the fresh call has its own stream"
  assert_file_not_contains "network issue" "$TMP/att/x.1.agy.events" "nothing of the first try in it"
}

test_a_network_error_every_time_stops_after_two_calls() {
  _setup
  TIMEOUT_S=300 _run xhigh FAKE_AGY_MODE=neterr
  assert_exit 75 "$RC"
  assert_eq 2 "$(_calls)" "exactly one fresh call"
  assert_file_contains "koji-agy-exec: agy error: There was a network issue" "$TMP/err" "the fresh call's failure is reported"
  assert_eq ERROR "$(_classify --json-out "$TMP/j")" "a network error is not a quota"
}

test_a_network_error_with_too_little_time_left_is_not_retried() {
  _setup
  TIMEOUT_S=60 _run xhigh FAKE_AGY_MODE=neterr
  assert_exit 75 "$RC"
  assert_eq 1 "$(_calls)" "under 120 s left: no fresh call"
  assert_file_not_contains "one fresh call" "$TMP/err"
}

test_a_401_inside_an_ipv6_address_still_gets_a_fresh_call() {
  _setup
  TIMEOUT_S=300 _run xhigh FAKE_AGY_MODE=neterr-once FAKE_AGY_NET_ERR='rpc error: dial tcp [2001:4860:401:403::]:443: i/o timeout'
  assert_exit 0 "$RC" "an IPv6 block is not an HTTP status"
  assert_eq 2 "$(_calls)"
}

test_an_auth_or_quota_error_is_never_retried() {
  # Each text also carries agy's network wording (result.error): the auth or
  # quota marker is what stops the fresh call.
  local e
  for e in 'status 401 Unauthorized' 'rpc error: code 403' 'HTTP 403 Forbidden' 'PERMISSION_DENIED: verify your account' \
           'rpc error: UNAUTHENTICATED' 'RESOURCE_EXHAUSTED: you have exhausted your capacity' \
           'HTTP Too Many Requests' 'usage limit reached' 'status:403' '{"code": 401}'; do
    _setup
    TIMEOUT_S=300 _run xhigh FAKE_AGY_MODE=neterr FAKE_AGY_NET_ERR="$e"
    assert_eq 1 "$(_calls)" "$e: one main call"
  done
  _setup
  TIMEOUT_S=300 _run xhigh FAKE_AGY_MODE=quota
  assert_exit 75 "$RC"
  assert_eq 1 "$(_calls)" "a quota error: one main call"
}

test_a_network_error_after_a_denied_action_is_not_retried() {
  _setup
  TIMEOUT_S=300 _run xhigh FAKE_AGY_MODE=neterr FAKE_AGY_NET_DENIED='[{"action":"command","display_name":"Bash"}]'
  assert_exit 75 "$RC"
  assert_eq 1 "$(_calls)" "a denied action: no fresh call"
  assert_file_contains "denied: command" "$TMP/err"
}

test_with_bypass_a_used_tool_does_not_stop_the_fresh_call() {
  _setup; _bypass_on
  TIMEOUT_S=300 _run xhigh FAKE_AGY_MODE=neterr-once FAKE_AGY_NET_TOOL=run_command
  assert_exit 0 "$RC" "under bypass a shell step is normal"
  assert_eq 2 "$(_calls)"
}

test_without_bypass_a_used_tool_is_never_retried() {
  _setup
  TIMEOUT_S=300 _run xhigh FAKE_AGY_MODE=neterr-once FAKE_AGY_NET_TOOL=run_command
  assert_exit 75 "$RC" "the try is discarded before any fresh call"
  assert_eq 1 "$(_calls)"
  assert_file_contains "agy used run_command although bypass is off" "$TMP/err"
}

test_a_timeout_keeps_the_stream_and_stderr() {
  _setup
  TIMEOUT_S=1 _run xhigh FAKE_AGY_MODE=hang KOJI_ATTEMPT_EVENTS="$TMP/att/x.1.agy.events"
  assert_exit 124 "$RC"
  assert_file_contains '"event":"init"' "$TMP/att/x.1.agy.events" "what agy wrote before the kill is kept"
  assert_file_contains "fake agy: still working" "$TMP/att/x.1.agy.stderr"
}

test_an_unwritable_attempt_path_falls_back_to_the_work_dir() {
  _setup
  _run xhigh KOJI_ATTEMPT_EVENTS=/nonexistent-koji-agy/x.1.agy.events
  assert_exit 0 "$RC" "the reply still comes through"
}

# --- tree check ---------------------------------------------------------------------
# koji-outside-exec fingerprints every provider's attempt (its tests are in
# outside-dispatch.sh). The adapter itself does not, so an agy attempt gets one
# note, not two.
test_the_adapter_itself_prints_no_tree_note() {
  _setup
  _run xhigh FAKE_AGY_MODE=write
  assert_exit 0 "$RC" "the reply is kept"
  assert_file_not_contains "working tree changed" "$TMP/err"
}

# --- front door -------------------------------------------------------------------------
test_a_nested_review_or_an_undeclared_agy_lead_stops_it_before_any_lookup() {
  _setup
  local v
  for v in KOJI_OUTSIDE_DEPTH ANTIGRAVITY_CONVERSATION_ID ANTIGRAVITY_TRAJECTORY_ID; do
    rm -f "$TMP/rec/"*
    _run xhigh "$v=1" KOJI_STATE_DIR="$TMP/lead-state"
    assert_exit 78 "$RC" "$v"
    if [ -n "$(ls "$TMP/rec")" ]; then _fail "$v: agy was started"; else _ok; fi
  done
}

test_an_agy_lead_can_never_use_agy_as_its_outside_voice() {
  # 0.16: each CLI serves one family and an outside voice is never the lead's CLI.
  _setup
  local f
  for f in gemini-4-neon claude-opus-5-5 gpt-5.5; do
    ANTIGRAVITY_CONVERSATION_ID="c-$f" KOJI_STATE_DIR="$TMP/lead-state" "$KOJI/bin/koji-lead" set "$f" 2>/dev/null
    rm -f "$TMP/rec/"*
    _run xhigh ANTIGRAVITY_CONVERSATION_ID="c-$f" KOJI_STATE_DIR="$TMP/lead-state"
    assert_exit 78 "$RC" "agy lead on $f"
    assert_file_contains "lead CLI" "$TMP/err"
    if [ -n "$(ls "$TMP/rec")" ]; then _fail "$f: agy was started"; else _ok; fi
  done
}

test_a_claude_model_is_not_an_outside_voice_under_a_codex_lead() {
  # 0.16: agy's Claude lane moved to the claude CLI.
  _setup
  rm -f "$TMP/rec/stream.argv"
  _run xhigh CODEX_THREAD_ID=t FAKE_AGY_MODEL=claude-opus-5-5-high
  assert_exit 75 "$RC"
  assert_file_contains "Claude model" "$TMP/err"
  if [ -f "$TMP/rec/stream.argv" ]; then _fail "a stream run was started"; else _ok; fi
  _run xhigh CODEX_THREAD_ID=t KOJI_AGY_MODEL=claude-opus-5-5
  assert_exit 75 "$RC" "a Claude pin"
  assert_file_contains "pick a Gemini model with KOJI_AGY_MODEL" "$TMP/err"
}

test_a_codex_lead_may_use_agy() {
  # 0.15.0: a Codex marker no longer stops agy — Gemini is another family.
  _setup
  local v
  for v in CODEX_SANDBOX CODEX_THREAD_ID; do
    _run xhigh "$v=1" KOJI_STATE_DIR="$TMP/lead-state"
    assert_exit 0 "$RC" "$v"
  done
}

test_a_lost_stdin_redirect_fails_instead_of_stalling() {
  _setup
  mkfifo "$TMP/never" 2>/dev/null || true
  exec 9<> "$TMP/never"
  RC=0
  env PATH="$PATH_FAKE" KOJI_BUF_CAP=2 "$AGY_EXEC" 30 xhigh "$TMP/repo" <&9 >/dev/null 2>&1 || RC=$?
  exec 9>&-
  assert_exit 79 "$RC" "an unbounded stdin is a caller error"
}

test_an_unusable_tmpdir_degrades() {
  _setup
  RC=0
  env PATH="$PATH_FAKE" TMPDIR=/nonexistent-koji-agy "$AGY_EXEC" 30 xhigh "$TMP/repo" \
    < "$TMP/prompt" >/dev/null 2>&1 || RC=$?
  assert_exit 125 "$RC" "environment, not caller"
}

test_bad_arguments_are_caller_errors() {
  _setup
  RC=0; env PATH="$PATH_FAKE" "$AGY_EXEC" "" xhigh "$TMP/repo" < "$TMP/prompt" >/dev/null 2>&1 || RC=$?
  assert_exit 79 "$RC" "empty TIMEOUT"
  RC=0; env PATH="$PATH_FAKE" "$AGY_EXEC" 30 medium "$TMP/repo" < "$TMP/prompt" >/dev/null 2>&1 || RC=$?
  assert_exit 79 "$RC" "effort outside max|xhigh|high"
}

# --- fix round: size, lookups, clamp, quota, deny list ---------------------------
test_a_prompt_over_the_cap_goes_by_file() {
  # agy cuts one prompt at ~190 KB. Over koji's cap the whole task goes into a
  # file in the repository's .git directory, and agy gets a short pointer.
  _setup
  python3 -c 'print("HEAD\n" + "x" * 5000)' > "$TMP/prompt"
  _run xhigh KOJI_AGY_MAX_PROMPT=2000 FAKE_AGY_REPLY='[]'
  assert_exit 0 "$RC" "agy answered from the file"
  assert_file_contains "It is in the file" "$TMP/rec/stream.stdin" "the stream prompt points at the file"
  [ "$(wc -c < "$TMP/rec/stream.stdin" | tr -d ' ')" -lt 3000 ] && _ok || _fail "the stream prompt is short"
  cmp -s "$TMP/prompt" "$TMP/rec/task.copy" && _ok || _fail "the task file is exactly the caller's prompt"
  case "$(cat "$TMP/rec/task.path")" in "$TMP/repo/.git/koji-agy."*/task.md) _ok ;; *) _fail "the task file is not in the repository's .git directory: $(cat "$TMP/rec/task.path")" ;; esac
  [ -z "$(find "$TMP/repo/.git" -maxdepth 1 -name 'koji-agy.*' 2>/dev/null)" ] && _ok || _fail "the task dir was not removed"
  assert_file_contains "koji-note: agy reads this" "$TMP/err"
  assert_eq "" "$(git -C "$TMP/repo" status --porcelain)" "git status never sees it"
  # request-review guards .git: without an allow rule, headless agy denies
  # itself the read and answers nothing (seen live on a 435 KB review).
  assert_eq "['read_file($(cat "$TMP/rec/task.path"))']" \
    "$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["permissions"].get("allow"))' "$(_settings)")" \
    "one allow rule, for the task file only"
}

test_bypass_needs_no_allow_rule_for_the_task_file() {
  _setup; _bypass_on
  python3 -c 'print("HEAD\n" + "x" * 5000)' > "$TMP/prompt"
  _run xhigh KOJI_AGY_MAX_PROMPT=2000 FAKE_AGY_REPLY='[]'
  assert_exit 0 "$RC"
  assert_eq "None" "$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["permissions"].get("allow"))' "$(_settings)")" \
    "bypass approves every tool: no allow list"
}

test_a_linked_worktree_hands_over_through_its_own_git_directory() {
  # Its .git is a FILE: the task file goes outside the workspace, so without
  # bypass the allow rule must name exactly that file.
  local bypass gd
  for bypass in off on; do
    _setup; [ "$bypass" = off ] || _bypass_on
    rm -rf "$TMP/wt"; git -C "$TMP/repo" worktree add -q "$TMP/wt" 2>/dev/null
    gd=$(git -C "$TMP/wt" rev-parse --absolute-git-dir); gd=$(cd "$gd" && pwd -P)
    python3 -c 'print("HEAD\n" + "x" * 5000)' > "$TMP/prompt"
    RC=0
    env KOJI_AGY_MAX_PROMPT=2000 FAKE_AGY_REPLY='[]' PATH="$PATH_FAKE" "$AGY_EXEC" 30 xhigh "$TMP/wt" \
      < "$TMP/prompt" > "$TMP/out" 2> "$TMP/err" || RC=$?
    assert_exit 0 "$RC" "bypass $bypass: $(cat "$TMP/err")"
    case "$(cat "$TMP/rec/task.path" 2>/dev/null)" in "$gd/koji-agy."*/task.md) _ok ;; *) _fail "bypass $bypass: not in the worktree's git directory: $(cat "$TMP/rec/task.path")" ;; esac
    cmp -s "$TMP/prompt" "$TMP/rec/task.copy" && _ok || _fail "bypass $bypass: the whole prompt is in the file"
    [ -z "$(find "$gd" -maxdepth 1 -name 'koji-agy.*')" ] && _ok || _fail "bypass $bypass: the task folder was not removed"
    if [ "$bypass" = off ]; then
      assert_eq "['read_file($(cat "$TMP/rec/task.path"))']" \
        "$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["permissions"].get("allow"))' "$(_settings)")" "one allow rule, for that file"
    fi
  done
}

test_no_git_directory_means_no_file_handover() {
  # No .git at all: agy is skipped, the next provider answers. The plain line
  # carries no number (a size like 164290 must never read as an HTTP 429).
  _setup
  rm -rf "$TMP/plain"; mkdir -p "$TMP/plain"
  python3 -c 'print("HEAD\n" + "x" * 5000)' > "$TMP/prompt"
  RC=0
  env KOJI_AGY_MAX_PROMPT=2000 PATH="$PATH_FAKE" "$AGY_EXEC" 30 xhigh "$TMP/plain" \
    < "$TMP/prompt" > "$TMP/out" 2> "$TMP/err" || RC=$?
  assert_exit 75 "$RC" "no .git directory"
  assert_file_contains "koji cannot write it into a git directory" "$TMP/err"
  if [ -f "$TMP/rec/stream.argv" ]; then _fail "agy was called"; else _ok; fi
  grep -v '^koji-note:' "$TMP/err" | grep -q '[0-9]' && _fail "a plain stderr line carries a number" || _ok
  assert_ne QUOTA "$(_classify --json-out "$TMP/j")" "the skip is never a quota"
}

test_the_size_counts_utf8_bytes_not_json_escapes() {
  # 1,500 CJK chars are 4.5 KB of UTF-8 but 9 KB of JSON \uXXXX escapes.
  _setup
  python3 -c 'print("中" * 1500)' > "$TMP/prompt"
  _run xhigh KOJI_AGY_MAX_PROMPT=7000
  assert_exit 0 "$RC" "measured before JSON escaping"
}

test_an_invalid_cap_falls_back_to_the_default() {
  _setup
  _run xhigh KOJI_AGY_MAX_PROMPT=lots
  assert_exit 0 "$RC" "a small prompt still runs"
  assert_file_contains "KOJI_AGY_MAX_PROMPT='lots' is not a positive integer" "$TMP/err"
}

test_lookups_survive_a_banner_and_pretty_json() {
  _setup
  _run max FAKE_AGY_LOOKUP_BANNER=1
  assert_exit 0 "$RC" "a banner before the lookup JSON"
  assert_contains "--model gemini-4-neon --effort xhigh" "$(cat "$TMP/rec/stream.argv")" "model and clamp still read"
  _setup
  _run max FAKE_AGY_LOOKUP_PRETTY=1
  assert_exit 0 "$RC" "pretty-printed lookup JSON"
  assert_contains "--model gemini-4-neon --effort xhigh" "$(cat "$TMP/rec/stream.argv")" "pretty JSON parsed"
}

test_the_clamp_never_jumps_to_the_most_expensive_tier() {
  _setup
  _run high FAKE_AGY_EFFORTS=xhigh,max
  assert_contains "--effort xhigh" "$(cat "$TMP/rec/stream.argv")" "the lowest level ABOVE high, not max"
}

test_agy_quota_wording_is_normalized() {
  _setup
  _run xhigh FAKE_AGY_MODE=quota
  assert_file_contains "koji-agy-exec: agy quota exhausted:" "$TMP/err"
  assert_eq QUOTA "$(_classify --json-out "$TMP/j")" "exhausted your capacity → QUOTA"
  _run xhigh FAKE_AGY_MODE=quota-stderr
  assert_eq QUOTA "$(_classify --json-out "$TMP/j")" "a rate-limit only on agy's stderr → QUOTA"
  _run xhigh FAKE_AGY_MODE=trace
  assert_file_not_contains "agy quota exhausted" "$TMP/err" "a RateLimiter frame is not a quota"
  assert_eq ERROR "$(_classify --json-out "$TMP/j")" "a RateLimiter stack trace is an error"
}

test_deny_rules_hold_the_table() {
  # The rules agy really receives (the adapter's --settings), checked the way
  # agy 1.5.18 matches them — live-probed; reviewer-backend.md keeps the live
  # table. A chain is checked part by part; a rule matches word by word from
  # the start of a part, never in the middle; a redirect is not part of what a
  # rule sees; and agy drops a backslash, breaks on a quote and drops a `>` in a
  # rule, so no rule may contain one (the first list used `\s`: every regex in
  # it was dead; `.*>.*` matched every command).
  _setup
  _run xhigh
  python3 - "$TMP/rec/stream.argv" <<'PY' && _ok || _fail "deny-rule table (see the output above)"
import json, re, sys
argv = open(sys.argv[1]).read()
deny_json = re.search(r"--settings (\{.*\}) --disable-slash-commands", argv).group(1)
rules = [r[len("command("):-1] for r in json.loads(deny_json)["permissions"]["deny"] if r.startswith("command(")]
mangled = [r for r in rules if any(c in r for c in "\\'\"")]
if mangled:
    print("agy would mangle these rules (backslash or quote):", mangled); sys.exit(1)
# agy reads a `>` in a rule as a redirect and drops it: `.*>.*` and `.*>>.*`
# then match EVERY command (live bisect), so every read is blocked.
block_all = [r for r in rules if ">" in r]
if block_all:
    print("agy reads these as match-everything rules:", block_all); sys.exit(1)
for r in rules:
    if r.startswith("regex:"):
        for tok in r[len("regex:"):].split(" "):
            re.compile(tok)

def parts(cmd):                      # && || ; | outside quotes
    out, cur, q, i = [], "", None, 0
    while i < len(cmd):
        c = cmd[i]
        if q:
            cur += c
            if c == q:
                q = None
        elif c in "'\"":
            q = c; cur += c
        elif cmd.startswith("&&", i) or cmd.startswith("||", i):
            out.append(cur); cur = ""; i += 1
        elif c in ";|" and not (c == "|" and i > 0 and cmd[i - 1] == ">"):
            out.append(cur); cur = ""
        else:
            cur += c
        i += 1
    out.append(cur)
    return [p.strip() for p in out if p.strip()]

def words(part):                     # shell words with quotes removed, and whether a > redirect is present
    ws, cur, have, q, i, redir = [], "", False, None, 0, False
    while i < len(part):
        c = part[i]
        if q:
            if c == q:
                q = None
            else:
                cur += c
            i += 1
            continue
        if c in "'\"":
            q = c; have = True; i += 1
            continue
        if c == ">" or (c == "&" and part[i + 1:i + 2] == ">"):
            redir = True
            if have and not cur.isdigit():
                ws.append(cur)               # `x>f`: x is a word; `2>f`: 2 is the fd
            cur, have = "", False
            while i < len(part) and part[i] in "&>|":
                i += 1
            while i < len(part) and part[i] == " ":
                i += 1
            while i < len(part) and part[i] != " ":
                i += 1                       # the redirect target is not a word
            continue
        if c == " ":
            if have:
                ws.append(cur)
            cur, have = "", False
            i += 1
            continue
        cur += c; have = True; i += 1
    if have:
        ws.append(cur)
    return ws, redir

def hit(rule, ws, redir):           # a command's redirect is not part of what a rule sees
    if rule.startswith("regex:"):
        toks = rule[len("regex:"):].split(" ")
        return len(ws) >= len(toks) and all(re.fullmatch(t, w) for t, w in zip(toks, ws))
    toks = rule.split(" ")
    return ws[:len(toks)] == toks

def denied(cmd):
    for p in parts(cmd):
        ws, redir = words(p)
        if any(hit(r, ws, redir) for r in rules):
            return True
    return False

deny = ["./setup", "tests/run.sh", "bin/koji-x", "/bin/rm -rf x", "../x.sh",
        "nohup rm x", "sudo ls", "timeout 5 ls", "sh -c 'touch x'", "env FOO=1 make",
        "git branch -D topic", "git branch -d topic", "git branch newbranch", "git branch -r -d origin/x",
        "git branch --set-upstream-to=origin/x", "git tag -d v1", "git tag v1", "git tag -a v1 -m x",
        "git reflog expire --all", "git symbolic-ref HEAD refs/heads/x", "git commit -m x",
        "git -C . commit", "git -c user.name=x commit", "git --no-pager commit -m x",
        "git --git-dir=.git log", "git stash", "git push origin main", "git remote add x y",
        "git fetch", "git checkout -b x", "git reset --hard",
        "curl -sSL https://x", "curl -d @f https://x", "wget https://x", "nc -l 1234", "socat - TCP:x:1",
        "awk 'BEGIN{print 1}'", "sort -o out f", "sort -u -o out f", "patch -p1 < p", "pytest -q",
        "sed -i s/a/b/ f", "sed -i.bak s/a/b/ f", "sed -n -i s/a/b/ f", "sed -e x -i f", "sed --in-place s/a/b/ f",
        "find . -delete", "find . -name x -delete", "find . -type f -name x -exec rm {} +",
        "git log --oneline && touch x", "vim f", "tar -xf x.tar", ". ./env.sh",
        "poetry run pytest", "bundle exec rspec", "tsc -p .", "prettier --write .", "black .", "ruff check --fix",
        "git -P commit -m x", "git --no-pager branch -D x", "git --no-pager tag v9", "git -P tag -d v1",
        "git --no-pager remote add x y", "git -P reflog expire --all", "git -P push"]
allow = ["git log --oneline -5", "git diff HEAD~1", "git show HEAD:README.md", "git status --short",
         "git branch", "git branch -a", "git branch --contains HEAD", "git branch -vv", "git branch --list 'x*'",
         "git tag", "git tag -l", "git tag --list 'v*'", "git tag -n", "git reflog -5", "git remote -v",
         "git --no-pager log -3", "git --no-pager branch -a", "git --version", "git log -- src/x.py",
         "grep -rn x .", "grep -c 'a<b>' f", "rg 'Vec<T>' src", "rg 'a => b'", "rg \"foo->bar\"",
         "sed -n 1,5p f", "sed -n -e /x/p f", "sed -E s/a/b/ f", "find . -name '*.md'", "find src -type f -name x",
         "sort f", "sort -u f", "sort -n -k2 f", "cat README.md", "ls -la src/", "head -50 f", "wc -l f",
         "cat a | head -1", "git log --oneline | head -3", "git log 2>/dev/null", "grep -rn x . 2>/dev/null | head",
         "git -P log -3", "git --no-pager branch -a", "git --no-pager tag -l", "git --no-pager remote -v"]
miss = [c for c in deny if not denied(c)]
false = [c for c in allow if denied(c)]
if miss or false:
    print("should deny but allowed:", miss)
    print("should allow but denied:", false)
    sys.exit(1)
PY
}

# --- bypass is an explicit, global opt-in (koji-config agy_bypass yes) ----------
_bypass_on() { mkdir -p "$TMP/state"; printf 'agy_bypass: yes\n' > "$TMP/state/config.yaml"; }
_settings() {   # the one --settings object agy received, as JSON
  python3 -c 'import re,sys; print(re.search(r"--settings (\{.*\}) --disable-slash-commands", open(sys.argv[1]).read()).group(1))' "$TMP/rec/stream.argv"
}

test_bypass_is_off_by_default() {
  _setup
  _run xhigh
  assert_exit 0 "$RC" "a read-only review still answers"
  local argv; argv=$(cat "$TMP/rec/stream.argv")
  assert_not_contains "--dangerously-skip-permissions" "$argv" "no bypass without the opt-in"
  assert_eq 1 "$(grep -o -- '--settings' "$TMP/rec/stream.argv" | wc -l | tr -d ' ')" "exactly one --settings (agy takes one object)"
  python3 -c 'import json,sys
s = json.loads(sys.argv[1])
assert s.get("agentMode") == "", s.get("agentMode")
assert s.get("toolPermission") == "request-review"
assert s.get("allowNonWorkspaceAccess") is False
assert s["permissions"]["deny"]
assert "allow" not in s["permissions"], "an inline prompt needs no allow rule"' "$(_settings)" && _ok || _fail "off-mode settings pin agentMode, toolPermission and workspace access"
  assert_file_contains "Shell commands and web tools are not available in this session" "$TMP/rec/stream.stdin"
  assert_file_contains "koji-note: no bypass (koji-config agy_bypass is not yes)" "$TMP/err"
}

test_bypass_on_is_todays_behavior() {
  _setup; _bypass_on
  _run xhigh
  assert_exit 0 "$RC"
  assert_contains "--dangerously-skip-permissions" "$(cat "$TMP/rec/stream.argv")" "the opt-in turns bypass on"
  python3 -c 'import json,sys
s = json.loads(sys.argv[1])
assert "agentMode" not in s and "toolPermission" not in s' "$(_settings)" && _ok || _fail "bypass settings carry the deny list only"
  assert_file_contains "Web search and reading web pages are allowed" "$TMP/rec/stream.stdin"
  assert_file_not_contains "no bypass" "$TMP/err"
}

test_only_an_exact_yes_turns_bypass_on() {
  _setup
  mkdir -p "$TMP/state"; printf 'agy_bypass: true\n' > "$TMP/state/config.yaml"
  _run xhigh
  assert_not_contains "--dangerously-skip-permissions" "$(cat "$TMP/rec/stream.argv")" "'true' is not yes"
}

test_without_bypass_a_write_tool_discards_the_reply() {
  # A future agy that ignores agentMode "", an allow rule from agy's own
  # settings, a subagent: whatever let a non-read tool complete, the reply is
  # not used and the next provider answers.
  _setup
  _run xhigh FAKE_AGY_MODE=toolstep FAKE_AGY_REPLY='[]'
  assert_exit 75 "$RC" "run_command completed without bypass"
  assert_file_contains "agy used run_command although bypass is off" "$TMP/err"
  assert_file_contains "koji-note: ⚠ agy used run_command without bypass" "$TMP/err"
}

test_without_bypass_read_tools_are_fine() {
  _setup
  _run xhigh FAKE_AGY_MODE=readstep FAKE_AGY_REPLY='[]'
  assert_exit 0 "$RC" "read_file and grep_search are read tools"
}

test_without_bypass_a_wrong_permission_mode_discards_the_reply() {
  _setup
  _run xhigh FAKE_AGY_PERMISSION_MODE=always-proceed
  assert_exit 75 "$RC" "agy did not apply request-review"
  assert_file_contains "permission mode always-proceed" "$TMP/err"
}

test_with_bypass_tools_are_allowed() {
  _setup; _bypass_on
  _run xhigh FAKE_AGY_MODE=toolstep FAKE_AGY_REPLY='[]'
  assert_exit 0 "$RC" "under bypass a shell tool is the point"
}

test_without_bypass_needs_tools_is_no_reply() {
  # Live, agy without bypass answered a web-research prompt with a polite "I
  # cannot", which a /triangulate prose site would show as a position. The clause
  # asks for this sentinel instead, and it is no reply.
  _setup
  _run xhigh FAKE_AGY_MODE=needtools
  assert_exit 75 "$RC" "KOJI-NEEDS-TOOLS without bypass"
  assert_file_contains "koji-note: agy needs shell or web tools, which need bypass" "$TMP/err"
  assert_file_contains "reply with exactly KOJI-NEEDS-TOOLS" "$TMP/rec/stream.stdin" "the clause defines it"
  _setup; _bypass_on
  _run xhigh
  assert_file_not_contains "KOJI-NEEDS-TOOLS" "$TMP/rec/stream.stdin" "bypass on: not part of the clause"
}

# --- KOJI_AGY_MODEL: a run that names its model ----------------------------------------
test_a_pinned_model_replaces_the_model_lookup() {
  _setup
  _run max KOJI_AGY_MODEL=gemini-4-carbon FAKE_AGY_MODEL=gemini-4-neon-high FAKE_AGY_EFFORTS=low,medium,high
  assert_exit 0 "$RC"
  assert_eq 0 "$(_lookups model)" "no /model lookup"
  assert_contains "--model gemini-4-carbon --effort high" "$(cat "$TMP/rec/stream.argv")" "the pinned model, clamped by its own efforts"
  assert_contains "--model gemini-4-carbon" "$(cat "$TMP/rec/effort.argv")" "the /effort lookup asks about the pinned model"
  assert_file_contains "koji-used: high gemini-4-carbon" "$TMP/err" "the record names it"
}

test_a_pinned_effort_suffix_is_the_base_model() {
  _setup
  _run xhigh KOJI_AGY_MODEL=gemini-4-carbon-high
  assert_contains "--model gemini-4-carbon " "$(cat "$TMP/rec/stream.argv")"
  _run xhigh KOJI_AGY_MODEL=gemini-helium-high
  assert_exit 0 "$RC"; assert_contains "--model gemini-helium " "$(cat "$TMP/rec/stream.argv")" "a Gemini model with no number in its name"
}

test_a_pinned_non_gemini_model_is_refused() {
  _setup
  local m
  for m in claude-opus-5-5 gpt-oss-120b-medium gemini-pro-orchestrator-neon; do
    rm -f "$TMP/rec/stream.argv"
    _run xhigh KOJI_AGY_MODEL="$m"
    assert_exit 75 "$RC" "$m refused"
    if [ -f "$TMP/rec/stream.argv" ]; then _fail "$m: a stream run was started"; else _ok; fi
    assert_file_contains "pick a Gemini model with KOJI_AGY_MODEL" "$TMP/err" "$m: the note names where the model came from"
  done
  assert_eq 0 "$(_lookups model)" "a refused pin never falls back to /model"
}

test_an_empty_pin_is_the_lookup() {
  _setup
  _run xhigh KOJI_AGY_MODEL=
  assert_exit 0 "$RC"
  assert_eq 1 "$(_lookups model)" "an empty value is no pin"
}

test_an_agy_leads_own_review_stops_when_it_declares_again_mid_call() {
  # The lead's own review (KOJI_ROLE=lead) is the one agy call an agy lead may make.
  _setup
  ANTIGRAVITY_CONVERSATION_ID=c-mid "$KOJI/bin/koji-lead" set claude-opus-5-5 2>/dev/null
  _run high KOJI_ROLE=lead ANTIGRAVITY_CONVERSATION_ID=c-mid FAKE_AGY_MODEL=claude-opus-5-5 \
    FAKE_AGY_ON_EFFORT="ANTIGRAVITY_CONVERSATION_ID=c-mid $KOJI/bin/koji-lead set gemini-4-neon"
  assert_exit 78 "$RC" "a changed family is a refusal"
  assert_file_contains "family changed during the call" "$TMP/err"
  assert_eq 0 "$(_calls)" "agy never ran the review"
}

test_an_inherited_lead_role_does_not_open_agy_for_a_codex_lead() {
  # KOJI_ROLE=lead is for the lead's own CLI. A Codex lead (GPT) must not use agy's GPT model through it.
  _setup
  rm -f "$TMP/rec/stream.argv"
  _run xhigh CODEX_THREAD_ID=t KOJI_ROLE=lead KOJI_AGY_MODEL=gpt-5.5
  assert_exit 78 "$RC" "the outside rules apply: the lead's family is refused"
  if [ -f "$TMP/rec/stream.argv" ]; then _fail "a stream run was started"; else _ok; fi
}

# --- the lead-family critic on agy (/duet-plan, koji-lead-exec --setup) ----------------
_critic() {   # _critic <tuple> [VAR=value ...]  →  RC, $TMP/out, $TMP/err
  printf '%s\n' "$1" > "$TMP/duet-setup"; shift
  RC=0
  env "$@" PATH="$PATH_FAKE" "$KOJI/bin/koji-lead-exec" 30 xhigh "$TMP/repo" --setup "$TMP/duet-setup" \
    < "$TMP/prompt" > "$TMP/out" 2> "$TMP/err" || RC=$?
}

test_agy_runs_the_lead_family_critic_on_a_named_model() {
  _setup
  local t='both|high|high|opus|one|auto|critic=agy:claude-opus-5-5:high'
  _critic "$t" FAKE_AGY_REPLY='Fine. VERDICT: AGREE'
  assert_exit 0 "$RC" "$(cat "$TMP/err")"
  assert_file_contains "--model claude-opus-5-5" "$TMP/rec/stream.argv"
  assert_file_contains "--effort high" "$TMP/rec/stream.argv" "the critic's own effort"
  assert_file_contains "koji-used: high claude-opus-5-5" "$TMP/err"
  _setup; _critic "$t" KOJI_LEAD_FAMILY=gpt
  [ ! -e "$TMP/rec/stream.argv" ]; assert_exit 0 $? "a Claude critic never serves a GPT lead"
  _setup; _critic 'both|high|high|opus|one|auto'
  assert_exit 79 "$RC" "no critic set: Claude Code uses its Agent tool, as before"
  [ ! -e "$TMP/rec/stream.argv" ]; assert_exit 0 $? "and agy is not called"
}

test_an_empty_limit_is_named_for_the_model_that_ran() {
  local t='both|high|high|opus|one|auto|critic=agy:claude-opus-5-5:high'
  _setup; _critic "$t" FAKE_AGY_MODE=error FAKE_AGY_USAGE_3P=0
  assert_exit 75 "$RC"; assert_file_contains "agy quota exhausted (weekly window, resets 2026-11-30T07:00:00Z)" "$TMP/err"
  assert_eq QUOTA "$(_classify --json-out "$TMP/j")" "a Claude critic without quota"
  _setup; _critic "$t" FAKE_AGY_MODE=error FAKE_AGY_USAGE=0
  assert_file_not_contains "agy quota exhausted" "$TMP/err" "Gemini's limit is not this critic's"
  _setup; _run high FAKE_AGY_MODE=error FAKE_AGY_USAGE_3P=0
  assert_file_not_contains "agy quota exhausted" "$TMP/err" "and the other way round"
}

test_a_claude_model_stays_out_of_every_outside_slot() {
  _setup
  _run high KOJI_AGY_MODEL=claude-opus-5-5
  assert_exit 75 "$RC" "the default role is the outside voice"
  _run high KOJI_AGY_MODEL=claude-opus-5-5 KOJI_ROLE=lead
  assert_ne 0 "$RC" "an inherited role opens nothing"
  RC=0; env PATH="$PATH_FAKE" "$AGY_EXEC" 30 high "$TMP/repo" --lead-critic < "$TMP/prompt" > "$TMP/out" 2> "$TMP/err" || RC=$?
  assert_exit 79 "$RC" "the flag needs a pinned model"
  RC=0; env KOJI_AGY_MODEL=gemini-4-neon PATH="$PATH_FAKE" "$AGY_EXEC" 30 high "$TMP/repo" --lead-critic < "$TMP/prompt" > "$TMP/out" 2> "$TMP/err" || RC=$?
  assert_exit 78 "$RC" "and a model of the lead's family"
  [ ! -e "$TMP/rec/stream.argv" ]; assert_exit 0 $? "no review ran"
}

test_a_skill_that_does_not_answer_stops_agy_before_its_first_lookup() {
  local d H="$TMP/skillhome"
  for d in .agents/skills .gemini/skills .gemini/config/skills; do   # and one that lies deeper is not agy's
    _setup; rm -rf "$H"; mkdir -p "$H/$d/x"; mkdir -p "$H/$d/x/deep"; mkfifo "$H/$d/x/deep/SKILL.md"
    _run high HOME="$H"; assert_exit 0 "$RC" "$d, below a skill: $(cat "$TMP/err")"
    _setup; mkfifo "$H/$d/x/SKILL.md"; _run high HOME="$H"; assert_exit 125 "$RC" "$d: $(cat "$TMP/err")"; assert_contains "so agy would hang at its start: $H/$d/x/SKILL.md" "$(cat "$TMP/err")"
    assert_eq "0 0" "$(_lookups model) $(_calls)" "agy never started"
  done
  _setup; rm -rf "$H"; mkdir -p "$TMP/repo/.agent/skills/x"; mkfifo "$TMP/repo/.agent/skills/x/SKILL.md"; _run high HOME="$H"; assert_exit 125 "$RC" "the project's .agent"
  rm -r "$TMP/repo/.agent"; mkdir -p "$H/$d/x"; mkfifo "$H/$d/x/SKILL.md"
  # A refusal that comes before the first start of agy keeps its code.
  _setup; _run high HOME="$H" KOJI_AGY_MODEL=gemini-4-neon KOJI_LEAD_FAMILY=nonsense; assert_exit 78 "$RC"
  _setup; _run high HOME="$H" KOJI_AGY_MODEL=claude-opus-5-5; assert_exit 75 "$RC" "$(cat "$TMP/err")"
  _setup; _run high HOME="$H" KOJI_AGY_MODEL=gemini-4-neon; assert_exit 125 "$RC" "a pinned model: before /effort"; assert_eq 0 "$(_lookups effort)"
}
