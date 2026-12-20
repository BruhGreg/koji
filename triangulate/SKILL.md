---
name: triangulate
description: "Multi-side debate on one question — the lead + an outside voice (agy, codex or claude, never your own family), or the lead + two outside voices on request, argue in parallel, iterate across rounds as needed to converge. You synthesize the call. Web research per voice."
user-invocable: true
disable-model-invocation: false
allowed-tools:
  - Bash
  - Read
  - Write
  - Agent
  - WebSearch
  - WebFetch
  - AskUserQuestion
---

# /triangulate

Three reference points → one decision. Your own voice (a background subagent) + outside voice (agy, codex or claude, never your own family; or both of your two outside CLIs, on request) + **you**. Each AI runs in parallel with web + codebase research, presents its position, and you synthesize the call. **Multi-round when one pass isn't enough** — after the first synthesis you can dispatch another round (each voice gets the others' adversarial counter-prompts) until you've converged.

Family relationship to `/duet-plan`: same multi-side debate pattern, but `/duet-plan` lets the agents detect `VERDICT: AGREE` and locks a plan file, while `/triangulate` keeps **you** as the synthesizer — user inside the loop, not just approver.

## When to invoke

Use when the user types `/triangulate`, says "let's triangulate this", "triangulate X", or similar. The word "triangulate" is rare enough to be a reliable trigger on its own — no `duet` keyword guard needed.

Examples:
- "let's triangulate the error struct shape"
- "/triangulate should we use enum or string-kind hybrid"
- "triangulate the click-nav hook design"

Don't auto-invoke on generic "let's decide" / "help me think this through" — those should keep using `/duet-plan` (for multi-round consensus) or just normal conversation.

## Preamble

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-update-check $([ "${UNATTENDED:-}" = 1 ] && echo --notice)   # unattended: a notice, never the update question
# Outside-voice preflight: refuses to run when THIS session is itself inside
# another agent's harness (codex or agy — an outside voice cannot be the same
# model), prints the outside-voice order, and warns on a known-bad codex CLI.
# It runs under NO_CODEX too: inside such a harness the lead's voice is that
# agent's model, so even a lead-only run would be mislabeled.
# Exit 78 = dispatch refused. It must STOP THE RUN, not just this block.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-preflight || exit $?
echo "=== koji triangulate ==="
echo "Project: $PROJECT_NAME"
```

**If the preamble exits 78 — dispatch refused.** Its message says why. If it asks for the lead's family (an agy lead), run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead set <your model id>` once, then run the preamble again. Otherwise this shell belongs to a review koji started: stop the run and report *"outside review unavailable: <the message>; no outside process started. Missing coverage."* **Never substitute a fresh-context reviewer of the lead's own family** — the quota-substitution rule does not apply here. A failed Bash block does not halt the agent; stopping is your job.

If no outside voice is installed (none of the outside CLIs your lead may use is on PATH, in the configured order), warn and continue in lead-only mode (degraded — true triangulation needs both AI voices):

```bash
case "${VOICES:-one}" in
  agy|codex|claude) ;;   # the user named it: Step 1 checks it, and stops without it
  *) if ! "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-exec --available >/dev/null 2>&1; then
       echo "WARN: no outside voice on PATH (agy, codex or claude, never your own family). Running in lead-only mode (no triangulation)."
       NO_CODEX=1
     fi ;;
esac
```

## Arguments / question extraction

The question is whatever the user provided after the skill name:

| User said | Question |
|---|---|
| "triangulate how to shape the SimError struct" | "how to shape the SimError struct" |
| "let's triangulate the click-nav hook design" | "the click-nav hook design" |
| "/triangulate should we use enum or hybrid" | "should we use enum or hybrid" |
| "/triangulate" (no question) | ask user once via AskUserQuestion — unattended: ask nothing; stop and return `triangulate: no question given` to the caller |

Flags (all optional — most users never need any):
- `--stances=<a>,<b>` — assign opposing stances: `<a>` to your own voice, `<b>` to every outside voice (e.g., `convention,principled`). Default: every voice gets the same prompt and forms its own take from its own priors.
- `--rounds N` — max rounds (default 1). The user opts into additional rounds via prompt after each synthesis.
- `--no-codex` — your own voice only, no outside voice at all (degraded — not really triangulation, but useful when no outside voice is available). The name predates agy; it turns off agy too.
- `--keep` — keep `/tmp/triangulate-<sha>/` for debugging (default: cleaned at end of run).
- **Both outside voices** ("with agy and codex", "three voices", "both outside voices") → `VOICES=both`, this run only (there is no saved setup here): you + your two outside CLIs, each pinned. With one CLI installed, one outside voice, and a line says why.
- **One provider** ("codex only", "use agy") → `VOICES=codex` (or `agy`, `claude`) in the Preamble block and in Step 1's block, this run only: that CLI, pinned, never another.
- **agy model** ("agy on gemini-4-carbon") → `AGY_MODEL`: every agy call of the run uses that Gemini model.
- **Unattended** (the phrase "unattended", or a call from an unattended run) → set `UNATTENDED=1` in the Preamble block and in Step 1's block. The run asks nothing: a missing question is an error to the caller, Step 3 asks no question (the rounds run to the limit), Step 5 saves nothing, Step 6 keeps the run dir, and the report says `unattended: the caller decides and saves`.

**Outside-voice effort: default xhigh, opt down by saying so.** The outside voice runs at `xhigh` (~30-min timeout per provider, ~2.5× tokens; agy clamps to the highest level its model offers). Drop to `high` ONLY when the user's invocation phrase signals lighter effort — e.g., "quick triangulate", "lighter pass", "use high effort", "save tokens", "fast pass". Don't downgrade for "the question seems simple" or similar heuristics; only on explicit user signal. Your own voice inherits the session's effort level — set it (for Claude Code, `/effort max`) before running if you want a max-effort voice.
- `--no-save` — in-session only; skip persistence entirely (no fold-in, no prompt, no file write).
- `--save-as plans/<slug>.md` or `--save-as research/<slug>.md` — explicit override; skip the judgment and write a new file directly.
- `--update <path>` — explicit override; skip the judgment and append a synthesis section to an existing plan/research file.
- `--no-anchor` — force the save prompt even when recent context shows a clear anchor doc (use when the synthesis should be saved separately from the doc it looks like it belongs to).

