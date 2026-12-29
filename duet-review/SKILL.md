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

**Intent, not flags** — koji skills read natural-language intent; there is no argv to parse. When the user's phrasing signals one of these, set the matching internal variable in Step 1's setup; otherwise the default holds:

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

To continue, run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record resume "$RUN_DIR"` **before Step 1**. On success, use the saved plan and diff. Restore `BASE` from the run record and `HEAD_SHA` from the verified worktree. Keep validated calls. For pending calls check the harness, collect completed jobs through 2d, and launch only confirmed missing jobs from the same plan. For a pending retry, return to the dispatch block once the original job has stopped. A missing exit with a journal uses that same block to replay the call before spending another request. Preserve retries and quota waits. If a timer was lost, wait the remaining interval and retry only the quota calls. Run the normal 2d or 4c barrier before synthesis. A saved verdict still requires its next step, including cross-review when required. Check for prior edits before Step 5. Never automatically repeat an apply action.

On a blocked resume preserve the evidence. Resolve any live jobs and use a fresh review if the same inputs or results cannot be verified. Never infer a clean result from missing files.

## Step 1 — Scope the diff

Parse arguments. Auto-detect base if not supplied. Generate a diff to a tempfile:

```bash
T=${TMPDIR:-/tmp}; RUN_DIR=$(mktemp -d "${T%/}/duet-XXXXXX") || exit 1
# Register before creating any files in a temporary folder that may be inside a build.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scratch snap "$RUN_DIR" --allow-unregistered || exit 1
DIFF_FILE="$RUN_DIR/diff.patch"

# Intent-set vars (see "Intent, not flags" in Arguments). Initialized here so
# the reads below run cleanly under set -u even when no intent was signalled.
BASE="${BASE:-}"                     # base ref for the diff (auto-detected below if empty)
STAGED="${STAGED:-}"                 # "1" → review the staged diff only
WORKTREE="${WORKTREE:-}"             # "1" → review uncommitted working-tree changes (ignores BASE/STAGED)
SINCE="${SINCE:-}"                   # floor ref for WORKTREE mode (default HEAD)
NO_AUTO_APPLY="${NO_AUTO_APPLY:-}"   # "1" → skip the apply prompt, emit verdict only (Step 5)
KNOWN_ISSUES_FROM="${KNOWN_ISSUES_FROM:-}"   # "known issues: <path>" from /duet-impl → copied below
RULES_FROM="${RULES_FROM:-}"                 # "rules: <path>" from /duet-impl → copied below
EXTERNAL_PATCH_FROM="${EXTERNAL_PATCH_FROM:-}"
EXCLUDE_FAMILIES_FROM="${EXCLUDE_FAMILIES_FROM:-}"   # "exclude families: <path>" from /duet-impl → copied below
QUOTA_BACKOFF="${QUOTA_BACKOFF:-900}"      # outside-voice quota back-off interval (s), default 15 min
QUOTA_MAX_WAITS="${QUOTA_MAX_WAITS:-20}"   # cap on outside-voice quota back-off retries (~5h)
# Duet setup (see Arguments). The tuple was resolved just before this block —
# embedded phrase → phrase overlay (a fan-out that names families included) → reuse prompt → dialog →
# defaults; substitute it here. Validate, save as the last pick (not when
# embedded — the parent saved it) once its reviewers can run, record for the run: every later block
# re-reads $RUN_DIR/duet-setup.
KDS="${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup
TUPLE=$("$KDS" validate "<EFFECTIVE tuple>") || exit 1
EMBEDDED="${EMBEDDED:-0}"                        # "1" → invoked by /duet-impl with its tuple
ASKED="$TUPLE"
RUN_FANOUT="<depth words: +claude, none, or empty>"   # this run only, never saved (Arguments: Fan-out)
[ -z "$RUN_FANOUT" ] || TUPLE=$("$KDS" merge "$TUPLE" "|||||$RUN_FANOUT") || exit 1
printf '%s\n' "$TUPLE" > "$RUN_DIR/duet-setup"
WHY=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-backend final-legs "$RUN_DIR/duet-setup" 2>&1 >/dev/null) || { printf '%s\n' "$WHY" >&2; exit 1; }
[ "$EMBEDDED" = "1" ] || [ "${SETUP_RUN_ONLY:-}" = 1 ] || "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-config set duet_setup "$ASKED"   # SETUP_RUN_ONLY=1: the owner said "this run only" or "do not save"
printf '%s %s\n' "$QUOTA_BACKOFF" "$QUOTA_MAX_WAITS" > "$RUN_DIR/quota"   # the step checks run in fresh shells
# Step 5 runs in a fresh shell: the skip lives in a file. Embedded: /duet-impl's Step 3c owns every fix.
if [ "$NO_AUTO_APPLY" = "1" ] || [ "$EMBEDDED" = "1" ]; then : > "$RUN_DIR/no-auto-apply"; fi
# Known issues (see Arguments): an embedded review copies its parent's file
# verbatim, so the final review reads the same list as every gate did.
if [ -n "$KNOWN_ISSUES_FROM" ]; then
  cp "$KNOWN_ISSUES_FROM" "$RUN_DIR/known-issues.md" 2>/dev/null \
    || echo "⚠ known issues file $KNOWN_ISSUES_FROM is not readable — reviewing without it"
fi
if [ -n "$EXCLUDE_FAMILIES_FROM" ]; then
  [ -f "$EXCLUDE_FAMILIES_FROM" ] && cp "$EXCLUDE_FAMILIES_FROM" "$RUN_DIR/exclude-families" 2>/dev/null \
    || { echo "ERROR: exclude-families file $EXCLUDE_FAMILIES_FROM is missing or unreadable — refusing to review without prior-author exclusions" >&2; exit 1; }
fi

if [ "$WORKTREE" != "1" ] && [ -z "$BASE" ] && [ "$STAGED" != "1" ]; then
  BASE=$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|origin/||')
  [ -z "$BASE" ] && BASE=$(git for-each-ref --format='%(refname:short)' refs/heads/main refs/heads/master 2>/dev/null | head -1)
  [ -z "$BASE" ] && BASE="main"
fi

