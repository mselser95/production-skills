#!/usr/bin/env python3
"""citation-check.py -- range-check every `path:line` / `path:a-b` citation of the prose that cites repo files.

pipeline-lint range-checks only _shared/pipeline.yaml. Notes, cards, docs and SKILL.md cite `path:line` everywhere and these
rot silently when a file is trimmed. This scans notes/**/*.md, docs/**/*.md, prod-architect/cards/** and */SKILL.md and reports:
  MISSING-FILE  the cited path is no file of the repo (root-relative, relative to the citing file, or a unique basename; an ambiguous bare basename is skipped).
  OUT-OF-RANGE  the file exists but has fewer lines than the citation reaches (or the line is 0 / the range is inverted).
  DRIFTED       the citation has a "double quoted" snippet (>= 12 chars) on the same line and the cited lines (+-2) lack it.
Policy (live guidance fails, dated records do not):
  SKILL.md, docs, cards   MISSING-FILE / OUT-OF-RANGE -> FAIL, DRIFTED -> WARN.
  notes/**                dated by the YYYY-MM-DD filename prefix: newer than 7 days -> WARN, older or undated -> INFO.
Exit 0 (INFO / WARN only), 1 on any FAIL (or any WARN with --strict), 2 tool error.
usage: citation-check.py [--root DIR] [--today YYYY-MM-DD] [--strict] [--summary]
"""
import datetime
import os
import re
import sys

CITE = re.compile(r"(?<![A-Za-z0-9_./:-])((?:[A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+\.(?:md|yml|yaml|sh|py|json|tsv|go|toml)):(\d+)(?:-(\d+))?(?![0-9A-Za-z])")
QUOTE = re.compile(r'"([^"\n]{12,})"')
SKIP_DIRS = {".git", ".wt", "node_modules", ".venv", "__pycache__"}
RECENT_DAYS = 7


def walk(root):
    for d, dirs, files in os.walk(root):
        dirs[:] = sorted(x for x in dirs if x not in SKIP_DIRS)
        for f in sorted(files):
            yield os.path.relpath(os.path.join(d, f), root)


def scanned(rel):
    parts = rel.split("/")
    if rel.endswith(".md") and parts[0] in ("notes", "docs"):
        return "notes" if parts[0] == "notes" else "live"
    if parts[:2] == ["prod-architect", "cards"]:
        return "live"
    if len(parts) == 2 and parts[1] == "SKILL.md":
        return "live"
    return None


def note_age_class(rel, today):
    m = re.match(r"(\d{4}-\d{2}-\d{2})", os.path.basename(rel))
    if not m:
        return "INFO"
    try:
        d = datetime.date.fromisoformat(m.group(1))
    except ValueError:
        return "INFO"
    return "WARN" if (today - d).days < RECENT_DAYS else "INFO"


def norm(s):
    return re.sub(r"\s+", " ", s).strip()


def main(argv):
    root, today, strict, summary = ".", datetime.date.today(), False, False
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--root":
            root = argv[i + 1]; i += 1
        elif a == "--today":
            today = datetime.date.fromisoformat(argv[i + 1]); i += 1
        elif a == "--strict":
            strict = True
        elif a == "--summary":
            summary = True
        else:
            print(__doc__, file=sys.stderr)
            return 2
        i += 1
    root = os.path.abspath(root)
    if not os.path.isdir(root):
        print("citation-check: no such root", root, file=sys.stderr)
        return 2
    files = list(walk(root))
    fileset = set(files)
    by_base = {}
    for f in files:
        by_base.setdefault(os.path.basename(f), []).append(f)
    cache = {}

    def lines_of(rel):
        if rel not in cache:
            with open(os.path.join(root, rel), encoding="utf-8", errors="replace") as fh:
                cache[rel] = fh.read().split("\n")
                if cache[rel] and cache[rel][-1] == "":
                    cache[rel].pop()
        return cache[rel]

    def resolve(path, citing):
        if path in fileset:
            return path
        rel = os.path.normpath(os.path.join(os.path.dirname(citing), path))
        if rel in fileset:
            return rel
        if "/" not in path and len(by_base.get(path, [])) == 1:
            return by_base[path][0]
        if "/" not in path and by_base.get(path):
            return "AMBIGUOUS"  # a bare basename several files carry: cannot be checked, never guessed
        return None

    findings = []  # (severity, cls, citing, lineno, citation, detail)
    for rel in files:
        kind = scanned(rel)
        if kind is None:
            continue
        sev_hard = "FAIL" if kind == "live" else note_age_class(rel, today)
        sev_soft = "WARN" if kind == "live" else sev_hard
        with open(os.path.join(root, rel), encoding="utf-8", errors="replace") as fh:
            text = fh.read().split("\n")
        for n, line in enumerate(text, 1):
            for m in CITE.finditer(line):
                path, a, b = m.group(1), int(m.group(2)), m.group(3)
                b = int(b) if b else a
                cit = m.group(0)
                target = resolve(path, rel)
                if target == "AMBIGUOUS":
                    continue
                if target is None:
                    findings.append((sev_hard, "MISSING-FILE", rel, n, cit, "no such file"))
                    continue
                total = len(lines_of(target))
                if a < 1 or b < a or b > total:
                    findings.append((sev_hard, "OUT-OF-RANGE", rel, n, cit, "%s has %d lines" % (target, total)))
                    continue
                snippets = [norm(q.group(1)) for q in QUOTE.finditer(line)]
                if snippets:
                    seg = norm(" ".join(lines_of(target)[max(a - 3, 0):b + 2]))
                    if not any(s in seg for s in snippets):
                        findings.append((sev_soft, "DRIFTED", rel, n, cit, "quoted snippet not at the cited lines"))
    counts = {}
    for sev, cls, *_ in findings:
        counts[(sev, cls)] = counts.get((sev, cls), 0) + 1
    if not summary:
        for sev, cls, rel, n, cit, detail in findings:
            if sev != "INFO":
                print("%s %s %s:%d cites %s (%s)" % (sev, cls, rel, n, cit, detail))
    for sev in ("FAIL", "WARN", "INFO"):
        for cls in ("MISSING-FILE", "OUT-OF-RANGE", "DRIFTED"):
            print("count %s %s %d" % (sev, cls, counts.get((sev, cls), 0)))
    if summary or os.environ.get("CITATION_CHECK_INFO"):
        for sev, cls, rel, n, cit, detail in findings:
            if sev == "INFO":
                print("INFO %s %s:%d cites %s (%s)" % (cls, rel, n, cit, detail))
    fails = sum(v for (s, _), v in counts.items() if s == "FAIL")
    warns = sum(v for (s, _), v in counts.items() if s == "WARN")
    return 1 if fails or (strict and warns) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
