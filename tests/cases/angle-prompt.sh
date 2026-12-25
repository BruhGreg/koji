#!/usr/bin/env bash
# tests/cases/angle-prompt.sh — koji-angle-prompt, the /duet-review first-pass prompts.
#
# The single `outside` prompt must be byte for byte the one /duet-review 2a
# built inline (so the skill can swap the helper in); each angle gets its own
# lens and only that one; Claude legs get the diff by path plus the read-only
# clause, outside legs get it inline.

AP="$KOJI/bin/koji-angle-prompt"

_run_dir() {   # a run dir with a diff (trailing blank lines, a non-UTF-8 byte) and known issues
  rm -rf "$TMP/run"; mkdir -p "$TMP/run"
  printf 'diff --git a/x.py b/x.py\n+print("h\303\251llo")\n+raw \377 byte\n\n\n' > "$TMP/run/diff.patch"
  printf 'KNOWN ISSUES — already known and accepted; do not report them again unless the diff makes one worse:\n- x.py: slow\n\n' > "$TMP/run/known-issues.md"
}

# _2a <shell> — the prompt /duet-review 2a built inline before 0.13.0, from the
# same lines, run in <shell>; written to $TMP/run/codex.prompt.
_2a() {
  cat > "$TMP/2a.sh" <<'SH'
RUN_DIR="$1"; DIFF_FILE="$RUN_DIR/diff.patch"; PROMPT_FILE="$2"
KNOWN=""; [ -s "$RUN_DIR/known-issues.md" ] && KNOWN="$(cat "$RUN_DIR/known-issues.md")

"
CODEX_PROMPT="$(cat "$PROMPT_FILE")

---

Now review the diff below. Output STRICT JSON only — no markdown fences, no preamble, no commentary. If no findings, output [].

${KNOWN}DIFF:
$(cat "$DIFF_FILE")"
PROMPT_TXT="$RUN_DIR/codex.prompt"
printf '%s\n' "$CODEX_PROMPT" > "$PROMPT_TXT"
SH
  "$1" "$TMP/2a.sh" "$TMP/run" "$KOJI/duet-review/references/reviewer-prompt.md"
}

test_outside_single_is_the_2a_prompt_byte_for_byte() {
  local sh known
  for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    for known in yes empty none; do
      _run_dir
      case "$known" in empty) : > "$TMP/run/known-issues.md" ;; none) rm -f "$TMP/run/known-issues.md" ;; esac
      _2a "$sh"
      assert_eq "$TMP/run/outside.prompt" "$("$AP" "$TMP/run" outside single)" "the path is printed"
      if cmp -s "$TMP/run/outside.prompt" "$TMP/run/codex.prompt"; then _ok; else _fail "$sh, known issues $known: not the 2a prompt"; fi
    done
  done
}

test_the_five_lenses_are_parsed_apart() {
  _run_dir
  local n m heads
  for n in 1 2 3 4 5; do
    "$AP" "$TMP/run" agy "$n" >/dev/null
    heads=$(grep -o '^## Angle [0-9]' "$TMP/run/agy-angle-$n.prompt" | paste -sd ',' -)
    assert_eq "## Angle $n" "$heads" "angle $n carries its own lens only"
    assert_file_contains "You are ONE of several parallel reviewers" "$TMP/run/agy-angle-$n.prompt" "angle $n: the shared framing"
    assert_file_not_contains "**Shared framing" "$TMP/run/agy-angle-$n.prompt" "angle $n: the framing's label stays in the doc"
  done
  assert_file_contains "correctness & safety" "$TMP/run/agy-angle-1.prompt"
  assert_file_not_contains "altitude" "$TMP/run/agy-angle-1.prompt" "lens 5 does not leak into lens 1"
  assert_file_contains "Priority categories:** other, codebase-fit" "$TMP/run/agy-angle-5.prompt" "the last lens ends at the end of the file"
  # Order: framing, lens, reviewer prompt, closer, known issues, diff.
  assert_eq "ok" "$(python3 -c 'import sys
t = open(sys.argv[1], encoding="utf-8", errors="replace").read()
o = [t.find(s) for s in ("You are ONE of several", "## Angle 2", "# Adversarial Reviewer Prompt", "Now review the diff below", "- x.py: slow", "DIFF:\n")]
print("ok" if -1 not in o and o == sorted(o) else o)' "$TMP/run/agy-angle-2.prompt")"
}

