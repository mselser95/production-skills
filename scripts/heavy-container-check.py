#!/usr/bin/env python3
"""heavy-container-check.py -- static check of the heavy-gate container rule (LAND.md): anything that builds images, runs
databases or runs full toolchains runs in a Linux container with --cpus, a non-root user, --rm, one at a time.

HEAVY comes from the existing registries, no list of its own: a suite of benchmarks/suite-inputs.tsv with a `tool:docker` /
`tool:podman` column, or of benchmarks/prepush-host-needs.tsv with a docker / podman tool (host-incapable, suite-stamp.sh). A Make
target is heavy when its recipe names a heavy suite, or it (or a repo script it runs) invokes `docker|podman run`.
RULES (FAIL, exit 1):
  flags    every `docker|podman run` command at command position in a heavy suite, in a repo script it references (transitively,
           depth 4), or in a heavy Make recipe lacks one of --cpus, --user/-u (value not root/0/0:0) or --rm.
  wrapper  only when the repo HAS a serialising wrapper (scripts/heavy.sh or scripts/heavy-slot.sh): a heavy Make recipe that does
           not go through it, or a run-suite.sh that does not mention it, FAILs. No wrapper in the repo = rule not enforced.
Output: `FAIL <rule> <file>:<line> <why>` per finding, then `heavy-container-check: N heavy suites, M files, K findings`. Exit 0|1|2.
provenance: candidate (ttl 2027-06-30) -- pinning: false; the rule is LAND.md prose, the detection is a regex over command position.
"""
import argparse, os, re, sys

WRAPPERS = ("scripts/heavy.sh", "scripts/heavy-slot.sh")
CMD = re.compile(r'(?:^|[;&|({`]|\$\(|\bthen\b|\bdo\b)\s*(?:exec\s+|sudo\s+|timeout\s+\S+\s+|env\s+\S+=\S+\s+)*((?:docker|podman))\s+run\b(.*)')
SHREF = re.compile(r'[\w./${}-]*[\w-]+\.sh\b')


def rows(path):
    try:
        with open(path) as f:
            return [l.rstrip("\n").split("\t") for l in f if l.strip() and not l.startswith("#")]
    except OSError:
        return []


def heavy_suites(root):
    out = set()
    for r in rows(os.path.join(root, "benchmarks/suite-inputs.tsv")):
        if any(c in ("tool:docker", "tool:podman") for c in r[1:]):
            out.add(r[0])
    for r in rows(os.path.join(root, "benchmarks/prepush-host-needs.tsv")):
        if any(c in ("docker", "podman", "tool:docker", "tool:podman") for c in r[1:]):
            out.add(r[0])
    return sorted(out)


def logical_lines(path):
    """(lineno, text) with backslash continuations joined; comment lines dropped."""
    try:
        raw = open(path, errors="replace").read().split("\n")
    except OSError:
        return []
    out, i = [], 0
    while i < len(raw):
        ln, txt = i + 1, raw[i]
        while txt.rstrip().endswith("\\") and i + 1 < len(raw):
            i += 1
            txt = txt.rstrip()[:-1] + " " + raw[i]
        i += 1
        if txt.lstrip().startswith("#"):
            continue
        out.append((ln, txt))
    return out


def find_cmd(txt):
    """CMD match at a real command position, not inside a quoted string (a `$(` start is a command even inside "...")."""
    m = CMD.search(txt)
    if not m:
        return None
    pre = txt[:m.start(1)]
    if re.search(r'(\$\()\s*(?:exec\s+|sudo\s+|timeout\s+\S+\s+|env\s+\S+=\S+\s+)*$', pre):
        return m
    if pre.count("'") % 2 or pre.replace('\\"', "").count('"') % 2:
        return None
    return m


