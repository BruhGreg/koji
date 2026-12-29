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
- **Quota wait** → `QUOTA_BACKOFF` (seconds between two tries, default 900) and `QUOTA_MAX_WAITS` (how many, default 20): "retry every 10 minutes", "give up after an hour".
- **Known issues** → `$RUN_DIR/known-issues.md`. By default there is none. If the user or the plan names issues as already known and accepted, write the file with the Write tool right after Step 1's block, in the format and under the rules of "Known issues" in [`../references/reviewer-backend.md`](../references/reviewer-backend.md). If the invocation phrase carries `known issues: <path>` — `/duet-impl`'s embedded final review — set `KNOWN_ISSUES_FROM` to that path instead: Step 1 copies the file verbatim, and no new list is written.
- **Project rules** → `$RUN_DIR/rules.md`. Step 1 builds it, with no input from you. If the phrase carries `rules: <path>` (the embedded final review), set `RULES_FROM` to that path: Step 1 copies the file verbatim.
- **External patch** → When the parent supplies `external patch: <path>`, set `EXTERNAL_PATCH_FROM` to the exact path. Only the embedded final working-tree review accepts a frozen patch from its parent.
- **Excluded authoring families** → `$RUN_DIR/exclude-families`. If the phrase carries `exclude families: <path>` (an embedded review of a cross-lead run), set `EXCLUDE_FAMILIES_FROM` to that path: Step 1 copies it into `$RUN_DIR/exclude-families` before resolving legs.

**Duet setup** → `TUPLE` (`STRATEGY|OUTSIDE_EFFORT|CLAUDE_EFFORT|CLAUDE_MODEL|VOICES|FANOUT[|OVERRIDES]`). Resolve provider models, efforts and angle deadlines at run start. Full contract: [`../references/reviewer-backend.md`](../references/reviewer-backend.md). Resolve it **before Step 1's block**: (1) if the invocation phrase carries `duet setup: <tuple>` — `/duet-impl`'s embedded final review — validate it and use it verbatim: no overlay, no prompt, no save (`EMBEDDED=1`); (2) otherwise baseline (last pick, else defaults) → phrase overlay ("outside at max", "claude reviewer on sonnet", "both outside voices" → `VOICES=both`, "quick review" → high (its `none` fan-out is this run only, below), a fan-out phrase below; a phrase that names one provider — "use codex", "agy only" — sets `VOICES` to it: no other outside provider is called) → if the phrase did not fix the reviewers, ask: *reuse* the last setup, or the dialog. This skill's dialog asks **Reviewer B: outside voice (the outside_order walk) / both outside voices (your pair — only when both are on PATH) / your own family (same-model, quota escape hatch)** — an outside answer sets `VOICES` and keeps a saved `both` / `claude-then-codex` strategy as-is, your own family sets `claude` — then effort, model and the two-voice fan-out question in the shared dialog. Under `claude` the second family is `$LEAD_CLI-b`, a **fresh-context reviewer of your own family** (never a fork) on the same prompt: two contexts of one model agreeing is two readings by one model family, so the disagreement signal is weaker and exact-fingerprint agreement inflates the auto-apply bucket; Step 6 says so.

**Fan-out** → `FANOUT`. A family that fans out runs five angle reviewers (one lens each, `references/claude-angles.md`) instead of one pass — about 5× that family's cost. A diff above 300 KB is cut into groups of files, and every family then runs one reviewer for each group instead, also under `none` (one file cannot be cut: then the shapes above stay). `koji-duet-backend fanout` decides the fan-out per family in Step 2. `auto`, the default, keeps the old rule: the lead (the saved `claude` entry is its family) fans out at effort `max`, or under `inherit` when this session runs at `/effort max`. An outside family fans out only when its provider is pinned (both outside voices, or the one provider named), with the effort and deadline resolved for each angle. Use `claude-cli` for an outside Claude voice. A phrase that names families sets it in the Step 1 overlay, so the setup saves it: "fan out claude and agy, agy at high" → `claude+agy:high`. Depth words are this run only (`RUN_FANOUT` in Step 1): "full review" / "fan out" / "all angles" / "deep review" → `+claude` (adds Claude, keeps the saved entries); "quick review" / "lighter pass" / "save tokens" → `none` (the single pass is the lightest tier). "Default fan-out" saves `auto` again. An embedded review takes `FANOUT` from its tuple.

