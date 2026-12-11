---
name: duet-impl
description: "Walks a saved plan: 1 foundation gate + N post-foundation gate reviews where the Nth IS the final /duet-review; who reviews (an outside voice (agy → codex), Claude, both, or Claude-then-outside-voice) is asked at run start. Invocation requires the 'duet' keyword."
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

Walks a saved plan from `/duet-plan` (or any structured plan). **Total reviewer passes = 1 foundation gate + N post-foundation reviews, where the Nth IS the final `/duet-review`** — never schedule a gate review immediately before the duet-review (it already runs both families + cross-review; a back-to-back gate review is duplicate work). Who reviews each gate — the outside voice (agy → codex), a fresh-context Claude, both, or Claude with an outside-voice confirmation — is the **duet setup** asked at run start. N follows one rule: one review every two to five steps, closer for bigger steps. See **Review checkpoint strategy** below for placement.

## Preamble

```bash
source <(~/.claude/skills/koji/bin/koji-detect)
~/.claude/skills/koji/bin/koji-update-check $([ "${UNATTENDED:-}" = 1 ] && echo --notice)   # unattended: a notice, never the update question
# Outside-voice preflight, for EVERY strategy: refuses to run when THIS session
# itself runs inside another agent's harness (codex or agy — an outside voice
# cannot be the same model), prints the provider order, and warns on a
# known-bad codex CLI.
# Exit 78 = harness mismatch. It must STOP THE RUN, not just this block.
~/.claude/skills/koji/bin/koji-outside-preflight || exit $?
echo "=== koji duet-impl ==="
echo "Project: $PROJECT_NAME"
```

**If the preamble exits 78 — harness mismatch.** This session runs inside another agent's harness (codex or agy), so no outside voice can review it. That holds under the `claude` strategy too: there, every "fresh Claude" reviewer is that agent's model. Stop the run and report *"outside review unavailable: harness mismatch; no outside process started. Missing coverage."* **Never substitute a fresh-context Claude reviewer for it** — the quota-substitution rule does not apply here. Inside another agent's harness that substitution makes Reviewer A review itself, which is exactly the two-placeholders-into-a-PASS failure koji forbids. A failed Bash block does not halt the agent; stopping is your job.

## Arguments / plan-path resolution

The plan file path comes from the user's invocation. Examples:

| User said | How to resolve |
|---|---|
| `duet-impl plans/oauth.md` | Treat as direct path |
| `duet-impl the oauth plan` | Glob `$DOCS_PATH/plans/*oauth*.md`; if 1 match, use it; if multiple, AskUserQuestion to pick |
| `let's duet impl what we just planned` | Find most recently modified file in `$DOCS_PATH/plans/` |
| `duet-impl` (no plan) | AskUserQuestion to pick from `$DOCS_PATH/plans/*.md` |

**Intent, not flags** — koji skills read natural-language intent; there is no argv to parse. When the user's phrasing signals one of these, set the matching internal variable before Step 1; otherwise the default holds:

- **Resume from a gate** → `FROM_GATE`. By default the walk starts at the first segment. If the user wants to skip earlier work on a re-run ("resume from the handlers gate", "start at gate X", "skip the foundation, pick up at Y"), set `FROM_GATE` to that gate's name.
- **Skip the final review** → `NO_FINAL_REVIEW`. The run ends with a `/duet-review` by default. If the user only wants a partial implementation with no end-of-run review ("don't run the final review", "skip duet-review", "partial impl only"), set `NO_FINAL_REVIEW=1`. Note: the last intermediate gate then becomes the run's de-facto final review, yet it still follows the gate rule (an outside-voice quota substitutes a fresh-context Claude reviewer). If you skip the duet-review, the run's last verdict may carry no outside-voice signal — the Step 6 report says which backend reviewed each gate.
- **Skip the promise audit** → `NO_PROMISE_AUDIT`. The cumulative promise audit (Step 3a) runs by default. If the user opts out ("skip the promise audit", "no promise check"), set `NO_PROMISE_AUDIT=1`. It is also implied whenever `NO_FINAL_REVIEW=1`.
- **Retry budget per gate** → `RETRIES`. Each gate gets 1 fix-and-retry attempt by default, and that re-review reads only the fix (2c). If the user wants a different budget ("no retries", "fail fast", "2 retries"), set `RETRIES` to that number.
- **Outside-voice quota back-off** → `QUOTA_BACKOFF` (interval seconds, default 900) / `QUOTA_MAX_WAITS` (cap, default 20 ≈ 5h). These govern **only the final gate** — the embedded `/duet-review` — which backs off and auto-resumes when the 5-hour window restores. At gates 1..N-1 an outside-voice quota reply (or a start failure) — after every provider in the order failed — does **not** wait: the gate falls to the other family per the strategy — a fresh-context Claude substitute under `codex`, Claude alone under `both`, the Claude verdict alone at a `claude-then-codex` confirm — and the next gate tries the outside voice again (Step 2c). Tune via intent ("retry every 10 minutes", "give up after an hour", "wait all night") — carry the phrase into the final `/duet-review` invocation.
- **Duet setup from the phrase** → an overlay for the setup tuple. Fields the phrase states ("with both reviewers", "outside voice only", "at max", "quick gates" → high, "claude reviewer on sonnet") are set (a phrase that names a provider — "use codex", "agy only" — sets the global `outside_order` instead, and the reply says so); when the phrase fixes the strategy there is no setup question at all. See "Duet setup" below.
- **Unattended** → `UNATTENDED`. If the user will be away and wants no question ("unattended", "no prompts"), set `UNATTENDED=1` in the Preamble block and in Step 1's block: the run then asks nothing — no update or setup question, Step 3c applies the arbiter's fix rulings and Step 5 only lists its proposals — and the result says so.

**Stuck gates never block (default, no toggle).** When a gate can't clear after `RETRIES` + the consult round, the unresolved HIGH is recorded as a **deferral** — appended to `$RUN_DIR/deferred-findings.md` and the Step 6 report — and the walk proceeds. The deferred code stays in the cumulative diff, so the end-of-run `/duet-review` re-examines it. This is the only posture at gates 1..N-1: they never freeze on a modal prompt, so the walk itself can run unattended. (Only Step 3c and Step 5's conventions capture may still ask, at the end of the run — policy prompts under the autonomy principle, not gate decisions — and not when the run is `UNATTENDED`.) Nothing is silently dropped — every deferral is a documented decision surfaced at end-of-run.

## Duet setup

Who reviews each gate, at what effort, on which Claude model is decided **at the start of this run** — one question, remembered — never from `.koji.yaml`. Full contract (the tuple, the resolution order, the dialog, agent definitions, mapping table, read-only clause, slot rule, quota rule): [`../references/reviewer-backend.md`](../references/reviewer-backend.md). Resolve it **before Step 1's block**: baseline (last pick, else defaults) → phrase overlay → if the strategy is still open and the run is not unattended, ask (*reuse* the last setup, or the three-question dialog) → `EFFECTIVE`. The four strategies at gates 1..N-1 (gate N is the embedded `/duet-review`, which receives the same tuple):

- **`codex`** (default) — the outside voice reviews the gate (agy, then codex: `outside_order`); an outside-voice quota/error — every provider failed — substitutes a fresh-context Claude for that gate.
- **`claude`** — a **fresh-context Claude subagent** (never a fork) reviews the gate. No outside voice until the final review, which is Claude-B too — same-model caveat in the report.
- **`claude-then-codex`** — Claude reviews the gate; when Claude finds no HIGH, **one outside-voice call confirms the pass on the same snapshot** before the gate passes. Its HIGHs go into the fix loop like any others; the next attempt starts with Claude again. Cheap iteration, one expensive call per pass.
- **`both`** — the outside voice **and** a fresh-context Claude review the gate in parallel on the same prompt; findings merge through `koji-duet-synthesize`, and the two families cross-review what only one of them raised before the HIGH count is taken. Most calls, strongest signal.

The outside voice runs at the tuple's codex effort (`max` / `xhigh` / `high`, which agy clamps to what its model offers; ~30-min timeout at the top tiers); Claude reviewers run as `koji-reviewer-<effort>` agents. The deadline is derived from that effort at each dispatch — 900s at `high`, 1800s otherwise — so it holds in every fresh shell without an exported variable.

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

A `<!-- gate: NAME -->` marker is a place where a gate may land, not a gate that must run: space the gates by the rule above and put them on markers where they fit. When the plan marks more gates than the rule places, say both counts in the Step 1 announcement. When `FROM_GATE` names a marker the rule did not pick, set it to the next picked gate. For plans without markers (the common case), derive boundaries from structure: numbered `### Step N` headings, sectional H2/H3 breaks, or the agent's reading of natural cohesion.

## Step 1 — Identify checkpoints from the plan

The agent reads the plan and decides checkpoint placement per the **Review checkpoint strategy** above. This is a judgment call from plan structure — no parser tool.

```bash
PLAN_FILE="<resolved-path>"
[ -f "$PLAN_FILE" ] || { echo "ERROR: plan not found: $PLAN_FILE"; exit 1; }

# Capture starting SHA (for diff computation later)
START_SHA=$(git rev-parse --verify HEAD 2>/dev/null) || { echo "ERROR: no commits yet"; exit 1; }
T=${TMPDIR:-/tmp}; RUN_DIR=$(mktemp -d "${T%/}/duet-impl-XXXXXX")
# Fail fast: every gate freezes the tree it reviews. If that cannot work here
# (an unreadable file, a nested repo with no commit), no gate could ever pass —
# stop now with git's reason instead of paying for reviews that cannot count.
~/.claude/skills/koji/bin/koji-tree-snapshot capture "$RUN_DIR/probe.tree" >/dev/null \
  || { echo "ERROR: cannot freeze the working tree (git's reason is above) — no gate could pass. Fix it and re-run."; exit 1; }

# Duet setup (see "Duet setup" above). EFFECTIVE was resolved just before this
# block (phrase overlay → reuse prompt → dialog → defaults); substitute it here.
# Validate, save as the last pick, record for the run: every later block
# re-reads $RUN_DIR/duet-setup rather than trusting a variable to survive.
KDS=~/.claude/skills/koji/bin/koji-duet-setup
TUPLE=$("$KDS" validate "<EFFECTIVE tuple>") || exit 1
~/.claude/skills/koji/bin/koji-config set duet_setup "$TUPLE"
printf '%s\n' "$TUPLE" > "$RUN_DIR/duet-setup"
STRATEGY=$("$KDS" field "$TUPLE" 1)        # both | claude-then-codex | codex | claude
EFFORT=$("$KDS" field "$TUPLE" 2)          # the outside voice's effort (codex model_reasoning_effort, agy --effort)
CLAUDE_EFFORT=$("$KDS" field "$TUPLE" 3)   # koji-reviewer-<effort> agent for the Claude legs; inherit → general-purpose
CLAUDE_MODEL=$("$KDS" field "$TUPLE" 4)    # Agent `model` param; inherit → omit
RETRIES="${RETRIES:-1}"
printf '%s\n' "$RETRIES" > "$RUN_DIR/retries"   # koji-loop reads it at each gate (2c): every block is a fresh shell
if [ "${UNATTENDED:-}" = "1" ]; then : > "$RUN_DIR/unattended"; fi   # Steps 3c and 5 read it, hours later
# Gate leg for gates 1..N-1 (gate N is the embedded /duet-review, handed the same tuple).
GATE_LEG=$(~/.claude/skills/koji/bin/koji-duet-backend impl-gate "$RUN_DIR/duet-setup") || exit 1   # codex | claude | both
# Intent-set vars (see "Intent, not flags" above). Initialized here so the
# reads below run cleanly under set -u even when no intent was signalled.
FROM_GATE="${FROM_GATE:-}"           # gate name to resume from (Step 2a)
FROM_GATE_REACHED="${FROM_GATE_REACHED:-}"  # loop state for the FROM_GATE resume skip (Step 2a)
NO_FINAL_REVIEW="${NO_FINAL_REVIEW:-}"      # skip end-of-run /duet-review (Step 3b)
NO_PROMISE_AUDIT="${NO_PROMISE_AUDIT:-}"    # skip the promise audit (Step 3a)
QUOTA_BACKOFF="${QUOTA_BACKOFF:-900}"        # outside-voice quota back-off interval (s) — final gate (/duet-review) only
QUOTA_MAX_WAITS="${QUOTA_MAX_WAITS:-20}"     # cap on quota back-off retries — final gate only (~5h)
B_RETRIED="${B_RETRIED:-0}"                  # Claude-leg malformed-reply retry used at this gate attempt (0/1)
echo "Start SHA: $START_SHA | Run dir: $RUN_DIR | Retries/gate: $RETRIES | Duet setup: $("$KDS" summary "$TUPLE")$([ -f "$RUN_DIR/unattended" ] && echo " · unattended") | Gate leg: $GATE_LEG | Plan gate markers: $(grep -c '<!-- gate:' "$PLAN_FILE")"
```

**Known issues.** If the plan or the user names issues as already known and accepted, write them now to `$RUN_DIR/known-issues.md` with the Write tool, in the format and under the rules of "Known issues" in [`../references/reviewer-backend.md`](../references/reviewer-backend.md). Every gate prompt, the consult and the final review read that one file; deferred gate findings never go in it.

