#!/usr/bin/env bash
# Cross-checkout cleanup and the session baseline. Every path belongs to this case.
SC="$KOJI/bin/koji-scratch"
TMP="$(cd "$TMP" && pwd -P)"

_projects() {
  rm -rf "$TMP"/{a,b,tmp,state,tools,open,paused,release}
  mkdir -p "$TMP/tmp" "$TMP/tools"
  local p
  for p in a b; do
    mkdir "$TMP/$p"
    git -C "$TMP/$p" init -q
    echo 'docs_dir: .koji' > "$TMP/$p/.koji.yaml"
    printf '/out/\n/cache/\n' > "$TMP/$p/.gitignore"
  done
  cat > "$TMP/tools/lsof" <<'EOF'
#!/bin/sh
echo n/dev/null
if [ -e "$TMP/open" ]; then printf 'n%s\n' "$(cat "$TMP/open")"; fi
EOF
  chmod +x "$TMP/tools/lsof"
}
_in() {
  local p="$1"; shift
  ( cd "$TMP/$p" && env KOJI_STATE_DIR="$TMP/state" TMPDIR="${CASE_TMPDIR:-$TMP/tmp}" PATH="$TMP/tools:$PATH" \
       CLAUDE_CODE_SESSION_ID="${SESSION:-test}" "$SC" "$@" )
}

_pause_build_size() {
  cat > "$TMP/tools/du" <<'EOF'
#!/bin/sh
if [ "$3" = "$TMP/tmp/build" ]; then
  : > "$TMP/paused"
  i=0
  while [ ! -e "$TMP/release" ] && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i+1)); done
fi
echo 1
EOF
  chmod +x "$TMP/tools/du"
}

