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
