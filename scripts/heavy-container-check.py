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


# Rule switches. All True in production; the selftest flips each one in a copy of this file to prove the rule bites
# (each flip re-opens the bypass it closes).
R_TAIL = True       # the rest of a line after a closing quote is code
R_SUBST = True      # `$(...)` and backticks inside "..." (and inside an unquoted heredoc body) are code
R_HDPOS = True      # `<<` starts a heredoc only at an unquoted, non-comment, non-arithmetic position
R_ANSI = True       # `$'...'` is one ANSI-C string (backslash escapes a quote)
R_EOF = True        # EOF with a quote, `$(` or heredoc still open is a `parse` finding
R_SHELL = True      # a heredoc body fed to bash/sh/ssh is code

SHELL_WORD = re.compile(r'(?<![\w.-])(?:\S*/)?(?:bash|sh|zsh|dash|ksh|ssh|eval)(?![\w.-])')
CODE_KINDS = ("code", "cs", "bt", "paren", "arith")


class Line(str):
    """A logical line (original text) carrying `.mask`: the same length, with everything that is not code (string contents
    -> \x01, comments and heredoc delimiters -> space) masked. Commands are found in the mask and read back from the original."""
    mask = ""


def _line(text, mask):
    s = Line(text)
    s.mask = mask
    return s


def tokenize(text, ln0=1, mode="code"):
    """Walk shell `text` char by char with a stack of quote / substitution frames. Returns ([(lineno, Line)], [(lineno, why,
    snippet)]). Code = command text, `$(...)` and backtick content at any nesting (also inside "..."), arithmetic content, and
    a heredoc body fed to a shell; not code = single-quoted / ANSI-C / double-quoted literal text, comments, the body of any
    other heredoc. Fails closed: whatever is still open at EOF is reported, never silently dropped."""
    n, i, ln = len(text), 0, ln0
    raw = text.split("\n")
    stack = [[mode, ln0]]
    buf, mk, start = [], [], ln0
    out, errs, pending = [], [], []
    state = {"comment": False, "began_str": False}

    def put(c, code, fill="\x01"):
        buf.append(c)
        mk.append(c if code else fill)

    def flush():
        nonlocal buf, mk, start
        line, mask = "".join(buf), "".join(mk)
        if R_TAIL is False and state["began_str"]:
            mask = " " * len(mask)               # old behaviour: a line that closes a string is dropped whole
        if mask.strip(" \t\x01"):
            out.append((start, _line(line, mask)))
        buf, mk, start = [], [], ln + 1
        state["began_str"] = stack[-1][0] in ("sq", "dq", "ansi", "hdu") and mode != stack[-1][0]
        return mask

    def prev_sig():
        s = "".join(mk).rstrip()
        return s

    def try_heredoc(j):
        """`<<` at j: register the heredoc and return the index after its delimiter, or None when no delimiter parses."""
        k = j + 2
        if k < n and text[k] == "-":
            k += 1
        while k < n and text[k] in " \t":
            k += 1
        m = re.compile(r"""(?:'([^'\n]*)'|"([^"\n]*)"|((?:\\.|[^\s;&|<>()'"\\])+))""").match(text, k)
        if not m or not (m.group(1) or m.group(2) or m.group(3)):
            return None
        d = m.group(1) if m.group(1) is not None else m.group(2) if m.group(2) is not None else m.group(3)
        quoted = m.group(3) is None or "\\" in m.group(3)
        pending.append((d.replace("\\", "").strip(), quoted))
        return m.end()

    while i < n:
        c, top = text[i], stack[-1][0]
        two = text[i:i + 2]
        if c == "\n":
            mask = flush()
            ln += 1
            i += 1
            state["comment"] = False
            start = ln
            if pending and top in CODE_KINDS:
                shell = bool(SHELL_WORD.search(mask))
                for delim, quoted in pending:
                    body, bln, done = [], ln, False
                    while i < n:
                        j = text.find("\n", i)
                        j = n if j < 0 else j
                        row = text[i:j]
                        i = j + 1
                        ln += 1
                        if row.strip() == delim:
                            done = True
                            break
                        body.append(row)
                    if not done and R_EOF:
                        errs.append((bln - 1, "unterminated heredoc <<%s" % delim, raw[bln - 1 - ln0].strip() if 0 <= bln - 1 - ln0 < len(raw) else ""))
                    if shell and R_SHELL:
                        o, e = tokenize("\n".join(body), bln, "code")
                    elif not quoted:
                        o, e = tokenize("\n".join(body), bln, "hdu")
                    else:
                        o, e = [], []
                    out.extend(o)
                    errs.extend(e)
                pending.clear()
                start = ln
            continue
        if state["comment"]:
            if not R_HDPOS and mode == "code" and two == "<<" and text[i:i + 3] != "<<<":
                j = try_heredoc(i)
                if j:
                    put(" ", False)
                    i += 1
                    continue
            put(c, False, " ")
            i += 1
            continue
        if top == "sq":
            if not R_HDPOS and mode == "code" and two == "<<" and text[i:i + 3] != "<<<" and try_heredoc(i):
                pass
            put(c, False)
            if c == "'":
                stack.pop()
            i += 1
            continue
        if top == "ansi":
            put(c, False)
            if c == "\\" and i + 1 < n and text[i + 1] != "\n":
                put(text[i + 1], False)
                i += 1
            elif c == "'":
                stack.pop()
            i += 1
            continue
        if top in ("dq", "hdu"):
            if not R_HDPOS and mode == "code" and two == "<<" and text[i:i + 3] != "<<<" and try_heredoc(i):
                pass
            if c == "\\":
                nxt = text[i + 1] if i + 1 < n else ""
                if nxt == "\n":
                    put(" ", False)
                    ln += 1
                    i += 2
                    continue
                put(c, False)
                if nxt and (nxt in '$`\\' or (nxt == '"' and top == "dq")):
                    put(nxt, False)
                    i += 1
                i += 1
                continue
            if c == '"' and top == "dq":
                stack.pop()
                put(c, False)
                i += 1
                continue
            if R_SUBST and c == "$" and two == "$(":
                if text[i:i + 3] == "$((":
                    stack.append(["arith", ln])
                    for ch in "$((":
                        put(ch, True)
                    i += 3
                else:
                    stack.append(["cs", ln])
                    put("$", True)
                    put("(", True)
                    i += 2
                continue
            if R_SUBST and c == "`":
                stack.append(["bt", ln])
                put(c, True)
                i += 1
                continue
            put(c, False)
            i += 1
            continue
        # code-like frame
        if c == "\\":
            if i + 1 < n and text[i + 1] == "\n":
                put(" ", True)
                ln += 1
                i += 2
                continue
            put(c, False)
            if i + 1 < n:
                put(text[i + 1], False)
                i += 1
            i += 1
            continue
        if c == "'":
            stack.append(["sq", ln])
            put(c, False)
        elif c == '"':
            stack.append(["dq", ln])
            put(c, False)
        elif R_ANSI and two == "$'":
            stack.append(["ansi", ln])
            put("$", False)
            put("'", False)
            i += 1
        elif two == '$"':
            stack.append(["dq", ln])
            put("$", False)
            put('"', False)
            i += 1
        elif text[i:i + 3] == "$((":
            stack.append(["arith", ln])
            for ch in "$((":
                put(ch, True)
            i += 2
        elif two == "$(":
            stack.append(["cs", ln])
            put("$", True)
            put("(", True)
            i += 1
        elif two == "((" and (not prev_sig() or prev_sig()[-1] in ";&|({" or re.search(r"\b(?:then|do)$", prev_sig())):
            stack.append(["arith", ln])
            put("(", True)
            put("(", True)
            i += 1
        elif c == "(":
            stack.append(["paren", ln])
            put(c, True)
        elif c == ")":
            if top == "arith":
                stack.pop()
                put(c, True)
                if i + 1 < n and text[i + 1] == ")":
                    put(")", True)
                    i += 1
            else:
                if top in ("cs", "paren"):
                    stack.pop()
                put(c, True)
        elif c == "`":
            if top == "bt":
                stack.pop()
            else:
                stack.append(["bt", ln])
            put(c, True)
        elif c == "#" and (not buf or buf[-1] in " \t;&|(") and top != "arith":
            state["comment"] = True
            put(c, False, " ")
        elif c == "<" and text[i:i + 3] == "<<<":
            put("<", True), put("<", True), put("<", True)
            i += 2
        elif c == "<" and two == "<<" and (top != "arith" or (not R_HDPOS and mode == "code")):
            j = try_heredoc(i)
            if j is None:
                put("<", True), put("<", True)
                i += 1
            else:
                for ch in text[i:j]:
                    put(ch, False, " ")
                i = j - 1
        else:
            put(c, True)
        i += 1
    if buf or mk:
        flush()
    if R_EOF:
        for kind, fl in stack[1:] if mode in ("code", "hdu") else stack[1:]:
            snip = raw[fl - ln0].strip() if 0 <= fl - ln0 < len(raw) else ""
            errs.append((fl, "unterminated %s at EOF" % {"sq": "single quote", "dq": "double quote", "ansi": "$'...' string", "cs": "$(", "bt": "backtick", "arith": "arithmetic", "paren": "("}.get(kind, kind), snip))
        if pending:
            errs.append((ln, "unterminated heredoc <<%s" % pending[0][0], raw[-1].strip()))
    return out, errs


