#!/usr/bin/env bash
# Run under Git Bash with native Python 3 and Windows PowerShell 5.1.
set -euo pipefail
case "$(uname -s)" in MINGW*|MSYS*) ;; *) echo "Requires Git Bash on Windows" >&2; exit 2 ;; esac
root="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/koji-windows.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
export KOJI_STATE_DIR="$tmp/state"
export PROJECT_ROOT="$(cygpath -am "$tmp")"
export PLANS_DIR="$PROJECT_ROOT/plans" RESEARCH_DIR="$PROJECT_ROOT/research"
mkdir -p "$PLANS_DIR" "$RESEARCH_DIR"

# PowerShell invokes Git Bash with distinct arguments. Never splice a value
# into shell source. Check the result and the original line endings in Bash.
export KOJI_TEST_BASH="$(cygpath -am /usr/bin/bash.exe)"
export KOJI_TEST_HELPER="$(cygpath -am "$root/bin/koji-plans-research")"
export KOJI_TEST_PLAN='plans/flags & spaces.md'
export KOJI_TEST_VALUE='verify --label A & B #123: run $job (one)'
plan="$PROJECT_ROOT/$KOJI_TEST_PLAN"
printf -- '---\r\nstatus: pending\r\n---\r\n\r\nbody\r\n' > "$plan"
powershell.exe -NoProfile -NonInteractive -Command - <<'PS'
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -ne 5 -or $PSVersionTable.PSVersion.Minor -ne 1) { exit 51 }
$options = @('--set-next-step', $env:KOJI_TEST_PLAN, $env:KOJI_TEST_VALUE)
& $env:KOJI_TEST_BASH $env:KOJI_TEST_HELPER @options
exit $LASTEXITCODE
PS
printf -- '---\r\nstatus: pending\r\nnext-step: "%s"\r\n---\r\n\r\nbody\r\n' "$KOJI_TEST_VALUE" | cmp - "$plan"
[ "$("$root/bin/koji-plans-research" --get "$KOJI_TEST_PLAN" | cut -f7)" = "$KOJI_TEST_VALUE" ]
[ "$("$root/bin/koji-py" -c 'import sys; print(sys.platform)')" = win32 ]
echo "Windows PowerShell 5.1 to Git Bash, CRLF and native Python OK"

# Windows may return a different drive case from the manifest on each read.
ep="$root/bin/koji-extra-paths"
prefix="$tmp/gate-case"
printf 'original\n' > "$tmp/Outside File"
# Expand 8.3 names in the runner's temp root before varying path case.
"$root/bin/koji-py" -c 'import os, sys; print(os.path.realpath(sys.argv[1]).lower())' \
  "$tmp/Outside File" > "$prefix-extra-paths"
(
  cd "$root"
  "$ep" start "$prefix"
  printf 'updated\n' > "$tmp/Outside File"
  "$ep" diff "$prefix" 0 > "$tmp/patch"
  grep -F '+updated' "$tmp/patch"
  "$ep" same "$prefix" 0
  # A change in line endings alone must invalidate the reviewed snapshot.
  printf 'updated\r\n' > "$tmp/Outside File"
  if "$ep" same "$prefix" 0 2>"$tmp/changed"; then exit 1; fi
  grep -F 'an extra file changed during review' "$tmp/changed"
  "$ep" diff "$prefix" 1 > "$tmp/crlf.patch"
  grep -F '+updated\r' "$tmp/crlf.patch"
)

# Native Python sees C:/... arguments, while Git Bash writes /c/... into
# the scratch registry. Only the unregistered ignored directory should show.
(
  mkdir "$tmp/Watch Repo"
  cd "$tmp/Watch Repo"
  git init -q
  printf '/build/\n/held/\n' > .gitignore
  reg="$tmp/watch.tsv"
  watcher=("$root/bin/koji-scratch-watch" "$(cygpath -am "$PWD")" "$reg" "session" "hash")
  "${watcher[@]}" start "$PWD"
  mkdir build held
  touch source.py tracked.txt
  git add tracked.txt
  printf '1\t-\tbuild\t%s\t-\t-\t42\n' "$(cygpath -au "$PWD/held")" > "$reg"
  out=$("${watcher[@]}" scan preview)
  printf '%s\n' "$out"
  [[ "$out" == "new ignored output"$'\t'*[\\/]build && "$out" != *$'\n'* ]]   # a MinGW Python writes /
  if (unset TMPDIR && "${watcher[@]}" start /tmp) 2>"$tmp/shared-error"; then exit 1; fi
  grep -F 'private output directory' "$tmp/shared-error"
  export TMPDIR="$tmp"
  mkdir "$tmp/duet-unregistered"
  KOJI_BIN="$root/bin"
  SESSION_HASH=hash
  sed -n '/^_origin() {$/,/^}$/p' "$KOJI_BIN/koji-scratch" > "$tmp/origin.sh"
  source "$tmp/origin.sh"
  _origin "$tmp/duet-unregistered" > "$tmp/duet-unregistered/.koji-unregistered"
  "${watcher[@]}" scan preview | grep -F 'unfinished unregistered run'
)

