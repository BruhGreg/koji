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
