#!/usr/bin/env bash
# mutation-sanity.sh -- find NO-OP mutations in the repo's *-selftest.sh files: a mutation that applies a sed edit to a file under
# test and changes NOTHING of it can only go RED for an unrelated reason (missing config, exit 2), so its "proof" is vacuous.
# How: for every selftest, find the helper functions that apply a caller-supplied sed expression to a target file (mut, mutant,
# sedf, ...), resolve the target to a repo file, parse each call site's literal expression, and DRY-RUN `sed` on the target in
# memory: output identical to input = no-op (or the expression fails to compile = invalid). Read-only: it never edits a test.
# Python mutators: a bash helper whose body runs `python3 ... sys.argv` with a literal str.replace (edit/rep/sub/patch/lm_apply ...),
# and one level of wrapper (mut label rule file old new -> edit "$d/$f" "$old" "$new"), are resolved the same way: roles file/old/new
# are read from the helper, each call site's literal old string is searched in the CURRENT target file; old absent (or old == new) =
# the mutant equals the original. A helper that refuses a no-op at run time is "guarded": its no-ops are reported too, as a different
# class (the case would abort, not go vacuous). Dynamic sed expressions whose variables are each assigned once from a literal are
# expanded and checked as well.
# Comment-only class: when every occurrence of the mutated text sits on a comment line (first non-blank char '#', shell or python), the
# mutant changes nothing executable and is reported like a no-op ("comment-only mutation" / "old string only on comment lines"). CRLF
# targets: python old/new/target are normalised to \n before the search (a text-mode helper sees \n), so never a false no-op.
# Honest limits (reported, not hidden): comment-only is detected for whole-line '#' comments ONLY -- a trailing 'code  # beta' comment,
# other target types (markdown '#' headings are not comments) and a '#' line inside a heredoc or a multi-line string (masked here, though it is data), and code that is dead for another reason are NOT
# detected; sed byte-level CRLF is not normalised; the target is the last literal assignment of its variable, so a site whose path is
# built or reassigned stays "unchecked" (never counted clean). Targets built from run-time variables, multi-line calls, mutations through inline python
# tables/lambdas (one-off helpers) and the mutated file being an earlier-mutated copy are counted as "unchecked", not as clean. The
# target is the repo file the path suffix resolves to, not the sandbox copy a case may have edited before.
# Edge inputs: an EMPTY selftest is scanned and has 0 call sites (fine, exit 0); invalid UTF-8 is decoded with replacement chars and scanned (never a crash).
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
# The ONE exclusion list of the repo-wide scan: files named by exact repo-relative path, matched whole (never a pattern). The checker's
# own selftest writes fixture selftests whose lines look like real mutation sites ('mut "s/$dyn/x/"'); scanning them inflated the
# repo-wide "unchecked" count from 325 to 335. An explicit --files list is never filtered.
EXCLUDED_FROM_REPO_SCAN=(scripts/tests/mutation-sanity-selftest.sh)
if [[ ${#files[@]} -eq 0 ]]; then
  while IFS= read -r f; do files+=("$f"); done < <(git -C "$root" ls-files '*-selftest.sh' 2>/dev/null)
  if [[ ${#files[@]} -eq 0 ]]; then
    # non-git root: find's exit status is checked (a process substitution would swallow it), so an unreadable SUBdirectory is exit 2, never a quiet skip
    fl="$(mktemp "${TMPDIR:-/tmp}/mutation-sanity.XXXXXX")" || { echo "mutation-sanity: cannot create a temp file" >&2; exit 2; }
    find "$root" -name '*-selftest.sh' -not -path '*/.git/*' > "$fl" 2> "$fl.err"; frc=$?
    if [[ $frc -ne 0 ]]; then
      echo "mutation-sanity: cannot run: find failed (rc $frc), unreadable path(s): $(sed -e 's/^find: //' -e 's/: [^:]*$//' "$fl.err" | head -n 5 | tr '\n' ' ')" >&2
      rm -f "$fl" "$fl.err"; exit 2
    fi
    while IFS= read -r f; do files+=("${f#"$root"/}"); done < <(sort "$fl"); rm -f "$fl" "$fl.err"
  fi
  kept=(); for f in "${files[@]}"; do skip=0; for x in "${EXCLUDED_FROM_REPO_SCAN[@]}"; do [[ "$f" == "$x" ]] && skip=1; done; [[ $skip -eq 1 ]] || kept+=("$f"); done
  files=("${kept[@]}")
fi
command -v python3 >/dev/null 2>&1 || { echo "mutation-sanity: python3 is required and was not found on PATH" >&2; exit 2; }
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
            if c == "$" and i + 1 < n and s[i + 1] == "'":
                j = i + 2; b = ""
                esc = {"n": "\n", "t": "\t", "\\": "\\", "'": "'", '"': '"', "r": "\r"}
                while j < n and s[j] != "'":
                    if s[j] == "\\" and j + 1 < n: b += esc.get(s[j + 1], s[j:j + 2]); j += 2
                    else: b += s[j]; j += 1
                if j >= n: return None
                w += b; i = j + 1
            elif c == "'":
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
            def common(p):
                n = 0
                while n < min(len(p), len(d)) and p[n] == d[n]: n += 1
                return n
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

def once_assigned(text):
    out = {}
    for m in re.finditer(r"^\s*(?:local\s+|readonly\s+|export\s+)?(\w+)=('([^'$`]*)'|\"([^\"$`\\]*)\")\s*(?:#.*)?$", text, re.M):
        name = m.group(1)
        n = len(re.findall(r"^\s*(?:local\s+|readonly\s+|export\s+)?" + re.escape(name) + r"=", text, re.M))
        n += len(re.findall(r"\bfor\s+" + re.escape(name) + r"\b|\bread\s+(?:-\w+\s+)*" + re.escape(name) + r"\b|\blocal\s+\w*\s*" + re.escape(name) + r"\b(?!=)", text))
        if n == 1: out[name] = m.group(3) if m.group(3) is not None else m.group(4)
    return out

def expand(s, once):
    """Expand $name/${name} from once-assigned literals; None when anything stays unresolved."""
    bad = []
    def rep(m):
        v = once.get(m.group(1) or m.group(2))
        if v is None: bad.append(1); return ""
        return v
    r = re.sub(r"\$(?:\{(\w+)\}|(\w+))", rep, s)
    if bad or "$" in re.sub(r"\\\$", "", r) or "`" in r: return None
    return re.sub(r"\\([\"$`\\])", r"\1", r)

PYARGV3 = re.compile(r"(\w+)\s*,\s*(\w+)\s*,\s*(\w+)\s*=\s*sys\.argv\[(\d+):(\d+)\]")
PYREP = re.compile(r"\.replace\(\s*sys\.argv\[(\d+)\]\s*,\s*sys\.argv\[(\d+)\]")

def fn_body(lines, i):
    out = [lines[i]]
    if re.search(r"\{.*;\s*\}\s*$", lines[i]): return out  # a one-line definition `f() { ...; }` ends on its own line
    for j in range(i + 1, min(i + 40, len(lines))):
        if DEF.match(lines[j]): break
        out.append(lines[j])
        if re.match(r"^\s*\}\s*$", lines[j]) or re.search(r";\s*\}\s*$", lines[j]): break
    return out

def parts_of(tok, params):
    """(text, dyn) -> template parts: ('lit', s) | ('arg', k) | ('var', name)."""
    text, dyn = tok
    if not dyn: return [("lit", text)]
    out, pos = [], 0
    for m in re.finditer(r"\$(?:\{(\w+)\}|(\w+))", text):
        if m.start() > pos: out.append(("lit", text[pos:m.start()]))
        nm = m.group(1) or m.group(2)
        if nm.isdigit(): out.append(("arg", int(nm)))
        elif nm in params: out.append(("arg", params[nm]))
        else: out.append(("var", nm))
        pos = m.end()
    if pos < len(text): out.append(("lit", text[pos:]))
    return out

def compose(tmpl, callargs):
    out = []
    for kind, v in tmpl:
        out += callargs[v - 1] if kind == "arg" and 0 < v <= len(callargs) else ([("var", "?arg%d" % v)] if kind == "arg" else [(kind, v)])
    return out

def evaluate(tmpl, args, once, partial=False):
    """-> string with \\x00 marking unresolved pieces."""
    s = ""
    for kind, v in tmpl:
        if kind == "lit": s += v
        elif kind == "var": s += once.get(v, "\x00")
        else:
            if v > len(args): s += "\x00"; continue
            t, d = args[v - 1]
            if not d: s += t
            else:
                e = expand(t, once)
                if e is None and partial:
                    e = re.sub(r"\$(?:\{(\w+)\}|(\w+))", lambda m: once.get(m.group(1) or m.group(2), "\x00"), t)
                s += e if e is not None else "\x00"
    return s

def file_vars(text):
    """name -> last file-looking literal on its (last) assignment line: the same weak resolution the sed path uses."""
    out = {}
    for m in re.finditer(r"(?:^|[\s;])(?:local\s+|readonly\s+)?(\w+)=(\"[^\"]*\"|'[^']*'|[^\s;]*)", text, re.M):
        l = LIT.findall(m.group(2))
        if l: out[m.group(1)] = l[-1]
    return out

def find_py_helpers(lines):
    hs = {}
    defs = [(i, DEF.match(l)) for i, l in enumerate(lines) if DEF.match(l)]
    for i, m in defs:
        body = fn_body(lines, i); bt = "\n".join(body)
        if "python3" not in bt: continue
        a3 = PYARGV3.search(bt); rp = PYREP.search(bt)
        if a3:
            st = int(a3.group(4)); nm = [a3.group(1), a3.group(2), a3.group(3)]
            fi, oi = st, st + 1
            ni = st + 2
        elif rp:
            oi, ni = int(rp.group(1)), int(rp.group(2))
            om = re.search(r"open\(sys\.argv\[(\d+)\]", bt); fi = int(om.group(1)) if om else 1
        else: continue
        am = re.search(r"-c\s+'[^']*'\s+([^\n]*)", bt)
        if am: argstr = am.group(1)
        else:
            hm = re.search(r"python3\b([^\n]*?)<<", bt)
            if not hm: continue
            argstr = hm.group(1)
        tk = tokens(argstr.strip()) or []
        while tk and not tk[0][1] and tk[0][0].startswith("-"): tk = tk[1:]
        argv = {}
        for k, t in enumerate(tk, 1):
            if t[0] in ("$@", "$*"):
                argv[("rest", k)] = True
                for q in range(k, k + 12): argv[q] = [("arg", q - k + 1)]
                break
            argv[k] = parts_of(t, {})
        if not all(x in argv for x in (fi, oi, ni)): continue
        guarded = bool(re.search(r"not in |\.count\(|sys\.exit|== s\b|!= ", bt))
        hs[m.group(1)] = dict(file=argv[fi], old=argv[oi], new=argv[ni], guarded=guarded, line=i + 1)
    # one level of wrapper, twice (wrapper of wrapper)
    for _ in range(2):
        for i, m in defs:
            if m.group(1) in hs: continue
            body = fn_body(lines, i); bt = "\n".join(body)
            params = {v: int(d) for v, d in re.findall(r'(\w+)="\$\{?(\d)\}?"', bt)}
            for inner, h in list(hs.items()):
                cm = re.search(r"(?:^|[\s(!{])" + re.escape(inner) + r"\s+([^\n]*)", "\n".join(body[1:]) or bt)
                if not cm: continue
                tk = tokens(cm.group(1)) or []
                callargs = [parts_of(t, params) for t in tk]
                w = dict(file=compose(h["file"], callargs), old=compose(h["old"], callargs), new=compose(h["new"], callargs), guarded=h["guarded"], line=i + 1)
                # a real mutator wrapper passes ITS caller's old/new through; `green`/`run` wrappers with fixed arguments are not mutators
                if not all(any(k == "arg" for k, _ in w[r]) for r in ("old", "new")): continue
                hs[m.group(1)] = w
                break
    return hs

def has_comments(path):
    """Only shell/python targets have '#' comments; in markdown/yaml-less text a '#' line is a heading or data."""
    return path.endswith((".sh", ".bash", ".py"))

def mask_comments(text):
    """Blank every comment line (first non-blank char '#', shell and python alike), keeping length and newlines.
    Heredoc bodies and string literals are NOT understood: a '#' line inside one is masked, text after code on a line is not."""
    return "\n".join(" " * len(l) if l.lstrip().startswith("#") else l for l in text.split("\n"))

skipped, scanned = [], 0
noop, checked, unchecked, unhandled, dyn_resolved = [], 0, 0, 0, 0
pynoop, pychecked, pyunchecked, pyguarded_noop, pytotal = [], 0, {}, [], 0
for st in files:
    path = os.path.join(root, st)
    try: lines = open(path, encoding="utf-8", errors="replace").read().split("\n")
    except OSError as e: skipped.append("%s (%s)" % (st, e.strerror or "unreadable")); continue
    scanned += 1
    # inline the lib files the selftest sources, at the source line: a helper there is defined (or REdefined) from that point on, and
    # its call sites below must be read against ITS shape, not against an earlier same-named helper of the selftest itself
    SRC = re.compile(r'^\s*(?:\.|source)\s+"?\$\{?\w+\}?/([^"\s]+\.sh)"?\s*(?:#.*)?$')
    exp, origin, seen = [], [], {st}
    def inline(ls, own, depth):
        for k, l in enumerate(ls):
            exp.append(l); origin.append(k + 1 if own else None)
            m = SRC.match(l)
            if m and depth < 3:
                tgt = resolve(m.group(1), st)
                if tgt and tgt not in seen:
                    seen.add(tgt)
                    try: inline(open(os.path.join(root, tgt), encoding="utf-8", errors="replace").read().split("\n"), False, depth + 1)
                    except OSError: pass
    inline(lines, True, 0)
    lines = exp
    text = "\n".join(lines)
    once = once_assigned(text)
    helpers = {}
    hdefs = {}   # name -> [(defline index, spec or None)] in file order; the definition in force at a call is the last one above it
    for i, ln in enumerate(lines):
        m = DEF.match(ln)
        if not m: continue
        hdefs.setdefault(m.group(1), []).append((i, None))
        body = "\n".join(lines[i:i + 14])
        end = re.search(r"^\s*\}", "\n".join(lines[i + 1:i + 14]), re.M)
        if end: body = "\n".join(lines[i:i + 1]) + "\n" + "\n".join(lines[i + 1:i + 14])[:end.end()]
        rest = re.sub(r"\$\{[^}]*\}|\"[^\"]*\"|'[^']*'", "", ln.split("()", 1)[1]); rest = re.sub(r"#.*$", "", rest).rstrip()
        if rest.count("{") == rest.count("}") and rest.endswith("}"): body = ln   # a one-line helper: its body ends on its own line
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
            hdefs[m.group(1)][-1] = (i, helpers[m.group(1)])
            break
    # helpers that look like mutators but apply python replace/re.sub: counted, not checked
    for i, ln in enumerate(lines):
        m = DEF.match(ln)
        if m and re.match(r"(mut|mutant|mutate)\w*$", m.group(1)) and m.group(1) not in helpers: unhandled += 1
    pyh = find_py_helpers(lines); fvars = file_vars(text)
    inbody = set()
    for i, l in enumerate(lines):
        if DEF.match(l): inbody.update(range(i + 1, i + len(fn_body(lines, i))))
    if os.environ.get("MUTSAN_DEBUG"): print("PYH %s %s" % (st, sorted(pyh)), file=sys.stderr)
    for name, h in pyh.items():
        if name in helpers: continue
        for i, ln in enumerate(lines):
            if origin[i] is None or i in inbody or DEF.match(ln) or not re.match(r"^\s*" + re.escape(name) + r"\s", ln): continue
            pytotal += 1
            def why(r):
                pyunchecked[r] = pyunchecked.get(r, 0) + 1
                if os.environ.get("MUTSAN_DEBUG"): print("PYUNCHECKED %s:%d %s: %s :: %s" % (st, origin[i], name, r, ln.strip()[:110]), file=sys.stderr)
            tk = tokens(ln.strip())
            if not tk or tk[0][0] != name: why("call not parseable on one line"); continue
            args = tk[1:]
            f = evaluate(h["file"], args, {**fvars, **once}, True); o = evaluate(h["old"], args, once); n = evaluate(h["new"], args, once)
            if "\x00" in o or "\x00" in n: why("old/new built from run-time variables"); continue
            if o == "": why("empty old string"); continue
            tail = f.rsplit("\x00", 1)[-1].lstrip("/")
            target = resolve(tail, st) if tail and "." in os.path.basename(tail) else None
            if target is None: why("target file is a run-time variable / not a repo file"); continue
            body = open(os.path.join(root, target), "rb").read().decode("utf-8", "replace")
            # CRLF target: a python helper reading in text mode sees \n, so both sides are normalised to \n (never a false no-op)
            body = body.replace("\r\n", "\n"); o = o.replace("\r\n", "\n"); n = n.replace("\r\n", "\n")
            pychecked += 1
            if o == n and o in body: why("old == new (a deliberate no-op control)"); pychecked -= 1; continue
            if o not in body:
                rec = (st, origin[i], name, o[:60], target, "old string absent")
                (pyguarded_noop if h["guarded"] else pynoop).append(rec)
            elif has_comments(target) and o not in mask_comments(body):
                rec = (st, origin[i], name, o[:60], target, "old string only on comment lines")
                (pyguarded_noop if h["guarded"] else pynoop).append(rec)
    for name, dl in hdefs.items():
        if name in pyh and name not in helpers: continue
        if not any(sp for _, sp in dl) and not re.match(r"(mut|mutant|mutate)\w*$", name): continue
        for i, ln in enumerate(lines):
            if origin[i] is None or DEF.match(ln) or not re.match(r"^\s*" + re.escape(name) + r"\s", ln): continue
            # the definition in force at this call: the last one above it (a sourced lib may redefine the helper with another shape)
            inforce = [sp for d, sp in dl if d < i]
            spec = inforce[-1] if inforce else None
            if spec is None:   # shape not determinable (no sed of a positional arg in its body, or no definition above the call)
                unchecked += 1; continue
            idx, ere, lits, defline = spec
            lit = lits[0] if lits else None
            target = next((t for t in (resolve(l, st) for l in lits) if t), None)
            tk = tokens(ln.strip())
            if not tk or len(tk) <= idx or tk[0][0] != name: unchecked += 1; continue
            expr, dyn = tk[idx]
            if dyn and target is not None:
                ex = expand(expr, once)
                if ex is not None: expr, dyn = ex, False; dyn_resolved += 1
            if dyn or target is None:
                unchecked += 1
                if os.environ.get('MUTSAN_DEBUG'): print('UNCHECKED %s:%d %s dyn=%s lit=%s' % (st, origin[i], name, dyn, lit), file=sys.stderr)
                continue
            old = open(os.path.join(root, target), "rb").read()
            r = subprocess.run(["sed"] + (["-E"] if ere else []) + [expr, os.path.join(root, target)], capture_output=True)
            checked += 1
            if r.returncode != 0: noop.append((st, origin[i], name, expr, target, "invalid sed expression"))
            elif r.stdout == old: noop.append((st, origin[i], name, expr, target, "no-op mutation"))
            elif r.stdout != old and has_comments(target):
                # comment-only: the same expression over the target with comment lines blanked changes nothing
                masked = mask_comments(old.decode("utf-8", "replace")).encode("utf-8", "replace")
                r2 = subprocess.run(["sed"] + (["-E"] if ere else []) + [expr], input=masked, capture_output=True)
                if r2.returncode == 0 and r2.stdout == masked: noop.append((st, origin[i], name, expr, target, "comment-only mutation"))
for st, ln, name, expr, target, why in noop:
    print("%s: %s:%d %s %r -> %s" % (why, st, ln, name, expr, target))
print("mutation-sanity: %d checked, %d no-op/invalid, %d unchecked (dynamic target/expression), %d python-style mutators not handled" % (checked, len(noop), unchecked, unhandled))
for st, ln, name, old, target, why in pynoop:
    print("python no-op mutation (%s): %s:%d %s %r -> %s" % (why, st, ln, name, old, target))
for st, ln, name, old, target, why in pyguarded_noop:
    print("python no-op mutation, helper aborts on it (%s): %s:%d %s %r -> %s" % (why, st, ln, name, old, target))
print("mutation-sanity(python): %d call sites, %d checked, %d vacuous (unguarded helper), %d aborting (guarded helper), %d unchecked%s" % (
    pytotal, pychecked, len(pynoop), len(pyguarded_noop), sum(pyunchecked.values()),
    "".join("; %d %s" % (v, k) for k, v in sorted(pyunchecked.items()))))
def pct(a, b): return "%.1f" % (100.0 * a / b) if b else "n/a"
print("mutation-sanity(coverage): sed checked %d of %d sites (%s%%); python checked %d of %d sites (%s%%)" % (
    checked, checked + unchecked, pct(checked, checked + unchecked), pychecked, pytotal, pct(pychecked, pytotal)))
print("mutation-sanity(sed dynamic): %d dynamic expressions resolved from once-assigned literals" % dyn_resolved)
if skipped or scanned == 0:
    print("mutation-sanity: cannot run: %s" % ("unreadable/missing selftest(s): " + ", ".join(skipped) if skipped else "no selftest file to scan"), file=sys.stderr)
    sys.exit(2)
sys.exit(1 if noop or pynoop or pyguarded_noop else 0)
PY
