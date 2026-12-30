#!/usr/bin/env bash
# tests/cases/outside-dispatch.sh — koji-outside-exec, the provider walk.
#
# A fake agy (tests/fixtures/fake-agy) and a fake codex sit on a PATH that has
# no real CLI, so the order, the --expect check, the fallback, the record and
# the failure codes are asserted without spending a call.

OUT_EXEC="$KOJI/bin/koji-outside-exec"
CLASSIFY="$KOJI/bin/koji-codex-classify"

unset CODEX_THREAD_ID CODEX_SANDBOX ANTIGRAVITY_CONVERSATION_ID ANTIGRAVITY_TRAJECTORY_ID
export KOJI_STATE_DIR="$TMP/state"   # the order comes from here, never the user's config
# A temp HOME for every test: koji_forget_session removes $HOME/.gemini/antigravity-cli/brain/<id>, never a real one.
export HOME="$TMP/home"; mkdir -p "$HOME"

_setup() {   # _setup [agy] [codex] [claude] — which fakes are installed
  rm -rf "$TMP/fake" "$TMP/rec" "$TMP/state" "$TMP/run"; mkdir -p "$TMP/fake" "$TMP/rec" "$TMP/state" "$TMP/run"
  local want=" $* "
  case "$want" in *" agy "*) cp "$KOJI/tests/fixtures/fake-agy" "$TMP/fake/agy"; chmod +x "$TMP/fake/agy" ;; esac
  case "$want" in *" claude "*) cp "$KOJI/tests/fixtures/fake-claude" "$TMP/fake/claude"; chmod +x "$TMP/fake/claude" ;; esac
  case "$want" in *" codex "*)
    cat > "$TMP/fake/codex" <<'EOF'
#!/usr/bin/env bash
# A fake `codex exec` in --json mode: JSONL events on stdout, the last agent
# message into the -o file, and failures where real codex reports them — a
# server error as `error` + `turn.failed` events, a request-level one as an
# `Error: …` stderr line.
D="${FAKE_CODEX_DIR:?FAKE_CODEX_DIR unset}"
# `codex delete`: log the args; FAKE_CODEX_DELETE_FAIL makes it fail.
if [ "${1:-}" = delete ]; then printf '%s\n' "$*" >> "$D/delete.log"; [ -z "${FAKE_CODEX_DELETE_FAIL:-}" ]; exit; fi
printf '%s\n' "$*" > "$D/codex.argv"
cat > "$D/codex.stdin"
o=""; prev=""; for a in "$@"; do [ "$prev" = "-o" ] && o="$a"; prev="$a"; done
# A pointer prompt: note the task file, and copy it while it still exists.
tp=$(sed -n 's/.*It is in the file \([^ ]*\) \..*/\1/p' "$D/codex.stdin" | head -1)
[ -z "$tp" ] || { printf '%s\n' "$tp" > "$D/codex.taskpath"; cp "$tp" "$D/codex.taskcopy" 2>/dev/null; }
js() { python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"; }
start() {   # FAKE_CODEX_THREAD: the thread id; FAKE_CODEX_THREAD2: a second, different one
  printf '{"type":"thread.started","thread_id":"%s"}\n' "${FAKE_CODEX_THREAD:-11111111-2222-4333-8444-555555555555}"
  [ -z "${FAKE_CODEX_THREAD2:-}" ] || printf '{"type":"thread.started","thread_id":"%s"}\n' "$FAKE_CODEX_THREAD2"
  printf '%s\n' '{"type":"turn.started"}'
}
msg() {   # msg <text> — an agent message; the last one is the reply
  printf '{"type":"item.completed","item":{"id":"item_0","type":"agent_message","text":%s}}\n' "$(js "$1")"
  [ -z "$o" ] || printf '%s' "$1" > "$o"
}
done_() { printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":1}}'; }
reply() { start; msg "$1"; done_; }
failturn() {   # failturn <message> — a failed turn: exit 1, no reply
  start
  printf '{"type":"error","message":%s}\n' "$(js "$1")"
  printf '{"type":"turn.failed","error":{"message":%s}}\n' "$(js "$1")"
  exit 1
}
R429='exceeded retry limit, last status: 429 Too Many Requests'
case "${FAKE_CODEX_MODE:-ok}" in
  ok)      reply '[]' ;;
  write)   printf 'x\n' > "${FAKE_CODEX_REPO:?}/codex-wrote.txt"; reply '[]' ;;
  prose)   reply 'looks good to me' ;;
  verdict) reply "$(printf 'Fine.\nVERDICT: AGREE')" ;;
  blank)   reply "$(printf '\n ')" ;;
  error)   echo "Error: unexpected status 401 Unauthorized" >&2; exit 1 ;;
  quota)   failturn "You’ve hit your usage limit. Try again later." ;;
  quota0)  reply 'Error [429]: You have hit your usage limit.' ;;
  shortpos) reply 'Use a token bucket per tenant; on overload return 429 with Retry-After, so one client cannot starve the rate limit for the rest.' ;;
  rlprose) reply 'We should add a rate limit and return 429 on overload.' ;;
  errbudget) reply 'Error budgets beat a fixed rate limit: spend the budget on risky changes, freeze when it runs out, page only on a 429 storm.' ;;
  longquota) reply "$(python3 -c 'print(("Position: rate-limit the quota service per tenant, because one shared quota lets a single tenant starve the rest. " * 8).strip())')" ;;
  # codex's own failures, and the recoveries that must not read as one
  reqerr429)  echo "Error: turn/start: turn/start failed: $R429" >&2; exit 1 ;;
  inputlarge) echo "Error: turn/start: turn/start failed: Input exceeds the maximum length of 1048576 characters. (code -32602)" >&2; exit 1 ;;
  recovered429)
    start; printf '{"type":"error","message":%s}\n' "$(js "$R429; retrying")"; msg 'not an array'; done_ ;;
  recovered429hang)
    start; printf '{"type":"error","message":%s}\n' "$(js "$R429; retrying")"
    printf '%s\n' '{"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"cat quota.md","aggregated_output":"quota quota 429","exit_code":0,"status":"completed"}}'
    printf '%s' '{"type":"item.completed","item":{"id":"item_2","type":"agent_mes'
    sleep 30 ;;
  tracing429)
    echo "2026-12-01T00:00:00.000000Z  WARN codex_models_manager: failed to refresh the model catalog: 429 Too Many Requests" >&2
    reply 'not an array' ;;
  nostart)   # codex refuses to start: its reason is a plain line, after a log line
    echo "2026-12-01T00:00:00.000000Z  WARN codex_models_manager: failed to refresh the model catalog: 429 Too Many Requests" >&2
    printf 'Not inside a trusted directory and --skip-git-repo-check was not specified.\n\n' >&2; exit "${FAKE_CODEX_RC:-1}" ;;
  startlate) start; echo "a plain line on stderr" >&2; exit 1 ;;
  reroute)
    start
    printf '%s\n' '{"type":"item.completed","item":{"id":"item_1","type":"error","message":"model rerouted: gpt-a -> gpt-b (capacity)"}}'
    msg '[]'; done_ ;;
  # the provider's content filter ends the turn; and a reply that only quotes it
  filtered)
    printf '1\n' >> "$D/codex.calls"
    failturn "This content was flagged for possible cybersecurity risk. If this seems wrong, try rephrasing your request." ;;
  filtered-once)
    printf '1\n' >> "$D/codex.calls"
    if [ "$(wc -l < "$D/codex.calls" | tr -d ' ')" -eq 1 ]; then
      failturn "This content was flagged for possible cybersecurity risk. If this seems wrong, try rephrasing your request."
    fi
    reply '[]' ;;
  quotedfilter)
    start; msg 'The log says: This content was flagged for possible cybersecurity risk.'
    echo "Error: stream disconnected before completion" >&2; exit 1 ;;
esac
EOF
    chmod +x "$TMP/fake/codex" ;;
  esac
  if [ ! -d "$TMP/repo/.git" ]; then
    mkdir -p "$TMP/repo"
    ( cd "$TMP/repo" && git init -q && printf 'original\n' > existing.txt && git add . \
        && git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm init )
  fi
  export FAKE_CLAUDE_DIR="$TMP/rec" FAKE_AGY_DIR="$TMP/rec" FAKE_CODEX_DIR="$TMP/rec" FAKE_CODEX_REPO="$TMP/repo"
  unset FAKE_AGY_MODE FAKE_AGY_MODEL FAKE_AGY_EFFORTS FAKE_AGY_USAGE FAKE_AGY_LOOKUP_FAIL FAKE_AGY_REPLY FAKE_CODEX_MODE FAKE_CODEX_THREAD FAKE_CODEX_THREAD2 FAKE_CODEX_DELETE_FAIL FAKE_AGY_CONV FAKE_AGY_CLEAN_FAIL FAKE_CLAUDE_MODE FAKE_CLAUDE_REPLY KOJI_CODEX_MAX_PROMPT
  PATH_FAKE="$TMP/fake:$(_clean_sys_path)"
  printf 'THE-REVIEW-PROMPT\n' > "$TMP/prompt"
}

_run() {   # _run <expect> [VAR=value ...]  →  RC, $TMP/run/x.{raw,err,provider}
  local expect="$1"; shift
  RC=0
  env "$@" PATH="$PATH_FAKE" "$OUT_EXEC" "${TIMEOUT_S:-30}" xhigh "$TMP/repo" "$TMP/run/x.provider" --expect "$expect" \
    < "$TMP/prompt" > "$TMP/run/x.raw" 2> "$TMP/run/x.err" || RC=$?
  echo "$RC" > "$TMP/run/x.exit"
}
_line1() { head -n1 "$TMP/run/x.provider"; }
_state() { "$CLASSIFY" "$TMP/run/x.raw" "$TMP/run/x.err" "$TMP/run/x.exit" "$@"; }

# --- saved sessions: deleted after a usable reply --------------------------------
test_a_codex_reply_deletes_its_one_session() {
  _setup codex
  _run findings
  assert_exit 0 "$RC" "codex answered"
  assert_eq "delete 11111111-2222-4333-8444-555555555555 --force" "$(cat "$TMP/rec/delete.log")" "one delete, with --force"
  assert_contains "session deleted" "$(cat "$TMP/run/x.provider")" "the note"
}

test_codex_failures_and_blank_replies_keep_their_session() {
  local m
  for m in error quota blank; do
    _setup codex
    _run findings FAKE_CODEX_MODE="$m"
    if [ -f "$TMP/rec/delete.log" ]; then _fail "codex $m: a session was deleted"; else _ok; fi
  done
}

test_a_codex_delete_that_fails_keeps_exit_0_and_notes_it() {
  _setup codex
  _run findings FAKE_CODEX_DELETE_FAIL=1
  assert_exit 0 "$RC" "still ok"
  assert_contains "kept: 11111111-2222-4333-8444-555555555555 (delete failed)" "$(cat "$TMP/run/x.provider")"
}

