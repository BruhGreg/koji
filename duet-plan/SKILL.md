---
name: duet-plan
description: "Multi-round planning dialogue between the lead agent and an outside voice (agy, codex or claude, never your own family). Saves the agreed plan to $DOCS_PATH/plans/, or revises a saved plan in place. Invocation requires the 'duet' keyword."
user-invocable: true
disable-model-invocation: false
allowed-tools:
  - Bash
  - Read
  - Write
  - Edit
  - Agent
  - AskUserQuestion
---

# /duet-plan

> Follows the [agent-autonomy principle](../references/agent-autonomy.md): agents resolve technical questions together; users see prompts only for policy choices and unresolved deadlocks.

## When to invoke

Use ONLY when the user explicitly types `/duet-plan`, says "duet plan", "duet-plan", "let's duet plan X", or similar — the `duet` keyword is required. Do NOT invoke on casual "let's plan" or "help me plan" phrases (too generic). Agents debate autonomously; user is escalated only when consensus stalls at the round limit.

Multi-round planning dialogue between you (the lead) and an outside voice. Each round, you draft/update a plan and the critic(s) critique — the outside voice (agy, codex or claude, never your own family), a fresh-context reviewer of your own family, or both, per the duet setup chosen at run start (see **Duet setup** below). The skill detects consensus via `VERDICT:` markers; when both agents emit `AGREE` in the same round, the plan is saved to `$DOCS_PATH/plans/<slug>.md` — or, on a run that starts from a saved plan, that plan is revised in place. Process artifacts (round drafts and critiques) stay in `/tmp` and are cleaned up at end of run.

## Preamble

```bash
source "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-source koji-detect
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-update-check $([ "${UNATTENDED:-}" = 1 ] && echo --notice)   # unattended: a notice, never the update question
# Outside-voice preflight: refuses to run when THIS session is itself inside
# another agent's harness (codex or agy — an outside voice cannot be the same
# model), prints the outside-voice order, and warns on a known-bad codex CLI.
# It runs for every strategy, `claude` too: inside such a harness the "fresh
# Claude" critic is that agent's model as well.
# Exit 78 = dispatch refused. It must STOP THE RUN, not just this block.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-preflight || exit $?
echo "=== koji duet-plan ==="
echo "Project: $PROJECT_NAME"
echo "Docs: $DOCS_PATH"
```

**If the preamble exits 78 — dispatch refused.** Its message says why. If it asks for the lead's family (an agy lead), run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead set <your model id>` once, then run the preamble again. Otherwise this shell belongs to a review koji started: stop the run and report *"outside review unavailable: <the message>; no outside process started. Missing coverage."* **Never substitute a fresh-context reviewer of the lead's own family** — the quota-substitution rule does not apply here. A failed Bash block does not halt the agent; stopping is your job.

## Arguments / topic extraction

The topic is whatever the user provided. Examples of how to extract it:

| User said | Topic |
|---|---|
| "duet plan how we add OAuth" | "how we add OAuth" |
| "let's duet plan refactoring the auth module" | "refactoring the auth module" |
| "duet-plan: migrate from postgres 14 to 15" | "migrate from postgres 14 to 15" |
| "duet plan" (no topic) | ask user once via AskUserQuestion |

**Intent, not flags** — koji skills read natural-language intent; there is no argv to parse. When the user's phrasing signals one of these, set the matching internal variable before Step 1; otherwise the default holds:

- **Round limit** → `ROUNDS`. The dialogue runs up to 5 rounds by default. If the user caps it ("at most 3 rounds", "two rounds max", "one quick round"), set `ROUNDS` to that number.
- **Slug override** → `SLUG`. The plan's filename slug is auto-derived from the topic. If the user names the file explicitly ("save it as oauth-migration", "call the plan X"), set `SLUG` to that name.
- **Keep process artifacts** → `KEEP`. The `/tmp` round drafts and critiques are cleaned up at end of run. If the user asks to keep them ("keep the scratch files", "don't clean up", "leave the round drafts for debugging"), set `KEEP=1`.
- **Start from a saved plan** → `SEED_PLAN`. By default round 1 is a fresh draft and the agreed plan is saved as a new file. If the user names an existing plan to review or harden ("duet plan, start from .koji/plans/auth.md", "harden the saved plan oauth-migration"), set `SEED_PLAN` to its path — a path as given, or `$DOCS_PATH/plans/<slug>.md` for a slug. The saved plan is round 1's draft, and the agreed plan is written back **in place** (Step 3). The topic is the user's own words about the goal, else the plan's first `# ` heading (Step 1 prints it). `SLUG` does not apply.
- **Unattended** → `UNATTENDED`. If the user will be away and wants no question ("unattended", "no prompts"), set `UNATTENDED=1` in the Preamble block and in front of Step 1's command: the run then asks nothing — no update or setup question, no checkpoint (the last round runs), and a deadlock locks the drafter's last plan with its open notes — and the result says so.

