#!/usr/bin/env python3
"""race-classes-scan.py -- static sweep for two intermittent-test race classes (see race-classes-selftest.sh).

GITMAINT   a script that CREATES a git repo (`git init`, `git clone`, also `git -C d init`) without turning git's automatic
           background maintenance off. git detaches `maintenance run --auto` / `gc --auto` after commits and clones; in a
           temp repo the caller then copies or deletes, that process creates/removes objects/maintenance.lock mid-walk and the
           copy/rm raises. A file is clean when it carries the marker `maintenance.auto` (the config key, as `git config`,
           `-c`, or GIT_CONFIG_KEY_n=) or goes through the eval grader helper (`gitenv` / `with_nomaint` / `NOMAINT`).
SHAREDGLOB a glob whose literal root is the SHARED temp dir (`/tmp/x*`, `${TMPDIR:-/tmp}/x*`, `$TMPDIR/*`, python glob/listdir
           over gettempdir()) and whose first segment is not pid-scoped (`$$`) and that is not TMPDIR-rooted after the script's own `export TMPDIR=...`: it can pick up another concurrent run's files.
           Scope the glob under the run's own `mktemp -d` dir, or export a private TMPDIR first.
POOLPID    a file name built on `$$` (`>x.$$`, `mv t.$$ x`) in a script that runs jobs as background subshells (`( ... ) &`): `$$` is
           the PARENT's pid in every subshell, so all jobs write ONE file (2026-12-16: monorepo-root-ci step_cached, two jobs on one key
           truncated each other's answer: run step exit 1, empty output). Use `mktemp`, `${BASHPID}` or the job number.

Usage: race-classes-scan.py ROOT [ALLOWLIST]   prints `RULE<TAB>path:line<TAB>text` per hit, exit 1 on any hit.
ALLOWLIST lines: `RULE | path | needle | reason` (needle = substring of the hit line); a hit with no listed reason is a hit.
Scanned: *.sh and *.py (not .git, .wt, notes/); comment-only lines are skipped.
"""
import os
import re
import sys

CMD = r"(?:^|[;&|({]|\$\(|\bthen\b|\bdo\b|\bif\b|!)\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*"
GIT_SH = re.compile(CMD + r"git(?:\s+(?:-c\s+\S+|-C\s+\S+|--[a-z-]+(?:=\S+)?))*\s+(?:init|clone)(?:\s|$|\"|')")
GIT_PY = re.compile(r"""["']git["']\s*,\s*(?:["']-[cC]["']\s*,\s*[^,\]]+,\s*)*["'](?:init|clone)["']""")
MARK = re.compile(r"maintenance\.auto|\bgitenv\b|with_nomaint|\bNOMAINT\b")
ROOT_SH = r"(?:/var/tmp|/tmp|\$\{TMPDIR[^}]*\}|\$TMPDIR)\"?"
GLOB_SH = re.compile(ROOT_SH + r"/(?P<seg>[^\s/\"']*[*?][^\s\"']*)")
GLOB_PY = re.compile(r"(?:glob|iglob|listdir|scandir)\(.*(?:gettempdir\(\)|TMPDIR|[\"']/tmp)")


POOL_SH = re.compile(r"\)\s*&\s*(?:#.*)?$", re.M)
PIDFILE = re.compile(r"(?:^\s*(?:local\s+)?\w+=|[>]|\b(?:mv|cp|mkdir|touch|ln)\b)[^'\n]*?[._-]\$\$(?![A-Za-z0-9_])")  # no quote between: text in a quoted string is data

FIXTURE_TEXT = "_shared/probes/race-classes-selftest.sh"  # the detector's own fixtures are TEXT holding the patterns it must flag


def files(root):
    for d, ds, fs in os.walk(root):
        ds[:] = [x for x in ds if x not in (".git", ".wt", "notes", "node_modules")]
        for f in fs:
            if f.endswith((".sh", ".py")):
                yield os.path.join(d, f)


def scan(root):
    hits = []
    for p in files(root):
        rel = os.path.relpath(p, root)
        if rel == FIXTURE_TEXT:
            continue
        try:
            lines = open(p, encoding="utf-8", errors="replace").read().split("\n")
        except OSError:
            continue
        py = p.endswith(".py")
        code = [(i + 1, l) for i, l in enumerate(lines) if not l.lstrip().startswith("#")]
        marked = any(MARK.search(l) for _, l in code)
        pooled = not py and bool(POOL_SH.search("\n".join(l for _, l in code)))
        private = False  # an earlier `export TMPDIR=...`/`TMPDIR=...` line: TMPDIR-rooted globs are then under the run's own dir
        for n, l in code:
            if re.search(r"(?:^|[;&])\s*(?:export\s+)?TMPDIR=", l):
                private = True
            if pooled and PIDFILE.search(l) and "BASHPID" not in l:
                hits.append(("POOLPID", rel, n, l.strip()))
            create = GIT_PY.search(l) if py else GIT_SH.search(l)
            if create and not marked:
                hits.append(("GITMAINT", rel, n, l.strip()))
            seg = None
            if py:
                if GLOB_PY.search(l) and "*" in l:
                    seg = "*"
            else:
                for m in GLOB_SH.finditer(l):
                    pre = l[:m.start()].rstrip("\"'")
                    if pre and (pre[-1].isalnum() or pre[-1] in "_}/"):
                        continue  # `"$S"/tmp/x*`: a run-scoped dir that happens to be named tmp, not the shared root
                    if private and "TMPDIR" in m.group(0):
                        continue
                    seg = m.group("seg")
                    break
            if seg is not None and "$$" not in seg:
                hits.append(("SHAREDGLOB", rel, n, l.strip()))
    return hits


def allowed(hit, allow):
    rule, rel, _, text = hit
    return any(r == rule and rel == p and nd in text for r, p, nd, _ in allow)


def load_allow(path):
    out = []
    if path and os.path.exists(path):
        for l in open(path, encoding="utf-8"):
            l = l.strip()
            if l and not l.startswith("#"):
                parts = [x.strip() for x in l.split(" | ")]
                if len(parts) != 4 or not parts[3]:
                    sys.exit("allowlist line needs `RULE | path | needle | reason`: " + l)
                out.append(tuple(parts))
    return out


def main(argv):
    root = argv[1]
    allow = load_allow(argv[2] if len(argv) > 2 else None)
    hits = scan(root)
    rc = 0
    for rule, rel, n, text in hits:
        if not allowed((rule, rel, n, text), allow):
            print("%s\t%s:%d\t%s" % (rule, rel, n, text[:160]))
            rc = 1
    for rule, p, nd, _ in allow:  # ratchet: a row that excuses nothing any more would silently hide a future hit
        if not any(h[0] == rule and h[1] == p and nd in h[3] for h in hits):
            print("STALE\t%s | %s | %s\tallowlist row excuses no hit: remove it" % (rule, p, nd))
            rc = 1
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv))