test_codex_deletes_nothing_for_a_bad_id() {
  local v
  for v in "FAKE_CODEX_THREAD=t-1" "FAKE_CODEX_THREAD2=99999999-2222-4333-8444-555555555555" \
           "FAKE_CODEX_THREAD=my-session-name"; do
    _setup codex
    _run findings "$v"
    assert_exit 0 "$RC" "ok with $v"
    if [ -f "$TMP/rec/delete.log" ]; then _fail "a delete ran with $v"; else _ok; fi
  done
}

test_codex_never_deletes_a_lead_id() {
  # CODEX_SESSION_ID is a lead id koji-lead reads that does not make this a codex lead.
  _setup codex
  _run findings CODEX_SESSION_ID=11111111-2222-4333-8444-555555555555
  assert_exit 0 "$RC" "ok"
  if [ -f "$TMP/rec/delete.log" ]; then _fail "the lead's id was deleted"; else _ok; fi
}

test_an_agy_reply_deletes_its_conversation() {
  _setup agy
  _run findings
  assert_exit 0 "$RC" "agy answered"
  assert_eq "conversations clean --yes aaaaaaaa-0000-4000-8000-000000000001" "$(cat "$TMP/rec/clean.log")" "one clean, with --yes"
  assert_contains "session deleted" "$(cat "$TMP/run/x.provider")"
  assert_eq "OK" "$(_state | head -n1)" "a success with a note line classifies as OK"
}

test_an_agy_reply_also_removes_the_brain_folder() {
  local b="$TMP/bhome/.gemini/antigravity-cli/brain" id=aaaaaaaa-0000-4000-8000-000000000001
  _setup agy; rm -rf "$TMP/bhome"; mkdir -p "$b/$id"; echo t > "$b/$id/log.txt"
  _run findings HOME="$TMP/bhome"
  assert_exit 0 "$RC" "agy answered"
  [ -e "$b/$id" ] && _fail "the brain folder stayed" || _ok
}

test_agy_failures_keep_their_conversation() {
  local m
  for m in error empty quota noresult; do
    _setup agy
    _run findings FAKE_AGY_MODE="$m"
    if [ -f "$TMP/rec/clean.log" ]; then _fail "agy $m: a conversation was deleted"; else _ok; fi
  done
}

test_an_agy_delete_that_fails_keeps_exit_0_and_notes_it() {
  _setup agy
  _run findings FAKE_AGY_CLEAN_FAIL=1
  assert_exit 0 "$RC" "still ok"
  assert_contains "kept: aaaaaaaa-0000-4000-8000-000000000001 (delete failed)" "$(cat "$TMP/run/x.provider")"
}

test_agy_never_deletes_a_lead_id_or_a_malformed_one() {
  local v
  for v in FAKE_AGY_CONV=not-a-uuid FAKE_AGY_CONV=cccccccc-0000-4000-8000-000000000009; do
    _setup agy
    _run findings "$v" ANTIGRAVITY_ROOT_CONVERSATION_ID=cccccccc-0000-4000-8000-000000000009
    if [ -f "$TMP/rec/clean.log" ]; then _fail "a clean ran with $v"; else _ok; fi
  done
}

# --- order and fallback ---------------------------------------------------------
test_agy_answers_and_codex_never_starts() {
  _setup agy codex
  _run findings
  assert_exit 0 "$RC" "agy answered"
  assert_contains "agy xhigh — ok" "$(_line1)" "record names agy"
  if [ -f "$TMP/rec/codex.argv" ]; then _fail "codex was started although agy answered"; else _ok; fi
}

test_a_reply_in_the_wrong_shape_moves_to_codex() {
  # Exit 0 is not enough: agy's polite prose instead of a findings array must
  # reach codex now, not burn the call site's malformed-reply retry on agy.
  _setup agy codex
  _run findings FAKE_AGY_MODE=prose
  assert_exit 0 "$RC" "codex answered"
  assert_eq "[]" "$(cat "$TMP/run/x.raw")" "codex's reply, not agy's"
  assert_contains "codex xhigh — answered after agy: reply did not match --expect findings" "$(_line1)"
  assert_file_contains "THE-REVIEW-PROMPT" "$TMP/rec/codex.stdin" "codex got the same prompt"
}

test_every_agy_failure_falls_back() {
  local m
  for m in empty quota error noresult; do
    _setup agy codex
    _run findings FAKE_AGY_MODE="$m"
    assert_exit 0 "$RC" "agy $m → codex"
    assert_contains "codex xhigh" "$(_line1)" "agy $m: codex recorded"
  done
  _setup agy codex
  TIMEOUT_S=2 _run findings FAKE_AGY_MODE=hang
  assert_exit 0 "$RC" "agy timeout → codex"
}

test_only_the_answering_attempt_reaches_the_call_site() {
  _setup agy codex
  _run findings FAKE_AGY_MODE=quota
  assert_file_not_contains "RESOURCE_EXHAUSTED" "$TMP/run/x.err" "agy's quota text stays out of codex's .err"
  assert_eq OK "$(_state --json-out "$TMP/run/j")" "the answered review classifies OK"
  [ -f "$TMP/run/x.provider.1.agy.err" ] && _ok || _fail "the failed attempt's stderr is kept next to the record"
}

test_order_comes_from_koji_config() {
  _setup agy codex
  printf 'outside_order: codex,agy\n' > "$TMP/state/config.yaml"
  _run findings
  assert_contains "codex xhigh — ok" "$(_line1)" "codex first"
  if [ -f "$TMP/rec/stream.argv" ]; then _fail "agy ran although codex is first and answered"; else _ok; fi
}

test_an_invalid_order_falls_back_to_the_default_with_a_warning() {
  _setup agy codex
  printf 'outside_order: gemini,gpt\n' > "$TMP/state/config.yaml"
  _run findings
  assert_contains "agy xhigh — ok" "$(_line1)" "default order"
  assert_file_contains "outside_order 'gemini,gpt' is invalid" "$TMP/run/x.err"
  local o; o=$(env PATH="$PATH_FAKE" "$OUT_EXEC" --order 2>/dev/null)
  assert_eq "agy codex claude" "$o" "--order prints the effective order"
}

test_only_pins_one_provider() {
  _setup agy codex
  RC=0
  env FAKE_AGY_MODE=quota PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect consult --only agy \
    < "$TMP/prompt" > "$TMP/run/x.raw" 2> "$TMP/run/x.err" || RC=$?
  assert_ne 0 "$RC" "the pinned provider failed"
  if [ -f "$TMP/rec/codex.argv" ]; then _fail "--only agy must never fall back to codex (consult ownership)"; else _ok; fi
  assert_contains "none - —" "$(_line1)" "record says nobody answered"
}

# --- every provider failed ------------------------------------------------------------
test_an_earlier_quota_survives_a_later_error() {
  # agy out of quota, codex then fails on auth: the final review must WAIT for
  # agy's window, not degrade on codex's error.
  _setup agy codex
  _run findings FAKE_AGY_MODE=quota FAKE_CODEX_MODE=error
  assert_exit 1 "$RC" "the last attempt's exit code"
  assert_file_contains "koji-outside: agy failed: quota" "$TMP/run/x.err"
  assert_eq QUOTA "$(_state --json-out "$TMP/run/j")" "classifies as QUOTA"
  assert_contains "none - — agy: quota; codex: error (exit 1)" "$(_line1)"
}

test_a_malformed_last_reply_stays_malformed() {
  # codex answered (exit 0) in the wrong shape after an agy quota: the call
  # site's malformed-reply retry handles that — it must not become a QUOTA wait.
  _setup agy codex
  _run findings FAKE_AGY_MODE=quota FAKE_CODEX_MODE=prose
  assert_exit 0 "$RC" "last exit 0 passes through"
  assert_file_not_contains "koji-outside:" "$TMP/run/x.err" "no aggregate line"
  assert_eq EMPTY "$(_state --json-out "$TMP/run/j")" "EMPTY → the call site's MALFORMED path"
}

test_a_blank_prose_reply_is_not_a_position() {
  _setup codex
  _run prose FAKE_CODEX_MODE=blank
  assert_exit 75 "$RC" "prose sites have no malformed retry; blank is no reply"
}

test_verdict_expect_needs_a_verdict_line() {
  _setup agy codex
  _run verdict FAKE_AGY_MODE=prose FAKE_CODEX_MODE=verdict
  assert_exit 0 "$RC" "codex's VERDICT reply"
  assert_contains "codex xhigh — answered after agy" "$(_line1)" "agy's prose without VERDICT moved on"
  assert_contains "must say AGREE, PARTIAL or DISAGREE" "$(_line1)" "the record names the words"
  _setup agy codex
  _run verdict FAKE_AGY_MODE=verdict
  assert_contains "agy xhigh — ok" "$(_line1)" "agy's VERDICT reply is accepted"
}

# --- front door: 78/79/125 before any provider, 127 when none is installed -------
test_no_provider_installed_is_127() {
  _setup
  _run findings
  assert_exit 127 "$RC" "nothing to dispatch to"
  assert_contains "none - — no outside voice installed" "$(_line1)"
  local rc=0; env PATH="$PATH_FAKE" "$OUT_EXEC" --available >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" "--available fails when none is installed"
}

test_a_refusal_is_78_even_with_no_provider() {
  # The guard first: a 127 would route into substitution — the lead's family
  # reviewing itself.
  _setup
  _run findings ANTIGRAVITY_CONVERSATION_ID=x KOJI_STATE_DIR="$TMP/lead-state"
  assert_exit 78 "$RC" "an undeclared agy lead: 78, not 127"
  _setup agy codex
  _run findings KOJI_OUTSIDE_DEPTH=1
  assert_exit 78 "$RC" "a nested review: 78 with providers installed"
  if [ -f "$TMP/rec/codex.argv" ] || [ -f "$TMP/rec/stream.argv" ]; then _fail "a provider was started"; else _ok; fi
}

test_a_codex_lead_walks_past_codex() {
  _setup codex
  _run findings CODEX_THREAD_ID=t
  assert_exit 127 "$RC" "codex alone: no outside voice for a codex lead"
  assert_file_contains "lead's own family" "$TMP/run/x.provider"
  if [ -f "$TMP/rec/codex.argv" ]; then _fail "codex was started"; else _ok; fi
}

# --- 0.16: the Claude CLI as the third outside voice ------------------------------
_started() {   # _started <agy|codex|claude> — did that fake run?
  case "$1" in agy) [ -f "$TMP/rec/stream.argv" ] ;; codex) [ -f "$TMP/rec/codex.argv" ] ;; claude) [ -f "$TMP/rec/calls" ] ;; esac
}
_declare_agy() {   # _declare_agy <conversation> <model> — an agy lead's declaration
  ANTIGRAVITY_CONVERSATION_ID="$1" "$KOJI/bin/koji-lead" set "$2" 2>/dev/null
}

test_the_default_order_ends_with_claude() {
  _setup
  assert_eq "agy codex claude" "$(env PATH="$PATH_FAKE" "$OUT_EXEC" --order)"
}