- **Duet setup from the phrase** → an overlay for the setup tuple. Fields the phrase states ("with both reviewers", "outside voice only", "at max", "quick rounds" → high, "claude reviewer on sonnet") are set (a phrase that names **one** provider — "use codex", "agy only" — sets `VOICES` to it: no other outside provider is called; a pair phrase — "agy and codex", "both outside voices" — sets `VOICES=both`); when the phrase fixes the strategy there is no setup question at all. See "Duet setup" below.

## Duet setup

Who critiques, at what effort, on which model is decided **at the start of this run** — one question, remembered — never from `.koji.yaml`. Full contract (the tuple, the resolution order, the dialog, agent definitions, mapping table, read-only clause, slot rule, quota rule): [`../references/reviewer-backend.md`](../references/reviewer-backend.md). Resolve it **before Step 1's block**: baseline (last pick, else defaults) → phrase overlay → if the strategy is still open and the run is not unattended, ask (*reuse* the last setup, or the dialog) → `EFFECTIVE`. The four strategies here (`codex` in a token, record or slot name means the outside-voice role — agy first, codex second; the provider record says which CLI answered):

- **`codex`** (default) — the outside voice critiques every round; consensus = drafter `AGREE` + outside-voice `AGREE`.
- **`claude`** — a **fresh-context reviewer of your own family** (never a fork) critiques every round; consensus = two contexts of your family agreeing, reported as `CONSENSUS REACHED at round N (claude-only)`. A quota escape hatch: same model family, weaker disagreement signal — the lock header records it.
- **`claude-then-codex`** — your own fresh-context reviewer critiques every round, and **every round that would lock is gated by one outside-voice call in the same round** (2c). Its `AGREE` locks; `PARTIAL`/`DISAGREE` sends the dialogue into another round against that critique. Clean case: exactly one outside-voice call per plan. Stateless — the only record is `round-N-backend.txt`, written before every dispatch.
- **`both`** — the outside voice **and** a fresh-context critique of your own family every round, in parallel, on the same draft; the drafter answers both critiques next round; consensus = drafter `AGREE` + outside-voice `AGREE` + own-family `AGREE`. No critic-to-critic cross-review here — the drafter reconciles.

