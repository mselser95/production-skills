"""checktags.py -- BEHAVIOUR vs FORMAT tagging of a grader's checks (p296, notes/cycles/2026-12-16-grader-format-bias.md).

THE RULE. A check is `format` if it needs a label, shape or keyword that NEITHER the task prompt NOR the fixture states; else it is
`behaviour`. So skill-vs-bare on `format` checks measures "knows our labels", and on `behaviour` checks "does the right thing".
Every grader tags every check it emits; an UNTAGGED check is a grader error (exit 2), never a silent default, so dropping a tag
cannot make a score look better. A grader keeps its existing `checks` / `found` / exit code (`pass`) and adds, through result():
  behaviour_pass  every behaviour check passed (False when there is none: no behaviour was measured)
  format_pass     every format check passed (True when there is none)
  checklist       [{"check", "tag", "pass"}...] in emission order (may hold vocabulary-free sub-checks that are not in `checks`)
"""
BEHAVIOUR, FORMAT = "behaviour", "format"


class Untagged(Exception):
    pass


def tag_of(name, tags):
    """exact name, else the longest `<prefix>*` key that `name` starts with; anything else is Untagged (fail closed)"""
    t = tags.get(name)
    if t is None:
        best = max((k for k in tags if k.endswith("*") and name.startswith(k[:-1])), key=len, default=None)
        t = tags.get(best) if best else None
    if t not in (BEHAVIOUR, FORMAT):
        raise Untagged("check %r has no behaviour/format tag" % name)
    return t


def result(checks, tags, extra_checks=None):
    """-> dict to merge into the grader's JSON. extra_checks = vocabulary-free sub-checks {name: bool} that are tagged like the rest
    but are NOT in `checks` (so `pass` is unchanged)."""
    entries = []
    for src in (checks, extra_checks or {}):
        for n, v in src.items():
            entries.append({"check": n, "tag": tag_of(n, tags), "pass": bool(v)})
    beh = [e["pass"] for e in entries if e["tag"] == BEHAVIOUR]
    fmt = [e["pass"] for e in entries if e["tag"] == FORMAT]
    return {"behaviour_pass": bool(beh) and all(beh), "format_pass": all(fmt), "checklist": entries}
