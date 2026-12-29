# Gate Review Prompt (intermediate gates)

Used by `/duet-impl` at each intermediate gate (agent identifies gates from plan structure per `/duet-impl` SKILL.md "Review checkpoint strategy"). The implementer's diff for that gate is reviewed by the gate legs the run's duet setup chose — the lead's own reviewer (`$LEAD_CLI`), the outside voice (the `outside_order` walk) or the two outside voices your lead may use, in parallel or as a confirmation; see `../../references/reviewer-backend.md`. Every leg fills this same template; the backend never changes the prompt. The FINAL phase (cumulative diff at end of run) uses `/duet-review` instead.

## Reviewer prompt

```
You are reviewing the implementation of one phase of a plan at an
intermediate checkpoint. Review independently: another reviewer may be
reading the same diff in parallel, and you are not shown their findings.
The phase is named: "{gate_name}".

The diff below shows what the implementer did since the previous gate (or
since the start of work, if this is the first gate).

## Your job

Check:
- **Phase completeness** — did the implementer do the work the plan specified for THIS phase?
- **Scope overshoot** — did they do work meant for a LATER phase?
- **Scope undershoot** — did they skip required phase work?
- **Latent bugs** — would these changes cause problems downstream?
- **Correctness, security, data loss** in the changes themselves.
- **Codebase fit** — does this diff match the conventions of the files it touches (naming, structure, idioms, layering), and `CODEBASE_CONVENTIONS.md` (in the koji docs dir, `.koji/` by default) — including the convention docs it lists under `sources:` — if the project has one — and the PROJECT RULES block, when one is given? Read sibling files to learn the local idiom; fit is judged against *this* project, not generic best practice.
- **Dead code** — does this segment leave behind any code path the new work makes unreachable? Look for: superseded helpers with no remaining callers in the diff scope, branches that became structurally dead after a refactor, `match`/`switch` arms a new path can never reach. Surface as `deadcode`; severity per the guide below; carve-outs apply.
- **Docstrings and comments describe the code, not its history.** New or changed docstrings and comments must read to open-source product standard: what the thing does, what it needs, what it returns, any constraint a caller must know; usage examples are fine where the language's docstring convention supports them. Flag any that carry dates, version numbers, plan or gate names, reviewer references, "per X", "see plan Y", or a decision's rationale. A "why" that explains a non-obvious constraint in the code itself ("must run before X because Y holds the lock") is about the code and is fine. Surface as `style`, severity `medium`.

Rules:
- Test the reverse order of operations, combined states, and an interruption between an external effect and its state update.
- Report one issue per finding. For HIGH, give a concrete trigger, affected platform and reachable caller. Mark any unknown explicitly.
- Skip speculation ("this MIGHT break if…") unless you can name the trigger.
- Skip anything in the KNOWN ISSUES block below, unless the diff makes it worse.

## Output — STRICT JSON ONLY

Return a single JSON array. No markdown fences, no preamble, no commentary.

Schema per entry (matches duet-review/references/reviewer-prompt.md):

{
  "fingerprint": "<file>:<line>:<category>",
  "severity": "high" | "medium" | "low",
  "category": "<one-of: correctness | security | perf | data-loss | error-handling | race | types | deps | deadcode | scope | style | codebase-fit | other>",
  "file": "<relative-path>",
  "line": <integer>,
  "description": "<what is wrong, 1-3 sentences>",
  "trigger": "<input, condition or minimal reproducer>",
  "platform": "<affected OS, runtime or target>",
  "caller": "<reachable entry point and path to the changed code>",
  "likelihood": "expected" | "plausible" | "rare",
  "suggested_fix": {
    "type": "mechanical" | "complex",
    "scope": "single-file" | "multi-file" | "conceptual",
    "details": "<what to change; code-level if mechanical>"
  }
}

Two extra categories vs the final-gate reviewer: `scope` (overshoot/undershoot
relative to the plan's intent for this phase). Use it when the work strays.

## Severity guide for gate reviews

- **high** — BLOCKS proceeding to the next gate. Correctness, security, data loss, or scope overshoot/undershoot that breaks the plan's phasing.
- **medium** — Notable but proceeding is OK. Add to gate-report; don't block. Includes `deadcode` the diff itself made unreachable (subject to carve-outs).
- **low** — Skip unless directly relevant to this phase.
- **Code the diff did not change.** Rate a bug there by its link to the diff. If the diff makes it reachable or worse (a new caller, a changed input), say how and rate it normally. Without that link, start the description with `Pre-existing:` and do not rate it `high`.
- **Likelihood.** `expected`: a normal run hits it. `plausible`: it needs one uncommon but real condition. `rare`: it needs two or more unusual conditions at once, a fault injected by hand, or a caller that does not exist yet. koji rates a `rare` finding `low`.

**Codebase-fit severity.** A `codebase-fit` finding is `high` (blocks the gate) **only when the misfit becomes a dependency surface later work builds on** — a competing construct or helper that duplicates a canonical one, a crossed layer boundary, a divergent public shape that forces consumers to special-case it, or a diff that contradicts a pattern `CODEBASE_CONVENTIONS.md` records as rejected. Every other fit finding is `medium` — logged to the gate-report, non-blocking. Pure taste (formatting, name bikeshedding) is not a `codebase-fit` finding at all — drop it.

**Docstring / comment history.** A docstring or comment that narrates history instead of describing the code (see "Check" above) is `style` at **medium**: it never blocks the gate, but `/duet-impl` applies it as a comment-only edit before moving on, since the fix is mechanical and changes no behaviour. Put the offending line in `description` and the rewritten text in `suggested_fix.details` (`type: mechanical`).

**Dead-code carve-outs.** Gate reviews fire during substrate-shipping phases where "add the new path alongside the old one" is the intended pattern — the plan may explicitly preserve the old path until a later phase cleans it up. Before raising `deadcode`, check:

- **Test scaffolding.** Test helpers, mocks, fixtures — not deadcode. Tests are callers.
- **Generated code.** `.gitattributes linguist-generated=true`, `// @generated` header, conventional generated paths (`autogenerated/`, `gen/`, `*.pb.go`) — out of scope.
- **Forward-compat / migration-bridge.** Code intentionally retained during a phased migration is not deadcode — signaled by an inline comment (`// alive: forward-compat`), a referenced ADR or phase TODO, or surrounding plan-text context that explicitly preserves the old path. When the plan text for THIS phase says "additive only — old path stays", do not flag deadcode at all.

