#!/usr/bin/env bash
# tests/cases/leg.sh — koji-leg, the one dispatch of every outside call, and the claim
# in koji-run-record that keeps a second worker off a call. The providers are a stub of
# koji-outside-exec; outside-dispatch.sh tests the real one.
export PATH="$(_clean_sys_path)"

_fk() {   # a koji tree whose koji-outside-exec does what $R/plan says, one line per call: <exit> <reply file>
  local k="$TMP/fk"; R="$TMP/run"; X="$R/agy"
  _koji_tree "$k" koji-outside-exec; rm -rf "$R"; mkdir -p "$R"; : > "$R/log"
  cat > "$k/bin/koji-outside-exec" <<'SH'
#!/usr/bin/env bash
R="${4%/*}"; echo "$*" >> "$R/log"; cat > "$R/seen"
case " $* " in *" --replay "*) L=$(cat "$R/replay" 2>/dev/null || echo "80 -") ;; *) L=$(head -n1 "$R/plan"); sed 1d "$R/plan" > "$R/plan.t"; mv "$R/plan.t" "$R/plan" ;; esac
RC="${L%% *}"; F="${L#* }"
[ "$RC" = 81 ] || [ "$RC" = 80 ] || echo "agy xhigh — ok" > "$4"
[ "$F" = - ] || cat "$F"
[ "$RC" != 78 ] || echo "the reason of the refusal" >&2
exit "$RC"
SH
  chmod +x "$k/bin/koji-outside-exec"
  printf 'codex|xhigh|high|inherit|both|auto\n' > "$R/duet-setup"; echo 'Review this.' > "$X.prompt"
  printf '[{"severity":"high","file":"a.sh","line":3,"category":"bug","description":"d"}]' > "$TMP/one"
  printf '[]' > "$TMP/none"; printf 'I could not find it.' > "$TMP/chat"; : > "$TMP/blank"
  printf 'Some text.\n\nVERDICT: AGREE\n' > "$TMP/agree"
}
_leg() { RC=0; OUT=$("$TMP/fk/bin/koji-leg" "$X" --root "$TMP" "$@" 2>"$TMP/err") || RC=$?; }
_calls() { wc -l < "$R/log" | tr -d ' '; }

test_a_findings_call() {
  _fk; echo "0 $TMP/one" > "$R/plan"
  _leg --expect findings --leg agy --angle 2 --setup "$R/duet-setup"
  assert_exit 0 "$RC" "$(cat "$TMP/err")"; assert_eq OK "$OUT" "stdout is the state and nothing else"
  assert_file_contains "outside voice: agy xhigh — ok" "$TMP/err"
  assert_eq "$(cat "$TMP/one")" "$(cat "$X.json.tmp")" "the checked array, for the caller to publish"
  assert_eq 0 "$(cat "$X.exit")"
  assert_eq "1800 xhigh $TMP $X.provider --expect findings --leg agy --angle 2 --setup $R/duet-setup" "$(cat "$R/log")"
  [ ! -e "$X.claim" ]; assert_exit 0 $? "no claim is left"
  # Asked again, the recorded status answers: nothing is sent.
  rm "$X.json.tmp"; _leg --expect findings --leg agy --setup "$R/duet-setup"
  assert_eq "OK 1" "$OUT $(_calls)"; [ -s "$X.json.tmp" ]; assert_exit 0 $?
}

test_the_states_of_each_kind() {
  local kind rc file want
  while read -r kind rc file want; do
    _fk; echo "$rc $TMP/$file" > "$R/plan"
    _leg --expect "$kind" --setup "$R/duet-setup"
    assert_eq "0 $want" "$RC $OUT" "$kind, exit $rc, $file"
    [ "$want" = OK ] && [ "$file" = one ] || { [ ! -e "$X.json.tmp" ]; assert_exit 0 $? "$kind $want leaves no array"; }
  done <<'EOF2'
findings 0 one OK
findings 0 chat EMPTY
findings 124 blank TIMEOUT
findings 75 blank ERROR
cross 0 one MALFORMED
consult 0 one MALFORMED
verdict 0 agree OK
verdict 0 chat EMPTY
verdict 124 agree TIMEOUT
verdict 1 agree ERROR
prose 0 chat OK
prose 0 blank ERROR
prose 124 blank TIMEOUT
prose 1 chat ERROR
EOF2
  _fk; printf 'Error: rate limit exceeded\n' > "$TMP/q"; echo "0 $TMP/q" > "$R/plan"
  _leg --expect findings --setup "$R/duet-setup"; assert_eq "0 QUOTA" "$RC $OUT"
  _fk; printf '[]' > "$TMP/none"; echo "0 $TMP/none" > "$R/plan"
  _leg --expect cross --setup "$R/duet-setup"; assert_eq "0 OK []" "$RC $OUT $(cat "$X.json.tmp")"
}

