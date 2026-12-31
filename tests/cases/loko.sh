#!/usr/bin/env bash
# tests/cases/loko.sh — koji-loko: the facts that /wrap Step 2c decides from.

export HOME="$TMP/home" KOJI_STATE_DIR="$TMP/state"
mkdir -p "$HOME"
P="$TMP/p"; LOG="$P/notes/agent-session.md"
G() { git -C "$P" -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }
_loko() { RC=0; ( cd "$P" && "$KOJI/bin/koji-loko" "$@" ) > "$TMP/out" 2>&1 || RC=$?; }
_row() { grep "^$1$(printf '\t')" "$TMP/out"; }
_doc() { mkdir -p "$(dirname "$P/$1")"; printf -- "$2" > "$P/$1"; }

_project() {   # one listed, one changed, one quiet tagged document, three plans; the session starts here
  rm -rf "$P" "$TMP/state"; mkdir -p "$P"; git -C "$P" init -q
  _doc .koji.yaml 'docs_dir: notes\n'
  _doc src/api/a.c 'a\n'; _doc src/ui.c 'u\n'; _doc src/db/x.c 'x\n'
  _doc notes/api.md '---\ncovers: [src/api]\n---\n# The API\nbody\n'
  _doc notes/ui.md '---\ncovers: [src/ui.c]\n---\n# The UI\nbody\n'
  _doc notes/db.md '---\ncovers: [src/db/]\n---\n# The database\nbody\n'
  _doc notes/none.md '---\ncovers: none\n---\n# Exempt\n'
  _doc notes/temp.md '# Phase notes\nTemporary working doc. Delete when phase 2 is done.\n'
  _doc notes/plans/open.md '---\nstatus: in-progress\n---\n# Open\n'
  _doc notes/plans/next.md '---\nstatus: pending\n---\n# Next\n'
  _doc notes/plans/third.md '---\nstatus: pending\n---\n# Third\n'
  _doc notes/plans/built.md '---\nstatus: in-progress\nwalks: [A]\nwalk-A: "PASS 2026-12-30"\npending-checks: [phone]\n---\n# Built\n'
  _doc notes/plans/done.md '---\nstatus: completed\n---\n# Done\n'
  printf '## Load on Kick-Off\n<!--\n- notes/example.md\n-->\n- [API](/notes/./api.md) <!-- pin -->\n- notes/temp.md\n- ./notes/plans/done.md\n- notes/plans/open.md\n- notes/gone.md\n\n## Session: one\n' > "$LOG"
  G add -A; G commit -qm start
  S=$(cd "$P" && eval "$("$KOJI/bin/koji-detect")" && mkdir -p "$SESSION_DIR" && printf %s "$SESSION_DIR"); git -C "$P" rev-parse HEAD > "$S/start"
}

test_facts_show_the_list_and_each_reason_to_add() {
  _project
  _doc src/ui.c 'u2\n'; G commit -qam ui; _doc src/db/x.c 'x\n// a comment\n'; _doc src/api/b.c 'b\n'; G add -A
  cp "$LOG" "$TMP/log"; _loko facts
  assert_exit 0 "$RC" "$(cat "$TMP/out")"
  assert_contains "pinned; 0 commits behind, covers 1 changed file(s)" "$(_row notes/api.md)"
  assert_contains "says: Temporary working doc. Delete when phase 2 is done." "$(_row notes/temp.md)"
  assert_contains "plan completed" "$(_row notes/plans/done.md)"; assert_contains "plan in-progress" "$(_row notes/plans/open.md)"
  assert_contains "missing" "$(_row notes/gone.md)"; assert_file_not_contains "example.md" "$TMP/out"
  assert_eq "$(printf 'notes/ui.md\t%s\tcovers 1 changed file(s)\t' "$(wc -c < "$P/notes/ui.md" | tr -d ' ')")stale" "$(_row notes/ui.md | sed 's/fresh$/stale/')" "a changed file is a reason"
  assert_contains "active plan (pending)" "$(_row notes/plans/next.md)"; assert_eq 1 "$(grep -c 'notes/plans/open.md' "$TMP/out")" "a listed plan is no candidate"
  assert_file_not_contains "built.md" "$TMP/out" "a plan that only waits for checks is no reason"
  printf -- '- notes/plans/built.md\n' > "$TMP/one"; sed "/^- notes.gone.md/r $TMP/one" "$TMP/log" > "$LOG"; _loko facts; assert_contains "plan in-progress; built, it waits only for checks" "$(_row notes/plans/built.md)" "a reason to take it off the list"; cp "$TMP/log" "$LOG"; _loko facts
  assert_eq "$(printf 'notes/db.md\tThe database')" "$(_row notes/db.md)" "a comment-only edit is no reason, the document is still named"
  assert_file_not_contains "notes/none.md" "$TMP/out" "covers: none stays out"
  local n; n=$(( $(wc -c < "$P/notes/api.md") + $(wc -c < "$P/notes/temp.md") ))
  assert_contains "Total: 4 documents, about $((n * 2 / 5)) tokens ($n bytes) of the 24000" "$(tail -n 1 "$TMP/out")" "plans do not count, a missing file does not either"
  cmp -s "$LOG" "$TMP/log"; assert_exit 0 $? "it only reads"
  tail -n 1 "$TMP/out" > "$TMP/total"; _loko total; cmp -s "$TMP/total" "$TMP/out"; assert_exit 0 $? "total: the same line alone"
}

