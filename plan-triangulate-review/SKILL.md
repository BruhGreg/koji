---
name: plan-triangulate-review
description: "Autonomous, lean, cross-model hardening of a LOCKED plan: drives gstack's /plan-eng-review inline, and for each genuinely contentious finding runs a lead + outside-voice (agy, codex or claude, never your own family) vote on one proposed resolution that auto-locks on consensus. One end-of-run erratum ratifies — and nothing is written until it does. Invocation requires the 'triangulate-review' intent (distinct from bare /triangulate). Requires gstack AND an outside voice (agy, codex or claude)."
user-invocable: true
disable-model-invocation: false
allowed-tools:
  - Bash
  - Read
  - Write
  - Edit
  - Agent
  - AskUserQuestion
  - WebSearch
  - WebFetch
  - TaskCreate
  - TaskUpdate
  - Skill(plan-eng-review)
---

# /plan-triangulate-review

> Follows the [agent-autonomy principle](../references/agent-autonomy.md): agents resolve technical questions together; users see prompts only for cost safety, deadlocks, and the final ratification.

Run an **autonomous, lean, cross-model hardening pass** over a locked plan. This skill drives gstack's `/plan-eng-review` **inline** (you become its reviewer), and for each finding it **triages** — most findings it resolves solo by reading the cited source; only the genuinely contentious ones get a **lead + outside-voice vote on a single proposed resolution** that **`consensus (both AGREE) auto-locks`**. At the end, ONE ratification prompt (the *erratum*) surfaces the decisions — and **`nothing is written to the plan until you ratify`**.

It is the first-class home for the hand-driven loop koji ran ad-hoc — made reproducible and drift-guarded. It is **not** a fan-out: the reference run hardened a locked ADR in **4 model calls across 2 findings**. If a run is spawning tens of agents, the triage discipline has broken.

## When to invoke

Use when the user types `/plan-triangulate-review`, says "plan-triangulate-review `<plan>`", "triangulate-review this plan", "harden this plan with cross-model review", or similar — the **"triangulate-review" intent is required** (the same way the duet family requires the `duet` keyword). Do NOT route a bare "triangulate" here (that's `/triangulate`, the multi-side debate) or a generic "review this plan" (that's gstack `/plan-eng-review`). This is a deliberate, **cost-guarded** entry: it is model-invocable for a clearly-intended request like the one above, but **never auto-trigger it on a plan just because one exists** — it spends real model calls.

Operates on a **locked** plan (e.g. one `/duet-plan` produced, or any structured plan/ADR). The plan's substeps are **not** relitigated — this pass *hardens* the decisions already made, additively.

## Dependencies & startup

**gstack AND an outside voice (agy, codex or claude — never your own family) are REQUIRED.**
- **gstack** supplies the review lens — the eng-manager cognitive patterns and the Architecture / Code-Quality / Test / Performance sections of `/plan-eng-review`. **eng-only at v1**: `/plan-devex-review` is dimension-*scoring*, not finding-by-finding; `/plan-ceo-review` and `/plan-design-review` are holistic — skip all three.
- **The outside voice** — agy, then codex, then claude; one is enough — is the second voice in every debate. Auto-locking on a single model's vote is meaningless, so without an outside voice there is no honest cross-model consensus — it is a hard dependency, not a degrade. (Not the same thing as gstack's **Outside Voice** red-team in Step 4, which is a fresh agent challenging the finished plan.)

## Preamble