test_shared_lock_covers_the_gap_between_check_and_delete() {
  _projects
  local a="$TMP/tmp/run-a" b="$TMP/tmp/run-b" d="$TMP/tmp/build" pid other i=0
  mkdir "$a" "$b"
  _in a snap "$a" >/dev/null; _in b snap "$b" >/dev/null
  mkdir "$d"; _in a mark "$a" "$d"; : > "$a/koji-done"
  # Hold the first checkout in the size check. The second cannot claim the
  # path, even if the first already checked the run index.
  _pause_build_size
  _in a finish "$a" > "$TMP/finished" & pid=$!
  while [ ! -f "$TMP/paused" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done
  [ -f "$TMP/paused" ] && _ok || _fail "the size check never began"
  _in b mark "$b" "$d" 2>"$TMP/other" & other=$!
  sleep 1
  [ ! -s "$b/made" ] && _ok || _fail "a mark slipped through while removing"
  : > "$TMP/release"
  wait "$pid"; assert_exit 0 $? "first cleanup"
  wait "$other"; assert_exit 2 $? "the second checkout rechecks after the lock"
  [ ! -e "$d" ] && [ ! -s "$b/made" ] && _ok || _fail "a stale mark remained"
}

test_waiting_registration_cannot_claim_a_replacement() {
  local cmd d="$TMP/tmp/build" r="$TMP/tmp/run" stable="$TMP/tmp/stable" out
  for cmd in add mark run; do
    _projects
    mkdir "$r"; _in b snap "$r" >/dev/null
    mkdir "$d" "$stable" "$TMP/state/scratch/.cleanup.lock"
    if [ "$cmd" = run ]; then echo "$r"; else echo "$d"; fi > "$TMP/tools/replace"
    # Replace the original at the first lock wait, then let the waiter enter.
    cat > "$TMP/tools/sleep" <<'EOF'
#!/bin/sh
set -e
p=$(cat "$TMP/tools/replace")
mv "$p" "$p.old"; mkdir "$p"; echo other > "$p/output"
if [ -f "$p.old/snapshot" ]; then cp "$p.old/snapshot" "$p/snapshot"; fi
rmdir "$TMP/state/scratch/.cleanup.lock"
EOF
    chmod +x "$TMP/tools/sleep"
    if [ "$cmd" = add ]; then
      out=$(_in b add "$d" 2>&1)
    else
      out=$(_in b mark "$r" --purpose compile "$stable" "$d" 2>&1)
    fi
    assert_exit 2 $? "$cmd must reject a changed path: $out"
    rm "$TMP/tools/sleep"
    [ ! -s "$r/made" ] && _ok || _fail "$cmd published part of a stale batch"
    assert_not_contains "$d" "$(_in b list)" "no stale build registration"
    : > "$r/koji-done"; _in b clean >/dev/null
    assert_file_contains other "$(cat "$TMP/tools/replace")/output" "$cmd cleanup"
  done
}

test_nested_snap_protects_its_run_before_waiting_for_cleanup() {
  local a="$TMP/tmp/run-a" d="$TMP/tmp/build" r="$TMP/tmp/build/duet-child" pid other i step rc
  for step in register replace caller; do
    _projects
    mkdir "$a"; _in a snap "$a" >/dev/null
    mkdir "$d"; _in a mark "$a" "$d"; : > "$a/koji-done"
    _pause_build_size
    # Signal the first lock wait, without shortening the real timeout.
    cat > "$TMP/tools/sleep" <<'EOF'
#!/bin/sh
if [ "$1" = 1 ] && [ "$TMPDIR" = "$TMP/tmp/build" ]; then : > "$TMP/tools/waiting"; fi
exec /bin/sleep "$@"
EOF
    chmod +x "$TMP/tools/sleep"
    _in a finish "$a" > "$TMP/finished" & pid=$!
    i=0; while [ ! -f "$TMP/paused" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done
    mkdir "$r"; echo prepared > "$r/diff.patch"
    if [ "$step" = caller ]; then
      sed -n '/koji-scratch snap "$RUN_DIR"/p' "$(_code_of duet-review)" > "$TMP/setup.sh"
      echo 'echo reviewed > "$RUN_DIR/diff.patch"' >> "$TMP/setup.sh"
      (cd "$TMP/b" && KOJI_STATE_DIR="$TMP/state" TMPDIR="$d" PATH="$TMP/tools:$PATH" \
        KOJI_SKILLS="$KOJI" KB="$KOJI/bin" RUN_DIR="$r" bash "$TMP/setup.sh") > "$TMP/snap" 2>&1 & other=$!
    else
      CASE_TMPDIR="$d" _in b snap "$r" > "$TMP/snap" 2>&1 & other=$!
    fi
    i=0; while [ ! -f "$TMP/tools/waiting" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done
    [ -f "$TMP/tools/waiting" ] && [ -s "$r/.koji-unregistered" ] && [ ! -e "$r/snapshot" ] &&
      _ok || _fail "the child was not protected during the lock wait"
    if [ "$step" != register ]; then mv "$r" "$r.old"; mkdir "$r"; fi
    : > "$TMP/release"
    wait "$pid"; assert_exit 0 $? "marked parent cleanup"
    assert_file_contains "unregistered run" "$TMP/finished"
    wait "$other"; rc=$?
    if [ "$step" = register ]; then
      assert_exit 0 "$rc" "snap obtained the lock without timing out"
      assert_file_contains prepared "$r/diff.patch"
      [ -s "$r/snapshot" ] && [ ! -e "$r/.koji-unregistered" ] && _ok || _fail "registration did not finish"
    else
      if [ "$step" = caller ]; then
        assert_exit 1 "$rc" "the actual review setup stops before writing its diff"
      else
        assert_exit 2 "$rc" "a replacement cannot inherit the pending registration"
      fi
      assert_file_contains prepared "$r.old/diff.patch"
      [ -d "$r" ] && [ -z "$(ls -A "$r")" ] && _ok || _fail "snap wrote into a replacement"
    fi
  done
}

test_fallback_rechecks_the_ignore_rule_after_waiting() {
  _projects
  local r="$TMP/a/out/duet-review"
  mkdir -p "$r" "$TMP/state/scratch/.cleanup.lock"
  cat > "$TMP/tools/sleep" <<'EOF'
#!/bin/sh
if [ "$1" = 1 ]; then
  : > "$TMP/a/.gitignore"
  rmdir "$TMP/state/scratch/.cleanup.lock"
fi
EOF
  chmod +x "$TMP/tools/sleep"
  CASE_TMPDIR="$TMP/a/out" _in a snap "$r" --allow-unregistered > "$TMP/setup-log" 2>&1
  assert_exit 3 $? "a matching marker cannot restore eligibility after the ignore rule changed"
  assert_file_contains 'not ignored by git' "$TMP/setup-log"
  [ ! -e "$r/snapshot" ] && _ok || _fail 'unignored run was registered'
}

test_skill_setup_requires_a_verified_folder_but_allows_read_only_state() {
  _projects
  local skill r
  for skill in duet-impl duet-plan duet-review plan-triangulate-review triangulate; do
    sed -n '/koji-scratch snap "$RUN_DIR"/p' "$(_code_of "$skill")" > "$TMP/snap.sh"
    echo 'echo prepared > "$RUN_DIR/started-test"' >> "$TMP/snap.sh"
    r="$TMP/tmp/$skill"
    mkdir "$r"
    (cd "$TMP/a" && KOJI_STATE_DIR="$TMP/a/.koji.yaml" TMPDIR="$TMP/tmp" KOJI_SKILLS="$KOJI" KB="$KOJI/bin" \
      RUN_DIR="$r" bash "$TMP/snap.sh") >/dev/null 2>&1
    assert_exit 0 $? "allow $skill with a valid fallback marker"
    [ -s "$r/.koji-unregistered" ] && [ -s "$r/started-test" ] && _ok || _fail "missing fallback for $skill"
    rm "$r/started-test"; echo foreign > "$r/.koji-unregistered"
    (cd "$TMP/a" && KOJI_STATE_DIR="$TMP/state" TMPDIR="$TMP/tmp" KOJI_SKILLS="$KOJI" KB="$KOJI/bin" \
      RUN_DIR="$r" bash "$TMP/snap.sh") >/dev/null 2>&1
    assert_exit 1 $? "stop $skill on a foreign marker"
    [ ! -e "$r/started-test" ] && _ok || _fail "$skill wrote into the unverified folder"
  done
}

test_registered_build_waits_for_other_checkouts_and_open_files() {
  _projects
  local d="$TMP/tmp/build" r="$TMP/tmp/run-b" out
  mkdir "$r"; _in b snap "$r" >/dev/null
  mkdir "$d"; _in b mark "$r" "$d"; _in a add "$d" --purpose compiler
  out=$(_in a clean)
  assert_contains "another run" "$out"
  [ -d "$d" ] && _ok || _fail "removed a path used by the second checkout"
  : > "$r/koji-done"; echo "$d/log" > "$TMP/open"
  out=$(_in a clean); assert_contains "in use" "$out"
  [ -d "$d" ] && _ok || _fail "removed an open path"
  rm "$TMP/open"; _in a clean >/dev/null
  [ ! -e "$d" ] && _ok || _fail "did not release a finished build"
}

test_report_names_the_checkout_run_and_purpose() {
  _projects
  local d="$TMP/tmp/build" r="$TMP/tmp/run-a" out log
  mkdir "$r"; _in a snap "$r" >/dev/null
  mkdir "$d"; _in a mark "$r" --purpose "app bundle" "$d"
  : > "$r/koji-done"; out=$(_in a finish "$r")
  assert_contains "record: " "$out"
  log="${out##*record: }"
  [ -s "$log" ] || { _fail "no report"; return; }
  awk -F '\t' -v d="$d" -v ck="$TMP/a" '$2=="removed" && $4==d && $5!="" && $6=="run-a" && $7==ck && $8=="app bundle" {n++} END {exit n!=1}' "$log"
  assert_exit 0 $? "one explained cleanup decision"
  assert_file_contains "$r" "$log" "the run directory has a decision too"
}

test_watch_lists_only_new_ignored_and_explicit_outputs() {
  _projects
  local out log before
  mkdir "$TMP/a/cache" "$TMP/tmp/jobs"
  _in a watch; assert_exit 0 $? "watch"
  _in a watch "$TMP/tmp/jobs"; assert_exit 0 $? "explicit private output"
  mkdir "$TMP/a/out" "$TMP/tmp/jobs/manual" "$TMP/tmp/private"; echo x > "$TMP/a/code"
  _in a watch
  assert_not_contains "/jobs/manual" "$(SESSION=other _in a clean)"
  assert_not_contains "/jobs/manual" "$(_in b clean)"
  out=$(_in a clean --dry-run)
  assert_contains "/jobs/manual" "$out"
  out=$(_in a clean)
  assert_contains "unregistered" "$out"
  assert_contains "$TMP/a/out" "$out"
  assert_contains "/jobs/manual" "$out"
  assert_not_contains "/cache" "$out"
  assert_not_contains "/code" "$out"
  assert_not_contains "$TMP/tmp/private" "$out"
  log="${out##*record: }"
  assert_file_contains "/jobs/manual" "$log"
  [ -d "$TMP/tmp/jobs/manual" ] && [ -d "$TMP/a/out" ] && _ok || _fail "discovery deleted a file"
  assert_not_contains "/jobs/manual" "$(_in a clean)" "a successful wrap retires the baseline"
}

test_unregistered_review_is_reported_only_to_its_checkout() {
  _projects
  local r="$TMP/tmp/duet-Ab1234" out
  mkdir "$TMP/state" "$r"; chmod 555 "$TMP/state"
  if [ -w "$TMP/state" ]; then chmod 755 "$TMP/state"; echo "  (skip: writable despite mode)"; return; fi
  _in a snap "$r" >/dev/null 2>&1; assert_exit 2 $? "read-only state"
  : > "$r/koji-done"; chmod 755 "$TMP/state"
  mkdir "$TMP/tmp/duet-fake"; : > "$TMP/tmp/duet-fake/koji-done"
  assert_not_contains "$r" "$(_in b clean)"
  out=$(_in a clean)
  assert_contains "$r" "$out"
  assert_not_contains "duet-fake" "$out"
  [ -d "$r" ] && _ok || _fail "a discovered path must stay"
}

test_linux_birth_precision_and_fallback() {
  _projects
  local r="$TMP/tmp/run" out f
  # Supply the Linux stat interface even on a Mac.
  cat > "$TMP/tools/stat" <<'EOF'
#!/bin/sh
case "$2:$3" in
  *:*/run) exec /usr/bin/stat "$@" ;;
  %.9W:*/new) echo 100.800000000 ;;
  %.9W:*/old) echo 100.200000000 ;;
  %.9W:*/uutils) echo 100 ;;
  %.9W:*) exit 1 ;;
  '%W %w':*/uutils) echo '100 1970-01-01 00:01:40.800000009 +0000' ;;
  '%W %w':*) echo '100 -' ;;
  %W:*) echo 100 ;;
  *) exec /usr/bin/stat "$@" ;;
esac
EOF
  chmod +x "$TMP/tools/stat"
  mkdir "$TMP/tools/bin"
  for f in "$KOJI"/bin/*; do [ "${f##*/}" = koji-py ] || ln -s "$f" "$TMP/tools/bin/"; done
  printf '%s\n' '#!/bin/sh' 'case "$2" in *st_birthtime*) exit 1 ;; esac' 'exec "$KOJI/bin/koji-py" "$@"' > "$TMP/tools/bin/koji-py"
  chmod +x "$TMP/tools/bin/koji-py"
  mkdir "$r"; SC="$TMP/tools/bin/koji-scratch" _in a snap "$r" >/dev/null
  mkdir -p "$TMP/a/out"/{new,old,coarse,uutils} "$TMP/tmp/direct"
  echo '100.500000' > "$r/started"
  SC="$TMP/tools/bin/koji-scratch" _in a mark "$r" "$TMP/a/out"/{new,old,coarse,uutils} "$TMP/tmp/direct"
  : > "$r/koji-done"; out=$(SC="$TMP/tools/bin/koji-scratch" _in a finish "$r")
  [ ! -d "$TMP/a/out/new" ] && _ok || _fail "lost timestamp precision: $out"
  [ ! -d "$TMP/a/out/uutils" ] && _ok || _fail "lost the uutils timestamp fraction: $out"
  [ -d "$TMP/a/out/old" ] && _ok || _fail "ignored an earlier timestamp"
  [ -d "$TMP/a/out/coarse" ] && _ok || _fail "guessed an ambiguous birth time"
  [ ! -d "$TMP/tmp/direct" ] && _ok || _fail "ignored the complete root snapshot: $out"
}

test_hidden_checkout_registration_protects_a_marked_path() {
  _projects
  local d="$TMP/tmp/shared" r="$TMP/tmp/duet-new" out
  mv "$TMP/b" "$TMP/.worktree"
  mkdir "$r"; _in a snap "$r" >/dev/null
  mkdir "$d"; _in a mark "$r" "$d"; _in .worktree add "$d"
  : > "$r/koji-done"
  out=$(_in a finish "$r")
  [ -d "$d" ] && _ok || _fail "deleted another checkout's output: $out"
  _in .worktree clean >/dev/null
  [ ! -d "$d" ] && _ok || _fail "the hidden checkout could not release its own output"
}

test_shared_build_waits_for_the_last_registration_in_either_order() {
  local first last d="$TMP/tmp/shared" out
  for first in a b; do
    _projects
    last=a; [ "$first" = a ] && last=b
    mkdir "$d"; _in a add "$d"; _in b add "$d"
    _in "$first" clean --dry-run >/dev/null
    assert_contains "$d" "$(_in "$first" list)" "a dry run releases no claims"
    out=$(_in "$first" clean)
    [ -d "$d" ] && _ok || _fail "first cleanup removed shared output: $out"
    assert_not_contains "$d" "$(_in "$first" list)" "first owner retires its claim"
    assert_contains "$d" "$(_in "$last" list)" "second claim remains"
    out=$(_in "$last" clean)
    [ ! -e "$d" ] && _ok || _fail "last owner did not remove shared output: $out"
  done
}

test_case_variants_clean_by_identity_in_either_order() {
  local first last x y
  for first in a b; do
    _projects
    x="$TMP/tmp/Build"; y="$TMP/tmp/build"; last=b
    if [ "$first" = b ]; then x="$TMP/tmp/build"; y="$TMP/tmp/Build"; last=a; fi
    mkdir "$x"; [ -d "$y" ] || mkdir "$y"
    _in "$first" add "$x"; _in "$last" add "$y"
    _in "$first" clean >/dev/null
    [ -d "$y" ] && _ok || _fail "removed the other owner's directory"
    assert_not_contains "$x" "$(_in "$first" list)" "a distinct directory or a released claim"
    _in "$last" clean >/dev/null
    [ ! -e "$x" ] && [ ! -e "$y" ] && _ok || _fail "case variants blocked both owners"
  done
}

test_file_aliases_protect_registrations_and_live_marks() {
  _projects
  # APFS accepts both Unicode spellings for a single directory entry.
  local x="$TMP/tmp/$(printf 'caf\303\251.txt')" y="$TMP/tmp/$(printf 'cafe\314\201.txt')" r="$TMP/tmp/duet-alias"
  : > "$x"
  [ "$x" -ef "$y" ] || { echo "  (skip: no Unicode filename aliases)"; return; }
  _in a add "$x"; _in b add "$y"
  _in a clean >/dev/null
  [ -f "$y" ] && _ok || _fail "removed a file registered through an alias"
  _in b clean >/dev/null
  [ ! -e "$x" ] && _ok || _fail "the last owner was blocked"
  mkdir "$r"; _in b snap "$r" >/dev/null
  : > "$x"; _in b mark "$r" "$y"; _in a add "$x"
  _in a clean >/dev/null
  [ -f "$y" ] && _ok || _fail "removed a file marked through an alias"
}

test_nested_build_releases_only_to_a_matching_parent_registration() {
  local first d="$TMP/tmp/build" out
  for first in a b; do
    _projects
    mkdir -p "$d/results"; : > "$d/results/log"
    _in a add "$d"; _in b add "$d/results"
    if [ "$first" = a ]; then
      _in a clean >/dev/null
      assert_contains "$d" "$(_in a list)" "the parent waits for the child"
      [ -f "$d/results/log" ] && _ok || _fail "removed a live child"
    fi
    _in b clean --dry-run >/dev/null
    assert_contains "$d/results" "$(_in b list)" "the dry run preserves ownership"
    out=$(_in b clean)
    [ -f "$d/results/log" ] && _ok || _fail "child cleanup altered the parent's tree: $out"
    assert_not_contains "$d/results" "$(_in b list)" "the finished child yields to the parent"
    echo "$d/results/log" > "$TMP/open"
    _in a clean >/dev/null
    [ -f "$d/results/log" ] && _ok || _fail "parent removed open output"
    rm "$TMP/open"; out=$(_in a clean)
    [ ! -e "$d" ] && _ok || _fail "the parent registration stayed blocked: $out"
  done
  _projects
  mkdir "$d"; _in a add "$d"; mv "$d" "$d.old"
  mkdir -p "$d/results"; _in b add "$d/results"
  _in b clean >/dev/null
  assert_contains "$d/results" "$(_in b list)" "a replaced parent cannot take ownership"
  _in a clean >/dev/null; _in b clean >/dev/null
  [ -d "$d" ] && [ ! -e "$d/results" ] && _ok || _fail "wrong path removed after replacement"
}

test_nested_run_yields_only_after_finishing_and_processing_its_marks() {
  local step d="$TMP/tmp/build" r="$TMP/tmp/build/duet-run" mark="$TMP/b/out" out
  for step in finish clean; do
    _projects
    mkdir "$d"; _in a add "$d"
    mkdir "$r"; CASE_TMPDIR="$d" _in b snap "$r" >/dev/null
    mkdir "$mark"; CASE_TMPDIR="$d" _in b mark "$r" "$mark"
    CASE_TMPDIR="$d" _in b clean >/dev/null; _in a clean >/dev/null
    assert_contains "$r" "$(_in b list)" "the live run still owns its directory"
    : > "$r/keep"; : > "$r/koji-done"
    CASE_TMPDIR="$d" _in b clean >/dev/null; _in a clean >/dev/null
    assert_contains "$r" "$(_in b list)" "keep prevents handoff"
    [ -d "$mark" ] && [ -d "$r" ] && _ok || _fail "keep did not protect the run and its mark"
    rm "$r/keep"
    CASE_TMPDIR="$d" _in b clean --dry-run >/dev/null
    assert_contains "$r" "$(_in b list)" "dry run leaves ownership unchanged"
    if [ "$step" = finish ]; then
      out=$(CASE_TMPDIR="$d" _in b finish "$r")
    else
      out=$(CASE_TMPDIR="$d" _in b clean)
    fi
    [ ! -d "$mark" ] && _ok || _fail "$step left a removable mark: $out"
    [ -d "$r" ] && _ok || _fail "$step altered the parent's tree"
    assert_not_contains "$r" "$(_in b list)" "$step hands off the completed run"
    _in a clean >/dev/null
    [ ! -e "$d" ] && _ok || _fail "the child registration still blocked the parent after $step"
  done
}

_age_a_registry() {
  local reg
  reg=$(ls "$TMP"/state/scratch/a-*.tsv)
  awk -F '\t' 'BEGIN {OFS="\t"} {$1=1; print}' "$reg" > "$reg.aged" && mv "$reg.aged" "$reg"
}

test_old_external_run_and_its_build_wait_for_completion() {
  _projects
  local r="$TMP/tmp/duet-blocked" d="$TMP/tmp/build" out
  mkdir "$r" "$d"; _in a snap "$r" >/dev/null
  _in a add "$d" --run duet-blocked
  echo '["gate-1"]' > "$r/external-gates.json"
  echo original > "$r/gate-1.extra-start"
  echo BLOCKED > "$r/final-result"
  _age_a_registry
  out=$(SESSION=another _in a clean)
  assert_contains "unfinished run with external baselines" "$out"
  assert_file_contains original "$r/gate-1.extra-start" "preserve the only baseline before keep exists"
  [ -d "$d" ] && _ok || _fail "age alone released a build owned by an unfinished external run"
  [ -d "$r" ] || return
  : > "$r/keep"; : > "$r/koji-done"
  _in a clean >/dev/null
  [ -d "$r" ] && [ -d "$d" ] && _ok || _fail "keep lost the external run or its build"
  rm "$r/keep"
  _in a clean >/dev/null
  [ ! -e "$r" ] && [ ! -e "$d" ] && _ok || _fail "a finished external run never retired"
}

test_unfinished_external_run_protects_its_parent_without_an_index_or_verdict() {
  local owner d="$TMP/tmp/build" r="$TMP/tmp/build/duet-child"
  for owner in a b; do
    _projects
    mkdir -p "$r"; _in "$owner" add "$d"
    _in a add "$r" --kind run --run duet-child
    echo '["gate-1"]' > "$r/external-gates.json"
    _age_a_registry
    _in a clean >/dev/null; _in "$owner" clean >/dev/null
    [ -f "$r/external-gates.json" ] && _ok || _fail "owner $owner removed an interrupted external run"
    [ -d "$r" ] || continue
    : > "$r/koji-done"; _in a clean >/dev/null; _in "$owner" clean >/dev/null
    [ ! -e "$d" ] && _ok || _fail "owner $owner could not retire a completed run"
  done
}

test_failed_snap_protects_the_run_until_registration_and_indexing_succeed() {
  local failure d="$TMP/tmp/build" r="$TMP/tmp/build/duet-failed" reg idx out
  for failure in registry snapshot index index-target; do
    _projects
    mkdir -p "$r"; _in a add "$d"
    reg=$(ls "$TMP"/state/scratch/a-*.tsv)
    idx="run-$("$KOJI/bin/koji-py" -c 'import hashlib, os, sys; print(hashlib.sha256(os.fsencode(sys.argv[1])).hexdigest()[:16])' "$r")"
    case "$failure" in
      registry)
        chmod 444 "$reg"
        if [ -w "$reg" ]; then chmod 644 "$reg"; echo "  (skip: writable despite mode)"; continue; fi ;;
      snapshot) mkdir "$r/snapshot" ;;
      index) : > "$TMP/state/runs" ;;
      index-target) mkdir -p "$TMP/state/runs/$idx" ;;
    esac
    out=$(CASE_TMPDIR="$d" _in a snap "$r" 2>&1); assert_exit 2 $? "$failure: $out"
    [ -s "$r/.koji-unregistered" ] && _ok || _fail "$failure left no fallback marker"
    # A failed index may leave a registry row. A partial external baseline
    # can exist even before external-gates.json is published.
    echo original > "$r/gate-1.extra-start"
    case "$failure" in
      registry)
        assert_contains "cannot write $reg" "$out" "lock acquisition succeeded"
        echo '["gate-1"]' > "$r/external-gates.json" ;;
      snapshot) mv "$r/snapshot" "$TMP/state/blocked-snapshot" ;;
      index|index-target) mv "$TMP/state/runs" "$TMP/state/blocked-index" ;;
    esac
    _in a clean >/dev/null
    assert_file_contains original "$r/gate-1.extra-start" "$failure: parent cleanup must wait"
    [ -d "$r" ] || continue
    chmod 644 "$reg"
    CASE_TMPDIR="$d" _in a snap "$r" >/dev/null; assert_exit 0 $? "$failure retry"
    [ ! -e "$r/.koji-unregistered" ] && [ -s "$TMP/state/runs/$idx" ] && _ok || _fail "$failure did not recover"
    : > "$r/koji-done"; _in a clean >/dev/null
    [ ! -e "$d" ] && _ok || _fail "$failure: the completed run stayed blocked"
  done
}

