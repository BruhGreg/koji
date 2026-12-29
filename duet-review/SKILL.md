---
name: duet-review
description: "Adversarial review by model families: you + an outside voice (agy, codex or claude, never your own family), or you + two outside voices, in parallel; synthesize, cross-review on disagreement, prompt on auto-apply. Invocation requires the 'duet' keyword."
user-invocable: true
disable-model-invocation: false
allowed-tools:
  - Bash
  - Read
  - Edit
  - Write
  - Agent
  - AskUserQuestion
---

# /duet-review

> Follows the [agent-autonomy principle](../references/agent-autonomy.md): agents resolve technical questions together; users see prompts only for policy choices and unresolved deadlocks.

## When to invoke

Use ONLY when the user explicitly types `/duet-review`, says "duet review", "duet-review", "let's duet review this diff", or similar — the `duet` keyword is required. Do NOT invoke on casual "review this" or "code review" phrases — gstack `/review` handles those.

Adversarial code review by **model families**, each a separate reviewer. **You** (the lead) review through a fresh-context reviewer: an Agent subagent under Claude Code, a `koji-lead-exec` call under a Codex or agy lead (`../references/agent-leads.md`). Beside it: the **outside voice** — agy first, codex second (`koji-outside-exec`; its provider record says which CLI answered) — or **both outside voices**, agy and codex, each pinned, in parallel; under strategy `claude`, a second fresh reviewer of your own family (`$LEAD_CLI-b`). The lead's legs carry its CLI name (`claude`, `codex` or `agy`: `$LEAD_CLI`; `koji-lead cli` prints it). A family may **fan out** into five angle reviewers, one lens each. Who reviews, at what effort, on which Claude model, with how many outside voices, and who fans out is the **duet setup**, asked at run start or handed in by `/duet-impl` for its final review (see **Duet setup** in Arguments). All run in parallel; `koji-duet-synthesize` merges the families into one verdict; each solo finding at severity ≥ medium is checked once by another family, with severity-aware AGREE labels; high-consensus mechanical fixes prompt the user with four choices (apply / hold / apply+remember-for-repo / apply+remember-for-session).

## Preamble

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-update-check --notice
# Outside-voice preflight: refuses to run when THIS session itself runs inside
# another agent's harness (codex, or an agy agent — an outside voice cannot be
# the same model), prints the provider order, and warns on a known-bad codex CLI.
# Exit 78 = dispatch refused. It must STOP THE RUN, not just this block.
# Every strategy runs it, `claude` included: inside another harness, a "fresh
# Claude" reviewer is that harness's model too.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-preflight || exit $?
echo "=== koji duet-review ==="
echo "Project: $PROJECT_NAME"
echo "Session: $SESSION_DIR"
```

**If the preamble exits 78 — dispatch refused.** Its message says why. If it asks for the lead's family (an agy lead), run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead set <your model id>` once, then run the preamble again. Otherwise this shell belongs to a review koji started: stop the run and report *"outside review unavailable: <the message>; no outside process started. Missing coverage."* **Never substitute a fresh-context reviewer of the lead's own family** — the quota-substitution rule does not apply here. A failed Bash block does not halt the agent; stopping is your job.

## Arguments

**Intent, not flags** — koji skills read natural-language intent; there is no argv to parse. When the user's phrasing signals one of these, set the matching variable in front of Step 1's command; otherwise the default holds:

