#!/usr/bin/env bash
# tests/cases/update-check.sh — koji-update-check and koji-upgrade.
# Everything runs against a copied layout and file:// URLs; no real network, no real state.

L="$TMP/koji"
mkdir -p "$L/bin"
cp "$KOJI/bin/koji-update-check" "$KOJI/bin/koji-upgrade" "$L/bin/"
cat > "$L/bin/koji-config" <<'S'
#!/usr/bin/env bash
[ "$1 $2" = "get auto_update" ] && echo "${STUB_AUTO:-}"
exit 0
S
rm -f "$L/bin/koji-upgrade"   # the real one is tested separately; the check gets a stub
cat > "$L/bin/koji-upgrade" <<'S'
#!/usr/bin/env bash
echo "STUB-UPGRADE-RAN"
exit "${STUB_UP_RC:-0}"
S
chmod +x "$L/bin/"*
UC="$L/bin/koji-update-check"
N=0

_new() {   # _new <local> <remote>  -> fresh state dir + remote file
  N=$((N+1)); ST="$TMP/state$N"; REM="$TMP/remote$N"
  printf '%s\n' "$1" > "$L/VERSION"; printf '%s\n' "$2" > "$REM"
  export KOJI_STATE_DIR="$ST" KOJI_REMOTE_VERSION_URL="file://$REM"
  unset STUB_AUTO STUB_UP_RC
}
_run() { OUT="$("$UC" "$@" 2>&1)"; RC=$?; }

test_current_is_silent() {
  _new 0.11.3 0.11.3; _run
  assert_eq "" "$OUT"; assert_exit 0 "$RC"
}
test_newer_remote_asks() {
  _new 0.11.3 0.12.0; _run
  assert_contains "koji v0.12.0 is available (you have v0.11.3). Ask the user:" "$OUT"
  assert_contains "Release notes: https://github.com/BruhGreg/koji/releases" "$OUT" "the installed copy holds no notes"
  assert_eq 1 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "one line"
  assert_exit 0 "$RC"
}
test_local_ahead_silent() {
  _new 0.12.0 0.11.9; _run; assert_eq "" "$OUT"
}
test_numeric_compare() {
  _new 0.11.9 0.11.10; _run; assert_contains "Ask the user" "$OUT" "0.11.10 > 0.11.9"
  _new 0.11.10 0.11.9; _run; assert_eq "" "$OUT" "0.11.9 < 0.11.10"
}
test_html_never_cached() {
  _new 0.11.3 x; printf '<html><body>login 9.9.9</body></html>\n' > "$REM"
  _run
  assert_eq "" "$OUT"; assert_exit 0 "$RC"
  assert_file_contains " FAILED" "$ST/update-check"
  assert_file_not_contains "html" "$ST/update-check"
}
test_cache_ttl_no_refetch() {
  _new 0.11.3 0.12.0; _run
  rm -f "$REM"; _run
  assert_contains "Ask the user" "$OUT" "second call served from cache"
}
test_failed_cached() {
  _new 0.11.3 0.12.0; rm -f "$REM"; _run
  printf '0.12.0\n' > "$REM"; _run
  assert_eq "" "$OUT" "FAILED is cached for 1 h"
}
test_cache_expires() {
  _new 0.11.3 0.12.0
  mkdir -p "$ST"; echo "$(( $(date +%s) - 90000 )) 0.11.3" > "$ST/update-check"
  _run; assert_contains "v0.12.0" "$OUT" "stale cache refetched"
}
test_upgrade_stops_reminder() {
  _new 0.11.3 0.12.0; _run
  assert_contains "Ask the user" "$OUT"
  printf '0.12.0\n' > "$L/VERSION"; _run
  assert_eq "" "$OUT" "cache holds remote only"
}
test_snooze() {
  _new 0.11.3 0.12.0
  _run --snooze; assert_exit 0 "$RC"; assert_ne "" "$OUT"
  _run; assert_eq "" "$OUT" "snoozed"
  _run --notice; assert_eq "" "$OUT" "snoozed in notice mode"
  printf '0.13.0\n' > "$REM"; rm -f "$ST/update-check"; _run
  assert_contains "v0.13.0" "$OUT" "newer remote prints after snooze"
}
test_notice_never_asks_or_upgrades() {
  _new 0.11.3 0.12.0; export STUB_AUTO=true
  _run --notice
  assert_contains "koji v0.12.0 is available (you have v0.11.3); update with /kick-off or" "$OUT"
  assert_contains "Release notes: https://github.com/BruhGreg/koji/releases" "$OUT" "notice mode links them too"
  assert_eq 1 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "one line"
  assert_not_contains "Ask the user" "$OUT"
  assert_not_contains "STUB-UPGRADE-RAN" "$OUT"
}
test_auto_update() {
  _new 0.11.3 0.12.0; export STUB_AUTO=true
  _run; assert_contains "STUB-UPGRADE-RAN" "$OUT"; assert_not_contains "Ask the user" "$OUT"
  export STUB_UP_RC=1; _run; assert_exit 0 "$RC" "failing upgrade still exits 0"
}
test_unreachable_fast() {
  _new 0.11.3 0.12.0; export KOJI_REMOTE_VERSION_URL="http://127.0.0.1:9/VERSION"
  local t0=$SECONDS; _run
  assert_eq "" "$OUT"; assert_exit 0 "$RC"
  [ $((SECONDS - t0)) -lt 4 ] && _ok || _fail "took too long"
}
test_bad_arg() {
  _new 0.11.3 0.12.0; _run --bogus
  assert_contains "usage" "$OUT"; assert_exit 0 "$RC"
}

