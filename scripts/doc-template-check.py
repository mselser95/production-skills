#!/usr/bin/env python3
"""doc-template-check.py -- judge a FILLED copy of a document template (_shared/templates/).

usage: python3 -I -B doc-template-check.py KIND FILE...
       python3 -I -B doc-template-check.py alerts RULES.yml... --runbook RUNBOOK.md
KIND adr | pr | runbook. Rules, every one a FAIL line:
  placeholder   a {{...}} (or a TODO:/TBD line) left in the file
  section       a required heading is missing, or its body is empty
  adr-status    Status: is not proposed|accepted|rejected|deprecated|superseded
  adr-name      file name is not NNNN-slug.md
  adr-supersede status superseded without a "Superseded by: ADR-NNNN" line
  runbook-entry a level-two entry lacks a required level-three section
  alert-link    (alerts) an `alert:` has no `runbook:` annotation, or its file#anchor does not resolve to a heading
Exit 0 only when clean; the last line is "doc-template-check: N file(s) ok" or "doc-template-check: M finding(s)".
"""
import os
import re
import sys

STATUS = {"proposed", "accepted", "rejected", "deprecated", "superseded"}
ADR_SECTIONS = ["Context", "Options considered", "Decision", "Consequences", "Reversal trigger"]
PR_SECTIONS = ["Summary", "Context and plan", "Evidence", "Tests and provenance", "Not validated", "Rollback", "Operations"]
RB_SECTIONS = ["What fired", "Impact", "First three checks", "Mitigation", "Rollback", "Escalation", "How to prove it is fixed"]
PLACEHOLDER = re.compile(r"\{\{.*?\}\}|^\s*(TODO|TBD)\b", re.M | re.S)


def slug(h):
    s = re.sub(r"[^a-z0-9 _-]", "", h.strip().lower())
    return s.replace(" ", "-")


def split(text, level):
    """[(heading, body)] for headings of exactly `level` hashes, fenced blocks left in the body."""
    out, cur, fence = [], None, False
    pat = re.compile(r"^(#{1,6})\s+(.*?)\s*$")
    for ln in text.splitlines():
        if ln.lstrip().startswith("```"):
            fence = not fence
        m = None if fence else pat.match(ln)
        if m and len(m.group(1)) <= level:
            if cur:
                out.append(cur)
            cur = [m.group(2), []] if len(m.group(1)) == level else None
            continue
        if cur is not None:
            cur[1].append(ln)
    if cur:
        out.append(cur)
    return [(h, "\n".join(b)) for h, b in out]


def need_sections(text, level, names, where, out):
    got = {}
    for h, b in split(text, level):
        got.setdefault(h, b)
    for n in names:
        if n not in got:
            out.append("FAIL %s: section: missing '%s'" % (where, n))
        elif not got[n].strip():
            out.append("FAIL %s: section: '%s' is empty" % (where, n))


def check_doc(kind, path, out):
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except OSError as e:
        out.append("FAIL %s: unreadable: %s" % (path, e))
        return
    for m in PLACEHOLDER.finditer(text):
        ln = text.count("\n", 0, m.start()) + 1
        out.append("FAIL %s:%d: placeholder: unfilled '%s'" % (path, ln, m.group(0).strip()))
    if kind == "adr":
        if not re.match(r"^\d{4}-[a-z0-9]+(-[a-z0-9]+)*\.md$", os.path.basename(path)):
            out.append("FAIL %s: adr-name: file name is not NNNN-slug.md" % path)
        need_sections(text, 2, ADR_SECTIONS, path, out)
        m = re.search(r"^Status:\s*(.*?)\s*$", text, re.M)
        st = m.group(1).lower() if m else None
        if st not in STATUS:
            out.append("FAIL %s: adr-status: %r is not one of %s" % (path, m.group(1) if m else None, "|".join(sorted(STATUS))))
        elif st == "superseded" and not re.search(r"^Superseded by:\s*ADR-\d{4}\s*$", text, re.M):
            out.append("FAIL %s: adr-supersede: status superseded without 'Superseded by: ADR-NNNN'" % path)
    elif kind == "pr":
        need_sections(text, 2, PR_SECTIONS, path, out)
    elif kind == "runbook":
        entries = split(text, 2)
        if not entries:
            out.append("FAIL %s: section: no level-two alert entry" % path)
        for h, body in entries:
            need_sections("## %s\n%s" % (h, body), 3, RB_SECTIONS, "%s [%s]" % (path, h), out)


def check_alerts(rules, runbook, out):
    try:
        with open(runbook, encoding="utf-8") as f:
            anchors = {slug(h) for h, _ in split(f.read(), 2)}
    except OSError as e:
        out.append("FAIL %s: unreadable: %s" % (runbook, e))
        return
    for rp in rules:
        try:
            with open(rp, encoding="utf-8") as f:
                lines = f.read().splitlines()
        except OSError as e:
            out.append("FAIL %s: unreadable: %s" % (rp, e))
            continue
        idx = [i for i, ln in enumerate(lines) if re.match(r"^\s*-\s*alert:\s*\S", ln)]
        if not idx:
            out.append("FAIL %s: alert-link: no alert rule found" % rp)
        for k, i in enumerate(idx):
            name = re.sub(r"^\s*-\s*alert:\s*", "", lines[i]).strip().strip("\"'")
            block = lines[i:(idx[k + 1] if k + 1 < len(idx) else len(lines))]
            m = next((re.match(r"^\s*runbook:\s*[\"']?([^\"'\s]+)[\"']?\s*$", ln) for ln in block if re.match(r"^\s*runbook:", ln)), None)
            if not m:
                out.append("FAIL %s: alert-link: %s has no runbook annotation" % (rp, name))
                continue
            f_, _, a = m.group(1).partition("#")
            if os.path.basename(f_) != os.path.basename(runbook) or a not in anchors:
                out.append("FAIL %s: alert-link: %s -> %s does not resolve in %s" % (rp, name, m.group(1), os.path.basename(runbook)))


def main(argv):
    if len(argv) < 2 or argv[0] not in ("adr", "pr", "runbook", "alerts"):
        print("usage: doc-template-check.py adr|pr|runbook FILE... | alerts RULES... --runbook FILE", file=sys.stderr)
        return 2
    kind, rest, out = argv[0], argv[1:], []
    if kind == "alerts":
        if "--runbook" not in rest or rest.index("--runbook") + 1 >= len(rest):
            print("alerts needs --runbook FILE", file=sys.stderr)
            return 2
        j = rest.index("--runbook")
        rb = rest[j + 1]
        files = rest[:j] + rest[j + 2:]
        check_alerts(files, rb, out)
    else:
        files = rest
        for p in files:
            check_doc(kind, p, out)
    for ln in out:
        print(ln)
    if out:
        print("doc-template-check: %d finding(s)" % len(out))
        return 1
    print("doc-template-check: %d file(s) ok" % len(files))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
