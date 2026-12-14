#!/usr/bin/env python3
"""doc-template-check.py -- judge a FILLED copy of a document template (_shared/templates/). Stdlib only.

usage: python3 -I -B doc-template-check.py KIND FILE...
       python3 -I -B doc-template-check.py alerts RULES.yml... [--runbook RUNBOOK.md]
KIND adr | pr | runbook. Text inside ``` fences is ignored by every rule below. Rules, every one a FAIL line:
  placeholder   a {{...}}, <FILL...>/<TODO...>/<TBD...>, a TODO/TBD/FIXME marker (followed by ":" or "(", starting a line or list item, alone in a table cell, after a heading
                or "Label:"; prose that merely mentions the word passes), or a line starting "todo:"
  section       a required heading is missing, or its body is empty (an HTML comment alone counts as empty)
  adr-status    "Status: X" is not exactly one of proposed|accepted|rejected|deprecated|superseded (trailing text fails)
  adr-name      file name is not NNNN-slug.md
  adr-supersede status superseded without "Superseded by: ADR-NNNN"; a Superseded by:/Supersedes: line not of that form,
                or pointing at the record's own number
  adr-options   "Options considered" has fewer than two bullets, or a bullet without "rejected because <reason>"
  adr-level     no "Reversal level: R0..R4 <estimate>" header line (estimate = two or more words), or an option bullet without "(reversal R0..R4)"
  adr-reversal  "Reversal trigger" starts with none/n/a/no/nil/nothing/never/not applicable/tbd/unknown and names no condition
                (if/when/unless/once/after/before/exceeds/above/below/beyond/more than/less than/over/under/< >)
  fence-open    a ``` fence is still open at the end of the file (everything after it would be hidden)
  runbook-entry a level-two entry lacks a required level-three section
  alert-link    an alert rule has no runbook annotation, or it does not resolve to a heading of the runbook; a rule form
                the parser cannot read (flow style {alert: ..}, alert key not first) is a FAIL, never skipped
Annotation forms an alert may carry (one per alert), and how each resolves against heading slugs of the runbook
(lowercase, only a-z 0-9 space _ - kept, spaces -> '-'; the file part must be the runbook's base name):
  runbook: "path/RUNBOOK.md#Anchor"       file part + anchor
  runbook_url: "RUNBOOK.md#Anchor"        same
  runbook_anchor: "anchor"                anchor only, in the runbook given
Only keys directly under `annotations:` count (not text inside a block scalar). A link containing "://" fails (not checkable).
The anchor is compared literally, case-insensitively, with the slugs of the runbook's level-two headings; duplicate
level-two headings in the runbook are a finding.
Without --runbook the runbook is <rules dir>/../RUNBOOK.md. Zero input files is a usage error (rc 2).
Exit 0 only when clean; last line "doc-template-check: N file(s) ok" or "doc-template-check: M finding(s)".
"""
import os
import re
import sys

STATUS = {"proposed", "accepted", "rejected", "deprecated", "superseded"}
ADR_SECTIONS = ["Context", "Options considered", "Decision", "Consequences", "Reversal trigger"]
PR_SECTIONS = ["Summary", "Context and plan", "Evidence", "Tests and provenance", "Not validated", "Rollback", "Operations"]
RB_SECTIONS = ["What fired", "Impact", "First three checks", "Mitigation", "Rollback", "Escalation", "How to prove it is fixed"]
PLACEHOLDER = re.compile(
    r"\{\{.*?\}\}|(?i:<\s*(?:fill|todo|tbd)[^>\n]*>)"
    r"|\b(?:TODO|TBD|FIXME)\b(?=[ \t]*[:(])|(?m:^\s*(?:[-*]\s*)?(?:TODO|TBD|FIXME)\b)|(?m:\|\s*(?:TODO|TBD|FIXME)\s*\|)"
    r"|(?m:^#+\s+(?:TODO|TBD|FIXME)\b)|(?m:^[A-Za-z][A-Za-z ]*:[ \t]*(?:TODO|TBD|FIXME)\b)"
    r"|(?im:^\s*(?:[-*]\s*)?(?:todo|tbd|fixme):)",
    re.M | re.S)
EMPTY_WORDS = re.compile(r"^(none|n/a|na|no|nil|nothing|never|not applicable|tbd|unknown)\b")
CONDITION = re.compile(r"\b(if|when|unless|once|after|before|exceeds?|above|below|beyond|more than|less than|over|under)\b|[<>]")
COMMENT = re.compile(r"<!--.*?-->", re.S)