test_a_codex_lead_walks_agy_then_claude() {
  _setup agy codex claude
  _run prose CODEX_THREAD_ID=t FAKE_AGY_MODE=quota
  assert_exit 0 "$RC" "agy quota → claude answers"
  assert_contains "claude xhigh — answered after agy: quota" "$(_line1)"
  if _started codex; then _fail "codex ran under a codex lead"; else _ok; fi
  assert_file_contains "codex: the lead's own family or CLI" "$TMP/run/x.provider" "codex is skipped and noted"
}

test_a_claude_lead_never_tries_claude() {
  _setup agy codex claude
  _run prose FAKE_AGY_MODE=quota FAKE_CODEX_MODE=quota
  assert_ne 0 "$RC" "both eligible voices failed"
  if _started claude; then _fail "claude ran under a Claude lead"; else _ok; fi
  assert_file_contains "claude: the lead's own family or CLI" "$TMP/run/x.provider"
}

test_agy_on_gemini_walks_codex_then_claude() {
  _setup agy codex claude
  _declare_agy c-g gemini-4-neon
  _run prose ANTIGRAVITY_CONVERSATION_ID=c-g FAKE_CODEX_MODE=quota
  assert_exit 0 "$RC" "codex quota → claude answers"
  assert_contains "claude xhigh" "$(_line1)"
  if _started agy; then _fail "agy ran under an agy lead"; else _ok; fi
}

test_pins_follow_the_rule() {
  _setup agy codex claude
  _runleg prose --only claude --
  assert_exit 78 "$RC" "--only claude under a Claude lead"
  if _started claude; then _fail "claude started"; else _ok; fi
  _runleg prose --only claude -- CODEX_THREAD_ID=t
  assert_exit 0 "$RC" "--only claude under a Codex lead"
  assert_contains "claude xhigh — ok" "$(_line1)"
}

test_a_pinned_claude_leg_never_falls_back() {
  _setup agy codex claude
  RC=0
  env CODEX_THREAD_ID=t FAKE_CLAUDE_MODE=limit PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect prose --leg claude \
    < "$TMP/prompt" > "$TMP/run/x.raw" 2> "$TMP/run/x.err" || RC=$?
  assert_ne 0 "$RC" "the pinned voice failed"
  if _started agy; then _fail "agy answered claude's leg"; else _ok; fi
  assert_contains "quota" "$(cat "$TMP/run/x.err")" "its quota is visible"
}

test_available_and_order_per_lead() {
  _setup agy codex claude
  assert_eq "agy codex" "$(env PATH="$PATH_FAKE" "$OUT_EXEC" --available)" "Claude Code"
  assert_eq "agy claude" "$(env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$OUT_EXEC" --available)" "Codex"
  _declare_agy c-g2 gemini-4-neon
  assert_eq "codex claude" "$(env ANTIGRAVITY_CONVERSATION_ID=c-g2 PATH="$PATH_FAKE" "$OUT_EXEC" --available)" "agy on Gemini"
  _declare_agy c-c2 claude-opus-5-5
  assert_eq "codex" "$(env ANTIGRAVITY_CONVERSATION_ID=c-c2 PATH="$PATH_FAKE" "$OUT_EXEC" --available)" "agy on Claude"
  _declare_agy c-p2 gpt-5.5
  assert_eq "claude" "$(env ANTIGRAVITY_CONVERSATION_ID=c-p2 PATH="$PATH_FAKE" "$OUT_EXEC" --available)" "agy on GPT"
  assert_eq "agy codex claude" "$(env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$OUT_EXEC" --order)" "--order is the configured order, per lead or not"
  RC=0; env ANTIGRAVITY_CONVERSATION_ID=undeclared PATH="$PATH_FAKE" "$OUT_EXEC" --available >/dev/null 2>&1 || RC=$?
  assert_exit 1 "$RC" "an unknown lead has no voice"
}

test_a_broken_block_is_79_even_with_no_provider() {
  _setup
  RC=0; env PATH="$PATH_FAKE" "$OUT_EXEC" "" xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings < "$TMP/prompt" >/dev/null 2>"$TMP/run/e1" || RC=$?
  assert_exit 79 "$RC" "unrestored TIMEOUT, not 127"
  assert_file_contains 'did not restore $TIMEOUT' "$TMP/run/e1" "79 for the TIMEOUT, not for a missing --expect"
  RC=0; env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" --expect findings < "$TMP/prompt" >/dev/null 2>&1 || RC=$?
  assert_exit 79 "$RC" "a dropped record argument"
  RC=0; env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/nowhere/x.provider" --expect findings < "$TMP/prompt" >/dev/null 2>"$TMP/run/e2" || RC=$?
  assert_exit 79 "$RC" "a record in a directory that does not exist (unrestored RUN_DIR)"
  assert_file_contains "the record's directory" "$TMP/run/e2"
  RC=0; env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect json < "$TMP/prompt" >/dev/null 2>&1 || RC=$?
  assert_exit 79 "$RC" "an unknown --expect kind"
  RC=0; printf '\n' | env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings >/dev/null 2>"$TMP/run/e3" || RC=$?
  assert_exit 79 "$RC" "an empty prompt"
  assert_file_contains "prompt is empty" "$TMP/run/e3"
  RC=0; env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" < "$TMP/prompt" >/dev/null 2>"$TMP/run/e4" || RC=$?
  assert_exit 79 "$RC" "a dispatch with no --expect"
  assert_file_contains "--expect <findings|cross|consult|verdict|prose> is required" "$TMP/run/e4"
}

test_a_lost_stdin_redirect_fails_before_any_provider() {
  _setup agy codex
  mkfifo "$TMP/never" 2>/dev/null || true
  exec 9<> "$TMP/never"
  RC=0
  env PATH="$PATH_FAKE" KOJI_BUF_CAP=2 "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings <&9 >/dev/null 2>"$TMP/run/e5" || RC=$?
  exec 9>&-
  assert_exit 79 "$RC" "the OUTER read is capped too"
  assert_file_contains "timed out reading the prompt" "$TMP/run/e5" "79 for the stuck stdin, not for a missing flag"
  if [ -f "$TMP/rec/codex.argv" ] || [ -f "$TMP/rec/stream.argv" ]; then _fail "a provider was started"; else _ok; fi
}

test_an_unusable_tmpdir_degrades() {
  _setup agy codex
  RC=0
  env PATH="$PATH_FAKE" TMPDIR=/nonexistent-koji-outside "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings \
    < "$TMP/prompt" >/dev/null 2>&1 || RC=$?
  assert_exit 125 "$RC" "environment, not caller"
}

# --- record ----------------------------------------------------------------------------
test_notes_go_to_the_record_not_the_err_file() {
  _setup agy codex
  RC=0
  env PATH="$PATH_FAKE" "$OUT_EXEC" 30 max "$TMP/repo" "$TMP/run/x.provider" --expect findings \
    < "$TMP/prompt" > "$TMP/run/x.raw" 2> "$TMP/run/x.err" || RC=$?
  assert_contains "agy xhigh — ok" "$(_line1)" "the clamped effort is the recorded one"
  assert_file_contains "agy: agy runs gemini-4-neon at xhigh — max is not offered" "$TMP/run/x.provider"
  assert_file_not_contains "koji-note" "$TMP/run/x.err" "the call site's .err stays clean"
  assert_file_not_contains "koji-used" "$TMP/run/x.err"
}

test_a_missing_agy_is_skipped_and_noted() {
  _setup codex
  _run findings
  assert_exit 0 "$RC" "codex answered"
  assert_file_contains "agy: not installed — skipped" "$TMP/run/x.provider"
}

test_the_provider_reads_back_render_safe() {
  # Collection sites read the provider with `read -r B _` — never awk '{print $1}',
  # which the skill renderer strips to '{print }'.
  _setup agy codex
  _run findings
  local B=""; read -r B _ < "$TMP/run/x.provider"
  assert_eq agy "$B" "first token is the provider"
}

# --- fix round: artifacts, quota at exit 0, breaker, model --------------------------
test_every_dispatch_keeps_its_own_numbered_artifacts() {
  _setup agy codex
  _run findings FAKE_AGY_MODE=prose
  _run findings FAKE_AGY_MODE=prose
  [ -f "$TMP/run/x.provider.1.agy.out" ] && [ -f "$TMP/run/x.provider.2.agy.out" ] && _ok \
    || _fail "a retry overwrote the first dispatch's artifacts"
  assert_file_contains "Looks fine to me." "$TMP/run/x.provider.1.agy.out" "the unusable reply is kept for diagnosis"
}

test_an_exit0_quota_refusal_is_reported_as_quota() {
  # codex refuses at exit 0 with "Error [429]"; in JSON mode that reads as the
  # array [429]. Verdict sites classify in --prose mode, so it is a quota.
  _setup agy codex
  printf 'outside_order: codex,agy\n' > "$TMP/state/config.yaml"
  _run verdict FAKE_CODEX_MODE=quota0 FAKE_AGY_MODE=error
  assert_contains "codex: quota" "$(_line1)" "the exit-0 refusal is a quota, not a shape mismatch"
  assert_file_contains "koji-outside: codex failed: quota" "$TMP/run/x.err"
}

test_a_short_quota_refusal_is_not_a_prose_position() {
  _setup codex
  _run prose FAKE_CODEX_MODE=quota0
  assert_exit 75 "$RC" "a refusal never becomes a /triangulate position"
  assert_file_contains "koji-outside: codex failed: quota" "$TMP/run/x.err" "the call site can see why"
  _setup codex
  _run prose FAKE_CODEX_MODE=longquota
  assert_exit 0 "$RC" "a real position that discusses quotas is still a position"
}

test_a_provider_that_timed_out_is_skipped_for_the_rest_of_the_run() {
  _setup agy codex
  TIMEOUT_S=2 _run findings FAKE_AGY_MODE=hang
  assert_contains "codex xhigh — answered after agy: timeout" "$(_line1)" "first dispatch: agy hung, codex answered"
  [ -e "$TMP/run/.outside-timeout-agy" ] && _ok || _fail "no breaker after the timeout"
  assert_file_contains '"event":"init"' "$TMP/run/x.provider.1.agy.events" "the hung attempt's stream is kept"
  rm -f "$TMP/rec/stream.argv"
  _run findings FAKE_AGY_MODE=hang
  assert_contains "codex xhigh — ok" "$(_line1)" "the next dispatch goes straight to codex"
  assert_file_contains "agy: timed out earlier in this run — skipped" "$TMP/run/x.provider"
  if [ -f "$TMP/rec/stream.argv" ]; then _fail "agy was tried first again"; else _ok; fi
  RC=0
  env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings --only agy \
    < "$TMP/prompt" > "$TMP/run/x.raw" 2> "$TMP/run/x.err" || RC=$?
  assert_exit 0 "$RC" "--only keeps its provider, breaker or not"
  if [ -e "$TMP/run/.outside-timeout-agy" ]; then _fail "a usable reply did not clear the breaker"; else _ok; fi
}

test_the_record_names_the_model_that_answered() {
  _setup agy codex
  _run findings
  assert_contains "agy xhigh — ok (gemini-4-neon)" "$(_line1)"
}

