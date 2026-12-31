#!/usr/bin/env bash
# tests/cases/memory.sh — koji-memory: adopt, link, kickoff, check, changed,
# guard-staged, seen and rules. Everything lives under $TMP; HOME and
# KOJI_STATE_DIR are fake, so Claude's folder and the session state are too.

KM="$KOJI/bin/koji-memory"
unset CLAUDE_CONFIG_DIR  # The override case supplies its own.
export HOME="$TMP/home" KOJI_STATE_DIR="$TMP/state"
mkdir -p "$HOME"
G() { git -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }

_proj() {   # fresh repo at $TMP/p with one commit; sets P (git's own form) and CF (Claude's folder)
  rm -rf "$TMP/p" "$TMP/state" "$HOME/.claude" "$TMP/wt" || return 1
  mkdir -p "$TMP/p" || return 1
  ( cd "$TMP/p" && git init -q && echo hi > README && git add . && G commit -qm one ) || return 1
  P=$(cd "$TMP/p" && git rev-parse --show-toplevel) || return 1
  CF="$HOME/.claude/projects/$(printf '%s' "$P" | sed 's/[^A-Za-z0-9]/-/g')/memory"
  unset CLAUDECODE
}
_note() {   # _note <file> <name> <type> <description>
  mkdir -p "$(dirname "$1")"
  printf -- '---\nname: %s\ndescription: %s\nmetadata:\n  type: %s\n---\nbody text\n' "$2" "$4" "$3" > "$1"
}
_km() { ( cd "${WD:-$P}" && "$KM" "$@" ); }
_sk() { printf 'sk-%s' "$(printf 'a1b2%.0s' 1 2 3 4 5 6)"; }   # a 24-char fake key, built at run time
_val() { ( eval "$1"; eval "printf '%s' \"\${$2:-}\"" ); }

_adopted() {   # a project that is adopted by hand: key + index + two notes
  _proj
  _note "$P/docs/memory/a-rule.md" a-rule feedback "never mock the database"
  _note "$P/docs/memory/b-fact.md" b-fact project "the release train leaves on Friday"
  printf '# Memory\n- [a-rule](a-rule.md) — never mock the database\n- [b-fact](b-fact.md) — the release train leaves on Friday\n' > "$P/docs/memory/MEMORY.md"
  printf 'memory: repo\n' > "$P/.koji.yaml"
  ( cd "$P" && git add -A && G commit -qm notes )
}

# ---------------------------------------------------------------- kickoff states
test_kickoff_none() {
  _proj
  out=$(_km kickoff)
  assert_eq none "$(_val "$out" MEM_STATE)"
  assert_eq "" "$(_val "$out" MEM_LINE)" "no line"
  assert_eq 0 "$(_val "$out" MEM_READ)"
}

test_kickoff_local() {
  _proj
  _note "$CF/x.md" x-note feedback "x"; _note "$CF/y.md" y-note project "y"
  printf '# idx\n' > "$CF/MEMORY.md"
  out=$(_km kickoff)
  assert_eq local "$(_val "$out" MEM_STATE)"
  assert_eq 2 "$(_val "$out" MEM_NOTES)" "MEMORY.md is not a note"
  assert_contains "move memory into the repo" "$(_val "$out" MEM_LINE)"
  assert_contains "2 notes in Claude's machine-local folder" "$(_val "$out" MEM_LINE)"
}

test_kickoff_found() {
  _proj
  _note "$P/docs/memory/a.md" a-note feedback "a"; printf '# idx\n' > "$P/docs/memory/MEMORY.md"
  out=$(_km kickoff)
  assert_eq found "$(_val "$out" MEM_STATE)"
  assert_contains 'say "koji owns the memory"' "$(_val "$out" MEM_LINE)"
  assert_eq 0 "$(_val "$out" MEM_READ)"
}

test_kickoff_adopted_and_changed() {
  _adopted
  export CLAUDECODE=1
  out=$(_km kickoff)
  assert_eq adopted "$(_val "$out" MEM_STATE)"
  assert_eq 2 "$(_val "$out" MEM_NOTES)"
  assert_eq docs/memory "$(_val "$out" MEM_DIR)"
  assert_eq "$P/docs/memory" "$(_val "$out" MEM_PATH)" "the absolute folder, for reading MEMORY.md"
  assert_eq "" "$(_val "$out" MEM_CHANGED)" "no seen file, no count"
  assert_eq "Memory: 2 notes — docs/memory" "$(_val "$out" MEM_LINE)"
  _km seen
  _note "$P/docs/memory/c-new.md" c-new project "a new one"
  out=$(_km kickoff)
  assert_eq 1 "$(_val "$out" MEM_CHANGED)"
  assert_eq "Memory: 3 notes (1 changed since your last wrap here) — docs/memory" "$(_val "$out" MEM_LINE)"
  unset CLAUDECODE
}

test_kickoff_mem_read_rules() {
  _adopted
  export CLAUDECODE=1
  out=$(_km kickoff)
  assert_eq 1 "$(_val "$out" MEM_READ)" "the call that links must read the index itself"
  assert_file_contains "autoMemoryDirectory" "$P/.claude/settings.local.json"
  out=$(_km kickoff)
  assert_eq 0 "$(_val "$out" MEM_READ)" "already linked: Claude loads the index"
  unset CLAUDECODE
  out=$(_km kickoff)
  assert_eq 1 "$(_val "$out" MEM_READ)" "another harness always reads"
  assert_contains "To save a note" "$(_val "$out" MEM_HOWTO)"
  export CLAUDECODE=1
  out=$(_km kickoff)
  assert_eq "" "$(_val "$out" MEM_HOWTO)" "Claude Code needs no how-to"
  unset CLAUDECODE
}

test_kickoff_adopt_reads_in_the_same_call() {
  _proj
  _note "$CF/x.md" x-note feedback "x"; printf '# idx\n- [x-note](x.md) — x\n' > "$CF/MEMORY.md"
  export CLAUDECODE=1
  out=$(_km kickoff --adopt 2>/dev/null)
  assert_eq adopted "$(_val "$out" MEM_STATE)"
  assert_eq 1 "$(_val "$out" MEM_READ)"
  assert_file_contains "memory: repo" "$P/.koji.yaml"
  unset CLAUDECODE
}

# ---------------------------------------------------------------- link
test_link_from_worktree_writes_the_main_checkout() {
  _adopted
  ( cd "$P" && G worktree add -q "$TMP/wt" -b side )
  mkdir -p "$P/.claude"; printf '{"permissions":{"allow":["Bash(ls)"]}}\n' > "$P/.claude/settings.local.json"
  WD="$TMP/wt" _km link >/dev/null
  assert_file_contains "$P/docs/memory" "$P/.claude/settings.local.json" "value is the main checkout's folder"
  assert_file_contains "Bash(ls)" "$P/.claude/settings.local.json" "other keys kept"
  [ ! -e "$TMP/wt/.claude/settings.local.json" ] && _ok || _fail "worktree got its own settings"
}

test_link_is_idempotent_and_excludes_once() {
  _adopted
  _km link >/dev/null; s1=$(cat "$P/.claude/settings.local.json")
  out=$(_km link)
  assert_eq "already linked" "$out"
  assert_eq "$s1" "$(cat "$P/.claude/settings.local.json")"
  n=$(grep -c 'settings.local.json' "$P/.git/info/exclude")
  assert_eq 1 "$n" "one exclude line"
}

