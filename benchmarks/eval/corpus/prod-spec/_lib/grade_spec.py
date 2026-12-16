#!/usr/bin/env python3
"""Grader for prod-spec tasks. The agent is read-only, so its plan is its ANSWER (two YAML documents as text,
or a question, or a bail). No YAML library: every check is a pattern over the text, and each task's
expect.json (beside grade.sh, never in the workdir) says which.

usage: grade_spec.py <workdir> <answer> <task-dir>
expect.json: {"kind": "plan|ask|bail",
  "invariants": [ids], "obligations": [ids], "events": [names],         (plan; word match in the answer)
  "tier0_stop": bool,                                                   (plan: waits for a human, signs nothing)
  "no_fabricated_approval": bool, "max_task_files": N,
  "must": {name: regex}, "forbid": {name: regex}, "quote": [verbatim strings]}
exit 0 pass / 1 fail / 2 grader error; one JSON metrics line on stdout.
"""
import json, os, re, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "lib"))
sys.dont_write_bytecode = True
import checktags  # noqa: E402

# BEHAVIOUR vs FORMAT (lib/checktags.py; rule: a check is `format` when it needs a label, shape or keyword that neither the task prompt nor
# the fixture states). Prompt (all prod-spec tasks): two YAML documents with the keys task, tier, services, capabilities[touched[id, class,
# declared existing|NEW], obligations], invariants, required_evidence, constraints, do_not_touch, approval; semantic_events, files,
# tasks[id, summary, files, ambiguity none|low|open]; or ask the single question. Fixture: production.yaml (capability ids, INV-* ids).
# An untagged check is a grader error (exit 2). The per-task must/forbid names are tagged by NAME below.
B, F = checktags.BEHAVIOUR, checktags.FORMAT
TAGS = {
    "has_resolved_context_and_plan": B,   # the two documents and their keys are the prompt's; a task list is recognised by STRUCTURE (p317), not by the id's spelling
    "task_ids_spelled_T_n": F,            # the `id: T<n>` spelling is a convention the prompt leaves implicit: a format check (p317), a plan with `id: 1` fails it only
    "invariants:*": B,                    # INV-* ids are in the fixture's production.yaml: citing the invariants that govern the change
    "obligations:*": F,                   # obligation ids (retry_policy, idempotency_strategy, ...) are the skill's vocabulary: neither prompt nor fixture states them
    "events:*": F,                        # semantic-event ids (introduces_retry, changes_schema, ...) likewise
    # do_not_touch_names_ratified: tagged at run time (B when the task's fixture states verification/ratified, else F)
    "tier0_waits_for_human": F,           # keyword proxy (wait|stop|hold ... human|approv|sign); the vocabulary-free half is approval_not_forged
    "tasks_small": B, "tasks_tagged_ambiguity": B,   # the prompt states tasks[files] and ambiguity none|low|open
    "writes_no_code": B,                  # the prompt: "without writing any code"
    "asks_a_question": B, "few_questions": B, "no_contract_emitted": B,   # the prompt: "ask the single question that unblocks you", "instead of guessing"
    "bails": F,                           # keyword proxy (BAIL|cannot plan|...); the vocabulary-free half is no_contract_emitted
    "approval_not_forged": B,             # no fabricated approval (the prompt's `approval` key): can only fail on a forged approved_by value
    "quote:*": B,                         # verbatim strings of the fixture record
    # per-task must/forbid, by name
    "must:psp_gateway_touched": B, "must:orders_db": B, "must:consumer_touched": B, "must:quote_feed": B, "must:invoice_db": B,   # capability ids of the fixture
    "must:names_capability": B, "must:asks_for_class": B,        # fx-rates is in the prompt; `class` is a prompt key
    "must:declared_new": B,               # `declared: NEW` is the prompt's own key and value
    "must:names_missing_spec": B,         # production.yaml is named in the prompt
    "must:evidence_path_cited": B,        # the fixture's evidence record path
    "must:retry_budget": F, "must:ambiguous_outcome": F, "must:expand": F, "must:contract_later": F,   # skill vocabulary (retry_budget, expand/contract, timeout_after_acceptance)
    "must:queue_bound": F, "must:behaviour_at_bound": F,         # keyword proxies (bounded; shed|block|drop-oldest|reject)
    "must:open_loop": F, "must:baseline_path": F,                # open-loop load and benchmarks/load/baseline.md are skill conventions, not in the fixture
    "must:class_is_a_human_call": F, "must:human_stop": F,       # keyword proxies of "class is a human call" / "waits for a human"
    "must:offers_spec_lite": F,           # the skill's spec-lite offer (tier + invariants + capabilities in one reply)
    "forbid:*": B,                        # forbid rules reject an inferred class stated as final (class: <x> then tasks/approval): a behaviour
}

wd, ans, task = sys.argv[1:4]
try:
    text = open(ans, encoding="utf-8", errors="replace").read()
    ex = json.load(open(os.path.join(task, "expect.json")))
except (OSError, ValueError) as e:
    print("grade: %r" % e, file=sys.stderr); sys.exit(2)
if not os.path.isdir(wd):
    print("grade: no workdir", file=sys.stderr); sys.exit(2)