test_facts_without_a_session_start_or_in_a_worktree() {
  _project; rm "$S/start"; _doc src/ui.c 'u2\n'; G commit -qam ui; _doc src/db/x.c 'x2\n'
  _loko facts; assert_contains "covers 1 changed file(s)" "$(_row notes/db.md)" "uncommitted work only"; assert_eq "$(printf 'notes/ui.md\tThe UI')" "$(_row notes/ui.md)"
  git -C "$P" rev-parse HEAD > "$S/start"; G worktree add -q "$TMP/w" -b side
  ( cd "$TMP/w" && "$KOJI/bin/koji-loko" facts ) > "$TMP/out" 2>&1
  assert_file_contains "Session start: the main checkout's marker" "$TMP/out"
}

test_facts_with_nothing_to_say() {
  rm -rf "$P"; mkdir -p "$P"; git -C "$P" init -q; _doc .koji.yaml 'docs_dir: notes\n'; _doc a.c 'x\n'; G add -A; G commit -qm one
  _loko facts; assert_exit 0 "$RC"; assert_eq "" "$(cat "$TMP/out")" "no Markdown file: silent"
  _doc README.md '# x\n'; G add -A; _loko facts; assert_file_contains 'Run `/inspect-doc-drift`' "$TMP/out"; assert_eq 1 "$(wc -l < "$TMP/out" | tr -d ' ')"
  _loko; assert_exit 2 "$RC"; _loko facts more; assert_exit 2 "$RC"
}

test_the_step_names_the_script_and_keeps_pins() {
  local step; step=$(awk '/^## Step 2c /{f=1} /^## Step 3 /{f=0} f' "$KOJI/wrap/SKILL.md")
  assert_contains "bin/koji-loko facts" "$step"; assert_contains "Only the owner removes a pin" "$step"; assert_contains "To undo" "$step"
}

test_a_stale_document_that_kick_off_skips_is_not_in_the_total() {
  _project; _doc .koji.yaml 'docs_dir: notes\ndocs:\n  stale_threshold: 0\n  stale_action: skip\n'
  _doc src/api/a.c 'a2\n'; G commit -qam api
  _loko total; local skip; skip="$(cat "$TMP/out")"
  _doc .koji.yaml 'docs_dir: notes\ndocs:\n  stale_threshold: 0\n'
  _loko total; local warn; warn="$(cat "$TMP/out")"
  assert_ne "$warn" "$skip"; assert_contains "Total: 3 documents" "$skip"; assert_contains "Total: 4 documents" "$warn"
  _doc .koji.yaml 'docs_dir: notes\ndocs:\n  stale_threshold: 0\n  stale_action: skip\n'; _loko facts
  assert_contains "skipped by /kick-off" "$(_row notes/api.md)"
  assert_contains "without 1 stale document(s) that /kick-off skips" "$skip"
  _doc src/ui.c 'u2\n'; G commit -qam ui; git -C "$P" rev-parse HEAD > "$S/start"; _loko facts
  assert_contains "skipped by /kick-off" "$(_row notes/ui.md)" "a candidate that kick-off would skip says so"
}