# Verify that the diff, the call plan and any resumed review refer to the same checkout.
REVIEW_STATE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-fingerprint --state) || exit 1
if [ "$WORKTREE" = "1" ]; then
  # Uncommitted working-tree review (used by /duet-impl, whose work is never
  # committed). SINCE floors the diff — default HEAD; /duet-impl passes its
  # session START_SHA (== HEAD, since it never commits).
  SINCE="${SINCE:-HEAD}"
  HEAD_SHA=$(git rev-parse --verify HEAD 2>/dev/null) || { echo "ERROR: no commits to review"; exit 1; }
  # Validate SINCE up front — WORKTREE is the one mode that takes a user-typed
  # ref. A bad ref would otherwise make `git diff` fail, the error get swallowed,
  # and the empty diff read as a false "nothing to review". Surface it loudly.
  git rev-parse --verify "$SINCE^{commit}" >/dev/null 2>&1 || { echo "ERROR: bad SINCE ref: $SINCE"; exit 1; }
  BASE="$SINCE"   # label only — feeds the synthesizer's --base
  if [ "$EMBEDDED" = "1" ]; then
    # /duet-impl's final gate runs unattended, so its verdict must describe ONE
    # tree: freeze everything, untracked files included, as a tree object
    # (staged into a temporary index — yours is untouched), and diff from it. Step 3 and 4c re-check it
    # (`koji-tree-snapshot stale`): a moved tree latches snapshot.stale and the
    # verdict is forced to REJECT. A failed capture stops the review before any
    # reviewer starts: its verdict could only be REJECT.
    : > "$RUN_DIR/embedded"
    if REVIEW_TREE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-snapshot capture "$RUN_DIR/review.tree"); then
      "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review-diff "$SINCE" "$REVIEW_TREE" > "$DIFF_FILE" \
        || { echo "ERROR: cannot diff $SINCE against the frozen tree (git's reason is above)"; exit 1; }
    else
      echo "ERROR: cannot bind this embedded review to a tree object (git's reason is above) — stopping before any reviewer starts. Fix it and re-run."
      exit 1
    fi
    if [ -n "$EXTERNAL_PATCH_FROM" ]; then
      PARENT_DIR=$(dirname "$EXTERNAL_PATCH_FROM")
      [ -f "$EXTERNAL_PATCH_FROM" ] && [ ! -L "$EXTERNAL_PATCH_FROM" ] &&
        [ -f "$PARENT_DIR/external.final" ] && [ ! -L "$PARENT_DIR/external.final" ] &&
        cp "$PARENT_DIR/external.final" "$RUN_DIR/external.final" &&
        cat < "$EXTERNAL_PATCH_FROM" >> "$DIFF_FILE" &&
        "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-extra-paths verify "$PARENT_DIR" "$DIFF_FILE" &&
        cmp -s "$RUN_DIR/external.final" "$PARENT_DIR/external.final" || { echo "Cannot include the external patch" >&2; exit 1; }
    fi
    echo "Scope: working tree since $SINCE (HEAD $HEAD_SHA), bound to tree ${REVIEW_TREE:-<none>}"
  else
    # koji-review-diff: git diff without the memory notes; git's error surfaces.
    "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review-diff "$SINCE" > "$DIFF_FILE" \
      || { echo "ERROR: cannot diff the working tree since $SINCE (git's reason is above)"; exit 1; }
    echo "Scope: working tree since $SINCE (HEAD $HEAD_SHA)"
    # Untracked files are NOT in `git diff` until staged — warn so an unstaged
    # new file isn't silently unreviewed. (The embedded review includes them.)
    if [ -n "$(git ls-files --others --exclude-standard | head -1)" ]; then
      echo "WARN: untracked files exist and are NOT in this review — 'git add -A' to include them."
    fi
  fi
elif [ "$STAGED" = "1" ]; then
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review-diff --cached > "$DIFF_FILE" \
    || { echo "ERROR: cannot diff the staged changes (git's reason is above)"; exit 1; }
  echo "Scope: staged diff"
else
  HEAD_SHA=$(git rev-parse --verify HEAD 2>/dev/null) || { echo "ERROR: no commits to review"; exit 1; }
  # No 2>/dev/null and an explicit check: a bad or missing base (e.g. the literal
  # `main` fallback on a repo whose trunk is named differently) would otherwise
  # produce an empty diff that reads as "nothing to review" — a silent pass.
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review-diff "$BASE...HEAD" > "$DIFF_FILE" || { echo "ERROR: cannot diff $BASE...HEAD — name the base ('review against <ref>')"; exit 1; }
  echo "Scope: $BASE..HEAD ($HEAD_SHA)"
fi

# The owner's rules, once per run, from the revision this scope starts at. An embedded
# review copies its parent's file. A failure is an empty file: the prompts add nothing.
if [ -n "$RULES_FROM" ]; then
  cp "$RULES_FROM" "$RUN_DIR/rules.md" 2>/dev/null || { echo "⚠ rules file $RULES_FROM is not readable — reviewing without it"; : > "$RUN_DIR/rules.md"; }
else
  if [ "$WORKTREE" = "1" ]; then RULES_REV="$SINCE"
  elif [ "$STAGED" = "1" ]; then RULES_REV=HEAD
  else RULES_REV=$(git merge-base "$BASE" HEAD 2>/dev/null) || RULES_REV="$BASE"; fi
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-memory rules "$RULES_REV" > "$RUN_DIR/rules.md" 2>/dev/null || : > "$RUN_DIR/rules.md"
fi

"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-review-evidence "$RUN_DIR" > "$RUN_DIR/review.evidence" || exit 1
DIFF_LINES=$(wc -l < "$DIFF_FILE" | tr -d ' ')
SETUP_SOURCE="${SETUP_SOURCE:-saved}"; [ "${SETUP_RUN_ONLY:-}" != 1 ] || SETUP_SOURCE=run-only
[ "$EMBEDDED" = "1" ] && SETUP_SOURCE="embedded"
RECORD_BASE="${BASE:-HEAD}"
[ "$STAGED" = "1" ] && RECORD_BASE="HEAD"
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record start "$RUN_DIR" --skill duet-review --base "$RECORD_BASE" --setup "$RUN_DIR/duet-setup" --setup-source "$SETUP_SOURCE" --review-state "$REVIEW_STATE" || exit 1
echo "Diff: $DIFF_LINES lines, $((($(wc -c < "$DIFF_FILE") + 999) / 1000)) KB → $DIFF_FILE"

if [ "$DIFF_LINES" = "0" ]; then
  echo "No diff to review. Exiting."
  : > "$RUN_DIR/koji-done"
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-scratch finish "$RUN_DIR" || true
  exit 0
fi
```

If the diff is above 5,000 lines or 300 KB and `EMBEDDED` is not `1` (a /duet-impl run never stops mid-way), confirm with the user via `AskUserQuestion` before proceeding: every family reads the whole diff, above 300 KB with one reviewer for each 300 KB.

---

## Step 2 — Launch every reviewer in parallel (all backgrounded)

Every reviewer runs as a **background task**. After launching them all, tell the user they are running and that they can keep working; you resume when the tasks notify. Do NOT block on any reviewer.

**First, plan the calls.** `koji-duet-backend final-legs` prints the families: `$LEAD_CLI` (you; absent under `lead=off`: then no 2b and no 2e), then `outside` (one voice: the outside_order walk), or the two outside voices your lead may use, each pinned (`agy` and `codex` under Claude Code; `../references/agent-leads.md` has the table), or `$LEAD_CLI-b` (strategy `claude`). `koji-duet-backend fanout` gives each family's shape: one pass, or five angle reviewers (a diff above 300 KB: one reviewer for each file group, for every family). Substitute `SESSION_MAX`: it decides `session`, your `auto` fan-out under `inherit`.

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
SESSION_MAX="<1 when this session runs at /effort max, else 0>"
TUPLE=$(head -n1 "$RUN_DIR/duet-setup")
LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1   # the lead's own CLI: claude | codex | agy
LEAD_NAME=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead name)
# The run's families and calls, decided once: every later block reads these files.
# Its stderr says why a pair fell back to one voice, or why the lead stays: never hide it.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-backend final-legs "$RUN_DIR/duet-setup" > "$RUN_DIR/legs" || exit 1
: > "$RUN_DIR/calls"; : > "$RUN_DIR/shapes"; : > "$RUN_DIR/lead-calls"
DG=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-diff-groups "$RUN_DIR") || exit 1   # above 300 KB: the number of file groups; else empty
while IFS= read -r LEG; do
  SHAPE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-backend fanout "$RUN_DIR/duet-setup" "$LEG") || exit 1
  case "$SHAPE:$SESSION_MAX" in session:1) SHAPE=inherit ;; session:*) SHAPE=single ;; esac
  case "$LEG" in "$LEAD_CLI"|"$LEAD_CLI-b") F=3 ;; *) F=2 ;; esac   # the tuple field with a single pass's effort
  if [ "$SHAPE" = single ]; then EFF=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup field "$TUPLE" "$F"); KIND="one pass"
  else EFF="$SHAPE"; KIND="5 angles"; fi
  # A cut diff: every family reads it by file group. Its shape still picks the settings.
  if [ -z "$DG" ] && [ "$SHAPE" = single ]; then echo "$LEG single" >> "$RUN_DIR/calls"
  else N=1; while [ "$N" -le "${DG:-5}" ]; do echo "$LEG $N" >> "$RUN_DIR/calls"; N=$((N+1)); done; fi
  [ -z "$DG" ] || KIND="$DG file groups"
  [ -z "$DG" ] || [ "$SHAPE" = single ] || echo "$LEG: the diff is above 300 KB, so $DG file groups replace its 5 angles"
  case "$LEG" in
    "$LEAD_CLI"|"$LEAD_CLI-b")   # lead.N sets the effort of one angle (or file group); like agy.N, only when the leg fans out
      OWN=""
      while IFS=' ' read -r FAMILY N; do
        [ "$FAMILY" = "$LEG" ] || continue
        E=""; [ "$SHAPE" = single ] || E=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup resolve "$TUPLE" lead "$N") || exit 1
        [ -z "$E" ] || OWN="${OWN:+$OWN, }$N $E"
        echo "$LEG $N ${E:-$EFF}" >> "$RUN_DIR/lead-calls"
      done < "$RUN_DIR/calls"
      # A Claude Code lead runs its legs as Agent calls; any other lead runs them as CLI calls (effort).
      case "$LEAD_NAME:$EFF" in Claude:inherit) EFF="agent general-purpose" ;; Claude:*) EFF="agent koji-reviewer-$EFF" ;; *) EFF="effort $EFF" ;; esac
      EFF="$EFF${OWN:+ (own effort: $OWN)}" ;;
    outside) EFF="default effort $EFF (see setup for provider overrides)" ;;
    *)
      EFF=""
      while IFS=' ' read -r FAMILY N; do
        [ "$FAMILY" = "$LEG" ] || continue
        [ "$SHAPE" != single ] || N=single
        PICK=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup resolve "$TUPLE" "$LEG" "$N") || exit 1
        read -r FAMILY E MODEL LIMIT <<< "$PICK"
        EFF="${EFF:+$EFF, }$N $E/${LIMIT}s"
        [ "$SHAPE" != single ] || break
      done < "$RUN_DIR/calls"
      EFF="$MODEL, $EFF" ;;
  esac
  echo "$LEG: $KIND, $EFF" | tee -a "$RUN_DIR/shapes"
done < "$RUN_DIR/legs"
echo "Lead model: $("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup field "$TUPLE" 4) (inherit: omit the Agent model param)"
# The lead's reviewers hold Edit/Write and have no sandbox: fingerprint the tree first.
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-fingerprint > "$RUN_DIR/calls.fp"
# Each lead call: its agent (or effort) and its prompt file (an outside call builds its own in 2a).
while IFS=' ' read -r LEG N E; do
  PROMPT_FILE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-angle-prompt "$RUN_DIR" "$LEG" "$N") || exit 1
  case "$LEAD_NAME:$E" in Claude:inherit) E="agent general-purpose" ;; Claude:*) E="agent koji-reviewer-$E" ;; *) E="effort $E" ;; esac
  echo "$LEG $N: $E, prompt $PROMPT_FILE"
done < "$RUN_DIR/lead-calls"
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record checkpoint "$RUN_DIR" calls || exit 1
```

Then launch **every line of `$RUN_DIR/calls`** — each outside line as a 2a block, each lead line as a 2b call — before 2c and before you return control. If you return early, the rest never start.

### 2a. An outside call — one background Bash block per line

Run this block once per outside line of `$RUN_DIR/calls` (every leg but `$LEAD_CLI` and `$LEAD_CLI-b`: `outside`, or a pinned `agy`, `codex` or `claude`), with `LEG` and `N` from that line, each with **`run_in_background: true`**. A pinned leg never falls back to the other CLI and is never skipped by the timeout breaker; `outside` walks the order.

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
LEG="<outside | agy | codex | claude>"; N="<single | N>"   # one line of $RUN_DIR/calls
X="$RUN_DIR/$LEG"; [ "$N" = single ] || X="$RUN_DIR/$LEG-angle-$N"
REPLAY=0
[ -e "$X.exit" ] || [ ! -f "$X.provider.dispatch.json" ] || REPLAY=1
# Clear this call's old outcome first. Other retries in the same wait keep their markers.
W=$(cat "$RUN_DIR/calls.waits" 2>/dev/null || echo 0)
for OLD in "$X.failed" "$X.exit" "$X.wake.$W"; do
  [ ! -e "$OLD" ] || rm "$OLD" || exit 1
done
# Base effort for this call. --setup resolves each CLI separately, even on fallback.
# A leg that does not fan out reads a file group with its single-pass settings.
PASS="$N"; EFFORT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-backend fanout "$RUN_DIR/duet-setup" "$LEG") || exit 1
if [ "$EFFORT" = single ]; then PASS=single; EFFORT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup field "$(head -n1 "$RUN_DIR/duet-setup")" 2) || exit 1; fi
case "$EFFORT" in high) TIMEOUT=900 ;; *) TIMEOUT=1800 ;; esac   # derived, not re-defaulted: an unexported TIMEOUT does not cross a shell boundary
# The prompt, built once and kept for a re-run: the reviewer prompt, the angle's
# lens, known issues, the diff inline (koji-angle-prompt). It exits 1 on a missing
# part or a blank diff: a review of nothing is never dispatched.
[ -s "$X.prompt" ] || "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-angle-prompt "$RUN_DIR" "$LEG" "$N" > /dev/null \
  || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$X.exit" 79 "the review prompt could not be built (the reason is above) — not dispatching a review of nothing"
