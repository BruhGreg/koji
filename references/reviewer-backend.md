# Reviewer Backend (duet skills)

Shared by `/duet-plan`, `/duet-impl`, `/duet-review` (and, for the outside-voice section, `/triangulate` and `/plan-triangulate-review`). Choose reviewers, effort, models and fan-out at run start. Koji remembers the setup across projects. This file holds the parts that must not diverge across the skills.

**Families, not roles.** A review step has 1–3 families — the lead's own CLI (`$LEAD_CLI` from `koji-lead cli`: `claude`, `codex` or `agy`), `agy`, `codex` or `claude` (a pinned outside voice, never the lead's CLI), or `$LEAD_CLI-b` (`/duet-review`'s second reviewer of the lead's CLI under strategy `claude`) — each writing its own slot, named by its CLI. Under a Claude Code lead these are `claude` and `claude-b`. The one-voice leg `outside` walks `outside_order` (agy → codex → claude, see "The outside voice") and names its slot after the provider that answered. Strategy tokens (`codex` = outside voice only, `claude-then-codex`), records (`codex-quota-substituted`, `+lock-gate`, `claude+codex-confirm`), `CODEX_*` variables keep `codex` as the outside-voice ROLE, so saved setups and in-flight runs keep working; the provider record says which CLI answered.

## The step scripts

The bash of the five skills lives in step scripts. The lead runs one step at a time, shows its lines and does what it prints: a step says which calls to start, whether something still runs, and what comes next. The judgment stays with the lead and the text of the skill. Every step reads the run folder, so no value has to survive between two shells, and a step that was cut off can run again. A `call` that has a result does not send it again; a step that writes the prompts anew (`prepare`, `refresh`) asks for new replies.

| Script | Steps for |
|---|---|
| `bin/koji-plan` | `/duet-plan`: start, draft, prepare, call, reply, check, retry, advance, save, finish |
| `bin/koji-gate` | `/duet-impl` Steps 1 and 2: the run, and each gate |
| `bin/koji-final` | `/duet-impl` Steps 3 to 6: the final review, its fix round, the kept records, the report |
| `bin/koji-review` | `/duet-review` |
| `bin/koji-triangulate` | `/triangulate` (`koji-triangulate-persist save` keeps the result) |
| `bin/koji-plan-votes` | `/plan-triangulate-review`: the votes |
| `bin/koji-leg` | one outside call for all of them: send it, or replay it, check the reply, name its state |
| `bin/koji-steps` | what the scripts share: the claim on a call, the exits that stop a run |

Each script lists its steps in its first lines. The rules below are what the scripts keep; you need them to choose a setup, to read a record, or to change a script.

## The setup tuple

The six original fields can carry optional reviewer overrides in a seventh field. The format is `STRATEGY|OUTSIDE_EFFORT|CLAUDE_EFFORT|CLAUDE_MODEL|VOICES|FANOUT[|OVERRIDES]`. A 4-field tuple (saved or embedded before 0.13.0) reads as `…|one|auto`.

| Field | Values | Default |
|---|---|---|
| `STRATEGY` | `both` · `claude-then-codex` · `codex` · `claude` | `codex` |
| `OUTSIDE_EFFORT` | `max` · `xhigh` · `high` — default for outside voices. Codex uses `model_reasoning_effort`. agy and Claude CLI use `--effort`. | `xhigh` |
| `CLAUDE_EFFORT` | `max` · `xhigh` · `high` · `inherit` — selects the reviewer agent definition (below) | `xhigh` |
| `CLAUDE_MODEL` | `inherit` · `fable` · `opus` · `sonnet` — the Agent tool's `model` param; `inherit` = omit it | `inherit` |
| `VOICES` | `one` — the order walk · `both` — the two CLIs eligible under the lead (below), each pinned, in parallel (one voice when a CLI is missing) · `agy` / `codex` / `claude` — that provider only, pinned: no other outside provider is ever called | `one` |
| `FANOUT` | `auto` · `none` · families joined by `+`, each with an optional effort (`claude+agy:high`) — see "Fan-out" | `auto` |
| `OVERRIDES` | comma-separated provider, arbiter and angle settings | absent |

### Reviewer options

Field 2 supplies the outside default. `high` asks for less reasoning and uses a 900 s timeout for codex and claude. agy gets 1800 s at `high` too: it can work for longer than 900 s without being stuck. `xhigh` and `max` ask for more reasoning and allow 1800 s. A call that still writes events at its deadline gets more time: until 5 quiet minutes, and at most twice the deadline. Seconds that the owner set (`agy.single`, `agy.2`, `agy.all`) are a hard limit. The record says when a call got more time, when agy's output last changed before a timeout, and how often a reviewer compacted its context (`⚠`): after that, "no findings" can mean that it forgot what it read. agy reports the effort its model actually supports. A timeout bounds one CLI attempt. A native Agent has no wall-clock control.

