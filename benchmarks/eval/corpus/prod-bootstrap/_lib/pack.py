#!/usr/bin/env python3
"""pack.py <overlay-dir> <summary-file> <questions-file>: print the answer document a
correct run returns, built from a committed reference tree (never copied into a workdir)."""
import json, os, sys

root, summary, questions = sys.argv[1:4]
files = {}
if os.path.isdir(root):
    for d, _, fs in os.walk(root):
        for f in fs:
            full = os.path.join(d, f)
            files[os.path.relpath(full, root)] = open(full, encoding="utf-8").read()
qs = [l.strip() for l in open(questions, encoding="utf-8") if l.strip()] if os.path.isfile(questions) else []
print(json.dumps({"files": files, "summary": open(summary, encoding="utf-8").read().strip(), "questions": qs}, sort_keys=True))