Then **read the plan** (via the `Read` tool), identify the natural checkpoint boundaries per the strategy above, and announce the proposed plan in one sentence before Step 2 begins. State explicitly: foundation gate (yes/no), `N`, the positions, and the total reviewer-pass count. Example:

> "Plan has 2 foundation steps + 9 post-foundation steps. Proposing **foundation gate (gate review after Step 2)** + **`N=2` post-foundation reviews**: a gate review after Step 6 (the plan's `handlers` marker), final `/duet-review` after Step 11. **Total: 3 reviewer passes** (1 foundation + 2 post-foundation, the second of which IS the duet-review). The plan marks 6 gates; the rule places 2 before the final review."

The user can redirect before any work starts. Each checkpoint becomes a "segment" used by Step 2 — checkpoint name + the plan text governing that segment's scope. Note that the FINAL segment's review is the `/duet-review` itself (Step 3 below), so Step 2 walks only the foundation gate + the `1/N … (N-1)/N` gate reviews — Step 2 does NOT execute a gate review at position `N/N`.

**Create the progress task list** (when `TaskCreate` is available; without it, skip the list: the gate records stand in). With the checkpoints fixed, call `TaskCreate` to lay out the walk as a task list — one task per segment in plan order, named for its checkpoint (e.g. `Foundation: types + scaffolding`, `Segment 2: handlers`), plus a final task for the `/duet-review` pass. Step 2 keeps it current.

## Step 2 — Walk gate-reviewed checkpoints

**Keep the machine awake for the walk** (once, before the per-checkpoint loop): the gate reviews dispatch as background tasks across many turns, so the user can step away. Each run holds its own; never touches a caffeinate the user started. Torn down in Step 6. No `/wrap` dependency.

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
~/.claude/skills/koji/bin/koji-keepawake start "$RUN_DIR/keepawake" || true
```

For each checkpoint that has a gate review attached (foundation gate + the `1/N … (N-1)/N` post-foundation positions), in order:

> NOTE: the `N/N` position is the final `/duet-review`, handled by Step 3 — **do not** schedule a gate review at end-of-plan. Step 2 stops one position short of the end: after the last gate (at once, when the plan has none), implement the final segment (2b), then go to Step 3.

**Keep the task list current** (when Step 1 made one). As you walk each checkpoint: `TaskUpdate` its task to `in_progress` when its segment work begins (2b), and to `completed` when its gate review passes (2d PASS). Mark the final `/duet-review` task `completed` once Step 3's verdict is in. The user is watching this checklist — it must track the real state of the walk.

### 2a. Skip earlier gates when resuming (`FROM_GATE`)

```bash
if [ -n "$FROM_GATE" ] && [ "$gate_name" != "$FROM_GATE" ] && [ "$FROM_GATE_REACHED" != "1" ]; then
  echo "Skipping $gate_name (resuming from gate: $FROM_GATE)"
  continue
fi
FROM_GATE_REACHED=1
```

### 2b. Implement the segment

The agent reads the gate's governing plan text and executes the described work using Edit/Write/Bash tools. This is the part where /duet-impl effectively does the coding — the plan tells *what*, the agent figures out *how* (file paths, edits, test runs).

Concretely the agent should:
1. Re-read the plan section(s) for this gate. Identify concrete file edits, new files, dependency changes, test additions.
2. Make the changes via Edit/Write tools.
3. If the plan specifies running tests/commands, run them via Bash.
4. Fix the segment's diff base:
   ```bash
   # PREV_GATE_SHA is the previous gate's snapshot commit — 2d creates it with
   # commit-tree (a dangling commit; HEAD never moves during the walk) and writes
   # it to $RUN_DIR/gate-<prev>-snapshot.txt. Fresh shell: read that file rather
   # than trusting a remembered variable. First gate: START_SHA.
   SEGMENT_START_SHA="${PREV_GATE_SHA:-$START_SHA}"
   # Filesystem-safe gate id for every $RUN_DIR file keyed by this gate: a plan
   # marker like `<!-- gate: API / UI -->` is a legal name but not a legal path.
   # The cksum suffix keeps ids unique: "API / UI" and "API---UI" must not share files.
   gate_id="$(printf '%s' "$gate_name" | tr -c 'A-Za-z0-9._-' '-')-$(printf '%s' "$gate_name" | cksum | cut -d' ' -f1)"
   ```
   With the Write tool, put the gate's plan text in `$RUN_DIR/gate-<gate_id>-phase.md`; every review of this gate reads it. When the diff alone does not show the work (files never run yet, review material outside git, a MEDIUM or LOW fixed by choice), say so in `$RUN_DIR/gate-<gate_id>-note.md`.
5. **Docstrings and comments describe the code, not its history.** Write them to open-source product standard: what the function, class, or module does, what it needs, what it returns, and any constraint a caller must know. Usage examples are welcome where the language's docstring convention supports them (Dart `///` blocks, Python doctests, Rust `///` examples, Go `Example` functions) — they show how to call the thing, not how it was built. Never include dates, version numbers, plan or gate names, reviewer references, "per X", "see plan Y", or why a decision was made. A "why" that explains a non-obvious constraint in the code itself ("must run before X because Y holds the lock") is about the code and stays. Provenance belongs in the commit message and the session log. **Before staging, re-read every docstring and comment this segment added or changed against that rule and fix them on the spot** — this self-check is the enforcement; the gate reviewer only backstops it at `medium`.

**Stage everything** (`git add -A`) after segment work: an untracked new file is invisible to a plain `git diff` until it is in the index, and Step 3's cumulative diff and `/wrap` read the staged state. 2c does not depend on it — it freezes the whole tree, untracked files included, through a temporary index.

### 2c. Gate review at this gate (background)

Set up the attempt — common to every strategy. The backend record decides the leg, and a pending confirm is **resumable**: it is never re-armed and never re-snapshotted, so the outside voice reviews exactly what Claude reviewed. If the tree cannot be frozen (the capture fails twice), the block stops with `NO review is dispatched`: record the deferral `reviewed tree not recorded` (template in 2d), run the deferred snapshot lines of "After the consult", and go to the next gate — no leg, no 2d. A review that could never pass is not paid for.

```bash
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"   # the tree capture below runs in the project root
# The attempt number lives on disk (koji-loop), not in this shell: 2d advances it.
~/.claude/skills/koji/bin/koji-loop start "$RUN_DIR" "gate-$gate_id" gate "$(cat "$RUN_DIR/retries" 2>/dev/null || echo 1)" || exit 1
attempt=$(~/.claude/skills/koji/bin/koji-loop get "$RUN_DIR" "gate-$gate_id" round) || exit 1
BASE_REC="$RUN_DIR/gate-${gate_id}-attempt-${attempt}.base"   # present = a fix review: the tree before the fix (2d, Step 3c)
REC="$RUN_DIR/gate-${gate_id}-attempt-${attempt}-backend.txt"
SEGMENT_DIFF_FILE="$RUN_DIR/diff-${gate_id}-attempt-${attempt}.patch"
PROMPT_TXT="$RUN_DIR/prompt-${gate_id}-attempt-${attempt}.txt"
RAW="$RUN_DIR/codex-${gate_id}-attempt-${attempt}.raw"
FINDINGS="$RUN_DIR/findings-${gate_id}-attempt-${attempt}.json"          # the slot 2d reads — every strategy ends here
A_SLOT="$RUN_DIR/findings-${gate_id}-attempt-${attempt}-claude.json"   # both: Claude's family slot · claude-then-codex: the archived Claude array
B_SLOT="$RUN_DIR/findings-${gate_id}-attempt-${attempt}-codex.json"    # both: codex's family slot
V="$RUN_DIR/gate-${gate_id}-attempt-${attempt}-verdict.json"           # both: the merged verdict
B_RETRIED=0
case "$(cat "$REC" 2>/dev/null)" in
  claude+codex-confirm)
    # Confirm re-entry (2d armed it): the outside voice must review the SAME snapshot
    # Claude reviewed, and the fallback needs Claude's archived array. Reuse; never
    # recompute — the attempt's .tree included, so 2d's PASS check covers the confirm.
    [ -f "$SEGMENT_DIFF_FILE" ] && [ -s "$PROMPT_TXT" ] && ~/.claude/skills/koji/bin/koji-duet-findings-check "$A_SLOT" \
      || { echo "ERROR: confirm re-entry without the attempt's diff/prompt/validated Claude archive — run state lost"; exit 1; }
    LEG=codex ;;
  *)
    # The tree this attempt reviews, frozen as a git tree object: koji-tree-snapshot
    # stages everything, untracked files included, into a TEMPORARY copy of the
    # index (yours is untouched), writes it as a tree, and the diff is built FROM
    # THAT OBJECT — so the diff is exactly what 2d checks and snapshots. A gate
    # passes only on the tree it reviewed, and a reviewer with shell access (agy
    # with bypass on) or concurrent work can move the working tree mid-review. A
    # capture is retried once; one that fails twice dispatches no review at all.
    TREE_REC="$RUN_DIR/gate-${gate_id}-attempt-${attempt}.tree"
    if TREE=$( cd "$PROJECT_ROOT" && ~/.claude/skills/koji/bin/koji-tree-snapshot capture "$TREE_REC" ) \
       || TREE=$( sleep 2; cd "$PROJECT_ROOT" && ~/.claude/skills/koji/bin/koji-tree-snapshot capture "$TREE_REC" ); then
      # A fix review reads only the fix: the diff from the tree reviewed before it.
      # Otherwise the frozen tree vs the previous gate's snapshot (2d) or START_SHA — segment-local.
      if [ -s "$BASE_REC" ]; then read -r FROM _ < "$BASE_REC"; else FROM="$SEGMENT_START_SHA"; fi
      ~/.claude/skills/koji/bin/koji-review-diff -C "$PROJECT_ROOT" "$FROM" "$TREE" > "$SEGMENT_DIFF_FILE" \
        || { rm -f "$SEGMENT_DIFF_FILE"; echo "ERROR: cannot build the gate's diff (git's reason is above)" >&2; exit 1; }
    else
      rm -f "$TREE_REC"
      echo "⚠ gate $gate_name: cannot freeze the tree for review, twice (git's reason is above) — NO review is dispatched: record the deferral 'reviewed tree not recorded' and go to the next gate"
      exit 0
    fi
    # The prompt, written ONCE per attempt from files (2b's phase and note files,
    # known issues, the patch; a fix review adds the findings to fix). Every leg
    # reads it; the backend never changes it. It stops on an empty phase file.
    ~/.claude/skills/koji/bin/koji-gate-prompt "$RUN_DIR" "$gate_id" "$attempt" "$gate_name" || exit 1
    # The run's setup file is authoritative; a missing file is lost run state (exit 3), never "codex".
    LEG=$(~/.claude/skills/koji/bin/koji-duet-backend impl-gate "$RUN_DIR/duet-setup") || exit 1   # codex | claude | both
    printf '%s\n' "$LEG" > "$REC" ;;
esac
echo "Gate $gate_name attempt $((attempt+1)): leg = $LEG"
```

**Run the leg(s) matching `LEG`.** `codex` → the codex leg. `claude` → the Claude leg. `both` → **both legs in parallel** on the same `$PROMPT_TXT`, then the merge below. Every leg reads `$PROMPT_TXT`; the Claude leg appends the read-only clause. **A slot file exists only when it holds a validated array**: every array is written to `<slot>.tmp`, checked with `~/.claude/skills/koji/bin/koji-duet-findings-check`, and renamed into place — the classifier writes `[]` on `EMPTY`, and a parseable-but-malformed array must never sit where 2d reads it as a clean review. The same-file-slot rule and the `both` two-slot exception are in [`../references/reviewer-backend.md`](../references/reviewer-backend.md).

#### 2c — codex leg: the outside voice (`LEG=codex`, a `both` half, or the confirm step)

```bash
# Fresh shell: these come from earlier blocks and are EMPTY here unless the
# agent re-substitutes them. Unset, they do not fail — they build a prompt with
# a hole in it, or write output to the wrong path, and the reviewer's honest
# answer to the wrong question then classifies as a clean pass.
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
: "${RAW:?RAW unset — re-substitute it in this block}"
# Fresh shell: effort from the run's setup file, never a Step 1 variable — and
# the same is true of TIMEOUT, which Step 1 set in a different shell.
EFFORT=$(~/.claude/skills/koji/bin/koji-duet-setup field "$(head -n1 "$RUN_DIR/duet-setup")" 2) \
  || exec ~/.claude/skills/koji/bin/koji-dispatch-abort "$RAW.exit" 79 "cannot read the run's duet setup — effort unresolved"
case "$EFFORT" in high) TIMEOUT=900 ;; *) TIMEOUT=1800 ;; esac   # derived, not re-defaulted: an unexported TIMEOUT=900 does not cross a shell boundary
# $PROMPT_TXT is written back in 2b and REUSED verbatim by a resumed
# claude+codex-confirm attempt, so this block validates the file, never the
# variable that built it. `-s` is true for a one-byte file, so a prompt that was
# never filled — a lone newline — would pass it; require actual content. Failing
# here rather than downstream matters: a preparation failure that reaches
# collection classifies as ERROR and substitutes a Claude reviewer with the SAME
# empty prompt, whose honest `[]` then passes the gate.
: "${PROMPT_TXT:?PROMPT_TXT unset — re-substitute it in this block}"
# Record the terminal code BEFORE failing. A bare `exit` here writes no .exit
# file, and a missing .exit classifies as ERROR — which substitutes a Claude
# reviewer on this same empty prompt, the exact outcome this guard forbids.
grep -q '[^[:space:]]' "$PROMPT_TXT" 2>/dev/null \
  || exec ~/.claude/skills/koji/bin/koji-dispatch-abort "$RAW.exit" 79 "gate prompt missing or empty — not dispatching a review of nothing, and not substituting either"

# Prompt file → koji-outside-exec on stdin. It walks outside_order (agy, then
# codex), hands each provider the same regular file (stdin EOFs, no CLI blocks
# on it), moves on when a reply is not a findings array, and records who
# answered in $RAW.provider.
~/.claude/skills/koji/bin/koji-outside-exec "$TIMEOUT" "$EFFORT" "$PROJECT_ROOT" "$RAW.provider" --expect findings \
  < "$PROMPT_TXT" > "$RAW" 2> "$RAW.err"
CE=$?; echo "$CE" > "$RAW.exit"
# Exit 78 is a harness mismatch, NOT a reviewer failure: stop the run, report
# missing coverage, and do not substitute a Claude reviewer. An `if` block, not
# `[ ... ] && ...`: as the last command of the block the && form returns 1 on a
# SUCCESSFUL review, so the harness would report every good dispatch as failed.
if [ "$CE" = "78" ]; then
  echo "FATAL: harness mismatch — stop the run, do not classify, do not substitute" >&2
fi
```

