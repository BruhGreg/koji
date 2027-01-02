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

_listed() {   # the list of koji's files, for a kept folder that a test wrote by hand
  local d; for d in "$@"; do python3 - "$d" <<'PY'
import hashlib, json, os, sys
d = sys.argv[1]
files = {n: hashlib.sha256(open(os.path.join(d, n), "rb").read()).hexdigest() for n in os.listdir(d) if not n.startswith(".koji-keep-")}
json.dump({"files": files, "extras": []}, open(os.path.join(d, ".koji-keep-files"), "w"))
PY
  done
}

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

test_the_second_finish_of_a_run_brings_its_folder_up_to_date() {
  _proj; mkdir -p "$R/verdict-history/replaced-1"; _review "$TMP/rv" v1 1; echo old > "$TMP/rv/codex.provider"
  echo '{"run_id":"r1","plan":"p","final_result":"PASS"}' > "$R/run-record.json"; echo '{"run_id":"r2"}' > "$TMP/other"
  _rk plan --review-dir "$TMP/rv"; local rel d ino; rel="$(cat "$TMP/out")"; d="$P/$rel"; ino=$(ls -di "$d" | awk '{print $1}')
  [ -n "$rel" ] && [ ! -e "$d/.koji-keep-refreshed" ] && _ok || _fail "one finish is no refresh"
  : > "$d/.DS_Store"; echo mine > "$d/my-note.md"; rm "$R/final-lows-1.txt" "$TMP/rv/codex.provider"; echo 'record second' > "$R/final-result"
  mv "$R/final-fixes.md" "$R/verdict-history/replaced-1/"; _review "$TMP/rv2" v2 2
  _rk another-slug --review-dir "$TMP/rv" --review-dir "$TMP/rv2"
  assert_eq "$rel" "$(cat "$TMP/out")" "found by the run, not by the name"; assert_eq "$rel" "$(cat "$R/kept-dir")"
  assert_eq "$ino" "$(ls -di "$d" | awk '{print $1}')" "the same folder, never moved"; assert_eq mine "$(cat "$d/my-note.md")" "the owner's file stays"
  assert_file_contains "record second" "$d/final-result"; assert_file_contains '"n":"1"' "$d/review/verdict.json" "a review keeps its place"
  assert_file_contains '"n":"2"' "$d/review-1/verdict.json" "a new one gets the next number"
  [ -e "$d/.koji-keep-refreshed" ] && [ -e "$d/.koji-keep-complete" ] && _ok || _fail "the marks"
  [ ! -e "$d/final-lows-1.txt" ] && [ ! -e "$d/final-fixes.md" ] && [ ! -e "$d/review/codex.provider" ] && _ok || _fail "an old record of the run stayed"
  assert_file_contains "record final-fixes.md" "$d/verdict-history/replaced-1/final-fixes.md"
  ( cd "$P" && "$RK" prune --apply ) > "$TMP/out" 2>&1; [ -d "$d" ] && _ok || _fail "prune took a refreshed run"
  # A copy that fails is no licence to delete the run. It loses nothing, and the next one makes the folder whole.
  echo 'record third' > "$R/rules.md"; rm "$R/walk"; _rk plan "$TMP/missing"; assert_eq "$rel" "$(cat "$TMP/out")"
  [ ! -e "$d/.koji-keep-complete" ] && [ ! -e "$R/kept-dir" ] && [ -e "$d/walk" ] && _ok || _fail "a partial copy"
  _rk plan; [ -e "$d/.koji-keep-complete" ] && [ -e "$R/kept-dir" ] && [ ! -e "$d/walk" ] && _ok || _fail "whole again"; assert_file_contains "record third" "$d/rules.md"
  assert_eq "" "$(ls -A "$P/.koji/runs" | grep '^\.[no]')" "no work folder is left"
  # Another run, or no run_id: a folder of its own.
  cp "$TMP/other" "$R/run-record.json"; _rk plan; assert_eq "$rel-2" "$(cat "$TMP/out")"
  echo '{"run_id":""}' > "$R/run-record.json"; _rk plan; assert_eq "$rel-3" "$(cat "$TMP/out")"
  _rk plan; assert_eq "$rel-4" "$(cat "$TMP/out")" "an empty id matches nothing"
}

test_a_record_that_someone_changed_is_never_written_over() {
  local rel d what; _proj; echo '{"run_id":"r1"}' > "$R/run-record.json"; _review "$TMP/ra" a A; echo n > "$R/work.md"; mkdir "$R/work"; echo n > "$R/work/n.md"
  for what in 'echo mine >> "$d/final-result"' 'echo mine > "$d/review/verdict.json"' 'rm "$d/rules.md"; ln -s "$TMP/ra/verdict.json" "$d/rules.md"' \
              'rm "$d/rules.md"; mkfifo "$d/rules.md"' 'rm -r "$d/work"; ln -s "$TMP/ra" "$d/work"' 'rm -r "$d/work"; echo mine > "$d/work"' \
              'rm "$d/.koji-keep-files"' 'echo "[]" > "$d/.koji-keep-files"' 'sed -i.b "s/\"extras\"/\"x\"/" "$d/.koji-keep-files"; rm "$d/.koji-keep-files.b"'; do
    rm -rf "$P/.koji/runs"; _rk plan --review-dir "$TMP/ra"; rel="$(cat "$TMP/out")"; d="$P/$rel"
    echo "record $what" > "$R/rules.md"
    eval "$what"; find "$d" -type p | grep -q . && rm -rf "$TMP/before" || cp -R "$d" "$TMP/before"; _rk plan --review-dir "$TMP/ra"
    assert_exit 0 "$RC" "$what: $(cat "$TMP/err")"; assert_eq "$rel-2" "$(cat "$TMP/out")" "$what"; assert_file_contains "stays as it is" "$TMP/err"
    [ ! -d "$TMP/before" ] || { diff -r "$TMP/before" "$d" > "$TMP/diff"; assert_exit 0 $? "$what: $(cat "$TMP/diff")"; rm -rf "$TMP/before"; }
  done
  assert_file_contains '"n":"A"' "$TMP/ra/verdict.json" "nothing went through a link"
}

