#!/usr/bin/env python3
"""mutation-parse-guard-check.py -- every selftest that prints MUTATION-RED carries a parse guard (rule R51, docs/RULES.md).

Usage: python3 -I -B scripts/mutation-parse-guard-check.py [--root DIR] [--baseline FILE]

HONEST SCOPE: this is a deliberately BLUNT PRESENCE check. For each tracked *selftest* script (.sh/.py) it finds the first
non-comment line that prints MUTATION-RED (echo/printf/print) and requires ANY non-comment line before it that mentions a parse
guard: `bash -n`, `py_compile`, `mutant_parses`, `gofmt -e`, `node --check`, `yaml.safe_load`. It does NOT prove the guard runs on the mutant, on
every mutant, or before the verdict; a guard on an unrelated file satisfies it. It only stops a file from having NO guard at all.
Baseline benchmarks/mutation-parse-guard-baseline.txt: one repo path per line (# comments), files that print MUTATION-RED with no
guard yet. It can only SHRINK:
  - a file without a guard that is not in the baseline        -> FAIL (new file: it must carry the guard);
  - a baseline file that now has a guard (or no longer prints MUTATION-RED, or is gone) -> FAIL stale entry, delete the row.
Exit 0 ok, 1 a finding, 2 cannot run. Standard library only; budget < 1 s.
"""
import os, re, subprocess, sys

ECHO = re.compile(r"MUTATION-RED")
PRINTS = re.compile(r"\b(echo|printf|print|say)\b")
GUARD = re.compile(r"bash -n\b|py_compile|mutant_parses|gofmt -e\b|yaml\.safe_load|node --check\b")


def files(root):
    try:
        out = subprocess.run(["git", "-C", root, "ls-files", "-z"], capture_output=True, check=True).stdout.decode()
        names = [n for n in out.split("\0") if n]
    except Exception:
        names = [os.path.relpath(os.path.join(d, f), root) for d, _, fs in os.walk(root) for f in fs]
    return sorted(n for n in names if re.search(r"selftest[^/]*\.(sh|py)$", n) and os.path.isfile(os.path.join(root, n)))


SRC = re.compile(r"^\s*(?:source|\.)\s+(.*)")
ASSIGN = re.compile(r"^\s*(?:export\s+|local\s+|readonly\s+)?(\w+)=")
MUT_CALL = re.compile(r"(?<![\w-])mut_make(?!\w|\s*\()")


def classify(path):
    """-> None (no MUTATION-RED echo) | True (guarded before the first echo) | False (unguarded)."""
    guarded = False
    libvars, sourced, called = set(), False, False
    with open(path, errors="replace") as fh:
        for line in fh:
            s = line.strip()
            if s.startswith("#"):
                continue
            # mut_make (scripts/tests/lib/mutant.sh) parses every mutant it writes: a call counts as a guard ONLY when the file
            # really sources that lib (a local function of the same name does not)
            am = ASSIGN.match(line)
            if am and "lib/mutant.sh" in line:
                libvars.add(am.group(1))
            sm = SRC.match(line)
            if sm and ("lib/mutant.sh" in sm.group(1) or any(re.search(r"\$\{?" + v + r"\b", sm.group(1)) for v in libvars)):
                sourced = True
            if sourced and MUT_CALL.search(line):
                called = True
            if ECHO.search(line) and PRINTS.search(line):
                guarded = guarded or called
                return guarded
            if GUARD.search(line):
                guarded = True
    return None


def main(argv):
    root, base = ".", None
    it = iter(argv)
    for a in it:
        if a == "--root": root = next(it, None)
        elif a == "--baseline": base = next(it, None)
        else:
            print(__doc__.split("\n\n")[1].strip(), file=sys.stderr); return 2
    if not root or not os.path.isdir(root):
        print("mutation-parse-guard-check: bad --root", file=sys.stderr); return 2
    base = base or os.path.join(root, "benchmarks", "mutation-parse-guard-baseline.txt")
    try:
        entries = [l.strip() for l in open(base) if l.strip() and not l.lstrip().startswith("#")]
    except OSError as e:
        print("mutation-parse-guard-check: cannot read baseline: %s" % e, file=sys.stderr); return 2
    state = {n: classify(os.path.join(root, n)) for n in files(root)}
    bad = 0
    for n, g in state.items():
        if g is False and n not in entries:
            print("FAIL %s: prints MUTATION-RED with no parse guard before it (bash -n / py_compile / mutant_parses / gofmt -e / yaml.safe_load)" % n); bad += 1
    for n in entries:
        if state.get(n) is not False:
            print("FAIL stale baseline entry %s: it %s -- delete the row" % (n, "now has a parse guard" if state.get(n) else "no longer prints MUTATION-RED or is gone")); bad += 1
    if bad:
        return 1
    print("mutation-parse-guard-check: ok (%d files print MUTATION-RED, %d unguarded in the baseline)" % (sum(g is not None for g in state.values()), len(entries)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
