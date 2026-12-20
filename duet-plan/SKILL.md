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
T=${TMPDIR:-/tmp}; RUN_DIR=$(mktemp -d "${T%/}/duet-plan-XXXXXX") || exit 1
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scratch snap "$RUN_DIR" --allow-unregistered || exit 1   # prints one line: show it to the lead
if [ "${KEEP:-0}" = "1" ]; then : > "$RUN_DIR/keep"; fi   # finish honors it
SEED_PLAN="${SEED_PLAN:-}"           # "Start from a saved plan" (Arguments): the plan's path, else empty
TOPIC="<topic from invocation>"      # seeded with no goal in the request: empty — the plan's heading fills it below
if [ -n "$SEED_PLAN" ]; then
  # The saved plan becomes round 1's draft (2a is skipped) and Step 3 writes the
  # agreed plan back in place. Every later block checks $RUN_DIR/seed.path.
  SEED_HINT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-seed init "$SEED_PLAN" "$RUN_DIR") || { rm -r "$RUN_DIR" 2>/dev/null || :; exit 1; }
  [ -n "$TOPIC" ] || TOPIC="$SEED_HINT"
  echo "Seeded from: $(cat "$RUN_DIR/seed.path")"
  [ -f "$RUN_DIR/keep" ] && echo "The saved plan is not committed as it is — its original is kept in the run dir."
fi
echo "$TOPIC" > "$RUN_DIR/topic.txt"
if [ "${UNATTENDED:-}" = "1" ]; then : > "$RUN_DIR/unattended"; fi   # koji-loop and the Deadlock block read it, hours later

# Duet setup (see "Duet setup" above). EFFECTIVE was resolved just before this
# block (phrase overlay → reuse prompt → dialog → defaults); substitute it here.
# Validate, save as the last pick, record for the run: every later block
# re-reads $RUN_DIR/duet-setup rather than trusting a variable to survive.
KDS="${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup
TUPLE=$("$KDS" validate "<EFFECTIVE tuple>") || exit 1
ASKED="$TUPLE"   # saved below, once its reviewers can run
printf '%s\n' "$TUPLE" > "$RUN_DIR/duet-setup"
# Both outside voices (field 5 = both): the helper checks the CLIs and the
# strategy, and writes outside-pair, the record every later block reads.
if [ "$("$KDS" field "$TUPLE" 5)" = both ]; then "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-pair setup "$RUN_DIR" || true; fi
# A pair that cannot run: the run's tuple says one voice, so the start line and the
# saved header show this run, not the saved pick (which keeps its pair).
[ -f "$RUN_DIR/outside-pair" ] || [ "$("$KDS" field "$TUPLE" 5)" != both ] || { TUPLE=$("$KDS" merge "$TUPLE" '||||one|') && printf '%s\n' "$TUPLE" > "$RUN_DIR/duet-setup"; } || exit 1
# "codex only" with no codex here stops now, before a draft is paid for.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-backend outside-legs "$RUN_DIR/duet-setup" > /dev/null || exit 1
[ "${SETUP_RUN_ONLY:-}" = 1 ] || "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-config set duet_setup "$ASKED"   # SETUP_RUN_ONLY=1: the owner said "this run only" or "do not save"
STRATEGY=$("$KDS" field "$TUPLE" 1)        # both | claude-then-codex | codex | claude
EFFORT=$("$KDS" field "$TUPLE" 2)          # outside-voice effort (codex model_reasoning_effort; agy --effort, clamped)
CLAUDE_EFFORT=$("$KDS" field "$TUPLE" 3)   # koji-reviewer-<effort> agent; inherit → general-purpose
CLAUDE_MODEL=$("$KDS" field "$TUPLE" 4)    # Agent `model` param; inherit → omit
ROUND_LIMIT="${ROUNDS:-5}"
# The round number lives on disk: every block reads it from koji-loop, which also
# owns the bar (round 3), the step back (round 4), the checkpoint and the limit.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop start "$RUN_DIR" plan plan "$ROUND_LIMIT" || exit 1
QUOTA_BACKOFF="${QUOTA_BACKOFF:-900}"      # outside-voice quota back-off at the LOCK GATE only (s), default 15 min
QUOTA_MAX_WAITS="${QUOTA_MAX_WAITS:-20}"   # cap on lock-gate back-offs (~5h)
# Loop state — re-substituted by the agent each block (each Bash block is a fresh shell).
LOCK_WAITS="${LOCK_WAITS:-0}"              # lock-gate quota back-offs used so far (the gate itself is read from round-N-backend.txt, not a variable)
B_RETRIED="${B_RETRIED:-0}"                # lead-leg missing-VERDICT retry used this round (0/1)
PROMPT_TEMPLATES="${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/duet-plan/references/prompt-templates.md
[ -s "$PROMPT_TEMPLATES" ] || { echo "FATAL: prompt templates missing at $PROMPT_TEMPLATES" >&2; exit 1; }   # Step 1, before any .exit path exists
PROJECT_CONTEXT="(repo: $(basename "$PROJECT_ROOT"); branch: $(git branch --show-current 2>/dev/null || echo unknown))"