- **Base ref for the diff** → `BASE`. By default the base auto-detects (origin/HEAD, then main, then master). If the user names a base ("review against develop", "diff from the release branch", "base is v1.2"), set `BASE` to that ref.
- **Review only staged changes** → `STAGED`. By default the review spans `base..HEAD`. If the user wants the staged diff only ("just the staged changes", "review what's staged", "only the index"), set `STAGED=1` (this ignores `BASE`).
- **Review the working tree (uncommitted)** → `WORKTREE`. By default the review spans `base..HEAD` — committed only. If the user wants the uncommitted working-tree changes ("review my working tree", "review uncommitted changes", "review the working tree since `<sha>`"), set `WORKTREE=1` and optionally `SINCE` to the floor ref (default `HEAD`). This ignores `BASE` and `STAGED`. This is the scope `/duet-impl`'s final review uses — its cumulative work lives uncommitted in the working tree (`HEAD` never moves during the walk).
- **Verdict only, no auto-apply** → `NO_AUTO_APPLY`. By default consensus mechanical fixes prompt the 4-choice apply menu. If the user wants the report without any apply prompt ("no auto-apply", "just the verdict", "report only, don't touch my files", "don't apply anything"), set `NO_AUTO_APPLY=1` — the apply step is skipped and the verdict is emitted as-is. (A required cross-review still runs first; see Step 5.)
- **Known issues** → `$RUN_DIR/known-issues.md`. By default there is none. If the user or the plan names issues as already known and accepted, write the file with the Write tool right after Step 1's block, in the format and under the rules of "Known issues" in [`../references/reviewer-backend.md`](../references/reviewer-backend.md). If the invocation phrase carries `known issues: <path>` — `/duet-impl`'s embedded final review — set `KNOWN_ISSUES_FROM` to that path instead: Step 1 copies the file verbatim, and no new list is written.
- **Project rules** → `$RUN_DIR/rules.md`. Step 1 builds it, with no input from you. If the phrase carries `rules: <path>` (the embedded final review), set `RULES_FROM` to that path: Step 1 copies the file verbatim.
- **External patch** → When the parent supplies `external patch: <path>`, set `EXTERNAL_PATCH_FROM` to the exact path. Only the embedded final working-tree review accepts a frozen patch from its parent.
- **Excluded authoring families** → `$RUN_DIR/exclude-families`. If the phrase carries `exclude families: <path>` (an embedded review of a cross-lead run), set `EXCLUDE_FAMILIES_FROM` to that path: Step 1 copies it into `$RUN_DIR/exclude-families` before resolving legs.

**Duet setup** → `TUPLE` (`STRATEGY|OUTSIDE_EFFORT|CLAUDE_EFFORT|CLAUDE_MODEL|VOICES|FANOUT[|OVERRIDES]`). Resolve provider models, efforts and angle deadlines at run start. Full contract: [`../references/reviewer-backend.md`](../references/reviewer-backend.md). Resolve it **before Step 1's block**: (1) if the invocation phrase carries `duet setup: <tuple>` — `/duet-impl`'s embedded final review — validate it and use it verbatim: no overlay, no prompt, no save (`EMBEDDED=1`); (2) otherwise baseline (last pick, else defaults) → phrase overlay ("outside at max", "claude reviewer on sonnet", "both outside voices" → `VOICES=both`, "quick review" → high (its `none` fan-out is this run only, below), a fan-out phrase below; a phrase that names one provider — "use codex", "agy only" — sets `VOICES` to it: no other outside provider is called) → if the phrase did not fix the reviewers, ask: *reuse* the last setup, or the dialog. This skill's dialog asks **Reviewer B: outside voice (the outside_order walk) / both outside voices (your pair — only when both are on PATH) / your own family (same-model, quota escape hatch)** — an outside answer sets `VOICES` and keeps a saved `both` / `claude-then-codex` strategy as-is, your own family sets `claude` — then effort, model and the two-voice fan-out question in the shared dialog. Under `claude` the second family is `$LEAD_CLI-b`, a **fresh-context reviewer of your own family** (never a fork) on the same prompt: two contexts of one model agreeing is two readings by one model family, so the disagreement signal is weaker and exact-fingerprint agreement inflates the auto-apply bucket; Step 6 says so.

**Fan-out** → `FANOUT`. A family that fans out runs five angle reviewers (one lens each, `references/claude-angles.md`) instead of one pass — about 5× that family's cost. A diff above 300 KB is cut into groups of files, and every family then runs one reviewer for each group instead, also under `none` (one file cannot be cut: then the shapes above stay). `koji-duet-backend fanout` decides the fan-out per family in Step 2. `auto`, the default, keeps the old rule: the lead (the saved `claude` entry is its family) fans out at effort `max`, or under `inherit` when this session runs at `/effort max`. An outside family fans out only when its provider is pinned (both outside voices, or the one provider named), with the effort and deadline resolved for each angle. Use `claude-cli` for an outside Claude voice. A phrase that names families sets it in the Step 1 overlay, so the setup saves it: "fan out claude and agy, agy at high" → `claude+agy:high`. Depth words are this run only (`RUN_FANOUT` in Step 1): "full review" / "fan out" / "all angles" / "deep review" → `+claude` (adds Claude, keeps the saved entries); "quick review" / "lighter pass" / "save tokens" → `none` (the single pass is the lightest tier). "Default fan-out" saves `auto` again. An embedded review takes `FANOUT` from its tuple.

