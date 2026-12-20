#!/usr/bin/env bash
# mutation-sanity.sh -- find NO-OP mutations in the repo's *-selftest.sh files: a mutation that applies a sed edit to a file under
# test and changes NOTHING of it can only go RED for an unrelated reason (missing config, exit 2), so its "proof" is vacuous.
# How: for every selftest, find the helper functions that apply a caller-supplied sed expression to a target file (mut, mutant,
# sedf, ...), resolve the target to a repo file, parse each call site's literal expression, and DRY-RUN `sed` on the target in
# memory: output identical to input = no-op (or the expression fails to compile = invalid). Read-only: it never edits a test.
# Honest limits (reported, not hidden): targets built from run-time variables, expressions with `$` expansion, multi-line calls
# and the python str.replace/re.sub helpers are counted as "unchecked", not as clean.
# Usage: mutation-sanity.sh [--root DIR] [--files F...]    Exit: 0 no no-op found - 1 at least one - 2 cannot run.
# provenance: candidate; ttl: 2027-03-20; pinning: false
set -uo pipefail
root=""; files=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --root) root="${2:-}"; shift 2 ;;
    --files) shift; while [[ $# -gt 0 && "$1" != --* ]]; do files+=("$1"); shift; done ;;
    *) echo "mutation-sanity: unknown argument '$1'" >&2; exit 2 ;;
  esac
done
[[ -n "$root" ]] || root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ -d "$root" ]] || { echo "mutation-sanity: no such root $root" >&2; exit 2; }
if [[ ${#files[@]} -eq 0 ]]; then
  while IFS= read -r f; do files+=("$f"); done < <(git -C "$root" ls-files '*-selftest.sh' 2>/dev/null)
  [[ ${#files[@]} -gt 0 ]] || while IFS= read -r f; do files+=("${f#"$root"/}"); done < <(find "$root" -name '*-selftest.sh' -not -path '*/.git/*' | sort)
fi
exec python3 -I -B - "$root" "${files[@]}" <<'PY'
import os, re, subprocess, sys

root, files = sys.argv[1], sys.argv[2:]
repo = []
for dp, dn, fn in os.walk(root):
    dn[:] = [d for d in dn if d not in (".git", ".wt", "node_modules")]
    repo += [os.path.relpath(os.path.join(dp, f), root) for f in fn]

def tokens(s):
    """Split a bash command line into (text, dynamic) words; dynamic = a double-quoted/bare word holding a $ expansion."""
    out, i, n = [], 0, len(s)
    while i < n:
        while i < n and s[i] in " \t": i += 1
        if i >= n or s[i] in ";&|#)": break
        w, dyn = "", False
        while i < n and s[i] not in " \t;&|":
            c = s[i]
            if c == "'":
                j = s.find("'", i + 1)
                if j < 0: return None
                w += s[i + 1:j]; i = j + 1
            elif c == '"':
                j = i + 1; b = ""
                while j < n and s[j] != '"':
                    if s[j] == "\\" and j + 1 < n: b += s[j:j + 2]; j += 2
                    else: b += s[j]; j += 1
                if j >= n: return None
                if re.search(r"\$[A-Za-z_{(0-9]|`", b): dyn = True
                w += b; i = j + 1
            elif c == "\\" and i + 1 < n: w += s[i + 1]; i += 2
            else:
                if c == "$" and i + 1 < n and (s[i + 1].isalpha() or s[i + 1] in "_{("): dyn = True
                w += c; i += 1
        out.append((w, dyn))
    return out

def resolve(lit, selftest):
    segs = [x for x in lit.split("/") if x not in ("", ".", "..")]
    for k in range(len(segs)):
        sub = "/".join(segs[k:])
        cand = [p for p in repo if p == sub or p.endswith("/" + sub)]
        if len(cand) > 1:
            d = os.path.dirname(selftest) + "/"
            def common(p): return len(os.path.commonprefix([p, d]))
            cand.sort(key=common, reverse=True)
            if common(cand[0]) == common(cand[1]):
                c2 = [p for p in cand if "/fixtures/" not in p and "/corpus/" not in p]
                cand = c2 if len(c2) == 1 else []
        if cand: return cand[0]
    return None

SEDRE = re.compile(r'\bsed((?:\s+-[A-Za-z.]+)*)\s+"\$\{?(\w+)\}?"\s+("[^"]*"|\S+)')
DEF = re.compile(r'^\s*(?:function\s+)?(\w+)\s*\(\)\s*\{')
ASSIGN = re.compile(r'(?:local\s+)?(\w+)="\$\{?(\d)\}?"')
LIT = re.compile(r'[\w./-]*\w\.(?:sh|py|md|ts|json|ya?ml|mk|txt)\b')

noop, checked, unchecked, unhandled = [], 0, 0, 0
for st in files:
    path = os.path.join(root, st)
    try: lines = open(path, encoding="utf-8", errors="replace").read().split("\n")
    except OSError: continue
    text = "\n".join(lines)
    helpers = {}
    for i, ln in enumerate(lines):
        m = DEF.match(ln)
        if not m: continue
        body = "\n".join(lines[i:i + 14])
        end = re.search(r"^\s*\}", "\n".join(lines[i + 1:i + 14]), re.M)
        if end: body = "\n".join(lines[i:i + 1]) + "\n" + "\n".join(lines[i + 1:i + 14])[:end.end()]
        params = {v: int(d) for v, d in ASSIGN.findall(body)}
        for sm in SEDRE.finditer(body):
            flags, ev, tgt = sm.groups()
            if "n" in re.sub(r"[^A-Za-z]", "", flags.replace("i.bak", "")) and "-n" in flags: continue
            idx = int(ev) if ev.isdigit() else params.get(ev)
            if idx is None: continue
            tgt = tgt.strip('"')
            lit = None
            mm = re.fullmatch(r"\$\{?(\w+)\}?", tgt)
            if mm and not mm.group(1).isdigit():
                v = mm.group(1)
                am = re.findall(r"^\s*(?:local\s+|readonly\s+)?" + re.escape(v) + r'=(.*)$', text, re.M)
                lits = LIT.findall(am[-1]) if am else []
                lit = lits[-1] if lits else None
            elif not mm:
                tail = re.sub(r"^.*\$\{?\w+\}?(?:\)|\})?", "", tgt) if "$" in tgt else tgt
                lit = tail.lstrip("/") if LIT.fullmatch(tail.lstrip("/")) else None
            lits = [lit] if lit else []
            for cv in re.findall(r'\bcp\s+(?:-\w+\s+)?"\$\{?(\w+)\}?"', body):
                am = re.findall(r"^\s*(?:local\s+|readonly\s+)?" + re.escape(cv) + r'=(.*)$', text, re.M)
                if am and LIT.findall(am[-1]): lits.append(LIT.findall(am[-1])[-1])
            helpers[m.group(1)] = (idx, "-E" in flags or "-r" in flags, lits, i + 1)
            break
    # helpers that look like mutators but apply python replace/re.sub: counted, not checked
    for i, ln in enumerate(lines):
        m = DEF.match(ln)
        if m and re.match(r"(mut|mutant|mutate)\w*$", m.group(1)) and m.group(1) not in helpers: unhandled += 1
    for name, (idx, ere, lits, defline) in helpers.items():
        lit = lits[0] if lits else None
        target = next((t for t in (resolve(l, st) for l in lits) if t), None)
        for i, ln in enumerate(lines):
            if DEF.match(ln) or not re.match(r"^\s*" + re.escape(name) + r"\s", ln): continue
            tk = tokens(ln.strip())
            if not tk or len(tk) <= idx or tk[0][0] != name: unchecked += 1; continue
            expr, dyn = tk[idx]
            if dyn or target is None:
                unchecked += 1
                if os.environ.get('MUTSAN_DEBUG'): print('UNCHECKED %s:%d %s dyn=%s lit=%s' % (st, i + 1, name, dyn, lit), file=sys.stderr)
                continue
            old = open(os.path.join(root, target), "rb").read()
            r = subprocess.run(["sed"] + (["-E"] if ere else []) + [expr, os.path.join(root, target)], capture_output=True)
            checked += 1
            if r.returncode != 0: noop.append((st, i + 1, name, expr, target, "invalid sed expression"))
            elif r.stdout == old: noop.append((st, i + 1, name, expr, target, "no-op mutation"))
for st, ln, name, expr, target, why in noop:
    print("%s: %s:%d %s %r -> %s" % (why, st, ln, name, expr, target))
print("mutation-sanity: %d checked, %d no-op/invalid, %d unchecked (dynamic target/expression), %d python-style mutators not handled" % (checked, len(noop), unchecked, unhandled))
sys.exit(1 if noop else 0)
PY
