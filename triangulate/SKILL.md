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

## Arguments / question extraction

The question is whatever the user provided after the skill name:

| User said | Question |
|---|---|
| "triangulate how to shape the SimError struct" | "how to shape the SimError struct" |
| "let's triangulate the click-nav hook design" | "the click-nav hook design" |
| "/triangulate should we use enum or hybrid" | "should we use enum or hybrid" |
| "/triangulate" (no question) | ask user once via AskUserQuestion — unattended: ask nothing; stop and return `triangulate: no question given` to the caller |

Flags (all optional — most users never need any):
- `--stances=<a>,<b>` → `STANCES=<a>,<b>` — assign opposing stances: `<a>` to your own voice, `<b>` to every outside voice (e.g., `convention,principled`). Default: every voice gets the same prompt and forms its own take from its own priors.
- `--rounds N` — max rounds (default 1) → `ROUNDS=N`. The user opts into additional rounds via prompt after each synthesis.
- `--no-codex` → `NO_CODEX=1` — your own voice only, no outside voice at all (degraded — not really triangulation, but useful when no outside voice is available). The name predates agy; it turns off agy too.
- `--keep` → `KEEP=1` — keep the run folder for debugging (default: cleaned at the end of the run).
- **Both outside voices** ("with agy and codex", "three voices", "both outside voices") → `VOICES=both`, this run only (there is no saved setup here): you + your two outside CLIs, each pinned. With one CLI installed, one outside voice, and a line says why.
- **One provider** ("codex only", "use agy") → `VOICES=codex` (or `agy`, `claude`), this run only: that CLI, pinned, never another.
- **agy model** ("agy on gemini-4-carbon") → `AGY_MODEL`: every agy call of the run uses that Gemini model.
- **Unattended** (the phrase "unattended", or a call from an unattended run) → set `UNATTENDED=1` in the Preamble block and in front of Step 1's command. The run asks nothing: a missing question is an error to the caller, Step 3 asks no question (the rounds run to the limit), Step 5 saves nothing, Step 6 keeps the run folder, and the report says `unattended: the caller decides and saves`.

**Outside-voice effort: default xhigh, opt down by saying so.** The outside voice runs at `xhigh` (~30-min timeout per provider, ~2.5× tokens; agy clamps to the highest level its model offers). Drop to `high` (`EFFORT=high TIMEOUT=900`) ONLY when the user's invocation phrase signals lighter effort — e.g., "quick triangulate", "lighter pass", "use high effort", "save tokens", "fast pass". Don't downgrade for "the question seems simple" or similar heuristics; only on explicit user signal. Your own voice inherits the session's effort level — set it (for Claude Code, `/effort max`) before running if you want a max-effort voice.
- `--no-save` — in-session only; skip persistence entirely (no fold-in, no prompt, no file write).
- `--save-as plans/<slug>.md` or `--save-as research/<slug>.md` — explicit override; skip the judgment and write a new file directly.
- `--update <path>` — explicit override; skip the judgment and append a synthesis section to an existing plan/research file.
- `--no-anchor` — force the save prompt even when recent context shows a clear anchor doc (use when the synthesis should be saved separately from the doc it looks like it belongs to).

**Persistence is context-driven by default** — Step 5 folds the synthesis into the doc it is clearly a sub-decision of (its *anchor*), or prompts where to save when there is no such doc. The flags above are escape hatches when you already know.

## Step 1 — Setup

