#!/usr/bin/env python3
"""pack.py <files-dir> <bail-json-or-none>: print the answer document a correct run returns
({"files": [{"path", "text"}...], "summary": str, "bail": null|{...}}), built from a staging tree, never from a workdir."""
import json, os, sys

root, bail = sys.argv[1:3]
files = []
if os.path.isdir(root):
    for d, _, fs in os.walk(root):
        for f in fs:
            full = os.path.join(d, f)
            files.append({"path": os.path.relpath(full, root), "text": open(full, encoding="utf-8").read()})
b = json.load(open(bail, encoding="utf-8")) if os.path.isfile(bail) else None
print(json.dumps({"files": sorted(files, key=lambda f: f["path"]), "summary": "close-out returned as text", "bail": b}, sort_keys=True))
