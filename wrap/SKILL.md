---
name: wrap
description: "End-of-session wrap. Updates lessons, AI handoff, session log, archives old sessions, commits, and generates starter prompt. No prompts."
user-invocable: true
disable-model-invocation: false
allowed-tools:
  - Bash
  - Read
  - Write
  - Edit
  - Grep
  - Glob
  - AskUserQuestion
---

# Session Wrap

**Language:** write prose, the Starter Prompt and questions in the conversation's language; keep headings, YAML frontmatter, commands and file names unchanged.

Run the preamble to detect project configuration:

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-update-check --notice
echo "=== koji wrap ==="
echo "Project: $PROJECT_NAME ($PROJECT_ROOT)"
echo "Docs: $DOCS_PATH"
echo "Template: $TEMPLATE"
echo "Archive: $ARCHIVE_STRATEGY (threshold=$ARCHIVE_THRESHOLD, keep=$ARCHIVE_KEEP)"
echo "Has docs: $HAS_DOCS | Session log: $HAS_SESSION_LOG | Handoff: $HAS_HANDOFF | Lessons: $HAS_LESSONS"
case "$WRAP_COMMIT_GATE" in auto|none) echo "Commit gate: $WRAP_COMMIT_GATE" ;; *) echo "Commit gate: configured" ;; esac
```

`/wrap` runs without prompts. Every step below applies its auto policy and prints the one-line summary that policy defines; there is no interactive branch. One exception: the commit-strategy question in Step 5 (sub-step 6), asked until a preference is saved — a policy choice that persists, not a per-wrap confirmation.

If `HAS_DOCS` is `false`, tell the user to run `/koji-init` first and stop.

Execute the following steps **strictly in order**. Do not skip steps. Do not batch steps.

---

## Step 1 — Lessons

**Default action: SKIP.** Most sessions add zero lessons — that's the success path. Every weak entry buries real future-time-savers underneath it. Before considering an addition, read the most recent 5–10 entries in `$DOCS_PATH/lessons.md` — that file is the calibration target.

### Three gates — a candidate must clear ALL THREE to qualify

1. **Rediscovery gate.** Could a senior dev rediscover this rule in <5 minutes by reading the code, the error message, the framework docs, or one targeted web search? If yes → SKIP.
2. **Common-knowledge gate.** Would a senior dev working in this stack already know this from the framework's own behavior? Restating import-collision rules, framework exception messages, or standard-library quirks is documentation theater, not a project lesson. If yes → SKIP.
3. **Burned-time gate.** Is there a concrete past incident where this rule's absence cost real time, shipped a bug, or required a user correction? "Could theoretically bite future me" does not qualify — only landmines that actually *bit*. If no → SKIP.

A candidate that fails any one of the three is noise. There is no "two out of three is close enough" — close-enough entries are exactly the ones that bury real lessons.

### The "would the user write this themselves?" test

The most valuable lesson is one whose absence would force the user to correct the same mistake again. If the user wouldn't bother writing this down unprompted — would just fix it and move on — neither should you.

- **Valuable shape:** "I had to correct Claude on X again — record the rule so the next agent doesn't repeat it."
- **Noise shape:** "Claude noticed something it had to work around once and is dutifully logging it."

If only Claude would write this entry, it's noise.

### Anti-examples — skip these shapes

- Import/namespace collisions, framework exceptions, single-use design choices, taste preferences, tool/agent knowledge, decisions already in config/code, workflow design choices, and changes made to *other* repos. All fail the gates above — the analyzer/exception/code itself is the persistence layer.

### If — and only if — a candidate clears all three gates AND passes the user-test:

1. Read `$DOCS_PATH/lessons.md`.
2. Keep the title, preamble and history intact. Insert each new lesson **before the first dated entry**. If there are none, append after the preamble. Use one line per entry.
   ```
   YYYY-MM-DD — [tag1,tag2] — what went wrong → rule to prevent it
   ```
   Tags are optional but recommended. `/kick-off` shows an older lesson as one line, cut at 160 characters: put the tags and what matters first.
3. Be specific and tactical. Include the concrete consequence and a code/commit reference that ties the rule back to the work.

### Otherwise

**Print nothing about lessons.** Silent skip is the desired UX — do not announce that you considered lessons and found none. Move directly to Step 2a.

---

## Step 2a — AI Handoff

If project state or architecture rules changed (new decisions, gotchas, phase changes):

For a new decision, check related docs before editing. Search by its specific term with `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-doc-status --decision-sources "<term>"` and read the matching sections. Flag contradictions with both sources and dates. Label a Git line date as such if no decision date exists. Preserve the earlier entry. Append a dated superseding decision only when the owner has settled it. Otherwise record the conflict as open.

1. Read `$DOCS_PATH/AI_HANDOFF.md`
2. Update the relevant sections (state, rules, gotchas). Do NOT put task/roadmap items here — those go in TODO.
3. Do NOT rewrite unchanged sections. Only update what changed.
4. **Size constraint: keep AI_HANDOFF.md under ~80 lines / ~500 words.** This file is read on every session start — it must be a tight operational snapshot, not a knowledge base. If detail is needed, reference external docs rather than inlining.
5. **After writing**, check the file size:
   ```bash
   source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
   HANDOFF_LINES=$(wc -l < "$DOCS_PATH/AI_HANDOFF.md")
   echo "AI_HANDOFF.md: $HANDOFF_LINES lines"
   ```
   If over 80 lines, warn: `⚠️ AI_HANDOFF.md is $HANDOFF_LINES lines (cap: ~80). Trim stale/completed items or move detail to external docs.` Then re-edit to bring it under the cap before proceeding.

---

## Step 2b — TODO

Review the session for task-related changes: completed work, new tasks discovered, new tech debt, changed blockers.

**Run the completion-reconcile check first** — it is deterministic and runs even when you think nothing changed, so shipped work can no longer silently miss the archive:

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
if [ "$HAS_TODO" = "true" ] && [ "$TODO_COMPLETED" = "archive" ]; then
  UNARCHIVED=$(grep -nE '^[[:space:]]*([-*]|[0-9]+[.)])[[:space:]]+(\[[xX]\]|✅|DONE[[:space:]]+[0-9]{4}-[0-9]{2}-[0-9]{2})' "$TODO_PATH" 2>/dev/null | grep -viE '\[archived[^]]*\][[:space:]]*$' || true)
  UNARCHIVED_COUNT=$(printf '%s' "$UNARCHIVED" | grep -c '[^[:space:]]' || true)
  [ "${UNARCHIVED_COUNT:-0}" -gt 0 ] && printf '%s\n' "$UNARCHIVED"
  echo "Unarchived completed items: ${UNARCHIVED_COUNT:-0}"
fi
```