test_78_and_79_are_no_state() {
  local rc
  for rc in 78 79; do
    _fk; echo "$rc -" > "$R/plan"; _leg --expect findings --setup "$R/duet-setup"
    assert_eq "$rc []" "$RC [$OUT]"; assert_eq "$rc" "$(cat "$X.exit")" "recorded, so each later step sees it"
    assert_file_contains "do not substitute" "$TMP/err"
    _leg --expect findings --setup "$R/duet-setup" --collect; assert_exit "$rc" "$RC" "collected, the same"
    [ ! -e "$X.claim" ]; assert_exit 0 $?
  done
  _fk; echo "78 -" > "$R/plan"; _leg --expect prose --setup "$R/duet-setup"; assert_file_contains "the reason of the refusal" "$TMP/err"
}

test_an_empty_prompt_is_never_sent() {
  _fk; printf '\n' > "$X.prompt"; _leg --expect findings --setup "$R/duet-setup"
  assert_eq "79 0 79" "$RC $(_calls) $(cat "$X.exit")"
  _fk; printf '\n' > "$X.prompt"; echo '{}' > "$X.provider.dispatch.json"; _leg --expect findings --setup "$R/duet-setup" --collect
  assert_eq "2 0" "$RC $(_calls)"; [ ! -e "$X.exit" ]; assert_exit 0 $? "a collect records nothing"
  # An answer that is there needs no prompt.
  _fk; echo 0 > "$X.exit"; cp "$TMP/one" "$X.raw"; : > "$X.err"; rm "$X.prompt"
  _leg --expect findings --setup "$R/duet-setup"; assert_eq "0 OK" "$RC $OUT"
}

test_settings_and_setup() {
  _fk; echo "0 $TMP/chat" > "$R/plan"; echo 'high|900' > "$R/s"; _leg --expect prose --leg outside --settings "$R/s"
  assert_eq "0 OK" "$RC $OUT"; assert_eq "900 high $TMP $X.provider --expect prose --leg outside" "$(cat "$R/log")"
  _fk; : > "$R/s"; _leg --expect prose --settings "$R/s"; assert_eq "79 0" "$RC $(_calls)"
  _fk; _leg --expect prose; assert_eq "79 0" "$RC $(_calls)" "no settings at all"
  _fk; printf 'high|9' > "$R/s"; _leg --expect prose --settings "$R/s"; assert_eq "79 0" "$RC $(_calls)" "a file that was cut off"
  _fk; : > "$X.exit"; cp "$TMP/chat" "$X.raw"; _leg --expect prose --settings "$R/s" --collect; assert_eq "79 0" "$RC $(_calls)" "an exit code that cannot be read is no failed reviewer"
  _fk; echo "0 $TMP/one" > "$R/plan"; _leg --expect findings --setup "$R/duet-setup" --effort max --prompt "$R/none"
  assert_eq "79 0" "$RC $(_calls)" "a named prompt that is not there"
  _fk; rm "$R/duet-setup"; _leg --expect findings --setup "$R/duet-setup"; assert_eq "79 0" "$RC $(_calls)"
}

test_replay_before_a_new_call() {
  _fk; echo '{}' > "$X.provider.dispatch.json"; echo "0 $TMP/one" > "$R/replay"
  _leg --expect findings --setup "$R/duet-setup"; assert_eq "0 OK 1" "$RC $OUT $(_calls)" "the finished walk answers"
  assert_file_contains " --replay" "$R/log"
  _fk; echo '{}' > "$X.provider.dispatch.json"; echo "81 -" > "$R/replay"; echo "0 $TMP/none" > "$R/plan"
  _leg --expect findings --setup "$R/duet-setup"; assert_eq "0 OK 2 0" "$RC $OUT $(_calls) $(cat "$X.exit")" "nothing to replay: sent"
}

test_collect_never_sends() {
  _fk; echo "0 $TMP/one" > "$R/plan"
  _leg --expect findings --setup "$R/duet-setup" --collect; assert_eq "2 0" "$RC $(_calls)" "no broken call: it may still run, or be sent again"
  assert_file_contains "If its background task is still open, wait for the notification" "$TMP/err"
  [ ! -e "$X.exit" ]; assert_exit 0 $? "nothing recorded: the call may still be sent"
  echo '{}' > "$X.provider.dispatch.json"
  _leg --expect findings --setup "$R/duet-setup" --collect; assert_eq "2 1" "$RC $(_calls)" "a journal without a finished walk"
  [ ! -e "$X.exit" ]; assert_exit 0 $?
  echo "0 $TMP/one" > "$R/replay"
  _leg --expect findings --setup "$R/duet-setup" --collect; assert_eq "0 OK 0" "$RC $OUT $(cat "$X.exit")"
}