test_a_short_position_about_rate_limits_stays_a_position() {
  # Short and full of quota words, but not shaped like a refusal: a real
  # /triangulate position must never be dropped as a quota.
  _setup codex
  _run prose FAKE_CODEX_MODE=shortpos
  assert_exit 0 "$RC" "the position is usable"
  assert_file_contains "token bucket" "$TMP/run/x.raw"
}

test_preflight_names_the_agy_bypass_state() {
  _setup agy codex
  local err
  err=$(env PATH="$PATH_FAKE" "$KOJI/bin/koji-outside-preflight" 2>&1 >/dev/null)
  assert_contains "agy bypass: off" "$err" "off by default, and the line says how to change it"
  assert_contains "koji-config set agy_bypass yes" "$err"
  printf 'agy_bypass: yes\n' > "$TMP/state/config.yaml"
  err=$(env PATH="$PATH_FAKE" "$KOJI/bin/koji-outside-preflight" 2>&1 >/dev/null)
  assert_contains "agy bypass: on" "$err"
  _setup codex
  err=$(env PATH="$PATH_FAKE" "$KOJI/bin/koji-outside-preflight" 2>&1 >/dev/null)
  assert_not_contains "agy bypass" "$err" "no agy installed, no agy line"
}

test_without_bypass_agy_answers_a_read_only_review() {
  _setup agy codex
  _run findings FAKE_AGY_MODE=readstep
  assert_contains "agy xhigh — ok" "$(_line1)" "agy answered without bypass"
  assert_file_contains "agy: no bypass (koji-config agy_bypass is not yes)" "$TMP/run/x.provider"
}

test_without_bypass_a_write_tool_moves_to_codex() {
  _setup agy codex
  _run findings FAKE_AGY_MODE=toolstep
  assert_contains "codex xhigh — answered after agy" "$(_line1)" "the discarded agy reply moved the call to codex"
  assert_file_contains "agy: ⚠ agy used run_command without bypass" "$TMP/run/x.provider"
}

test_a_breaker_skip_with_nothing_left_is_a_timeout() {
  # The hung provider is skipped, not re-run for its full deadline: with no
  # other provider left the call site gets a TIMEOUT at once.
  _setup agy
  TIMEOUT_S=2 _run findings FAKE_AGY_MODE=hang
  assert_exit 124 "$RC" "the first dispatch timed out"
  local t0 t1; t0=$(date +%s)
  _run findings FAKE_AGY_MODE=hang
  t1=$(date +%s)
  assert_exit 124 "$RC" "skipped, so still a timeout"
  [ $((t1 - t0)) -lt 5 ] && _ok || _fail "the skipped provider was run again ($((t1 - t0)) s)"
  assert_contains "none - — skipped: agy timed out earlier in this run" "$(_line1)"
  assert_eq TIMEOUT "$(_state --json-out "$TMP/run/j")" "classifies as TIMEOUT"
}

test_a_wrong_shape_reply_about_rate_limits_is_not_a_quota() {
  # An exit-0 answer in the wrong shape that DISCUSSES rate limits must not
  # turn a later provider's error into a five-hour quota back-off.
  _setup agy codex
  _run findings FAKE_AGY_REPLY='We should add a rate limit and return 429 on overload.' FAKE_CODEX_MODE=error
  assert_contains "agy: reply did not match --expect findings" "$(_line1)"
  assert_eq ERROR "$(_state --json-out "$TMP/run/j")" "ERROR, not QUOTA"
}

test_a_short_position_starting_with_error_is_a_position() {
  _setup codex
  _run prose FAKE_CODEX_MODE=errbudget
  assert_exit 0 "$RC" "'Error budgets …' is a position, not a refusal"
}

test_an_order_with_a_stray_token_keeps_the_valid_ones() {
  _setup agy codex
  printf 'outside_order: codex,gemini\n' > "$TMP/state/config.yaml"
  local o; o=$(env PATH="$PATH_FAKE" "$OUT_EXEC" --order 2>"$TMP/run/o.err")
  assert_eq "codex" "$o" "the valid token stays; agy is not added back"
  assert_file_contains "ignoring 'gemini'" "$TMP/run/o.err"
  printf 'outside_order: codex → agy\n' > "$TMP/state/config.yaml"
  o=$(env PATH="$PATH_FAKE" "$OUT_EXEC" --order 2>/dev/null)
  assert_eq "codex agy" "$o" "the preflight's own display form"
}

test_an_attempt_writes_straight_into_its_artifacts() {
  _setup agy codex
  _run findings FAKE_AGY_MODE=prose
  assert_file_contains "Looks fine to me." "$TMP/run/x.provider.1.agy.out"
  assert_file_contains "koji-used:" "$TMP/run/x.provider.1.agy.err" "the raw stderr, notes included"
}

test_a_sole_provider_answer_about_rate_limits_is_not_a_quota_at_the_call_site() {
  # The wrapper hands an exit-0 wrong-shape reply back unchanged; the call
  # site's classification must read it as malformed (EMPTY), not as QUOTA.
  _setup codex
  _run findings FAKE_CODEX_MODE=rlprose
  assert_exit 0 "$RC" "the last attempt's exit 0 passes through"
  assert_eq EMPTY "$(_state --json-out "$TMP/run/j")" "EMPTY → the malformed-reply retry"
}

# --- tree check: every provider's attempt, a diagnostic, never a gate --------------
test_an_agy_write_during_the_attempt_is_noted_once() {
  _setup agy
  _run findings FAKE_AGY_MODE=write
  assert_exit 0 "$RC" "the reply is kept"
  assert_eq 1 "$(grep -c '⚠ working tree changed' "$TMP/run/x.provider")" "one note, not two"
  assert_file_contains "agy: ⚠ working tree changed during the agy attempt" "$TMP/run/x.provider"
  assert_file_contains "review snapshot may be stale: existing.txt" "$TMP/run/x.provider" "the note names the file"
  git -C "$TMP/repo" checkout -q -- existing.txt
}

test_an_agy_commit_during_the_attempt_is_noted() {
  # The case a content-only digest missed: edit + commit leaves `git diff HEAD` empty.
  _setup agy
  local h1; h1=$(git -C "$TMP/repo" rev-parse HEAD)
  _run findings FAKE_AGY_MODE=commit
  # The commit must really land: on a host that signs every commit it would
  # fail quietly, and this test would then pass on the staged file alone.
  assert_ne "$h1" "$(git -C "$TMP/repo" rev-parse HEAD)" "the fake reviewer's commit landed"
  assert_file_contains "agy: ⚠ working tree changed during the agy attempt" "$TMP/run/x.provider"
  assert_file_contains "stale (HEAD, index or branch changed)" "$TMP/run/x.provider" "no file differs, so the note says what moved instead"
}

test_the_tree_check_follows_the_project_root_not_the_cwd() {
  _setup agy
  RC=0
  ( cd / && env FAKE_AGY_MODE=write PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings \
      < "$TMP/prompt" > "$TMP/run/x.raw" 2> "$TMP/run/x.err" ) || RC=$?
  assert_file_contains "working tree changed during the agy attempt" "$TMP/run/x.provider" "measured in PROJECT_ROOT"
  assert_file_contains "stale: existing.txt" "$TMP/run/x.provider" "the manifest is taken in PROJECT_ROOT too"
  git -C "$TMP/repo" checkout -q -- existing.txt
}

test_a_codex_attempt_gets_the_same_check() {
  # codex's -s read-only stops codex writing, not concurrent work.
  _setup codex
  _run findings FAKE_CODEX_MODE=write
  assert_exit 0 "$RC" "the reply is kept"
  assert_eq 1 "$(grep -c '⚠ working tree changed' "$TMP/run/x.provider")" "one note"
  assert_file_contains "codex: ⚠ working tree changed during the codex attempt" "$TMP/run/x.provider"
  assert_file_contains "stale: codex-wrote.txt" "$TMP/run/x.provider" "an untracked file is named"
  rm -f "$TMP/repo/codex-wrote.txt"
}

# --- a findings reply whose only fault is its JSON escapes (issue #5 ask 8) ------
test_a_markdown_escape_in_a_finding_is_repaired_not_dropped() {
  _setup agy codex
  _run findings FAKE_AGY_REPLY='[{"severity":"medium","file":"a.md","line":2,"category":"docs","description":"table cell a \| b"}]'
  assert_exit 0 "$RC" "agy's reply is used"
  assert_contains "agy xhigh — ok" "$(_line1)" "codex never starts"
  assert_file_contains "agy: repaired invalid JSON escapes in its findings array" "$TMP/run/x.provider"
  assert_eq 'table cell a \| b' "$(_field description)" "stdout is the repaired array, and it parses"
  assert_file_contains 'a \| b' "$TMP/run/x.provider.1.agy.out" "the raw reply stays next to the record"
}
_field() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[0][sys.argv[2]])' "$TMP/run/x.raw" "$1" 2>&1; }

test_a_backtick_escape_from_a_live_run_parses_on_stdout() {
  # 2026-12-08: agy wrote \` inside a quoted doc comment; the caller's json.load failed.
  _setup agy codex
  _run findings FAKE_AGY_REPLY='[{"severity":"high","file":"a.rs","line":3,"category":"bug","description":"answers \`cancelled\` keeps"}]'
  assert_exit 0 "$RC"
  assert_eq 'answers \`cancelled\` keeps' "$(_field description)" "stdout parses as JSON"
}

test_a_rare_high_reaches_stdout_uncapped() {
  # The walk's own check caps a copy; the caller's check must see the reply as
  # given, so it applies the cap itself and logs it.
  _setup agy codex
  _run findings FAKE_AGY_REPLY='[{"severity":"high","likelihood":"rare","file":"a.py","line":1,"category":"bug","description":"x"}]'
  assert_exit 0 "$RC"
  assert_eq high "$(_field severity)" "the reviewer's severity reaches the caller"
}

test_findings_that_do_not_parse_are_named_in_the_record() {
  _setup agy codex
  _run findings FAKE_AGY_REPLY='[{"severity":"high","file":"a.py","line":1,"category":"bug","description":"a 5" screen"}]'
  assert_contains "answered after agy: reply did not match --expect findings" "$(_line1)" "the walk still moves on"
  assert_file_contains "agy: its reply holds a findings array that did not parse" "$TMP/run/x.provider" "the findings are not lost silently"
}

test_stray_quotes_are_mended_for_findings_only() {
  _setup agy codex
  _run findings FAKE_AGY_REPLY='[{"severity":"high","file":"a.py","line":1,"category":"bug","description":"calls `f("x")` twice"}]'
  assert_exit 0 "$RC"
  assert_contains "agy" "$(_line1)" "agy's own review counts: no second one is paid for"
  assert_eq 'calls `f("x")` twice' "$(_field description)" "the caller gets the mended array"
  assert_file_contains "agy: escaped stray quotes in its findings array" "$TMP/run/x.provider" "and the record says so"
  assert_eq 1 "$(cat "$TMP"/run/x.provider.*.agy.out | grep -c 'f("x")')" "the raw reply is kept as it came"
  _setup agy codex
  _run consult FAKE_AGY_REPLY='[{"fingerprint":"a.py:1:bug","verdict":"WITHDRAW","guidance":"says "x""}]'
  assert_contains "answered after agy: reply did not match --expect consult" "$(_line1)" "a verdict is never mended"
}

