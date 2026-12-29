#!/usr/bin/env bash
# Only count named calls in the skill body, never the allowed-tools list itself.
test_declared_skill_tools_cover_named_calls() {
  python3 -I - "$KOJI" <<'PY'
from pathlib import Path
import re, sys
errors = []
for skill in Path(sys.argv[1]).glob("*/SKILL.md"):
    _, head, body = skill.read_text(encoding="utf-8").split("---", 2)
    tools = set(re.findall(r"^  - (\S+)\s*$", head, re.M))
    calls = set(re.findall(r"\b(AskUserQuestion|TaskCreate|TaskUpdate|WebSearch|WebFetch)\b", body))
    calls.update(re.findall(r"\b(Agent|Read|Write|Edit|Grep|Glob)\b`? tool\b", body))
    if "```bash" in body:
        calls.add("Bash")
    if skill.parent.name == "duet-impl":
        calls.add("Skill(duet-review)")
    if skill.parent.name == "plan-triangulate-review":
        calls.add("Skill(plan-eng-review)")
    for tool in calls - tools:
        errors.append(f"{skill.parent.name} uses {tool} without declaring it")
if errors:
    sys.exit("\n".join(sorted(errors)))
PY
  assert_exit 0 $? "allowed-tools"
}

# A step command in a SKILL.md or a reference runs in a fresh shell: its step must exist, and the
# only variables it can use are the ones that the lead fills in or that the same command sets.
test_every_step_command_is_one_that_its_script_has() {
  python3 -I - "$KOJI" > "$TMP/bad" <<'PY'
import glob, os, re, sys
root, n = sys.argv[1], 0
steps = {}
for name in ("review", "gate", "final", "plan"):
    path = "%s/bin/koji-%s" % (root, name)
    if os.path.exists(path):
        steps[name] = set(re.findall(r"^step_(\w+)\(\)", open(path, encoding="utf-8").read(), re.M))
for path in sorted(glob.glob(root + "/*/SKILL.md") + glob.glob(root + "/*/references/*.md") + glob.glob(root + "/references/*.md")):
    for i, line in enumerate(open(path, encoding="utf-8"), 1):
        for m in re.finditer(r'bin/koji-(review|gate|final|plan) ([^`|#]*)', line):
            n += 1
            args = re.findall(r'"[^"]*"|\S+', m.group(2))
            if not args or args[0].replace("-", "_") not in steps.get(m.group(1), ()):
                print("%s:%d: no such step: %s" % (os.path.relpath(path, root), i, m.group(0)))
            for var in re.findall(r"\$\{?(\w+)", m.group(2)):
                if var not in ("RUN_DIR", "LEG", "FAM", "PLAN_FILE", "CONSULT_FAILURE"):
                    print("%s:%d: $%s is not set in a fresh shell: %s" % (os.path.relpath(path, root), i, var, m.group(0)))
if n < 10:
    print("found only %d step commands" % n)
PY
  assert_eq "" "$(cat "$TMP/bad")"
}
