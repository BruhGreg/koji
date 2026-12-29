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
- **Unattended** → `UNATTENDED`. If the user will be away and wants no question ("unattended", "no prompts"), set `UNATTENDED=1` in the Preamble block and in Step 1's block: the run then asks nothing — no update or setup question, no checkpoint (the last round runs), and a deadlock locks the drafter's last plan with its open notes — and the result says so.

- **Duet setup from the phrase** → an overlay for the setup tuple. Fields the phrase states ("with both reviewers", "outside voice only", "at max", "quick rounds" → high, "claude reviewer on sonnet") are set (a phrase that names **one** provider — "use codex", "agy only" — sets `VOICES` to it: no other outside provider is called; a pair phrase — "agy and codex", "both outside voices" — sets `VOICES=both`); when the phrase fixes the strategy there is no setup question at all. See "Duet setup" below.

## Duet setup

Who critiques, at what effort, on which model is decided **at the start of this run** — one question, remembered — never from `.koji.yaml`. Full contract (the tuple, the resolution order, the dialog, agent definitions, mapping table, read-only clause, slot rule, quota rule): [`../references/reviewer-backend.md`](../references/reviewer-backend.md). Resolve it **before Step 1's block**: baseline (last pick, else defaults) → phrase overlay → if the strategy is still open and the run is not unattended, ask (*reuse* the last setup, or the dialog) → `EFFECTIVE`. The four strategies here (`codex` in a token, record or slot name means the outside-voice role — agy first, codex second; the provider record says which CLI answered):

- **`codex`** (default) — the outside voice critiques every round; consensus = drafter `AGREE` + outside-voice `AGREE`.
- **`claude`** — a **fresh-context reviewer of your own family** (never a fork) critiques every round; consensus = two contexts of your family agreeing, reported as `CONSENSUS REACHED at round N (claude-only)`. A quota escape hatch: same model family, weaker disagreement signal — the lock header records it.
- **`claude-then-codex`** — your own fresh-context reviewer critiques every round, and **every round that would lock is gated by one outside-voice call in the same round** (2c). Its `AGREE` locks; `PARTIAL`/`DISAGREE` sends the dialogue into another round against that critique. Clean case: exactly one outside-voice call per plan. Stateless — the only record is `round-N-backend.txt`, written before every dispatch.
- **`both`** — the outside voice **and** a fresh-context critique of your own family every round, in parallel, on the same draft; the drafter answers both critiques next round; consensus = drafter `AGREE` + outside-voice `AGREE` + own-family `AGREE`. No critic-to-critic cross-review here — the drafter reconciles.

**Quota rule.** An outside-voice `QUOTA` / `ERROR` / `TIMEOUT` — the wrapper's final state, after every provider in the order failed — on an *ordinary* round is re-run immediately by the Claude backend (visible `⚠`, recorded as `codex-*-substituted`), and the next round tries the whole order again; on a `both` round the Claude critique already in flight fills the slot instead (`both:codex-unavailable`) — never a second Claude. The round that would lock is *final*: there an outside-voice quota **waits** (`QUOTA_BACKOFF` × `QUOTA_MAX_WAITS`, the same knobs `/duet-impl` uses) and never substitutes — so a lock always carries an outside-voice verdict unless the strategy is `claude`.

**Both outside voices (`VOICES=both`, saved with the setup).** When both outside CLIs your lead may use are installed and the strategy is not `claude`, the second critic is **best-effort**: every dispatch of the outside voice also dispatches the other outside CLI, pinned (2b, pair mode); its critique counts when it answered `OK` — also when the main walk fell back to the same CLI (a `⚠` note). Then consensus needs its `AGREE` too, and the drafter answers it. When it does not count (a failure, a timeout earlier in the run), the round goes on exactly as without pair mode — the main slot still gates every lock. `bin/koji-plan-pair` makes every decision about it.

**Prose, not JSON.** Unlike `/duet-review` and `/duet-impl`, this skill's codex output is a prose critique ending in a `VERDICT:` line. Its codex leg dispatches with `--expect verdict` (a provider whose reply has no VERDICT line hands the prompt to the next one) and classifies with `koji-codex-classify … --prose`, which accepts exit 0 + a VERDICT line as `OK` *before* any quota-marker scan. Never copy the JSON-mode 5-state branch from those skills into this one — a healthy critique that merely *mentions* quota would be labeled `QUOTA` (this happened live) and every good round would fail.