test_timeout_keeps_a_nested_unregistered_run_and_its_files() {
  _projects
  local d="$TMP/tmp/build" temp="$TMP/tmp/build/private/tmp" lock="$TMP/state/scratch/.cleanup.lock" r out
  r="$temp/duet-unregistered"
  mkdir -p "$r"; _in a add "$d"
  echo original > "$r/gate-1.extra-start"; _in a add "$r/gate-1.extra-start"
  mkdir "$lock"; printf '#!/bin/sh\nexit 0\n' > "$TMP/tools/sleep"; chmod +x "$TMP/tools/sleep"
  CASE_TMPDIR="$temp" _in b snap "$r" >/dev/null 2>&1; assert_exit 2 $? "snap timed out"
  rmdir "$lock"; rm "$TMP/tools/sleep"
  echo '["gate-1"]' > "$r/external-gates.json"
  out=$(_in a clean --dry-run); assert_contains "unregistered run" "$out"
  out=$(_in a clean); assert_contains "unregistered run" "$out"
  assert_file_contains original "$r/gate-1.extra-start" "parent and separately registered file both wait"
  [ -d "$r" ] || return
  : > "$r/keep"; : > "$r/koji-done"; _in a clean >/dev/null
  assert_file_contains original "$r/gate-1.extra-start" "the keep marker still protects the run"
  rm "$r/keep"
  CASE_TMPDIR="$temp" _in b snap "$r" >/dev/null; assert_exit 0 $? "resnap clears the fallback marker"
  CASE_TMPDIR="$temp" _in b finish "$r" >/dev/null
  _in a clean >/dev/null
  [ ! -e "$d" ] && _ok || _fail "the parent did not retire after recovery"
}

test_a_finished_run_waits_for_an_unfinished_run_inside_it() {
  _projects
  local a="$TMP/tmp/duet-outer" b="$TMP/tmp/duet-outer/duet-inner" out
  mkdir -p "$b"; _in a add "$a" --kind run --run duet-outer; _in a add "$b" --kind run --run duet-inner
  git -C "$TMP/a" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m start
  git clone -q "$TMP/a" "$b/copy"; git -C "$b/copy" remote remove origin; echo records > "$b/verdict"; : > "$a/koji-done"
  out=$(_in a clean --run duet-outer); assert_contains "holds a run that is not finished, or is kept: duet-inner" "$out"; assert_file_contains records "$b/verdict" "$out"
  [ -f "$b/verdict" ] || return
  out=$(_in a finish "$a" "$b"); assert_file_contains records "$b/verdict" "both named on one line: $out"
  [ -f "$b/verdict" ] || return
  : > "$b/koji-done"; echo "owner choice" > "$b/keep"; out=$(_in a clean --run duet-outer); assert_file_contains records "$b/verdict" "a kept run: $out"
  [ -f "$b/verdict" ] || return
  rm "$b/keep"; out=$(_in a clean); [ ! -e "$a" ] && _ok || _fail "both are done: $out"
}

test_an_unfinished_run_inside_is_found_under_another_spelling() {
  _projects
  local a="$TMP/tmp/Duet-outer" b="$TMP/tmp/duet-outer/duet-inner" out
  mkdir -p "$a"; [ -d "$TMP/tmp/duet-outer" ] || { _ok; return; }   # a file system that tells them apart
  mkdir "$b"; echo records > "$b/verdict"; : > "$a/koji-done"
  . /dev/stdin <<< "$(sed -n '/^_open_run_inside() {/,/^}/p; /^_inside() {/,/^}/p' "$KOJI/bin/koji-scratch")"
  REG="$TMP/reg"; KOJI_STATE_DIR="$TMP/none" ; printf '1\tduet-inner\trun\t%s\n' "$b" > "$REG"
  assert_eq duet-inner "$(_open_run_inside "$a")"; assert_eq "" "$(_open_run_inside "$b")" "never itself"
}

test_marked_parent_waits_for_a_snap_that_times_out_during_measurement() {
  _projects
  local d="$TMP/tmp/build" r="$TMP/tmp/duet-owner" out
  mkdir "$r"; _in a snap "$r" >/dev/null
  mkdir "$d"; _in a mark "$r" "$d"; : > "$r/koji-done"
  cat > "$TMP/tools/du" <<'EOF'
#!/bin/sh
if [ "$3" = "$TMP/tmp/build" ] && [ ! -e "$TMP/attempted" ]; then
  : > "$TMP/attempted"
  r="$3/duet-child"; mkdir "$r"
  printf '#!/bin/sh\nexit 0\n' > "$TMP/tools/sleep"; chmod +x "$TMP/tools/sleep"
  (cd "$TMP/b" && TMPDIR="$3" "$KOJI/bin/koji-scratch" snap "$r" >/dev/null 2>&1)
  rm "$TMP/tools/sleep"
  echo original > "$r/gate-1.extra-start"
fi
echo 1
EOF
  chmod +x "$TMP/tools/du"
  out=$(_in a finish "$r")
  assert_contains "unregistered run" "$out"
  assert_file_contains original "$d/duet-child/gate-1.extra-start" "a late timeout prevents removal"
  [ -s "$d/duet-child/.koji-unregistered" ] && _ok || _fail "missing nested marker"
}

