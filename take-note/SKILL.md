---
name: take-note
description: "Mid-session progress save. Updates the current session entry in agent-session.md with progress so far, without committing or archiving."
user-invocable: true
disable-model-invocation: false
allowed-tools:
  - Bash
  - Read
  - Write
  - Edit
  - Grep
  - Glob
---

# Take Note

**Language:** write prose and questions in the conversation's language; keep headings, YAML frontmatter, commands and file names unchanged.

Run the preamble to detect project configuration:

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-update-check --notice
echo "=== koji take-note ==="
echo "Project: $PROJECT_NAME"
echo "Session log: $DOCS_PATH/agent-session.md"
echo "Has session log: $HAS_SESSION_LOG"
```

If `HAS_SESSION_LOG` is `false`, tell the user to run `/koji-init` first and stop.

---

## Workflow

### 0. Check for user-provided note

If the user typed text after `/take-note` (e.g., `/take-note just finished auth middleware, moving to tests`), use that text directly as the progress update — incorporate it into the session entry instead of inferring from conversation context.

### 1. Update session entry

1. Read `$DOCS_PATH/agent-session.md`
2. Find the **most recent** (last) session entry
3. Update it **in-place**:
   - Add `[in progress]` tag to the session title if not already present
   - Update Summary and Key Achievements with work completed so far (use user's note if provided)
   - Do NOT touch "Notes for Next Session" — that section is written by `/wrap` at session end
4. If there is no session entry yet, create one using the session template (check `$DOCS_PATH/SESSION_TEMPLATE.md` first, then `$KOJI_SKILLS/templates/$TEMPLATE/SESSION_TEMPLATE.md`). Strip the template's HTML comments (`<!-- … -->`) — they are guidance, not entry content. Leave "Notes for Next Session" empty or with a placeholder (`/wrap` fills it and refuses to finalize while any template placeholder survives).

**Important:**
- Do NOT create a new session entry (unless none exists)
- Do NOT update `AI_HANDOFF.md` — handoff is only updated during `/wrap`
- Do NOT update "Notes for Next Session" — that is `/wrap`'s responsibility
- Do NOT commit
- Do NOT perform archive rotation
- This is a lightweight save — fast and non-disruptive