---

**Interrupted review or status request.** In the original worktree, use the saved `RUN_DIR`. Run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record progress "$RUN_DIR"`. Report recorded checks, next action, observed process, quota wake target, elapsed time and recent activity separately. A target does not prove a timer is running. An unobserved job may still be running in the harness.

To continue, run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record resume "$RUN_DIR"` **before Step 1**. On success, use the saved plan and diff. Keep validated calls. For pending calls check the harness, collect completed jobs through 2d, and launch only confirmed missing jobs from the same plan. For a pending retry, run the call command once the original job has stopped: with no exit and a finished journal it replays the call before it spends another request. Preserve retries and quota waits. If a timer was lost, wait the remaining interval and retry only the quota calls. Run the normal 2d or 4c barrier before synthesis. A saved verdict still requires its next step, including cross-review when required. Check for prior edits before Step 5. Never automatically repeat an apply action.

On a blocked resume preserve the evidence. Resolve any live jobs and use a fresh review if the same inputs or results cannot be verified. Never infer a clean result from missing files.

## Step 1 — Scope the diff

Put the variables that the user's words set (see Arguments) in front of the command. `RUN_FANOUT` takes the depth words; `EMBEDDED=1` is for `/duet-impl`; `SETUP_RUN_ONLY=1` when the owner said "this run only"; `SETUP_SOURCE` says where the tuple came from. The base is auto-detected when none is named:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review start "<EFFECTIVE tuple>"   # e.g. WORKTREE=1 SINCE=<sha> in front
```

It prints `RUN_DIR=<folder>`: every later step takes that path. `No diff to review` ends the run.

If the diff is above 5,000 lines or 300 KB and `EMBEDDED` is not `1` (a /duet-impl run never stops mid-way), confirm with the user via `AskUserQuestion` before proceeding: every family reads the whole diff, above 300 KB with one reviewer for each 300 KB.

---

## Step 2 — Launch every reviewer in parallel (all backgrounded)

Every reviewer runs as a **background task**. After launching them all, tell the user they are running and that they can keep working; you resume when the tasks notify. Do NOT block on any reviewer.

**First, plan the calls.** `koji-duet-backend final-legs` prints the families: `$LEAD_CLI` (you; absent under `lead=off`: then no 2b and no 2e), then `outside` (one voice: the outside_order walk), or the two outside voices your lead may use, each pinned (`agy` and `codex` under Claude Code; `../references/agent-leads.md` has the table), or `$LEAD_CLI-b` (strategy `claude`). `koji-duet-backend fanout` gives each family's shape: one pass, or five angle reviewers (a diff above 300 KB: one reviewer for each file group, for every family). The last argument decides `session`, your `auto` fan-out under `inherit`.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review plan "<RUN_DIR>" <1 when this session runs at /effort max, else 0>
```

Then launch **every line of `$RUN_DIR/calls`** — each outside line as a 2a block, each lead line as a 2b call — before 2c and before you return control. If you return early, the rest never start.

### 2a. An outside call — one background command per line

