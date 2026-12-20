#!/usr/bin/env bash
# Exercise isolated edits and collection with no global Git identity.
SLICES="$KOJI/bin/koji-slices"
_commit() { git -C "$1" -c user.name=test -c user.email=t@test.invalid -c commit.gpgsign=false commit -qam fixture; }
_slice_repo() {
  git init -q "$1" &&
    mkdir -p "$1/nested" &&
    echo original > "$1/nested/file" &&
    echo old > "$1/old" &&
    echo ignored > "$1/.gitignore" &&
    git -C "$1" add -A && _commit "$1"
}
_from() { (cd "$1" && shift && "$SLICES" "$@"); }

test_linked_lead_carries_working_files_and_collects_only_worker_changes() {
  local main="$TMP/with spaces/main" lead list api ui head rel
  lead="$main/linked"
  _slice_repo "$main" && git -C "$main" worktree add -q --detach "$lead" ||
    { _fail "linked setup"; return; }
  head=$(git -C "$lead" rev-parse HEAD)
  echo staged > "$lead/nested/file"
  git -C "$lead" add nested/file
  echo working > "$lead/nested/file"
  echo new > "$lead/new"
  echo private > "$lead/ignored"
  rm "$lead/old"
  list=$(_from "$lead/nested" start api ui) || { _fail start; return; }
  api=$(printf '%s\n' "$list" | sed -n 1p)
  ui=$(printf '%s\n' "$list" | sed -n 2p)
  [ -d "$api" ] && [ -d "$ui" ] || { _fail "missing slices"; return; }
  assert_eq "$(dirname "$(git -C "$main" rev-parse --show-toplevel)")" "$(dirname "$(dirname "$api")")"
  assert_eq "$(dirname "$api")/ui" "$ui"
  assert_eq "$(git -C "$api" rev-parse HEAD)" "$(git -C "$ui" rev-parse HEAD)"
  assert_ne "$head" "$(git -C "$api" rev-parse HEAD)"
  assert_eq working "$(cat "$api/nested/file")"
  assert_eq new "$(cat "$api/new")"
  [ ! -e "$api/old" ] && [ ! -e "$api/ignored" ]; assert_exit 0 $? "deletions and ignores"
  echo api > "$api/nested/file"
  printf 'bin\0ary' > "$ui/picture"
  assert_eq working "$(cat "$ui/nested/file")"
  assert_eq working "$(cat "$lead/nested/file")"
  assert_eq original "$(cat "$main/nested/file")"
  assert_eq staged "$(git -C "$lead" show :nested/file)"
  rel="../../../$(basename "$(dirname "$api")")/api/nested"
  _from "$lead/nested" patch "$rel" > "$TMP/api.patch" &&
    _from "$lead" patch "$ui" > "$TMP/ui.patch" &&
    git -C "$lead" apply --check "$TMP/api.patch" "$TMP/ui.patch" &&
    git -C "$lead" apply "$TMP/api.patch" "$TMP/ui.patch" ||
    { _fail "collect disjoint edits"; return; }
  assert_file_not_contains "a/new" "$TMP/api.patch"
  assert_eq api "$(cat "$lead/nested/file")"
  cmp "$ui/picture" "$lead/picture"; assert_exit 0 $? "binary file"
  assert_eq "$head" "$(git -C "$lead" rev-parse HEAD)"
  assert_eq staged "$(git -C "$lead" show :nested/file)" "lead staging preserved"
}

test_reject_stale_lead_and_new_worker_commit_without_removing_files() {
  local lead="$TMP/stale" list api ui
  _slice_repo "$lead" || { _fail setup; return; }
  list=$(_from "$lead" start api ui) || { _fail start; return; }
  api=$(printf '%s\n' "$list" | sed -n 1p)
  ui=$(printf '%s\n' "$list" | sed -n 2p)
  [ -d "$api" ] && [ -d "$ui" ] || { _fail "missing slices"; return; }
  assert_eq "$(git -C "$lead" rev-parse HEAD)" "$(git -C "$api" rev-parse HEAD)"
  echo edit > "$api/local"
  echo commit > "$ui/old"
  _commit "$ui" || { _fail "worker commit"; return; }
  _from "$lead" patch "$ui" > "$TMP/unexpected" 2>/dev/null
  assert_exit 1 $? "worker commit"
  echo changed > "$lead/old"
  _from "$lead" patch "$api" >> "$TMP/unexpected" 2>/dev/null
  assert_exit 1 $? "lead drift"
  [ ! -s "$TMP/unexpected" ]; assert_exit 0 $? "no stale patch"
  assert_eq edit "$(cat "$api/local")"
  assert_eq commit "$(cat "$ui/old")"
  assert_eq changed "$(cat "$lead/old")"
}