def judge(args):
    """Why a `docker run` argument string is non-conforming, '' when fine."""
    miss = []
    if not re.search(r'(^|\s)--cpus(=|\s)', args):
        miss.append("--cpus")
    m = re.search(r'(?:^|\s)(?:--user|-u)(?:=|\s+)(\S+)', args)
    if not m:
        miss.append("--user")
    elif re.fullmatch(r'["\']?(root|0|0:0|0:\d+|root:\S*)["\']?', m.group(1)):
        miss.append("--user non-root (got %s)" % m.group(1))
    if not re.search(r'(^|\s)--rm(\s|$)', args):
        miss.append("--rm")
    return ", ".join(miss)


def scan(root, start, seen, findings, depth=4):
    todo = [(start, 0)]
    while todo:
        rel, d = todo.pop()
        if rel in seen:
            continue
        seen.add(rel)
        full = os.path.join(root, rel)
        if not os.path.isfile(full):
            continue
        prev_open = False
        for ln, txt in logical_lines(full):
            m = None if prev_open else find_cmd(txt)   # the line after one with an unclosed "..." is string content
            prev_open = txt.replace('\\"', "").count('"') % 2 == 1
            if m:
                why = judge(m.group(2))
                if why:
                    findings.append(("flags", rel, ln, "%s run without %s" % (m.group(1), why)))
            if d < depth:
                for tok in SHREF.findall(txt):
                    for cand in (tok, os.path.join(os.path.dirname(rel), tok), os.path.join("scripts", tok)):
                        c = os.path.normpath(cand)
                        if "$" not in c and os.path.isfile(os.path.join(root, c)) and c != rel:
                            todo.append((c, d + 1))
                            break


def make_targets(root):
    """{target: [(lineno, recipe line)]} from the Makefile."""
    path = os.path.join(root, "Makefile")
    out, cur = {}, None
    for ln, txt in logical_lines(path):
        if txt.startswith("\t"):
            if cur:
                out[cur].append((ln, txt))
        else:
            m = re.match(r'([A-Za-z0-9_./-]+)\s*:(?!=)', txt)
            cur = m.group(1) if m else None
            if cur:
                out.setdefault(cur, [])
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    a = ap.parse_args()
    root = os.path.abspath(a.root)
    suites = heavy_suites(root)
    findings, seen = [], set()
    for s in suites:
        scan(root, s, seen, findings)
    wrapper = next((w for w in WRAPPERS if os.path.isfile(os.path.join(root, w))), None)
    for tgt, recipe in make_targets(root).items():
        body = " ".join(t for _, t in recipe)
        tf, ts = [], set()
        for ln, t in recipe:
            m = find_cmd(t)
            if m and judge(m.group(2)):
                tf.append(("flags", "Makefile", ln, "target %s: %s run without %s" % (tgt, m.group(1), judge(m.group(2)))))
            for tok in SHREF.findall(t):
                c = os.path.normpath(tok)
                if "$" not in c and os.path.isfile(os.path.join(root, c)):
                    scan(root, c, ts, tf)
        runs = any(find_cmd(t) for _, t in recipe) or any(
            os.path.isfile(os.path.join(root, f)) and any(find_cmd(x) for _, x in logical_lines(os.path.join(root, f))) for f in ts)
        if not (runs or any(s in body for s in suites)):
            continue
        findings.extend(tf)
        seen |= ts
        if wrapper and os.path.basename(wrapper) not in body:
            findings.append(("wrapper", "Makefile", recipe[0][0] if recipe else 0, "heavy target %s not routed through %s" % (tgt, wrapper)))
    if wrapper:
        rs = os.path.join(root, "scripts/run-suite.sh")
        if os.path.isfile(rs) and os.path.basename(wrapper) not in open(rs, errors="replace").read():
            findings.append(("wrapper", "scripts/run-suite.sh", 1, "heavy suites run through run-suite.sh, which does not use %s" % wrapper))
    for r, f, ln, why in sorted(set(findings)):
        print("FAIL %s %s:%d %s" % (r, f, ln, why))
    print("heavy-container-check: %d heavy suites, %d files, %d findings%s" % (
        len(suites), len(seen), len(set(findings)), "" if wrapper else " (no serialising wrapper in the repo: wrapper rule not enforced)"))
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