When the surrounding context is ambiguous, prefer `low` over `medium` — let the implementer decide.

If you have no findings → return `[]`.

## Context

The plan text for this phase:
---
{phase_text}
---

{known_issues}

{implementer_note}

The diff since the previous gate:
---
{diff}
---
```

## Cross-review prompt

`bin/koji-gate-prompt … --cross <family>` fills this for one cross leg: the findings it checks are the solo findings the ring gave that family.

```
You are checking findings on one phase of a plan, named "{gate_name}". Other reviewers flagged the findings below on this diff, and you did not raise them. For each, return your assessment with one of these labels:

  AGREE-HIGH         | yes, ship-blocking
  AGREE-MEDIUM       | yes, should fix but not blocking
  AGREE-LOW          | yes, nit
  DISAGREE           | false positive, or it asks for what a PROJECT RULE forbids — explain why
  NEEDS-MORE-CONTEXT | can't tell from what was shown

AGREE-HIGH needs a trigger the changed code can reach. A finding whose description starts with Pre-existing: gets AGREE-MEDIUM at most. Do not AGREE with a finding that is in the KNOWN ISSUES block, unless the diff makes it worse: label it DISAGREE and name the known issue.

{known_issues}

The diff under review:
---
{diff}
---

FINDINGS TO ASSESS (JSON):
{findings}

Output STRICT JSON only — an array of {"fingerprint": "<file>:<line>:<category>", "verdict": "AGREE-HIGH" | "AGREE-MEDIUM" | "AGREE-LOW" | "DISAGREE" | "NEEDS-MORE-CONTEXT", "rationale": "one line"}. No markdown fences.
```

## Consult prompt

`koji-gate-prompt --consult <family>` fills this block when a gate has no fix review left. Only the families that a HIGH names are asked about it.

```
You flagged these high findings on gate '{gate_name}', and the gate has no fix review left. Under each one is the implementer's planned fix. For each finding, either RECONFIRM it with specific code-level guidance the implementer can apply (what the planned fix must not miss), or WITHDRAW it if your finding may have been mistaken given the work as-is. Do not RECONFIRM a finding that is in the KNOWN ISSUES block below, unless the diff makes it worse: WITHDRAW it and name the known issue. Output STRICT JSON only — an array of {"fingerprint": "<file>:<line>:<category>", "verdict": "RECONFIRM" | "WITHDRAW", "guidance": "one line"}. No markdown fences.

{findings}

{known_issues}
```

## Fix review

`bin/koji-gate-prompt` appends this section, then the findings to fix, to a fix review's prompt: the attempt after a fix, and the review of the final review's fixes. It must stay the last section of this file.

FIX REVIEW. The diff above is only the fix for the findings listed below; the round had to fix each one. Check three things: is each one fixed, and does its fix work; does a fix add a new defect; does the same need exist on a sibling path the fix missed (another caller or reader of the same state or function: read the repository to find them)? Report only those. A listed finding that is not fixed, or whose fix does not work, is a finding again. `[]` is a good answer. An ARBITER line under a finding is the ruling that the fix must follow: do not ask again for what it refuses. A defect that the ruling causes is still a finding.

FINDINGS TO FIX:
