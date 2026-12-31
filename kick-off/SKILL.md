---
name: kick-off
description: "Start a new session with context. Reads the last session entry and AI handoff to bootstrap the agent, or takes a custom focus as argument."
user-invocable: true
disable-model-invocation: false
allowed-tools:
  - Bash
  - Read
  - Edit
  - Grep
  - Glob
  - AskUserQuestion
---

# Kick Off

**Language:** write prose and questions in the conversation's language; keep headings, YAML frontmatter, commands and file names unchanged.

Run the preamble to detect project configuration and environment.

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
if ! KICKOFF_CHILDREN=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-detect --kickoff-children); then
  printf '%s\n' 'Could not check this folder for child projects. Stop kick-off here.' >&2
elif [ -n "$KICKOFF_CHILDREN" ]; then
  printf 'Found child projects. Stop kick-off here.\n%s\n' "$KICKOFF_CHILDREN"
  printf '%s\n' 'Start Claude in the chosen repo. Its project memory may be missing in this session.'
else
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-update-check

  echo "=== koji kick-off ==="
  echo "Project: $PROJECT_NAME"
  echo "koji: v$(tr -d '[:space:]' < "$KOJI_SKILLS/VERSION" 2>/dev/null)"

  echo "Has session log: $HAS_SESSION_LOG"
  echo "Has handoff: $HAS_HANDOFF"
  echo "Has lessons: $HAS_LESSONS"
  echo "Has TODO: $HAS_TODO"

  # --- Standing session instructions (optional, user-level) ---
  SESSION_INSTRUCTIONS=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-config get session_instructions 2>/dev/null || true)
  if [ -n "$SESSION_INSTRUCTIONS" ]; then echo "Session instructions: $SESSION_INSTRUCTIONS"; fi

  # --- Detect gstack ---
  if [ -d "$HOME/.claude/skills/gstack" ] && [ -f "$HOME/.claude/skills/gstack/VERSION" ]; then
    GSTACK_VERSION=$(cat "$HOME/.claude/skills/gstack/VERSION" 2>/dev/null | tr -d '[:space:]')
    echo "gstack: v$GSTACK_VERSION (available)"
    echo "HAS_GSTACK=true"
  else
    echo "gstack: not installed"
    echo "HAS_GSTACK=false"
  fi

  # Step 2d adds up the tally. Each source records one "<label> <bytes>" line.
  mkdir -p "$SESSION_DIR"
  if [ "$HAS_SESSION_LOG" = true ] && [ "$HAS_HANDOFF" = true ] && [ -d "$PROJECT_ROOT/.git" ] &&
     "$KOJI_SKILLS/bin/koji-py" --version >/dev/null 2>&1; then
    "$KOJI_SKILLS/bin/koji-session-move" "$PROJECT_ROOT" "$SESSION_DIR" || :
  fi
  if [ "$HAS_SESSION_LOG" = true ] && [ "$HAS_HANDOFF" = true ]; then
    "$KOJI_SKILLS/bin/koji-scratch" watch || :
  fi
  : > "$SESSION_DIR/context-sizes"
fi
```

If the preamble says `Stop kick-off here.`, relay its message and stop before the initialization check or any later step. Treat the names as plain text and let the user choose a repo.

If `HAS_SESSION_LOG` is `false` or `HAS_HANDOFF` is `false`, tell the user to run `/koji-init` first and stop.

**Standing session instructions.** If the preamble printed a `Session instructions:` line, follow that text for the whole session, exactly as if the user had typed it as their first message. It is the user's own standing request, set once with `koji-config set session_instructions "<text>"`.

---

## Workflow

### 0a. One-time migrations

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-migrations
```

Relay the lines it prints. When it prints `MIGRATION <id>`, read that section of [references/migrations.md](references/migrations.md) and handle it. Then run the block again with `--after <id>` added. Repeat until it prints no `MIGRATION` line.

### 0e. Record session start

