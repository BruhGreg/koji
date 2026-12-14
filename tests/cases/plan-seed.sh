#!/usr/bin/env bash
# tests/cases/plan-seed.sh — koji-plan-seed: /duet-plan started from a saved
# plan, and the agreed plan written back in place.

SEED="$KOJI/bin/koji-plan-seed"

_repo() {   # a fresh git repo at $TMP/repo with a committed plan, and an empty run dir
  rm -rf "$TMP/repo" "$TMP/run"; mkdir -p "$TMP/repo/plans" "$TMP/run"
  printf -- '---\nstatus: locked\nowner: team\nduet-setup: codex|max|max|inherit\nduet-rounds: 4\n---\n\n# Cache rewrite\n\nStep one.\n\n---\n\nStep two after a rule.\n' > "$TMP/repo/plans/cache.md"
  ( cd "$TMP/repo" && git init -q && git add . \
      && git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm init )
}
_phys() { printf '%s/%s' "$(cd "$TMP/repo/plans" && pwd -P)" "$1"; }   # the physical path the helper records
_fm() {   # the front matter Step 3 builds
  printf 'status: pending\norigin-session: 2026-12-01\ntarget: implementation\nduet-setup: both|high|high|inherit\nduet-rounds: 2\nduet-outside: r1=agy xhigh, r2=agy xhigh\n' > "$TMP/run/fm"
}

# --- init ---------------------------------------------------------------------------
test_init_splits_front_matter_and_seeds_round_one() {
  _repo
  local hint rc=0
  hint=$("$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run") || rc=$?
  assert_exit 0 "$rc"
  assert_eq "Cache rewrite" "$hint" "the topic hint is the first heading"
  assert_file_contains "owner: team" "$TMP/run/seed-frontmatter"
  assert_file_not_contains "Step one" "$TMP/run/seed-frontmatter" "the body is not front matter"
  assert_file_contains "Step two after a rule." "$TMP/run/seed-body.md" "a --- in the body stays in the body"
  assert_eq "VERDICT: AGREE" "$(tail -n1 "$TMP/run/round-1-claude.md")" "the saved plan is round 1's position"
  assert_eq "$(_phys cache.md)" "$(cat "$TMP/run/seed.path")"
  if [ -e "$TMP/run/keep" ]; then _fail "a tracked, clean plan got a keep marker"; else _ok; fi
}

test_init_keeps_an_original_git_does_not_hold() {
  _repo
  printf 'edited\n' >> "$TMP/repo/plans/cache.md"
  "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null
  if [ -e "$TMP/run/keep" ]; then _ok; else _fail "a dirty plan got no keep marker"; fi
  rm -rf "$TMP/run"; mkdir -p "$TMP/run"
  printf '# Loose\n\nbody\n' > "$TMP/repo/plans/loose.md"
  "$SEED" init "$TMP/repo/plans/loose.md" "$TMP/run" >/dev/null
  if [ -e "$TMP/run/keep" ]; then _ok; else _fail "an untracked plan got no keep marker"; fi
  rm -rf "$TMP/run" "$TMP/nogit"; mkdir -p "$TMP/run" "$TMP/nogit"
  printf 'no heading here\n' > "$TMP/nogit/notes.md"
  local hint; hint=$("$SEED" init "$TMP/nogit/notes.md" "$TMP/run")
  if [ -e "$TMP/run/keep" ]; then _ok; else _fail "a plan outside git got no keep marker"; fi
  assert_eq "notes" "$hint" "no heading: the file name"
}

test_init_refuses_a_missing_file_or_an_empty_body() {
  _repo
  local rc=0
  "$SEED" init "$TMP/repo/plans/nope.md" "$TMP/run" 2>"$TMP/e" || rc=$?
  assert_exit 2 "$rc" "a missing plan"
  assert_file_contains "not a readable plan file" "$TMP/e"
  printf -- '---\nstatus: pending\n---\n\n   \n' > "$TMP/repo/plans/empty.md"
  rc=0; "$SEED" init "$TMP/repo/plans/empty.md" "$TMP/run" 2>"$TMP/e" || rc=$?
  assert_exit 2 "$rc" "a front-matter-only plan"
  assert_file_contains "no body to review" "$TMP/e"
}

