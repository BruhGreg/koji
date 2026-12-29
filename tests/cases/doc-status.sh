# koji-doc-status: the ## Load on Kick-Off bullet parser and the tagged-document scan.

DS="$KOJI/bin/koji-doc-status"
export PROJECT_ROOT="$TMP/proj"
export DOCS_PATH="$PROJECT_ROOT/.koji"
export PLANS_DIR="$DOCS_PATH/plans"
export RESEARCH_DIR="$DOCS_PATH/research"
mkdir -p "$PLANS_DIR" "$RESEARCH_DIR"
SESSION="$DOCS_PATH/agent-session.md"

_loko_paths() { "$DS" --load-on-kickoff | cut -f1 | tr '\n' ' '; }

test_loko_skips_bullets_inside_html_comments() {
  # The comment is the one templates/default/agent-session.md ships.
  cat > "$SESSION" <<'EOF'
# Agent Session Log

## Load on Kick-Off

<!-- Optional. Bullets here are auto-loaded by /kick-off into agent context.
     Use markdown links or plain paths. Example:
       - [<label>](docs/FOO.md)
       - docs/BAR.md
     /wrap will offer to add tagged docs whose covers paths were touched this session. -->

- docs/real.md
<!-- a one-line comment closes on its own line -->
- docs/after.md
- [Spec](docs/spec.md) <!-- an inline note keeps its bullet -->

---

<!-- Active sessions below. Older sessions archived to sessions/ directory. -->

## Session: one [Claude]

- docs/not-loko.md
EOF
  assert_eq "docs/real.md docs/after.md docs/spec.md " "$(_loko_paths)"
}

test_scan_tagged_leaves_the_memory_folder_out() {
  PR="$TMP/sc"; rm -rf "$PR"; mkdir -p "$PR/docs/memory" "$PR/src"
  git -C "$PR" init -q
  printf -- '---\ncovers: src\n---\nreal doc\n' > "$PR/docs/real.md"
  printf -- '---\nname: n\ncovers: src\n---\nnote\n' > "$PR/docs/memory/n.md"
  echo x > "$PR/src/a"
  git -C "$PR" add -A && git -C "$PR" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm c
  out=$( export PROJECT_ROOT="$PR" DOCS_PATH="$PR/docs" PLANS_DIR="$PR/docs/plans" RESEARCH_DIR="$PR/docs/research"; "$DS" --scan-tagged | cut -f1 )
  assert_contains "docs/real.md" "$out"
  assert_not_contains "memory" "$out"
}