test_an_untouched_tree_gives_no_note() {
  _setup agy codex
  _run findings
  assert_file_not_contains "working tree changed" "$TMP/run/x.provider"
  assert_file_not_contains "tree check skipped" "$TMP/run/x.provider"
}

test_a_record_inside_the_reviewed_tree_skips_the_check() {
  # Each attempt's .out/.err streams into the record's directory: inside the
  # tree it would move the digest on every call.
  _setup codex
  mkdir -p "$TMP/repo/in-tree-run"
  RC=0
  env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/repo/in-tree-run/x.provider" --expect findings \
    < "$TMP/prompt" > "$TMP/run/x.raw" 2> "$TMP/run/x.err" || RC=$?
  assert_exit 0 "$RC"
  assert_file_contains "tree check skipped — the record or TMPDIR is inside the reviewed tree" "$TMP/repo/in-tree-run/x.provider"
  assert_file_not_contains "⚠" "$TMP/repo/in-tree-run/x.provider" "no false warning"
  rm -rf "$TMP/repo/in-tree-run"
}

test_a_tmpdir_inside_the_reviewed_tree_skips_the_check() {
  # The fingerprint's temp list goes to TMPDIR: inside the tree, its random
  # name would enter the digest.
  _setup codex
  mkdir -p "$TMP/repo/in-tree-tmp"
  _run findings TMPDIR="$TMP/repo/in-tree-tmp"
  assert_exit 0 "$RC"
  assert_file_contains "tree check skipped" "$TMP/run/x.provider"
  assert_file_not_contains "⚠" "$TMP/run/x.provider" "no false warning"
  rm -rf "$TMP/repo/in-tree-tmp"
}

test_an_ignored_record_dir_inside_the_tree_keeps_the_check() {
  _setup codex
  mkdir -p "$TMP/repo/ignored-run"
  grep -qx 'ignored-run/' "$TMP/repo/.git/info/exclude" 2>/dev/null || printf 'ignored-run/\n' >> "$TMP/repo/.git/info/exclude"
  RC=0
  env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/repo/ignored-run/x.provider" --expect findings \
    < "$TMP/prompt" > "$TMP/run/x.raw" 2> "$TMP/run/x.err" || RC=$?
  assert_exit 0 "$RC"
  assert_file_not_contains "tree check skipped" "$TMP/repo/ignored-run/x.provider" "the check ran"
  assert_file_not_contains "⚠" "$TMP/repo/ignored-run/x.provider" "its own files did not trip it"
  rm -rf "$TMP/repo/ignored-run"
}

# --- codex in --json mode: only its terminal error text reaches the classifier ----
_quota_prompt() {   # a prompt full of the words a quota scan looks for
  printf 'Review this rate limiter.\nquota: 429 Too Many Requests\nYou have hit your usage limit\nrate limit exceeded\n' > "$TMP/prompt"
}

test_the_record_names_no_codex_model() {
  # --json reports no model; the config file is only a hint (a project config can override it).
  _setup codex
  _run findings
  assert_eq "codex xhigh — ok" "$(_line1)"
  assert_contains "--json" "$(cat "$TMP/rec/codex.argv")" "codex runs in --json mode"
  assert_contains "-o " "$(cat "$TMP/rec/codex.argv")" "the reply comes from -o"
}

test_a_failure_on_a_quota_heavy_prompt_is_an_error_not_a_quota() {
  # The bug the size probe found: codex's human-mode stderr echoed the prompt,
  # and a refused 1.3 MB prompt full of "quota" was labeled QUOTA.
  _setup codex
  _quota_prompt
  _run findings FAKE_CODEX_MODE=inputlarge
  assert_exit 1 "$RC"
  assert_eq ERROR "$(_state)" "an input that is too large is an error"
  assert_contains "codex: error (exit 1)" "$(_line1)"
}

test_a_wrong_shape_reply_on_a_quota_heavy_prompt_is_empty_not_a_quota() {
  _setup codex
  _quota_prompt
  _run findings FAKE_CODEX_MODE=prose
  assert_exit 0 "$RC"
  assert_eq EMPTY "$(_state --json-out "$TMP/run/j")" "the malformed-reply retry, not a back-off"
}

test_a_usage_limit_is_a_quota() {
  _setup codex
  _run findings FAKE_CODEX_MODE=quota
  assert_exit 1 "$RC"
  assert_eq QUOTA "$(_state)"
  assert_file_contains "codex: You’ve hit your usage limit" "$TMP/run/x.err" "the turn.failed message is handed on"
}

test_a_request_level_429_is_a_quota() {
  _setup codex
  _run findings FAKE_CODEX_MODE=reqerr429
  assert_eq QUOTA "$(_state)"
  assert_file_contains "Error: turn/start: turn/start failed: exceeded retry limit" "$TMP/run/x.err"
}

test_a_recovered_429_then_a_wrong_shape_reply_is_empty_not_a_quota() {
  _setup codex
  _run findings FAKE_CODEX_MODE=recovered429
  assert_exit 0 "$RC"
  assert_eq EMPTY "$(_state --json-out "$TMP/run/j")"
  assert_file_not_contains "429" "$TMP/run/x.err" "a recovered error never reaches the classifier"
  assert_file_contains "429" "$TMP/run/x.provider.1.codex.events" "it stays in the events file"
}

test_a_recovered_429_then_a_timeout_is_a_timeout() {
  _setup codex
  TIMEOUT_S=2 _run findings FAKE_CODEX_MODE=recovered429hang
  assert_exit 124 "$RC" "the timeout's status survives the event parsing"
  assert_eq TIMEOUT "$(_state)" "not QUOTA"
  if [ -e "$TMP/run/.outside-timeout-codex" ]; then _ok; else _fail "the breaker mark was not set"; fi
  assert_file_contains '"type":"agent_mes' "$TMP/run/x.provider.1.codex.events" "the cut-off event is kept for inspection"
}

test_the_record_says_why_codex_did_not_start() {
  _setup codex
  _run findings FAKE_CODEX_MODE=nostart
  assert_exit 1 "$RC"; assert_eq ERROR "$(_state)" "a 429 in a startup warning is not a quota"
  assert_contains "none - — codex: error (exit 1)" "$(_line1)"
  assert_file_contains "codex: codex did not start: Not inside a trusted directory" "$TMP/run/x.provider"
  assert_file_not_contains "429" "$TMP/run/x.provider" "no log line in the record"
  assert_file_not_contains "Not inside" "$TMP/run/x.err" "a note, never an error line the classifier reads"
  local m; for m in startlate reqerr429 error; do
    _setup codex; _run findings FAKE_CODEX_MODE="$m"; assert_file_not_contains "did not start" "$TMP/run/x.provider" "$m"
  done
  _setup codex; _run findings FAKE_CODEX_MODE=nostart FAKE_CODEX_RC=124; assert_file_not_contains "did not start" "$TMP/run/x.provider" "a timeout has its own reason"
}

test_codex_s_stderr_tracing_never_reaches_the_classifier() {
  # A failed model-catalog refresh is logged on stderr, and codex goes on.
  _setup codex
  _run findings FAKE_CODEX_MODE=tracing429
  assert_eq EMPTY "$(_state --json-out "$TMP/run/j")"
  assert_file_not_contains "429" "$TMP/run/x.err"
  assert_file_contains "failed to refresh the model catalog" "$TMP/run/x.provider.1.codex.stderr" "kept as codex's raw stderr"
}

test_a_model_reroute_is_noted() {
  _setup codex
  _run findings FAKE_CODEX_MODE=reroute
  assert_exit 0 "$RC"
  assert_eq "codex xhigh — ok" "$(_line1)"
  assert_file_contains "codex: model rerouted: gpt-a -> gpt-b (capacity)" "$TMP/run/x.provider"
}

test_a_content_filter_refusal_is_named_in_the_record() {
  # I3: codex retries a provider content-filter refusal once; if still refused,
  # the record still names the filter and the classifier's state stays ERROR.
  _setup codex
  _run findings FAKE_CODEX_MODE=filtered
  assert_exit 1 "$RC" "codex's own exit code"
  assert_eq "2" "$(wc -l < "$TMP/rec/codex.calls" | tr -d ' ')" "codex retried once after content filter"
  assert_eq "none - — codex: refused by the provider's filter" "$(_line1)"
  assert_file_contains "codex: codex hit provider content filter — one retry" "$TMP/run/x.provider" "retry note in record"
  [ -f "$TMP/run/x.provider.1.codex.try1.events" ] && _ok || _fail "try1 events preserved"
  assert_file_contains "koji-outside: codex failed: refused by the provider's filter" "$TMP/run/x.err"
  assert_eq ERROR "$(_state)" "the classifier's state is unchanged"
  _setup codex
  _run findings FAKE_CODEX_MODE=filtered-once
  assert_exit 0 "$RC" "retry after transient content filter succeeds"
  assert_eq "2" "$(wc -l < "$TMP/rec/codex.calls" | tr -d ' ')" "two codex calls total"
  assert_contains "codex " "$(_line1)" "codex answered"
  assert_file_contains "codex: codex hit provider content filter — one retry" "$TMP/run/x.provider"
  _setup codex
  _run findings FAKE_CODEX_MODE=quotedfilter
  assert_eq "none - — codex: error (exit 1)" "$(_line1)" "the phrase in a reply on stdout is not a refusal"
}

test_an_agy_network_error_gets_one_fresh_call_in_the_record() {
  _setup agy codex
  TIMEOUT_S=300 _run findings FAKE_AGY_MODE=neterr-once
  assert_exit 0 "$RC"
  assert_contains "agy xhigh — ok (gemini-4-neon)" "$(_line1)" "agy answered on its fresh call"
  assert_file_contains "agy: agy hit a transient network error — one fresh call" "$TMP/run/x.provider"
  assert_file_contains "network issue" "$TMP/run/x.provider.1.agy.try1.events" "the first try's stream sits next to the record"
  assert_file_contains "dial tcp" "$TMP/run/x.provider.1.agy.try1.stderr"
  if [ -f "$TMP/rec/codex.argv" ]; then _fail "codex was started although agy answered"; else _ok; fi
}

# --- a prompt over codex's limit goes by file ---------------------------------------
_inline_chars() {   # the characters codex received inline on the last run
  python3 -c 'import sys; print(len(open(sys.argv[1], encoding="utf-8", newline="").read()))' "$TMP/rec/codex.stdin"
}