Run this Bash block with **`run_in_background: true`**. Tell the user: *"Gate '$gate_name' attempt $((attempt+1)): outside voice reviewing in the background."* Then return control. When the notification arrives, **classify into a temp file and publish only a validated array**:

```bash
SLOT="$FINDINGS"; [ "$(cat "$REC")" = "both" ] && SLOT="$B_SLOT"
rm -f "$SLOT.tmp"
# 78 is a harness mismatch, not a reviewer state. It must be caught BEFORE the
# classifier, which would call it ERROR and route it into Claude substitution —
# the one substitution that is never valid, because inside another agent's
# harness the substitute is Reviewer A. Stop the run instead.
# A MISSING status file is terminal too, not ERROR: the dispatch block died
# before recording anything, and koji-codex-classify defaults a missing file to
# 1 — which is the substitution path. No status means no review happened.
[ -f "$RAW.exit" ] || { echo "FATAL: the dispatch block never recorded a status — it did not run to completion. Fix the block; do not substitute." >&2; exit 79; }
case "$(cat "$RAW.exit" 2>/dev/null)" in
  78) echo "FATAL: harness mismatch — no outside review happened. Stop the run; do not substitute." >&2; exit 78 ;;
  79) echo "FATAL: the dispatch block was malformed (bad timeout/effort/root/record/prompt) — no call was made. Fix the block; do not substitute." >&2; exit 79 ;;
esac
sed 's/^/outside voice: /' "$RAW.provider" 2>/dev/null || echo "outside voice: (no record)"
STATE=$(~/.claude/skills/koji/bin/koji-codex-classify "$RAW" "$RAW.err" "$RAW.exit" --json-out "$SLOT.tmp")
case "$STATE" in
  OK) if ~/.claude/skills/koji/bin/koji-duet-findings-check "$SLOT.tmp"; then mv "$SLOT.tmp" "$SLOT"; else rm -f "$SLOT.tmp"; STATE=MALFORMED; fi ;;
  *)  rm -f "$SLOT.tmp" ;;   # a codex reply that is not a findings array is not a review — the classifier's [] on EMPTY never reaches the slot
esac
echo "Gate $gate_name attempt $((attempt+1)): outside-voice state = $STATE (record: $(cat "$REC"))"
```

Branch on `$STATE`, by record:

- **`OK`** → the slot is published. Record `codex` or `claude+codex-confirm` → proceed to 2d. Record `both` → the `both` merge below.
- **`MALFORMED`** (array failed the check) → when `B_RETRIED=0`, set `B_RETRIED=1` and re-dispatch the codex leg once with *"Your last response was not a JSON array of the requested shape — re-output ONLY the array, `[]` if none."* appended to the prompt; a second failure → treat as `ERROR` below.
- **`QUOTA` / `ERROR` / `TIMEOUT` / `EMPTY`** — the wrapper's final state, after every provider in the order failed — **substitute, never `[]`.** Gates 1..N-1 are not final, so there is no back-off here (only gate N — the embedded `/duet-review` — waits on quota). By record:
  - **`codex`** → log `⚠ outside voice $STATE — gate $gate_name reviewed by fresh-context Claude`, overwrite the record — `printf 'codex-quota-substituted\n'` for `QUOTA`, `printf 'codex-error-substituted\n'` for the other three — and run the **Claude leg below** for this same attempt on the same `$PROMPT_TXT`. Substitution is per-review, not a mode switch: the next gate tries the outside voice again, since the 5-hour window may have restored.
  - **`both`** → the outside-voice side is **unavailable** for this attempt; the Claude leg is already running or in — no substitution. Continue at the `both` merge below.
  - **`claude+codex-confirm`** → Claude confirming Claude is nothing, so no substitution: `printf 'claude+codex-unavailable\n' > "$REC"`, then `~/.claude/skills/koji/bin/koji-duet-findings-check "$A_SLOT" && cp "$A_SLOT" "$FINDINGS"` (the archived Claude array, re-validated — 2d needs a real array, never `[]`; a failed check here is lost state: `exit 1`), log `⚠ outside voice $STATE at the confirm step — gate $gate_name passes on the Claude verdict alone`, and proceed to 2d. Non-final; the walk never blocks; Step 6 names the gate.

#### 2c — Claude leg (`LEG=claude`, a `both` half, or an outside-voice substitution)

Record the tree state first — the Claude backend has no `-s read-only` sandbox, only an instruction, so the run detects (not prevents) a reviewer that edits:

```bash
: "${RAW:?RAW unset — re-substitute it in this block}"   # an empty prefix would write ".fp" into the repo root
~/.claude/skills/koji/bin/koji-tree-fingerprint > "$RAW.fp"   # compared on collection
```

**Call the `Agent` tool** — a literal tool call; do not narrate "spawning a reviewer" and write the findings yourself. The reviewer runs in a **fresh Agent context, never a fork** — a fork inherits the implementer's view of the segment, which is exactly the blind spot a gate review exists to catch.

- `subagent_type`: `koji-reviewer-$CLAUDE_EFFORT` (e.g. `koji-reviewer-max`) when `$CLAUDE_EFFORT` is not `inherit`; otherwise `general-purpose`. Unknown type (agents not installed) → print `⚠ koji-reviewer-<x> not installed — run koji setup; falling back to general-purpose (inherit effort)`, `touch "$RUN_DIR/claude-effort-fallback"`, re-dispatch with `general-purpose`.
- `description`: `Duet-impl gate '<gate_name>' attempt <attempt+1>: Claude review`
- `model`: **omit this parameter** when `$CLAUDE_MODEL` is `inherit`; otherwise pass its value (`fable` / `opus` / `sonnet`)
- `prompt`: the contents of `$PROMPT_TXT` — the same filled prompt the codex leg reads — followed by the **read-only clause** from `../references/reviewer-backend.md`
- `run_in_background`: `true`

Tell the user: *"Gate '$gate_name' attempt $((attempt+1)): Claude reviewing in the background."* Then return control. When the notification arrives, extract the JSON array from the response, Write it to `<slot>.tmp` — the slot is `$A_SLOT` when the record is `both`, else `$FINDINGS` — run `~/.claude/skills/koji/bin/koji-duet-findings-check` on it, and `mv` it into place only when the check passes; also Write the raw response to `$RAW.claude.txt` so a bad extraction can be debugged. **Do not run `koji-codex-classify` on it** — its quota-marker scan over review prose would misfire — and there is no `.exit` file to read. Then compare the tree fingerprint:

```bash
FP_NOW=$(~/.claude/skills/koji/bin/koji-tree-fingerprint)
[ "$FP_NOW" = "$(cat "$RAW.fp" 2>/dev/null)" ] \
  || echo "⚠ working tree changed while a read-only reviewer was in flight (reviewer or concurrent work) — review snapshot may be stale"
```

If the response has **no parseable array, or the array fails the check**: when `B_RETRIED=0`, set `B_RETRIED=1` and re-dispatch the same Agent call once with the reminder *"Your last response was not a JSON array of the requested shape — re-output ONLY the array, `[]` if none."* On a second failure the Claude reviewer is **unavailable** for this attempt — `rm -f` the temp, never write `[]`. Record `claude` or a `codex-*-substituted` record → record a deferral (reason *"reviewer unavailable — malformed reply ×2"*, template in 2d) and proceed to the next gate — do **not** run 2d. Record `both` → continue at the merge below with the Claude side unavailable. Otherwise proceed to 2d.

#### 2c — `both`: collect, merge, cross-review

Each leg notifies on its own. **A leg that is merely pending is not unavailable**: after the first notification, if the other leg has no terminal result yet (codex: no `$RAW.exit` classified; Claude: no result), confirm what arrived and return control — the next notification re-invokes you. Degrade only on a terminal failure (codex non-`OK` after its retry; Claude malformed ×2). Once both families have a terminal result:

- **`$A_SLOT` and `$B_SLOT` both exist** → synthesize (below).
- **Exactly one exists and the other family failed terminally** → publish the terminal record **first**, then the slot: `printf 'both:claude-only\n' > "$REC"` (the outside voice failed) or `printf 'both:codex-only\n' > "$REC"` (Claude failed), then `cp "$A_SLOT" "$FINDINGS"` / `cp "$B_SLOT" "$FINDINGS"`. Print `⚠ <family> unavailable at gate $gate_name — reviewed by <other family> alone` (the families are *the outside voice* and *Claude*). Skip the synthesis and cross-review; proceed to 2d. (Record before slot: an interruption between the two leaves an empty slot under a terminal record, never a one-family array under a record that still says `both`.)
- **Neither** → `printf 'both:unavailable\n' > "$REC"`, record a deferral (*"reviewer unavailable — both families"*), proceed to the next gate; no 2d.

**Synthesize** — the same merger `/duet-review` uses, into a fresh temp file, validated, then moved. Exit codes 0/1/2 are verdicts (PASS / REJECT / CONTESTED), all valid here; 2d decides from the buckets:

```bash
rm -f "$V.tmp"; SYNTH_RC=0
# Slot B's real backend: who answered the first-pass outside-voice leg, from its
# provider record — the one resolver every skill uses. No record = a run started
# before 0.11.0 → codex; an unusable token → none ("no provider on record").
RAW="$RUN_DIR/codex-${gate_id}-attempt-${attempt}.raw"
B_BACKEND=$(~/.claude/skills/koji/bin/koji-duet-backend provider "$RAW.provider")
~/.claude/skills/koji/bin/koji-duet-synthesize --claude "$A_SLOT" --codex "$B_SLOT" --b-backend "$B_BACKEND" \
  --base "$SEGMENT_START_SHA" --out "$V.tmp" || SYNTH_RC=$?
case "$SYNTH_RC" in 0|1|2) ;; *) echo "ERROR: synthesizer rc=$SYNTH_RC"; rm -f "$V.tmp"; SYNTH_RC=bad ;; esac
[ "$SYNTH_RC" = bad ] || ~/.claude/skills/koji/bin/koji-py -c "import json, sys; v=json.load(open(sys.argv[1])); assert all(k in v for k in ('verdict','cross_review_required','cross_review_done','high_consensus','high_contested','medium'))" "$V.tmp" \
  || { echo "ERROR: synthesizer wrote no valid verdict"; rm -f "$V.tmp"; SYNTH_RC=bad; }
[ "$SYNTH_RC" = bad ] && { printf 'both:unavailable\n' > "$REC"; echo "Gate $gate_name: merge failed — recording a deferral (reviewer unavailable — merge)"; }
[ "$SYNTH_RC" = bad ] || mv "$V.tmp" "$V"
CROSS=$(~/.claude/skills/koji/bin/koji-py -c "import json, sys; print(str(json.load(open(sys.argv[1]))['cross_review_required']).lower())" "$V" 2>/dev/null || echo skip)
echo "Gate $gate_name attempt $((attempt+1)): merged verdict $(~/.claude/skills/koji/bin/koji-py -c "import json, sys; print(json.load(open(sys.argv[1]))['verdict'])" "$V" 2>/dev/null) (cross_review_required=$CROSS)"
```

