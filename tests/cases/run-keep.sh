#!/usr/bin/env bash
# tests/cases/run-keep.sh — koji-run-keep copies a /duet-impl run's small records
# into an ignored $DOCS_PATH/runs/<date>-duet-impl-<slug>/ folder.

RK="$KOJI/bin/koji-run-keep"

_proj() {   # a koji project (.koji.yaml, docs in .koji) with one commit; a run dir with records
  P="$TMP/proj"; R="$TMP/run"; rm -rf "$P" "$R"; mkdir -p "$P/.koji" "$R"
  ( cd "$P" && git init -q && printf 'docs_dir: .koji\n' > .koji.yaml && git add . \
    && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm start )
  local f
  for f in deferred-findings.md final-fixes.md final-result promise-audit.json arbiter-note.md known-issues.md rules.md duet-setup walk \
           final-open-1.json arbiter-1.json final-lows-1.txt gate-g1-attempt-0-verdict.json gate-g1-attempt-0-claude-verdict.json gate-g1-attempt-0-backend.txt; do
    printf 'record %s\n' "$f" > "$R/$f"
  done
  # files that must NOT be kept: big or private
  printf 'x\n' > "$R/diff-g1-attempt-0.patch"; printf 'x\n' > "$R/prompt-g1-attempt-0.txt"; printf 'x\n' > "$R/arbiter-1.prompt"
  printf 'x\n' > "$R/findings-g1-attempt-0.json"; printf 'x\n' > "$R/final-diff.patch"
}
_rk() { RC=0; ( cd "$P" && "$RK" "$R" "$@" ) > "$TMP/out" 2>"$TMP/err" || RC=$?; }

test_keeps_the_record_files_and_nothing_else() {
  _proj
  printf '{"verdict":"PASS"}\n' > "$TMP/verdict.json"
  _rk my-plan "$TMP/verdict.json"
  assert_exit 0 "$RC" "$(cat "$TMP/err")"
  local D; D="$P/.koji/runs/$(date +%Y-%m-%d)-duet-impl-my-plan"
  assert_eq ".koji/runs/$(date +%Y-%m-%d)-duet-impl-my-plan" "$(cat "$TMP/out")" "the repo-relative path is printed"
  assert_eq "$(cat "$TMP/out")" "$(cat "$R/kept-dir")" "and written to kept-dir"
  local f
  for f in deferred-findings.md final-fixes.md final-result promise-audit.json arbiter-note.md known-issues.md rules.md duet-setup walk \
           final-open-1.json arbiter-1.json final-lows-1.txt gate-g1-attempt-0-verdict.json gate-g1-attempt-0-claude-verdict.json gate-g1-attempt-0-backend.txt verdict.json; do
    [ -f "$D/$f" ] && _ok || _fail "$f was not kept"
  done
  for f in diff-g1-attempt-0.patch prompt-g1-attempt-0.txt arbiter-1.prompt findings-g1-attempt-0.json final-diff.patch; do
    [ ! -e "$D/$f" ] && _ok || _fail "$f must not be kept"
  done
  assert_eq "*" "$(cat "$P/.koji/runs/.gitignore")" "the folder ignores itself"
  assert_eq "" "$(cd "$P" && git status --porcelain --untracked-files=all .koji)" "git sees nothing new"
}

test_a_taken_name_gets_a_number_and_the_slug_is_cleaned() {
  _proj
  _rk "My Plan/../x!"
  local d; d="$(date +%Y-%m-%d)-duet-impl"
  assert_eq ".koji/runs/$d-my-plan-x" "$(cat "$TMP/out")" "slug cut to [a-z0-9-]"
  _rk "My Plan/../x!"; assert_eq ".koji/runs/$d-my-plan-x-2" "$(cat "$TMP/out")"
  _rk "My Plan/../x!"; assert_eq ".koji/runs/$d-my-plan-x-3" "$(cat "$TMP/out")"
  [ -f "$P/.koji/runs/$d-my-plan-x/final-result" ] && _ok || _fail "the first folder is untouched"
}

