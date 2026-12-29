#!/usr/bin/env bash
# 0.16.0: references/harness.md is now references/agent-leads.md; nothing points at the old name.

test_agent_leads_doc_renamed_and_no_stale_mentions() {
  local f hits=""
  [ -f "$KOJI/references/agent-leads.md" ] && _ok || _fail "agent-leads.md is missing"
  [ -e "$KOJI/references/harness.md" ] && _fail "harness.md still exists" || _ok
  for f in "$KOJI"/README* "$KOJI/setup" "$KOJI"/bin/* "$KOJI"/references/* "$KOJI"/*/SKILL.md "$KOJI"/*/references/*; do
    [ -f "$f" ] || continue
    grep -qF 'harness.md' "$f" && hits="$hits $f"
  done
  assert_eq "" "$hits" "files that mention harness.md"
}

test_agent_leads_doc_waits_in_the_same_call() {
  assert_file_contains 'Bash `run_in_background`' "$KOJI/references/agent-leads.md"
  assert_file_contains '~/.agents/skills' "$KOJI/references/agent-leads.md"
}

# The block that a Codex or agy lead runs for its own reviewers, as the document has it.
test_the_lead_s_own_calls_publish_only_after_the_wait() {
  local block="$TMP/block" pid; mkdir -p "$TMP/k/bin"
  cat > "$TMP/k/bin/koji-lead-exec" <<SH
#!/usr/bin/env bash
P=\$(cat); while [ -e "$TMP/hold-\$P" ]; do sleep 0.1; done; echo "reply to \$P in \$3"; [ "\$P" != bad ]
SH
  chmod +x "$TMP/k/bin/koji-lead-exec"
  sed -n '/^  OUTS=()$/,/^  ```$/p' "$KOJI/references/agent-leads.md" | sed '$d; s/^  //' | sed "s|in \"<effort> <prompt file>\" \"<effort> <prompt file>\"; do|in \"high $TMP/a.prompt\" \"high $TMP/b.prompt\"; do|" > "$block"
  assert_file_contains "$TMP/b.prompt" "$block"; printf a > "$TMP/a.prompt"; printf bad > "$TMP/b.prompt"; printf 'by=koji-review\nroot=/the project\n' > "$TMP/scope"
  KOJI_SKILLS="$TMP/k" bash "$block"
  assert_eq "reply to a in /the project/0/reply to bad in /the project/1" "$(cat "$TMP/a.out")/$(cat "$TMP/a.out.exit")/$(cat "$TMP/b.out")/$(cat "$TMP/b.out.exit")"
  # The waiting shell is killed: its jobs end later, and their replies replace nothing.
  : > "$TMP/hold-a"; ( KOJI_SKILLS="$TMP/k" exec bash "$block" ) & pid=$!
  while [ -e "$TMP/a.out.exit" ]; do sleep 0.1; done; sleep 0.3; kill -9 $pid; wait $pid 2>/dev/null
  echo later > "$TMP/a.out"; echo 79 > "$TMP/a.out.exit"; rm "$TMP/hold-a"; while [ ! -e "$TMP/a.out.exit.$pid" ]; do sleep 0.1; done
  assert_eq "later 79" "$(cat "$TMP/a.out") $(cat "$TMP/a.out.exit")"
}