echo "Topic: $TOPIC"
echo "Run dir: $RUN_DIR"
echo "Round limit: $ROUND_LIMIT | Duet setup: $("$KDS" summary "$TUPLE")$([ -f "$RUN_DIR/unattended" ] && echo " · unattended")"

# Keep the machine awake for this unattended run — the background dialogue can
# span many minutes and rounds. Each run holds its own; never touches a
# caffeinate the user started. Torn down in Step 5. No /wrap dependency.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-keepawake start "$RUN_DIR/keepawake" || true
```

## Step 2 — Dialogue loop (both agents run in background)

Each round has two model calls (you draft, then the reviewer critiques); round 1 of a run seeded from a saved plan has no draft call — the saved plan is the draft. Both run as **background tasks** so the user can keep working on other things while the dialogue progresses. After each launch, briefly tell the user what's running and **return control**. Resume processing only when the harness re-invokes you with a completion notification.

Sequence within a round is fixed (the reviewer needs your draft to critique it), so the two background calls happen back-to-back, not in parallel. But across the round's launches, the user is free.

Implement as a counter starting at 1. Repeat until consensus or round limit.

Below, "the Claude critic" and the Claude leg mean a fresh reviewer of your own CLI (under a Codex or agy lead, run with `koji-lead-exec`). Its file is `round-N-$LEAD_CLI-critique.md`. Set `LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1` in any block that names a lead file.

### Round 1 (initial)

#### 2a. Initial draft (Agent tool, background)

**Seeded run** (`$RUN_DIR/seed.path` exists): skip 2a. `round-1-${LEAD_CLI}.md` already holds the saved plan, ending `VERDICT: AGREE` — it is the author's round-1 position, so if every critic agrees in round 1 the plan locks unchanged. Go to 2b.

**Under a Codex or agy lead** (`koji-lead cli` is `codex` or `agy`) there is no Agent tool: you write the round-1 draft yourself, with the Write tool, to `{out_file}`, following the same template. Then take the three steps below.

Claude Code lead: Call the `Agent` tool with `run_in_background: true`:

- `subagent_type`: `general-purpose`
- `description`: `Duet plan round 1: draft`
- `prompt`: the "DRAFTER — initial round" template from [references/prompt-templates.md](references/prompt-templates.md), with `{topic}` / `{project_root}` / `{project_context}` filled in, and `{out_file}` = `$RUN_DIR/round-1-${LEAD_CLI}.md`
- `run_in_background`: `true`

Tell the user: *"Round 1: the drafter is writing the plan in the background. You can continue with other work."* Then return control.

**The drafter writes the round file itself** and replies with its VERDICT line only — never copy a plan out of a notification when the file exists: the `<result>` block shows `<` as `&lt;`, and a copy loses every `<!-- gate: … -->` marker. When the notification arrives:

1. Only if the file is missing or empty and the reply holds the plan (the drafter's write was refused): write it with the Write tool, restoring `&lt;` and `&gt;`, then `&amp;`.
2. `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-verdict "$RUN_DIR/round-1-${LEAD_CLI}.md"` — on `UNKNOWN` only (no file, or no VERDICT line): when the file holds the plan and the reply holds the VERDICT line, append that line to the file; else re-invoke the same Agent call once with a reminder.
3. Still `UNKNOWN`: go on, and never overwrite a non-empty file.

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

### Round N (N > 1, when not yet consensus)

#### 2d-0. Advance the round

```bash
NEXT_RC=0; ROUND=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop next "$RUN_DIR" plan) || NEXT_RC=$?
MODE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop get "$RUN_DIR" plan mode) || exit 1
case "$NEXT_RC" in
  0) echo "Round $ROUND ($MODE)$([ "$MODE" = step-back ] && echo ' — STEP BACK first (2d-1), then the drafter (2d)')" ;;
  2) echo "CHECKPOINT: round $((ROUND-1)) ended without a lock — ask the owner (Checkpoint)" ;;
  1) echo "LIMIT: round $((ROUND-1)) was the last — go to Deadlock at round limit" ;;
  *) exit 1 ;;