test_bad_input_and_hidden_edits_stop_before_creating_worktrees() {
  local lead="$TMP/reject" before oid
  _slice_repo "$lead" || { _fail setup; return; }
  before=$(git -C "$lead" worktree list --porcelain)
  _from "$lead" start valid ../escape 2>/dev/null; assert_exit 1 $? "traversal"
  _from "$lead" start valid valid 2>/dev/null; assert_exit 1 $? "duplicate"
  git -C "$lead" update-index --skip-worktree old
  echo hidden > "$lead/old"
  _from "$lead" start a b 2>/dev/null; assert_exit 1 $? "hidden"
  git -C "$lead" update-index --no-skip-worktree old
  oid=$(git -C "$lead" rev-parse HEAD:old)
  printf '0 %s\told\n100644 %s 2\told\n' "$oid" "$oid" | git -C "$lead" update-index --index-info
  _from "$lead" start a b 2>/dev/null; assert_exit 1 $? "unmerged"
  assert_eq "$before" "$(git -C "$lead" worktree list --porcelain)"
  assert_eq hidden "$(cat "$lead/old")"
}

test_posix_backslash_is_one_component() {
  case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) return ;; esac
  local main="$TMP/backslash/main"
  _slice_repo "$main" && mkdir "$main/a\b" && touch "$main/a\b/file" &&
    ln -s 'a\b/../../ui/old' "$main/link" && git -C "$main" add -A && _commit "$main" ||
    { _fail setup; return; }
  _from "$main" start api ui >/dev/null 2>"$TMP/reason"
  assert_exit 1 $? "backslash in a POSIX name does not add a directory level"
  assert_file_contains 'link outside the worktree' "$TMP/reason"
}

test_worker_links_stay_inside_their_slice() {
  local main="$TMP/links/main" list first
  _slice_repo "$main" || { _fail "setup"; return; }
  ln -s "$main/old" "$main/to-lead"
  _from "$main" start one two > "$TMP/output" 2>&1
  assert_exit 1 $? "absolute link to lead"
  rm "$main/to-lead"
  ln -s ../../shared "$main/nested/escape"
  _from "$main" start one two > "$TMP/output" 2>&1
  assert_exit 1 $? "relative link leaves slice"
  rm "$main/nested/escape"
  ln -s ../old "$main/nested/local"
  list=$(_from "$main" start one two) || { _fail 'internal link'; return; }
  first=$(printf '%s\n' "$list" | head -1)
  echo changed > "$first/nested/local"
  assert_eq old "$(cat "$main/old")"
  assert_eq changed "$(cat "$first/old")"
}

test_patch_link_may_not_leave_then_reenter_a_slice_by_name() {
  local main="$TMP/cross/app" list api
  _slice_repo "$main" || { _fail "setup"; return; }
  list=$(_from "$main" start api ui) || { _fail start; return; }
  api=$(printf '%s\n' "$list" | head -1)
  ln -s ../api/old "$api/reentry"
  _from "$main" patch "$api" > "$TMP/export" 2> "$TMP/reason"
  assert_exit 1 $? "link would leave the lead when applied there"
  [ ! -s "$TMP/export" ] && _ok || _fail 'exported link with nonportable target'
}

test_link_graph_must_stay_fixed_across_workers() {
  local main="$TMP/combine/app" list api ui worker
  _slice_repo "$main" && ln -s old "$main/link" || { _fail setup; return; }
  list=$(_from "$main" start api ui) || { _fail start; return; }
  api=$(printf '%s\n' "$list" | head -1)
  ui=$(printf '%s\n' "$list" | tail -1)
  echo changed > "$api/link"
  _from "$main" patch "$api" > "$TMP/export" || { _fail "unchanged link"; return; }
  assert_file_contains 'a/old' "$TMP/export"
  # Each target stays local alone. Together output would point above the lead.
  ln -s nested/up/../result "$api/output" && ln -s .. "$ui/nested/up" || { _fail links; return; }
  for worker in "$api" "$ui"; do
    _from "$main" patch "$worker" > "$TMP/export" 2> "$TMP/reason"
    assert_exit 1 $? "new link"
    assert_file_contains 'symlink changes' "$TMP/reason"
    assert_eq '' "$(cat "$TMP/export")"
  done
  unlink "$api/output" && unlink "$api/link"
  _from "$main" patch "$api" > "$TMP/export" 2> "$TMP/reason"
  assert_exit 1 $? "deleted link"
  ln -s nested/file "$api/link"
  _from "$main" patch "$api" > "$TMP/export" 2> "$TMP/reason"
  assert_exit 1 $? "retargeted link"
}