INPUT="$X.prompt"
if [ -e "$X.retried" ]; then
  INPUT="$X.retry.prompt"
  [ -s "$INPUT" ] || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$X.exit" 79 "missing retry prompt"
fi
DISPATCH=("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-exec "$TIMEOUT" "$EFFORT" "$PROJECT_ROOT" "$X.provider" --expect findings --leg "$LEG" --setup "$RUN_DIR/duet-setup" --angle "$PASS")
CE=80
if [ "$REPLAY" = 1 ]; then
  "${DISPATCH[@]}" --replay < "$INPUT" > "$X.raw" 2> "$X.err"; CE=$?
fi
if [ "$CE" = 80 ] || [ "$CE" = 81 ]; then
  "${DISPATCH[@]}" < "$INPUT" > "$X.raw" 2> "$X.err"; CE=$?
fi
echo "$CE" > "$X.exit.tmp" && mv "$X.exit.tmp" "$X.exit" || exit 1
# Exit 78 is a refusal, NOT a reviewer failure: stop the run, report
# missing coverage, and do not substitute a reviewer of your own family. An `if` block, not
# `[ ... ] && ...`: as the last command of the block the && form returns 1 on a
# SUCCESSFUL review, so the harness would report every good dispatch as failed.
if [ "$CE" = "78" ]; then
  echo "FATAL: dispatch refused (exit 78, reason above) — stop the run, do not classify, do not substitute" >&2
fi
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

**An outside call** — on its Bash notification:

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
LEG="<leg, or a cross leg's checker family>"; N="<single | N | cross>"   # its line in calls or cross-calls
CROSS=""
case "$N" in single) X="$RUN_DIR/$LEG" ;; cross) X="$RUN_DIR/$LEG.cross"; CROSS=1 ;; *) X="$RUN_DIR/$LEG-angle-$N" ;; esac
if "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record running "$X.provider"; then exit 2; fi   # PENDING: still running
rm "$X.json.tmp" 2>/dev/null || :
# 78 and 79 are caught BEFORE the classifier, which would call them ERROR: a
# a refusal and a broken block are not reviewer states, and neither is
# substituted. A MISSING status file is terminal too: the block died first.
[ -f "$X.exit" ] || { echo "FATAL: the dispatch block never recorded a status. If its background task is still open, wait for the notification. Only when that task has ended, run the same block again; do not substitute." >&2; exit 79; }
case "$(cat "$X.exit" 2>/dev/null)" in
  78) echo "FATAL: dispatch refused (exit 78, reason above) — no outside review happened. Stop the run; do not substitute." >&2; exit 78 ;;
  79) echo "FATAL: the dispatch block was malformed (bad timeout/effort/root/record/--expect/--leg/prompt) — no call was made. Fix the block; do not substitute." >&2; exit 79 ;;
