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
  [ "$(_from "$main" start alone 2>/dev/null | wc -l | tr -d ' ')" = 1 ] && _ok || _fail "one name is enough"
  _from "$main" start 2>/dev/null; assert_exit 2 $? "no name"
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

# --- build ahead: a slice of the next segment while a gate is under review ------------
_ahead() {   # _ahead <dir> [file…] — a lead under review at gate g1, with those extra committed files; sets L R A (its slice)
  local f; L="$TMP/$1/app"; R="$TMP/$1-run"; mkdir -p "$TMP/$1" "$R"; shift
  _slice_repo "$L" && git -C "$L" config core.excludesFile /dev/null || return 1   # not the developer's own ignore rules
  seq 1 40 > "$L/long"; for f in "$@"; do echo "$f" > "$L/$f"; done
  git -C "$L" add -A && _commit "$L"; L=$(git -C "$L" rev-parse --show-toplevel)
  echo segment > "$L/one"   # the segment under review is not committed
  ( cd "$L" && "$KOJI/bin/koji-loop" start "$R" gate-g1 gate 1 && "$KOJI/bin/koji-tree-snapshot" capture "$R/gate-g1-attempt-0.tree" ) > /dev/null
  A=$(_from "$L" ahead "$R" g1 next 2>"$TMP/err") || return 1
}
_close() { echo 0123456789 > "$R/gate-g1-snapshot.txt"; }
_land() { RC=0; _from "$L" land "$A" > "$TMP/out" 2>&1 || RC=$?; }
_same_lead() { assert_eq "$1" "$(git -C "$L" status --porcelain; cat "$L/long" "$L/one" 2>/dev/null | cksum)" "$2"; }
_lead_now() { git -C "$L" status --porcelain; cat "$L/long" "$L/one" 2>/dev/null | cksum; }

test_ahead_lands_after_the_gate_on_top_of_its_fixes() {
  local before; _ahead lands || { _fail "setup: $(cat "$TMP/err")"; return; }
  assert_eq segment "$(cat "$A/one")" "the slice starts from the tree under review"
  assert_contains "$A (built ahead of gate g1)" "$("$SLICES" left "$R")"
  git -C "$A" rm -q old; sed 's/^40$/forty/' "$L/long" > "$A/long"; echo new > "$A/added file"; git -C "$A" add "added file"
  before=$(_lead_now); _land
  assert_exit 1 "$RC"; assert_file_contains "gate g1 is still under review" "$TMP/out"; _same_lead "$before" "nothing applied"
  sed 's/^1$/uno/' "$L/long" > "$TMP/l" && cp "$TMP/l" "$L/long"; git -C "$L" add long   # a review fix in the same file
  echo "trailing " >> "$A/added file"; git -C "$A" add "added file"; git -C "$L" config apply.whitespace error
  _close; before=$(git -C "$L" ls-files --stage | cksum); _land
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "uno forty" "$(sed -n '1p;40p' "$L/long" | tr '\n' ' ' | sed 's/ $//')" "the fix and the slice"
  assert_eq "new trailing " "$(tr '\n' ' ' < "$L/added file" | sed 's/ $//')"; [ ! -e "$L/old" ]; assert_exit 0 $? "its deletion too"
  assert_eq "$before" "$(git -C "$L" ls-files --stage | cksum)" "the owner's index is untouched"
  assert_eq "" "$("$SLICES" left "$R")"
  [ ! -e "$(dirname "$A")" ]; assert_exit 0 $? "nothing would be lost: the worktree and its records are gone"
  assert_eq 1 "$(git -C "$L" worktree list | wc -l | tr -d ' ')"
}

test_ahead_needs_the_tree_under_review_and_land_a_closed_unblocked_gate() {
  local before; _ahead gates || { _fail "setup: $(cat "$TMP/err")"; return; }
  echo moved >> "$L/one"; _from "$L" ahead "$R" g1 more > "$TMP/out" 2>&1; assert_exit 1 $? "the lead moved"
  assert_file_contains "not the tree under review" "$TMP/out"
  _from "$L" ahead "$R" g2 more > "$TMP/out" 2>&1; assert_exit 1 $? "a gate that has not started"
  echo x > "$A/added"; echo "BLOCKED (gate g1: 1 unresolved HIGH)" > "$R/final-result"
  _close; _land; assert_exit 1 "$RC"; assert_file_contains "the run is blocked: BLOCKED (gate g1" "$TMP/out"
  _from "$L" ahead "$R" g1 more > "$TMP/out" 2>&1; assert_exit 1 $? "a closed gate"; assert_file_contains "is closed" "$TMP/out"
  rm "$R/final-result" "$R/gate-g1-snapshot.txt"
  printf '# Deferred findings\n## Gate: g9\n' > "$R/deferred-findings.md"; _land; assert_exit 1 "$RC" "another gate's deferral"
  # 2b's id of a gate named "API / UI" ends in a checksum of the name.
  local id; id="API---UI-$(printf 'API / UI' | cksum | cut -d' ' -f1)"; echo "$id" > "$(dirname "$A")/.gate"
  printf '## Gate: API / UI\n- Why deferred: reviewer unavailable\n' >> "$R/deferred-findings.md"; _land
  assert_exit 0 "$RC" "a deferred gate is closed: $(cat "$TMP/out")"; assert_eq x "$(cat "$L/added")"
}

test_land_applies_all_or_nothing() {
  local before; _ahead conflict || { _fail "setup: $(cat "$TMP/err")"; return; }
  sed 's/^20$/slice/' "$L/long" > "$A/long"; echo more > "$A/added"
  sed 's/^20$/fix/' "$L/long" > "$TMP/l" && cp "$TMP/l" "$L/long"; _close; before=$(_lead_now); _land
  assert_exit 1 "$RC"; assert_file_contains "the slice does not merge: nothing applied" "$TMP/out"
  assert_file_contains "copy the final files so that both sides are equal, then run land again, which closes the slice" "$TMP/out"
  assert_eq "  long" "$(grep '^  ' "$TMP/out")" "it names the file both sides changed"
  _same_lead "$before" "a half would be worse"; [ -d "$A" ]; assert_exit 0 $? "the slice stays"
  assert_contains "$A" "$("$SLICES" left "$R")"
  sed 's/^20$/fix/' "$A/long" > "$TMP/l"; sed 's/^slice$/fix/' "$TMP/l" > "$A/long"; _land
  assert_exit 0 "$RC" "the conflict is gone, so it lands: $(cat "$TMP/out")"; assert_eq more "$(cat "$L/added")"
  # A review fix that ignores a file of the slice; then the slice's own rule that does.
  _ahead ignores || { _fail setup; return; }
  echo built > "$A/out.log"; echo '*.log' >> "$L/.gitignore"; _close; before=$(_lead_now); _land
  assert_exit 1 "$RC"; assert_file_contains "now ignores files this slice adds: out.log" "$TMP/out"; _same_lead "$before" "nothing applied"
  _ahead own-rule || { _fail setup; return; }
  echo built > "$A/out.log"; git -C "$A" add out.log; echo '*.log' >> "$A/.gitignore"; _close; before=$(_lead_now); _land
  assert_exit 1 "$RC"; assert_file_contains "the lead would not hold: out.log" "$TMP/out"; _same_lead "$before" "taken back"
  [ ! -e "$L/out.log" ]; assert_exit 0 $?
}