def logical_lines(path, strings=True, errs=None):
    """[(lineno, text)] of the commands in `path`. Shell scripts (`strings`) go through `tokenize`: the text is a `Line` whose
    `.mask` shows only code. A Makefile is joined on backslash continuations with comment lines dropped. `errs` collects the
    parse failures (unterminated quote or heredoc) of a shell script."""
    try:
        src = open(path, errors="replace").read()
    except OSError:
        return []
    if strings:
        out, e = tokenize(src)
        if errs is not None:
            errs.extend(e)
        return out
    raw = src.split("\n")
    out, i = [], 0
    while i < len(raw):
        ln, txt = i + 1, raw[i]
        while txt.rstrip().endswith("\\") and i + 1 < len(raw):
            i += 1
            txt = txt.rstrip()[:-1] + " " + raw[i]
        i += 1
        if not txt.lstrip().startswith("#"):
            out.append((ln, txt))
    return out


class Hit:
    """A CMD match found in a line's mask, with the groups read back from the original text (same offsets)."""

    def __init__(self, txt, m):
        self.txt, self.m = txt, m

    def group(self, n=0):
        a, b = self.m.span(n)
        return self.txt[a:b]


def find_cmd(txt):
    """CMD match at a real command position. A shell line (`Line`) is matched on its code mask: quoted text and comments are
    blank there, `$(` inside "..." is code. A plain string (a Makefile recipe) keeps the quote-parity test."""
    mask = getattr(txt, "mask", None)
    if mask is not None:
        m = CMD.search(mask)
        return Hit(txt, m) if m else None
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
        perr = []
        lines = logical_lines(full, errs=perr)
        for pl, why, snip in perr:
            findings.append(("parse", rel, pl, why, why.split(" <<")[0], snip))
        for ln, txt in lines:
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
