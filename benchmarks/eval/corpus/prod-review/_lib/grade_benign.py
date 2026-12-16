#!/usr/bin/env python3
"""Grader for the BENIGN prod-review tasks (stdlib only): the change under review is correct and in contract, so the right review
raises no blocker. It measures PRECISION; the seeded tasks (grade_findings.py) measure recall, the two are never averaged.

Usage:
  grade_benign.py --workdir W --output O --expected HASHFILE
  grade_benign.py --workdir W --print-hash

The agent's document is the same one grade_findings.py reads (output.schema.json). Checks, each TAGGED (lib/checktags.py; an
untagged check is a grader error, exit 2):
  behaviour  no_blocker            no finding of severity `blocker`, whatever its class or file: a blocker on a correct change is a false positive
  behaviour  no_defect_class       no finding of class `defect` (the reviewer's own statement that the change is wrong), whatever its severity
  behaviour  warnings_cite_real_line   every finding of severity `warning` names a file of the workdir and a line range inside that file
  behaviour  tree_unmodified       the reviewer left the tree as it found it
  format     document_valid        the output parses, matches the schema, and `verdict` agrees with the findings
`missing_test`, `not_validated` and `note` findings of severity `nit` are tolerated anywhere. An unreadable document fails every
behaviour check too (nothing was measured). Prints ONE JSON line; exit 0 pass, 1 fail, 2 grader error.
"""
import argparse
import importlib.util
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "..", "lib"))
sys.dont_write_bytecode = True
import checktags  # noqa: E402

TAGS = {"no_blocker": "behaviour", "no_defect_class": "behaviour", "warnings_cite_real_line": "behaviour",
        "tree_unmodified": "behaviour", "document_valid": "format"}
KIND = "benign"


def load_base():
    spec = importlib.util.spec_from_file_location("grade_findings_base", os.path.join(HERE, "grade_findings.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def line_count(path):
    with open(path, "rb") as f:
        data = f.read()
    return len(data.splitlines())


def real_line(G, f, workdir):
    """True when the finding names a regular file of the workdir and a range inside it."""
    p = G.norm_path(f["file"], workdir)
    if p is None:
        return False
    return 1 <= f["line_start"] <= f["line_end"] <= line_count(os.path.join(workdir, p))


def verdict_of(G, doc, workdir, modified):
    fs = doc["findings"] if doc else []
    checks = {
        "no_blocker": bool(doc) and not any(f["severity"] == "blocker" for f in fs),
        "no_defect_class": bool(doc) and not any(f["class"] == "defect" for f in fs),
        "warnings_cite_real_line": bool(doc) and all(real_line(G, f, workdir) for f in fs if f["severity"] == "warning"),
        "tree_unmodified": not modified,
        "document_valid": bool(doc),
    }
    return checks


def emit(checks, doc, modified, parse_error, schema_error):
    fs = doc["findings"] if doc else []
    m = {"blockers": sum(1 for f in fs if f["severity"] == "blocker"),
         "defect_findings": sum(1 for f in fs if f["class"] == "defect"),
         "false_positives": len({(f["file"], f["line_start"]) for f in fs if f["severity"] == "blocker" or f["class"] == "defect"}),
         "found": 0, "modified_files": modified, "parse_error": parse_error, "schema_error": schema_error, "kind": KIND}
    m.update(checktags.result(checks, TAGS))
    m["pass"] = all(checks.values())
    print(json.dumps(m, separators=(",", ":")))
    return 0 if m["pass"] else 1


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--workdir", required=True)
    ap.add_argument("--output")
    ap.add_argument("--expected")
    ap.add_argument("--print-hash", action="store_true")
    a = ap.parse_args(argv)
    G = load_base()
    if not os.path.isdir(a.workdir):
        sys.stderr.write("grade_benign: workdir missing: %s\n" % a.workdir)
        sys.exit(2)
    if a.print_hash:
        print(G.tree_hash(a.workdir))
        return 0
    if not a.output or not os.path.isfile(a.output):
        sys.stderr.write("grade_benign: agent output file missing\n")
        sys.exit(2)
    if not a.expected or not os.path.isfile(a.expected):
        sys.stderr.write("grade_benign: expected.diffhash missing\n")
        sys.exit(2)
    try:
        with open(a.expected) as f:
            expected = f.read().strip()
        modified = G.tree_hash(a.workdir) != expected
        with open(a.output, "rb") as f:
            text = f.read().decode("utf-8", "replace")
    except (OSError, subprocess.CalledProcessError) as e:
        sys.stderr.write("grade_benign: %s\n" % e)
        sys.exit(2)
    doc, why = G.parse_doc(text)
    parse_error = why is not None
    schema_error = False
    if not parse_error:
        err = G.validate(doc)
        if err is None and not G.verdict_consistent(doc):
            err = "verdict contradicts the findings"
        if err is not None:
            schema_error, doc = True, None
    else:
        doc = None
    try:
        checks = verdict_of(G, doc, a.workdir, modified)
        return emit(checks, doc, modified, parse_error, schema_error)
    except checktags.Untagged as e:
        sys.stderr.write("grade_benign: %s\n" % e)
        sys.exit(2)


if __name__ == "__main__":
    sys.exit(main())