test_exactly_the_cap_goes_inline_and_one_more_goes_by_file() {
  _setup codex
  printf 'REVIEW-THIS-BODY\n' > "$TMP/prompt"
  _run findings
  local n; n=$(_inline_chars)
  _run findings KOJI_CODEX_MAX_PROMPT="$n"
  assert_file_contains "REVIEW-THIS-BODY" "$TMP/rec/codex.stdin" "at the cap: inline"
  if [ -e "$TMP/rec/codex.taskpath" ]; then _fail "a prompt at the cap went by file"; else _ok; fi
  _run findings KOJI_CODEX_MAX_PROMPT="$((n - 1))"
  assert_exit 0 "$RC"
  assert_file_not_contains "REVIEW-THIS-BODY" "$TMP/rec/codex.stdin" "over the cap: only a pointer inline"
  assert_file_contains "Read files only under the repository at $TMP/repo" "$TMP/rec/codex.stdin" "the boundary stays inline"
  assert_file_contains "REVIEW-THIS-BODY" "$TMP/rec/codex.taskcopy" "the body was in the task file"
  assert_contains "$TMP/repo/.git/koji-codex." "$(cat "$TMP/rec/codex.taskpath")" "inside .git"
  if [ -e "$(cat "$TMP/rec/codex.taskpath")" ]; then _fail "the task file was left behind"; else _ok; fi
  assert_file_contains "codex: codex reads this" "$TMP/run/x.provider" "the handover is noted"
}

test_a_crlf_counts_as_two_characters_at_the_cap() {
  # codex receives the text as is: each CRLF is two characters. Counted as one,
  # a prompt one over the cap would go inline and be refused.
  _setup codex
  printf 'REVIEW-THIS-BODY\r\nsecond line\r\n' > "$TMP/prompt"
  _run findings
  local n; n=$(_inline_chars)
  _run findings KOJI_CODEX_MAX_PROMPT="$n"
  if [ -e "$TMP/rec/codex.taskpath" ]; then _fail "a CRLF prompt at the cap went by file"; else _ok; fi
  _run findings KOJI_CODEX_MAX_PROMPT="$((n - 1))"
  assert_file_contains "REVIEW-THIS-BODY" "$TMP/rec/codex.taskcopy" "one over the cap (CRLFs counted as two) goes by file"
}

_run_in() {   # _run_in <checkout> [VAR=value ...]  →  RC, $TMP/run/x.{raw,err,provider}
  local co="$1"; shift
  rm -f "$TMP/rec/codex.taskpath" "$TMP/rec/codex.taskcopy"; RC=0
  env "$@" PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$co" "$TMP/run/x.provider" --expect findings \
    < "$TMP/prompt" > "$TMP/run/x.raw" 2> "$TMP/run/x.err" || RC=$?
}
_goes_by_file_in() {   # _goes_by_file_in <git dir> <label> — after _run_in: the body went through a file there, now gone
  assert_exit 0 "$RC" "$2: $(cat "$TMP/run/x.err")"
  assert_contains "$(cd "$1" && pwd -P)/koji-codex." "$(cat "$TMP/rec/codex.taskpath" 2>/dev/null)" "$2: in its own git directory"
  assert_file_contains "REVIEW-THIS-BODY" "$TMP/rec/codex.taskcopy" "$2: the whole body"
  assert_file_contains "You may read that one file even when it is outside the repository folder" "$TMP/rec/codex.stdin" "$2"
  if [ -e "$(dirname "$(cat "$TMP/rec/codex.taskpath")")" ]; then _fail "$2: the task folder was left behind"; else _ok; fi
}

test_a_linked_worktree_goes_by_file_over_the_cap() {
  _setup codex
  [ -e "$TMP/wt/.git" ] || git -C "$TMP/repo" worktree add -q "$TMP/wt" 2>/dev/null
  printf 'REVIEW-THIS-BODY\n' > "$TMP/prompt"
  RC=0
  env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/wt" "$TMP/run/x.provider" --expect findings \
    < "$TMP/prompt" > "$TMP/run/x.raw" 2> "$TMP/run/x.err" || RC=$?
  assert_exit 0 "$RC" "under the cap a worktree loses nothing"
  local gd; gd=$(git -C "$TMP/wt" rev-parse --absolute-git-dir)
  _run_in "$TMP/wt" KOJI_CODEX_MAX_PROMPT=10
  _goes_by_file_in "$gd" "a linked worktree"
  assert_eq "" "$(git -C "$TMP/wt" status --porcelain)" "git status never sees it"
  # An inherited GIT_DIR (a git hook sets it) must not send the prompt to another checkout.
  [ -d "$TMP/other/.git" ] || git init -q "$TMP/other"
  _run_in "$TMP/wt" KOJI_CODEX_MAX_PROMPT=10 GIT_DIR="$TMP/other/.git"
  assert_contains "$(cd "$gd" && pwd -P)/koji-codex." "$(cat "$TMP/rec/codex.taskpath" 2>/dev/null)" "GIT_DIR is ignored"
  # A git directory koji cannot write: no handover, no call.
  chmod 555 "$gd"
  if [ -w "$gd" ]; then _ok; else   # root can always write
    _run_in "$TMP/wt" KOJI_CODEX_MAX_PROMPT=10
    assert_exit 75 "$RC" "an unwritable git directory: no call"
    assert_file_contains "cannot go by file" "$TMP/run/x.err"
    assert_file_contains "codex: codex skipped" "$TMP/run/x.provider"
  fi
  chmod 755 "$gd"
}

test_a_submodule_goes_by_file_over_the_cap() {
  _setup codex
  printf 'REVIEW-THIS-BODY\n' > "$TMP/prompt"
  local g=(git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c protocol.file.allow=always)
  rm -rf "$TMP/lib" "$TMP/super"; git init -q "$TMP/lib"; git init -q "$TMP/super"
  ( cd "$TMP/lib" && echo a > a && "${g[@]}" add a && "${g[@]}" commit -qm a )
  ( cd "$TMP/super" && "${g[@]}" submodule add -q "$TMP/lib" sub && "${g[@]}" commit -qm sub ) >/dev/null 2>&1
  [ -f "$TMP/super/sub/.git" ]; assert_exit 0 $? "the submodule has a .git file"
  _run_in "$TMP/super/sub" KOJI_CODEX_MAX_PROMPT=10
  _goes_by_file_in "$TMP/super/.git/modules/sub" "a submodule"
}

# --- --leg: the review legs (0.13.0) -------------------------------------------------------
_runleg() {   # _runleg <expect> <leg-args...> -- [VAR=value ...]  →  RC, $TMP/run/x.{raw,err,provider}
  local expect="$1"; shift
  local legargs=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do legargs+=("$1"); shift; done
  [ "$#" -gt 0 ] && shift
  RC=0
  env "$@" PATH="$PATH_FAKE" "$OUT_EXEC" "${TIMEOUT_S:-30}" xhigh "$TMP/repo" "$TMP/run/x.provider" --expect "$expect" "${legargs[@]}" \
    < "$TMP/prompt" > "$TMP/run/x.raw" 2> "$TMP/run/x.err" || RC=$?
}

