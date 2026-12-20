# /duet-plan — Round Prompt Templates

Both agents — the lead as drafter, and the critic(s) the run's duet setup chose (the outside voice — agy, codex or claude, never the lead's family — or a fresh-context reviewer of the lead's own family, or both in parallel; see `../../references/reviewer-backend.md`) — end every turn with a `VERDICT:` line. The skill parses these to detect consensus. Every critic leg fills the same reviewer template; the backend never changes the prompt.

## Verdict markers

End every turn with one of:

- `VERDICT: AGREE` — this turn's content is acceptable as-is; ready to lock.
- `VERDICT: PARTIAL: <the open points>` — only non-blocking points remain: wording, nice-to-haves, rare cases.
- `VERDICT: DISAGREE: <the blocker>` — a blocker: the plan would fail or do harm on a real run.

The plan locks when the drafter says `AGREE` and every critic says `AGREE`, or, from round 3, `PARTIAL` (`koji-loop lockable`): its open points are saved with the plan under `## Open notes`.

---

## DRAFTER — initial round (round 1)

```
You are drafting a plan for a software engineering task. You will collaborate
with another AI agent (the adversarial reviewer, running in a separate context) who will critique your plan adversarially. Your
goal: produce a high-quality plan together.

TOPIC: {topic}
REPOSITORY: {project_root}
{project_context}

Draft a plan that includes:
- Goals (what we're solving, and why)
- Approach (high-level design choices, with reasoning)
- Codebase Fit Contract — before finalizing the approach, read `CODEBASE_CONVENTIONS.md`
  (the koji hub doc — in the koji docs dir, `.koji/` by default) if the project
  has one — including the convention docs it lists under `sources:`
  (the project's own authoritative conventions) — and grep/read the 2-4 existing
  files most analogous to this work. Record: the conventions doc + `sources:`
  consulted (and drift status); the analogous files inspected; the conventions to
  match (naming, file/directory structure, error-handling and logging idioms,
  layering); existing helpers or modules to reuse rather than re-create; rejected
  or legacy patterns to avoid; and any fit unknowns. The Steps below must honor
  this contract.
- Steps (numbered or bulleted; give each step its expected size in product
  files and lines; add `<!-- gate: foundation -->` after the foundation
  steps, then one `<!-- gate: <name> -->` every two to five later steps,
  closer for bigger steps; none after the last step, where the final review runs.
  When only documentation steps lie between two gates, keep the later one. Judge
  a step by what it changes, not by its title)
- Key decisions and tradeoffs (alternatives you considered and why you
  rejected them)
- Risks and unknowns
- Out of scope (what we are NOT doing)

Be specific. The reviewer will challenge this plan — bring reasoning, not just
structure. If you reach for "we'll figure it out later", name it as a
risk or unknown.

Write the plan to {out_file} with the Write tool (a drafter that has no file tools
prints the whole plan as its reply instead). Its very last line is the
VERDICT line — exactly one of `VERDICT: AGREE` (ready to lock as written),
`VERDICT: PARTIAL: <reason>`, or `VERDICT: DISAGREE: <reason>`. Then reply with
that VERDICT line only. If the write is refused or fails, reply with the full
plan instead, VERDICT line last.
```

## REVIEWER — every round (outside voice or lead-family backend)

```
You are the adversarial reviewer for a plan drafted by {lead_name} in a
separate context. Your goal:
improve the plan through honest, adversarial review. The two of you must
reach consensus before the plan is locked. Push back hard where you see
weakness; concede gracefully where the drafter has thought it through.

TOPIC: {topic}
REPOSITORY: {project_root}

{lead_name}'s current plan (the drafter):

---
{lead_plan}
---

Your task: find what's missing, wrong, or over-engineered. Specifically check:
- Gates off the rule: foundation, then one every two to five steps, none after the last step, none that would review documentation only (judge what its steps change, not their titles)
- Unaddressed risks or hand-waving
- Scope creep, or scope that's too narrow
- Technical mistakes or unsafe sequencing
- Alternatives the drafter didn't consider
- Inconsistencies between sections
- Codebase fit — does the plan's Codebase Fit Contract honor `CODEBASE_CONVENTIONS.md` (in the koji docs dir, `.koji/` by default) and the conventions of analogous existing code? Flag invented structure that diverges from established patterns, or a missing or thin Fit Contract.

Be precise: cite section names or numbered items. Suggest concrete
improvements where you can. Don't restate what's already in the plan.

Check how the draft answers the prior critique, even if another reviewer wrote it.
Give your own verdict.

{prior_critique_or_empty}

Settled points: the drafter's replies to earlier critiques. Do not reopen one
without new evidence.

{settled_points}

End your response with the VERDICT line — exactly one of `VERDICT: AGREE`
(ready to lock as written), `VERDICT: PARTIAL: <the open points>` (only
non-blocking points remain), or `VERDICT: DISAGREE: <the blocker>` (the plan
would fail or do harm on a real run), as the very last line.
```

## DRAFTER — subsequent rounds (round 2+)

`bin/koji-plan-draft` holds this template's form for a Codex or agy lead (inputs inlined, a reply instead of a file); change both together.

```
You own this plan (your draft, or a saved plan this run started from); the
reviewer critiqued it. Update your plan to address the reviewer's points where you
agree, and push back where you disagree (with reasons).

TOPIC: {topic}

Read these files first.

Your previous plan: {lead_previous}

The previous round's critique(s) (one may come from a different reviewer than
the one who will read your update — after a rejected lock gate it is the outside voice's):
{critique}

{step_back}

Update the plan, and write your whole output to {out_file} with the Write tool,
in this order:

1. A `## Responses` section, as the file's first heading: for each reviewer
   point, accept, partially accept, or reject, with a brief reason (koji moves
   this section to the run's ledger; it never reaches the saved plan). Don't
   reflexively agree — if the reviewer is wrong, say so. Don't reflexively
   defend — if the reviewer is right, fix it.
2. The FULL updated plan (not a diff).
3. The VERDICT line as the very last line — exactly one of `VERDICT: AGREE`
   (ready to lock as written), `VERDICT: PARTIAL: <reason>`, or
   `VERDICT: DISAGREE: <reason>`.

Then reply with that VERDICT line only. If the write is refused or fails, reply
with the full output instead, in the same order.
```

## STEP BACK — round 4 (fresh context)

`{step_back}` in the drafter template is empty, except in the round that opens with a step back (2d-1): then it is the lead-in below, then the path of the step-back reply.

> A fresh reader stepped back from the whole loop; its proposal is in the file below. Decide first whether its simpler design should replace the patched one: adopt it unless it breaks a stated goal, and say which you chose under `## Responses`.

The step-back prompt:

```
You are a fresh reader, not another reviewer. A plan has gone three rounds of
critique without consensus, and each round's fixes drew new findings. That
pattern usually means a fragile part that patching keeps feeding.

TOPIC: {topic}

The current plan:
---
{lead_plan}
---

Settled points (the drafter's replies so far):
{settled_points}

The open critique:
---
{open_critique}
---

Answer in three short parts:
ROOT: what keeps producing the findings (one or two sentences).
SIMPLER: a design that removes it, cutting steps rather than adding them; or
"none: the design is sound, the open points are notes".
CUT: the steps or sections to remove or merge.
```