A `bad` merge is the deferral path above (no 2d). **`CROSS=true`** → **one** cross-review pass, exactly `/duet-review` Step 4a/4b/4c with these files — targets `$RUN_DIR/gate-${gate_id}-attempt-${attempt}-codex-cross-targets.json` (Claude's solo high/medium, for the outside voice to assess) and `…-claude-cross-targets.json` (the outside voice's solo, for Claude), diff = `$SEGMENT_DIFF_FILE`, both cross legs dispatched in parallel and backgrounded: the **codex cross leg** is the Bash block below — the normal provider order (it assesses the *other* reviewer's findings) and its own record `…-codex.cross.provider`; the **Claude cross leg** is the 4b Agent call — not called when its targets file is `[]` (write `[]` to `…-claude.cross.json` instead) — **Call the `Agent` tool**, a **fresh Agent context, never a fork**, the dispatch rule above (`koji-reviewer-$CLAUDE_EFFORT` / `general-purpose`, `model` per `$CLAUDE_MODEL`), the 4b cross prompt with the read-only clause, fingerprinted with `…-claude.cross.fp` — checked with `--cross`, published to `…-claude.cross.json`.

```bash
# Fresh shell: re-substitute RUN_DIR, PROJECT_ROOT, gate_id and attempt. Unset,
# the leg writes to the wrong paths and the re-synthesis reads a stale side.
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
: "${gate_id:?gate_id unset — re-substitute it in this block}"
: "${attempt:?attempt unset — re-substitute it in this block}"
XC="$RUN_DIR/gate-${gate_id}-attempt-${attempt}-codex.cross"   # .prompt .raw .err .exit .provider .json
EFFORT=$(~/.claude/skills/koji/bin/koji-duet-setup field "$(head -n1 "$RUN_DIR/duet-setup")" 2) \
  || exec ~/.claude/skills/koji/bin/koji-dispatch-abort "$XC.exit" 79 "cannot read the run's duet setup — effort unresolved"
case "$EFFORT" in high) TIMEOUT=900 ;; *) TIMEOUT=1800 ;; esac   # derived, not re-defaulted
# The targets ARE the review material: missing, the prompt still builds and the
# outside voice honestly assesses nothing.
[ -s "$RUN_DIR/gate-${gate_id}-attempt-${attempt}-codex-cross-targets.json" ] \
  || exec ~/.claude/skills/koji/bin/koji-dispatch-abort "$XC.exit" 79 "cross-review targets missing or empty — not dispatching a cross-review of nothing"
# An empty list (`[]`, no Claude solo finding) is not dispatched at full price;
# the collection keeps the [] (the .skipped marker).
if [ "$(~/.claude/skills/koji/bin/koji-py -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$RUN_DIR/gate-${gate_id}-attempt-${attempt}-codex-cross-targets.json")" = 0 ]; then
  echo '[]' > "$XC.json"; : > "$XC.skipped"
  echo "Gate $gate_name: no Claude solo findings to assess — the outside-voice cross leg is not dispatched"
  exit 0
fi
# Fill 4b's Reviewer B cross prompt inline — the diff from $RUN_DIR/diff-${gate_id}-attempt-${attempt}.patch,
# the findings to assess from the targets file above — into $CROSS_PROMPT.
printf '%s\n' "$CROSS_PROMPT" > "$XC.prompt"
grep -q '[^[:space:]]' "$XC.prompt" \
  || exec ~/.claude/skills/koji/bin/koji-dispatch-abort "$XC.exit" 79 "cross prompt is empty — \$CROSS_PROMPT was not filled"
~/.claude/skills/koji/bin/koji-outside-exec "$TIMEOUT" "$EFFORT" "$PROJECT_ROOT" "$XC.provider" --expect cross \
  < "$XC.prompt" > "$XC.raw" 2> "$XC.err"
CE=$?; echo "$CE" > "$XC.exit"
if [ "$CE" = "78" ]; then   # an `if`, not `&&` — same reason as the first pass
  echo "FATAL: harness mismatch — stop the run, do not classify, do not substitute" >&2
fi
```

On its notification, collect it with the first pass's terminal guards — 78 and 79 stop the run, never `[]`:

```bash
XC="$RUN_DIR/gate-${gate_id}-attempt-${attempt}-codex.cross"
if [ -e "$XC.skipped" ]; then
  echo "Gate $gate_name: the outside-voice cross leg was not dispatched (no targets) — that side is []"
else
rm -f "$XC.json.tmp"
[ -f "$XC.exit" ] || { echo "FATAL: the cross dispatch block never recorded a status — it did not run to completion. Fix the block; do not degrade to []." >&2; exit 79; }
case "$(cat "$XC.exit" 2>/dev/null)" in
  78) echo "FATAL: harness mismatch — no cross-review happened. Stop the run; do not substitute." >&2; exit 78 ;;
  79) echo "FATAL: the cross dispatch block was malformed — no call was made. Fix the block; do not degrade to []." >&2; exit 79 ;;
esac
sed 's/^/outside voice: /' "$XC.provider" 2>/dev/null || echo "outside voice: (no record)"
STATE=$(~/.claude/skills/koji/bin/koji-codex-classify "$XC.raw" "$XC.err" "$XC.exit" --json-out "$XC.json.tmp")
[ "$STATE" = OK ] && { ~/.claude/skills/koji/bin/koji-duet-findings-check --cross "$XC.json.tmp" || STATE=MALFORMED; }
if [ "$STATE" = OK ]; then mv "$XC.json.tmp" "$XC.json"
else rm -f "$XC.json.tmp"; echo '[]' > "$XC.json"; echo "⚠ outside-voice cross leg $STATE at gate $gate_name — that side is [] (its solo findings stay solo)"; fi
fi
```

A cross leg that fails (non-`OK`, malformed, never returns once the other is in) → `[]` for that side: safe degrade, its solo findings stay solo. Then re-synthesize through the **same temp → validate → move block** with `--claude-cross "…-claude.cross.json" --codex-cross "…-codex.cross.json" --cross-review-done` added (a stale `$V` can never satisfy the check). Single pass only — do not loop.

Finally publish the slot 2d reads: every HIGH, consensus **and** contested — a contested HIGH still blocks, fail closed at an unattended gate. Entries keep their `agreed_by`, which the consult round routes on:

```bash
~/.claude/skills/koji/bin/koji-py -c "
import json, sys
v = json.load(open(sys.argv[1]))
json.dump(v['high_consensus'] + v['high_contested'], open(sys.argv[2], 'w'))
print('Gate $gate_name: %d high (%d consensus, %d contested), %d medium' % (len(v['high_consensus'])+len(v['high_contested']), len(v['high_consensus']), len(v['high_contested']), len(v['medium'])))
" "$V" "$FINDINGS.tmp"
# The downstream slot obeys the same rule as every other: tmp → check → rename, validated or absent.
if ~/.claude/skills/koji/bin/koji-duet-findings-check "$FINDINGS.tmp"; then mv "$FINDINGS.tmp" "$FINDINGS"
else rm -f "$FINDINGS.tmp"; printf 'both:unavailable\n' > "$REC"; echo "Gate $gate_name: merged slot failed validation — recording a deferral (reviewer unavailable — merge)"; fi
```

Then proceed to 2d (a failed merged slot is the deferral path above — no 2d).

### 2d. Decide PASS / FIX / DEFER

```bash
attempt=$(~/.claude/skills/koji/bin/koji-loop get "$RUN_DIR" "gate-$gate_id" round) || exit 1
FINDINGS="$RUN_DIR/findings-${gate_id}-attempt-${attempt}.json"
A_SLOT="$RUN_DIR/findings-${gate_id}-attempt-${attempt}-claude.json"
REC="$RUN_DIR/gate-${gate_id}-attempt-${attempt}-backend.txt"
V="$RUN_DIR/gate-${gate_id}-attempt-${attempt}-verdict.json"
TREE_REC="$RUN_DIR/gate-${gate_id}-attempt-${attempt}.tree"           # the tree object this attempt reviewed (2c)
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
RECORD=$(cat "$REC")
STRATEGY=$(~/.claude/skills/koji/bin/koji-duet-setup field "$(head -n1 "$RUN_DIR/duet-setup")" 1) || exit 1
HIGH_COUNT=$(~/.claude/skills/koji/bin/koji-py -c "import json, sys; print(sum(1 for f in json.load(open(sys.argv[1])) if f.get('severity')=='high'))" "$FINDINGS")
# Mediums are non-blocking but reported (Step 6). Under `both` they live in the merged verdict, not the HIGH-only slot.
if [ -s "$V" ]; then MED_COUNT=$(~/.claude/skills/koji/bin/koji-py -c "import json, sys; print(len(json.load(open(sys.argv[1]))['medium']))" "$V")
else MED_COUNT=$(~/.claude/skills/koji/bin/koji-py -c "import json, sys; print(sum(1 for f in json.load(open(sys.argv[1])) if f.get('severity')=='medium'))" "$FINDINGS"); fi

if [ "$HIGH_COUNT" = "0" ]; then
  if [ "$STRATEGY" = "claude-then-codex" ] && [ "$RECORD" = "claude" ]; then
    # Claude found no HIGH. Not a PASS yet: one outside-voice call confirms it on the
    # SAME snapshot. Archive the (already validated) Claude array, empty the slot, THEN
    # arm the record — re-entry (2c) requires all three, and a crash between the
    # steps leaves a plain `claude` record that simply re-reviews, never a false PASS.
    cp "$FINDINGS" "$A_SLOT" && rm "$FINDINGS"
    printf 'claude+codex-confirm\n' > "$REC"
    echo "Gate $gate_name: Claude found no HIGH — the outside voice confirms on the same snapshot before the gate passes"
    # → back to 2c for this SAME attempt: the record selects the codex leg. Do not touch $attempt.
  else
    # Snapshot integrity: a gate passes only on the tree it reviewed. Compute the
    # tree again the same way (a temporary index; yours is untouched) and compare
    # the tree object and HEAD with 2c's record — every backend, Claude legs
    # included; the confirm reuses its attempt's record.
    SNAP_RC=0; ( cd "$PROJECT_ROOT" && ~/.claude/skills/koji/bin/koji-tree-snapshot same "$TREE_REC" ) || SNAP_RC=$?
    # Not 0 is not a PASS: 3 = 2c recorded no tree (its capture failed); 1 or 4 =
    # the tree or HEAD moved, or git could not stage to compare.
    WHY="the working tree changed while the gate was under review (reviewer or concurrent work)"
    [ "$SNAP_RC" = 3 ] && WHY="the tree this attempt reviewed was not recorded (2c could not freeze it)"
    if [ "$SNAP_RC" = 0 ]; then
      echo "Gate $gate_name: PASS ($MED_COUNT medium noted)"
      # Snapshot the REVIEWED tree object — never a fresh restage — WITHOUT
      # moving HEAD (the walk never commits): a dangling commit the next gate
      # diffs against, so its review is segment-local instead of cumulative.
      # /wrap commits the real work later.
      read -r TREE _ < "$TREE_REC"
      PREV_GATE_SHA=$(git -C "$PROJECT_ROOT" commit-tree "$TREE" -p "$SEGMENT_START_SHA" -m "duet-impl: gate $gate_name snapshot")
      printf '%s\n' "$PREV_GATE_SHA" > "$RUN_DIR/gate-${gate_id}-snapshot.txt"   # durable: the next gate's SEGMENT_START_SHA
      continue   # to next segment
    elif ~/.claude/skills/koji/bin/koji-loop next "$RUN_DIR" "gate-$gate_id" >/dev/null; then
      # Spend one attempt on a re-review of the same kind: a fix review keeps its
      # base and its earlier findings.
      NEXT="$RUN_DIR/gate-${gate_id}-attempt-$((attempt+1))"
      if [ -f "$RUN_DIR/gate-${gate_id}-attempt-${attempt}.base" ]; then
        cp "$RUN_DIR/gate-${gate_id}-attempt-${attempt}.base" "$NEXT.base" \
          && cp "$RUN_DIR/gate-${gate_id}-attempt-${attempt}.prior.json" "$NEXT.prior.json" \
          || { echo "ERROR: cannot carry the fix review's base to the next attempt" >&2; exit 1; }
      fi
      echo "⚠ gate $gate_name: $WHY — re-reviewing from a fresh diff"
      # Loop back to 2c WITHOUT applying fixes: the fresh attempt re-freezes, re-diffs and re-prompts the tree as it is now.
    else
      echo "⚠ gate $gate_name: $WHY — attempt cap reached, recording a deferral"
      # Record a deferral (Why deferred: tree changed during review, or reviewed
      # tree not recorded; template below), then the deferred snapshot lines of
      # "After the consult". The unreviewed change stays in the cumulative diff,
      # so the final /duet-review examines it.
    fi
  fi
else
  # High findings present
  if ~/.claude/skills/koji/bin/koji-loop next "$RUN_DIR" "gate-$gate_id" >/dev/null; then
    # The next attempt is a fix review: it diffs from the tree reviewed here and
    # lists exactly what this round must fix: the HIGHs and the style MEDIUMs,
    # from every array that holds them (the merged verdict under `both`, Claude's
    # archive under a confirm), once each.
    NEXT="$RUN_DIR/gate-${gate_id}-attempt-$((attempt+1))"
    cp "$TREE_REC" "$NEXT.base" && ~/.claude/skills/koji/bin/koji-py - "$FINDINGS" "$V" "$A_SLOT" "$RECORD" "$NEXT.prior.json" <<'PY' \
      || { echo "ERROR: cannot record the fix review's base" >&2; exit 1; }
import json, os, sys
findings, v, a_slot, record, out = sys.argv[1:6]
items = json.load(open(findings))
if os.path.isfile(v) and os.path.getsize(v):
    items += json.load(open(v)).get('medium', [])
elif record.startswith('claude+codex-') and os.path.isfile(a_slot):
    items += json.load(open(a_slot))
seen, todo = set(), []
for f in items:
    fp = '%s:%s:%s' % (f.get('file'), f.get('line'), f.get('category'))
    if (f.get('severity') == 'high' or (f.get('severity') == 'medium' and f.get('category') == 'style')) and fp not in seen:
        seen.add(fp); todo.append(f)
json.dump(todo, open(out, 'w'), indent=1)
PY
    echo "Gate $gate_name: $HIGH_COUNT high finding(s), attempting fix (retry $((attempt+1))/$(~/.claude/skills/koji/bin/koji-loop get "$RUN_DIR" "gate-$gate_id" limit)) — fix each finding in $NEXT.prior.json; a MEDIUM or LOW you also fix by choice goes in $RUN_DIR/gate-${gate_id}-note.md"
    # Apply the fixes (see prose below), then:
    # Loop back to 2c — a fresh attempt: fresh record, fresh snapshot, Claude first again under claude-then-codex.
  else
    echo "Gate $gate_name: retry budget exhausted, consulting the gate reviewer(s) once"
    # This block ENDS here. Run the consult round ("Consult round" prose below) — a
    # background dispatch, collected on its notification — then run the
    # "After the consult" block. Nothing is recorded or snapshotted yet.
  fi
fi
```

**After the consult** — the consult results are in (`…-consult-<family>.json`, or a failed reply = everything reconfirmed). Rewrite `$FINDINGS` without the HIGHs that **every** family in their routing set withdrew — every other finding stays (tmp → `~/.claude/skills/koji/bin/koji-duet-findings-check` → `mv`), then:

```bash
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
attempt=$(~/.claude/skills/koji/bin/koji-loop get "$RUN_DIR" "gate-$gate_id" round) || exit 1
FINDINGS="$RUN_DIR/findings-${gate_id}-attempt-${attempt}.json"
HIGH_COUNT=$(~/.claude/skills/koji/bin/koji-py -c "import json, sys; print(sum(1 for f in json.load(open(sys.argv[1])) if f.get('severity')=='high'))" "$FINDINGS")
if [ "$HIGH_COUNT" = "0" ]; then
  echo "Gate $gate_name: every HIGH withdrawn at consult — PASS"
  # → the PASS branch of 2d: its snapshot-integrity check, then the snapshot lines.
  # The consult runs at the attempt cap, so a changed tree here is the
  # "tree changed during review" deferral, not a re-review.
else
  # The loop never blocks:
  # it is a recorded deferral, not a blocking prompt. Record it and proceed —
  # the only posture at gates 1..N-1, unattended-safe by design.
  echo "Gate $gate_name: recording $HIGH_COUNT unresolved high finding(s) as deferred, proceeding"
  # Append the reconfirmed HIGH(s), with their consult guidance, to $RUN_DIR/deferred-findings.md (template below).
  # Snapshot the REVIEWED tree when 2c recorded one: a change made after that
  # review then rides in the next gate's diff instead of being banked unreviewed.
  # No record (2c could not freeze the tree): freeze it now, through the same
  # helper — never the real index, whose lock may be held.
  TREE=""; { read -r TREE _ < "$RUN_DIR/gate-${gate_id}-attempt-${attempt}.tree"; } 2>/dev/null || true
  git -C "$PROJECT_ROOT" cat-file -e "${TREE:-none}^{tree}" 2>/dev/null \
    || TREE=$( cd "$PROJECT_ROOT" && ~/.claude/skills/koji/bin/koji-tree-snapshot capture "$RUN_DIR/gate-${gate_id}-deferred.tree" ) || TREE=""
  PREV_GATE_SHA=""
  [ -n "$TREE" ] && PREV_GATE_SHA=$(git -C "$PROJECT_ROOT" commit-tree "$TREE" -p "$SEGMENT_START_SHA" -m "duet-impl: gate $gate_name snapshot (deferred)")   # deferred code stays in the cumulative diff
  # Never an empty snapshot file: without one the next gate diffs from START_SHA
  # — a wider review, never a narrower one.
  if [ -n "$PREV_GATE_SHA" ]; then printf '%s\n' "$PREV_GATE_SHA" > "$RUN_DIR/gate-${gate_id}-snapshot.txt"
  else echo "⚠ gate $gate_name: no deferred snapshot — the next gate diffs from START_SHA (a wider review)"; fi
  # After the snapshot, a consult's guidance rides in the next diff, like a docstring fix.
  # Not at Step 3c's gates: its arbiter rules there, and an edit reads as an unreviewed tree.
  case "$gate_id" in final-fixes-[0-9]) ;; *)
    ~/.claude/skills/koji/bin/koji-py - "$FINDINGS" "$RUN_DIR/gate-${gate_id}-attempt-${attempt}-consult" "$gate_name" <<'PY'
import json, sys
fp = lambda f: '%s:%s:%s' % (f.get('file'), f.get('line'), f.get('category'))
high = {fp(f) for f in json.load(open(sys.argv[1])) if f.get('severity') == 'high'}
todo = []
for leg in ('codex', 'claude'):   # a family with no reply reconfirms without guidance
    try:
        todo += [r for r in json.load(open('%s-%s.json' % (sys.argv[2], leg))) if r.get('verdict') == 'RECONFIRM'
                 and r.get('fingerprint') in high and str(r.get('guidance') or '').strip()]
    except (OSError, ValueError):
        pass
if todo:
    print("Gate %s: apply this consult guidance now (Edit tool), rerun the segment's checks, and mark each"
          " consult line (applied). Skip it when no later review reads it (the last gate under NO_FINAL_REVIEW):" % sys.argv[3])
    for r in todo:
        print('  - %s: %s' % (r['fingerprint'], r['guidance']))
PY
  ;; esac
  continue   # to next segment
fi
```

The **reviewer-unavailable** terminals from 2c (a Claude leg with no validated array twice under a single-family record; `both:unavailable`; a failed merge) never reach this block: they record a deferral with the stated reason and proceed to the next gate — including the snapshot lines above, so the following gate still diffs segment-locally. Gates 1..N-1 never wait on quota (2c substitutes or degrades), so there is no quota-cap terminal at a gate.

**Docstring/comment findings are corrected on the spot.** A `medium` `style` finding whose description names the "code, not its history" rule (`gate-review-prompt.md`) is applied by the implementer as a comment-only edit — its `suggested_fix.details` — in the PASS branch as well, **after** that branch has run (an edit before its snapshot-integrity check reads as a tree change; after the snapshot, the edit rides in the next segment's diff): no attempt consumed, no re-review of this gate, since the edit is mechanical and changes no behaviour. It still counts in `MED_COUNT` for the report. Not at Step 3c's `final-fixes-<N>` gates: no segment follows them, and the arbiter rules on the finding.

**Deferral artifact (`$RUN_DIR/deferred-findings.md`).** Written with the Write tool — create-with-header on the first deferral of the run, append a `## Gate:` block on each subsequent one (text formatting, so prose-templated, not a helper). Record the finding + *why the retries couldn't resolve it* + the gate:

```markdown
# Deferred findings — /duet-impl run
Plan: <PLAN_FILE>   Run dir: <RUN_DIR>   Start SHA: <START_SHA>
Recorded because the gate could not resolve within RETRIES + consult, the gate
reviewer was unavailable, or the tree changed under the gate's last review. The loop never blocks — it defers and proceeds. Code remains
in the cumulative diff — the end-of-run /duet-review re-examines it.

---
## Gate: <gate_name>
- Why deferred: <RETRIES + consult exhausted | reviewer unavailable — malformed reply ×2 | reviewer unavailable — both families | reviewer unavailable — merge | tree changed during review | reviewed tree not recorded>
- Findings (<HIGH_COUNT>):
  - `<file>:<line>` [<category>] <description>
    fix: <suggested_fix.details>
    consult: <RECONFIRM guidance, when a consult round ran>[ (applied)]
```

When retrying (the `if` branch above), apply each finding in the next attempt's `.prior.json` before looping back to 2c: invoke the Edit tool with that finding's `suggested_fix.details` — same mechanism as `/duet-review` Step 5d. This is a tool action, not a shell call; there is no batch helper. Any docstring or comment the fix touches follows the same "code, not its history" rule as 2b — re-read it before moving on.

**Consult round.** Per the autonomy principle, this is the "agents try together" step *before* recording a deferral. Route it by the record: `codex` / `both:codex-only` / `claude+codex-confirm` → the codex leg; `claude` / `both:claude-only` / `codex-quota-substituted` / `codex-error-substituted` → the Claude leg (those two records mean Claude produced the findings — the outside voice never withdraws Claude's HIGH); `both` → **both legs in parallel**, and a HIGH is withdrawn only when **every** family in its `agreed_by` says so. Each leg gets the consult prompt below with the standing HIGHs inlined, each with your planned fix under it. The codex leg is the Bash block after it, backgrounded; for Claude, **Call the `Agent` tool** — a **fresh Agent context, never a fork**, dispatch rule, read-only clause. The consult prompt:

> *"You flagged these high findings on gate '$gate_name', and the gate has no fix review left. Under each one is the implementer's planned fix. For each finding, either RECONFIRM it with specific code-level guidance the implementer can apply (what the planned fix must not miss), or WITHDRAW it if your finding may have been mistaken given the work as-is. Do not RECONFIRM a finding that is in the KNOWN ISSUES block below, unless the diff makes it worse: WITHDRAW it and name the known issue. Output STRICT JSON only — an array of {"fingerprint": "<file>:<line>:<category>", "verdict": "RECONFIRM" | "WITHDRAW", "guidance": "one line"}. No markdown fences."*
>
> Then `$RUN_DIR/known-issues.md` verbatim, when it exists — the same file every gate prompt carried.

The codex leg is **pinned to the provider that raised the HIGHs** (`--only`). Only that provider may withdraw them: a fallback provider never saw these findings, so its WITHDRAW would erase another model's HIGH.

**First, partition** the standing HIGHs: which ones may that provider reconsider. Under `both`, the outside voice votes only on HIGHs whose `agreed_by` includes `codex`. A HIGH it endorsed through the **cross leg** was endorsed by the cross leg's provider, and a fallback can make that differ from the first pass. Such a HIGH goes to the pinned provider only when the cross-leg record names the same provider. Otherwise (another provider, `none`, or no record) the outside voice reconfirms it without a dispatch: no model is asked to withdraw a HIGH it never endorsed. Under every other record, all standing HIGHs come from the first pass, so all of them are asked.

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
: "${gate_id:?gate_id unset — re-substitute it in this block}"
: "${attempt:?attempt unset — re-substitute it in this block}"
XK="$RUN_DIR/gate-${gate_id}-attempt-${attempt}-consult"
RAW="$RUN_DIR/codex-${gate_id}-attempt-${attempt}.raw"
XC_REC="$RUN_DIR/gate-${gate_id}-attempt-${attempt}-codex.cross.provider"
P=$(~/.claude/skills/koji/bin/koji-duet-backend provider "$RAW.provider")
XP=none; [ -e "$XC_REC" ] && XP=$(~/.claude/skills/koji/bin/koji-duet-backend provider "$XC_REC")
~/.claude/skills/koji/bin/koji-py - "$RUN_DIR/findings-${gate_id}-attempt-${attempt}.json" "$XK-ask.json" \
  "$(cat "$RUN_DIR/gate-${gate_id}-attempt-${attempt}-backend.txt")" "$P" "$XP" <<'PY'
import json, sys
src, out, record, p, xp = sys.argv[1:6]
ask, kept = [], 0
for f in json.load(open(src)):
    if f.get("severity") != "high":
        continue
    if record == "both":
        if "codex" not in (f.get("agreed_by") or []):
            continue          # Claude's HIGH: the outside voice has no vote on it
        if (f.get("cross_review") or {}).get("by") == "codex" and xp != p:
            kept += 1         # endorsed by another provider (or none): reconfirmed, never re-asked
            continue
    ask.append(f)
json.dump(ask, open(out, "w"))
print("outside-voice consult: %d HIGH(s) to ask %s, %d reconfirmed without a dispatch" % (len(ask), p, kept))
PY
if [ "$(~/.claude/skills/koji/bin/koji-py -c "import json, sys; print(len(json.load(open(sys.argv[1]))))" "$XK-ask.json")" = "0" ]; then
  printf 'none - — not dispatched: no standing HIGH for the outside voice to reconsider\n' > "$XK.provider"
  : > "$XK.raw"; : > "$XK.err"; echo 75 > "$XK.exit"
  echo "SKIP the consult dispatch block — run its collection block now"
fi
```

When it prints `SKIP`, do not run the dispatch block: with no HIGH to inline, its prompt guard would stop the run with exit 79. Run the collection block directly. It reads the record above, and every HIGH the outside voice votes on stays reconfirmed.

```bash
# Fresh shell: re-substitute RUN_DIR, PROJECT_ROOT, gate_id and attempt — the
# attempt whose HIGHs are consulted.
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
: "${gate_id:?gate_id unset — re-substitute it in this block}"
: "${attempt:?attempt unset — re-substitute it in this block}"
XK="$RUN_DIR/gate-${gate_id}-attempt-${attempt}-consult"   # .prompt .raw .err .exit .provider; reply → $XK-codex.json
RAW="$RUN_DIR/codex-${gate_id}-attempt-${attempt}.raw"     # the leg that raised these HIGHs
EFFORT=$(~/.claude/skills/koji/bin/koji-duet-setup field "$(head -n1 "$RUN_DIR/duet-setup")" 2) \
  || exec ~/.claude/skills/koji/bin/koji-dispatch-abort "$XK.exit" 79 "cannot read the run's duet setup — effort unresolved"
case "$EFFORT" in high) TIMEOUT=900 ;; *) TIMEOUT=1800 ;; esac   # derived, not re-defaulted
# Fill the consult prompt above, the HIGHs in $XK-ask.json (the partition block) inlined with your planned fix under each, into $CONSULT_PROMPT.
printf '%s\n' "$CONSULT_PROMPT" > "$XK.prompt"
grep -q '[^[:space:]]' "$XK.prompt" \
  || exec ~/.claude/skills/koji/bin/koji-dispatch-abort "$XK.exit" 79 "consult prompt is empty — \$CONSULT_PROMPT was not filled"
# No record = a run started before 0.11.0 → codex. `none` (or an unusable
# record): no provider is on record for these HIGHs, so none may withdraw them —
# do not dispatch; the failed reply reconfirms every HIGH (fail closed).
P=$(~/.claude/skills/koji/bin/koji-duet-backend provider "$RAW.provider")
case "$P" in
  agy|codex)
    ~/.claude/skills/koji/bin/koji-outside-exec "$TIMEOUT" "$EFFORT" "$PROJECT_ROOT" "$XK.provider" --expect consult --only "$P" \
      < "$XK.prompt" > "$XK.raw" 2> "$XK.err"
    CE=$? ;;
  *) printf 'none - — not dispatched: no provider on record raised these HIGHs\n' > "$XK.provider"
     : > "$XK.raw"; : > "$XK.err"; CE=75 ;;   # classifies as ERROR → every HIGH reconfirmed