test_private_notes_are_never_staged_or_materialized_in_workers() {
  local main="$TMP/private/main" lead="$TMP/private/lead" list api ui worker oid local_oid
  _slice_repo "$main" || { _fail setup; return; }
  mkdir -p "$main/notes [1]" "$main/docs/memory"
  echo tracked > "$main/notes [1]/tracked"
  echo memory > "$main/docs/memory/MEMORY.md"
  git -C "$main" add -A && _commit "$main" && git -C "$main" worktree add -q --detach "$lead" ||
    { _fail "linked setup"; return; }
  mkdir -p "$lead/.claude" "$lead/notes 1" "$main/.claude" "$lead/local-notes"
  printf '{"autoMemoryDirectory":"notes [1]"}\n' > "$lead/.claude/settings.local.json"
  printf '{"autoMemoryDirectory":"local-notes"}\n' > "$main/.claude/settings.local.json"
  echo staged > "$lead/notes [1]/tracked"
  git -C "$lead" add -u
  echo "unique lead note $TMP" > "$lead/notes [1]/new"
  echo "private from main $TMP" > "$lead/local-notes/index"
  echo visible > "$lead/notes 1/product"
  oid=$(git -C "$lead" hash-object 'notes [1]/new')
  local_oid=$(git -C "$lead" hash-object local-notes/index)
  list=$(_from "$lead" start api ui) || { _fail "start with private notes"; return; }
  api=$(printf '%s\n' "$list" | head -1)
  ui=$(printf '%s\n' "$list" | tail -1)
  for worker in "$api" "$ui"; do
    assert_eq visible "$(cat "$worker/notes 1/product")"
    [ ! -e "$worker/notes [1]" ] && [ ! -e "$worker/local-notes" ] &&
      [ ! -e "$worker/docs/memory" ] && [ ! -e "$worker/.claude/settings.local.json" ]
    assert_exit 0 $? "private files missing from working tree"
    assert_not_contains "tracked" "$(git -C "$worker" show --format= HEAD)"
  done
  assert_eq staged "$(git -C "$lead" show ':notes [1]/tracked')" "lead index preserved"
  mkdir -p "$api/notes [1]"
  echo "worker copy $TMP" > "$api/notes [1]/new"
  echo public > "$api/new"
  _from "$lead" patch "$api" > "$TMP/export" && _from "$lead" verify "$api" ||
    { _fail "collect and verify filtered tree"; return; }
  assert_file_contains '+public' "$TMP/export"
  assert_file_not_contains 'worker copy' "$TMP/export"
  for oid in "$oid" "$local_oid" "$(git -C "$api" hash-object 'notes [1]/new')"; do
    if git -C "$lead" cat-file -e "$oid" 2>/dev/null; then _fail 'private blob in Git'; else _ok; fi
  done
  echo '{"autoMemoryDirectory":"nested"}' > "$lead/.claude/settings.local.json"
  _from "$lead" verify "$api" 2>/dev/null; assert_exit 1 $? 'lead privacy scope changed'
}

test_unresolved_memory_blocks_slices_before_capture() {
  local main="$TMP/uncertain/app" oid
  _slice_repo "$main" || { _fail setup; return; }
  mkdir -p "$main/.claude"
  echo '{broken' > "$main/.claude/settings.local.json"
  echo "unstaged $TMP" > "$main/local"
  oid=$(git -C "$main" hash-object local)
  _from "$main" start api ui > "$TMP/out" 2>/dev/null
  assert_exit 1 $? "invalid settings"
  assert_eq '' "$(cat "$TMP/out")"
  if git -C "$main" cat-file -e "$oid" 2>/dev/null; then _fail 'captured before checking settings'; else _ok; fi
}

