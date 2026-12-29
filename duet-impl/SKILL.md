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

After the last segment (it has no gate of its own), stage everything once. The audit, the line counts and the final review then read the same files, new ones included:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final left "$RUN_DIR"
```

Under `NO_FINAL_REVIEW` go on with Step 4: 3a, 3b and 3c do not run.

### Step 3a — Promise audit

An auditor looks for every explicit promise of the locked plan in the cumulative diff. It is a guardrail, not a gate: a failed audit never blocks 3b.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final audit "$RUN_DIR"
```

Unless the step printed *Skipping*, start the auditor: a fresh subagent of your own family (`koji-lead-exec` under a Codex or agy lead). Call the `Agent` tool with `subagent_type: general-purpose` (an auditor is no `koji-reviewer-*`), `description: Duet-impl promise audit`, `prompt`: the text of `$RUN_DIR/promise-audit.prompt`, and `run_in_background: true`. Tell the user: *"Promise audit: auditor reading plan + cumulative diff in the background."* Then return control.

When it answers, write its JSON array to `$RUN_DIR/promise-audit.json` with the Write tool; `[]` is a valid result. With no parseable array (a timeout, prose), write **no** file and say `WARN: promise audit returned no parseable JSON — the audit is incomplete, not clean. Run continues.` Then count:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final audit-count "$RUN_DIR"
```

### Step 3b — Final /duet-review

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final bind "$RUN_DIR"
```

It freezes the tree, runs the checks of `gate_checks` on it, and prints the words for the review.

**Invoke the real `/duet-review` skill — do not hand-roll it.** Use the **Skill tool** (`skill: duet-review`, pre-approved in `allowed-tools`) with the words that the step printed: *"parent run: `<RUN_DIR>`"*. That skill takes everything from this run's folder: the scope, the final setup, the known issues, the rules, the outside files, the excluded families and the quota wait. Add nothing about depth or reviewers: the recorded setup decides. A review rebuilt from memory with `Agent` and `Bash` loses the fan-out and the cross-review, and the next step refuses it.

### Step 3b-gate — Verify the embedded review actually ran its cross-review

When `/duet-review` has ended:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final verify "$RUN_DIR"
```

It stops on a review that skipped its synthesizer or its cross-review, that read another tree, or that passed a tree which has moved since. Then **invoke `Skill(duet-review)` again** as in 3b (after `bind`, when the tree moved) and let it run to a finished verdict. Never go on to Step 4 or 5 with a refused one.

### Step 3c — One fix round, then the arbiter and the owner

The final review ends here, by rule: **one fix round, one review of the fixes, then the owner decides.** Another round runs only when the owner picks it. An unattended run takes one, for the arbiter's `fix` rulings only, so that no fix ships unreviewed.

**1. Prepare the round.**

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final fix-round "$RUN_DIR"
```