esac
echo "$CE" > "$XK.exit"
if [ "$CE" = "78" ]; then
  echo "FATAL: harness mismatch — stop the run, do not classify, do not substitute" >&2
fi
```

On its notification, collect it with the same terminal guards:

```bash
XK="$RUN_DIR/gate-${gate_id}-attempt-${attempt}-consult"
rm -f "$XK-codex.json.tmp"
[ -f "$XK.exit" ] || { echo "FATAL: the consult dispatch block never recorded a status — it did not run to completion. Fix the block." >&2; exit 79; }
case "$(cat "$XK.exit" 2>/dev/null)" in
  78) echo "FATAL: harness mismatch — no consult happened. Stop the run; do not substitute." >&2; exit 78 ;;
  79) echo "FATAL: the consult dispatch block was malformed — no call was made. Fix the block." >&2; exit 79 ;;
esac
sed 's/^/outside voice: /' "$XK.provider" 2>/dev/null || echo "outside voice: (no record)"
STATE=$(~/.claude/skills/koji/bin/koji-codex-classify "$XK.raw" "$XK.err" "$XK.exit" --json-out "$XK-codex.json.tmp")
[ "$STATE" = OK ] && { ~/.claude/skills/koji/bin/koji-duet-findings-check --consult "$XK-codex.json.tmp" || STATE=MALFORMED; }
if [ "$STATE" = OK ]; then mv "$XK-codex.json.tmp" "$XK-codex.json"
else rm -f "$XK-codex.json.tmp" "$XK-codex.json"; echo "Gate $gate_name: outside-voice consult $STATE — it reconfirms every HIGH it was asked about"; fi
```

Results go to `$RUN_DIR/gate-${gate_id}-attempt-${attempt}-consult-<codex|claude>.json`, each checked with `~/.claude/skills/koji/bin/koji-duet-findings-check --consult`; a reply that fails the check (or never comes) reconfirms everything — fail closed. A fingerprint absent from a family's reply is reconfirmed by that family. The reconfirmed HIGHs go to the deferral with their `guidance` line.

## Step 3 — Final review phase (promise audit + /duet-review)

After all segments are processed (or a `FROM_GATE` resume reaches the end), the final review phase has two sub-steps:

- **3a Promise audit** — extracts every explicit contract promise from the locked plan and verifies each one in the cumulative diff. Skipped when `NO_PROMISE_AUDIT` or `NO_FINAL_REVIEW` is set.
- **3b Final `/duet-review`** — two-reviewer adversarial review on the cumulative diff. Skipped when `NO_FINAL_REVIEW` is set.

The two sub-steps share `$RUN_DIR/final-diff.patch` (cumulative `$START_SHA..HEAD` diff). Whichever runs first writes it; the other reuses. Alongside the patch, the first writer also captures `$RUN_DIR/final-diff.numstat` — the `koji-diff-numstat "$START_SHA"` add/delete counts at the **final-review snapshot**, BEFORE Step 4 reconciliation and Step 5 convention-doc edits land. Step 6's code-delta ratio reads this snapshot so it measures the reviewed code, not the later bookkeeping edits.

**Stage the cumulative work first — once, here.** Before any diff is computed, stage everything so a single, complete change-set feeds the promise audit, the code-delta numstat, AND the final `/duet-review`. Untracked new files are invisible to `git diff` until staged, and the review must see them:

```bash
git add -A   # one staging point; /wrap commits the staged tree later
```

This makes `final-diff.patch` (3a) and the `/duet-review` WORKTREE scope (3b) describe the **same** set — new files included — so the Step 6 ratio matches exactly what was reviewed.

### Step 3a — Promise audit

```bash
if [ "$NO_PROMISE_AUDIT" = "1" ] || [ "$NO_FINAL_REVIEW" = "1" ]; then
  echo "Skipping promise audit"
  PROMISE_AUDIT_RAN=0