test_snap_lock_timeout_leaves_discovery_evidence_only_for_disposable_runs() {
  _projects
  local r="$TMP/tmp/duet-pending" lock="$TMP/state/scratch/.cleanup.lock"
  mkdir -p "$r" "$lock" "$TMP/a/src"
  printf '#!/bin/sh\nexit 0\n' > "$TMP/tools/sleep"; chmod +x "$TMP/tools/sleep"
  _in a snap "$r" >/dev/null 2>&1; assert_exit 2 $? "snap times out"
  [ -s "$r/.koji-unregistered" ] && [ ! -e "$r/snapshot" ] && _ok || _fail "missing fallback marker"
  _in a snap "$TMP/a/src" >/dev/null 2>&1; assert_exit 2 $? "not a disposable path"
  [ ! -e "$TMP/a/src/.koji-unregistered" ] && _ok || _fail "wrote into a non-disposable folder"
  rmdir "$lock"
  : > "$r/koji-done"
  assert_contains "$r" "$(_in a clean)" "wrap finds an unregistered standalone review"
  [ -d "$r" ] && _ok || _fail "a timeout does not authorize removal"
}

test_build_claim_on_the_run_directory_itself_is_not_its_own_index_entry() {
  _projects
  local r="$TMP/tmp/duet-mixed" out
  mkdir "$r"; _in a snap "$r" >/dev/null
  _in b add "$r"
  : > "$r/koji-done"
  out=$(_in a finish "$r")
  [ -d "$r" ] && _ok || _fail "a foreign build claim was treated as the run's own index entry: $out"
  _in b clean >/dev/null
  assert_not_contains "$r" "$(_in b list)" "completed build defers to registered run"
  _in a clean >/dev/null
  [ ! -e "$r" ] && _ok || _fail "the run never became eligible"
}

test_live_mark_on_another_run_directory_blocks_finish_and_expiry() {
  local target="$TMP/tmp/duet-target" live="$TMP/tmp/duet-live" step
  for step in finish expiry; do
    _projects
    mkdir "$target" "$live"; _in a snap "$target" >/dev/null; _in b snap "$live" >/dev/null
    _in b mark "$live" "$target"
    if [ "$step" = finish ]; then
      : > "$target/koji-done"
      _in a finish "$target" >/dev/null
    else
      _age_a_registry
      _in a clean >/dev/null
    fi
    [ -d "$target" ] && _ok || _fail "$step ignored the other run's mark"
    : > "$live/koji-done"; _in b finish "$live" >/dev/null; _in a clean >/dev/null
    [ ! -d "$target" ] && _ok || _fail "$step kept a released run"
  done
}

test_snap_rejects_symlinks_and_normalizes_the_run_name() {
  _projects
  local target="$TMP/tmp/duet-target" link="$TMP/tmp/run-link" suffix
  mkdir "$target"; ln -s "$target" "$link"
  for suffix in "" "/" "/." "/./"; do
    _in a snap "$link$suffix" >/dev/null 2>&1; assert_exit 2 $? "symlink with suffix '$suffix'"
  done
  [ -z "$(ls -A "$target")" ] && _ok || _fail "wrote metadata through a symlink"
  assert_not_contains "$target" "$(_in a list)"
  _in a snap "$target/." >/dev/null; assert_exit 0 $? "a real folder"
  : > "$target/koji-done"; _in a finish "$target" >/dev/null
  [ ! -d "$target" ] && _ok || _fail "a trailing /. changed the registered run id"
}

test_replaced_watched_directories_do_not_hide_other_outputs_or_missed_runs() {
  _projects
  local jobs="$TMP/tmp/jobs" r="$TMP/tmp/duet-missed" lock="$TMP/state/scratch/.cleanup.lock" out
  mkdir -p "$jobs/nested" "$TMP/tmp/other/nested" "$r"
  _in a watch "$jobs"; _in a watch "$jobs/nested"; _in a watch
  mv "$jobs" "$jobs.old"; ln -s "$TMP/tmp/other" "$jobs"
  : > "$TMP/tmp/other/nested/foreign"; mkdir "$TMP/a/out"
  mkdir "$lock"; printf '#!/bin/sh\nexit 0\n' > "$TMP/tools/sleep"; chmod +x "$TMP/tools/sleep"
  _in a snap "$r" >/dev/null 2>&1; rmdir "$lock"
  out=$(_in a clean 2>&1)
  assert_contains "$TMP/a/out" "$out"
  assert_contains "$r" "$out"
  assert_not_contains "foreign" "$out"
  assert_not_contains "discovery incomplete" "$out"
  assert_not_contains "$TMP/a/out" "$(_in a clean)" "a replaced folder cannot strand the baseline"
}

test_skipped_discovery_cannot_retire_an_unscanned_watch() {
  local lock="$TMP/state/scratch/.cleanup.lock" out prior
  for prior in none failed-wrap; do
    _projects
    _in a watch
    if [ "$prior" = failed-wrap ]; then _in a clean --keep-watch >/dev/null; fi
    mkdir "$TMP/a/out" "$lock"
    printf '#!/bin/sh\nexit 0\n' > "$TMP/tools/sleep"; chmod +x "$TMP/tools/sleep"
    out=$(_in a clean --keep-watch)
    assert_contains "skipped" "$out"
    rmdir "$lock"; _in a watch --clear
    assert_contains "$TMP/a/out" "$(_in a clean --keep-watch)" "skipped scan after $prior"
    _in a watch --clear
    assert_not_contains "$TMP/a/out" "$(_in a clean)" "the successful retry retires the baseline"
  done
  _projects
  _in a watch; mkdir "$TMP/a/out"
  _in a clean --dry-run >/dev/null; _in a watch --clear
  assert_contains "$TMP/a/out" "$(_in a clean)" "a preview never authorizes retirement"
}

