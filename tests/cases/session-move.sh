#!/usr/bin/env bash
# Remember a checkout only during kick-off. Detection itself stays read-only.
export HOME="$TMP/home" KOJI_STATE_DIR="$TMP/state"
mkdir -p "$HOME"

_session() {
  ( cd "$1" && eval "$("$KOJI/bin/koji-detect")" && printf '%s' "$SESSION_DIR" )
}

_remember() {
  local session
  session=$(_session "$1") && mkdir -p "$session" &&
    ( cd "$1" && "$KOJI/bin/koji-session-move" "$PWD" "$session" )
}

test_only_document_preferences_and_seen_follow_the_same_checkout() {
  local project="$TMP/project" moved="$TMP/renamed project" old new fork out rev config
  config="$KOJI/bin/koji-config"
  git init -q "$project" &&
    git -C "$project" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit --allow-empty -qm initial &&
    rev=$(git -C "$project" rev-parse HEAD) &&
    old=$(_session "$project") || { _fail 'init'; return; }
  [ ! -d "$old" ] && _ok || _fail 'detection wrote session data'
  _remember "$project" || { _fail "remember"; return; }
  if [ ! -f "$old/checkout-id" ]; then
    echo "  (skip: filesystem identity unavailable)"
    return
  fi
  printf '%s\n' "$rev" > "$old/memory-seen"
  printf 'other\n' > "$old/start-session"
  printf 'rules\n' > "$old/duet-rules.json"
  "$config" set "codebase_conventions_declined_${old##*-}" true
  "$config" set "bypass_migration_declined_${old##*-}" true
  "$config" set "claude_md_migration_declined_${old##*-}" true
  mv "$project" "$moved"
  git clone -q "$moved" "$TMP/fork" || { _fail 'clone'; return; }
  fork=$(_session "$TMP/fork")
  _remember "$TMP/fork"
  [ ! -e "$fork/memory-seen" ] && _ok || _fail 'clone inherited history'
  assert_eq '' "$("$config" get "codebase_conventions_declined_${fork##*-}")" 'clone'
  new=$(_session "$moved")
  "$config" set "claude_md_migration_declined_${new##*-}" false
  ln -s "$moved" "$TMP/alias"
  out=$(_remember "$TMP/alias")
  assert_contains "Moved checkout" "$out"
  assert_eq "$rev" "$(cat "$new/memory-seen")"
  assert_eq true "$("$config" get "codebase_conventions_declined_${new##*-}")"
  assert_eq false "$("$config" get "claude_md_migration_declined_${new##*-}")" 'keep existing'
  assert_eq '' "$("$config" get "bypass_migration_declined_${new##*-}")" 'never transfer bypass state'
  [ ! -e "$new/start-session" ] && [ ! -e "$new/duet-rules.json" ] && _ok || _fail 'unexpected state'
  assert_eq '' "$(_remember "$moved")" 'idempotent'
  assert_eq '' "$(git -C "$moved" status --porcelain)" 'nothing written in repo'
  git -C "$moved" worktree add -q -b topic "$TMP/worktree"
  _remember "$TMP/worktree"
  [ ! -e "$(_session "$TMP/worktree")/checkout-id" ] && _ok || _fail 'linked worktree'
}

test_moved_checkout_runs_extensionless_config_through_bash() {
  # Native Python cannot launch this script directly on Windows. A readable
  # non-executable copy exercises the same constraint on Unix.
  local bin="$TMP/fixture bin" from="$TMP/before" to="$TMP/after" old new
  mkdir -p "$bin"
  cp "$KOJI/bin/koji-session-move" "$KOJI/bin/koji-py" "$KOJI/bin/koji-config" "$bin/"
  chmod 600 "$bin/koji-config"
  git init -q "$from" && _remember "$from" || { _fail "remember"; return; }
  old=$(_session "$from")
  if [ ! -f "$old/checkout-id" ]; then
    echo "  (skip: filesystem identity unavailable)"
    return
  fi
  "$KOJI/bin/koji-config" set "codebase_conventions_declined_${old##*-}" true
  printf '%040d\n' 1 > "$old/memory-seen"
  mv "$from" "$to"
  new=$(_session "$to")
  mkdir -p "$new"
  "$bin/koji-session-move" "$to" "$new" >/dev/null
  assert_eq true "$("$KOJI/bin/koji-config" get "codebase_conventions_declined_${new##*-}")"
  assert_eq "$(cat "$old/memory-seen")" "$(cat "$new/memory-seen")"
}

test_a_reused_old_path_is_not_proof_of_a_move() {
  local project="$TMP/old" old new
  git init -q "$project" && _remember "$project" || { _fail "remember"; return; }
  old=$(_session "$project")
  printf '%040d\n' 1 > "$old/memory-seen"
  mv "$project" "$TMP/elsewhere"
  git init -q "$project"
  _remember "$TMP/elsewhere"
  new=$(_session "$TMP/elsewhere")
  [ ! -e "$new/memory-seen" ] && _ok || _fail 'ambiguous source'
}

test_reused_session_cannot_follow_either_checkout() {
  local shared="$TMP/shared" a="$TMP/project-a" b="$TMP/project-b" config="$KOJI/bin/koji-config"
  local old original rev out moved new
  git init -q "$shared" && _remember "$shared" || { _fail 'remember A'; return; }
  old=$(_session "$shared")
  if [ ! -f "$old/checkout-id" ]; then
    echo "  (skip: filesystem identity unavailable)"
    return
  fi
  original=$(cat "$old/checkout-id")
  rev=$(printf '%040d' 1234)
  printf '%s\n' "$rev" > "$old/memory-seen"
  "$config" set "claude_md_migration_declined_${old##*-}" true
  mv "$shared" "$a" && git init -q "$shared" || { _fail 'init B'; return; }
  out=$(_remember "$shared" 2>&1)
  assert_contains 'another checkout' "$out"
  assert_contains "config.yaml" "$out"
  assert_contains 'memory-seen' "$out"
  _remember "$shared" >/dev/null 2>&1
  assert_eq "$original" "$(cat "$old/checkout-id")" 'B cannot claim the old session'
  assert_eq true "$("$config" get "claude_md_migration_declined_${old##*-}")"
  assert_eq "$rev" "$(cat "$old/memory-seen")"
  # After B leaves, the original checkout can no longer prove exclusive use either.
  mv "$shared" "$b"
  for moved in "$b" "$a"; do
    assert_eq '' "$(_remember "$moved")" "no transfer to $moved"
    new=$(_session "$moved")
    assert_eq '' "$("$config" get "claude_md_migration_declined_${new##*-}")"
    [ ! -e "$new/memory-seen" ] && _ok || _fail "ambiguous history followed $moved"
  done
}

test_interrupted_copy_reserves_destination_for_the_original_checkout() {
  local bin="$TMP/interrupt" from="$TMP/source" to="$TMP/destination" old new config="$KOJI/bin/koji-config"
  git init -q "$from" && _remember "$from" || { _fail 'remember'; return; }
  old=$(_session "$from")
  if [ ! -f "$old/checkout-id" ]; then
    echo "  (skip: filesystem identity unavailable)"
    return
  fi
  "$config" set "codebase_conventions_declined_${old##*-}" true
  printf '%040d\n' 1 > "$old/memory-seen"
  mv "$from" "$to"
  new=$(_session "$to")
  mkdir -p "$new" "$bin"
  cp "$KOJI/bin/koji-session-move" "$KOJI/bin/koji-py" "$bin/"
  # Simulate an interruption immediately after the destination preference is written.
  cat > "$bin/koji-config" <<'EOF'
"$KOJI/bin/koji-config" "$@" || exit 1
[ "$1" != set ] || exit 9
EOF
  "$bin/koji-session-move" "$to" "$new" >/dev/null 2>&1
  assert_eq true "$("$config" get "codebase_conventions_declined_${new##*-}")"
  [ ! -e "$new/memory-seen" ] && _ok || _fail 'copy ran past the interruption'
  assert_eq "$(cat "$old/checkout-id")" "$(cat "$new/checkout-id" 2>/dev/null)" 'destination reserved'
  assert_contains 'Moved checkout' "$(_remember "$to")" 'the same checkout can resume'
  assert_eq "$(cat "$old/memory-seen")" "$(cat "$new/memory-seen")"
}

test_unowned_settings_cannot_follow_a_checkout() {
  local kind from to old new config="$KOJI/bin/koji-config"
  for kind in decline seen; do
    from="$TMP/prior-$kind"
    to="$TMP/renamed-$kind"
    git init -q "$from" || { _fail 'init'; return; }
    old=$(_session "$from")
    mkdir -p "$old"
    if [ "$kind" = decline ]; then
      "$config" set "claude_md_research_capture_declined_${old##*-}" true
    else
      printf '%040d\n' 42 > "$old/memory-seen"
    fi
    _remember "$from" >/dev/null 2>&1
    [ ! -e "$old/checkout-id" ] && _ok || _fail "claimed an unowned $kind"
    mv "$from" "$to"
    assert_eq '' "$(_remember "$to")" "no migration of the old $kind"
    new=$(_session "$to")
    assert_eq '' "$("$config" get "claude_md_research_capture_declined_${new##*-}")"
    [ ! -e "$new/memory-seen" ] && _ok || _fail 'inherited unowned memory'
  done
}