test_setup_resolves_every_candidate_and_replay() {
  _setup agy codex
  local s="$TMP/run/duet-setup" record="$TMP/run/x.provider"
  echo 'codex|high|max|opus|one|none|agy=gemini-4-carbon:high,codex=gpt-5.5:max' > "$s"
  _runleg findings --setup "$s" --leg outside -- FAKE_AGY_MODE=quota
  assert_exit 0 "$RC" "$(cat "$TMP/run/x.err")"
  assert_file_contains '--model gemini-4-carbon' "$TMP/rec/stream.argv"
  assert_file_contains '--effort high' "$TMP/rec/stream.argv"
  assert_file_contains '--model gpt-5.5' "$TMP/rec/codex.argv"
  assert_file_contains 'model_reasoning_effort="max"' "$TMP/rec/codex.argv"
  assert_contains 'codex max — answered after agy:' "$(_line1)"
  local chk
  chk=$(python3 -c 'import json,sys
a, c = json.load(open(sys.argv[1]))["attempts"]
assert a["requested_effort"] == "high" and a["flagged_model"] == "gemini-4-carbon"
assert c["requested_effort"] == c["flagged_effort"] == "max"
assert c["flagged_model"] == "gpt-5.5" and c["observed_model"] is None
print("ok")' "$record.meta.json")
  assert_eq ok "$chk"
  cp "$record.meta.json" "$TMP/meta-before"
  _runleg findings --setup "$s" --leg outside --replay
  assert_exit 0 "$RC" "$(cat "$TMP/run/x.err")"
  assert_eq "$(cat "$TMP/meta-before")" "$(cat "$record.meta.json")" "replay keeps the per-attempt efforts"
  echo 'codex|high|max|opus|one|none|agy=gemini-4-neon:high,codex=gpt-5.5:max' > "$s"
  _runleg findings --setup "$s" --leg outside --replay
  assert_exit 81 "$RC" "a changed model is a different request"
}

test_angle_settings_stay_on_the_selected_call() {
  _setup agy codex claude
  local s="$TMP/run/duet-setup"
  echo 'codex|high|max|opus|both|agy:xhigh+codex:high+claude-cli:high|agy=gemini-4-neon:high,agy.2=max:1200,claude=sonnet:xhigh,claude.1=max:1120' > "$s"
  _runleg findings --setup "$s" --leg agy --angle 2 -- FAKE_AGY_EFFORTS=high,xhigh,max
  assert_exit 0 "$RC" "$(cat "$TMP/run/x.err")"
  assert_file_contains '--effort max' "$TMP/rec/stream.argv"
  _runleg findings --setup "$s" --leg agy --angle 1 --replay
  assert_exit 81 "$RC" "replay may not substitute another angle"
  _runleg findings --setup "$s" --leg agy --angle 1
  assert_file_contains '--effort xhigh' "$TMP/rec/stream.argv"
  _runleg findings --setup "$s" --leg agy --angle 12
  assert_exit 0 "$RC" "a file group above 5: $(cat "$TMP/run/x.err")"
  _runleg findings --setup "$s" --leg agy --angle 0
  assert_exit 79 "$RC"
  _runleg cross --setup "$s" --leg agy
  assert_file_contains '--effort high' "$TMP/rec/stream.argv"
  _runleg findings --setup "$s" --leg claude --angle 1 -- CODEX_THREAD_ID=t
  assert_exit 0 "$RC" "$(cat "$TMP/run/x.err")"
  assert_file_contains '--effort max' "$TMP/rec/argv.txt"
  assert_file_contains '--model sonnet' "$TMP/rec/argv.txt"
  _runleg findings --setup "$s" --leg codex --angle 1
  assert_file_not_contains '--model ' "$TMP/rec/codex.argv" "an unpinned Codex keeps its own model"
}

test_a_setup_that_names_one_provider_never_calls_another() {
  _setup agy codex claude
  local s="$TMP/run/duet-setup"
  echo 'codex|high|max|opus|codex|codex|arbiter=agy' > "$s"
  _runleg findings --setup "$s"
  assert_exit 0 "$RC" "$(cat "$TMP/run/x.err")"
  assert_contains "codex " "$(_line1)" "no leg given: pinned by the setup"
  _runleg findings --setup "$s" --leg codex --angle 2
  assert_exit 0 "$RC" "an angle of its fan-out"
  _runleg findings --setup "$s" -- FAKE_CODEX_MODE=quota
  assert_contains "none " "$(_line1)" "a failure is never handed to the next provider"
  _runleg findings --setup "$s" --leg outside;  assert_exit 79 "$RC" "the walk"
  _runleg findings --setup "$s" --leg agy;      assert_exit 79 "$RC" "another leg"
  _runleg consult  --setup "$s" --only agy;     assert_exit 79 "$RC" "another pin"
  assert_file_contains "allows codex only, not 'agy'" "$TMP/run/x.err"
  [ ! -e "$TMP/rec/stream.argv" ]; assert_exit 0 $? "agy was never called"
  _runleg arbiter --setup "$s" --only agy -- FAKE_AGY_REPLY='[{"fp":"x","ruling":"fix","reason":"r"}]'
  [ -e "$TMP/rec/stream.argv" ]; assert_exit 0 $? "the arbiter is its own explicit choice"
}

test_no_call_on_invalid_or_missing_settings() {
  _setup agy codex
  local s="$TMP/run/duet-setup"
  _runleg findings --setup "$s" --leg agy
  assert_exit 79 "$RC" "missing setup"
  echo 'both|max|high|inherit|both|agy|agy=claude-opus-5:high' > "$s"
  _runleg findings --setup "$s" --leg agy
  assert_exit 79 "$RC" "invalid model"
  echo 'both|max|high|inherit|both|agy|arbiter=agy' > "$s"
  _runleg arbiter --setup "$s" --only codex
  assert_exit 79 "$RC" "arbiter cannot switch"
  _runleg arbiter --setup "$s" --only agy -- KOJI_LEAD_FAMILY=gemini
  assert_exit 78 "$RC" "arbiter cannot be an outside call to the lead's CLI"
  echo gemini > "$TMP/run/exclude-families"
  _runleg arbiter --setup "$s" --only agy
  assert_exit 78 "$RC" "arbiter cannot be an excluded family"
  [ ! -f "$TMP/rec/codex.argv" ] && [ ! -f "$TMP/rec/stream.argv" ] && _ok || _fail "an invalid call ran"
}

test_leg_outside_walks_the_order_with_the_breaker() {
  _setup agy codex
  : > "$TMP/run/.outside-timeout-agy"
  _runleg findings --leg outside
  assert_exit 0 "$RC"
  assert_contains "codex xhigh — ok" "$(_line1)" "the marked provider is skipped"
  assert_file_contains "agy: timed out earlier in this run — skipped" "$TMP/run/x.provider"
  if [ -f "$TMP/rec/stream.argv" ]; then _fail "agy ran although the breaker marked it"; else _ok; fi
}

test_leg_agy_runs_even_when_marked() {
  # In the pair a breaker skip would drop a whole family: a pinned leg always runs.
  _setup agy codex
  : > "$TMP/run/.outside-timeout-agy"
  _runleg findings --leg agy
  assert_exit 0 "$RC" "the pinned leg answered"
  assert_contains "agy xhigh — ok" "$(_line1)"
  if [ -e "$TMP/run/.outside-timeout-agy" ]; then _fail "a usable reply did not clear the mark"; else _ok; fi
  if [ -f "$TMP/rec/codex.argv" ]; then _fail "codex ran on agy's leg"; else _ok; fi
}

test_leg_codex_never_falls_back_to_agy() {
  _setup agy codex
  _runleg findings --leg codex -- FAKE_CODEX_MODE=quota
  assert_ne 0 "$RC" "the pinned provider failed"
  if [ -f "$TMP/rec/stream.argv" ]; then _fail "agy answered codex's leg"; else _ok; fi
  assert_contains "none - —" "$(_line1)"
  assert_eq QUOTA "$(echo "$RC" > "$TMP/run/x.exit"; _state --json-out "$TMP/run/j")" "the quota is the leg's own state"
}

test_leg_takes_exactly_one_known_value() {
  _setup agy codex
  local bad
  for bad in "" gemini gpt; do
    _runleg findings --leg "$bad"
    assert_exit 79 "$RC" "--leg [$bad]"
  done
  _runleg findings --leg agy --only agy
  assert_exit 79 "$RC" "--leg and --only together"
  assert_file_contains "give --leg or --only, not both" "$TMP/run/x.err"
  _runleg findings --leg
  assert_exit 79 "$RC" "--leg without a value"
  if [ -f "$TMP/rec/stream.argv" ] || [ -f "$TMP/rec/codex.argv" ]; then _fail "a refused call reached a provider"; else _ok; fi
}

# --- a saved order with no voice for this lead ---------------------------------------
test_a_saved_order_with_no_voice_for_the_lead_walks_the_default() {
  _setup agy codex claude
  "$KOJI/bin/koji-config" set outside_order codex >/dev/null
  assert_eq "agy claude" "$(env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$OUT_EXEC" --order)" "--order"
  assert_eq "agy claude" "$(env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$OUT_EXEC" --available)" "--available"
  assert_eq "codex" "$(env PATH="$PATH_FAKE" "$OUT_EXEC" --order)" "a Claude Code lead keeps its saved order"
  _run prose CODEX_THREAD_ID=t
  assert_exit 0 "$RC" "the walk finds a voice"
  assert_contains "agy " "$(_line1)" "agy answered"
  assert_file_contains "outside_order (codex) has no voice for a Codex lead — walked agy,claude" "$TMP/run/x.provider" "the record says so"
  if _started codex; then _fail "codex ran under a codex lead"; else _ok; fi

  # P5: preflight also prints the fallback warning.
  local pf_err=""
  pf_err="$(env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$KOJI/bin/koji-outside-preflight" 2>&1 >/dev/null || true)"
  assert_contains "outside_order (codex) has no voice for a Codex lead — walked agy,claude" "$pf_err" "preflight prints fallback warning"
}

test_meta_json_separates_requested_flagged_and_observed() {
  # M2: meta.json keeps requested, flagged, and observed effort/model separate.
  _setup agy claude
  _run prose FAKE_AGY_EFFORTS="low,medium,high" FAKE_AGY_MODEL="gemini-4-neon"
  assert_exit 0 "$RC"
  [ -f "$TMP/run/x.provider.meta.json" ] && _ok || _fail "meta.json created"
  local chk
  chk="$("$KOJI/bin/koji-py" -c '
import json, sys
d = json.load(open(sys.argv[1]))
a = d["attempts"][0]
assert d["requested_effort"] == "xhigh"
assert a["provider"] == "agy"
assert a["requested_effort"] == "xhigh"
assert a["flagged_effort"] == "high"
assert a["observed_effort"] is None
assert a["flagged_model"] == "gemini-4-neon"
assert a["observed_model"] is None
assert a["usable"] is True
print("ok")
' "$TMP/run/x.provider.meta.json")"
  assert_eq "ok" "$chk" "agy meta separates requested/flagged/observed"

  _setup claude
  _run prose CODEX_THREAD_ID=t
  assert_exit 0 "$RC"
  chk="$("$KOJI/bin/koji-py" -c '
import json, sys
d = json.load(open(sys.argv[1]))
a = d["attempts"][0]
assert a["provider"] == "claude"
assert a["observed_effort"] is None
assert a["flagged_model"] is None
assert a["observed_model"] is not None
print("ok")
' "$TMP/run/x.provider.meta.json")"
  assert_eq "ok" "$chk" "claude meta records observed_model without fabricating observed_effort"
}

test_exclude_families_file_blocks_prior_author_family() {
  # R1: $RECORD_DIR/exclude-families excludes prior authoring families across fresh shells.
  _setup agy codex claude
  printf 'claude\n' > "$TMP/run/exclude-families"
  _run prose CODEX_THREAD_ID=t
  assert_exit 0 "$RC" "walk skips both codex (lead) and claude (excluded), uses agy"
  assert_contains "agy " "$(_line1)" "agy answered"
  if _started claude; then _fail "excluded claude ran"; else _ok; fi

  # Pinned --only on an excluded family refuses with exit 78.
  _setup agy codex claude
  printf 'claude\n' > "$TMP/run/exclude-families"
  RC=0
  env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect prose --only claude \
    < "$TMP/prompt" > "$TMP/run/x.raw" 2> "$TMP/run/x.err" || RC=$?
  assert_exit 78 "$RC" "excluded --only claude refused with 78"
}

test_ssh_invalid_lead_family_gives_env_hint_not_koji_lead_set() {
  # P6 #4: marker-free SSH session with KOJI_LEAD_FAMILY=codex gets KOJI_LEAD_FAMILY hint, not koji-lead set.
  _setup agy codex
  local pf_err="" rc=0
  pf_err="$(env KOJI_LEAD_FAMILY=codex PATH="$PATH_FAKE" "$KOJI/bin/koji-outside-preflight" 2>&1)" || rc=$?
  assert_exit 78 "$rc" "invalid KOJI_LEAD_FAMILY exits 78"
  assert_contains "KOJI_LEAD_FAMILY=claude|gpt|gemini" "$pf_err" "env hint shown"
  case "$pf_err" in *"koji-lead set"*) _fail "must not suggest koji-lead set for env harness" ;; *) _ok ;; esac
}