**Persistence is context-driven by default** — Step 5 folds the synthesis into the doc it is clearly a sub-decision of (its *anchor*), or prompts where to save when there is no such doc. The flags above are escape hatches when you already know.

## Step 1 — Setup

```bash
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1   # claude | codex | agy; the lead's files are round-N-$LEAD_CLI.md
T=${TMPDIR:-/tmp}; RUN_DIR=$(mktemp -d "${T%/}/triangulate-XXXXXX") || exit 1
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scratch snap "$RUN_DIR" --allow-unregistered || exit 1   # prints one line: show it to the lead
QUESTION="<question from invocation>"
echo "$QUESTION" > "$RUN_DIR/question.txt"

# ROUND starts here. Every later block is a fresh shell: re-substitute it there
# (2b's blocks stop without it); Step 4 increments it.
ROUND=1

# Default outside-voice effort: xhigh. Agent sets EFFORT=high TIMEOUT=900 BEFORE
# this block only when the user's invocation phrase signals lighter effort (see
# "Outside-voice effort" note in Flags above).
EFFORT="${EFFORT:-xhigh}"
TIMEOUT="${TIMEOUT:-1800}"
ROUND_LIMIT="${ROUNDS:-1}"

# Persist the RESOLVED pair. Each dispatch runs in a fresh shell, so re-applying
# these defaults there would silently overwrite a lighter invocation — the
# user's EFFORT=high TIMEOUT=900 would come back as xhigh/1800, raising effort
# and doubling the deadline against their explicit choice. Saved once, restored
# verbatim, exactly as duet-setup works for the duet skills.
printf '%s|%s\n' "$EFFORT" "$TIMEOUT" > "$RUN_DIR/codex-settings"

# The outside legs, one per line — `outside` (the agy → codex walk), or your two
# pinned CLIs (VOICES=both) — read by every later block. NO_CODEX: one `outside` leg,
# filled by 2b's placeholder.
if [ "${NO_CODEX:-0}" = "1" ]; then
  echo outside > "$RUN_DIR/legs"
else
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-backend outside-legs --voices "${VOICES:-one}" > "$RUN_DIR/legs" || exit 1
fi
if [ -n "${AGY_MODEL:-}" ]; then printf '%s\n' "$AGY_MODEL" > "$RUN_DIR/agy-model"; fi   # every agy call of the run (2b)
if [ "${UNATTENDED:-}" = "1" ]; then : > "$RUN_DIR/unattended"; fi   # Step 6 reads it in its own shell
if [ "${KEEP:-0}" = "1" ] || [ "${UNATTENDED:-}" = "1" ]; then : > "$RUN_DIR/keep"; fi   # finish honors it

# Optional opposing stances
STANCE_LEAD=""
STANCE_OUTSIDE=""
if [ -n "${STANCES:-}" ]; then
  STANCE_LEAD="${STANCES%,*}"
  STANCE_OUTSIDE="${STANCES#*,}"
  echo "Stances: $LEAD_CLI=$STANCE_LEAD, outside voice=$STANCE_OUTSIDE"
fi

PROJECT_CONTEXT="(repo: $(basename "$PROJECT_ROOT"); branch: $(git branch --show-current 2>/dev/null || echo unknown))"
# 2b runs in fresh shells: it reads the outside stance (line 1, may be empty)
# and the project context (line 2) from this file.
printf '%s\n%s\n' "$STANCE_OUTSIDE" "$PROJECT_CONTEXT" > "$RUN_DIR/outside-context"

echo "Question: $QUESTION"
echo "Run dir: $RUN_DIR"
echo "Round limit: $ROUND_LIMIT, effort: $EFFORT$([ -f "$RUN_DIR/unattended" ] && echo ", unattended")"
echo "Voices: $LEAD_CLI $(paste -s -d ' ' - < "$RUN_DIR/legs")$([ -f "$RUN_DIR/agy-model" ] && echo " (agy on $(cat "$RUN_DIR/agy-model"))")"
# A pinned agy has no next provider, and without bypass no web tools: say so now.
if grep -qx agy "$RUN_DIR/legs" && [ "$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-config get agy_bypass 2>/dev/null)" != yes ]; then
  echo "⚠ agy cannot search the web this run (agy_bypass is off) — its leg may drop out; koji-config set agy_bypass yes enables it"
fi

# No keep-awake here: lone /triangulate is interactive — it hands you the lock
# decision at the end, like /duet-review — so the machine stays active while you
# work. (The autonomous /plan-triangulate-review skill, which walks many findings
# unattended, holds its OWN keep-awake for the whole walk.)
```

## Step 2 — Round 1 dispatch (every voice in parallel, background)

Every voice runs as a **background task** so the user can keep working. After launching, briefly tell the user what's running and return control. Resume when the harness re-invokes with completion notifications.

### 2a. Your own voice (Agent tool, background)

Call the `Agent` tool with `run_in_background: true`:

- `subagent_type`: `general-purpose`
- `description`: `Triangulate round 1: lead voice`
- `prompt`: see template below
- `run_in_background`: `true`

