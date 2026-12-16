#!/usr/bin/env bash
# A fresh shell knows only the exported install root. There is no default install.
test_other_install() {
  local real="$TMP/another home/skills/koji" sh actual
  export HOME="$TMP/home" KOJI_STATE_DIR="$TMP/state" CODEX_HOME="$TMP/absent"
  mkdir -p "$HOME" "$real" "$TMP/project"
  cp -R "$KOJI"/{VERSION,setup,agents,bin,references,duet-*,triangulate,plan-triangulate-review,kick-off,koji-init,inspect-doc-drift,take-note,wrap} "$real/" || { _fail "copy install"; return; }
  export KOJI_SKILLS="$real"
  "$real/setup" > "$TMP/out" 2>&1 || { _fail "alternate setup: $(cat "$TMP/out")"; return; }
  [ "$real/../kick-off" -ef "$real/kick-off" ] && _ok || _fail "links beside install"
  [ ! -e "$HOME/.claude/skills/koji" ] && _ok || _fail "no default install"
  printf '#!/bin/sh\n: > "$HOME/update-called"\n' > "$real/bin/koji-update-check"
  awk '/^```/ { if (block) exit; if ($0 == "```bash") block=1; next } block' \
    "$real/kick-off/SKILL.md" > "$TMP/kickoff"
  for sh in bash zsh; do
    command -v "$sh" >/dev/null || continue
    rm -f "$HOME/update-called"
    (cd "$TMP/project" && "$sh" "$TMP/kickoff") > "$TMP/out" 2>&1
    assert_exit 0 $? "$sh preamble"
    assert_file_contains "Project: project" "$TMP/out" "$sh actual skill"
    [ -e "$HOME/update-called" ] && _ok || _fail "$sh preamble missed alternate root"
    actual=$(cd "$TMP/project" && "$sh" -c 'source "$1/bin/koji-source" koji-detect && printf "%s" "$KOJI_SKILLS"' _ "$KOJI")
    assert_eq "$real" "$actual" "$sh override takes precedence over location"
  done
  KOJI_SKILLS=relative "$real/bin/koji-detect" > "$TMP/out" 2>&1
  assert_exit 2 $? "relative override"
  KOJI_SKILLS="$KOJI" "$real/setup" > "$TMP/out" 2>&1
  assert_exit 1 $? "setup refuses an unrelated checkout"
}

test_skill_commands_do_not_require_a_fixed_root() {
  local bad
  bad=$(grep -lF '~/.claude/skills/koji/' "$KOJI"/*/SKILL.md || :)
  assert_eq "" "$bad" 'all ten skills use the selected install'
}