---

**Interrupted review or status request.** In the original worktree, with the saved `RUN_DIR`: `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record progress "$RUN_DIR"`. Report recorded checks, next action, observed process, quota wake target, elapsed time and recent activity separately. A target does not prove that a timer runs, and a job that koji does not see may still run in the harness.

To continue, run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record resume "$RUN_DIR"` **before Step 1**. On success keep the plan, the diff and every validated call. Then run `check` (with `cross` in Step 4c), and do what it prints. Start a missing lead call only when the harness no longer has it. If a quota timer was lost, wait the rest of its interval, then run `check` again. A saved verdict still needs its next step, a required cross-review included. Look for earlier edits before Step 5, and never repeat an apply action by yourself.

On a blocked resume keep the evidence and start a new review. Never infer a clean result from missing files.

## Step 1 — Scope the diff

Put the variables that the user's words set (see Arguments) in front of the command. `SETUP_RUN_ONLY=1`: the owner said "this run only" or "do not save". `SETUP_SOURCE`: where the tuple came from (saved, dialog, phrase). `EMBEDDED=1`: `/duet-impl` only.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review start "<EFFECTIVE tuple>"   # e.g. WORKTREE=1 SINCE=<sha> in front
```

It prints `RUN_DIR=<folder>`: every later step takes that path. `No diff to review` ends the run.

If the diff is above 5,000 lines or 300 KB and `EMBEDDED` is not `1` (a /duet-impl run never stops mid-way), confirm with the user via `AskUserQuestion` before proceeding: every family reads the whole diff, above 300 KB with one reviewer for each 300 KB.

---

## Step 2 — Launch every reviewer in parallel (all backgrounded)

**First, plan the calls.** The families: `$LEAD_CLI` (you; absent under `lead=off`: then no 2b and no 2e), then `outside` (one voice: the outside_order walk), or the two outside voices that your lead may use, each pinned (`agy` and `codex` under Claude Code; `../references/agent-leads.md` has the table), or `$LEAD_CLI-b` (strategy `claude`). Each family makes one pass or five angle passes; above 300 KB, one pass for each file group.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review plan "<RUN_DIR>" <1 when this session runs at /effort max, else 0>
```

It prints every call. Launch **all of them** as background tasks, each outside line as 2a and each lead line as 2b, before you return control. If you return early, the rest never start.

### 2a. An outside call

One background command (**`run_in_background: true`**) per outside line of `$RUN_DIR/calls`: `outside`, or a pinned `agy`, `codex` or `claude`, with the label of that line (`single` or a number). It sends the call, waits, checks the reply and publishes it. Its last line is the state.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review call "<RUN_DIR>" <leg> <label>
```

### 2b. A lead call — Agent tool (Claude Code) or `koji-lead-exec`, background

For each `$LEAD_CLI` or `$LEAD_CLI-b` line of `$RUN_DIR/calls`, **Call the `Agent` tool** (under a Codex or agy lead, run the prompt with `koji-lead-exec`, per `../references/agent-leads.md`) — a literal call; do not narrate a reviewer and write its findings yourself. Each reviewer runs in a **fresh Agent context, never a fork**: a fork inherits this session's view of the diff, the blind spot a reviewer exists to avoid.

- `subagent_type`: the agent that the plan printed for that line. Unknown type (agents not installed) → print `⚠ koji-reviewer-<x> not installed — run koji setup; falling back to general-purpose (inherit effort)`, `touch "$RUN_DIR/claude-effort-fallback"`, and re-dispatch with `general-purpose`. Every later lead call of the run uses it too (Claude Code only: other leads have no agents).
- `model`: omitted when the plan printed `inherit`; otherwise that value (`fable` / `opus` / `sonnet`)
- `description`: `Duet review: <leg>`, `Duet review: <leg> angle <N>` or `Duet review: <leg>-b`, where `<leg>` is `$LEAD_CLI` (`claude` under Claude Code)
- `prompt`: `Read <prompt file>: it is your whole task.` — the path that the plan printed for that line.
- `run_in_background`: `true`

Under strategy `claude`, `$LEAD_CLI-b` reads the same prompt in its own context: two readings by one model family, not two families. You never judge across families: you collect, and the synthesizer merges.

### 2c. Tell the user, then go