**Quota rule.** An outside-voice `QUOTA` / `ERROR` / `TIMEOUT` (the wrapper's final state, after every provider in the order failed) on an *ordinary* round goes to a fresh reviewer of your own family at once, and the next round tries the whole order again; on a `both` round the lead critic already in flight fills the slot. The round that would lock is *final*: there a quota **waits** (`QUOTA_BACKOFF` × `QUOTA_MAX_WAITS`) and never substitutes. So a lock always carries an outside-voice verdict unless the strategy is `claude`.

**Both outside voices (`VOICES=both`, saved with the setup).** When both outside CLIs your lead may use are installed and the strategy is not `claude`, every dispatch of the outside voice also dispatches the other outside CLI, pinned. This second critic is **best-effort**: when it answers, consensus needs its `AGREE` too, and the drafter answers it; when it fails, the round goes on without it.

## Step 1 — Setup

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan start "<EFFECTIVE tuple>" "<topic>"
```

Put the variables of the request in front of the command, on the same line: `ROUNDS`, `SLUG`, `KEEP=1`, `SEED_PLAN`, `UNATTENDED=1`, `SETUP_RUN_ONLY=1` (the owner said "this run only" or "do not save"). A seeded run without a goal of its own takes an empty topic: the plan's heading fills it. The step checks and saves the setup, keeps the machine awake until Step 5, and prints `RUN_DIR=<folder>` and what comes next. Every later step takes that folder (write it in for `$RUN_DIR`) and does the same: **show its lines to the user, then do what it prints.** Exit 78 or 79 of any step stops the run; never substitute a reviewer for it.

## Step 2 — Dialogue loop (every call in the background)

**The owner says more about the topic during the run** (not the changed rule of a checkpoint or a deadlock: it has its own steps, below) → write the words to a file (Write tool) and run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan topic "$RUN_DIR" --add <file>` at once, then do what it prints: no consensus counts until every critic has read them. **The owner goes away** → `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan unattended "$RUN_DIR"`: no question from then on.

Each round: the drafter writes the plan, then the critics read it. Every call is a **background task**, so the user can go on with other work. After each launch, briefly tell the user what is running and **return control**. Go on only when a completion notification re-invokes you.

#### 2a. The draft (background)

`start` and `advance` print who writes the round's draft; `koji-plan draft "$RUN_DIR"` prints it again.

- **`DRAFTER … agent general-purpose, prompt <file>`** (Claude Code): **Call the `Agent` tool** with `run_in_background: true`, `subagent_type: general-purpose`, `description: Duet plan round <N>: draft`, `prompt`: `Read <file>: it is your whole task.` Tell the user: *"Round <N>: the drafter is writing the plan in the background. You can continue with other work."* Then return control.
- **`DRAFTER, round 1: you write the draft yourself`** (a Codex or agy lead has no Agent tool): write it with your file tool, as the prompt file says. In a later round `koji-plan draft` makes the call itself: run it in the foreground (a Codex call must not end with a child still running). On a failure, stop and tell the user; never write that draft yourself in its place.
- **`STEP BACK first`** (round 4): three rounds of patching drew new findings each time, so the round opens with a fresh reader. **Call the `Agent` tool** — a **fresh Agent context, never a fork** — with the printed agent, model and prompt, in the background, as 2b's Claude critic (`koji-lead-exec` under another lead). Write its reply where the step says, then run `koji-plan draft`.
- **A seeded run**: the saved plan is round 1's draft, ending `VERDICT: AGREE`: if every critic agrees in round 1, the plan locks unchanged. Go to 2b.

**The drafter writes the round file itself** and replies with its VERDICT line only. Never copy a plan out of a notification when the file exists: the `<result>` block shows `<` as `&lt;`, and a copy loses every `<!-- gate: … -->` marker. Only if the file is missing or empty and the reply holds the plan (the drafter's write was refused): write it with the Write tool, restoring `&lt;` and `&gt;`, then `&amp;`.

#### 2b. The critics (background)

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan prepare "$RUN_DIR"
```

It moves the drafter's `## Responses` to the run's ledger, records who reviews this round, and prints one line per call. On exit 1 do what it says about the draft, then run it again. Start **every** call that it prints before you return control:

- **`main`** (the outside voice) and **`second`** (the second outside critic, in pair mode) → the printed command, with `run_in_background: true`:

  ```bash
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan call "$RUN_DIR" main
  ```

- **`lead`: agent …** (a fresh reviewer of your own family) → **Call the `Agent` tool** — a literal tool call; do not narrate "spawning a reviewer" and write the critique yourself. A **fresh Agent context, never a fork**: a fork inherits the drafter's reasoning, which is exactly the blind spot an adversarial round exists to expose. `subagent_type` and `model` as printed (**omit `model`** when it is `inherit`), `description: Duet plan round <N>: critique`, `prompt`: `Read <the printed prompt file>: it is your whole task.`, `run_in_background: true`. Unknown type (agents not installed) → print `⚠ koji-reviewer-<x> not installed — run koji setup; falling back to general-purpose (inherit effort)`, `touch "$RUN_DIR/claude-effort-fallback"`, and dispatch `general-purpose`. On its notification, write the `<result>` text (restoring `&lt;` and `&gt;`, then `&amp;`) to the printed `….out`, then:

  ```bash
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan reply "$RUN_DIR"
  ```

  It asks for one more try when the last line is no VERDICT line. An agent that failed: `reply "$RUN_DIR" --failed "<why>"`, with one more try too.
- **`lead`: call … lead** (a Codex or agy lead, or a `critic=agy:…` setup) → the printed command, as `main`. It publishes its own reply. Under a Codex or agy lead start all printed calls in one shell call and `wait` for them ([agent-leads.md](../references/agent-leads.md)).

#### 2c. After each notification: check

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan check "$RUN_DIR"
```

`check` makes every decision of the round, and running it again is always safe. It waits until each call has a result. Then it says who reviewed the round, and prints the verdicts and one of:

| It prints | Do |
|---|---|
| `still runs` / `no reply yet` | Return control and wait for that notification |
| `start it now` | Start those calls, as in 2b. A killed call too: the same call uses a reply that is there |
| `⚠ outside voice <state> — round N reviewed by a fresh-context reviewer` | An ordinary round never waits for quota: the lead critic takes this one. Start it |
| `running the outside-voice lock gate` | The plan would lock on a review of your own family, so **exactly one outside call** decides first, in this same round, on the plan alone. Start it |
| `BACKOFF n/max` | Quota at the lock gate, which is final: never a substitute. The call waits by itself. Start it, and tell the user the time |
| `CONSENSUS REACHED at round N` | Step 3 |
| `No consensus` | 2d |
| `DEADLOCK (<route>)` | Deadlock |

Show each `⚠` line to the user. Never decide about the second outside critic yourself, never substitute for it, and never write a critique file by hand.

#### 2d. No consensus: the next round

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan advance "$RUN_DIR"
```

It prints the round and its draft (2a), `CHECKPOINT` or `DEADLOCK`. The drafter gets the critiques by path, the step back's proposal too. Then 2b again.

### Checkpoint

The round before the last ended without a lock: ask once with `AskUserQuestion`: *"Round <R-1> ended without a lock. Lock now, or run round <R>, the last?"*, with R the round that `advance` printed. The body: each voice's last verdict with its reason, the `Plan size:` line, and the step back's ROOT and SIMPLER lines when a `round-*-stepback.md` exists. Options:

1. **"Lock now: the open points go under ## Open notes"** → Step 3, which saves the last draft and its round's open points.
2. **"One more round (the last)"** → the command that `CHECKPOINT` printed for it, then as 2a.
3. **"Lock, then the arbiter (<who>) rules on the open points"** → as under Deadlock.

The body also says: *"To change a rule, write it as your own answer: the plan is locked, rewritten on that rule, and the arbiter rules."* → **A changed rule**, below.

### Deadlock

A step prints `DEADLOCK (<route>): <why>`: `limit` (the last round ended without consensus), `gate` (the outside voice's quota ran out at the lock gate) or `reviewer` (no critic gave a verdict). An unattended run asks nothing: the step says so, and Step 3 locks the last plan with its open notes. Else surface to the user via `AskUserQuestion`. This is the autonomy-doc "deadlocked planning consensus" case.

```
Question: "Planning consensus not reached after <the round limit> rounds. How to proceed?"
      (or: "The reviewer is unavailable — <why>. How to proceed?")
Body: include the last 2 rounds' verdicts, the `Plan size:` line and a 1-paragraph summary of the disagreement
Options:
  1. "Lock the drafter's last plan as-is (override the reviewer)"
  2. "Lock, then the arbiter (<who>) rules on the open points"   ← offered only for `limit`
  3. "Abort and discard"
     (for `limit`, the body also says how to change a rule, as at the checkpoint)
  4. "Wait and retry the outside-voice lock gate"   ← offered only for `gate`
     "One more round"   ← offered only for `limit`: any other route did not advance the round,
     and the new draft would overwrite this one
```

`DEADLOCK` printed the command of each option: **"One more round"** (`advance --more`), then as 2a; **"Wait and retry"** (`retry`), then as 2b.

**"Lock, then the arbiter rules"** → Step 3 as for "Lock now", then the [arbiter](references/judge.md) on the path it saved, then Step 4. `<who>` is what `koji-duet-setup resolve "$(head -n1 "$RUN_DIR/duet-setup")" arbiter` prints; the owner may name another CLI, model or effort. The same file resolves the open notes of any saved plan. Step 3 records unresolved notes as a dated erratum on unattended runs.

**A changed rule** (the owner's own answer says what must hold from now on) → Step 3 as for "Lock now", then "The owner changed a rule" in [judge.md](references/judge.md) on the path it saved, then the arbiter, then Step 4. An answer that only asks for one more round is not a rule.

**Options 1 and 2 lock, through Step 3**, which finds the last real draft itself. **Option 3** writes nothing: go to Step 5; on a seeded run, say that the saved plan is untouched.

The body lists every critic's verdict that counted: the main slot, the lead-family critic on `both`, and the second outside critic.

## Step 3 — Save the plan

On `CONSENSUS REACHED`, or when the user picked a lock at the checkpoint or the deadlock:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan save "$RUN_DIR"
```

It saves the last real draft with its `## Open notes`, records who reviewed each round in the front matter, and prints `SAVED: <path>` and the report of Step 6. Show the path to the user. On `SAVE FAILED: …` skip Step 4, run Step 5 (the run folder stays), then report the failure and the run folder instead of a lock.

If the plan is designed to be walked in parts with `/duet-impl`, add a `walks:` map to its front matter, so `--set-walk` can complete it.

## Step 4 — Research capture (optional, judgment-gated)

The multi-round dialogue often produces substantial investigation as a
byproduct of converging on the plan — web fetches, code reads, alternatives
weighed, dead-ends considered. Sometimes that byproduct is the higher-value
artifact (future you wants the model and reasoning, not just the plan).

Apply the criteria in [`../references/research-capture-eval.md`](../references/research-capture-eval.md)
to the dialogue that just happened. If the reference's signals fire (judgment,
not checkbox), surface the exit-prompt from that reference. Otherwise stay
silent — no prompt, no mention. An unattended run skips this step: it asks nothing.

If the user accepts, run the topic-overlap scan from
[`../references/research-capture-eval.md`](../references/research-capture-eval.md)
(Topic-overlap check + Naming convention sections) against `$RESEARCH_DIR`.
Then either:

- **Append** to the strongest overlap target — prepend a new
  `### YYYY-MM-DD` subsection under that file's `## Decisions`.
- **Write** a new content-area-named topic-file with the accumulating
  structure (`## Decisions` / `## Open questions` / `## Cross-refs`).

Existing topic-files take precedence — do not spawn a parallel file when a
strong overlap exists. The slug for new files is the agent-derived
content-area name (1-3 words, names the *thing being studied* — NOT the
planning session or skill that produced the finding). Auto-suffix on slug
collision only when overlap-scan returned no candidates yet the chosen
content-area name collides with an unrelated existing file.

## Step 5 — Cleanup

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan finish "$RUN_DIR"
```

## Step 6 — Report

Print the lines that `save` printed from `duet-plan: …` on: they are the summary, and the run folder is gone now. Repeat any `⚠ working tree changed …` line that fired. After a rewrite on the owner's rule or an arbiter's ruling, say what it changed. After **`SAVE FAILED`**, print `duet-plan: not saved — <the reason>` and `Run dir kept: <run dir>` instead.

If the user wants to immediately continue with `/duet-impl`, mention the locked path so they can pass it in.

## Failure modes

Every step says what is wrong and what comes next. These need more than its line:

| Symptom | Meaning | Do |
|---|---|---|
| `DEADLOCK (gate)` | The outside voice's quota did not come back at the lock gate | Option 4 starts the waits anew, with the same plan |
| Exit 124 in round after round | The prompt got too long, or the effort is too high for the deadline | A lower round limit, or `high` in the duet setup |
| `r3=claude+lock-gate`, `r2=both:outside-unavailable`, `r2=outside-quota-substituted` in the plan | Who really reviewed that round | Expected: the record says what happened |
| `(+codex skipped — …)` in the plan | The second outside critic failed, or timed out earlier in the run | Expected. After a first timeout a later round tries it once more |
| `⚠ working tree changed while a read-only reviewer was in flight` | The reviewer edited despite its read-only clause, or someone kept working | `git status`; discard reviewer edits, if any. The critique stands |
| `duet setup file missing/invalid … run state lost` | The run folder was cleaned, or the wrong `RUN_DIR` was used | Use the right folder. If it is gone, start again: a lost setup never becomes another strategy |
| `⚠ the plan changed during this run` | The saved plan was edited while the run was going | The plan is untouched, and the agreed version lies beside it. Merge by hand |
| `SAVE FAILED: …` | Nothing was written | The run folder stays, with every round's draft (and `seed-original.md` on a seeded run); save from there |
| `⚠ both outside voices asked — …; one outside voice`, or `both outside voices are saved, but strategy claude has no outside voice — no second critic this run` | The second CLI is not installed, or the strategy has no outside voice | The run goes on with one voice; the saved setup keeps the pair |

## Related

- Autonomy principle: [../references/agent-autonomy.md](../references/agent-autonomy.md)
- Duet setup and reviewer backend (the tuple; strategies; lock gate; quota rule; read-only clause): [../references/reviewer-backend.md](../references/reviewer-backend.md)
- Round prompt templates: [references/prompt-templates.md](references/prompt-templates.md)
- Downstream consumer: `/duet-impl` reads the saved plan and walks the gates
