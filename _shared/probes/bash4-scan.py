#!/usr/bin/env python3
"""bash4-scan.py -- flag bash-4+ only constructs in every tracked bash script.

WHY: macOS ships /bin/bash 3.2 and the scripts of this repo run there (2026-12: a branch used `mapfile`, its selftest died
126/127 under /bin/bash 3.2 and no gate caught it). bash-portability-selftest.sh sweeps only `_shared` and `prod-*`; this
scanner covers EVERY git-tracked `*.sh` whose first line is a bash shebang (`#!/bin/bash`, `#!/usr/bin/env bash`, ...).

RULES (a hit is reported as `path:line: RULE: line`):
  mapfile    `mapfile` / `readarray`
  assoc      `declare -A` / `local -A` / `typeset -A` (also `-gA`, `-rA`)
  nameref    `declare -n` / `local -n` / `typeset -n`
  casemod    `${x,,}` `${x^^}` `${x,}` `${x^}` (also `${x[i],,}`)
  append     `&>>`
  pipeerr    `|&`
  coproc     `coproc`
  transform  `${x@Q}` and the other `@` transformations (Q E P A a K k U u L)
  wait-n     `wait -n`
  epoch      `$EPOCHSECONDS` / `$EPOCHREALTIME`
  negindex   a negative array index, `a[-1]`

WHAT IS CODE: comments, single-quoted strings, the text of double-quoted strings, backslash escapes and here-document bodies
are NOT scanned. A parameter expansion or command substitution INSIDE a double-quoted string is code (`"${x,,}"` is a hit,
`"mapfile"` is not).

OPT-OUT MARKER: a file that REQUIRES bash >= 4 (and refuses cleanly below it) carries, in a comment within its first 15
lines, exactly `# bash4-required: <reason>` (a reason of at least one word). It is skipped whole. Nothing else exempts.

RATCHET (`--ratchet FILE`, TSV `path<TAB>rule<TAB>sha256-16 of the whitespace-trimmed line<TAB>preview`): the hits that already
exist. A hit not in the ratchet FAILS (a new one); a ratchet row no hit matches FAILS (stale: remove it, shrink-only). Rows are a
multiset: the same line twice in a file needs two rows. `--write-ratchet` rewrites the file from the current hits.

Usage: bash4-scan.py [--root DIR] [--ratchet FILE] [--write-ratchet] [FILE...]   (no FILE: `git ls-files '*.sh'` in DIR, or every *.sh under DIR when DIR has no .git)
Exit: 0 clean, 1 findings, 2 usage.
"""
import hashlib
import os
import re
import subprocess
import sys

SHEBANG = re.compile(r"^#!.*\bbash\b")
MARKER = re.compile(r"^[ \t]*#[ \t]*bash4-required:[ \t]*\S")
NAME = r"[A-Za-z_][A-Za-z_0-9]*|[0-9]+|[@*]"

# a word is a COMMAND only at a command position: line start, after `; & | ( { !` or a compound keyword, past `VAR=val` words
CMD = r"(?:^|[;&|({!]|\b(?:then|do|else|if|while|until|elif)\b)[ \t]*(?:[A-Za-z_]\w*=\S*[ \t]+)*"

RULES = [
    ("mapfile", re.compile(CMD + r"(mapfile|readarray)(?![\w./=-])")),
    ("assoc", re.compile(r"(?<![\w./$-])(declare|local|typeset)[ \t]+(-[A-Za-z]+[ \t]+)*-[A-Za-z]*A")),
    ("nameref", re.compile(r"(?<![\w./$-])(declare|local|typeset)[ \t]+(-[A-Za-z]+[ \t]+)*-[A-Za-z]*n[A-Za-z]*(?=[ \t]|$)")),
    ("casemod", re.compile(r"\$\{(?:%s)(?:\[[^\]]*\])?(?:,,?|\^\^?)" % NAME)),
    ("append", re.compile(r"&>>")),
    ("pipeerr", re.compile(r"(?<!\|)\|&")),
    ("coproc", re.compile(CMD + r"coproc(?![\w./=-])")),
    ("transform", re.compile(r"\$\{(?:%s)(?:\[[^\]]*\])?@[QEPAaKkUuL]\}" % NAME)),
    ("wait-n", re.compile(CMD + r"wait[ \t]+(-[A-Za-z]*n[A-Za-z]*)(?=[ \t;|&)]|$)")),
    ("epoch", re.compile(r"\$\{?EPOCH(SECONDS|REALTIME)(?![\w])")),
    ("negindex", re.compile(r"(?<![\w$])[A-Za-z_][A-Za-z_0-9]*\[[ \t]*-[ \t]*[0-9$(]")),
]