test_link_skips_exclude_when_ignored() {
  _adopted
  printf '.claude/settings.local.json\n' > "$P/.gitignore"
  before=$(cat "$P/.git/info/exclude")
  _km link >/dev/null
  assert_eq "$before" "$(cat "$P/.git/info/exclude")" "already ignored: exclude untouched"
}

test_link_refuses_tracked_and_bad_json_and_unadopted() {
  _adopted
  mkdir -p "$P/.claude"; printf '{}\n' > "$P/.claude/settings.local.json"
  ( cd "$P" && git add -f .claude/settings.local.json && G commit -qm s )
  _km link >/dev/null 2>&1; assert_exit 1 $? "tracked"
  assert_eq "{}" "$(cat "$P/.claude/settings.local.json")" "untouched"
  ( cd "$P" && git rm -q --cached .claude/settings.local.json && G commit -qm u )
  printf '{ bad' > "$P/.claude/settings.local.json"
  _km link >/dev/null 2>&1; assert_exit 1 $? "bad json"
  assert_eq "{ bad" "$(cat "$P/.claude/settings.local.json")" "untouched"
  _proj
  _km link >/dev/null 2>&1; assert_exit 1 $? "not adopted"
}

# ---------------------------------------------------------------- adopt
test_adopt_copies_without_overwriting() {
  _proj
  _note "$CF/new.md" new-note feedback "fresh"
  _note "$CF/same.md" same-note project "same"
  _note "$CF/clash.md" clash-note project "claude's"
  printf 'ignored\n' > "$CF/notes.txt"
  printf '# Claude idx\n\nA rule: be kind.\n- [new-note](new.md) — fresh\n' > "$CF/MEMORY.md"
  mkdir -p "$P/docs/memory"
  cp "$CF/same.md" "$P/docs/memory/same.md"
  _note "$P/docs/memory/clash.md" clash-note project "the repo's"
  out=$(_km adopt 2>&1)
  assert_file_contains "fresh" "$P/docs/memory/new.md" "copied"
  assert_file_contains "the repo's" "$P/docs/memory/clash.md" "never overwritten"
  assert_contains "clash: clash.md" "$out"
  assert_not_contains "same.md" "$out" "an identical file is skipped quietly"
  [ ! -e "$P/docs/memory/notes.txt" ] && _ok || _fail "non-note copied"
  assert_file_contains "A rule: be kind." "$P/docs/memory/MEMORY.md" "machine-local index is the base"
  assert_file_contains "(same.md)" "$P/docs/memory/MEMORY.md" "every note is indexed"
  assert_file_contains "(clash.md)" "$P/docs/memory/MEMORY.md"
  assert_file_contains "memory: repo" "$P/.koji.yaml"
  assert_contains "never adopt in a public repo" "$out"
  n=$(grep -c '^> MOVED to ' "$CF/MEMORY.md"); assert_eq 1 "$n" "one MOVED line"
  _km adopt >/dev/null 2>&1
  n=$(grep -c '^> MOVED to ' "$CF/MEMORY.md"); assert_eq 1 "$n" "still one after a second run"
  assert_file_contains "autoMemoryDirectory" "$P/.claude/settings.local.json"
}

test_adopt_found_state_keeps_the_repo_index() {
  _proj
  mkdir -p "$P/docs/memory"
  printf '# Repo idx\nrepo-only line\n- [r](r.md) — r\n' > "$P/docs/memory/MEMORY.md"
  _note "$P/docs/memory/r.md" r-note project "r"
  _note "$CF/c.md" c-note feedback "from claude"
  printf '# Claude idx\nclaude heading text\n- [c-note](c.md) — from claude\n' > "$CF/MEMORY.md"
  _km adopt >/dev/null 2>&1
  idx="$P/docs/memory/MEMORY.md"
  assert_file_contains "repo-only line" "$idx" "repo text kept"
  assert_file_contains "# Repo idx" "$idx"
  assert_file_contains "## From Claude's machine-local index (" "$idx" "appended section"
  assert_file_contains "claude heading text" "$idx" "machine-local own text kept"
  assert_file_contains "(c.md)" "$idx" "copied note indexed"
  _km adopt >/dev/null 2>&1
  n=$(grep -c "^## From Claude's machine-local index" "$idx"); assert_eq 1 "$n" "the heading is added once"
}

test_external_link_with_same_filename_never_hides_a_local_note() {
  _adopted
  local idx="$P/docs/memory/MEMORY.md" out
  mkdir -p "$P/docs/manual"
  printf 'manual\n' > "$P/docs/manual/policy.md"
  _note "$CF/policy.md" policy feedback "policy note"
  printf -- '- Read [the manual](../manual/policy.md) before changing policy.\n' > "$CF/MEMORY.md"
  out=$(_km adopt) || { _fail 'adopt'; return; }
  assert_file_contains '(../manual/policy.md)' "$idx"
  assert_file_contains '[policy](policy.md)' "$idx"
  assert_not_contains 'policy.md: not listed' "$out"
  printf -- '- [local](./extra.md#details)\n' >> "$idx"
  _note "$CF/extra.md" extra feedback "other note"
  _km adopt >/dev/null
  assert_eq 1 "$(grep -c 'extra.md' "$idx")" "a local link with an anchor already lists the note"
  assert_eq 1 "$(grep -c '(policy.md)' "$idx")" "repeat adoption is idempotent"
}

test_adoption_recognizes_real_notes_after_an_example() {
  _adopted
  local idx="$P/docs/memory/MEMORY.md" out
  _note "$CF/phase-NN.md" special project "real note with NN in name"
  _note "$CF/policy.md" local-policy project "policy"
  printf '**Why:** Example [missing](../example.md)\n' > "$CF/MEMORY.md"
  _km adopt >/dev/null || { _fail 'adopt'; return; }
  out=$(_km adopt)
  assert_eq 1 "$(grep -c '(phase-NN.md)' "$idx")"
  assert_eq 1 "$(grep -c '(policy.md)' "$idx")"
  assert_not_contains 'not listed' "$out"
  assert_not_contains 'path not found' "$out"
}

test_adoption_keeps_fenced_examples_and_indexes_new_notes_once() {
  _adopted
  local idx="$P/docs/memory/MEMORY.md" sample out
  _note "$CF/new.md" new project "new note"
  cat > "$CF/MEMORY.md" <<'EOF'
```
# Example
- [sample](missing.md)
Keep the chart.

Keep the chart.
```
Keep the chart.
~~~text
Keep the chart.
~~~
EOF
  sample=$(cat "$CF/MEMORY.md")
  out=$(_km kickoff --adopt 2>&1) || { _fail 'adopt'; return; }
  assert_contains "$sample" "$(cat "$idx")" 'keep both blocks and the rule outside'
  assert_not_contains 'not listed' "$out"
  cp "$idx" "$TMP/first-index"
  _km kickoff --adopt >/dev/null 2>&1 || { _fail 'adopt again'; return; }
  cmp -s "$idx" "$TMP/first-index" && _ok || _fail 'repeated adoption changed the index'
  assert_eq 1 "$(grep -c '(new.md)' "$idx")" 'one visible note link'
  assert_eq '' "$(_km check)" 'ignore example links and recognize the real link'
}