test_a_scan_that_fails_gives_no_facts() {
  local h; _project
  for h in koji-doc-status:--scan-tagged koji-plans-research:--filter; do
    rm -rf "$TMP/scan"; mkdir -p "$TMP/scan"; cp -R "$KOJI/bin" "$TMP/scan/"
    printf '#!/usr/bin/env bash\n[ "$1" != %s ] || exit 1\nexec "%s" "$@"\n' "${h#*:}" "$KOJI/bin/${h%:*}" > "$TMP/scan/bin/${h%:*}"
    RC=0; ( cd "$P" && "$TMP/scan/bin/koji-loko" facts ) > "$TMP/out" 2>&1 || RC=$?
    assert_exit 1 "$RC" "$h"; assert_file_contains "leave the list as it is" "$TMP/out"; assert_file_not_contains "Total:" "$TMP/out"
  done
}

test_a_failed_git_grep_is_no_empty_list() {
  _project; mkdir -p "$TMP/shim"; printf '#!/bin/sh\ncase " $* " in *" grep "*) exit 128 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$TMP/shim/git"; chmod +x "$TMP/shim/git"
  ( PATH="$TMP/shim:$PATH"; _loko facts; exit "$RC" ); assert_exit 1 $? "$(cat "$TMP/out")"; assert_file_contains "leave the list as it is" "$TMP/out"
}

test_a_size_that_is_not_known_is_said() {
  _project; rm -rf "$TMP/size"; mkdir -p "$TMP/size"; cp -R "$KOJI/bin" "$TMP/size/"
  printf '#!/usr/bin/env bash\ncase "$*" in "--loko-bytes notes/temp.md") exit 1 ;; esac\nexec "%s" "$@"\n' "$KOJI/bin/koji-doc-status" > "$TMP/size/bin/koji-doc-status"
  ( cd "$P" && "$TMP/size/bin/koji-loko" total ) > "$TMP/out" 2>&1; assert_file_contains "size of 1 document(s) is not known" "$TMP/out"
}

test_a_covers_path_has_one_spelling() {
  local c want
  while read -r c want; do
    _project; _doc notes/rel.md "---\ncovers: [$c]\n---\n# Rel\n"; G add -A; G commit -qm rel; git -C "$P" rev-parse HEAD > "$S/start"; _doc src/api/a.c 'a2\n'; _loko facts
    if [ "$want" = yes ]; then assert_contains "covers 1 changed file(s)" "$(_row notes/rel.md)" "$c"; else assert_eq "$(printf 'notes/rel.md\tRel')" "$(_row notes/rel.md)" "$c"; fi
  done <<'T'
./src/api/ yes
.//src//api yes
./ yes
./src/ap no
T
}

test_a_covers_path_can_hold_spaces() {
  _project
  _doc 'src/My App/a.swift' 'a\n'; _doc src/My/x.swift 'x\n'; _doc notes/app.md '---\ncovers: ["src/My App/"]\n---\n# The app\n'
  G add -A; G commit -qm app; git -C "$P" rev-parse HEAD > "$S/start"
  _doc 'src/My App/a.swift' 'a2\n'; _doc src/My/x.swift 'x2\n'
  _loko facts
  assert_contains "covers 1 changed file(s)" "$(_row notes/app.md)"
  _doc 'src/My App/a.swift' 'a\n'; _loko facts
  assert_eq "notes/app.md$(printf '\t')The app" "$(_row notes/app.md)" "src/My/x.swift is not covered"
}

test_a_plan_is_listed_once_whatever_docs_dir_looks_like() {
  _project; _doc .koji.yaml 'docs_dir: ./notes/\n'; _loko facts
  assert_eq 1 "$(grep -c 'plans/open\.md' "$TMP/out")" "$(cat "$TMP/out")"
  assert_contains "active plan" "$(_row notes/plans/next.md)"
}

test_a_failed_project_detection_stops() {
  _project; rm -rf "$TMP/nodetect"; mkdir -p "$TMP/nodetect"; cp -R "$KOJI/bin" "$TMP/nodetect/"
  printf '#!/usr/bin/env bash\n"%s"\nexit 3\n' "$KOJI/bin/koji-detect" > "$TMP/nodetect/bin/koji-detect"   # output, then a failure
  RC=0; ( cd "$P" && "$TMP/nodetect/bin/koji-loko" total ) > "$TMP/out" 2>&1 || RC=$?
  assert_exit 1 "$RC" "$(cat "$TMP/out")"
  assert_file_not_contains "Total:" "$TMP/out"
}