HEREDOC = re.compile(r"<<(-?)[ \t]*(?:'([^']*)'|\"([^\"]*)\"|\\?([A-Za-z_][A-Za-z_0-9]*))")
SPECIAL_CODE = re.compile(r"['\"\\#$\n<`)}(]")
SPECIAL_DQ = re.compile(r"[\"\\$]")


def mask(text):
    """Return TEXT with every non-code character replaced by a space (newlines kept), same length."""
    n = len(text)
    out = list(text)

    def blank(a, b):
        for k in range(a, b):
            if out[k] != "\n":
                out[k] = " "

    # frames: ["code", closer, depth] | ["dq"]
    stack = [["code", None, 0]]
    pending = []  # heredocs waiting for the next newline: (word, dash)
    i = 0
    while i < n:
        top = stack[-1]
        if top[0] == "dq":
            m = SPECIAL_DQ.search(text, i)
            if not m:
                blank(i, n)
                break
            j = m.start()
            blank(i, j)
            c = text[j]
            if c == '"':
                blank(j, j + 1)
                stack.pop()
                i = j + 1
            elif c == "\\":
                blank(j, min(j + 2, n))
                i = j + 2
            else:  # $
                nxt = text[j + 1] if j + 1 < n else ""
                if nxt == "(":
                    stack.append(["code", ")", 1])
                    i = j + 2
                elif nxt == "{":
                    stack.append(["code", "}", 1])
                    i = j + 2
                else:
                    i = j + 1  # `$name` stays: "$EPOCHSECONDS" is code
            continue
        m = SPECIAL_CODE.search(text, i)
        if not m:
            break
        j = m.start()
        c = text[j]
        if c == "\n":
            i = j + 1
            while pending:
                word, dash = pending.pop(0)
                while i < n:
                    e = text.find("\n", i)
                    e = n if e < 0 else e
                    line = text[i:e]
                    blank(i, e)
                    i = e + 1
                    if (line.lstrip("\t") if dash else line) == word:
                        break
            continue
        if c == "'":
            k = j + 1
            if j > 0 and text[j - 1] == "$":  # $'...' honours backslash escapes
                while k < n and text[k] != "'":
                    k += 2 if text[k] == "\\" else 1
            else:
                e = text.find("'", k)
                k = n if e < 0 else e
            blank(j, min(k + 1, n))
            i = k + 1
        elif c == '"':
            blank(j, j + 1)
            stack.append(["dq"])
            i = j + 1
        elif c == "\\":
            blank(j, min(j + 2, n))
            if j + 1 < n and text[j + 1] == "\n":
                out[j + 1] = "\n"
            i = j + 2
        elif c == "#":
            prev = text[j - 1] if j > 0 else "\n"
            if prev in " \t\n;&|":
                e = text.find("\n", j)
                e = n if e < 0 else e
                blank(j, e)
                i = e
            else:
                i = j + 1
        elif c == "$":
            nxt = text[j + 1] if j + 1 < n else ""
            if nxt == "(":
                stack.append(["code", ")", 1])
                i = j + 2
            elif nxt == "{":
                stack.append(["code", "}", 1])
                i = j + 2
            else:
                i = j + 1
        elif c == "<":
            if text.startswith("<<<", j):
                i = j + 3
                continue
            hm = HEREDOC.match(text, j)
            if hm and not text.startswith("<<<", j):
                word = hm.group(2) if hm.group(2) is not None else hm.group(3) if hm.group(3) is not None else hm.group(4)
                pending.append((word, hm.group(1) == "-"))
                i = hm.end()
            else:
                i = j + (2 if text.startswith("<<", j) else 1)
        elif c == "(":
            if top[1] == ")":
                top[2] += 1
            i = j + 1
        elif c == ")":
            if top[1] == ")":
                top[2] -= 1
                if top[2] == 0 and len(stack) > 1:
                    stack.pop()
            i = j + 1
        elif c == "}":
            if top[1] == "}" and len(stack) > 1:
                stack.pop()
            i = j + 1
        else:  # backtick: leave as code
            i = j + 1
    return "".join(out)


def scan_text(text):
    """-> [(lineno, rule, original_line)] for a script text."""
    masked = mask(text)  # MUTATION-TARGET: the selftest replaces this line to prove the quote-stripping is what keeps quotes clean
    orig = text.split("\n")
    hits = []
    for ln, line in enumerate(masked.split("\n"), 1):
        if not line.strip():
            continue
        for rule, rx in RULES:
            if rx.search(line):
                hits.append((ln, rule, orig[ln - 1] if ln - 1 < len(orig) else line))
    return hits