test_a_mark_promises_one_retry() {
  local m
  for m in fresh wake.1; do
    _fk; echo '{}' > "$X.provider.dispatch.json"; echo "75 -" > "$R/replay"; printf '0 %s\n0 %s\n' "$TMP/one" "$TMP/none" > "$R/plan"
    echo 75 > "$X.exit"; echo QUOTA > "$X.failed"; echo QUOTA > "$X.unavailable"
    _leg --expect findings --setup "$R/duet-setup"; assert_eq "0 ERROR 0" "$RC $OUT $(_calls)" "$m: without a mark the old outcome stands"
    echo '1 900' > "$X.$m"
    _leg --expect findings --setup "$R/duet-setup" --collect; assert_eq "2 0" "$RC $(_calls)" "$m: a collect sends nothing"; [ -e "$X.$m" ]; assert_exit 0 $? "and keeps the promise"
    _leg --expect findings --setup "$R/duet-setup"; assert_eq "0 OK 1" "$RC $OUT $(_calls)" "$m"
    assert_file_not_contains " --replay" "$R/log" "$m: the journal holds the old outcome"
    [ ! -e "$X.failed" ] && [ ! -e "$X.unavailable" ] && [ ! -e "$X.$m" ]; assert_exit 0 $? "$m: the old outcome and the mark are gone"
    _leg --expect findings --setup "$R/duet-setup"; assert_eq "0 OK 1" "$RC $OUT $(_calls)" "$m: used once"
  done
  # A crash between two removals: the mark is still there, and the old walk still is not wanted.
  _fk; echo '{}' > "$X.provider.dispatch.json"; echo "0 $TMP/none" > "$R/replay"; echo "0 $TMP/one" > "$R/plan"; : > "$X.fresh"
  _leg --expect findings --setup "$R/duet-setup"; assert_eq "0 OK 1" "$RC $OUT $(_calls)"; assert_eq "$(cat "$TMP/one")" "$(cat "$X.json.tmp")" "a new answer"
  # A crash after the send, before its exit was recorded: no mark is left, and the finished walk is used.
  _fk; echo '{}' > "$X.provider.dispatch.json"; echo "0 $TMP/none" > "$R/replay"
  _leg --expect findings --setup "$R/duet-setup"; assert_eq "0 OK []" "$RC $OUT $(cat "$X.json.tmp")"
}

test_a_running_call_is_left_alone() {
  local before m
  _fk; _live "$X.provider" || { _ok; return; }
  echo 0 > "$X.exit"; cp "$TMP/one" "$X.raw"; echo 1 > "$X.failed"; echo keep > "$X.json.tmp"
  : > "$X.fresh"; before=$(cd "$R" && find . -type f ! -name .run-record.lock -exec cksum {} + | sort)
  for m in '' --collect; do
    _leg --expect findings --setup "$R/duet-setup" $m
    assert_eq "2 [] 0" "$RC [$OUT] $(_calls)" "[$m]"; assert_file_contains "PENDING — this call is still running" "$TMP/err"
    assert_eq "$before" "$(cd "$R" && find . -type f ! -name .run-record.lock -exec cksum {} + | sort)" "[$m] nothing changed"
  done
  _dead; rm "$X.fresh"; _leg --expect findings --setup "$R/duet-setup"; assert_eq "0 OK" "$RC $OUT" "its provider ended"
}

test_the_claim_of_a_live_worker_holds() {
  _fk; echo "0 $TMP/one" > "$R/plan"
  sleep 30 & local pid=$! rc
  "$KOJI/bin/koji-run-record" claim "$X" "$pid"; assert_exit 0 $? "first claim"
  ps -ww -p "$pid" -o command= >/dev/null 2>&1 || { kill "$pid"; _ok; return; }
  "$KOJI/bin/koji-run-record" claim "$X" "$pid"; assert_exit 0 $? "its own claim, again"
  _leg --expect findings --setup "$R/duet-setup"; assert_eq "2 0" "$RC $(_calls)"
  "$KOJI/bin/koji-run-record" running "$X.provider" >/dev/null; assert_exit 0 $? "a step check sees it too"
  kill "$pid"; wait "$pid" 2>/dev/null
  rc=0; "$KOJI/bin/koji-run-record" running "$X.provider" >/dev/null || rc=$?; assert_exit 1 "$rc" "its holder is dead"
  _leg --expect findings --setup "$R/duet-setup"; assert_eq "0 OK 1" "$RC $OUT $(_calls)"
  # The number of a dead holder can belong to another process now.
  printf '%s %s some other command\n' "$$" "$(date +%s)" > "$X.claim"
  rc=0; "$KOJI/bin/koji-run-record" running "$X.provider" >/dev/null || rc=$?; assert_exit 1 "$rc"
}