# Only some NTFS volumes publish a second, short name for new files.
(
  export TMPDIR="$tmp" CLAUDE_CODE_SESSION_ID=aliases
  long="$tmp/Disposable build output.txt"
  : > "$long"
  dos="$(cygpath -d "$long" 2>/dev/null || :)"
  short="$tmp/${dos##*\\}"
  if [ "$short" != "$long" ] && [ -f "$short" ]; then
    [ "$long" -ef "$short" ]
    git init -q "$tmp/a"; git init -q "$tmp/b"
    sc="$root/bin/koji-scratch"
    (cd "$tmp/a" && "$sc" add "$long")
    (cd "$tmp/b" && "$sc" add "$short")
    (cd "$tmp/a" && "$sc" clean)
    [ -f "$short" ]
    (cd "$tmp/b" && "$sc" clean)
    [ ! -e "$long" ]
  fi
)

# agy's free lookups, with a native agy.exe that prints its second argument.
(
  mkdir "$tmp/native"
  export KOJI_TEST_EXE="$(cygpath -aw "$tmp/native/agy.exe")"
  powershell.exe -NoProfile -NonInteractive -Command - <<'PS'
$ErrorActionPreference = 'Stop'
Add-Type -OutputType ConsoleApplication -OutputAssembly $env:KOJI_TEST_EXE -TypeDefinition 'public class A { public static void Main(string[] a) { System.Console.Write(a[1]); } }'
PS
  export PATH="$tmp/native:$PATH"
  KOJI_BIN="$root/bin" CAP=60
  export HOME="$tmp/home"; mkdir -p "$HOME/.gemini/skills/x"; touch "$HOME/.gemini/skills/x/SKILL.md"   # not the skills of this machine
  source "$KOJI_BIN/koji-dispatch-lib"
  sed -n '/^_lookup() {/,/^}$/p' "$KOJI_BIN/koji-agy-exec" > "$tmp/lookup.sh"
  source "$tmp/lookup.sh"
  [[ "$(agy -p /usage)" == *[\\/]usage && "$(agy -p /usage)" != /usage ]]   # without the fix, Git Bash changes it
  for command in /usage /model /effort; do
    _lookup "$tmp/lookup.out" "$command"
    [ "$(cat "$tmp/lookup.out")" = "$command" ]
  done
  echo "Windows agy lookups OK"
  # The look at the skills reads its lines while the walk still runs.
  [ -z "$(koji_skills_stuck agy "$PROJECT_ROOT")" ]
  IFS= read -r -t 20 line < <(KOJI_PY_RAW=1 "$KOJI_BIN/koji-py" -c 'import os, time; os.write(1, b"/a/path\n"); time.sleep(30)' 2>/dev/null)
  [ "$line" = /a/path ]
  echo "Windows skill walk OK"
)

# A native Python helper that starts a Bash helper, and a list with a BOM.
(
  mkdir "$tmp/Checks Repo"
  cd "$tmp/Checks Repo"
  git init -q
  base=$(git hash-object -w -t tree /dev/null)
  printf '\xef\xbb\xbfgate_checks:\r\n  - "web/* => npm test"\r\n  - "*.yaml => none"\r\n' > .koji.yaml
  mkdir web; echo x > web/a.js; git add .
  [ "$("$root/bin/koji-gate-checks" "$base" "$(git write-tree)" | tr -d '\r')" = "npm test" ]
  echo "Windows gate checks OK"
)

