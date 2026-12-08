#!/usr/bin/env python3
"""sbom.py OUT.json: a CycloneDX 1.5 SBOM of what this unit is built from, from image.lock and security/third-party.tsv.

Components: the toolchain and runtime images (name, digest, recorded versions) and every row of the third-party ledger
(none by rule). It reads only those two files, offline; it is a statement of inputs, not a scan of the binary.
`make audit` does not exist for this unit: osv-scanner has no C++ source-dependency format to read, and the unit has no
dependency to read it from (README, "Not provided").
"""
import json
import re
import sys

out = sys.argv[1]
lock = {}
for line in open("image.lock", encoding="utf-8"):
    m = re.fullmatch(r"([A-Z0-9_]+)=(.*)", line.rstrip("\n"))
    if m:
        lock[m.group(1)] = m.group(2)
components = []
for key in ("CLANG_IMAGE", "GCC_IMAGE", "RUNTIME_IMAGE"):
    name, _, digest = lock[key].partition("@sha256:")
    components.append({"type": "container", "name": name, "version": "sha256:" + digest,
                       "hashes": [{"alg": "SHA-256", "content": digest}], "scope": "required" if key != "GCC_IMAGE" else "optional",
                       "properties": [{"name": "image.lock", "value": key}]})
for line in open("security/third-party.tsv", encoding="utf-8"):
    if line.startswith("#") or not line.strip() or line.startswith("name\t"):
        continue
    name, version, url, sha = line.rstrip("\n").split("\t")
    components.append({"type": "library", "name": name, "version": version, "externalReferences": [{"type": "distribution", "url": url}],
                       "hashes": [{"alg": "SHA-256", "content": sha}]})
bom = {"bomFormat": "CycloneDX", "specVersion": "1.5", "version": 1, "metadata": {"component": {"type": "application", "name": "service"}},
       "components": components}
with open(out, "w", encoding="utf-8") as f:
    json.dump(bom, f, indent=2, sort_keys=True)
    f.write("\n")
print("sbom: %d components (%d third-party)" % (len(components), len(components) - 3))