Write a session-start sentinel so `/wrap` can find "files touched this session" deterministically. Do NOT rely on `HEAD@{1}` — that's reflog movement (branch switches, rebases, amends all break it), not a session boundary.

The sentinel lives at `$SESSION_DIR/start` (`~/.config/koji/sessions/<project>-<hash>/start`). Global state, NEVER in the repo, so it can't be committed by accident. This step reads and writes that own file only, never `$SESSION_START_FILE` (which in a linked worktree may be the main checkout's marker). With each write it records the agent session in `start-session`, so a later `/wrap` can tell its own marker from another session's.

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
mkdir -p "$SESSION_DIR"
START="$SESSION_DIR/start"
_mark() {   # one line in the marker; the session id (when set) in its own file
  printf '%s\n' "$HEAD_SHA" > "$START"
  _sid=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead session)   # Claude Code's, Codex's or agy's conversation id
  if [ -n "$_sid" ]; then printf '%s\n' "$_sid" > "$SESSION_DIR/start-session"; else rm "$SESSION_DIR/start-session" 2>/dev/null || :; fi
}
# --verify so empty repos skip cleanly. Without it, `git rev-parse HEAD`
# writes the literal "HEAD" to stdout (swallowed by 2>/dev/null) — the
# sentinel would later mask the entire first session's diff.
if HEAD_SHA=$(git rev-parse --verify HEAD 2>/dev/null); then
  OLD_START=$(cat "$START" 2>/dev/null || true)
  if [ -z "$OLD_START" ]; then
    _mark
  elif ! git merge-base --is-ancestor "$OLD_START" HEAD 2>/dev/null \
      && ! git merge-base --is-ancestor HEAD "$OLD_START" 2>/dev/null; then
    # A rebase or an amend left the marked commit off this branch (or gc
    # removed it): its range would list commits of other sessions. A marker
    # that is only ahead of HEAD (an older checkout) is kept.
    _mark
    echo "Session start reset to HEAD: the old marker ($OLD_START) is not in this branch's history."
  fi
fi
```

**First-write-wins:** if the file already exists (a previous `/kick-off` was not followed by `/wrap`), do NOT overwrite — the real session start is preserved across accidental re-kick-offs. The one exception is in the block: a marker that is on neither side of HEAD's history is reset, with one line. `/wrap` deletes the file at end-of-session, so the next `/kick-off` creates a fresh marker.

**Empty-repo behavior:** if the project has no commits yet (no HEAD), the sentinel is NOT written this kick-off — the next `/kick-off` after the first commit will write it cleanly. /wrap in the meantime degrades to working-tree-only diff (the list step then sees only uncommitted changes).

### 0j. Project memory (v0.14.0)

koji keeps the project's memory in the repo (`<docs dir>/memory/`), for every agent. This step reports it, links this machine to it, and adopts it when the user asks.

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-memory kickoff
printf 'MEM_STATE=%s\nMEM_READ=%s\nMEM_PATH=%s\nMEM_CHANGED=%s\nMEM_LINE=%s\nMEM_HOWTO=%s\n' "$MEM_STATE" "$MEM_READ" "$MEM_PATH" "$MEM_CHANGED" "$MEM_LINE" "$MEM_HOWTO"
```

Use `koji-memory kickoff --adopt` only when asked to keep memory in the repo. For an explicit request to read Claude's configured memory, use `kickoff --read-configured` instead. Read its index once. Never copy or commit custom notes. Steps 2 and 3 use `MEM_READ` and `MEM_LINE`.

### 1. Check for user-provided focus

If the user typed text after `/kick-off` (e.g., `/kick-off build the news landing page`), use that as the **session focus** — skip reading the last session's starter prompt and use the user's intent instead. Still read handoff and lessons for context.

If no args provided, proceed to step 2.

### 2. Read context (always)

Read these files and internalize the content — do NOT dump them back to the user:

1. `$DOCS_PATH/AI_HANDOFF.md` — project state, architecture rules, gotchas
2. `$TODO_PATH` — open tasks, tech debt, blockers (if `$HAS_TODO` is `true`)
3. **Lessons.** Run this block once, for every file size:

   ```bash
   "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-kickoff-lessons
   ```

   It prints the ten newest lessons in full and one line for each other lesson, in at most 24,576 bytes, and records the size. After item 4: for each line that matters for this session (its focus, the last notes, the open tasks), read that lesson in `$DOCS_PATH/lessons.md` at its line number. When older ones were left out, search the file for one or two words of the focus. Record each one as `lesson:<line>` with its bytes, as Tier 2 records a file. Do not read the whole file. Mention a warning in one line in the brief. Accept an empty result.
4. `$DOCS_PATH/agent-session.md` — read the **last** session entry for continuity (what was done, notes for next session)
5. `$MEM_PATH/MEMORY.md` — only when 0j printed `MEM_READ=1` (the project's memory index; Claude Code loads it by itself otherwise)

Then record what this step read (bytes per source, for 2d; each block is a fresh shell):

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-memory kickoff
SZ="$SESSION_DIR/context-sizes"
{ [ -f "$DOCS_PATH/AI_HANDOFF.md" ] && printf 'handoff %s\n' "$(wc -c < "$DOCS_PATH/AI_HANDOFF.md" | tr -d ' ')"
  [ "$HAS_TODO" = true ] && [ -f "$TODO_PATH" ] && printf 'todo %s\n' "$(wc -c < "$TODO_PATH" | tr -d ' ')"
  [ "$MEM_READ" = 1 ] && [ -f "$MEM_PATH/MEMORY.md" ] && printf 'memory-index %s\n' "$(wc -c < "$MEM_PATH/MEMORY.md" | tr -d ' ')"
  _ls=$(grep -n '^## Session:' "$DOCS_PATH/agent-session.md" 2>/dev/null | tail -n 1 | cut -d: -f1)   # the last entry, read in item 4
  [ -n "$_ls" ] && printf 'session-entry %s\n' "$(tail -n "+$_ls" "$DOCS_PATH/agent-session.md" | wc -c | tr -d ' ')"
  :; } >> "$SZ"
```

### 2b. Gather extended context (tiered)

Three tiers of additional context. No config needed — triggers are automatic.

**Tier 1 — Baseline (always):**

Run:

```bash
CURRENT_BRANCH=$(git branch --show-current 2>/dev/null)
[ -n "$CURRENT_BRANCH" ] || CURRENT_BRANCH="detached"   # --show-current prints empty (not non-zero) on detached HEAD
UNCOMMITTED=$(git status --porcelain 2>/dev/null | wc -l | tr -d ' ')

echo "Branch: $CURRENT_BRANCH"
echo "Uncommitted changes: $UNCOMMITTED"

for filter in open-plan active-research invalid; do
  case "$filter" in
    open-plan) label="Active plans" ;;
    active-research) label="Active research" ;;
    invalid) label="Frontmatter warnings" ;;
  esac
  if records=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --filter "$filter"); then
    count=0
    if [ -n "$records" ]; then
      count=$(printf '%s\n' "$records" | wc -l | tr -d ' ')
    elif [ "$filter" = invalid ]; then
      continue
    fi
    printf '%s: %s\n' "$label" "$count"
    [ "$count" = 0 ] || printf '%s\n' "$records"
    if [ "$filter" = open-plan ]; then
      "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --waiting
      "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --check-bases
    fi
  else
    printf 'Could not list %s records.\n' "$filter" >&2
  fi
done
```

Include the branch, uncommitted changes and any printed plan warnings in the brief. A plan that `waits only for` checks is built and passed: show its line. Load its file only when `## Load on Kick-Off` lists it. Respect optional `branch:` and `base:` fields. Never switch branches automatically.

Use the printed records in the brief. The seven tab-separated fields are `path\tkind\tstatus\tstatus_source\torigin\ttarget\tnext_step`.

