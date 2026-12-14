#!/usr/bin/env python3
"""stub-exit-check.py -- flag a selftest stub of a REAL tool that has no explicit failure path.

A selftest that replaces a real tool (`gh`, `docker`, `git`, `strace`, ...) by a script written into a fake PATH
directory proves nothing about the code under test's handling of that tool's non-zero exits when the stub can only
ever exit 0 (the pre-push guard's stop-the-line check never refused a red because its selftest stubbed ci-status.sh
exiting 0 for every verdict while the real one exits 1 for failure and 2 for pending).

Rule: every stub of a tool in TOOLS (a script whose file name is that tool, written by `cat >PATH <<TAG` or a one-line
`printf ... >PATH`) must show an explicit non-zero exit (`exit <n>`, `exit $var`, `return`, `false`) or hand over to
the real tool (`exec "<real>" "$@"`). A stub that cannot fail is flagged unless the allowlist (stub-exit-allow.tsv:
file<TAB>tool<TAB>reason) lists the file and tool WITH a reason. An allowlist row nothing matches is itself a failure.

Usage: stub-exit-check.py [--root DIR] [--allow FILE] [--list]   exit 0 clean - 1 findings - 2 usage/IO error.
"""
import os
import re
import sys

TOOLS = {
    "docker", "go", "gh", "git", "pnpm", "npm", "npx", "node", "python3", "codex", "claude", "grype", "syft",
    "actionlint", "curl", "cargo", "uv", "psql", "strace", "timeout", "make", "runc", "ssh", "shellcheck",
    "gitleaks", "sleep", "date", "uname", "shasum", "sha256sum", "ci-status.sh", "mvn", "gradle", "java",
}
SKIP_DIRS = {".git", ".wt", "node_modules", "fixtures"}
HERE = re.compile(r"""cat\s*>>?\s*"?([^\s"<;]+)"?\s*<<-?\s*\\?['"]?(\w+)['"]?""")
PRINTF = re.compile(r"""printf\s+(?:'(?:[^']|'\\'')*'|"(?:[^"\\]|\\.)*")[^>\n]*>>?\s*"?([^\s"<;|&]+)"?""")
FAIL = re.compile(r"""(?:\b|\\n)exit\s+(?:[1-9]|%|\\?\$|"\\?\$)|\breturn\b|\bfalse\b|(?:\b|\\n)exec\s+\S""")


def base(path):
    return path.rstrip('"').rsplit("/", 1)[-1]


def stubs(text):
    lines = text.split("\n")
    i = 0
    while i < len(lines):
        ln = lines[i]
        m = HERE.search(ln)
        if m and base(m.group(1)) in TOOLS:
            tag, body, j = m.group(2), [], i + 1
            while j < len(lines) and lines[j].strip() != tag:
                body.append(lines[j])
                j += 1
            yield i + 1, base(m.group(1)), "\n".join(body)
            i = j
        else:
            for m in PRINTF.finditer(ln):
                if base(m.group(1)) in TOOLS:
                    yield i + 1, base(m.group(1)), ln
        i += 1


def candidates(root):
    for d, dirs, files in os.walk(root):
        dirs[:] = [x for x in dirs if x not in SKIP_DIRS]
        for f in files:
            if f.endswith(".sh") and ("selftest" in f or "/tests" in d or "selftest.d" in d or f.endswith("-fixture.sh")):
                yield os.path.join(d, f)


def load_allow(path):
    rows = {}
    if os.path.exists(path):
        for n, ln in enumerate(open(path), 1):
            if not ln.strip() or ln.startswith("#"):
                continue
            p = ln.rstrip("\n").split("\t")
            if len(p) < 3 or not p[2].strip():
                print(f"{path}:{n}: allowlist row without a reason", file=sys.stderr)
                sys.exit(2)
            rows[(p[0], p[1])] = 0
    return rows


def main(argv):
    root, allow, listing = ".", None, False
    a = iter(argv)
    for x in a:
        if x == "--root":
            root = next(a, None)
        elif x == "--allow":
            allow = next(a, None)
        elif x == "--list":
            listing = True
        else:
            print(__doc__, file=sys.stderr)
            return 2
    if root is None:
        return 2
    allow = allow or os.path.join(root, "scripts", "stub-exit-allow.tsv")
    rows = load_allow(allow)
    bad, seen = [], 0
    for path in sorted(candidates(root)):
        rel = os.path.relpath(path, root)
        try:
            text = open(path, errors="replace").read()
        except OSError as e:
            print(f"{rel}: {e}", file=sys.stderr)
            return 2
        for line, tool, body in stubs(text):
            seen += 1
            if FAIL.search(body):
                continue
            if (rel, tool) in rows:
                rows[(rel, tool)] += 1
                continue
            bad.append(f"{rel}:{line}: stub of `{tool}` has no explicit failure path (exit <n> / exec real tool); "
                       f"add one or allowlist it with a reason in {os.path.relpath(allow, root)}")
    stale = [k for k, v in rows.items() if v == 0]
    for rel, tool in stale:
        bad.append(f"{os.path.relpath(allow, root)}: stale allowlist row {rel} {tool} (no such flagged stub)")
    for b in bad:
        print(b)
    print(f"stub-exit-check: {seen} stubs, {len(bad)} findings")
    return 1 if bad and not listing else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