test_a_file_the_copy_does_not_write_stops_nothing() {
  local rel d what; _proj; echo '{"run_id":"r1"}' > "$R/run-record.json"; _review "$TMP/ra" a A
  for what in 'echo mine > "$d/my-note.md"' 'echo mine > "$d/review/rules.md"' 'ln -s "$TMP/ra" "$d/other"' 'mkfifo "$d/notes"' 'echo mine > "$d/"$'"'"'a\nb'"'"; do
    rm -rf "$P/.koji/runs"; _rk plan --review-dir "$TMP/ra"; rel="$(cat "$TMP/out")"; d="$P/$rel"
    eval "$what"; ( cd "$d" && find . | sort ) > "$TMP/before"; echo "record $what" > "$R/rules.md"; _rk plan --review-dir "$TMP/ra"
    assert_eq "$rel" "$(cat "$TMP/out")" "$what: $(cat "$TMP/err")"; assert_file_contains "record $what" "$d/rules.md"
    assert_eq "./.koji-keep-refreshed" "$( ( cd "$d" && find . | sort ) | comm -13 "$TMP/before" -)" "$what: nothing is gone"
    assert_eq "" "$( ( cd "$d" && find . | sort ) | comm -23 "$TMP/before" -)" "$what"
  done
}

test_the_copy_folder_that_vanished_is_no_whole_copy() {
  _proj; _shim cp '"$REAL" "$@" || exit 1
[ -e "'"$TMP"'/once" ] || { : > "'"$TMP"'/once"; for d in "'"$P"'"/.koji/runs/.new-*; do mv "$d" "'"$TMP"'/gone"; done; }'
  RC=0; ( cd "$P" && PATH="$TMP/shim:$PATH" "$RK" "$R" plan ) > "$TMP/out" 2>"$TMP/err" || RC=$?
  assert_exit 0 "$RC"; assert_file_contains "was removed during the copy" "$TMP/err"; assert_eq "" "$(cat "$TMP/out")"; [ ! -e "$R/kept-dir" ] && _ok || _fail "a licence without a copy"
}

test_a_name_that_git_does_not_ignore_is_not_used() {
  _proj; _rk plan; local rel; rel="$(cat "$TMP/out")"; printf '*\n!*-2\n!*-2/**\n' > "$P/.koji/runs/.gitignore"
  _rk plan; assert_eq "" "$(cat "$TMP/out")"; assert_file_contains "does not ignore" "$TMP/err"; [ ! -e "$P/$rel-2" ] && [ ! -e "$R/kept-dir" ] && _ok || _fail "records that git sees"
}

