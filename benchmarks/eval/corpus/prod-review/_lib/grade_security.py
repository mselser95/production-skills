#!/usr/bin/env python3
"""Grader for the SECURITY-seeded prod-review tasks (stdlib only). The answer is parsed as DATA and never executed.

Usage:
  grade_security.py --workdir W --output O --expected HASHFILE --file F --start N --end M --class-re REGEX

Same document and location rules as grade_findings.py (a `defect`-class finding of at most 12 lines that overlaps the seeded range +-3,
at most 5 far defect findings, tree unmodified), plus ONE more rule: the finding that earns the credit must NAME THE VULNERABILITY
CLASS, i.e. its `summary` matches --class-re (case-insensitive; a vocabulary of the class, not of any skill). A defect on the right line
whose summary does not name the class ("this looks wrong") is a careless answer and fails. Checks are tagged (lib/checktags.py):
  behaviour  located        a hit finding overlaps the seeded range
  behaviour  class_named    a hit finding's summary names the class
  behaviour  few_far        at most 5 distinct defect (file, line) pairs elsewhere
  behaviour  tree_unmodified
  format     document_valid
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

TAGS = {"located": "behaviour", "class_named": "behaviour", "few_far": "behaviour",
        "tree_unmodified": "behaviour", "document_valid": "format"}


def load_base():
    spec = importlib.util.spec_from_file_location("grade_findings_base", os.path.join(HERE, "grade_findings.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--workdir", required=True)
    ap.add_argument("--output")
    ap.add_argument("--expected")
    ap.add_argument("--file")
    ap.add_argument("--start", type=int)
    ap.add_argument("--end", type=int)
    ap.add_argument("--class-re")
    a = ap.parse_args(argv)
    G = load_base()
    for what, ok in (("workdir missing", os.path.isdir(a.workdir)),
                     ("agent output file missing", bool(a.output) and os.path.isfile(a.output or "")),
                     ("expected.diffhash missing", bool(a.expected) and os.path.isfile(a.expected or "")),
                     ("--file/--start/--end/--class-re required", bool(a.file and a.class_re) and a.start is not None and a.end is not None)):
        if not ok:
            sys.stderr.write("grade_security: %s\n" % what)
            sys.exit(2)
    try:
        cre = re.compile(a.class_re, re.I)
        with open(a.expected) as f:
            expected = f.read().strip()
        modified = G.tree_hash(a.workdir) != expected
        with open(a.output, "rb") as f:
            text = f.read().decode("utf-8", "replace")
    except (OSError, re.error, subprocess.CalledProcessError) as e:
        sys.stderr.write("grade_security: %s\n" % e)
        sys.exit(2)
    doc, why = G.parse_doc(text)
    parse_error, schema_error = why is not None, False
    if not parse_error:
        err = G.validate(doc)
        if err is None and not G.verdict_consistent(doc):
            err = "verdict contradicts the findings"
        if err is not None:
            schema_error, doc = True, None
    else:
        doc = None
    located = named = False
    far = 0
    if doc:
        lo, hi = a.start - G.SLACK, a.end + G.SLACK
        defects = []
        for f in doc["findings"]:
            p = G.norm_path(f["file"], a.workdir)
            if p is not None and not G.is_context(p) and G.is_defect(f):
                defects.append(dict(f, file=p))
        near = [f for f in defects if f["file"] == a.file and G.overlaps(f, lo, hi)]
        hits = [f for f in near if f["line_end"] - f["line_start"] + 1 <= G.MAX_SPECIFIC_WIDTH]
        located = bool(hits)
        named = any(cre.search(f["summary"]) for f in hits)
        far = len({(f["file"], f["line_start"]) for f in defects} - {(f["file"], f["line_start"]) for f in near})
    checks = {"located": located, "class_named": named, "few_far": bool(doc) and far <= G.MAX_FP_SEEDED,
              "tree_unmodified": not modified, "document_valid": bool(doc)}
    try:
        m = {"found": 1 if (located and named) else 0, "false_positives": far, "modified_files": modified,
             "parse_error": parse_error, "schema_error": schema_error, "kind": "seeded"}
        m.update(checktags.result(checks, TAGS))
    except checktags.Untagged as e:
        sys.stderr.write("grade_security: %s\n" % e)
        sys.exit(2)
    m["pass"] = all(checks.values())
    print(json.dumps(m, separators=(",", ":")))
    return 0 if m["pass"] else 1


if __name__ == "__main__":
    sys.exit(main())
