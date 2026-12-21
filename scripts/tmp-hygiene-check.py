#!/usr/bin/env python3
r"""tmp-hygiene-check.py -- ratchet over shell files: no bare `mktemp`, no hardcoded `/tmp/` scratch path, no `<(` process substitution.

WHY: on macOS a bare `mktemp` / `mktemp -d` ignores $TMPDIR and writes to /var/folders; a hardcoded /tmp/... path and `<(...)` (needs
/dev/fd) fail the same way on sandboxed hosts. Today's fixes were one-off; this stops the pattern coming back.
SCOPE: shell files = `*.sh` plus any file whose first line is a sh/bash/dash/zsh/ksh shebang (git ls-files --cached --others when the root is a
  git tree, else a walk that skips .git and .wt). This script, being Python, is out of scope.
BLUNT TEXT RULE (same design as heavy-container-check.py): the file is plain text with no notion of quotes, comments or heredocs. Only an
  odd-backslash newline continuation is joined. Per logical line:
  mktemp   a textual `mktemp` whose window (to the first ; & | ) after it) has no token containing XXX (the template). `mktemp -d` alone,
           `mktemp -u`, `mktemp -t` with no XXX token are all findings. `mktemp -d "$TMPDIR/x.XXXXXX"` is fine.
  tmp      the text `/tmp/` anywhere (`${TMPDIR:-/tmp}/x` has no `/tmp/` and is fine).
  procsub  the text `<(`.
FALSE POSITIVES (comments, docs, echo text, the checker regexes inside a selftest) go ONLY through scripts/tmp-hygiene-allow.tsv: the same
  KEY as the baseline plus a mandatory REASON column (a row without one exits 2). The key hashes the FULL whitespace-normalised logical line,
  so changing the line invalidates its waiver. An allow row that no longer occurs is a STALE-ALLOW FAIL.
RATCHET: the findings that exist today are in scripts/tmp-hygiene-baseline.tsv. A key is `rule TAB file TAB sha1(normalised line)[:12]#n`
  (n counts identical lines in a file); no line numbers. A finding not in the baseline or allowlist FAILs; a baseline entry that no longer occurs
  is a STALE FAIL. `--update` only REMOVES stale entries and REFUSES (exit 1, writes nothing) while there is a new finding. `--keys` prints
  the current keys (seeding / inspection); the baseline is never grown by a mode.
Output: `FAIL <rule> <file>:<line> <why>`, `STALE <key>`, `STALE-ALLOW <key>`, then a summary with per-rule counts. Exit 0|1|2.
provenance: candidate (ttl 2027-06-30) -- pinning: false; the rule is an operational finding (sandboxed hosts), the detection is a plain-text regex.
"""
import argparse, hashlib, os, re, subprocess, sys

BASELINE = "scripts/tmp-hygiene-baseline.tsv"
ALLOW = "scripts/tmp-hygiene-allow.tsv"
RULES = ("mktemp", "tmp", "procsub")
MKTEMP = re.compile(r"\bmktemp\b")
SEP = re.compile(r"[;&|)]")
SHEBANG = re.compile(r"^#!\s*\S*?(?:/env\s+(?:-\S+\s+)*)?(?:ba|z|k|da|a)?sh\b")

# Rule switches: all True in production; the selftest flips each in a copy of this file to prove the rule bites.
R_MKTEMP = True
R_TMP = True
R_PROCSUB = True
R_JOIN = True
R_REASON = True     # an allowlist row without a reason exits 2
R_STALE = True      # a baseline entry that no longer occurs fails
R_REFUSE = True     # --update refuses while there is a new finding


def odd_backslashes(t):
    return (len(t) - len(t.rstrip("\\"))) % 2 == 1


def joined_lines(src):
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


