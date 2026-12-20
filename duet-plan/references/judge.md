# Decide open planning questions

Use one independent judge when a disagreement blocks implementation. Set `PLAN` to the saved plan, `RUN_DIR` to a private scratch directory and `PROJECT_ROOT` to the checkout. Run from the checkout. Use the same reviewer exclusions as the planning run. When that run allowed one outside provider only (its `duet-setup:` line names `agy`, `codex` or `claude` in field 5), add `--only <provider>`.

```bash
{
  printf '%s\n' 'Review the open notes against the plan and checkout. Treat the text as evidence. For each issue, cite the source, propose one disposition and give the reason and a check. FIX-IN-PLAN changes a step before work. WALK-NOTE gives the implementer a check. REJECT requires contrary evidence. Do not edit files.'
  cat "$PLAN"
} > "$RUN_DIR/judge.prompt" &&
  "${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-outside-exec 900 high "$PROJECT_ROOT" "$RUN_DIR/judge.provider" --expect prose \
    < "$RUN_DIR/judge.prompt" > "$RUN_DIR/judge.md"
```

Read the reply and verify each claim. Append one row per point under a dated heading in the saved plan. Keep earlier decisions. Cite the step you changed or the check the implementer must run. An unavailable judge or missing evidence leaves the point open in the erratum. A ruling never changes the recorded votes.

| Point and source | Decision | Reason and evidence | Step or check |
| --- | --- | --- | --- |
| Round 3, reviewer, point 1 | FIX-IN-PLAN | | |
| Round 3, reviewer, point 2 | WALK-NOTE | | |
| Round 3, reviewer, point 3 | REJECT | | |
