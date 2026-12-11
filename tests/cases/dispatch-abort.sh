#!/usr/bin/env bash
# tests/cases/dispatch-abort.sh — koji-dispatch-abort.
#
# Its contract is a COMPOSITION contract: not just "does it record and exit",
# but "does a `guard || exec helper` line actually stop the calling block".
# That distinction is the whole point — the first version of this helper was
# called without `exec`, recorded the status correctly, and then let the block
# fall through to the dispatch it existed to prevent. Unit-testing the helper
# alone passed; only a fixture shaped like a real call site catches it.

DA="$KOJI/bin/koji-dispatch-abort"

test_records_the_code_and_exits_with_it() {
  local rc=0
  "$DA" "$TMP/a.exit" 79 "some reason" 2>"$TMP/a.err" || rc=$?
  assert_exit 79 "$rc" "exits with the code it was given"
  assert_eq "79" "$(cat "$TMP/a.exit")" "records the code"
  assert_file_contains "some reason" "$TMP/a.err" "explains why"
}

test_rejects_a_non_numeric_code() {
  local rc=0
  "$DA" "$TMP/b.exit" notanumber "msg" 2>/dev/null || rc=$?
  assert_exit 79 "$rc" "a non-numeric code is itself a caller error"
}

test_rejects_codes_that_would_truncate() {
  # `exit` truncates mod 256, so a code of 256 exits 0 — a guard whose whole job
  # is to fail terminally would report success while the exit FILE said 256.
  local rc=0
  "$DA" "$TMP/t.exit" 256 "msg" 2>/dev/null || rc=$?
  assert_exit 79 "$rc" "256 would have exited 0"
  rc=0; "$DA" "$TMP/t.exit" 0 "msg" 2>/dev/null || rc=$?
  assert_exit 79 "$rc" "0 would read as a clean run"
  rc=0; "$DA" "$TMP/t.exit" 300 "msg" 2>/dev/null || rc=$?
  assert_exit 79 "$rc" "300 would have exited 44"
}

test_requires_its_arguments() {
  local rc=0; "$DA" 2>/dev/null || rc=$?
  assert_ne "0" "$rc" "no arguments"
  rc=0; "$DA" "$TMP/c.exit" 2>/dev/null || rc=$?
  assert_ne "0" "$rc" "no code"
}

test_still_exits_when_the_status_cannot_be_recorded() {
  # Nowhere to write is exactly when a silent success would be worst: the
  # collection site would see no file at all. It must still fail loudly.
  local rc=0
  "$DA" /nonexistent-koji-dir/x.exit 79 "msg" 2>"$TMP/d.err" || rc=$?
  assert_exit 79 "$rc" "unwritable exit file still exits with the code"
  assert_file_contains "could not record status" "$TMP/d.err" "says the record failed"
}

test_exec_form_stops_the_calling_block() {
  # THE load-bearing case. A dispatch block has no `set -e`, so without `exec`
  # the helper exits itself and the block sails on into the dispatch.
  cat > "$TMP/block.sh" <<EOF
#!/usr/bin/env bash
false || exec "$DA" "$TMP/e.exit" 79 "guard tripped"
echo REACHED > "$TMP/after"
EOF
  chmod +x "$TMP/block.sh"
  rm -f "$TMP/after" "$TMP/e.exit"
  local rc=0
  "$TMP/block.sh" 2>/dev/null || rc=$?
  assert_exit 79 "$rc" "the block exits with the terminal code"
  assert_eq "79" "$(cat "$TMP/e.exit")" "the status is recorded"
  if [ -f "$TMP/after" ]; then _fail "the block continued past the guard"; else _ok; fi
}

test_without_exec_the_block_would_continue() {
  # Pins WHY every call site uses `exec`. If this ever stops holding, bash
  # changed under us and the `exec` requirement needs revisiting — but until
  # then this is the trap the call sites are avoiding.
  cat > "$TMP/noexec.sh" <<EOF
#!/usr/bin/env bash
false || "$DA" "$TMP/f.exit" 79 "guard tripped"
echo REACHED > "$TMP/after2"
EOF
  chmod +x "$TMP/noexec.sh"
  rm -f "$TMP/after2"
  "$TMP/noexec.sh" >/dev/null 2>&1
  if [ -f "$TMP/after2" ]; then _ok; else _fail "expected the no-exec form to fall through — the exec requirement may be stale"; fi
}