Show one line for each kind with active records. For each entry, show the project-relative path and status. Add `inferred` when field 4 is `inferred`. Append ` — <next-step>` when field 7 contains a step. Omit the dash and step when field 7 is `-`.

> **Pending plans:** `docs/plans/first.md` (in-progress — Run the fixtures), `docs/plans/second.md` (pending, inferred)
> **Pending research:** `docs/research/idea.md` (unvalidated — Check the logs)

List invalid records on a separate line. Include each path and the raw status from field 3.

> **Frontmatter warnings:** <path> (invalid status: `<raw>`)

**Active-plan auto-load (always fires when set is small):**

If the printed active-plan count is `1` or `2`, read each printed plan path and use the plan body as context. Prefix the path with `$PROJECT_ROOT/` if your read tool needs an absolute path. Add one line per loaded plan to the brief.

> Active plan loaded: \<slug\> (\<status\>)

Record each loaded plan's size as `plan:<project-relative path>`. Step 2c can then count the same file once.

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
while IFS=$'\t' read -r ap_path ap_rest; do
  [ -f "$PROJECT_ROOT/$ap_path" ] && printf 'plan:%s %s\n' "$ap_path" "$(wc -c < "$PROJECT_ROOT/$ap_path" | tr -d ' ')" >> "$SESSION_DIR/context-sizes"
done <<< "$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --filter open-plan 2>/dev/null || true)"
```

`<slug>` = `basename "$p_path" .md`. Skip silently when count is `0` (nothing to do) or `> 2` (the user should curate via `## Load on Kick-Off` directly; auto-loading 3+ plans inflates kick-off context unpredictably).

At ≤ 2 active plans, "active" ≈ "relevant" — load it. This catches the case where a recent `/wrap` or `/duet-plan` locked a plan the next session is going to work on, but `/wrap` has not put it in `## Load on Kick-Off` yet, or the notes for the next session do not name it.

**Tier 2 — Reference-follow (if session note has references):**

If the "Notes for Next Session" from step 2 mentions specific files, directories, plans, or modules:

1. List `$PLANS_DIR` and `$RESEARCH_DIR` — read any plan/research file whose filename matches keywords from the note (not a plan that only waits for checks)
2. Grep `$DOCS_PATH/$ARCHIVE_DIR/` for archived sessions matching the focus topic — read the top 2 matches (headers + summary only, not full entries)
3. If the note mentions specific file paths, read them if they exist and are <200 lines

Internalize all findings — do not dump raw content to user. Record each file read: `source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect; printf 'tier2:%s %s\n' "<file, relative to $PROJECT_ROOT>" "$(wc -c < "<file>" | tr -d ' ')" >> "$SESSION_DIR/context-sizes"` (for a plan or research file, use the label `plan:<file, relative to $PROJECT_ROOT>`: `plans/auth.md` and `research/auth.md` stay two entries). The 2d line reports the total.

**Skip** if session note is generic ("continue from where we left off") or absent.

**Tier 3 — Codebase orient (if first session, stale handoff, or no session note):**

Triggers when ANY of:
- `agent-session.md` has no session entries (just created by `/koji-init`, only header/template content)
- Last session entry date is >7 days ago (stale)
- Last session entry has no "Notes for Next Session" content (no direction)

Run:

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
# Tech stack
for f in package.json go.mod Cargo.toml pyproject.toml Gemfile pom.xml composer.json; do
  [ -f "$PROJECT_ROOT/$f" ] && echo "STACK_FILE: $f"
done
# Structure
find "$PROJECT_ROOT" -maxdepth 2 -type d \
  ! -path '*/.git/*' ! -path '*/node_modules/*' ! -path '*/.koji/*' \
  ! -path '*/__pycache__/*' ! -path '*/dist/*' ! -path '*/build/*' \
  ! -path '*/vendor/*' ! -path '*/.git' 2>/dev/null | head -30