esac
[ "$NEXT_RC" = 1 ] || "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop sizes "$RUN_DIR"   # each round's draft size: a signal, not a rule (Deadlock prints it at the limit)
```

#### 2d-1. Step back (only when 2d-0 printed STEP BACK)

Three rounds of patching drew new findings each time, so round 4 opens with a fresh reader instead of another patch. First build its prompt deterministically with `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-prompt stepback "$RUN_DIR" "$ROUND" --project-root "$PROJECT_ROOT" --out "$RUN_DIR/round-${ROUND}-stepback.prompt"` (it fills "## STEP BACK" from `$PROMPT_TEMPLATES` with `round-$((ROUND-1))-${LEAD_CLI}.md`, `$RUN_DIR/ledger.md`, every open critique of round `$((ROUND-1))`, and appends the read-only clause). Then **Call the `Agent` tool** — a **fresh Agent context, never a fork**, in the background — as 2b's Claude critic is dispatched (same agent type, the setup's model) using `$RUN_DIR/round-${ROUND}-stepback.prompt` (or stdin to `koji-lead-exec` under a Codex/agy lead). Write its reply to `$RUN_DIR/round-$ROUND-stepback.md`. An empty or failed reply is logged as `⚠ step back unavailable` and the round goes on without it.

#### 2d. Drafter responds (background)

**Claude Code lead:** Call the `Agent` tool with `run_in_background: true`, using the "DRAFTER — subsequent rounds" template. The drafter reads its inputs **by path** — fill in paths, never file contents:
- `{topic}`
- `{lead_previous}` = the path `$RUN_DIR/round-$((ROUND-1))-${LEAD_CLI}.md`
- `{step_back}` = when `$RUN_DIR/round-$ROUND-stepback.md` exists, the lead-in from "## STEP BACK" then that file's path; else empty
- `{critique}` = one line per critique, `<label>: <path>`. Always `outside voice or reviewer: $RUN_DIR/round-$((ROUND-1))-critique.md` (the previous round's critique slot — whichever backend filled it; after a rejected lock gate that is the outside voice's critique). When the previous round's record is `both`, also `<lead name> critic: …/round-$((ROUND-1))-${LEAD_CLI}-critique.md`, so the drafter answers both. In pair mode, when `round-$((ROUND-1))-pair.txt` reads `counted <p>`, also `outside voice 2 (<p>): …/outside2/round-$((ROUND-1)).md`.
- `{out_file}` = `$RUN_DIR/round-$ROUND-${LEAD_CLI}.md`

Tell the user: *"Round $ROUND: the drafter is responding to the reviewer's critique in the background."* Then return control.

**Codex or agy lead:** a `koji-lead-exec` call is read-only and reads only the repository, so `koji-plan-draft` inlines every input and writes the reply to the round file itself. Run it in the foreground (a Codex call must not end with a child still running):

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
: "${ROUND:?ROUND unset — re-substitute it in this block}"
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-draft "$RUN_DIR" "$ROUND" "$PROJECT_ROOT"
```

On a failure, stop and tell the user; never write the draft yourself in its place. On success the file is the draft: take steps 2 and 3 of 2a (`UNKNOWN` verdict: re-run the block once).

On the notification (Claude Code lead), the three steps of 2a, on `$RUN_DIR/round-$ROUND-${LEAD_CLI}.md`.