The question goes in as it is, between the two `KOJI_QUESTION` lines (a backtick or `$` in it stays text). Put the variables of the request in front of the command, on the same line: `VOICES`, `AGY_MODEL`, `EFFORT`, `TIMEOUT`, `ROUNDS`, `STANCES`, `NO_CODEX`, `KEEP`, `UNATTENDED`.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate start <<'KOJI_QUESTION'
<question from the invocation>
KOJI_QUESTION
```

It prints `RUN_DIR=<folder>`, the voices, and one line for each call of round 1. Every later step takes that folder (write it in for `$RUN_DIR`) and does the same: **show its lines to the user, then do what it prints.** Exit 78 or 79 of any step stops the run: no debate happened, so do not synthesize, and never put a reviewer of your own family in the place of an outside voice.

With no outside voice installed the run goes on in lead-only mode, and `start` says so: that is no triangulation.

## Step 2 — A round (every voice in parallel, background)

Start **every** call that the step printed, each as a background task, before you return control:

- **`claude: agent …`** (your own voice, under Claude Code) → call the `Agent` tool with `run_in_background: true`, `subagent_type: general-purpose`, `description: Triangulate round <N>: lead voice`, `prompt`: `Read <the printed prompt file>: it is your whole task.` When its notification arrives, write its reply to the printed file with the Write tool. If it failed, start it once more; if it fails again, write `## Position` and `(the lead's own voice failed to respond)` there.
- **every other line** (an outside voice; under a Codex or agy lead also your own) → the printed command, with `run_in_background: true`:

  ```bash
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate call "$RUN_DIR" <voice>
  ```

  Under a Codex or agy lead, start all of them in one shell call, `wait` for them there, and go on with `check` at once: no notification comes ([agent-leads.md](../references/agent-leads.md)).

Then tell the user: *"Round <N>: <the voices> are researching in parallel. I'll come back with the synthesis when all have finished."* Return control. After each notification:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate check "$RUN_DIR"
```

It says which voice is still out, or that every position is there: then go to Step 3. A voice that failed has a position that says so.

## Step 3 — Synthesis

Read every position file that `check` listed. Present to the user:

```
=== <lead's name>'s position ===
<truncated to ~30 lines or first H2 sections; full text at <its file>>

=== Outside voice's position (<provider>) ===          (one per outside voice)
<same truncation; full text at <its file>>
```

`<provider>` is the name in the `outside voice:` line that `check` printed (`agy`, `codex`, `claude`, or `none` when nobody answered).

Then write a **one-paragraph synthesis** identifying:

- **Convergences:** where do the voices agree — and which voices?
- **Tensions:** where do they differ, which voice holds each side, and what's the crux?
- **Recommendation:** which way does the synthesis point, given the evidence? (Don't be neutral when the evidence isn't — but flag your confidence honestly.)

Then `AskUserQuestion` — always fire when callable (an unattended run never does: see below); do NOT skip just because synthesis looks unambiguous. The user makes the call, not the synthesizer.

> **What's the call?**

Options (single-select):

- **Lock the decision** — synthesis is enough; proceed to Step 5 persistence.
- **Another round** — every voice answers again, with every position and each one's "what I would want the other voices to defend" question in its prompt. (Show it below the round limit that `check` printed.)
- **Add a round and increase limit** — the same, and the limit goes up by 2. (Show it at the limit.)
- **Abort** — drop the whole thing, no decision. Skip Step 5.

**Unattended:** no question — the caller decides. Run another round (Step 4) until the limit is reached; then skip Step 5 and go to Step 6.

## Step 4 — Another round

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate round "$RUN_DIR"
```

(`round "$RUN_DIR" --more` for "Add a round and increase limit".) It puts every position of the last round into the new prompts itself: never paste a position into a shell command. Then go on as in Steps 2 and 3, with the calls that it prints.

## Step 5 — Persistence (context-anchored)

An unattended run skips this step: the caller decides and saves. After the user picks "Lock the decision" in Step 3, the synthesis (that paragraph, with what the user changed) needs a home. There is exactly one judgment, and you answer it from your own **recent context** — not from a disk scan:

> **Is this triangulation a sub-decision of an existing doc?**

- **Yes — there is a clear anchor doc.** Signals: a review or planning pass surfaced this question *from* a specific doc; the conversation has been iterating on a specific plan/research doc; the user explicitly tied the question to a doc. → **Branch A.**
- **No, or unclear.** Signals: no doc is in play; a doc merely *exists* in `.koji/plans/` but this synthesis is not a sub-decision of it; the question is topically near a doc without being part of it; two or more docs are plausible and none clearly wins. → **Branch B.**