test_docs_dir_move_keeps_committed_and_staged_memory_paths_private() {
  local lead="$TMP/move/lead" list api ui worker oid
  _slice_repo "$lead" || { _fail setup; return; }
  mkdir -p "$lead/handbook/memory" "$lead/staged #1 notes/memory"
  echo 'docs_dir: handbook' > "$lead/.koji.yaml"
  echo original > "$lead/handbook/memory/MEMORY.md"
  git -C "$lead" add -A && _commit "$lead" || { _fail commit; return; }
  echo 'docs_dir: "staged #1 notes/"' > "$lead/.koji.yaml"
  git -C "$lead" add .koji.yaml
  echo 'docs_dir: .koji' > "$lead/.koji.yaml"
  echo "edited note $TMP" > "$lead/handbook/memory/MEMORY.md"
  echo "untracked note $TMP" > "$lead/handbook/memory/new"
  echo "intermediate note $TMP" > "$lead/staged #1 notes/memory/MEMORY.md"
  echo public > "$lead/handbook/guide"
  list=$(_from "$lead" start api ui) || { _fail start; return; }
  api=$(printf '%s\n' "$list" | head -1)
  ui=$(printf '%s\n' "$list" | tail -1)
  for worker in "$api" "$ui"; do
    [ ! -e "$worker/handbook/memory" ] && [ ! -e "$worker/staged #1 notes/memory" ]
    assert_exit 0 $? "omit both prior memory folders"
    assert_eq public "$(cat "$worker/handbook/guide")"
  done
  echo revised > "$api/handbook/guide"
  _from "$lead" patch "$api" > "$TMP/move.patch" && _from "$lead" verify "$api" &&
    git -C "$lead" apply "$TMP/move.patch" || { _fail "collect after docs move"; return; }
  assert_file_not_contains memory "$TMP/move.patch"
  assert_eq revised "$(cat "$lead/handbook/guide")"
  assert_eq 'docs_dir: "staged #1 notes/"' "$(git -C "$lead" show :.koji.yaml)"
  for oid in $(git -C "$lead" hash-object handbook/memory/MEMORY.md handbook/memory/new 'staged #1 notes/memory/MEMORY.md'); do
    if git -C "$lead" cat-file -e "$oid" 2>/dev/null; then _fail "private note staged"; else _ok; fi
  done
}

test_prior_memory_paths_with_shared_suffixes_remain_distinct() {
  local lead="$TMP/paths/lead" paths
  _slice_repo "$lead" || { _fail setup; return; }
  mkdir -p "$lead/team notes/memory" "$lead/notes/memory"
  echo 'docs_dir: "team notes"' > "$lead/.koji.yaml"
  echo first > "$lead/team notes/memory/MEMORY.md"
  echo second > "$lead/notes/memory/MEMORY.md"
  git -C "$lead" add -A && _commit "$lead" || { _fail commit; return; }
  echo 'docs_dir: notes' > "$lead/.koji.yaml"
  git -C "$lead" add .koji.yaml
  echo 'docs_dir: .koji' > "$lead/.koji.yaml"
  paths=$(cd "$lead" && unset KOJI_MEMORY_EXCLUDE && "$KOJI/bin/koji-memory-path" --all --ref HEAD --ref :0)
  assert_eq "$(printf 'team notes/memory\nnotes/memory')" "$paths"
}

test_inherited_and_displaced_memory_is_private_without_current_configuration() {
  local lead="$TMP/inherited/lead" list api ui worker oid folder
  local KOJI_STATE_DIR="$TMP/inherited/state"
  export KOJI_STATE_DIR
  _slice_repo "$lead" || { _fail setup; return; }
  mkdir -p "$KOJI_STATE_DIR" "$lead/handbook/memory" "$lead/team/notes/memory" \
    "$lead/archive/memory" "$lead/elsewhere/memory" "$lead/src/memory"
  echo 'docs_dir: handbook' > "$KOJI_STATE_DIR/config.yaml"
  echo 'archive/memory/MEMORY.md' >> "$lead/.gitignore"
  echo tracked > "$lead/handbook/memory/MEMORY.md"
  git -C "$lead" add -A && _commit "$lead" || { _fail commit; return; }
  echo 'docs_dir: team/./notes' > "$lead/.koji.yaml"
  echo staged > "$lead/team/notes/memory/MEMORY.md"
  git -C "$lead" add -A
  rm "$lead/team/notes/memory/MEMORY.md"
  echo 'docs_dir: .koji' > "$lead/.koji.yaml"
  echo ignored > "$lead/archive/memory/MEMORY.md"
  echo displaced > "$lead/elsewhere/memory/MEMORY.md"
  for folder in handbook team/notes archive elsewhere; do
    echo "local $TMP $folder" > "$lead/$folder/memory/local"
  done
  echo product > "$lead/src/memory/code"
  list=$(_from "$lead" start api ui) || { _fail start; return; }
  api=$(printf '%s\n' "$list" | head -1)
  ui=$(printf '%s\n' "$list" | tail -1)
  for worker in "$api" "$ui"; do
    for folder in handbook team/notes archive elsewhere; do
      [ ! -e "$worker/$folder/memory" ]; assert_exit 0 $? "$folder stays private"
    done
    assert_eq product "$(cat "$worker/src/memory/code")"
  done
  echo edited > "$api/src/memory/code"
  _from "$lead" patch "$api" > "$TMP/inherited.patch" && _from "$lead" verify "$api" &&
    git -C "$lead" apply "$TMP/inherited.patch" || { _fail "collect public edit"; return; }
  assert_eq edited "$(cat "$lead/src/memory/code")"
  for folder in handbook team/notes archive elsewhere; do
    oid=$(git -C "$lead" hash-object "$folder/memory/local")
    if git -C "$lead" cat-file -e "$oid" 2>/dev/null; then _fail "private $folder blob"; else _ok; fi
  done
}

