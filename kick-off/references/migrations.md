# Kick-off migrations

`koji-migrations` printed `MIGRATION <id>` and some facts. Read that section and handle it. Then run `koji-migrations --after <id>`.

Each block runs in a fresh shell. If a section needs AskUserQuestion and it is not callable, ask in chat (`../../references/agent-leads.md`). In a session with no user, skip the step and ask again next time. 0i has its own rule for this.

## 0a

koji files are in the legacy location (`docs/`). Tell the user, with the `legacy files` fact:

> Found koji files in legacy location: $KOJI_LEGACY_FILES
> Your `.koji.yaml` points to `.koji/`.
>
> 1. **Migrate** — move files to `.koji/` and update references
> 2. **Skip** — keep them in `docs/` (update `.koji.yaml` to match)

- **Migrate:** create `.koji/`. Move each file from `docs/` to `.koji/`. Move `docs/sessions/` to `.koji/sessions/` if present. Update the references in `CLAUDE.md` and the agent config. Re-run koji-detect.
- **Skip:** patch `.koji.yaml` to `docs_dir: docs`. Continue normally.

## 0b

The TODO file is inside the docs dir. Its correct location is the project root. Migrate it, with no question:

1. Move the file: `from` → `to`.
2. Find references to the old path and update them:
   - `CLAUDE.md`: change `.koji/TODO.md` references to `TODO.md`.
   - `<docs path>/AI_HANDOFF.md`: change links such as `[TODO.md](TODO.md)` to `[TODO.md](../TODO.md)` or an absolute path.
   - `AGENTS.md`: update `.koji/TODO.md` references.
   - `.koji.yaml`: remove `todo.file` if it was set to the old path.
3. If `COMPLETED_TASKS.md` exists in the docs dir and refers to `TODO.md`, update those links too.
4. Tell the user: `Moved $TODO_FILE to project root (koji 0.3.0 convention).`
5. Re-source koji-detect to update `$TODO_PATH`.

## 0f

`CLAUDE.md` has the old koji block with auto-read instructions. Ask with AskUserQuestion:

> Found old koji `## Session Management (koji)` block in CLAUDE.md with 3 auto-read instructions (one of which points TODO.md to the wrong path). Modern koji uses a pointer-only block that defers to `/kick-off` for context loading. Migrate?

Options:
- **A) Migrate now** (recommended) — replace the block with the pointer-only version
- **B) Skip this time** — ask again next kick-off
- **C) Decline permanently for this project** — never ask again

Success message: `Migrated CLAUDE.md to pointer-only koji block.`
Declined key: `claude_md_migration_declined`

Then follow [CLAUDE.md block](#claudemd-block-0f-and-0g).

## 0g

The koji block in `CLAUDE.md` has no research-capture-eval pointer. Ask with AskUserQuestion:

> Your CLAUDE.md's koji block doesn't mention the research-capture-eval reference (v0.5.6 addition). When investigation produces "too valuable to throw away" findings during `/duet-plan`, `/triangulate`, or vanilla prompts, this pointer tells the agent where to capture them. Add it now?

Options:
- **A) Migrate now** (recommended) — extend the koji block with the research-capture-eval pointer
- **B) Skip this time** — ask again next kick-off
- **C) Decline permanently for this project** — never ask again

Success message: `Added research-capture-eval pointer to CLAUDE.md's koji block.`
Declined key: `claude_md_research_capture_declined`