Lead voice prompt (substitute `{question}`, `{project_root}`, `{project_context}`, optionally `{stance}`, and from Step 1's `Voices:` line `{n}`, its number of voices, and `{outside}`: the real names of the two legs (for example `agy and codex`), else `an outside model (<its CLI name>)`):

```
You are one of {n} AI voices being asked the same question in parallel. Also
answering: {outside}. Each voice is a different model family, with different
training and priors. The user will read every position and synthesize the
call — you do NOT need to reach consensus. Argue from your strongest reasoning.

QUESTION: {question}
REPOSITORY: {project_root}
{project_context}

{IF stance: Your assigned stance: argue strongly for the "{stance}" position.
Make the strongest case you can; do not hedge.}
{IF no stance: Pick the angle from which your answer feels most clear — and
commit to it. Don't try to cover every consideration; trust the other voices
to bring the angles you skip. Bring your strongest reasoning from one
viewpoint, not a balanced survey. Don't hedge.}

You may:
- Read files in the repo (Read tool)
- Search the web (WebSearch, WebFetch) for community best practice, framework
  docs, prior art
- Dispatch sub-agents for deep investigation if needed

Output structure (markdown):

## Position
<your recommendation in one paragraph>

## Reasoning
<bullet points or short prose, including any evidence from research/code>

## Tradeoffs
<honest acknowledgment of downsides>

## What I'd want the other voices to defend
<one question or angle you'd push the other voices on — used as adversarial
prompt if the user asks for another round>

Be specific. The user is the synthesizer; give them material to weigh, not
mush to defer to.
```

**Do NOT return control yet** — Step 2b still has to dispatch the outside legs (or write the NO_CODEX placeholder). Proceed to Step 2b before any user-facing "I'll come back with the synthesis" message; otherwise the outside voices never start.

When the Agent completion notification eventually arrives, write the result to `$RUN_DIR/round-${ROUND}-$LEAD_CLI.md` via the Write tool (`LEAD_CLI` is the first word after `Voices:` in Step 1's output; or run `koji-lead cli`).

### 2b. Outside voices — one block per leg (Bash, background)

**Skip this step entirely if `$NO_CODEX` is set** (no outside voice on PATH, or user passed `--no-codex`). In that case, write a placeholder file so the synthesis step has something to read:

```bash
if [ "${NO_CODEX:-0}" = "1" ]; then
  OUTSIDE_FILE="$RUN_DIR/round-${ROUND:?ROUND unset — re-substitute it in this block}-outside.md"   # the one leg Step 1 wrote
  printf '## Position\n\n(outside voice unavailable — lead-only triangulation; this is degraded mode, the user is the second perspective)\n' > "$OUTSIDE_FILE"
  echo "0" > "$OUTSIDE_FILE.exit"
  printf 'none - — skipped (NO_CODEX=1)\n' > "$OUTSIDE_FILE.provider"   # the record the persisted headings read
  echo "Skipped the outside-voice dispatch (NO_CODEX=1). Synthesis will use the lead's position + user judgment only."
  # Skip the rest of Step 2b.
fi
```

Otherwise dispatch normally:

```bash
# Fresh shell: these come from earlier blocks and are EMPTY here unless the
# agent re-substitutes them. Unset, they do not fail — they build a prompt with
# a hole in it, or write output to the wrong path, and the reviewer's honest
# answer to the wrong question then classifies as a clean pass.
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
: "${QUESTION:?QUESTION unset — re-substitute it in this block}"
: "${ROUND:?ROUND unset — re-substitute it in this block}"
: "${LEG:?LEG unset — run this block once per line of $RUN_DIR/legs, with LEG set to it}"
OUTSIDE_FILE="$RUN_DIR/round-${ROUND}-${LEG}.md"
{ IFS= read -r STANCE_OUTSIDE; IFS= read -r PROJECT_CONTEXT; } < "$RUN_DIR/outside-context" \
  || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$OUTSIDE_FILE.exit" 79 "cannot read the run's outside-context (Step 1) — stance and project context unresolved"

# Build STANCE_LINE outside the prompt — inline `$(…echo "Don't hedge"…)`
# substitution explodes on the apostrophe inside the double-quoted prompt.
if [ -n "$STANCE_OUTSIDE" ]; then
  STANCE_LINE="Your assigned stance: argue strongly for the \"$STANCE_OUTSIDE\" position. Make the strongest case you can; do not hedge."
else
  STANCE_LINE="Pick the angle from which your answer feels most clear — and commit to it. Do not try to cover every consideration; trust the other voices to bring the angles you skip. Bring your strongest reasoning from one viewpoint, not a balanced survey. Do not hedge."
fi
# The voices this prompt names: the lead (by its real name), and the other leg of a pair.
N=1; OTHERS=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead name) || exit 1
while IFS= read -r L; do N=$((N + 1)); [ "$L" = "$LEG" ] || OTHERS="$OTHERS and $L"; done < "$RUN_DIR/legs"
# Round N > 1: every voice's last position, read here from the run dir. Never
# paste a position into this block: a backtick or `$` in it would run.
PREVIOUS=""
if [ "$ROUND" -gt 1 ]; then
  PREVIOUS=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate-persist positions "$RUN_DIR" "$((ROUND - 1))" '#') \
    || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$OUTSIDE_FILE.exit" 79 "a round-$((ROUND - 1)) position is missing — not dispatching round $ROUND without it"
  PREVIOUS="
This is round $ROUND. Every voice's round-$((ROUND - 1)) position follows. Defend or revise your position against them, and answer the question each one ends with.

$PREVIOUS
"
fi

OUTSIDE_PROMPT="You are one of $N AI voices being asked the same question in parallel. Also answering: $OTHERS. Each voice is a different model family, with different training and priors. The user will read every position and synthesize the call — you do NOT need to reach consensus. Argue from your strongest reasoning.

QUESTION: $QUESTION
REPOSITORY: $PROJECT_ROOT
$PROJECT_CONTEXT

$STANCE_LINE
$PREVIOUS
You may read files in the repo and search the web as needed.

Output structure (markdown):

## Position
<your recommendation in one paragraph>

## Reasoning
<bullet points or short prose, including any evidence from research/code>

## Tradeoffs
<honest acknowledgment of downsides>

## What I would want the other voices to defend
<one question or angle you would push the other voices on>"

# Fresh shell: restore the pair Step 1 resolved, never re-default it here.
IFS='|' read -r EFFORT TIMEOUT < "$RUN_DIR/codex-settings" \
  || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$OUTSIDE_FILE.exit" 79 "cannot read the run's outside-voice settings — effort/timeout unresolved"

# Prompt to a file, then the outside voice reads it from stdin. A prompt on argv
# can exceed the argv ceiling (macOS ARG_MAX ~1MB shared with env); printf is a
# builtin and has no such limit. A regular-file redirect EOFs immediately, so no
# provider blocks on stdin.
PROMPT_TXT="$OUTSIDE_FILE.prompt"
printf '%s\n' "$OUTSIDE_PROMPT" > "$PROMPT_TXT"

# --leg outside walks the order (agy → codex → claude; --expect prose moves a blank reply
# on); agy, codex or claude pins that CLI. The run's Gemini model (Step 1; empty = agy's
# own) reaches every agy call. The .provider record says who answered.
AGY_MODEL=$(cat "$RUN_DIR/agy-model" 2>/dev/null || true)
KOJI_AGY_MODEL="$AGY_MODEL" "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-exec "$TIMEOUT" "$EFFORT" "$PROJECT_ROOT" "$OUTSIDE_FILE.provider" --expect prose --leg "$LEG" \
  < "$PROMPT_TXT" > "$OUTSIDE_FILE.raw" 2> "$OUTSIDE_FILE.err"
CE=$?; echo "$CE" > "$OUTSIDE_FILE.exit"
# Exit 78 is a refusal, NOT a reviewer failure: stop the run, report
# missing coverage, and do not substitute a reviewer of your own family. An `if` block, not
# `[ ... ] && ...`: as the last command of the block the && form returns 1 on a
# SUCCESSFUL review, so the harness would report every good dispatch as failed.
if [ "$CE" = "78" ]; then
  echo "FATAL: dispatch refused (exit 78, reason above) — stop the run, do not classify, do not substitute" >&2
fi
```

Run this Bash block once per line of `$RUN_DIR/legs`, with `LEG` set to it, each with **`run_in_background: true`** (only when `NO_CODEX` is unset). Every background task (yours and each outside leg) runs truly in parallel — no sequential dependency in round 1.

**Only now (after every task has been created — your Agent + one outside-voice Bash per leg, OR your Agent + NO_CODEX placeholder)** tell the user: *"Round ${ROUND}: the lead voice + the outside voice(s) dispatched in parallel. Each will research and present a position. I'll come back with the synthesis when all finish."* Then return control.

When an outside leg's notification arrives (or immediately, in `NO_CODEX` mode where the placeholder file was already written), run this with that leg's `LEG`:

```bash
OUTSIDE_FILE="$RUN_DIR/round-${ROUND}-${LEG}.md"   # fresh shell: re-substitute RUN_DIR, ROUND and LEG
# Lead-only mode wrote this leg's placeholder itself (the exact record below, and the .md): nothing ran, so there is no .raw to collect.
# A breaker record ("none - — skipped: <voice> timed out earlier in this run") is a real failure and falls through.
if [ "$(cat "$OUTSIDE_FILE.provider" 2>/dev/null)" = "none - — skipped (NO_CODEX=1)" ] && [ -s "$OUTSIDE_FILE" ]; then
  sed 's/^/outside voice: /' "$OUTSIDE_FILE.provider"; exit 0
fi
if "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record running "$OUTSIDE_FILE.provider"; then exit 2; fi   # PENDING: still running
# 2>/dev/null plus an explicit empty branch: a dispatch block that died before
# writing .exit would otherwise fall through to the "outside voice failed to
# respond" placeholder and let Step 3 synthesize a one-voice debate.
OUTSIDE_EXIT=$(cat "$OUTSIDE_FILE.exit" 2>/dev/null)
if [ -z "$OUTSIDE_EXIT" ]; then
  echo "FATAL: the outside-voice dispatch block never recorded a status. If its background task is still open, wait for the notification. Only when that task has ended, run the same block again; do not synthesize." >&2
  exit 79
fi
if [ "$OUTSIDE_EXIT" = "79" ]; then
  # The dispatch block was malformed (bad timeout/effort/root/record/prompt).
  # That is not an outside-voice failure, so an "unavailable position"
  # placeholder would send the run on to synthesize a one-voice debate. Fix the
  # block instead.
  echo "FATAL: the outside-voice dispatch block was malformed — no call was made. Fix the block; do not synthesize." >&2
  exit 79
elif [ "$OUTSIDE_EXIT" = "78" ]; then
  # Harness mismatch: no outside voice exists here, so a one-voice debate is not
  # a degraded debate, it is no debate. Stop rather than synthesize.
  echo "FATAL: dispatch refused (exit 78, reason above) — no outside voice. Stop the run." >&2
  exit 78
fi
sed 's/^/outside voice: /' "$OUTSIDE_FILE.provider" 2>/dev/null || echo "outside voice: (no record)"
# Any other non-zero (75 no usable reply, 127 none installed, …) is the LAST
# provider's status: every provider in the order failed.
if [ "$OUTSIDE_EXIT" = "124" ]; then
  echo "WARN: the outside voice timed out. Treating as empty position."
  printf '## Position\n(outside voice timeout — no position available)\n' > "$OUTSIDE_FILE"
elif [ "$OUTSIDE_EXIT" != "0" ]; then
  echo "WARN: outside voice exit $OUTSIDE_EXIT. See $OUTSIDE_FILE.err"
  printf '## Position\n(outside voice failed to respond)\n' > "$OUTSIDE_FILE"
else
  cp "$OUTSIDE_FILE.raw" "$OUTSIDE_FILE"
fi
```

**Proceed to Step 3 only after every voice's file exists** (yours, and one per leg). In normal mode that means waiting for every notification (your Agent + each outside leg's Bash). In `NO_CODEX` mode the placeholder file was written synchronously, so you only wait for your own voice. If a task is still running when you're re-invoked by another's notification, confirm collection of the finished one and return control again — the next notification re-invokes you.

## Step 3 — Synthesis

Read every voice's file. Present to the user:

```
=== <lead's name>'s position ===
<truncated to ~30 lines or first H2 sections; full text at $RUN_DIR/round-1-$LEAD_CLI.md>

=== Outside voice's position (<provider>) ===          (one per leg)
<same truncation; full text at $RUN_DIR/round-1-<leg>.md>
```

`<provider>` names the leg, as Steps 5 and 6 do: a pinned leg by its `LEG` (`agy`, `codex` or `claude`), also when it failed; the `outside` walk by the first word after `outside voice:` in the record line its collection printed (`agy`, `codex`, `claude`, or `none` when no provider answered).

Then write a **one-paragraph synthesis** identifying:

- **Convergences:** where do the voices agree — and which voices?
- **Tensions:** where do they differ, which voice holds each side, and what's the crux?
- **Recommendation:** which way does the synthesis point, given the evidence? (Don't be neutral when the evidence isn't — but flag your confidence honestly.)

Then `AskUserQuestion` — always fire when callable (an unattended run never does: see below); do NOT skip just because synthesis looks unambiguous. The user makes the call, not the synthesizer.

> **What's the call?**

Options (single-select):

- **Lock the decision** — synthesis is enough; proceed to Step 5 persistence.
- **Another round** — re-dispatch every voice with each one's "what I'd want the other voices to defend" question as adversarial prompt. (Only show if `ROUND < ROUND_LIMIT` or after a +rounds increase below.)
- **Add a round and increase limit** — bump `ROUND_LIMIT` by 2 and dispatch another round. (Show when current round limit would be hit by "Another round.")
- **Abort** — drop the whole thing, no decision. Skip Step 5.

**Unattended:** no question — the caller decides. Run another round (Step 4) while `ROUND < ROUND_LIMIT`; then skip Step 5 and go to Step 6.

## Step 4 — Round N (N > 1)

If user picked "Another round" (unattended: while `ROUND < ROUND_LIMIT`):

1. **Increment ROUND first** — `ROUND=$((ROUND + 1))` — and substitute the new value in every block of the round: the 2b blocks derive their files from it (`round-${ROUND}-<leg>.md`), and yours is `round-${ROUND}-$LEAD_CLI.md`. Without this, round-N writes would clobber round-1 artifacts and persistence/synthesis would read the wrong positions.
2. Re-dispatch every voice with the original question, every voice's previous position, its own included (`$RUN_DIR/round-$((ROUND-1))-<voice>.md`: `$LEAD_CLI`, or a leg), and each other voice's "what I'd want the other voices to defend" question as adversarial prompt. Your own voice gets them in its Agent prompt. The 2b block adds them to an outside voice's prompt itself, from the run dir: never paste a position into a bash block, where a backtick or `$` in it would run.
3. Same parallel-background pattern as Step 2: your own voice, and the 2b block once per leg.
4. Same synthesis + AskUserQuestion at end (Step 3 reads `round-${ROUND}-*.md` rather than hard-coded round-1 paths).
5. Step 5 persistence also reads the latest round's positions.

## Step 5 — Persistence (context-anchored)

An unattended run skips this step: the caller decides and saves. After the user picks "Lock the decision" in Step 3, the synthesis needs a home. There is exactly one judgment, and you answer it from your own **recent context** — not from a disk scan:

> **Is this triangulation a sub-decision of an existing doc?**

- **Yes — there is a clear anchor doc.** Signals: a review or planning pass surfaced this question *from* a specific doc; the conversation has been iterating on a specific plan/research doc; the user explicitly tied the question to a doc. → **Branch A.**
- **No, or unclear.** Signals: no doc is in play; a doc merely *exists* in `.koji/plans/` but this synthesis is not a sub-decision of it; the question is topically near a doc without being part of it; two or more docs are plausible and none clearly wins. → **Branch B.**

The bar for "anchored" is high — only a doc your recent context **clearly names**. Any doubt resolves to Branch B. This is deliberate: Branch B always prompts, so an unanchored synthesis is never silently dropped — the worst case is one prompt you did not strictly need, never a lost decision.

**Flags override the judgment** — handle these first, before either branch:

- `--no-save` → skip persistence entirely. Print `Synthesis: in-session only (--no-save).` and go to Step 6.
- `--no-anchor` → go straight to Branch B, even if context looks anchored.
- `--save-as plans/<slug>.md` | `research/<slug>.md` → skip the judgment; run the **Save-as-new write** block below directly.
- `--update <path>` → skip the judgment; run the **Update-existing write** block below directly.

### Branch A — anchored: fold into the doc

No prompt — the destination is already settled by context. Append the synthesis to the anchor doc. Set `ANCHOR` to the path you identified from recent context:

```bash
ANCHOR="<anchor doc path — from your reading of recent context>"
case "$ANCHOR" in /*) ABS="$ANCHOR" ;; *) ABS="$PROJECT_ROOT/$ANCHOR" ;; esac
TODAY=$(date +%Y-%m-%d)

# Validate the anchor before appending. It came from context-reading, which can
# MISJUDGE — an unchecked append would corrupt whatever file it named (a source
# file, CLAUDE.md, …). Same guard as the --update block: reject traversal,
# require an existing file under $PLANS_DIR or $RESEARCH_DIR. Any failure →
# fall back to Branch B; the synthesis is never appended blind.
ANCHOR_OK=1
case "$ABS" in *"/.."*|*"/./"*|*"/..") ANCHOR_OK=0 ;; esac
if [ "$ANCHOR_OK" = "1" ] && [ -f "$ABS" ]; then
  ABS_REAL="$(cd "$(dirname "$ABS")" 2>/dev/null && pwd -P)/$(basename "$ABS")"
  PLANS_REAL="$(cd "$PLANS_DIR" 2>/dev/null && pwd -P)"
  RESEARCH_REAL="$(cd "$RESEARCH_DIR" 2>/dev/null && pwd -P)"
  case "$ABS_REAL" in
    "$PLANS_REAL"/*|"$RESEARCH_REAL"/*) ABS="$ABS_REAL" ;;
    *) ANCHOR_OK=0 ;;
  esac
else
  ANCHOR_OK=0
fi

if [ "$ANCHOR_OK" != "1" ]; then
  echo "Anchor '$ANCHOR' is not an existing doc under \$PLANS_DIR/\$RESEARCH_DIR — fall back to Branch B."
else
  # Append one H2 section at end of file. Existing frontmatter, headings,
  # and prose are left untouched. Every voice's position, under a heading that
  # names its provider (the helper fails before writing when one is missing);
  # Step 6 deletes $RUN_DIR, so the doc is where they survive.
  POSITIONS=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate-persist positions "$RUN_DIR" "$ROUND" '###') || exit 1
  {
    printf '\n\n---\n\n'
    printf '## Triangulated decision: %s — %s\n\n' "$TODAY" "$QUESTION"
    printf '%s\n\n' "$SYNTHESIS_PARAGRAPH"
    printf '<details><summary>Voice positions</summary>\n\n%s\n\n</details>\n' "$POSITIONS"
  } >> "$ABS"
  echo "Folded synthesis into: ${ABS#"$PROJECT_ROOT/"}"
fi
```

The anchor is **validated, not trusted** — it came from context-reading, which can misjudge. It must be an existing file under `$PLANS_DIR` or `$RESEARCH_DIR` (where plans and research docs live); a traversal segment, a missing file, or any path outside those trees fails the check. On failure the block reports falling back — execute **Branch B** instead, so the synthesis still gets a home. On success, report the destination; do **not** ask.

### Branch B — unanchored: ask where to save

No doc clearly owns this synthesis, so where it goes is a genuinely open question — fire one `AskUserQuestion`. **This prompt is unconditional**: it always fires in Branch B. An unanchored synthesis is never disposed of without the user getting a say.

**Before the prompt fires — run the topic-overlap scan** per [`../references/research-capture-eval.md`](../references/research-capture-eval.md) (Topic-overlap check + Naming convention sections):

1. `ls -1 "$RESEARCH_DIR"/*.md 2>/dev/null` — list existing topic-files.
2. For each existing file, read the first ~10 lines to identify the topic (frontmatter + H1 + opening paragraph).
3. Compare against this triangulation's synthesis + `$QUESTION`. Judge overlap.
4. Set `OVERLAP_TARGET` to the strongest overlap candidate's slug (filename without `.md`), or empty if no strong overlap.
5. Set `CONTENT_AREA_SLUG` to the agent-derived content-area name for the new-file case (1-3 words, names the *thing being studied*, NOT the question/event — see the reference's Naming convention).

> Save this synthesis?

**When `OVERLAP_TARGET` is non-empty (four options, single-select):**

- **Append to `<OVERLAP_TARGET>`** *(Recommended when overlap is strong)* — prepend a new `### YYYY-MM-DD` subsection to the existing topic-file's `## Decisions`. If multiple candidates overlap, this goes to the strongest; mention the others in the option description.
- **Save as new research: `<CONTENT_AREA_SLUG>`** — fresh topic-file with the accumulating structure; add a cross-ref to `<OVERLAP_TARGET>`.
- **Save as new plan** — write `$PLANS_DIR/<CONTENT_AREA_SLUG>.md` with `pending` status.
- **Don't save** — synthesis lives in conversation memory only.

**When `OVERLAP_TARGET` is empty (three options):**

- **Save as new research: `<CONTENT_AREA_SLUG>`** — fresh topic-file with the accumulating structure.
- **Save as new plan** — write `$PLANS_DIR/<CONTENT_AREA_SLUG>.md`.
- **Don't save** — conversation memory only.

There is no "update an existing doc" option here for an arbitrary anchor: if the synthesis belonged to an existing doc, that doc would be the anchor and you would be in Branch A. The **Append** option above is specifically for accumulating into an existing research topic-file.

**Default highlight + body shape.** Consult the reference doc: when the triangulation's research signals fire (multi-source investigation, alternatives with tradeoffs, preserved uncertainty, a validation path), pre-select the research option (**Append** when overlap exists, otherwise **Save as new research**) and use the reference's body structure. When the synthesis is a clean decision with no remaining uncertainty, pre-select **"Don't save"**. This sets only the default highlight — the prompt still fires, and the user still chooses.

On **"Save as new plan/research"**, set `SAVE_AS` and run the **Save-as-new write** block below:

```bash
# CONTENT_AREA_SLUG is agent-derived per the reference's Naming convention:
# 1-3 word content area, kebab-case, names the thing being studied — NOT
# the question/event/session that produced the finding. Fallback to regex
# over $QUESTION only if agent extraction was skipped.
if [ -z "${CONTENT_AREA_SLUG:-}" ]; then
  # Slug derivation (kebab-case, ≤60 chars, empty → "triangulated-decision")
  # lives in bin/ — see koji-triangulate-persist.
  CONTENT_AREA_SLUG=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate-persist slug "$QUESTION")
fi
# Then set SAVE_AS for the chosen kind:
#   "Save as new plan"     → SAVE_AS="plans/$CONTENT_AREA_SLUG.md"
#   "Save as new research" → SAVE_AS="research/$CONTENT_AREA_SLUG.md"
```

On **"Append to `<OVERLAP_TARGET>`"** → set `APPEND_TARGET="$RESEARCH_DIR/$OVERLAP_TARGET.md"` and run the **Append-to-topic-file write** block below.

On **"Don't save"** → nothing to write; go to Step 6.

**Non-interactive fallback — ONLY when `AskUserQuestion` is not callable** in this runtime (the tool is absent from the available tool list, or the session is in a spawned/headless mode that lacks prompt support). Do NOT use this branch just because the save choice looks obvious — if `AskUserQuestion` is callable, fire it. When the fallback applies, print one line and go to Step 6 without saving:

> Synthesis: in-session only (non-interactive — no save prompt). Re-run with --save-as plans/<slug>.md or --update <path> to persist.

---

### Save-as-new write (`--save-as`, or Branch B "save as new")

```bash
# Resolve target directory + status from the kind prefix. ($KIND drives the
# frontmatter's target field too — koji-triangulate-persist emit-frontmatter
# maps kind → target, so no separate TARGET_FIELD is tracked here.)
case "$SAVE_AS" in
  plans/*.md)
    KIND="plan"
    REL_PATH="$SAVE_AS"
    TARGET_DIR="$PLANS_DIR"
    STATUS="pending"
    ;;
  research/*.md)
    KIND="research"
    REL_PATH="$SAVE_AS"
    TARGET_DIR="$RESEARCH_DIR"
    STATUS="unvalidated"
    ;;
  *)
    echo "ERROR: --save-as must be 'plans/<slug>.md' or 'research/<slug>.md'"
    exit 1
    ;;
esac

# Path validation: reject absolute paths, parent escapes, nested subdirs.
case "$REL_PATH" in
  /*|*/../*|*/./*) echo "ERROR: --save-as path may not escape or nest"; exit 1 ;;
esac
case "$REL_PATH" in
  */*/*) echo "ERROR: --save-as: nested subdirs not supported (use a flat <slug>.md)"; exit 1 ;;
esac

SLUG="${REL_PATH#*/}"; SLUG="${SLUG%.md}"
# Every voice's position, each under a heading that names its provider.
POSITIONS=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate-persist positions "$RUN_DIR" "$ROUND" '###') || exit 1
mkdir -p "$TARGET_DIR"

# Auto-suffix on conflict.
OUT="$TARGET_DIR/$SLUG.md"
N=2
while [ -e "$OUT" ]; do
  OUT="$TARGET_DIR/${SLUG}-${N}.md"
  N=$((N + 1))
done

{
  # Frontmatter for the new file (the only NEW-FILE frontmatter emitter in
  # /triangulate) is built by koji-triangulate-persist — the field-emitting
  # printf lives in bin/. It maps $KIND → status/target defaults and accepts
  # $STATUS as the override; the append/--update paths below never emit
  # frontmatter, they preserve a file's existing block verbatim.
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate-persist emit-frontmatter "$KIND" "$STATUS"
  printf '<!-- triangulated decision from /triangulate -->\n\n'
  printf '# %s\n\n' "$QUESTION"
  printf '## Synthesis\n\n%s\n\n' "$SYNTHESIS_PARAGRAPH"
  printf '## Voice positions\n\n%s\n' "$POSITIONS"
} > "$OUT"

echo "Saved synthesis to: $OUT"
```

### Append-to-topic-file write (Branch B "Append to <OVERLAP_TARGET>")

When the user picks **Append to `<OVERLAP_TARGET>`** in Branch B, accumulate the new finding into the existing topic-file's `## Decisions` section rather than spawning a new file.

```bash
APPEND_TARGET="$RESEARCH_DIR/$OVERLAP_TARGET.md"
if [ ! -f "$APPEND_TARGET" ]; then
  echo "WARN: append target $APPEND_TARGET vanished — falling back to new-file write"
  SAVE_AS="research/$CONTENT_AREA_SLUG.md"
  # Re-enter the Save-as-new write block above with the fallback SAVE_AS.
fi

TODAY=$(date +%Y-%m-%d)

# $ONE_LINE_SUMMARY = one-line headline of this finding (≤80 chars,
# agent-derived from $SYNTHESIS_PARAGRAPH). Falls back to $QUESTION if unset.
ONE_LINE_SUMMARY="${ONE_LINE_SUMMARY:-$QUESTION}"
# Every voice's position, each under a heading that names its provider.
POSITIONS=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate-persist positions "$RUN_DIR" "$ROUND" '####') || exit 1

# Build the new dated subsection.
NEW_SECTION=$(cat <<EOF

### $TODAY — $ONE_LINE_SUMMARY

$SYNTHESIS_PARAGRAPH

<details><summary>Voice positions</summary>

$POSITIONS

</details>
EOF
)

# Insert-or-append surgery lives in bin/ — koji-triangulate-persist decisions-merge:
#   (1) File already has "## Decisions" → NEW_SECTION inserted right after that
#       heading (newest subsection on top).
#   (2) File has no "## Decisions" → "## Decisions" + NEW_SECTION appended at EOF
#       (an older-format file gets upgraded; H1 + earlier prose stay untouched).
# The section goes through a temp file (the helper takes <new-section-file>, which
# also sidesteps BSD awk's "newline in -v" limit). `printf '%s\n'` gives the file
# the single trailing newline the helper expects.
NEW_SECTION_FILE=$(mktemp "${TMPDIR:-/tmp}/triangulate-decsec-XXXXXX")
printf '%s\n' "$NEW_SECTION" > "$NEW_SECTION_FILE"
# Capture the helper's exit BEFORE removing the temp. The helper (hardened to
# fail on a botched merge) leaves the target unchanged on error; reporting
# "Research appended" anyway would falsely claim success. Only print success
# when it succeeded; otherwise surface the failure (the helper already printed
# the specifics to stderr). Render-safe: $? / || only, no awk field refs.
if "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate-persist decisions-merge "$APPEND_TARGET" "$NEW_SECTION_FILE"; then
  rm "$NEW_SECTION_FILE" 2>/dev/null || :
  echo "Research appended: ${APPEND_TARGET#"$PROJECT_ROOT/"} (## Decisions)"
else
  rm "$NEW_SECTION_FILE" 2>/dev/null || :
  echo "ERROR: decisions-merge failed; ${APPEND_TARGET#"$PROJECT_ROOT/"} was NOT updated (see message above)." >&2
fi
```

Frontmatter is preserved unchanged on append — `origin-session` tracks file creation; the dated subsection inside `## Decisions` tracks each finding. If the new finding resolves or surfaces open questions, the agent SHOULD also edit the file's `## Open questions` section accordingly. If it surfaces a related topic, append a one-line entry to `## Cross-refs`.

### Update-existing write (`--update` flag)

```bash
# Resolve and validate. Canonicalize before the prefix check — otherwise
# `--update plans/../setup.md` would pass the literal `"$PLANS_DIR"/*` check,
# pass `[ -f ]`, and append synthesis to an arbitrary repo file.
UPDATE_PATH="<path from the --update flag>"
case "$UPDATE_PATH" in
  /*) ABS="$UPDATE_PATH" ;;
  *)  ABS="$PROJECT_ROOT/$UPDATE_PATH" ;;
esac
# Reject parent-escape segments before canonicalizing (cheap pre-check;
# also catches paths whose canonical form would happen to land back inside
# but were constructed adversarially).
case "$ABS" in
  *"/.."*|*"/./"*|*"/..") echo "ERROR: --update path may not contain '..' or '.' segments"; exit 1 ;;
esac
# Canonicalize the parent dir + basename so the prefix check is against the
# real on-disk path, not the literal user string.
if [ ! -f "$ABS" ]; then
  echo "ERROR: --update target does not exist: $ABS"
  exit 1
fi
ABS_REAL="$(cd "$(dirname "$ABS")" 2>/dev/null && pwd -P)/$(basename "$ABS")"
PLANS_REAL="$(cd "$PLANS_DIR" 2>/dev/null && pwd -P)"
RESEARCH_REAL="$(cd "$RESEARCH_DIR" 2>/dev/null && pwd -P)"
case "$ABS_REAL" in
  "$PLANS_REAL"/*|"$RESEARCH_REAL"/*) ;;
  *)
    echo "ERROR: --update target must be under \$PLANS_DIR or \$RESEARCH_DIR (resolved: $ABS_REAL)"
    exit 1
    ;;
esac
ABS="$ABS_REAL"
if [ ! -f "$ABS" ]; then
  echo "ERROR: --update target does not exist: $ABS"
  exit 1
fi

TODAY=$(date +%Y-%m-%d)
# Every voice's position, each under a heading that names its provider.
POSITIONS=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate-persist positions "$RUN_DIR" "$ROUND" '###') || exit 1

# Append a new H2 section at end of file (after a separator). Existing content
# is untouched — frontmatter, headings, prose all preserved verbatim.
{
  printf '\n\n---\n\n'
  printf '## Triangulated decision: %s — %s\n\n' "$TODAY" "$QUESTION"
  printf '%s\n\n' "$SYNTHESIS_PARAGRAPH"
  printf '<details><summary>Voice positions</summary>\n\n%s\n\n</details>\n' "$POSITIONS"
} >> "$ABS"

echo "Appended synthesis to: ${ABS#"$PROJECT_ROOT/"}"
```

### Path validation rules

- `plans/<slug>.md` / `research/<slug>.md` — the prefix is a kind marker, NOT a literal subpath. Resolved as `$PLANS_DIR/<slug>.md` / `$RESEARCH_DIR/<slug>.md`.
- Reject absolute, parent-escape, and nested subdirs (enforced in bash above).
- For `--update`, the resolved path must already exist under `$PLANS_DIR`/`$RESEARCH_DIR`.
- Slug auto-derives kebab-case, ≤60 chars, fallback `triangulated-decision`.

## Step 6 — Cleanup

```bash
# Step 7's "Voices:" line names each outside voice: read every round's records
# now, before $RUN_DIR is deleted. A failure here never skips the cleanup.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate-persist voices "$RUN_DIR" || true
# UNATTENDED from an earlier block does not reach this fresh shell: its marker is
# a file. An unattended run keeps every position for the caller.
if [ "${KEEP:-0}" = "1" ] || [ -f "$RUN_DIR/unattended" ]; then
  : > "$RUN_DIR/keep"
  echo "Process artifacts kept at: $RUN_DIR"
fi
: > "$RUN_DIR/koji-done"
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scratch finish "$RUN_DIR" || true   # prints one line: show it to the lead
```

## Step 7 — Report

```
triangulate: <locked | aborted | unattended: the caller decides and saves>
Question: <question>
Voices:   <lead's name> + <provider(s) from Step 6's "outside voice" lines, e.g. agy, or agy + codex; none in lead-only mode> (effort: <the records' effort, e.g. xhigh>)
Rounds:   <N>
Saved to: <folded into <anchor> | <new plan/research file> | in-session only | not saved — run dir kept: <path>>
```

**Unattended:** after the report, the synthesis for the caller: each agreement and each difference, with the voices that hold it (`$LEAD_CLI` and each outside CLI by name), and the recommendation.

## Failure modes

| Symptom | Cause | Mitigation |
|---|---|---|
| Outside voice hangs past its deadline | The dispatch no longer goes through `koji-outside-exec` (a hand-rolled CLI call), or stdin not redirected from the prompt file | The wrapper's adapters enforce the deadline (`koji-timeout`) and read the prompt from `$PROMPT_TXT`; each provider researches through its own agent loop. Restore the dispatch block. Kill PID; treat as empty position. |
| Outside voice exits 124 (timeout) | Web research took too long, or xhigh ran past 30 min (each provider in the order gets the full deadline) | Re-run with `--rounds 1` only, or invoke with a "use high effort" / "lighter pass" phrase to opt down from the xhigh default. Round prompts are kept small (single question, no cumulative round context). |
| The agy voice "failed to respond" with both outside voices | A pinned leg has no fallback: agy has no web tools without `agy_bypass` (its record says so), or the named model is not a plain `gemini-…` id | You and the other outside voice still answer. `koji-config set agy_bypass yes`, or name a `gemini-…` model. |
| The voices produce nearly-identical positions | Question framing didn't differentiate them, despite the default "pick an angle and commit" nudge | Re-run with `--stances=convention,principled` (or other opposing pair) — the harder forcing function when the soft nudge isn't enough. |
| Voices each ran heavy web research, total wallclock too slow | Every voice researched the web independently | Acceptable for foundational decisions (the whole point is depth). For faster runs, invoke with a "use high effort" / "lighter pass" phrase to opt down, and set `--rounds 1`. |
| `--save-as plans/foo/bar.md` rejected | Nested subdirs not supported in v1 | Use a flat slug: `--save-as plans/foo-bar.md`. |

## Related

- `/duet-plan` — multi-round agent consensus (closer to "let the agents figure it out and lock a plan")
- `/duet-review` — two-AI code review (closer to "vet a diff with cross-model perspectives")
- `/plan-triangulate-review` — autonomous per-finding hardening of a locked plan; reuses this debate *method* + `bin/koji-triangulate-persist` (it does not invoke `/triangulate`)
- `.koji/plans/` and `.koji/research/` — destination directories for `--save-as`
- Plans/research status workflow: `bin/koji-plans-research`
- Persistence primitives (slug, decisions-merge, every voice's position): `bin/koji-triangulate-persist`