After **every** call is launched, tell the user what runs, that you come back with the verdict, and that they can keep working. Then **return control**. Do NOT poll, sleep or check on progress: each notification brings you back.

### 2d. On each notification: collect that call

`X` names a call's files: `$RUN_DIR/<leg>` (one pass), `$RUN_DIR/<leg>-angle-<N>` (an angle or a file group), `$RUN_DIR/<family>.cross` (a cross leg). **A call is done when it has a checked `$X.json`, or `$X.failed` with the reason.** Never write `[]` for a reply that you could not check.

**An outside call** has published itself. Read the last line of its output:
- `OK` → done. `RETRY` → run the same command again in the background: it asks for the array once more.
- `QUOTA`, `TIMEOUT`, `ERROR`, `MALFORMED` → that call failed. **An outside-voice quota is not zero findings**, and neither is an empty reply, a timeout or a missing CLI.
- Exit 2 → the call still runs: wait for its notification. Exit 78 or 79 → stop the run; do not substitute.

**A lead call**, on its Agent notification (or the end of the `koji-lead-exec` job): find the JSON array in the result, Write it to `$X.json.tmp` (no array: write nothing), then run

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review reply "<RUN_DIR>" <leg> <label>   # --failed "NO REPLY" for a call that never notifies
```

It checks and publishes the array. On `RETRY` make the same call again, with the line that it prints added to the prompt. Never run `koji-codex-classify` on such a reply. When every other call has been in for an unreasonably long time, give up on a silent call with `--failed "NO REPLY"`.

**Then check the step**, after every collection:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review check "<RUN_DIR>"          # Step 4c: check "<RUN_DIR>" cross
```

- **`WAIT`** → return control.
- **`LOST`** or **`ENDED`** → do now what the line says for the calls that it names, in the background.
- **`BACKOFF`** → tell the user *"outside voice quota/rate-limit — backing off <s>s, retry <k>/<max>"*, run a background `sleep` of that many seconds and return control. When it ends, run every call that the line listed, all at once.
- **`NONE`** → no family answered: print `ERROR: no reviewer completed — no verdict` and stop before Step 3.
- **`DONE`** → Step 2e when your family ran the five angles, then Step 3. A family with no answer goes on as unavailable, and Step 6 names it.

> **STOP — the synthesizer is the gate; do not triage by hand.** With every call done, your ONLY next action is **Step 3** (`koji-duet-synthesize`; after 2e when your family ran the five angles). **You MUST run `koji-duet-synthesize` before you assess, triage, or apply ANY finding.** Reading the raw findings and deciding what to fix yourself — skipping Step 3 — is the single most common failure of this skill. It is not a faster path to the same verdict; it is a *different, worse* one:
>
> - The synthesizer computes `high_consensus` — **which findings two families actually agree on.** Hand-triage fabricates that judgment from one model reading the others' output.
> - The synthesizer arms the cross-review gate (`cross_review_required`). Skip it and a solo HIGH — exactly the case where one family flags a bug the others cleared — ships on a single model's word, with no second-model check. That cross-review is the whole reason this skill runs more than one family.
>
> **There is no verdict without the synthesizer.** Do not write a summary, do not open the Edit tool, do not "just apply the obvious ones." Run Step 3.

### 2e. Consolidate the lead's angles (when the lead fanned out)

Skip this step when the lead ran one pass (`$LEAD_CLI.json` came from 2d), when the diff was cut into file groups (`$RUN_DIR/diff.groups`: Step 3 merges them), or when no lead angle validated (the lead family is then unavailable).

Otherwise **you (the main agent) consolidate the validated `$RUN_DIR/$LEAD_CLI-angle-<N>.json` files into one `$RUN_DIR/$LEAD_CLI.json`** — yourself, NOT via a subagent: it is judgment work, and you hold the diff and the task intent. Follow `references/claude-synthesis.md`: pool, semantically dedup, treat cross-angle disagreement as signal, verify each survivor against the diff, assign final severity + `suggested_fix`. **The lead's angles only, never another family's slot**: an outside family's angles merge mechanically in the synthesizer, by exact fingerprint. Write the array to `$RUN_DIR/$LEAD_CLI.json.tmp` via the Write tool (`[]` if nothing survives), then run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review reply "<RUN_DIR>" lead merged`. A failed check is **your own output** — fix the JSON (every entry needs severity, file, integer line, category, description) and re-write it; never substitute `[]` for findings you actually have.