test_every_skill_call_site_uses_exec() {
  # A guard written without `exec` is a no-op that looks like protection, so
  # check the shipped call sites directly rather than trusting review.
  local bad=0 f
  for f in "$KOJI"/*/SKILL.md; do
    if grep -n 'koji-dispatch-abort' "$f" | grep -qv 'exec ~/.claude/skills/koji/bin/koji-dispatch-abort'; then
      grep -n 'koji-dispatch-abort' "$f" | grep -v 'exec ~/.claude/skills/koji/bin/koji-dispatch-abort' | grep -qv '^\s*#' && bad=1
    fi
  done
  assert_eq "0" "$bad" "every call site invokes the helper with exec"
}

test_every_outside_dispatch_goes_through_the_wrapper() {
  # 0.11.0: a call site that reaches koji-codex-exec directly skips the provider
  # order, the --expect check and the provider record. koji-selfcheck pins the
  # same rule at install time; this keeps it in the release test run too.
  local f s bad=0
  for f in "$KOJI"/*/SKILL.md; do
    if grep -qF 'koji-codex-exec "' "$f"; then echo "  direct codex dispatch: $f" >&2; bad=1; fi
    if grep -qF 'koji-codex-preflight' "$f"; then echo "  retired preflight name: $f" >&2; bad=1; fi
  done
  assert_eq "0" "$bad" "no SKILL.md dispatches codex directly or names the old preflight"
  for s in duet-plan duet-impl duet-review triangulate plan-triangulate-review; do
    assert_file_contains 'koji-outside-exec "$TIMEOUT" "$EFFORT" "$PROJECT_ROOT" "' "$KOJI/$s/SKILL.md" "$s dispatches through koji-outside-exec with a record"
    assert_file_contains 'koji-outside-preflight || exit $?' "$KOJI/$s/SKILL.md" "$s runs the outside preflight"
  done
}

test_selfcheck_fails_on_a_positional_ref_in_any_skill() {
  # The renderer strips `$1`-style refs from SKILL.md; selfcheck scans every
  # skill's bash blocks, indented ones included.
  mkdir -p "$TMP/sc/bin" "$TMP/sc/foo"; cp "$KOJI/bin/koji-selfcheck" "$TMP/sc/bin/"
  printf '# foo\n\n1. Run:\n   ```bash\n   echo "$1"\n   ```\n' > "$TMP/sc/foo/SKILL.md"
  local rc=0; "$TMP/sc/bin/koji-selfcheck" foo >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" "an indented block, in a skill with no markers"
  printf '# foo\n\n```bash\n# a comment may name $1\necho ok\n```\n' > "$TMP/sc/foo/SKILL.md"
  rc=0; "$TMP/sc/bin/koji-selfcheck" foo >/dev/null 2>&1 || rc=$?
  assert_exit 0 "$rc" "a comment line may name one"
}

test_selfcheck_fails_on_a_word_split_zsh_does_not_do() {
  # zsh keeps ${X:+--pin "$X"} as ONE argument and runs `for x in $L` once:
  # the flag and its value arrive glued, the loop sees one item.
  mkdir -p "$TMP/sc/bin" "$TMP/sc/foo"; cp "$KOJI/bin/koji-selfcheck" "$TMP/sc/bin/"
  local rc line
  while IFS= read -r line; do
    printf '# foo\n\n```bash\n%s\n```\n' "$line" > "$TMP/sc/foo/SKILL.md"
    rc=0; "$TMP/sc/bin/koji-selfcheck" foo >"$TMP/sc.out" 2>&1 || rc=$?
    assert_exit 1 "$rc" "flagged: $line"
    assert_file_contains "A WORD SPLIT ZSH DOES NOT DO" "$TMP/sc.out"
  done <<'BAD'
koji-outside-exec 600 max . p ${PIN:+--only "$PIN"} < f
x ${P+--only $P}
for leg in $LEGS; do echo "$leg"; done
if true; then for leg in $LEGS; do :; done; fi
true && for y in ${Y}; do :; done
x ${PIN:+"--only" "$PIN"}
F="--leg $LEG"; koji-outside-exec 600 max . p $F < f
BAD
  while IFS= read -r line; do
    printf '# foo\n\n```bash\n%s\n```\n' "$line" > "$TMP/sc/foo/SKILL.md"
    rc=0; "$TMP/sc/bin/koji-selfcheck" foo >/dev/null 2>&1 || rc=$?
    assert_exit 0 "$rc" "passes: $line"
  done <<'GOOD'
koji-duet-synthesize --out v.json ${STALE:+--snapshot-stale}
x ${X:+--flag=$X}
N="${N:+$N; }more"
for f in "$RUN_DIR"/round-*.json; do :; done
for p in $(koji_outside_order); do :; done
for leg in claude agy codex; do :; done
python3 -c "print(sum(1 for f in json.load(open('x'))))" "$F"
# for leg in $LEGS — a comment
for f in $DIR/*.md; do :; done
koji-gate-prompt "$RUN_DIR" g 1 n   # never ${X:+--x "$X"} here
GOOD
}

test_selfcheck_lints_the_bash_blocks_of_the_references() {
  mkdir -p "$TMP/sc/bin" "$TMP/sc/references" "$TMP/sc/foo"; cp "$KOJI/bin/koji-selfcheck" "$TMP/sc/bin/"
  printf '# foo\n\n```bash\necho ok\n```\n' > "$TMP/sc/foo/SKILL.md"
  printf '# ref\n\n```bash\nfor leg in $LEGS; do :; done\n```\n' > "$TMP/sc/references/r.md"
  local rc=0; "$TMP/sc/bin/koji-selfcheck" >"$TMP/sc.out" 2>&1 || rc=$?
  assert_exit 1 "$rc" "a no-argument run reads references/*.md too"
  assert_file_contains "IN A BASH BLOCK OF references/r.md" "$TMP/sc.out"
}