test_a_file_group_replaces_the_angle() {
  _run_dir
  python3 - "$TMP/run/diff.patch" <<'PY'
import sys
open(sys.argv[1], "w").write("".join("diff --git a/%s b/%s\n--- a/%s\n+++ b/%s\n@@ -0,0 +1 @@\n" % ((n,) * 4) + "+%s\n" % n * 40000 for n in ("one", "two")))
PY
  "$KOJI/bin/koji-diff-groups" "$TMP/run" > /dev/null
  "$AP" "$TMP/run" codex 2 > /dev/null; "$AP" "$TMP/run" claude 1 > /dev/null; "$AP" "$TMP/run" codex single > /dev/null
  local p="$TMP/run/codex-angle-2.prompt"
  assert_file_contains "You have group 2 of 2" "$p"
  assert_file_contains "- one" "$p" "it can open the other group's files"
  assert_file_contains "diff --git a/two b/two" "$p"; assert_file_not_contains "diff --git a/one b/one" "$p"
  assert_file_not_contains "## Angle" "$p" "the full review prompt, no lens"
  assert_file_contains "slow" "$p" "known issues stay"
  assert_file_contains "DIFF FILE PATH: $(cd "$TMP/run" && pwd)/diff.group-1.patch" "$TMP/run/claude-angle-1.prompt"
  assert_file_contains "diff --git a/one b/one" "$TMP/run/codex.prompt"; assert_file_contains "diff --git a/two b/two" "$TMP/run/codex.prompt" "one pass reads it all"
  local rc=0; "$AP" "$TMP/run" codex 3 > "$TMP/o" 2>&1 || rc=$?
  assert_exit 1 "$rc"; assert_file_contains "there is no file group 3" "$TMP/o"
  python3 - "$TMP/run/diff.patch" <<'PY'
import sys
open(sys.argv[1], "w").write("".join("diff --git a/f%s b/f%s\n" % (n, n) + "+%s\n" % ("x" * 99) * 2000 for n in range(1, 13)))
PY
  "$KOJI/bin/koji-diff-groups" "$TMP/run" > /dev/null; "$AP" "$TMP/run" codex 12 > /dev/null
  assert_file_contains "You have group 12 of 12" "$TMP/run/codex-angle-12.prompt"
}

test_claude_legs_get_the_diff_by_path_and_the_read_only_clause() {
  _run_dir
  local leg f path
  path="$(cd "$TMP/run" && pwd)/diff.patch"
  for leg in claude claude-b; do
    for f in "$("$AP" "$TMP/run" "$leg" single)" "$("$AP" "$TMP/run" "$leg" 4)"; do
      assert_file_contains "DIFF FILE PATH: $path" "$f" "$leg: by path"
      assert_file_not_contains 'print("h' "$f" "$leg: the diff is not inlined"
      assert_file_contains "You are a REVIEWER, not an implementer." "$f" "$leg: the read-only clause"
      assert_file_contains "x.py: slow" "$f" "$leg: known issues"
    done
  done
  assert_eq "$TMP/run/claude-b-angle-4.prompt" "$("$AP" "$TMP/run" claude-b 4)"
  assert_eq "You are a REVIEWER" "$(tail -n1 "$TMP/run/claude.prompt" | cut -c1-18)" "the clause comes last"
}

