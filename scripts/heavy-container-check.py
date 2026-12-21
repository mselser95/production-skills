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
RATCHET (p592): the findings that exist today are listed in scripts/heavy-container-baseline.tsv (--baseline FILE; default
  <root>/scripts/heavy-container-baseline.tsv, absent = empty). An entry is a stable KEY, never a line number:
  rule, file, kind (the missing flags or the wrapper case) and a sha1 of the whitespace-normalised command text, plus an
  occurrence index for identical lines. A finding NOT in the baseline is a FAIL; a baseline entry that no longer occurs is a
  `STALE` FAIL (shrink the baseline). `--update-baseline` only REMOVES stale entries and REFUSES (exit 1, writes nothing)
  while there is a new finding. `--keys` prints the current keys (to seed or inspect; the baseline is never grown by a mode).
Output: `FAIL <rule> <file>:<line> <why>` per new finding, `STALE <key>` per stale entry, then
  `heavy-container-check: N heavy suites, M files, K findings (B baselined)`. Exit 0|1|2.
provenance: candidate (ttl 2027-06-30) -- pinning: false; the rule is LAND.md prose, the detection is a regex over command position.
"""
import argparse, hashlib, os, re, sys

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


def _scan_state(txt, in_dq=False, in_sq=False):
    """Quote state at the end of `txt`, given the state at its start; a `#` word-start comment ends the scan."""
    i, n = 0, len(txt)
    while i < n:
        c = txt[i]
        if in_sq:
            if c == "'":
                in_sq = False
        elif in_dq:
            if c == "\\":
                i += 1
            elif c == '"':
                in_dq = False
        elif c == "\\":
            i += 1
        elif c == "'":
            in_sq = True
        elif c == '"':
            in_dq = True
        elif c == "#" and (i == 0 or txt[i - 1] in " \t;&|("):
            break
        i += 1
    return in_dq, in_sq


HEREDOC = re.compile(r"(?<!<)<<(?!<)-?\s*(?:'([^']+)'|\"([^\"]+)\"|\\?([A-Za-z_][A-Za-z0-9_]*))")


def logical_lines(path, strings=True):
    """(lineno, text) with backslash continuations joined; comment lines dropped. With `strings` (shell scripts) a line that
    STARTS inside a multi-line quoted string or a heredoc body is content, not a command, and is dropped."""
    try:
        raw = open(path, errors="replace").read().split("\n")
    except OSError:
        return []
    out, i, dq, sq, hd = [], 0, False, False, None
    while i < len(raw):
        ln, txt = i + 1, raw[i]
        while txt.rstrip().endswith("\\") and i + 1 < len(raw):
            i += 1
            txt = txt.rstrip()[:-1] + " " + raw[i]
        i += 1
        if strings and hd is not None:
            if txt.strip() == hd:
                hd = None
            continue
        inside = dq or sq
        if strings:
            dq, sq = _scan_state(txt, dq, sq)
        if inside:
            continue
        if txt.lstrip().startswith("#"):
            continue
        if strings and not (dq or sq):
            m = HEREDOC.search(txt)
            if m:
                hd = m.group(1) or m.group(2) or m.group(3)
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
        for ln, txt in logical_lines(full):
            m = find_cmd(txt)
            if m:
                why = judge(m.group(2))
                if why:
                    findings.append(("flags", rel, ln, "%s run without %s" % (m.group(1), why), why, m.group(0)))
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
    for ln, txt in logical_lines(path, strings=False):
        if txt.startswith("\t"):
            if cur:
                out[cur].append((ln, txt))
        else:
            m = re.match(r'([A-Za-z0-9_./-]+)\s*:(?!=)', txt)
            cur = m.group(1) if m else None
            if cur:
                out.setdefault(cur, [])
    return out


BASELINE = "scripts/heavy-container-baseline.tsv"
HEADER = ("# heavy-container-check baseline: today's findings, one stable key per line (rule, file, kind, sha1 of the normalised\n"
          "# command text #occurrence). It only SHRINKS: a new finding fails, a key that no longer occurs fails as STALE.\n"
          "# Drop fixed entries with `python3 -I scripts/heavy-container-check.py --update-baseline`; never add one by hand.\n")


def keys_for(findings):
    """[(key, finding)]: key = rule TAB file TAB kind TAB sha1(normalised snippet)#n, n counting identical ones in a file."""
    seen, out = {}, []
    for f in findings:
        r, fl, _ln, _why, kind, snip = f
        h = hashlib.sha1(" ".join(snip.split()).encode()).hexdigest()[:12]
        base = "%s\t%s\t%s\t%s" % (r, fl, kind, h)
        seen[base] = seen.get(base, 0) + 1
        out.append(("%s#%d" % (base, seen[base]), f))
    return out