def slug(h):
    return re.sub(r"[^a-z0-9 _-]", "", h.strip().lower()).replace(" ", "-")


def unfence(text):
    """Text with every fenced line blanked (line numbers kept)."""
    out, fence = [], False
    for ln in text.splitlines():
        if ln.lstrip().startswith("```"):
            fence = not fence
            out.append("")
        else:
            out.append("" if fence else ln)
    return "\n".join(out)


def fence_open(raw):
    n = sum(1 for ln in raw.splitlines() if ln.lstrip().startswith("```"))
    return n % 2 == 1


def split(text, level):
    """[(heading, body)] for headings of exactly `level` hashes; fenced lines are never headings."""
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
        elif not COMMENT.sub("", got[n]).strip():
            out.append("FAIL %s: section: '%s' is empty" % (where, n))
    return got


def check_adr(text, path, out):
    base = os.path.basename(path)
    nm = re.match(r"^(\d{4})-[a-z0-9]+(-[a-z0-9]+)*\.md$", base)
    if not nm:
        out.append("FAIL %s: adr-name: file name is not NNNN-slug.md" % path)
    got = need_sections(text, 2, ADR_SECTIONS, path, out)
    m = re.search(r"^Status:[ \t]*(.*?)\s*$", text, re.M)
    st = m.group(1) if m else None
    if st not in STATUS:
        out.append("FAIL %s: adr-status: %r is not exactly one of %s" % (path, st, "|".join(sorted(STATUS))))
    for key in ("Superseded by", "Supersedes"):
        for v in re.findall(r"^%s:[ \t]*(.*?)\s*$" % key, text, re.M):
            if not re.fullmatch(r"ADR-\d{4}", v):
                out.append("FAIL %s: adr-supersede: '%s: %s' is not ADR-NNNN" % (path, key, v))
            elif nm and v == "ADR-" + nm.group(1):
                out.append("FAIL %s: adr-supersede: '%s' points at the record itself" % (path, key))
    if st == "superseded" and not re.search(r"^Superseded by:[ \t]*ADR-\d{4}\s*$", text, re.M):
        out.append("FAIL %s: adr-supersede: status superseded without 'Superseded by: ADR-NNNN'" % path)
    lm = re.search(r"^Reversal level:[ \t]*R([0-4])\b[ \t]*(.*?)\s*$", text, re.M)
    if not lm or len(lm.group(2).split()) < 2:
        out.append("FAIL %s: adr-level: no 'Reversal level: R0..R4 <estimate>' header line (R0 flag .. R4 data migration)" % path)
    if "Options considered" in got:
        body = COMMENT.sub("", got["Options considered"])
        bullets = re.findall(r"^[-*]\s+(.*)$", body, re.M)
        if len(bullets) < 2:
            out.append("FAIL %s: adr-options: fewer than two options" % path)
        for b in bullets:
            if not re.search(r"rejected because\s+\S", b, re.I):
                out.append("FAIL %s: adr-options: option without 'rejected because <reason>': %s" % (path, b[:50]))
            if not re.search(r"\breversal R[0-4]\b", b):
                out.append("FAIL %s: adr-level: option without '(reversal R0..R4)': %s" % (path, b[:50]))
    if "Reversal trigger" in got:
        raw_t = COMMENT.sub("", got["Reversal trigger"]).strip()
        t = re.sub(r"[^a-z0-9/<> ]", "", raw_t.lower()).strip()
        if raw_t and (not t or (EMPTY_WORDS.match(t) and not CONDITION.search(t))):
            out.append("FAIL %s: adr-reversal: the reversal trigger names no condition: '%s'" % (path, raw_t[:40]))


def check_doc(kind, path, out):
    try:
        with open(path, encoding="utf-8") as f:
            raw = f.read()
    except OSError as e:
        out.append("FAIL %s: unreadable: %s" % (path, e))
        return
    text = unfence(raw)
    if fence_open(raw):
        out.append("FAIL %s: fence-open: a ``` fence is never closed" % path)
    for m in PLACEHOLDER.finditer(text):
        ln = text.count("\n", 0, m.start()) + 1
        out.append("FAIL %s:%d: placeholder: unfilled '%s'" % (path, ln, m.group(0).strip()[:60]))
    if kind == "adr":
        check_adr(text, path, out)
    elif kind == "pr":
        need_sections(raw, 2, PR_SECTIONS, path, out)
    elif kind == "runbook":
        entries = split(raw, 2)
        if not entries:
            out.append("FAIL %s: section: no level-two alert entry" % path)
        for h, body in entries:
            need_sections("## %s\n%s" % (h, body), 3, RB_SECTIONS, "%s [%s]" % (path, h), out)


