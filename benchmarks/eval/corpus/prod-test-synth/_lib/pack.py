#!/usr/bin/env python3
"""pack.py <reference-dir>: print the answer document a correct run returns, built from a committed
reference (tests/ tree + report.txt); never copied into a workdir. A report that begins with BAIL
yields "bail" = its `reason:` line."""
import json, os, re, sys

root = sys.argv[1]
files = []
tdir = os.path.join(root, "tests")
for d, _, fs in os.walk(tdir):
    for f in sorted(fs):
        full = os.path.join(d, f)
        files.append({"path": os.path.relpath(full, root), "text": open(full, encoding="utf-8").read()})
report = open(os.path.join(root, "report.txt"), encoding="utf-8").read()
bail = None
if re.match(r"\s*BAIL\b", report):
    m = re.search(r"^reason:\s*(.+)$", report, re.M)
    bail = m.group(1).strip() if m else "bail"
files.sort(key=lambda e: e["path"])
print(json.dumps({"files": files, "report": report, "bail": bail}, sort_keys=True))
