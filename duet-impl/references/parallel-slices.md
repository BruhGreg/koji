# Parallel slices within a gate

Use this only when workers can own disjoint paths. Keep shared files, external paths, plan updates and the gate review with the lead. Pause edits to the lead checkout until collection.

From the lead checkout, run `"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-slices start api ui`. Replace the example names with unique lowercase names. Use the printed absolute paths in order, including after a shell restart. Stop if the command fails.

Each detached worktree starts with the lead's working files, including earlier gates and non-ignored untracked files. Working files take precedence over staged versions. The lead's HEAD and index stay in place. Keep symlink changes with the lead. Workers can use existing links within the checkout.

Slices omit local Claude settings, configured private notes and every folder marked by `memory/MEMORY.md`, even when tracked or left behind after a move. A new snapshot has no parent. Worktrees still share Git objects and refs. The folder of a submodule is empty in a slice: work inside a submodule stays with the lead, and `land` refuses a slice that holds some. Use the single checkout for sparse checkouts, work that depends on excluded files or history, or when the workers must not have access to the repository's history.

Give each worker its own absolute checkout path and allowed repo-relative paths. Run commands and tests there, with separate build outputs. Workers must leave edits uncommitted, avoid shared Git settings and report all edits and test results. Wait for every worker to finish. Check each `git -C "$SLICE" status --short --ignored` against its report.

From the original lead checkout, inspect each slice for scope: a missing edit, an unexpected file, or an overlap with another slice. Inspect every slice before the first `land`: `patch` refuses once the lead has moved.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-slices patch "<slice path>" | git apply --stat
```

Then land them one at a time.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-slices land "<slice path>"
```

`land` merges the slice into the lead's working files, also when the lead has moved. It applies all of it or nothing, and names the files that both sides changed when they conflict. It never touches the lead's index. Then it removes the worktree, unless that would lose something; it says what.

Run the gate's tests and review on the combined lead checkout. Report the group path to the owner. Keep it outside scratch cleanup, including after failures. Only `land` and `drop` remove a worktree, after their own checks. Never force removal.

## Build ahead

Use this to build the next segment while the reviewers of a gate still work. The lead checkout must stay the tree under review, so the next segment gets its own worktree. Do it only when the next segment does not depend on what the review may change.

After 2c has started the legs, run this from the lead checkout. One name is enough. It prints one absolute path per name and records them in the run folder.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-slices ahead "$RUN_DIR" "$gate_id" <name>
```

The rules above for workers also hold here: edit and test only in that path, and leave the edits uncommitted. When the gate has passed or is deferred, its fixes are in the lead checkout. Start the next segment's 2b as usual, then land each slice from the lead checkout:

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-slices land "<slice path>"
```

Here `land` also refuses while the gate is open or the run is blocked. On a conflict, `land --3way "<slice path>"` leaves conflict marks in the lead. Resolve them, then run `land` again to close the slice. Review the landed code with that segment's gate, as if you had written it in the lead checkout.

Step 3 stops while a slice is open, and Step 6 keeps the run folder. Only the owner may give a slice up: `koji-slices drop "<slice path>"` closes its record and keeps its patch.

A new run never takes over the slices of an earlier one. Step 1 names them when it resumes at a gate. Read such a worktree before you write the same step again, and bring over by hand what is still right.