# Recent commits
git log --oneline -5 2>/dev/null
# Key docs
for f in ARCHITECTURE.md CONTRIBUTING.md API.md; do
  if [ -f "$PROJECT_ROOT/$f" ]; then echo "DOC: $f"; fi
done
```

Read detected stack files (just the name/version/framework fields, not the entire file). Read key doc headers (first 10 lines only). Internalize — add 1-2 lines to the brief.

### 2c. Load user-curated docs (opt-in via `## Load on Kick-Off` section)

Projects can opt specific docs into kick-off context by adding a section to `agent-session.md` (above the first `## Session:` entry, alongside the rotating session log):

```markdown
## Load on Kick-Off

- [<label>](docs/FOO.md)
- [Deployment](docs/BAR.md#deployment) <!-- pin -->
- docs/BAZ.md
- /QUX.md
```

Skip this step if the section is absent. Use Markdown links or paths relative to the project root. An optional `#heading` selects a section. A trailing `<!-- pin -->` protects a bullet from automatic removal.

**Query per-bullet status via the shared helper** (`koji-doc-status`, also used by `/inspect-doc-drift`):

```bash
LOKO_REPORT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-doc-status --load-on-kickoff) || exit $?
# stale_action read via the helper, NOT an inline awk: the skill renderer
# strips awk `$N`/`$0` field refs, which would break the quote-stripping below
# and silently fall back to `warn` regardless of the configured value.
STALE_ACTION=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-doc-status --get-docs-key stale_action 2>/dev/null | grep -E '^[a-z_]+$' || true)
[ -n "${STALE_ACTION:-}" ] || STALE_ACTION=warn
printf 'STALE_ACTION=%s\n' "$STALE_ACTION"
if [ -n "$LOKO_REPORT" ]; then printf '%s\n' "$LOKO_REPORT"; fi
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-doc-status --loko-ranges
```

Use the printed policy and the tab-separated records from `LOKO_REPORT`.

```
<path>\t<status>\t<drift>\t<last_commit>\t<covers>\t<missing>
```

with `status ∈ {fresh, stale, orphan, exempt, untagged, working-doc, missing, malformed}`. The helper already honors `docs.stale_threshold` from `.koji.yaml` (default `10`) when deciding `fresh` vs `stale`. If `$LOKO_REPORT` is empty, the section is absent or has no valid bullets — skip the rest of this step silently.

**For each record — decide load + warning based on `status` and `$STALE_ACTION`.** Read nothing yet: the size check comes first.

- `missing` → emit `warn: Load on Kick-Off references <path> (missing)`; do not load.
- `malformed` → emit `warn: malformed frontmatter in <path>`; Read the file anyway (count as `untagged`).
- `orphan` → Read the file; emit `⚠ <path>: covered path '<missing>' no longer exists. Doc may describe removed code.`; count as `orphan`.
- `stale` → apply `$STALE_ACTION`:
  - `warn` (default): Read the file; emit `⚠ <path>: <drift> commits behind`; count as `stale`.
  - `skip`: do not load; emit `skipped: <path> (<drift> behind)`; count as `stale-skipped`.
- `fresh` → Read the file silently; count as `loaded`.
- `exempt` → Read the file silently; count as `loaded` (doc declared `covers: none` — intentionally untagged, no drift tracking expected).
- `untagged` → Read the file silently; count as `untagged` (loaded but no drift signal).
- `working-doc` → Read the file silently, unless 2b's auto-load already read it this kick-off; count as `working-doc` (file under `$PLANS_DIR/` or `$RESEARCH_DIR/` — koji working docs, never code-coverage docs; drift bookkeeping doesn't apply).

