---
name: duet-impl
description: "Walks a saved plan: 1 foundation gate + N post-foundation gate reviews where the Nth IS the final /duet-review; who reviews (an outside voice (agy, codex or claude, never your own family), you, both, or you-then-outside-voice) is asked at run start. Invocation requires the 'duet' keyword."
user-invocable: true
disable-model-invocation: false
allowed-tools:
  - Bash
  - Read
  - Write
  - Edit
  - Agent
  - AskUserQuestion
  - TaskCreate
  - TaskUpdate
  - Skill(duet-review)
---

# /duet-impl

> Follows the [agent-autonomy principle](../references/agent-autonomy.md): agents resolve technical questions together; users see prompts only for policy choices and unresolved deadlocks.

## When to invoke

Use ONLY when the user explicitly types `/duet-impl`, says "duet impl", "duet-impl", "let's duet implement", or similar — the `duet` keyword is required. Do NOT invoke on casual "let's implement" phrases. On review fail: fix once and review the fix (RETRIES, default 1), then consult the gate reviewer(s) once, then record a deferral and proceed — the loop never blocks on a modal prompt.

Walks a saved plan from `/duet-plan` (or any structured plan). **Total reviewer passes = 1 foundation gate + N post-foundation reviews, where the Nth IS the final `/duet-review`** — never schedule a gate review immediately before the duet-review (it already runs both families + cross-review; a back-to-back gate review is duplicate work). Who reviews each gate — the outside voice (agy, codex or claude, never your own family), your own fresh-context reviewer, both, or you with an outside-voice confirmation — is the **duet setup** asked at run start. N follows one rule: one review every two to five steps, closer for bigger steps. See **Review checkpoint strategy** below for placement.

## Preamble

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-update-check $([ "${UNATTENDED:-}" = 1 ] && echo --notice)   # unattended: a notice, never the update question
# Outside-voice preflight, for EVERY strategy: refuses to run when THIS session
# itself runs inside another agent's harness (codex or agy — an outside voice
# cannot be the same model), prints the provider order, and warns on a
# known-bad codex CLI.
# Exit 78 = dispatch refused. It must STOP THE RUN, not just this block.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-preflight || exit $?
echo "=== koji duet-impl ==="
echo "Project: $PROJECT_NAME"
```

**If the preamble exits 78 — dispatch refused.** Its message says why. If it asks for the lead's family (an agy lead), run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead set <your model id>` once, then run the preamble again. Otherwise this shell belongs to a review koji started: stop the run and report *"outside review unavailable: <the message>; no outside process started. Missing coverage."* **Never substitute a fresh-context reviewer of the lead's own family** — the quota-substitution rule does not apply here. A failed Bash block does not halt the agent; stopping is your job.

## Arguments / plan-path resolution

The plan file path comes from the user's invocation. Examples:

| User said | How to resolve |
|---|---|
| `duet-impl plans/oauth.md` | Treat as direct path |
| `duet-impl the oauth plan` | Glob `$DOCS_PATH/plans/*oauth*.md`; if 1 match, use it; if multiple, AskUserQuestion to pick |
| `let's duet impl what we just planned` | Find most recently modified file in `$DOCS_PATH/plans/` |
| `duet-impl` (no plan) | AskUserQuestion to pick from `$DOCS_PATH/plans/*.md` |

**Intent, not flags** — koji skills read natural-language intent; there is no argv to parse. When the user's phrasing signals one of these, set the matching internal variable before Step 1; otherwise the default holds:

- **Resume from a gate** → `FROM_GATE`. By default the walk starts at the first segment. If the user wants to skip earlier work on a re-run ("resume from the handlers gate", "start at gate X", "skip the foundation, pick up at Y"), set `FROM_GATE` to that gate's name. Also set `PREVIOUS_RUN` to the original run directory for this checkout, plan, walk and base. Use `--prior-run-git-only` only after verifying the entire earlier run touched no external files. Include work already done in the gate being resumed. If you cannot verify this, stop. If earlier external records are lost, stop and report the missing coverage.
- **Skip the final review** → `NO_FINAL_REVIEW`. The run ends with a `/duet-review` by default. If the user only wants a partial implementation with no end-of-run review ("don't run the final review", "skip duet-review", "partial impl only"), set `NO_FINAL_REVIEW=1`. Note: the last intermediate gate then becomes the run's de-facto final review, yet it still follows the gate rule (an outside-voice quota substitutes a fresh-context reviewer of your own family). If you skip the duet-review, the run's last verdict may carry no outside-voice signal — the Step 6 report says which backend reviewed each gate.
- **Skip the promise audit** → `NO_PROMISE_AUDIT`. The cumulative promise audit (Step 3a) runs by default. If the user opts out ("skip the promise audit", "no promise check"), set `NO_PROMISE_AUDIT=1`. It is also implied whenever `NO_FINAL_REVIEW=1`.
- **Retry budget per gate** → `RETRIES`. Each gate gets 1 fix-and-retry attempt by default, and that re-review reads only the fix (2c). If the user wants a different budget ("no retries", "fail fast", "2 retries"), set `RETRIES` to that number.
- **Outside-voice quota back-off** → `QUOTA_BACKOFF` (interval seconds, default 900) / `QUOTA_MAX_WAITS` (cap, default 20 ≈ 5h). These govern **only the final gate** — the embedded `/duet-review` — which backs off and auto-resumes when the 5-hour window restores. At gates 1..N-1 an outside-voice quota reply (or a start failure) — after every provider in the order failed — does **not** wait: the families that answered decide; with none, a fresh-context reviewer of your own family substitutes when your leg did not review, and a `claude-then-codex` confirm passes on Claude's verdict — and the next gate tries the outside voice again (Step 2c). Tune via intent ("retry every 10 minutes", "give up after an hour", "wait all night") — carry the phrase into the final `/duet-review` invocation.
- **Duet setup from the phrase** → an overlay for the setup tuple. Fields the phrase states ("with both reviewers", "outside voice only", "at max", "quick gates" → high, "claude reviewer on sonnet", "agy and codex" → `VOICES=both`) are set (a phrase that names one provider — "use codex", "agy only" — sets `VOICES` to it: no other outside provider is called); when the phrase fixes the strategy there is no setup question at all. See "Duet setup" below.
- **Walk** → `WALK`, `WALK_SCOPE`. A plan whose front matter has `walks:` is walked in parts, one walk per run ("walk A", "do part B"): set `WALK` to the id and, when the phrase gives it, `WALK_SCOPE` (Step 1 uses the plan's `walks:` scope when the map has one, else the phrase's). Step 1 stops when the plan has `walks:` and the phrase names none, or one that is not listed.
- **Unattended** → `UNATTENDED`. If the user will be away and wants no question ("unattended", "no prompts"), set `UNATTENDED=1` in the Preamble block and in Step 1's block: the run then asks nothing — no update or setup question, Step 3c runs one more fix round for the arbiter's `fix` rulings and Step 5 only lists its proposals — and the result says so.

**Stuck gates never block by default.** When a gate can't clear after `RETRIES` + the consult round, the unresolved HIGH is recorded as a **deferral** — appended to `$RUN_DIR/deferred-findings.md` and the Step 6 report — and the walk proceeds. The deferred code stays in the cumulative diff, so the end-of-run `/duet-review` re-examines it. Only a gate explicitly marked `<!-- gate: NAME blocking -->` stops on unresolved HIGHs (attended: 1 question — grant an extra retry via `koji-loop grant`, override & defer, or stop `BLOCKED`; unattended: records `BLOCKED`, skips Step 3, and exits cleanly through Steps 4 & 6). (Only Step 3c, an explicit blocking gate, and Step 5's conventions capture may ask — and none when `UNATTENDED`.) Nothing is silently dropped — every deferral is a documented decision surfaced at end-of-run.

## Duet setup

Choose providers, models, effort, final fan-out and arbiter **at run start**. Use the gate tuple for the arbiter. A distinct final tuple applies only in Step 3b. To change one during the run: `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record gate-setup|final-setup "$RUN_DIR" "<tuple>" --reason "<the owner's words>"` (`gate-setup` between attempts only); never edit `duet-setup` or `duet-setup.final` by hand. Full contract (the tuple, the resolution order, the dialog, agent definitions, mapping table, read-only clause, slot rule, quota rule): [`../references/reviewer-backend.md`](../references/reviewer-backend.md). Resolve it **before Step 1's block**: baseline (last pick, else defaults) → phrase overlay → if the strategy is still open and the run is not unattended, ask (*reuse* the last setup, or the dialog) → `EFFECTIVE`. The **outside legs** are one voice (agy, then codex: `outside_order`), agy and codex in parallel under `VOICES=both`, or the one provider the owner named ("codex only"), never another. The four strategies at gates 1..N-1 (gate N is the embedded `/duet-review`, which receives the final tuple):

- **`codex`** (default) — the outside legs review the gate; when none answers, a fresh-context reviewer of your own family substitutes for that gate.
- **`claude`** — a **fresh-context reviewer of your own family** (never a fork) reviews the gate. No outside voice until the final review, which is `$LEAD_CLI-b` too — same-model caveat in the report.
- **`claude-then-codex`** — you review the gate (your own fresh-context reviewer); when it finds no HIGH, **the outside legs confirm the pass on the same snapshot** before the gate passes. Their HIGHs go into the fix loop like any others; the next attempt starts with your leg again. Cheap iteration, one expensive call per pass.
- **`both`** — your leg and the outside legs review the gate in parallel on the same prompt; findings merge through `koji-duet-synthesize`, and each solo finding is cross-reviewed by the next family in the ring before the HIGH count is taken. Most calls, strongest signal.

`koji-outside-exec --setup` resolves each provider's model, effort and deadline, including on fallback. Each lead leg uses `koji-reviewer-<effort>` under Claude Code or `koji-lead-exec` under another lead.

## Review checkpoint strategy

Two kinds of review checkpoint, separately budgeted:

