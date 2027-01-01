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

Walks a saved plan from `/duet-plan` (or any structured plan): build a segment, review it at its gate, go on. **Total reviewer passes = 1 foundation gate + N post-foundation reviews, where the Nth IS the final `/duet-review`** (see **Review checkpoint strategy**). Who reviews each gate is the **duet setup**, asked at run start.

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

The plan is the path that the user gave; or the plan in `$DOCS_PATH/plans/` that their words name ("the oauth plan"; ask when several match); or, for "what we just planned", the newest file there. With no plan named, ask with `AskUserQuestion`.

**Intent, not flags** — koji skills read natural-language intent; there is no argv to parse. When the user's words signal one of these, put the variable **in front of Step 1's command, on the same line**; otherwise the default holds:

- **Resume from a gate** → `FROM_GATE=<gate name>` ("resume from the handlers gate", "skip the foundation"): the exact name you will give to `segment`, so read the plan and pick the checkpoints first. And `PREVIOUS_RUN=<folder>`: the earlier run of this checkout, plan, walk and base. `PREVIOUS_RUN=--prior-run-git-only` only when you verified that the whole earlier run touched no file outside Git. If you cannot verify it, or the earlier records are lost, stop and report the missing coverage. Work already done in that gate belongs to its review.
- **Skip the final review** → `NO_FINAL_REVIEW=1` ("skip duet-review", "partial impl only"). The last gate is then the run's last review, and the outside voice may have no part in it: the report says who reviewed.
- **Skip the promise audit** → `NO_PROMISE_AUDIT=1`.
- **Retry budget per gate** → `RETRIES=<n>`, default 1 ("no retries", "2 retries"). The re-review reads only the fix.
- **Quota wait of the final review** → `QUOTA_BACKOFF` (seconds between two tries, default 900) and `QUOTA_MAX_WAITS` (how many, default 20) ("retry every 10 minutes", "wait all night"). Gates 1..N-1 never wait.
- **Walk** → `WALK=<id>`, and `WALK_SCOPE` when the phrase gives it. A plan with `walks:` in its front matter is walked in parts, one per run ("walk A"); Step 1 stops when the phrase names none.
- **Unattended** ("unattended", "no prompts") → set `UNATTENDED=1` in the Preamble block and in front of Step 1's command. The run then asks nothing: Step 3c runs one more fix round for the arbiter's `fix` rulings, Step 5 only lists its proposals, and the result says so.
- **Duet setup from the phrase** → fields of the setup tuple: "with both reviewers", "outside voice only", "at max", "quick gates" → high, "claude reviewer on sonnet", "agy and codex" → `VOICES=both`. One named provider ("use codex", "agy only") sets `VOICES` to it: no other outside provider is called. A phrase that fixes the strategy leaves no setup question.

**A stuck gate never blocks by default.** After `RETRIES` and one consult, the open HIGH is a **deferral**: it goes to `$RUN_DIR/deferred-findings.md` and the report, and the walk goes on; the code stays in the cumulative diff, which the final review reads. Only a gate that the plan marks `<!-- gate: NAME blocking -->` stops. Only such a gate, Step 3c and Step 5 may ask the user, and none of them when unattended.

## Duet setup

Resolve it **before Step 1**: the last pick, else the defaults → the phrase → if the strategy is still open and the run is attended, ask (*reuse* the last setup, or the dialog) → the `EFFECTIVE` tuple. Full contract (tuple, order, dialog, agents, mapping table, read-only clause, slot rule, quota rule): [`../references/reviewer-backend.md`](../references/reviewer-backend.md). The **outside legs** are one voice (`outside_order`), both outside voices in parallel (`VOICES=both`), or the one provider that the owner named. The strategy decides gates 1..N-1; the final review takes the same tuple, or its own:

- **`codex`** (default) — the outside legs review the gate. When none answers, a fresh-context reviewer of your own family substitutes for that gate.
- **`claude`** — a **fresh-context reviewer of your own family** (never a fork) reviews the gate. The final review has no outside voice either: the report carries the same-model caveat.
- **`claude-then-codex`** — your own reviewer first; when it finds no HIGH, **the outside legs confirm the pass on the same snapshot** (the record is `claude+codex-confirm`). Their HIGHs go into the fix loop, and the next attempt starts with your leg again.
- **`both`** — your leg and the outside legs in parallel on one prompt; each solo finding is checked by another family before the HIGHs are counted.

To change the setup during the run, between two attempts: `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record gate-setup|final-setup "$RUN_DIR" "<tuple>" --reason "<the owner's words>"`. Never edit `duet-setup` or `duet-setup.final` by hand.