## Step 1 — Setup

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan start "<EFFECTIVE tuple>" "<topic>"
```

Put the variables of the request before the command: `ROUNDS`, `SLUG`, `KEEP=1`, `SEED_PLAN`, `UNATTENDED=1`, `SETUP_RUN_ONLY=1` (the owner said "this run only" or "do not save"). A seeded run without a goal of its own takes an empty topic: the plan's heading fills it. The step checks and saves the setup, keeps the machine awake until Step 5, and prints `RUN_DIR=<folder>` and what comes next. Every later step takes that folder and does the same: **show its lines to the user, then do what it prints.** Exit 78 or 79 of any step stops the run; never substitute a reviewer for it.

## Step 2 — Dialogue loop (both agents run in background)

Each round has two model calls (you draft, then the reviewer critiques); round 1 of a run seeded from a saved plan has no draft call — the saved plan is the draft. Both run as **background tasks** so the user can keep working on other things while the dialogue progresses. After each launch, briefly tell the user what's running and **return control**. Resume processing only when the harness re-invokes you with a completion notification.

Sequence within a round is fixed (the reviewer needs your draft to critique it), so the two background calls happen back-to-back, not in parallel. But across the round's launches, the user is free.

Implement as a counter starting at 1. Repeat until consensus or round limit.

Below, "the Claude critic" and the Claude leg mean a fresh reviewer of your own CLI (under a Codex or agy lead, run with `koji-lead-exec`). Its file is `round-N-$LEAD_CLI-critique.md`. Set `LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1` in any block that names a lead file.

#### 2a. The draft (background)

`start` and `advance` print who writes the round's draft; `koji-plan draft "$RUN_DIR"` prints it again.

- **`DRAFTER … agent general-purpose, prompt <file>`** (Claude Code): **Call the `Agent` tool** with `run_in_background: true`, `subagent_type: general-purpose`, `description: Duet plan round <N>: draft`, `prompt`: `Read <file>: it is your whole task.` Tell the user: *"Round <N>: the drafter is writing the plan in the background. You can continue with other work."* Then return control.
- **`DRAFTER, round 1: you write the draft yourself`** (a Codex or agy lead has no Agent tool): write it with your file tool, as the prompt file says. In a later round `koji-plan draft` makes the call itself: run it in the foreground (a Codex call must not end with a child still running). On a failure, stop and tell the user; never write that draft yourself in its place.
- **`STEP BACK first`** (round 4): three rounds of patching drew new findings each time, so the round opens with a fresh reader. **Call the `Agent` tool** — a **fresh Agent context, never a fork** — with the printed agent, model and prompt, in the background, as 2b's Claude critic (`koji-lead-exec` under another lead). Write its reply where the step says, then run `koji-plan draft`.
- **A seeded run**: the saved plan is round 1's draft, ending `VERDICT: AGREE`: if every critic agrees in round 1, the plan locks unchanged. Go to 2b.

**The drafter writes the round file itself** and replies with its VERDICT line only. Never copy a plan out of a notification when the file exists: the `<result>` block shows `<` as `&lt;`, and a copy loses every `<!-- gate: … -->` marker. Only if the file is missing or empty and the reply holds the plan (the drafter's write was refused): write it with the Write tool, restoring `&lt;` and `&gt;`, then `&amp;`.

#### 2b. Reviewer critiques (background)

Resolve and **record this round's backend before dispatch**. The file is the only durable record across Bash blocks (each block is a fresh shell), Step 3 builds the lock header from these files, and 2c reads it to decide whether a lock needs the codex gate:

```bash
LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1   # the lead's own CLI: claude | codex | agy
ROUND=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop get "$RUN_DIR" plan round) || exit 1   # 2e reuses this block: the round is the run's
# The drafter's `## Responses` go to ledger.md (the settled points every critic
# reads), never into the plan a critic reviews or Step 3 saves.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop split "$RUN_DIR" "$ROUND" || exit 1
LEAD_FILE="$RUN_DIR/round-${ROUND}-${LEAD_CLI}.md"
CRITIQUE_FILE="$RUN_DIR/round-${ROUND}-critique.md"   # the critique SLOT — both backends write here; koji-duet-verdict reads it
# Every leg stops here: the codex legs re-check in their own shells, the Claude
# leg has no such check, and a critic handed no draft can honestly AGREE.
grep -q '[^[:space:]]' "$LEAD_FILE" 2>/dev/null || { echo "FATAL: plan draft missing or empty ($LEAD_FILE) — the drafter wrote no file; not dispatching a critique of nothing" >&2; exit 1; }

# The lock-gate state lives ON DISK in the round's backend record, never in a
# shell variable: each Bash block is a fresh shell, and a dropped in-memory flag
# here would re-resolve the backend to claude, overwrite the record 2c just
# wrote, and loop the gate forever. `*+lock-gate` ⇒ 2c armed the gate for
# this round; anything else ⇒ an ordinary round.
case "$(cat "$RUN_DIR/round-${ROUND}-backend.txt" 2>/dev/null)" in
  *+lock-gate)
    ROUND_BACKEND=codex; LOCK_GATE=1 ;;   # the lock gate is always the outside voice; do NOT rewrite the record
  *)
    # The run's setup file is authoritative; a missing file is lost run state (exit 3), never "codex".
    ROUND_BACKEND=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-backend plan-round "$RUN_DIR/duet-setup") || exit 1   # codex | claude | both
    printf '%s\n' "$ROUND_BACKEND" > "$RUN_DIR/round-${ROUND}-backend.txt"
    LOCK_GATE=0 ;;