test_land_merges_and_never_leaves_a_half() {
  local before real
  # A file in the lead where the slice needs a folder: git apply --check does not see that.
  _ahead folder || { _fail setup; return; }
  mkdir "$A/VERSION"; echo x > "$A/VERSION/more"; echo two >> "$A/long"; echo 1.0 > "$L/VERSION"; _close; before=$(_lead_now); _land
  assert_exit 1 "$RC" "$(cat "$TMP/out")"; assert_file_contains "nothing applied" "$TMP/out"; _same_lead "$before" "folder"; assert_eq 1.0 "$(cat "$L/VERSION")"
  # A folder with an ignored file where the slice adds a file: git deletes 'old' first, then fails.
  _ahead cache || { _fail setup; return; }
  echo x > "$A/cache"; git -C "$A" rm -q old; mkdir "$L/cache"; echo mine > "$L/cache/ignored"; _close; before=$(_lead_now); _land
  assert_exit 1 "$RC"; assert_file_contains "taken back, nothing applied" "$TMP/out"; _same_lead "$before" "cache"
  [ -f "$L/old" ]; assert_exit 0 $? "its deletion is taken back"; assert_eq mine "$(cat "$L/cache/ignored")"
  # Two equal blocks, and both sides changed the first one: the slice's edit must not go to the second.
  _ahead blocks || { _fail setup; return; }
  { seq 1 9; seq 1 9; } > "$TMP/twice"; rm -rf "$(dirname "$A")"; cp "$TMP/twice" "$L/long"; git -C "$L" worktree prune; rm "$R/ahead"
  "$KOJI/bin/koji-tree-snapshot" capture /dev/null > /dev/null; ( cd "$L" && "$KOJI/bin/koji-tree-snapshot" capture "$R/gate-g1-attempt-0.tree" ) > /dev/null
  A=$(_from "$L" ahead "$R" g1 next 2>/dev/null) || { _fail "setup blocks"; return; }
  python3 - "$A/long" slice <<'PY'
import sys; s = open(sys.argv[1]).read(); open(sys.argv[1], "w").write(s.replace("5\n", sys.argv[2] + "\n", 1))
PY
  python3 - "$L/long" fix <<'PY'
import sys; s = open(sys.argv[1]).read(); open(sys.argv[1], "w").write(s.replace("5\n", sys.argv[2] + "\n", 1))
PY
  _close; before=$(_lead_now); _land; assert_exit 1 "$RC" "$(cat "$TMP/out")"; _same_lead "$before" "blocks"
  # git fails after it wrote: the lead is put back, its new and its deleted files too.
  _ahead broken || { _fail setup; return; }
  echo new > "$A/added"; git -C "$A" rm -q old; echo end >> "$A/long"; _close; before=$(_lead_now); real=$(command -v git); mkdir -p "$TMP/fake"
  printf '#!/bin/sh\ncase "$1 $2 $3" in "apply --whitespace=nowarn "*) "%s" "$@"; exit 1 ;; esac\nexec "%s" "$@"\n' "$real" "$real" > "$TMP/fake/git"; chmod +x "$TMP/fake/git"
  PATH="$TMP/fake:$PATH" _land; rm "$TMP/fake/git"
  assert_exit 1 "$RC"; assert_file_contains "taken back, nothing applied" "$TMP/out"; _same_lead "$before" "broken"
  [ ! -e "$L/added" ] && [ -f "$L/old" ]; assert_exit 0 $?; assert_contains "$A" "$("$SLICES" left "$R")"
  _land; assert_exit 0 "$RC" "and it lands at the next try: $(cat "$TMP/out")"
}

test_a_later_slice_cannot_hide_what_landed_before() {
  local B before; _ahead hide || { _fail setup; return; }
  B=$(_from "$L" ahead "$R" g1 other 2>/dev/null); echo data > "$A/example.log"; echo '*.log' >> "$B/.gitignore"; echo mine > "$(dirname "$B")/manual.patch"
  _close; _land; assert_exit 0 "$RC" "$(cat "$TMP/out")"; echo later >> "$L/long"; before=$(_lead_now)   # work between the two
  A=$B; _land; assert_exit 1 "$RC"; assert_file_contains "the lead would not hold: example.log" "$TMP/out"; _same_lead "$before" "the ignore rule is taken back"
  git -C "$L" add example.log; _land; assert_exit 0 "$RC" "a staged file is not hidden: $(cat "$TMP/out")"
  assert_file_contains "it holds manual.patch" "$TMP/out"; assert_eq mine "$(cat "$(dirname "$B")/manual.patch")" "someone else's file stays"
}

test_ahead_gives_each_slice_a_scratch_folder_in_the_run() {
  local out n; _ahead scratch || { _fail setup; return; }
  out=$(_from "$L" ahead "$R" g1 api ui 2>"$TMP/err"); assert_exit 0 $? "$(cat "$TMP/err")"
  for n in "$A" $(basename "$(dirname "$out")")/api; do n="$R/work/$(basename "$(dirname "$n")" | sed 's/.*\.//')/$(basename "$n")"; [ -d "$n" ]; assert_exit 0 $? "$n"; done
  assert_file_contains "scratch files go in $R/work/" "$TMP/err"; assert_file_contains "docker run --rm" "$TMP/err"
  assert_eq "api ui" "$(printf '%s\n' "$out" | sed 's,.*/,,' | tr '\n' ' ' | sed 's/ $//')" "stdout has the slice paths only"
  _from "$L" ahead "$R" g1 api > /dev/null 2>&1; assert_eq 2 "$(ls -d "$R"/work/*/api | wc -l | tr -d ' ')" "the same name again never shares a folder"
  _from "$L" start one two > /dev/null 2>"$TMP/err"; assert_file_not_contains "scratch files" "$TMP/err" "no run, no folder"
  rm -rf "$R/work"; echo x > "$R/work"; out=$(_from "$L" ahead "$R" g1 late 2>/dev/null); assert_exit 1 $?
  assert_eq "" "$out"; assert_not_contains "/late " "$("$SLICES" left "$R")" "no half-made record"
}