**Compute the load size** before you read. Fill the two arrays with the normalized paths you will read, quoted separately. Exclude files already read in 2b.

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
loaded_paths=()       # budgeted documents
working_doc_paths=()  # additional plans and research
TOTAL_CHARS=$("$KOJI_SKILLS/bin/koji-doc-status" --loko-bytes "${loaded_paths[@]}")
TOTAL_TOKENS=$((TOTAL_CHARS * 2 / 5))   # 2.5 bytes per token: measured on large reads of project documents (median 2.4)
# Working docs stay out of the budget. Step 2b already recorded auto-loaded plans.
printf 'load-on-kick-off %s\n' "$TOTAL_CHARS" >> "$SESSION_DIR/context-sizes"
for wd in "${working_doc_paths[@]}"; do
  printf 'plan:%s %s\n' "${wd#"$PROJECT_ROOT"/}" "$("$KOJI_SKILLS/bin/koji-doc-status" --loko-bytes "$wd")" >> "$SESSION_DIR/context-sizes"
done
WORK_CHARS=$("$KOJI_SKILLS/bin/koji-py" -c 'import os, sys
t = {}
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    k, _, n = line.rpartition(" ")
    if k.startswith("plan:") and n.strip().isdigit():
        t[os.path.realpath(os.path.join(sys.argv[2], k[5:]))] = int(n)   # one size per plan: the last line wins
print(sum(t.values()))' "$SESSION_DIR/context-sizes" "$PROJECT_ROOT")
echo "Counted: ~$TOTAL_TOKENS tokens | working docs: ~$((WORK_CHARS * 2 / 5)) tokens, not counted"
echo "RAISE_TO=$(( (TOTAL_TOKENS * 12 / 10 / 1000 + 1) * 1000 ))"   # 2c' option C: the count × 1.2, up to the next 1k
for d in "${loaded_paths[@]}"; do   # the budget warning names the heaviest
  printf '%s bytes  %s\n' "$("$KOJI_SKILLS/bin/koji-doc-status" --loko-bytes "$d")" "$d"
done | sort -rn
```

**Read budget config from `.koji.yaml`** (both keys optional). Keys MUST live inside the top-level `docs:` block to be honored. `budget_silent` accepts `true`/`yes`/`on`/`1` (case-insensitive); anything else is false. Read via the `koji-doc-status` helper — NOT an inline awk. The reader needs a *dynamic* `$0 ~ "..."key"..."` match, and the skill renderer strips awk `$N`/`$0` field refs from this body; inlined, it would syntax-error to empty and the fallbacks below would silently win, ignoring your `.koji.yaml` config (the exact failure mode step 2b's helper-script note warns about):

```bash
_kds="${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-doc-status

BUDGET_WARN=$("$_kds" --get-docs-key budget_warn_tokens 2>/dev/null | grep -E '^[0-9]+$' || true)
[ -n "${BUDGET_WARN:-}" ] || BUDGET_WARN=24000

_budget_silent_raw=$("$_kds" --get-docs-key budget_silent 2>/dev/null || true)
case "$_budget_silent_raw" in
  true|TRUE|True|yes|YES|Yes|on|ON|On|1) BUDGET_SILENT=true ;;
  *) BUDGET_SILENT=false ;;
