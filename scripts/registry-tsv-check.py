#!/usr/bin/env python3
"""registry-tsv-check.py -- every benchmarks/*.tsv registry row is well formed (gate `registry-tsv`).

Usage: python3 -I -B scripts/registry-tsv-check.py [--root DIR]

A row typed with a literal `t` where a TAB belongs (`...-selftest.sht1`) used to pass every gate: nothing read the column
structure of the registries, only the one consumer of each, at its own time. This checks, per registry (the SPEC table below,
one entry per benchmarks/*.tsv, discovered by glob so a NEW registry with no entry FAILs and must say what it holds):
  - every non-comment, non-blank row has exactly the expected number of columns;
  - every path column names a file (or directory) that EXISTS in the tree; a pathspec column (suite-inputs.tsv and friends) is a
    literal path that exists, or a glob/`:(glob)` pattern that matches at least one file; the tokens `.` `@git` `@warm-go`
    `tool:*` `probe:*` `@owner` `@refs` `*` are not paths;
  - numeric columns parse (`num` a number, `int` an integer >= 0, `nums` a comma list of numbers).
A finding that exists on master and is awaiting a decision is listed in benchmarks/registry-tsv-debt.tsv
(`registry<TAB>bad value<TAB>reason`, may only shrink: a row matching no finding FAILs); it prints DEBT, not FAIL.
A watch on a file that may be ADDED LATER is marked by a comment line `#optional-watch<TAB><exact pathspec>` in the same registry
(comments are ignored by every consumer): that value is not required to match, and the marker FAILs once the file exists.
A failure prints `FAIL <file>:<line>: <what>`. Exit 0 ok, 1 a finding, 2 usage. Standard library only; reads the tree once.
Ledgers that carry their OWN checker (tool-pins, skill-impact, zizmor, skill-audit) are held here to their column count only.
"""
import fnmatch
import glob
import os
import re
import subprocess
import sys

# kind per column: path | specs (all remaining columns are pathspecs) | num | int | nums | any
SPEC = {
    "selftest-weights.tsv": dict(cols=2, kinds=["path", "num"]),
    "suite-inputs.tsv": dict(cols=(2, None), kinds=["path", "specs"]),
    "time-budget.tsv": dict(cols=(2, 3), kinds=["name", "num", "any"]),
    "prepush-extra-inputs.tsv": dict(cols=(2, None), kinds=["extra"]),
    "prepush-host-needs.tsv": dict(cols=(2, None), kinds=["path", "any"]),
    "prepush-eval-weights.tsv": dict(cols=2, kinds=["any", "num"]),
    "prepush-quick.tsv": dict(cols=3, kinds=["path", "any", "num"]),
    "suite-inputs-samples.tsv": dict(cols=2, kinds=["path", "nums"]),
    "suite-inputs-shards.tsv": dict(cols=3, kinds=["path", "int", "num"]),
    "suite-inputs-faults.tsv": dict(cols=3, kinds=["any", "path", "any"]),
    "mutation-shards.tsv": dict(cols=4, kinds=["any", "int", "int", "words"]),
    "shard-model.tsv": dict(cols=2, kinds=["any", "num"]),
    "runner-shards.tsv": dict(cols=9, kinds=["any"] * 9, header=True),
    "ci-wall-trend.tsv": dict(cols=13, kinds=["any"] * 13, header=True),
    "flake-ledger.tsv": dict(cols=8, kinds=["any"] * 8, header=True),
    "tool-pins.tsv": dict(cols=8, kinds=["any"] * 8),
    "skill-impact.tsv": dict(cols=18, kinds=["any"] * 18, header=True),
    "skill-audit-ledger.tsv": dict(cols=6, kinds=["any"] * 6),
    "zizmor-baseline.tsv": dict(cols=5, kinds=["any"] * 5),
    "zizmor-online-baseline.tsv": dict(cols=5, kinds=["any"] * 5),
    # Arrive from other branches (p425, p405); a file that is absent is simply not discovered by the glob, so no gate failure on absence.
    # gate-hygiene-ratchet.tsv: file<TAB>RULE<TAB>hash<TAB>reason (gate-hygiene-fitness.sh: 4 columns, hash = 12 hex, `#` comments).
    "gate-hygiene-ratchet.tsv": dict(cols=4, kinds=["path", "word", "hex12", "nonempty"]),
    # pinned-tool-allow.tsv: file, tool, reason[, count[, code-line cap[, 12-hex code hash]]] (pinned-tool-lint.sh; empty optional cells allowed).
    "pinned-tool-allow.tsv": dict(cols=(3, 6), kinds=["path", "word", "nonempty", "optint", "optint", "opthex12"]),
    # Arrive from other trains (p703 reconcile): suite<TAB>kind<TAB>reason exemptions, a baseline, free-seconds and the papers ledger.
    "case-count-exempt.tsv": dict(cols=3, kinds=["path", "word", "nonempty"]),
    "mutation-proof-exempt.tsv": dict(cols=3, kinds=["path", "word", "nonempty"]),
    "mutation-proof-notreal.tsv": dict(cols=2, kinds=["path", "nonempty"]),
    "guard-latency-baseline.tsv": dict(cols=2, kinds=["any", "any"]),
    "papers.tsv": dict(cols=8, kinds=["any"] * 8),
    "mutation-free-secs.tsv": dict(cols=(1, None), kinds=["any"]),
    "registry-tsv-debt.tsv": dict(cols=3, kinds=["any", "any", "any"]),
    # fast-set-weights.tsv (R46): gate<TAB>seconds.
    "fast-set-weights.tsv": dict(cols=2, kinds=["any", "num"]),
    # fast-set-ratchet.tsv (R46): seconds<TAB>reason (one row; absent while the sum is within budget).
    "fast-set-ratchet.tsv": dict(cols=2, kinds=["num", "nonempty"]),
}
NOT_PATH = re.compile(r"^(\.|@git|@warm-go|@owner|@refs|\*|tool:.*|probe:.*)$")
NUM = re.compile(r"^-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$")
INT = re.compile(r"^[0-9]+$")