esac
echo "Round $ROUND reviewer: $ROUND_BACKEND (lock gate: $LOCK_GATE)"
```

Then **run the leg(s) matching `ROUND_BACKEND`**. Every leg builds its prompt deterministically through `bin/koji-plan-prompt` from `$PROMPT_TEMPLATES` (`main`, `second`, `lead`, or `gate` at the lock gate) — preserving the prior critique, cold lock gate, settled points and read-only clause without hand-assembly. The backend never changes the reviewer template. `codex` and `claude` write the critique to `$CRITIQUE_FILE` — the slot. **`both` runs the two legs in parallel** on the same draft: the codex leg writes the slot, the Claude leg writes `$RUN_DIR/round-${ROUND}-${LEAD_CLI}-critique.md` — two families never share a file (the slot rule). Dispatch both before returning control; collect each on its own notification. **A leg that is merely pending is not unavailable**: after the first notification, if the other leg has no terminal result yet (codex: no `.exit` file classified; Claude: no result), confirm what arrived and return control — the next notification re-invokes you. Degrade only on a terminal failure (codex non-`OK` state; Claude missing VERDICT twice). 2c runs once both families have a terminal result.

##### 2b — pair mode: the second outside critic (when `$RUN_DIR/outside-pair` exists)

Every dispatch of the codex leg below — an ordinary round, a `both` round, the lock gate, a gate retry, deadlock option 4 — is then a **paired attempt**. `bin/koji-plan-pair` makes every decision about the second critic; never improvise one.

1. **Begin, in the foreground, before launching anything:**

   ```bash
   : "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
   PAIR_RC=0; "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-pair begin "$RUN_DIR" "$ROUND" || PAIR_RC=$?
   echo "pair begin: $PAIR_RC"   # 0 launch both · 1 launch the main slot only · 2 wait
   ```

   `2` → a leg of this round's previous attempt is still running: return control and wait for its notification. `0` → launch the codex leg's block below **and** the second block. `1` → the codex leg's block only (the second critique is counted — final for this draft — or skipped).
2. **The second block** (Bash, `run_in_background: true`):

   ```bash
   : "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
   : "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
   : "${ROUND:?ROUND unset — re-substitute it in this block}"
   LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$RUN_DIR/outside2/round-${ROUND}.md.exit" 79 "the lead is unknown"
   S2="$RUN_DIR/outside2/round-${ROUND}.md"
   # The draft, derived here — a fresh shell has no LEAD_FILE, and a prompt
   # built around an empty `cat` would ask the critic to review nothing.
   LEAD_FILE="$RUN_DIR/round-${ROUND}-${LEAD_CLI}.md"
   [ -s "$LEAD_FILE" ] || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$S2.exit" 79 "plan draft missing or empty — not dispatching a critique of nothing"
   # The provider comes from the run dir, never a variable: --only "" would walk the whole order.
   P2=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-pair pin "$RUN_DIR") \
     || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$S2.exit" 79 "no pinned provider for the second outside critic"
   # Build the filled "## REVIEWER — every round" prompt deterministically (cold at the lock gate).
   PROMPT_MODE=second
   case "$(cat "$RUN_DIR/round-${ROUND}-backend.txt" 2>/dev/null)" in *+lock-gate) PROMPT_MODE=gate ;; esac
   "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-prompt "$PROMPT_MODE" "$RUN_DIR" "$ROUND" --project-root "$PROJECT_ROOT" --out "$S2.prompt" >/dev/null \
     || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$S2.exit" 79 "failed to build the second outside critic prompt"
   EFFORT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup field "$(head -n1 "$RUN_DIR/duet-setup")" 2) \
     || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$S2.exit" 79 "cannot read the run's duet setup — effort unresolved"
   case "$EFFORT" in high) TIMEOUT=900 ;; *) TIMEOUT=1800 ;; esac
   # The record lives in outside2/, so this dispatch's timeout-breaker marks never touch the main walk's.
   "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-exec "$TIMEOUT" "$EFFORT" "$PROJECT_ROOT" "$S2.provider" --expect verdict --only "$P2" --setup "$RUN_DIR/duet-setup" \
     < "$S2.prompt" > "$S2.raw" 2> "$S2.err"
   CE=$?; echo "$CE" > "$S2.exit"
   ```

3. **On its notification:** `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-pair collect "$RUN_DIR" "$ROUND"`. Exit 2 (`PENDING`) → wait for its notification. Exit 78 or 79 stops the run, exactly as the main slot's do; anything else is recorded (`ok`, or `skipped — …`). **Never substitute** for the second slot: a skipped second critic is not an error.
4. **The pair barrier.** Before 2c, before a lock-gate retry, before advancing the round (including after a main-slot `ERROR`/`TIMEOUT` at the gate), before the deadlock prompt, and before Step 3, run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-pair verdict "$RUN_DIR" "$ROUND"`. `PENDING` (exit 2) → return control and wait for the second slot's notification. `MISSING` (exit 3: the main slot ran this round, the second never did) → `koji-plan-pair begin "$RUN_DIR" "$ROUND" --second-only`: exit 0 → launch the second block; exit 1 → launch nothing, and run `verdict` again. Only then go on.

##### 2b — codex leg: the outside voice (`ROUND_BACKEND=codex`)