esac
printf 'BUDGET_WARN=%s BUDGET_SILENT=%s\n' "$BUDGET_WARN" "$BUDGET_SILENT"
```

**In the brief** (step 3 below), append one line summarizing the doc-load pass — always show size, and always include all four count buckets even when zero (consistent shape makes drift/untagged growth obvious across sessions):

> Docs: <loaded> loaded (~<kchars>k chars / ~<ktokens>k tokens), <stale> stale, <orphan> orphan, <untagged> untagged, <missing> missing
> Working docs: <n>, ~<ktokens>k tokens, not counted   (only when a working doc was read)

Counts:
- `loaded` = total successfully-read files (fresh + exempt + untagged + stale-warned + orphan + malformed), working docs not included
- `stale` = tagged docs with drift > threshold (loaded unless `stale_action=skip`)
- `orphan` = tagged docs whose covered paths no longer exist
- `untagged` = loaded docs with no `covers` frontmatter (no drift signal). Docs declaring `covers: none` are NOT counted here — that sentinel means "intentionally untagged".
- `missing` = bullet paths that didn't resolve to a file

If `stale > 0`, `orphan > 0`, or `untagged > 0`, also list specifics on the next line:

> Attention: orphan <path>, stale <path> (<drift>), untagged <path>. Run `/inspect-doc-drift` to fix.

### 2c'. Budget warning (only if over threshold)

If `$TOTAL_TOKENS > $BUDGET_WARN` **and** `$BUDGET_SILENT` is `false`, warn the user. Otherwise skip this sub-step silently.

Pick the top 3 heaviest docs from the size block's list (use the top 2 for the non-interactive one-liner).

**Interactive mode — fire an `AskUserQuestion` menu:**

> ⚠ Load on Kick-Off will take ~<ktokens>k tokens (threshold: <BUDGET_WARN/1000>k).
>
> Heaviest docs:
>   - <path> (~<N>k chars)
>   - <path> (~<N>k chars)
>   - <path> (~<N>k chars)
>
> **What would you like to do?**

Options:
- **A) Continue** — proceed with kick-off (default). No write. Warning will fire again next kick-off if still over.
- **B) Trim** — show the full per-doc size list, prompt the user for which bullets to remove from `## Load on Kick-Off` in `agent-session.md`. Edit the file to drop the chosen bullets, then run 2c's first block and the size block again, also when no bullet is left: this kick-off does not read them. Does NOT touch the docs themselves.
- **C) Raise threshold** — bump `budget_warn_tokens` in `.koji.yaml` to `$RAISE_TO`. Show the user the exact diff first, then apply on confirm.
- **D) Silence** — set `budget_silent: true` in `.koji.yaml`. Future kick-offs still show size but no menu. Show diff, confirm, apply.

**Non-interactive fallback — auto mode, or any reason `AskUserQuestion` should not fire:**