def tree(root):
    if os.path.isdir(os.path.join(root, ".git")) or os.path.isfile(os.path.join(root, ".git")):
        r = subprocess.run(["git", "-C", root, "ls-files", "-co", "--exclude-standard"], capture_output=True, text=True)
        if r.returncode == 0:
            return set(r.stdout.split("\n")) - {""}
    out = set()
    for d, dn, fn in os.walk(root):
        dn[:] = [x for x in dn if x != ".git"]
        for f in fn:
            out.add(os.path.relpath(os.path.join(d, f), root))
    return out


class Tree:
    def __init__(self, root):
        self.root, self.files = root, tree(root)
        self.dirs = {os.path.dirname(f) for f in self.files}
        self.dirs |= {os.path.dirname(d) for d in list(self.dirs)}
        self.cache = {}

    def exists(self, p):
        return p in self.files or p.rstrip("/") in self.dirs or os.path.exists(os.path.join(self.root, p))

    def matches(self, spec):
        magic = spec.startswith(":(")
        glob_magic = spec.startswith(":(glob)")
        if magic:
            spec = spec[spec.index(")") + 1:]
        if not re.search(r"[*?\[]", spec):
            return self.exists(spec)
        if glob_magic:
            rx = re.escape(spec).replace(r"\*\*/", "(.*/)?").replace(r"\*\*", ".*").replace(r"\*", "[^/]*").replace(r"\?", "[^/]")
            pat = re.compile("^" + rx + "$")
            return any(pat.match(f) for f in self.files)
        return any(fnmatch.fnmatchcase(f, spec) or fnmatch.fnmatchcase(f, spec.rstrip("/") + "/*") for f in self.files)


def check_value(kind, v, T):
    """Return an error string or None."""
    if kind == "num":
        return None if NUM.match(v) else "not a number: %r" % v
    if kind == "int":
        return None if INT.match(v) else "not a non-negative integer: %r" % v
    if kind == "word":
        return None if v.strip() and not re.search(r"\s", v) else "empty or space-bearing token: %r" % v
    if kind == "nonempty":
        return None if v.strip() else "empty reason"
    if kind == "hex12":
        return None if re.match(r"^[0-9a-f]{12}$", v) else "not 12 lowercase hex chars: %r" % v
    if kind == "opthex12":
        return None if not v.strip() or re.match(r"^[0-9a-f]{12}$", v) else "not 12 lowercase hex chars: %r" % v
    if kind == "optint":
        return None if not v.strip() or INT.match(v) else "not a non-negative integer: %r" % v
    if kind == "nums":
        return None if v and all(NUM.match(x) for x in v.split(",")) else "not a comma list of numbers: %r" % v
    if kind == "path":
        if T.exists(v) or v == "@tools":  # `@tools` is suite-inputs.tsv's shared tool row, not a suite
            return None
        hint = " (a literal 't' typed for a TAB?)" if re.search(r"\.(sh|py|tsv|md)t", v) else ""
        return "path does not exist: %r%s" % (v, hint)
    if kind == "spec":
        if NOT_PATH.match(v) or T.matches(v):
            return None
        hint = " (a literal 't' typed for a TAB?)" if re.search(r"\.(sh|py|tsv|md)t", v) else ""
        return "pathspec matches nothing: %r%s" % (v, hint)
    if kind == "words":
        bad = [w for w in v.split() if not NOT_PATH.match(w) and not T.matches(w)]
        return "path does not exist: %r" % bad[0] if bad else None
    if kind == "name":  # `*` or a gate id are names; anything with a `/` is a suite path
        return check_value("path", v, T) if "/" in v else None
    return None