1. **Foundation gate** — one gate review after foundation steps land (scaffolding with no standalone behavior: new types, trait-shape changes, mechanical stubs that just make the workspace compile). Validates the base before downstream depends on it. Skip only when the plan has no distinct foundation phase.
2. **Post-foundation reviews** — `N` reviews across the remaining work, **one every two to five steps, closer for bigger steps** (a step's size is its product files and lines; a `/duet-plan` plan states it). **The last one IS the final `/duet-review`** (two reviewers + cross-review); the ones before it are gate reviews. So `N` includes the duet-review in its count, NOT in addition to it. A plan under five steps has the final review only.

**Total reviewer passes = 1 (foundation gate) + N (post-foundation reviews, the last of which is the duet-review).**

**Land each gate on a seam** within that spacing: right after a pattern is established, right before a cross-layer transition, right before a risk inflection. For a 12-step plan with `s1+s2` foundation and 10 small steps left: a gate review after `s7`, the final `/duet-review` after `s12` (`N=2`); with bigger steps, gate reviews after `s5` and `s9` (`N=3`).

**Anti-patterns:**

1. **One gate per step.** An outside-voice review at every step is expensive, fatigues the reviewer, and produces noise that obscures high-signal findings. Reserve exhaustive coverage for the final `/duet-review`.
2. **A gate review immediately before the final `/duet-review`.** The duet-review already runs both reviewers + cross-review; a back-to-back single-review is duplicate work. The final reviewer pass IS the duet-review — there is no separate "Gate N gate review + then duet-review" pattern. Schedule `N` total post-foundation reviews, not `N+1`.
3. **Treating "gate count" as a flat number.** Don't think "3 gates means 3 gate reviews plus a duet-review at the end." Think "1 foundation gate + N post-foundation reviews, the last of which is the duet-review." Total reviewer passes is the explicit sum.

A `<!-- gate: NAME -->` marker is a place where a gate may land, not a gate that must run: space the gates by the rule above and put them on markers where they fit. An explicit `<!-- gate: NAME blocking -->` marker **always** runs as a gate (never skipped by gate-spacing) and touches `$RUN_DIR/gate-<gate_id>.blocking`. When the plan marks more gates than the rule places, say both counts in the Step 1 announcement. When `FROM_GATE` names a marker the rule did not pick, set it to the next picked gate. For plans without markers (the common case), derive boundaries from structure: numbered `### Step N` headings, sectional H2/H3 breaks, or the agent's reading of natural cohesion.

**Interrupted run or status request.** Use the saved `RUN_DIR` in its original worktree. Run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record progress "$RUN_DIR"`. Report recorded checks and outcomes, next check, observed process, scheduled wake, elapsed time and recent activity separately. File activity alone cannot prove a job is active.

To continue the same attempt, run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record resume "$RUN_DIR"` **before Step 1**. Restore the reported gate name, id, attempt and segment base as data. For a verified merge, run the full 2d decision block, including receipts and tree checks. At the retry cap, prepare the consult asks. When the asks exist, keep validated replies. Check pending jobs with the harness. Collect finished calls using the original prompts and replay journal. Launch only missing calls once the original job is known to have stopped. Run “After the consult” only when all named families have replied or failed. Missing files alone do not indicate failure.

A blocked resume never clears a gate. Preserve the run. Resolve live jobs first, then use 2c's ordinary review and replay path for a known unfinished attempt. For a changed lead, use the separate cross-lead resume path. For an interrupted embedded review, use that review's own run directory and recovery steps.

## Step 1 — Identify checkpoints from the plan

The agent reads the plan and decides checkpoint placement per the **Review checkpoint strategy** above. This is a judgment call from plan structure — no parser tool.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate start "<plan file>" "<EFFECTIVE tuple>"
```

**Known issues.** If the plan or the user names issues as already known and accepted, write them now to `$RUN_DIR/known-issues.md` with the Write tool, in the format and under the rules of "Known issues" in [`../references/reviewer-backend.md`](../references/reviewer-backend.md). Every gate prompt, the consult and the final review read that one file; deferred gate findings never go in it.

Then **read the plan** (via the `Read` tool), identify the natural checkpoint boundaries per the strategy above, and announce the proposed plan in one sentence before Step 2 begins. State explicitly: foundation gate (yes/no), `N`, the positions, and the total reviewer-pass count. Example:

> "Plan has 2 foundation steps + 9 post-foundation steps. Proposing **foundation gate (gate review after Step 2)** + **`N=2` post-foundation reviews**: a gate review after Step 6 (the plan's `handlers` marker), final `/duet-review` after Step 11. **Total: 3 reviewer passes** (1 foundation + 2 post-foundation, the second of which IS the duet-review). The plan marks 6 gates; the rule places 2 before the final review."

The user can redirect before any work starts. Each checkpoint becomes a "segment" used by Step 2 — checkpoint name + the plan text governing that segment's scope. Note that the FINAL segment's review is the `/duet-review` itself (Step 3 below), so Step 2 walks only the foundation gate + the `1/N … (N-1)/N` gate reviews — Step 2 does NOT execute a gate review at position `N/N`.

**Create the progress task list** (when `TaskCreate` is available; without it, skip the list: the gate records stand in). With the checkpoints fixed, call `TaskCreate` to lay out the walk as a task list — one task per segment in plan order, named for its checkpoint (e.g. `Foundation: types + scaffolding`, `Segment 2: handlers`), plus a final task for the `/duet-review` pass. Step 2 keeps it current.

## Step 2 — Walk gate-reviewed checkpoints

**A temp folder you make for a build, a signing step or a test fixture outside the repo:** mark it once with `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scratch mark "$RUN_DIR" <dir>`; Step 6 removes it with the run.

**Keep the machine awake for the walk** (once, before the per-checkpoint loop): the gate reviews dispatch as background tasks across many turns, so the user can step away. Each run holds its own; never touches a caffeinate the user started. Torn down in Step 6. No `/wrap` dependency.

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-keepawake start "$RUN_DIR/keepawake" || true
```

For each checkpoint that has a gate review attached (foundation gate + the `1/N … (N-1)/N` post-foundation positions), in order:

> NOTE: the `N/N` position is the final `/duet-review`, handled by Step 3 — **do not** schedule a gate review at end-of-plan. Step 2 stops one position short of the end: after the last gate (at once, when the plan has none), implement the final segment (2b), then go to Step 3.

**Keep the task list current** (when Step 1 made one). As you walk each checkpoint: `TaskUpdate` its task to `in_progress` when its segment work begins (2b), and to `completed` when its gate review passes (2d PASS). Mark the final `/duet-review` task `completed` once Step 3's verdict is in. The user is watching this checklist — it must track the real state of the walk.

### 2a. Skip earlier gates when resuming (`FROM_GATE`)

```bash
if [ -n "$FROM_GATE" ] && [ "$gate_name" != "$FROM_GATE" ] && [ "$FROM_GATE_REACHED" != "1" ]; then
  echo "Skipping $gate_name (resuming from gate: $FROM_GATE)"
  exit 0
fi
FROM_GATE_REACHED=1
```

### 2b. Implement the segment

The agent reads the gate's governing plan text and executes the described work using Edit/Write/Bash tools. This is the part where /duet-impl effectively does the coding — the plan tells *what*, the agent figures out *how* (file paths, edits, test runs).

Concretely the agent should:
1. Re-read the plan section(s) for this gate. Identify concrete file edits, new files, dependency changes, test additions.
2. **Before making the first edit**, fix the segment's diff base, record the authoring family in the plan, and check for an explicit blocking marker:
   ```bash
   "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate segment "$RUN_DIR" "<gate name>"
   ```
   With the Write tool, put the gate's plan text in `$RUN_DIR/gate-<gate_id>-phase.md`; every review of this gate reads it. When the diff alone does not show the work (files never run yet, review material outside git, a MEDIUM or LOW fixed by choice), say so in `$RUN_DIR/gate-<gate_id>-note.md`.
   Cite relevant owner decisions with dates and sources in `$RUN_DIR/gate-<gate_id>-decisions.md`. Check for later decisions and release tags.

   For text files outside the checkout that the owner selected for review, write their absolute physical paths, one per line, to `$RUN_DIR/gate-<gate_id>-extra-paths`. Exclude private notes and secrets. Before any edits, run the following from the checkout. Stop if capture fails.

   ```bash
   "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate extra "$RUN_DIR"
   ```
3. Make the changes via Edit/Write tools in the lead checkout by default. If the user or plan requests parallel implementation of independent slices, follow [Parallel slices](references/parallel-slices.md) to give each worker a separate worktree. Collect all changes in the lead checkout before Step 4.
4. List the checks required by the plan. Run the checks for this attempt in 2c after freezing the Git tree and external files. For the last segment without a gate, run them before the final review; Step 3b itself runs those that `gate_checks` lists.
5. **Docstrings and comments describe the code, not its history.** Write them to open-source product standard: what the function, class, or module does, what it needs, what it returns, and any constraint a caller must know. Usage examples are welcome where the language's docstring convention supports them (Dart `///` blocks, Python doctests, Rust `///` examples, Go `Example` functions) — they show how to call the thing, not how it was built. Never include dates, version numbers, plan or gate names, reviewer references, "per X", "see plan Y", or why a decision was made. A "why" that explains a non-obvious constraint in the code itself ("must run before X because Y holds the lock") is about the code and stays. Provenance belongs in the commit message and the session log. **Before staging, re-read every docstring and comment this segment added or changed against that rule and fix them on the spot** — this self-check is the enforcement; the gate reviewer only backstops it at `medium`.

**Stage everything** (`git add -A`) after segment work: an untracked new file is invisible to a plain `git diff` until it is in the index, and Step 3's cumulative diff and `/wrap` read the staged state. 2c does not depend on it — it freezes the whole tree, untracked files included, through a temporary index.

### 2c. Gate review at this gate (background)

Set up the attempt — common to every strategy. The record (`$REC`) holds the attempt's legs, one per line. A pending confirm is **resumable**: it is never re-armed and never re-snapshotted, so the outside legs review exactly what you reviewed. If the tree cannot be frozen (the capture fails twice, or a check changes files on every run), the block stops with `NO review is dispatched`: record the deferral `reviewed tree not recorded` (template in 2d), run the deferred snapshot lines of "After the consult", and go to the next gate — no leg, no 2d. A review that could never pass is not paid for.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate prepare "$RUN_DIR"
```

If a provider refuses a review, preserve the refusal and mark the affected scope unreviewed. Never send refused content again in pieces, and never count a partial review as a pass.

**Manual checks for this segment or fix.** On a fresh attempt, after 2c freezes the Git tree and the selected external files, run each required check via Bash. Never credit results from before the freeze. Skip checks already covered by `GATE_CHECK_CMD` or by `gate_checks:` in `.koji.yaml` (2c ran those). If inputs change, restart 2c and rerun the checks. Immediately after each manual check, run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record receipt "$RUN_DIR" "$gate_id" --attempt "$attempt" --tree "$RUN_DIR/gate-${gate_id}-attempt-${attempt}.tree" --check "<name>" --cmd "<cmd>" --exit <rc>` (adding `--expected-tests --tests <n>` when tests ran) for each check that governs this gate. Include `--target`, `--skips` and a sanitized `--review-command` (`GATE_REVIEW_COMMAND` for the configured check). Refresh the evidence and prompt after manual receipts, before any dispatch. Link a fix and each recheck with the same `--fix-id <id>` and repeated `--finding file:line:category` for all covered fingerprints, including earlier revisions. Step 2d's PASS branch runs `koji-run-record gate-check` against `$TREE_REC` and refuses to pass the gate if any recorded receipt failed, is incomplete, or belongs to a different tree.

**Once the legs run**, you may [build the next segment ahead](references/parallel-slices.md#build-ahead) in its own worktree. The lead checkout stays as it is until the gate closes.

**Dispatch every leg it lists, in parallel**, each in the background, on the same `$PROMPT_TXT`: `$LEAD_CLI` or `$LEAD_CLI-b` → the lead leg (below); any other leg (`outside`, `agy`, `codex`) → the outside-leg block with `LEG` set to that leg. Each family writes its own slot, `$S-<family>.json`; an `outside` leg's is named after the provider that answered. **A slot file exists only when it holds a validated array**: every array is written to `<slot>.tmp`, checked with `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-findings-check`, and renamed into place — the classifier writes `[]` on `EMPTY`, and a parseable-but-malformed array must never sit where the merge reads it as a clean review. A malformed reply is re-dispatched once per leg (its `.retried` marker); a leg that fails for good writes `$G-<leg>.unavailable`, never `[]`.

#### 2c — outside leg (`LEG` = `outside`, `agy` or `codex`; the confirm step too)

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate call "$RUN_DIR" "$LEG"
```

Run this Bash block with **`run_in_background: true`**, once per outside leg. Tell the user: *"Gate '$gate_name' attempt $((attempt+1)): <leg> reviewing in the background."* Then return control. When a leg's notification arrives, **classify into a temp file and publish only a validated array**:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate collect "$RUN_DIR" "$LEG"
```

#### 2c — lead leg (`$LEAD_CLI`, or a substitute)

The lead's leg is a fresh-context reviewer of your own family: the `Agent` tool under Claude Code; under a Codex or agy lead, `koji-lead-exec … < "$PROMPT_TXT"` (`../references/agent-leads.md`). Record the tree state first — this backend has no `-s read-only` sandbox, only an instruction, so the run detects (not prevents) a reviewer that edits:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate refresh "$RUN_DIR"
```

**Call the `Agent` tool** — a literal tool call; do not narrate "spawning a reviewer" and write the findings yourself. The reviewer runs in a **fresh Agent context, never a fork** — a fork inherits the implementer's view of the segment, which is exactly the blind spot a gate review exists to catch.

- `subagent_type`: `koji-reviewer-$CLAUDE_EFFORT` (e.g. `koji-reviewer-max`; 2c's `setup:` line has the effort and the model now in use) when `$CLAUDE_EFFORT` is not `inherit`; otherwise `general-purpose`. Unknown type (agents not installed) → print `⚠ koji-reviewer-<x> not installed — run koji setup; falling back to general-purpose (inherit effort)`, `touch "$RUN_DIR/claude-effort-fallback"`, re-dispatch with `general-purpose`.
- `description`: `Duet-impl gate '<gate_name>' attempt <attempt+1>: <lead leg> review`
- `model`: **omit this parameter** when `$CLAUDE_MODEL` is `inherit`; otherwise pass its value (`fable` / `opus` / `sonnet`)
- `prompt`: `Read <$PROMPT_TXT>, all of it, in parts if it is long: it is your whole task.` (the file the outside legs read), followed by the **read-only clause** from `../references/reviewer-backend.md`
- `run_in_background`: `true`

Tell the user: *"Gate '$gate_name' attempt $((attempt+1)): <lead leg> reviewing in the background."* Then return control. When the notification arrives, extract the JSON array from the response and Write it to `$S-$LEAD_CLI.json.tmp` (no parseable array: write nothing), and the raw response to `$G-$LEAD_CLI.txt` so a bad extraction can be debugged. **Do not run `koji-codex-classify` on it** — its quota-marker scan over review prose would misfire — and there is no `.exit` file to read. Then publish it:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate reply "$RUN_DIR" "$LEG"
```

The reminder: *"Your last response was not a JSON array of the requested shape — re-output ONLY the array, `[]` if none."*

#### 2c — merge: one verdict per attempt

Each leg notifies on its own. **A leg that is merely pending is not unavailable**: run the merge once every leg printed `OK` or `unavailable` (the block checks, and names a leg still pending). It synthesizes the slots of the legs in the record — never a glob — into `$G-verdict.json`, and prints the one next step: wait, run the lead leg as a substitute, record a deferral and go to the next gate (no 2d), run the cross legs, or go to 2d.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate merge "$RUN_DIR"
```

**Cross legs** (the block printed `cross-review:`). The ring chose one checker per solo finding; each listed family checks its findings, in parallel, backgrounded, with the prompt the block wrote, `$G-<family>.cross.prompt`. Any other family (`agy`, `codex`) → the block below with `FAM` set: it pins the family under the pair and walks the order under one voice, as the first pass did. `$LEAD_CLI` or `$LEAD_CLI-b` → a lead checker: **Call the `Agent` tool** (`koji-lead-exec` under a Codex or agy lead) — a **fresh Agent context, never a fork**, the dispatch rule above, `prompt`: `Read <$G-<family>.cross.prompt>: it is your whole task.` and the read-only clause; fingerprint first into `$G-<family>.cross.fp` and compare on collection; its array goes to `$G-<family>.cross.json` through a `.tmp` checked with `koji-duet-findings-check --cross`. A cross leg that fails (non-`OK`, malformed, never returns once the others are in) → `[]` for that side: its solo findings stay solo. When every listed leg has its `$G-<family>.cross.json`, run the merge block again. Single pass only — do not loop.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate call "$RUN_DIR" "$FAM" cross
```

On its notification, collect it with the first pass's terminal guards — 78 and 79 stop the run, never `[]`:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate collect "$RUN_DIR" "$FAM" cross
```

### 2d. Decide PASS / FIX / DEFER

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate decide "$RUN_DIR"
```

**After the consult** — every asked family's reply is in (`…-consult-<family>.json`; a failed reply reconfirms everything it was asked), or no family was asked:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate after-consult "$RUN_DIR"
```

For option 1 after a blocking consult, run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop grant "$RUN_DIR" "gate-$gate_id"` once. Repeat the first block of 2d with the remaining HIGHs. It advances the attempt and carries the reviewed Git tree, findings and any external snapshot to `.base`, `.prior.json` and `.extra-base`. Wait for this handoff before fixing files.

The **reviewer-unavailable** deferrals from 2c's merge (no family answered, or the merge failed) never reach this block: for default gates they record a deferral with the stated reason and proceed to the next gate — including the snapshot lines above, so the following gate still diffs segment-locally. For an explicit **blocking** gate (`$RUN_DIR/gate-<gate_id>.blocking`), an unavailable fix review preserves prior HIGHs and routes through the same blocking decision (attended: 1 question; unattended: write `BLOCKED`, skip Step 3, finish via Steps 4 & 6). Gates 1..N-1 never wait on quota (2c substitutes or degrades), so there is no quota-cap terminal at a gate.

**Docstring/comment findings are corrected on the spot.** A `medium` `style` finding (2d lists them in `$G-fix.json`) whose description names the "code, not its history" rule (`gate-review-prompt.md`) is applied by the implementer as a comment-only edit — its `suggested_fix.details` — in the PASS branch as well, **after** that branch has run (an edit before its snapshot-integrity check reads as a tree change; after the snapshot, the edit rides in the next segment's diff): no attempt consumed, no re-review of this gate, since the edit is mechanical and changes no behaviour. It still counts in `MED_COUNT` for the report. Not at Step 3c's `final-fixes-<N>` gates: no segment follows them, and the arbiter rules on the finding.

**Deferral artifact (`$RUN_DIR/deferred-findings.md`).** Written with the Write tool — create-with-header on the first deferral of the run, append a `## Gate:` block on each subsequent one (text formatting, so prose-templated, not a helper). Record the finding + *why the retries couldn't resolve it* + the gate:

```markdown
# Deferred findings — /duet-impl run
Plan: <PLAN_FILE>   Run dir: <RUN_DIR>   Start SHA: <START_SHA>
Recorded because the gate could not resolve within RETRIES + consult, the gate
reviewer was unavailable, or the tree changed under the gate's last review. The loop never blocks — it defers and proceeds. Code remains
in the cumulative diff — the end-of-run /duet-review re-examines it.

---
## Gate: <gate_name>
- Why deferred: <RETRIES + consult exhausted | reviewer unavailable — <each leg: its state> | reviewer unavailable — merge | tree changed during review | reviewed tree not recorded>
- Findings (<HIGH_COUNT>):
  - `<file>:<line>` [<category>] <description>
    fix: <suggested_fix.details>
    consult: <RECONFIRM guidance, when a consult round ran>[ (applied)]
```

When retrying (the `if` branch above), apply each finding in the next attempt's `.prior.json` before looping back to 2c: invoke the Edit tool with that finding's `suggested_fix.details` — same mechanism as `/duet-review` Step 5d. This is a tool action, not a shell call; there is no batch helper. Any docstring or comment the fix touches follows the same "code, not its history" rule as 2b — re-read it before moving on.

**Consult round.** Per the autonomy principle, this is the "agents try together" step *before* recording a deferral. Each standing HIGH goes to every family in its `agreed_by` — the families that raised it, plus a cross-review checker that agreed — and only they may withdraw it; an outside family is pinned (`--only`), because a fallback provider never saw the finding, so its WITHDRAW would erase another model's HIGH. The block below writes one ask file per family and names the families; a family with nothing to ask gets no call, and with none at all, go straight to "After the consult". Dispatch the named families in parallel, each with the consult prompt below, its HIGHs inlined, each with your planned fix under it: `$LEAD_CLI` or `$LEAD_CLI-b` (the block marks them `(lead)`) → **Call the `Agent` tool** (`koji-lead-exec` under a Codex or agy lead) — a **fresh Agent context, never a fork**, dispatch rule, read-only clause — and its array goes to `$G-consult-<family>.json` through a `.tmp` checked with `koji-duet-findings-check --consult`; any other family (`agy`, `codex`) → the outside consult block, backgrounded, with `FAM` set. The lead's own name never goes to `koji-outside-exec`. The consult prompt:

> *"You flagged these high findings on gate '$gate_name', and the gate has no fix review left. Under each one is the implementer's planned fix. For each finding, either RECONFIRM it with specific code-level guidance the implementer can apply (what the planned fix must not miss), or WITHDRAW it if your finding may have been mistaken given the work as-is. Do not RECONFIRM a finding that is in the KNOWN ISSUES block below, unless the diff makes it worse: WITHDRAW it and name the known issue. Output STRICT JSON only — an array of {"fingerprint": "<file>:<line>:<category>", "verdict": "RECONFIRM" | "WITHDRAW", "guidance": "one line"}. No markdown fences."*
>
> Then `$RUN_DIR/known-issues.md` verbatim, when it exists — the same file every gate prompt carried.
>
> Then `$RUN_DIR/rules.md` verbatim, when it is not empty — the owner's rules, as every gate prompt carried them.
>
> For a lead consultation, append the external snapshot SHA-256 line printed by the next block, if present. The outside dispatch block adds it automatically.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate consult-ask "$RUN_DIR"
```

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate call "$RUN_DIR" "$FAM" consult
```

On its notification, collect it with the same terminal guards:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate collect "$RUN_DIR" "$FAM" consult
```

After saving each validated lead reply, record it with `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record collected "$RUN_DIR" "$RUN_DIR/gate-${gate_id}-attempt-${attempt}-consult-${FAM}.json"`. A fingerprint absent from a family's reply is reconfirmed by that family. The reconfirmed HIGHs go to the deferral with their `guidance` line.

For a confirmed terminal **lead** failure, set `FAM` to the requested lead family and `CONSULT_FAILURE` to `TIMEOUT`, `MALFORMED`, `QUOTA`, `EMPTY` or `ERROR`. Record the failure before continuing. Never mark a pending job as failed. A failed consultation leaves its HIGHs standing.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate reply "$RUN_DIR" "$FAM" consult --failed "$CONSULT_FAILURE"
```


## Step 3 — Final review phase (promise audit + /duet-review)

After all segments are processed (or a `FROM_GATE` resume reaches the end), the final review phase has two sub-steps:

- **3a Promise audit** — extracts every explicit contract promise from the locked plan and verifies each one in the cumulative diff. Skipped when `NO_PROMISE_AUDIT` or `NO_FINAL_REVIEW` is set.
- **3b Final `/duet-review`** — two-reviewer adversarial review on the cumulative diff. Skipped when `NO_FINAL_REVIEW` is set.

Both sub-steps build `$RUN_DIR/final-diff.patch` from the cumulative Git diff and the selected external files. The combined external text limit is 2 MiB. Alongside the patch, each also writes `$RUN_DIR/final-diff.numstat` — the `koji-diff-numstat "$START_SHA"` add/delete counts at the **final-review snapshot**, BEFORE Step 4 reconciliation and Step 5 convention-doc edits land. Step 6's code-delta ratio reads this snapshot so it measures the reviewed code, not the later bookkeeping edits.

**Stage the cumulative work first — once, here.** Before any diff is computed, stage everything so a single, complete change-set feeds the promise audit, the code-delta numstat, AND the final `/duet-review`. Untracked new files are invisible to `git diff` until staged, and the review must see them:

```bash
LEFT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-slices left "${RUN_DIR:?}") || exit 1
[ -z "$LEFT" ] || { printf 'STOP: built ahead and not landed (references/parallel-slices.md):\n%s\n' "$LEFT"; exit 1; }
git add -A   # one staging point; /wrap commits the staged tree later
```

This makes `final-diff.patch` (3a) and the `/duet-review` WORKTREE scope (3b) describe the **same** set — new files included — so the Step 6 ratio matches exactly what was reviewed.

### Step 3a — Promise audit

```bash
if [ "$NO_PROMISE_AUDIT" = "1" ] || [ "$NO_FINAL_REVIEW" = "1" ]; then
  echo "Skipping promise audit"
else
  : > "$RUN_DIR/promise-audit.ran"   # the later blocks test this file: a shell variable would not survive
  # Capture audit.tree FIRST, then generate final-diff.patch and final-diff.numstat from that
  # exact frozen tree object so the diff, numstat, and audit-stale check describe identical bytes.
  AUDIT_TREE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-snapshot capture "$RUN_DIR/audit.tree") \
    || { rm "$RUN_DIR/audit.tree" 2>/dev/null || :; echo "ERROR: cannot freeze tree for promise audit" >&2; exit 1; }
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review-diff "$START_SHA" "$AUDIT_TREE" > "$RUN_DIR/final-diff.patch" \
    || { rm "$RUN_DIR/final-diff.patch" 2>/dev/null || :; echo "ERROR: cannot build the cumulative diff (git's reason is above)" >&2; exit 1; }
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-extra-paths final "$RUN_DIR" || exit 1
  [ ! -s "$RUN_DIR/external.patch" ] || cat "$RUN_DIR/external.patch" >> "$RUN_DIR/final-diff.patch" || exit 1
  # Snapshot the code-delta counts at the final-review point, BEFORE Step 4/5
  # bookkeeping edits, so Step 6's ratio measures the reviewed code (kept immutable even after Step 3c).
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-diff-numstat "$START_SHA" "$AUDIT_TREE" > "$RUN_DIR/final-diff.numstat" \
    || echo "WARN: final-review numstat snapshot failed; Step 6 will fall back to a live diff" >&2
  [ -f "$RUN_DIR/plan.frozen.md" ] || cp "$PLAN_FILE" "$RUN_DIR/plan.frozen.md"
  AUDIT_SCOPE="(the whole plan)"
  if [ -f "$RUN_DIR/walk" ]; then
    W1=$(sed -n 1p "$RUN_DIR/walk"); W2=$(sed -n 2p "$RUN_DIR/walk")
    AUDIT_SCOPE="This run walks $W1 ($W2): judge only the promises in it"
  fi
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record audit-prompt "$RUN_DIR" --walk-scope "$AUDIT_SCOPE" --out "$RUN_DIR/promise-audit.prompt" || exit 1
  echo "Cumulative diff at: $RUN_DIR/final-diff.patch | Audit prompt at: $RUN_DIR/promise-audit.prompt"
fi
```

If the audit is enabled, dispatch the auditor as a backgrounded `Agent` call (or `koji-lead-exec` under Codex/agy leads). The auditor is a fresh subagent of your own family. `koji-run-record audit-prompt` gives Claude Code leads frozen file paths + diff SHA-256 (reading both in chunks with Read) and inlines frozen inputs for Codex/agy CLI leads.

Call the `Agent` tool with `run_in_background: true`:

- `subagent_type`: `general-purpose` — deliberately not a `koji-reviewer-*` agent: this is an auditor, not a reviewer, and it inherits the session's effort
- `description`: `Duet-impl promise audit`
- `prompt`: the rendered `$RUN_DIR/promise-audit.prompt`
- `run_in_background`: `true`

Tell the user: *"Promise audit: auditor reading plan + cumulative diff in the background."* Then return control. When the notification arrives, extract the JSON array from the agent's response and write to `$RUN_DIR/promise-audit.json` via the Write tool. If the response contains no parseable array (timeout, prose-only response, malformed JSON), write **no** `promise-audit.json` and log: `WARN: promise audit returned no parseable JSON — the audit is incomplete, not clean. Run continues.` (A real empty list, `[]`, is a valid result: write it.) The audit is a guardrail, not a gate — a flaky audit must not block 3b.

Then count and record gaps for the Step 6 report (preserving `$RUN_DIR/promise-audit.orig.json` on the first valid audit):

```bash
if [ -f "$RUN_DIR/promise-audit.ran" ]; then
  R=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record audit "$RUN_DIR" "$RUN_DIR/promise-audit.json" --diff "$RUN_DIR/final-diff.patch" --tree "$RUN_DIR/audit.tree" --phase 3a 2>/dev/null) || R=incomplete
  case "$R" in
    incomplete|"") PROMISE_AUDIT_GAPS=incomplete; echo "Promise audit: INCOMPLETE — not counted as clean" ;;
    *) PROMISE_AUDIT_TOTAL="${R%% *}"; REST="${R#* }"; PROMISE_AUDIT_GAPS="${REST%% *}"; echo "Promise audit: $PROMISE_AUDIT_TOTAL promises checked, $PROMISE_AUDIT_GAPS gaps found" ;;
  esac
fi
```

### Step 3b — Final /duet-review

```bash
if [ "$NO_FINAL_REVIEW" = "1" ]; then
  echo "Skipping final /duet-review (NO_FINAL_REVIEW set)"
else
  # Backstop for the embedded review's own tree binding: freeze the tree the
  # final review is given. Step 3b-gate requires it unchanged when the verdict
  # passes — a passing verdict applies no fix, so the tree has no reason to move.
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-snapshot capture "$RUN_DIR/final.tree" >/dev/null \
    || { rm "$RUN_DIR/final.tree" 2>/dev/null || :; echo "ERROR: cannot freeze the final-review tree (git's reason is above) — not starting the final review: a passing verdict could not be accepted. Fix it and re-run Step 3b." >&2; exit 1; }
  G="$RUN_DIR/gate-final-fixes-0"; read -r TREE _ < "$RUN_DIR/final.tree"
  # Recompute on re-entry so an earlier external snapshot cannot be reused.
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review-diff "$START_SHA" "$TREE" > "$RUN_DIR/final-diff.patch" \
    || { rm "$RUN_DIR/final-diff.patch" 2>/dev/null || :; echo "ERROR: cannot build the cumulative diff (git's reason is above)" >&2; exit 1; }
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-extra-paths final "$RUN_DIR" || exit 1
  if [ -f "$RUN_DIR/external.patch" ]; then
    cat "$RUN_DIR/external.patch" >> "$RUN_DIR/final-diff.patch" || exit 1
    echo "External patch: $RUN_DIR/external.patch"
  fi
  # The last segment has no gate: what .koji.yaml's gate_checks lists for the whole diff runs here. Step 3c fixes a failure.
  : "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
  ( cd "$PROJECT_ROOT" && "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate-checks "$START_SHA" "$TREE" --extra "$G" 0 ) > "$G-attempt-0.checks" || exit 1
  while IFS= read -r CHK <&3; do
    CHK_RC=0; ( cd "$PROJECT_ROOT" && sh -c "$CHK" ) < /dev/null 3<&- || CHK_RC=$?
    CHANGED=0; ( cd "$PROJECT_ROOT" && "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-snapshot checked "$RUN_DIR/final.tree" "$CHK" "$RUN_DIR/external.final" ) || CHANGED=$?
    if [ "$CHANGED" = 5 ] && [ -f "$RUN_DIR/unattended" ]; then
      echo "BLOCKED (final review: a check changes files on every run)" > "$RUN_DIR/final-result"
      echo "Unattended: the final review does not start — finish via Steps 4 & 6."
    fi
    [ "$CHANGED" = 0 ] || exit 1
    "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record receipt "$RUN_DIR" final-fixes-0 --attempt 0 --tree "$RUN_DIR/final.tree" \
      --check "$CHK" --cmd "$CHK" --exit "$CHK_RC" --listed || exit 1
  done 3< "$G-attempt-0.checks"
  # Code-delta counts of the reviewed tree, before Step 4/5 bookkeeping edits. 3a's
  # can be older: a check may have changed files since.
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-diff-numstat "$START_SHA" "$TREE" > "$RUN_DIR/final-diff.numstat" \
    || echo "WARN: final-review numstat snapshot failed; Step 6 will fall back to a live diff" >&2
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record final-setup "$RUN_DIR" --check || exit 1   # a lost file would hand this review to the gates' reviewers
  FINAL_SETUP="$RUN_DIR/duet-setup.final"
  [ -f "$FINAL_SETUP" ] || FINAL_SETUP="$RUN_DIR/duet-setup"
  TUPLE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup validate "$(head -n1 "$FINAL_SETUP")") || exit 1   # include any reviewer overrides
  echo "Running /duet-review on the cumulative diff since $START_SHA — duet setup: $TUPLE"
  echo "Full diff at: $RUN_DIR/final-diff.patch"
  [ ! -f "$RUN_DIR/exclude-families" ] || echo "Exclude families file: $RUN_DIR/exclude-families"
fi
```

**Invoke the real `/duet-review` skill — do not hand-roll it.** Use the **Skill tool** (`skill: duet-review`) so its `SKILL.md` actually loads into context; the loaded skill owns the reviewer machinery (every family and its fan-out, synthesis, cross-review). Do **NOT** rebuild the review from memory with `Agent`/`Bash` — that path silently drops the fan-out (1 agent runs instead of 5). `Skill(duet-review)` is pre-approved in this skill's `allowed-tools`, so the invocation won't stall on a mid-run permission prompt.

Hand it the right **scope** and **setup** in the invocation phrase:

- **External files.** When the block prints an external patch, include *"external patch: `<that path>`"* in the embedded review. This includes deferred gates. The final check requires those exact bytes.
- **Scope → the working tree.** Phrase it as *"review the working tree since `<START_SHA>`"* so `/duet-review` runs in `WORKTREE` mode (`SINCE=$START_SHA`), NOT its default `BASE...HEAD` (which is committed-only and wrong here — `/duet-impl` never commits, so `HEAD == $START_SHA`). `git diff $START_SHA == git diff HEAD ==` the cumulative work. The work was already staged at the top of Step 3, so new files are in scope.
- **Setup → pass the tuple.** Phrase it as *"duet setup: `<tuple>`"*, the entire tuple the block printed. It carries `VOICES`, `FANOUT` and any overrides, so the loaded `/duet-review` takes its families and its fan-out from it. It validates the tuple and uses it verbatim — no setup prompt, no save; its outside legs review under every strategy but `claude`, because the final gate is the cross-model one. Say nothing about depth: a phrase such as "full review" would override `FANOUT`. Quota-intent words (e.g. "retry every 10 minutes") travel too, since that skill's back-off governs the final gate.
- **Known issues → pass the file.** When `$RUN_DIR/known-issues.md` exists, add *"known issues: `<that path>`"*. The loaded `/duet-review` copies it verbatim into its own run dir, so the final review reads the same list as every gate. Without it, say nothing: the final review must not write a new list.
- **Rules → pass the file.** Add *"rules: `$RUN_DIR/rules.md`"* (the file exists even when empty). The loaded `/duet-review` copies it verbatim, so the run has one rules file.
- **Excluded families → pass the file.** When `$RUN_DIR/exclude-families` exists, add *"exclude families: `$RUN_DIR/exclude-families`"* so the final review excludes prior authoring families on a cross-lead resume.

User-visible behavior is one continuous run ending with the verdict. When `/duet-review` finishes, **capture the `Output JSON:` path** from its Step 6 summary (its `verdict.json`) — Step 5 reads the final review's `codebase-fit` findings from that file.

### Step 3b-gate — Verify the embedded review actually ran its cross-review

`/duet-review` owns its own cross-review gate — but that gate is computed by its synthesizer (`koji-duet-synthesize`) and only fires *if that tool runs*. When `/duet-review` executes **inline** (as it just did here), the orchestrator is the one walking its steps, and that skill's single most common failure is reaching its apply step by hand-triaging findings — never running the synthesizer, so no `verdict.json` is produced and the cross-review never fires. From the caller, that bypass is invisible unless we check. So before trusting the verdict, **assert the post-condition** (skip only when `NO_FINAL_REVIEW` made the review legitimately absent):

```bash
if [ "$NO_FINAL_REVIEW" != "1" ]; then
  VERDICT_JSON="<Output JSON path captured from /duet-review's Step 6 summary>"
  GATE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py -c "
import json, sys
try:
    v = json.load(open(sys.argv[1]))
except Exception:
    print('NO-VERDICT'); sys.exit(0)
req  = v.get('cross_review_required')
done = v.get('cross_review_done')
# Fail CLOSED: a finalized verdict ALWAYS carries both booleans (the synthesizer
# always writes them). Missing/non-bool means the file is not a trustworthy
# verdict — treat as a bypass, never as a pass.
if not isinstance(req, bool) or not isinstance(done, bool):
    print('MALFORMED-VERDICT'); sys.exit(0)
print('GATE-OPEN' if (req and not done) else 'OK')
" "$VERDICT_JSON" 2>/dev/null || echo "NO-VERDICT")

  if [ "$GATE" != "OK" ]; then
    echo "BLOCKED: the embedded /duet-review did not finalize its cross-review gate ($GATE)."
    echo "         A missing/malformed verdict.json, or cross_review_required without"
    echo "         cross_review_done, means the inline review skipped koji-duet-synthesize"
    echo "         and/or its Step 4 — its findings went un-cross-reviewed. Re-run /duet-review"
    echo "         (see below); do NOT proceed to Step 4/5 with this result."
    exit 1   # hard stop — same structural force as /duet-review's own Step 5 gate
  fi
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-extra-paths verify "$RUN_DIR" "$(dirname "$VERDICT_JSON")/diff.patch" \
    || { echo "BLOCKED: incomplete or stale external review. Repeat Step 3b."; exit 1; }
  # Snapshot backstop. A passing verdict (exit_code 0) changes nothing in
  # /duet-review's Step 5, so the tree must still be the one 3b froze. A mismatch
  # means that review was not bound to it (EMBEDDED unset, or a missed latch):
  # it is not a PASS of the tree on disk.
  EXIT_CODE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py -c "import json, sys; print(json.load(open(sys.argv[1])).get('exit_code'))" "$VERDICT_JSON" 2>/dev/null)
  if [ "$EXIT_CODE" = "0" ]; then
    SNAP_RC=0; "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-snapshot same "$RUN_DIR/final.tree" || SNAP_RC=$?
    if [ "$SNAP_RC" != "0" ]; then
      echo "BLOCKED: the final review passed, but the tree is not the one it was given (snapshot check $SNAP_RC)."
      echo "         Re-run Step 3b on the tree as it is now; do NOT proceed to Step 4/5 with this verdict."
      exit 1
    fi
  fi
fi
```

The block **hard-exits (`exit 1`) on any non-`OK` state** — missing, malformed, gate-open, or a passing verdict whose tree moved — and **fails closed** (a verdict lacking the two boolean keys is treated as a bypass, never waved through), so the stop is a real signal rather than prose the agent might skim past. To recover, **re-invoke `Skill(duet-review)`** on the same working-tree scope and depth (Step 3b above) and let it run all the way through `koji-duet-synthesize` and its Step 4 cross-review to a finalized `verdict.json` (`cross_review_done = true`, no `-PRELIMINARY` suffix). Only a finalized verdict feeds Step 4 reconciliation and Step 5 conventions capture. This is the **caller-side structural backstop**: `/duet-review`'s own gate protects a clean in-skill run; this re-check protects the orchestrator-becomes-executor path, where the gate can be walked around. It mirrors how `/plan-triangulate-review` asserts its own write-gate after driving gstack inline, rather than trusting the sub-process to have stopped.

### Step 3c — One fix round, then the arbiter and the owner

The final review ends here, by rule: **one fix round, one review of the fixes, then the owner decides.** Another round runs only when the owner picks it. An unattended run takes one, for the arbiter's `fix` rulings only, so that no fix ships unreviewed. Skipped when `NO_FINAL_REVIEW=1`.

**1. Prepare the round.** A replacement verdict starts a fresh fix loop. Previous rounds stay under `verdict-history/replaced-*`.

```bash
VERDICT_JSON="<Output JSON path captured from /duet-review's Step 6 summary>"
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record final-scope "$RUN_DIR" "$VERDICT_JSON" || exit 1
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop start "$RUN_DIR" final final || exit 1
N=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop get "$RUN_DIR" final round) || exit 1
FX="final-fixes-$N"
# The fix diff starts at the newest tree a fix review checked: a round that fixed
# nothing, or whose fixes went unreviewed (step 3), does not count.
FROM="$RUN_DIR/final.tree"; k=$((N-1))
while [ "$k" -ge 1 ]; do
  [ -s "$RUN_DIR/gate-final-fixes-$k-attempt-0.tree" ] && [ -f "$RUN_DIR/findings-final-fixes-$k-attempt-0.json" ] \
    && [ ! -e "$RUN_DIR/final-fixes-$k.unreviewed" ] && { FROM="$RUN_DIR/gate-final-fixes-$k-attempt-0.tree"; break; }
  k=$((k-1))
done
CHECKS=""   # what Step 3b's own checks say about the final tree
if [ "$N" = 1 ]; then CHECKS=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record gate-check "$RUN_DIR" final-fixes-0 --attempt 0 --tree "$RUN_DIR/final.tree" --optional 2>&1) && CHECKS="" || echo "$CHECKS"; fi
TODO=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py - "$VERDICT_JSON" "$RUN_DIR/final-open-$((N-1)).json" "$RUN_DIR/gate-$FX-attempt-0.prior.json" "$N" "$RUN_DIR/unattended" "$CHECKS" <<'PY'
import json, os, sys
verdict, last_open, out, n = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
if n == 1:   # the final review's HIGHs, and the MEDIUMs both reviewers agreed on
    v = json.load(open(verdict))
    if v.get('snapshot_stale'):
        sys.exit('STALE: the final review did not review this tree, so nothing is fixed from it. Re-run the final review.')
    if v.get('unread_groups'):
        sys.exit('NOT READ: no reviewer read file group(s) %s of the diff. Re-run the final review.' % v['unread_groups'])
    todo = v.get('high_consensus', []) + v.get('high_contested', []) \
        + [f for f in v.get('medium', []) if len(f.get('agreed_by') or []) > 1]
    if sys.argv[6]:
        todo.append({'severity': 'high', 'file': '.koji.yaml', 'line': 0, 'category': 'check', 'fingerprint': '.koji.yaml:0:check',
                     # the command may hold private arguments, and reviewers read this
                     'description': 'A check that gate_checks lists did not pass on the final tree. gate-final-fixes-0-receipts.json in the run folder names it.'})
elif os.path.exists(sys.argv[5]):   # unattended: the `fix` rulings, and fixes no one verified
    todo = [f for f in json.load(open(last_open)) if f.get('ruling') == 'fix' or f.get('category') == 'unreviewed']
else:        # the owner sent the last round back: all it did not accept or call covered
    todo = [f for f in json.load(open(last_open)) if f.get('ruling') not in ('accept', 'covered')]
if any(f.get('category') == 'unreviewed' for f in todo):   # no one verified the last round's fixes: this review must
    last = os.path.join(os.path.dirname(out), 'gate-final-fixes-%d-attempt-0.prior.json' % (n - 1))
    fp = lambda f: '%s:%s:%s' % (f.get('file'), f.get('line'), f.get('category'))
    have = {fp(f) for f in json.load(open(last_open))}   # what that review still reported is not fixed: it stays open
    note = 'ALREADY FIXED, NOT VERIFIED: '
    todo += [dict(f, description=note + f.get('description', '').replace(note, '')) for f in json.load(open(last)) if fp(f) not in have]
json.dump(todo, open(out, 'w'), indent=1)
print(len(todo))
PY
) || exit 1
if [ "$TODO" = 0 ]; then
  rm "$RUN_DIR/gate-$FX-attempt-0.prior.json" "$RUN_DIR/gate-$FX-attempt-0.base" "$RUN_DIR/$FX".{from,unreviewed,applying} 2>/dev/null || :   # no round, no marks of one
  # koji-final-bound wants that last reviewed tree unchanged. Fixes that no one verified leave none.
  [ -e "$RUN_DIR/final-fixes-$((N-1)).unreviewed" ] || echo "$k" > "$RUN_DIR/$FX.from" || exit 1
  echo "Step 3c round $N: nothing to fix — go to 3 (open findings)"
else
  cp "$FROM" "$RUN_DIR/gate-$FX-attempt-0.base" || exit 1
  printf "Fixes for the final review's findings.\n" > "$RUN_DIR/gate-$FX-phase.md" || exit 1
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop start "$RUN_DIR" "gate-$FX" gate 0 || exit 1
  echo "Step 3c round $N: fix $TODO finding(s), then ONE review of the fixes as gate '$FX'"
fi
```

**2. Fix, then review the fixes once.** Apply each finding in `gate-$FX-attempt-0.prior.json` with the Edit tool (its `suggested_fix.details`, or the arbiter's `fix`), as 2d's retry does; one marked `ALREADY FIXED` is there for the reviewers. Then run 2c → 2d once with `gate_id=$FX`, `gate_name="final fixes $N"` and `SEGMENT_START_SHA=$START_SHA` (step 1 wrote its phase file). The `.base` file makes it a fix review (the fix diff and the findings to fix); its budget of 0 makes it one review, then the consult and a deferral, never a retry. Then come back here.

**3. Open findings.** To send a LOW finding to the arbiter too, list its fingerprints, one per line, in `$RUN_DIR/final-lows-$N.txt`. The block looks each up in the final review's and the fix reviews' `low` lists and the lead's archive, and warns about one it does not find.

```bash
VERDICT_JSON="<Output JSON path captured from /duet-review's Step 6 summary>"
N=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop get "$RUN_DIR" final round) || exit 1
FX="final-fixes-$N"
LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1   # the lead's own CLI: claude | codex | agy
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
# Fixes no reviewer checked on the tree as it is now, or whose checks did not pass, stay open as a HIGH.
UNREVIEWED=""
if [ -f "$RUN_DIR/gate-$FX-attempt-0.base" ]; then
  if [ ! -f "$RUN_DIR/findings-$FX-attempt-0.json" ]; then
    UNREVIEWED="the review of the fixes did not run (deferred-findings.md says why)"
  elif ! ( cd "$PROJECT_ROOT" && "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-snapshot same "$RUN_DIR/gate-$FX-attempt-0.tree" ) >/dev/null 2>&1; then
    UNREVIEWED="the tree changed after the review of the fixes"
  elif ! CHECKS=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record gate-check "$RUN_DIR" "$FX" --attempt 0 --tree "$RUN_DIR/gate-$FX-attempt-0.tree" --optional 2>&1); then
    echo "$CHECKS"   # not in the finding: a command may hold private arguments, and the arbiter reads it
    UNREVIEWED="a required check has no passed result on the fixed tree. gate-$FX-receipts.json in the run folder has the results"
  fi
  if [ -n "$UNREVIEWED" ]; then : > "$RUN_DIR/$FX.unreviewed"
  elif [ -e "$RUN_DIR/$FX.unreviewed" ]; then rm "$RUN_DIR/$FX.unreviewed" || exit 1; fi   # verified now: Record checks it again
fi
OPEN=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py - "$VERDICT_JSON" "$RUN_DIR" "$FX" "$N" "$UNREVIEWED" "$LEAD_CLI" <<'PY'
import json, os, sys
verdict, run, fx, n, unreviewed, lead = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[5], sys.argv[6]
p = lambda name: os.path.join(run, name % fx)
hm = lambda path: [f for f in json.load(open(path)) if f.get('severity') in ('high', 'medium')]
items = [f for f in json.load(open(verdict)).get('medium', [])   # round 1 fixed the agreed MEDIUMs
         if len(f.get('agreed_by') or []) < 2] if n == 1 else []
fixrev = p('findings-%s-attempt-0.json')
if unreviewed:
    items.append({'severity': 'high', 'file': 'final fixes %d' % n, 'line': 0, 'category': 'unreviewed',
                  'description': 'The fixes are not verified: %s. They are listed in %s.' % (unreviewed, p('gate-%s-attempt-0.prior.json'))})
if os.path.exists(fixrev):   # the review of the fixes: its HIGHs past the consult (a gate from before 0.13.0: its mediums too)
    items += hm(fixrev)
if os.path.exists(p('gate-%s-attempt-0-verdict.json')):   # its mediums; never its HIGHs, which the consult may have withdrawn
    items += json.load(open(p('gate-%s-attempt-0-verdict.json'))).get('medium', [])
rec = open(p('gate-%s-attempt-0-backend.txt')).read() if os.path.exists(p('gate-%s-attempt-0-backend.txt')) else ''
if rec.startswith('claude+codex-') and os.path.exists(p('findings-%s-attempt-0-' + lead + '.json')):
    items += hm(p('findings-%s-attempt-0-' + lead + '.json'))   # the lead's review before the outside voice's confirm
fp = lambda f: '%s:%s:%s' % (f.get('file'), f.get('line'), f.get('category'))
lows_file = os.path.join(run, 'final-lows-%d.txt' % n)
want = [l.strip() for l in open(lows_file) if l.strip()] if os.path.exists(lows_file) else []
if want:   # the implementer's chosen LOWs: the final verdict, every fix review's verdict, the lead's archive
    pool = [f for f in json.load(open(verdict)).get('low', [])]
    for k in range(1, n + 1):
        fk = 'final-fixes-%d' % k
        for name in ('gate-%s-attempt-0-verdict.json', 'gate-%s-attempt-0-' + lead + '-verdict.json'):
            q = os.path.join(run, name % fk)
            if os.path.exists(q):
                pool += json.load(open(q)).get('low', [])
        q = os.path.join(run, 'findings-%s-attempt-0-%s.json' % (fk, lead))
        if os.path.exists(q):
            pool += [f for f in json.load(open(q)) if f.get('severity') == 'low']
    for w in want:
        hit = next((f for f in pool if fp(f) == w), None)
        if hit:
            items.append(hit)
        else:
            print('warning: chosen LOW %s is in no verdict or archive of this run' % w, file=sys.stderr)
rank = {'high': 0, 'medium': 1, 'low': 2}
seen, keep = set(), []
items.sort(key=lambda f: rank.get(f.get('severity'), 3))   # one fingerprint, several severities: the highest stays
for f in items:
    f['fingerprint'] = '%s:%s:%s' % (f.get('file'), f.get('line'), f.get('category'))
    if f['fingerprint'] not in seen:
        seen.add(f['fingerprint']); keep.append(f)
json.dump(keep, open(os.path.join(run, 'final-open-%d.json' % n), 'w'), indent=1)
print(len(keep))
PY
) || exit 1
echo "Step 3c round $N: $OPEN open finding(s)$([ "$OPEN" = 0 ] && echo ' — run Record with CHOICE=as-is, and Step 3c is done')"
```

**4. The arbiter** (only with open findings). Optionally write the owner's intent and your decisions to `$RUN_DIR/arbiter-note.md`. Run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-arbiter "$RUN_DIR" "$N" "$PROJECT_ROOT"` in the background. It builds the [prompt](references/arbiter-prompt.md) and reads the gate setup. On exit 1, do what its STOP text says and do not continue.

- `lead` → **Call the `Agent` tool** in a **fresh Agent context, never a fork** (other leads use `koji-lead-exec`). Follow 2c's lead leg with the printed effort, model and prompt. Write `$RUN_DIR/arbiter-$N.json.tmp`, validate with `koji-duet-findings-check --arbiter`, then rename to `arbiter-$N.json`. Retry a malformed reply once.
- `rulings` → the selected outside CLI already wrote a validated array. Never substitute another reviewer. Stop on exit 78 or 79. Exit 75 or two malformed replies leave no rulings.

Continue to step 5. The arbiter only recommends.

**5. The owner decides.**

```bash
N=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop get "$RUN_DIR" final round) || exit 1
mkdir -p "$RUN_DIR/verdict-history"
cp "$RUN_DIR/final-open-$N.json" "$RUN_DIR/verdict-history/final-open-$N.pre-arbiter.json" 2>/dev/null || true
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py - "$RUN_DIR/final-open-$N.json" "$RUN_DIR/arbiter-$N.json" "$RUN_DIR/unattended" "$N" <<'PY'
import json, os, sys
items = json.load(open(sys.argv[1]))
rul = {r['fingerprint']: r for r in json.load(open(sys.argv[2]))} if os.path.exists(sys.argv[2]) else {}
for f in items:
    for field in ('ruling', 'reason', 'fix'):
        f.pop(field, None)
    r = rul.get(f['fingerprint'])
    if r:
        f.update(ruling=r['ruling'], reason=r['reason'], fix=r.get('fix', ''))
json.dump(items, open(sys.argv[1], 'w'), indent=1)
for f in items:
    print('- [%s] %s %s: %s%s' % (f.get('ruling', 'no ruling'), f['severity'], f['fingerprint'],
          f['description'], ' (%s)' % f['reason'] if f.get('reason') else ''))
fixes = [f for f in items if f.get('ruling') == 'fix']
if os.path.exists(sys.argv[3]):
    print('Unattended run: do not ask — ' + ('take option 2, one more fix round' if fixes and sys.argv[4] == '1' else
                                             'take option 3, then Record with CHOICE=as-is'))
    if fixes and sys.argv[4] != '1' and not any(f['severity'] == 'high' for f in fixes):
        print('Only if the owner asked in advance to apply such rulings: option 1, then Record with CHOICE=apply')
else:
    print('Recommended: option %d' % (2 if any(f['severity'] == 'high' for f in fixes) else 1))
PY
```

Unless the block printed *Unattended run*, ask once with `AskUserQuestion`: *"The final review's fix round is done: <K> finding(s) are open. The arbiter's rulings are below. How do you want to finish?"*, with the table above in the body. Put "(Recommended)" on the option the block names. Options:

1. **"Apply the fix rulings and finish"**: run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final-bound "$RUN_DIR" before-apply` in the project root and stop if it fails. Then apply each `fix` ruling's change with the Edit tool, with no further review, then record.
2. **"One more fix round"**: `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop next "$RUN_DIR" final`, then go back to 1.
3. **"Finish as is"**: record.

Record (options 1 and 3, or no open finding), with `CHOICE` set to `apply` or `as-is`. It writes `final-fixes.md` (every round's outcome) and `final-result`, which Steps 4 and 6 read:

```bash
N=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop get "$RUN_DIR" final round) || exit 1
# What was verified must still hold: no later check failed, and only applied `fix` rulings moved the tree.
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
( cd "$PROJECT_ROOT" && "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final-bound "$RUN_DIR" "$CHOICE" ) || exit 1
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py - "$RUN_DIR" "$N" "$CHOICE" <<'PY' || exit 1
import json, os, sys
run, n, choice = sys.argv[1], int(sys.argv[2]), sys.argv[3]
unattended = os.path.exists(os.path.join(run, 'unattended'))
lines, open_high, unchecked = [], 0, 0
for k in range(1, n + 1):
    sent = os.path.join(run, 'gate-final-fixes-%d-attempt-0.prior.json' % (k + 1))
    sent = {x.get('fingerprint') for x in json.load(open(sent))} if k < n and os.path.exists(sent) else set()
    for x in json.load(open(os.path.join(run, 'final-open-%d.json' % k))):   # step 3 writes one each round
        r = x.get('ruling', 'no ruling')
        if x['fingerprint'] in sent:
            continue   # fixed and reviewed in round k+1
        applied = k == n and choice == 'apply' and r == 'fix'
        state = ('open' if unattended and x.get('category') == 'unreviewed' else   # no one chose to ship them
                 'applied, not reviewed' if applied else
                 'accepted risk' if r == 'accept' else 'covered' if r == 'covered' else 'open')
        # Unattended, a HIGH whose fix no one reviewed still blocks: the label says what was done, not that it passed.
        open_high += x.get('severity') == 'high' and (state == 'open' or unattended and applied)
        unchecked += state == 'applied, not reviewed'
        lines.append('- round %d `%s` [%s] %s: %s%s' % (k, x['fingerprint'], x.get('severity'), state,
                     x.get('description'), ' (%s)' % x['reason'] if x.get('reason') else ''))
fixed = sum(os.path.exists(os.path.join(run, 'gate-final-fixes-%d-attempt-0.base' % k)) for k in range(1, n + 1))
if not (fixed or lines):
    print('Final result: the final review verdict stands (nothing was fixed or open)')
    sys.exit(0)
result = 'REJECT' if open_high else ('PASS after %d fix round(s)' % fixed if fixed else 'PASS')
if unchecked:
    result += ' (%d applied fix(es) not reviewed)' % unchecked
if unattended:
    result += ' (unattended: no question asked)'
fr_path = os.path.join(run, 'final-result')
if os.path.isfile(fr_path) and open(fr_path, encoding='utf-8', errors='replace').readline().startswith('BLOCKED'):
    print('Final result: preserved existing BLOCKED status')
    sys.exit(0)
with open(os.path.join(run, 'final-fixes.md'), 'w', encoding='utf-8') as f:
    f.write('# Final review: %s\n\n%s\n' % (result, '\n'.join(lines) or '(nothing open)'))
open(fr_path, 'w').write(result + '\n')
print('Final result:', result)
PY
# Detect promise-audit staleness after Step 3c (including arbiter-applied edits) without mutating final-diff.*
if [ -f "$RUN_DIR/promise-audit.ran" ]; then
  STALE_STATE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record audit-stale "$RUN_DIR" --root "$PROJECT_ROOT" 2>/dev/null) || true
  printf '%s\n' "${STALE_STATE:-unknown}" > "$RUN_DIR/promise-audit.status" || exit 1
  [ "$STALE_STATE" = fresh ] || echo "Promise audit: STALE or unverified since Step 3a"
fi
```

If a final fix changes a selected external file, repeat the affected gate and Step 3b. Before accepting a final result, verify the external files once more using the original embedded review's verdict path. Stop on failure.

```bash
if [ "${NO_FINAL_REVIEW:-}" != "1" ]; then
  VERDICT_JSON="<Output JSON path captured from /duet-review's Step 6 summary>"
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-extra-paths verify "$RUN_DIR" "$(dirname "$VERDICT_JSON")/diff.patch" \
    || {
      echo "BLOCKED: external files changed after final review. Recover from $RUN_DIR" >&2
      if [ ! -e "$RUN_DIR/keep" ] && [ ! -L "$RUN_DIR/keep" ]; then
        (set -C; echo "Blocked external review. Keep until recovery is verified." > "$RUN_DIR/keep")
      fi
      echo "BLOCKED: external files changed after final review" > "$RUN_DIR/final-result"
      exit 1
    }
fi
```

## Step 4 — Plan reconciliation

Auto-fires at end of every run. Keep the plan file in sync with what
shipped, so `/kick-off` sees the right `status:` and the file records how
the work landed.

Keep the run's records first: a run dir in `$TMPDIR` does not last. Pass the plan's name (with the walk id, when there is one) and the final review's `verdict.json` (the `Output JSON:` path from Step 3b; leave it out when the final review did not run):

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record finish "$RUN_DIR" --root "${PROJECT_ROOT:-$(pwd)}" --base "${START_SHA:-}" >/dev/null 2>&1 || true
VERDICT_OUT="<Output JSON path, or leave this argument out>"
case "$VERDICT_OUT" in ''|'<'*'>') VERDICT_OUT="" ;; esac
if [ -n "$VERDICT_OUT" ]; then
  REVIEW_DIR="$(dirname "$VERDICT_OUT")"
  if [ -f "$REVIEW_DIR/duet-setup" ] || [ -f "$REVIEW_DIR/run-record.json" ]; then
    KEPT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-keep "$RUN_DIR" "<plan file name without .md>" --review-dir "$REVIEW_DIR" "$VERDICT_OUT") || KEPT=""
  else
    KEPT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-keep "$RUN_DIR" "<plan file name without .md>" "$VERDICT_OUT") || KEPT=""
  fi
else
  KEPT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-keep "$RUN_DIR" "<plan file name without .md>") || KEPT=""
fi
echo "Kept run records: ${KEPT:-none (not a koji project, or git does not ignore the folder; they stay in $RUN_DIR)}"
```

If a blocked run includes external files, give the owner the private `$RUN_DIR` path for recovery. Keep its `keep` marker until the owner verifies the recovered work and retires the run. The retained project summary excludes external snapshots.

Every link below cites `$KEPT` when it is not empty, else `$RUN_DIR`. Then reconcile the plan:

The run's verdict is `$RUN_DIR/final-result` when Step 3c (or a blocking gate) wrote one, else the final `/duet-review` verdict.

- **The run's verdict is PASS or PASS-WITH-NOTES**: run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --set-status "$PLAN_FILE" completed` (never edit `status: completed` directly — the helper enforces `walks:` and `pending-checks:`). If it exits 2, leave `status` unchanged and note the open checks in the blockquote. Then edit the plan to add `implemented: <today>`, `final-review: <verdict>`, and a top blockquote with the reviewer-pass tally (1 foundation gate + `N` post-foundation reviews) + verdict + `git log $START_SHA..HEAD`. Append `## Deviations from this plan` only if material drift happened — skip on a clean run.
- **The run's verdict is BLOCKED**: leave `status` alone (for a walk, call `--set-walk "$PLAN_FILE" <walk id> "BLOCKED"`). Add `executed: <today>`, `final-review: BLOCKED`. Top blockquote notes the blocking gate and links to `$KEPT/deferred-findings.md`, or to `$KEPT/final-result` when there is none.
- **The run's verdict is REJECT**: leave `status` alone (the implementation is
  not complete). Add `executed: <today>`, `final-review: <verdict>`. Top
  blockquote notes: stages executed but the review surfaced unresolved
  findings — see `$KEPT` (the kept `verdict.json`, `final-fixes.md`) for what's outstanding.
- **Step 3 skipped** (`NO_FINAL_REVIEW` set): leave `status` alone, add
  `executed: <today>` + `pending: review`. Blockquote: stages executed,
  review pending.

If `promise-audit.status` exists and its value differs from `fresh`, mark the audit as stale in the plan and Step 6. Treat its counts as historical only. Never describe it as a clean audit of the final files.

**Promise audit annotation** — whenever Step 3a ran (`$RUN_DIR/promise-audit.ran` exists) AND `PROMISE_AUDIT_GAPS` is above 0, append one line to the top blockquote (regardless of PASS / REJECT / pending status):

> Promise audit: `$PROMISE_AUDIT_GAPS` gaps in `$PROMISE_AUDIT_TOTAL` promises — see `$KEPT/promise-audit.json`

The line is informational, not a status change. A clean PASS with promise gaps still records `status: completed` — the gaps are documented as a known deviation, not a blocker (the user already saw them in Step 6 and chose to ship). When `PROMISE_AUDIT_GAPS` is `incomplete`, append `> Promise audit: incomplete — not counted as clean` instead. Skip the line when the audit didn't run or found zero gaps.

**Deferral annotation** — whenever `$RUN_DIR/deferred-findings.md` exists and is non-empty, append one line to the top blockquote (regardless of status):

> Deferred: `<N>` unresolved HIGH across `<M>` gate(s) — see `$KEPT/deferred-findings.md`

When `$RUN_DIR/final-fixes.md` exists, one more line: `> Final review fix round: <final-result> — see $KEPT/final-fixes.md`.

Same rule as the promise line: informational, **not a status change**. A clean final `/duet-review` PASS with deferrals still records `status: completed` — the final review is the authority on the cumulative diff (which still contains the deferred code), and the deferrals are documented known-deviations the user triages on return.

**A walk** (`$RUN_DIR/walk` exists): never set the plan-wide `status`, `implemented` or `final-review`. Record the verdict with `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --set-walk "$PLAN_FILE" <walk id> "<the verdict, or pending: review>"`: it derives `status` itself (completed only when every listed walk has a PASS or PASS-WITH-NOTES). Write the tally, verdict and the annotation lines above in one blockquote headed `> Walk <id> (<scope>):`, and on a re-run replace only that walk's blockquote.

On a re-run, replace any prior `/duet-impl` annotation. The edit lands in
the working tree; `/wrap` commits it.

## Step 5 — Conventions capture

Auto-fires at end of every run, **only when `$DOCS_PATH/CODEBASE_CONVENTIONS.md` exists**. Skip silently otherwise (the project predates the codebase-fit artifact, or was never `/koji-init`'d with it). Modeled on `/wrap` Step 2c: one consolidated proposal, one user decision, judgment-gated — never an auto-append.

The `codebase-fit` findings raised across this run's gate reviews and the final `/duet-review` are per-diff observations. Most are one-offs and belong nowhere but the gate report. A few encode a **reusable convention** — a rule the next session would otherwise re-derive or re-litigate. Only those earn a `CODEBASE_CONVENTIONS.md` entry.

1. Collect every `codebase-fit` finding from the run: the gate `findings-*.json` files in `$RUN_DIR`, plus the `codebase-fit` entries in the final `/duet-review`'s `verdict.json` — the `Output JSON:` path captured in Step 3. If `NO_FINAL_REVIEW` was set there is no `verdict.json`; use the gate findings alone.
2. Judge each: is it a *recurring, reusable* convention — would it apply beyond this diff — and is it **not already** recorded in `CODEBASE_CONVENTIONS.md` **or in any doc it lists under `sources:`**? Drop one-off nits, taste, and anything the hub or a linked source already covers.
3. If none survive, skip silently — no prompt.
4. For each surviving finding, decide its **home**: if it belongs in a project convention doc listed under `sources:` (e.g. a naming rule that fits `CONTRIBUTING.md`), it is a **suggestion for the user to add there** — koji never edits a source doc itself. Otherwise it is a **hub entry** for `CODEBASE_CONVENTIONS.md` under one of its three sections. Fire **one** `AskUserQuestion` listing every proposal — each tagged with its home (the `sources:` doc, or the hub section), the one-line rule, and the `file:line` exemplar it cites. The user may accept all, a subset, or decline. In an unattended run (`$RUN_DIR/unattended` exists), do not ask: print each proposal as a suggestion and add nothing.
5. On acceptance:
   - **Hub entries** — append under their section in `CODEBASE_CONVENTIONS.md`. If an entry cites a canonical exemplar file not yet in the doc's `covers:` frontmatter, add that file to `covers:` **in the same edit** — `covers:` must always equal the set of cited exemplar files. The edit lands in the working tree; `/wrap` commits it.
   - **Source-doc suggestions** — do **not** edit the source doc. Surface each as a one-line suggestion (e.g. *"consider adding to `CONTRIBUTING.md`: …"*) for the user to apply by hand.

This is the flywheel: `CODEBASE_CONVENTIONS.md` grows from what review actually caught, not from speculative upfront authoring.

## Step 6 — Report

Before printing, compute the code-delta ratio from the **final-review snapshot**. The add/delete counts come from `koji-diff-numstat <start-sha>`, which runs `koji-review-diff --numstat "$START_SHA"` (git diff without the memory notes) and sums the numeric add/delete columns (machine-readable, locale-independent, and immune to content lines that happen to begin with `--`). Step 3 writes those counts to `$RUN_DIR/final-diff.numstat` at the review point — BEFORE Step 4 reconciliation and Step 5 convention-doc edits — so the ratio reflects the reviewed code, not the later bookkeeping edits. Read from that snapshot when it exists; fall back to a fresh live `koji-diff-numstat "$START_SHA"` only when no snapshot was produced (e.g. `NO_FINAL_REVIEW` with the promise audit also skipped, so neither Step 3 path ran). Either way, capture the helper's exit via command substitution — process substitution would swallow it — so a numstat failure degrades the ratio visibly instead of silently:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-keepawake stop "$RUN_DIR/keepawake" || true   # run concluding — release keep-awake started in Step 2
if [ -s "$RUN_DIR/final-diff.numstat" ]; then           # -s not -f: an empty snapshot (Step-3 write failed; the `> file` redirect truncates even on helper error) falls through to the live fallback instead of reading a bogus "0 0"
  read -r ADDS DELS < "$RUN_DIR/final-diff.numstat"   # final-review snapshot (Step 3)
else
  # No snapshot (neither Step 3 path ran) — compute live now. Command
  # substitution preserves the helper's exit; process substitution would not.
  RATIO_RAW=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-diff-numstat "$START_SHA") \
    || echo 'WARN: code-delta ratio may be inaccurate (koji-diff-numstat failed)' >&2
  read -r ADDS DELS <<< "$RATIO_RAW"
fi
ADDS="${ADDS:-0}"; DELS="${DELS:-0}"   # guard empty reads so the arithmetic below is safe
if [ "$DELS" -gt 0 ]; then
  RATIO=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py -c "print(f'{$ADDS/$DELS:.1f}:1')")
elif [ "$ADDS" -gt 0 ]; then
  RATIO="∞:1"
else
  RATIO="0:0"
fi
```

Then the review lines, from each gate's last attempt: its record, its providers and its verdict (a gate from before 0.13.0 has an old verdict or none, so its record decides):

```bash
LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1   # the lead's own CLI: claude | codex | agy
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py - "$RUN_DIR" "$LEAD_CLI" <<'PY'
import collections, glob, json, os, re, sys
run, lead = sys.argv[1], sys.argv[2]
def load(name):
    try:
        return json.load(open(os.path.join(run, name)))
    except (OSError, ValueError):
        return None
last = {}   # gate id -> its last attempt, in walk order
backends = glob.glob(os.path.join(run, 'gate-*-attempt-*-backend.txt'))
for p in sorted(backends, key=lambda path: (os.stat(path).st_mtime_ns, path)):
    g, n = re.match(r'gate-(.+)-attempt-(\d+)-backend\.txt$', os.path.basename(p)).groups()
    last[g] = max(last.get(g, -1), int(n))
rev, alone, meds, total = [], [], [], {}
files = sorted(os.listdir(run))   # once, not once per gate
for g, n in last.items():
    a = 'gate-%s-attempt-%d' % (g, n)
    rec = open(os.path.join(run, a + '-backend.txt')).read().split() or ['?']
    who = []   # line 1 of each provider record: who answered, at what effort
    for f in files:
        m = re.match(r'(?:gate|codex)-%s-attempt-%d[-.](.*)\.provider$' % (re.escape(g), n), f)
        if m:
            tag = 'cross: ' if 'cross' in m.group(1) else 'consult: ' if 'consult' in m.group(1) else ''
            who.append(tag + ' '.join(open(os.path.join(run, f)).readline().split()[:2]))
    rev.append('%s=%s[%s]' % (g, rec[0] if rec[0].startswith('claude+codex-') else '+'.join(rec), ', '.join(who) or 'none'))
    v = load(a + '-verdict.json') or {}
    outside = set(v['reviewers']) - {lead, lead + '-b'} if 'yield' in v else rec[0] not in (   # an old verdict names slots, not families
        lead, 'codex-quota-substituted', 'codex-error-substituted', 'both:claude-only', 'claude+codex-unavailable')
    if not outside:
        alone.append(g)
    m = (v.get('medium') if v else load('findings-%s-attempt-%d.json' % (g, n))) or []
    if rec[0].startswith('claude+codex-'):   # a confirm: the lead's mediums are in its archive
        m += load('findings-%s-attempt-%d-%s.json' % (g, n, lead)) or []
    m = {'%s:%s:%s' % (f.get('file'), f.get('line'), f.get('category')): f.get('category') for f in m if f.get('severity') == 'medium'}
    if m:
        meds.append('%s: %d (%s)' % (g, len(m), ', '.join('%s ×%d' % c for c in collections.Counter(m.values()).items())))
for p in glob.glob(os.path.join(run, 'gate-*-attempt-*-verdict.json')):   # every gate review of the run
    v_obj = load(os.path.basename(p)) or {}
    y_map = v_obj.get('yield') or {}
    for fam, y in y_map.items():
        t = total.setdefault(fam, [0, 0, 0, 0])   # [raised, agreed, measured_reviews, total_reviews]
        t[0] += y['raised']
        t[1] += y['agreed']
        if y.get('measured', len(y_map) > 1):
            t[2] += 1
        t[3] += 1
print('Reviewers: ' + ' '.join(rev))
for p in sorted(glob.glob(os.path.join(run, '*.provider'))):
    print(''.join('  ' + line for line in open(p) if '⚠' in line), end='')
if alone:
    print('  Note: same-model review at %s — no outside family answered: the lead reviewed its own family\'s work, so the cross-model signal is missing.' % ', '.join(alone))
if total:
    def _fmt_y(f, t):
        r, a, m, n = t
        if m == 0:
            return '%s %d raised, agreement unmeasured in %d review(s)' % (f, r, n)
        if m < n:
            return '%s %d raised, %d agreed in %d/%d multi-family review(s)' % (f, r, a, m, n)
        return '%s %d raised, %d agreed in %d review(s)' % (f, r, a, n)
    print('Yield:     ' + ' · '.join(_fmt_y(f, total[f]) for f in ('claude', 'claude-b', 'agy', 'agy-b', 'codex', 'codex-b') if f in total))
if meds:
    print('Mediums:   ' + '; '.join(meds))
PY
echo "Attempts (gate #attempt: verdict · time · findings per family):"
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record attempts "$RUN_DIR" || true
```

Then print a markdown summary:

```
duet-impl: <PASS | REJECT: final-result when Step 3c wrote one, else the final review verdict>
Plan:      <plan-path>
Setup:     <koji-duet-setup summary of $RUN_DIR/duet-setup> [(claude effort fell back to inherit — agents not installed)]
Reviewers: <the block's Reviewers line, gate ids as gate names> → final: <the final review's families>
  ⚠ <the block's ⚠ lines and same-model caveat>
Yield:     <the block's Yield line> → final: <the final review's yield line>
Gates:     <gate-1> ✓ → <gate-2> ⚠deferred → <gate-3> ✓ (retries: 0, 2, 0)
Mediums:   <the block's Mediums line>
Code delta: +<ADDS> / −<DELS> (ratio <RATIO>)
Promise audit: <PROMISE_AUDIT_TOTAL> promises checked, <PROMISE_AUDIT_GAPS> gaps   (or: audit incomplete — not counted as clean)
  §<plan-location>: <promise> — no evidence in diff
  §<plan-location>: <promise> — no evidence in diff
Deferred: <N> unresolved high finding(s) — see <RUN_DIR>/deferred-findings.md
  Gate <g>: <file>:<line> [<cat>] <desc>  (why: <reason>[; guidance applied])
Final review: <verdict from /duet-review> [→ <final-result>, see <RUN_DIR>/final-fixes.md]
Run dir:   <RUN_DIR> (removed by the cleanup below once Kept holds its records)
Kept:      <the path in $RUN_DIR/kept-dir, when that file exists>
```

The `Promise audit:` line prints only when Step 3a ran (`$RUN_DIR/promise-audit.ran` exists). When the count block printed INCOMPLETE, print `Promise audit: audit incomplete — not counted as clean`, never a clean line. When zero gaps, print just the one-line summary; when ≥ 1 gap, indent one bulleted line per gap below it (read each gap's `promise` and `plan_location` from `$RUN_DIR/promise-audit.json`). Promise gaps are NOT a status change — they appear alongside the verdict so the user sees both signals and decides whether to ship as-is.

The `Code delta:` line is a meta-signal, not a status change. High ratios (≥ 5:1) are normal for substrate-shipping phases where "add the new path alongside the old one" is the intended pattern — pair it with the `/duet-review` deadcode findings to decide whether the additivity is a foundation play or a smell. A "cleanup" or "refactor" run producing a high ratio is worth a second look. Informational; do not adjust the verdict on the metric alone.

The `Deferred:` block prints only when `$RUN_DIR/deferred-findings.md` is non-empty (one indented line per unresolved HIGH, read from that file). Like promise gaps it is surfaced alongside the verdict, not folded into it — the user triages all deferrals at once on return. Annotate each deferred gate on the `Gates:` line with `⚠deferred`.

The `Setup:` line is `koji-duet-setup summary` of `$RUN_DIR/duet-setup`, with the bracketed note when `$RUN_DIR/claude-effort-fallback` exists. A record prints as it is, an old one too (`codex`, `both:codex-only`); its brackets name who answered each leg, cross leg and consult. Repeat any `⚠ working tree changed …` line that fired during a lead-leg gate, and any `⚠ gate …: the working tree changed while the gate was under review` line. The `Yield:` and `Mediums:` lines print only when the block printed them; mediums are informational, and the run dir is kept, so each gate's verdict file is there to read.

Last, clear the run's leftovers. `finish` prints one line, the report's last:

```bash
# The run dir goes only when koji-run-keep copied every record (kept-dir); else it stays, named in the line.
VJ="<Output JSON path captured from /duet-review's Step 6 summary; empty under NO_FINAL_REVIEW>"
REVIEW_DIR=""; case "$VJ" in ""|"<"*) ;; *) REVIEW_DIR=$(dirname "$VJ") ;; esac
LEFT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-slices left "$RUN_DIR") || LEFT="(koji-slices cannot tell)"
[ -z "$LEFT" ] || { : > "$RUN_DIR/keep"; printf '⚠ Built ahead and not landed, so the run folder stays:\n%s\n' "$LEFT"; }
if [ -f "$RUN_DIR/kept-dir" ]; then
  : > "$RUN_DIR/koji-done"
  if [ -n "$REVIEW_DIR" ] && [ -d "$REVIEW_DIR" ]; then : > "$REVIEW_DIR/koji-done"; fi