# --- writeback ------------------------------------------------------------------------
test_writeback_keeps_the_seed_s_keys_and_replaces_duet_keys() {
  _repo; _fm
  "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null
  printf '\n# Cache rewrite\n\nRevised step.\n' > "$TMP/run/body"
  local out rc=0
  out=$("$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm") || rc=$?
  assert_exit 0 "$rc"
  assert_eq "$(_phys cache.md)" "$out" "written in place"
  local p="$TMP/repo/plans/cache.md"
  assert_file_contains "status: locked" "$p" "the seed's status stays"
  assert_file_contains "owner: team" "$p" "the seed's other keys stay"
  assert_file_contains "duet-setup: both|high|high|inherit" "$p" "duet keys are the run's"
  assert_file_not_contains "duet-rounds: 4" "$p" "the old duet keys are gone"
  assert_file_not_contains "status: pending" "$p" "the run's non-duet keys are not added"
  assert_file_contains "Revised step." "$p"
  if ls -a "$TMP/repo/plans" | grep -q '\.tmp$'; then _fail "a temp file was left"; else _ok; fi
}

test_writeback_without_seed_front_matter_writes_the_run_s() {
  _repo; _fm
  printf '# Bare plan\n\nbody\n' > "$TMP/repo/plans/bare.md"
  "$SEED" init "$TMP/repo/plans/bare.md" "$TMP/run" >/dev/null
  printf '\n# Bare plan\n\nnew body\n' > "$TMP/run/body"
  "$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" >/dev/null
  assert_eq "---" "$(head -n1 "$TMP/repo/plans/bare.md")"
  assert_file_contains "status: pending" "$TMP/repo/plans/bare.md" "the whole front matter"
  assert_file_contains "new body" "$TMP/repo/plans/bare.md"
}

test_a_plan_edited_during_the_run_is_never_overwritten() {
  _repo; _fm
  "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null
  printf 'my edit\n' >> "$TMP/repo/plans/cache.md"
  local before; before=$(cat "$TMP/repo/plans/cache.md")
  printf '\n# Cache rewrite\n\nRevised.\n' > "$TMP/run/body"
  : > "$TMP/repo/plans/cache.duet.md"   # a sidecar from an earlier run
  local out rc=0
  out=$("$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm") || rc=$?
  assert_exit 3 "$rc"
  assert_eq "$before" "$(cat "$TMP/repo/plans/cache.md")" "the edited plan is untouched"
  assert_eq "$(_phys cache.duet-2.md)" "$out" "the existing sidecar is not overwritten"
  assert_file_contains "Revised." "$out"
  assert_eq "" "$(cat "$TMP/repo/plans/cache.duet.md")" "the earlier sidecar is unchanged"
}

test_writeback_refuses_an_empty_body() {
  _repo; _fm
  "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null
  printf '\n  \n' > "$TMP/run/body"
  local before rc=0; before=$(cat "$TMP/repo/plans/cache.md")
  "$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc"
  assert_eq "$before" "$(cat "$TMP/repo/plans/cache.md")" "a saved plan is never blanked"
}

test_a_failed_write_leaves_the_plan_and_no_temp_file() {
  _repo; _fm
  "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null
  printf '\n# Cache rewrite\n\nRevised.\n' > "$TMP/run/body"
  local before rc=0; before=$(cat "$TMP/repo/plans/cache.md")
  chmod a-w "$TMP/repo/plans"
  "$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" >/dev/null 2>"$TMP/e" || rc=$?
  chmod u+w "$TMP/repo/plans"
  assert_exit 125 "$rc"
  assert_eq "$before" "$(cat "$TMP/repo/plans/cache.md")" "the plan is untouched"
  if ls -a "$TMP/repo/plans" | grep -q '\.tmp$'; then _fail "a temp file was left"; else _ok; fi
}

test_an_unchanged_crlf_seed_comes_back_byte_for_byte() {
  # Locked in round 1, the body is seed-body.md itself: CRLF, its own VERDICT
  # line and trailing blank lines all survive; kept front-matter lines too.
  _repo; _fm
  printf -- '---\r\nowner: team\r\nduet-rounds: 3\r\n---\r\n\r\n# Old plan\r\n\r\nVERDICT: AGREE\r\n\r\n' > "$TMP/repo/plans/crlf.md"
  "$SEED" init "$TMP/repo/plans/crlf.md" "$TMP/run" >/dev/null
  "$SEED" writeback "$TMP/run" "$TMP/run/seed-body.md" "$TMP/run/fm" >/dev/null
  python3 -I - "$TMP/repo/plans/crlf.md" "$TMP/run/seed-body.md" <<'PY' > "$TMP/check"
import sys
out = open(sys.argv[1], "rb").read(); body = open(sys.argv[2], "rb").read()
print("body-ok" if out.endswith(body) else "body-changed")
print("crlf-ok" if out.startswith(b"---\r\nowner: team\r\n") else "crlf-changed")
print("duet-crlf-ok" if b"duet-setup: both|high|high|inherit\r\n" in out else "duet-crlf-changed")
PY
  # Exact lines: a substring match on "crlf-ok" would also hit "duet-crlf-ok".
  assert_eq "$(printf 'body-ok\ncrlf-ok\nduet-crlf-ok')" "$(cat "$TMP/check")" "body bytes, kept CRLF lines, new duet lines in CRLF"
}