_both() {   # what the lead, frozen now as 2c does, and the open slices both changed
  T=$(cd "$L" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/now.tree"); RC=0
  _from "$L" overlap "$R" "$T" > "$TMP/out" 2> "$TMP/err" || RC=$?
}
_prints() { git -C "$L" count-objects -v; find "$(git -C "$L" rev-parse --absolute-git-dir)" -name '*index*' -exec cksum {} +; }

test_overlap_names_what_the_lead_and_a_slice_both_changed() {
  local B before d; _ahead both 'sp é' || { _fail setup; return; }
  B=$(_from "$L" ahead "$R" g1 other 2>/dev/null)
  _both; assert_exit 0 "$RC"; assert_eq "" "$(cat "$TMP/out" "$TMP/err")" "no change, no line"
  echo fix >> "$L/one"; echo fix >> "$L/sp é"; echo fix > "$L/added"; rm "$L/long"; echo fix >> "$L/old"
  echo slice >> "$A/sp é"; echo slice > "$A/added"; echo slice >> "$A/long"; echo slice > "$A/mine"
  touch -t 203001010000 "$A/old"   # a new time only: not a change, and git diff wants to note it in the index
  T=$(cd "$L" && "$KOJI/bin/koji-tree-snapshot" capture "$TMP/now.tree"); before=$(_prints)
  _from "$L" overlap "$R" "$T" > "$TMP/out" 2> "$TMP/err"; assert_exit 0 $?
  assert_eq "$before" "$(_prints)" "it only reads: no new object, and each index as it was"
  assert_eq "⚠ both the lead and the slice $A changed: added, long, sp é" "$(cat "$TMP/out" "$TMP/err")" "and nothing for the other slice"
  # Private files are never named, whatever the settings are now.
  for d in "$L" "$A"; do mkdir -p "$d/.claude" "$d/docs/memory"; echo "{\"autoMemoryDirectory\":\"nested\", \"at\":\"$d\"}" > "$d/.claude/settings.local.json"; echo "$d" > "$d/docs/memory/MEMORY.md"; done
  git -C "$L" add -f docs/memory; _commit "$L"; echo docs/memory >> "$(dirname "$A")/.omit"   # as if the notes were there before the slice
  _both; assert_exit 0 "$RC"; assert_eq "⚠ both the lead and the slice $A changed: added, long, sp é" "$(cat "$TMP/out" "$TMP/err")"
  git -C "$L" config core.autocrlf true   # the default on Windows: a warning of git for each file would hide the line
  _both; assert_exit 0 "$RC"; assert_eq "⚠ both the lead and the slice $A changed: added, long, sp é" "$(cat "$TMP/out" "$TMP/err")"
}

test_overlap_goes_on_after_a_slice_it_cannot_read() {
  local B C d; _ahead unread || { _fail setup; return; }
  B=$(_from "$L" ahead "$R" g1 gone 2>/dev/null); printf 'g1 no tab\n' >> "$R/ahead"; C=$(_from "$L" ahead "$R" g1 last 2>/dev/null)
  echo fix >> "$L/one"; for d in "$A" "$B" "$C"; do echo slice >> "$d/one"; done
  echo "$A" > "$R/ahead.landed"; mv "$B" "$TMP/moved"
  _both; assert_exit 0 "$RC" "a help never stops a gate: $(cat "$TMP/err")"
  assert_eq "⚠ both the lead and the slice $C changed: one" "$(cat "$TMP/out")" "a landed slice is not open"
  assert_file_contains "cannot compare this slice with the lead: $B" "$TMP/err"; assert_file_contains "cannot read this line of $R/ahead: g1 no tab" "$TMP/err"
  "$SLICES" left "$R" > /dev/null 2>&1; assert_exit 1 $? "for the end of the run it is still an error"
  rm "$R/ahead"; _both; assert_exit 0 "$RC"; assert_eq "" "$(cat "$TMP/out" "$TMP/err")" "a run that built nothing ahead"
}

test_open_slices_survive_a_hand_edit() {
  local B; _ahead edit || { _fail setup; return; }
  printf '%s' "$(cat "$R/ahead")" > "$R/ahead"   # an editor dropped the last newline
  assert_contains "$A (built ahead of gate g1)" "$("$SLICES" left "$R")"
  mkdir "$TMP/bad"; printf 'g1 no tab\n' > "$TMP/bad/ahead"
  "$SLICES" left "$TMP/bad" > "$TMP/out" 2>&1; assert_exit 1 $? "a line it cannot read is not 'none open'"
  B=$(_from "$L" ahead "$R" g1 more 2>/dev/null); assert_contains "$A (built" "$("$SLICES" left "$R")"; assert_contains "$B (built" "$("$SLICES" left "$R")" "a new line, not the end of the last one"
  awk '{ printf "%s\r\n", $0 } END { printf "\r\n" }' "$R/ahead" > "$TMP/l"; cp "$TMP/l" "$R/ahead"   # and one on Windows
  echo x > "$A/added"; _close; _land; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_eq "$B (built ahead of gate g1)" "$("$SLICES" left "$R")"
}

test_a_new_run_names_the_slices_of_an_earlier_one_and_leaves_them_there() {
  local old B; _ahead earlier || { _fail setup; return; }
  B=$(_from "$L" ahead "$R" g1 other 2>/dev/null); _from "$L" earlier "$R" > "$TMP/out"; assert_eq "" "$(cat "$TMP/out")" "its own are not an earlier run's"
  old=$R; R="$TMP/earlier-2"; mkdir "$R"; _from "$L" earlier "$R" > "$TMP/out"; assert_exit 0 $?
  assert_file_contains "not in this checkout: $A (gate g1, run $old)" "$TMP/out"; assert_file_contains "$B (gate g1" "$TMP/out"
  assert_eq "" "$("$SLICES" left "$R")" "a gate of the earlier run can never stop this one"; assert_contains "$A (built" "$("$SLICES" left "$old")"
  echo kept > "$A/ignored"; R=$old; _close; _land; assert_exit 0 "$RC" "$(cat "$TMP/out")"; [ -d "$A" ]; assert_exit 0 $?
  R="$TMP/earlier-2"; _from "$L" earlier "$R" > "$TMP/out"; assert_file_not_contains "$A (" "$TMP/out" "it landed, its folder stayed"
  rm "$(dirname "$A")/.landed"; _from "$L" earlier "$R" > "$TMP/out"; assert_file_not_contains "$A (" "$TMP/out" "landed by a koji without the group record"
  rm -rf "$old"; _from "$L" earlier "$R" > "$TMP/out"; assert_file_contains "$B (gate g1" "$TMP/out" "also when the run folder is gone"
}

test_land_removes_a_worktree_with_a_link_to_installed_packages() {
  local real="$TMP/packages"; mkdir -p "$real/x"; echo keep > "$real/x/f"
  _ahead linked || { _fail setup; return; }
  echo node_modules >> "$L/.git/info/exclude"; mkdir -p "$A/nested" "$A/é \"b\""; ln -s "$real" "$A/nested/node_modules"; echo x > "$A/é \"b\"/f"; ln -s "$real" "$A/é \"b\"/node_modules"; echo x > "$A/added"
  _close; _land; assert_exit 0 "$RC" "$(cat "$TMP/out")"; [ ! -d "$A" ]; assert_exit 0 $? "$(cat "$TMP/out")"; assert_eq keep "$(cat "$real/x/f")" "the packages themselves stay"
  # A folder of its own can hold a hand edit: it stays, and the line has the command.
  _ahead installed || { _fail setup; return; }
  echo node_modules >> "$L/.git/info/exclude"; mkdir -p "$A/node_modules/x"; echo edited > "$A/node_modules/x/f"; echo x > "$A/added"
  _close; _land; [ -d "$A" ]; assert_exit 0 $?; assert_file_contains "Git ignores: node_modules/" "$TMP/out"; assert_file_contains "in all). When you need none of them: " "$TMP/out"
  echo late > "$A/late"; RC=0; _from "$L" remove "$A" > "$TMP/out2" 2>&1 || RC=$?; assert_exit 1 "$RC"; assert_file_contains "it holds changes that are not in" "$TMP/out2"; [ -f "$A/late" ]; assert_exit 0 $? "an edit after the landing is not lost"; rm "$A/late"
  ( cd "$L" && eval "$(sed -n 's/.*none of them: //p' "$TMP/out")" ) > "$TMP/out2" 2>&1; assert_exit 0 $? "$(cat "$TMP/out2")"; [ ! -e "$(dirname "$A")" ]; assert_exit 0 $? "the printed command takes the records and the patch too"; assert_eq 1 "$(git -C "$L" worktree list | wc -l | tr -d ' ')"
  # Removed by hand: the step takes the records that are left. A patch of a dropped slice stays.
  _ahead byhand || { _fail setup; return; }
  echo node_modules >> "$L/.git/info/exclude"; mkdir "$A/node_modules"; echo x > "$A/node_modules/f"; echo x > "$A/added"
  RC=0; _from "$L" remove "$A" > "$TMP/out" 2>&1 || RC=$?; assert_exit 1 "$RC"; assert_file_contains "still open" "$TMP/out"
  _close; _land; git -C "$L" worktree remove --force "$A"; _from "$L" remove "$A"; assert_exit 0 $?; [ ! -e "$(dirname "$A")" ]; assert_exit 0 $?
  _ahead given || { _fail setup; return; }
  echo node_modules >> "$L/.git/info/exclude"; mkdir "$A/node_modules"; echo x > "$A/node_modules/f"; echo mine > "$A/added"
  _from "$L" drop "$A" > "$TMP/out" 2>&1; [ -d "$A" ]; assert_exit 0 $?; _from "$L" remove "$A" > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"; [ ! -d "$A" ] && grep -q '^+mine' "$A.patch"; assert_exit 0 $? "its patch stays"
}

test_land_keeps_a_worktree_that_holds_more() {
  local c
  local why
  for c in "ignored:files that Git ignores: ignored" "staged:other staged changes" "commits:it made commits" "private:a private path: .claude/settings.local.json"; do
    why="${c#*:}"; c="${c%%:*}"; _ahead "more-$c" || { _fail "setup $c"; return; }
    echo x > "$A/added"
    case "$c" in
      ignored) echo secret > "$A/ignored" ;;
      staged)  echo first > "$A/nested/file"; git -C "$A" add nested/file; echo second > "$A/nested/file" ;;
      commits) echo c > "$A/c"; git -C "$A" add c; _commit "$A"; git -C "$A" reset -q --hard HEAD~1; echo x > "$A/added" ;;
      private) mkdir -p "$A/.claude"; echo '{}' > "$A/.claude/settings.local.json" ;;
    esac
    _close; _land
    assert_exit 0 "$RC" "$c: $(cat "$TMP/out")"; assert_eq x "$(cat "$L/added")" "$c: it landed"
    assert_file_contains "kept the worktree: " "$TMP/out" "$c"; assert_file_contains "$why" "$TMP/out" "$c"; [ -d "$A" ]; assert_exit 0 $? "$c"
    assert_eq "" "$("$SLICES" left "$R")" "$c: it is not open any more"
    _land; assert_exit 1 "$RC" "$c: never twice"; assert_file_contains "has landed already" "$TMP/out"
  done
  _ahead nothing || { _fail setup; return; }
  _close; _land; assert_exit 0 "$RC" "a slice without changes: $(cat "$TMP/out")"; [ ! -d "$A" ]; assert_exit 0 $?
}