```bash
# Fresh shell: these come from earlier blocks and are EMPTY here unless the
# agent re-substitutes them. Unset, they do not fail — they build a prompt with
# a hole in it, or write output to the wrong path, and the reviewer's honest
# answer to the wrong question then classifies as a clean pass.
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
: "${ROUND:?ROUND unset — re-substitute it in this block}"
LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$RUN_DIR/round-${ROUND}-critique.md.exit" 79 "the lead is unknown"
LEAD_FILE="$RUN_DIR/round-${ROUND}-${LEAD_CLI}.md"
CRITIQUE_FILE="$RUN_DIR/round-${ROUND}-critique.md"
rm "$CRITIQUE_FILE.exit" 2>/dev/null || :   # an early collect must not read an older call's status
[ -s "$LEAD_FILE" ] || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$CRITIQUE_FILE.exit" 79 "plan draft missing or empty — not dispatching a critique of nothing"
# Prompt goes to a file via koji-plan-prompt and the outside voice reads it from
# stdin: avoids ARG_MAX / E2BIG and hand-assembled template drift (cold at lock gate).
PROMPT_TXT="$CRITIQUE_FILE.prompt"
PROMPT_MODE=main
case "$(cat "$RUN_DIR/round-${ROUND}-backend.txt" 2>/dev/null)" in *+lock-gate) PROMPT_MODE=gate ;; esac
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-prompt "$PROMPT_MODE" "$RUN_DIR" "$ROUND" --project-root "$PROJECT_ROOT" --out "$PROMPT_TXT" >/dev/null \
  || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$CRITIQUE_FILE.exit" 79 "failed to build the reviewer prompt"
# Fresh shell: the effort comes from the run's setup file, not a Step 1 variable.
EFFORT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup field "$(head -n1 "$RUN_DIR/duet-setup")" 2) \
  || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$CRITIQUE_FILE.exit" 79 "cannot read the run's duet setup — effort unresolved"
case "$EFFORT" in high) TIMEOUT=900 ;; *) TIMEOUT=1800 ;; esac   # derived, not re-defaulted: an unexported TIMEOUT=900 does not cross a shell boundary

[ -z "${WAIT:-}" ] || sleep "$WAIT"   # a lock-gate quota retry sets WAIT="${QUOTA_BACKOFF:-900}"
# The wrapper walks the outside-voice order (outside_order) and writes who
# answered to the .provider record; collection prints it, Step 3 saves it.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-exec "$TIMEOUT" "$EFFORT" "$PROJECT_ROOT" "$CRITIQUE_FILE.provider" --expect verdict --setup "$RUN_DIR/duet-setup" \
  < "$PROMPT_TXT" > "$CRITIQUE_FILE.raw" 2> "$CRITIQUE_FILE.err"
CE=$?; echo "$CE" > "$CRITIQUE_FILE.exit"
# Exit 78 is a refusal, NOT a reviewer failure: stop the run, report
# missing coverage, and do not substitute a Claude reviewer. An `if` block, not
# `[ ... ] && ...`: as the last command of the block the && form returns 1 on a
# SUCCESSFUL review, so the harness would report every good dispatch as failed.
if [ "$CE" = "78" ]; then
  echo "FATAL: dispatch refused (exit 78, reason above) — stop the run, do not classify, do not substitute" >&2
fi
```

Run this Bash block with **`run_in_background: true`**. Tell the user: *"Round $ROUND: the outside voice critiquing in the background."* Then return control.

When the notification arrives, **classify in prose mode** — `--prose` is mandatory here (see "Reviewer backend": this output is a prose critique, and without `--prose` a healthy critique that mentions quota is labeled `QUOTA`):

```bash
# 78 is a refusal, not a reviewer state. It must be caught BEFORE the
# classifier, which would call it ERROR and route it into Claude substitution —
# the one substitution that is never valid, because inside another agent's
# harness the substitute is Reviewer A. Stop the run instead.
# A MISSING status file is terminal too, not ERROR: the dispatch block died
# before recording anything, and koji-codex-classify defaults a missing file to
# 1 — which is the substitution path. No status means no review happened.
CRITIQUE_FILE="$RUN_DIR/round-${ROUND:?ROUND unset — re-substitute it in this block}-critique.md"   # fresh shell: the slot 2b filled
if "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record running "$CRITIQUE_FILE.provider"; then exit 2; fi   # PENDING: still running
[ -f "$CRITIQUE_FILE.exit" ] || { echo "FATAL: the dispatch block never recorded a status. If its background task is still open, wait for the notification. Only when that task has ended, run the same block again; do not substitute." >&2; exit 79; }
case "$(cat "$CRITIQUE_FILE.exit" 2>/dev/null)" in
  78) echo "FATAL: dispatch refused (exit 78, reason above) — no outside review happened. Stop the run; do not substitute." >&2; exit 78 ;;
  79) echo "FATAL: the dispatch block was malformed (bad timeout/effort/root/record/prompt) — no call was made. Fix the block; do not substitute." >&2; exit 79 ;;
esac
sed 's/^/outside voice: /' "$CRITIQUE_FILE.provider" 2>/dev/null || echo "outside voice: (no record)"
CRITIQUE_STATE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-codex-classify \
  "$CRITIQUE_FILE.raw" "$CRITIQUE_FILE.err" "$CRITIQUE_FILE.exit" --prose)
ROUND_BACKEND=$(cat "$RUN_DIR/round-${ROUND}-backend.txt" 2>/dev/null)
[ -n "$ROUND_BACKEND" ] || { echo "ERROR: $RUN_DIR/round-${ROUND}-backend.txt is missing or empty — run state lost; a missing record never counts as an ordinary round"; exit 1; }
case "$ROUND_BACKEND" in *+lock-gate) LOCK_GATE=1 ;; *) LOCK_GATE=0 ;; esac
echo "Round $ROUND outside-voice state: $CRITIQUE_STATE (lock gate: $LOCK_GATE)"
case "$CRITIQUE_STATE" in
  OK)    cp "$CRITIQUE_FILE.raw" "$CRITIQUE_FILE" ;;
  EMPTY) if [ "$LOCK_GATE" = "1" ]; then
           # No VERDICT at the gate is not a verdict: record DISAGREE so the round cannot lock.
           echo "VERDICT: DISAGREE: the outside voice returned no VERDICT at the lock gate" > "$CRITIQUE_FILE"
         else
           echo "WARN: the outside voice's critique has no VERDICT line — it cannot lock this round"
           cp "$CRITIQUE_FILE.raw" "$CRITIQUE_FILE"   # verdict reads UNKNOWN → no consensus; the critique text stays for the drafter
         fi ;;
  *)     echo "outside voice $CRITIQUE_STATE on round $ROUND — see the substitution rule" ;;
esac
```