## Review checkpoint strategy

1. **Foundation gate** — one review after the foundation steps (scaffolding with no behavior of its own: new types, trait-shape changes, stubs that make the workspace compile). Skip it only when the plan has no such phase.
2. **Post-foundation reviews** — `N` reviews of the remaining work, **one every two to five steps, closer for bigger steps** (a step's size is its product files and lines; a `/duet-plan` plan states it). **The last one IS the final `/duet-review`**: `N` includes it. A plan under five steps has the final review only.

**Land each gate on a seam** within that spacing: right after a pattern is established, right before a cross-layer transition or a risk inflection. A 12-step plan with `s1+s2` as foundation and 10 small steps left: a gate after `s7`, the final review after `s12` (`N=2`); with bigger steps, gates after `s5` and `s9` (`N=3`).

Never one gate per step: it costs much, and the noise hides the strong findings. Never a gate right before the final `/duet-review`: that is the same review twice.

A `<!-- gate: NAME -->` marker is a place where a gate may land, not one that must run. A `<!-- gate: NAME blocking -->` marker **always** runs. When the plan marks more gates than the rule places, say both counts in the Step 1 announcement. When `FROM_GATE` names a marker that the rule did not pick, take the next picked gate. Without markers, derive the boundaries from the plan's steps and sections.

**Interrupted run or status request.** In the original worktree, with the saved `RUN_DIR`: `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record progress "$RUN_DIR"`. Report recorded checks and outcomes, the next check, the observed process, a scheduled wake, elapsed time and recent activity separately. File activity alone does not prove that a job runs.

To continue the same attempt, run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record resume "$RUN_DIR"` **before Step 1**. It names the gate, the attempt and the next action; each step then says what is still missing. Keep every validated reply. Check the harness for a pending call, and start one again only when its job has ended without a result. A missing file is no failure. A blocked resume never clears a gate: keep the run, resolve live jobs, then go on with 2c for an unfinished attempt. A changed lead has the separate cross-lead resume path; an interrupted embedded review has its own run folder and recovery steps.

**More work after the end.** While the run folder is still there, `koji-gate segment` with a new gate name opens the run again (so does `koji-final bind`, when the run has a final review): what ended goes to `verdict-history/`, and the run needs a new final review. A blocked run, or one whose folder is gone, needs a new run with `FROM_GATE`.

## Step 1 — Identify checkpoints from the plan

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate start "<plan file>" "<EFFECTIVE tuple>"   # e.g. RETRIES=2 WALK=A in front, on the same line
```

It prints `RUN_DIR=<folder>`. Every later step takes that path (write it in for `$RUN_DIR`) and reads the rest there: the plan, the start commit, the current gate and its attempt. More variables: `FINAL_SETUP` (a tuple for the final review only), `RUN_FANOUT` (depth words for the final review: `+claude`, `none`), `SETUP_RUN_ONLY=1` ("this run only", "do not save"), `SETUP_SOURCE` (saved, dialog, phrase).

**Known issues.** If the plan or the user names issues as known and accepted, write them now to `$RUN_DIR/known-issues.md`, in the format and under the rules of "Known issues" in [`../references/reviewer-backend.md`](../references/reviewer-backend.md). Every review of the run reads that file; deferred findings never go in it.

Then **read the plan**, place the checkpoints by the strategy above (a judgment call, no parser) and announce them before Step 2: the foundation gate (yes or no), `N`, the positions, the total. Example:

> "Plan has 2 foundation steps + 9 post-foundation steps. Proposing **foundation gate (gate review after Step 2)** + **`N=2` post-foundation reviews**: a gate review after Step 6 (the plan's `handlers` marker), final `/duet-review` after Step 11. **Total: 3 reviewer passes** (1 foundation + 2 post-foundation, the second of which IS the duet-review). The plan marks 6 gates; the rule places 2 before the final review."

The user can redirect before any work starts. With `TaskCreate`, make one task per segment, named for its checkpoint, and one for the final review; keep them current: `in_progress` when the segment's work begins, `completed` when its gate is closed.

## Step 2 — Walk gate-reviewed checkpoints

For the foundation gate and each post-foundation gate **before** the last position, in order: 2a to 2d. After the last gate (at once, when the plan has none), do 2a and 2b for the final segment too, then go to Step 3: its review is the `/duet-review`.

Each step prints its result and what comes next. Do that; the text here says what the step cannot know.

### 2a. Open the segment, before its first edit

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate segment "$RUN_DIR" "<gate name>"
```

`SKIP` → the run starts at a later gate: go to the next one. Otherwise it fixes the base of the gate's diff, keeps the machine awake for the walk, and prints the gate's id. Then write, in `$RUN_DIR`:

- `gate-<id>-phase.md` (required): the gate's text of the plan. Every review of this gate reads it.
- `gate-<id>-note.md`: what the diff alone does not show (files never run yet, review material outside Git, a MEDIUM or LOW fixed by choice).
- `gate-<id>-decisions.md`: relevant owner decisions with dates and sources. Check for later decisions and release tags.
- `gate-<id>-extra-paths`: text files outside the checkout that the owner selected for review, one absolute physical path per line; no private notes, no secrets. Before any edit, freeze them, and stop when that fails: `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate extra "$RUN_DIR"`

### 2b. Implement the segment

1. Make the changes in the lead checkout: the plan says *what*, you find *how*. If the user or the plan asks for parallel work on independent slices, follow [Parallel slices](references/parallel-slices.md), and collect all of it here before 2c.
2. List the checks that the plan requires. They run in 2c, on the frozen tree; those of the final segment run now.
3. **Docstrings and comments describe the code, not its history.** What the thing does, needs and returns, and any constraint that a caller must know; usage examples where the language has a convention for them. No dates, version numbers, plan or gate names, reviewer references, "per X", or reasons for a decision. A "why" that explains a non-obvious constraint in the code ("must run before X because Y holds the lock") stays. **Read every docstring and comment that this segment changed against that rule, and fix them now**, after a review fix too.

**A temp folder you make for a build, a signing step or a test fixture outside the repo:** mark it once with `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scratch mark "$RUN_DIR" <dir>`; Step 6 removes it with the run.

### 2c. Gate review at this gate (background)

**1. Freeze the tree and select the reviewers.**

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate prepare "$RUN_DIR"
```

It runs the checks that `gate_checks:` in `.koji.yaml` lists. For a check of your own instead, put `GATE_CHECK_CMD="<cmd>" GATE_CHECK_NAME="<name>" GATE_REVIEW_COMMAND="<cmd as the reviewers may read it>"` in front, on the same line. `NO review is dispatched` → the tree cannot be frozen: defer as printed (2d).

**2. Run the other required checks**, now that the tree is frozen. Never credit results from before the freeze. Right after each one, record it:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate receipt "$RUN_DIR" --check "<name>" --cmd "<cmd>" --exit <rc>
```

Add `--expected-tests --tests <n>` when tests ran, and `--target`, `--skips` and a sanitized `--review-command` where they say more. Link a fix and each recheck with the same `--fix-id <id>` and one `--finding file:line:category` for each finding that it covers, under every line number that it had. A failed, missing or stale receipt keeps the gate closed. Then write the receipts into the prompt, which lists the calls again. Files that changed since the freeze stop it: start over at 1.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate refresh "$RUN_DIR"
```

**3. Start every call that the step listed, in parallel**, each in the background. Tell the user which gate and attempt is under review and by whom, then **return control**: each notification brings you back. Meanwhile you may [build the next segment ahead](references/parallel-slices.md#build-ahead) in its own worktree. The lead checkout stays as it is until the gate closes.

**The printed line decides.** A `koji-gate call` line is run as an outside call, also for a lead leg (`critic=agy:…` in the setup): on its notification do what it printed. That can be a lead call after all, when agy failed.

**An outside call** (`LEG` = `outside`, `agy`, `codex` or `claude`): the printed command, one per leg, with **`run_in_background: true`**. It sends the call, waits, checks the reply and publishes it.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate call "$RUN_DIR" "$LEG"
```

On its notification, read its last line: `OK` or `unavailable` → done; `run this call once more` → the same command again. Exit 2 → no result yet: do what it prints. **Exit 78 or 79 → stop the run; do not substitute.** `koji-gate collect` (the same arguments) publishes a call that ended before it could do so itself; it never sends.

**A lead call** (`$LEAD_CLI`, `$LEAD_CLI-b`, or a substitute): **Call the `Agent` tool** — a literal tool call; do not narrate a reviewer and write the findings yourself. It runs in a **fresh Agent context, never a fork**: a fork inherits the implementer's view, the blind spot that a gate review exists to catch.

- `subagent_type` and `model`: as printed; omit `model` when it is `inherit`. Unknown type (agents not installed) → print `⚠ koji-reviewer-<x> not installed — run koji setup; falling back to general-purpose (inherit effort)`, `touch "$RUN_DIR/claude-effort-fallback"`, and use `general-purpose`.
- `description`: `Duet-impl gate '<gate name>' attempt <n>: <leg> review`
- `prompt`: `Read <the printed prompt file>, all of it, in parts if it is long: it is your whole task.` Never another file: only this copy ends with the read-only clause.
- `run_in_background`: `true`

Under a Codex or agy lead, `koji-lead-exec` reads the same file: [`../references/agent-leads.md`](../references/agent-leads.md). On the notification, Write the JSON array of the reply to the printed `….json.tmp` (no array: write nothing), then publish it:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate reply "$RUN_DIR" "$LEG"   # --failed TIMEOUT|QUOTA|EMPTY|ERROR for a call that failed for good
```

**A slot file exists only when it holds a validated array**: never write `[]` for a reply that you could not check, and never run `koji-codex-classify` on a lead's reply. If a provider refuses a review, keep the refusal and mark its scope unreviewed: never send refused content again in pieces, and never count a partial review as a pass.

**4. Merge**, when every call has a result. It names a leg that is still out and what to do about it.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate merge "$RUN_DIR"
```

It prints the one next step: wait, a substitute of your own family, the cross legs, `defer`, or `decide`.

**Cross legs**: each family checks the solo findings that the step gave it. Start every printed call as in 3, with `cross` as the last argument (an `agent` line: **Call the `Agent` tool**, a **fresh Agent context, never a fork**), then merge again. One pass, no loop. A failed cross leg checked nothing: its findings stay solo.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate call "$RUN_DIR" "$LEG" cross
```

### 2d. Decide PASS / FIX / DEFER

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate decide "$RUN_DIR"
```

- **PASS** → the next segment. First apply the `medium` `style` findings in the attempt's `-fix.json` that name the docstring rule: comment-only edits, no new review. Not at a `final fixes` gate: no segment follows it, and the arbiter rules there.
- **The confirm** (`claude-then-codex`) → `prepare` again for the same attempt.
- **Fix** → apply each finding of the printed `.prior.json` with the Edit tool (its `suggested_fix.details`), then 2c again: the re-review reads only the fix.
- **A changed tree** → `prepare` again, with no fix applied. `git status` shows what moved.
- **The consult** → the retries are used up. The families that agreed on a HIGH reconsider it once, and only they may withdraw it: a fallback provider never saw the finding, so `call` pins the family that was asked.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate consult-ask "$RUN_DIR"
```

Write your planned fix for each fingerprint to the printed `…-consult-fixes.json`, then write the prompts. The step lists the calls: start them as in 3, with `consult` as the last argument (an `agent` line: **Call the `Agent` tool**, a **fresh Agent context, never a fork**; a lead call that failed for good: `reply … consult --failed <reason>`).

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate consult-prompts "$RUN_DIR"
```

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate call "$RUN_DIR" "$LEG" consult   # one background command per outside family
```

When every reply is in, or no family was asked:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate after-consult "$RUN_DIR"
```

It drops a HIGH only when every family that was asked withdrew it. What stands is deferred, and the walk goes on; the step prints the guidance to apply now.

**A deferral** that a step asks for (no family answered, the merge failed, the tree moved or could not be frozen) is one command. It writes `$RUN_DIR/deferred-findings.md` and the snapshot that the next gate starts from:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate defer "$RUN_DIR" "<the printed reason>"
```

**A blocking gate** is never deferred by itself. Attended: ask once with `AskUserQuestion`: (1) fix and review again: the printed commands, **before you edit** (they hand the findings to the next attempt); (2) override: `defer`; (3) stop: write `BLOCKED (gate <name>: <why>)` to `$RUN_DIR/final-result`, skip Step 3 and end with Steps 4 and 6. Unattended, the step has written that file: go to Steps 4 and 6.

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

- `lead` → **Call the `Agent` tool** in a **fresh Agent context, never a fork** (other leads use `koji-lead-exec`). Follow 2c's lead leg with the printed agent (an effort for another lead), model and prompt. Write `$RUN_DIR/arbiter-$N.json.tmp`, validate with `koji-duet-findings-check --arbiter`, then rename to `arbiter-$N.json`. Retry a malformed reply once.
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

If a final fix changed a selected external file, repeat Step 3b, which reads it. Before you accept the result, compare the external files once more, and stop when it fails:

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

- **PASS or PASS-WITH-NOTES**: run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --set-status "$PLAN_FILE" completed --built`; never write that status by hand, because the helper checks `walks:` and `pending-checks:`. On exit 2, leave `status` and name the open checks in the blockquote. Then add `implemented: <today>`, `final-review: <verdict>`, and a top blockquote: the number of reviewer passes, the verdict and `git log $START_SHA..HEAD`. Add `## Deviations from this plan` only after material drift.
- **BLOCKED**: leave `status`. Add `executed: <today>`, `final-review: BLOCKED`. The blockquote names the blocking gate and links to `$KEPT/deferred-findings.md`, or to `$KEPT/final-result` when there is none.
- **REJECT**: leave `status`. Add `executed: <today>`, `final-review: <verdict>`. The blockquote says that the stages ran and what is open: see `$KEPT` (`verdict.json`, `final-fixes.md`), and that `koji-final after $KEPT` records the commits that fix it later.
- **`NO_FINAL_REVIEW`**: leave `status`. Add `executed: <today>` and `pending: review`. The blockquote names the reviewer passes and says that the final review is pending.

Under any verdict, add these lines to the blockquote when they apply. They inform and change no status: the final review decides about the cumulative diff, which still holds deferred code.

- Step 3a found gaps: `> Promise audit: <gaps> gaps in <total> promises — see $KEPT/promise-audit.json`. It was incomplete: `> Promise audit: incomplete — not counted as clean`. When `$RUN_DIR/promise-audit.status` exists and is not `fresh`, call the audit stale, here and in Step 6: its counts describe older files.
- `$RUN_DIR/deferred-findings.md` is not empty: `> Deferred: <N> unresolved HIGH across <M> gate(s) — see $KEPT/deferred-findings.md`.
- `$RUN_DIR/final-fixes.md` exists: `> Final review fix round: <final-result> — see $KEPT/final-fixes.md`.

**A walk** (`$RUN_DIR/walk` exists): never set the plan-wide `status`, `implemented` or `final-review`. Record the verdict (also `BLOCKED`, or `pending: review`) with `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plans-research --set-walk "$PLAN_FILE" <walk id> "<the verdict>"`: it derives `status` itself. Write the blockquote under `> Walk <id> (<scope>):`.

On a re-run, replace the earlier `/duet-impl` annotation (of this walk only). `/wrap` commits the edit.

## Step 5 — Conventions capture

Runs at the end of every run, **only when `$DOCS_PATH/CODEBASE_CONVENTIONS.md` exists**; else skip it silently. Most `codebase-fit` findings are one-offs. Only a rule that the next session would otherwise derive again earns an entry.

1. Collect the `codebase-fit` findings: the gates' `findings-*.json` in `$RUN_DIR`, and, when a final review ran, those in its `verdict.json` (its folder is the text of `$RUN_DIR/review-dir`).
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

The steps print what went wrong and what to do. This table adds what they cannot know.

| Symptom | What to do |
|---|---|
| An outside call hangs or ends in `TIMEOUT` | `koji-timeout` ends each try at its deadline, or up to one deadline later while the reviewer still writes; then the next provider in the order gets the call (a pinned one has no next). `gate-<id>-attempt-<n>-<leg>.provider` says who was tried; each try's reply, errors and transcript lie next to it (`….provider.<k>.<cli>.*`). For the next run: effort `high`, smaller gates |
| `⚠ working tree changed while a read-only reviewer was in flight` | Nobody knows who: see `git status`. If the reviewer edited, discard its edits and run the gate again |
| `duet setup file missing/invalid … run state lost` | A wrong `$RUN_DIR`? Write the right path in. If the file is gone, `koji-run-record gate-setup` with the recorded tuple restores it; without a record, resume with `FROM_GATE` in a new run |
| `confirm re-entry without the attempt's diff/prompt/validated lead archive` | That attempt is lost: resume with `FROM_GATE` in a new run |
| The final review passed, but the tree is not the one it was given | Run Step 3b on the tree as it is now; never go on with that verdict |
| A fix does not compile | It counts as an attempt; the next review says so |
| A "scope" finding that comes back | The plan is not clear there. The consult usually settles it; else it is a deferral |
| The audit found gaps, and the final review passed | The gaps go to the report and to the plan's blockquote; the user decides |
| `$DOCS_PATH` is not set | Run `/koji-init` |

## Related

- Autonomy principle: [../references/agent-autonomy.md](../references/agent-autonomy.md)
- Duet setup and reviewer backend (the tuple; strategies; substitution rule; slot rule; read-only clause): [../references/reviewer-backend.md](../references/reviewer-backend.md)
- Gate review prompt: [references/gate-review-prompt.md](references/gate-review-prompt.md)
- Promise audit prompt: [references/promise-audit-prompt.md](references/promise-audit-prompt.md)
- Upstream producer: `/duet-plan` saves the plan files `/duet-impl` consumes
- End-of-run pass: `/duet-review` provides the 2-reviewer adversarial verdict