test_adopt_key_is_written_last() {
  _proj
  _note "$CF/c.md" c-note feedback "c"; printf '# idx\n- [c-note](c.md) — c\n' > "$CF/MEMORY.md"
  mkdir -p "$P/.claude"; printf '{ bad' > "$P/.claude/settings.local.json"
  _km adopt >/dev/null 2>&1; assert_exit 1 $? "bad settings stop adopt"
  [ ! -e "$P/docs/memory" ] && _ok || _fail "preflight must precede any write"
  [ ! -e "$P/.koji.yaml" ] && _ok || _fail "key written despite failure"
  assert_file_not_contains "MOVED" "$CF/MEMORY.md"
}

test_adopt_resumes_after_a_crash() {
  _proj
  _note "$CF/c1.md" c-one feedback "one"; _note "$CF/c2.md" c-two feedback "two"
  printf '# idx\n- [c-one](c1.md) — one\n- [c-two](c2.md) — two\n' > "$CF/MEMORY.md"
  mkdir -p "$P/docs/memory"; cp "$CF/c1.md" "$P/docs/memory/c1.md"   # crashed after the first copy
  _km adopt >/dev/null 2>&1; assert_exit 0 $?
  assert_file_contains "(c2.md)" "$P/docs/memory/MEMORY.md"
  [ -e "$P/docs/memory/c2.md" ] && _ok || _fail "second note not copied"
}

test_adopt_refused_in_a_worktree_and_with_symlinks() {
  _proj
  ( cd "$P" && G worktree add -q "$TMP/wt" -b side )
  WD="$TMP/wt" _km adopt >/dev/null 2>&1; assert_exit 1 $? "worktree"
  [ ! -e "$P/.koji.yaml" ] && _ok || _fail "wrote in a refused adopt"
  mkdir -p "$TMP/elsewhere"; mkdir -p "$P/docs"; ln -s "$TMP/elsewhere" "$P/docs/memory"
  _km adopt >/dev/null 2>&1; assert_exit 1 $? "symlinked folder"
  [ ! -e "$P/.koji.yaml" ] && _ok || _fail "wrote despite a symlinked folder"
}

test_docs_dir_outside_the_checkout_is_refused() {
  _proj
  printf 'docs_dir: ../outside\n' > "$P/.koji.yaml"
  _km adopt >/dev/null 2>&1; assert_exit 1 $?
  [ ! -e "$TMP/outside" ] && _ok || _fail "created a folder outside the checkout"
}

test_symlinked_note_is_not_a_note() {
  _adopted
  ln -s "$TMP/p/README" "$P/docs/memory/link.md"
  out=$(_km kickoff)
  assert_eq 2 "$(_val "$out" MEM_NOTES)"
}

# ---------------------------------------------------------------- check
test_check_each_class() {
  _adopted
  d="$P/docs/memory"
  printf -- '---\nname: Bad Name\n---\nsee [[nowhere]] and [missing](/Users/nobody-here/x/y)\n' > "$d/bad.md"
  printf -- '---\nname: ok-name\ndescription: d\ntype: user\n---\nfine\n' > "$d/ok.md"
  printf '# Memory\n- [a-rule](a-rule.md) — x\n- [gone](gone.md) — y\n- [bad](bad.md) — z\n- [b](b-fact.md) — w\n- [o](ok.md) — o\n' > "$d/MEMORY.md"
  out=$(_km check)
  assert_not_contains "kebab" "$out" "a title is a fine name"
  assert_contains "bad.md: missing description" "$out"
  assert_contains "bad.md: missing type" "$out"
  assert_contains "bad.md: link [[nowhere]] matches no note" "$out"
  assert_contains "bad.md: path not found: /Users/nobody-here/x/y" "$out"
  assert_contains "MEMORY.md: lists gone.md, which is missing" "$out"
  assert_not_contains "ok.md:" "$out" "a top-level type is a type"
  printf '# Memory\n- [a-rule](a-rule.md) — x\n' > "$d/MEMORY.md"
  assert_contains "b-fact.md: not listed in MEMORY.md" "$(_km check)"
}