> **Fan-out priming trap.** You just hand-consolidated your angles in 2e — that was the **last** manual-judgment step in this run. 2e produces `$LEAD_CLI.json`; it does **not** decide what to fix. Do not let "I already did the synthesis myself" bleed into hand-triaging the verdict — the Step 2d STOP guard applies here unchanged. Run **Step 3** (`koji-duet-synthesize`) next; it, not you, computes consensus and arms the cross-review.

---

## Step 3 — Synthesize

With every call done, this is your next action: not triage, not the Edit tool.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review synth "<RUN_DIR>"
```

It prints the verdict and `cross_review_required`. **A verdict with the suffix `-PRELIMINARY` means: your NEXT action is Step 4.** Do not skip to Step 5 or 6; Step 5 refuses to run while a cross-review is owed.

---

## Step 4 — Cross-review pass (hard-gated on `cross_review_required`)

A finding of MEDIUM or higher that one family raised is checked once by the next family that answered. Low findings are not. When `cross_review_required` is `false`, skip this step. When it is `true`, you MUST run it. Each checker reads only findings that it did not raise, in its own context, and answers `AGREE-HIGH`, `AGREE-MEDIUM`, `AGREE-LOW`, `DISAGREE` or `NEEDS-MORE-CONTEXT`. You collect and synthesize again; you never judge. `$LEAD_CLI` and `$LEAD_CLI-b` are two separate fresh contexts: do not merge them into one agent.

### 4a. Write the cross legs

This writes one prompt for each family that has findings to check, and prints each leg:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review cross "<RUN_DIR>"
```

### 4b. Dispatch every cross leg (background)

**An outside checker** (`agy`, `codex` or `claude`), with **`run_in_background: true`**:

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

**Single pass only.** Do not loop. A cross leg that failed adds nothing: its findings stay solo, and Step 6 lists the reason. A degraded cross-review is never a silent pass.

---

## Step 5 — Auto-apply prompt (skipped when `NO_AUTO_APPLY` is set)

**Gate first:**

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review apply-check "<RUN_DIR>"
```

Exit 1: the line names the step to go back to. Print no summary. `APPLY: skip` (verdict only, a stale snapshot, or a file group that no one read): leave verdict.json as it is and go to Step 6. `APPLY: ask`: go on; it printed the two rule files.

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

Collect what each family did. Exit 1: the line names the step to go back to, and there is no summary yet.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review report "<RUN_DIR>"
```

Print a markdown summary to the user:

```
duet-review verdict: <VERDICT>

Setup:     <koji-duet-setup summary of $RUN_DIR/duet-setup> [(claude effort fell back to inherit — agents not installed)]
Reviewers: <family> (<one pass | k/5 angles | k/<N> file groups>, <effort>[; <provider> <effort>][; cross: <provider> <effort>]) [UNAVAILABLE — <reason>] · …
Yield:     <the Yield line>
Diff: <N> lines  base=<base>  head=<sha>

Consensus high (X):   <list — auto-applied / held by user / failed apply>
Contested high (Y):   <list>
Medium (Z):           <list>
Low (W):              <list>

Output JSON: <RUN_DIR>/verdict.json
Exit code: <0|1|2>
```

`Reviewers:` names every family of `$RUN_DIR/legs`, from these lines: its shape and effort (Step 2), how many of its calls validated (`agy 3/5 angles`, `agy 2/3 file groups`), and for an outside family the first two words of its records' line 1 — `<provider> <effort>`, where agy's effort may be clamped below the setup's; `none` means no provider answered. Under one voice, name each provider that answered (`outside → agy`). The `Setup:` line takes the bracketed note when `$RUN_DIR/claude-effort-fallback` exists.