On `QUOTA` / `ERROR` / `TIMEOUT`:

- **Ordinary round (`LOCK_GATE=0`, record `codex` — never a `both*` record, see the `both` bullet)** — this review is not final, so **do not wait**: print `⚠ outside voice $CRITIQUE_STATE — round $ROUND reviewed by a fresh-context $LEAD_CLI reviewer`, overwrite the backend record (`printf 'codex-quota-substituted\n'` for `QUOTA`, `printf 'codex-error-substituted\n'` otherwise) into `$RUN_DIR/round-${ROUND}-backend.txt`, and run the **Claude leg below** for this same round with the same filled prompt. The next round tries the whole order again — substitution is per-review, not a mode switch. If the substituted round then reaches AGREE+AGREE, 2c's lock gate fires (the record is not `codex`), so `reviewer: codex` plus a quota hit can never lock on a Claude-only verdict.
- **Lock gate (`LOCK_GATE=1`)** — this review IS final; **never substitute**. `QUOTA` → if `LOCK_WAITS < QUOTA_MAX_WAITS`: tell the user *"lock gate: outside-voice quota — backing off ${QUOTA_BACKOFF}s, retry $((LOCK_WAITS+1))/${QUOTA_MAX_WAITS}"*, dispatch the block above again with `WAIT="${QUOTA_BACKOFF:-900}"` (it clears the old status, sleeps, then makes an identical retry that walks the whole order again; keepawake is already held), increment `LOCK_WAITS`, return control, re-classify on notification. Cap reached → go to **Deadlock at round limit** with the reason *"outside voice unavailable at the lock gate"* (its option 4 waits and retries). `ERROR` / `TIMEOUT` → `echo "VERDICT: DISAGREE: outside voice $CRITIQUE_STATE at the lock gate" > "$CRITIQUE_FILE"`: no lock this round; advance the round (2d-0) and the next round re-resolves its backend. **Pair mode:** run the pair barrier first; when `koji-loop lockable "$RUN_DIR" plan "$(koji-plan-pair verdict …)"` fails — the second critic counted and blocks, so this draft cannot lock — a `QUOTA` does not wait either: `echo "VERDICT: DISAGREE: the second outside critic disagrees — not waiting out the main slot's quota" > "$CRITIQUE_FILE"`, then advance the round (2d-0).

- **`both` round (record `both` or `both:claude-unavailable`)** — the Claude critic is already running, in, or terminally failed; **never dispatch a second Claude**. `QUOTA` / `ERROR` / `TIMEOUT`, and `EMPTY` (no VERDICT) too. If the record already reads `both:claude-unavailable` (the Claude critic failed first), both families are gone: `printf 'both:unavailable\n' > "$RUN_DIR/round-${ROUND}-backend.txt"` and the DISAGREE terminal below. Otherwise, once the Claude critique is in with a VERDICT line, **first** `printf 'both:codex-unavailable\n' > "$RUN_DIR/round-${ROUND}-backend.txt"`, **then** `cp "$RUN_DIR/round-${ROUND}-${LEAD_CLI}-critique.md" "$CRITIQUE_FILE"` so the slot carries a critique. Record before slot: an interruption between the two leaves an empty slot under a terminal record (no consensus possible), never a Claude `AGREE` in the slot under a record that still says `both` (which 2c would read as two-family consensus). If that round then reaches AGREE+AGREE, 2c's lock gate fires (record ≠ codex), so the lock still carries a codex verdict. If the Claude critic is *also* unavailable (below), record `both:unavailable` and use the DISAGREE terminal.

If the Claude substitute itself fails twice (below), use the same fail-closed terminal: `echo "VERDICT: DISAGREE: reviewer returned no VERDICT after retry" > "$CRITIQUE_FILE"` and go to **Deadlock at round limit** — the reviewer is unavailable.

##### 2b — lead leg (`ROUND_BACKEND=claude`, or an outside-voice substitution)

Record the tree state first — the Claude backend has no `-s read-only` sandbox, only an instruction, so the run detects (not prevents) a reviewer that edits:

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
: "${ROUND:?ROUND unset — re-substitute it in this block}"
: "${CRITIQUE_FILE:?CRITIQUE_FILE unset — re-substitute it in this block}"   # an empty prefix would write ".fp" into the repo root
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-fingerprint > "$CRITIQUE_FILE.fp"   # compared on collection
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-prompt lead "$RUN_DIR" "$ROUND" --project-root "$PROJECT_ROOT" --out "$RUN_DIR/round-${ROUND}-lead.prompt" >/dev/null || exit 1
CRITIC=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup resolve "$(head -n1 "$RUN_DIR/duet-setup")" critic) || exit 1
if [ -n "$CRITIC" ]; then echo "critic: $CRITIC — run the agy critic block, not the Agent tool"; fi
```

**The agy critic** (only when the block printed `critic:`) — run this with `run_in_background: true`:

```bash
OUT="${RUN_DIR:?}/round-${ROUND:?}-lead.out"
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead-exec 1800 xhigh "${PROJECT_ROOT:?}" --setup "$RUN_DIR/duet-setup" \
  < "$RUN_DIR/round-${ROUND}-lead.prompt" > "$OUT" 2> "$OUT.err"
