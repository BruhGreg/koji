# koji under a Codex or agy lead

koji's skills are written for Claude Code. Under Codex or agy they run the same way; only the tools differ. In the skills, **Claude means the lead — you**, and a "fresh Claude reviewer" means a fresh reviewer of **your own model family**. The outside voice is always a different family from yours.

## Who leads

`~/.claude/skills/koji/bin/koji-lead` decides: Codex is GPT; Claude Code is Claude; agy can serve Gemini, Claude or GPT, so **an agy lead declares its model once per conversation**: `koji-lead set <your model id>` (or `gemini` / `claude` / `gpt`). Until then every outside dispatch stops with exit 78. A shell driven over ssh, with no harness marker, takes `KOJI_LEAD_FAMILY=<family>`.

Who can be your outside voice:

| lead | outside voice | two voices (`both`) |
|---|---|---|
| Claude | agy (Gemini), codex (GPT) | yes |
| Codex (GPT) | agy, with a Gemini or Claude model | no — one voice |
| agy (Gemini) | codex; agy only with a Claude model (its default, or `KOJI_AGY_MODEL`) | no — one voice |
| agy (Claude) | codex; agy with a Gemini model | no — one voice |

## Tool equivalents

- **Agent tool** (a reviewer, an angle, a cross-review or a consult, often `run_in_background`) → run the same prompt through `koji-lead-exec`, as a background job, and keep its exit status:
  ```bash
  ( ~/.claude/skills/koji/bin/koji-lead-exec 1800 <effort> "$PROJECT_ROOT" < "$PROMPT_FILE" > "$OUT" 2> "$OUT.err"; echo $? > "$OUT.exit" ) &
  ```
  `<effort>` is the agent's (`koji-reviewer-<effort>` → that effort; `inherit` → `inherit`). Start all of a step's jobs, then `wait`. **Read `$OUT` only when `$OUT.exit` is 0.** 78 or 79: stop the run, as the skill says for those codes. Any other code: that reviewer is unavailable (a failed leg, never `[]`). The model field of the duet setup (opus/sonnet) does not apply: the job runs your own model.
- **Skill tool** (`/duet-review` from `/duet-impl`, gstack's `/plan-eng-review`) → open that skill's `SKILL.md` (`~/.claude/skills/<name>/SKILL.md`) and follow it in place, with the same scope and setup.
- **AskUserQuestion** → ask in chat: one question, numbered options, the recommended one first. An unattended run takes the recommended option, as the skill says.
- **Background notifications / TaskOutput** → `wait` for the jobs, then read their files.

## Notes

- **Codex needs network access** for the outside voice (agy and codex call their services). Run Codex with network on (a workspace-write sandbox with network access, or full access); the preflight warns when it is off.
- A review koji starts can never start another: codex reviewers run read-only, with no network and `KOJI_OUTSIDE_DEPTH` set; agy reviewers run without shell tools (with `agy_bypass`, its deny rules still refuse any command given by path).
- **After a model switch in agy, declare again.** koji cannot see agy's model; a declaration lapses after 12 hours, and the preflight shows the declared model at every run.
- koji takes Codex to be GPT. A Codex routed to another provider's model is not supported: koji cannot see the model there.
- `setup` links the skills into `~/.codex/skills` and `~/.gemini/config/skills`.