_start() {   # _start <dir> <name>... — a lead and its `start` slices; sets L and A (the first)
  L="$TMP/$1"; shift
  _slice_repo "$L" || return 1; L=$(git -C "$L" rev-parse --show-toplevel)
  A=$(_from "$L" start "$@" 2>/dev/null) && A=$(printf '%s\n' "$A" | sed -n 1p)
}

test_land_takes_a_start_slice_onto_a_moved_lead() {
  local B before; _start moved api ui || { _fail setup; return; }; B="$(dirname "$A")/ui"
  echo api > "$A/nested/file"; echo ui > "$B/old"; echo built > "$B/ignored"
  _from "$L" patch "$A" > "$TMP/out" 2>&1; assert_exit 0 $?
  echo moved > "$L/other"; git -C "$L" add other; before=$(git -C "$L" ls-files --stage | cksum)
  _from "$L" patch "$A" > /dev/null 2> "$TMP/out"; assert_exit 1 $?; assert_file_contains "use land" "$TMP/out"
  _land; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_eq "api moved" "$(cat "$L/nested/file" "$L/other" | tr '\n' ' ' | sed 's/ $//')"
  assert_eq "$before" "$(git -C "$L" ls-files --stage | cksum)" "the index is untouched"; [ ! -d "$A" ]; assert_exit 0 $?
  A=$B; _land; assert_exit 0 "$RC"; assert_file_contains "kept the worktree: it holds files that Git ignores" "$TMP/out"
  echo review > "$L/old"; _land; assert_exit 1 "$RC" "never twice"; assert_file_contains "has landed already" "$TMP/out"; assert_eq review "$(cat "$L/old")"
  _start clash api ui || { _fail setup; return; }
  echo slice > "$A/old"; echo lead > "$L/old"
  _from "$L" land --3way "$A" > "$TMP/out" 2>&1; assert_exit 1 $?; assert_file_contains "is for a slice of ahead" "$TMP/out"
  _land; assert_exit 1 "$RC"; assert_file_not_contains "land --3way" "$TMP/out"; assert_eq lead "$(cat "$L/old")"
}

