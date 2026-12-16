# The /wrap Step 2c gate, path comparisons and addition-only byte preview.

export HOME="$TMP/home"
mkdir -p "$HOME"
SHELLS=(bash)
if command -v zsh >/dev/null; then SHELLS+=(zsh); fi

_preview_repo() {
  PREVIEW_REPO="$TMP/$1"
  mkdir -p "$PREVIEW_REPO/notes/plans" "$PREVIEW_REPO/notes/research" "$PREVIEW_REPO/src"
  git -C "$PREVIEW_REPO" init -q &&
    printf 'docs_dir: notes\ndocs:\n  stale_threshold: 0\n' > "$PREVIEW_REPO/.koji.yaml"
}

_preview_commit() {
  git -C "$PREVIEW_REPO" add -A &&
    git -C "$PREVIEW_REPO" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm "$1"
}

_doc_status() { (cd "$PREVIEW_REPO" && "$KOJI/bin/koji-doc-status" "$@"); }

_preview_block() {
  awk -v anchor="$1" '
    /^## Step 2c / { step = 1; next }
    /^## Step 3 / { exit }
    step && /^```bash$/ { block = 1; body = ""; found = 0; next }
    block && /^```$/ {
      if (found) { printf "%s", body; exit }
      block = 0
    }
    block { body = body $0 "\n"; if (index($0, anchor)) found = 1 }
  ' "$KOJI/wrap/SKILL.md" | sed 's|~/.claude/skills/koji/|"$KOJI"/|g' > "$2"
  [ -s "$2" ]
}

_run_preview_block() (
  cd "$PREVIEW_REPO" || exit 1
  unset PROJECT_ROOT DOCS_PATH PLANS_DIR RESEARCH_DIR
  "$@"
)

