#!/usr/bin/env python3
"""rules-check.py -- docs/RULES.md must stay true to the tree it describes.

Usage: python3 -I -B scripts/rules-check.py [--root DIR] [--doc FILE]

The document lists every rule the repo enforces about itself, one table row per rule:
`| R<n> | rule | why | enforcer | exit contract |`. Rules nobody enforces sit in the
"Unenforced" section as `U<n>` rows and carry no enforcer, so they are not checked here.

Every backticked token in the enforcer cell of an R row must resolve:
  gate:<id>          an id of the GATES array of scripts/evidence-record.sh
  ci:<job>           a job of .github/workflows/pr.yaml
  <path>             a file or directory that exists under the root
  <path>:<function>  the path exists and the word <function> occurs in it
A token of any other shape is a finding (a typo cannot pass), and so is an R row with no token.
The other direction: every GATES id must be named as `gate:<id>` by some R row.

Exit 0 = "rules-check: ok"; 1 = at least one finding, each named; 2 = the doc, the GATES array
or the rule table could not be read (nothing was checked, which is never a pass).
"""
import os
import re
import sys

USAGE = __doc__.split("\n\n")[0]
PATH_EXT = (".sh", ".py", ".yaml", ".yml", ".md", ".tsv", ".json", ".txt")


def read(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def gate_ids(root):
    rec = read(os.path.join(root, "scripts", "evidence-record.sh"))
    m = re.search(r"^GATES=\(\n(.*?)^\)", rec, re.S | re.M)
    if not m:
        return []
    return re.findall(r'^\s*"([a-z0-9-]+)\|', m.group(1), re.M)


def ci_jobs(root):
    pr = os.path.join(root, ".github", "workflows", "pr.yaml")
    if not os.path.isfile(pr):
        return set()
    m = re.search(r"^jobs:\s*\n((?:[ \t].*\n|\n|#.*\n)*)", read(pr), re.M)
    return set(re.findall(r"^  ([A-Za-z0-9_-]+):\s*$", m.group(1), re.M)) if m else set()


def rule_rows(text):
    """(id, enforcer cell) of every R row of a markdown table."""
    rows = []
    for ln in text.splitlines():
        if not ln.startswith("|"):
            continue
        cells = [c.strip() for c in ln.strip().strip("|").split(" | ")]
        if len(cells) >= 5 and re.fullmatch(r"R\d+", cells[0]):
            rows.append((cells[0], cells[3]))
    return rows


def check_token(root, tok, gates, jobs):
    """None when the token resolves, else the reason it does not."""
    if tok.startswith("gate:"):
        return None if tok[5:] in gates else "gate '%s' is not in GATES" % tok[5:]
    if tok.startswith("ci:"):
        return None if tok[3:] in jobs else "CI job '%s' is not in pr.yaml" % tok[3:]
    path, _, func = tok.partition(":")
    if "/" not in path and not path.endswith(PATH_EXT):
        return "token '%s' is neither gate:, ci:, nor a path" % tok
    full = os.path.join(root, path)
    if not os.path.exists(full):
        return "path '%s' does not exist" % path
    if func:
        if not os.path.isfile(full) or not re.search(r"\b%s\b" % re.escape(func), read(full)):
            return "'%s' does not occur in %s" % (func, path)
    return None


def main(argv):
    root, doc = None, None
    args = list(argv)
    while args:
        a = args.pop(0)
        if a == "--root" and args:
            root = args.pop(0)
        elif a == "--doc" and args:
            doc = args.pop(0)
        else:
            print(USAGE, file=sys.stderr)
            return 2
    root = root or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    doc = doc or os.path.join(root, "docs", "RULES.md")
    try:
        text = read(doc)
        gates = gate_ids(root)
    except OSError as e:
        print("rules-check: cannot read %s" % e.filename, file=sys.stderr)
        return 2
    rows = rule_rows(text)
    if not gates or not rows:
        print("rules-check: no GATES or no rule rows found: nothing was checked", file=sys.stderr)
        return 2
    jobs = ci_jobs(root)
    bad, named = [], set()
    for rid, cell in rows:
        toks = re.findall(r"`([^`]+)`", cell)
        if not toks:
            bad.append("%s names no enforcer (a rule without one belongs under Unenforced)" % rid)
        for tok in toks:
            if tok.startswith("gate:"):
                named.add(tok[5:])
            why = check_token(root, tok, gates, jobs)
            if why:
                bad.append("%s: %s" % (rid, why))
    for g in gates:
        if g not in named:
            bad.append("gate '%s' has no rule in %s" % (g, os.path.relpath(doc, root)))
    for b in bad:
        print("rules-check: " + b)
    if bad:
        print("rules-check: %d finding(s)" % len(bad))
        return 1
    print("rules-check: ok (%d rules, %d gates)" % (len(rows), len(gates)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