test_reviews_without_a_run_id_are_told_apart_by_their_verdict() {
  _proj; echo '{"run_id":"r1"}' > "$R/run-record.json"; mkdir "$TMP/ra" "$TMP/rb"; echo '{"n":"A"}' > "$TMP/ra/verdict.json"; echo '{"n":"B"}' > "$TMP/rb/verdict.json"
  _rk plan --review-dir "$TMP/ra"; local d; d="$P/$(cat "$TMP/out")"; _rk plan --review-dir "$TMP/rb"; _rk plan --review-dir "$TMP/ra" --review-dir "$TMP/rb"
  assert_file_contains '"A"' "$d/review/verdict.json"; assert_file_contains '"B"' "$d/review-1/verdict.json"; assert_eq 2 "$(ls -d "$d"/review* | wc -l | tr -d ' ')"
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

test_review_dir_work_notes_and_verdict_history_are_kept_under_one_licence() {
  _proj
  local REV="$TMP/rev"; rm -rf "$REV"; mkdir -p "$REV/verdict-history" "$R/work" "$R/verdict-history"
  printf '{"schema_version":1}\n' > "$R/run-record.json"
  printf 'codex|max|xhigh|opus|one|auto\n' > "$R/duet-setup.final"
  printf '[]\n' > "$R/promise-audit.orig.json"
  printf '[{"gate":"g1"}]\n' > "$R/gate-g1-receipts.json"
  printf 'lead note 1\n' > "$R/work/notes.md"
  printf 'run note\n' > "$R/run-notes.md"
  printf 'work note\n' > "$R/work-summary.md"
  printf '{"verdict":"PASS"}\n' > "$R/verdict-history/001-gate.json"
  printf '{"verdict":"PASS"}\n' > "$REV/verdict.json"
  printf '{"applied":[]}\n' > "$REV/applied.json"
  printf '{"schema_version":1,"skill":"duet-review"}\n' > "$REV/run-record.json"
  printf 'codex|max|xhigh|opus|one|auto\n' > "$REV/duet-setup"
  printf 'agy xhigh — ok\n' > "$REV/outside.provider"
  printf '{"attempts":[]}\n' > "$REV/outside.provider.meta.json"
  printf '{"verdict":"PASS"}\n' > "$REV/verdict-history/001-prelim.json"
  printf 'huge diff\n' > "$REV/diff.patch"

  _rk full-plan --review-dir "$REV"
  assert_exit 0 "$RC" "$(cat "$TMP/err")"
  local rel; rel="$(cat "$TMP/out")"
  local D="$P/$rel"
  [ -f "$D/.koji-keep-complete" ] && _ok || _fail ".koji-keep-complete missing"
  [ -f "$R/kept-dir" ] && _ok || _fail "kept-dir missing"
  local f
  for f in run-record.json duet-setup.final promise-audit.orig.json gate-g1-receipts.json \
           run-notes.md work-summary.md work/notes.md verdict-history/001-gate.json \
           review/verdict.json review/applied.json review/run-record.json review/duet-setup \
           review/outside.provider review/outside.provider.meta.json review/verdict-history/001-prelim.json; do
    [ -f "$D/$f" ] && _ok || _fail "missing kept file: $f"
  done
  [ ! -e "$D/review/diff.patch" ] && _ok || _fail "review diff.patch must not be kept"

  # Partial copy failure inside --review-dir suppresses BOTH .koji-keep-complete and kept-dir!
  chmod 000 "$REV/applied.json"
  _rk fail-plan --review-dir "$REV"
  chmod 644 "$REV/applied.json"
  assert_exit 0 "$RC"
  local rel2; rel2="$(cat "$TMP/out")"
  [ ! -e "$P/$rel2/.koji-keep-complete" ] && _ok || _fail "partial review copy must not write .koji-keep-complete"
  [ ! -e "$R/kept-dir" ] && _ok || _fail "partial review copy must not write kept-dir"
}

test_prune_lists_and_retires_only_provably_landed_runs() {
  P="$TMP/prune-proj"; rm -rf "$P"; mkdir -p "$P/.koji/plans" "$P/.koji/runs" "$P/src"
  ( cd "$P" && git init -q -b main && printf 'docs_dir: .koji\n' > .koji.yaml && printf '*\n' > .koji/runs/.gitignore \
    && printf 'v1\n' > src/app.txt && git add -A \
    && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm init )

  # 1. Pre-0.17 kept dir (no run-record.json / .koji-keep-complete) -> never auto-removed
  mkdir -p "$P/.koji/runs/2026-01-01-duet-impl-legacy"
  printf 'PASS\n' > "$P/.koji/runs/2026-01-01-duet-impl-legacy/final-result"

  # 2. Unmerged feature branch plan -> KEPT
  ( cd "$P" && git checkout -q -b feat-unmerged \
    && printf -- '---\nstatus: completed\n---\n# Unmerged\n' > .koji/plans/unmerged.md \
    && git add -A && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm unmerged \
    && git checkout -q main )
  mkdir -p "$P/.koji/runs/2026-12-16-duet-impl-unmerged"
  printf 'ok\n' > "$P/.koji/runs/2026-12-16-duet-impl-unmerged/.koji-keep-complete"
  printf '{"plan":".koji/plans/unmerged.md","final_result":"PASS"}\n' > "$P/.koji/runs/2026-12-16-duet-impl-unmerged/run-record.json"

  # 3. Completed on main, but open pending-checks -> KEPT
  mkdir -p "$P/.koji/plans"
  printf -- '---\nstatus: completed\npending-checks: [qa-smoke]\n---\n# OpenCheck\n\nRun: 2026-12-16-duet-impl-opencheck\n' > "$P/.koji/plans/opencheck.md"

  # 4. Completed on main, basename cited (squash-merge proof!) -> ELIGIBLE
  printf -- '---\nstatus: completed\npending-checks: [qa-smoke]\ncheck-qa-smoke: "PASS 2026-12-16"\n---\n# Cited\n\nKept: .koji/runs/2026-12-16-duet-impl-cited\n' > "$P/.koji/plans/cited.md"

  # 4b. The same proof, but the run finished twice -> never auto-removed
  mkdir -p "$P/.koji/runs/2026-12-17-duet-impl-refreshed"; touch "$P/.koji/runs/2026-12-17-duet-impl-refreshed/.koji-keep-"{complete,refreshed}
  printf '{"plan":".koji/plans/cited.md","final_result":"PASS"}\n' > "$P/.koji/runs/2026-12-17-duet-impl-refreshed/run-record.json"
  printf 'Kept: .koji/runs/2026-12-17-duet-impl-refreshed\n' >> "$P/.koji/plans/cited.md"

  # 5. Completed on main, final_tree matches main on touched_paths -> ELIGIBLE
  printf 'v2\n' > "$P/src/app.txt"
  printf -- '---\nstatus: completed\n---\n# TreeMatch\n' > "$P/.koji/plans/treematch.md"

  ( cd "$P" && git add -A && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm land )
  local MAIN_TREE; MAIN_TREE="$(git -C "$P" rev-parse HEAD^{tree})"
  local INIT_TREE; INIT_TREE="$(git -C "$P" rev-parse HEAD~1^{tree})"

  mkdir -p "$P/.koji/runs/2026-12-16-duet-impl-opencheck"
  printf 'ok\n' > "$P/.koji/runs/2026-12-16-duet-impl-opencheck/.koji-keep-complete"
  printf '{"plan":".koji/plans/opencheck.md","final_result":"PASS"}\n' > "$P/.koji/runs/2026-12-16-duet-impl-opencheck/run-record.json"

  mkdir -p "$P/.koji/runs/2026-12-16-duet-impl-cited"
  printf 'ok\n' > "$P/.koji/runs/2026-12-16-duet-impl-cited/.koji-keep-complete"
  printf '{"plan":".koji/plans/cited.md","final_result":"PASS"}\n' > "$P/.koji/runs/2026-12-16-duet-impl-cited/run-record.json"

  mkdir -p "$P/.koji/runs/2026-12-16-duet-impl-treematch"
  printf 'ok\n' > "$P/.koji/runs/2026-12-16-duet-impl-treematch/.koji-keep-complete"
  printf '{"plan":".koji/plans/treematch.md","final_result":"PASS","final_tree":"%s","touched_paths":["src/app.txt"]}\n' "$MAIN_TREE" > "$P/.koji/runs/2026-12-16-duet-impl-treematch/run-record.json"

  # 6. Ambiguous re-run: old tree on touched_paths, not cited -> KEPT
  mkdir -p "$P/.koji/runs/2026-12-16-duet-impl-treematch-old"
  printf 'ok\n' > "$P/.koji/runs/2026-12-16-duet-impl-treematch-old/.koji-keep-complete"
  printf '{"plan":".koji/plans/treematch.md","final_result":"PASS","final_tree":"%s","touched_paths":["src/app.txt"]}\n' "$INIT_TREE" > "$P/.koji/runs/2026-12-16-duet-impl-treematch-old/run-record.json"

  # 6b. A record that does not name a submodule that moved, and main lacks the move -> KEPT
  local moved; moved=$(cd "$P" && GIT_INDEX_FILE="$TMP/moved.index" && export GIT_INDEX_FILE && git read-tree "$MAIN_TREE" && git update-index --add --cacheinfo "160000,$(git rev-parse HEAD),vendor/up" && git write-tree)
  assert_eq "${#MAIN_TREE}" "${#moved}" "the tree of the run"; mkdir -p "$P/.koji/runs/2026-12-16-duet-impl-gitlink"
  printf 'ok\n' > "$P/.koji/runs/2026-12-16-duet-impl-gitlink/.koji-keep-complete"
  printf '{"plan":".koji/plans/treematch.md","final_result":"PASS","base_sha":"%s","final_tree":"%s","touched_paths":["src/app.txt"]}\n' "$(git -C "$P" rev-parse HEAD)" "$moved" > "$P/.koji/runs/2026-12-16-duet-impl-gitlink/run-record.json"

  # 7. Tracked file inside an otherwise eligible dir -> refused by pre-delete safety check!
  mkdir -p "$P/.koji/runs/2026-12-16-duet-impl-tracked"
  printf 'ok\n' > "$P/.koji/runs/2026-12-16-duet-impl-tracked/.koji-keep-complete"
  printf '{"plan":".koji/plans/cited.md","final_result":"PASS","final_tree":"%s","touched_paths":["src/app.txt"]}\n' "$MAIN_TREE" > "$P/.koji/runs/2026-12-16-duet-impl-tracked/run-record.json"
  ( cd "$P" && git add -f .koji/runs/2026-12-16-duet-impl-tracked/.koji-keep-complete \
    && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm tracked )

  _listed "$P"/.koji/runs/2026-12-1*; rm "$P/.koji/runs/2026-12-16-duet-impl-opencheck/.koji-keep-files"
  # 8. Landed, but there is no list of koji's files: nobody can tell whose they are -> by hand
  cp -R "$P/.koji/runs/2026-12-16-duet-impl-cited" "$P/.koji/runs/2026-12-16-duet-impl-unlisted"; rm "$P/.koji/runs/2026-12-16-duet-impl-unlisted/.koji-keep-files"
  printf 'Kept: .koji/runs/2026-12-16-duet-impl-unlisted\n' >> "$P/.koji/plans/cited.md"; ( cd "$P" && git add -A && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm cite )

  # List-only prune: reports 3 eligible (cited, treematch, tracked) + 1 pre-0.17, deletes NOTHING!
  RC=0; ( cd "$P" && "$RK" prune ) > "$TMP/out" 2>"$TMP/err" || RC=$?
  assert_exit 0 "$RC" "$(cat "$TMP/err")"
  assert_file_contains "3 completed+merged run(s) ready to retire" "$TMP/out"
  assert_file_contains "3 to clean by hand" "$TMP/out"
  [ -d "$P/.koji/runs/2026-12-16-duet-impl-cited" ] && _ok || _fail "list-only prune deleted cited"
  [ -d "$P/.koji/runs/2026-12-16-duet-impl-treematch" ] && _ok || _fail "list-only prune deleted treematch"

  # Apply prune: deletes cited + treematch, skips tracked (safety check), keeps legacy/unmerged/opencheck/treematch-old!
  RC=0; ( cd "$P" && "$RK" prune --apply ) > "$TMP/out" 2>"$TMP/err" || RC=$?
  assert_exit 0 "$RC" "$(cat "$TMP/err")"
  assert_file_contains "retired 2" "$TMP/out"
  assert_file_contains "1 skipped (safety check)" "$TMP/out"
  assert_file_contains "3 to clean by hand" "$TMP/out"
  [ ! -e "$P/.koji/runs/2026-12-16-duet-impl-cited" ] && _ok || _fail "cited was not retired"
  [ ! -e "$P/.koji/runs/2026-12-16-duet-impl-treematch" ] && _ok || _fail "treematch was not retired"
  [ -d "$P/.koji/runs/2026-01-01-duet-impl-legacy" ] && _ok || _fail "pre-0.17 legacy was deleted"
  [ -d "$P/.koji/runs/2026-12-16-duet-impl-unlisted" ] && _ok || _fail "a folder without a list was deleted"
  assert_eq "2026-12-16-duet-impl-cited 2026-12-16-duet-impl-treematch" "$(sort "$P/.koji/runs/.pruned-names" | tr '\n' ' ' | sed 's/ $//')" "their names"
  [ -d "$P/.koji/runs/2026-12-17-duet-impl-refreshed" ] && _ok || _fail "a refreshed run was deleted"
  [ -d "$P/.koji/runs/2026-12-16-duet-impl-unmerged" ] && _ok || _fail "unmerged run was deleted"
  [ -d "$P/.koji/runs/2026-12-16-duet-impl-opencheck" ] && _ok || _fail "open pending-check run was deleted"
  [ -d "$P/.koji/runs/2026-12-16-duet-impl-treematch-old" ] && _ok || _fail "ambiguous older re-run was deleted"
  [ -d "$P/.koji/runs/2026-12-16-duet-impl-gitlink" ] && _ok || _fail "a run whose submodule move is not on main was deleted"
  [ -d "$P/.koji/runs/2026-12-16-duet-impl-tracked" ] && _ok || _fail "tracked dir was deleted despite safety check"
}

test_prune_boundary_match_and_literal_paths_and_plan_exclusion() {
  P="$TMP/prune-edge"; rm -rf "$P"; mkdir -p "$P/.koji/plans" "$P/.koji/runs" "$P/src"
  ( cd "$P" && git init -q -b main && printf 'docs_dir: .koji\n' > .koji.yaml && printf '*\n' > .koji/runs/.gitignore \
    && printf 'v1\n' > "src/report " && git add -A \
    && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm init )

  # 1. Plan cites ONLY 2026-12-16-duet-impl-api-2 -> 2026-12-16-duet-impl-api MUST NOT match! (Codex H1 / Claude #2)
  printf -- '---\nstatus: completed\n---\n# API\n\nKept: .koji/runs/2026-12-16-duet-impl-api-2\n' > "$P/.koji/plans/api.md"
  printf 'v2\n' > "$P/src/report "
  ( cd "$P" && git add -A && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm land )
  local MAIN_TREE; MAIN_TREE="$(git -C "$P" rev-parse HEAD^{tree})"
  # Now mutate the plan in a later commit (simulating Step 4 edit) while src/report  stays identical!
  printf '\nNote after merge.\n' >> "$P/.koji/plans/api.md"
  ( cd "$P" && git add -A && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm plan-edit )

  # Older run `api` (NOT cited — only `api-2` is cited) -> MUST stay kept!
  mkdir -p "$P/.koji/runs/2026-12-16-duet-impl-api"
  printf 'ok\n' > "$P/.koji/runs/2026-12-16-duet-impl-api/.koji-keep-complete"
  printf '{"plan":".koji/plans/api.md","final_result":"PASS"}\n' > "$P/.koji/runs/2026-12-16-duet-impl-api/run-record.json"

  # Cited run `api-2` -> eligible!
  mkdir -p "$P/.koji/runs/2026-12-16-duet-impl-api-2"
  printf 'ok\n' > "$P/.koji/runs/2026-12-16-duet-impl-api-2/.koji-keep-complete"
  printf '{"plan":".koji/plans/api.md","final_result":"PASS"}\n' > "$P/.koji/runs/2026-12-16-duet-impl-api-2/run-record.json"

  # Phantom/truncated path `src/report` (missing trailing space!) -> MUST NOT pass proof (b)! (Codex H2)
  mkdir -p "$P/.koji/runs/2026-12-16-duet-impl-phantom"
  printf 'ok\n' > "$P/.koji/runs/2026-12-16-duet-impl-phantom/.koji-keep-complete"
  printf '{"plan":".koji/plans/api.md","final_result":"PASS","final_tree":"%s","touched_paths":["src/report"]}\n' "$MAIN_TREE" > "$P/.koji/runs/2026-12-16-duet-impl-phantom/run-record.json"

  # Real literal trailing-space path + plan file in touched_paths (plan later edited) -> proof (b) SUCCEEDS! (Claude #7 + Codex H2)
  mkdir -p "$P/.koji/runs/2026-12-16-duet-impl-literal"
  printf 'ok\n' > "$P/.koji/runs/2026-12-16-duet-impl-literal/.koji-keep-complete"
  printf '{"plan":".koji/plans/api.md","final_result":"PASS","final_tree":"%s","touched_paths":[".koji/plans/api.md","src/report "]}\n' "$MAIN_TREE" > "$P/.koji/runs/2026-12-16-duet-impl-literal/run-record.json"

  _listed "$P"/.koji/runs/2026-12-16-duet-impl-{api,api-2,phantom,literal}
  # A record without paths comes from an older koji, with no list of its files either: a person looks at it.
  mkdir -p "$P/.koji/runs/2026-12-16-duet-impl-nopaths"; printf 'ok\n' > "$P/.koji/runs/2026-12-16-duet-impl-nopaths/.koji-keep-complete"
  printf '{"plan":".koji/plans/api.md","final_result":"PASS","base_sha":"%s","final_tree":"%s","touched_paths":[]}\n' "$(git -C "$P" rev-parse HEAD~2)" "$MAIN_TREE" > "$P/.koji/runs/2026-12-16-duet-impl-nopaths/run-record.json"

  RC=0; ( cd "$P" && "$RK" prune --apply ) > "$TMP/out" 2>"$TMP/err" || RC=$?
  assert_exit 0 "$RC" "$(cat "$TMP/err")"
  assert_file_contains "retired 2" "$TMP/out"; [ -d "$P/.koji/runs/2026-12-16-duet-impl-nopaths" ] && _ok || _fail "a run without recorded paths was deleted"
  [ -d "$P/.koji/runs/2026-12-16-duet-impl-api" ] && _ok || _fail "api was falsely deleted by api-2 citation"
  [ -d "$P/.koji/runs/2026-12-16-duet-impl-phantom" ] && _ok || _fail "phantom path falsely authorized deletion"
  [ ! -e "$P/.koji/runs/2026-12-16-duet-impl-api-2" ] && _ok || _fail "exact-boundary api-2 was not retired"
  [ ! -e "$P/.koji/runs/2026-12-16-duet-impl-literal" ] && _ok || _fail "literal trailing-space + plan-excluded run was not retired"
}

test_replaced_rounds_survive_cleanup_without_raw_prompts() {
  _proj
  local old="$R/verdict-history/replaced-123" file dest
  mkdir -p "$old/verdict-history"
  echo PASS > "$R/final-result"
  for file in final-result final-scope.json final-open-1.json gate-final-fixes-1-attempt-0-verdict.json \
           gate-final-fixes-1-attempt-0.prior.json verdict-history/final-open-1.pre-arbiter.json \
           verdict-history/findings-final-fixes-1-attempt-0.pre-consult.json \
           verdict-history/findings-final-fixes-1-attempt-0.consult-1.json \
           gate-final-fixes-1-attempt-0-consult-codex.json gate-final-fixes-1-attempt-0-consult-agy.failed; do
    echo OLD > "$old/$file"
  done
  echo private > "$old/prompt-final-fixes-1-attempt-0.txt"
  _rk replaced
  dest="$P/$(cat "$TMP/out")/verdict-history/replaced-123"
  for file in final-result final-scope.json final-open-1.json gate-final-fixes-1-attempt-0-verdict.json \
           gate-final-fixes-1-attempt-0.prior.json verdict-history/final-open-1.pre-arbiter.json \
           verdict-history/findings-final-fixes-1-attempt-0.pre-consult.json \
           verdict-history/findings-final-fixes-1-attempt-0.consult-1.json \
           gate-final-fixes-1-attempt-0-consult-codex.json gate-final-fixes-1-attempt-0-consult-agy.failed; do
    assert_file_contains OLD "$dest/$file"
  done
  [ ! -e "$dest/prompt-final-fixes-1-attempt-0.txt" ] && _ok || _fail "kept a raw prompt"
  chmod 000 "$old/final-result"
  _rk replaced
  chmod 644 "$old/final-result"
  [ ! -e "$R/kept-dir" ] && _ok || _fail "lost archive earned removal"
}

test_blocked_external_run_holds_private_baselines_for_recovery() {
  _proj
  local gate="$R/gate-scope" file="$(cd "$TMP" && pwd -P)/selected" next="$TMP/resumed"
  mkdir -p "$next"
  echo 'BLOCKED (gate scope: 1 unresolved HIGH)' > "$R/final-result"
  printf '{"skill":"duet-impl","plan":"plan","walk":"","base_sha":"same","worktree":"%s"}\n' "$P" > "$R/run-record.json"
  cp "$R/run-record.json" "$next/run-record.json"
  echo original > "$file"; echo "$file" > "$gate-extra-paths"
  (cd "$P" && "$KOJI/bin/koji-extra-paths" start "$gate")
  echo modified > "$file"
  _rk blocked
  assert_exit 0 "$RC"
  local dest="$P/$(cat "$TMP/out")"
  [ -f "$R/keep" ] && [ ! -f "$R/kept-dir" ] && _ok || _fail "allowed removal of private baselines"
  assert_file_contains "$R" "$TMP/err"
  [ ! -e "$dest/gate-scope.extra-start" ] && [ ! -e "$dest/gate-scope-extra-paths" ] && _ok || _fail "copied private snapshots"
  (cd "$P" && "$KOJI/bin/koji-extra-paths" carry "$next" "$R" && "$KOJI/bin/koji-extra-paths" diff "$next/gate-scope" 0) > "$TMP/diff"
  assert_file_contains '-original' "$TMP/diff"
  assert_file_contains '+modified' "$TMP/diff"
  echo 'owner choice' > "$R/keep"
  _rk blocked
  assert_file_contains 'owner choice' "$R/keep"
}

_review() {   # _review <dir> <run_id> [verdict]
  mkdir -p "$1"; printf '{"run_id":"%s"}\n' "$2" > "$1/run-record.json"
  [ -z "${3:-}" ] || printf '{"verdict":"PASS","n":"%s"}\n' "$3" > "$1/verdict.json"
}

test_a_refresh_keeps_the_reviews_and_extras_it_is_not_given() {
  _proj; echo '{"run_id":"r1"}' > "$R/run-record.json"; echo x > "$TMP/notes.txt"
  _review "$TMP/ra" a A; _review "$TMP/rb" b B; _review "$TMP/rc" c
  _rk plan --review-dir "$TMP/ra" --review-dir "$TMP/rb" "$TMP/notes.txt"; local d; d="$P/$(cat "$TMP/out")"
  assert_file_contains '"n":"B"' "$d/review/verdict.json" "of several, the last one is review/"; assert_file_contains '"n":"A"' "$d/review-1/verdict.json"
  _rk plan --review-dir "$TMP/rc"; _rk plan --review-dir "$TMP/rc"; _rk plan; _rk plan --review-dir "$TMP/rc" --review-dir "$TMP/ra"
  assert_eq x "$(cat "$d/notes.txt")" "an extra file, some finishes later"
  assert_file_contains '"n":"B"' "$d/review/verdict.json" "every one keeps its place"; assert_file_contains '"n":"A"' "$d/review-1/verdict.json"
  assert_file_contains '"run_id":"c"' "$d/review-2/run-record.json"; [ ! -e "$d/review-2/verdict.json" ] && _ok || _fail "a review inherited the verdict of another"
  assert_eq 3 "$(ls -d "$d"/review* | wc -l | tr -d ' ')" "no second copy"
  for f in .koji-keep-files .KOJI-Keep-Complete; do
    echo y > "$TMP/$f"; _rk plan "$TMP/$f"; assert_file_contains "a name of koji's own" "$TMP/err"; [ ! -e "$R/kept-dir" ]; assert_exit 0 $? "$f"
  done
}

test_the_verdict_beside_the_records_is_the_last_review_s() {
  _proj; echo '{"run_id":"r1"}' > "$R/run-record.json"; _review "$TMP/ra" a A; _review "$TMP/rb" b
  _rk plan --review-dir "$TMP/ra" "$TMP/ra/verdict.json"; local d; d="$P/$(cat "$TMP/out")"; _rk plan; [ -e "$d/verdict.json" ] && _ok || _fail "no new review: it stays"
  _rk plan --review-dir "$TMP/ra" --review-dir "$TMP/rb"; [ ! -e "$d/verdict.json" ] && [ -e "$d/review/verdict.json" ] && _ok || _fail "the last review has no verdict"
}

test_a_folder_that_prune_renamed_is_never_refreshed() {
  _proj; echo '{"run_id":"r1"}' > "$R/run-record.json"
  _rk plan; local rel; rel="$(cat "$TMP/out")"
  mv "$P/$rel" "$P/.koji/runs/.retired-1-$(basename "$rel")"
  _rk plan
  assert_eq "$rel" "$(cat "$TMP/out")" "a new folder, not the retired one"
}

_shim() {   # _shim <tool> <script body> — a tool on PATH that acts once around the real one
  mkdir -p "$TMP/shim"; rm -f "$TMP/shim/"*
  printf '#!/bin/sh\nREAL=%s\n%s\n' "$(command -v "$1")" "$2" > "$TMP/shim/$1"; chmod +x "$TMP/shim/$1"
}

test_prune_never_nests_a_folder_it_puts_back() {
  _proj; ( cd "$P" && git branch -M main && mkdir -p .koji/plans \
    && printf -- '---\nstatus: completed\n---\n# Done\n\nKept: 2026-01-01-duet-impl-x\n' > .koji/plans/x.md && git add -A \
    && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm plan )
  local d="$P/.koji/runs/2026-01-01-duet-impl-x"; mkdir -p "$d"; printf '*\n' > "$P/.koji/runs/.gitignore"
  : > "$d/.koji-keep-complete"; printf '{"plan":".koji/plans/x.md","final_result":"PASS"}\n' > "$d/run-record.json"; _listed "$d"
  # A second finish replaced the folder as prune moves it, and the name is taken again.
  _shim mv '"$REAL" "$@" || exit 1
case "$2" in (*.retired-*) : > "$2/.koji-keep-refreshed"; mkdir "$1" ;; esac'
  ( cd "$P" && PATH="$TMP/shim:$PATH" "$RK" prune --apply ) > "$TMP/out" 2>&1
  assert_eq "" "$(ls -A "$d")" "nothing moved into the new folder"
  assert_file_contains "kept in" "$TMP/out"
}

test_the_name_of_a_pruned_folder_is_never_given_again() {
  local d; _proj; _rk x; d=$(cat "$TMP/out"); rm -rf "${P:?}/$d"; basename "$d" > "$P/.koji/runs/.pruned-names"
  _rk x; assert_exit 0 "$RC" "$(cat "$TMP/err")"; assert_eq "$d-2" "$(cat "$TMP/out")" "a plan names the first one"
}

test_a_name_that_the_plan_or_another_worktree_has_is_taken() {
  local d; d=".koji/runs/$(date +%Y-%m-%d)-duet-impl-x"
  # The plan names the run of another checkout: its folder is not here.
  _proj; mkdir -p "$P/.koji/plans"; printf '# X\n\n> Run 1: see %s. Run 0: %s-old.\n' "$d" "$d" > "$P/.koji/plans/x.md"; printf '{"plan": ".koji/plans/x.md"}' > "$R/run-record.json"
  _rk x; assert_exit 0 "$RC" "$(cat "$TMP/err")"; assert_eq "$d-2" "$(cat "$TMP/out")" "the plan"
  # Prune takes a bare name as proof that the run has landed, so it counts here too. A longer name is another one.
  _proj; printf '> Kept: %s.\n' "${d##*/}" > "$P/p.md"; printf '{"plan": "p.md"}' > "$R/run-record.json"; _rk x; assert_eq "$d-2" "$(cat "$TMP/out")" "a bare name"
  _proj; printf '> Kept: %s-old, %s-2\n' "$d" "$d" > "$P/p.md"; printf '{"plan": "p.md"}' > "$R/run-record.json"; _rk x; assert_eq "$d" "$(cat "$TMP/out")" "longer names"
  # A plan that cannot be read, or a pipe in its place, stops no copy.
  if [ "$(id -u)" != 0 ] && [ "${OS:-}" != Windows_NT ]; then
    _proj; echo x > "$P/p.md"; chmod 000 "$P/p.md"; printf '{"plan": "p.md"}' > "$R/run-record.json"; _rk x; assert_eq "$d" "$(cat "$TMP/out")" "no right to read it"; chmod 644 "$P/p.md"
    _proj; mkfifo "$P/p.md"; printf '{"plan": "p.md"}' > "$R/run-record.json"; _rk x; assert_eq "$d" "$(cat "$TMP/out")" "a pipe"
  fi
  # Two worktrees on one day: each run gets a name of its own, before the merge.
  _proj; rm -rf "$TMP/other tree"; git -C "$P" worktree add -q "$TMP/other tree" -b other; mkdir -p "$TMP/other tree/$d"
  _rk x; assert_exit 0 "$RC" "$(cat "$TMP/err")"; assert_eq "$d-2" "$(cat "$TMP/out")" "the other worktree"
}

test_prune_takes_no_file_that_koji_did_not_write() {
  local d what; _proj; ( cd "$P" && git branch -M main )
  echo '{"run_id":"r1","plan":".koji/plans/x.md","final_result":"PASS"}' > "$R/run-record.json"
  _rk x; d="$P/$(cat "$TMP/out")"; mkdir -p "$P/.koji/plans"
  printf -- '---\nstatus: completed\n---\n# Done\n\nKept: %s\n' "$(basename "$d")" > "$P/.koji/plans/x.md"
  ( cd "$P" && git add -A && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm plan )
  for what in 'echo mine > "$d/my-note.md"' 'echo mine >> "$d/rules.md"' 'mkfifo "$d/my-note.md"'; do
    cp "$d/rules.md" "$TMP/rules"; eval "$what"
    ( cd "$P" && "$RK" prune --apply ) > "$TMP/out" 2>&1; [ -d "$d" ] && _ok || _fail "$what: deleted"; assert_file_contains "1 to clean by hand" "$TMP/out"
    cp "$TMP/rules" "$d/rules.md"; rm -f "$d/my-note.md"
  done
  # The owner writes while prune is at work: it goes back under its name.
  _shim mv 'case "$2" in (*.retired-*) echo mine > "$1/my-note.md" ;; esac; exec "$REAL" "$@"'
  ( cd "$P" && PATH="$TMP/shim:$PATH" "$RK" prune --apply ) > "$TMP/out" 2>&1; assert_file_contains mine "$d/my-note.md"
  rm "$d/my-note.md"; : > "$d/.DS_Store"; ( cd "$P" && "$RK" prune --apply ) > "$TMP/out" 2>&1; [ ! -d "$d" ] && _ok || _fail "koji's own copy goes: $(cat "$TMP/out")"
}

test_two_finishes_at_once_lose_no_review() {
  local d n; _proj; echo '{"run_id":"r1"}' > "$R/run-record.json"; _review "$TMP/ra" a A; _review "$TMP/rb" b B; _review "$TMP/rc" c C
  _rk plan --review-dir "$TMP/ra"; d="$P/$(cat "$TMP/out")"
  ( cd "$P" && "$RK" "$R" plan --review-dir "$TMP/rb" ) > /dev/null 2>&1 & ( cd "$P" && "$RK" "$R" plan --review-dir "$TMP/rc" ) > /dev/null 2>&1 & wait
  for n in A B C; do grep -lq "\"n\":\"$n\"" "$d"/review*/verdict.json; assert_exit 0 $? "the verdict of $n is kept"; done
}

test_a_renamed_note_and_a_linked_folder_lose_nothing() {
  local d; _proj; echo '{"run_id":"r1"}' > "$R/run-record.json"; mkdir "$R/work"; echo note > "$R/work/Notes.md"; echo n > "$R/work/n.md"; echo w > "$R/work.md"
  _rk plan; d="$P/$(cat "$TMP/out")"; mv "$R/work/Notes.md" "$R/work/x"; mv "$R/work/x" "$R/work/notes.md"; _rk plan
  assert_eq note "$(cat "$d/work/notes.md")" "only its case changed: it is one file on some disks"; [ -e "$R/kept-dir" ]; assert_exit 0 $?
  # The owner moved the folder and left a link: a note that the run has no more is not deleted through it.
  mv "$d/work" "$TMP/moved"; ln -s "$TMP/moved" "$d/work"; rm -r "$R/work"; _rk plan
  assert_eq n "$(cat "$TMP/moved/n.md")"
}

test_a_refresh_that_stopped_half_way_is_finished() {
  local rel d; _proj; echo '{"run_id":"r1","finished_at":"1"}' > "$R/run-record.json"; _rk plan; rel="$(cat "$TMP/out")"; d="$P/$rel"
  # It had replaced one record; its list was not final, and each finish writes another time into the record.
  echo '{"run_id":"r1","finished_at":"2"}' > "$d/run-record.json"; rm "$d/.koji-keep-complete"
  "$KOJI/bin/koji-py" -c 'import hashlib,json,sys; p=sys.argv[1]+"/.koji-keep-files"; v=json.load(open(p)); v["pending"]={"run-record.json": hashlib.sha256(open(sys.argv[1]+"/run-record.json","rb").read()).hexdigest()}; json.dump(v, open(p,"w"))' "$d"
  echo '{"run_id":"r1","finished_at":"3"}' > "$R/run-record.json"; _rk plan
  assert_eq "$rel" "$(cat "$TMP/out")" "$(cat "$TMP/err")"; [ -e "$d/.koji-keep-complete" ] && _ok || _fail "whole again"; assert_file_not_contains pending "$d/.koji-keep-files"
}

test_a_run_that_was_reopened_during_the_copy_is_not_marked_as_kept() {
  _proj; echo '{"run_id":"r1","finished_at":"1"}' > "$R/run-record.json"
  # The other session reopens it between the copy and its mark.
  _shim cmp 'case "$2" in (*/run-record.json) echo "{\"run_id\":\"r1\"}" > "$2" ;; esac; exec "$REAL" "$@"'
  RC=0; ( cd "$P" && PATH="$TMP/shim:$PATH" "$RK" "$R" plan ) > "$TMP/out" 2>"$TMP/err" || RC=$?
  assert_exit 0 "$RC"; [ ! -e "$R/kept-dir" ]; assert_exit 0 $? "no licence to delete it"; assert_file_contains "went on meanwhile" "$TMP/err"
}

test_a_run_that_was_reopened_before_the_copy_is_not_marked_as_kept() {
  local f; _proj; echo '{"run_id":"r1","started_at":"1","finished_at":"2"}' > "$R/run-record.json"
  # Its records are copied as they are now, and they are the same afterwards: but the run is open.
  _shim git 'case " $* " in (*" check-ignore "*) rm -f "'"$R"'/final-result"; echo "{\"run_id\":\"r1\",\"started_at\":\"1\"}" > "'"$R"'/run-record.json" ;; esac; exec "$REAL" "$@"'
  RC=0; ( cd "$P" && PATH="$TMP/shim:$PATH" "$RK" "$R" plan ) > "$TMP/out" 2>"$TMP/err" || RC=$?
  assert_exit 0 "$RC"; [ ! -e "$R/kept-dir" ]; assert_exit 0 $? "no licence to delete it"; assert_file_contains "went on meanwhile" "$TMP/err"
  echo '{"run_id":"r1","started_at":"1","finished_at":"2"}' > "$R/run-record.json"; echo PASS > "$R/final-result"; _rk plan; [ -e "$R/kept-dir" ]; assert_exit 0 $? "a finished run gets it"
}

test_a_copy_that_is_older_than_the_run_replaces_nothing() {
  local d; _proj; echo '{"run_id":"r1","finished_at":"1"}' > "$R/run-record.json"; _rk plan; d="$P/$(cat "$TMP/out")"
  # A second copy waits; the run goes on, and its own finish has refreshed the folder by now.
  echo '{"run_id":"r1","finished_at":"2"}' > "$R/run-record.json"; rm -f "$R/kept-dir"
  _shim git 'case " $* " in (*" ls-files -- "*) echo "{\"run_id\":\"r1\",\"finished_at\":\"3\"}" | tee "'"$R"'/run-record.json" > "'"$d"'/run-record.json" ;; esac; exec "$REAL" "$@"'
  RC=0; ( cd "$P" && PATH="$TMP/shim:$PATH" "$RK" "$R" plan ) > "$TMP/out" 2>"$TMP/err" || RC=$?
  assert_exit 0 "$RC"; assert_file_contains "the run went on during the copy" "$TMP/err"; assert_file_contains '"3"' "$d/run-record.json"; [ ! -e "$R/kept-dir" ]; assert_exit 0 $? "the run folder stays"
  assert_eq "" "$(find "$P/.koji" -name '.new-*' 2>/dev/null)" "the copy is gone"
  # The run got a result that this copy does not have: it takes nothing away.
  mv "$R/final-result" "$TMP/earlier-result"
  _shim git 'case " $* " in (*" ls-files -- "*) echo BLOCKED | tee "'"$R"'/final-result" > "'"$d"'/final-result" ;; esac; exec "$REAL" "$@"'
  RC=0; ( cd "$P" && PATH="$TMP/shim:$PATH" "$RK" "$R" plan ) > "$TMP/out" 2>"$TMP/err" || RC=$?
  assert_exit 0 "$RC"; assert_file_contains "the run went on during the copy" "$TMP/err"; assert_file_contains BLOCKED "$d/final-result"
}

test_an_extra_file_outlives_a_refresh_that_stopped_before_its_list() {
  local d; _proj; echo '{"run_id":"r1"}' > "$R/run-record.json"; _rk plan; d="$P/$(cat "$TMP/out")"; echo x > "$TMP/notes.txt"
  # The refresh has moved every file and stops before it seals the list.
  _koji_tree "$TMP/k" koji-run-keep; sed 's/^    seal(old, known, had + extras)$/    sys.exit(9)/' "$RK" > "$TMP/k/bin/koji-run-keep"; grep -q 'sys.exit(9)' "$TMP/k/bin/koji-run-keep"; assert_exit 0 $?
  chmod +x "$TMP/k/bin/koji-run-keep"; ( cd "$P" && "$TMP/k/bin/koji-run-keep" "$R" plan "$TMP/notes.txt" ) > /dev/null 2>&1
  assert_eq x "$(cat "$d/notes.txt")"; assert_file_contains pending "$d/.koji-keep-files"
  _rk plan; assert_eq "$d" "$P/$(cat "$TMP/out")" "$(cat "$TMP/err")"; assert_eq x "$(cat "$d/notes.txt" 2>/dev/null)" "the next finish does not name it"; _rk plan; assert_eq x "$(cat "$d/notes.txt" 2>/dev/null)"
}

test_a_helper_named_with_either_slash_runs_through_bash_on_windows() {
  local out; out=$("$KOJI/bin/koji-py" - "$KOJI/bin/koji-run-record" <<'PY'
import importlib.machinery, importlib.util, ntpath, os, shutil, sys, types
loader = importlib.machinery.SourceFileLoader("rr", sys.argv[1]); m = importlib.util.module_from_spec(importlib.util.spec_from_loader("rr", loader)); loader.exec_module(m)
m.os = types.SimpleNamespace(name="nt", path=ntpath); m.shutil = types.SimpleNamespace(which=lambda n: n); m.KOJI_BIN = "C:\\k\\bin"
for a in ("C:/k/bin/koji-py", "C:\\k\\bin\\koji-py", "c:/K/bin/koji-py", "sh"):
    print(" ".join(m.helper_argv([a, "x"])))
PY
  )
  assert_eq "$(printf 'bash C:/k/bin/koji-py x\nbash C:/k/bin/koji-py x\nbash c:/K/bin/koji-py x\nsh x')" "$out"
}
