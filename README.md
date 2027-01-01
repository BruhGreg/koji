# koji

Repo-local memory layer for AI coding agents. Like a fermentation starter — seed any project with structured session continuity.

AI coding agents forget. Every new chat starts cold — yesterday's decisions, fixes, and gotchas don't survive. koji writes project state into plain markdown in your repo, so the next session (and the next agent) reads it and picks up where you left off.

Ten skills covering session lifecycle, doc-drift tracking, and adversarial cross-model planning/review. Pure bash + markdown, no build step.

## Install

```bash
git clone --depth 1 https://github.com/BruhGreg/koji.git ~/.claude/skills/koji
cd ~/.claude/skills/koji && ./setup
```

The `/duet-*` skills and the memory features need Python 3; on Windows koji also finds `python` or `py -3`. Each skill checks for a new koji version once a day and asks whether to update; the notice links the [release notes](https://github.com/BruhGreg/koji/releases).

For a different installation, export `KOJI_SKILLS` in each lead's environment. Use an absolute path ending in `/skills/koji`, for example `export KOJI_SKILLS="$HOME/Agent Tools/skills/koji"`. Run `"$KOJI_SKILLS/setup"` from that checkout. On Windows, use Git Bash and native Python 3. Run helpers from PowerShell 5.1 through Bash, passing [each argument separately](tests/windows-smoke.sh).

## Quick Start

Start Claude inside the project so it can load the right memory. In an uninitialized parent folder outside Git, `/kick-off` lists immediate child projects and stops before any updates or session writes. Choose a project and start Claude there.

```bash
> /koji-init       # creates .koji/ + TODO.md, asks 2 setup questions
> /kick-off        # start a session (blank context first time)
... work, take notes ...
> /wrap            # writes session log + lessons + handoff, commits
```

Next day:

```bash
> /kick-off        # reads last session + handoff + lessons
... agent already knows yesterday's state, picks up where you left off ...
```

What gets written to your repo:

```
.koji/                       # session docs (committed)
├── agent-session.md
├── AI_HANDOFF.md
├── lessons.md
├── CODEBASE_CONVENTIONS.md
└── sessions/                # archive directory
TODO.md                      # task tracking
```

## Skills

**Session lifecycle**

| Skill | What it does |
|-------|-------------|
| `/koji-init` | Bootstrap: create docs scaffolding and `.koji.yaml` in any project |
| `/kick-off` | Start session: load handoff, lessons, last session. `/kick-off <focus>` for a custom direction |
| `/take-note` | Mid-session: save progress. `/take-note <note>` to skip the inference |
| `/wrap` | End session: update lessons + handoff + session log, archive, commit |
| `/inspect-doc-drift` | Audit docs tagged with `covers:` frontmatter for drift vs the code they describe |

**Duet workflow** — cross-model agent collaboration. The `duet` keyword is required to invoke; casual "let's plan" or "review this" will not trigger these.

| Skill | What it does |
|-------|-------------|
| `/duet-plan` | Multi-round planning dialogue between Claude and the outside voice (agy → codex → claude, never your own family). Locks plan to `$DOCS_PATH/plans/<slug>.md` on consensus. Start from a saved plan to revise it in place. With both outside voices in your duet setup, both critique |
| `/duet-impl` | Walks a locked plan, tracking progress as a task list. Implements each phase; after the foundation, gate-reviews every two to five steps (on the plan's `<!-- gate: NAME -->` markers where they fit) with the reviewer(s) your duet setup picked (both outside voices together when it has both); runs `/duet-review` at the end |
| `/duet-review` | Adversarial code review by model families. Claude + the outside voice (or both outside voices) run in parallel as **background tasks** — keep working while they run — cross-review on disagreement, prompt to apply high-confidence fixes. Scopes `base..HEAD`, staged, or the uncommitted **working tree**. Name issues you already know and accept, and no reviewer reports them again |

All duet skills follow the [agent-autonomy principle](references/agent-autonomy.md): agents resolve technical questions together; users see prompts only for deadlocks and policy choices.

**Triangulate** — user-as-participant cross-model decision.

| Skill | What it does |
|-------|-------------|
| `/triangulate` | Claude + the outside voice (or both outside voices: say "three voices") argue in parallel on one question with web research per voice. You synthesize the call. Optional save to `.koji/plans/` or `.koji/research/`, or update an existing plan — picked conversationally based on what's active in the project |

Different shape from `/duet-*`: where the duet skills converge AI voices to consensus, `/triangulate` keeps **you** as a third reference point and the synthesizer.

**Plan hardening** — autonomous cross-model review of a locked plan (requires gstack and an outside voice: agy, codex or claude).

| Skill | What it does |
|-------|-------------|
| `/plan-triangulate-review` | Drives gstack's `/plan-eng-review` inline over a locked plan; triages each finding and runs a Claude↔outside-voice debate only on the contentious ones (auto-locks on consensus, hard 3-round cap), then one erratum ratifies. Lean by design — not a fan-out. Invocation requires the `triangulate-review` intent (not bare `/triangulate`) |

## Configuration

`.koji.yaml` in your project root. All fields optional.

```yaml
docs_dir: .koji              # where session docs live
template: default            # "default" (full) or "simple" (minimal)
archive:
  strategy: numbered         # "numbered" (archive-NN.md) or "dated" (YYYY-MM/DD-slug.md)
  threshold: 5               # archive when this many sessions exist
  keep: 1                    # keep this many in the active file
agents:                      # tags for session entries
  - Claude
wrap:
  starter_prompt: true       # print a starter prompt for the next session
  commit_gate: auto          # auto = `npm run lint:check` if present | none | "<command>"
  commit_gate_timeout: 1800  # seconds before the commit gate times out (positive int)
gate_checks:                 # /duet-impl runs these at each gate, for the files it changed (one that edits files on every run stops the review)
  - "*.md => none"           # PATTERN => COMMAND; `*` also matches /, `none` needs no check
  - "web/* => npm test --prefix web"   # a file that no rule covers runs every command
```

Global preferences (`commit_strategy` — `together` | `split` | `amend-if-same-session` —, `duet_setup` — the last duet setup you picked —, `outside_order` — which CLI is the outside voice, and in what order: `agy,codex,claude` (default), `codex,agy`, `agy`, `codex` or `claude` —, `auto_update` — `true` updates without asking —, `keepawake` — `off` and koji never keeps the machine awake —, and `session_instructions` — text `/kick-off` follows for the whole session, such as a reply style) live in `~/.config/koji/config.yaml`. Set one with `koji-config set <key> "<value>"`.

## Notable features

**Review and recovery.** Set each provider's model, effort, and timeouts (single passes and angles), the effort of one of the lead's angles, or a final review by the two outside voices only, in [reviewer options](references/reviewer-backend.md#reviewer-options); say "this run only" to keep your saved setup. In a `/duet-impl` run you can ask for other gate or final reviewers; the gates change when the open attempt is over. Use [separate worktrees](duet-impl/references/parallel-slices.md) for independent tasks, or to build the next segment while a gate is under review. Each gate names the files that a review fix and such a slice both changed. If they conflict, `koji-slices land --3way` leaves conflict marks for you. From the original checkout, run `bin/koji-run-record progress "$RUN_DIR"` to see activity. `resume` prints the next verified step and stops if state is stale. A finished `/duet-impl` run can go on, also in another session, while its folders are there and the lead and the branch are the same, unless it ended as BLOCKED. A reviewer that still works at its deadline gets more time, at most twice the deadline. When `/duet-review` gets a diff above 300 KB, each family reads it in groups of files, one reviewer for each, whatever its fan-out. A group that no one read makes the verdict REJECT.

**Session choices.** Use `guide.md#setup` to load a section and `<!-- pin -->` to keep a startup entry. Wrap suggests companion tests and links its cleanup report. To compare an existing pre-push check with wrap, run `bin/koji-checks pre-push 'your test command'`. This records timing and preserves the command's exit status. It installs no hooks.

**Lessons in a fixed budget.** `/kick-off` prints up to ten of the newest lessons in full, then one line for each older one that fits, in at most 24,576 bytes. The agent opens the older lessons that matter for this session. If selection fails, you get a warning and a bounded excerpt. Put new `YYYY-MM-DD — [tag1,tag2] — …` entries below the preamble, before older lessons.

**Load on Kick-Off.** List documents in `## Load on Kick-Off` in `agent-session.md`. `/kick-off` checks their size before it reads them and warns above `budget_warn_tokens` (default 24,000). `/wrap` keeps the list short: it adds what the next session needs in full, removes what it does not, and reports each change, the new total and how to undo it. One or two active plans load automatically, so listing them adds zero bytes. With three or more active plans, the list controls which plans load at startup. See [kick-off](kick-off/SKILL.md).

**Doc drift detection.** Tag any doc with `covers:` frontmatter listing the code paths it describes. `/kick-off` warns when covered paths have drifted past a commit threshold since the doc was last edited. `/inspect-doc-drift` audits the whole repo. Deterministic — no LLM needed.

**Wrap without prompts.** `/wrap` runs end-to-end with no prompts: the changes to `## Load on Kick-Off` apply (it prints them, the total and how to undo them), and the commit goes in with its message printed, never waited on. The one question it ever asks is how to commit (one commit, or code then docs), once per machine; the answer is saved. `wrap.commit_gate` runs your commit gate before `/wrap` commits — `auto` picks `npm run lint:check` when `package.json` has one; a failing gate never commits silently, and a missing gate is skipped, never fatal. `commit_strategy: amend-if-same-session` folds a docs-only wrap into your own unpushed same-session commit (`git commit --amend --trailer`, subject preserved) instead of trailing it with a `docs(koji)` commit.

**Memory that travels.** Say "move memory into the repo" at `/kick-off`, or answer yes in `/koji-init`. koji then keeps the project's memory notes in the koji docs folder (`.koji/memory/`), committed with the docs. On each machine, `/kick-off` points Claude Code's auto memory there, and an agent in another harness reads the index at kick-off. `/wrap` lists every note the session added or changed, and keeps a note with a secret out of the commit. Duet reviewers get the owner's standing rules, one line per rule note, so they do not ask for what the owner ruled out. Keep memory out of a public repo.

**Duet workflow.** Cross-model agent collaboration that doesn't block the user. `/duet-plan` runs a multi-round Claude↔outside-voice dialogue till consensus, locks the plan. You can add to the topic during the run: no consensus counts until every critic has read your words. `/duet-impl` walks the plan gate-by-gate with a gate review at each (who reviews is your duet setup, below), then audits the cumulative diff against every explicit promise the locked plan made — contract verification distinct from the quality reviews. `/duet-review` does an adversarial pass by two or three model families, with severity-aware cross-review of any medium/high finding only one family raised; a hard gate, a `-PRELIMINARY` verdict suffix, and a caller-side re-check under `/duet-impl` make sure the cross-review pass can't be silently skipped. All three run reviewers as background tasks — you can keep working while they progress; `/duet-impl`'s intermediate gates never block. `/duet-review`'s Claude side scales with the effort you pick (under the default fan-out): at `max` — or an explicit "full review" / "fan out" / "deep review" — it fans out into five angle reviewers (correctness, removed-behavior, cross-file, reuse, altitude) that the main agent consolidates into one finding set, while `xhigh` and `high` run a single holistic pass and "quick" / "save tokens" forces the single pass even at max. An outside voice that you name (both of them, or one alone, as in "codex only") can fan out too ("fan out claude and agy, agy at high"); its angles merge by exact match, never by the main agent, and the setup remembers the fan-out ("default fan-out" resets it).

**Review loops that end.** Every finding names its trigger and how likely it is. A case that needs several rare conditions at once is rated low, so it never starts a fix round. A `/duet-impl` gate fixes once and then reviews only the fix. The final review gets one fix round and one review of the fixes; then an arbiter recommends fix, covered or accept for each open point, and you decide. `/duet-plan` stops blocking on minor points from round 3, opens round 4 with a fresh reader who looks for a simpler root design instead of another patch, and asks you once after round 4. There, or at the limit, you can also lock the plan and let an arbiter rule on the open points.

**Duet setup.** Each duet run starts with one question: how to spend budget. Pick a reviewer strategy — `both` (Claude and the outside voice both review every round and gate; at gates and in the final review they cross-review what they disagree on), `claude-then-codex` (a fresh-context Claude reviews every round and gate, and one outside-voice call confirms each lock or pass), `codex` (the outside voice reviews everything), or `claude` (no outside voice at all — same model family, weaker signal, the quota escape hatch) — plus an effort tier for Claude and for the outside voices (`max` / `xhigh` / `high`), a Claude reviewer model, and one or both outside voices: with both, your two outside voices (agy and codex under Claude Code) review side by side, each as its own reviewer, so their agreement counts as consensus. The pick is remembered, so the next run is one keystroke: reuse or change. Say it in the invocation phrase ("duet impl the oauth plan with both reviewers at max") and there is no question at all. Claude reviewers run at the effort you chose through the `koji-reviewer-*` agents that `setup` installs — always a fresh context, never a fork of the authoring session; the outside voice runs at that effort (agy clamps it to the highest level its model offers, and says so). Quota rule: when every outside voice is out (quota, error, or failure to start) on a review that isn't the final one, koji substitutes a fresh-context Claude reviewer for that review and tries the outside voices again on the next; only the final review waits.

**Codebase fit.** The duet skills hold new code to *this project's* conventions — file structure, naming, idioms, layering — not just correctness. `/duet-plan` records a Codebase Fit Contract in every plan; `/duet-impl` gate reviews and `/duet-review` carry a `codebase-fit` lens. The shared reference is `CODEBASE_CONVENTIONS.md` in your koji docs dir: a hub that *points* (never copies) to the project's own convention docs — `CONTRIBUTING.md`, `AGENTS.md`, `.cursorrules`, a `STYLE.md` — via a `sources:` list, and accumulates a canonical-exemplar index plus a rejected-patterns log from what review actually catches. `/koji-init` scaffolds it for new projects; `/kick-off` backfills it into existing ones.

**Dead-code sweep.** `/duet-review` and `/duet-impl` gate reviewers actively flag code paths the diff makes unreachable — superseded helpers, dead branches, never-called arms — as `deadcode` findings. Carve-outs cover test scaffolding, generated files, and forward-compat / migration-bridge code so additive substrate phases pass cleanly. `/duet-impl`'s end-of-run report also surfaces a code-delta ratio (e.g. `+2310 / −267 (ratio 8.6:1)`) alongside the promise audit — a substrate-vs-refactor meta-signal that pairs with the deadcode findings.

**Triangulation (`/triangulate`).** When you want multi-side debate but YOU should be the synthesizer (not the agents): Claude + the outside voice argue in parallel on one question with web research per voice, present their positions, and you weigh and decide. Optional save to `.koji/plans/` or `.koji/research/`, or append a synthesis section to an existing plan — picked conversationally based on what's active in the project. For *autonomous* per-finding hardening of a locked plan, that loop is now its own skill — **`/plan-triangulate-review`** (below); lone `/triangulate` stays a pure one-question engine.

**Plan hardening (`/plan-triangulate-review`).** Autonomous, lean cross-model hardening of a *locked* plan. Drives gstack's `/plan-eng-review` inline; per finding it triages — refute or record most by reading the source, debate only the genuinely contentious ones (Claude↔outside voice, auto-lock on consensus, hard 3-round cap). One end-of-run erratum ratifies the decisions, cross-model concessions, and anything still split. Invocation requires the `triangulate-review` intent (not bare `/triangulate`); requires gstack and an outside voice (agy, codex or claude). The reference run hardened a locked ADR in 4 model calls — a triage loop, not a fan-out.

**Walk-away sessions.** `/duet-plan`, `/duet-impl`, and `/plan-triangulate-review` keep the machine awake (`caffeinate` / `systemd-inhibit` / Windows `SetThreadExecutionState`) while their background AI dispatches run, then release it at the end, so you can start a long run and step away. A computer already set to never sleep is left alone. (Lone `/triangulate` is interactive — it hands you each decision — so it skips keep-awake, like `/duet-review`.) Opt-in only (never plain `/kick-off`); each run holds its own, so a crashed run never cuts a later one short, and ownership-safe — a keep-awake you started yourself is never touched. `/duet-impl` is unattended-safe by design: intermediate gates never freeze by default. A default gate that can't clear after its retries becomes a recorded deferral in `deferred-findings.md` — all surfaced at once on your return — and the walk continues, rather than blocking on a modal prompt. When a plan author explicitly marks a critical gate `<!-- gate: NAME blocking -->`, unresolved HIGHs stop that gate instead of deferring (attended asks once — grant an extra retry via `koji-loop grant`, override & defer, or stop `BLOCKED`; unattended writes `BLOCKED`, skips Step 3, and exits cleanly through Steps 4 & 6). Say "unattended" when you start `/duet-impl` or `/duet-plan` (or later, during `/duet-plan`), and the run asks nothing: `/duet-impl` runs one more reviewed fix round for the arbiter's fix rulings and lists its convention proposals at the end, `/duet-plan` locks its last plan with the open critiques when the rounds end without consensus, and each says so in the result. And an outside-voice quota reply or start failure is never misread as "zero findings → pass": gates before the last substitute a fresh-context Claude reviewer and keep walking, and only the final `/duet-review` gate backs off (~15 min) and resumes within the provider's quota window — a depleted quota slows the walk, it never banks a silent false review. Each `/duet-impl` run writes a structured `run-record.json` (recording lead, effort, setup source, prior authoring-family exclusions for cross-lead resume, separate gate vs final tuples via `duet-setup.final`, gate test receipts checked at PASS, immutable `verdict-history/` snapshots pinned to tree/diff hashes, and backend-aware promise audits with staleness checks), journals completed outside-voice walks for zero-call `--replay` recovery, and keeps both run and embedded review records plus lead notes in `.koji/runs/` (git-ignored) until provably landed on the default branch — `/wrap` lists ready-to-retire runs and `koji-run-keep prune --apply` deletes them safely.

**Any lead: Claude Code, Codex or agy.** The skills run from Codex and agy too (`setup` links them into `~/.agents/skills`, which both read). Run files and records name who did what. The one rule holds: the outside voice is a different model family from the lead. Under Codex the outside voices are agy and claude; an agy lead names its model once (`koji-lead set gemini`). Tool equivalents: [references/agent-leads.md](references/agent-leads.md).

**Leftovers cleaned.** Each run notes what exists when it starts. At the end koji removes the run folder and the paths the lead marked as made by the run — only in temp folders, git-ignored files and Xcode DerivedData, and never a path that is open or belongs to another run. New items it was not told about stay and are named with their sizes. `/wrap` sweeps even when its commit fails, and koji deletes its own agy and codex review sessions after a usable reply.

**Outside voice: agy first, codex second, claude third.** The second model in every cross-model skill is never the lead's family. Each CLI serves one family (agy Gemini, codex GPT, claude Claude) and never the lead's own CLI, so the pair for "both" follows your lead: Claude Code gets agy + codex, Codex gets agy + claude, agy on Gemini gets codex + claude. The Claude CLI voice runs read-only (plus web search), single, with no saved session. koji asks agy (Google Antigravity CLI) first, then codex, then claude: when one gives no usable answer — quota, error, timeout, an empty reply, or a reply in the wrong shape — the same prompt goes to the next, and the run record names the one that answered. With both outside voices in the duet setup, koji asks the two that qualify in parallel instead, each as its own reviewer. Change the order with `koji-config set outside_order codex,agy`. agy runs on your Gemini model — a GPT model, or a model of the lead's family, is refused — at the highest effort it offers up to your pick. **By default agy only reads files**: when a review needs a shell command, codex answers instead. One global setting, `koji-config set agy_bypass yes`, lets agy run shell tools in bypass mode — inside koji's wrapper only, your own agy settings untouched — behind deny rules that block most writes and side effects (not shell redirects or `$(...)`); a `/duet-impl` gate still refuses to pass when repo files changed. It is off by default because a review can contain untrusted text, such as a PR diff or a web page. A prompt over about 160 KB reaches agy as a file it reads, because agy cuts longer prompts sent inline; codex gets the same handover above 1,048,576 characters, the most it accepts. koji reads codex's events, not its transcript, so a review that merely mentions quotas or a 429 is never mistaken for a quota. A `/duet-impl` gate passes only on the tree it reviewed: if the tree moved during the review, the gate reviews again, and the final review fails closed. Memory notes in the docs folder stay out of that tree and out of every review diff. Every call runs under a deadline inside one wrapper, on every machine — including a stock macOS with no `coreutils`. Nothing a review spawns outlives it. The failure modes are separated so none of them can read as a clean review: a session that is *itself* running under codex or an agy agent stops the run outright (Reviewer A cannot be the outside voice's own model); a dispatch block that loses a variable or builds an empty prompt is reported as a broken block and never quietly degraded into a substitute reviewer; and a genuine environment failure — a full temp dir, a hung CLI — degrades the way a reviewer failure always has, with the banner that says so. koji also warns on the codex CLI versions with known stdin deadlocks, since stdin is how it feeds every prompt.

**Plans + research working docs.** `.koji/plans/` (decided work, ready to implement) and `.koji/research/` (investigation findings, pending validation). Research files are topic-addressable — new findings accumulate into existing topic-files (`## Decisions` newest-first) rather than spawning parallel session-named files. Lightweight YAML frontmatter (`status:` field, kind-aware: pending/in-progress/completed/archived for plans, unvalidated/validated/archived for research). Plans or research docs can declare `pending-checks:` (e.g. device or manual checks) that block `completed`/`validated` until cleared with `koji-plans-research --clear-check <path> <id>`. `/kick-off` shows each active file's status and recorded next step. A plan that is built and passed, and waits only for such checks, is one line there: it is loaded only when `## Load on Kick-Off` names it. `/duet-impl` marks finished plans complete. When a later session fixes what a rejected run left open, `koji-final after` records the commits in the plan. A built plan that you revise becomes `pending` again, with a dated erratum, and only the walks and checks that the change touches lose their pass. Use `koji-plans-research --set-next-step <path> "<text>"` to record an action. `/wrap` checks recorded steps against session work. If a touched plan has no step, it can suggest one without editing the plan. Working documents are exempt from drift checks.

## Deeper docs

The README is intentionally short. SKILL.md files have the details:
- [`kick-off/SKILL.md`](kick-off/SKILL.md), [`wrap/SKILL.md`](wrap/SKILL.md), [`take-note/SKILL.md`](take-note/SKILL.md), [`koji-init/SKILL.md`](koji-init/SKILL.md), [`inspect-doc-drift/SKILL.md`](inspect-doc-drift/SKILL.md)
- [`duet-plan/SKILL.md`](duet-plan/SKILL.md), [`duet-impl/SKILL.md`](duet-impl/SKILL.md), [`duet-review/SKILL.md`](duet-review/SKILL.md)
- [`triangulate/SKILL.md`](triangulate/SKILL.md) — Claude + the outside voice + you = 3 reference points on one decision
- [`plan-triangulate-review/SKILL.md`](plan-triangulate-review/SKILL.md) — autonomous per-finding hardening of a locked plan (drives `/plan-eng-review` + per-finding debate)
- [`references/agent-autonomy.md`](references/agent-autonomy.md) — shared principle for the duet skills
- [`references/reviewer-backend.md`](references/reviewer-backend.md) — reviewer backend mapping, read-only clause, quota rule
- [`tests/run.sh`](tests/run.sh) — fixture runner for the bash helpers (`tests/run.sh [case]`); not an install gate

## FAQ

**Where do session docs live?** In each project's `.koji/` directory, committed to git. `~/.config/koji/` only stores global preferences.

**Why does `/kick-off` ask about a bypass key?** Older `/koji-init` versions wrote `permissions.defaultMode: bypassPermissions` into `.claude/settings.local.json`. Since Claude Code 2.1.257 that key is inert at project scope, so `/kick-off` offers to remove it, and `/wrap`'s permission hygiene now reads the effective mode from user and managed settings instead. koji never writes `~/.claude/settings.json`.

**Will `/koji-init` overwrite my existing docs?** No. If existing session files are found in `docs/`, koji asks whether to relocate or keep them. Content is preserved.

**Does it conflict with gstack?** No. Different skill names, designed to coexist.

**Does it phone home?** No telemetry, no analytics. All session data stays in your repo.

## Works With

- **Claude Code** (primary target)
- **Codex** and **agy** as the lead ([references/agent-leads.md](references/agent-leads.md))
- Any AI agent that reads markdown skill files

## License

MIT