#### 2e. Reviewer re-critiques

Repeat 2b with the new backend (`LOCK_GATE=0`, `B_RETRIED=0`). The prompt builder prefers the same reviewer role and carries the other role’s critique if needed. The second outside critic sees only its own counted critique. Lock gates still start cold.

#### 2f. Consensus check (same as 2c)

### Checkpoint (2d-0 printed CHECKPOINT)

The round before the last ended without a lock. Run the pair barrier first in pair mode, then ask once with `AskUserQuestion`: *"Round <R-1> ended without a lock. Lock now, or run round <R>, the last?"*, with R the round 2d-0 printed. The body: each voice's last verdict with its reason, the `Plan size:` line, and the step back's ROOT and SIMPLER lines when a `round-*-stepback.md` exists. Options:

1. **"Lock now: the open points go under ## Open notes"** → Step 3, which saves the last draft and its round's open points.
2. **"One more round (the last)"** → 2d-1 first when `koji-loop get "$RUN_DIR" plan mode` prints `step-back`, then 2d.

### Deadlock at round limit

When ROUND exceeds ROUND_LIMIT without consensus — or the reviewer is unavailable (lock-gate quota cap reached, or a Claude-leg reviewer returned no VERDICT twice) — run this block first:

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop sizes "$RUN_DIR"
echo "Round limit: $("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop get "$RUN_DIR" plan limit)"
if [ -f "$RUN_DIR/unattended" ]; then
  : > "$RUN_DIR/no-consensus"   # Step 3 writes it into the plan's duet-note
  echo "Unattended run: do not ask — take option 1"
fi
```

Unless it printed *Unattended run*, surface to the user via `AskUserQuestion`. This is the autonomy-doc "deadlocked planning consensus" case.

```
Question: "Planning consensus not reached after <the printed round limit> rounds. How to proceed?"
      (or: "The reviewer is unavailable — outside-voice quota at the lock gate after $QUOTA_MAX_WAITS back-offs. How to proceed?")
Body: include the last 2 rounds' verdicts, the `Plan size:` line and a 1-paragraph summary of the disagreement
Options:
  1. "Lock the drafter's last plan as-is (override the reviewer)"
  2. "Lock the reviewer's recommended version (extract from last critique)"
  3. "Abort and discard"
  4. "Wait and retry the outside-voice lock gate"   ← offered only when the deadlock came from the lock gate:
     resets LOCK_WAITS=0 and re-dispatches the lock gate's codex leg (same $PROMPT_TXT); back-off resumes
     "One more round"                                  ← offered only when 2d-0 printed LIMIT: any other route
     did not advance the round, and the new draft would overwrite this one