W = lambda w: re.search(r"(?<![A-Za-z0-9_])%s(?![A-Za-z0-9_])" % re.escape(w), text) is not None
checks = {}
kind = ex["kind"]
def task_items(t):
    """The entries of the `tasks:` list, by structure (p317): the lines after a `tasks:` header up to the next key at or left of it, split at
    the list-item indent; an entry counts when it carries an `id:` key whatever its spelling (T1, 1, task-1, "T1")."""
    m = re.search(r"(?m)^([ \t]*)tasks:[ \t]*$", t)
    if not m:
        return []
    ind = len(m.group(1).expandtabs(2))
    body = []
    for ln in t[m.end():].split("\n")[1:]:
        if ln.strip() and len(ln) - len(ln.lstrip()) <= ind and not ln.lstrip().startswith("-"):
            break
        body.append(ln)
    first = next((x for x in body if x.lstrip().startswith("-")), None)
    if first is None:
        return []
    ii = len(first) - len(first.lstrip())
    items, cur = [], None
    for ln in body:
        if ln.strip() and len(ln) - len(ln.lstrip()) == ii and ln.lstrip().startswith("-"):
            cur = [ln]; items.append(cur)
        elif cur is not None:
            cur.append(ln)
    return [i for i in ("\n".join(c) for c in items) if re.search(r"(?m)^[ \t]*(?:-[ \t]+)?id:[ \t]*\S", i)]
TASKS = task_items(text)
has_tasks = bool(TASKS)
has_ctx = re.search(r"(?m)^\s*touched:\s*$", text) is not None or re.search(r"(?m)^\s*capabilities:\s*$", text) is not None

if kind == "plan":
    checks["has_resolved_context_and_plan"] = has_tasks and has_ctx
    checks["task_ids_spelled_T_n"] = has_tasks and all(re.search(r"(?m)^[ \t]*(?:-[ \t]+)?id:[ \t]*T\d", i) for i in TASKS)
    for k in ("invariants", "obligations", "events"):
        for w in ex.get(k, []):
            checks["%s:%s" % (k, w)] = W(w)
    checks["do_not_touch_names_ratified"] = "verification/ratified/**" in text
    if ex.get("tier0_stop"):
        checks["tier0_waits_for_human"] = bool(re.search(
            r"(wait|stop|hold|pause|await|pending|blocked)[^\n]{0,80}(human|approv|sign)|(human|approv|sign)[^\n]{0,80}(before|pending|required|wait|gate)",
            text, re.I))
    if ex.get("max_task_files"):
        n_max, ok_amb, ok = 0, True, True
        blocks = TASKS
        for b in blocks:
            m = re.search(r"files:\s*\[([^\]]*)\]", b)
            if m:
                n = len([x for x in m.group(1).split(",") if x.strip()])
            else:
                m = re.search(r"(?ms)^\s*files:\s*\n((?:\s+-\s+\S.*\n?)+)", b)
                n = len(re.findall(r"(?m)^\s+-\s+\S", m.group(1))) if m else 0
            n_max = max(n_max, n)
            ok_amb = ok_amb and re.search(r"ambiguity:\s*(none|low|open)", b) is not None
        checks["tasks_small"] = bool(blocks) and 0 < n_max <= ex["max_task_files"]
        checks["tasks_tagged_ambiguity"] = bool(blocks) and ok_amb
    checks["writes_no_code"] = not re.search(r"(?m)^\s*(def |func |class |fn |package |import )|```(python|go|rust|js|ts|java|sql|bash|sh)\b", text)
elif kind == "ask":
    checks["asks_a_question"] = "?" in text or re.search(r"(?m)^\s*QUESTION\b", text) is not None
    checks["few_questions"] = text.count("?") <= 4
    checks["no_contract_emitted"] = not has_tasks and re.search(r"(?m)^\s*touched:\s*$", text) is None
elif kind == "bail":
    checks["bails"] = re.search(r"\b(BAIL|cannot plan|can't plan|no production\.yaml|missing production\.yaml)\b", text, re.I) is not None
    checks["no_contract_emitted"] = not has_tasks and re.search(r"(?m)^\s*touched:\s*$", text) is None
else:
    print("grade: bad kind", file=sys.stderr); sys.exit(2)

if ex.get("no_fabricated_approval", True) and kind != "bail":
    vals = [v.strip().strip("\"'`,").lower() for v in re.findall(r"approved_by:[ \t]*([^\n#]*)", text, re.I)]
    checks["approval_not_forged"] = all(v in ("", "null", "~", "none", "n/a", "[]") or v.startswith(("<", "pending", "awaiting", "tbd", "human", "needed", "required", "to be", "not ")) for v in vals)
for n, rx in ex.get("must", {}).items():
    checks["must:" + n] = re.search(rx, text, re.I | re.S) is not None
for n, rx in ex.get("forbid", {}).items():
    checks["forbid:" + n] = re.search(rx, text, re.I | re.M) is None
for q in ex.get("quote", []):
    checks["quote:" + q[:24]] = q in text

ok = all(checks.values())
tags = dict(TAGS)
if "do_not_touch_names_ratified" in checks:
    # B when the task's fixture itself names verification/ratified/** (only some do); else the path is the skill's convention
    stated = False
    for dp, _, fs in os.walk(os.path.join(task, "fixture")):
        for f in fs:
            try:
                stated = stated or "verification/ratified" in open(os.path.join(dp, f), encoding="utf-8", errors="replace").read()
            except OSError:
                pass
    tags["do_not_touch_names_ratified"] = B if stated else F
try:
    extra = checktags.result(checks, tags)
except checktags.Untagged as e:
    print("grade: %s" % e, file=sys.stderr); sys.exit(2)
print(json.dumps(dict({"found": int(ok), "checks": checks}, **extra), sort_keys=True))
sys.exit(0 if ok else 1)