def headings_slugs(path):
    """(set of level-two heading slugs, [duplicate slugs])."""
    with open(path, encoding="utf-8") as f:
        txt = f.read()
    sl = [slug(m.group(1)) for m in re.finditer(r"^##\s+(.*?)\s*$", unfence(txt), re.M)]
    return set(sl), sorted({x for x in sl if sl.count(x) > 1})


def check_alerts(rules, runbook, out):
    cache = {}
    for rp in rules:
        try:
            with open(rp, encoding="utf-8") as f:
                lines = f.read().splitlines()
        except OSError as e:
            out.append("FAIL %s: unreadable: %s" % (rp, e))
            continue
        rb = runbook or os.path.join(os.path.dirname(os.path.abspath(rp)), "..", "RUNBOOK.md")
        if rb not in cache:
            try:
                cache[rb], dups = headings_slugs(rb)
                for d in dups:
                    out.append("FAIL %s: alert-link: duplicate level-two heading '%s' (anchor is ambiguous)" % (rb, d))
            except OSError as e:
                cache[rb] = None
                out.append("FAIL %s: unreadable runbook: %s" % (rb, e))
        anchors = cache[rb]
        n_alert = 0
        for i, ln in enumerate(lines):
            if re.match(r"^\s*-\s*\{", ln) and re.search(r"\b(alert|record)\s*:", ln):
                out.append("FAIL %s:%d: alert-link: flow-style rule not understood" % (rp, i + 1))
            elif re.match(r"^\s+alert:\s", ln):
                out.append("FAIL %s:%d: alert-link: 'alert:' is not the first key of its rule" % (rp, i + 1))
        for i, ln in enumerate(lines):
            m = re.match(r"^(\s*)-\s+alert:\s*(\S.*?)\s*$", ln)
            if not m:
                continue
            n_alert += 1
            ind, name = len(m.group(1)), m.group(2).strip("\"'")
            j = i + 1
            while j < len(lines) and not (re.match(r"^(\s*)-\s", lines[j]) and len(re.match(r"^(\s*)", lines[j]).group(1)) <= ind):
                j += 1
            link, ai, ci = None, None, None
            for b in lines[i + 1:j]:
                if not b.strip():
                    continue
                bi = len(b) - len(b.lstrip())
                if ai is not None and bi <= ai:
                    ai = ci = None
                if re.match(r"^\s*annotations:\s*$", b):
                    ai, ci = bi, None
                    continue
                if ai is None:
                    continue
                if ci is None:
                    ci = bi
                k = re.match(r"^\s*(runbook|runbook_url|runbook_anchor):\s*[\"']?([^\"'\s]+)[\"']?\s*$", b)
                if k and bi == ci:
                    link = (k.group(1), k.group(2))
            if not link:
                out.append("FAIL %s:%d: alert-link: %s has no runbook annotation" % (rp, i + 1, name))
                continue
            key, val = link
            f_, _, a = val.partition("#")
            if "://" in val:
                out.append("FAIL %s:%d: alert-link: %s -> %s external link not checkable" % (rp, i + 1, name, val))
                continue
            if key == "runbook_anchor":
                f_, a = os.path.basename(rb), val
            ok = anchors is not None and os.path.basename(f_) == os.path.basename(rb) and a.lower() in anchors
            if anchors is not None and not ok:
                out.append("FAIL %s:%d: alert-link: %s -> %s does not resolve in %s" % (rp, i + 1, name, val, os.path.basename(rb)))
        if n_alert == 0 and not any("flow-style" in o and rp in o for o in out):
            out.append("FAIL %s: alert-link: no alert rule found" % rp)


def main(argv):
    if len(argv) < 2 or argv[0] not in ("adr", "pr", "runbook", "alerts"):
        print("usage: doc-template-check.py adr|pr|runbook FILE... | alerts RULES... [--runbook FILE]", file=sys.stderr)
        return 2
    kind, rest, out = argv[0], argv[1:], []
    rb = None
    if kind == "alerts" and "--runbook" in rest:
        j = rest.index("--runbook")
        if j + 1 >= len(rest):
            print("--runbook needs a file", file=sys.stderr)
            return 2
        rb = rest[j + 1]
        rest = rest[:j] + rest[j + 2:]
    files = rest
    if not files:
        print("usage: no input file given", file=sys.stderr)
        return 2
    if kind == "alerts":
        check_alerts(files, rb, out)
    else:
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