echo $? > "$OUT.exit"; echo "agy critic: exit $(cat "$OUT.exit")"; sed -n 's/^koji-used: /agy critic ran: /p' "$OUT.err"
```

Exit 0 → `$OUT` is the reply: handle it as the `<result>` text below. For its one retry without a `VERDICT:` line, append that reminder to `$RUN_DIR/round-${ROUND}-lead.prompt` and run this block again, not the Agent tool. 78 or 79 → stop the run. Any other code → say why in one line (`$OUT.err`), then run the Agent call below for this round.

**No `critic:` line: Call the `Agent` tool** — a literal tool call; do not narrate "spawning a reviewer" and write the critique yourself. The reviewer runs in a **fresh Agent context, never a fork** — a fork inherits the drafter's reasoning, which is exactly the blind spot an adversarial round exists to expose.

- `subagent_type`: `koji-reviewer-$CLAUDE_EFFORT` (e.g. `koji-reviewer-max`) when `$CLAUDE_EFFORT` is not `inherit`; otherwise `general-purpose`. Unknown type (agents not installed) → print `⚠ koji-reviewer-<x> not installed — run koji setup; falling back to general-purpose (inherit effort)`, `touch "$RUN_DIR/claude-effort-fallback"`, re-dispatch with `general-purpose`.
- `description`: `Duet plan round <ROUND>: reviewer critique (Claude)`
- `model`: **omit this parameter** when `$CLAUDE_MODEL` is `inherit`; otherwise pass its value (`fable` / `opus` / `sonnet`)
- `prompt`: the contents of `$RUN_DIR/round-${ROUND}-lead.prompt` (built by `koji-plan-prompt lead`, which already appends the **read-only clause** from `../references/reviewer-backend.md`; under Codex/agy lead pass that file on stdin to `koji-lead-exec`)
- `run_in_background`: `true`

Tell the user: *"Round $ROUND: $LEAD_CLI reviewer critiquing in the background."* Then return control. When the notification arrives, Write the `<result>` text (restoring `&lt;` and `&gt;`, then `&amp;`) via the Write tool to **`$CRITIQUE_FILE` — the slot** — or, on a `both` round, to **`$RUN_DIR/round-${ROUND}-${LEAD_CLI}-critique.md`** (the slot is the outside voice's). Confirm the last line is a `VERDICT:` marker. If it is missing and `B_RETRIED=0`, set `B_RETRIED=1` and re-invoke the same Agent call once with *"Your last response was missing the VERDICT line — re-output the same critique with the marker appended."*; a second miss → the DISAGREE terminal above — except on a `both` round, where the Claude critic alone is unavailable: record `both:claude-unavailable` (the slot holds codex's critique and the round proceeds on it; with codex *also* unavailable, `both:unavailable` + the DISAGREE terminal). **Do not run `koji-codex-classify` on it.** Then compare the tree fingerprint:

```bash
FP_NOW=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-fingerprint)
[ "$FP_NOW" = "$(cat "$CRITIQUE_FILE.fp" 2>/dev/null)" ] \
  || echo "⚠ working tree changed while a read-only reviewer was in flight (reviewer or concurrent work) — review snapshot may be stale"
```

#### 2c. Check consensus — and the lock gate

```bash
# Verdict parsing lives in a helper: an inline awk `$1` field ref would be
# silently stripped by the skill renderer, so consensus would never be detected.
KOJI_VERDICT="${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-verdict
LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1   # the lead's own CLI: claude | codex | agy
ROUND=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop get "$RUN_DIR" plan round) || exit 1
LEAD_FILE="$RUN_DIR/round-${ROUND}-${LEAD_CLI}.md"
CRITIQUE_FILE="$RUN_DIR/round-${ROUND}-critique.md"
LEAD_V=$("$KOJI_VERDICT" "$LEAD_FILE")
CRITIQUE_V=$("$KOJI_VERDICT" "$CRITIQUE_FILE")
ROUND_BACKEND=$(cat "$RUN_DIR/round-${ROUND}-backend.txt" 2>/dev/null)
[ -n "$ROUND_BACKEND" ] || { echo "ERROR: $RUN_DIR/round-${ROUND}-backend.txt is missing — run state lost; a missing record never counts as an outside-voice round"; exit 1; }
# On a `both` round the second critic must agree too. AGREE when there is no
# second critic, so the && below is unaffected on every other record.
CRITIC2_V=AGREE
case "$ROUND_BACKEND" in both) CRITIC2_V=$("$KOJI_VERDICT" "$RUN_DIR/round-${ROUND}-${LEAD_CLI}-critique.md") ;; esac
# Pair mode: the second outside critic must agree too when it counted. AGREE when
# pair mode is off, nothing was launched this round, or it was skipped.
CRITIC3_V=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-pair verdict "$RUN_DIR" "$ROUND"); PAIR_V_RC=$?
if [ "$PAIR_V_RC" = 2 ] || [ "$PAIR_V_RC" = 3 ]; then
  echo "2c not ready: the second outside critic is $CRITIC3_V — run the pair barrier (2b) first"; exit 2
fi
echo "Round $ROUND verdicts: drafter=$LEAD_V reviewer=$CRITIQUE_V second-critic=$CRITIC2_V outside-2=$CRITIC3_V (backend: $ROUND_BACKEND)"
# Ask the helper against the run's setup file, not a Step 1 variable: this block
# is a fresh shell. A lost file is exit 3 — stop, never default into the codex gate.
REVIEW_B=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-backend review-b "$RUN_DIR/duet-setup") || exit 1

CONSENSUS=0
LOCK_GATE=0
# The bar (koji-loop): AGREE locks; from round 3 a critic's PARTIAL is a note —
# Step 3 saves it under `## Open notes` — not a block. The drafter must AGREE.
# A loop, not a function: the renderer strips positional refs from this block.
LOCKABLE=1
for v in "$CRITIQUE_V" "$CRITIC2_V" "$CRITIC3_V"; do
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop lockable "$RUN_DIR" plan "$v" || LOCKABLE=0
done
if [ "$LEAD_V" = "AGREE" ] && [ "$LOCKABLE" = 1 ]; then
  case "$ROUND_BACKEND" in
    codex|*+lock-gate|both|both:claude-unavailable)
      # A codex verdict is in the slot — the round ran on codex (alone or as one
      # of both families), or the lock gate below already ran this round and
      # codex agreed. `both:codex-unavailable` is NOT here: its slot holds the
      # Claude critique, so it falls through to the gate like any Claude round.
      echo "CONSENSUS REACHED at round $ROUND"
      CONSENSUS=1 ;;
    *)
      if [ "$REVIEW_B" = "claude" ]; then
        echo "CONSENSUS REACHED at round $ROUND (claude-only)"
        CONSENSUS=1
      else
        # Would lock on a Claude review (hybrid mode, or a quota-substituted round
        # under codex mode) → one codex call gates the lock, in this same round.
        echo "Round $ROUND would lock on a $LEAD_CLI review — running the outside-voice lock gate before locking."
        cp "$CRITIQUE_FILE" "$RUN_DIR/round-${ROUND}-${LEAD_CLI}-critique.md"   # archive (cp, not mv — crash-safe)
        rm "$CRITIQUE_FILE"   # empty the slot: only the lock gate's codex verdict may fill it now
        printf '%s+lock-gate\n' "$ROUND_BACKEND" > "$RUN_DIR/round-${ROUND}-backend.txt"
        LOCK_GATE=1
      fi ;;
  esac
fi
```

**When `LOCK_GATE=1`:** run **2b's codex leg** again for this same round number — the drafter's plan is unchanged; `{prior_critique_or_empty}` is empty so codex reads the plan cold, which is the point of a cross-model gate — then re-run this 2c block. The slot is written only on `OK`; a `QUOTA` at the gate waits (2b lock-gate rule), `ERROR`/`TIMEOUT` records `DISAGREE`. The re-run 2c block decides: `CONSENSUS REACHED` → `CONSENSUS=1` (the record now reads `<backend>+lock-gate`). Anything else → no consensus; advance the round (2d-0), and 2d hands the drafter the gate's critique — in pair mode also the second critic's, when it counted. So a main-slot `AGREE` with a counted second verdict that `koji-loop lockable` refuses (a `DISAGREE`; a `PARTIAL` before round 3) does **not** lock. Clean case — the drafter converges under Claude review and codex agrees at the gate — is **exactly one codex call** (one outside-voice dispatch; a provider fallback inside it is not a second gate); every further lock attempt costs one more. `rm "$CRITIQUE_FILE"` before the gate is what makes this safe: a crash mid-gate leaves an empty slot and the archived Claude critique, never an own-family `AGREE` masquerading as the outside voice's.

#### 2d. No consensus: the next round

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan advance "$RUN_DIR"
```

It prints the round and its draft (2a), `CHECKPOINT` or `DEADLOCK`. The drafter gets the critiques by path, the step back's proposal too. Then 2b again.

### Checkpoint

The round before the last ended without a lock. Run the pair barrier first in pair mode, then ask once with `AskUserQuestion`: *"Round <R-1> ended without a lock. Lock now, or run round <R>, the last?"*, with R the round that `advance` printed. The body: each voice's last verdict with its reason, the `Plan size:` line, and the step back's ROOT and SIMPLER lines when a `round-*-stepback.md` exists. Options:

1. **"Lock now: the open points go under ## Open notes"** → Step 3, which saves the last draft and its round's open points.
2. **"One more round (the last)"** → `koji-plan draft "$RUN_DIR"`, then as 2a.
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

**"One more round"** → `koji-plan advance "$RUN_DIR" --more`, then as 2a.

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

Print the lines that `save` printed from `duet-plan: …` on: they are the summary, and the run folder is gone now. Repeat any `⚠ working tree changed …` line that fired. After an arbiter's ruling, say what it changed. After **`SAVE FAILED`**, print `duet-plan: not saved — <the reason>` and `Run dir kept: <run dir>` instead.

If the user wants to immediately continue with `/duet-impl`, mention the locked path so they can pass it in.

## Failure modes

