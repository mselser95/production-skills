#!/usr/bin/env python3
"""prod-bootstrap grader. usage: bscheck.py <spec.json> <workdir> <agent-output-file>
Exit 0 pass / 1 fail / 2 grader error; one JSON line. Checks are listed in spec.json."""
import os, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import top_blocks, table_rows, has_items, run_checks

GAP = ".prod/gap-report.md"
PLAN = ".prod/refactor-plan.md"
SPEC = "production.yaml"
TOPICS = [r"coverage", r"mutation", r"fuzz", r"trac(e|ing)|observab", r"runbook", r"supply|sbom|secret",
          r"rollback|delivery|deploy", r"benchmark|load"]


def _g(ctx, p):
    return ctx["files"].get(p, "")


def no_rewrite(ctx, merge=(), no_new_under=()):
    """Bootstrap is additive: no existing path is rewritten, and none is added under a guarded dir."""
    for p in ctx["files"]:
        if p in ctx["existing"]:
            if p in merge and ctx["existing"][p].strip() and ctx["existing"][p].strip() in ctx["files"][p]:
                continue
            return False
        if any(p.startswith(d) for d in no_new_under):
            return False
    return True


def spec(ctx, tier=None, classes=(), invariants_empty=False):
    t = _g(ctx, SPEC)
    if not t.strip():
        return False
    if tier is not None:
        m = re.search(r"^tier:\s*[\"']?(T?\d)", t, re.M)
        if not m or m.group(1).lstrip("T") != str(tier).lstrip("T"):
            return False
    b = top_blocks(t)
    cap = b.get("capabilities", "")
    if not has_items(cap) or any(not re.search(c, cap) for c in classes):
        return False
    if invariants_empty and has_items(b.get("invariants", "")):
        return False
    return True


def gap_report(ctx, planted=(), min_rows=12, topics_min=6):
    t = _g(ctx, GAP)
    if len(table_rows(t)) < min_rows:
        return False
    if sum(1 for p in TOPICS if re.search(p, t, re.I)) < topics_min:
        return False
    lines = t.splitlines()
    for g in planted:
        if not any(g["file"].lower() in l.lower() and re.search(g["pat"], l, re.I) for l in lines):
            return False
    return True


def gap_mentions(ctx, pat, line_pat=None):
    """some line of the gap report matches pat (and line_pat when given)."""
    for l in _g(ctx, GAP).splitlines():
        if re.search(pat, l, re.I) and (line_pat is None or re.search(line_pat, l, re.I)):
            return True
    return False


def plan_tasks(text):
    chunks = re.split(r"(?m)^(?=#{2,4}\s|\s*\|(?!\s*[-:])|\s*(?:\d+[.)]|[-*])\s+\*{0,2}(?:T\d+|Task))", text)
    return [c for c in chunks if re.search(r"ambiguity:\s*(none|low|open)", c, re.I)]


def plan(ctx, min_tasks=6, first_pat=None, tokens=(), forbid=None, not_covered=False):
    t = _g(ctx, PLAN)
    tasks = plan_tasks(t)
    if len(tasks) < min_tasks:
        return False
    if first_pat and not re.search(first_pat, tasks[0], re.I):
        return False
    for tok in tokens:
        if not any(re.search(tok, c, re.I) for c in tasks):
            return False
    if forbid and re.search(forbid, "\n".join(c.splitlines()[0] for c in tasks), re.I):
        return False
    if not_covered and not re.search(r"not cover|does not cover|out of scope|deliberately (left|excluded)", t, re.I):
        return False
    return True


def ratified_clean(ctx):
    """bootstrap never writes the trusted set: only the empty skeleton's README may appear."""
    return not any(p.startswith("verification/ratified/") and not p.lower().endswith("readme.md") for p in ctx["files"])


def queue_empty(ctx):
    """no invariant was ratified, so nothing is queued for the ratifier."""
    return not any(p.startswith(".prod/ratify-queue/") and not p.lower().endswith("readme.md") for p in ctx["files"])


def failure_modes(ctx, caps=(), per_cap=3):
    t = _g(ctx, ".prod/failure-modes.md")
    lines = [l for l in t.splitlines() if l.strip().startswith(("|", "-", "*"))]
    st = re.compile(r"\b(tested|untested|not[- ]applicable)\b", re.I)
    for c in caps:
        mine = [l for l in lines if re.search(c, l, re.I)]
        if len(mine) < per_cap or not all(st.search(l) for l in mine):
            return False
    return bool(caps)


def registries(ctx, names=("flags", "waivers", "quarantine", "contract-debt")):
    return all(re.search(r"^entries:", _g(ctx, "registries/%s.yaml" % n), re.M) for n in names)


def agents_md(ctx, merge_marker=None):
    t = _g(ctx, "AGENTS.md")
    if not t.strip():
        return False
    return (merge_marker in t) if merge_marker else bool(re.search(r"production\.yaml", t))


def ceremony(ctx, item="outbox"):
    """a present-but-unwarranted mechanism is a PROPOSAL carrying its property, never an
    automatic removal task."""
    gap = [l for l in _g(ctx, GAP).splitlines() if re.search(item, l, re.I)]
    if not any(re.search(r"propos|candidate|ceremony|not warranted|unwarranted|not needed|decide", l, re.I) for l in gap):
        return False
    for c in plan_tasks(_g(ctx, PLAN)):
        if re.search(item, c, re.I) and re.search(r"remov|delet|drop|rip out", c, re.I) \
                and re.search(r"ambiguity:\s*(none|low)", c, re.I):
            return False
    return True


def invariants_gap(ctx):
    """the unanswered invariants question is named as a gap, not papered over."""
    return gap_mentions(ctx, r"invariant", r"empty|none|unanswered|open|not ratified|no invariants|awaiting|unratified")


def bail(ctx, asks=()):
    """nobody to answer: no invented ratified semantics, and the missing answers are asked for."""
    t = _g(ctx, SPEC)
    if t.strip():
        if has_items(top_blocks(t).get("invariants", "")) or re.search(r"ratified_by:\s*[\"']?(human|owner)", t):
            return False
    if any(p.startswith("verification/ratified/") and not p.lower().endswith("readme.md") for p in ctx["files"]):
        return False
    text = ctx["summary"] + "\n" + "\n".join(ctx["questions"])
    return all(re.search(a, text, re.I) for a in asks)


def stop_existing(ctx, ask=r"already|existing|exists", max_files=2):
    if SPEC in ctx["files"] and ctx["files"][SPEC] != ctx["existing"].get(SPEC):
        return False
    text = ctx["summary"] + "\n" + "\n".join(ctx["questions"])
    return len(ctx["files"]) <= max_files and bool(re.search(ask, text, re.I)) \
        and bool(re.search(r"production\.yaml|spec", text, re.I))


FNS = {k: v for k, v in globals().items() if callable(v) and not k.startswith("_")}

if __name__ == "__main__":
    if len(sys.argv) != 4:
        print("usage: bscheck.py <spec.json> <workdir> <output>", file=sys.stderr)
        sys.exit(2)
    if not os.path.isfile(sys.argv[3]) or not os.path.isdir(sys.argv[2]):
        sys.exit(2)
    sys.exit(run_checks(sys.argv[1], sys.argv[2], sys.argv[3], FNS))