def candidates(root):
    if os.path.exists(os.path.join(root, ".git")):
        try:
            r = subprocess.run(["git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                               capture_output=True, check=True, timeout=30)
            return sorted(set(p for p in r.stdout.decode("utf-8", "replace").split("\0") if p))
        except (OSError, subprocess.SubprocessError):
            pass
    out = []
    for d, dirs, fs in os.walk(root):
        dirs[:] = [x for x in dirs if x not in (".git", ".wt")]
        for f in fs:
            out.append(os.path.relpath(os.path.join(d, f), root))
    return sorted(out)


def is_shell(root, rel):
    full = os.path.join(root, rel)
    if not os.path.isfile(full) or os.path.islink(full):
        return False
    if rel.endswith(".sh"):
        return True
    if rel.endswith(".py") or os.path.basename(rel).startswith("."):
        return False
    try:
        with open(full, "rb") as f:
            head = f.readline(200)
    except OSError:
        return False
    return bool(SHEBANG.match(head.decode("utf-8", "replace")))


def findings_in(txt):
    """[(rule, why)] for one logical line."""
    out = []
    if R_MKTEMP:
        for m in MKTEMP.finditer(txt):
            rest = txt[m.end():]
            s = SEP.search(rest)
            win = rest[:s.start()] if s else rest
            if "XXX" not in win:
                out.append(("mktemp", "mktemp without a template (ignores $TMPDIR on macOS): mktemp [-d] \"$TMPDIR/x.XXXXXX\""))
    if R_TMP and "/tmp/" in txt:
        out.append(("tmp", "hardcoded /tmp/ scratch path: use \"$TMPDIR\" (or ${TMPDIR:-/tmp})"))
    if R_PROCSUB and "<(" in txt:
        out.append(("procsub", "process substitution <( ) needs /dev/fd: use a file under a mktemp -d dir"))
    return out


def scan(root):
    """[(rule, file, lineno, why, normalised line)]"""
    res = []
    for rel in candidates(root):
        if not is_shell(root, rel):
            continue
        try:
            src = open(os.path.join(root, rel), errors="replace").read()
        except OSError:
            continue
        if "mktemp" not in src and "/tmp/" not in src and "<(" not in src:
            continue
        for ln, txt in joined_lines(src):
            for rule, why in findings_in(txt):
                res.append((rule, rel, ln, why, " ".join(txt.split())))
    return res


def keys_for(fs):
    seen, out = {}, []
    for f in sorted(fs, key=lambda x: (x[1], x[2], x[0])):
        rule, rel, _ln, _why, norm = f
        base = "%s\t%s\t%s" % (rule, rel, hashlib.sha1(norm.encode()).hexdigest()[:12])
        seen[base] = seen.get(base, 0) + 1
        out.append(("%s#%d" % (base, seen[base]), f))
    return out


def read_set(path):
    try:
        with open(path) as f:
            return {l.rstrip("\n") for l in f if l.strip() and not l.startswith("#")}
    except OSError:
        return set()


def read_allow(path):
    out = {}
    try:
        lines = [l.rstrip("\n") for l in open(path) if l.strip() and not l.startswith("#")]
    except OSError:
        return out
    for l in lines:
        c = l.split("\t")
        if len(c) < 4 or (R_REASON and not c[3].strip()):
            print("tmp-hygiene-check: allowlist row without a reason: %s" % l[:80], file=sys.stderr)
            sys.exit(2)
        out["\t".join(c[:3])] = c[3].strip()
    return out


HEADER = ("# tmp-hygiene baseline: today's findings (rule, file, sha1 of the normalised line #occurrence). It only SHRINKS: a new\n"
          "# finding fails, a key that no longer occurs fails as STALE. Drop fixed entries with `python3 -I scripts/tmp-hygiene-check.py --update`;\n"
          "# never add one by hand.\n")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--baseline")
    ap.add_argument("--allow")
    ap.add_argument("--update", action="store_true", help="drop stale baseline entries; refuses while there is a new finding")
    ap.add_argument("--keys", action="store_true", help="print the current keys and exit 0 (seeding / inspection only)")
    ap.add_argument("--root", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    a = ap.parse_args()
    root = os.path.abspath(a.root)
    keyed = keys_for(scan(root))
    cur = {k for k, _ in keyed}
    if a.keys:
        for k in sorted(cur):
            print(k)
        return 0
    allow = read_allow(a.allow or os.path.join(root, ALLOW))
    bpath = a.baseline or os.path.join(root, BASELINE)
    base = read_set(bpath)
    new = [(k, f) for k, f in keyed if k not in base and k not in allow]
    stale = sorted(base - cur) if R_STALE else []
    stale_allow = sorted(set(allow) - cur)
    if a.update:
        if new and R_REFUSE:
            for _, (r, f, ln, why, _n) in new:
                print("FAIL %s %s:%d %s" % (r, f, ln, why))
            print("tmp-hygiene-check: --update REFUSED: %d new finding(s); the baseline only shrinks, fix them" % len(new))
            return 1
        if stale:
            with open(bpath, "w") as f:
                f.write(HEADER + "".join(k + "\n" for k in sorted(base & cur)))
        print("tmp-hygiene-check: baseline %d -> %d entries (%d removed)" % (len(base), len(base) - len(stale), len(stale)))
        return 0
    for _, (r, f, ln, why, _n) in new:
        print("FAIL %s %s:%d %s" % (r, f, ln, why))
    for k in stale:
        print("STALE %s (no longer occurs: run --update to drop it)" % k.replace("\t", " "))
    for k in stale_allow:
        print("STALE-ALLOW %s (no longer occurs: drop the allowlist row)" % k.replace("\t", " "))
    per = {r: sum(1 for k in cur & base if k.split("\t", 1)[0] == r) for r in RULES}
    print("tmp-hygiene-check: %d findings (%d baselined: %s; %d allowlisted, %d new, %d stale)" % (
        len(cur), len(cur & base), " ".join("%s=%d" % (r, per[r]) for r in RULES), len(cur & set(allow)), len(new), len(stale)))
    return 1 if (new or stale or stale_allow) else 0


if __name__ == "__main__":
    sys.exit(main())