Skip the menu. Emit a single actionable line alongside the brief, then continue with kick-off. The next kick-off will naturally reflect any edits — do NOT suggest re-running `/kick-off`, and do NOT describe the menu options (they're unreachable in this mode):

> ⚠ Load on Kick-Off: ~<ktokens>k tokens (threshold: <BUDGET_WARN/1000>k). Heaviest: <path1> (~<N>k), <path2> (~<N>k). To trim, edit `## Load on Kick-Off` in `agent-session.md`. To raise or silence, set `budget_warn_tokens` or `budget_silent` under `docs:` in `.koji.yaml`.

**`.koji.yaml` edit mechanics** (for interactive C and D — done via the `Edit` tool, not sed):

1. Read `.koji.yaml`. Identify whether a top-level `docs:` block exists.
2. **If a `docs:` block exists**: insert or update the target key (`budget_warn_tokens` or `budget_silent`) as a sibling of existing keys like `stale_threshold` / `stale_action`. Preserve all other keys, comments, and ordering.
3. **If no `docs:` block exists**: append a new `docs:` block at the end of the file.
4. **Before writing**, show the user a minimal diff:

   > I'll update `.koji.yaml`:
   >
   > ```diff
   >  docs:
   >    stale_threshold: 10
   > +  budget_warn_tokens: 26000
   > ```
   >
   > Proceed? (y/n)

5. On `y`: apply via `Edit`. Confirm: `Raised budget_warn_tokens to 26k.` / `Silenced budget warnings.`
6. On `n`: no write, warning stays for this session.

**Edge case — no `.koji.yaml` exists at all** (rare; file is normally created by `/koji-init`): omit options C and D from the menu. Show A and B only, plus the hint `Run /koji-init to persist koji config.`

**Fail-safe**: if size computation, yaml parsing, or the helper errors out, degrade silently and continue — never block kick-off on doc-loading issues.

### 2c''. Read the documents

Read only the printed ranges for each selected document (`path, first line, last line, bytes`, inclusive). For `full`, warn about the missing heading and read the whole file. A document without ranges loads in full. Do not print the contents.

---

### 2d. Context total (always runs)

One real total over everything kick-off loaded, whatever 2c did. Print it and put the line in the brief.

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py -c "
import os, sys
roots = []
if len(sys.argv) > 2 and sys.argv[2]:
    for r in (os.path.normpath(sys.argv[2]), os.path.realpath(sys.argv[2])):
        r = r.rstrip('/') + '/'
        if r not in roots:
            roots.append(r)
t = {}
try:
    for line in open(sys.argv[1]):
        k, _, n = line.rpartition(' ')
        if k and n.strip().isdigit():
            if ':' in k:
                pfx, rel = k.split(':', 1)
                cands = [os.path.normpath(rel)]
                if os.path.isabs(rel):
                    cands.append(os.path.realpath(rel))
                for c in cands:
                    for r in roots:
                        if c.startswith(r):
                            rel = c[len(r):]
                            break
                    else:
                        continue
                    break
                rel = os.path.normpath(rel)
                if rel.startswith('./'):
                    rel = rel[2:]
                k = '%s:%s' % (pfx, rel)
            t[k] = int(n)   # the last line per label wins
except OSError:
    pass
if t:
    top = sorted(t.items(), key=lambda kv: -kv[1])[:3]
    tot = sum(t.values())
    print('Context loaded: ~%d tokens (%.1f KB; largest: %s)' % (tot * 2 // 5, tot / 1024.0, ', '.join('%s ~%d' % (k, n * 2 // 5) for k, n in top)))
" "$SESSION_DIR/context-sizes" "$PROJECT_ROOT" 2>/dev/null || :
```

### 3. Brief the user

Output a concise briefing (not a wall of text):

> **Session start — $PROJECT_NAME** (`$CURRENT_BRANCH`)
>
> Last session: [1-line summary of what was done]
> Handoff says: [1-line — highest priority open task from TODO.md if it exists, otherwise from AI_HANDOFF.md]
> Watching out for: [1-line gotcha from lessons, if relevant — otherwise skip]
> [If active plans > 0: **Pending plans:** <path> (<status>[, inferred][ — <next-step from field 7>]), ...]
> [If active research > 0: **Pending research:** <path> (<status>[, inferred][ — <next-step from field 7>]), ...]
> [If invalid frontmatter > 0: **Frontmatter warnings:** <path> (invalid status: `<raw>`)]
> [If tier 2: Also read: plan X, 2 related archived sessions]
> [If tier 3: Codebase: React 18 + Express, 12 source dirs]
> [If uncommitted > 0: Note: N uncommitted changes from previous session]
> [If `MEM_LINE` from 0j is not empty: print it as is]
>
> **Focus:** [user's arg if provided, OR the "Notes for Next Session" from the last entry]

### 4. Suggest gstack workflows (only if gstack detected)

If `HAS_GSTACK` is `true`, analyze the current dev phase from the handoff and session log, then suggest **2-3 relevant gstack skills** — not all of them, just what makes sense right now.

**Phase detection heuristics:**

- **Planning/early stage** (handoff has mostly unchecked items, few completed):
  - Suggest: `/office-hours` (brainstorm), `/plan-eng-review` (lock architecture)

- **Active development** (in-progress items, recent code changes):
  - Suggest: `/investigate` (if debugging), `/browse` (if frontend), `/design-review` (if UI work)

- **Pre-ship** (feature complete, needs polish/review):
  - Suggest: `/qa` (test + fix), `/review` (pre-landing diff review), `/ship` (create PR)

- **Post-ship** (just deployed or merged):
  - Suggest: `/canary` (monitor production), `/document-release` (update docs)

- **Security/infrastructure work**:
  - Suggest: `/cso` (security audit), `/careful` (safety guardrails)

Format as a short suggestion, not a menu:

> **gstack:** Looks like active frontend work — `/browse` to preview, `/design-review` for visual polish, or `/qa` when ready to test.

If gstack is not detected, skip this step entirely — no output.

### 5. Ready

End with:

> Ready to go. What's first?