test_a_half_made_ahead_group_never_passes_for_a_start_slice() {
  local real; _ahead half || { _fail setup; return; }
  real=$(command -v git); mkdir -p "$TMP/fake2"
  printf '#!/bin/sh\ncase "$*" in "worktree add"*second*) exit 1 ;; esac\nexec "%s" "$@"\n' "$real" > "$TMP/fake2/git"; chmod +x "$TMP/fake2/git"
  ( PATH="$TMP/fake2:$PATH"; _from "$L" ahead "$R" g1 first second ) > "$TMP/out" 2>&1; assert_exit 1 $? "the second worktree fails"
  A=$(ls -d "$TMP/half"/.koji-slices.*/first); echo x > "$A/added"
  _land; assert_exit 1 "$RC"; assert_file_contains "ahead did not finish" "$TMP/out"; [ ! -e "$L/added" ]; assert_exit 0 $?
}

# Lead and slice change the same lines. The lead gets the marks; its index stays as it is.
test_land_3way_leaves_marks_and_the_next_land_closes() {
  local index n; _ahead marks two gone exec || { _fail setup; return; }
  sed 's/^5$/slice5/;s/^30$/slice30/' "$L/long" > "$A/long"; printf 'a\nslice\n' > "$A/both"; printf 'bin\0slice' > "$A/pic"; echo slice > "$A/gone"; echo clean > "$A/added"
  sed 's/^5$/fix5/;s/^30$/fix30/' "$L/long" > "$TMP/l"; cp "$TMP/l" "$L/long"; printf 'a\nlead\n' > "$L/both"; printf 'bin\0lead' > "$L/pic"; rm "$L/gone"; git -C "$L" add long
  chmod +x "$A/exec"; echo slice > "$A/exec"; echo lead > "$L/exec"
  _close; index=$(git -C "$L" ls-files --stage | cksum); n=$(_lead_now); _land
  assert_exit 1 "$RC"; assert_file_contains "land --3way" "$TMP/out" "it names the way out"; _same_lead "$n" "nothing applied"
  _from "$L" land --3way "$A" > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"
  assert_eq "2 2 2" "$(grep -c '^<<<<<<< lead' "$L/long") $(grep -c '^=======$' "$L/long") $(grep -c '^>>>>>>> slice (koji .*/next)' "$L/long")" "both hunks"
  assert_file_contains "slice30" "$L/long"; assert_file_contains "fix30" "$L/long"; assert_file_contains "<<<<<<< lead" "$L/both" "both added it"
  assert_eq clean "$(cat "$L/added")" "what merges is merged"; cmp -s "$L/pic" <(printf 'bin\0lead'); assert_exit 0 $? "binary: the lead's"
  [ ! -e "$L/gone" ] && [ -x "$L/exec" ]; assert_exit 0 $? "deleted in the lead stays so; one side's new mode is taken"
  assert_file_contains "kept its own version: gone" "$TMP/out"; assert_file_contains "kept its own version: pic" "$TMP/out"
  assert_eq "$index" "$(git -C "$L" ls-files --stage | cksum)" "the lead's index is untouched"
  assert_contains "$A" "$("$SLICES" left "$R")" "still open: Step 3 stops"
  n=$(cksum "$L/long"); _from "$L" land --3way "$A" > "$TMP/out" 2>&1; assert_exit 1 $? "never marks inside marks"
  assert_file_contains "conflict marks are still in the lead" "$TMP/out"; assert_eq "$n" "$(cksum "$L/long")"
  for n in long both exec; do grep -v -e '^<<<<<<<' -e '^=======' -e '^>>>>>>>' "$L/$n" > "$TMP/l"; cat "$TMP/l" > "$L/$n"; done
  echo later >> "$A/long"; _land; assert_exit 1 "$RC"; assert_file_contains "changed after its merge" "$TMP/out"
  sed '$d' "$A/long" > "$TMP/l"; cat "$TMP/l" > "$A/long"; n=$(_lead_now); _land; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  _same_lead "$n" "closing changes nothing"; assert_file_contains "  gone" "$TMP/out" "it names them again"
  assert_eq "" "$("$SLICES" left "$R")"; [ ! -d "$A" ] && [ -s "$A.patch" ]; assert_exit 0 $? "the patch stays for what had no marks"
}

test_land_3way_refuses_a_folder_against_a_file() {
  local n; _ahead dirfile || { _fail setup; return; }
  echo slice > "$A/V"; mkdir "$L/V"; echo lead > "$L/V/more"; _close; n=$(_lead_now)
  _from "$L" land --3way "$A" > "$TMP/out" 2>&1; assert_exit 1 $?; _same_lead "$n" "nothing applied"; assert_eq lead "$(cat "$L/V/more")"
  _ahead filedir || { _fail setup; return; }
  mkdir "$A/V"; echo slice > "$A/V/more"; echo lead > "$L/V"; _close; n=$(_lead_now)
  _from "$L" land --3way "$A" > "$TMP/out" 2>&1; assert_exit 1 $?; _same_lead "$n" "nothing applied"; assert_eq lead "$(cat "$L/V")"
  rm "$L/V"; _land; assert_exit 0 "$RC" "a refusal leaves no state: $(cat "$TMP/out")"
}

