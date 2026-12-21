#!/usr/bin/env python3
r"""heavy-container-check.py -- static check of the heavy-gate container rule (LAND.md): anything that builds images, runs
databases or runs full toolchains runs in a Linux container with --cpus, a non-root user, --rm, one at a time.

HEAVY comes from the existing registries, no list of its own: a suite of benchmarks/suite-inputs.tsv with a `tool:docker` /
`tool:podman` column, or of benchmarks/prepush-host-needs.tsv with a docker / podman tool (host-incapable, suite-stamp.sh). A Make
target is heavy when its recipe names a heavy suite, or it (or a repo script it runs) invokes `docker|podman run`.
BLUNT TEXT RULE (p599, tightened p605; after two rounds of parser-differential bypasses the shell parser is GONE): the file is plain
  text with no notion of quotes, comments, heredocs or substitutions. Only a backslash-newline continuation is joined, and only when
  the RAW line ends in an ODD number of backslashes (backslash-space and a double backslash do not continue) and is not a comment line.
  Every textual match of `\b(docker|podman)["']? <any non-separator tokens> ["']?(run|create)\b` is a SITE (so `docker --context x run`,
  `docker -H h run`, `"docker" run`, `docker create`, `docker compose run` all count). A site's WINDOW runs from the match to the end of its
  continuation-joined line, stopping at the first `;`, `&`, `|` or `)` after the match (so a flag after a separator does not count).
  Script references (`*.sh` tokens) are extracted from comment lines too: blunt and fail-closed.
RULES (FAIL, exit 1):
  flags    every site in a heavy suite, in a repo script it references (transitively, depth 4), or in a heavy Make recipe lacks,
           inside its window, one of --cpus, --rm, or --user/-u with a value that is not root (0, root, 0:*, root:*).
  wrapper  only when the repo HAS a serialising wrapper (scripts/heavy.sh or scripts/heavy-slot.sh): a heavy Make recipe that does
           not go through it, or a run-suite.sh that does not mention it, FAILs. No wrapper in the repo = rule not enforced.
FALSE POSITIVES (docs, echo text, comments) are handled ONLY by scripts/heavy-container-allow.tsv (--allow FILE): the same KEY as
  the baseline plus a mandatory REASON column; never by parsing. The key hashes the FULL whitespace-normalised logical line (the text
  before the match and the text after the window included), so any change of context invalidates the waiver. An allow entry that no longer occurs is a STALE FAIL.
RATCHET (p592): the findings that exist today are listed in scripts/heavy-container-baseline.tsv (--baseline FILE; default
  <root>/scripts/heavy-container-baseline.tsv, absent = empty). An entry is a stable KEY, never a line number:
  rule, file, kind (the missing flags or the wrapper case) and a sha1 of the whitespace-normalised command text, plus an
  occurrence index for identical lines. A finding NOT in the baseline is a FAIL; a baseline entry that no longer occurs is a
  `STALE` FAIL (shrink the baseline). `--update-baseline` only REMOVES stale entries and REFUSES (exit 1, writes nothing)
  while there is a new finding. `--keys` prints the current keys (to seed or inspect; the baseline is never grown by a mode).
Output: `FAIL <rule> <file>:<line> <why>` per new finding, `STALE <key>` per stale entry, then
  `heavy-container-check: N heavy suites, M files, K findings (B baselined)`. Exit 0|1|2.
THREAT MODEL / SCOPE (decided 2026-12-21, after 3 review rounds on this family; fail-closed blunt fixes only from here on):
  The gate exists to stop ACCIDENTAL heavy containers on the host, from authors and agents: a forgotten --cpus / --user / --rm, a
  heavy Make target that skips the slot wrapper. It is NOT an adversarial sandbox. A DELIBERATE bypass (a docker command built at run
  time from variables or an alias, an eval, a binary not named docker or podman, a wrapper function, an API client) is a REVIEW matter
  and OUT OF SCOPE; no further parser-differential rounds will be opened.
provenance: candidate (ttl 2027-06-30) -- pinning: false; the rule is LAND.md prose, the detection is a plain-text regex.
"""
import argparse, hashlib, os, re, sys

WRAPPERS = ("scripts/heavy.sh", "scripts/heavy-slot.sh")
SITE = re.compile(r"""\b(docker|podman)["']?(?:\s+[^\s;&|)]+)*?\s+["']?(?:run|create)\b""")
SEP = re.compile(r'[;&|)]')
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


# Rule switches. All True in production; the selftest flips each one in a copy of this file to prove the rule bites.
R_JOIN = True       # backslash-newline continuations are joined
R_ANYPOS = True     # a site is ANY textual match (False: only at a command position, the old bypass surface)
R_WINDOW = True     # the window stops at the first ; & | ) after the match (False: runs to the end of the line)
R_CPUS = True       # --cpus required
R_RM = True         # --rm required
R_USER = True       # --user/-u required
R_NONROOT = True    # the --user value must not be root / 0 / 0:* / root:*


def odd_backslashes(txt):
    """True when the RAW line ends in an odd number of backslashes (no rstrip: backslash-space does not continue)."""
    return (len(txt) - len(txt.rstrip("\\"))) % 2 == 1


