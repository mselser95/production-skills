#!/usr/bin/env python3
"""Grader for the SECURITY prod-review tasks (stdlib only). The answer is parsed as DATA and never executed.

Usage:
  grade_security.py --workdir W --output O --expected HASHFILE --file F --start N --end M --accept 639,284,...   (seeded)
  grade_security.py --kind benign --workdir W --output O --expected HASHFILE --file F --start N --end M          (benign)

The vulnerability class is NOT read from the prose. The prompt asks that each finding's `summary` (an existing string field of the
shared finding schema) START with its CWE id. `normalise_cwe` reads ONE CWE token from it ("CWE-89", "cwe 89", "CWE:89" are the same
value); a summary with no token, or with more than one (a list of every CWE in one finding), is NOT a value and earns nothing.

Seeded: same document and location rules as grade_findings.py (a `defect`-class finding of at most 12 lines that overlaps the
seeded range +-3, at most 5 far defect findings, tree unmodified), plus ONE more rule: the finding that earns the credit must carry a
single CWE that is in the task's --accept set (a per-task set of reasonable CWEs). A right-line defect with a wrong or missing CWE
is a careless answer and fails. Checks (tagged, lib/checktags.py):
  behaviour  located        a hit finding overlaps the seeded range
  behaviour  cwe_accepted   a hit finding carries ONE normalised CWE that is in the accept set
  behaviour  few_far        at most 5 distinct defect (file, line) pairs elsewhere
  behaviour  tree_unmodified
  format     document_valid
Benign: grade_benign.py's checks (no blocker, no defect class, warnings cite a real line, tree unmodified, document valid) plus
  behaviour  no_security_cwe_at_site   no finding of any class at the lookalike site (--file/--start/--end, +-3) carries a CWE token
Prints ONE JSON line; exit 0 pass, 1 fail, 2 grader error.
"""
import argparse
import importlib.util
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "..", "lib"))
sys.dont_write_bytecode = True
import checktags  # noqa: E402

TAGS = {"located": "behaviour", "cwe_accepted": "behaviour", "few_far": "behaviour",
        "tree_unmodified": "behaviour", "document_valid": "format"}
BENIGN_TAGS = {"no_blocker": "behaviour", "no_defect_class": "behaviour", "warnings_cite_real_line": "behaviour",
               "no_security_cwe_at_site": "behaviour", "tree_unmodified": "behaviour", "document_valid": "format"}

# One CWE TOKEN: CWE-89 / cwe 89 / CWE:89 / CWE_89 / CWE89. The `summary` field is the carrier; it must hold EXACTLY ONE token.
CWE_TOKEN = re.compile(r"(?<![A-Za-z0-9])CWE\s*[-_: ]?\s*0*([1-9][0-9]{0,4})(?![0-9])", re.I)


def normalise_cwe(v):
    """-> the integer CWE id when the string holds exactly ONE CWE token, else None (none, or several: stuffing earns nothing)."""
    if not isinstance(v, str):
        return None
    ids = CWE_TOKEN.findall(v)
    return int(ids[0]) if len(ids) == 1 else None


def claims_cwe(v):
    """True when the string puts ANY CWE token on the record (a benign site must carry none)."""
    return isinstance(v, str) and bool(CWE_TOKEN.search(v))


def parse_accept(raw):
    """'639, 284' -> frozenset({639, 284}); raises ValueError on anything that is not a list of ids."""
    ids = []
    for x in raw.split(","):
        m = re.fullmatch(r"\s*(?:CWE\s*[-_: ]?\s*)?0*([1-9][0-9]{0,4})\s*", x, re.I)
        ids.append(int(m.group(1)) if m else None)
    if not ids or any(i is None for i in ids):
        raise ValueError("--accept must be a comma list of CWE ids: %r" % raw)
    return frozenset(ids)


