# Plan reviews by area

For a large gate, inspect the frozen patch in Step 2c before dispatch. Use the original run directory, gate ID and attempt number.

```bash
"${KOJI_SKILLS:-$HOME/.claude/skills/koji}"/bin/koji-gate-areas "${RUN_DIR:?}/diff-${gate_id:?}-attempt-${attempt:?}.patch" || exit 1
```

The local JSON report gives the patch SHA-256, byte counts by area and the full header and byte count of each file section. It omits the changed lines. Keep the report private. External paths can identify the owner.

1. Group related paths around a change that can be tested on its own. Keep tests with their implementation. Check both ends of a rename. Assign every top-level, quoted, ambiguous and external entry explicitly.
2. For a new plan, schedule independent changes at separate checkpoints. Record shared interfaces and the checks needed at the combined review. For an existing gate, keep its frozen patch intact. Verify that the planned groups cover every section, including repeated paths. Byte counts measure patch size only.
3. If a reviewer refuses, preserve the refusal and report the unreviewed scope. Leave the blocked gate blocked. Do not resubmit rejected content in pieces. An inventory or a partial review cannot authorize a pass. Keep the full final review.