Run this once per outside line of `$RUN_DIR/calls` (every leg but `$LEAD_CLI` and `$LEAD_CLI-b`: `outside`, or a pinned `agy`, `codex` or `claude`), with the leg and the label of that line, each with **`run_in_background: true`**. It sends the call, waits, checks the reply and publishes it. Its last line is the state. A pinned leg never falls back to the other CLI and is never skipped by the timeout breaker; `outside` walks the order.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review call "<RUN_DIR>" <leg> <label>
```

### 2b. A lead call — Agent tool (Claude Code) or `koji-lead-exec`, background

For each `$LEAD_CLI` or `$LEAD_CLI-b` line of `$RUN_DIR/calls`, **Call the `Agent` tool** (under a Codex or agy lead, run the prompt with `koji-lead-exec`, per `../references/agent-leads.md`) — a literal call; do not narrate a reviewer and write its findings yourself. Each reviewer runs in a **fresh Agent context, never a fork**: a fork inherits this session's view of the diff, the blind spot a reviewer exists to avoid.

- `subagent_type`: the agent the plan block printed for that line (`$RUN_DIR/lead-calls` keeps each line's effort). Unknown type (agents not installed) → print `⚠ koji-reviewer-<x> not installed — run koji setup; falling back to general-purpose (inherit effort)`, `touch "$RUN_DIR/claude-effort-fallback"`, and re-dispatch with `general-purpose`. Every later lead call of the run uses it too (Claude Code only: other leads have no agents).
- `model`: omitted when the plan block printed `inherit`; otherwise that value (`fable` / `opus` / `sonnet`)
- `description`: `Duet review: <leg>`, `Duet review: <leg> angle <N>` or `Duet review: <leg>-b`, where `<leg>` is `$LEAD_CLI` (`claude` under Claude Code)
- `prompt`: `Read <prompt file>: it is your whole task.` — the path the plan block printed for that line. `koji-angle-prompt` wrote it: the reviewer prompt, the angle's lens, known issues, the diff by path and the read-only clause.
- `run_in_background`: `true`

Under strategy `claude`, `$LEAD_CLI-b` reads the same prompt in its own context: two readings by one model family, not two families (Step 6 says so). The orchestrator never judges across families: it collects, writes the slot files and runs the synthesizer.

### 2c. Tell the user, then go

After **every** call is launched, tell the user something like *"duet-review running — <lead leg> (5 angles) and <outside leg(s)> launched in background. I'll come back with the verdict when everything completes; in the meantime you can continue with anything else."* Then **return control**. Do NOT poll, sleep, or check on progress: the harness re-invokes you with each notification.

### 2d. On each notification: collect that call

`X` names a call's files: `$RUN_DIR/<leg>` (one pass), `$RUN_DIR/<leg>-angle-<N>` (an angle or a file group), `$RUN_DIR/<family>.cross` (a Step 4 cross leg). **A call is done when it holds a validated `$X.json` or a `$X.failed` marker** (the reason inside). A slot file exists only when it holds a validated array: never write `[]` for a reply you could not validate.

**An outside call** has published itself: read the last line of its output. If the task died before that line (an interrupted session), collect it — this never sends a call:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review collect "<RUN_DIR>" <leg> <label>
```