esac
sed 's/^/outside voice: /' "$X.provider" 2>/dev/null || echo "outside voice: (no record)"
# tmp → check → rename: the classifier writes [] on EMPTY, and a parseable but
# malformed array must never sit in a slot.
STATE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-codex-classify "$X.raw" "$X.err" "$X.exit" --json-out "$X.json.tmp")
case "$STATE" in
  OK) if "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-findings-check ${CROSS:+--cross} "$X.json.tmp"; then mv "$X.json.tmp" "$X.json"; else STATE=MALFORMED; fi ;;
  EMPTY) STATE=MALFORMED ;;   # exit 0 but no array: not a review
esac
rm "$X.json.tmp" 2>/dev/null || :
if [ "$STATE" = MALFORMED ] && [ ! -e "$X.retried" ]; then   # one retry per call, with a reminder
  # Keep the checkpointed prompt immutable. Rename the old exit into
  # the retry marker so recovery cannot collect that same answer twice.
  { cat "$X.prompt" && printf '\n%s\n' "Your last response was not a JSON array of the requested shape — output ONLY the array, [] if none."; } > "$X.retry.prompt" || exit 1
  mv "$X.exit" "$X.retried" || exit 1
  STATE=RETRY
fi
case "$STATE" in OK) RESULT="$X.json" ;; RETRY) RESULT="" ;; *) echo "$STATE" > "$X.failed"; RESULT="$X.failed" ;; esac
[ -z "$RESULT" ] || "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record collected "$RUN_DIR" "$RESULT" || echo "WARNING: result not checkpointed" >&2
echo "$LEG $N: $STATE"
```

`RETRY` → re-run that call's dispatch block (2a, or 4b for a cross leg) in the background: it reads the format reminder from the separate retry prompt. Any other state but `OK` fails the call — **an outside-voice quota is not zero findings** (agy's, codex's or claude's), and neither is an empty reply, a timeout or exit 127 (no outside voice installed): a failed call is never `[]`.

**A lead call** — on its Agent notification (or the `koji-lead-exec` job's exit): extract the JSON array from the result, Write it to `$X.json.tmp`, run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-findings-check "$X.json.tmp"` (with `--cross` for a cross leg), and `mv` it to `$X.json` only when it passes. Never run `koji-codex-classify` on Claude output: its quota scan would read a review of rate-limiting code as `QUOTA`. No array, or a failed check: the first time, `touch "$X.retried"` and re-dispatch the same call with *"Your last response was not a JSON array of the requested shape — re-output ONLY the array, `[]` if none."* added to its prompt; the second time, write `MALFORMED` to `$X.failed`. A lead call that never notifies, for an unreasonably long time while every other call is in: write `NO REPLY` to `$X.failed` and go on. Do not hang the review. Record each validated lead reply with `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record collected "$RUN_DIR" "$X.json"`. For a terminal failure use `"$X.failed"` instead.

**Then check the step**, after every collection:

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
CALLS="${CALLS:-$RUN_DIR/calls}"   # Step 4c: CALLS="$RUN_DIR/cross-calls" first
LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1   # the lead's own CLI: claude | codex | agy
WAITS=$(cat "$CALLS.waits" 2>/dev/null || echo 0)
PENDING=0; ANSWERED=""; OUT_OK=0; QUOTA=0; REDO=""; RETRIES=()
NEED=0; UNREAD=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-diff-groups unread "$RUN_DIR" "$LEAD_CLI") || UNREAD=""   # file groups no outside call has read yet
while IFS=' ' read -r LEG N; do
  case "$N" in single) X="$RUN_DIR/$LEG" ;; cross) X="$RUN_DIR/$LEG.cross" ;; *) X="$RUN_DIR/$LEG-angle-$N" ;; esac
  if [ -f "$X.wake.$WAITS" ]; then echo "WAIT: quota retry pending for $LEG/$N — check the saved wake and dispatch list"; exit 0; fi
  if [ -f "$X.json" ]; then
    ANSWERED="$ANSWERED $LEG/$N"; case "$LEG" in "$LEAD_CLI"|"$LEAD_CLI-b") ;; *) OUT_OK=1 ;; esac
  elif [ -f "$X.failed" ]; then
    echo "failed: $LEG $N — $(cat "$X.failed")"
    case "$LEG" in "$LEAD_CLI"|"$LEAD_CLI-b") ;; *) grep -qx QUOTA "$X.failed" && { REDO="$REDO $LEG/$N"; RETRIES+=("$X"); QUOTA=1   # only a quota is worth a wait
      [ -z "$UNREAD" ] || case ",single,$UNREAD," in *",$N,"*) NEED=1 ;; esac; } ;; esac
  else PENDING=$((PENDING+1)); fi