test_check_paths_only_in_concrete_links() {
  _adopted
  local d="$P/docs/memory" out
  cat >> "$d/a-rule.md" <<'EOF'
Plain /Users/nobody-here/prose and `/Users/nobody-here/code`.
`[inline](/tmp/inline-example)` [website](https://example.com/elsewhere.md)
[sample](~/plans/phase-NN.md) [sample](~/plans/…/example) [sample](~/.../example)
[real](./b-fact.md#anchor) [here](#section) [[b-fact]]
**Why:** Example [why](/tmp/why-sample) and [[why-example]]
continued [another](/tmp/another-example)

```md
[example](/tmp/code-example)
```
[outside](~/missing%20document.md#details) [outside](~/missing%20document.md#details)
EOF
  printf -- '- [template](phase-NN.md)\n' >> "$d/MEMORY.md"
  out=$(_km check)
  assert_eq "a-rule.md: path not found: ~/missing document.md" "$out" "only the real missing file, once"
}

test_check_secrets_and_no_false_positive() {
  _adopted
  d="$P/docs/memory"
  _note "$d/k.md" k-note feedback "key $(_sk) here"
  _note "$d/m.md" m-note feedback "mail me at someone@example.com"
  _note "$d/ok.md" ok-note feedback "uses /wrap, task-list, disk-space-check-for-long-names and git@github.com and noreply@x.io and 12345+x@users.noreply.github.com"
  printf '# Memory\nghp_%s\n' "$(printf 'Z%.0s' $(seq 1 24))" > "$d/MEMORY.md"
  out=$(_km check --secrets)
  assert_contains "k.md: possible secret (sk- key)" "$out"
  assert_contains "m.md: possible secret (email address)" "$out"
  assert_contains "MEMORY.md: possible secret (GitHub token)" "$out" "the index is scanned"
  assert_not_contains "ok.md" "$out" "no false positive"
  assert_not_contains "missing" "$out" "--secrets lists only secrets"
}

test_check_slash_wrap_is_not_a_missing_path() {
  _adopted
  printf -- '---\nname: w\ndescription: run `/wrap` and `/duet-impl`\nmetadata:\n  type: user\n---\n' > "$P/docs/memory/w.md"
  assert_not_contains "path not found" "$(_km check)"
}

# ---------------------------------------------------------------- changed
test_changed_with_and_without_a_ref() {
  _adopted
  base=$(git -C "$P" rev-parse HEAD)
  _note "$P/docs/memory/c-new.md" c-new project "new note"            # untracked
  printf 'more\n' >> "$P/docs/memory/a-rule.md"                        # modified
  git -C "$P" rm -q b-fact.md 2>/dev/null; rm "$P/docs/memory/b-fact.md"   # deleted
  out=$(_km changed)
  assert_contains "A c-new.md — new note" "$out"
  assert_contains "M a-rule.md — never mock the database" "$out"
  assert_contains "D b-fact.md — the release train leaves on Friday" "$out"
  assert_not_contains "MEMORY.md" "$out" "the index is not a note"
  ( cd "$P" && git add -A && G commit -qm c2 )
  assert_eq "" "$(_km changed)" "nothing since HEAD"
  out=$(_km changed "$base")
  assert_contains "A c-new.md" "$out" "commits since the ref"
  assert_contains "D b-fact.md" "$out"
  assert_eq "" "$(_km changed "$(git -C "$P" rev-parse HEAD)")"
  out=$(_km changed notaref)
  assert_eq "" "$out" "an invalid ref is the same as none"
}

# ---------------------------------------------------------------- guard-staged
test_guard_staged_with_head() {
  _adopted
  _note "$P/docs/memory/k.md" k-note feedback "key $(_sk)"
  _note "$P/docs/memory/fine.md" fine-note feedback "fine"
  ( cd "$P" && git add -A )
  out=$(_km guard-staged); assert_exit 0 $?
  assert_contains "left out: docs/memory/k.md" "$out"
  staged=$(git -C "$P" diff --cached --name-only)
  assert_not_contains "k.md" "$staged"
  assert_contains "fine.md" "$staged"
  assert_eq "" "$(_km guard-staged)" "a second run has nothing to do"
}

test_guard_staged_reads_the_staged_blob() {
  _adopted
  printf 'plain\n' > "$P/docs/memory/blob.md"
  ( cd "$P" && git add docs/memory/blob.md )
  printf 'someone@example.com\n' > "$P/docs/memory/blob.md"   # the worktree has the secret; the index does not
  assert_eq "" "$(_km guard-staged)" "the staged blob is clean"
  ( cd "$P" && git add docs/memory/blob.md )
  assert_contains "left out" "$(_km guard-staged)"
}

test_guard_staged_unborn_head_and_deletions() {
  rm -rf "$TMP/p" "$TMP/state"; mkdir -p "$TMP/p"; ( cd "$TMP/p" && git init -q )
  P=$(cd "$TMP/p" && git rev-parse --show-toplevel)
  _note "$P/docs/memory/k.md" k-note feedback "key $(_sk)"
  printf '# Memory\n' > "$P/docs/memory/MEMORY.md"; printf 'memory: repo\n' > "$P/.koji.yaml"
  ( cd "$P" && git add -A )
  out=$(_km guard-staged); assert_exit 0 $? "no HEAD"
  assert_contains "left out: docs/memory/k.md" "$out"
  assert_not_contains "k.md" "$(git -C "$P" diff --cached --name-only)" "the secret note is unstaged"
  assert_contains "MEMORY.md" "$(git -C "$P" diff --cached --name-only)" "the clean index stays"
  _adopted
  ( cd "$P" && git rm -q docs/memory/a-rule.md )
  assert_eq "" "$(_km guard-staged)" "a staged deletion is never blocked"
  assert_contains "a-rule.md" "$(git -C "$P" diff --cached --name-only)"
}

# ---------------------------------------------------------------- seen
test_seen_writes_head() {
  _adopted
  _km seen
  want=$(git -C "$P" rev-parse HEAD)
  f=$(ls "$TMP"/state/sessions/*/memory-seen)
  assert_eq "$want" "$(cat "$f")"
}

# ---------------------------------------------------------------- rules
test_rules_committed_notes_only() {
  _adopted
  rev=$(git -C "$P" rev-parse HEAD)
  _note "$P/docs/memory/u.md" u-note user "a user note"
  _note "$P/docs/memory/r.md" r-note reference "a reference"
  _note "$P/docs/memory/leak.md" leak-note feedback "key $(_sk)"
  ( cd "$P" && git add -A && G commit -qm more )
  _note "$P/docs/memory/late.md" late-note feedback "uncommitted"
  out=$(_km rules "$(git -C "$P" rev-parse HEAD)")
  first=$(printf '%s\n' "$out" | head -1)
  assert_eq "PROJECT RULES (the owner's standing rules; a finding that asks for what a rule forbids is a false positive):" "$first"
  assert_contains "- never mock the database" "$out"
  assert_contains "- the release train leaves on Friday" "$out"
  assert_not_contains "a user note" "$out" "user notes are not rules"
  assert_not_contains "a reference" "$out"
  assert_not_contains "uncommitted" "$out" "a note not at the revision"
  assert_not_contains "key" "$out" "a secret note is skipped"
  assert_not_contains ".md" "$out" "no paths"
  assert_not_contains "docs/" "$out"
  out=$(_km rules "$rev")
  assert_not_contains "a user note" "$out"
  assert_eq 3 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "header and two lines"
}

test_rules_cap_and_empty_cases() {
  _adopted
  for i in 1 2 3 4 5 6; do _note "$P/docs/memory/n$i.md" "n-$i" feedback "rule number $i has some words in it"; done
  ( cd "$P" && git add -A && G commit -qm many )
  rev=$(git -C "$P" rev-parse HEAD)
  out=$(_km rules "$rev" 300)
  bytes=$(printf '%s\n' "$out" | wc -c | tr -d ' ')
  [ "$bytes" -le 300 ] && _ok || _fail "over the cap: $bytes"
  assert_contains "… and " "$out"
  assert_contains " more" "$out"
  assert_eq "" "$(_proj; _km rules HEAD 2>&1 || true)" "not adopted: nothing"
  _adopted
  assert_eq "" "$(WD="$TMP" _km rules HEAD)" "outside git: nothing"
  rm -f "$P/.koji.yaml"; assert_eq "" "$(_km rules HEAD)" "no key: nothing"
}

# ---------------------------------------------------------------- the kick-off block
_cut_0j() {
  python3 -I - "$KOJI/kick-off/SKILL.md" "$TMP/0j.sh" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
i = s.index("### 0j."); j = s.index("```bash", i) + len("```bash\n"); k = s.index("\n```", j)
import re
b = s[j:k].replace("\"${KOJI_SKILLS:-$HOME/.claude/skills/koji}\"/", '"$KOJI"/')
b = re.sub(r"(?m)^source <\((.*)\)$", r'eval "$(\1)"', b)   # macOS bash 3.2 cannot `source <(...)`; zsh, the real shell, can
open(sys.argv[2], "w").write(b + "\n")
PY
}

test_the_0j_block_prints_the_values_step_2_and_3_use() {
  _adopted; _cut_0j
  out=$(cd "$P" && CLAUDECODE=1 bash "$TMP/0j.sh" 2>&1)
  assert_contains "MEM_STATE=adopted" "$out"
  assert_contains "MEM_READ=1" "$out"
  assert_contains "MEM_PATH=$P/docs/memory" "$out"
  assert_contains "MEM_LINE=Memory: 2 notes — docs/memory" "$out"
}

# ---------------------------------------------------------------- the reviewers' boundary
_boundary() { ( cd "$P" && KOJI_BIN="$KOJI/bin" bash -c '. "$KOJI_BIN/koji-dispatch-lib"; koji_boundary "$1"' _ "$P" ); }

test_the_boundary_closes_the_memory_folder() {
  _proj
  out=$(_boundary)
  assert_not_contains "Do not open" "$out" "no MEMORY.md: it is not a memory folder"
  mkdir -p "$P/docs/memory"; printf '# M\n' > "$P/docs/memory/MEMORY.md"
  out=$(_boundary)
  assert_contains "Do not open $P/docs/memory: it holds the owner's private memory notes." "$out"
  assert_not_contains "rules are given" "$out"
  assert_contains "filesystem scope. Read files only under the repository at $P." "$out"
  assert_contains "This limits which FILES you open" "$out" "the rest of the text is unchanged"
  printf 'docs_dir: .koji\n' > "$P/.koji.yaml"
  assert_not_contains "Do not open $P/.koji/memory" "$(_boundary)" "the configured folder has no index yet"
  mkdir -p "$P/.koji/memory"; printf '# M\n' > "$P/.koji/memory/MEMORY.md"
  assert_contains "Do not open $P/.koji/memory:" "$(_boundary)" "follows docs_dir"
}

# ---------------------------------------------------------------- v0.14.0 review fixes
_tree() { ( cd "$1" 2>/dev/null && find . -path ./.git -prune -o -print | LC_ALL=C sort | while read -r f; do printf '%s ' "$f"; [ -f "$f" ] && cksum < "$f" || echo; done ); }

test_adopt_refuses_a_symlinked_index_or_config_and_writes_nothing() {
  _proj
  _note "$CF/c.md" c-note feedback "c"; printf '# idx\n- [c-note](c.md) — c\n' > "$CF/MEMORY.md"
  mkdir -p "$P/docs/memory"; printf 'other\n' > "$TMP/target.md"; ln -s "$TMP/target.md" "$P/docs/memory/MEMORY.md"
  before=$(_tree "$P"; _tree "$CF")
  _km adopt >/dev/null 2>&1; assert_exit 1 $? "symlinked index"
  assert_eq "$before" "$(_tree "$P"; _tree "$CF")" "a refusal writes nothing"
  assert_eq "other" "$(cat "$TMP/target.md")" "the link target is untouched"
  _proj
  _note "$CF/c.md" c-note feedback "c"; printf '# idx\n- [c-note](c.md) — c\n' > "$CF/MEMORY.md"
  printf 'docs_dir: docs\n' > "$TMP/cfg.yaml"; ln -s "$TMP/cfg.yaml" "$P/.koji.yaml"
  before=$(_tree "$P"; _tree "$CF")
  _km adopt >/dev/null 2>&1; assert_exit 1 $? "symlinked .koji.yaml"
  assert_eq "$before" "$(_tree "$P"; _tree "$CF")" "a refusal writes nothing"
  assert_eq "docs_dir: docs" "$(cat "$TMP/cfg.yaml")" "the config target is untouched"
}

test_adopt_refuses_a_claude_folder_symlinked_elsewhere() {
  _proj
  mkdir -p "$TMP/elsewhere" "$(dirname "$CF")"
  _note "$TMP/elsewhere/c.md" c-note feedback "c"; printf '# idx\n' > "$TMP/elsewhere/MEMORY.md"
  ln -s "$TMP/elsewhere" "$CF"
  _km adopt >/dev/null 2>&1; assert_exit 1 $? "folder symlinked elsewhere"
  [ ! -e "$P/.koji.yaml" ] && [ ! -e "$P/docs/memory" ] && _ok || _fail "wrote despite the link"
  assert_file_not_contains "MOVED" "$TMP/elsewhere/MEMORY.md"
  rm "$CF"; mkdir -p "$CF"
  printf '# idx\n' > "$TMP/idx.md"; ln -s "$TMP/idx.md" "$CF/MEMORY.md"
  _km adopt >/dev/null 2>&1; assert_exit 1 $? "index symlinked elsewhere"
  [ ! -e "$P/.koji.yaml" ] && _ok || _fail "wrote despite the index link"
  assert_eq "# idx" "$(cat "$TMP/idx.md")" "the index target is untouched"
}

test_adopt_when_claude_folder_is_the_repo_folder() {
  _proj
  mkdir -p "$P/docs/memory" "$(dirname "$CF")"
  _note "$P/docs/memory/a.md" a-note feedback "a"
  printf '# Repo idx\n- [a-note](a.md) — a\n' > "$P/docs/memory/MEMORY.md"
  ln -s "$P/docs/memory" "$CF"
  _km adopt >/dev/null 2>&1; assert_exit 0 $? "already pointed at the repo"
  assert_file_contains "memory: repo" "$P/.koji.yaml"
  assert_file_not_contains "MOVED" "$P/docs/memory/MEMORY.md" "no MOVED line into the repo's own index"
  assert_file_not_contains "From Claude's machine-local index" "$P/docs/memory/MEMORY.md" "no self-merge"
  n=$(grep -c "a-note" "$P/docs/memory/MEMORY.md"); assert_eq 1 "$n" "the index is not doubled"
  assert_file_contains "autoMemoryDirectory" "$P/.claude/settings.local.json"
}

test_decline_persists_and_silences_the_line() {
  _proj
  _note "$CF/x.md" x-note feedback "x"
  assert_contains "move memory" "$(_val "$(_km kickoff)" MEM_LINE)"
  _km decline >/dev/null; assert_exit 0 $?
  assert_file_contains "memory: off" "$P/.koji.yaml"
  out=$(_km kickoff)
  assert_eq local "$(_val "$out" MEM_STATE)"
  assert_eq "" "$(_val "$out" MEM_LINE)" "no line after a decline (local)"
  _proj
  _note "$P/docs/memory/a.md" a-note feedback "a"; printf '# idx\n' > "$P/docs/memory/MEMORY.md"
  _km decline >/dev/null
  assert_eq "" "$(_val "$(_km kickoff)" MEM_LINE)" "no line after a decline (found)"
  printf 'x\n' > "$P/.koji.yaml.tmp"; rm "$P/.koji.yaml.tmp"
  _km adopt >/dev/null 2>&1; assert_file_contains "memory: repo" "$P/.koji.yaml"
  assert_file_not_contains "memory: off" "$P/.koji.yaml" "adopt overrides a decline"
}

test_kickoff_mem_read_when_the_link_is_refused() {
  _adopted
  export CLAUDECODE=1
  mkdir -p "$P/.claude"; printf '{ bad' > "$P/.claude/settings.local.json"
  out=$(_km kickoff 2>/dev/null)
  assert_eq 1 "$(_val "$out" MEM_READ)" "not linked after the attempt: read the index"
  unset CLAUDECODE
}

test_the_howto_uses_the_absolute_folder() {
  _adopted
  ( cd "$P" && G worktree add -q "$TMP/wt" -b side )
  out=$(WD="$TMP/wt" _km kickoff)
  assert_contains "write $P/docs/memory/<slug>.md" "$(_val "$out" MEM_HOWTO)"
  assert_contains "to $P/docs/memory/MEMORY.md" "$(_val "$out" MEM_HOWTO)"
}

test_claude_config_dir_moves_claudes_folder() {
  _proj
  alt="$TMP/altcfg/projects/$(printf '%s' "$P" | sed 's/[^A-Za-z0-9]/-/g')/memory"
  _note "$alt/x.md" x-note feedback "x"
  out=$(CLAUDE_CONFIG_DIR="$TMP/altcfg" _km kickoff)
  assert_eq local "$(_val "$out" MEM_STATE)" "the notes under CLAUDE_CONFIG_DIR"
  assert_eq none "$(_val "$(_km kickoff)" MEM_STATE)" "not under HOME/.claude"
}

test_email_scan_false_positives_and_scale() {
  _adopted
  d="$P/docs/memory"
  _note "$d/v.md" v-note feedback "pin eslint@8.57.0 and node@20.1 and an image x@2x.png"
  assert_not_contains "v.md" "$(_km check --secrets)" "versions and retina names are not addresses"
  _note "$d/m.md" m-note feedback "mail a.b@example.com"
  assert_contains "m.md: possible secret (email address)" "$(_km check --secrets)"
  rm "$d/m.md"
  python3 -c "print('---\nname: big\ndescription: d\ntype: user\n---\n' + 'a'*100000)" > "$d/big.md"
  s=$SECONDS; _km check --secrets >/dev/null; [ $((SECONDS - s)) -le 5 ] && _ok || _fail "100 KB of a's scanned slowly"
}

test_changed_hides_a_secret_description() {
  _adopted
  _note "$P/docs/memory/k.md" k-note feedback "key $(_sk)"
  out=$(_km changed)
  assert_contains "A k.md — (description hidden: possible secret)" "$out"
  assert_not_contains "sk-" "$out"
}

test_guard_staged_when_not_adopted() {
  _proj
  _note "$P/docs/memory/a.md" a-note feedback "fine"; printf '# idx\n' > "$P/docs/memory/MEMORY.md"
  ( cd "$P" && git add -A )
  out=$(_km guard-staged); assert_exit 0 $?
  assert_contains "left out: docs/memory/a.md (memory not adopted)" "$out"
  assert_eq "" "$(git -C "$P" diff --cached --name-only)" "every staged note is unstaged"
  # a folder with no MEMORY.md is not memory
  _proj
  _note "$P/docs/memory/a.md" a-note feedback "product doc"
  ( cd "$P" && git add -A )
  assert_eq "" "$(_km guard-staged)" "nothing to do"
  assert_contains "docs/memory/a.md" "$(git -C "$P" diff --cached --name-only)" "left staged"
  # a typechange is covered too
  _proj
  mkdir -p "$P/docs/memory"; printf '# idx\n' > "$P/docs/memory/MEMORY.md"
  printf 'x\n' > "$P/docs/memory/t.md"; ( cd "$P" && git add -A && G commit -qm t )
  rm "$P/docs/memory/t.md"; ln -s README "$P/docs/memory/t.md"; ( cd "$P" && git add -A )
  assert_contains "left out: docs/memory/t.md" "$(_km guard-staged)" "T is in the filter"
}

# ---------------------------------------------------------------- no Python 3
_nopy() {   # a PATH with the tools the scripts need, and no python3/python/py
  rm -rf "$TMP/nopy"; mkdir -p "$TMP/nopy"
  for t in git bash sh env dirname basename cat grep egrep sed awk tr mktemp rm mkdir cp mv ls uname date head tail sort wc cut readlink tee chmod find xargs expr sleep cksum id whoami true false; do
    w=$(command -v "$t" 2>/dev/null) && [ -x "$w" ] && ln -s "$w" "$TMP/nopy/$t"
  done
}
_kmnp() { ( cd "${WD:-$P}" && PATH="$TMP/nopy" "$TMP/nopy/bash" "$KM" "$@" ); }

test_no_python_guard_staged_fails_closed() {
  _adopted; _nopy
  PATH="$TMP/nopy" python3 -c 1 2>/dev/null && _fail "the test PATH has a python"
  _note "$P/docs/memory/k.md" k-note feedback "key $(_sk)"
  _note "$P/docs/memory/fine.md" fine-note feedback "fine"
  mkdir -p "$P/docs/other"; echo x > "$P/docs/other/y.txt"
  ( cd "$P" && git add -A )
  out=$(_kmnp guard-staged 2>&1); rc=$?
  assert_exit 0 "$rc" "nothing is left staged"
  assert_contains "left out: docs/memory/k.md (no Python 3 to scan it)" "$out"
  assert_contains "left out: docs/memory/fine.md (no Python 3 to scan it)" "$out"
  staged=$(git -C "$P" diff --cached --name-only)
  assert_not_contains "docs/memory" "$staged"
  assert_contains "docs/other/y.txt" "$staged" "only the memory folder is touched"
  # unborn HEAD
  rm -rf "$TMP/p"; mkdir -p "$TMP/p"; ( cd "$TMP/p" && git init -q ); P=$(cd "$TMP/p" && git rev-parse --show-toplevel)
  _note "$P/docs/memory/k.md" k-note feedback "x"; printf '# M\n' > "$P/docs/memory/MEMORY.md"; ( cd "$P" && git add -A )
  _kmnp guard-staged >/dev/null 2>&1; assert_exit 0 $? "no HEAD"
  assert_eq "" "$(git -C "$P" diff --cached --name-only)"
}

test_no_python_the_other_commands() {
  _adopted; _nopy
  out=$(_kmnp kickoff 2>"$TMP/e"); assert_exit 0 $?
  assert_eq none "$(_val "$out" MEM_STATE)"
  assert_eq 0 "$(_val "$out" MEM_READ)"
  assert_eq "" "$(_val "$out" MEM_LINE)"
  assert_contains "no Python 3 — memory skipped" "$(cat "$TMP/e")"
  for c in changed check seen "rules HEAD"; do
    out=$(_kmnp $c 2>&1); assert_exit 0 $? "$c"; assert_eq "" "$out" "$c prints nothing"
  done
  _kmnp adopted; assert_exit 1 $? adopted
  for c in adopt link decline; do
    out=$(_kmnp $c 2>&1); assert_exit 1 $? "$c"
    assert_contains "koji-memory: $c needs Python 3" "$out"
  done
}

test_email_tld_rule() {
  _adopted
  d="$P/docs/memory"
  for a in alice@company.sh bob@corp.md carol@site.py dan@host.zip; do
    _note "$d/m.md" m-note feedback "mail $a"
    assert_contains "m.md: possible secret (email address)" "$(_km check --secrets)" "$a is an address"
  done
  _note "$d/m.md" m-note feedback "assets icon@2x.png and logo@3x.webp"
  assert_not_contains "m.md" "$(_km check --secrets)" "retina names are not addresses"
}

test_a_symlinked_config_is_not_adopted_and_a_refused_adopt_does_not_link() {
  _adopted
  mv "$P/.koji.yaml" "$TMP/real.yaml"; ln -s "$TMP/real.yaml" "$P/.koji.yaml"
  _km adopted; assert_exit 1 $? "symlinked .koji.yaml"
  rm "$P/.koji.yaml"; mv "$TMP/real.yaml" "$P/.koji.yaml"
  _km adopted; assert_exit 0 $?
  # --adopt refused (a symlinked Claude index): no link written
  rm -f "$P/.claude/settings.local.json"
  mkdir -p "$CF"; printf '# i\n' > "$TMP/i.md"; ln -s "$TMP/i.md" "$CF/MEMORY.md"
  out=$(_km kickoff --adopt 2>/dev/null)
  [ ! -e "$P/.claude/settings.local.json" ] && _ok || _fail "a refused adopt still linked"
  assert_eq 1 "$(_val "$out" MEM_READ)" "unlinked: read the index"
}

test_guard_other_homes_are_blanket_while_the_configured_folder_scans_secrets() {
  _adopted
  mkdir -p "$P/.koji/memory"; printf '# old\n' > "$P/.koji/memory/MEMORY.md"; printf 'n\n' > "$P/.koji/memory/old.md"
  _note "$P/docs/memory/fine.md" fine-note feedback "fine"
  ( cd "$P" && git add -A )
  out=$(_km guard-staged); assert_exit 0 $?
  assert_contains "left out: .koji/memory/old.md (memory not adopted)" "$out"
  staged=$(git -C "$P" diff --cached --name-only)
  assert_not_contains ".koji/memory" "$staged"
  assert_contains "docs/memory/fine.md" "$staged" "the adopted folder keeps its clean note"
}

test_guard_unstages_deletions_and_renames_when_not_adopted() {
  local mode staged expected
  expected=$'D\tdocs/memory/a.md\nD\tdocs/memory/b.md\nA\tdocs/memory/c.md'
  for mode in python no-python; do
    _proj && (
      cd "$P" && mkdir -p docs/memory &&
      printf '# M\n' > docs/memory/MEMORY.md &&
      printf 'one\n' > docs/memory/a.md && printf 'two\n' > docs/memory/b.md &&
      git add -A && G commit -qm n &&
      git rm -q docs/memory/a.md && git mv docs/memory/b.md docs/memory/c.md
    ) || { _fail "$mode rename setup failed"; return; }
    staged=$(git -C "$P" diff --cached --no-renames --name-status) || { _fail "$mode staged diff failed"; return; }
    assert_eq "$expected" "$staged" "$mode deletion and both rename paths staged"
    [ "$staged" = "$expected" ] || return
    if [ "$mode" = python ]; then
      _km guard-staged >/dev/null
    else
      _nopy
      _kmnp guard-staged >/dev/null 2>&1
    fi
    assert_exit 0 $? "$mode guard"
    git -C "$P" diff --cached --quiet && _ok || _fail "$mode left changes staged"
    [ ! -e "$P/docs/memory/a.md" ] && [ ! -e "$P/docs/memory/b.md" ] && _ok || _fail "$mode restored a deleted file"
    assert_eq two "$(cat "$P/docs/memory/c.md")" "$mode preserves the rename"
  done
}

test_no_python_guard_fails_closed_on_a_git_failure() {
  _adopted; _nopy
  printf 'garbage' > "$P/.git/index"
  _kmnp guard-staged >/dev/null 2>&1; assert_exit 1 $? "an unreadable index is not 'nothing staged'"
}

test_the_boundary_names_every_memory_folder() {
  _proj
  mkdir -p "$P/docs/memory" "$P/.koji/memory"
  printf '# M\n' > "$P/docs/memory/MEMORY.md"; printf '# M\n' > "$P/.koji/memory/MEMORY.md"
  out=$(_boundary)
  assert_contains "Do not open $P/docs/memory:" "$out"
  assert_contains "Do not open $P/.koji/memory:" "$out"
  ( cd "$P" && git add -A && G commit -qm m ); rm "$P/docs/memory/MEMORY.md" "$P/.koji/memory/MEMORY.md"
  assert_contains "Do not open $P/docs/memory:" "$(_boundary)" "an index at HEAD counts"
}

test_rules_read_blobs_by_id_and_a_space_in_a_name_works() {
  _adopted
  _note "$P/docs/memory/my rule.md" my-rule feedback "a rule with a space in its file name"
  mkdir -p "$P/docs/memory/sub"; printf 'x\n' > "$P/docs/memory/sub/n.md"
  ( cd "$P" && git add -A && G commit -qm sp )
  out=$(_km rules HEAD)
  assert_contains "- a rule with a space in its file name" "$out"
  assert_contains "- never mock the database" "$out"
}

test_decline_refuses_in_a_linked_worktree() {
  _proj
  ( cd "$P" && G worktree add -q "$TMP/wt" -b side )
  WD="$TMP/wt" _km decline >/dev/null 2>&1; assert_exit 1 $?
  [ ! -e "$P/.koji.yaml" ] && [ ! -e "$TMP/wt/.koji.yaml" ] && _ok || _fail "decline wrote from a worktree"
}

test_guard_scans_the_adopted_folder_even_when_the_review_exclusion_is_off() {
  _adopted
  _note "$P/docs/memory/k.md" k-note feedback "key $(_sk)"
  ( cd "$P" && git add -A )
  out=$(KOJI_MEMORY_EXCLUDE= _km guard-staged); assert_exit 0 $?
  assert_contains "left out: docs/memory/k.md" "$out"
  assert_not_contains "k.md" "$(git -C "$P" diff --cached --name-only)"
}

test_the_review_override_never_turns_the_guard_off() {
  _proj
  _note "$P/docs/memory/a.md" a-note feedback "fine"; printf '# idx\n' > "$P/docs/memory/MEMORY.md"
  ( cd "$P" && git add -A )
  out=$(KOJI_MEMORY_EXCLUDE= _km guard-staged); assert_exit 0 $? "python"
  assert_contains "left out: docs/memory/a.md (memory not adopted)" "$out"
  assert_eq "" "$(git -C "$P" diff --cached --name-only)" "python: nothing left staged"
  ( cd "$P" && git add -A )
  _nopy
  out=$(KOJI_MEMORY_EXCLUDE= _kmnp guard-staged); assert_exit 0 $? "no Python"
  assert_eq "" "$(git -C "$P" diff --cached --name-only)" "no Python: nothing left staged"
  # an override that names another folder does not unstage that folder either
  mkdir -p "$P/src"; echo code > "$P/src/a.c"; ( cd "$P" && git add -A )
  KOJI_MEMORY_EXCLUDE=src _km guard-staged >/dev/null; assert_exit 0 $? "override src"
  assert_contains "src/a.c" "$(git -C "$P" diff --cached --name-only)" "src stays staged"
}

test_guard_fails_closed_when_git_cannot_list_or_the_index_is_bad() {
  _adopted
  _note "$P/docs/memory/k.md" k-note feedback "key $(_sk)"
  ( cd "$P" && git add -A && git config diff.orderFile "$TMP/no-such-order-file" )
  _km guard-staged >/dev/null 2>"$TMP/e"; assert_exit 1 $? "python: a failing git diff"
  assert_contains "guard-staged" "$(cat "$TMP/e")"
  _nopy
  _kmnp guard-staged >/dev/null 2>&1; assert_exit 1 $? "no python: a failing git diff"
  ( cd "$P" && git config --unset diff.orderFile )
  printf 'not an index' > "$TMP/bad-index"
  ( cd "$P" && GIT_INDEX_FILE="$TMP/bad-index" "$KM" guard-staged ) >/dev/null 2>&1; assert_exit 1 $? "python: a bad index"
  ( cd "$P" && GIT_INDEX_FILE="$TMP/bad-index" PATH="$TMP/nopy" "$TMP/nopy/bash" "$KM" guard-staged ) >/dev/null 2>&1; assert_exit 1 $? "no python: a bad index"
}

test_email_punycode_and_retina_exemption() {
  _adopted
  d="$P/docs/memory"
  for a in owner@2x.xn--p1ai owner@company.xn--p1ai; do
    _note "$d/m.md" m-note feedback "mail $a"
    assert_contains "m.md: possible secret (email address)" "$(_km check --secrets)" "$a"
  done
  _note "$d/m.md" m-note feedback "mail alice@company.sh and"
  assert_contains "possible secret (email address)" "$(_km check --secrets)"
  _note "$d/m.md" m-note feedback "icon@2x.png icon@3x.jpeg"
  assert_not_contains "m.md" "$(_km check --secrets)"
}

test_adopt_adds_nothing_for_a_hand_migrated_index_but_keeps_a_unique_rule() {
  # 0.15.0: a copied index (same heading, same links) appends no section; a
  # line only the old index has is the owner's, and is kept.
  local variant idx
  for variant in copied unique; do
    _proj && mkdir -p "$P/docs/memory" "$CF" &&
      printf '# Memory\n- [r](r.md) — r\n' > "$P/docs/memory/MEMORY.md" &&
      _note "$P/docs/memory/r.md" r-note project "r" &&
      printf '# Memory\n- [r](r.md) — r, worded otherwise\n' > "$CF/MEMORY.md" ||
      { _fail "$variant index setup failed"; return; }
    if [ "$variant" = unique ]; then
      printf 'Always run the suite before a ship.\n' >> "$CF/MEMORY.md" || { _fail "rule setup failed"; return; }
    fi
    _km adopt >/dev/null || { _fail "$variant adoption failed"; return; }
    idx="$P/docs/memory/MEMORY.md"
    if [ "$variant" = copied ]; then
      assert_file_not_contains "From Claude's machine-local index" "$idx" "nothing appended"
    fi
  done
  assert_file_contains "Always run the suite before a ship." "$idx" "the unique rule is kept"
  n=$(grep -c '^# Memory' "$idx"); assert_eq 1 "$n" "the old heading is not copied"
}

test_handwritten_move_notice_is_skipped_only_for_a_complete_repo_index() {
  _adopted
  local idx="$P/docs/memory/MEMORY.md"
  mkdir -p "$CF"
  cp "$idx" "$TMP/original-index"
  printf -- '- **MOVED** to docs/memory/\n* MOVED: see docs/memory/\n' > "$CF/MEMORY.md"
  _km adopt >/dev/null || { _fail 'adopt'; return; }
  cmp -s "$idx" "$TMP/original-index" && _ok || _fail "adopt added a migration notice"
  printf -- '- Read [rules](a-rule.md) before release.\n' >> "$CF/MEMORY.md"
  _km adopt >/dev/null
  printf -- '- Preserve charts.\n' >> "$CF/MEMORY.md"
  _km adopt >/dev/null
  _km adopt >/dev/null
  assert_file_not_contains "MOVED" "$idx"
  assert_file_contains 'Read [rules](a-rule.md)' "$idx"
  assert_eq 1 "$(grep -c 'Preserve charts' "$idx")" "also preserve later rules once"
  _note "$CF/late.md" late project "late"
  _km adopt >/dev/null
  assert_file_contains "MOVED" "$idx" "the prior index lacked late.md"
  assert_file_contains "(late.md)" "$idx"
}

# ---------------------------------------------------------------- a working autoMemoryDirectory
_setting() { mkdir -p "$P/.claude"; printf '{"autoMemoryDirectory":"%s"}\n' "$1" > "$P/.claude/settings.local.json"; }

test_configured_memory_is_read_only_on_request() {
  _proj
  local custom="$TMP/custom folder" out old
  _note "$custom/x.md" x-note user 'not in git'
  printf '# My notes\n' > "$custom/MEMORY.md"
  _note "$CF/old.md" old project 'old'
  _setting "$custom"
  old=$(_tree "$P"; _tree "$CF"; _tree "$custom"; cat "$P/.claude/settings.local.json")
  out=$(_km kickoff)
  assert_eq configured "$(_val "$out" MEM_STATE)"
  assert_eq 0 "$(_val "$out" MEM_READ)"
  assert_not_contains 'move memory' "$out" 'no offer to import the stale default folder'
  out=$(_km kickoff --read-configured) || { _fail 'configured read'; return; }
  assert_eq 1 "$(_val "$out" MEM_READ)"
  assert_eq "$(cd "$custom" && pwd -P)" "$(_val "$out" MEM_PATH)"
  assert_eq 1 "$(_val "$out" MEM_NOTES)"
  assert_eq '' "$(_val "$out" MEM_HOWTO)"
  _km kickoff --adopt --read-configured >/dev/null 2>&1; assert_exit 1 $?
  assert_eq "$old" "$(_tree "$P"; _tree "$CF"; _tree "$custom"; cat "$P/.claude/settings.local.json")" 'no writes'
  mv "$custom/MEMORY.md" "$custom/index"
  ln -s index "$custom/MEMORY.md"
  _km kickoff --read-configured >/dev/null 2>&1; assert_exit 1 $? "symlinked index"
  mv -f "$custom/index" "$custom/MEMORY.md"
  git -C "$P" add -f .claude/settings.local.json
  _km kickoff --read-configured >/dev/null 2>&1; assert_exit 1 $? "tracked settings"
}

test_a_working_setting_elsewhere_is_never_overwritten() {
  _adopted
  mkdir -p "$TMP/mine"; _setting "$TMP/mine"
  before=$(_tree "$P"; _tree "$CF"; cat "$P/.claude/settings.local.json")
  out=$(_km kickoff 2>&1)
  assert_contains "link refused" "$out"
  assert_eq "$before" "$(_tree "$P"; _tree "$CF"; cat "$P/.claude/settings.local.json")" "kickoff changed nothing"
  _km link >/dev/null 2>&1; assert_exit 1 $? "link refuses"
  assert_file_not_contains "docs/memory" "$P/.claude/settings.local.json"
  # adopt: a project not yet adopted, with notes to copy
  _proj; mkdir -p "$TMP/mine"; _setting "$TMP/mine"
  _note "$CF/c.md" c-note feedback "c"; printf '# idx\n- [c-note](c.md) — c\n' > "$CF/MEMORY.md"
  before=$(_tree "$P"; _tree "$CF"; cat "$P/.claude/settings.local.json")
  _km adopt >/dev/null 2>&1; assert_exit 1 $? "adopt refuses"
  assert_eq "$before" "$(_tree "$P"; _tree "$CF"; cat "$P/.claude/settings.local.json")" "adopt wrote nothing"
  [ ! -e "$P/docs/memory" ] && [ ! -e "$P/.koji.yaml" ] && _ok || _fail "adopt left files"
}

test_a_relative_or_tilde_setting_that_resolves_to_the_folder_is_linked() {
  _adopted
  _setting "docs/memory"
  s1=$(cat "$P/.claude/settings.local.json")
  assert_eq "already linked" "$(_km link)" "relative"
  assert_eq "$s1" "$(cat "$P/.claude/settings.local.json")" "relative value kept"
  _setting "~/../p/docs/memory"   # HOME is $TMP/home, the project $TMP/p
  s1=$(cat "$P/.claude/settings.local.json")
  assert_eq "already linked" "$(_km link)" "tilde"
  assert_eq "$s1" "$(cat "$P/.claude/settings.local.json")" "tilde value kept"
}

test_a_dead_setting_is_replaced() {
  _adopted
  _setting "$TMP/gone"
  _km link >/dev/null; assert_exit 0 $?
  assert_file_contains "$P/docs/memory" "$P/.claude/settings.local.json" "a missing folder is no working setting"
}

test_a_setting_with_dotdot_through_a_link_is_read_through_the_real_folders() {
  _adopted
  mkdir -p "$TMP/other/sub" "$TMP/other/memory"; ln -s "$TMP/other/sub" "$P/alias"
  _setting "alias/../memory"   # really $TMP/other/memory, a working folder elsewhere
  _km link >/dev/null 2>&1; assert_exit 1 $? "link refuses"
  assert_file_not_contains "docs/memory" "$P/.claude/settings.local.json"
}

test_a_setting_in_an_unreadable_parent_is_not_missing() {
  _adopted
  mkdir -p "$TMP/locked/mem"; chmod 000 "$TMP/locked"
  _setting "$TMP/locked/mem"
  _km link >/dev/null 2>&1; rc=$?
  chmod 755 "$TMP/locked"
  assert_exit 1 "$rc" "link refuses"
  assert_file_not_contains "docs/memory" "$P/.claude/settings.local.json"
}

test_check_prints_no_python_warning() {
  _adopted
  printf -- '---\nname: a\ndescription: d\n---\n\nSee [the plan](docs/plan.md#step).\n' > "$P/docs/memory/a.md"; printf -- '- [A](a.md) — d\n' > "$P/docs/memory/MEMORY.md"
  _km check > /dev/null 2> "$TMP/check.err"
  assert_file_not_contains "Warning" "$TMP/check.err"
}