`RETRY` → run the same call command again in the background: it asks for the array once more. Exit 2 → the call still runs: wait for its notification. Exit 78 or 79 → stop the run; do not substitute. Any other state but `OK` fails the call — **an outside-voice quota is not zero findings** (agy's, codex's or claude's), and neither is an empty reply, a timeout or exit 127 (no outside voice installed): a failed call is never `[]`.

**A lead call** — on its Agent notification (or the `koji-lead-exec` job's exit): extract the JSON array from the result, Write it to `$X.json.tmp` (no array: write nothing), then run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review reply "<RUN_DIR>" <leg> <label>`. It checks the array and publishes it. On `RETRY` make the same call again with the line it prints added to the prompt. Never run `koji-codex-classify` on such a reply. A lead call that never notifies, for an unreasonably long time while every other call is in: add `--failed "NO REPLY"` to that command and go on. Do not hang the review.

**Then check the step**, after every collection:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review check "<RUN_DIR>"          # Step 4c: check "<RUN_DIR>" cross
```

- **`WAIT`** → return control for active calls. If quota retries are pending after an interruption, use `resume` to check the wake time and launch only the listed missing calls. Keep the same wait count.
- **`BACKOFF`** → tell the user *"outside voice quota/rate-limit — backing off <s>s, retry <k>/<max>"*, run a background `sleep <QUOTA_BACKOFF>` (`run_in_background: true`) and return control. When it notifies, run the call command of every call the line listed, all at once: each reads the same prompt, and an `outside` call walks the whole order again.
- **`NONE`** → no family answered: print `ERROR: no reviewer completed — no verdict` and stop (`exit 1`) before Step 3. A failed call never becomes `[]`, so nothing can synthesize into a PASS.
- **`DONE`** → Step 2e when your family ran the five angles, then Step 3. A family with no validated call goes to the synthesizer as unavailable, and Step 6 names it.

> **STOP — the synthesizer is the gate; do not triage by hand.** With every call done, your ONLY next action is **Step 3** (`koji-duet-synthesize`; after 2e when your family ran the five angles). **You MUST run `koji-duet-synthesize` before you assess, triage, or apply ANY finding.** Reading the raw findings and deciding what to fix yourself — skipping Step 3 — is the single most common failure of this skill. It is not a faster path to the same verdict; it is a *different, worse* one:
>
> - The synthesizer computes `high_consensus` — **which findings two families actually agree on.** Hand-triage fabricates that judgment from one model reading the others' output.
> - The synthesizer arms the cross-review gate (`cross_review_required`). Skip it and a solo HIGH — exactly the case where one family flags a bug the others cleared — ships on a single model's word, with no second-model check. That cross-review is the whole reason this skill runs more than one family.
>
> **There is no verdict without the synthesizer.** Do not write a summary, do not open the Edit tool, do not "just apply the obvious ones." Run Step 3.

### 2e. Consolidate the lead's angles (when the lead fanned out)

Skip this step when the lead ran one pass (`$LEAD_CLI.json` came from 2d), when the diff was cut into file groups (`$RUN_DIR/diff.groups`: Step 3 merges them), or when no lead angle validated (the lead family is then unavailable).

Otherwise **you (the main agent) consolidate the validated `$RUN_DIR/$LEAD_CLI-angle-<N>.json` files into one `$RUN_DIR/$LEAD_CLI.json`** — yourself, NOT via a subagent: it is judgment work, and you hold the diff and the task intent. Follow `references/claude-synthesis.md`: pool, semantically dedup, treat cross-angle disagreement as signal, verify each survivor against the diff, assign final severity + `suggested_fix`. **The lead's angles only, never another family's slot**: an outside family's angles merge mechanically in the synthesizer, by exact fingerprint. Write the array to `$RUN_DIR/$LEAD_CLI.json.tmp` via the Write tool (`[]` if nothing survives), then run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review reply "<RUN_DIR>" $LEAD_CLI merged` A failed check is **your own output** — fix the JSON (every entry needs severity, file, integer line, category, description) and re-write it; never substitute `[]` for findings you actually have.

> **Fan-out priming trap.** You just hand-consolidated your angles in 2e — that was the **last** manual-judgment step in this run. 2e produces `$LEAD_CLI.json`; it does **not** decide what to fix. Do not let "I already did the synthesis myself" bleed into hand-triaging the verdict — the Step 2d STOP guard applies here unchanged. Run **Step 3** (`koji-duet-synthesize`) next; it, not you, computes consensus and arms the cross-review.

---

## Step 3 — Synthesize

> You reach this step by running the synthesizer, never around it (see the Step 2d **STOP** guard). With findings collected, `koji-duet-synthesize` is your next action — not triage, not the Edit tool.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review synth "<RUN_DIR>"
```

**The synthesizer's stdout also signals this** — when `cross_review_required=true && cross_review_done=false`, the printed verdict carries a `-PRELIMINARY` suffix (e.g. `CONTESTED-PRELIMINARY`, `PASS-WITH-NOTES-PRELIMINARY`). After Step 4 re-runs synthesize with `--cross-review-done`, the suffix drops to the clean `<verdict>`. **If you see `-PRELIMINARY`, your NEXT action is Step 4 — dispatch the cross legs. Do NOT skip to Step 5 or Step 6. Step 5 will refuse to run while cross-review is pending.** Read `cross_review_required` from the JSON, never from the exit code: with one family its HIGHs stay contested (exit 2), yet no other family can check them.

---

## Step 4 — Cross-review pass (hard-gated on `cross_review_required`)

The synthesizer sets `cross_review_required = true` when a solo finding (one family raised it) of severity ≥ medium has a checker: the next family in the ring `claude → claude-b → agy → agy-b → codex → codex-b → claude` among those that answered — two families swap, one family has none. Lows skip ("not a style committee"). If the flag is `false`, skip this step entirely. If `true`, the orchestrator MUST run this step before Step 5 will accept the verdict.

Labels are **severity-aware** — plain AGREE/DISAGREE loses signal when a checker accepts the bug but disputes whether it ships: `AGREE-HIGH` (ship-blocking), `AGREE-MEDIUM` (should fix, not blocking), `AGREE-LOW` (nit), `DISAGREE` (false positive), `NEEDS-MORE-CONTEXT`.

Each checker assesses only findings it did not raise, in its own context; the orchestrator collects and re-synthesizes, never judges. Two lead checkers (`$LEAD_CLI`, `$LEAD_CLI-b`) are two separate fresh contexts on disjoint target sets — do not "simplify" them into one agent.

### 4a. Write the cross legs

Step 3's `--targets` wrote `$RUN_DIR/<family>-cross-targets.json`: the findings each family checks. One cross leg per family with targets; this block writes each leg's prompt:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review cross "<RUN_DIR>"
```

### 4b. Dispatch every cross leg (background)

**An outside checker** (an `agy`, `codex` or `claude` line of `$RUN_DIR/cross-calls`: any outside family) — this command, **`run_in_background: true`**:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review call "<RUN_DIR>" <family> cross
```

**A lead checker** (a `$LEAD_CLI` or `$LEAD_CLI-b` line) — **Call the `Agent` tool** (`koji-lead-exec` under a Codex or agy lead), a **fresh Agent context, never a fork** (for `$LEAD_CLI`, not one of its first-pass reviewers either): `subagent_type` and `model` as 4a printed (the 2b fallback rule applies), `description: Duet review: <F> cross-review`, `run_in_background: true`, and `prompt`: `Read <$RUN_DIR/<F>.cross.prompt>: it is your whole task.` followed by the **read-only clause** from `../references/reviewer-backend.md`.

Launch every cross leg, then return control.

### 4c. Collect, then re-synthesize

Collect each cross leg as in 2d — the label is `cross` — then run `check "<RUN_DIR>" cross`: the same retry and quota rules. On `DONE` or `NONE`:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review final "<RUN_DIR>"
```

**Single pass only.** Do not loop (fatigue-consensus). After this step, `cross_review_done = true` regardless of outcome (REJECT/CONTESTED both stay valid).

### 4d. Failure-mode fallback

A cross leg that failed — timeout, malformed twice, quota after the back-offs — adds no `--cross`: its targets stay solo (safe degradation). Its `$X.failed` keeps the reason, so an outside quota is logged as `QUOTA`, not as a timeout, and Step 6 lists it: a degraded cross-review is never a silent pass.

---

## Step 5 — Auto-apply prompt (skipped when `NO_AUTO_APPLY` is set)

**Gate:** Step 5 refuses to run if `cross_review_required == true && cross_review_done == false`. Check before proceeding:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review apply-check "<RUN_DIR>"
```

It exits 1 while a required cross-review is not done: go back to Step 4, and print no summary. After that gate it honors `NO_AUTO_APPLY`, a stale snapshot and unread file groups.

On `APPLY: skip`, leave verdict.json as it is, skip 5a–5d and go to Step 6. On `APPLY: ask` it prints the two rule files; run the flow below.

Read `$RUN_DIR/verdict.json`. For each finding in `high_consensus` with `suggested_fix.type == "mechanical"` AND `suggested_fix.scope == "single-file"`:

### 5a. Check rule memory

If `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-rule-match check "$category" "<rules of this repo>" "<rules of this session>"` exits 0 (the category is whitelisted at either scope) → auto-apply silently (use Edit tool with `suggested_fix.details`). Record it in `$RUN_DIR/applied.json` under `auto_applied` (leaving `$RUN_DIR/verdict.json` immutable).

### 5b. Otherwise, prompt with 4 choices

Use `AskUserQuestion`:

- **Question**: `"Apply fix for <category> at <file>:<line>?"`
- **Description body**: includes the finding's `description`, the families that agreed (`agreed_by`), and the `suggested_fix.details`.
- **Options** (single-select, exactly 4):
  1. `Apply` — *"Apply this fix only, this time."*
  2. `Hold` — *"Skip; keep in summary for manual review."*
  3. `Apply + remember for repo` — *"Apply now, and auto-apply this category for this repo from now on."*
  4. `Apply + remember for session` — *"Apply now, and auto-apply this category for the rest of this koji session."*

### 5c. Persist rule choice if user picked 3 or 4

- Choice 3 → `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-rule-match add "$category" "<rules of this repo>"`
- Choice 4 → `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-rule-match add "$category" "<rules of this session>"`

### 5d. Apply

For choices 1, 3, 4: invoke the Edit tool with `suggested_fix.details` to apply the fix and record it under `auto_applied`. For choice 2: record it under `user_held`. Write apply/hold outcomes to a separate `$RUN_DIR/applied.json` (`verdict_version`, `diff_sha256`, `auto_applied`, `user_held`, `reported_only`) — never mutate `$RUN_DIR/verdict.json` in place.

---

## Step 6 — Output

**Gate (same as Step 5):** refuse to print a summary if `cross_review_required && !cross_review_done`. Re-use the gate check from Step 5.

Collect what each family did and what the provider records say:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review report "<RUN_DIR>"
```

Print a markdown summary to the user:

```
duet-review verdict: <VERDICT>

Setup:     <koji-duet-setup summary of $RUN_DIR/duet-setup> [(claude effort fell back to inherit — agents not installed)]
Reviewers: <family> (<one pass | k/5 angles | k/<N> file groups>, <effort>[; <provider> <effort>][; cross: <provider> <effort>]) [UNAVAILABLE — <reason>] · …
Yield:     <the block's Yield line>
Diff: <N> lines  base=<base>  head=<sha>

Consensus high (X):   <list — auto-applied / held by user / failed apply>
Contested high (Y):   <list>
Medium (Z):           <list>
Low (W):              <list>

Output JSON: <RUN_DIR>/verdict.json
Exit code: <0|1|2>
```

`Reviewers:` names every family of `$RUN_DIR/legs`, from the block's lines: its shape and effort (Step 2), how many of its calls validated (`agy 3/5 angles`, `agy 2/3 file groups`), and for an outside family the first two words of its records' line 1 — `<provider> <effort>`, where agy's effort may be clamped below the setup's; `none` means no provider answered. Under one voice, name each provider that answered (`outside → agy`). The `Setup:` line takes the bracketed note when `$RUN_DIR/claude-effort-fallback` exists.

- **Degraded.** When `unavailable` is not `none`, print `UNAVAILABLE — <reason>` after each such family (its failed lines say why: `QUOTA` after the back-offs, `ERROR`, `TIMEOUT`, `MALFORMED`, `NO REPLY`) and a banner above the verdict: *"⚠ Degraded: <families> did not answer; this verdict reflects <Families> only."* With one family left, add *"No other family checked its findings: its HIGHs stay contested."* The degradation is always explicit, never a silent pass.
- **Same-model caveat.** When no outside family (any family but `$LEAD_CLI` and `$LEAD_CLI-b`) is in `Families`, add one line under the Reviewers line: *"Note: same-model review (<lead leg> [+ <lead leg>-b]) — consensus here means independent contexts of the lead's one model, not two model families; the cross-model disagreement signal is weaker, and exact-fingerprint agreement inflates the auto-apply bucket."*
- **Snapshot stale.** When the block printed `⚠ SNAPSHOT STALE` (an embedded review whose tree moved, or could not be captured), add this banner above the verdict line: *"⚠ Snapshot stale: the working tree changed while this review ran, so the verdict is forced to REJECT (`snapshot_stale: true` in verdict.json) and no fix was applied. Re-run the review on the tree as it is now."*
- **Not read.** Repeat a `⚠ NOT READ` line above the verdict line (`unread_groups` in verdict.json).
- Repeat every `⚠ working tree changed …` line from 2d or 4c, and every other `⚠` note the block printed, as header notes — show them; do not block on them.

Then `exit $EXIT_CODE` where exit code comes from `verdict.json`.

---

## Failure modes

| Symptom | Likely cause | Mitigation |
|---|---|---|
| An outside call hangs (no reply yet) | A provider CLI stalled | `koji-timeout` ends each attempt at its deadline (its override, else 900 s at `high` and 1800 s at `xhigh`/`max`; agy always 1800 s). Without an override, a call that still works gets up to twice that; a one-voice call then tries the next provider. `$X.provider` (`outside.provider`, `agy-angle-3.provider`, `codex.cross.provider`, …) says who was tried and why each failed; each attempt's reply and stderr are in `$X.provider.<n>.<provider>.out` / `.err`, numbered per dispatch so a retry never overwrites them; codex's running transcript is in `….<n>.codex.events` and its raw stderr in `….<n>.codex.stderr`. Later one-voice calls skip a provider that timed out; a pinned call still runs it. |
| `agy reads this N KB prompt from a file` in the provider record | The prompt is over agy's ~190 KB inline limit (koji's cap: `KOJI_AGY_MAX_PROMPT`, 160000 bytes) | Expected: agy reads the whole prompt from a file in the checkout's git directory, removed afterwards. Linked worktrees and submodules too. |
| `codex reads this N-character prompt from a file` in the provider record | The prompt is over the 1,048,576 characters codex accepts inline (koji's cap: `KOJI_CODEX_MAX_PROMPT`) | Expected: codex reads the whole prompt from a file in the checkout's git directory, removed afterwards. |
| `agy skipped — … koji cannot write it into a git directory` | A big prompt, and the checkout's git directory is missing or not writable here | One voice: the next provider answers. Both outside voices: that agy call fails. Make the git directory writable for this session. |
| `both outside voices asked, but … not on PATH` | `VOICES=both` with one CLI missing | `final-legs` fell back to one voice, and the line says which CLI is missing. Install it for the pair. |
| `⚠ SNAPSHOT STALE`, verdict REJECT with `snapshot_stale: true` | An embedded (`/duet-impl`) review: the tree changed between Step 1's capture and a synthesizer call — a reviewer with shell access, or concurrent work | The verdict fails closed and Step 5 applies nothing. Re-run the final review on the tree as it is now. |
| An outside call exits 124 | The last provider tried hit the timeout. xhigh's 30-min wall per attempt isn't enough for very large diffs. | Re-run with smaller scope (name a closer `BASE`), or ask for verdict-only (`NO_AUTO_APPLY`) to at least get the report. |
| Outside-voice quota/rate-limit reply | No outside call could answer, and one hit its quota (5-hour limit). A quota on one provider alone moves a one-voice call to the next; in the pair, the other family still answers. | The call fails as `QUOTA`, never `[]`. Only when no outside call answered, or when a file group of a big diff has no outside reader (without the lead: on any quota), does the step back off `QUOTA_BACKOFF`s, once for the whole step, up to `QUOTA_MAX_WAITS`; at the cap a family with no answer is unavailable and the degraded banner says so; Step 6 names each group without an outside reader. |
| Outside voice exits 127 | No outside CLI your lead may use is on PATH (the preflight warns at run start) | `ERROR` → the outside family is unavailable → the degraded banner. Install one, or choose your own family as Reviewer B. |
| A lead reviewer returns prose, an array that fails `koji-duet-findings-check`, or never notifies | Prompt drift, or the model chose to chat | One retry per call with the format reminder; then that call fails and is left out, never `[]`. A family with no validated call is unavailable; with no family at all there is no verdict. Never run `koji-codex-classify` on a lead reviewer's output. |
| `⚠ working tree changed while a read-only reviewer was in flight` | A lead reviewer edited despite the read-only clause, or the user kept working | Unattributed by design. Inspect `git status`; if a reviewer edited, re-run the review on the intended snapshot. |
| `koji-duet-backend` exits 3: `duet setup file missing/invalid … run state lost` | `$RUN_DIR/duet-setup` is gone or unreadable — the run dir was cleaned, or a block ran with the wrong `RUN_DIR` substituted | Re-substitute `RUN_DIR`. If the file is truly gone, re-run the review — the helper never defaults on a lost file. |
| `⚠ koji-reviewer-<x> not installed` | The reviewer agent definitions were never linked (koji upgraded without re-running `setup`, or the session predates the install) | Reviewers ran on `general-purpose` at inherited effort; the Step 6 `Setup:` line says so. Run `setup`, restart the session. |
| `koji-duet-synthesize` exits 64 | A slot file passed but unreadable, a usage error, or a crash | No verdict is written, and Step 3 or 4c stops. Fix the cause its stderr line names and re-run that step — never triage by hand. |
| User chose "remember for repo" but the rule doesn't trigger next session | Consensus did not form again: a rule needs two families on one fingerprint PLUS the category | Intentional — a rule never auto-applies a single family's finding. |
| Step 2e writes an invalid `$LEAD_CLI.json` | The consolidation emitted non-array JSON | The findings check refuses it before the `mv`: fix your own JSON and re-write it. Sanity-read your own write before Step 3. |

## Related

- Autonomy principle: [../references/agent-autonomy.md](../references/agent-autonomy.md)
- Duet setup and reviewer backend (the tuple; families and legs; fan-out; read-only clause; quota rule): [../references/reviewer-backend.md](../references/reviewer-backend.md)
- Verdict JSON spec: [references/verdict-format.md](references/verdict-format.md)
- Reviewer prompt: [references/reviewer-prompt.md](references/reviewer-prompt.md)
- Angle lenses (fan-out): [references/claude-angles.md](references/claude-angles.md)
- The lead's angle consolidation (Step 2e): [references/claude-synthesis.md](references/claude-synthesis.md)
- Synthesizer: [koji/bin/koji-duet-synthesize](../bin/koji-duet-synthesize)
- Cleanup: `/wrap` removes `$SESSION_DIR/duet-rules.json` (session-scoped rules expire at wrap)