test_loko_preview_gate_and_evidence_in_fresh_shells() {
  _preview_repo gate || { _fail 'repo setup failed'; return; }
  cat > "$PREVIEW_REPO/notes/agent-session.md" <<'EOF'
## Load on Kick-Off
<!--
- notes/example.md
-->
- notes/current.md
- [Section](/./notes/../notes/current.md#details)
EOF
  printf 'existing\n' > "$PREVIEW_REPO/notes/current.md"
  _preview_commit start || { _fail 'first commit failed'; return; }
  local session_dir
  session_dir=$(cd "$PREVIEW_REPO" && eval "$("$KOJI/bin/koji-detect")" && printf '%s' "$SESSION_DIR")
  mkdir -p "$session_dir"
  git -C "$PREVIEW_REPO" rev-parse HEAD > "$session_dir/start"
  printf 'session change\n' > "$PREVIEW_REPO/src/committed"
  _preview_commit 'Change the parser' || { _fail 'session commit failed'; return; }
  printf 'working tree edit\n' >> "$PREVIEW_REPO/notes/current.md"

  _preview_block 'LOKO_HAS_BULLETS=$(' "$TMP/loko-gate.sh" &&
    _preview_block 'SESSION_START=$(cat' "$TMP/loko-evidence.sh" || { _fail 'block extraction failed'; return; }
  local shell out
  for shell in "${SHELLS[@]}"; do
    out=$(_run_preview_block "$shell" "$TMP/loko-gate.sh")
    assert_contains 'TAGGED_EXISTS=' "$out" "$shell gate"
    assert_contains 'ACTIVE_PLAN_COUNT=0' "$out" "$shell gate"
    assert_contains 'LOKO_HAS_BULLETS=notes/current.md' "$out" "$shell opens Pass C"
    assert_contains $'notes/current.md\tuntagged\t-\t-\t-\t-' "$out" "$shell six fields"
    assert_eq 1 "$(printf '%s\n' "$out" | grep -c '^notes/current.md')" "$shell alias deduplication"
    assert_not_contains 'notes/example.md' "$out" "$shell ignores comment example"
    out=$(_run_preview_block "$shell" "$TMP/loko-evidence.sh")
    assert_contains 'src/committed' "$out" "$shell committed path"
    assert_contains 'notes/current.md' "$out" "$shell working-tree path"
    assert_contains 'Change the parser' "$out" "$shell session commit subject"
  done
}

test_loko_preview_normalizes_and_filters_additions_before_an_unrelated_removal() {
  _preview_repo proposals || { _fail 'repo setup failed'; return; }
  local log="$PREVIEW_REPO/notes/agent-session.md"
  cat > "$log" <<'EOF'
## Load on Kick-Off
- [Old](/notes/./dropped.md#end)
- [Keep](/notes/keep.md#start)
- notes/remove.md
- notes/with space.md
EOF
  printf 'old doc with more bytes\n' > "$PREVIEW_REPO/notes/dropped.md"
  printf 'keep\n' > "$PREVIEW_REPO/notes/keep.md"
  printf 'remove\n' > "$PREVIEW_REPO/notes/remove.md"
  printf 'add\n' > "$PREVIEW_REPO/notes/add.md"
  printf 'space\n' > "$PREVIEW_REPO/notes/with space.md"
  _preview_commit 'Earlier wrap' || { _fail 'earlier wrap failed'; return; }
  sed '/\[Old\]/d; s|/notes/keep.md#start|./notes/../notes/keep.md#start|' "$log" > "$TMP/current-log"
  cp "$TMP/current-log" "$log"
  _preview_commit 'Current wrap' || { _fail 'current wrap failed'; return; }

  assert_eq 'notes/dropped.md' "$(_doc_status --loko-dropped 3)" 'only the departed path counts as a recent drop'
  assert_contains $'notes/keep.md\testablished\tno\t2' "$(_doc_status --loko-history)" 'alias preserves first-seen commit'
  assert_contains $'notes/with space.md\tuntagged' "$(_doc_status --load-on-kickoff)" 'plain path can contain spaces'

  _preview_block ' --loko-normalize ' "$TMP/loko-normalize.sh" &&
    _preview_block 'loko-dropped 3' "$TMP/loko-dropped.sh" &&
    _preview_block ' --loko-preview ' "$TMP/loko-preview.sh" || { _fail 'block extraction failed'; return; }
  local dropped normalized filtered shell out
  local candidates=$'/notes/./dropped.md\n./notes/keep.md\nnotes/../notes/add.md\n/notes/add.md#details\nnotes/with space.md'
  for shell in "${SHELLS[@]}"; do
    sed -n '1p' "$TMP/loko-normalize.sh" > "$TMP/loko-normalize-run.sh"
    printf '%s\nLOKO_CANDIDATES\n' "$candidates" >> "$TMP/loko-normalize-run.sh"
    normalized=$(_run_preview_block "$shell" "$TMP/loko-normalize-run.sh")
    assert_eq $'notes/dropped.md\nnotes/keep.md\nnotes/add.md\nnotes/with space.md' "$normalized" "$shell canonical candidates"
    dropped=$(_run_preview_block "$shell" "$TMP/loko-dropped.sh")
    filtered=$(printf '%s\n' "$normalized" | grep -vxF -- "$dropped")
    sed -n '1p' "$TMP/loko-preview.sh" > "$TMP/loko-preview-run.sh"
    printf '%s\nLOKO_ADDITIONS\n' "$filtered" >> "$TMP/loko-preview-run.sh"
    out=$(_run_preview_block "$shell" "$TMP/loko-preview-run.sh")
    assert_contains $'notes/keep.md\t0\twarning-budget\talready-listed' "$out" "$shell canonical listed path"
    assert_contains $'notes/add.md\t4\twarning-budget\tuntagged' "$out" "$shell added path"
    assert_contains 'Total added bytes 4 (warning budget 4, working docs 0).' "$out" "$shell addition-only total"
    assert_not_contains 'dropped.md' "$out" "$shell recent drop filtered"
    assert_not_contains 'remove.md' "$out" "$shell simultaneous removal separate"
    assert_eq 'Total added bytes 0 (warning budget 0, working docs 0).' "$(_doc_status --loko-preview </dev/null | tail -1)" 'removal-only preview'
    cmp -s "$TMP/current-log" "$log" && _ok || _fail "$shell preview changed bullets"
  done
}

test_loko_preview_uses_the_current_size_and_stale_policy() {
  _preview_repo stale || { _fail 'repo setup failed'; return; }
  printf 'old\n' > "$PREVIEW_REPO/src/app"
  printf -- '---\ncovers: [src/app]\n---\nbody\n' > "$PREVIEW_REPO/notes/stale.md"
  printf 'research\n' > "$PREVIEW_REPO/notes/research/study.md"
  _preview_commit 'Add docs' || { _fail 'first commit failed'; return; }
  printf 'new\n' > "$PREVIEW_REPO/src/app"
  _preview_commit 'Change covered code' || { _fail 'code commit failed'; return; }
  printf 'new body\n' >> "$PREVIEW_REPO/notes/stale.md"
  local bytes out
  bytes=$(wc -c < "$PREVIEW_REPO/notes/stale.md" | tr -d ' ')
  out=$(_doc_status --loko-preview <<'EOF'
notes/stale.md
notes/research/study.md
./notes/stale.md#duplicate
EOF
  )
  assert_contains "$(printf 'notes/stale.md\t%s\twarning-budget\tstale' "$bytes")" "$out"
  assert_contains $'notes/research/study.md\t9\tworking-doc\tworking-doc' "$out"
  assert_contains "Total added bytes $((bytes + 9)) (warning budget $bytes, working docs 9)." "$out"
  printf '  stale_action: "skip" # project policy\n' >> "$PREVIEW_REPO/.koji.yaml"
  out=$(printf '%s\n' notes/stale.md notes/research/study.md | _doc_status --loko-preview)
  assert_contains $'notes/stale.md\t0\twarning-budget\tstale-skipped' "$out"
  assert_contains 'Total added bytes 9 (warning budget 0, working docs 9).' "$out"
}

test_loko_preview_flags_missing_and_unreadable_files() {
  _preview_repo errors || { _fail 'repo setup failed'; return; }
  local file="$PREVIEW_REPO/notes/unreadable.md" out
  printf 'private\n' > "$file"
  chmod 000 "$file"
  if [ -r "$file" ]; then
    # A privileged runner can still open the fixture. Simulate a failed count.
    mkdir -p "$TMP/preview-stub"
    printf '#!/bin/sh\n[ "$1" != -c ] || exit 1\nexec /usr/bin/wc "$@"\n' > "$TMP/preview-stub/wc"
    chmod +x "$TMP/preview-stub/wc"
    local PATH="$TMP/preview-stub:$PATH"
    export PATH
  fi
  out=$(printf '%s\n' notes/missing.md notes/unreadable.md | _doc_status --loko-preview)
  chmod 644 "$file"
  assert_contains $'notes/missing.md\t-\twarning-budget\tmissing' "$out"
  assert_contains $'notes/unreadable.md\t-\twarning-budget\tunreadable' "$out"
  assert_contains 'Total added bytes unknown. Measured 0 bytes' "$out"
  printf '## Load on Kick-Off\n- ./notes/missing.md\n' > "$PREVIEW_REPO/notes/agent-session.md"
  out=$(printf '%s\n' notes/missing.md | _doc_status --loko-preview)
  assert_contains $'notes/missing.md\t0\twarning-budget\talready-listed-missing' "$out"
  assert_contains 'Total added bytes 0' "$out"
}

test_loko_preview_matches_the_small_active_plan_set() {
  _preview_repo plans || { _fail 'repo setup failed'; return; }
  printf 'docs_dir: ./notes/\n' > "$PREVIEW_REPO/.koji.yaml"
  local n out plan_bytes
  for n in 1 2 3; do
    printf -- '---\nstatus: pending\n---\nplan\n' > "$PREVIEW_REPO/notes/plans/plan-$n.md"
    out=$(printf '%s\n' /notes/./plans/plan-1.md#step | _doc_status --loko-preview)
    if [ "$n" -le 2 ]; then
      assert_contains $'notes/plans/plan-1.md\t0\tworking-doc\tauto-loaded' "$out" "$n active plans"
      assert_contains 'Total added bytes 0 (warning budget 0, working docs 0).' "$out"
    else
      plan_bytes=$(wc -c < "$PREVIEW_REPO/notes/plans/plan-1.md" | tr -d ' ')
      assert_contains "Total added bytes $plan_bytes (warning budget 0, working docs $plan_bytes)." "$out" "$n active plans"
    fi
  done
}

test_loko_shared_documents_keep_leading_parent_components() {
  _preview_repo shared-links || { _fail 'repo setup failed'; return; }
  local out log="$PREVIEW_REPO/notes/agent-session.md"
  mkdir -p "$TMP/shared/plans"
  printf 'intro\n' > "$TMP/shared/API.md"
  printf '## Load on Kick-Off\n- ../shared/API.md\n- [Link](./../shared/API.md#intro)\n' > "$log"
  assert_eq $'../shared/API.md\tuntagged\t-\t-\t-\t-' "$(_doc_status --load-on-kickoff)"
  out=$(printf '%s\n' notes/../../shared/API.md | _doc_status --loko-preview)
  assert_contains $'../shared/API.md\t0\twarning-budget\talready-listed' "$out"
  _preview_commit shared || { _fail 'commit shared bullet'; return; }
  : > "$log"
  assert_eq '../shared/API.md' "$(_doc_status --loko-dropped 3)"
  out=$(printf '%s\n' ../shared/API.md ./../shared/API.md#intro | _doc_status --loko-preview)
  assert_contains 'Total added bytes 6 (warning budget 6, working docs 0).' "$out"
  assert_eq '../../shared/API.md' "$(printf '%s\n' ../../shared/API.md | _doc_status --loko-normalize)"

  printf 'docs_dir: ../shared\n' > "$PREVIEW_REPO/.koji.yaml"
  printf '# Plan\n' > "$TMP/shared/plans/open.md"
  out=$(printf '%s\n' ../shared/plans/open.md | _doc_status --loko-preview)
  assert_contains $'../shared/plans/open.md\t0\tworking-doc\tauto-loaded' "$out"
}
