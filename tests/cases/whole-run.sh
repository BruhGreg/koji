#!/usr/bin/env bash
# tests/cases/whole-run.sh — one whole run of /duet-impl with its final /duet-review, by a lead
# that knows nothing: _obey runs the commands that a step prints and writes the reply of each
# agent to the file that the line names. The outside reviewers are fakes. It covers the joints
# between the steps; each step has its own cases elsewhere.
export PATH="$(_clean_sys_path)"

_setup_whole() {
  _koji_tree "$TMP/k" koji-outside-exec koji-keepawake koji-outside-preflight
  local f; for f in koji-keepawake koji-outside-preflight; do printf '#!/bin/sh\nexit 0\n' > "$TMP/k/bin/$f"; done
  # The outside voice answers from $TMP/outside-<kind>; a number of the call gives another file (…-<kind>.2).
  cat > "$TMP/k/bin/koji-outside-exec" <<SH
#!/usr/bin/env bash
case " \$* " in *" --replay "*) exit 80 ;; esac
kind=""; p=""; for a in "\$@"; do [ "\$p" = --expect ] && kind="\$a"; p="\$a"; done
echo "\$kind" >> "$TMP/calls"; n=\$(grep -c "^\$kind\$" "$TMP/calls"); cat > "$TMP/prompt-outside-\$kind.\$n"
echo "codex high — ok" > "\$4"; f="$TMP/outside-\$kind"; [ ! -e "\$f.\$n" ] || f="\$f.\$n"; cat "\$f"
SH
  chmod +x "$TMP/k/bin/"*
  P="$TMP/proj"; mkdir -p "$P/.koji/plans" "$TMP/t"; : > "$TMP/calls"
  ( cd "$P" && git init -q -b main && git config user.name t && git config user.email t@example.invalid && git config commit.gpgsign false
    printf 'docs_dir: .koji\n' > .koji.yaml; printf 'def add(a, b):\n    return a + b\n' > calc.py
    printf -- '---\nstatus: pending\n---\n\n# Calc\n\n## Step 1\nAdd mul.\n<!-- gate: math -->\n\n## Step 2\nAdd neg.\n' > .koji/plans/calc.md
    git add -A && git commit -qm init )
  export TMPDIR="$TMP/t" KOJI_STATE_DIR="$TMP/state"
}
_do() { RC=0; OUT=$( cd "$P" && "$@" 2>&1 ) || RC=$?; }   # every command of the lead
_gate()   { local s="$1"; shift; _do "$TMP/k/bin/koji-gate" "$s" "$R" "$@"; }
_final()  { local s="$1"; shift; _do "$TMP/k/bin/koji-final" "$s" "$R" "$@"; }
_review() { local s="$1"; shift; _do "$TMP/k/bin/koji-review" "$s" "$V" "$@"; }
# Every call that OUT lists: `<name>: "<script>" …` is run as it is; for `<name>: agent …, prompt F; its
# array goes to T, then <command>` the text $TMP/lead-<first|cross> goes to T, and the command is run.
_obey() {
  local LINE CMD F ALL="" KIND
  while IFS= read -r LINE; do
    case "$LINE" in
      *"its array goes to "*", then \""*)
        F="${LINE#*its array goes to }"; F="${F%%, then \"*}"; CMD="\"${LINE#*, then \"}"
        KIND=first; case "$F" in *.cross.*) KIND=cross ;; esac
        [ -s "$(printf '%s' "$LINE" | sed 's/.*, prompt \([^;]*\);.*/\1/')" ]; assert_exit 0 $? "the agent has a prompt: $LINE"
        cp "$TMP/lead-$KIND" "$F" ;;
      "  "*": \""*) CMD="${LINE#*: }" ;;
      *) continue ;;
    esac
    _do bash -c "$CMD"; assert_exit 0 "$RC" "$CMD: $OUT"; ALL="$ALL$OUT
"
  done <<< "$OUT"
  OUT="$ALL"
}
# The final review: every call of $V/calls (or cross-calls), as duet-review/SKILL.md names it.
_obey_review() {   # _obey_review <calls|cross-calls> <first|cross>
  local LEG LABEL X
  while read -r LEG LABEL; do
    X="$V/$LEG"; [ "$LABEL" != cross ] || X="$X.cross"
    if [ "$LEG" = claude ]; then [ -s "$X.prompt" ]; assert_exit 0 $? "$LEG $LABEL has a prompt"; cp "$TMP/lead-$2" "$X.json.tmp"; _review reply "$LEG" "$LABEL"
    else _review call "$LEG" "$LABEL"; fi
    assert_exit 0 "$RC" "$LEG $LABEL: $OUT"; assert_contains OK "$OUT" "$LEG $LABEL"
  done < "$V/$1"
}
_embedded() { _do "$TMP/k/bin/koji-review" start --parent "$R"; assert_exit 0 "$RC" "$OUT"; V=$(printf '%s\n' "$OUT" | sed -n 's/^RUN_DIR=//p'); _review plan 0; assert_exit 0 "$RC" "$OUT"; }
_finding() { printf '[{"severity":"high","category":"%s","file":"calc.py","line":%s,"description":"%s","suggested_fix":{"kind":"code","details":"%s"},"confidence":0.9,"likelihood":"likely"}]\n' "$@"; }
_agree() { printf '[{"fingerprint":"%s","verdict":"AGREE-HIGH","rationale":"it is so"}]\n' "$1"; }