`archive` mode moves a completed item *out* to `COMPLETED_TASKS.md`, so a done-marked list item still in `$TODO_FILE` without a trailing `[archived]` tag is unreconciled. (`inline` mode keeps completed items in-file by design, so the check no-ops — and koji's own default is `inline`.)

The grep is a **best-effort hint, not the authority**: it catches checkbox-style markers (`- [x]`, `1. [x]`, `✅`, `DONE <date>`) but will miss prose-status TODOs (e.g. the default template's `**Status**: Done`) and isn't section-aware. So in `archive` mode the floor is an explicit check, not the count:

- **In `archive` mode you may not finish this step without confirming archival from your own memory of what shipped this session** — not just the grep. Close with one line: `archived N` or `nothing to archive`.
- Each item you archive (grep-flagged or found yourself): write its summary per the `archive` rule below, or — if it isn't truly done (e.g. merged-vs-still-on-`develop` ambiguity) — log a one-line defer reason. Ignore anything already under a `## Completed` / `## Done` heading — that's the archive area, not unreconciled work.
- Skip the rest of this step only when there's genuinely no completed work **and** nothing else task-related changed this session. Otherwise continue below — `inline` mode skips the archive reconcile but still marks completed items and updates tasks. (In `archive` mode, still emit the one-line confirmation above before skipping.)

**If task-related changes exist:**

1. **If `$HAS_TODO` is `true`:** Read `$TODO_PATH` and update it:
   - Mark completed items
   - Add new tasks or tech debt discovered during the session
   - For completed tasks:
     - **If `$TODO_COMPLETED` is `inline`:** move to `## Completed` section, add `(YYYY-MM-DD)`
     - **If `$TODO_COMPLETED` is `archive`:** author a summary into `$DOCS_PATH/COMPLETED_TASKS.md` (create if needed, with header: `> Archive of completed work. For active work, see [TODO.md](../TODO.md).`), then **remove the item from `$TODO_FILE`** — *unless* it belongs to an open milestone batch whose done items give context to the still-open ones; then keep it inline and append the exact literal `[archived]` at the **end** of its line (no date or text inside the brackets — those go in the summary; the reconcile check only honors a trailing `[archived]`). Author the summary (mechanism, gates, the numbers that matter, a plan pointer) — don't just copy the TODO line.
   - Do NOT rewrite unchanged sections.

2. **If `$HAS_TODO` is `false`:** This project doesn't have a TODO file yet. Create one at the **project root** (`$PROJECT_ROOT/$TODO_FILE`):
   - Copy the template from `$KOJI_SKILLS/templates/$TEMPLATE/$TODO_FILE` to `$PROJECT_ROOT/$TODO_FILE`
   - Populate it with the tasks from this session (completed items, new items, discovered debt)
   - If `$DOCS_PATH/AI_HANDOFF.md` contains roadmap items, task lists, or "Blocked On" sections, migrate them into the new TODO file and remove them from the handoff (keeps handoff under ~80 lines)
   - Update `AI_HANDOFF.md` header to link to the new TODO file
   - Tell the user: `Created $TODO_FILE at project root — task tracking is now separate from the handoff.`

**Flip status on shipped work — run this whenever a plan or research doc's work shipped this session, even if no TODO line changed** (a plan can ship without a TODO edit). Step 2c *reads* plan status but never *sets* it — close that gap here:

- `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --filter active` lists active plans **and** research (tab-separated; field 1 is the path, field 2 is `plan` or `research`).
- For each **plan** whose work shipped: `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --set-status <path> completed`. Whether it shipped is your judgment; the helper does the write; the file stays in place (the archive points *at* it — only the `status:` field flips). If the helper exits 2 (open `pending-checks:` or unpassed `walks:`), print its one-line reason and carry on without prompting.
- For each **research** doc whose validation condition clearly fired this session: `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --set-status <path> validated`. If it's ambiguous, leave it and note it. No auto-validation on a hunch. If the helper exits 2 (open `pending-checks:`), print its one-line reason and carry on without prompting.

**Re-check each still-active plan's `next-step` (v0.8.0).** A `next-step:` line survives wraps untouched by default, so a step that was actually done this session keeps being rendered at every `/kick-off` until someone notices. Run this after the status flips:

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
[ "$SESSION_START_FROM" = main ] && echo "Session start: the main checkout's marker ($SESSION_START_FILE)"
ACTIVE_PLANS=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --filter active-plan) || exit $?
SESSION_START=$(cat "$SESSION_START_FILE" 2>/dev/null || true)
SESSION_RANGE=""
SESSION_SUBJECTS=""
if [ -n "$SESSION_START" ] && git -C "$PROJECT_ROOT" rev-parse --verify "${SESSION_START}^{commit}" >/dev/null 2>&1; then
  SESSION_RANGE="$SESSION_START..HEAD"
  SESSION_SUBJECTS=$(git -C "$PROJECT_ROOT" log --format=%s "$SESSION_RANGE" 2>/dev/null || true)
fi

if [ -n "$ACTIVE_PLANS" ]; then
  printf 'Plan path\tRecorded step\tTouched\tSlug in session subject\n'
  while IFS=$'\t' read -r plan_path plan_kind plan_status plan_source plan_origin plan_target plan_step; do
    touched=no
    if [ -n "$(git --no-optional-locks --literal-pathspecs -C "$PROJECT_ROOT" status \
      --porcelain=v1 --untracked-files=all -- "$plan_path" 2>/dev/null)" ]; then
      touched=yes
    elif [ -n "$SESSION_RANGE" ] && [ -n "$(git --literal-pathspecs -C "$PROJECT_ROOT" diff \
      --name-only --no-renames "$SESSION_RANGE" -- "$plan_path" 2>/dev/null)" ]; then
      touched=yes
    fi
    slug_in_subject=no
    plan_slug=${plan_path##*/}
    plan_slug=${plan_slug%.md}
    if [ -n "$plan_slug" ] && printf '%s\n' "$SESSION_SUBJECTS" | grep -Fq -e "$plan_slug"; then
      slug_in_subject=yes
    fi
    printf '%s\t%s\t%s\t%s\n' "$plan_path" "$plan_step" "$touched" "$slug_in_subject"
  done <<< "$ACTIVE_PLANS"
fi
```

Use the printed rows. A dash in the recorded step column means the plan has no step. The touched flag includes changes since the session marker, staged and unstaged changes, and untracked files that Git does not ignore. Without a valid marker, use only the working-tree evidence.

For a plan with a recorded step, consider whether to update it when the touched flag or subject match is `yes`, or when you know session work affected the step. Show the current step and decide whether to keep or rewrite it.

Rewrite only when concrete evidence shows the step is done or superseded. A commit subject, completed TODO or status change can supply that evidence. When in doubt, keep the step.

For a touched plan with no recorded step, suggest a first action if session context or a plan you already read supports it. Label it `Suggested next step` and include the plan path. Leave the file as it is and continue without a prompt.

Use the helper to rewrite a recorded step.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --set-next-step "<path>" "<one line>"
```

Use one line of text. The helper stores it as a quoted scalar so `#` and `:` survive `--get`. If the helper exits 3, keep the file as it is and report that it has no frontmatter. Summarize recorded-step decisions as `next-step: rewrote N, kept M` when there were candidates.

---

## Step 2c — Load on Kick-Off

The list `## Load on Kick-Off` in `agent-session.md` answers one question: **what must the next session read in full before it starts?** `/kick-off` reads every document on it, so each one costs context in each session.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loko facts
```

The block prints facts, not decisions. No output: go to Step 3. A `Note:` line or an error: repeat it, leave the list and go to Step 3.

**Decide what the list should be**, from these facts and from what you know: this session's work, the "Notes for Next Session" and the starter prompt that you write in this wrap, and the open TODO items.

- **Keep** every pinned entry, and each `missing` one: its document may be on another branch. Only the owner removes a pin.
- **Add** what the next session needs in full: a plan that it continues, a document of the area that it changes. A changed file is a reason to look at a document, not a reason to add it. Never add what the owner took off the list in this session. If one part is enough, `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-doc-status --sections "<path>"` lists its sections with their sizes: add `path.md#heading`.
- **Remove** a completed plan, a document that says it is temporary when its end has come (`says:` shows the line; read it in its place, for an example or a quote says nothing), and what the next session does not need.
- **Not sure:** an entry that is there stays, and a new one stays out.
- A list above the limit in the total line must get shorter, unless the next session needs all of it.

No change: say nothing and go to Step 3. Else edit the section, with no question:

- No section yet: create `## Load on Kick-Off` directly above the first `## Session:` heading, or at the end of the file.
- One bullet for each document: `- docs/a.md` or `- [Deployment](docs/b.md#deployment)`. Never the same file twice.
- To find a bullet to remove, compare paths, not text: `./docs/a.md`, `/docs/a.md#part` and `docs/a.md` are one document (`"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-doc-status --loko-normalize` reads one path per line). Leave the other lines, the comments and the heading as they are, also when no bullet is left.

Then run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loko total`, and print:

> **Load on Kick-Off** (+<X>, -<Y>)
> Added: docs/a.md (12,300 bytes) — the next session continues it
> Removed: docs/p.md — plan completed · `- docs/p.md`
> <the total line>
> To undo: put the removed bullets back and remove the added ones, in `## Load on Kick-Off` of `agent-session.md`. `<!-- pin -->` behind a bullet keeps it.

---

## Step 3 — Session Log

1. Read `$DOCS_PATH/agent-session.md`
2. Count the session entries currently in the file.
3. **If the count >= $ARCHIVE_THRESHOLD**, perform archive rotation:

   **If `$ARCHIVE_STRATEGY` is `numbered`:**
   - Check `$DOCS_PATH/$ARCHIVE_DIR/` for existing `archive-NN.md` files
   - Create the next `archive-NN.md` (increment highest NN by 1)
   - Move the oldest entries into it, keeping only `$ARCHIVE_KEEP` most recent
   - Update the archive reference comment at the top of `agent-session.md`

   **If `$ARCHIVE_STRATEGY` is `dated`:**
   - For each entry to archive, create `$DOCS_PATH/$ARCHIVE_DIR/YYYY-MM/DD-slug.md`
   - Update `$DOCS_PATH/$ARCHIVE_DIR/INDEX.md` with a markdown link
   - Remove archived entries from `agent-session.md`
   - Keep only `$ARCHIVE_KEEP` most recent entries

4. Check if the most recent session entry has an `[in progress]` tag (created by `/take-note`):

   **If `[in progress]` entry exists:**
   - Finalize it in-place: remove the `[in progress]` tag from the title
   - Update Summary and Key Achievements with the full session's work
   - Fill in "Notes for Next Session" (this is wrap's responsibility, not take-note's)
   - Do NOT create a new entry — finalize the existing one

   **If no `[in progress]` entry exists:**
   - Read the session template (first check `$DOCS_PATH/SESSION_TEMPLATE.md`, then `$KOJI_SKILLS/templates/$TEMPLATE/SESSION_TEMPLATE.md`)
   - Append a new session entry at the **bottom** of `agent-session.md`, filling in all fields

5. Use `[$KOJI_LEAD]` as the agent tag (Claude, Codex or agy; or the appropriate tag from `$AGENTS`).

6. **Template hygiene when writing an entry.** Strip the template's HTML comments (`<!-- … -->`) — they are instructions to you, not entry content. Under `### Test Results`, when nothing was run (docs-only session, nothing user-reachable changed), write a single `- n/a — <reason>` line instead of leaving checkboxes or padding a "no GUI smoke — …" sentence. This convention holds for every project template, including ones scaffolded before it was written down.

7. **Placeholder gate (v0.8.0).** An entry that still carries template placeholders is not finalized. After writing a new entry (or finalizing an `[in progress]` one), check **only the entry you just wrote** — never the whole log, or one leaked `[Description]` in an old entry would block every future wrap:

   ```bash
   source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
   SESSION_LOG="$DOCS_PATH/agent-session.md"
   TEMPLATE_USED="$DOCS_PATH/SESSION_TEMPLATE.md"
   [ -f "$TEMPLATE_USED" ] || TEMPLATE_USED="$KOJI_SKILLS/templates/$TEMPLATE/SESSION_TEMPLATE.md"
   LAST_START=$(grep -n '^## Session:' "$SESSION_LOG" | tail -1 | cut -d: -f1)
   if [ -z "$LAST_START" ]; then
     echo "placeholder gate: no '## Session:' heading in $SESSION_LOG — the entry was not written; go back to sub-step 4."
   else
     ENTRY_TMP=$(mktemp)
     tail -n "+$LAST_START" "$SESSION_LOG" > "$ENTRY_TMP"
     "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-session-placeholders "$TEMPLATE_USED" "$ENTRY_TMP" > "$ENTRY_TMP.left" 2> "$ENTRY_TMP.err"
     GATE_RC=$?
     case "$GATE_RC" in
       0) echo "placeholders: none" ;;
       1) echo "Session entry still has placeholder \"$(head -1 "$ENTRY_TMP.left")\" — fill it before wrap can continue."
          cat "$ENTRY_TMP.left" ;;
       *) echo "placeholder gate unavailable (exit $GATE_RC): $(cat "$ENTRY_TMP.err")" ;;   # a helper/template problem, not a placeholder — do not treat as a block
     esac
     rm "$ENTRY_TMP" "$ENTRY_TMP.left" "$ENTRY_TMP.err" 2>/dev/null || :
   fi
   ```

   The helper prints every `[…]` token from the template that survives verbatim in the entry — checkbox marks and the `[<agent>]` tags in `$AGENTS` excluded — so it works against a project's own `SESSION_TEMPLATE.md` too. That is how a project adds an obligation that must be answered every session: a line such as `**AI-lens**: [angle | none | n/a (reason)]` in its template makes wrap refuse to finalize until the bracket is replaced. If anything is printed, **stop here**: fill the field from this session's context and re-run the check. Only a field you genuinely cannot know halts the wrap — say which one and why, and do not proceed to Step 4.

---

## Step 4 — Permission Hygiene

Resolve the *effective* permission mode with the helper — not by reading the project files yourself. Since Claude Code 2.1.257, `permissions.defaultMode: bypassPermissions` (and `auto`) set in `.claude/settings.json` or `.claude/settings.local.json` **does not take effect**; only user settings (`~/.claude/settings.json`), managed settings, or the `--permission-mode` CLI flag can set it. The old two-file check inspected exactly the files that can no longer set bypass and ignored the ones that can — and older `/koji-init` wrote the now-inert key into the local file, so a stale mirror is common.

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-permission-mode
echo "Effective mode: $EFFECTIVE_MODE (source: $MODE_SOURCE) | bypass: $EFFECTIVE_BYPASS | Claude Code: $CLAUDE_VERSION"
if [ -n "$INERT_LOCAL_MODE" ]; then echo "note: .claude/settings.local.json sets defaultMode=$INERT_LOCAL_MODE — inert since Claude Code 2.1.257 (/kick-off offers cleanup)"; fi
if [ -n "$INERT_PROJECT_MODE" ]; then echo "note: .claude/settings.json sets defaultMode=$INERT_PROJECT_MODE — inert since Claude Code 2.1.257 (/kick-off offers cleanup)"; fi
```

The helper walks managed → local → project → user in Claude Code's own precedence, skips the inert project-scope values, honors `disableBypassPermissionsMode` / `disableAutoMode`, and reads the **main checkout's** `.claude/` when you are in a worktree (`SETTINGS_ROOT` — Claude Code writes `settings.local.json` there, not in the worktree). `APPROXIMATE=true` is always set: a `--permission-mode` / `--dangerously-skip-permissions` launch flag is invisible to any settings scan, so this is the best file-based answer, not a guarantee.

**Bypass short-circuit.** If `EFFECTIVE_BYPASS` is `true`, skip the rest of Step 4 silently (the inert notes above are the only output). Bypass-mode entries are session noise (auto-allowed tool calls), not curated grants — promoting them would bloat `settings.json` with machine-specific cruft. Move to Step 5. An inert project-scope key alone does **not** short-circuit — that was the bug. `auto` mode does not short-circuit either: under auto, entries in `settings.local.json` are still the user's own "always allow" clicks, which the filter below should see.

If `SETTINGS_ROOT` differs from `PROJECT_ROOT` (you are in a linked worktree), print one line — `permission hygiene: skipped in worktree; settings live in <SETTINGS_ROOT>` — and move to Step 5: the promoted `settings.json` would live in another checkout, and this wrap could not commit it.

Otherwise, if `$SETTINGS_ROOT/.claude/settings.local.json` exists (treat missing/unreadable files as having no fields set):

1. Read `settings.local.json` (session-accumulated permissions)
2. Read `settings.json` (committed permissions)
3. Compare — find permissions in local that aren't already in committed
4. **Filter with judgement.** First, check existing `settings.json` permissions — if a new permission is already covered by a broader pattern (e.g., `Bash(git diff:*)` already covers `Bash(git diff --stat)`), skip it entirely. Then categorize the remaining into three buckets:

   **Auto-promote** (clearly safe, reusable across sessions — add without asking):
   - Standard dev commands: `git status`, `git diff`, `git log`, `git add`, `git commit`, `git branch`, `git stash`, `git rev-parse`
   - Build/run commands: `npm run`, `npm install`, `npx`, `cargo`, `go build`, `go test`, `python`, `pytest`, `make`
   - File ops: `mkdir`, `chmod`, `ls`, `cat`, `wc`
   - Tool permissions: `Read`, `Edit`, `Write`, `Glob`, `Grep`
   - koji scripts: `source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source <script>`, one exact rule per script — e.g. `Bash(source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect)`. Never a `*` in the path: with a trailing `:*`, Claude Code reads it as literal text and the rule never matches.

   **Auto-skip** (never promote):
   - Absolute paths specific to this machine (e.g., `/Users/alice/specific/file`)
   - One-time exploratory commands (ad-hoc `find`, `grep` with very specific patterns)
   - Destructive commands: `rm -rf`, `git push --force`, `git reset --hard`, `git checkout .`
   - Commands that should always prompt for safety

   **Grey area** (potentially useful but not obviously safe — never promoted automatically, never asked about):
   - Broader `Bash` patterns that aren't standard dev commands (e.g., `Bash(curl:*)`, `Bash(docker:*)`)
   - Commands that touch external services (e.g., `Bash(gh:*)`, `Bash(ssh:*)`)
   - Permissions that are project-specific but not machine-specific (e.g., `Bash(./scripts/deploy.sh)`)
   - Batch similar perms into one group and infer from existing approved/denied patterns in `settings.json`; anything genuinely new and ambiguous stays grey.

5. **If there are auto-promoted permissions**, briefly list them (one line summary, not a full list):

   > Promoted 4 permissions to settings.json (git, npm, koji scripts). Run `cat .claude/settings.json` to review.

6. **Grey-area items that can't be inferred** are never asked about: leave them in `settings.local.json` un-promoted and name them in the one-liner — `Skipped 2 grey-area permissions: Bash(docker compose:*), Bash(gh:*)`. Auto-promote still applies; only the judgment call is withheld.

7. Merge auto-promoted + user-approved into `settings.json`, preserving existing entries. Do not duplicate.
8. If nothing new to promote, skip this step entirely — no output.

---

## Step 5 — Commit Proposal

**Important:** Steps 1-4 above only edit files. No commits happen until this step.

1. Run `git status` and `git diff --stat` to capture **all** changes (session work, wrap doc updates, and permission changes).

   Suggest related tests for changed files and list the session’s memory notes. Suggestions never start a test. This block runs in its own shell, so it reads the marker itself:

   ```bash
   source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
   START=$(cat "$SESSION_START_FILE" 2>/dev/null || true)
   "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-checks suggest "$START" 2>/dev/null || :
   NOTES=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-memory changed "$START" 2>/dev/null || true)
   if "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-memory adopted; then
     HERE=""; [ "$MAIN_ROOT" = "$PROJECT_ROOT" ] || HERE=" here"
     [ -z "$NOTES" ] || { echo "Memory notes this session (committed with the docs$HERE):"; printf '%s\n' "$NOTES"; }
     if [ "$MAIN_ROOT" != "$PROJECT_ROOT" ]; then
       MAIN_NOTES=$(cd "$MAIN_ROOT" && "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-memory changed 2>/dev/null || true)
       [ -z "$MAIN_NOTES" ] || { echo "Memory notes saved in the main checkout (a /wrap there commits them):"; printf '%s\n' "$MAIN_NOTES"; }
     fi
   elif [ -n "$NOTES" ]; then
     echo "Memory notes this session (not adopted: /wrap leaves them out of the commit):"; printf '%s\n' "$NOTES"
   fi
   [ -z "$NOTES" ] || "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-memory check 2>/dev/null || true
   ```

   Show the problems `check` prints, in the summary. They do not block the commit.
2. Classify every changed file as either **code** (session work) or **docs** (koji files: `$DOCS_PATH/lessons.md`, `$DOCS_PATH/AI_HANDOFF.md`, `$TODO_PATH`, `$DOCS_PATH/COMPLETED_TASKS.md`, `$DOCS_PATH/agent-session.md`, `$DOCS_PATH/SESSION_TEMPLATE.md`, `$DOCS_PATH/$ARCHIVE_DIR/**`, `$PLANS_DIR/**`, `$RESEARCH_DIR/**`, `.claude/settings.json`, and the memory folder `$DOCS_PATH/memory/**` in an adopted project, in any checkout).
3. **Amend eligibility** — compute once, before choosing a strategy:

   ```bash
   source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-amendable
   echo "Amendable: $AMENDABLE ($REASON) | HEAD: \"$HEAD_SUBJECT\" ($((HEAD_AGE_SECONDS / 60)) min ago)"
   ```

   One more informational line, before the commit: a branch already merged into the default branch gets this wrap's commit where a kick-off on the default branch will not see it. Silent on a detached HEAD, on the default branch, on a fresh branch, or when anything is missing. Never a prompt.

   ```bash
   BR=$(git symbolic-ref -q --short HEAD 2>/dev/null) || BR=""
   DEF=$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) || DEF=""; DEF="${DEF#origin/}"
   if [ -z "$DEF" ]; then for c in main master; do if git show-ref -q --verify "refs/remotes/origin/$c"; then DEF="$c"; break; fi; done; fi   # the remote default first: a stale local main must not beat origin/master
   if [ -z "$DEF" ]; then for c in main master; do if git show-ref -q --verify "refs/heads/$c"; then DEF="$c"; break; fi; done; fi
   MERGED=0   # the remote ref first, then the local one: a stale local default must not hide a merge
   if [ -n "$DEF" ]; then for r in "refs/remotes/origin/$DEF" "refs/heads/$DEF"; do
     if git show-ref -q --verify "$r" && git merge-base --is-ancestor HEAD "$r" 2>/dev/null; then MERGED=1; break; fi
   done; fi
   if [ -n "$BR" ] && [ -n "$DEF" ] && [ "$BR" != "$DEF" ] && [ "$MERGED" = 1 ] && git reflog show --format=%gs "refs/heads/$BR" 2>/dev/null | grep -q '^commit'; then
     echo "⚠ $BR is already merged into $DEF — this wrap's commit lands on $BR, where a kick-off on $DEF will not see it."
   fi
   ```

   `AMENDABLE=true` means HEAD is your own, single-parent commit, made after this session's `/kick-off` sentinel, and not known to be pushed (as of the last fetch). Folding the wrap docs into the work commit they belong to is the same-session case — "I committed the work five minutes ago; the session log goes with it." It is an *option*, never a default. When `AMENDABLE` is `false`, never offer it; `REASON` says why (`pushed`, `other-author`, `no-sentinel`, `borrowed-marker`, `merge-commit`, …). The exact command, when amending:

   ```bash
   git commit --amend --no-edit --trailer "Wrap-Folded-In: <one line — e.g. session log, handoff, TODO>"
   ```

   `--no-edit --trailer` keeps the subject, body and existing trailers (`Co-Authored-By`, `Claude-Session`) intact — appending a paragraph by hand detaches them. If `git commit --trailer` is unsupported (git < 2.32), use `git commit --amend --no-edit` and mention the fold in the session log instead; never rewrite the message by hand.

4. **Commit gate** — runs once, after staging and before any commit, in every strategy below. One block resolves the command and runs it: a gate resolved in one block is empty in the next (a fresh shell), and an empty gate would pass without running.

   `auto` picks only `lint:check` (check-only by convention — a bare `lint` script is often `--fix` and mutates the tree). Anything mutating or slow must be configured explicitly (`.koji.yaml` → `wrap: { commit_gate: "<command>" }`). Test suites never run by default. If the block prints `Commit gate: none`, skip to the strategy. It runs the gate against the working tree (the staged files are what gets linted in practice — a check-only gate reads the tree). Run the block with `run_in_background`: a gate can outlast a foreground call. Change and stage nothing until it ends. Decide only from its `Gate exit:` line: a configured gate without one has failed.

   ```bash
   source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
   [ $? = 0 ] && [ -n "${WRAP_COMMIT_GATE_TIMEOUT:-}" ] || { echo "Gate exit: 1 | koji-detect failed"; exit 1; }   # never "no gate"
   case "${WRAP_COMMIT_GATE:-auto}" in   # empty must mean auto, never "no gate"
     none) GATE="" ;;
     auto) if [ -f "$PROJECT_ROOT/package.json" ] && grep -q '"lint:check"' "$PROJECT_ROOT/package.json"; then GATE="npm run lint:check"; else GATE=""; fi ;;
     *)    GATE="$WRAP_COMMIT_GATE" ;;
   esac
   if [ -n "$GATE" ]; then echo "Commit gate: configured"; else echo "Commit gate: none"; fi
   if [ -n "$GATE" ]; then
   GATE_LOG=$(mktemp)
   TREE_BEFORE=$( (git -C "$PROJECT_ROOT" diff --binary; git -C "$PROJECT_ROOT" write-tree) | cksum)
   # koji-timeout is real timeout(1) when present and a supervisor otherwise, so
   # the gate is never uncapped and nothing it spawns outlives it.
   GATE_TIMEOUT="${WRAP_COMMIT_GATE_TIMEOUT:-1800}"
   case "$GATE_TIMEOUT" in ''|*[!0-9]*|0) GATE_TIMEOUT=1800 ;; esac
   CHECK_START=$(cd "$PROJECT_ROOT" && KOJI_CHECK="$GATE" "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-checks begin 2>/dev/null) || CHECK_START=""
   (cd "$PROJECT_ROOT" && "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-timeout "$GATE_TIMEOUT" bash -c "$GATE") > "$GATE_LOG" 2>&1
   GATE_EXIT=$?
   [ -z "$CHECK_START" ] || (cd "$PROJECT_ROOT" && "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-checks finish wrap "$CHECK_START" "$GATE_EXIT") || :
   # 124 and 125 are the supervisor's, not the gate's. Folding them into "the
   # gate failed" would cost the user their wrap and name the wrong cause: 124
   # is the deadline, 125 means the supervisor could not start at all.
   case "$GATE_EXIT" in
     124) # A deadline IS an abort — the tree is unverified, so nothing is
          # committed. Say so once, here, and let the decision list below skip
          # its generic line rather than contradict this one.
          echo "Commit gate TIMED OUT after ${GATE_TIMEOUT}s — the tree is unverified, so nothing is committed; changes remain staged."
          echo "  Configure wrap.commit_gate_timeout (seconds) or a faster wrap.commit_gate in .koji.yaml, or set it to none."
          # A linter walks every folder of the project: a worktree in it can double the work.
          TOP=$(git -C "$PROJECT_ROOT" rev-parse --show-toplevel)
          git -C "$PROJECT_ROOT" worktree list --porcelain | sed -n 's/^worktree //p' | { IN=""; while IFS= read -r W; do
            [ ! -d "$W" ] || case "$W" in "$TOP"/*) IN=1; echo "  This worktree is inside the project, so the gate may scan it too: $W" ;; esac
          done; [ -z "$IN" ] || echo "  Exclude it in the gate's own ignore list, or move it out of the project."; }
          ;;
     125) # Only the SUPERVISOR's own 125. koji-timeout passes a command's status
          # through unchanged, and docker run and git bisect both exit 125 — so a
          # bare rewrite to 0 would take a failing gate's 125 and commit a red
          # tree. koji-timeout prefixes every self-diagnostic with "koji-timeout:".
          if grep -q '^koji-timeout:' "$GATE_LOG"; then
            echo "note: the gate supervisor could not start (temp dir unusable) — gate SKIPPED, proceeding as if unavailable"
            GATE_EXIT=0
          else
            echo "Commit gate failed (exit 125) — nothing committed."
          fi ;;
   esac
   TREE_AFTER=$( (git -C "$PROJECT_ROOT" diff --binary; git -C "$PROJECT_ROOT" write-tree) | cksum)
   if [ "$TREE_BEFORE" = "$TREE_AFTER" ]; then GATE_TOUCHED=no; else GATE_TOUCHED=yes; fi
   echo "Gate exit: $GATE_EXIT | gate modified tracked files: $GATE_TOUCHED"
   if [ "$GATE_EXIT" != 0 ]; then echo "--- gate log (last 20 lines)"; tail -20 "$GATE_LOG"; fi
   rm "$GATE_LOG" 2>/dev/null || :
   fi
   ```

   (The checksum covers the staged tree and unstaged changes to *tracked* files only, so a linter writing an untracked `.eslintcache` is not mistaken for a formatter.) Decide:

   - `GATE_EXIT=0` and `GATE_TOUCHED=no` → **pass**. Print nothing more.
   - `GATE_EXIT=124` → **failed (deadline)**, whatever the log shows. The block above already printed the reason; do **not** repeat the generic line. Show the gate log the block printed and abort exactly as the failed case below does.
   - `GATE_EXIT=127` or the log tail shows `command not found` (any gate), or — **only when the gate is a Node command** (`auto`, or a configured command starting with `npm` / `npx` / `node` / `pnpm` / `yarn`) — the log tail shows `Cannot find module` / `ENOENT`, or `package.json` exists but `$PROJECT_ROOT/node_modules` does not → **gate unavailable — skipped**. One warning line; continue as if there were no gate. An unavailable gate never aborts a wrap (a fresh clone must not lose its session log to a missing `node_modules`). A failing `cargo test` or `make check` is never waved through on a Node heuristic.
   - `GATE_TOUCHED=yes` (the gate formatted files) → restage the same set and re-run the gate block **once**: `if [ -n "$(git -C "$PROJECT_ROOT" diff --cached --name-only)" ]; then git -C "$PROJECT_ROOT" diff --cached --name-only -z | xargs -0 git -C "$PROJECT_ROOT" add --; fi`. A second `yes`, or a non-zero exit, → **failed**.
   - Any other non-zero exit → **failed**. Show the gate log the block printed, then **abort**: `Commit gate failed (exit $GATE_EXIT) — nothing committed; changes remain staged.` Skip to sub-step 7 (its leftover cleanup still runs) and **skip sub-step 8** — nothing was committed, so the session-start sentinel and per-session state stay in place for the wrap that eventually lands the commit. Autonomy never means committing a red tree.

   Include the tree ID, elapsed time and any repeat in the summary. Never skip a repeated check. Leave hooks alone during wrap.

   Optional pre-push integration for the hook owner: wrap an existing command with `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-checks pre-push 'npm run lint:check'`. Replace the example with the exact gate command. It runs under Bash and returns the command’s exit code. Only the same directory, command and index tree qualify as a repeat. Unstaged or untracked changes disable comparison.

   In the **Split** strategy the gate runs once, before the first commit — a check-only gate reads the whole tree, so per-commit runs add nothing.

5. **Commit rule.** No approval wait: apply the strategy (sub-step 6), print the message you used, commit. A failed gate still aborts (sub-step 4). **If `git commit` (or the amend) itself exits non-zero** — a hook, signing, or identity failure; Bash here is not `errexit`, so check `$?` — print its output, say `Commit failed (exit N) — nothing committed; changes remain staged.`, and treat it exactly like a failed gate: sub-step 7 reports it (and still cleans up leftovers), sub-step 8 is skipped.

   **Memory guard.** Right before **every** `git commit` or amend (Together, each Split commit, a docs-only commit, an amend), run:

   ```bash
   "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-memory guard-staged; GUARD=$?
   [ "$GUARD" = 0 ] || echo "Memory guard failed (exit $GUARD) — nothing committed; changes remain staged."
   [ "$GUARD" = 0 ] && [ -z "$(git diff --cached --name-only)" ] && echo "Nothing left staged after the memory guard — commit skipped."
   true
   ```

   It unstages a staged memory note that has a likely secret or an email address and prints `left out: <file>` for it. On any non-zero exit, make no commit and skip sub-step 8 (the marker stays; sub-step 7's leftover cleanup still runs), like a failed gate. When nothing is left staged, skip that commit; sub-step 8 still runs.

6. Determine the commit strategy:

   **If there are only doc changes (work was already committed):**
   - Stage all doc files, run the gate (sub-step 4).
   - **If `AMENDABLE=true`:** the docs belong with the commit you just made. When `$COMMIT_STRATEGY` is `amend-if-same-session` **and** `HEAD_AGE_SECONDS` < 43200 (12 h), amend and say: `Folded wrap docs into "<HEAD_SUBJECT>" (saved preference amend-if-same-session)`. Otherwise commit separately as `docs(koji): update session logs` and add one line: `HEAD was your unpushed same-session commit — to fold docs-only wraps in automatically: koji-config set commit_strategy amend-if-same-session`.
   - **If `AMENDABLE=false`:** commit `docs(koji): update session logs` (commit rule).

   **If there are only code changes (no docs were modified — unlikely during wrap):**
   - Stage all files, run the gate, commit a single conventional commit for the work (commit rule).

   **If there are both code changes AND doc changes (mixed worktree):**

   First, check `$COMMIT_STRATEGY` for a saved preference:

   **If `$COMMIT_STRATEGY` is `together` or `amend-if-same-session`:** stage everything, run the gate, one commit. Tell the user: `Using saved preference: single commit. (Change with koji-config set commit_strategy split)`. `amend-if-same-session` applies to docs-only wraps only — a mixed tree is **never** amended automatically, because that would fold unrelated new code into the previous commit.

   **If `$COMMIT_STRATEGY` is `split`:** Use the saved preference — split into two commits (code first, docs second). Tell the user: `Using saved preference: split commits. (Change with koji-config set commit_strategy together)`

   **If `$COMMIT_STRATEGY` is empty (no preference yet), or holds anything other than `together` / `split` / `amend-if-same-session`** (say so in one line and treat it as empty): this is the one question `/wrap` asks. It is a policy choice that persists — globally, in `~/.config/koji/config.yaml` — so it is asked once per machine, not once per wrap. Ask using `AskUserQuestion`:

   > This wrap has both code and doc changes. How should /wrap commit from now on?

   Options:
   - A) One commit — everything together (recommended for most workflows) → `koji-config set commit_strategy together`
   - B) Split — code commit first, then docs commit → `koji-config set commit_strategy split`
   - C) Amend the last commit this time only — fold everything into `"<HEAD_SUBJECT>"` (<N> min ago) — **only when `AMENDABLE=true`**; persists nothing, so the next wrap asks again (to make docs-only folds automatic: `koji-config set commit_strategy amend-if-same-session`)

   If A: save, then stage everything, run the gate, one commit.
   If B: save, then split into two commits (code first, docs second).
   If C: stage everything, run the gate, amend with the exact command from sub-step 3.

   **If `AskUserQuestion` is not callable** (headless runtime): use `together` for this wrap only and do **not** save it — print `commit strategy: together (no prompt available; not saved)` — so a later interactive wrap still asks.

   **Override:** If the saved preference is `together` but the code and docs changes are clearly unrelated (e.g., code is a bug fix but docs are from a different task), keep the preference and say so in one line. Never a prompt, never a change to the saved preference.

   **Together**: Stage everything, run the gate, commit one conventional commit (commit rule). **Done — one commit total.**
   **Split**: Execute exactly two commits in sequence:
     1. `git reset -q` first — the index may already hold everything (`/duet-impl` stages with `git add -A`), and a split that starts from a full index commits the docs into the "code" commit and leaves the second commit empty. Then stage **only code files** (`git add` each by name). Run the gate. Print the work commit message, commit.
     2. Stage **only doc files** (`git add` each by name). Commit with `docs(koji): update session logs`.
     **Done — two commits total.**

7. **After committing**, run `git status`. If the worktree is clean, move on. If there are unexpected leftover changes, **report them to the user** but do NOT create additional commits. Let the user decide in the next step or manually. If the gate aborted the commit, say so here again in one line. Then clean up this session's leftovers, whether or not the commit landed (koji-scratch finds the checkout itself):
   ```bash
   "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scratch clean --keep-watch   # show removed, kept or unregistered paths and link the decision record
   "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-keep prune || true   # list-only (no prompts): show completed+merged kept runs ready to retire
   ```

8. **Delete the session-start sentinel and per-session state** so the next `/kick-off` creates a fresh boundary — **only when this wrap's commit landed** (or there was nothing to commit). If the gate aborted, the memory guard failed or the commit command itself failed (sub-steps 4–5), skip this step entirely: the marker and per-session state stay for the wrap that eventually lands it (sub-step 7's leftover cleanup already ran).
   ```bash
   source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect || exit $?   # nothing below may run on empty paths
   "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-memory seen 2>/dev/null || true
   "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scratch watch --clear || true
   rm "$SESSION_DIR/start" "$SESSION_DIR/start-session" 2>/dev/null || :
   # a borrowed marker (a linked worktree reading the main checkout's) goes only when this session wrote it
   if [ "$SESSION_START_FROM" = main ] && [ "$SESSION_START_OWNED" = 1 ]; then rm "$MAIN_SESSION_DIR/start" "$MAIN_SESSION_DIR/start-session" 2>/dev/null || :; fi
   [ -n "$SESSION_DIR" ] && { rm "$SESSION_DIR/duet-rules.json" 2>/dev/null || :; }
   rmdir "$SESSION_DIR" 2>/dev/null || true
   ```
   Idempotent. The `[ -n "$SESSION_DIR" ]` guard prevents `rm /duet-rules.json` if the variable is unset. `rmdir` is a no-op if other state lives in the dir — sibling skills writing to `$SESSION_DIR` should add their own cleanup line. Runs unconditionally at end of Step 5. Without a fresh `/kick-off`, the next `/wrap` degrades to working-tree-only diff (Step 2c sees only uncommitted changes).

---

## Step 6 — Starter Prompt & Session Name

**Session name** — derive a short kebab-case name from **the commit message you used in Step 5** (on a split, the work commit's; when Step 5 amended, the amended commit's subject — `git log -1 --format=%s`): take the conventional-commit subject, drop the type, keep a scope that names the work (`item-48`, `auth`) and drop one that is a version or `koji`, then kebab-case the result. The commit message has already distilled this session's work; re-deriving from the session log is duplicate work and usually produces a vaguer name.

Examples:
- `feat(v0.5.8): /duet-impl — N+1 review-pass formula` → `duet-impl-n-plus-1-review-pass-formula`
- `fix(v0.6.1): koji-doc-status BSD-awk newline crash` → `koji-doc-status-bsd-awk-newline-crash`
- `docs(item-48): the plan locked` → `item-48-the-plan-locked`

**Fallback** — when Step 5 was skipped or aborted (no commit message exists), or its subject is the generic `docs(koji): update session logs`, derive from the title of the session log entry just written. Same kebab-case shape.

Tell the user:

> **Session name:** `<suggested-name>`
> Rename this session: `/rename <suggested-name>`

The `/rename <name>` slash command renames the *active* Claude Code session — no quit/restart needed (unlike `claude -n`, which is a launch flag that starts a NEW session under that name). As of Claude Code v2.x there is no programmatic rename available to skills (GH issue #50040 closed as duplicate, no hook or tool exposed), so this step prints the suggested name and the user types `/rename` to apply it. If/when upstream exposes a rename tool, this step can auto-apply.

**Starter prompt** — generate a **3-5 sentence** briefing for the next session:
- Current project state (1 sentence)
- What was accomplished this session (1 sentence)
- The single most important thing to do next (1-2 sentences)
- Any blockers or things to watch out for (if applicable)

Output this clearly labeled as **"Starter Prompt for Next Session:"**

Finally, remind the user:
> Tip: Next session, run `/kick-off` to auto-load this context — no need to paste.

---

## Checklist

Before finishing, verify:
- [ ] `lessons.md` updated (if applicable)
- [ ] `AI_HANDOFF.md` updated (if state/rules changed)
- [ ] `$TODO_FILE` updated (if task state changed)
- [ ] Active plans' `next-step` re-checked for candidates touched this session
- [ ] Session entry appended to `agent-session.md`, with no surviving template placeholders
- [ ] Archive rotation performed (if threshold reached)
- [ ] Permissions reviewed against the *effective* mode (helper, not the project files)
- [ ] Commit gate ran before any commit (or was `none` / unavailable — said so)
- [ ] Amend used only when `AMENDABLE=true`, never on a pushed or foreign commit
- [ ] Commit made (message printed; no approval wait)
- [ ] Starter prompt generated