**2. Fix, then review the fixes once.** When the step printed findings to fix, apply each one in the file it names with the Edit tool (its `suggested_fix.details`, or the arbiter's `fix`); one marked `ALREADY FIXED` is there for the reviewers. Then run 2c and 2d once: the step made `final fixes <N>` the current gate. It gets one review, then the consult and a deferral, never a retry. Then come back here.

**3. Open findings.** To send a LOW finding to the arbiter too, first list its fingerprints, one per line, in `$RUN_DIR/final-lows-<N>.txt`.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final open "$RUN_DIR"
```

**4. The arbiter** (only with open findings). Optionally write the owner's intent and your decisions to `$RUN_DIR/arbiter-note.md`. Run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-arbiter "$RUN_DIR" "$N" "$PROJECT_ROOT"` in the background. It builds the [prompt](references/arbiter-prompt.md) and reads the gate setup. On exit 1, do what its STOP text says and do not continue.

- `lead` → **Call the `Agent` tool** in a **fresh Agent context, never a fork** (other leads use `koji-lead-exec`). Follow 2c's lead leg with the printed effort, model and prompt. Write `$RUN_DIR/arbiter-$N.json.tmp`, validate with `koji-duet-findings-check --arbiter`, then rename to `arbiter-$N.json`. Retry a malformed reply once.
- `rulings` → the selected outside CLI already wrote a validated array. Never substitute another reviewer. Stop on exit 78 or 79. Exit 75 or two malformed replies leave no rulings.

The arbiter only recommends.

**5. The owner decides.**

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final rulings "$RUN_DIR"
```

Unless it printed *Unattended run*, ask once with `AskUserQuestion`: *"The final review's fix round is done: <K> finding(s) are open. The arbiter's rulings are below. How do you want to finish?"*, with the printed table in the body. Put "(Recommended)" on the option it names. Options:

1. **"Apply the fix rulings and finish"**: run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final-bound "$RUN_DIR" before-apply` in the project root and stop if it fails. Then apply each `fix` ruling's change with the Edit tool, with no further review, then record `apply`.
2. **"One more fix round"**: `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop next "$RUN_DIR" final`, then go back to 1.
3. **"Finish as is"**: record `as-is`.

With no open finding, record `as-is` too. It writes `final-fixes.md` (every round's outcome) and `final-result`, which Steps 4 and 6 read:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final record "$RUN_DIR" <apply|as-is>
```

If a final fix changed a selected external file, repeat the affected gate and Step 3b. Before you accept the result, compare the external files once more, and stop when it fails:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final verify-extra "$RUN_DIR"
```

## Step 4 — Plan reconciliation

Runs at the end of every run, so that `/kick-off` sees the right `status:` and the plan records how the work landed. Keep the run's records first: a folder in `$TMPDIR` does not last.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final keep "$RUN_DIR"
```

Every link below cites the folder that it printed (`$KEPT`), else `$RUN_DIR`. If a blocked run includes external files, give the owner the private `$RUN_DIR` path for recovery: the kept records exclude external snapshots. Its `keep` marker stays until the owner has verified the recovered work.

The run's verdict is `$RUN_DIR/final-result` when Step 3c (or a blocking gate) wrote one, else the final `/duet-review` verdict.

- **PASS or PASS-WITH-NOTES**: run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --set-status "$PLAN_FILE" completed`; never write that status by hand, because the helper checks `walks:` and `pending-checks:`. On exit 2, leave `status` and name the open checks in the blockquote. Then add `implemented: <today>`, `final-review: <verdict>`, and a top blockquote: the number of reviewer passes, the verdict and `git log $START_SHA..HEAD`. Add `## Deviations from this plan` only after material drift.
- **BLOCKED**: leave `status`. Add `executed: <today>`, `final-review: BLOCKED`. The blockquote names the blocking gate and links to `$KEPT/deferred-findings.md`, or to `$KEPT/final-result` when there is none.
- **REJECT**: leave `status`. Add `executed: <today>`, `final-review: <verdict>`. The blockquote says that the stages ran and what is open: see `$KEPT` (`verdict.json`, `final-fixes.md`).
- **`NO_FINAL_REVIEW`**: leave `status`. Add `executed: <today>` and `pending: review`.

Under any verdict, add these lines to the blockquote when they apply. They inform and change no status: the final review decides about the cumulative diff, which still holds deferred code.

- Step 3a found gaps: `> Promise audit: <gaps> gaps in <total> promises — see $KEPT/promise-audit.json`. It was incomplete: `> Promise audit: incomplete — not counted as clean`. When `$RUN_DIR/promise-audit.status` exists and is not `fresh`, call the audit stale, here and in Step 6: its counts describe older files.
- `$RUN_DIR/deferred-findings.md` is not empty: `> Deferred: <N> unresolved HIGH across <M> gate(s) — see $KEPT/deferred-findings.md`.
- `$RUN_DIR/final-fixes.md` exists: `> Final review fix round: <final-result> — see $KEPT/final-fixes.md`.

**A walk** (`$RUN_DIR/walk` exists): never set the plan-wide `status`, `implemented` or `final-review`. Record the verdict (also `BLOCKED`, or `pending: review`) with `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --set-walk "$PLAN_FILE" <walk id> "<the verdict>"`: it derives `status` itself. Write the blockquote under `> Walk <id> (<scope>):`.

On a re-run, replace the earlier `/duet-impl` annotation (of this walk only). `/wrap` commits the edit.

## Step 5 — Conventions capture

Runs at the end of every run, **only when `$DOCS_PATH/CODEBASE_CONVENTIONS.md` exists**; else skip it silently. Most `codebase-fit` findings are one-offs. Only a rule that the next session would otherwise derive again earns an entry.

1. Collect the `codebase-fit` findings: the gates' `findings-*.json` in `$RUN_DIR`, and those in the final review's `verdict.json` (its folder is the text of `$RUN_DIR/review-dir`).
2. Keep one only if it is reusable beyond this diff and **not already** in `CODEBASE_CONVENTIONS.md` or in a doc under its `sources:`. None left: skip silently.
3. Give each a **home**: a doc under `sources:` (e.g. a naming rule that fits `CONTRIBUTING.md`) → a **suggestion**, because koji never edits a source doc; else a **hub entry** under one of the three sections. Ask once with `AskUserQuestion`: each proposal with its home, the one-line rule and the `file:line` it cites. The user may accept all, some or none. In an unattended run (`$RUN_DIR/unattended`), do not ask: print the proposals and add nothing.
4. Append the accepted hub entries. If one cites an exemplar file that is not in the doc's `covers:`, add the file there **in the same edit**: `covers:` always equals the set of cited files. Print each accepted suggestion as one line for the user to apply.

## Step 6 — Report

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final report "$RUN_DIR"
```

It ends the keep-awake and prints the code delta of the reviewed tree, the audit line, the review lines from each gate's last attempt, and the attempts. Then print a markdown summary:

```
duet-impl: <PASS | REJECT: final-result when Step 3c wrote one, else the final review verdict>
Plan:      <plan-path>
Setup:     <koji-duet-setup summary of $RUN_DIR/duet-setup> [(claude effort fell back to inherit — agents not installed)]
Reviewers: <the step's Reviewers line, gate ids as gate names> → final: <the final review's families>
  ⚠ <the step's ⚠ lines and same-model caveat>
Yield:     <the step's Yield line> → final: <the final review's yield line>
Gates:     <gate-1> ✓ → <gate-2> ⚠deferred → <gate-3> ✓ (retries: 0, 2, 0)
Mediums:   <the step's Mediums line>
Code delta: <the step's line>
Promise audit: <the step's line>
  §<plan-location>: <promise> — no evidence in diff
Deferred: <N> unresolved high finding(s) — see <RUN_DIR>/deferred-findings.md
  Gate <g>: <file>:<line> [<cat>] <desc>  (why: <reason>[; guidance applied])
Final review: <verdict from /duet-review> [→ <final-result>, see <RUN_DIR>/final-fixes.md]
Run dir:   <RUN_DIR> (removed by the cleanup below once Kept holds its records)
Kept:      <the path in $RUN_DIR/kept-dir, when that file exists>
```

- A line without a source is left out: `Yield:`, `Mediums:` and `Promise audit:` when the step did not print them, `Deferred:` when `deferred-findings.md` is empty or missing.
- `Setup:` has the bracketed note when `$RUN_DIR/claude-effort-fallback` exists.
- Under `Promise audit:`, one line for each gap in `$RUN_DIR/promise-audit.json` (its `promise` and `plan_location`). Gaps and deferrals stand next to the verdict and never change it: the user decides.
- `Code delta:` informs too. 5:1 or more is normal when a phase adds a new path next to the old one; in a cleanup or a refactor it is worth a second look, with the review's deadcode findings.
- Repeat each `⚠ working tree changed …` and `⚠ gate …: the working tree changed while the gate was under review` line of the run.

Last, clear the run's leftovers. List them first, and mark a build path that you made and the list lacks:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final cleanup-list "$RUN_DIR"
```

Then remove them. The step prints one line, the report's last:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-final cleanup "$RUN_DIR"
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
| `BLOCKED: the final review passed, but the tree is not the one it was given` | The tree moved between Step 3b's freeze and the passing verdict | Re-run Step 3b on the tree as it is now; never proceed on that verdict |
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