test_replay_reconstructs_completed_walk_with_zero_cli_calls_and_enforces_invariants() {
  # R4: wrap fake-agy with an invocation counter to prove --replay runs ZERO provider CLIs.
  _setup agy codex
  mv "$TMP/fake/agy" "$TMP/fake/agy.real"
  cat > "$TMP/fake/agy" <<FAKE
#!/usr/bin/env bash
echo x >> "$TMP/agy.calls"
exec "$TMP/fake/agy.real" "\$@"
FAKE
  chmod +x "$TMP/fake/agy"
  rm -f "$TMP/agy.calls"

  _run findings FAKE_AGY_REPLY='[]'
  assert_exit 0 "$RC" "initial dispatch succeeds"
  local CALLS1; CALLS1="$(wc -l < "$TMP/agy.calls" | tr -d ' ')"
  assert_eq "1" "$(wc -l < "$FAKE_AGY_DIR/stream.calls" | tr -d ' ')" "initial dispatch invoked agy stream once"
  [ -f "$TMP/run/x.provider.dispatch.json" ] && _ok || _fail "dispatch journal created"
  [ -f "$TMP/run/x.provider.1.agy.exit" ] && _ok || _fail "durable attempt .exit created"

  # 1. Crash after walk_done: true (simulate lost x.raw / x.provider) -> --replay succeeds with ZERO CLI calls!
  rm -f "$TMP/run/x.raw" "$TMP/run/x.provider" "$TMP/run/x.provider.meta.json"
  RC=0
  env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings --replay \
    < "$TMP/prompt" > "$TMP/run/x.raw" 2> "$TMP/run/x.err" || RC=$?
  assert_exit 0 "$RC" "replay returns 0"
  assert_eq "$CALLS1" "$(wc -l < "$TMP/agy.calls" | tr -d ' ')" "replay made ZERO provider CLI calls (not even lookups)"
  assert_eq "1" "$(wc -l < "$FAKE_AGY_DIR/stream.calls" | tr -d ' ')" "replay stream counter == 1"
  assert_contains "agy " "$(_line1)" "replay restored .provider"
  [ -f "$TMP/run/x.provider.meta.json" ] && _ok || _fail "replay restored .meta.json"
  assert_eq "[]" "$(tr -d '[:space:]' < "$TMP/run/x.raw")" "replay restored stdout"

  # Save valid record content to verify exit 81 never overwrites $RECORD.
  local saved_rec; saved_rec="$(cat "$TMP/run/x.provider")"

  # 2. Mutated prompt -> exit 81, $RECORD untouched!
  printf 'different prompt\n' > "$TMP/prompt2"
  RC=0
  env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings --replay \
    < "$TMP/prompt2" > "$TMP/run/r.out" 2> "$TMP/run/r.err" || RC=$?
  assert_exit 81 "$RC" "mutated prompt exits 81"
  assert_eq "$saved_rec" "$(cat "$TMP/run/x.provider")" "prompt mismatch leaves record untouched"

  # 3. Different --only pin -> exit 81, $RECORD untouched!
  RC=0
  env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings --only agy --replay \
    < "$TMP/prompt" > "$TMP/run/r.out" 2> "$TMP/run/r.err" || RC=$?
  assert_exit 81 "$RC" "different pin exits 81"
  assert_eq "$saved_rec" "$(cat "$TMP/run/x.provider")" "pin mismatch leaves record untouched"

  # 4. Different lead family -> exit 81, $RECORD untouched!
  RC=0
  env CODEX_THREAD_ID=t PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings --replay \
    < "$TMP/prompt" > "$TMP/run/r.out" 2> "$TMP/run/r.err" || RC=$?
  assert_exit 81 "$RC" "different lead family exits 81"
  assert_eq "$saved_rec" "$(cat "$TMP/run/x.provider")" "lead mismatch leaves record untouched"

  # 5. Dirty working tree -> exit 81, $RECORD untouched!
  echo dirty > "$TMP/repo/dirty.txt"
  RC=0
  env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings --replay \
    < "$TMP/prompt" > "$TMP/run/r.out" 2> "$TMP/run/r.err" || RC=$?
  assert_exit 81 "$RC" "dirty tree exits 81"
  assert_eq "$saved_rec" "$(cat "$TMP/run/x.provider")" "tree mismatch leaves record untouched"
  rm -f "$TMP/repo/dirty.txt"

  # 6. Crash mid-walk (walk_done: false) -> exit 80, $RECORD untouched!
  "$KOJI/bin/koji-py" -c '
import json, sys
p = sys.argv[1]
d = json.load(open(p)); d["walk_done"] = False
json.dump(d, open(p, "w"))
' "$TMP/run/x.provider.dispatch.json"
  RC=0
  env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings --replay \
    < "$TMP/prompt" > "$TMP/run/r.out" 2> "$TMP/run/r.err" || RC=$?
  assert_exit 80 "$RC" "walk_done=false exits 80"
  assert_eq "$saved_rec" "$(cat "$TMP/run/x.provider")" "walk_done=false leaves record untouched"
  assert_eq "$CALLS1" "$(wc -l < "$TMP/agy.calls" | tr -d ' ')" "all failed replays invoked zero CLIs"

  # 7. Restore walk_done=true, then run a fresh normal dispatch -> rotates completed journal!
  "$KOJI/bin/koji-py" -c '
import json, sys
p = sys.argv[1]
d = json.load(open(p)); d["walk_done"] = True
json.dump(d, open(p, "w"))
' "$TMP/run/x.provider.dispatch.json"
  _run findings FAKE_AGY_REPLY='[]'
  assert_exit 0 "$RC" "fresh normal dispatch succeeds"
  assert_eq "2" "$(wc -l < "$FAKE_AGY_DIR/stream.calls" | tr -d ' ')" "fresh dispatch invoked agy stream a second time"
  local rot_count; rot_count="$(find "$TMP/run" -maxdepth 1 -name 'x.provider.dispatch.[0-9]*.json' | wc -l | tr -d ' ')"
  assert_eq "1" "$rot_count" "previous completed journal rotated to .dispatch.<ts>.json"

  # 8. Unanswered/failed walk (walk_done: true, answer: null) -> --replay refuses with exit 80! (Claude #5)
  "$KOJI/bin/koji-py" -c '
import json, sys
p = sys.argv[1]
d = json.load(open(p)); d["walk_done"] = True; d["answer"] = None
json.dump(d, open(p, "w"))
' "$TMP/run/x.provider.dispatch.json"
  RC=0
  env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings --replay \
    < "$TMP/prompt" > "$TMP/run/r.out" 2> "$TMP/run/r.err" || RC=$?
  assert_exit 80 "$RC" "failed/unanswered walk must not replay"

  # 9. Non-git dir (nogit fingerprint) -> --replay refuses with exit 81! (Codex M6)
  mkdir -p "$TMP/nogit"
  RC=0
  env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/nogit" "$TMP/run/x.provider" --expect findings --replay \
    < "$TMP/prompt" > "$TMP/run/r.out" 2> "$TMP/run/r.err" || RC=$?
  assert_exit 81 "$RC" "nogit directory refuses replay with 81"

  # 10. Zero-attempt breaker-skipped dispatch refreshes .meta.json to empty attempts (Codex L2)
  : > "$TMP/run/.outside-timeout-agy"
  : > "$TMP/run/.outside-timeout-codex"
  RC=0
  env PATH="$PATH_FAKE" "$OUT_EXEC" 30 xhigh "$TMP/repo" "$TMP/run/x.provider" --expect findings \
    < "$TMP/prompt" > "$TMP/run/r.out" 2> "$TMP/run/r.err" || RC=$?
  assert_exit 124 "$RC" "breaker skips all providers"
  assert_eq "0" "$("$KOJI/bin/koji-py" -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["attempts"]))' "$TMP/run/x.provider.meta.json")" "meta.json cleared to empty attempts on zero-attempt dispatch"
}

test_record_lock_timeout_leaves_other_call_intact() {
  _setup codex
  local rec="$TMP/run/x.provider"
  mkdir "$rec.lock"
  echo previous > "$rec"
  # The prompt reader uses sleep too. Let the real lock deadline expire.
  _run findings
  assert_exit 125 "$RC" 'no number allocation without the lock'
  assert_eq previous "$(_line1)" 'another call owns the record'
  [ -d "$rec.lock" ] && [ ! -e "$TMP/rec/codex.argv" ] && _ok || _fail 'touched owner lock or called provider'
}

test_dispatch_without_journal_preserves_all_prior_streams() {
  _setup codex
  local rec="$TMP/run/x.provider"
  mkdir "$rec.dispatch.json"    # prevent a journal write
  echo first > "$rec.1.codex.events"
  echo second > "$rec.2.agy.try1.stderr"
  mkdir "$rec.3.active"         # live dispatch before its first adapter opens any file
  _run findings
  assert_exit 0 "$RC"
  assert_eq first "$(cat "$rec.1.codex.events")" 'retained an orphan events file'
  assert_eq second "$(cat "$rec.2.agy.try1.stderr")"
  assert_file_contains 'thread.started' "$rec.4.codex.events"
  [ ! -e "$rec.4.active" ] && _ok || _fail 'completed dispatch kept its reservation'
  _run findings
  assert_exit 0 "$RC"
  assert_file_contains 'thread.started' "$rec.5.codex.events"
}

test_inflight_review_finishes_with_the_script_it_started() {
  _setup codex
  local copy="$TMP/active/bin" pid rc=0 i=0
  mkdir -p "$copy"; cp "$KOJI/bin/"koji-* "$copy/"
  cat > "$copy/koji-codex-exec" <<'ADAPTER'
#!/usr/bin/env bash
: > "$FAKE_CODEX_DIR/ready"
for i in {1..200}; do
  if [ -f "$FAKE_CODEX_DIR/go" ]; then printf '[]\n'; exit 0; fi
  sleep 0.05
done
exit 1
ADAPTER
  env PATH="$PATH_FAKE" "$copy/koji-outside-exec" 30 high "$TMP/repo" "$TMP/run/x.provider" --expect findings \
    < "$TMP/prompt" > "$TMP/reply" 2> "$TMP/errors" &
  pid=$!
  while [ ! -e "$TMP/rec/ready" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i+1)); done
  [ -e "$TMP/rec/ready" ] && _ok || _fail 'adapter did not start'
  # Overwrite the same inode while Bash is waiting, including beyond any read-ahead.
  awk 'BEGIN {for(i=0; i<16000; i++) print "exit 63"}' > "$copy/koji-outside-exec"
  : > "$TMP/rec/go"
  wait "$pid" || rc=$?
  assert_exit 0 "$rc" "$(cat "$TMP/errors")"
  assert_eq '[]' "$(tr -d '[:space:]' < "$TMP/reply")"
  assert_contains 'codex high' "$(_line1)" 'finished the started dispatch'
}

test_record_lock_recovery_requires_a_dead_local_owner() {
  _setup codex
  local rec="$TMP/run/x.provider" host
  host=$(uname -n)
  mkdir -p "$rec.lock/$host.$$"
  _run findings
  assert_exit 125 "$RC" 'local owner is alive'
  mv "$rec.lock/$host.$$" "$rec.lock/remote.2147483647"
  _run findings
  assert_exit 125 "$RC" 'owner on a different machine'
  mv "$rec.lock/remote.2147483647" "$rec.lock/$host.2147483647"
  mkdir "$rec.1.active"
  _run findings
  assert_exit 0 "$RC" 'resume after a killed dispatcher'
  [ -f "$rec.2.codex.events" ] && [ ! -e "$rec.lock" ] && _ok || _fail 'resume did not reserve a fresh attempt'
}

test_a_provider_whose_skill_does_not_answer_is_passed_over() {
  _setup agy codex; local rc=0 H="$TMP/skillhome" P; P="$TMP/fake:$(_clean_sys_path)"; mkdir -p "$H/.gemini/skills/x"; mkfifo "$H/.gemini/skills/x/SKILL.md"
  printf 'P\n' | env PATH="$P" HOME="$H" FAKE_AGY_DIR="$TMP/rec" FAKE_CODEX_DIR="$TMP/rec" "$OUT_EXEC" 60 high "$KOJI" "$TMP/run/o.provider" --expect findings > "$TMP/o" 2> "$TMP/e" || rc=$?
  assert_exit 0 "$rc" "$(cat "$TMP/e")"; assert_contains "codex high — answered after agy: error (exit 125)" "$(head -n 1 "$TMP/run/o.provider")"
  assert_contains "agy: ⚠ a skill does not answer, so agy would hang at its start: $H/.gemini/skills/x/SKILL.md" "$(cat "$TMP/run/o.provider")"
  [ ! -e "$TMP/run/.outside-timeout-agy" ]; assert_exit 0 $? "agy is tried again next time"
}