```

**"One more round"** → `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop grant "$RUN_DIR" plan`, read `ROUND` and the mode with `koji-loop get "$RUN_DIR" plan round` and `… mode`, then go on as Checkpoint option 2: 2d-1 first when the mode is `step-back`, then 2d.

To resolve open notes before implementation, use the [judge command and decision ledger](references/judge.md). Step 3 records unresolved notes as a dated erratum on unattended runs.

**Options 1 and 2 lock, through Step 3.** `ROUND` is already past the limit here, so Step 3 never reads `round-${ROUND}-${LEAD_CLI}.md`: option 1 saves the last real draft, which Step 3 finds itself. For **option 2**, first write the chosen version — the last draft with the last critique's recommendations applied, as a full plan with no `VERDICT` line — to `$RUN_DIR/final-body.md` with the Write tool; Step 3 saves that file. **Option 3** writes nothing; on a seeded run, say that the saved plan is untouched.

**Pair mode:** run the pair barrier first. The body lists every counted critic's verdict — the main slot, the lead-family critic on `both`, and the second outside critic. For option 2, when more than one critic recommended changes, first ask which critic's version to lock (one short `AskUserQuestion`), then write that version to `final-body.md`.

## Step 3 — Save the plan

When CONSENSUS=1 (or the user picked "Lock now" at the checkpoint, or option 1 or 2 above):

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1   # the lead's own CLI: claude | codex | agy
# The body to save. Never round-${ROUND}-${LEAD_CLI}.md as given: at a deadlock ROUND
# is already past the limit, and that file does not exist. The last real draft
# is the highest-numbered round file (parameter expansion only — render-safe);
# deadlock option 2 wrote its chosen version to final-body.md first.
LAST=0
while IFS= read -r f; do   # find, not a glob: zsh stops on a glob that matches nothing
  [ -f "$f" ] || continue
  n="${f##*/round-}"; n="${n%-${LEAD_CLI}.md}"
  case "$n" in ''|*[!0-9]*) continue ;; esac
  [ "$n" -gt "$LAST" ] && LAST="$n"
done < <(find "$RUN_DIR" -maxdepth 1 -name "round-*-${LEAD_CLI}.md")
ROUND="$LAST"   # the round the saved plan comes from: the front matter and the report
SEEDED=0; [ -f "$RUN_DIR/seed.path" ] && SEEDED=1
BODY_FILE="$RUN_DIR/final-body.out"
if [ "$SEEDED" = 1 ] && [ ! -f "$RUN_DIR/final-body.md" ] && [ "$ROUND" = 1 ]; then
  # Locked unchanged: the saved plan's own bytes, never a cleaned copy. A failed
  # copy could leave a truncated body that passes the guard below.
  cp "$RUN_DIR/seed-body.md" "$BODY_FILE" \
    || { touch "$RUN_DIR/keep"; echo "SAVE FAILED: could not copy the saved plan's body — nothing was written"; exit 1; }
else
  SRC="$RUN_DIR/round-${ROUND}-${LEAD_CLI}.md"
  # By existence, not size: an empty option-2 version must fail below, never
  # fall back to the author's draft the user just chose against.
  [ -f "$RUN_DIR/final-body.md" ] && SRC="$RUN_DIR/final-body.md"
  # Strip trailing VERDICT line(s) so the saved file is clean — the same widened
  # shape koji-duet-verdict reads (markdown emphasis, quotes, headings, inline
  # code), so a decorated vote is stripped too.
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py -c 'import re, sys
lines = open(sys.argv[1], encoding="utf-8").read().rstrip("\n").splitlines()
while lines and (not lines[-1].strip() or re.match(r"^[\s*_>#`-]*VERDICT[\s*_`]*:", lines[-1], re.I)):
    lines.pop()
body = "\n".join(lines).strip("\n")
sys.stdout.write("\n" + body + "\n" if body.strip() else "")' "$SRC" > "$BODY_FILE" 2>/dev/null || : > "$BODY_FILE"
fi
# A plan is never saved empty — least of all over a saved plan.
if ! grep -q '[^[:space:]]' "$BODY_FILE" 2>/dev/null; then
  touch "$RUN_DIR/keep"
  echo "SAVE FAILED: no plan body to save — nothing was written"
  exit 1
fi
# Open notes: the PARTIAL and DISAGREE points of the saved draft's round — a
# lock past the bar, "Lock now" at the checkpoint, or a lock without consensus —
# each open critique quoted whole, since Step 5 deletes the run dir. Not for
# option 2: its version already applies the reviewer's points.
if [ ! -f "$RUN_DIR/final-body.md" ]; then
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-loop notes "$RUN_DIR" "$ROUND" "$BODY_FILE" \
    || { touch "$RUN_DIR/keep"; echo "SAVE FAILED: could not add the open notes"; exit 1; }
fi

# The run's duet setup for the header. Fresh shell: read the run file, never a
# Step 1 variable. A missing file is lost run state — stop rather than mislabel
# the plan. Step 5 deletes $RUN_DIR, so this header is the durable record.
DUET_SETUP=$(head -n1 "$RUN_DIR/duet-setup" 2>/dev/null); [ -n "$DUET_SETUP" ] || { echo "ERROR: $RUN_DIR/duet-setup missing — run state lost"; exit 1; }
# duet-setup stays the pure tuple (Step 6 summarizes it through koji-duet-setup,
# which rejects prose). Provenance notes go in duet-note, semicolon-separated.
DUET_NOTE=""
[ -f "$RUN_DIR/claude-effort-fallback" ] && DUET_NOTE="claude effort fell back to inherit — agents not installed"
[ "$SEEDED" = 1 ] && DUET_NOTE="${DUET_NOTE:+$DUET_NOTE; }revised from a saved plan"
[ -f "$RUN_DIR/outside-pair" ] && DUET_NOTE="${DUET_NOTE:+$DUET_NOTE; }both outside voices"
# An unattended deadlock locked this draft with no one's choice (Deadlock). A
# missing slot means the lock gate's quota ran out: no outside verdict on it.
if [ -f "$RUN_DIR/no-consensus" ]; then
  DUET_NOTE="${DUET_NOTE:+$DUET_NOTE; }locked without consensus (unattended)"
  [ -f "$RUN_DIR/round-${ROUND}-critique.md" ] || DUET_NOTE="$DUET_NOTE, no outside verdict at the lock gate"
fi

# Every round 1..ROUND needs its backend record: an incomplete round log is never saved.
_n=1
while [ "$_n" -le "${ROUND:?ROUND unset — re-substitute it in this block}" ]; do
  _bv=""; [ -f "$RUN_DIR/round-${_n}-backend.txt" ] && read -r _bv < "$RUN_DIR/round-${_n}-backend.txt"; _bv="${_bv//[[:space:]]/}"   # a lone newline is empty
  [ -n "$_bv" ] || { touch "$RUN_DIR/keep"; echo "SAVE FAILED: $RUN_DIR/round-${_n}-backend.txt is missing or empty — round $_n has no reviewer record; nothing was written"; exit 1; }
  _n=$((_n + 1))
done

# Per-round reviewer record for the lock header, rebuilt from the backend files
# 2b/2c wrote (parameter expansion only — render-safe; no cross-block state).
# Rounds are single digits at the default limit, so glob order is round order.
# The same pass reads each round's outside-voice record with `read` (an awk
# field ref would be stripped by the renderer): who answered, at what effort.
# A round with no record never dispatched the outside voice — a round of the lead's own family.
# ⚠ notes are kept for the report; `: ` becomes a space so a note cannot break
# the YAML line it lands on. Step 5 deletes $RUN_DIR, so this is the last read.
ROUND_LOG=""; OUTSIDE_LOG=""; OUTSIDE_NOTES=""
while IFS= read -r f; do   # find, not a glob; sorted: rounds are single digits
  [ -f "$f" ] || continue
  n="${f##*/round-}"; n="${n%-backend.txt}"
  rec="$RUN_DIR/round-${n}-critique.md.provider"
  P=""; E=""; [ -f "$rec" ] && read -r P E _ < "$rec"
  # `+lock-gate` claims the gate's verdict. Drop it when no provider answered
  # (ERROR, TIMEOUT) or the slot is still empty (the quota cap): the header must
  # not claim that verdict, and Step 6's same-model note must fire.
  b=""; read -r b < "$f"; b="${b//[[:space:]]/}"
  [ -n "$b" ] || { touch "$RUN_DIR/keep"; echo "SAVE FAILED: $f is empty — round $n has no reviewer record; nothing was written"; exit 1; }
  case "$P" in agy|codex|claude) [ -f "$RUN_DIR/round-${n}-critique.md" ] || b="${b%+lock-gate}" ;; *) b="${b%+lock-gate}" ;; esac
  # The saved record says who: the lead-family token `claude` becomes the lead's CLI, the outside token `codex` becomes `outside`.
  # The files keep their old tokens; only this record is renamed.
  b="${b//claude/@LEAD@}"; b="${b//codex/outside}"; b="${b//@LEAD@/$LEAD_CLI}"
  ROUND_LOG="${ROUND_LOG}r${n}=$b "
  # Pair mode: the second outside critic's part of this round — first line a
  # YAML-safe suffix (" + codex high", " (+codex skipped — …)"), then `note …` lines.
  PAIR_LOG=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-pair log "$RUN_DIR" "$n" 2>/dev/null)
  PAIR_SUFFIX=$(printf '%s\n' "$PAIR_LOG" | head -n1 | grep -v '^note ' || true)
  if [ -f "$rec" ]; then
    case "$P" in agy|codex|claude) OUTSIDE_LOG="${OUTSIDE_LOG}r${n}=$P ${E}${PAIR_SUFFIX}, " ;; *) OUTSIDE_LOG="${OUTSIDE_LOG}r${n}=none${PAIR_SUFFIX}, " ;; esac
    while IFS= read -r note; do
      case "$note" in *⚠*) OUTSIDE_NOTES="${OUTSIDE_NOTES}r${n} ${note//: / }; " ;; esac
    done < <(tail -n +2 "$rec")
  else
    OUTSIDE_LOG="${OUTSIDE_LOG}r${n}=${LEAD_CLI}${PAIR_SUFFIX}, "
  fi
  while IFS= read -r note; do
    case "$note" in "note "*) OUTSIDE_NOTES="${OUTSIDE_NOTES}r${n} second critic ${note#note }; " ;; esac
  done <<< "$PAIR_LOG"
done < <(find "$RUN_DIR" -maxdepth 1 -name 'round-*-backend.txt' | sort)
ROUND_LOG="${ROUND_LOG% }"; OUTSIDE_LOG="${OUTSIDE_LOG%, }"; OUTSIDE_NOTES="${OUTSIDE_NOTES%; }"

# Save with minimal frontmatter inline (status field feeds koji-plans-research).
# duet-* fields record the setup and who reviewed each round: e.g.
# `r1=claude r2=claude r3=claude+lock-gate` (claude-then-codex under a Claude lead; a Codex lead writes `codex` for those rounds, an agy lead `agy`),
# `r1=both r2=both:outside-unavailable` (both; the outside voice hit its quota on round 2; the lead-family twin is `both:$LEAD_CLI-unavailable`),
# `r2=outside-quota-substituted` (outside-voice strategy, a substituted round; a plain outside round reads `outside`).
# duet-outside names the CLI behind each round's outside voice: e.g.
# `r1=claude, r2=claude, r3=agy xhigh` (claude-then-codex under a Claude Code lead; agy answered the gate; a Codex lead writes `codex` for its own rounds),
# `r1=agy xhigh, r2=none` (round 2 substituted — no provider answered).
# duet-outside-notes is written only when a ⚠ note fired.
DATE=$(date +%Y-%m-%d)   # the local date, as the session log and TODO use
FM="$RUN_DIR/final-frontmatter"
# Two writes, two checks: a brace group reports only its LAST command, so a
# failed cat followed by a passing test would read as a clean write.
FM_FAILED=0
cat > "$FM" <<EOF || FM_FAILED=1
status: pending
origin-session: $DATE
target: implementation
duet-lead: $LEAD_CLI
duet-setup: $DUET_SETUP
duet-note: $DUET_NOTE
duet-rounds: $ROUND
duet-round-reviewers: $ROUND_LOG
duet-outside: $OUTSIDE_LOG
EOF
if [ -n "$OUTSIDE_NOTES" ]; then printf 'duet-outside-notes: %s\n' "$OUTSIDE_NOTES" >> "$FM" || FM_FAILED=1; fi
# If the plan is designed to be walked in parts with /duet-impl, add a `walks:` map to its front matter so --set-walk can complete it.
if [ "$FM_FAILED" = 1 ]; then
  touch "$RUN_DIR/keep"; echo "SAVE FAILED: could not write the front matter — nothing was written"; exit 1
fi

if [ "$SEEDED" = 1 ]; then
  # In place, through the helper: the saved plan keeps its own front-matter keys
  # (status, owner, …) and gets this run's duet-* lines. A plan edited during
  # the run is never overwritten — the result goes beside it (exit 3).
  SAVED=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-seed writeback "$RUN_DIR" "$BODY_FILE" "$FM"); WB=$?
  case "$WB" in
    0) echo "SAVED: $SAVED (revised in place)" ;;
    3) echo "SAVED: $SAVED (⚠ the plan changed during this run — this is the result, saved beside it; the plan is untouched)" ;;
    *) touch "$RUN_DIR/keep"; echo "SAVE FAILED: could not write the plan — the run dir is kept"; exit 1 ;;
  esac
else
  PLANS_DIR="$DOCS_PATH/plans"
  mkdir -p "$PLANS_DIR"
  # Auto-derive slug from topic unless the user named one (SLUG set)
  SLUG="${SLUG:-$(printf '%s' "$TOPIC" | tr '[:upper:]' '[:lower:]' \
    | sed -E 's/[^a-z0-9]+/-/g; s/^-+|-+$//g' | cut -c1-60)}"
  [ -n "$SLUG" ] || SLUG="untitled-plan"
  # Auto-suffix on conflict (<slug>.md → <slug>-2.md → -3, etc.)
  OUT="$PLANS_DIR/$SLUG.md"
  N=2
  while [ -e "$OUT" ]; do
    OUT="$PLANS_DIR/${SLUG}-${N}.md"
    N=$((N + 1))
  done
  { printf -- '---\n'; cat "$FM"; printf -- '---\n'; cat "$BODY_FILE"; } > "$OUT" \
    || { touch "$RUN_DIR/keep"; echo "SAVE FAILED: could not write $OUT — the run dir is kept"; exit 1; }
  echo "SAVED: $OUT"
fi
```

If any `⚠ working tree changed …` fired during a Claude-backend round, append `working tree changed during a Claude-backend review (unattributed)` to `DUET_NOTE` (semicolon-separated) before the block above runs. The block's last line is `SAVED: <path> …` or `SAVE FAILED: …`. On `SAVE FAILED`, skip Step 4 and go to Step 5 (the block touched the keep marker, so the run dir stays; keep-awake is released), then report the failure and the run dir in Step 6 instead of a lock. Otherwise report the saved path to the user.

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
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-keepawake stop "$RUN_DIR/keepawake" || true   # release keep-awake started in Step 1, before the run dir goes
# The keep marker is a file: KEEP=1 set in an earlier block does not reach this
# fresh shell. A seeded plan git does not hold, or a failed save, sets it.
if [ "${KEEP:-0}" = "1" ] || [ -f "$RUN_DIR/keep" ]; then
  echo "Process artifacts kept at: $RUN_DIR"
fi
: > "$RUN_DIR/koji-done"
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scratch finish "$RUN_DIR" || true   # prints one line: show it to the lead (keep: it removes nothing)
```

## Step 6 — Report

Print a brief summary:

```
duet-plan: locked
Topic:    <topic>
Path:     <PLANS_DIR>/<slug>.md
Rounds:   <N> (limit was <LIMIT>)
Lead:     <duet-lead>
Setup:    <duet-setup, e.g. both families · outside max (agy + codex) · claude max/inherit · fan-out auto> — <ROUND_LOG, e.g. r1=both r2=both>
Outside:  <duet-outside, e.g. r1=agy xhigh, r2=codex xhigh>
Final verdicts: drafter=<V>, reviewer=<V>
```

Read `Setup:`, the round log and `Outside:` from the **saved plan's frontmatter** (`duet-lead:`, `duet-setup:`, `duet-round-reviewers:`, `duet-outside:`, `duet-outside-notes:`; the setup summarized through `koji-duet-setup summary`) — Step 5 has already removed `$RUN_DIR`, so the plan file is the only durable record. When the strategy is `claude`, or any round record has no outside component (the lead's own name such as `claude` or `codex`, `outside-*-substituted`, `both:outside-unavailable`), add one line: *"Note: same-model round(s) — a fresh context of the lead's own family reviewed, not the outside voice; weaker cross-model signal."* — except for a round whose saved `duet-outside` entry shows a counted second critic (`+ agy …` or `+ codex …`): an outside family took part there. Read this from the saved plan; the run dir is gone. Repeat any `⚠ working tree changed …` line that fired, and each `duet-outside-notes:` entry. Print a non-empty `duet-note:` as `Note: <duet-note>`; when it says `locked without consensus`, the first line is `duet-plan: locked without consensus (unattended: no question asked)`.

`Path:` is the `SAVED:` path Step 3 printed. On a **seeded run**, add `(revised in place)` — or `(the plan changed during the run; this result is saved beside it)` — then `See the changes: git diff -- <path>` when the plan is tracked in git, and `Original: <run dir>/seed-original.md` when Step 5 kept the run dir for it. After **`SAVE FAILED`**, print `duet-plan: not saved — <the reason Step 3 printed>` and `Run dir kept: <run dir>` instead of the lock summary.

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