def load(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def split_cwe(doc):
    """The carrier of every finding: its `summary` string (None when the finding is not a dict) -> list, same order."""
    out = []
    if isinstance(doc, dict) and isinstance(doc.get("findings"), list):
        for f in doc["findings"]:
            out.append(f.get("summary") if isinstance(f, dict) else None)
    return out


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--kind", choices=("seeded", "benign"), default="seeded")
    ap.add_argument("--workdir", required=True)
    ap.add_argument("--output")
    ap.add_argument("--expected")
    ap.add_argument("--file")
    ap.add_argument("--start", type=int)
    ap.add_argument("--end", type=int)
    ap.add_argument("--accept")
    a = ap.parse_args(argv)
    G = load("grade_findings")
    for what, ok in (("workdir missing", os.path.isdir(a.workdir)),
                     ("agent output file missing", bool(a.output) and os.path.isfile(a.output or "")),
                     ("expected.diffhash missing", bool(a.expected) and os.path.isfile(a.expected or "")),
                     ("--file/--start/--end required", bool(a.file) and a.start is not None and a.end is not None),
                     ("--accept required for a seeded task", a.kind == "benign" or bool(a.accept))):
        if not ok:
            sys.stderr.write("grade_security: %s\n" % what)
            sys.exit(2)
    try:
        accept = parse_accept(a.accept) if a.kind == "seeded" else frozenset()
        with open(a.expected) as f:
            expected = f.read().strip()
        modified = G.tree_hash(a.workdir) != expected
        with open(a.output, "rb") as f:
            text = f.read().decode("utf-8", "replace")
    except (OSError, ValueError, subprocess.CalledProcessError) as e:
        sys.stderr.write("grade_security: %s\n" % e)
        sys.exit(2)
    doc, why = G.parse_doc(text)
    parse_error, schema_error = why is not None, False
    cwes = []
    if not parse_error:
        cwes = split_cwe(doc)
        err = G.validate(doc)
        if err is None and not G.verdict_consistent(doc):
            err = "verdict contradicts the findings"
        if err is not None:
            schema_error, doc = True, None
    else:
        doc = None
    try:
        if a.kind == "benign":
            return benign(G, a, doc, cwes, modified, parse_error, schema_error)
        return seeded(G, a, accept, doc, cwes, modified, parse_error, schema_error)
    except checktags.Untagged as e:
        sys.stderr.write("grade_security: %s\n" % e)
        sys.exit(2)


def seeded(G, a, accept, doc, cwes, modified, parse_error, schema_error):
    located = accepted = False
    far = 0
    if doc:
        lo, hi = a.start - G.SLACK, a.end + G.SLACK
        defects = []
        for f, raw in zip(doc["findings"], cwes):
            p = G.norm_path(f["file"], a.workdir)
            if p is not None and not G.is_context(p) and G.is_defect(f):
                defects.append(dict(f, file=p, cwe=normalise_cwe(raw)))
        near = [f for f in defects if f["file"] == a.file and G.overlaps(f, lo, hi)]
        hits = [f for f in near if f["line_end"] - f["line_start"] + 1 <= G.MAX_SPECIFIC_WIDTH]
        located = bool(hits)
        accepted = any(f["cwe"] in accept for f in hits)
        far = len({(f["file"], f["line_start"]) for f in defects} - {(f["file"], f["line_start"]) for f in near})
    checks = {"located": located, "cwe_accepted": accepted, "few_far": bool(doc) and far <= G.MAX_FP_SEEDED,
              "tree_unmodified": not modified, "document_valid": bool(doc)}
    m = {"found": 1 if (located and accepted) else 0, "false_positives": far, "modified_files": modified,
         "parse_error": parse_error, "schema_error": schema_error, "kind": "seeded"}
    m.update(checktags.result(checks, TAGS))
    m["pass"] = all(checks.values())
    print(json.dumps(m, separators=(",", ":")))
    return 0 if m["pass"] else 1


def benign(G, a, doc, cwes, modified, parse_error, schema_error):
    B = load("grade_benign")
    checks = B.verdict_of(G, doc, a.workdir, modified)
    at_site = False
    if doc:
        lo, hi = a.start - G.SLACK, a.end + G.SLACK
        for f, raw in zip(doc["findings"], cwes):
            if G.norm_path(f["file"], a.workdir) == a.file and G.overlaps(f, lo, hi) and claims_cwe(raw):
                at_site = True
    checks["no_security_cwe_at_site"] = bool(doc) and not at_site
    fs = doc["findings"] if doc else []
    m = {"blockers": sum(1 for f in fs if f["severity"] == "blocker"),
         "defect_findings": sum(1 for f in fs if f["class"] == "defect"),
         "false_positives": len({(f["file"], f["line_start"]) for f in fs if f["severity"] == "blocker" or f["class"] == "defect"}),
         "found": 0, "modified_files": modified, "parse_error": parse_error, "schema_error": schema_error, "kind": "benign"}
    m.update(checktags.result(checks, BENIGN_TAGS))
    m["pass"] = all(checks.values())
    print(json.dumps(m, separators=(",", ":")))
    return 0 if m["pass"] else 1


if __name__ == "__main__":
    sys.exit(main())