test_outside_legs_get_the_diff_inline_and_no_clause() {
  _run_dir
  local leg f
  for leg in outside agy codex; do
    f="$("$AP" "$TMP/run" "$leg" single)"
    assert_file_contains 'print("h' "$f" "$leg: inline"
    assert_file_not_contains "DIFF FILE PATH" "$f" "$leg"
    assert_file_not_contains "You are a REVIEWER, not an implementer." "$f" "$leg: the adapters add their own guard"
  done
  assert_eq "$TMP/run/codex-angle-3.prompt" "$("$AP" "$TMP/run" codex 3)"
}

# 0.16: a Codex or agy lead's own legs run as CLI calls: they get the diff inline.
test_a_codex_lead_gets_the_diff_inline_for_its_own_legs() {
  _run_dir
  local leg f
  for leg in codex codex-b; do
    f="$(CODEX_THREAD_ID=t1 "$AP" "$TMP/run" "$leg" single)"
    assert_file_contains 'print("h' "$f" "$leg under a Codex lead: inline"
    assert_file_not_contains "DIFF FILE PATH" "$f" "$leg"
    assert_file_not_contains "You are a REVIEWER, not an implementer." "$f" "$leg"
  done
  f="$(CODEX_THREAD_ID=t1 "$AP" "$TMP/run" codex 2)"
  assert_file_contains 'print("h' "$f" "a Codex lead's angle: inline"
  f="$(CODEX_THREAD_ID=t1 "$AP" "$TMP/run" agy single)"
  assert_file_contains 'print("h' "$f" "an outside leg stays inline"
  f="$(ANTIGRAVITY_CONVERSATION_ID=c1 "$AP" "$TMP/run" agy single)"
  assert_file_contains 'print("h' "$f" "an agy lead's own leg: inline"
  RC=0; KOJI_LEAD_FAMILY=bogus "$AP" "$TMP/run" codex single > /dev/null 2>&1 || RC=$?
  assert_exit 1 "$RC" "an unknown lead builds no prompt"
}

test_an_empty_or_missing_diff_writes_nothing() {
  local rc
  rm -rf "$TMP/e"; mkdir -p "$TMP/e"
  rc=0; "$AP" "$TMP/e" outside single >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" "no diff"
  printf '\n\n' > "$TMP/e/diff.patch"
  rc=0; "$AP" "$TMP/e" claude 1 >/dev/null 2>"$TMP/e.err" || rc=$?
  assert_exit 1 "$rc" "a blank diff is a review of nothing"
  assert_file_contains "review of nothing" "$TMP/e.err"
  assert_eq "diff.patch" "$(ls "$TMP/e")" "no prompt file was written"
}

test_usage_errors() {
  _run_dir
  local rc args
  for args in "outside" "gemini single" "agy 0" "agy 01" "agy 1x" "agy all"; do
    rc=0
    # shellcheck disable=SC2086
    "$AP" "$TMP/run" $args >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "[$args]"
  done
  rc=0; "$AP" "$TMP/run" agy 12 >/dev/null 2>"$TMP/u.err" || rc=$?
  assert_exit 1 "$rc" "no lens 12"
  assert_file_contains "lenses: 1, 2, 3, 4, 5" "$TMP/u.err"
}

# A copy of koji whose docs a test can break.
_fake_koji() {
  rm -rf "$TMP/k"; mkdir -p "$TMP/k/bin" "$TMP/k/duet-review/references" "$TMP/k/references"
  cp "$AP" "$KOJI/bin/koji-py" "$KOJI/bin/koji-lead" "$TMP/k/bin/"
  cp "$KOJI/duet-review/references/reviewer-prompt.md" "$KOJI/duet-review/references/claude-angles.md" "$TMP/k/duet-review/references/"
  cp "$KOJI/references/reviewer-backend.md" "$TMP/k/references/"
}