# --- koji-upgrade ---------------------------------------------------------------
_repo() {   # _repo <name>: bare origin + clone "koji" with real koji-upgrade and stub setup
  local b="$TMP/$1"; rm -rf "$b"; mkdir -p "$b/skills"
  git init -q --bare -b main "$b/origin.git"
  git clone -q "$b/origin.git" "$b/skills/koji" 2>/dev/null
  ( cd "$b/skills/koji" && git checkout -q -b main 2>/dev/null; mkdir bin
    cp "$KOJI/bin/koji-upgrade" "$KOJI/bin/koji-timeout" bin/; echo 0.1.0 > VERSION
    printf '#!/usr/bin/env bash\necho setup-ran\n' > setup; chmod +x setup bin/koji-upgrade
    git add -A; git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q -m init; git push -q origin main 2>/dev/null )
  UPD="$b/skills/koji"; ORG="$b/origin.git"
}
test_upgrade_not_git() {
  local d="$TMP/nogit"; mkdir -p "$d/bin"; cp "$KOJI/bin/koji-upgrade" "$d/bin/"; echo 0.1.0 > "$d/VERSION"
  local out rc=0; out="$("$d/bin/koji-upgrade" 2>&1)" || rc=$?
  assert_exit 1 "$rc"; assert_contains "not a git checkout" "$out"
}
test_upgrade_dirty() {
  _repo dirty; echo x >> "$UPD/VERSION"
  local out rc=0; out="$("$UPD/bin/koji-upgrade" 2>&1)" || rc=$?
  assert_exit 1 "$rc"; assert_contains "local changes" "$out"
}
test_upgrade_wrong_branch() {
  _repo br; git -C "$UPD" checkout -q -b feature
  local out rc=0; out="$("$UPD/bin/koji-upgrade" 2>&1)" || rc=$?
  assert_exit 1 "$rc"; assert_contains "not main" "$out"
}
test_upgrade_happy_path() {
  _repo ok
  local out rc=0; out="$("$UPD/bin/koji-upgrade" 2>/dev/null)" || rc=$?
  assert_exit 0 "$rc"; assert_eq "koji is already up to date (v0.1.0)." "$out"
  git clone -q "$ORG" "$TMP/ok/other" 2>/dev/null
  ( cd "$TMP/ok/other" && echo 0.2.0 > VERSION && git add -A \
    && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q -m bump && git push -q origin main 2>/dev/null )
  out="$("$UPD/bin/koji-upgrade" 2>/dev/null)" || rc=$?
  assert_eq "koji updated v0.1.0 → v0.2.0. Read this skill's SKILL.md again before you go on. Release notes: https://github.com/BruhGreg/koji/releases" "$out"
}

test_upgrade_refuses_a_folder_inside_another_repo() {
  # koji copied into a parent repo (a dotfiles repo at ~/.claude) has no .git of its own.
  local r="$TMP/dotfiles"; rm -rf "$r"; mkdir -p "$r/skills/koji/bin"
  git -C "$r" init -q
  cp "$KOJI/bin/koji-upgrade" "$r/skills/koji/bin/"; echo 0.1.0 > "$r/skills/koji/VERSION"
  local out rc=0; out=$("$r/skills/koji/bin/koji-upgrade" 2>&1) || rc=$?
  assert_exit 1 "$rc" "refused"
  assert_contains "is not a git checkout" "$out"
}

test_upgrade_refuses_a_clone_outside_a_skills_folder() {
  # setup links skills into koji's PARENT folder: from ~/src/koji it would
  # replace ~/src/wrap and its siblings.
  _repo outside; mv "$TMP/outside/skills/koji" "$TMP/outside/koji"
  local out rc=0; out=$("$TMP/outside/koji/bin/koji-upgrade" 2>&1) || rc=$?
  assert_exit 1 "$rc" "refused"
  assert_contains "not inside a skills folder" "$out"
  assert_not_contains "setup-ran" "$out" "setup never ran"
}

