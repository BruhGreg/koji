# Verdict Format

`/duet-review` produces a JSON verdict file (written by `koji-duet-synthesize`), consumed by `/duet-impl` and printed in a markdown summary for the user.

## Output path

```
$RUN_DIR/verdict.json
```
where `$RUN_DIR` is the per-invocation temp dir (mktemp -d). The path is printed at end of run.

## Schema

```
{
  "verdict": "PASS" | "PASS-WITH-NOTES" | "REJECT" | "CONTESTED",
  "base": "<base-ref>",
  "head": "<head-sha>",
  "reviewers":   ["claude", "agy", "codex"],
  "unavailable": [],
  "cross_review_required": <bool>,
  "cross_review_done":     <bool>,
  "snapshot_stale":        <bool>,
  "unread_groups":         [ <int>, ... ],
  "totals": {
    "high_consensus": <int>,
    "high_contested": <int>,
    "medium": <int>,
    "low": <int>
  },
  "yield": { "<family>": { "raised": <int>, "agreed": <int> }, ... },
  "possible_duplicates": [ [ <fingerprint>, <fingerprint>, ... ], ... ],
  "high_consensus":  [ <finding>, ... ],
  "high_contested":  [ <finding>, ... ],
  "medium":          [ <finding>, ... ],
  "low":             [ <finding>, ... ],
  "auto_applied":    [ <finding>, ... ],
  "user_held":       [ <finding>, ... ],
  "reported_only":   [ <finding>, ... ],
  "exit_code": 0 | 1 | 2
}
```

Each `<finding>` carries the reviewer-prompt.md schema plus synthesizer-added fields:
- `raised_by` — the families that raised it in the first pass, e.g. `["agy", "codex"]` or `["claude"]`
- `agreed_by` — `raised_by`, plus the checker when its cross-review verdict was an AGREE
- `severities` — each family's own rating, e.g. `{"claude": "high", "agy": "medium"}` (a checker's AGREE label sets its entry)
- `cross_review` (only when a checker's verdict applied) — `{"by": "<family>", "verdict": "AGREE-HIGH"|"AGREE-MEDIUM"|"AGREE-LOW"|"DISAGREE"|"NEEDS-MORE-CONTEXT"}`

The `possible_duplicates` groups share a file and line. Check whether one fix covers them. Keep each vote and cross-review independent. For HIGH, show `trigger`, `platform` and `caller`. Older replies can lack these fields. The verdict lists any omissions in `missing_evidence`.

## Families

Every family name here is a **real CLI**: `claude`, `agy` or `codex`, and `<cli>-b` (the lead's second reviewer under strategy `claude`). The lead's own is its CLI name (`koji-lead cli`), so a Codex lead's review is `codex` and its second reviewer `codex-b`. A one-voice outside slot is named after the provider that answered it, and `cross_review.by` after the provider that answered that cross leg.

- `reviewers` — the families with a slot, in ring order (`claude → claude-b → agy → agy-b → codex → codex-b`).
- `unavailable` — families that were planned but have no slot: every call failed. `outside` means a one-voice walk where no provider answered.
- `yield.<family>` — `raised`: the findings in the verdict that the family raised; `agreed`: those of them that two or more families agreed on. Step 6 prints it ("claude 9 raised, 3 agreed · agy 3, 1 · codex 5, 4").

## Cross-review flags

| Field | Meaning |
|---|---|
| `cross_review_required` | First-pass synthesizer sets `true` when a solo finding (one family raised it) of severity ≥ medium has a checker: the next family in the ring `claude → claude-b → agy → agy-b → codex → codex-b → claude` among `reviewers`. Lows skip ("not a style committee"). With one family there is no checker, so it stays `false`. |
| `cross_review_done`     | `false` after first-pass synthesis; `true` after re-synthesis with `--cross-review-done` (i.e., after Step 4 of `/duet-review` runs). |
| `snapshot_stale`        | `true` only for an embedded (`/duet-impl`) review whose tree moved after Step 1 bound it to a tree object, or could not be captured. Set by `--snapshot-stale`; it forces `REJECT` / exit 1 whatever the findings say, and Step 5 applies nothing. `false` otherwise. |
| `unread_groups`         | The file groups of a big diff (`diff.groups`) that no reviewer read; `[]` otherwise. Set by `--unread`; a group here forces `REJECT` / exit 1, and no cross-review clears it. |

**Hard gate.** `/duet-review` Step 5/6 refuse to run when `cross_review_required && !cross_review_done`. This is the structural fix for the v0.5.3-era "orchestrator skipped Step 4" failure mode — the synthesizer holds the state, the SKILL.md checks the state, the user never sees a stale verdict.

## Verdict semantics

| Verdict | Trigger | Exit code |
|---|---|---|
| `PASS` | No findings of any severity. | 0 |
| `PASS-WITH-NOTES` | No `high`, but medium/low present. | 0 |
| `REJECT` | ≥1 `high` finding agreed by two or more families — the same fingerprint in the first pass, OR a checker's `AGREE-HIGH`. | 1 |
| `CONTESTED` | ≥1 `high` finding still solo after cross-review (or before, if cross-review hasn't run yet). With one family every `high` is solo. | 2 |

`snapshot_stale: true` or a group in `unread_groups` overrides this table: the verdict is `REJECT` (exit 1) — a review of a tree that moved under it, or of a part of the diff, is not a review of the tree that would pass. Exit 64 from `koji-duet-synthesize` is not a verdict: no file was written.

**Cross-review can flip the verdict** in either direction:
- A first-pass solo medium can be promoted to a high-consensus finding (medium → `AGREE-HIGH` → REJECT).
- A first-pass solo high can be resolved to medium-consensus (high → `AGREE-MEDIUM` → PASS-WITH-NOTES).
- A first-pass solo high can be rejected by its checker (`DISAGREE`) and stay solo, keeping the verdict CONTESTED.

## For callers (e.g., /duet-impl)

- `exit_code=0` → proceed to ship.
- `exit_code=1` → block. Surface findings to user. Re-run `/duet-review` after fixes.
- `exit_code=2` → unresolved disagreement. Require explicit user decision before proceeding.

## Auto-apply tracking

- `auto_applied` — fixes the skill applied (silent-rule match OR user picked "Apply"/"Apply+remember…").
- `user_held` — high-consensus findings where the user picked "Hold" in the 4-choice prompt.
- `reported_only` — everything else (medium/low, high-contested findings, non-mechanical fixes).