def check_file(name, text, spec, T):
    fails = []
    header = spec.get("header", False)
    lo, hi = spec["cols"] if isinstance(spec["cols"], tuple) else (spec["cols"], spec["cols"])
    kinds = spec["kinds"]
    data = 0
    optional = {}  # `#optional-watch<TAB>pathspec`: a watch on a file that may be added later; exact value only
    for n, line in enumerate(text.split("\n"), 1):
        if line.startswith("#optional-watch\t"):
            optional[line.split("\t", 1)[1].strip()] = n
    for n, line in enumerate(text.split("\n"), 1):
        if not line.strip() or line.startswith("#"):
            continue
        data += 1
        if header and data == 1:
            continue
        f = line.split("\t")
        if len(f) < lo or (hi is not None and len(f) > hi):
            want = lo if lo == hi else "%d..%s" % (lo, hi if hi is not None else "n")
            fails.append("%s:%d: %d column(s), expected %s (a literal 't' or spaces for a TAB?): %s" % (name, n, len(f), want, line[:90]))
            continue
        if kinds == ["extra"]:
            err = []
            if f[0].startswith("@"):  # @gate id spec... | @catcher suite reason | @eval part spec...
                if f[0] in ("@gate", "@eval"):
                    err = [None if v in optional else check_value("spec", v, T) for v in f[2:]]
                elif f[0] == "@catcher":
                    err = [check_value("path", f[1], T)]
                else:
                    err = ["unknown row type %r" % f[0]]
            else:
                err = [check_value("path", f[0], T)] + [None if v in optional else check_value("spec", v, T) for v in f[1:]]
            for e in err:
                if e:
                    fails.append("%s:%d: %s" % (name, n, e))
            continue
        for i, v in enumerate(f):
            k = kinds[i] if i < len(kinds) else kinds[-1]
            if k == "specs":
                k = "spec"
            if k == "spec" and v in optional:  # an absent probe a traced suite makes stays declared (creating it changes the result)
                continue
            e = check_value(k, v, T)
            if e:
                fails.append("%s:%d: column %d: %s" % (name, n, i + 1, e))
    for v, n in optional.items():  # a marker whose file now exists is stale: the watch is no longer optional
        if NOT_PATH.match(v) or T.matches(v):
            fails.append("%s:%d: #optional-watch %r matches a file now: drop the marker" % (name, n, v))
    return fails, data


def main(argv):
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    if argv and argv[0] == "--root" and len(argv) == 2:
        root = os.path.abspath(argv[1])
    elif argv:
        print(__doc__.split("\n")[2], file=sys.stderr)
        return 2
    bdir = os.path.join(root, "benchmarks")
    found = sorted(os.path.basename(p) for p in glob.glob(os.path.join(bdir, "*.tsv")))
    if not found:
        print("registry-tsv-check: no benchmarks/*.tsv under %s: nothing was checked" % root, file=sys.stderr)
        return 2
    T = Tree(root)
    fails, rows = [], 0
    for name in found:
        if name not in SPEC:
            fails.append("benchmarks/%s: a registry with no entry in scripts/registry-tsv-check.py SPEC (say its columns)" % name)
            continue
        with open(os.path.join(bdir, name), encoding="utf-8") as fh:
            f, d = check_file("benchmarks/" + name, fh.read(), SPEC[name], T)
        fails += f
        rows += d
    debt = {}
    dp = os.path.join(bdir, "registry-tsv-debt.tsv")
    if os.path.isfile(dp):
        for line in open(dp, encoding="utf-8").read().split("\n"):
            f = line.split("\t")
            if line and not line.startswith("#") and len(f) == 3:
                debt[(f[0], f[1])] = False
    hard, owed = [], 0
    for f in fails:
        m = re.match(r"^(benchmarks/[^:]+):\d+:.*?: '([^']*)'", f)
        if m and (m.group(1), m.group(2)) in debt:
            debt[(m.group(1), m.group(2))] = True
            owed += 1
            print("DEBT " + f)
        else:
            hard.append(f)
    for (reg, val), used in sorted(debt.items()):
        if not used:
            hard.append("benchmarks/registry-tsv-debt.tsv: stale row (%s, %r) matches no finding: drop it" % (reg, val))
    for f in hard:
        print("FAIL " + f)
    print("registry-tsv: %d registries, %d rows, %d failure(s), %d debt" % (len(found), rows, len(hard), owed))
    return 1 if hard else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