test_drop_closes_the_record_whatever_the_worktree_holds() {
  local g; _drop() { RC=0; _from "$L" drop "$A" > "$TMP/out" 2>&1 || RC=$?; }
  _ahead drop-plain || { _fail setup; return; }
  echo wip > "$A/added"; _drop; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_eq "" "$("$SLICES" left "$R")"
  [ ! -d "$A" ] && grep -q '^+wip' "$A.patch" && [ ! -e "$L/added" ]; assert_exit 0 $? "its patch stays, the lead does not change"
  _drop; assert_exit 1 "$RC" "never twice"
  _ahead drop-commit || { _fail setup; return; }
  echo wip > "$A/old"; _commit "$A"; _drop; assert_exit 0 "$RC"; assert_eq "" "$("$SLICES" left "$R")"
  [ -d "$A" ]; assert_exit 0 $? "a commit: the worktree stays"; assert_file_contains "kept the worktree" "$TMP/out"
  _ahead drop-ignored || { _fail setup; return; }
  echo wip > "$A/old"; echo secret > "$A/ignored"; _drop; assert_exit 0 "$RC"; assert_eq secret "$(cat "$A/ignored")"; assert_eq "" "$("$SLICES" left "$R")"
  _ahead drop-gone || { _fail setup; return; }
  git -C "$L" worktree remove --force "$A"; _drop; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_eq "" "$("$SLICES" left "$R")"
  _ahead drop-norun || { _fail setup; return; }
  echo wip > "$A/old"; echo x > "$A/ignored"; rm -r "$R"; _drop; assert_exit 0 "$RC" "$(cat "$TMP/out")"
  mkdir "$R.next"; assert_eq "" "$(_from "$L" earlier "$R.next")" "no later run names it"
  _ahead drop-marks || { _fail setup; return; }
  echo slice > "$A/old"; echo lead > "$L/old"; _close; _from "$L" land --3way "$A" > /dev/null 2>&1; _drop
  assert_exit 1 "$RC" "Step 3 must not commit the marks"; assert_file_contains "conflict marks of this slice are still in the lead" "$TMP/out"; assert_contains "$A" "$("$SLICES" left "$R")"
  mv "$L/old" "$L/renamed"; _drop; assert_exit 1 "$RC" "also in a file that moved"; assert_file_contains "  renamed" "$TMP/out"
  echo lead > "$L/renamed"; _drop; assert_exit 0 "$RC" "$(cat "$TMP/out")"; assert_eq "" "$("$SLICES" left "$R")"; assert_file_contains "+slice" "$A.patch"
  _start drop-start api ui || { _fail setup; return; }
  _from "$L" drop "$A" > "$TMP/out" 2>&1; assert_exit 0 $?; [ ! -d "$A" ]; assert_exit 0 $?
  _from "$L" drop "$(dirname "$A")/nope" > "$TMP/out" 2>&1; assert_exit 1 $? "no such slice"
}

# The search for marks says "none" only when it has read every file Git could commit.
test_marks_in_a_utf16_file_hold_a_slice_open() {
  local how; _u16() { iconv -f UTF-8 -t UTF-16LE; }
  for how in land drop; do
    _ahead "u16-$how" || { _fail setup; return; }
    echo 'old working-tree-encoding=UTF-16LE' > "$L/.git/info/attributes"
    echo slice | _u16 > "$A/old"; echo lead | _u16 > "$L/old"; _close
    _from "$L" land --3way "$A" > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"
    iconv -f UTF-16LE -t UTF-8 "$L/old" > "$TMP/old8"; assert_file_contains "<<<<<<< lead" "$TMP/old8" "git wrote the marks in UTF-16"
    RC=0; _from "$L" "$how" "$A" > "$TMP/out" 2>&1 || RC=$?; assert_exit 1 "$RC" "$how: the marks are still there"; assert_file_contains "  old" "$TMP/out"
    echo lead | _u16 > "$L/old"; RC=0; _from "$L" "$how" "$A" > "$TMP/out" 2>&1 || RC=$?; assert_exit 0 "$RC" "$how: $(cat "$TMP/out")"
  done
}
test_a_search_for_marks_that_fails_never_closes_a_slice() {
  local how n; _slice() { RC=0; _from "$L" "$1" "$A" > "$TMP/out" 2>&1 || RC=$?; }
  for how in land drop; do
    _ahead "search-$how" two bin gone || { _fail setup; return; }
    echo slice > "$A/old"; echo lead > "$L/old"; _close
    _from "$L" land --3way "$A" > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"; assert_file_contains "<<<<<<< lead" "$L/old"
    # What holds no text: a deleted file, a folder in a file's place, a link to nothing, one to a folder, a binary file.
    rm "$L/gone" "$L/two"; mkdir "$L/two"; ln -s nowhere "$L/dangling"; ln -s . "$L/loop"; printf 'a\0\377b\n' > "$L/bin"
    if [ "$(id -u)" != 0 ]; then
      mv "$L/old" "$L/hidden"; chmod 000 "$L/hidden"; _slice "$how"; chmod 644 "$L/hidden"; mv "$L/hidden" "$L/old"
      assert_exit 1 "$RC" "$how: a file it cannot read"; assert_file_contains "hidden" "$TMP/out" "$how names it"
      assert_contains "$A" "$("$SLICES" left "$R")" "$how: still open"
    fi
    _slice "$how"; assert_exit 1 "$RC" "$how: the marks are still there"; assert_file_contains "  old" "$TMP/out"
    echo lead > "$L/old"; _slice "$how"; assert_exit 0 "$RC" "$how: $(cat "$TMP/out")"; assert_eq "" "$("$SLICES" left "$R")"
  done
}

test_a_merge_with_marks_never_loses_the_only_copy() {
  local n; _ahead undo || { _fail setup; return; }
  sed 's/^5$/slice/;s/^30$/clean/' "$L/long" > "$A/long"; sed 's/^5$/fix/' "$L/long" > "$TMP/l"; cp "$TMP/l" "$L/long"; _close
  _from "$L" land --3way "$A" > "$TMP/out" 2>&1; assert_exit 0 $?; assert_file_contains clean "$L/long"
  cp "$TMP/l" "$L/long"; _land; assert_exit 0 "$RC"; [ ! -d "$A" ]; assert_exit 0 $?   # the lead took its own file back
  assert_file_contains "+clean" "$A.patch" "the slice's side stays in the patch"; assert_file_contains "$A.patch" "$TMP/out"
}