test_a_call_lives_on_when_only_its_holder_was_killed() {
  _fk; echo "0 $TMP/one" > "$R/plan"; local a b rc
  sleep 30 & a=$!; sleep 30 & b=$!
  ps -ww -p "$a" -o command= >/dev/null 2>&1 || { kill "$a" "$b"; _ok; return; }
  "$KOJI/bin/koji-run-record" claim "$X" "$a" "$b"; kill "$a"; wait "$a" 2>/dev/null   # the step script is gone, koji-leg is not
  _leg --expect findings --setup "$R/duet-setup"; assert_eq "2 0" "$RC $(_calls)" "its worker still sends"
  kill "$b"; wait "$b" 2>/dev/null
  _leg --expect findings --setup "$R/duet-setup"; assert_eq "0 OK 1" "$RC $OUT $(_calls)"
}

test_another_lead_cannot_send_a_call_of_this_run() {
  _fk; echo "0 $TMP/one" > "$R/plan"; local rc
  echo '{"lead": {"cli": "claude", "family": "claude"}}' > "$R/run-record.json"
  RC=0; OUT=$(CODEX_THREAD_ID=t1 "$TMP/fk/bin/koji-leg" "$X" --root "$TMP" --expect findings --setup "$R/duet-setup" 2>"$TMP/err") || RC=$?
  assert_eq "79 0" "$RC $(_calls)"; assert_file_contains "started with the lead claude" "$TMP/err"; [ ! -e "$X.claim" ]; assert_exit 0 $?
  RC=0; OUT=$(KOJI_LEAD_FAMILY=claude "$TMP/fk/bin/koji-leg" "$X" --root "$TMP" --expect findings --setup "$R/duet-setup" 2>"$TMP/err") || RC=$?
  assert_eq "0 OK 1" "$RC $OUT $(_calls)"
}

test_a_record_without_the_suffix_is_still_found() {
  _fk; _live "$R/plain-record" || { _ok; return; }
  "$KOJI/bin/koji-run-record" running "$R/plain-record" > /dev/null; assert_exit 0 $?; _dead
}

test_the_holder_keeps_its_claim_until_it_has_published() {
  _fk; echo "0 $TMP/one" > "$R/plan"
  cat > "$TMP/holder" <<SH
"$TMP/fk/bin/koji-leg" "$X" --root "$TMP" --expect findings --setup "$R/duet-setup" --holder \$\$ > "$TMP/state" 2>/dev/null
echo ready > "$TMP/ready"; while [ ! -e "$TMP/go" ]; do sleep .1; done; rm "$X.claim"
SH
  rm -f "$TMP/ready" "$TMP/go"; bash "$TMP/holder" & local pid=$!
  while [ ! -e "$TMP/ready" ]; do sleep .1; done
  assert_eq OK "$(cat "$TMP/state")"; assert_eq "$pid" "$(head -n1 "$X.claim" | cut -d' ' -f1)"
  if ps -ww -p "$pid" -o command= >/dev/null 2>&1; then
    _leg --expect findings --setup "$R/duet-setup" --collect; assert_exit 2 "$RC" "the reply is in, not published yet"
  fi
  : > "$TMP/go"; wait "$pid"
  _leg --expect findings --setup "$R/duet-setup" --collect; assert_eq "0 OK" "$RC $OUT"
}

test_two_calls_that_start_together_send_once() {
  _fk; printf '0 %s\n0 %s\n' "$TMP/one" "$TMP/one" > "$R/plan"; local i
  sed 's/^R=/sleep 1; R=/' "$TMP/fk/bin/koji-outside-exec" > "$TMP/slow"; cat "$TMP/slow" > "$TMP/fk/bin/koji-outside-exec"
  for i in 1 2 3; do ( "$TMP/fk/bin/koji-leg" "$X" --root "$TMP" --expect findings --setup "$R/duet-setup" > "$TMP/o$i" 2>/dev/null; echo $? > "$TMP/rc$i" ) & done; wait
  assert_eq 1 "$(_calls)" "one of three sends"
}

test_bad_arguments() {
  _fk; _leg --expect findings; assert_exit 79 "$RC" "no setup"
  _leg --expect nothing --setup "$R/duet-setup"; assert_exit 79 "$RC"
  _leg --expect findings --leg agy --only codex --setup "$R/duet-setup"; assert_exit 79 "$RC"
  _leg --expect findings --setup; assert_exit 79 "$RC"; _leg --bogus x; assert_exit 79 "$RC"
  RC=0; "$KOJI/bin/koji-leg" > /dev/null 2>&1 || RC=$?; assert_exit 79 "$RC"
  RC=0; "$KOJI/bin/koji-leg" "$TMP/none/x" --expect findings --setup "$R/duet-setup" > /dev/null 2>&1 || RC=$?; assert_exit 79 "$RC"
  assert_eq 0 "$(_calls)"
}