done < "$CALLS"
if [ "$PENDING" -gt 0 ]; then echo "WAIT: $PENDING call(s) still out"; exit 0; fi
# The lead's reviewers hold Edit/Write: compare with the fingerprint taken before dispatch.
[ "$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-fingerprint)" = "$(cat "$CALLS.fp" 2>/dev/null)" ] \
  || echo "⚠ working tree changed while a read-only reviewer was in flight (reviewer or concurrent work) — review snapshot may be stale"
# Quota: one back-off for the whole step, never one per call. The first pass waits only when no outside call
# answered, or when a file group has no outside reader; a cross step waits on any quota (each leg has its own targets).
# So does a review without the lead: no one else covers the call.
read -r BACKOFF MAX < "$RUN_DIR/quota"
NOLEAD=0
case "$CALLS" in *cross-calls) OUT_OK=0 ;; *) grep -qx "$LEAD_CLI" "$RUN_DIR/legs" || NOLEAD=1 ;; esac
case "$NEED$NOLEAD" in *1*) OUT_OK=0 ;; esac
if [ "$OUT_OK" = 0 ] && [ "$QUOTA" = 1 ] && [ "$WAITS" -lt "$MAX" ]; then
  # Publish the new wait number only after every promised retry has a marker.
  NOW=$(date +%s) || exit 1
  for X in "${RETRIES[@]}"; do echo "$NOW $BACKOFF" > "$X.wake.$((WAITS+1))" || exit 1; done
  echo "$((WAITS+1))" > "$CALLS.waits.$$.tmp" && mv "$CALLS.waits.$$.tmp" "$CALLS.waits" || exit 1
  echo "BACKOFF $((WAITS+1))/$MAX: an outside call hit its quota and no other answer covers it — sleep ${BACKOFF}s once, then re-run:$REDO"
elif [ -z "$ANSWERED" ]; then
  echo "NONE: no call answered"
  if [ "$NOLEAD" = 0 ]; then :
  elif [ -e "$RUN_DIR/embedded" ]; then echo "lead=off kept you out. To review too: \"${KOJI_SKILLS:-$HOME/.claude/skills/koji}/bin/koji-run-record\" final-setup \"<the /duet-impl run's folder>\" \"<the tuple without lead=off>\" --reason \"no outside voice answered\", then repeat Step 3b"
  else echo "lead=off kept you out. To review too: start a new review with lead=on"; fi
else echo "DONE:$ANSWERED"; fi
```

- **`WAIT`** → return control for active calls. If quota retries are pending after an interruption, use `resume` to check the wake time and launch only the listed missing calls. Keep the same wait count.
- **`BACKOFF`** → tell the user *"outside voice quota/rate-limit — backing off <s>s, retry <k>/<max>"*, run a background `sleep <QUOTA_BACKOFF>` (`run_in_background: true`) and return control. When it notifies, re-run the dispatch block of every call the line listed, all at once: each reads the same prompt, and an `outside` call walks the whole order again.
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

Otherwise **you (the main agent) consolidate the validated `$RUN_DIR/$LEAD_CLI-angle-<N>.json` files into one `$RUN_DIR/$LEAD_CLI.json`** — yourself, NOT via a subagent: it is judgment work, and you hold the diff and the task intent. Follow `references/claude-synthesis.md`: pool, semantically dedup, treat cross-angle disagreement as signal, verify each survivor against the diff, assign final severity + `suggested_fix`. **The lead's angles only, never another family's slot**: an outside family's angles merge mechanically in the synthesizer, by exact fingerprint. Write the array to `$RUN_DIR/$LEAD_CLI.json.tmp` via the Write tool (`[]` if nothing survives), check and move it in ONE command (a fresh shell has no `$LEAD_CLI`; re-substitute `RUN_DIR`): `LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1; "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-findings-check "$RUN_DIR/$LEAD_CLI.json.tmp" && mv "$RUN_DIR/$LEAD_CLI.json.tmp" "$RUN_DIR/$LEAD_CLI.json"` — the `mv` runs only when the check passes. A failed check is **your own output** — fix the JSON (every entry needs severity, file, integer line, category, description) and re-write it; never substitute `[]` for findings you actually have.

> **Fan-out priming trap.** You just hand-consolidated your angles in 2e — that was the **last** manual-judgment step in this run. 2e produces `$LEAD_CLI.json`; it does **not** decide what to fix. Do not let "I already did the synthesis myself" bleed into hand-triaging the verdict — the Step 2d STOP guard applies here unchanged. Run **Step 3** (`koji-duet-synthesize`) next; it, not you, computes consensus and arms the cross-review.

---

## Step 3 — Synthesize

> You reach this step by running the synthesizer, never around it (see the Step 2d **STOP** guard). With findings collected, `koji-duet-synthesize` is your next action — not triage, not the Edit tool.

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
# A recovered run may reach this block during the last quota retry batch.
if [ -s "$RUN_DIR/calls.waits" ]; then
  W=$(cat "$RUN_DIR/calls.waits") || exit 1
  while IFS=' ' read -r LEG N; do
    X="$RUN_DIR/$LEG"; [ "$N" = single ] || X="$RUN_DIR/$LEG-angle-$N"
    if [ -f "$X.wake.$W" ] || { [ ! -f "$X.json" ] && [ ! -f "$X.failed" ]; }; then
      echo "WAIT: $LEG/$N is pending — return to 2d"; exit 0
    fi
  done < "$RUN_DIR/calls" || exit 1
fi
# One --slot per validated file: a family's <leg>.json (one pass, or the lead's 2e
# consolidation), else each of its validated <leg>-angle-N.json (merged by exact
# fingerprint). A one-voice `outside` file is named after the provider that
# answered it. A family with no file is --unavailable. 4c reuses these slots.
LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1   # the lead's own CLI: claude | codex | agy
ARGS=()
while IFS= read -r LEG; do
  N0=${#ARGS[@]}
  if [ -f "$RUN_DIR/$LEG.json" ]; then
    FAM="$LEG"; [ "$LEG" = outside ] && FAM=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-backend provider "$RUN_DIR/outside.provider")
    ARGS+=(--slot "$FAM=$RUN_DIR/$LEG.json")
  else
    while IFS=' ' read -r FAM N; do
      X="$RUN_DIR/$LEG-angle-$N"
      [ "$FAM" = "$LEG" ] && [ -f "$X.json" ] || continue
      case "$LEG" in
        "$LEAD_CLI") [ -f "$RUN_DIR/diff.groups" ] || { echo "ERROR: the lead's angles are not consolidated — run Step 2e, then Step 3"; exit 1; } ;;
        outside) FAM=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-backend provider "$X.provider") ;;
      esac
      ARGS+=(--slot "$FAM=$X.json")
    done < "$RUN_DIR/calls" || exit 1
  fi
  [ "${#ARGS[@]}" = "$N0" ] && ARGS+=(--unavailable "$LEG")