# Stray quotes in a findings array, mended by the native Python.
(
  q="$tmp/quotes"
  printf '[{"severity":"high","file":"a.py","line":1,"category":"bug","description":"emits the "clear" trigger"}]' > "$q.raw"
  : > "$q.err"; echo 0 > "$q.exit"
  [ "$("$root/bin/koji-codex-classify" "$q.raw" "$q.err" "$q.exit" --json-out "$q.json" | tr -d '\r')" = OK ]
  "$root/bin/koji-duet-findings-check" "$q.json"
  grep -F 'emits the \"clear\" trigger' "$q.json"
  echo "Windows quote repair OK"
)

# A review that still runs, seen through /proc: Git Bash's ps shows no command lines.
(
  mkdir "$tmp/live" "$tmp/Live Run"
  r="$tmp/Live Run/x.provider"
  printf '#!/usr/bin/env bash\nwhile [ ! -e "$0.stop" ] && [ "$SECONDS" -lt 60 ]; do sleep .2; done\n' > "$tmp/live/koji-outside-exec"
  cp "$tmp/live/koji-outside-exec" "$tmp/live/another-program"
  bash "$tmp/live/koji-outside-exec" 900 high /repo "$r" --expect findings & live=$!
  bash "$tmp/live/another-program" 900 high /repo "$r" & other=$!
  trap ': > "$tmp/live/koji-outside-exec.stop"; : > "$tmp/live/another-program.stop"; wait' EXIT
  journal() { printf '{"walk_done": false, "dispatch_id": "%s-%s-1"}\n' "$1" "$(date +%s)" > "$r.dispatch.json"; }
  running() { "$root/bin/koji-run-record" running "$1" | grep -F 'PENDING — this call is still running'; }
  mkdir "$r.1.active"
  journal "$live"
  for ((i=0; i<50; i++)); do grep -q koji-outside-exec "/proc/$live/cmdline" && break; sleep 0.1; done
  running "$r"
  running "$(cygpath -am "$r")"
  running "$tmp/Live Run//x.provider"
  running "$(cygpath -am "$r" | tr '[:upper:]' '[:lower:]')"
  dos="$(cygpath -d "$tmp/Live Run" 2>/dev/null || :)"
  [ -z "$dos" ] || running "$(cygpath -u "$dos")/x.provider"
  # The same live process, but its command line names x: only the path tells them apart.
  mkdir "$tmp/Live Run/y.provider.1.active"; cp "$r.dispatch.json" "$tmp/Live Run/y.provider.dispatch.json"
  if running "$tmp/Live Run/y.provider"; then echo "another record counts as this one" >&2; exit 1; fi
  journal "$other"
  if running "$r"; then echo "a reused process id counts as the review" >&2; exit 1; fi
  journal "$live"; : > "$tmp/live/koji-outside-exec.stop"; wait "$live"
  if running "$r"; then echo "an ended review counts as running" >&2; exit 1; fi
  echo "Windows running review OK"
)

# This requires a real Windows power request. The worker reports readiness
# only after the OS accepts it. Limit its lifetime even if the test aborts.
export KOJI_KEEPAWAKE_BACKSTOP=30 KOJI_KEEPAWAKE_POLL=0.1
ka="$root/bin/koji-keepawake"
# A CI machine may be set to never sleep: a powercfg that says it can sleep keeps start deterministic.
mkdir "$tmp/fakebin"
printf '#!/bin/sh\necho "  Current AC Power Setting Index: 0x00000384"\necho "  Current DC Power Setting Index: 0x00000384"\n' > "$tmp/fakebin/powercfg"
chmod +x "$tmp/fakebin/powercfg"
export PATH="$tmp/fakebin:$PATH"
record="$tmp/run's file & [1]"
# Never sleeps when idle, and no automatic wake: the real kernel32 answers that one.
mkdir "$tmp/neverbin"
printf '#!/bin/sh\necho "  AC: 0x00000000"\necho "  DC: 0x00000000"\n' > "$tmp/neverbin/powercfg"
chmod +x "$tmp/neverbin/powercfg"
PATH="$tmp/neverbin:$PATH" "$ka" start "$record" | grep -F 'never sleeps when idle'
"$ka" start "$record"
"$ka" status "$record"
pid="$(head -n 1 "$record")"
"$ka" stop "$record"
for ((i=0; i<50; i++)); do
  kill -0 "$pid" 2>/dev/null || { echo "Windows keep-awake released"; exit 0; }
  sleep 0.1
done
echo "Windows keep-awake process still running after stop" >&2
exit 1