test_a_land_3way_that_was_stopped_can_go_on() {
  local m now tree after; _ahead stopped || { _fail setup; return; }; m="$(dirname "$A")/.marks-next"
  echo slice > "$A/old"; echo lead > "$L/old"; _close
  _from "$L" land --3way "$A" > "$TMP/out" 2>&1; assert_exit 0 $?; read -r _ tree now after < "$m"
  sed '1s/^applied/applying/' "$m" > "$TMP/m"; cp "$TMP/m" "$m"
  _land; assert_exit 1 "$RC"; assert_file_contains "conflict marks are still in" "$TMP/out" "stopped after the apply: go on"
  echo lead > "$L/old"; _from "$L" land --3way "$A" > "$TMP/out" 2>&1; assert_exit 0 $? "stopped before it: merge again"; assert_file_contains "<<<<<<< lead" "$L/old"
  cp "$TMP/m" "$m"; echo half > "$L/old"; _land; assert_exit 1 "$RC"; assert_file_contains "git diff $now" "$TMP/out" "in between: say where to look"
}

test_only_the_marks_of_this_slice_hold_it_open() {
  local B; _ahead two-marks || { _fail setup; return; }
  B=$(_from "$L" ahead "$R" g1 next2 2>/dev/null)
  echo a > "$A/old"; echo b > "$B/one"; echo lead > "$L/old"; echo lead > "$L/one"
  printf '<<<<<<< lead\nx\n=======\ny\n>>>>>>> slice next\n' > "$L/fixture"   # someone's own text
  _close; _from "$L" land --3way "$A" > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"
  _from "$L" land --3way "$B" > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"
  echo done > "$L/old"; git -C "$L" config submodule.recurse true
  _land; assert_exit 0 "$RC" "the other slice's marks and a fixture do not count: $(cat "$TMP/out")"
  A=$B; _land; assert_exit 1 "$RC"; assert_eq "  one" "$(grep '^  ' "$TMP/out")"
  # A tracked file that an ignore rule also matches can still be committed.
  mv "$L/one" "$L/one.log"; git -C "$L" add one.log; echo '*.log' >> "$L/.gitignore"
  _land; assert_exit 1 "$RC"; assert_file_contains "  one.log" "$TMP/out"
}