test_a_repo_that_is_not_a_koji_project_gets_nothing() {
  _proj; rm -f "$P/.koji.yaml"; mkdir -p "$P/docs"
  _rk plan
  assert_exit 0 "$RC"; assert_eq "" "$(cat "$TMP/out")"
  [ ! -e "$P/docs/runs" ] && [ ! -e "$P/.koji/runs" ] && [ ! -e "$R/kept-dir" ] && _ok || _fail "a docs/ folder alone is not a koji project"
}

test_a_session_log_alone_makes_a_koji_project() {
  _proj; rm -f "$P/.koji.yaml"; mkdir -p "$P/docs"; : > "$P/docs/agent-session.md"
  _rk plan
  assert_contains "docs/runs/" "$(cat "$TMP/out")"
  [ -f "$P/docs/runs/.gitignore" ] && _ok || _fail "gitignore written"
}

test_an_existing_gitignore_is_never_edited_and_an_unignored_destination_gets_nothing() {
  _proj; mkdir -p "$P/.koji/runs"; printf 'only-this\n' > "$P/.koji/runs/.gitignore"
  _rk plan
  assert_exit 0 "$RC"; assert_eq "" "$(cat "$TMP/out")" "nothing printed"
  assert_file_contains "does not ignore" "$TMP/err"
  assert_eq "only-this" "$(cat "$P/.koji/runs/.gitignore")" "left as it was"
  assert_eq 1 "$(ls -A "$P/.koji/runs" | wc -l | tr -d ' ')" "no destination created"
  [ ! -e "$R/kept-dir" ] && _ok || _fail "no kept-dir"
}

test_a_symlinked_runs_folder_or_one_that_leaves_the_checkout_is_refused() {
  _proj; mkdir -p "$TMP/elsewhere"; ln -s "$TMP/elsewhere" "$P/.koji/runs"
  _rk plan
  assert_eq "" "$(cat "$TMP/out")"; assert_file_contains "symlink" "$TMP/err"
  assert_eq 0 "$(ls -A "$TMP/elsewhere" | wc -l | tr -d ' ')" "nothing written through the link"
  _proj; rm -rf "$P/.koji"; ln -s "$TMP/elsewhere" "$P/.koji"
  _rk plan
  assert_eq "" "$(cat "$TMP/out")"; assert_file_contains "outside the checkout" "$TMP/err"
  assert_eq 0 "$(ls -A "$TMP/elsewhere" | wc -l | tr -d ' ')" "nothing written outside"
}

test_usage_and_missing_extras() {
  _proj
  RC=0; "$RK" > /dev/null 2>&1 || RC=$?; assert_exit 2 "$RC"
  RC=0; "$RK" "$R" > /dev/null 2>&1 || RC=$?; assert_exit 2 "$RC" "no slug"
  RC=0; "$RK" "$TMP/nope" plan > /dev/null 2>&1 || RC=$?; assert_exit 2 "$RC" "no run dir"
  _rk plan "$TMP/missing.json"
  assert_exit 0 "$RC"; assert_file_contains "extra file not found" "$TMP/err"
  assert_contains "duet-impl-plan" "$(cat "$TMP/out")" "the rest is still kept"
}

test_an_empty_run_keeps_no_folder() {
  _proj; rm -f "$R"/*
  _rk plan
  assert_exit 0 "$RC"; assert_eq "" "$(cat "$TMP/out")"
  assert_eq 0 "$(find "$P/.koji/runs" -mindepth 1 -type d | wc -l | tr -d ' ')" "no empty folder left"
}

test_a_partial_copy_writes_no_kept_dir() {
  # 0.15.0: kept-dir licenses removing the run dir, so only a complete copy earns it.
  _proj
  chmod 000 "$R/final-result"
  _rk my-plan
  chmod 644 "$R/final-result"
  assert_exit 0 "$RC"
  [ ! -e "$R/kept-dir" ]; assert_exit 0 $? "no kept-dir"
  assert_file_contains "not copied" "$TMP/err"
}

test_a_stale_kept_dir_never_survives_a_skip() {
  _proj
  rm -f "$P/.koji.yaml"; ( cd "$P" && git rm -q --cached .koji.yaml 2>/dev/null; true )   # not a koji project: run-keep skips
  echo ".koji/runs/old" > "$R/kept-dir"
  _rk my-plan
  assert_exit 0 "$RC"
  [ ! -e "$R/kept-dir" ]; assert_exit 0 $? "the old licence is gone"
}