test_writeback_keeps_the_plan_s_file_mode() {
  _repo; _fm
  chmod 644 "$TMP/repo/plans/cache.md"
  "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null
  printf '\n# Cache rewrite\n\nRevised.\n' > "$TMP/run/body"
  "$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" >/dev/null
  assert_eq "644" "$(python3 -I -c 'import os, stat, sys; print(oct(stat.S_IMODE(os.stat(sys.argv[1]).st_mode))[2:])' "$TMP/repo/plans/cache.md")" "a temp file's 600 mode does not leak"
}

test_every_key_shape_after_a_duet_key_is_kept() {
  # A duet-* entry ends at the next top-level line, whatever its key looks like:
  # a quoted or dotted key is a user field, never a continuation to drop.
  _repo; _fm
  printf -- '---\nduet-rounds: 4\n"owner": team\nreview.owner: ana\nduet-outside:\n# reviewers\n  - r1=agy\n  - r2=agy\n# a comment\nstatus: locked\n---\n\n# Plan\n\nbody\n' > "$TMP/repo/plans/keys.md"
  "$SEED" init "$TMP/repo/plans/keys.md" "$TMP/run" >/dev/null
  printf '\n# Plan\n\nnew body\n' > "$TMP/run/body"
  "$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" >/dev/null
  local p="$TMP/repo/plans/keys.md"
  assert_file_contains '"owner": team' "$p" "a quoted key after a duet key"
  assert_file_contains "review.owner: ana" "$p" "a dotted key after a duet key"
  assert_file_contains "# a comment" "$p" "a comment"
  assert_file_contains "status: locked" "$p"
  assert_file_not_contains "  - r1=agy" "$p" "a duet value's continuation lines go with it, past a comment"
  assert_file_not_contains "duet-rounds: 4" "$p"
  assert_file_contains "duet-outside: r1=agy xhigh, r2=agy xhigh" "$p" "the run's duet lines"
}

test_a_symlinked_seed_revises_the_file_it_points_at() {
  _repo; _fm
  ln -s cache.md "$TMP/repo/plans/link.md"
  "$SEED" init "$TMP/repo/plans/link.md" "$TMP/run" >/dev/null
  assert_eq "$(_phys cache.md)" "$(cat "$TMP/run/seed.path")" "the real file is recorded"
  printf '\n# Cache rewrite\n\nRevised through the link.\n' > "$TMP/run/body"
  "$SEED" writeback "$TMP/run" "$TMP/run/body" "$TMP/run/fm" >/dev/null
  if [ -L "$TMP/repo/plans/link.md" ]; then _ok; else _fail "the symlink was replaced"; fi
  assert_file_contains "Revised through the link." "$TMP/repo/plans/cache.md" "the target is revised"
}

# --- the lead's name (0.16.0) --------------------------------------------------------
test_seeding_names_round_one_after_the_lead_cli() {
  _repo
  local rc=0
  CODEX_THREAD_ID=t1 "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null || rc=$?
  assert_exit 0 "$rc" "codex lead"
  assert_eq "VERDICT: AGREE" "$(tail -n1 "$TMP/run/round-1-codex.md")" "a Codex lead: round-1-codex.md"
  if [ -e "$TMP/run/round-1-claude.md" ]; then _fail "a Codex lead wrote round-1-claude.md"; else _ok; fi
  _repo
  ANTIGRAVITY_CONVERSATION_ID=c1 "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" >/dev/null
  assert_eq "VERDICT: AGREE" "$(tail -n1 "$TMP/run/round-1-agy.md")" "an agy lead: round-1-agy.md"
  _repo; rc=0
  KOJI_LEAD_FAMILY=codex "$SEED" init "$TMP/repo/plans/cache.md" "$TMP/run" 2>"$TMP/e" || rc=$?
  assert_exit 2 "$rc" "an unknown lead stops the seed"
  assert_file_contains "the lead is unknown" "$TMP/e"
}