def is_bash_script(text):
    return bool(SHEBANG.match(text.split("\n", 1)[0]))


def has_marker(text):
    return any(MARKER.match(l) for l in text.split("\n")[:15])


def line_hash(line):
    return hashlib.sha256(line.strip().encode("utf-8", "replace")).hexdigest()[:16]


def main(argv):
    root, ratchet, write, files = ".", None, False, []
    it = iter(argv)
    for a in it:
        if a == "--root":
            root = next(it, None)
        elif a == "--ratchet":
            ratchet = next(it, None)
        elif a == "--write-ratchet":
            write = True
        elif a.startswith("-"):
            print("bash4-scan: unknown option " + a, file=sys.stderr)
            return 2
        else:
            files.append(a)
    if root is None or (write and not ratchet):
        print("bash4-scan: usage error", file=sys.stderr)
        return 2
    if not files and not os.path.exists(os.path.join(root, ".git")):
        # a copy of the tree with no .git (an archive, a sandbox, a vendored snapshot): there is no index to ask, so walk it
        for dp, dns, fns in os.walk(root):
            dns[:] = [d for d in dns if d != ".git"]
            files += [os.path.relpath(os.path.join(dp, f), root) for f in fns if f.endswith(".sh")]
    if not files:
        r = subprocess.run(["git", "-C", root, "ls-files", "-z", "--", "*.sh"], capture_output=True)
        if r.returncode != 0:
            print("bash4-scan: git ls-files failed in " + root, file=sys.stderr)
            return 2
        files = [f for f in r.stdout.decode("utf-8", "replace").split("\0") if f]
    files = sorted(set(files))
    nscan = nmark = 0
    hits = []  # (path, line, rule, text)
    for rel in files:
        p = os.path.join(root, rel)
        try:
            with open(p, encoding="utf-8", errors="replace") as fh:
                text = fh.read()
        except OSError:
            continue
        if not is_bash_script(text):
            continue
        if has_marker(text):
            nmark += 1
            continue
        nscan += 1
        for ln, rule, line in scan_text(text):
            hits.append((rel, ln, rule, line))
    rows = {}
    if ratchet and not write and os.path.exists(ratchet):
        with open(ratchet, encoding="utf-8") as fh:
            for raw in fh:
                if raw.startswith("#") or not raw.strip():
                    continue
                f = raw.rstrip("\n").split("\t")
                if len(f) < 3:
                    print("bash4-scan: malformed ratchet row: " + raw.strip(), file=sys.stderr)
                    return 2
                k = (f[0], f[1], f[2])
                rows[k] = rows.get(k, 0) + 1
    if write:
        with open(ratchet, "w", encoding="utf-8") as fh:
            fh.write("# bash4-scan ratchet: bash-4+ constructs that already exist in tracked bash scripts. SHRINK-ONLY: a row no hit matches FAILS\n"
                     "# (remove it when you port the line), a hit not listed FAILS. Columns (TAB): path, rule, sha256-16 of the trimmed line, preview.\n"
                     "# Regenerate: python3 -I _shared/probes/bash4-scan.py --ratchet <this file> --write-ratchet. Do NOT add a row to land new bash-4 code:\n"
                     "# port it, or mark a bash>=4-only file `# bash4-required: <reason>` in its first 15 lines.\n")
            for rel, ln, rule, line in sorted(hits, key=lambda h: (h[0], h[2], line_hash(h[3]), h[1])):
                fh.write("%s\t%s\t%s\t%s\n" % (rel, rule, line_hash(line), line.strip()[:70].replace("\t", " ")))
        print("bash4-scan: wrote %d ratchet row(s)" % len(hits))
        return 0
    bad = 0
    left = dict(rows)
    for rel, ln, rule, line in hits:
        k = (rel, rule, line_hash(line))
        if left.get(k, 0) > 0:
            left[k] -= 1
            continue
        bad += 1
        print("NEW     %s:%d: %s: bash-4+ construct under a bash shebang (macOS /bin/bash is 3.2): %s" % (rel, ln, rule, line.strip()[:100]))
    for k, c in sorted(left.items()):
        for _ in range(c):
            bad += 1
            print("STALE   ratchet row %s %s %s matches no hit: remove it" % k)
    print("bash4-scan: %d bash script(s) scanned, %d marked bash4-required, %d hit(s), %d finding(s)" % (nscan, nmark, len(hits), bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