# 0.22.2: a project with submodules. A slice has their folders, empty; its patch cannot hold what is in one.
_sub() { git -c protocol.file.allow=always -c user.name=test -c user.email=t@test.invalid -c commit.gpgsign=false "$@"; }
_sub_repo() {   # _sub_repo <folder> → $L, a lead with the submodule vendor/up
  L="$TMP/$1/lead"; mkdir -p "$TMP/$1"; _slice_repo "$TMP/$1/up" && _slice_repo "$L" &&
    _sub -C "$L" submodule --quiet add "$TMP/$1/up" vendor/up && _sub -C "$L" commit -qm "add a submodule"
}
test_a_project_with_submodules_can_use_slices() {
  _sub_repo subs || { _fail setup; return; }
  local api ui
  api=$(_from "$L" start api ui 2> "$TMP/err") || { _fail "start: $(cat "$TMP/err")"; return; }
  ui=$(printf '%s\n' "$api" | sed -n 2p); api=$(printf '%s\n' "$api" | sed -n 1p)
  assert_file_contains "submodules" "$TMP/err"; assert_eq "" "$(ls -A "$api/vendor/up")" "empty in a slice"
  echo api > "$api/nested/file"; echo ui > "$ui/old"
  # The lead moves the submodule meanwhile: the slice still has the base's, so both stay.
  echo two > "$TMP/subs/up/old"; _commit "$TMP/subs/up"; _sub -C "$L/vendor/up" pull -q || { _fail pull; return; }
  _sub -C "$L" add vendor/up; _sub -C "$L" commit -qm "move it"
  _from "$L" land "$api" > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"
  assert_eq api "$(cat "$L/nested/file")"; [ ! -d "$api" ]; assert_exit 0 $? "the worktree goes: $(cat "$TMP/out")"
  assert_eq two "$(cat "$L/vendor/up/old")"; assert_eq " M nested/file" "$(git -C "$L" status --porcelain)" "the submodule did not move"
  # A clean checkout in the slice, made for a build: the work lands, the worktree stays.
  _sub -C "$ui" submodule --quiet update --init 2>/dev/null || { _fail "submodule update"; return; }
  _from "$L" land "$ui" > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"
  assert_eq ui "$(cat "$L/old")"; assert_file_contains "kept the worktree: a submodule is checked out in it: vendor/up" "$TMP/out"; [ -d "$ui" ]; assert_exit 0 $?
}
test_a_submodule_can_hold_the_local_settings() {
  _sub_repo settings || { _fail setup; return; }
  _sub -C "$L" submodule --quiet add "$TMP/settings/up" .claude && _sub -C "$L" commit -qm "share the settings" || { _fail add; return; }
  echo '{"mine": 1}' > "$L/.claude/settings.local.json"
  local s; s=$(_from "$L" start one 2> "$TMP/err") || { _fail "start: $(cat "$TMP/err")"; return; }
  echo one > "$s/old"; _from "$L" land "$s" > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"; assert_eq one "$(cat "$L/old")"; assert_eq '{"mine": 1}' "$(cat "$L/.claude/settings.local.json")"
}
test_a_project_with_submodules_can_build_ahead() {
  _sub_repo aheads || { _fail setup; return; }
  R="$TMP/aheads-run"; mkdir -p "$R"; L=$(git -C "$L" rev-parse --show-toplevel); echo segment > "$L/one"
  ( cd "$L" && "$KOJI/bin/koji-loop" start "$R" gate-g1 gate 1 && "$KOJI/bin/koji-tree-snapshot" capture "$R/gate-g1-attempt-0.tree" ) > /dev/null; git -C "$L" add -A   # as prepare does
  A=$(_from "$L" ahead "$R" g1 next 2> "$TMP/err") || { _fail "ahead: $(cat "$TMP/err")"; return; }
  echo next > "$A/two"; echo 0123456789 > "$R/gate-g1-snapshot.txt"; _from "$L" land "$A" > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"; assert_eq next "$(cat "$L/two")"; [ ! -d "$A" ]; assert_exit 0 $? "$(cat "$TMP/out")"
}
test_a_review_shows_a_submodule_that_moved() {
  _sub_repo shown || { _fail setup; return; }
  echo two > "$TMP/shown/up/old"; _commit "$TMP/shown/up"; _sub -C "$L/vendor/up" pull -q; _sub -C "$L" add vendor/up; git -C "$L" config diff.ignoreSubmodules all
  assert_contains "Subproject commit" "$("$KOJI/bin/koji-review-diff" -C "$L" --cached)" "whatever the user's own setting says"
  local a b; a=$( cd "$L" && "$KOJI/bin/koji-tree-fingerprint"; "$KOJI/bin/koji-tree-fingerprint" --cached )
  git -C "$L/vendor/up" checkout -q HEAD~1; b=$( cd "$L" && "$KOJI/bin/koji-tree-fingerprint" ); assert_ne "${a%%$'\n'*}" "$b" "the fingerprint of the files"
  git -C "$L" add vendor/up; b=$( cd "$L" && "$KOJI/bin/koji-tree-fingerprint" --cached ); assert_ne "${a##*$'\n'}" "$b" "and of the index"
  echo stray > "$L/vendor/up/stray"; assert_not_contains dirty "$("$KOJI/bin/koji-review-diff" -C "$L" HEAD)" "a stray file in it is no change"
}
test_a_submodule_that_git_ignores_never_gives_a_slice_the_old_commit() {
  _sub_repo unseen || { _fail setup; return; }
  local s; git -C "$L" config -f .gitmodules submodule.vendor/up.ignore all; _sub -C "$L" commit -qam ignore
  s=$(_from "$L" start before 2>/dev/null); echo x > "$s/nested/file"
  echo two > "$L/vendor/up/old"; _commit "$L/vendor/up"; _from "$L" patch "$s" > "$TMP/out" 2>&1
  cp "$L/.git/index" "$TMP/index"; GIT_INDEX_FILE="$TMP/index" git -C "$L" add -A
  [ "$(GIT_INDEX_FILE="$TMP/index" git -C "$L" rev-parse :vendor/up)" != "$(git -C "$L/vendor/up" rev-parse HEAD)" ] || return 0   # an older Git stages the move
  assert_file_contains "the lead changed" "$TMP/out"
  _from "$L" start after > "$TMP/out" 2>&1; assert_exit 1 $?; assert_file_contains "this submodule moved: vendor/up" "$TMP/out"
  git -C "$L" add -f vendor/up; _from "$L" start after > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"
}
test_work_in_a_submodule_of_a_slice_is_never_lost() {
  _sub_repo lost || { _fail setup; return; }
  local s how
  for how in file edit move ignored; do
    s=$(_from "$L" start "$how" 2>/dev/null) || { _fail "start $how"; return; }
    echo "$how" > "$s/nested/file"
    [ "$how" = file ] || _sub -C "$s" submodule --quiet update --init 2>/dev/null
    [ "$how" != edit ] || { git -C "$s/vendor/up" config status.showUntrackedFiles no; echo x > "$s/vendor/up/hidden.c"; }
    case "$how" in
      file) echo x > "$s/vendor/up/new.c" ;;
      edit) ;;   # one new file, and Git is told to be silent about such files
      move) echo x > "$s/vendor/up/old"; _commit "$s/vendor/up" ;;
      ignored) _sub -C "$s" config submodule.vendor/up.ignore all; echo x > "$s/vendor/up/old"; _commit "$s/vendor/up" ;;   # Git hides the move then
    esac
    _from "$L" land "$s" > "$TMP/out" 2>&1; assert_exit 1 $? "$how: $(cat "$TMP/out")"
    assert_file_contains "submodule" "$TMP/out" "$how"; assert_eq original "$(cat "$L/nested/file")" "$how: nothing applied"
    _from "$L" drop "$s" > "$TMP/out" 2>&1; assert_file_contains "kept the worktree" "$TMP/out" "$how"; [ -d "$s/vendor/up" ]; assert_exit 0 $? "$how"
  done
  _sub -C "$L" config --unset submodule.vendor/up.ignore
  # An edit that the submodule's index hides.
  s=$(_from "$L" start hidden 2>/dev/null); echo hidden > "$s/nested/file"; _sub -C "$s" submodule --quiet update --init 2>/dev/null
  git -C "$s/vendor/up" update-index --assume-unchanged old; echo x > "$s/vendor/up/old"; _from "$L" land "$s" > "$TMP/out" 2>&1; assert_exit 1 $? "$(cat "$TMP/out")"; assert_eq original "$(cat "$L/nested/file")"
  # A submodule in the submodule, not checked out: Git says nothing of a file in its folder.
  _slice_repo "$TMP/lost/deep" && _sub -C "$TMP/lost/up" submodule --quiet add "$TMP/lost/deep" deep && _sub -C "$TMP/lost/up" commit -qm deep && _sub -C "$L/vendor/up" pull -q && _sub -C "$L" add vendor/up && _sub -C "$L" commit -qm "move it" || { _fail "nested setup"; return; }
  s=$(_from "$L" start deep 2>/dev/null); echo deep > "$s/nested/file"; _sub -C "$s" submodule --quiet update --init 2>/dev/null; echo x > "$s/vendor/up/deep/new.c"
  _from "$L" land "$s" > "$TMP/out" 2>&1; assert_exit 1 $? "$(cat "$TMP/out")"; assert_file_contains "vendor/up/deep" "$TMP/out"; assert_eq original "$(cat "$L/nested/file")"
  # Checked out, stashed and taken out again: the folder is empty, the stash is in the worktree's Git folder.
  s=$(_from "$L" start stash 2>/dev/null); echo stash > "$s/nested/file"; _sub -C "$s" submodule --quiet update --init 2>/dev/null
  echo x > "$s/vendor/up/old"; _sub -C "$s/vendor/up" stash -q; _sub -C "$s" submodule --quiet deinit vendor/up; assert_eq "" "$(ls -A "$s/vendor/up")"
  _from "$L" land "$s" > "$TMP/out" 2>&1; assert_exit 0 $? "$(cat "$TMP/out")"; assert_file_contains "kept the worktree: it holds the repository of a submodule" "$TMP/out"
  # A repository that nobody made a submodule is none, also when a gate has staged it with all files.
  _slice_repo "$L/stray"; _from "$L" start other > "$TMP/out" 2>&1; assert_exit 1 $?; assert_file_contains "a nested repository cannot be copied into a slice: stray" "$TMP/out"
  git -C "$L" add -A 2>/dev/null; _from "$L" start other > "$TMP/out" 2>&1; assert_exit 1 $?; assert_file_contains "a nested repository cannot be copied into a slice: stray" "$TMP/out"
}