done < "$RUN_DIR/legs"
# A file group that no call read makes the verdict REJECT: no finding can show what no one read.
UNREAD=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-diff-groups unread "$RUN_DIR") || exit 1
[ -z "$UNREAD" ] || ARGS+=("--unread=$UNREAD")
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-diff-groups unread "$RUN_DIR" "$LEAD_CLI" > "$RUN_DIR/unread.outside" || exit 1   # for Step 6
printf '%s\n' "${ARGS[@]}" > "$RUN_DIR/slots"
# Embedded final review only: is this still the tree Step 1 bound it to? A moved
# tree latches snapshot.stale. STALE stays UNQUOTED below: empty adds no argument.
STALE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-snapshot stale "$RUN_DIR")
SYNTH_RC=0
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-synthesize "${ARGS[@]}" --targets "$RUN_DIR/" \
  --base "$BASE" --head "$HEAD_SHA" ${STALE:+--snapshot-stale} \
  --out "$RUN_DIR/verdict.json" || SYNTH_RC=$?   # 1/2 = REJECT/CONTESTED — valid verdicts
[ "$SYNTH_RC" -lt 64 ] || { echo "ERROR: no verdict — koji-duet-synthesize exit $SYNTH_RC (its reason is above). Stop; never triage by hand."; exit 1; }
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record verdict "$RUN_DIR" "$RUN_DIR/verdict.json" --diff "$RUN_DIR/diff.patch" --stage prelim >/dev/null || true
VERDICT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py -c "import json, sys; print(json.load(open(sys.argv[1]))['verdict'])" "$RUN_DIR/verdict.json")
CROSS_REQUIRED=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py -c "import json, sys; print(str(json.load(open(sys.argv[1]))['cross_review_required']).lower())" "$RUN_DIR/verdict.json")
echo "First-pass verdict: $VERDICT  (cross_review_required=$CROSS_REQUIRED)"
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
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
[ -s "$RUN_DIR/diff.patch" ] || { echo "ERROR: $RUN_DIR/diff.patch is missing or empty — not building a cross-review of nothing"; exit 1; }
TUPLE=$(head -n1 "$RUN_DIR/duet-setup")
LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1   # the lead's own CLI: claude | codex | agy
AGENT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup field "$TUPLE" 3) || exit 1
case "$AGENT" in inherit) AGENT=general-purpose ;; *) AGENT="koji-reviewer-$AGENT" ;; esac
[ -e "$RUN_DIR/claude-effort-fallback" ] && AGENT=general-purpose
KNOWN=""; [ -s "$RUN_DIR/known-issues.md" ] && KNOWN="$(cat "$RUN_DIR/known-issues.md")

"
RULES=""; [ -s "$RUN_DIR/rules.md" ] && RULES="$(cat "$RUN_DIR/rules.md")

"
if [ -s "$RUN_DIR/review.evidence" ]; then
  RULES="${RULES}$(cat "$RUN_DIR/review.evidence")

"
fi
: > "$RUN_DIR/cross-calls.tmp"   # renamed once every prompt is written: 4c never sees half a list
for F in claude claude-b agy agy-b codex codex-b; do   # one target file per family (the synthesizer's ring)
  T="$RUN_DIR/$F-cross-targets.json"
  CNT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py -c 'import json,os,sys; p=sys.argv[1]; print(len(json.load(open(p))) if os.path.exists(p) else 0)' "$T") || exit 1
  [ "$CNT" = 0 ] && continue
  echo "$F cross" >> "$RUN_DIR/cross-calls.tmp"
  # Above 300 KB: only the files that these findings name, and the text that says so.
  PATCH="$RUN_DIR/$F.cross.patch"; CUT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-diff-groups select "$RUN_DIR/diff.patch" "$T" "$PATCH") || exit 1
  if [ -n "$CUT" ]; then CUT="$CUT

"; else PATCH="$RUN_DIR/diff.patch"; fi
  # A Codex or agy lead runs its own legs as CLI calls (koji-lead-exec): they get the diff inline.
  case "$F:$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead name)" in
    "$LEAD_CLI":Claude|"$LEAD_CLI-b":Claude) echo "$F checks $CNT finding(s): agent $AGENT, model $("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup field "$TUPLE" 4)"
             DIFF="${CUT}DIFF FILE PATH: $PATCH
Read the whole diff from that path with the Read tool, in parts if it is long." ;;
    *)       echo "$F checks $CNT finding(s)"
             DIFF="${CUT}DIFF:
$(cat "$PATCH")" ;;
  esac
  printf '%s\n' "You are a code reviewer. Other reviewers flagged the findings below on this diff, and you did not raise them. For each, return your assessment with one of these labels:

  AGREE-HIGH         | yes, ship-blocking
  AGREE-MEDIUM       | yes, should fix but not blocking
  AGREE-LOW          | yes, nit
  DISAGREE           | false positive, or it asks for what a PROJECT RULE forbids — explain why
  NEEDS-MORE-CONTEXT | can't tell from what was shown

AGREE-HIGH needs a trigger the changed code can reach. A finding whose description starts with Pre-existing: gets AGREE-MEDIUM at most. Do not AGREE with a finding that is in the KNOWN ISSUES block, unless the diff makes it worse: label it DISAGREE and name the known issue.

${KNOWN}${RULES}${DIFF}

FINDINGS TO ASSESS (JSON):
$(cat "$T")