test_watch_retries_when_the_decision_log_could_not_be_written() {
  _projects
  local out log
  _in a watch; mkdir "$TMP/a/out"
  out=$(_in a clean --keep-watch)
  log="${out##*record: }"
  [ -f "$log" ] || { _fail "missing initial log"; return; }
  mv "$log" "$log.saved"; mkdir "$log"
  out=$(_in a clean --keep-watch 2>&1)
  assert_contains "could not write record" "$out"
  rmdir "$log"; _in a watch --clear
  assert_contains "$TMP/a/out" "$(_in a clean)" "a missing log keeps the baseline"
  assert_file_contains "$TMP/a/out" "$log" "the retry recorded the output"
}

test_oversized_watch_does_not_hide_other_roots_and_can_retry() {
  _projects
  local jobs="$TMP/tmp/jobs" r="$TMP/tmp/duet-missed" lock="$TMP/state/scratch/.cleanup.lock" out
  mkdir "$jobs" "$r"; : > "$jobs/old"
  _in a watch "$jobs"; _in a watch
  mkdir "$TMP/a/out" "$jobs/new"
  "$KOJI/bin/koji-py" -c 'import os, sys
for i in range(1024):
    open(os.path.join(sys.argv[1], "extra%d" % i), "w").close()' "$jobs"
  mkdir "$lock"; printf '#!/bin/sh\nexit 0\n' > "$TMP/tools/sleep"; chmod +x "$TMP/tools/sleep"
  _in a snap "$r" >/dev/null 2>&1; rmdir "$lock"
  out=$(_in a clean --keep-watch 2>&1)
  assert_contains "discovery incomplete" "$out"
  assert_contains "$TMP/a/out" "$out" "the checkout is still scanned"
  assert_contains "$r" "$out" "the missed run is still reported"
  assert_not_contains "$jobs/new" "$out" "no partial listing"
  _in a watch --clear
  out=$(_in a clean 2>&1)
  assert_contains "discovery incomplete" "$out" "session cleanup kept the failed watch"
  assert_not_contains "$TMP/a/out" "$out" "successful roots retired"
  rm "$jobs"/extra*
  out=$(_in a clean)
  assert_contains "$jobs/new" "$out" "the failed root can retry after a bare clean"
  assert_not_contains "$jobs/old" "$out" "the original baseline survived"
  assert_not_contains "$jobs/new" "$(_in a clean)" "the successful retry retires the baseline"
  [ -d "$jobs/new" ] && [ -d "$r" ] && _ok || _fail "discovery removed an unregistered path"
}

test_native_windows_watch_filters_sources_and_msys_registrations() {
  "$KOJI/bin/koji-py" - "$KOJI/bin/koji-scratch-watch" "$TMP" <<'PY'
import contextlib, io, json, ntpath, os, runpy, sys
from types import SimpleNamespace
from unittest.mock import patch

script, tmp = sys.argv[1:]
reg = os.path.join(tmp, "win.tsv")
sys.argv[:] = [script, "C:/Users/Example User/Test Repo", reg, "session", "hash", "clear"]
ns = runpy.run_path(script)["main"].__globals__
root = r"C:\Users\Example User\Test Repo"
with open(ns["BASE"], "w") as f:
    json.dump({root: [[1, 2], []]}, f)
with open(reg, "w") as f:
    f.write("1\t-\tbuild\t/c/Users/Example User/Test Repo/held\t-\t-\t42\n")
ns.update(ACTION="scan", os=SimpleNamespace(name="nt", path=ntpath, fsencode=os.fsencode, fsdecode=os.fsdecode),
          identity=lambda p: [1, 2], names=lambda p: {"build", "held", "source.py"}, missed_runs=lambda: ())

def run(args, **kwargs):
    if args[:2] == ["git", "check-ignore"]:
        assert kwargs["cwd"] == root
        assert set(kwargs["input"].split(b"\0")) == {b"build", b"held", b"source.py", b""}
        return SimpleNamespace(returncode=0, stdout=b"build\0held\0")
    assert args[0] == "cygpath" and kwargs["input"] == b"/c/Users/Example User/Test Repo/held\n"
    return SimpleNamespace(returncode=code, stdout=b"c:\\Users\\EXAMPL~1\\Test Repo\\held\r\n")

code = 0
out = io.StringIO()
def resolve(path):
    return ntpath.abspath(path).replace("EXAMPL~1", "Example User")

with patch.object(ns["subprocess"], "run", side_effect=run), patch.object(ntpath, "realpath", resolve), contextlib.redirect_stdout(out):
    ns["main"]()
    code = 1
    sys.argv[6:] = ["remember"]
    try:
        ns["main"]()
        raise AssertionError("expected a conversion failure")
    except ValueError as exc:
        assert "Git Bash paths" in str(exc), exc
assert out.getvalue() == "new ignored output\t" + ntpath.join(root, "build") + "\n", out.getvalue()

ns["os"].environ = {}
def temp(args, **kwargs):
    assert args[0] == "cygpath" and kwargs["input"] == b"/tmp\n"
    return SimpleNamespace(returncode=0, stdout=b"c:\\Users\\EXAMPL~1\\Temp\r\n")

with patch.object(ns["subprocess"], "run", side_effect=temp), patch.object(ntpath, "realpath", resolve):
    assert ns["temp_roots"]() == {r"c:\Users\Example User\Temp"}
    for directory in ("C:/Users/Example User/Temp", "D:/"):
        sys.argv[6:] = [directory]
        try:
            ns["start"]({})
        except ValueError as exc:
            assert "private output directory" in str(exc)
        else:
            raise AssertionError("watched a shared folder")

sys.argv[6:] = []
ns.update(ACTION="clear", os=os)
ns["main"]()
assert os.path.isfile(ns["BASE"]), "a registry failure must not retire a watch"
PY
  assert_exit 0 $? "Git Bash and Windows Python agree on the checkout and registry"
}