```bash
# Hard dependencies, probed FIRST — before keepawake, so a missing-dep exit never
# leaks a caffeinate. Both are clean exits (a missing dependency is not an error).
if [ ! -f "$HOME/.claude/skills/gstack/plan-eng-review/SKILL.md" ]; then
  echo "plan-triangulate-review needs gstack's /plan-eng-review (the review lens it hardens). Install gstack, then re-run."
  exit 0
fi
if ! "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-exec --available >/dev/null 2>&1; then
  LEAD_FAM=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead family 2>/dev/null) || LEAD_FAM=unknown
  if [ "$LEAD_FAM" = unknown ]; then   # an agy lead names no model until it declares one
    echo "plan-triangulate-review cannot tell which model leads this session, so it cannot pick an outside voice from a different family."
    echo "Declare the lead's model once per conversation, then re-run: \"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/bin/koji-lead set gemini|claude|gpt (or your model id)."
    echo "No outside process started. Do not substitute a reviewer of your own family."
    exit 0
  fi
  echo "plan-triangulate-review needs an outside voice on PATH — agy, codex or claude, never your own family (the second voice in every debate)."
  echo "Without one there is no cross-model consensus to auto-lock on. Install one, then re-run."
  exit 0
fi

source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-update-check
# Outside-voice preflight: refuses to run when THIS session is itself inside
# another agent's harness (codex or agy — an outside voice cannot be the same
# model), prints the outside-voice order, and warns on a known-bad codex CLI.
# Exit 78 = dispatch refused. It must STOP THE RUN, not just this block.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-preflight || exit $?
echo "=== koji plan-triangulate-review ==="
echo "Project: $PROJECT_NAME"
```

**If the preamble exits 78 — dispatch refused.** Its message says why. If it asks for the lead's family (an agy lead), run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead set <your model id>` once, then run the preamble again. Otherwise this shell belongs to a review koji started: stop the run and report *"outside review unavailable: <the message>; no outside process started. Missing coverage."* **Never substitute a fresh-context reviewer of the lead's own family** — the quota-substitution rule does not apply here. A failed Bash block does not halt the agent; stopping is your job.

## Arguments / plan resolution

The plan path comes from the user's invocation (intent, not flags):

| User said | How to resolve |
|---|---|
| `plan-triangulate-review plans/adr-015.md` | direct path |
| `plan-triangulate-review the port-shape plan` | glob `$PLANS_DIR/*port-shape*.md`; 1 match → use; multiple → AskUserQuestion to pick |
| `plan-triangulate-review` (no plan) | AskUserQuestion to pick from `$PLANS_DIR/*.md` |

**Outside-voice effort: default xhigh, opt down by saying so** (same rule as `/triangulate` and `/duet-review`). Drop to `high` only on an explicit lighter-effort signal. Your own voice inherits the session's effort.

---

## Step 1 — Cost guard (the FIRST of only ~3 prompts)

Before any model spend or keep-awake, show a one-time estimate and get one opt-in (a legitimate **cost-safety** prompt under [agent-autonomy.md](../references/agent-autonomy.md)). The finding count is unknowable until the review runs, so the estimate is a **ceiling** — say so honestly:

> Hardening `<plan>` with `/plan-eng-review` + per-finding lead↔outside-voice (agy, codex or claude, never your own family) debate.
> Up to ~`F` findings × 2 voices × ≤3 rounds at `<xhigh|high>` — but **most findings resolve by reading source with zero model calls; only genuinely contentious ones spend.** The outside voice runs serial (~up to 30 min per provider, worst case). Reference run: 4 calls / 2 findings.

`AskUserQuestion` — options: **Proceed (recommended)** / **Lighter (outside voice `high`)** (`EFFORT=high TIMEOUT=900` in Step 2) / **Include Outside-Voice red-team** (+1 fresh agent; default OFF for leanness; see Step 4) / **Cancel** (`exit 0`; nothing spawned).