test_upgrade_via_linked_checkout() {
  _repo linked
  local home="$TMP/linked" out rc=0
  mkdir -p "$home/.claude/skills" "$home/Developer"
  mv "$UPD" "$home/Developer/koji"
  ln -s "$home/Developer/koji" "$home/.claude/skills/koji"
  out=$(HOME="$home" "$home/Developer/koji/bin/koji-upgrade" 2>&1) || rc=$?
  assert_exit 0 "$rc"
  assert_contains 'setup-ran' "$out"
}

test_setup_keeps_siblings_of_a_linked_checkout() {
  local home="$TMP/setup-home" out rc=0
  local repo="$home/Developer/koji"
  mkdir -p "$repo" "$home/Developer/wrap" "$home/.claude/skills"
  echo keep > "$home/Developer/wrap/sentinel"
  cp -R "$KOJI/setup" "$KOJI/bin" "$KOJI/agents" "$repo/"
  local skill
  for skill in "$KOJI"/*/SKILL.md; do
    cp -R "$(dirname "$skill")" "$repo/"
  done
  out=$(HOME="$home" XDG_CONFIG_HOME="$home/.config" "$repo/setup" 2>&1) || rc=$?
  assert_exit 1 "$rc"
  assert_contains 'link this checkout' "$out"
  ln -s "$repo" "$home/.claude/skills/koji"
  rc=0
  out=$(HOME="$home" XDG_CONFIG_HOME="$home/.config" "$repo/setup" 2>&1) || rc=$?
  assert_exit 0 "$rc" "$out"
  assert_file_contains keep "$home/Developer/wrap/sentinel"
  [ "$home/.claude/skills/wrap" -ef "$repo/wrap" ] && _ok || _fail "wrong wrap link"
  [ "$home/.claude/agents/koji-reviewer-high.md" -ef "$repo/agents/koji-reviewer-high.md" ] && _ok || _fail "wrong agent link"
}

test_setup_links_other_leads_and_never_deletes_a_foreign_skill() {
  # 0.15.0: absolute links for Codex and agy; a folder that is not koji's stays.
  local home="$TMP/setup-home2" out rc=0 skill
  local repo="$home/Developer/koji"
  mkdir -p "$repo" "$home/.claude/skills" "$home/.codex/skills/wrap" "$home/.claude/skills/kick-off"
  echo mine > "$home/.codex/skills/wrap/SKILL.md"
  echo mine > "$home/.claude/skills/kick-off/SKILL.md"
  printf 'mine\nname: koji-reviewer-high\n' > "$home/.claude/skills/take-note"   # a file where a link would go, naming an agent
  mkdir -p "$home/.claude/agents/koji-reviewer-max.md"   # a folder where an agent file goes, holding a copy and notes
  cp "$KOJI/agents/koji-reviewer-max.md" "$home/.claude/agents/koji-reviewer-max.md/"; echo mine > "$home/.claude/agents/koji-reviewer-max.md/notes"
  printf 'my notes\nname: koji-reviewer-xhigh\n' > "$home/.claude/agents/koji-reviewer-xhigh.md"   # notes, not an agent definition
  printf -- '---\r\nname: koji-reviewer-high\r\ndescription: an older copy\r\n---\r\n' > "$home/.claude/agents/koji-reviewer-high.md"   # an older Windows copy
  cp -R "$KOJI/setup" "$KOJI/bin" "$KOJI/agents" "$KOJI/references" "$repo/"
  for skill in "$KOJI"/*/SKILL.md; do cp -R "$(dirname "$skill")" "$repo/"; done
  ln -s "$repo" "$home/.claude/skills/koji"
  out=$(HOME="$home" XDG_CONFIG_HOME="$home/.config" PATH="/usr/bin:/bin" "$repo/setup" 2>&1) || rc=$?
  assert_file_contains mine "$home/.claude/skills/kick-off/SKILL.md" "the owner's kick-off folder survives"
  assert_contains "kick-off — skipped" "$out" "and setup says so"
  assert_file_contains mine "$home/.codex/skills/wrap/SKILL.md" "the owner's Codex wrap survives"
  [ "$home/.codex/skills/duet-review" -ef "$repo/duet-review" ] && _ok || _fail "no Codex link"
  case "$(readlink "$home/.codex/skills/duet-review")" in /*) _ok ;; *) _fail "Codex link is relative" ;; esac
  assert_contains "left alone (not from koji): wrap" "$out"
  assert_file_contains mine "$home/.claude/skills/take-note" "the owner's file survives"
  assert_file_contains mine "$home/.claude/agents/koji-reviewer-max.md/notes" "the owner's folder at an agent path survives"
  [ -L "$home/.claude/agents/koji-reviewer-high.md" ] && _ok || _fail "an older copy of koji's agent is refreshed"
  assert_file_contains "my notes" "$home/.claude/agents/koji-reviewer-xhigh.md" "notes naming an agent survive"
}