test_a_whole_duet_impl_run() {
  local id; _setup_whole
  _do env SETUP_RUN_ONLY=1 "$TMP/k/bin/koji-gate" start .koji/plans/calc.md "both|high|high|inherit|one|none"; assert_exit 0 "$RC" "$OUT"
  R=$(printf '%s\n' "$OUT" | sed -n 's/^RUN_DIR=//p'); _gate segment math; id=$(cat "$R/gate"); echo "Add mul." > "$R/gate-$id-phase.md"
  # A bug that only the outside voice sees: the lead's family checks it and agrees, and the gate asks for a fix.
  printf 'def add(a, b):\n    return a + b\n\n\ndef mul(a, b):\n    return a + b\n' > "$P/calc.py"
  _finding correctness 6 "mul adds" "return a * b" > "$TMP/outside-findings.1"; echo '[]' > "$TMP/outside-findings"; echo '[]' > "$TMP/lead-first"; _agree calc.py:6:correctness > "$TMP/lead-cross"
  _gate prepare; assert_exit 0 "$RC" "$OUT"; _gate refresh; assert_exit 0 "$RC" "$OUT"; _obey; _gate merge; assert_contains "one cross leg per family, in parallel: claude" "$OUT"; _obey
  _gate merge; assert_contains "1 high (1 consensus, 0 contested)" "$OUT"; _gate decide; assert_contains "attempting fix (retry 1/1)" "$OUT"
  sed '6s/a + b/a * b/' "$P/calc.py" > "$TMP/fixed"; cp "$TMP/fixed" "$P/calc.py"
  _gate prepare; _obey; _gate merge; _gate decide; assert_contains "Gate math: PASS" "$OUT"; assert_contains "Next: segment" "$OUT"

  # The last segment has a bug that only the lead's reviewer sees, in the final review.
  _gate segment neg; assert_exit 0 "$RC" "$OUT"; printf '\n\ndef neg(a):\n    return a\n' >> "$P/calc.py"
  _final left; assert_contains "next: audit" "$OUT"; _final audit; assert_exit 0 "$RC" "$OUT"; [ -s "$R/promise-audit.prompt" ]; assert_exit 0 $?
  echo '[{"promise":"Add neg","evidence":"calc.py:10","confidence":"high","plan_location":"Step 2"}]' > "$R/promise-audit.json"; _final audit-count; assert_contains "1 promises checked" "$OUT"
  _final bind; assert_contains "parent run: $R" "$OUT"; _final verify; assert_ne 0 "$RC" "no review yet"
  _embedded; _finding correctness 10 "neg returns its input" "return -a" > "$TMP/lead-first"; _agree calc.py:10:correctness > "$TMP/outside-cross"
  _obey_review calls first; _review check; assert_contains DONE "$OUT"; _review synth; assert_contains PRELIMINARY "$OUT"
  _final verify; assert_ne 0 "$RC" "a review that still owes its cross-review is refused: $OUT"
  _review cross; assert_exit 0 "$RC" "$OUT"; _obey_review cross-calls cross; _review check cross; assert_contains DONE "$OUT"
  _review final; assert_contains REJECT "$OUT"; _review apply-check; assert_contains "APPLY: skip" "$OUT" "an embedded review only reports"; _review report; assert_exit 0 "$RC" "$OUT"

  _final verify; assert_contains "next: fix-round" "$OUT"; _final fix-round; assert_contains "fix 1 finding(s)" "$OUT"; assert_file_contains "neg returns its input" "$R/gate-final-fixes-1-attempt-0.prior.json"
  sed '10s/return a$/return -a/' "$P/calc.py" > "$TMP/fixed"; cp "$TMP/fixed" "$P/calc.py"; assert_file_contains "return -a" "$P/calc.py"
  echo '[]' > "$TMP/lead-first"; _gate prepare; assert_exit 0 "$RC" "$OUT"; _obey; _gate merge; _gate decide; assert_contains PASS "$OUT"
  _final open; assert_exit 0 "$RC" "$OUT"; _final record as-is; assert_exit 0 "$RC" "$OUT"; assert_contains PASS "$(cat "$R/final-result")"
  _final verify-extra; assert_exit 0 "$RC" "$OUT"; _final keep; assert_exit 0 "$RC" "$OUT"; K="$P/$(cat "$R/kept-dir")"; [ -s "$K/final-fixes.md" ]; assert_exit 0 $? "the records are next to the plan"
  _final report; assert_exit 0 "$RC" "$OUT"; assert_contains "Promise audit: 1 promises checked" "$OUT"

  # More work: the same run goes on. The old final review does not count for it.
  _gate segment sub; assert_exit 0 "$RC" "$OUT"; printf '\n\ndef sub(a, b):\n    return a - b\n' >> "$P/calc.py"
  _final left; _final bind; assert_exit 0 "$RC" "$OUT"; _final verify; assert_ne 0 "$RC" "the review of the first end read another tree: $OUT"
  _embedded; _obey_review calls first; _review synth; assert_contains PASS "$OUT"; _review cross; assert_contains "No cross-review is owed" "$OUT"; _review report; _final verify; assert_exit 0 "$RC" "$OUT"
  _final fix-round; _final open; _final record as-is; assert_contains "the final review verdict stands" "$OUT"; [ ! -e "$R/final-result" ]; assert_exit 0 $? "that of the first end is history"
  _final keep; assert_eq "$K" "$P/$(cat "$R/kept-dir")" "one kept folder for one run"
  _final report; _final cleanup-list; assert_exit 0 "$RC" "$OUT"; _final cleanup; assert_exit 0 "$RC" "$OUT"; [ ! -e "$R" ] && [ ! -e "$V" ]; assert_exit 0 $? "$OUT"
}