test_deleted_marker_at_committed_dotted_path_still_protects_untracked_notes() {
  local lead="$TMP/dotted/lead" paths
  _slice_repo "$lead" || { _fail setup; return; }
  mkdir -p "$lead/handbook/memory"
  echo 'docs_dir: handbook/.' > "$lead/.koji.yaml"
  echo original > "$lead/handbook/memory/MEMORY.md"
  git -C "$lead" add -A && _commit "$lead" || { _fail commit; return; }
  echo 'docs_dir: .koji' > "$lead/.koji.yaml"
  git -C "$lead" rm -q handbook/memory/MEMORY.md
  mkdir -p "$lead/handbook/memory"
  echo local > "$lead/handbook/memory/untracked"
  paths=$(cd "$lead" && "$KOJI/bin/koji-memory" private-paths --slices)
  assert_eq handbook/memory "$paths"
}

test_private_paths_that_git_ignores_do_not_stop_a_start() {
  # Claude Code adds its local settings to the user's global ignore file, and
  # `git add` fails on an excluded path that is also ignored.
  local lead="$TMP/ignored/lead" list api
  _slice_repo "$lead" || { _fail setup; return; }
  mkdir -p "$lead/.claude" "$lead/docs/memory"
  echo '{}' > "$lead/.claude/settings.local.json"
  echo tracked > "$lead/docs/memory/MEMORY.md"
  git -C "$lead" add -f docs/memory/MEMORY.md && _commit "$lead"
  echo new > "$lead/docs/memory/new"; echo product > "$lead/docs/code"
  printf '**/.claude/settings.local.json\ndocs/memory/\n' > "$lead/.git/info/exclude"
  list=$(_from "$lead" start api ui) || { _fail "start with ignored private paths"; return; }
  api=$(printf '%s\n' "$list" | head -1)
  assert_eq product "$(cat "$api/docs/code")"
  [ ! -e "$api/docs/memory" ] && [ ! -e "$api/.claude/settings.local.json" ]
  assert_exit 0 $? "still private: tracked or not, ignored or not"
}

test_private_folders_follow_checkout_case_sensitivity() {
  local lead="$TMP/case/lead" list api
  _slice_repo "$lead" || { _fail setup; return; }
  mkdir -p "$lead/docs/memory"
  echo private > "$lead/docs/memory/MEMORY.md"
  if [ "$lead/.git" -ef "$lead/.GIT" ]; then
    mkdir -p "$lead/.claude" "$lead/Private"
    echo '{"autoMemoryDirectory":"private"}' > "$lead/.claude/settings.local.json"
    echo note > "$lead/Private/local"
  else
    mkdir -p "$lead/docs/Memory"
    echo product > "$lead/docs/Memory/code"
    git -C "$lead" add docs/Memory/code
  fi
  list=$(_from "$lead" start api ui) || { _fail start; return; }
  api=$(printf '%s\n' "$list" | head -1)
  [ ! -e "$api/docs/memory" ]; assert_exit 0 $? "private folder omitted"
  if [ "$lead/.git" -ef "$lead/.GIT" ]; then
    [ ! -e "$api/Private" ]; assert_exit 0 $? "alias excluded"
  else
    assert_eq product "$(cat "$api/docs/Memory/code")"
    echo changed > "$api/docs/Memory/code"
    _from "$lead" patch "$api" > "$TMP/typed.patch" && git -C "$lead" apply "$TMP/typed.patch" ||
      { _fail "collect distinct case"; return; }
    assert_eq changed "$(cat "$lead/docs/Memory/code")"
  fi
}