fi
# What finish would remove: a build path the list shows that you made and forgot to mark -> mark it, then finish.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scratch finish --list "$RUN_DIR" ${REVIEW_DIR:+"$REVIEW_DIR"} || true
```

Read the list. If a build path you made is missing, run `koji-scratch mark "$RUN_DIR" <path>` for it. Then:

```bash
# Fresh shell: re-substitute RUN_DIR and VJ as above.
VJ="<same path as above>"
REVIEW_DIR=""; case "$VJ" in ""|"<"*) ;; *) REVIEW_DIR=$(dirname "$VJ") ;; esac
if [ -n "$REVIEW_DIR" ]; then "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scratch finish "$RUN_DIR" "$REVIEW_DIR" || true
else "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scratch finish "$RUN_DIR" || true; fi
```

## Failure modes

| Symptom | Cause | Mitigation |
|---|---|---|
| The outside voice at a gate hangs | A provider CLI stalled | `koji-timeout` ends each attempt at its deadline, or up to one deadline later while the reviewer still writes. Then the wrapper tries the next provider, and skips the one that timed out for the rest of the run. A pinned leg (both outside voices, or one named provider) has no next provider and is never skipped. The leg's record (`gate-<gate>-attempt-<n>-<leg>.provider`) says who was tried; each attempt's raw reply and stderr sit next to it as `….provider.<n>.<provider>.out` / `.err`; codex's running transcript is in `….<n>.codex.events` (its JSONL events, written as it works) and its raw stderr in `….<n>.codex.stderr` |
| The outside voice exits 124 at a gate | Gate diff too large, or the effort exceeded the 30-min wall (each provider in the order gets its own) | Pick `high` in the duet setup, a smaller retry budget (`RETRIES=0`, faster fail), smaller gate scopes |
| Outside-voice quota/rate-limit (or ERROR/TIMEOUT/EMPTY) at gates 1..N-1 | Every provider in `outside_order` hit its limit mid-run, or failed to start / reply | `koji-codex-classify` returns a non-`OK` state (never `[]` for quota); the leg writes `.unavailable`. The families that answered decide (the verdict's `unavailable` names the rest); with none, a record without Claude is re-reviewed at once by a fresh-context Claude (`codex-*-substituted`), and a `claude-then-codex` confirm passes on the Claude verdict (`claude+codex-unavailable`). The next gate tries the outside voice again. Never a silent PASS, never a wait |
| Deferral reason `reviewer unavailable`, or `reviewer unavailable — merge` | No family answered at one attempt (a substitute failed too), or the synthesizer produced no verdict | Recorded deferral; the walk proceeds; the final `/duet-review` re-examines the code. Inspect the attempt's `-<leg>.raw` / `-$LEAD_CLI.txt` files in the run dir |
| Outside-voice quota at the final gate (embedded `/duet-review`) | Same, at the cross-model review | That skill's own back-off: `QUOTA_BACKOFF`s × `QUOTA_MAX_WAITS`, auto-resuming; cap → its degraded banner. The final gate is never substituted |
| Lead-leg gate reviewer returns prose / no array | Prompt drift on the substitute or own-family reviewer | Retry once with the format reminder; a second failure makes the leg unavailable — the other families decide, or the gate defers (`reviewer unavailable`) and the walk proceeds. Never `[]`, never `koji-codex-classify` on the lead's output |
| `⚠ working tree changed while a read-only reviewer was in flight` | Lead-leg reviewer edited despite the read-only clause, or the user kept working | Unattributed by design. `git status`; if the reviewer edited, discard its edits and re-run the gate |
| `⚠ gate …: the working tree changed while the gate was under review` (or `… was not recorded`) | The tree object or HEAD at PASS differs from the attempt's `.tree` record (2c froze it): a reviewer with shell access (agy runs in bypass mode) edited, the user kept working — or 2c could not freeze the tree, so there is no record | Not a PASS. The next attempt re-reviews a fresh diff with no fixes applied; at the attempt cap, deferral `tree changed during review` / `reviewed tree not recorded`. `git status` shows what moved |
| `koji-duet-backend` exits 3: `duet setup file missing/invalid … run state lost` | `$RUN_DIR/duet-setup` is gone or unreadable — the run dir was cleaned, or a block ran with the wrong `RUN_DIR` substituted | Re-substitute `RUN_DIR`. If the file is truly gone, `koji-run-record gate-setup` with the recorded tuple restores it; without a record, resume with `FROM_GATE` on a fresh run — the helper never defaults to the outside voice on a lost file, since that would silently weaken a `both` / `claude-then-codex` walk |
| `ERROR: confirm re-entry without the attempt's diff/prompt/validated lead archive` | A `claude+codex-confirm` record survived but the attempt's snapshot files did not | Run state lost for that attempt: delete the record file and re-run the gate (`FROM_GATE`) so the attempt starts clean with the lead |
| `⚠ koji-reviewer-<x> not installed` | The reviewer agent definitions were never linked (koji upgraded without re-running `setup`, or the session predates the install) | Lead legs ran on `general-purpose` at inherited effort (Agent calls, under Claude Code); the Step 6 `Setup:` line says so. Run `setup`, restart the session |
| `BLOCKED: the final review passed, but the tree is not the one it was given` | The tree moved between Step 3b's freeze and the passing verdict: the embedded `/duet-review` was not bound to it (`EMBEDDED` unset), or a change slipped past its latch | Re-run Step 3b on the tree as it is now; never proceed on that verdict |
| Gate unresolved after retries + consult | Genuine hard finding | Default gate: recorded to `$RUN_DIR/deferred-findings.md`, walk proceeds (never blocks); deferred code stays in the cumulative diff so the end-of-run `/duet-review` re-examines it. Explicit `<!-- gate: NAME blocking -->`: attended asks 1 question (fix via `koji-loop grant`, override & defer, or stop `BLOCKED`); unattended writes `BLOCKED`, skips Step 3, and exits cleanly through Steps 4 & 6 |
| Implementer-applied fix doesn't compile | Suggested_fix.details was wrong for the actual context | Counts as a retry attempt; the next gate review will flag the new issue. Up to budget |
| Stuck on a "scope" finding (the reviewer says work overshoots phase) | Plan was ambiguous, or implementer interpreted broadly | Consult round usually resolves; if not, record a deferral and proceed |
| Promise audit (Step 3a) times out, returns prose, or emits unparseable JSON | Auditor agent drift, or transient model issue | Write no `promise-audit.json`, log `WARN: promise audit returned no parseable JSON …`, proceed to Step 3b; the report says `audit incomplete`. Audit is a guardrail, not a gate — `/duet-review` still runs |
| Promise audit reports gaps but `/duet-review` PASSes | Reviewers didn't share the audit's specific-contract checklist (the failure mode this audit exists for) | Gaps appear in Step 6 summary and Step 4 reconciliation blockquote. User decides to fix or accept as known deviation |
| `$DOCS_PATH` not set | `/koji-init` never run | Same as `/wrap` |

## Related

- Autonomy principle: [../references/agent-autonomy.md](../references/agent-autonomy.md)
- Duet setup and reviewer backend (the tuple; strategies; substitution rule; slot rule; read-only clause): [../references/reviewer-backend.md](../references/reviewer-backend.md)
- Gate review prompt: [references/gate-review-prompt.md](references/gate-review-prompt.md)
- Promise audit prompt: [references/promise-audit-prompt.md](references/promise-audit-prompt.md)
- Upstream producer: `/duet-plan` saves the plan files `/duet-impl` consumes
- End-of-run pass: `/duet-review` provides the 2-reviewer adversarial verdict