Output STRICT JSON only — an array of {\"fingerprint\": \"...\", \"verdict\": \"AGREE-HIGH\"|..., \"rationale\": \"one line\"}. No markdown fences. Empty array if nothing to assess." > "$RUN_DIR/$F.cross.prompt" || exit 1
done
mv "$RUN_DIR/cross-calls.tmp" "$RUN_DIR/cross-calls" || exit 1
# The lead's checkers hold Edit/Write too: fingerprint the tree (4c compares).
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-fingerprint > "$RUN_DIR/cross-calls.fp"
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record checkpoint "$RUN_DIR" cross-calls || echo "WARNING: no verified cross-review checkpoint" >&2
```

### 4b. Dispatch every cross leg (background)

**An outside checker** (an `agy`, `codex` or `claude` line of `$RUN_DIR/cross-calls`: any outside family) — this block, with `F` substituted, **`run_in_background: true`**:

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
: "${PROJECT_ROOT:?PROJECT_ROOT unset — koji-detect assigns, never exports; re-source it in this block}"
F="<agy | codex | claude>"; X="$RUN_DIR/$F.cross"   # the checker family, from $RUN_DIR/cross-calls
REPLAY=0
[ -e "$X.exit" ] || [ ! -f "$X.provider.dispatch.json" ] || REPLAY=1
# Clear this call's old outcome first. Other retries in the same wait keep their markers.
W=$(cat "$RUN_DIR/cross-calls.waits" 2>/dev/null || echo 0)
for OLD in "$X.failed" "$X.exit" "$X.wake.$W"; do
  [ ! -e "$OLD" ] || rm "$OLD" || exit 1
done
[ -s "$X.prompt" ] || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$X.exit" 79 "cross-review prompt missing (run 4a) — not dispatching a cross-review of nothing"
# Pinned to F when F is a leg of its own (both outside voices, or the one the owner
# named), or when two providers answered the file groups of `outside`: the walk could
# ask the finder to check itself. Any other `outside` leg walks the order again, so a
# failed provider falls to the next at once; 4c names whoever answered.
LEG=outside; VOICED=$(sed -n 's/^\([a-z]*\)=.*outside-angle-[0-9]*\.json$/\1/p' "$RUN_DIR/slots" | sort -u | wc -l | tr -d ' ')
if grep -qx "$F" "$RUN_DIR/legs" || [ "$VOICED" -gt 1 ]; then LEG="$F"; fi
EFFORT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup field "$(head -n1 "$RUN_DIR/duet-setup")" 2) || exit 1
case "$EFFORT" in high) TIMEOUT=900 ;; *) TIMEOUT=1800 ;; esac   # derived, not re-defaulted
INPUT="$X.prompt"
if [ -e "$X.retried" ]; then
  INPUT="$X.retry.prompt"
  [ -s "$INPUT" ] || exec "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-dispatch-abort "$X.exit" 79 "missing retry prompt"
fi
DISPATCH=("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-exec "$TIMEOUT" "$EFFORT" "$PROJECT_ROOT" "$X.provider" --expect cross --leg "$LEG" --setup "$RUN_DIR/duet-setup")
CE=80
if [ "$REPLAY" = 1 ]; then
  "${DISPATCH[@]}" --replay < "$INPUT" > "$X.raw" 2> "$X.err"; CE=$?
fi
if [ "$CE" = 80 ] || [ "$CE" = 81 ]; then
  "${DISPATCH[@]}" < "$INPUT" > "$X.raw" 2> "$X.err"; CE=$?
fi
echo "$CE" > "$X.exit.tmp" && mv "$X.exit.tmp" "$X.exit" || exit 1
# An `if`, not `[ ... ] && ...`: as the block's last command the && form returns
# 1 on a SUCCESSFUL cross-review and 0 on a refusal — exactly backwards.
if [ "$CE" = "78" ]; then
  echo "FATAL: dispatch refused (exit 78, reason above) — stop the run, do not classify, do not substitute" >&2
fi
```

**A lead checker** (a `$LEAD_CLI` or `$LEAD_CLI-b` line) — **Call the `Agent` tool** (`koji-lead-exec` under a Codex or agy lead), a **fresh Agent context, never a fork** (for `$LEAD_CLI`, not one of its first-pass reviewers either): `subagent_type` and `model` as 4a printed (the 2b fallback rule applies), `description: Duet review: <F> cross-review`, `run_in_background: true`, and `prompt`: `Read <$RUN_DIR/<F>.cross.prompt>: it is your whole task.` followed by the **read-only clause** from `../references/reviewer-backend.md`.

Launch every cross leg, then return control.

### 4c. Collect, then re-synthesize

Collect each cross leg as in 2d — an outside one with the 2d block and `N=cross`, a lead one into `$RUN_DIR/<F>.cross.json` with `--cross` — then run 2d's step check with `CALLS="$RUN_DIR/cross-calls"`: the same retry and quota rules. On `DONE` or `NONE`:

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
[ -s "$RUN_DIR/cross-calls" ] || { echo "ERROR: no cross-calls list — run 4a first"; exit 1; }
LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1
read -r _ MAX < "$RUN_DIR/quota"; W=$(cat "$RUN_DIR/cross-calls.waits" 2>/dev/null || echo 0)
while IFS=' ' read -r F N; do   # every cross leg is in: a validated reply, or a failure no back-off will retry
  X="$RUN_DIR/$F.cross"
  if [ -f "$X.wake.$W" ]; then echo "WAIT: quota retry pending for $F/cross — check the saved wake and dispatch list"; exit 0; fi
  if [ -f "$X.json" ]; then :
  elif [ -f "$X.failed" ] && { ! grep -qx QUOTA "$X.failed" || [ "$W" -ge "$MAX" ]; }; then :
  else echo "WAIT: the $F cross leg is not done — run 2d's step check with CALLS=\"\$RUN_DIR/cross-calls\""; exit 0; fi
done < "$RUN_DIR/cross-calls"
ARGS=()
while IFS= read -r A; do ARGS+=("$A"); done < "$RUN_DIR/slots"   # Step 3's slots, exactly
# Each validated cross leg, named by the family that ACTUALLY answered it: one
# voice may walk to the next provider for targets another was to check. A failed leg adds nothing (4d).
while IFS=' ' read -r F N; do
  [ -f "$RUN_DIR/$F.cross.json" ] || continue
  BY="$F"; case "$F" in "$LEAD_CLI"|"$LEAD_CLI-b") ;; *) BY=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-backend provider "$RUN_DIR/$F.cross.provider") ;; esac
  ARGS+=(--cross "$BY=$RUN_DIR/$F.cross.json")
done < "$RUN_DIR/cross-calls"
STALE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-snapshot stale "$RUN_DIR")   # same latch as Step 3
SYNTH_RC=0
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-synthesize "${ARGS[@]}" --cross-review-done \
  --base "$BASE" --head "$HEAD_SHA" ${STALE:+--snapshot-stale} \
  --out "$RUN_DIR/verdict.json" || SYNTH_RC=$?   # 1/2 = REJECT/CONTESTED — valid verdicts
[ "$SYNTH_RC" -lt 64 ] || { echo "ERROR: no verdict — koji-duet-synthesize exit $SYNTH_RC (its reason is above). Stop; never triage by hand."; exit 1; }
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-run-record verdict "$RUN_DIR" "$RUN_DIR/verdict.json" --diff "$RUN_DIR/diff.patch" --stage final >/dev/null || true
FINAL_VERDICT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py -c "import json, sys; print(json.load(open(sys.argv[1]))['verdict'])" "$RUN_DIR/verdict.json")
echo "Post-cross-review verdict: $FINAL_VERDICT"
```

**Single pass only.** Do not loop (fatigue-consensus). After this step, `cross_review_done = true` regardless of outcome (REJECT/CONTESTED both stay valid).

### 4d. Failure-mode fallback

A cross leg that failed — timeout, malformed twice, quota after the back-offs — adds no `--cross`: its targets stay solo (safe degradation). Its `$X.failed` keeps the reason, so an outside quota is logged as `QUOTA`, not as a timeout, and Step 6 lists it: a degraded cross-review is never a silent pass.

---

## Step 5 — Auto-apply prompt (skipped when `NO_AUTO_APPLY` is set)

**Gate:** Step 5 refuses to run if `cross_review_required == true && cross_review_done == false`. Check before proceeding:

```bash
GATE=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py -c "
import json, sys
v = json.load(open(sys.argv[1]))
if v['cross_review_required'] and not v['cross_review_done']:
    print('BLOCKED')
else:
    print('OK')
" "$RUN_DIR/verdict.json")
if [ "$GATE" = "BLOCKED" ]; then
  echo "ERROR: cross_review_required is true but cross_review_done is false."
  echo "       Go back to Step 4 — do NOT print a summary or apply fixes yet."
  exit 1