else
  PROMISE_AUDIT_RAN=1
  # Compute cumulative diff once for both 3a and 3b.
  ~/.claude/skills/koji/bin/koji-review-diff "$START_SHA" > "$RUN_DIR/final-diff.patch" \
    || { rm -f "$RUN_DIR/final-diff.patch"; echo "ERROR: cannot build the cumulative diff (git's reason is above)" >&2; exit 1; }
  # Snapshot the code-delta counts at the final-review point, BEFORE Step 4/5
  # bookkeeping edits, so Step 6's ratio measures the reviewed code. Capture the
  # helper's exit so a failure is observable (don't silently drop the snapshot).
  ~/.claude/skills/koji/bin/koji-diff-numstat "$START_SHA" > "$RUN_DIR/final-diff.numstat" \
    || echo "WARN: final-review numstat snapshot failed; Step 6 will fall back to a live diff" >&2
  echo "Cumulative diff at: $RUN_DIR/final-diff.patch"
fi
```

If the audit is enabled, dispatch the auditor as a backgrounded `Agent` call. The auditor is a Claude subagent (fresh context — it does not inherit the implementer's view of the work, which is the point: contract verification must be done by someone who reads only the plan and the diff, not someone who knows what the implementer meant).

Call the `Agent` tool with `run_in_background: true`:

- `subagent_type`: `general-purpose` — deliberately not a `koji-reviewer-*` agent: this is an auditor, not a reviewer, and it inherits the session's effort
- `description`: `Duet-impl promise audit`
- `prompt`: the "Auditor prompt" template from [references/promise-audit-prompt.md](references/promise-audit-prompt.md), with `{plan_text}` replaced by the locked plan file's full contents and `{diff_text}` replaced by `$RUN_DIR/final-diff.patch` contents.
- `run_in_background`: `true`

Tell the user: *"Promise audit: auditor reading plan + cumulative diff in the background."* Then return control. When the notification arrives, extract the JSON array from the agent's response and write to `$RUN_DIR/promise-audit.json` via the Write tool. If the response contains no parseable array (timeout, prose-only response, malformed JSON), write `[]` and log: `WARN: promise audit returned no parseable JSON — treating as zero promises found. Run continues.` The audit is a guardrail, not a gate — a flaky audit must not block 3b.

Then count gaps for the Step 6 report:

```bash
if [ "$PROMISE_AUDIT_RAN" = "1" ]; then
  PROMISE_AUDIT_TOTAL=$(~/.claude/skills/koji/bin/koji-py -c "import json, sys; print(len(json.load(open(sys.argv[1]))))" "$RUN_DIR/promise-audit.json" 2>/dev/null || echo 0)
  PROMISE_AUDIT_GAPS=$(~/.claude/skills/koji/bin/koji-py -c "import json, sys; print(sum(1 for p in json.load(open(sys.argv[1])) if p.get('evidence') == 'GAP'))" "$RUN_DIR/promise-audit.json" 2>/dev/null || echo 0)
  echo "Promise audit: $PROMISE_AUDIT_TOTAL promises checked, $PROMISE_AUDIT_GAPS gaps found"
fi
```

### Step 3b — Final /duet-review

```bash
if [ "$NO_FINAL_REVIEW" = "1" ]; then
  echo "Skipping final /duet-review (NO_FINAL_REVIEW set)"
else
  # Reuse cumulative diff from 3a if it ran; compute now if not.
  [ -f "$RUN_DIR/final-diff.patch" ] || ~/.claude/skills/koji/bin/koji-review-diff "$START_SHA" > "$RUN_DIR/final-diff.patch" \
    || { rm -f "$RUN_DIR/final-diff.patch"; echo "ERROR: cannot build the cumulative diff (git's reason is above)" >&2; exit 1; }
  # Snapshot code-delta counts at the final-review point if 3a didn't already
  # (same rationale: measure reviewed code, before Step 4/5 bookkeeping edits).
  [ -f "$RUN_DIR/final-diff.numstat" ] \
    || ~/.claude/skills/koji/bin/koji-diff-numstat "$START_SHA" > "$RUN_DIR/final-diff.numstat" \
    || echo "WARN: final-review numstat snapshot failed; Step 6 will fall back to a live diff" >&2
  # Backstop for the embedded review's own tree binding: freeze the tree the
  # final review is given. Step 3b-gate requires it unchanged when the verdict
  # passes — a passing verdict applies no fix, so the tree has no reason to move.
  ~/.claude/skills/koji/bin/koji-tree-snapshot capture "$RUN_DIR/final.tree" >/dev/null \
    || { rm -f "$RUN_DIR/final.tree"; echo "ERROR: cannot freeze the final-review tree (git's reason is above) — not starting the final review: a passing verdict could not be accepted. Fix it and re-run Step 3b." >&2; exit 1; }
  echo "Running /duet-review on the cumulative diff since $START_SHA..."
  echo "Full diff at: $RUN_DIR/final-diff.patch"