def read_baseline(path):
    try:
        with open(path) as f:
            return {l.rstrip("\n") for l in f if l.strip() and not l.startswith("#")}
    except OSError:
        return set()


def write_baseline(path, keys):
    with open(path, "w") as f:
        f.write(HEADER + "".join(k + "\n" for k in keys))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--baseline", help="baseline file (default <root>/%s; absent = empty)" % BASELINE)
    ap.add_argument("--update-baseline", action="store_true", help="drop stale entries; refuses while there is a new finding")
    ap.add_argument("--keys", action="store_true", help="print the current findings' keys and exit 0 (seeding / inspection only)")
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
                tf.append(("flags", "Makefile", ln, "target %s: %s run without %s" % (tgt, m.group(1), judge(m.group(2))), judge(m.group(2)), m.group(0)))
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
            findings.append(("wrapper", "Makefile", recipe[0][0] if recipe else 0, "heavy target %s not routed through %s" % (tgt, wrapper), "target-unrouted", tgt))
    if wrapper:
        rs = os.path.join(root, "scripts/run-suite.sh")
        if os.path.isfile(rs) and os.path.basename(wrapper) not in open(rs, errors="replace").read():
            findings.append(("wrapper", "scripts/run-suite.sh", 1, "heavy suites run through run-suite.sh, which does not use %s" % wrapper, "run-suite-unrouted", wrapper))
    fs = sorted(set(findings))
    keyed = keys_for(fs)                      # [(key, finding)]
    cur = {k for k, _ in keyed}
    if a.keys:
        for k in sorted(cur):
            print(k)
        return 0
    base = read_baseline(a.baseline or os.path.join(root, BASELINE))
    new = [(k, f) for k, f in keyed if k not in base]
    stale = sorted(base - cur)
    if a.update_baseline:
        if new:
            for _, (r, f, ln, why, _kind, _snip) in new:
                print("FAIL %s %s:%d %s" % (r, f, ln, why))
            print("heavy-container-check: --update-baseline REFUSED: %d new finding(s); the baseline only shrinks, fix them" % len(new))
            return 1
        path = a.baseline or os.path.join(root, BASELINE)
        if stale:
            write_baseline(path, sorted(base & cur))
        print("heavy-container-check: baseline %d -> %d entries (%d removed)" % (len(base), len(base) - len(stale), len(stale)))
        return 0
    for _, (r, f, ln, why, _kind, _snip) in new:
        print("FAIL %s %s:%d %s" % (r, f, ln, why))
    for k in stale:
        print("STALE %s (no longer occurs: run --update-baseline to drop it)" % k.replace("\t", " "))
    print("heavy-container-check: %d heavy suites, %d files, %d findings (%d baselined, %d new, %d stale)%s" % (
        len(suites), len(seen), len(fs), len(cur & base), len(new), len(stale),
        "" if wrapper else " (no serialising wrapper in the repo: wrapper rule not enforced)"))
    return 1 if (new or stale) else 0


if __name__ == "__main__":
    sys.exit(main())