test_a_lens_named_twice_or_a_lost_clause_is_refused() {
  _run_dir; _fake_koji
  local rc
  printf '\n## Angle 2 — a copy\n\nmore\n' >> "$TMP/k/duet-review/references/claude-angles.md"
  rc=0; "$TMP/k/bin/koji-angle-prompt" "$TMP/run" agy 2 >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" "two lens-2 headings"
  rc=0; "$TMP/k/bin/koji-angle-prompt" "$TMP/run" agy 1 >/dev/null 2>&1 || rc=$?
  assert_exit 0 "$rc" "lens 1 is still one block"
  sed -i.bak 's/^### Read-only clause.*/### Something else/' "$TMP/k/references/reviewer-backend.md"
  rc=0; "$TMP/k/bin/koji-angle-prompt" "$TMP/run" claude single >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" "no read-only clause, no Claude prompt"
  rc=0; "$TMP/k/bin/koji-angle-prompt" "$TMP/run" codex single >/dev/null 2>&1 || rc=$?
  assert_exit 0 "$rc" "an outside prompt needs no clause"
  # A heading whose clause was deleted must not borrow the next quote in its section.
  _fake_koji
  sed -i.bak '/^> You are a REVIEWER/d' "$TMP/k/references/reviewer-backend.md"
  rc=0; "$TMP/k/bin/koji-angle-prompt" "$TMP/run" claude-b single >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc" "no clause under its heading"
}

test_crlf_references_build_the_same_prompt() {
  # A Windows checkout with autocrlf turns every reference into CRLF; the
  # prompt must not change, and the diff and known issues keep their bytes.
  _run_dir; _fake_koji
  "$TMP/k/bin/koji-angle-prompt" "$TMP/run" claude 3 > /dev/null || _fail "LF build"
  mv "$TMP/run/claude-angle-3.prompt" "$TMP/lf.prompt"
  local f
  for f in "$TMP"/k/duet-review/references/*.md "$TMP/k/references/reviewer-backend.md"; do
    python3 -c 'import sys; p=sys.argv[1]; b=open(p,"rb").read(); open(p,"wb").write(b.replace(b"\r\n",b"\n").replace(b"\n",b"\r\n"))' "$f"
  done
  local rc=0; "$TMP/k/bin/koji-angle-prompt" "$TMP/run" claude 3 > /dev/null 2>"$TMP/crlf.err" || rc=$?
  assert_exit 0 "$rc" "$(cat "$TMP/crlf.err")"
  cmp -s "$TMP/lf.prompt" "$TMP/run/claude-angle-3.prompt" && _ok || _fail "a CRLF checkout builds the LF prompt"
}

test_rules_follow_known_issues_before_the_diff_and_an_empty_file_changes_nothing() {
  _run_dir
  local leg f
  for leg in outside claude; do
    "$AP" "$TMP/run" "$leg" single >/dev/null; cp "$TMP/run/$leg.prompt" "$TMP/base-$leg"
    : > "$TMP/run/rules.md"; "$AP" "$TMP/run" "$leg" single >/dev/null
    if cmp -s "$TMP/base-$leg" "$TMP/run/$leg.prompt"; then _ok; else _fail "$leg: an empty rules.md changed the prompt"; fi
  done
  printf 'PROJECT RULES (the owner'"'"'s standing rules; a finding that asks for what a rule forbids is a false positive):\n- never add a lockfile\n' > "$TMP/run/rules.md"
  for leg in outside claude; do
    f="$("$AP" "$TMP/run" "$leg" 2)"
    assert_file_contains "- never add a lockfile" "$f" "$leg"
    local k r d
    k=$(grep -n "x.py: slow" "$f" | cut -d: -f1); r=$(grep -n "never add a lockfile" "$f" | cut -d: -f1)
    d=$(grep -n "^DIFF" "$f" | cut -d: -f1)
    if [ "$k" -lt "$r" ] && [ "$r" -lt "$d" ]; then _ok; else _fail "$leg order: known $k rules $r diff $d"; fi
  done
  rm "$TMP/run/known-issues.md"
  f="$("$AP" "$TMP/run" codex single)"
  assert_file_contains "- never add a lockfile" "$f" "rules without known issues"
}
