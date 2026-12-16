#!/usr/bin/env bash
# Run the first kick-off block with a local copy of its helpers and a stub update.

CHILDREN_SHELLS=(bash)
if command -v zsh >/dev/null 2>&1; then CHILDREN_SHELLS+=(zsh); fi

_children_fixture() {
  export HOME="$TMP/fixture/home" KOJI_STATE_DIR="$TMP/fixture/state" GIT_CEILING_DIRECTORIES="$TMP"
  INSTALL="$HOME/.claude/skills/koji"
  PROJECT="$TMP/fixture/project"
  rm -rf "$TMP/fixture"
  mkdir -p "$INSTALL/bin" "$PROJECT" "$KOJI_STATE_DIR" &&
    cp "$KOJI/bin/"koji-{source,detect,config,lead,main-root} "$INSTALL/bin/" &&
    cp "$KOJI/VERSION" "$INSTALL/" &&
    printf '#!/bin/sh\n: > "$HOME/update-called"\n' > "$INSTALL/bin/koji-update-check" &&
    chmod +x "$INSTALL/bin/koji-update-check" &&
    awk '/^```/ { if (block) exit; if ($0 == "```bash") block=1; next } block' \
      "$KOJI/kick-off/SKILL.md" > "$TMP/preamble.sh"
}

_child() {
  mkdir -p "$PROJECT/$1" && : > "$PROJECT/$1/.koji.yaml"
}

_children_query() {
  ( cd "$PROJECT" && "$INSTALL/bin/koji-detect" --kickoff-children )
}

_children_preamble() {
  local rc=0
  rm -f "$HOME/update-called"
  OUT=$(cd "$PROJECT" && "$1" "$TMP/preamble.sh" 2>&1) || rc=$?
  assert_exit 0 "$rc" "$1 preamble"
}

_assert_stopped() {
  assert_contains 'Stop kick-off here.' "$OUT"
  assert_not_contains 'Has session log:' "$OUT"
  assert_not_contains '/koji-init' "$OUT"
  [ ! -e "$HOME/update-called" ] && _ok || _fail 'update check ran'
  [ ! -e "$KOJI_STATE_DIR/sessions" ] && _ok || _fail 'session state was created'
}

_assert_started() {
  assert_not_contains 'Stop kick-off here.' "$OUT"
  assert_contains "Has session log: $1" "$OUT"
  assert_contains "Has handoff: $1" "$OUT"
  [ -f "$HOME/update-called" ] && _ok || _fail 'update check did not run'
  local tally
  tally=$(find "$KOJI_STATE_DIR/sessions" -type f -name context-sizes)
  [ -f "$tally" ] && [ ! -s "$tally" ] && _ok || _fail 'empty tally missing'
}

test_one_child_stops_startup() {
  _children_fixture && _child demo || { _fail 'fixture setup failed'; return; }
  assert_eq '  demo' "$(_children_query)"
  local shell
  for shell in "${CHILDREN_SHELLS[@]}"; do
    _children_preamble "$shell"
    _assert_stopped
    assert_contains '  demo' "$OUT"
    assert_contains 'Start Claude in the chosen repo.' "$OUT"
    assert_contains 'project memory may be missing' "$OUT"
  done
}

test_multiple_children_are_printed_as_text() {
  _children_fixture && _child 'two words' && _child '=tool' && _child '.hidden' &&
    _child '$(touch evaluated)' && _child $'line\nwith\ttab' &&
    ln -s "$PROJECT/.hidden" "$PROJECT/linked-dir" &&
    mkdir -p "$PROJECT/linked-config" "$PROJECT/config-dir/.koji.yaml" &&
    ln -s "$PROJECT/.hidden/.koji.yaml" "$PROJECT/linked-config/.koji.yaml" &&
    _child 'outer/nested' || { _fail 'fixture setup failed'; return; }

  local shell list rc=0
  list=$(_children_query) || rc=$?
  assert_exit 0 "$rc" 'query succeeds'
  assert_eq 5 "$(printf '%s\n' "$list" | awk 'END { print NR }')" 'one display line per candidate'
  assert_contains '  two\ words' "$list"
  assert_contains '  =tool' "$list"
  assert_contains '  .hidden' "$list"
  assert_contains '  \$\(touch\ evaluated\)' "$list"
  assert_contains "  \$'line\nwith\ttab'" "$list"
  for shell in "${CHILDREN_SHELLS[@]}"; do
    _children_preamble "$shell"
    _assert_stopped
    assert_contains "$list" "$OUT"
    [ ! -e "$PROJECT/evaluated" ] && _ok || _fail 'child name executed'
  done
}

test_regular_startup_runs_for_zero_candidates_git_and_local_config() {
  local fixture shell
  for fixture in empty git config; do
    _children_fixture || { _fail 'fixture setup failed'; return; }
    case "$fixture" in
      git) _child demo && git -C "$PROJECT" init -q || { _fail 'git fixture setup failed'; return; } ;;
      config) _child demo && : > "$PROJECT/.koji.yaml" || { _fail 'config fixture setup failed'; return; } ;;
    esac
    assert_eq '' "$(_children_query)" "$fixture suppressed the list"
    for shell in "${CHILDREN_SHELLS[@]}"; do
      _children_preamble "$shell"
      _assert_started false
    done
  done
}

test_initialized_non_git_projects_keep_startup() {
  local dir shell visible
  for dir in docs custom .koji; do
    _children_fixture && _child demo && mkdir -p "$PROJECT/$dir" &&
      : > "$PROJECT/$dir/agent-session.md" && : > "$PROJECT/$dir/AI_HANDOFF.md" ||
      { _fail 'fixture setup failed'; return; }
    if [ "$dir" = custom ]; then printf 'docs_dir: custom\n' > "$KOJI_STATE_DIR/config.yaml"; fi
    assert_eq '' "$(_children_query)" "pair in $dir suppresses the list"
    visible=true
    if [ "$dir" = .koji ]; then visible=false; fi   # The normal docs path is still docs/.
    for shell in "${CHILDREN_SHELLS[@]}"; do
      _children_preamble "$shell"
      _assert_started "$visible"
    done
  done
}

test_files_split_across_docs_folders_do_not_suppress_the_list() {
  _children_fixture && _child demo && mkdir -p "$PROJECT/docs" "$PROJECT/.koji" &&
    : > "$PROJECT/docs/agent-session.md" && : > "$PROJECT/.koji/AI_HANDOFF.md" ||
    { _fail 'fixture setup failed'; return; }
  assert_eq '  demo' "$(_children_query)"
}

test_query_failure_discards_partial_output_and_stops_startup() {
  _children_fixture && _child demo && mkdir -p "$TMP/stub" || { _fail 'fixture setup failed'; return; }
  cat > "$TMP/stub/find" <<'SH'
#!/bin/sh
printf '%s\0' "$2/demo"
exit 9
SH
  chmod +x "$TMP/stub/find" || { _fail 'fixture setup failed'; return; }
  local shell rc=0
  PATH="$TMP/stub:$PATH" _children_query > "$TMP/failed-query" || rc=$?
  assert_exit 9 "$rc" 'scan error reaches caller'
  assert_file_contains demo "$TMP/failed-query" 'partial result produced'
  for shell in "${CHILDREN_SHELLS[@]}"; do
    PATH="$TMP/stub:$PATH" _children_preamble "$shell"
    _assert_stopped
    assert_contains 'Could not check this folder for child projects.' "$OUT"
    assert_not_contains '  demo' "$OUT"
  done
}