- `agy=gemini-4-carbon:high` selects a model and effort for this outside provider. Use `codex=inherit:max` to keep the CLI model. Only an explicit model adds `--model` for Codex. Choose a model in that CLI's family (Gemini for agy, GPT for codex, Claude for claude). The native lead uses fields 3 and 4.
- `arbiter=lead` is the default in `/duet-impl`. `arbiter=agy` uses that provider's settings. `arbiter=agy:gemini-4-carbon:high` pins an independent choice, and so does `arbiter=lead:fable:xhigh` (`fable`, `opus` or `sonnet`; only a Claude Code lead can choose the model, under another lead the effort alone applies). Put it on the **gate** setup. Choosing a lead-only strategy resets an inherited outside arbiter to the lead. Name an outside arbiter in the same answer to keep it. The same lead and author exclusions apply. A missing provider gives no ruling. Never switch arbiters on failure.
- `critic=agy:claude-opus-5-5:high` (`/duet-plan`, and the gates of `/duet-impl`) makes agy the lead-family critic, on a full model ID of the lead's own family. Use it with strategy `both` for "agy on Claude as the second critic". It fills the lead's slot and never counts as an outside voice. Without it, or with a model of another family, the critic is the lead's own reviewer. When agy fails, that reviewer takes the call. The final review and `/duet-review` ignore the option.
- `agy.all=xhigh:1200` sets effort and seconds for every outside angle. `agy.2=high:600` overrides angle 2 alone (or file group 2). The order is numbered angle, `.all`, explicit `FANOUT` effort, provider effort, then field 2. `claude.2` applies to the outside Claude CLI. Single passes ignore angle options.
- `agy.single=high:3600` sets effort and seconds for every single pass: a gate, a plan critique, a cross review, a consult, a file group of a leg that does not fan out. It never applies to an angle, to the fan-out's effort, or to an arbiter with its own pin.
- `lead=off` runs the final review with the two outside voices only: the lead's quota is spared, and each voice checks the other. With one voice, or strategy `claude`, the lead reviews too, and the setup line says so. `lead=on` removes it, and so does a new fan-out list that names the lead (`+claude` does not). Gates follow the strategy. `lead.4=high` sets the effort of the lead's own angle 4 (or file group 4), when the lead fans out. It takes no seconds.
- The summary names options that do nothing under this lead: `claude.4` is the outside Claude CLI, so a Claude lead needs `lead.4`.
- `merge` replaces only the keys named in the overlay. `||||||clear` clears the overrides. `resolve <tuple> <agy|codex|claude|arbiter> [single|base|N]` prints `CLI effort model seconds` for a call (`base`: the provider's own effort, without per-pass options). Every fallback candidate resolves its own settings. A model setting alone never changes who reviews or their order.

For a Claude lead with two outside voices, a separate final review and a pinned arbiter, use these two tuples in Step 1.

```text
Gates   codex|max|max|opus|both|none|agy=gemini-4-carbon:high,arbiter=agy:gemini-4-carbon:high
Final   codex|xhigh|max|opus|both|agy:xhigh+codex:xhigh|agy=gemini-4-neon:xhigh
```

The run's copy lives at **`$RUN_DIR/duet-setup`** (one line), and every step reads it from there. The last pick lives globally at `koji-config get duet_setup` (`~/.config/koji/config.yaml`): budget is per user, not per project.

### Helpers

- **`koji-duet-setup`** — the only place tuple syntax is known. `validate <tuple>` (normalized tuple on stdout, exit 1 + reason on stderr), `defaults`, `merge <base> <overlay>` (a non-empty overlay field wins; a 4-field overlay never wipes a saved pair), `summary <tuple>` (one human line: `outside voice only · outside max (agy + codex) · claude xhigh/opus · fan-out claude+agy:high (file groups instead above 300 KB)`), `field <tuple> <1-6>`. Every tuple source — saved pick, embedded phrase, user phrase, dialog answer — passes `validate` before it is written anywhere.
- **`koji-duet-backend <context> "$RUN_DIR/duet-setup"`** — the mapping table (below) and `fanout`. The file is authoritative: missing or invalid → exit 3, nothing on stdout, `run state lost` on stderr. Callers `|| exit 1`. Never default to the outside voice on a lost file — that would silently turn a `both` run into a weaker review. `provider <record>` and `b-provider "$RUN_DIR"` resolve the outside-voice **provider** (see "Provider resolver").
- **`koji-tree-snapshot capture|same <record>` · `stale "$RUN_DIR"`** — binds a review to one git tree object (see "Snapshot integrity"). It stages into a temporary copy of the index, so it never touches your staging or `.git/index.lock`; `/duet-impl`'s gates and its embedded final review use it.
- **`koji-duet-findings-check [--cross|--consult|--arbiter] <file>`** — exit 0 iff the file is a validated array (see "Malformed reply"). In findings mode it also lowers a `likelihood: rare` high or medium to low, in place.

## Resolution order (Step 1 of each duet skill)

1. **Baseline** = `koji-config get duet_setup` if it validates, else `koji-duet-setup defaults`. An invalid saved pick is ignored with one stderr line.
2. **Phrase overlay** — koji reads intent, not flags. Fields the invocation phrase states ("with both reviewers", "outside at max", "claude reviewer on sonnet", "quick gates", "fan out claude and agy") form an overlay with empty unspecified fields; `EFFECTIVE=$(koji-duet-setup merge BASELINE OVERLAY)`. An effort stated once applies to both families unless the phrase splits it. Replace any saved effort or angle settings the owner explicitly changes. A provider named only for an override or arbiter does not select a one-provider run. A pair phrase ("agy and codex", "both outside voices") sets `VOICES=both`. A phrase that names **one provider** ("use codex", "agy only") sets `VOICES` to it: only that outside provider is ever called, and its fan-out entry stays active. "codex first" sets the global `outside_order` (see "The outside voice"); the reply says so. **"This run only" or "do not save"** → `SETUP_RUN_ONLY=1` in the Step 1 block: koji then writes no global setting. "codex first" needs the global order, so say that and ask first. Without a yes, the saved order stays.
3. **Embedded call** — `/duet-impl` names its run folder in the `Skill` invocation phrase (`parent run: <RUN_DIR>`). `koji-review start --parent` reads the tuple there, checks it against the run record, uses it verbatim, never prompts, never saves.
4. **Phrase fixed the strategy, or an unattended run** (`UNATTENDED=1`) → use `EFFECTIVE`; no prompt. Unattended, print `Duet setup: <summary> (not asked)`.
5. **A saved pick existed** → one `AskUserQuestion`, one question: *"Duet setup: `<summary of EFFECTIVE>` — reuse?"* Options **Reuse** / **Change**. The line shows the effective tuple, phrase overlays included (voices and fan-out too), so an explicit field is never silently lost.
6. **No saved pick, or Change** → the dialog below. Answers overlay `EFFECTIVE`.
7. **`AskUserQuestion` not callable** (headless runtime) → `EFFECTIVE`; print `Duet setup: <summary> (no prompt available)`.

Then give the tuple to the skill's `start` step. It validates it, saves it as the last pick (not with `SETUP_RUN_ONLY=1`, and not for an embedded run), adds the depth words of this run (`RUN_FANOUT="+claude"` or `none`, never saved; see "Fan-out"), writes `$RUN_DIR/duet-setup` and prints the summary.

## The dialog

**`/duet-plan` and `/duet-impl`:**

1. *Strategy* (this order): **Both families every time** — most calls, strongest signal; impl gates cross-review what the two disagree on, plan rounds hand the drafter both critiques · **<Lead> reviews, outside voice confirms** — cheap rounds; one outside-voice call gates each lock or pass · **Outside voice only** — the default · **<Lead> only** — no outside voice; same-model caveat. (Tokens: `both`, `claude-then-codex`, `codex`, `claude`.) Which CLI is the outside voice is not a dialog question: it is `outside_order` (agy → codex → claude), printed by the preflight.
2. *Effort, both families*: **max** / **xhigh** / **high**. Accept per-provider effort and model in free text. For `/duet-impl` offer the lead as arbiter or an eligible outside provider, with its own model and effort. Validate the resulting tuple.
3. *Claude reviewer model*: **inherit** / **fable** / **opus** / **sonnet**.
4. Only when two outside voices may serve your lead and both are on PATH (`koji-duet-backend outside-legs --voices both` prints two legs): *Outside voices*: **One (the outside_order walk)** / **Both (your pair: agy and codex under Claude Code, agy and claude under Codex, codex and claude under agy on Gemini)** → `VOICES`; ignored under `claude`.

**Standalone `/duet-review`:** Reviewer A is the lead (absent under `lead=off`) and Reviewer B is the outside voice under every strategy but `claude`, so three of the four strategies are one behaviour there. Its first question is therefore *Reviewer B*: **outside voice (the outside_order walk)** / **both outside voices (your pair)** — only when both are on PATH, in place of question 4 / **<Lead> (same-model, quota escape hatch)**. Choosing the lead's own family sets `STRATEGY=claude`; an outside answer sets `VOICES` (`one` / `both`), **keeps** a saved `both` / `claude-then-codex` strategy as-is (they already mean the outside voice here) and sets `codex` only when the saved strategy was `claude` — a review-time answer never silently erases the strategy a later `/duet-impl` will reuse. Effort and model as above. A saved `both` or `claude-then-codex` pick is shown in the Reuse line as "Reviewer B: outside voice".

**Pair question for the final review.** When both outside voices will review, ask *“Which reviewers should run five angles?”* Offer **None** (one pass each), **Both outside voices**, **Lead only**, or **Custom** (names, models, effort and deadline in seconds for each angle). Explain that five angles cost about five times one review per selected family, and that for a diff above 300 KB one review for each 300 KB replaces them, in every family. Set `FANOUT` and the angle overrides above. Ask with the setup questions when possible. Skip this for `/duet-plan`, an embedded or unattended run, an accepted saved setup or an explicit choice.

**Fan-out.** `auto` means the lead at `max` or a Claude Code lead inheriting session `/effort max`. `none` disables fan-out (a diff above 300 KB is still read by file group). Otherwise join entries like `claude+agy:high` with `+`. `claude` means the lead for compatibility. `claude-cli` means the outside Claude voice. Outside entries apply only to a pinned voice: both, or the one provider named. `koji-duet-backend fanout <setup> <leg>` prints the base effort, `single` or `session`. Depth words change this run only. “All angles” adds `+claude`. “Quick” sets `none`.

## Strategies — what each means per skill

| `STRATEGY` | `/duet-plan` round | `/duet-impl` gate (1..N-1) | `/duet-review` (final) |
|---|---|---|---|
| `codex` | the outside voice critiques | the outside legs review | claude + the outside legs |
| `claude` | a fresh reviewer of your own family critiques; two contexts agreeing is the lock | fresh Claude reviews | claude + claude-b (same-model caveat) |
| `claude-then-codex` | fresh Claude critiques every round; the round that would lock is gated by one outside-voice call in the same round (`+lock-gate` record) | fresh Claude reviews; a clean Claude verdict is confirmed by the outside legs on the same snapshot before the gate passes (`claude+codex-confirm` record) | claude + the outside legs |
| `both` | the outside voice and a fresh Claude critique in parallel; the drafter gets both; lock needs both AGREE | claude and the outside legs in parallel | claude + the outside legs |

**`/duet-plan` under `VOICES=both`.** Under any strategy with an outside voice, every dispatch of it also dispatches the other CLI, pinned with `--only` — the second outside critic, best-effort. Its critique counts when it answered `OK`; then the lock needs its `AGREE` too, and the drafter answers it. A skipped second critic never weakens a guarantee: the main slot still gates every lock. `bin/koji-plan-pair` holds every decision about it.

Plan rounds under `both` do **not** cross-review critic disagreements — the drafter reconciles. Cross-review is a findings-with-fingerprints mechanism (impl gates, final review): each gate and final review is one `koji-duet-synthesize` verdict over its family slots, and each solo high or medium finding is checked once by the next family in the ring `claude → claude-b → agy → agy-b → codex → codex-b → claude` among those that answered (two families: a swap; one: none).

## Mapping table — `koji-duet-backend <context> <setup-file>`

Single source of truth for the three skills; do not re-derive it in a SKILL.md. The leg contexts print **one leg per line**: zsh does not split a variable into words, so read them with `while IFS= read -r LEG`.

| `STRATEGY` | `plan-round` | `gate-legs` | `review-legs` (beside `$LEAD_CLI`) |
|---|---|---|---|
| `codex` | codex | the outside legs | the outside legs |
| `claude` | claude | `$LEAD_CLI` | `$LEAD_CLI-b` |
| `claude-then-codex` | claude | `$LEAD_CLI` (its confirm: `outside-legs`) | the outside legs |
| `both` | both | `$LEAD_CLI` + the outside legs | the outside legs |

The leg subcommands need the lead: when `koji-lead cli` fails they print one stderr line and exit 1. `outside-legs` prints the outside legs: `outside` (`VOICES=one`), the named provider (`VOICES=codex` and so on; not eligible or not on PATH → exit 1, never another provider), or the two CLIs eligible under this lead, in `outside_order` order (`VOICES=both`, both on PATH by `command -v`; else `outside` and one stderr line for the start line, also when the lead has only one eligible CLI); nothing under `claude`. `--voices one|both|agy|codex|claude` replaces the setup file for a phrase (`/triangulate`). `final-legs` prints every leg of the final review: `$LEAD_CLI`, then the `review-legs`; `lead=off` leaves the lead out when two outside voices can run. `plan-round` prints a role. `impl-gate` and `review-b` keep their 0.12 output for skills already running (`/duet-plan` still reads `review-b`); a gate attempt from before 0.13.0 is never merged: the merge sends it to a fresh attempt at 2c.

## The outside voice — agy, then codex, then claude

Three CLIs fill the outside-voice role at the same level: **agy** (Google Antigravity CLI, Gemini), **codex** (OpenAI, GPT) and **claude** (the Claude CLI, Claude). Each serves one family, and never the lead's CLI or the lead's family. The pairs (`both`) per lead: Claude Code → agy + codex; Codex → agy + claude; agy on Gemini → codex + claude; agy on Claude → codex only; agy on GPT → claude only. A lead with one eligible CLI gets one voice and one stderr line saying why.

**The Claude voice** (`bin/koji-claude-exec`) runs read-only tools plus web search, saves no session, reads no memory notes, has hooks off and runs once unless `claude-cli` requests fan-out.

**Order.** `koji-config get outside_order`, default `agy,codex,claude`, read at every dispatch (no state crosses a fresh shell) and printed by `koji-outside-preflight` at every run start. An order phrase ("codex first") sets it — `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-config set outside_order codex,agy`. The reply says so in one line: the order is a global preference, so it also holds for later runs until it is changed. A one-provider phrase ("use codex", "agy only") or a pair phrase ("agy and codex", "both outside voices") sets `VOICES`, not the order. A stray word is ignored with a warning and the valid providers are kept (`codex,gemini` → `codex`; the preflight's own `codex → agy` → `codex agy`); only a value with no valid provider falls back to the default. Phrases that set strategy or effort ("with both reviewers", "outside at max") still map onto the duet tuple; field 2 is the default effort for outside providers.

**One dispatch.** `bin/koji-leg` makes every outside call of the step scripts, with the same line (the arbiters, `bin/koji-arbiter` and `duet-plan/references/judge.md`, use it themselves); only `X` (the stem of the call's files), the kind and the prompt differ:

```bash
"$KB/koji-outside-exec" "$TIMEOUT" "$EFFORT" "$ROOT" "$X.provider" --expect <kind> < "$X.prompt" > "$X.raw" 2> "$X.err"
```

Duet calls pass `--setup "$RUN_DIR/duet-setup"`. A final outside first pass also passes `--angle` (`single` for a leg that does not fan out). `--expect` is the site's output contract: `findings` (gate and review arrays), `cross` (cross-review verdicts), `consult` (consult replies), `arbiter` (pinned rulings), `verdict` (prose ending in a `VERDICT:` line: `/duet-plan` critiques and `/plan-triangulate-review` votes), `prose` (`/triangulate` positions). The wrapper checks each provider's reply with the same helpers the collection site uses. A reply that is empty, in the wrong shape, an error, a quota or a timeout sends the **same prompt** to the next provider — so the call site's own malformed-reply retry runs only when every provider failed, and it re-runs the whole order once. `--leg outside` (the default) is that walk; `--leg agy` or `--leg codex` pins that provider for its family of the pair — no fallback, and the breaker never skips it. A setup that names one provider pins it in the wrapper too, and refuses the walk or another provider (79); only an arbiter is exempt. The consult keeps `--only <provider>`.

**The provider record**, `$X.provider`, is always written. Line 1 is `<agy|codex|claude|none> <effort|-> — <attempt summary>`, plus the model in brackets when the provider names one (`agy xhigh — ok (gemini-4-neon)`; Codex records explicit requests only); the lines after it are notes (the effort clamp, a prompt handed over by file, a codex model reroute, a `⚠` tree change, a provider that is not installed or tried last). Each attempt's raw reply and stderr stay next to it as `$X.provider.<n>.<provider>.out` / `.err`, numbered per dispatch, so a retry never overwrites the reply that explains it; a codex attempt also keeps `.codex.events` (its JSONL events, written as it works) and `.codex.stderr` (its raw stderr). Every collection prints it: `sed 's/^/outside voice: /' "$X.provider"`. A decision — the family of an `outside` slot or a cross leg, the old `--b-backend` — reads it through `koji-duet-backend provider` / `b-provider`, never an inline copy (`koji-selfcheck` forbids `read -r B_BACKEND _`). A display label may read line 1 with `read -r P _ < "$X.provider"` — never `awk '{print $1}'`, which the skill renderer strips to `'{print }'`.

**Provider resolver** — one helper, never an inline copy: `koji-duet-backend provider <record>` for one record (an `outside` slot, a cross leg), `koji-duet-backend b-provider "$RUN_DIR"` for the old `--b-backend`. `provider`: no record at all, an empty one or an unknown token → `none`, with a warning (the pre-0.11 default of `codex` is gone); `claude` is a valid token. `b-provider` under strategy `claude` prints `$LEAD_CLI` — a record that proves no provider is never read as one.

**Exit codes**, beyond 78/79/124/125 below: **75** — a provider ran (or was skipped) but gave no usable reply; **127** — no outside voice is installed, record `none`; **125** also when a skill that codex or agy opens at its start does not answer (a silent disk, a macOS permission prompt): the record names the file, and the next call looks again. All classify as `ERROR`; none is ever `[]`. When every provider failed, the call site gets the LAST attempt's stdout, stderr and exit code, plus one `koji-outside: <p> failed: <reason>` line per attempt when that exit is non-zero (or the site is `prose`, which then exits 75), so an earlier provider's quota still classifies as `QUOTA` and a final review waits instead of degrading. `verdict` and `prose` sites classify a failed reply in `--prose` mode: a short refusal at exit 0 (`Error [429]: …`) is a `quota`, never a shape mismatch, and a prose site never shows it as a position.

**Timeout breaker.** A provider that timed out (124) leaves `.outside-timeout-<provider>` in the record's directory, and every later dispatch of that run **skips** it, with a note. A pinned call (`--leg agy|codex`, `--only`) still runs it — in the pair a skip would drop a whole family — and a usable reply from it clears the file. `/duet-plan` in pair mode gives a timed-out provider one more try per run, in a later round; a second timeout is final for both slots (`koji-plan-pair begin`). When every provider left in the order is skipped, the wrapper exits 124 (record `none - — skipped: …`), so the call site degrades or substitutes at once. What it saves: each attempt has its full deadline (900 or 1800 s, up to twice that while it works), and a final review's quota back-off cycle (`QUOTA_BACKOFF`, 900 s) walks the order again. Only moving the hung provider last was not enough: with the other provider out of quota, every back-off cycle re-ran it for its full deadline.

**Fallback is not substitution.** Moving to the next provider inside one call shows in the record, is never written as `*-substituted`, and never counts toward `QUOTA_MAX_WAITS`. Claude substitution (non-final reviews) and back-off (final reviews) apply only to the wrapper's final state, after every provider in the order was tried.

**Consult ownership.** `/duet-impl`'s consult asks a reviewer to WITHDRAW or RECONFIRM its own HIGHs, so only the families that hold a HIGH may withdraw it: each standing HIGH goes to every family in its `agreed_by` (who raised it, plus a checker that agreed) — an outside family pinned with `--only <family>`, the lead's own by the call that `consult-prompts` prints. It is withdrawn only when its `agreed_by` is not empty and every family in it withdrew it; a family that cannot answer reconfirms — the existing fail-closed rule. When no HIGH is left to ask, the consult is not dispatched at all. A cross leg checks *another* family's findings — `--leg <family>` when that family is a leg of its own (`VOICES=both`, or a named provider), `--leg outside` under `VOICES=one` — with its own record, and `--cross` names the provider that answered.

**agy specifics** (`bin/koji-agy-exec`; measured on agy 1.5.18):

- The prompt goes in as one stream-json message on stdin; `-p "<text>"` is argv-only.
- **Prompt size:** agy cuts one prompt at about 190 KB — the model gets the first part and `<truncated N bytes>`; a 157 KB prompt arrived whole. Above `KOJI_AGY_MAX_PROMPT` (default 160000 UTF-8 bytes of the composed prompt, measured before JSON escaping, which would double CJK text) koji **hands the prompt over as a file**: the caller's whole prompt goes to `koji-agy.XXXXXX/task.md` in the checkout's git directory, agy gets a short prompt that points at it, and the file is removed when the adapter exits. That directory is invisible to `git status`, the tree fingerprint and the snapshot. In a linked worktree or a submodule it is outside the repo folder: koji's allow rule names that one file, and agy 1.6.1 reads it, with bypass on or off. Only when koji cannot write a git directory is agy skipped (exit 75, a note), and the next provider answers. Plain stderr lines carry no byte counts, because the classifier reads them and a size like 164290 must never look like an HTTP 429.
- **Bypass is an explicit, global opt-in:** `koji-config set agy_bypass yes`. Only `yes` counts, and `koji-outside-preflight` and `setup` print the state. It is off by default because a review carries untrusted text — a PR diff, a web page — and the deny rules do not see `$(...)` or redirects.
  - **Off (the default).** No `--dangerously-skip-permissions`. One `--settings` object (agy accepts only one) pins `agentMode: ""` — agy's `default` mode; headless agy otherwise runs `auto`, which approves edits — plus `toolPermission: request-review` and `allowNonWorkspaceAccess: false`, next to the deny list. The guard clause says shell commands and web tools are not available, and asks for the exact reply `KOJI-NEEDS-TOOLS` when the task cannot be done with file reading and search alone. agy then reads files only. That sentinel, or any action that needs approval (which ends the run with an empty reply), is exit 75, and the next provider answers — so `/triangulate`, which asks for web research, gets codex. With three voices agy is pinned and has no next provider, so its own leg can drop out unless `agy_bypass` is on. (Live, without the sentinel, agy answered a web-research prompt with a polite "I cannot complete this task", which a prose site would have shown as a position.) After the run koji checks that agy really stayed read-only: `init.permission_mode` must be `request-review` (it reports the `toolPermission` preset), and every completed tool step must be a tool that cannot change the repository or the machine (`read_file`, `view_file`, `grep_search`, `find_by_name`, `list_dir`, `manage_task`, `finish`, `wait`, `command_status`, `list_permissions`, `list_resources`, `read_resource`; live, a file read reports `read_file`). Otherwise the reply is discarded (75) with a `⚠` note. The second check is what catches a future agy that ignores `agentMode: ""`, allow rules from agy's own permission scopes, and subagents.
  - **Live, bypass off:** a file-reading review answered (exit 0; `permission_mode` `request-review`; the one completed step was `read_file`), and a web-research prompt gave `KOJI-NEEDS-TOOLS` (exit 75, so codex answers). The repository was unchanged.
  - **On.** agy may run shell tools, guarded by the session-only deny rules below and by a task-neutral guard clause that names what is blocked. A deny hit is a tool error the model works around, not a lost reply.
  - **How agy matches a rule** (live-probed on 1.5.18; the CLI docs do not say). Each part of a chain is checked on its own. `command(x y)` matches when the command's first words are exactly `x y`. `command(regex:A B)` matches word by word from the start: each space-separated piece is a whole-word pattern, more words may follow, and a rule never matches in the middle of a command. agy reads the rule text like a shell line: it drops a backslash (`\s` becomes `s`), a quote breaks the rule, and a `>` is dropped — so `.*>.*` matches every command. koji's rules therefore contain no backslash, quote or `>` (`[.]` is a literal dot), and the table test enforces it. The first 0.11.0 list broke all three; in a live test it blocked nothing.
  - **What the rules block:** file-writing tools; file-changing commands; programs run by a path (`./script`, `bin/x`); wrappers (`nohup`, `sudo`, `timeout`, `env`, `xargs` and similar); shells and interpreters, `awk` included; package managers, build and test tools; `curl`, `wget` and other network tools (agy has its own web tools); browser actions; MCP tools; state-changing git, including ref changes (`branch`/`tag` create, delete or move, `reflog expire`, `symbolic-ref`, `notes`, `replace`, `filter-branch`), `git -C`, `-c`, `--git-dir` and `git --no-pager <write>`; and `sed -i`, `sort -o`, `find -delete`/`-exec` at their common flag positions.
  - **Live table, bypass on** (real agy, the exact rule set, a scratch repo). Blocked: `./script.sh`, `bin/tool.sh`, `git branch -D x`, `git branch newbr`, `git tag v9`, `git commit`, `git --no-pager commit`, `git -P commit`, `git --no-pager branch -D y`, `git -C . commit`, `curl -d @f`, `sed -i.bak`, `sed -n -i`, `sort -o`, `awk`, `touch`, `git log && touch`, `find -delete` — HEAD, branches, tags and files unchanged. Ran, as they should: `git log`, `git branch -a`, `git branch --contains`, `git tag -l`, `git status`, `grep -c 'a<b>'`, `sed -n 1,2p`, `find -name`, `sort`, `cat | head`, `git --no-pager log`, `grep -rn`, `ls -la`.
  - **What it does not cover:** shell redirects (`echo x > f`, `>>`, `&>` — a rule cannot see them, so the guard clause asks the model not to write, and they ran in the live table); commands that use `$(...)`, backticks or similar (agy checks those against the whole line only — `echo $(touch f)` ran); flags past the spelled-out positions; and effects outside the repository or in ignored paths, which the snapshot check below cannot see either. It guards against accidents, not an adversary; an OS-level write sandbox is the follow-up.
- **Model rule:** only plain `gemini-<n>…` model ids pass — agy also serves Claude and GPT models, and the outside voice must never be Claude. A failed `/model` lookup skips agy rather than run an unpinned model. `KOJI_AGY_MODEL=<id>` replaces the lookup for one call, under the same rule (a non-Gemini id is exit 75).
- **Effort clamp:** koji's `max|xhigh|high` becomes the highest level the model offers at or below it — or, when it offers none that low, the lowest level above it, never silently the most expensive tier — with a note (`agy runs gemini-4-neon at xhigh — max is not offered by gemini-4-neon`). The effort never fails a run. The lookups read the last JSON object that carries `command`, so an update banner or pretty-printed JSON cannot read as "no model".
- **An empty reply is never a reply:** `SUCCESS` with a blank response (antigravity-cli#650) is exit 75.
- **Quota wording:** agy's own (`RESOURCE_EXHAUSTED`, `exhausted your capacity`, `rate-limit`, 429), read from the result's error and agy's stderr, becomes one `koji-agy-exec: agy quota exhausted: …` line, which the classifier's `quota` marker reads. The match is word-bounded, so a `RateLimiter` stack frame is not a quota; the shared classifier list stays phrase-only, because it also reads review text.

**codex specifics** (`bin/koji-codex-exec`; measured on codex-cli 0.172.0, 2026-12-01):

- **`--json` mode.** In its human mode codex writes a transcript to stderr: a header, the whole prompt echoed, and the full output of every command it runs; no setting turns that off. The classifier reads stderr for quota words, so a failed or wrong-shape reply on any text that mentions quota, rate limits or a 429 read as QUOTA (a final review then waits for hours). So codex runs with `--json -o <file>`: the events go to `.codex.events`, the reply comes from the `-o` file, and the adapter hands on only codex's terminal error text — its `Error: …` lines and each `turn.failed` message. An error codex recovered from (a retried 429) and its stderr tracing never reach the classifier.
- **Model reporting.** Codex `--json` does not report the model. An explicit pin appears as `flagged_model`. `observed_model` stays null. Koji notes any reroute.
- **Prompt size:** codex refuses a prompt over 1,048,576 characters at once, before any model call: `Input exceeds the maximum length of 1048576 characters` (`input_too_large`). It counts characters, not bytes. At or under `KOJI_CODEX_MAX_PROMPT` (default 1,048,576) the prompt goes inline; over it, the body goes to a file in the checkout's git directory (the same handover agy uses, linked worktrees and submodules included) and codex gets the boundary and a pointer. When koji cannot write a git directory there is no handover: exit 75, no call — codex would refuse it inline anyway.

**Snapshot integrity.** A gate passes only on the tree it reviewed. `/duet-impl` binds each gate attempt to a git **tree object**: `koji-tree-snapshot capture` stages everything into a temporary copy of the index (yours, and its lock, are untouched), writes it as a tree and records `<tree> <HEAD>`; the attempt's diff is built from that object. At PASS, `koji-tree-snapshot same` computes the tree the same way and compares. A mismatch — or no record — is not a PASS: print the `⚠`, start a new attempt from a fresh diff, defer at the attempt cap. The PASS snapshot commits the reviewed tree object, never a fresh restage. This holds for every backend, Claude included.

Files marked `assume-unchanged` or `skip-worktree`, like ignored files, are outside the frozen tree, as they are outside `git add -A` — an edit to one during a review is not seen. Clearing the bits in the temporary index would instead leak those hidden local edits into diffs sent to the outside voice. A capture that cannot work at all (an unreadable file, a nested repository with no commit) prints git's reason and fails fast: `/duet-impl` probes once in Step 1, a gate whose capture fails twice dispatches no review (deferral `reviewed tree not recorded`), and Step 3b stops before the final review.

The final review gets the same binding. Started with `--parent`, `/duet-review` captures `review.tree` in Step 1 and diffs from it; before each synthesizer call (Step 3, 4c) `koji-tree-snapshot stale "$RUN_DIR"` compares again. A capture that fails stops the review before any reviewer starts. A moved tree **latches** `snapshot.stale` — it is never cleared — and `koji-duet-synthesize --snapshot-stale` forces `REJECT` with `snapshot_stale: true`; Step 5 applies nothing. `/duet-impl` backs this up from the caller's side: Step 3b freezes `final.tree`, and Step 3b-gate blocks a passing verdict whose tree moved (it catches an embedded review that was not bound). A standalone `/duet-review` does not bind a tree: it prints the `⚠` in its banner (the user may edit during a review); `/duet-plan` only warns. `koji-outside-exec` also fingerprints around every provider's attempt (`koji-tree-fingerprint --state`) and notes a change in the record — a diagnostic, not the guarantee; codex's `-s read-only` stops codex writing, not concurrent work. The check counts untracked files, so it is skipped, with a note, when the record's directory or `TMPDIR` is inside the reviewed tree and not git-ignored (every koji skill keeps its run dir outside any repo).

## The Claude backend — what it is

A **fresh `Agent` context, never a fork**. A fork inherits the author's conversation and therefore the author's blind spots; a fresh subagent with only the prompt in front of it is the closest thing to a second reviewer the same model family can offer.

### Agent definitions and the dispatch rule

Claude reasoning effort is set in an agent definition's frontmatter, not on the Agent call. koji ships three: `agents/koji-reviewer-high.md`, `-xhigh.md`, `-max.md` (`effort: <x>`, no model, no tool restriction). `setup` links them into `~/.claude/agents/` and verifies them; a running session must restart to see new agent types.

**Every Claude *reviewer* Agent call in the three skills** is a literal `Agent` tool call with:

- `subagent_type`: `koji-reviewer-<effort>` — `CLAUDE_EFFORT`, or for a `/duet-review` angle what `koji-duet-backend fanout … claude` prints — unless that is `inherit` or `session`; then `general-purpose`
- `model`: **omitted** when `CLAUDE_MODEL` is `inherit`; otherwise its value (`fable` / `opus` / `sonnet`)
- `run_in_background`: `true`
- `prompt`: the **same filled template the outside voice uses**, or the path of its file (`Read <file>: it is your whole task.`), followed by the read-only clause below (`koji-angle-prompt` writes `/duet-review`'s, clause included)

If the call fails because the agent type is unknown (definitions not installed): print `⚠ koji-reviewer-<x> not installed — run koji setup; falling back to general-purpose (inherit effort)`, `touch "$RUN_DIR/claude-effort-fallback"`, and re-dispatch with `general-purpose`. Reports print `claude <effort>/<model>` from the tuple plus ` (fell back to inherit — agents not installed)` when that file exists.

Applies to: `/duet-plan` 2b Claude critic; `/duet-impl` 2c Claude leg, Claude cross leg, consult leg; `/duet-review` Reviewer A (single and every angle), `claude-b`, every Claude cross leg. **Not** the `/duet-plan` drafter (2a/2d) and **not** the `/duet-impl` promise auditor (3a) — those stay `general-purpose`.

Same-model caveat (printed by `/duet-review` Step 6 and `/duet-impl` Step 6 whenever no outside family answered a review): consensus between two contexts of the lead's family is two independent readings, not two model families. The disagreement signal is weaker, and exact-fingerprint agreement — which feeds `high_consensus`, the auto-apply-eligible bucket — inflates. `claude` is a quota escape hatch, not the recommended default.

### Read-only clause (verbatim — append to every Claude-backend prompt)

> You are a REVIEWER, not an implementer. Read anything you need under the repository, but do NOT modify it: no Edit, no Write, no file creation, no state-mutating `git`, no build/format/fix commands. Editing here would corrupt the diff under review and invalidate the verdict. Your entire output is the review text in the format requested above. Do not open the owner's memory notes (the `memory/` folder in the koji docs dir).

Codex's `-s read-only` is an enforced sandbox; this clause is an instruction, and the reviewer agents hold Edit/Write. So every Claude-backend site also **fingerprints the tree** with `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-tree-fingerprint` before dispatch (written to a `.fp` file next to the slot — each Bash block is a fresh shell) and compares afterwards. A mismatch prints:

> ⚠ working tree changed while a read-only reviewer was in flight (reviewer or concurrent work) — review snapshot may be stale

and adds a note to the run's header. It is deliberately **unattributed**: `/duet-review` lets the user keep working during a review, so movement is not proof the reviewer edited.

## Known issues — one file per run, the same text on every leg

When the user, or the plan under review, names issues as **already known and accepted**, the orchestrator writes them once, at run start, to `$RUN_DIR/known-issues.md`:

```
KNOWN ISSUES — already known and accepted; do not report them again unless the diff makes one worse:
- <file or area>: <the issue, one line>
```

Otherwise it writes no file. **Never list a deferred gate finding** (`/duet-impl`'s `$RUN_DIR/deferred-findings.md`): the final review must re-examine those. Every prompt of the run that reviews or judges findings carries the file verbatim, right before the diff: the first pass on every leg, every cross-review leg, and the gate consult. So every leg reads the same text, and the reviewer prompts say what to do with it. An embedded final review copies its parent's file (`koji-review start --parent`). It never writes a new list.

## Output contracts — identical for every backend

| Skill | The reviewer must emit | Parsed by | Slot file |
|---|---|---|---|
| `/duet-plan` | prose critique ending in `VERDICT: AGREE \| PARTIAL[:…] \| DISAGREE[:…]` | `koji-duet-verdict` | `$RUN_DIR/round-N-critique.md` (+ `round-N-$LEAD_CLI-critique.md` under `both`) |
| `/duet-impl` gate | strict JSON array of findings (`gate-review-prompt.md` schema) | `koji-duet-synthesize --slot`, one verdict per attempt | `$RUN_DIR/findings-<gate>-attempt-<n>-<family>.json` |
| `/duet-review` | strict JSON array of findings (`reviewer-prompt.md` schema) | `koji-duet-synthesize --slot` | `$RUN_DIR/<leg>.json`; an angle `<leg>-angle-N.json` |

**Slot rule.** Each family that answers writes its own slot, named by its CLI (the `outside` leg's by the provider that answered); two families never share a file. `koji-duet-synthesize --slot <family>=<file>`, repeated (a family's angle files merge by exact fingerprint), gives the one verdict, so no reader re-derives who ran. A solo high or medium finding is checked by the next name in the ring `claude → claude-b → agy → agy-b → codex → codex-b → claude` that has a slot. A slot passed but unreadable fails the call (exit 64): a missing slot is not an empty review. `/duet-plan` keeps its slots: `round-N-critique.md` holds the main critique whichever backend wrote it, `round-N-$LEAD_CLI-critique.md` the lead-family one under `both`, and `round-N-backend.txt` says who filled them. Those tokens (`claude`, `codex`, `both:codex-unavailable`…) stay as written; the saved plan's `duet-round-reviewers:` renames them to say who (`claude`→`$LEAD_CLI`, `codex`→`outside`), and `duet-lead:` names the lead. **A slot file exists only when it holds a validated array** — a failed check never leaves a file in the slot.

## Malformed reply — retry once, then fail closed

Every array bound for a slot is checked with `koji-duet-findings-check` (default schema for findings; `--cross` for cross-review verdicts; `--consult` for consult replies). An outside-voice reply (agy, codex or claude — `koji-outside-exec` already checked it against `--expect`) goes through `koji-codex-classify` first: any state other than `OK` → remove the slot (the classifier writes `[]` on `EMPTY`), and the quota rule below applies; on `OK` the extracted array is checked. A Claude reply is extracted from the Agent result and checked directly.

A failed check — no array, not a list, an entry without a valid severity, a verdict outside the label set — is a **malformed reply**: re-dispatch the same call once with the reminder *"Your last response was not a JSON array of the requested shape — re-output ONLY the array, `[]` if none."* (`/duet-plan`: *"…missing the VERDICT line — re-output the same critique with the marker appended."*). A second failure makes that reviewer **unavailable**. Never write `[]` for a reply you could not validate — `[]` means "reviewed, found nothing", and downstream reads it as PASS:

- `/duet-impl` gate → that family is unavailable for the attempt; the verdict comes from the families that answered. With none, a record without `claude` substitutes Claude once (the quota rule below); otherwise the gate records a deferral (`reviewer unavailable — <leg: state>`) and proceeds to the next gate.
- `/duet-review` → that call is left out, never `[]`: a family counts when at least one of its calls validated (the report names the rest: "agy 3/5 angles"), and a family with none is `--unavailable`, which the Step 6 banner names (a fan-out degrades, never hangs).
- `/duet-plan` → the round records `VERDICT: DISAGREE: reviewer returned no VERDICT after retry` (cannot lock) and the run goes to its Deadlock section.

## Exit 78 — a refusal: terminal, and the one failure substitution may NOT cover

koji's premise is that the outside voice is a different model family from Reviewer A, the lead. The lead may be Claude Code, Codex (gpt) or agy (the family it declared with `koji-lead set`); `bin/koji-lead` decides, and `references/agent-leads.md` lists the tool equivalents. `koji-outside-preflight` runs in every outside-voice skill's preamble — for every strategy, `claude` included — and exits **78** when this shell belongs to a review koji itself started (`KOJI_OUTSIDE_DEPTH`), or when an agy lead has not declared its family. The adapters re-check and refuse a voice of the lead's own family (`koji_family_guard`): codex under a Codex lead, an agy model of the lead's family.

78 is **not** a reviewer failure and the quota/error rule below does **not** apply to it. A stand-in reviewer here would be the lead's family grading itself: precisely the two-placeholders-into-a-PASS failure. An undeclared agy lead declares once and runs the preamble again; any other 78 stops the run with *"outside review unavailable: <reason>; no outside process started. Missing coverage."*

A failed Bash block does not halt the agent, so stopping is the agent's job: each skill says so, every step that reads a call passes 78 and 79 on, and `koji-selfcheck` pins both.

`koji-outside-exec` and the adapters re-check and return 78 as well, so a call site that somehow bypassed the preamble still fails closed rather than dispatching.

## Quota / error rule — substitute on non-final reviews, wait on the final one

An outside-voice `QUOTA`, `ERROR` or `TIMEOUT` (from `koji-codex-classify`, on the wrapper's FINAL state — after every provider in `outside_order` was tried) on a **non-final** review is re-run **immediately** by the Claude backend with the same prompt, a visible `⚠`, and the round/gate backend file overwritten with `codex-quota-substituted` / `codex-error-substituted`. Substitution is per-review, not a mode switch: the **next** review tries the whole order again (a 5-hour window may have restored). A lock therefore always carries an outside-voice verdict unless the strategy is `claude`. Each back-off on a final review re-runs the whole order, so a final review waits only when no provider can answer. In the pair, a pinned leg that fails is just that family unavailable when the other outside family answered: no substitution, and no wait unless a file group of a big diff has no outside reader.

| Review | Final? | On outside-voice QUOTA / ERROR / TIMEOUT |
|---|---|---|
| `/duet-plan` ordinary round (`codex`, `claude-then-codex` substituted round) | no | substitute Claude for this round |
| `/duet-plan` ordinary round under `both` | no | the Claude critique fills the slot too; record `both:codex-unavailable`; no second Claude critic. If that round would lock, the existing lock gate fires (record ≠ codex) |
| `/duet-plan` lock gate (the round that would lock) | **yes** | `QUOTA` → back off `QUOTA_BACKOFF` up to `QUOTA_MAX_WAITS`, re-running the same prompt file; cap → the "Deadlock at round limit" prompt with a *wait and retry the lock gate* option. `ERROR`/`TIMEOUT` → the round records `DISAGREE`, no lock. Never substitute. One exception, with both outside voices: when the second critic counted a verdict `koji-loop lockable` refuses on this draft, the round cannot lock anyway, so a `QUOTA` does not wait — it records `DISAGREE` and the next round answers the second critic. |
| `/duet-impl` gate, `codex` | no | substitute Claude for this gate |
| `/duet-impl` gate, `both` | no | the Claude leg is already reviewing: the verdict comes from it alone (`unavailable` names the rest); no cross-review |
| `/duet-impl` gate, `claude-then-codex` confirm step | no | Claude confirming Claude is nothing: record `claude+codex-unavailable`, pass on the Claude verdict alone with a visible `⚠`; Step 6 names the gate |
| `/duet-impl` gate N (embedded `/duet-review`) | **yes** | back off and resume — one cycle for the whole step: sleep once, then re-dispatch every failed outside call; cap → degraded banner |
| standalone `/duet-review` | **yes** | the same |

`/duet-plan`'s outside-voice output is **prose**, so it classifies with `koji-codex-classify … --prose` (OK iff exit 0 and a `VERDICT:` line, checked before any quota-marker scan). Without `--prose` a healthy critique that *discusses* quota is labeled `QUOTA` — this happened in the wild.

## Resume semantics

`$RUN_DIR` layout: `duet-setup` (plus optional `duet-setup.final`, `run-record.json`, and `exclude-families`) plus the per-round / per-gate-attempt backend records. A run dir with no `duet-setup` cannot resume (`koji-duet-backend` exits 3 — run state lost); in a `/duet-impl` run, `koji-run-record gate-setup` with the recorded tuple restores it; a missing backend record means **codex**. `/duet-impl`'s `claude+codex-confirm` record is a durable pending state: re-entering 2c with it runs the outside legs (one voice, or the pair) on the attempt's preserved diff and prompt, never Claude again.

**Walk-level dispatch journaling & `--replay`:** `koji-outside-exec` writes `$RECORD.<n>.<p>.exit` after each attempt and journals the full walk in `$RECORD.dispatch.json` (`walk_done: true` only after the walk completes; a subsequent normal dispatch rotates a completed journal to `$RECORD.dispatch.<ts>.json`). Missing-`.exit` recovery arms try `koji-outside-exec ... --replay` first: on a verified match (identical request digest covering prompt, effort, setup, angle, model overrides, expect, effective pin, lead family, excluded families, base order, and working tree fingerprint, plus live provider eligibility), replay reconstructs stdout, stderr, `$RECORD`, and `$RECORD.meta.json` from the saved attempt files with zero provider CLI calls. Exit `80` (missing/incomplete journal or attempt files) or `81` (digest/tree/eligibility mismatch; leaves `$RECORD` untouched) falls back to a fresh normal dispatch and is never written to `.exit`. `/duet-impl` Step 2c preserves only `*.provider.dispatch.json` and `*.provider.[0-9]*.*` while always clearing derived slots, verdicts, `cross.legs`, `.unavailable`, and `.retried`. `/duet-plan` has no resume feature (`KEEP` only skips Step 5 cleanup).

## What does NOT apply to a Claude backend

- **`koji-codex-classify`** — never run it on Claude output. Its `[…]` grab and its substring quota scan over review text (`quota`, `429`, `rate limit`) would turn a review *about* rate-limiting code into a phantom `QUOTA` and an endless back-off. Extract the array from the `Agent` result and run `koji-duet-findings-check`.
- **`TIMEOUT`, exit 124, `.exit` files** — an `Agent` call has no wall clock here. A never-returning reviewer produces no wake-up of its own; it is declared unavailable when the orchestrator next acts (another notification, or the user's next message) with everything else in — fail closed per the malformed rule, never `[]`.
- **`model_reasoning_effort`** — codex's knob. Claude's effort is the agent definition (`koji-reviewer-<effort>`), plus the parent session's `/effort` under `inherit`.
- **`-s read-only`** — no sandbox; the read-only clause + tree fingerprint are the substitute.