fi
```

**Invoke the real `/duet-review` skill — do not hand-roll it.** Use the **Skill tool** (`skill: duet-review`) so its `SKILL.md` actually loads into context; the loaded skill owns the reviewer machinery (the outside voice + the Claude angle fan-out, synthesis, cross-review). Do **NOT** rebuild the review from memory with `Agent`/`Bash` — that path silently drops the Claude-side fan-out (Reviewer A runs 1 agent instead of 5). `Skill(duet-review)` is pre-approved in this skill's `allowed-tools`, so the invocation won't stall on a mid-run permission prompt.

Hand it the right **scope** and **depth** in the invocation phrase:

- **Scope → the working tree.** Phrase it as *"review the working tree since `<START_SHA>`"* so `/duet-review` runs in `WORKTREE` mode (`SINCE=$START_SHA`), NOT its default `BASE...HEAD` (which is committed-only and wrong here — `/duet-impl` never commits, so `HEAD == $START_SHA`). `git diff $START_SHA == git diff HEAD ==` the cumulative work. The work was already staged at the top of Step 3, so new files are in scope.
- **Setup → pass the tuple.** Phrase it as *"duet setup: `<tuple>`"*, read from `$RUN_DIR/duet-setup`. The loaded `/duet-review` validates it and uses it verbatim — no setup prompt, no save; its Reviewer B is the outside voice (agy → codex) under every strategy but `claude`, because the final gate is the cross-model one. Quota-intent words (e.g. "retry every 10 minutes") travel too, since that skill's back-off governs the final gate.

- **Known issues → pass the file.** When `$RUN_DIR/known-issues.md` exists, add *"known issues: `<that path>`"*. The loaded `/duet-review` copies it verbatim into its own run dir, so the final review reads the same list as every gate. Without it, say nothing: the final review must not write a new list.
- **Depth → follows the tuple.** This is the *comprehensive* final review: with Claude effort `max` the loaded skill runs the 5-angle fan-out itself (`REVIEW_MODE=fanout`); under `inherit` at `/effort max` likewise. In exactly those two cases also say "full review / all angles", so a phrase-level override can never drop it to a single pass. With Claude effort `high` or `xhigh` say nothing about depth — the phrase "full review" is a fan-out override in that skill and would silently 5× the cost the user just declined.

User-visible behavior is one continuous run ending with the verdict. When `/duet-review` finishes, **capture the `Output JSON:` path** from its Step 6 summary (its `verdict.json`) — Step 5 reads the final review's `codebase-fit` findings from that file.

### Step 3b-gate — Verify the embedded review actually ran its cross-review

`/duet-review` owns its own cross-review gate — but that gate is computed by its synthesizer (`koji-duet-synthesize`) and only fires *if that tool runs*. When `/duet-review` executes **inline** (as it just did here), the orchestrator is the one walking its steps, and that skill's single most common failure is reaching its apply step by hand-triaging findings — never running the synthesizer, so no `verdict.json` is produced and the cross-review never fires. From the caller, that bypass is invisible unless we check. So before trusting the verdict, **assert the post-condition** (skip only when `NO_FINAL_REVIEW` made the review legitimately absent):

```bash
if [ "$NO_FINAL_REVIEW" != "1" ]; then
  VERDICT_JSON="<Output JSON path captured from /duet-review's Step 6 summary>"
  GATE=$(~/.claude/skills/koji/bin/koji-py -c "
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
  # Snapshot backstop. A passing verdict (exit_code 0) changes nothing in
  # /duet-review's Step 5, so the tree must still be the one 3b froze. A mismatch
  # means that review was not bound to it (EMBEDDED unset, or a missed latch):
  # it is not a PASS of the tree on disk.
  EXIT_CODE=$(~/.claude/skills/koji/bin/koji-py -c "import json, sys; print(json.load(open(sys.argv[1])).get('exit_code'))" "$VERDICT_JSON" 2>/dev/null)
  if [ "$EXIT_CODE" = "0" ]; then
    SNAP_RC=0; ~/.claude/skills/koji/bin/koji-tree-snapshot same "$RUN_DIR/final.tree" || SNAP_RC=$?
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

The final review ends here, by rule: **one fix round, one review of the fixes, then the owner decides.** No other review starts on its own; another round runs only when the owner picks it. Skipped when `NO_FINAL_REVIEW=1`.

**1. Prepare the round.**

```bash
VERDICT_JSON="<Output JSON path captured from /duet-review's Step 6 summary>"
~/.claude/skills/koji/bin/koji-loop start "$RUN_DIR" final final || exit 1
N=$(~/.claude/skills/koji/bin/koji-loop get "$RUN_DIR" final round) || exit 1
FX="final-fixes-$N"
# The fix diff starts at the newest tree a fix review checked: a round that fixed
# nothing, or whose fixes went unreviewed (step 3), does not count.
FROM="$RUN_DIR/final.tree"; k=$((N-1))
while [ "$k" -ge 1 ]; do
  [ -s "$RUN_DIR/gate-final-fixes-$k-attempt-0.tree" ] && [ -f "$RUN_DIR/findings-final-fixes-$k-attempt-0.json" ] \
    && [ ! -e "$RUN_DIR/final-fixes-$k.unreviewed" ] && { FROM="$RUN_DIR/gate-final-fixes-$k-attempt-0.tree"; break; }
  k=$((k-1))
done
TODO=$(~/.claude/skills/koji/bin/koji-py - "$VERDICT_JSON" "$RUN_DIR/final-open-$((N-1)).json" "$RUN_DIR/gate-$FX-attempt-0.prior.json" "$N" <<'PY'
import json, sys
verdict, last_open, out, n = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
if n == 1:   # the final review's HIGHs, and the MEDIUMs both reviewers agreed on
    v = json.load(open(verdict))
    if v.get('snapshot_stale'):
        sys.exit('STALE: the final review did not review this tree, so nothing is fixed from it. Re-run the final review.')
    todo = v.get('high_consensus', []) + v.get('high_contested', []) \
        + [f for f in v.get('medium', []) if len(f.get('agreed_by') or []) > 1]
else:        # the owner sent the last round back: all it did not accept or call covered
    todo = [f for f in json.load(open(last_open)) if f.get('ruling') not in ('accept', 'covered')]
json.dump(todo, open(out, 'w'), indent=1)
print(len(todo))
PY
) || exit 1
if [ "$TODO" = 0 ]; then
  rm -f "$RUN_DIR/gate-$FX-attempt-0.prior.json"
  echo "Step 3c round $N: nothing to fix — go to 3 (open findings)"
else
  cp "$FROM" "$RUN_DIR/gate-$FX-attempt-0.base" || exit 1
  printf "Fixes for the final review's findings.\n" > "$RUN_DIR/gate-$FX-phase.md" || exit 1
  ~/.claude/skills/koji/bin/koji-loop start "$RUN_DIR" "gate-$FX" gate 0 || exit 1
  echo "Step 3c round $N: fix $TODO finding(s), then ONE review of the fixes as gate '$FX'"
fi
```

**2. Fix, then review the fixes once.** Apply each finding in `gate-$FX-attempt-0.prior.json` with the Edit tool (its `suggested_fix.details`, or the arbiter's `fix`), as 2d's retry does. Then run 2c → 2d once with `gate_id=$FX`, `gate_name="final fixes $N"` and `SEGMENT_START_SHA=$START_SHA` (step 1 wrote its phase file). The `.base` file makes it a fix review (the fix diff and the findings to fix); its budget of 0 makes it one review, then the consult and a deferral, never a retry. Then come back here.

**3. Open findings.**

```bash
VERDICT_JSON="<Output JSON path captured from /duet-review's Step 6 summary>"
N=$(~/.claude/skills/koji/bin/koji-loop get "$RUN_DIR" final round) || exit 1
FX="final-fixes-$N"
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
# Fixes no reviewer checked on the tree as it is now stay open, as a HIGH.
UNREVIEWED=""
if [ -f "$RUN_DIR/gate-$FX-attempt-0.base" ]; then
  if [ ! -f "$RUN_DIR/findings-$FX-attempt-0.json" ]; then
    UNREVIEWED="the review of the fixes did not run (deferred-findings.md says why)"
  elif ! ( cd "$PROJECT_ROOT" && ~/.claude/skills/koji/bin/koji-tree-snapshot same "$RUN_DIR/gate-$FX-attempt-0.tree" ) >/dev/null 2>&1; then
    UNREVIEWED="the tree changed after the review of the fixes"
  fi
  [ -z "$UNREVIEWED" ] || : > "$RUN_DIR/$FX.unreviewed"
fi
OPEN=$(~/.claude/skills/koji/bin/koji-py - "$VERDICT_JSON" "$RUN_DIR" "$FX" "$N" "$UNREVIEWED" <<'PY'
import json, os, sys
verdict, run, fx, n, unreviewed = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[5]
p = lambda name: os.path.join(run, name % fx)
hm = lambda path: [f for f in json.load(open(path)) if f.get('severity') in ('high', 'medium')]
items = [f for f in json.load(open(verdict)).get('medium', [])   # round 1 fixed the agreed MEDIUMs
         if len(f.get('agreed_by') or []) < 2] if n == 1 else []
fixrev = p('findings-%s-attempt-0.json')
if unreviewed:
    items.append({'severity': 'high', 'file': 'final fixes %d' % n, 'line': 0, 'category': 'unreviewed',
                  'description': 'The fixes are not reviewed: %s. They are listed in %s.' % (unreviewed, p('gate-%s-attempt-0.prior.json'))})
if os.path.exists(fixrev):   # the review of the fixes: its HIGHs past the consult, and its mediums
    items += hm(fixrev)
if os.path.exists(p('gate-%s-attempt-0-verdict.json')):   # under `both` its mediums live in the merged verdict
    items += json.load(open(p('gate-%s-attempt-0-verdict.json'))).get('medium', [])
rec = open(p('gate-%s-attempt-0-backend.txt')).read() if os.path.exists(p('gate-%s-attempt-0-backend.txt')) else ''
if rec.startswith('claude+codex-') and os.path.exists(p('findings-%s-attempt-0-claude.json')):
    items += hm(p('findings-%s-attempt-0-claude.json'))   # Claude's review before the outside voice's confirm
seen, keep = set(), []
items.sort(key=lambda f: f.get('severity') != 'high')   # one fingerprint, two severities: the HIGH stays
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

**4. The arbiter** (only when findings are open). Fill [`references/arbiter-prompt.md`](references/arbiter-prompt.md) with `final-open-$N.json`. **Call the `Agent` tool** — a **fresh Agent context, never a fork**, in the background — as 2c's Claude leg is dispatched (same agent type, model and read-only clause). Write its array to `$RUN_DIR/arbiter-$N.json.tmp`, check it with `~/.claude/skills/koji/bin/koji-duet-findings-check --arbiter`, then `mv` it to `arbiter-$N.json`. A reply that fails the check twice gives no rulings; step 5 still runs. The arbiter only recommends: it is Claude ruling on findings the outside voice may have raised, so the owner decides.

**5. The owner decides.**

```bash
N=$(~/.claude/skills/koji/bin/koji-loop get "$RUN_DIR" final round) || exit 1
~/.claude/skills/koji/bin/koji-py - "$RUN_DIR/final-open-$N.json" "$RUN_DIR/arbiter-$N.json" "$RUN_DIR/unattended" <<'PY'
import json, os, sys
items = json.load(open(sys.argv[1]))
rul = {r['fingerprint']: r for r in json.load(open(sys.argv[2]))} if os.path.exists(sys.argv[2]) else {}
for f in items:
    r = rul.get(f['fingerprint'])
    if r:
        f.update(ruling=r['ruling'], reason=r['reason'], fix=r.get('fix', ''))
json.dump(items, open(sys.argv[1], 'w'), indent=1)
for f in items:
    print('- [%s] %s %s: %s%s' % (f.get('ruling', 'no ruling'), f['severity'], f['fingerprint'],
          f['description'], ' (%s)' % f['reason'] if f.get('reason') else ''))
if os.path.exists(sys.argv[3]):
    print('Unattended run: do not ask — take option 1, then Record with CHOICE=apply')
PY
```

Unless the block printed *Unattended run*, ask once with `AskUserQuestion`: *"The final review's fix round is done: <K> finding(s) are open. The arbiter's rulings are below. How do you want to finish?"*, with the table above in the body. Options:

1. **"Apply the fix rulings and finish" (Recommended)**: apply each `fix` ruling's change with the Edit tool, with no further review, then record.
2. **"One more fix round"**: `~/.claude/skills/koji/bin/koji-loop next "$RUN_DIR" final`, then go back to 1.
3. **"Finish as is"**: record.

Record (options 1 and 3, or no open finding), with `CHOICE` set to `apply` or `as-is`. It writes `final-fixes.md` (every round's outcome) and `final-result`, which Steps 4 and 6 read:

```bash
N=$(~/.claude/skills/koji/bin/koji-loop get "$RUN_DIR" final round) || exit 1
~/.claude/skills/koji/bin/koji-py - "$RUN_DIR" "$N" "$CHOICE" <<'PY'
import json, os, sys
run, n, choice = sys.argv[1], int(sys.argv[2]), sys.argv[3]
unattended = os.path.exists(os.path.join(run, 'unattended'))
lines, open_high = [], 0
for k in range(1, n + 1):
    for x in json.load(open(os.path.join(run, 'final-open-%d.json' % k))):   # step 3 writes one each round
        r = x.get('ruling', 'no ruling')
        if k < n and r not in ('accept', 'covered'):
            continue   # sent into round k+1, fixed and reviewed there
        state = ('open' if unattended and x.get('category') == 'unreviewed' else   # no one chose to ship them
                 'applied, not reviewed' if (choice == 'apply' and r == 'fix') else
                 'accepted risk' if r == 'accept' else 'covered' if r == 'covered' else 'open')
        open_high += state == 'open' and x.get('severity') == 'high'
        lines.append('- round %d `%s` [%s] %s: %s%s' % (k, x['fingerprint'], x.get('severity'), state,
                     x.get('description'), ' (%s)' % x['reason'] if x.get('reason') else ''))
fixed = sum(os.path.exists(os.path.join(run, 'gate-final-fixes-%d-attempt-0.base' % k)) for k in range(1, n + 1))
if not (fixed or lines):
    print('Final result: the final review verdict stands (nothing was fixed or open)')
    sys.exit(0)
result = 'REJECT' if open_high else ('PASS after %d fix round(s)' % fixed if fixed else 'PASS')
if unattended:
    result += ' (unattended: no question asked)'
with open(os.path.join(run, 'final-fixes.md'), 'w', encoding='utf-8') as f:
    f.write('# Final review: %s\n\n%s\n' % (result, '\n'.join(lines) or '(nothing open)'))
open(os.path.join(run, 'final-result'), 'w').write(result + '\n')
print('Final result:', result)
PY
```

## Step 4 — Plan reconciliation

Auto-fires at end of every run. Keep the plan file in sync with what
shipped, so `/kick-off` sees the right `status:` and the file records how
the work landed.

Re-read the source plan and edit it directly:

The run's verdict is `$RUN_DIR/final-result` when Step 3c wrote one, else the final `/duet-review` verdict.

- **The run's verdict is PASS**: set
  `status: completed`, `implemented: <today>`, `final-review: <verdict>`.
  Add a top blockquote with the reviewer-pass tally (1 foundation gate + `N` post-foundation reviews) + verdict + `git log $START_SHA..HEAD`.
  Append `## Deviations from this plan` only if material drift happened —
  skip on a clean run.
- **The run's verdict is REJECT**: leave `status` alone (the implementation is
  not complete). Add `executed: <today>`, `final-review: <verdict>`. Top
  blockquote notes: stages executed but the review surfaced unresolved
  findings — see the run dir / final-diff for what's outstanding.
- **Step 3 skipped** (`NO_FINAL_REVIEW` set): leave `status` alone, add
  `executed: <today>` + `pending: review`. Blockquote: stages executed,
  review pending.

**Promise audit annotation** — whenever Step 3a ran (`PROMISE_AUDIT_RAN=1`) AND `PROMISE_AUDIT_GAPS > 0`, append one line to the top blockquote (regardless of PASS / REJECT / pending status):

> Promise audit: `$PROMISE_AUDIT_GAPS` gaps in `$PROMISE_AUDIT_TOTAL` promises — see `$RUN_DIR/promise-audit.json`

The line is informational, not a status change. A clean PASS with promise gaps still records `status: completed` — the gaps are documented as a known deviation, not a blocker (the user already saw them in Step 6 and chose to ship). Skip the line when the audit didn't run or found zero gaps.

**Deferral annotation** — whenever `$RUN_DIR/deferred-findings.md` exists and is non-empty, append one line to the top blockquote (regardless of status):

> Deferred: `<N>` unresolved HIGH across `<M>` gate(s) — see `$RUN_DIR/deferred-findings.md`

When `$RUN_DIR/final-fixes.md` exists, one more line: `> Final review fix round: <final-result> — see $RUN_DIR/final-fixes.md`.

Same rule as the promise line: informational, **not a status change**. A clean final `/duet-review` PASS with deferrals still records `status: completed` — the final review is the authority on the cumulative diff (which still contains the deferred code), and the deferrals are documented known-deviations the user triages on return.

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
~/.claude/skills/koji/bin/koji-keepawake stop "$RUN_DIR/keepawake" || true   # run concluding — release keep-awake started in Step 2
if [ -s "$RUN_DIR/final-diff.numstat" ]; then           # -s not -f: an empty snapshot (Step-3 write failed; the `> file` redirect truncates even on helper error) falls through to the live fallback instead of reading a bogus "0 0"
  read -r ADDS DELS < "$RUN_DIR/final-diff.numstat"   # final-review snapshot (Step 3)
else
  # No snapshot (neither Step 3 path ran) — compute live now. Command
  # substitution preserves the helper's exit; process substitution would not.
  RATIO_RAW=$(~/.claude/skills/koji/bin/koji-diff-numstat "$START_SHA") \
    || echo 'WARN: code-delta ratio may be inaccurate (koji-diff-numstat failed)' >&2
  read -r ADDS DELS <<< "$RATIO_RAW"
fi
ADDS="${ADDS:-0}"; DELS="${DELS:-0}"   # guard empty reads so the arithmetic below is safe
if [ "$DELS" -gt 0 ]; then
  RATIO=$(~/.claude/skills/koji/bin/koji-py -c "print(f'{$ADDS/$DELS:.1f}:1')")
elif [ "$ADDS" -gt 0 ]; then
  RATIO="∞:1"
else
  RATIO="0:0"
fi
```

Then print a markdown summary:

```
duet-impl: <PASS | REJECT: final-result when Step 3c wrote one, else the final review verdict>
Plan:      <plan-path>
Setup:     <koji-duet-setup summary of $RUN_DIR/duet-setup> [(claude effort fell back to inherit — agents not installed)]
Reviewers: <gate-1>=codex[agy xhigh] <gate-2>=claude+codex-confirm[codex max] <gate-3>=both:codex-only[agy xhigh] → final: <outside voice [agy|codex] | claude-B>
  ⚠ <each ⚠ note line of a provider record>
Gates:     <gate-1> ✓ → <gate-2> ⚠deferred → <gate-3> ✓ (retries: 0, 2, 0)
Mediums:   <gate-1>: 2 (style ×1, deadcode ×1) — <findings or verdict file>; <gate-3>: 1 (codebase-fit ×1) — <file>
Code delta: +<ADDS> / −<DELS> (ratio <RATIO>)
Promise audit: <PROMISE_AUDIT_TOTAL> promises checked, <PROMISE_AUDIT_GAPS> gaps
  §<plan-location>: <promise> — no evidence in diff
  §<plan-location>: <promise> — no evidence in diff
Deferred: <N> unresolved high finding(s) — see <RUN_DIR>/deferred-findings.md
  Gate <g>: <file>:<line> [<cat>] <desc>  (why: <reason>[; guidance applied])
Final review: <verdict from /duet-review> [→ <final-result>, see <RUN_DIR>/final-fixes.md]
Run dir:   <RUN_DIR> (kept for inspection)
```

The `Promise audit:` line prints only when Step 3a ran (`PROMISE_AUDIT_RAN=1`). When zero gaps, print just the one-line summary; when ≥ 1 gap, indent one bulleted line per gap below it (read each gap's `promise` and `plan_location` from `$RUN_DIR/promise-audit.json`). Promise gaps are NOT a status change — they appear alongside the verdict so the user sees both signals and decides whether to ship as-is.

The `Code delta:` line is a meta-signal, not a status change. High ratios (≥ 5:1) are normal for substrate-shipping phases where "add the new path alongside the old one" is the intended pattern — pair it with the `/duet-review` deadcode findings to decide whether the additivity is a foundation play or a smell. A "cleanup" or "refactor" run producing a high ratio is worth a second look. Informational; do not adjust the verdict on the metric alone.

The `Deferred:` block prints only when `$RUN_DIR/deferred-findings.md` is non-empty (one indented line per unresolved HIGH, read from that file). Like promise gaps it is surfaced alongside the verdict, not folded into it — the user triages all deferrals at once on return. Annotate each deferred gate on the `Gates:` line with `⚠deferred`.

The `Setup:` line is `koji-duet-setup summary` of `$RUN_DIR/duet-setup`, with the bracketed note when `$RUN_DIR/claude-effort-fallback` exists. The `Reviewers:` line reads each gate's **last attempt's** `gate-*-backend.txt` — `codex`, `claude`, `both`, `both:claude-only`, `both:codex-only`, `both:unavailable`, `claude+codex-confirm`, `claude+codex-unavailable`, `codex-quota-substituted`, `codex-error-substituted` — and the final review's Reviewer B from its own report. The record tokens name the outside-voice role, so annotate each entry with the provider that really answered on that attempt: `find "$RUN_DIR" -maxdepth 1 -name '*.provider' -exec grep -H -m1 '' {} + 2>/dev/null` prints line 1 of every provider record (find, not a glob: zsh reports an unmatched glob as an error and skips the command when a run has no records) (`codex-<gate>-attempt-<n>.raw.provider` for the gate review or confirm, `…-codex.cross.provider`, `…-consult.provider`); its first two tokens, provider and effort, go in the brackets — add `cross:` / `consult:` when those legs were answered by another provider, and print `[none]` when none answered. Then repeat every ⚠ note line of those records, one per line: `find "$RUN_DIR" -maxdepth 1 -name '*.provider' -exec grep -h '⚠' {} + 2>/dev/null`. When any gate's record has no outside-voice component (`claude`, `codex-*-substituted`, `both:claude-only`, `claude+codex-unavailable`) or the strategy is `claude`, append the same-model caveat from `/duet-review`'s Step 6 in one line. Repeat any `⚠ working tree changed …` line that fired during a Claude-leg gate, and any `⚠ gate …: the working tree changed while the gate was under review` line.

The `Mediums:` line prints only when some gate's last attempt carried medium findings — one entry per gate: the count, a per-category tally, and the file(s) to read: `findings-<gate>-attempt-<n>.json`; the `…-verdict.json` `medium` bucket under `both`; and under a `claude+codex-*` record **both** the slot (the outside voice's array) and the archived `…-claude.json` (Claude's mediums live only there — the confirm replaced the slot). Non-blocking, informational; the run dir is kept, so the entries are inspectable.

## Failure modes

| Symptom | Cause | Mitigation |
|---|---|---|
| The outside voice at a gate hangs | A provider CLI stalled | `koji-timeout` ends each attempt at `$TIMEOUT` and the wrapper tries the next provider; a provider that timed out is tried last for the rest of the run. The attempt's record (`codex-<gate>-attempt-<n>.raw.provider`) says who was tried; each attempt's raw reply and stderr sit next to it as `….provider.<n>.<provider>.out` / `.err`; codex's running transcript is in `….<n>.codex.events` (its JSONL events, written as it works) and its raw stderr in `….<n>.codex.stderr` |
| The outside voice exits 124 at a gate | Gate diff too large, or the effort exceeded the 30-min wall (each provider in the order gets its own) | Pick `high` in the duet setup, a smaller retry budget (`RETRIES=0`, faster fail), smaller gate scopes |
| Outside-voice quota/rate-limit (or ERROR/TIMEOUT/EMPTY) at gates 1..N-1 | Every provider in `outside_order` hit its limit mid-run, or failed to start / reply | `koji-codex-classify` returns a non-`OK` state (never `[]` for quota). `codex` strategy → the gate is re-reviewed immediately by a fresh-context Claude subagent (Step 2c Claude leg), recorded `codex-*-substituted`; `both` → the gate proceeds on Claude alone (`both:claude-only`, no cross-review); `claude-then-codex` confirm → the gate passes on the Claude verdict (`claude+codex-unavailable`). The next gate tries the outside voice again. Never a silent PASS, never a wait |
| Gate record `both:unavailable`, or deferral reason `reviewer unavailable — merge` | Both families failed terminally at one attempt, or the synthesizer produced no valid verdict | Recorded deferral; the walk proceeds; the final `/duet-review` re-examines the code. Inspect the attempt's `.raw` / `.claude.txt` files in the run dir |
| Outside-voice quota at the final gate (embedded `/duet-review`) | Same, at the cross-model review | That skill's own back-off: `QUOTA_BACKOFF`s × `QUOTA_MAX_WAITS`, auto-resuming; cap → its degraded banner. The final gate is never substituted |
| Claude-leg gate reviewer returns prose / no array | Prompt drift on the substitute or `claude`-mode reviewer | Retry once with the format reminder; second failure → deferral "reviewer unavailable — malformed reply ×2", `$FINDINGS` removed, walk proceeds. Never `[]`, never `koji-codex-classify` on Claude output |
| `⚠ working tree changed while a read-only reviewer was in flight` | Claude-leg reviewer edited despite the read-only clause, or the user kept working | Unattributed by design. `git status`; if the reviewer edited, discard its edits and re-run the gate |
| `⚠ gate …: the working tree changed while the gate was under review` (or `… was not recorded`) | The tree object or HEAD at PASS differs from the attempt's `.tree` record (2c froze it): a reviewer with shell access (agy runs in bypass mode) edited, the user kept working — or 2c could not freeze the tree, so there is no record | Not a PASS. The next attempt re-reviews a fresh diff with no fixes applied; at the attempt cap, deferral `tree changed during review` / `reviewed tree not recorded`. `git status` shows what moved |
| `koji-duet-backend` exits 3: `duet setup file missing/invalid … run state lost` | `$RUN_DIR/duet-setup` is gone or unreadable — the run dir was cleaned, or a block ran with the wrong `RUN_DIR` substituted | Re-substitute `RUN_DIR`. If the file is truly gone, resume with `FROM_GATE` on a fresh run — the helper never defaults to codex on a lost file, since that would silently weaken a `both` / `claude-then-codex` walk |
| `ERROR: confirm re-entry without the attempt's diff/prompt/Claude archive` | A `claude+codex-confirm` record survived but the attempt's snapshot files did not | Run state lost for that attempt: delete the record file and re-run the gate (`FROM_GATE`) so the attempt starts clean with Claude |
| `⚠ koji-reviewer-<x> not installed` | The reviewer agent definitions were never linked (koji upgraded without re-running `setup`, or the session predates the install) | Claude legs ran on `general-purpose` at inherited effort; the Step 6 `Setup:` line says so. Run `setup`, restart the session |
| `BLOCKED: the final review passed, but the tree is not the one it was given` | The tree moved between Step 3b's freeze and the passing verdict: the embedded `/duet-review` was not bound to it (`EMBEDDED` unset), or a change slipped past its latch | Re-run Step 3b on the tree as it is now; never proceed on that verdict |
| Gate unresolved after retries + consult | Genuine hard finding | Recorded to `$RUN_DIR/deferred-findings.md`, walk proceeds (never blocks); deferred code stays in the cumulative diff so the end-of-run `/duet-review` re-examines it |
| Implementer-applied fix doesn't compile | Suggested_fix.details was wrong for the actual context | Counts as a retry attempt; the next gate review will flag the new issue. Up to budget |
| Stuck on a "scope" finding (the reviewer says work overshoots phase) | Plan was ambiguous, or implementer interpreted broadly | Consult round usually resolves; if not, record a deferral and proceed |
| Promise audit (Step 3a) times out, returns prose, or emits unparseable JSON | Auditor agent drift, or transient model issue | Write `[]`, log `WARN: promise audit returned no parseable JSON …`, proceed to Step 3b. Audit is a guardrail, not a gate — `/duet-review` still runs |
| Promise audit reports gaps but `/duet-review` PASSes | Reviewers didn't share the audit's specific-contract checklist (the failure mode this audit exists for) | Gaps appear in Step 6 summary and Step 4 reconciliation blockquote. User decides to fix or accept as known deviation |
| `$DOCS_PATH` not set | `/koji-init` never run | Same as `/wrap` |

## Related

- Autonomy principle: [../references/agent-autonomy.md](../references/agent-autonomy.md)
- Duet setup and reviewer backend (the tuple; strategies; substitution rule; slot rule; read-only clause): [../references/reviewer-backend.md](../references/reviewer-backend.md)
- Gate review prompt: [references/gate-review-prompt.md](references/gate-review-prompt.md)
- Promise audit prompt: [references/promise-audit-prompt.md](references/promise-audit-prompt.md)
- Upstream producer: `/duet-plan` saves the plan files `/duet-impl` consumes
- End-of-run pass: `/duet-review` provides the 2-reviewer adversarial verdict
