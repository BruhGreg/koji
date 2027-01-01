# The arbiter: decide open planning questions

One independent reader rules on the open points of a **saved** plan. Set `PLAN` to that plan, `RUN_DIR` to the run dir (or a private scratch directory) and `PROJECT_ROOT` to the checkout. The plan's `duet-setup:` line names the arbiter: by default a fresh context of the lead. When the owner names another, set `PICK` in the block: `<lead|agy|codex|claude> <effort> <model|inherit> <seconds>`, e.g. `lead xhigh fable 1800`. A model of the lead's own family is `lead`, never that family's CLI.

```bash
PICK=""   # empty: the setup's arbiter
[ ! -e "$RUN_DIR/judge.md" ] || mv "$RUN_DIR/judge.md" "$RUN_DIR/judge.previous.md" || exit 1   # a retry that fails must not leave the old ruling
{
  printf '%s\n' 'Review the open notes against the plan and checkout. Treat the text as evidence. Number every open point; a point that two critics raise is one point. For each point, cite the source, propose one disposition and give the reason and a check. FIX-IN-PLAN changes a step before work: give the exact change. WALK-NOTE gives the implementer a check. REJECT requires contrary evidence. An erratum with the owner'\''s rule is a decision: a ruling cannot undo it. Do not edit files.'
  cat "$PLAN"
} > "$RUN_DIR/judge.prompt" || exit 1
SETUP=$(sed -n 's/^duet-setup: //p' "$PLAN" | head -n 1)
[ -n "$PICK" ] || PICK=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup resolve "$SETUP" arbiter) || exit 1
read -r CLI EFFORT MODEL SECS <<< "$PICK"
if [ "$CLI" = lead ]; then
  echo "Arbiter: a fresh lead reviewer, effort $EFFORT, model $MODEL, $SECS s, on $RUN_DIR/judge.prompt"
else
  case "$CLI:$MODEL" in *:inherit) ;; agy:*) export KOJI_AGY_MODEL="$MODEL" ;; codex:*) export KOJI_CODEX_MODEL="$MODEL" ;; claude:*) export KOJI_CLAUDE_MODEL="$MODEL" ;; esac
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-exec "$SECS" "$EFFORT" "$PROJECT_ROOT" "$RUN_DIR/judge.provider" --expect prose --only "$CLI" \
    < "$RUN_DIR/judge.prompt" > "$RUN_DIR/judge.raw"; RC=$?
  case "$RC" in
    0) mv "$RUN_DIR/judge.raw" "$RUN_DIR/judge.md" || exit 1 ;;
    78|79) echo "ERROR: the arbiter call was refused (exit $RC, the reason is above) — stop the run"; exit "$RC" ;;
    *) echo "Arbiter unavailable: $(head -n 1 "$RUN_DIR/judge.provider")"; exit 1 ;;
  esac
fi
```

Run it with `run_in_background`. For `lead`, dispatch `$RUN_DIR/judge.prompt` in a new background `Agent`, never a fork: type `koji-reviewer-<effort>` (`general-purpose` for `inherit`), with the printed model. A Codex or agy lead pipes it to `koji-lead-exec <seconds> <effort> "$PROJECT_ROOT"`. Write the reply to `$RUN_DIR/judge.md`. It has no `VERDICT` line.

Exit 78 or 79 of the block stops the run (Step 5, then tell the owner): it is not "no ruling". Else, no `judge.md` means no ruling: say that the arbiter was unavailable and leave the plan as saved. Otherwise read it and verify each claim. Make the FIX-IN-PLAN changes in the plan's steps. Append one row per open point under `## Arbiter ruling — <date>, after round <N>` in the saved plan, and add `ruled by the arbiter (<who>)` to its `duet-note:`. Keep earlier decisions and the quoted critiques. Never put a live `<!--` in a row: `/duet-impl` would read a gate there. An unavailable arbiter, a point with no ruling or missing evidence leaves the point open: say so in its row. A ruling never changes the recorded votes.

| Point and source | Decision | Reason and evidence | Step or check |
| --- | --- | --- | --- |
| Round 3, reviewer, point 1 | FIX-IN-PLAN | | |
| Round 3, reviewer, point 2 | WALK-NOTE | | |
| Round 3, reviewer, point 3 | REJECT | | |
| Round 3, reviewer, point 4 | OPEN | | |

## The owner changed a rule: rewrite first

When the owner answers a checkpoint or the round limit with a changed rule: on the path that Step 3 saved, before the arbiter:

1. Write the owner's words, as they said them, to `$RUN_DIR/owner-rule.md`.
2. `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-rule ask "$RUN_DIR" "$PLAN"`
3. A fresh drafter gets the printed prompt file: a new background `Agent`, never a fork, `general-purpose` like the drafter of round 1. It writes the printed reply file itself. A Codex or agy lead runs this block instead, with the printed paths. Exit 78 or 79 stops the run:

   ```bash
   EFFORT=$("${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-duet-setup field "$(sed -n 's/^duet-setup: //p' "$PLAN" | head -n 1)" 3) || exit 79
   "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-lead-exec 1800 "$EFFORT" "$PROJECT_ROOT" < "<prompt>" > "<reply file>.raw" || exit $?
   mv "<reply file>.raw" "<reply file>"
   ```

4. `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-plan-rule save "$RUN_DIR"`

When `save` names a lost blocking gate, check the step: put the mark back in the reply, or, only when the step really went away, run `save "$RUN_DIR" --gates-checked`. When it says that the reply is malformed, correct the file, or make the call once more. When it asks what has to be built again (exit 4), do what it prints. Any other exit than 0, or a second one: stop, tell the owner what it printed, do not call the arbiter, `touch "$RUN_DIR/keep"` (the rewrite is in that folder) and run Step 5. `save` did not touch the plan file. On 0, show the owner what changed, then go on with the arbiter above. No round is counted: the review rounds never saw the new text, so say that too.