| Symptom | Likely cause | Mitigation |
|---|---|---|
| Outside voice hangs past its deadline | The dispatch no longer goes through `koji-outside-exec` (a hand-rolled CLI call), or stdin not redirected from the prompt file | The wrapper's adapters enforce the deadline (`koji-timeout`) and read the prompt from `$PROMPT_TXT` — verify bash blocks not modified. Kill PID; an ordinary round then substitutes Claude, the lock gate records DISAGREE. |
| Outside voice exits 124 (timeout) | Round prompt got too long (cumulative context); each provider in the order gets the full deadline | Skill writes prior rounds as files, not stuffs them all into one prompt. If still hitting limit: ask for a lower round limit (`ROUNDS`) or pick `high` in the duet setup. Ordinary round → Claude substitute; lock gate → DISAGREE, next round. |
| Outside-voice quota / rate-limit on an ordinary round | Every provider in the order is out of quota (one provider's quota alone just falls back to the next) | Not final → substituted immediately by a fresh-context Claude reviewer (2b), recorded `r<N>=codex-quota-substituted` in the lock header; next round tries the whole order again. |
| Outside-voice quota at the lock gate | Same, at the round that would lock | Final → backs off `QUOTA_BACKOFF` × `QUOTA_MAX_WAITS` on the same prompt file (keepawake held); cap → deadlock prompt option 4 "Wait and retry the outside-voice lock gate". Never substituted — a lock carries an outside-voice verdict. |
| Healthy codex critique classified `QUOTA` | The codex leg was classified without `--prose` (JSON-mode branch copied from `/duet-review`) | This skill's output is prose; `--prose` accepts a VERDICT line as OK before the quota scan. Restore the flag. |
| `koji-duet-verdict` prints `UNKNOWN` for the drafter's round file | The drafter wrote no file, or the file has no VERDICT line | 2a's three steps. Limit to 1 retry. |
| Claude-backend reviewer returns no VERDICT twice | Prompt drift on the reviewer side | Round records `VERDICT: DISAGREE: reviewer returned no VERDICT after retry` (cannot lock), then **Deadlock at round limit** — the reviewer is unavailable. Never `koji-codex-classify` on Claude output. |
| Lock header reads `r3=claude+lock-gate` | `claude-then-codex`, a `both:codex-unavailable` round, or a quota-substituted round under `codex`, locked via the codex gate | Expected — this is the cross-model gate doing its job. |
| Lock header reads `r2=both:codex-unavailable` / `both:claude-unavailable` | One family of a `both` round failed terminally (`codex-unavailable`: the outside voice hit a quota or an error; `claude-unavailable`: your own critic returned no VERDICT twice) | The round proceeded on the other family; a Claude-only round that would lock still passes through the codex gate. Next round tries both again. |
| `⚠ working tree changed while a read-only reviewer was in flight` | A Claude-backend reviewer edited despite the read-only clause, or the user kept working | Unattributed by design. `git status`; discard reviewer edits if any. The plan itself is text — the critique stands. |
| `koji-duet-backend` exits 3: `duet setup file missing/invalid … run state lost` | `$RUN_DIR/duet-setup` is gone or unreadable — the run dir was cleaned, or the block ran with the wrong `RUN_DIR` substituted | Re-substitute `RUN_DIR`. If the file is truly gone, start the plan again — the helper never defaults to codex on a lost file, since that would silently weaken a `both` / `claude-then-codex` run. |
| `⚠ koji-reviewer-<x> not installed` | The reviewer agent definitions were never linked (koji upgraded without re-running `setup`, or the session predates the install) | The round ran on `general-purpose` at inherited effort; the lock header says so. Run `setup`, restart the session. |
| Plan saves to wrong slug (a newly drafted plan) | Auto-slug from topic | Name the file explicitly (sets `SLUG`) to override. Existing files get auto-suffixed (`-2`, `-3`). A seeded run never uses a slug: it writes the saved plan in place. |
| `koji-plan-seed: '<path>' is not a readable plan file` / `the saved plan has no body to review` | The saved plan's path or slug is wrong, or the file holds only front matter | Nothing ran. Name the plan again by path, or by its slug under `$DOCS_PATH/plans`. |
| `⚠ the plan changed during this run` | The saved plan was edited while the run was going | Expected: the plan is untouched, and the agreed version is beside it (`<name>.duet.md`, or `-2`, `-3` — never overwritten). Merge by hand. |
| `SAVE FAILED: …` | The plan's directory is not writable, or the last draft held only a `VERDICT` line | Nothing was written. The run dir is kept with every round's draft (and, on a seeded run, `seed-original.md`); save from there. |
| `⚠ both outside voices asked — …; one outside voice`, or `both outside voices are saved, but strategy claude has no outside voice — no second critic this run` | The setup has `VOICES=both`, but the second CLI is not installed, or the strategy is `claude` | The run goes on without the second critic, and its labels say one voice; the saved setup keeps the pair. Install the other CLI for it. |
| Lock header shows `(+codex skipped — …)` or `(+agy skipped — …)` | The second critic failed, or timed out earlier in the run | Expected: the second critic is best-effort, and that round went on as without pair mode. After a first timeout, a later round tries it once more. A duplicate (the main walk fell back to the same CLI) is not skipped: its verdict counts, with a `⚠` note. |
| `koji-plan-pair collect` exits 78 / 79, or `never recorded a status` | The second slot's block was malformed, or the session runs inside codex or agy | Stops the run, exactly like the main slot. Fix the block; never substitute. |
| `2c not ready: the second outside critic is PENDING` / `MISSING` | The pair barrier was skipped | Run it (2b, pair mode, step 4): wait for the notification, or start the second slot with `begin --second-only`. |
| `$DOCS_PATH` not set | `/koji-init` never run | Same failure mode as `/wrap` — surface and direct user to `/koji-init`. |

## Related

- Autonomy principle: [../references/agent-autonomy.md](../references/agent-autonomy.md)
- Duet setup and reviewer backend (the tuple; strategies; lock gate; quota rule; read-only clause): [../references/reviewer-backend.md](../references/reviewer-backend.md)
- Round prompt templates: [references/prompt-templates.md](references/prompt-templates.md)
- Downstream consumer: `/duet-impl` reads the saved plan and walks the gates