fi
[ "$GATE" = OK ] || { echo "ERROR: no readable verdict.json — there is no verdict without the synthesizer (Step 3)"; exit 1; }
```

Forces Step 4 to run when required, preventing stale CONTESTED summaries.

**Then, and only after that gate has passed, honor `NO_AUTO_APPLY`.** Placement matters: the skip sits *below* the hard cross-review gate above, so it can never short-circuit a pending/required cross-review — a blocked verdict still `exit 1`s at the gate before we ever reach this check.

```bash
if [ -e "$RUN_DIR/no-auto-apply" ]; then   # written by Step 1
  echo "NO_AUTO_APPLY set — skipping the apply prompt; emitting verdict only."
  # No fixes applied: every high_consensus finding stays for manual review.
  # Leave verdict.json untouched (no auto_applied / user_held mutation) and
  # go straight to Step 6, which prints the verdict as-is.
  SKIP_AUTO_APPLY=1
fi
# A stale embedded review did not review the tree on disk: applying its fixes
# would edit code no reviewer saw. Report only.
if [ -e "$RUN_DIR/snapshot.stale" ]; then
  echo "Snapshot stale — skipping the apply prompt; this REJECT verdict is reported only."
  SKIP_AUTO_APPLY=1
fi
UNREAD=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py -c "import json, sys; print(*(json.load(open(sys.argv[1])).get('unread_groups') or []), sep=',')" "$RUN_DIR/verdict.json") || UNREAD="unknown"   # the verdict's own list: a late reply is not in it
if [ -n "$UNREAD" ]; then
  echo "File group(s) $UNREAD not read — skipping the apply prompt; re-run the review first."
  SKIP_AUTO_APPLY=1
fi
```

When `SKIP_AUTO_APPLY=1`, skip the rest of Step 5 (5a–5d) entirely and proceed to Step 6. Otherwise run the apply flow below.

Read `$RUN_DIR/verdict.json`. For each finding in `high_consensus` with `suggested_fix.type == "mechanical"` AND `suggested_fix.scope == "single-file"`:

### 5a. Check rule memory

```bash
REPO_RULES="$KOJI_STATE_DIR/repos/$(basename "$PROJECT_ROOT")-$SESSION_HASH/duet-rules.json"
SESSION_RULES="$SESSION_DIR/duet-rules.json"
mkdir -p "$(dirname "$REPO_RULES")" "$SESSION_DIR"

# Rule-memory lookup lives in a helper: the inline version read positional
# params ($1/$2), which the skill renderer silently strips — blanking the
# category/file and mis-gating auto-apply of code edits (safety-sensitive).
```

If `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-rule-match check "$category" "$REPO_RULES" "$SESSION_RULES"` exits 0 (the category is whitelisted at either scope) → auto-apply silently (use Edit tool with `suggested_fix.details`). Record it in `$RUN_DIR/applied.json` under `auto_applied` (leaving `$RUN_DIR/verdict.json` immutable).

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

- Choice 3 → `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-rule-match add "$category" "$REPO_RULES"`
- Choice 4 → `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-rule-match add "$category" "$SESSION_RULES"`

### 5d. Apply

For choices 1, 3, 4: invoke the Edit tool with `suggested_fix.details` to apply the fix and record it under `auto_applied`. For choice 2: record it under `user_held`. Write apply/hold outcomes to a separate `$RUN_DIR/applied.json` (`verdict_version`, `diff_sha256`, `auto_applied`, `user_held`, `reported_only`) — never mutate `$RUN_DIR/verdict.json` in place.

---

## Step 6 — Output

**Gate (same as Step 5):** refuse to print a summary if `cross_review_required && !cross_review_done`. Re-use the gate check from Step 5.

Collect what each family did and what the provider records say:

```bash
: "${RUN_DIR:?RUN_DIR unset — re-substitute it in this block}"
[ -e "$RUN_DIR/embedded" ] || : > "$RUN_DIR/koji-done"   # standalone (no embedded marker): the session's /wrap removes this run dir
[ -e "$RUN_DIR/snapshot.stale" ] && echo "⚠ SNAPSHOT STALE: the tree changed while this embedded review ran — the verdict is forced to REJECT"
cat "$RUN_DIR/shapes"   # each family's shape and effort (Step 2)
UNREAD=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py -c "import json, sys; print(*(json.load(open(sys.argv[1])).get('unread_groups') or []), sep=',')" "$RUN_DIR/verdict.json") || UNREAD="unknown"   # the verdict's own list: a late reply is not in it
[ -z "$UNREAD" ] || echo "⚠ NOT READ: no reviewer read file group(s) $UNREAD of $RUN_DIR/diff.groups — the verdict is forced to REJECT; re-run the review"
LEAD_CLI=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead cli) || exit 1
if grep -qvxF -e "$LEAD_CLI" -e "$LEAD_CLI-b" "$RUN_DIR/legs"; then   # an outside voice was asked
  UNREAD=$(cat "$RUN_DIR/unread.outside" 2>/dev/null || "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-diff-groups unread "$RUN_DIR" "$LEAD_CLI") || UNREAD="unknown"
  [ -z "$UNREAD" ] || echo "⚠ No outside voice read file group(s) $UNREAD of $RUN_DIR/diff.groups"
fi
# Each call: validated or failed, and line 1 of its outside record (the provider
# that answered, its effort after agy's clamp), then that call's ⚠ notes.
cat "$RUN_DIR/calls" "$RUN_DIR/cross-calls" 2>/dev/null | while IFS=' ' read -r LEG N; do
  case "$N" in single) X="$RUN_DIR/$LEG" ;; cross) X="$RUN_DIR/$LEG.cross" ;; *) X="$RUN_DIR/$LEG-angle-$N" ;; esac
  S=ok; [ -f "$X.json" ] || S="failed: $(cat "$X.failed" 2>/dev/null)"
  R=""; [ -f "$X.provider" ] && R=" — $(head -n1 "$X.provider")"
  echo "$LEG $N: $S$R"
  for NOTES in "$X.provider" "$X.out.err"; do [ ! -f "$NOTES" ] || grep -F '⚠' "$NOTES" || :; done   # .out.err: a lead call by CLI
done
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-py - "$RUN_DIR/verdict.json" <<'PY'
import json, sys
v = json.load(open(sys.argv[1]))
print("Families: " + ", ".join(v.get("reviewers", [])) + " | unavailable: " + (", ".join(v.get("unavailable", [])) or "none"))
y = list(v.get("yield", {}).items())
def fmt_y(i, f, c):
    r_lbl = f"{c['raised']}{' raised' if i == 0 else ''}"
    if c.get("measured") is False or len(y) == 1:
        return f"{f} {r_lbl}, agreement unmeasured"
    return f"{f} {r_lbl}, {c['agreed']}{' agreed' if i == 0 else ''}"
print("Yield: " + " · ".join(fmt_y(i, f, c) for i, (f, c) in enumerate(y)))
PY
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