Then follow [CLAUDE.md block](#claudemd-block-0f-and-0g).

## CLAUDE.md block (0f and 0g)

**If A**, rewrite the block. The helper replaces it atomically:

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
NEW_BLOCK_FILE=$(mktemp)
cat > "$NEW_BLOCK_FILE" <<EOF
## Session Management (koji)

Session docs in \`$DOCS_DIR/\` (handoff, lessons, session log + Load on Kick-Off) and \`$TODO_FILE\` at project root. Use \`/kick-off\` to start a session, \`/wrap\` to end, \`/take-note\` mid-session. For substantial research worth keeping, capture to \`$DOCS_DIR/research/\` — see \`references/research-capture-eval.md\` in the koji installation for criteria.
EOF

"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-migrate-claude-block "$PROJECT_ROOT/CLAUDE.md" "$NEW_BLOCK_FILE" \
  || { echo "ERROR: migration failed; CLAUDE.md unchanged" >&2; return 1 2>/dev/null || exit 1; }
```

Only after the helper succeeded, tell the user the step's success message.

**If B**: do nothing this session.

**If C**: save the decline. Put the step's declined key in place of `DECLINED_KEY`:

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-config set "DECLINED_KEY_$SESSION_HASH" true
```

Tell the user: `Won't ask again FOR THIS PROJECT. Edit CLAUDE.md manually if you change your mind, or unset with: koji-config set DECLINED_KEY_$SESSION_HASH false`.

## 0h

The project has convention docs but no `CODEBASE_CONVENTIONS.md`. The `candidate` facts name them. Ask with AskUserQuestion, and list the actual candidate paths in the prompt body:

> koji's codebase-fit feature tracks how new code should fit this project. It found existing convention docs: `<candidate list>`. Set up `CODEBASE_CONVENTIONS.md` to point at them?

Options:
- **A) Link the found docs** — `sources:` points at all the listed docs. (Pick "Other" to name a subset — e.g. link `CONTRIBUTING.md` but skip a stale `.cursorrules`.)
- **B) Set up, link none** — create the hub with empty `sources:`; the found docs are not authoritative conventions.
- **C) Don't set up** — decline; koji won't ask again for this project.

**On A or B**, run the helper. For A, give the confirmed paths as arguments (for example `CONTRIBUTING.md .cursorrules`). For B, give no arguments:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scaffold-conventions [confirmed-source-path ...]
```

Tell the user: `Set up CODEBASE_CONVENTIONS.md (codebase-fit). Sources: <comma-list, or "none">.`

**On C**, save the decline:

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-config set "codebase_conventions_declined_$SESSION_HASH" true
```

Tell the user: `Won't set up codebase-fit FOR THIS PROJECT. Re-enable with: koji-config set codebase_conventions_declined_$SESSION_HASH false`.

## 0i

A project settings file sets a bypass mode that Claude Code ignores. The facts name the file: `inert local mode` is `.claude/settings.local.json`, `inert project mode` is `.claude/settings.json`.

If AskUserQuestion is not callable, print one line that names the file or files with the key, and continue:

> note: `.claude/settings.local.json` sets `permissions.defaultMode=bypassPermissions` — inert since Claude Code 2.1.257. Remove with: `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-permission-mode --remove-inert`

Otherwise ask with AskUserQuestion:

> `.claude/settings.local.json` sets `permissions.defaultMode: bypassPermissions` (written by an older `/koji-init`). Claude Code ≥ 2.1.257 ignores bypass set at project scope, so the key does nothing — and it confuses `/wrap`'s permission hygiene. Your effective mode is `<EFFECTIVE_MODE>` (from `<MODE_SOURCE>`) and stays unchanged either way. Remove the key?

Options:
- **A) Remove the inert key** (recommended) — the helper edits only the project-scope file(s), atomically, every other key preserved
- **B) Leave it** — koji won't ask again for this project

**If A**:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-permission-mode --remove-inert
```

Tell the user: `Removed inert bypass key from <file(s)>. To actually run in bypass mode, set permissions.defaultMode in ~/.claude/settings.json yourself or launch with claude --permission-mode bypassPermissions — koji never writes ~/.claude/settings.json.`

**If B**, save the decline:

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-config set "bypass_migration_declined_$SESSION_HASH" true
```

Tell the user: `Won't ask again FOR THIS PROJECT. Re-enable with: koji-config set bypass_migration_declined_$SESSION_HASH false`.