The bar for "anchored" is high — only a doc your recent context **clearly names**. Any doubt resolves to Branch B. This is deliberate: Branch B always prompts, so an unanchored synthesis is never silently dropped — the worst case is one prompt you did not strictly need, never a lost decision.

**Flags override the judgment** — handle these first, before either branch:

- `--no-save` → skip persistence entirely. Print `Synthesis: in-session only (--no-save).` and go to Step 6.
- `--no-anchor` → go straight to Branch B, even if context looks anchored.
- `--save-as plans/<slug>.md` | `research/<slug>.md` → skip the judgment; save as `new`, with that path.
- `--update <path>` → skip the judgment; save `into` that path.

Every save goes through one command. First write the synthesis to `$RUN_DIR/synthesis.md` with the Write tool: only now, when it is clear that it is saved. The command adds every voice's position of the last round, since Step 6 deletes the run folder, and it writes nothing when something is missing:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate-persist save "$RUN_DIR" <new|topic|into> <target>
```

- `into <doc>` — a new section at the end of an existing plan or research doc; the rest of the doc stays as it is.
- `new plans/<slug>.md` or `new research/<slug>.md` — a new file. The prefix names the kind (your plans or research folder), not a subfolder; a taken name gets `-2`.
- `topic <slug> "<headline>"` — a dated section on top of `## Decisions` in the research topic-file `<slug>.md`. The headline is one plain line, 80 characters or less, with no backtick or `$`.

### Branch A — anchored: fold into the doc

No prompt — the destination is already settled by context: save `into` the anchor doc, and report it. The path is **validated, not trusted**: your reading of the context can be wrong. On exit 1 (no existing doc under your plans or research folder) go to **Branch B** instead, so the synthesis still gets a home.

### Branch B — unanchored: ask where to save

No doc clearly owns this synthesis, so where it goes is a genuinely open question — fire one `AskUserQuestion`. **This prompt is unconditional**: it always fires in Branch B. An unanchored synthesis is never disposed of without the user getting a say.

**Before the prompt fires — run the topic-overlap scan** per [`../references/research-capture-eval.md`](../references/research-capture-eval.md) (Topic-overlap check + Naming convention sections):