- **Degraded.** When `unavailable` is not `none`, print `UNAVAILABLE — <reason>` after each such family (its failed lines say why: `QUOTA` after the back-offs, `ERROR`, `TIMEOUT`, `MALFORMED`, `NO REPLY`) and a banner above the verdict: *"⚠ Degraded: <families> did not answer; this verdict reflects <Families> only."* With one family left, add *"No other family checked its findings: its HIGHs stay contested."* The degradation is always explicit, never a silent pass.
- **Same-model caveat.** When no outside family (any family but `$LEAD_CLI` and `$LEAD_CLI-b`) is in `Families`, add one line under the Reviewers line: *"Note: same-model review (<lead leg> [+ <lead leg>-b]) — consensus here means independent contexts of the lead's one model, not two model families; the cross-model disagreement signal is weaker, and exact-fingerprint agreement inflates the auto-apply bucket."*
- **Snapshot stale.** When it printed `⚠ SNAPSHOT STALE` (an embedded review whose tree moved, or could not be captured), add this banner above the verdict line: *"⚠ Snapshot stale: the working tree changed while this review ran, so the verdict is forced to REJECT (`snapshot_stale: true` in verdict.json) and no fix was applied. Re-run the review on the tree as it is now."*
- **Not read.** Repeat a `⚠ NOT READ` line above the verdict line (`unread_groups` in verdict.json).
- Repeat every `⚠ working tree changed …` line from 2d or 4c, and every other `⚠` note, as header notes — show them; do not block on them.

Then `exit $EXIT_CODE` where exit code comes from `verdict.json`.

---

## Failure modes

| Symptom | Likely cause | Mitigation |
|---|---|---|
| An outside call hangs (no reply yet) | A provider CLI stalled | `koji-timeout` ends each attempt at its deadline (its override, else 900 s at `high` and 1800 s at `xhigh`/`max`; agy always 1800 s). Without an override, a call that still works gets up to twice that; a one-voice call then tries the next provider. `$X.provider` (`outside.provider`, `agy-angle-3.provider`, `codex.cross.provider`, …) says who was tried and why each failed; each attempt's reply and stderr are in `$X.provider.<n>.<provider>.out` / `.err`, numbered per dispatch so a retry never overwrites them; codex's running transcript is in `….<n>.codex.events` and its raw stderr in `….<n>.codex.stderr`. Later one-voice calls skip a provider that timed out; a pinned call still runs it. |
| `agy skipped — … koji cannot write it into a git directory` | A big prompt, and the checkout's git directory is missing or not writable here | One voice: the next provider answers. Both outside voices: that agy call fails. Make the git directory writable for this session. |
| `⚠ SNAPSHOT STALE`, verdict REJECT with `snapshot_stale: true` | An embedded (`/duet-impl`) review: the tree changed between Step 1's capture and a synthesizer call — a reviewer with shell access, or concurrent work | The verdict fails closed and Step 5 applies nothing. Re-run the final review on the tree as it is now. |
| An outside call exits 124 | The last provider tried hit the timeout. xhigh's 30-min wall per attempt isn't enough for very large diffs. | Re-run with smaller scope (name a closer `BASE`), or ask for verdict-only (`NO_AUTO_APPLY`) to at least get the report. |
| `⚠ working tree changed while a read-only reviewer was in flight` | A lead reviewer edited despite the read-only clause, or the user kept working | Unattributed by design. Inspect `git status`; if a reviewer edited, re-run the review on the intended snapshot. |
| `⚠ koji-reviewer-<x> not installed` | The reviewer agent definitions were never linked (koji upgraded without re-running `setup`, or the session predates the install) | Reviewers ran on `general-purpose` at inherited effort; the Step 6 `Setup:` line says so. Run `setup`, restart the session. |
| `koji-duet-synthesize` exits 64 | A slot file passed but unreadable, a usage error, or a crash | No verdict is written, and Step 3 or 4c stops. Fix the cause its stderr line names and re-run that step — never triage by hand. |

## Related

- Autonomy principle: [../references/agent-autonomy.md](../references/agent-autonomy.md)
- Duet setup and reviewer backend (the tuple; families and legs; fan-out; read-only clause; quota rule): [../references/reviewer-backend.md](../references/reviewer-backend.md)
- Verdict JSON spec: [references/verdict-format.md](references/verdict-format.md)
- Reviewer prompt: [references/reviewer-prompt.md](references/reviewer-prompt.md)
- Angle lenses (fan-out): [references/claude-angles.md](references/claude-angles.md)
- The lead's angle consolidation (Step 2e): [references/claude-synthesis.md](references/claude-synthesis.md)
- Synthesizer: [koji/bin/koji-duet-synthesize](../bin/koji-duet-synthesize)
- Cleanup: `/wrap` removes `$SESSION_DIR/duet-rules.json` (session-scoped rules expire at wrap)