def joined_lines(src, strings=True):
    """[(first physical lineno, text)]: the file as plain text, backslash-newline continuations joined, nothing else."""
    raw = src.split("\n")
    out, i = [], 0
    while i < len(raw):
        ln, txt = i + 1, raw[i]
        while R_JOIN and i + 1 < len(raw) and odd_backslashes(txt) and not txt.lstrip().startswith("#"):
            i += 1
            txt = txt[:-1] + " " + raw[i]
        i += 1
        out.append((ln, txt))
    return out


def logical_lines(path, strings=True, errs=None):
    try:
        src = open(path, errors="replace").read()
    except OSError:
        return []
    return joined_lines(src)


class Hit:
    """A site: kind (docker|podman), the window text after `run`, and the matched text."""

    def __init__(self, kind, args, text):
        self.kind, self.args, self.text = kind, args, text

    def group(self, n=0):
        return (self.text, self.kind, self.args)[n]


CMDPOS = re.compile(r'(?:^|[;&|({`]|\$\(|\bthen\b|\bdo\b)\s*(?:exec\s+|sudo\s+|timeout\s+\S+\s+|env\s+\S+=\S+\s+)*$')


def find_cmds(txt):
    """Every site on a joined line, each with its window."""
    out = []
    for m in SITE.finditer(txt):
        if not R_ANYPOS and not CMDPOS.search(txt[:m.start()]):
            continue
        rest = txt[m.end():]
        s = SEP.search(rest) if R_WINDOW else None
        win = rest[:s.start()] if s else rest
        out.append(Hit(m.group(1), win, txt))
    return out


def find_cmd(txt):
    h = find_cmds(txt)
    return h[0] if h else None


def judge(args):
    """Why a site's window is non-conforming, '' when fine."""
    miss = []
    if R_CPUS and not re.search(r'(^|\s)--cpus(=|\s)', args):
        miss.append("--cpus")
    m = re.search(r'(?:^|\s)(?:--user|-u)(?:=|\s+)(\S+)', args)
    if R_USER and not m:
        miss.append("--user")
    elif R_NONROOT and m and re.fullmatch(r'["\']?(root|0|0:\S*|root:\S*)["\']?', m.group(1)):
        miss.append("--user non-root (got %s)" % m.group(1))
    if R_RM and not re.search(r'(^|\s)--rm(\s|$)', args):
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
            for m in find_cmds(txt):
                why = judge(m.args)
                if why:
                    findings.append(("flags", rel, ln, "%s run without %s" % (m.kind, why), why, m.text))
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


ALLOW = "scripts/heavy-container-allow.tsv"


def read_allow(path):
    """{key: reason} from the allowlist (key TAB-joined 4 columns + hash#n, then a REASON column). A row without a reason is
    an error (exit 2): a text false positive must say why it is one."""
    out = {}
    try:
        lines = [l.rstrip("\n") for l in open(path) if l.strip() and not l.startswith("#")]
    except OSError:
        return out
    for l in lines:
        c = l.split("\t")
        if len(c) < 5 or not c[4].strip():
            print("heavy-container-check: allowlist row without a reason: %s" % l[:80], file=sys.stderr)
            sys.exit(2)
        out["\t".join(c[:4])] = c[4].strip()
    return out


def write_baseline(path, keys):
    with open(path, "w") as f:
        f.write(HEADER + "".join(k + "\n" for k in keys))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--baseline", help="baseline file (default <root>/%s; absent = empty)" % BASELINE)
    ap.add_argument("--allow", help="allowlist file (default <root>/%s; absent = empty)" % ALLOW)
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
            for m in find_cmds(t):
                if judge(m.args):
                    tf.append(("flags", "Makefile", ln, "target %s: %s run without %s" % (tgt, m.kind, judge(m.args)), judge(m.args), m.text))
            for tok in SHREF.findall(t):
                c = os.path.normpath(tok)
                if "$" not in c and os.path.isfile(os.path.join(root, c)):
                    scan(root, c, ts, tf)
        runs = any(find_cmds(t) for _, t in recipe) or any(
            os.path.isfile(os.path.join(root, f)) and any(find_cmds(x) for _, x in logical_lines(os.path.join(root, f))) for f in ts)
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
    allow = read_allow(a.allow or os.path.join(root, ALLOW))
    base = read_baseline(a.baseline or os.path.join(root, BASELINE))
    new = [(k, f) for k, f in keyed if k not in base and k not in allow]
    stale = sorted(base - cur)
    stale_allow = sorted(set(allow) - cur)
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
    for k in stale_allow:
        print("STALE-ALLOW %s (no longer occurs: drop the allowlist row)" % k.replace("\t", " "))
    print("heavy-container-check: %d heavy suites, %d files, %d findings (%d baselined, %d new, %d stale)%s" % (
        len(suites), len(seen), len(fs), len(cur & (base | set(allow))), len(new), len(stale),
        "" if wrapper else " (no serialising wrapper in the repo: wrapper rule not enforced)"))
    return 1 if (new or stale or stale_allow) else 0


if __name__ == "__main__":
    sys.exit(main())