## Step 2 — Start the review (keep-awake, run dir, then drive plan-eng-review inline)

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-votes start
```

It prints `RUN_DIR=<folder>` and keeps the machine awake until Step 8. Put `EFFORT`, `TIMEOUT` or `KEEP=1` (keep the run folder) in front of the command, on the same line. Every later step takes that folder (write it in for `$RUN_DIR`): **do what it prints.** Exit 78 or 79 of any step stops the run: no cross-model vote is possible, so record no vote, and never put a reviewer of your own family in its place.

Keep these running counters in your head for the report + log: **`TRIAGED`** (every finding surfaced, any bucket), **`DEBATED`** (went to a vote), **`STILL_SPLIT`** (hit the round cap), **`UNRESOLVED`** (still-splits you left open at escalation — usually 0, since escalation resolves them).

**Create the progress task list** (when `TaskCreate` is available) — `TaskCreate` one task per review section (Architecture / Code-Quality / Tests / Performance) + a final "Erratum + ratification" task; keep it current as you walk.

**Then invoke `/plan-eng-review` via the Skill tool and run its review SECTIONS inline.** The contract:

- **You ARE the agent running `/plan-eng-review`.** You execute its review sections in this context and see every finding it surfaces.
- **koji owns the write-back, not gstack's plan-mode end-flow.** This skill does **not** enter plan mode. So you use plan-eng-review's *review sections* (the lens + findings + Outside Voice) but you do **not** run its host-plan-file detection, its `## GSTACK REVIEW REPORT` write, or its ExitPlanMode gate — koji's erratum (Step 7) is the in-plan artifact, and koji logs the pass explicitly (Step 7b). Driving inline does NOT auto-log for you.
- **Adopt spawned-session behavior for ceremony.** Auto-pick the recommended option for plan-eng-review's routing/telemetry/preamble prompts; skip its non-review ceremony. Do **NOT** set `OPENCLAW_SESSION` (it would also gag the ratification AUQ, which this skill owns).
- **Step-0 Scope Challenge is an input to triage, not a prompt.** The plan is locked; record its observations as context and proceed (gstack's own rule: once scope is agreed, commit fully).

## Step 3 — Per finding: triage, then debate only the contentious ones

**Stream per finding** — handle each finding as it surfaces; never gather all findings up front (later findings are adaptive; the Outside Voice spawns new ones). For each, **TRIAGE** into exactly one of:

- **refute-solo** — you can show it's wrong by reading the cited source (Read tool). Record the refutation; no debate, no model call.
- **record-solo** — clearly correct and uncontentious. Record acceptance; no debate, no model call.
- **debate** — genuinely contentious: you cannot settle it by reading source, or it would *flip a locked decision*. Only these go to Step 3a.

Count every finding you triage in **`TRIAGED`** (any bucket) — it feeds the review log's `issues_found`. **`Debate is the exception, not the default`.** Most findings resolve refute-solo or record-solo. If you are debating most findings, the triage discipline this skill exists to enforce has broken.

**Do not fire plan-eng-review's per-section AskUserQuestion for a finding.** The triage + (maybe) debate + the single end-of-run ratification (Step 6) is the one user gate — see "Autonomy reconciliation" below; this override is deliberate.

### Step 3a — The debate (you + outside voice vote on ONE proposed resolution)

A debate is a vote on a **single proposed resolution**, not an open-ended "what do you think." This is load-bearing: without a shared proposition, two voices can both say "AGREE" while meaning *different* fixes. So FIRST commit to the **proposed resolution** you'd lock (from your triage read), then ask both voices to vote on exactly that.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-votes open "$RUN_DIR"
```

Write the text of this finding to the file that it names, with the Write tool. The **big-picture lens** is in it **from finding #1** (derive the downstream phases by reading the plan's roadmap):

```
FINDING: <plan-eng-review's finding>
OPTIONS: <the finding's options, if any>
PROPOSED RESOLUTION: <the ONE specific call being voted on>

BIG-PICTURE LENS: this plan ships in phases. Downstream phases (from the plan):
- <Phase name> — <what it changes>
- <…enumerate the named downstream phases…>
Does any downstream phase ABSORB this decision (make it moot) or FLIP it (force a
different shape)? Address this explicitly in your reasoning.
```

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-votes ask "$RUN_DIR"
```

It makes both prompts from that text (it adds the vote itself: the reasoning, then one `VERDICT:` line) and prints the two calls. Start both in the background, before you return control:

- **`lead: agent …`** (your own voice, under Claude Code) → the `Agent` tool, `run_in_background: true`, `general-purpose`, `prompt`: `Read <the printed prompt file>: it is your whole task.` When it returns, **you** write its full output to the printed file with the Write tool. If it failed, start it once more; if it fails again, write `VERDICT: DISAGREE` and `(the lead's vote failed, not a real vote)` there.
- **every other line** → the printed command, with `run_in_background: true`:

  ```bash
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-votes call "$RUN_DIR" outside
  ```

  Under a Codex or agy lead your own vote is `call "$RUN_DIR" lead`: start both in one shell call, `wait` for them there, and go on with `tally` at once ([agent-leads.md](../references/agent-leads.md)).

A vote that timed out, failed or has no `VERDICT:` line is kept as `DISAGREE`: a half-finished "AGREE" can never lock.

### Step 3b — Consensus, rounds, the cap

After each notification:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-votes tally "$RUN_DIR"
```

It says which vote is still out, or who voted and the result: `LOCKED`, `SPLIT` or `STILL SPLIT`.

- **`consensus (both AGREE) auto-locks`** the proposed resolution — no per-finding prompt. Record the locked decision + any concession (who conceded, on what evidence). `DEBATED=$((DEBATED+1))`.
- **`hard round cap = 3`** — no user-extendable hatch (unlike lone `/triangulate`). Most findings settle in round 1.
- **`SPLIT` → round 2/3**: `koji-plan-votes again "$RUN_DIR"`, as `tally` prints it. Refine the proposed resolution in the file that it names, if the dissent warrants it, then `ask` again. The step gives each voice both votes of the last round and the close that produces clean concessions: prove your position with a concrete scenario, concede now and say so plainly, or propose a new test that decides it.
- **Still split at the cap** → `STILL_SPLIT=$((STILL_SPLIT+1))`; escalate (a permitted AUQ): present both positions + the crux; the user picks. **If no AskUserQuestion is callable here** (headless host), do not auto-pick — this is BLOCKED exactly like Step 6's no-AUQ path: write nothing, log nothing, go to Step 8. The user's pick *resolves* the finding (not unresolved); only bump `UNRESOLVED` if they explicitly leave it open.

Then return to plan-eng-review's next finding.

## Step 4 — Outside-Voice red-team (optional; only if opted in at Step 1)

`/plan-eng-review` ends with an optional **Outside Voice** (a fresh AI challenges the finished plan → new findings). When you reach it:

- **Do NOT fire the Outside Voice's per-tension AskUserQuestion.** Its tensions resolve through the same triage→debate→erratum path as any finding.
- **Red-team each Outside-Voice finding first** — dispatch one fresh `Agent` with the findings verbatim + permission to read the codebase, stance *"Try to REFUTE each finding. Don't accept a claim unless the evidence forces you to."* Per finding it returns `Verdict: SOLID | PARTIAL | REFUTED | UNCLEAR` + evidence (`file:line`) + a refutation attempt. Then:
  - **SOLID** → fold into the erratum; if architectural, debate it like any finding (Step 3a).
  - **PARTIAL** → route to the `/duet-impl` absorption list in the erratum.
  - **REFUTED** → drop, no action. (On the reference run this refuted 2 of 12 Outside-Voice findings — including one that would have reverted a multi-round-locked decision.)
  - **UNCLEAR** → add to the still-split set, surfaced at the erratum.

## Step 5 — Assemble the erratum (draft only — nothing is written yet)

Build the erratum **in memory** from the locked decisions, concessions, absorption items, and still-split items. Do NOT touch the plan file or the review log yet — **`nothing is written to the plan until you ratify`** (Step 6). Draft shape:

```markdown
## Cross-model hardening erratum — <YYYY-MM-DD>

_Additive. The locked plan above is unchanged. /plan-eng-review run inline with
per-finding lead + outside-voice (<provider(s), e.g. agy>) debate (via /plan-triangulate-review)._

### Decisions locked (one line each)
- <finding> → <resolution> (<both AGREE | refuted-solo | recorded-solo | user-resolved>)

### Cross-model concessions
- <lead's name> conceded on <X>: <one line, with the deciding evidence>.
- <provider, e.g. agy> conceded on <Y>: <one line>.

### /duet-impl absorption list
- [ ] <PARTIAL/SOLID item routed forward> — <where it lands>

### Still split (surfaced to you)
- <finding> — <lead pos> vs <provider pos> after 3 rounds; you picked <…>.
```

`<provider>` is the outside voter that `tally` named in its `votes:` line: `agy`, `codex` or `claude`.

## Step 6 — Ratify (the single end-of-run AUQ)

Fire ONE `AskUserQuestion` — the erratum ratification. Show the decisions-locked list + concessions + still-split. Options: **Ratify** (Step 7 writes it) / **Amend a decision** (adjust, then re-confirm) / **Discard** (write nothing, go to Step 8). This is the single user gate; the whole autonomous run passes through it.

**No-AUQ → BLOCKED.** If no `AskUserQuestion` variant is callable (headless/spawned host), do **NOT** write the erratum, do **NOT** log the review, and do **NOT** auto-decide. Report `BLOCKED — AskUserQuestion unavailable` and stop (after Step 8 cleanup). This mirrors gstack's own contract: a plan-eng-review without a usable AUQ is BLOCKED, never silently auto-ratified. Writing the decisions anyway — or logging a "clean" review for `/ship` — would be the exact dump-and-skip shortcut the whole design forbids.

## Step 7 — On ratify: write-back

Only after the user **ratifies** (Step 6). On Discard, skip to Step 8.

**7a. Append the erratum to the plan** (additive; locked substeps untouched — amendment-governance never edits a locked substep). The erratum is koji's in-plan artifact: koji does not enter plan mode, so there is no `## GSTACK REVIEW REPORT` and no ExitPlanMode gate to satisfy.

**7b. Log the eng-review pass once** so `/ship`'s readiness dashboard sees it. koji drives this **explicitly** — gstack's own report writer auto-detects a host plan-mode file that is NOT present for a directly-invoked koji skill, so do not rely on it; emit the log yourself, exactly once, **with `via`**:

```bash
TS=$(date -u +%Y-%m-%dT%H:%M:%SZ)
COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo "")
# issues_found = every finding surfaced (TRIAGED), not just the debated few.
# unresolved/status reflect genuinely-open decisions AFTER ratification: a
# still-split the user resolved at escalation is NOT unresolved — UNRESOLVED
# defaults to 0 and counts only ones the user explicitly left open.
STATUS="clean"; [ "${UNRESOLVED:-0}" -gt 0 ] && STATUS="issues_open"
~/.claude/skills/gstack/bin/gstack-review-log "{\"skill\":\"plan-eng-review\",\"timestamp\":\"$TS\",\"status\":\"$STATUS\",\"unresolved\":${UNRESOLVED:-0},\"critical_gaps\":0,\"issues_found\":${TRIAGED:-0},\"mode\":\"FULL_REVIEW\",\"via\":\"plan-triangulate-review\",\"commit\":\"$COMMIT\"}"
```

This single call (one emission, with `via`) makes `/ship` show `CLEAR (PLAN via /plan-triangulate-review)`.

**7c. Accumulate voice positions into the research topic-file.** `decisions-merge` requires its target to already exist, so **create the topic file first when it's new**, then merge:

```bash
SLUG=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate-persist slug "<content-area>")
TOPIC="$RESEARCH_DIR/$SLUG.md"
if [ ! -f "$TOPIC" ]; then
  mkdir -p "$RESEARCH_DIR"
  { "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate-persist emit-frontmatter research unvalidated
    printf '\n# %s\n\n## Decisions\n' "<topic title>"; } > "$TOPIC"
fi
# build the dated section into $NEW_SECTION_FILE (a temp file), then:
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-triangulate-persist decisions-merge "$TOPIC" "$NEW_SECTION_FILE"
```

## Step 8 — Cleanup + report

On EVERY way out (ratify, discard, BLOCKED, escalation), once:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-votes finish "$RUN_DIR"
```

It releases the machine, prints who voted, for the report, and removes the run folder.

```
plan-triangulate-review: <ratified | discarded | BLOCKED | concerns>
Plan:      <plan-path>
Findings:  <T triaged> — <R refuted-solo> / <K recorded-solo> / <DEBATED debated>
Debate:    <DEBATED findings, M model calls, C concessions, STILL_SPLIT still-split>
Outside:   <the "outside voice(s) on record" line, e.g. agy; `none` marks a failed vote>   [omit if nothing was debated]
Review:    logged once (via plan-triangulate-review) — /ship dashboard updated   [omit if discarded/BLOCKED]
Erratum:   appended to <plan>                                                    [omit if discarded/BLOCKED]
```

---

## Leanness contract (the anti-fan-out rule — load-bearing)

- **Triage before debating** — only contentious findings get voices; refute/record the rest solo.
- **`Debate is the exception, not the default`.**
- **`Stream per finding`** — one at a time; no upfront fan-out over all findings.
- **`consensus (both AGREE) auto-locks`** at round 1 where possible; **`hard round cap = 3`**.
- **2 voices** (you + the outside voice) voting on one proposed resolution, not a panel.

Reference run: **4 model calls / 2 findings**. If a run spawns tens of agents, it has regressed to a fan-out. (`bin/koji-selfcheck` canaries that these markers still live in this file; it fails loud at install if an edit guts them.)

## Autonomy reconciliation with gstack's per-finding rule (do NOT revert this)

`/plan-eng-review` requires that every non-trivial finding's path goes THROUGH AskUserQuestion (the May-2026 anti-shortcut guard). This skill deliberately **`substitutes ONE end-of-run ratification`** AUQ (the erratum) for plan-eng-review's per-finding prompts. Safe and principled — and it must be documented so a maintainer does not "fix" it back:

- It is **not** the dump-and-skip shortcut gstack guards against — it is **higher** rigor (cross-model vote per contentious finding) with a final ratification gate, plus the two permitted escalations (cost guard, still-split). Critically, **nothing is written to the plan until you ratify**, and if no AUQ is callable the run is **BLOCKED** (never auto-ratified) — so the path to every write genuinely passes through the user. Reverting this to per-finding AUQ is exactly the regression that produced this skill.

## Failure modes

| Symptom | Cause | Mitigation |
|---|---|---|
| gstack or an outside voice absent | a hard dependency is missing | Preamble probes both and exits 0 (before keep-awake), pointing the user at the missing one. |
| Every finding goes to debate | triage discipline lost | The fan-out regression. Refute/record-solo by reading source; debate only what you can't settle or that flips a locked decision. |
| The outside voice exits 124 at a finding | xhigh ran past 30 min (each provider in the order gets the full deadline) | The vote is kept as `VERDICT: DISAGREE`, so it can't auto-lock; another round or escalate. Opt down to `high`. |
| Two voices "both AGREE" but meant different fixes | no shared proposition | Can't happen here — both vote on ONE proposed resolution; AGREE means agreement on that exact call. |
| `/ship` dashboard doesn't show the review | didn't log explicitly | koji must emit `gstack-review-log` itself, once, with `via` (Step 7b) — driving plan-eng-review inline does NOT auto-log for a non-plan-mode run. |
| Research persistence errors on a new topic | `decisions-merge` needs an existing target | Step 7c creates the topic file (frontmatter + `## Decisions`) before merging. |
| AskUserQuestion uncallable | headless/spawned host | BLOCKED — write nothing, log nothing, report `BLOCKED — AskUserQuestion unavailable` (gstack's own rule). |

## Related

- gstack `/plan-eng-review` — the review lens this hardens (its review sections driven inline; never modified).
- `/triangulate` — the pure single-question debate engine; this skill reuses its **method** + `bin/` persistence (`koji-triangulate-persist`), not the skill itself.
- `/duet-impl` — consumes the erratum's absorption list.
- Autonomy principle: [../references/agent-autonomy.md](../references/agent-autonomy.md).
- Drift canary: `bin/koji-selfcheck`. The vote steps: `bin/koji-plan-votes` (it reads both votes with `bin/koji-triangulate-review-consensus`).
