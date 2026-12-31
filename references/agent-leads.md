# koji under a Codex or agy lead

koji's skills are written for Claude Code. Under Codex or agy they run the same way; only the tools differ. The lead's legs, files and records carry its own CLI name (`koji-lead cli`: claude, codex or agy), and a "fresh reviewer" of the lead is a fresh call of **your own CLI**. The outside voice is always a different family from yours.

## Who leads

`"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead` decides: Codex is GPT; Claude Code is Claude; agy can serve Gemini, Claude or GPT, so **an agy lead declares its model once per conversation**: `koji-lead set <your model id>` (or `gemini` / `claude` / `gpt`). Until then every outside dispatch stops with exit 78. A shell driven over ssh, with no harness marker, takes `KOJI_LEAD_FAMILY=<family>`.

Who can be your outside voice:

Each CLI serves one family as an outside voice (agy = Gemini, codex = GPT, claude = Claude), never the lead's CLI or the lead's family. `both` is the two CLIs that qualify, when both are installed.

| lead | outside voices | two voices (`both`) |
|---|---|---|
| Claude Code | agy, codex | yes |
| Codex (GPT) | agy, claude | yes |
| agy (Gemini) | codex, claude | yes |
| agy (Claude) | codex | no — one voice |
| agy (GPT) | claude | no — one voice |

## Tool equivalents

- **A step that prints a `call` line for your own voice** (`/duet-plan`, `/triangulate`, `/plan-triangulate-review`, and `/duet-impl` with `critic=…`) makes that call itself, through `koji-lead-exec`: run the printed command. The next point is for the lines that name an effort and a prompt file.
- **Agent tool** (a reviewer, an angle, a cross-review or a consult, often `run_in_background`) → run the same prompt through `koji-lead-exec`, as a background job, and keep its exit status. When the Agent prompt is `Read <file>`, send that file itself: a CLI reviewer cannot read outside the repo. One block starts every job of the step, then runs `wait`:
  ```bash
  OUTS=()
  for CALL in "<effort> <prompt file>" "<effort> <prompt file>"; do   # one for each lead call, never an outside call
    EFFORT="${CALL%% *}"; PROMPT_FILE="${CALL#* }"; OUT="${PROMPT_FILE%.prompt}.out"; OUTS+=("$OUT")
    ROOT=$(sed -n 's/^root=//p' "${PROMPT_FILE%/*}/scope")   # the project of the run
    rm "$OUT" "$OUT.exit" 2>/dev/null || :   # of an earlier try
    ( "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead-exec 1800 "$EFFORT" "$ROOT" < "$PROMPT_FILE" > "$OUT.$$" 2> "$OUT.err"; echo $? > "$OUT.exit.$$" ) &
  done
  wait
  for OUT in "${OUTS[@]}"; do mv "$OUT.$$" "$OUT" && mv "$OUT.exit.$$" "$OUT.exit"; done   # only here: a job that outlived its shell never replaces a later reply
  ```
  The jobs and the `wait` go in the same shell call, so a Codex lead never ends a call with live children. `<effort>` is the agent's (`koji-reviewer-<effort>` → that effort; `inherit` → `inherit`). **Read `$OUT` only when `$OUT.exit` is 0.** 78 or 79: stop the run, as the skill says for those codes. Any other code: that reviewer is unavailable (a failed leg, never `[]`). The model field of the duet setup (opus/sonnet) does not apply: the job runs your own model.
- **Bash `run_in_background`** → start all the printed calls of the step and `wait` for them in the same shell call. Codex kills a shell call's leftover processes when the call ends, so a later call cannot wait for them. (Tested: Codex held a 75-second call; agy moved a long call to an async task and reported it done.)
- **Skill tool** (`/duet-review` from `/duet-impl`, gstack's `/plan-eng-review`) → open that skill's `SKILL.md` (`~/.claude/skills/<name>/SKILL.md`) and follow it in place, with the same scope and setup.
- **AskUserQuestion** → ask in chat: one question, numbered options, the recommended one first. An unattended run takes the recommended option, as the skill says.
- **Background notifications / TaskOutput** → `wait` for the jobs, then read their files.

## Notes

- **Codex needs network access** for the outside voices (they call their services). Run Codex with network on (a workspace-write sandbox with network access, or full access); the preflight warns when it is off. koji also writes its state dir (`~/.config/koji`: settings, run records, the cleanup registry), which a workspace-write sandbox cannot write: use full access, or add the dir to `sandbox_workspace_write.writable_roots` in `~/.codex/config.toml`. The preflight warns when it cannot write it.
- A review koji starts can never start another: codex reviewers run read-only, with no network and `KOJI_OUTSIDE_DEPTH` set; agy reviewers run without shell tools (with `agy_bypass`, its deny rules still refuse any command given by path).
- **After a model switch in agy, declare again.** koji cannot see agy's model; a declaration lapses after 12 hours, and the preflight shows the declared model at every run.
- koji takes Codex to be GPT. A Codex routed to another provider's model is not supported: koji cannot see the model there.
- `setup` links the skills into `~/.agents/skills` (Codex 0.177+ and agy 1.5.16+ read it).
