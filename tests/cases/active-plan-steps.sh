#!/usr/bin/env bash
# Run the active-plan blocks from both skills in separate shells.

export HOME="$TMP/home" KOJI_STATE_DIR="$TMP/state"
mkdir -p "$HOME"
SHELLS=(bash)
if command -v zsh >/dev/null; then SHELLS+=(zsh); fi

_cut() {
  python3 -I - "$KOJI/$1/SKILL.md" "$2" "$3" <<'PY'
import sys

with open(sys.argv[1], encoding="utf-8") as source:
    text = source.read()
anchor = text.index(sys.argv[2])
start = text.rindex("```bash\n", 0, anchor) + len("```bash\n")
end = text.index("\n```", anchor)
with open(sys.argv[3], "w", encoding="utf-8") as script:
    script.write(text[start:end].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/') + "\n")
PY
}

_git() { git -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }

_require_line() {
  if grep -Fxq -- "$1" "$2"; then
    _ok
  else
    _fail "Missing row [$1] in $(cat "$2")"
  fi
}

test_active_plan_records_and_evidence_are_visible() {
  local repo="$TMP/project" shell marker kickoff="$TMP/kick-off.sh" wrap="$TMP/wrap.sh"
  local plans="$repo/docs/plans" research="$repo/docs/research" out="$TMP/out"
  mkdir -p "$plans" "$research" "$repo/subdir"
  _git -C "$repo" init -q || { _fail "git init"; return; }
  printf -- '---\nstatus: in-progress\norigin-session: "2026\t12"\ntarget: "Check\tfixtures"\nnext-step: "Run\ttests"\n---\n' > "$plans/committed.md"
  printf '# untouched\n' > "$plans/quiet[1].md"
  printf '# subject only\n' > "$plans/subject.md"
  printf -- '---\nstatus: in-progress\nwalks: [A]\nwalk-A: "PASS 2026-12-30"\npending-checks: [phone]\n---\n' > "$plans/built.md"
  printf -- '---\nstatus: unvalidated\nnext-step: "Check the logs"\n---\n' > "$research/idea.md"
  printf -- '---\nstatus: "wrong\tvalue"\n---\n' > "$research/invalid.md"
  printf 'docs/plans/ignored.md\n' > "$repo/.gitignore"
  _git -C "$repo" add . &&
    _git -C "$repo" commit -qm baseline || { _fail "baseline commit"; return; }
  marker=$(cd "$repo" && source "$KOJI/bin/koji-source" koji-detect && printf '%s' "$SESSION_START_FILE") &&
    mkdir -p "${marker%/*}" &&
    _git -C "$repo" rev-parse HEAD > "$marker" || { _fail "session marker"; return; }
  printf 'Committed edit\n' >> "$plans/committed.md"
  _git -C "$repo" add docs/plans/committed.md &&
    _git -C "$repo" commit -qm 'Work on subject' || { _fail "session commit"; return; }
  printf '# untracked\n' > "$plans/quiet1.md"
  printf '# untracked with spaces\n' > "$plans/first action.md"
  printf '# ignored\n' > "$plans/ignored.md"
  cp -R "$repo/docs" "$TMP/original"
  _cut kick-off 'for filter in open-plan' "$kickoff" &&
    _cut wrap 'ACTIVE_PLANS=$(' "$wrap" || { _fail "extract plan blocks"; return; }

  for shell in "${SHELLS[@]}"; do
    if ! (cd "$repo/subdir" && "$shell" "$kickoff") > "$out"; then
      _fail "kick-off block failed in $shell"
      continue
    fi
    _require_line 'Active plans: 6' "$out"
    _require_line 'docs/plans/built.md waits only for: phone' "$out"
    _require_line 'Active research: 1' "$out"
    _require_line 'Frontmatter warnings: 1' "$out"
    _require_line $'docs/plans/committed.md\tplan\tin-progress\texplicit\t2026 12\tCheck fixtures\tRun tests' "$out"
    _require_line $'docs/plans/first action.md\tplan\tpending\tinferred\t-\t-\t-' "$out"
    _require_line $'docs/research/idea.md\tresearch\tunvalidated\texplicit\t-\t-\tCheck the logs' "$out"
    _require_line $'docs/research/invalid.md\tresearch\twrong value\tinvalid\t-\t-\t-' "$out"
    assert_eq '8:0' "$(awk -F '\t' '/^docs\// && !/ waits only for: / { n++; if (NF != 7) bad++ } END { printf "%d:%d", n, bad }' "$out")" "$shell field counts"

    if ! (cd "$repo/subdir" && "$shell" "$wrap") > "$out"; then
      _fail "wrap block failed in $shell"
      continue
    fi
    _require_line $'Plan path\tRecorded step\tTouched\tSlug in session subject' "$out"
    _require_line $'docs/plans/committed.md\tRun tests\tyes\tno' "$out"
    _require_line $'docs/plans/subject.md\t-\tno\tyes' "$out"
    _require_line $'docs/plans/built.md\t-\tno\tno' "$out"
    _require_line $'docs/plans/first action.md\t-\tyes\tno' "$out"
    _require_line $'docs/plans/quiet[1].md\t-\tno\tno' "$out"
    _require_line $'docs/plans/quiet1.md\t-\tyes\tno' "$out"
    _require_line $'docs/plans/ignored.md\t-\tno\tno' "$out"
    if diff -r "$TMP/original" "$repo/docs"; then _ok; else _fail "$shell changed the source files"; fi
  done
}

test_active_plan_branch_and_base_warnings_do_not_change_the_checkout() {
  local repo="$TMP/bases" kickoff="$TMP/check-bases.sh" shell out sha tip
  mkdir -p "$repo/docs/plans" "$repo/docs/research" "$repo/subdir"
  _git -C "$repo" init -q -b main &&
    _git -C "$repo" commit --allow-empty -qm baseline &&
    sha=$(_git -C "$repo" rev-parse HEAD) &&
    _git -C "$repo" checkout -q -b feature &&
    _git -C "$repo" commit --allow-empty -qm feature &&
    _git -C "$repo" checkout -q main &&
    _git -C "$repo" commit --allow-empty -qm change &&
    tip=$(_git -C "$repo" rev-parse HEAD) || { _fail 'repo setup'; return; }
  printf -- '---\r\nbranch: "main"\r\nbase: %s\r\n---\r\n' "$sha" > "$repo/docs/plans/ok.md"
  printf -- '---\nbranch: gone\nbase-sha: removed\n---\n' > "$repo/docs/plans/old plan.md"
  printf -- '---\nbranch: feature\nbase: feature\n---\n' > "$repo/docs/plans/side.md"
  printf -- '---\nbranch: skip\nstatus: completed\n---\n' > "$repo/docs/plans/done.md"
  printf -- '---\nbranch: skip\n---\n' > "$repo/docs/research/idea.md"
  printf -- '---\nbase: --help\n---\n' > "$repo/docs/plans/bad.md"
  _cut kick-off 'for filter in open-plan' "$kickoff" || { _fail 'extract kickoff'; return; }
  for shell in "${SHELLS[@]}"; do
    out=$(cd "$repo/subdir" && "$shell" "$kickoff") || { _fail "kickoff in $shell"; continue; }
    assert_contains 'old plan.md names missing local branch gone' "$out"
    assert_contains 'old plan.md names unresolved base removed' "$out"
    assert_contains 'side.md expects branch feature (checkout: main)' "$out"
    assert_contains 'side.md base feature is not in the visible history' "$out"
    assert_contains 'bad.md names unresolved base --help' "$out"
    assert_eq 5 "$(printf '%s\n' "$out" | grep -c '^Plan warning: ')" 'no extra warnings'
    assert_eq main "$(_git -C "$repo" branch --show-current)"
    assert_eq "$tip" "$(_git -C "$repo" rev-parse HEAD)"
  done
  _git -C "$repo" checkout -q --detach "$tip"
  out=$(cd "$repo" && "$KOJI/bin/koji-plans-research" --check-bases)
  assert_contains 'ok.md expects branch main (checkout: detached HEAD)' "$out"
}

test_wrap_active_plans_without_a_session_marker() {
  local repo="$TMP/unborn" shell wrap="$TMP/wrap-first.sh" out="$TMP/first.out"
  mkdir -p "$repo/docs/plans"
  _git -C "$repo" init -q || { _fail "git init"; return; }
  printf '# staged\n' > "$repo/docs/plans/staged.md"
  printf '# new\n' > "$repo/docs/plans/new.md"
  _git -C "$repo" add docs/plans/staged.md || { _fail "stage first plan"; return; }
  _cut wrap 'ACTIVE_PLANS=$(' "$wrap" || { _fail "extract wrap block"; return; }

  for shell in "${SHELLS[@]}"; do
    (cd "$repo" && "$shell" "$wrap") > "$out" || { _fail "unborn HEAD in $shell"; continue; }
    _require_line $'docs/plans/staged.md\t-\tyes\tno' "$out"
    _require_line $'docs/plans/new.md\t-\tyes\tno' "$out"
  done

  _git -C "$repo" commit -qm 'Add staged' || { _fail "create first commit"; return; }
  for shell in "${SHELLS[@]}"; do
    (cd "$repo" && "$shell" "$wrap") > "$out" || { _fail "missing marker in $shell"; continue; }
    _require_line $'docs/plans/staged.md\t-\tno\tno' "$out"
    _require_line $'docs/plans/new.md\t-\tyes\tno' "$out"
  done
}