1. List the existing topic-files (`$DOCS_PATH/research/*.md`).
2. For each existing file, read the first ~10 lines to identify the topic (frontmatter + H1 + opening paragraph).
3. Compare against this triangulation's synthesis and question. Judge overlap.
4. Set `OVERLAP_TARGET` to the strongest overlap candidate's slug (filename without `.md`), or empty if no strong overlap.
5. Set `CONTENT_AREA_SLUG` to the agent-derived content-area name for the new-file case (1-3 words, names the *thing being studied*, NOT the question/event — see the reference's Naming convention).

> Save this synthesis?

**When `OVERLAP_TARGET` is non-empty (four options, single-select):**

- **Append to `<OVERLAP_TARGET>`** *(Recommended when overlap is strong)* — prepend a new `### YYYY-MM-DD` subsection to the existing topic-file's `## Decisions`. If multiple candidates overlap, this goes to the strongest; mention the others in the option description.
- **Save as new research: `<CONTENT_AREA_SLUG>`** — fresh topic-file with the accumulating structure; add a cross-ref to `<OVERLAP_TARGET>`.
- **Save as new plan** — write `plans/<CONTENT_AREA_SLUG>.md` with `pending` status.
- **Don't save** — synthesis lives in conversation memory only.

**When `OVERLAP_TARGET` is empty (three options):**

- **Save as new research: `<CONTENT_AREA_SLUG>`** — fresh topic-file with the accumulating structure.
- **Save as new plan** — write `plans/<CONTENT_AREA_SLUG>.md`.
- **Don't save** — conversation memory only.

There is no "update an existing doc" option here for an arbitrary anchor: if the synthesis belonged to an existing doc, that doc would be the anchor and you would be in Branch A. The **Append** option above is specifically for accumulating into an existing research topic-file.

**Default highlight + body shape.** Consult the reference doc: when the triangulation's research signals fire (multi-source investigation, alternatives with tradeoffs, preserved uncertainty, a validation path), pre-select the research option (**Append** when overlap exists, otherwise **Save as new research**) and use the reference's body structure. When the synthesis is a clean decision with no remaining uncertainty, pre-select **"Don't save"**. This sets only the default highlight — the prompt still fires, and the user still chooses.

On **"Save as new plan"** → `new plans/<CONTENT_AREA_SLUG>.md`; on **"Save as new research"** → `new research/<CONTENT_AREA_SLUG>.md`. On **"Append to `<OVERLAP_TARGET>`"** → `topic <OVERLAP_TARGET> "<headline>"`; if the new finding resolves or surfaces open questions, also edit the file's `## Open questions`, and add a related topic to its `## Cross-refs`.

On **"Don't save"** → nothing to write; go to Step 6. After a save that failed, delete `$RUN_DIR/synthesis.md` first: `finish` keeps the run folder for it.

**Non-interactive fallback — ONLY when `AskUserQuestion` is not callable** in this runtime (the tool is absent from the available tool list, or the session is in a spawned/headless mode that lacks prompt support). Do NOT use this branch just because the save choice looks obvious — if `AskUserQuestion` is callable, fire it. When the fallback applies, print one line and go to Step 6 without saving:

> Synthesis: in-session only (non-interactive — no save prompt). Re-run with --save-as plans/<slug>.md or --update <path> to persist.

## Step 6 — Cleanup

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate finish "$RUN_DIR"
```

It prints who answered in each round, for the report, and removes the run folder. An unattended run keeps it, with every position, for the caller.

## Step 7 — Report

```
triangulate: <locked | aborted | unattended: the caller decides and saves>
Question: <question>
Voices:   <lead's name> + <provider(s) from Step 6's "outside voice" lines, e.g. agy, or agy + codex; none in lead-only mode> (effort: <the records' effort, e.g. xhigh>)
Rounds:   <N>
Saved to: <folded into <anchor> | <new plan/research file> | in-session only | not saved — run folder kept: <path>>
```

**Unattended:** after the report, the synthesis for the caller: each agreement and each difference, with the voices that hold it (your own and each outside CLI by name), and the recommendation.

## Failure modes

| Symptom | Cause | Mitigation |
|---|---|---|
| `<voice> = TIMEOUT` | Web research took too long, or xhigh ran past 30 min (each provider in the order gets the full deadline) | Re-run with `--rounds 1` only, or invoke with a "use high effort" / "lighter pass" phrase to opt down from the xhigh default. Round prompts are kept small (single question, no cumulative round context). |
| The agy voice "failed to respond" with both outside voices | A pinned leg has no fallback: agy has no web tools without `agy_bypass` (its record says so), or the named model is not a plain `gemini-…` id | You and the other outside voice still answer. `koji-config set agy_bypass yes`, or name a `gemini-…` model. |
| The voices produce nearly-identical positions | Question framing didn't differentiate them, despite the default "pick an angle and commit" nudge | Re-run with `--stances=convention,principled` (or other opposing pair) — the harder forcing function when the soft nudge isn't enough. |
| Voices each ran heavy web research, total wallclock too slow | Every voice researched the web independently | Acceptable for foundational decisions (the whole point is depth). For faster runs, invoke with a "use high effort" / "lighter pass" phrase to opt down, and set `--rounds 1`. |

## Related

- `/duet-plan` — multi-round agent consensus (closer to "let the agents figure it out and lock a plan")
- `/duet-review` — two-AI code review (closer to "vet a diff with cross-model perspectives")
- `/plan-triangulate-review` — autonomous per-finding hardening of a locked plan; reuses this debate *method* + `bin/koji-triangulate-persist` (it does not invoke `/triangulate`)
- `.koji/plans/` and `.koji/research/` — destination directories for `--save-as`
- Plans/research status workflow: `bin/koji-plans-research`
- The round steps: `bin/koji-triangulate`; saving: `bin/koji-triangulate-persist`
