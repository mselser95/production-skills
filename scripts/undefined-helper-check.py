#!/usr/bin/env python3
"""Static check: a command word in a shell selftest that nothing defines.

The defect class (PR #219): a selftest CALLED A SHELL FUNCTION THAT IS NOT
DEFINED. bash printed "command not found", the cases behind it never ran and
the suite ended green. This tool tokenizes each shell file, lists the words in
command position and reports one that is none of:
  (a) a function defined in the file or in a file it sources,
  (b) a shell builtin / keyword / external command of the CI image (the
      committed snapshot CI_COMMANDS, taken from `compgen -c` in ps-ci),
  (c) a tool that legitimately lives only in another image (OTHER_IMAGE_TOOLS).
A file that sources something this tool cannot resolve is reported as
UNRESOLVED and its findings are not trusted (the helper may live there).

usage: undefined-helper-check.py [--root DIR] [--ci-commands FILE] [--report]
                                 [--files F...]
exit 0: no finding.  exit 1: at least one finding.  --report always exits 0.
"""
import bisect
import os
import re
import sys

# Tools that exist only inside other images (the module selftests drive them
# through PATH shims, or guard on `command -v`). Each entry is justified.
OTHER_IMAGE_TOOLS = {
    # installed by node_modules/.bin, put on PATH by the e2e selftests that
    # run them (the tier is opt-in, off the default image)
    "playwright", "vite",
    # macOS-only tools of benchmarks/eval/selftest.sh sections that return
    # early unless PLATFORM is Darwin
    "defaults", "launchctl", "osascript", "pbcopy", "pbpaste", "xattr",
    # linux xattr twin, used only in the branch guarded by `command -v setfattr`
    "getfattr",
    # a PATH shim the selftest writes itself (gate-run-cached-selftest.sh:72)
    "chatty.sh",
}

KEYWORDS = {"if", "then", "else", "elif", "fi", "while", "until", "do", "done",
            "for", "select", "case", "esac", "in", "function", "time", "!",
            "{", "}", "[[", "]]"}
CMD_AFTER = {"if", "then", "else", "elif", "while", "until", "do", "!", "time",
             "{"}
WRAPPERS = {"exec", "nohup", "sudo", "xargs", "env", "nice", "setsid",
            "timeout", "stdbuf", "command"}
ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*(\[[^\]]*\])?\+?=")
NAME = re.compile(r"^[A-Za-z_][A-Za-z0-9_.:+-]*$")
SRC_WORDS = {"source", "."}


class Lexer:
    def __init__(self, text):
        self.s = text
        self.n = len(text)
        self._nl = None
        self.cmds = []        # (word, line) for command-position literal words
        self.defs = set()
        self.sources = []     # (raw word, line, literal-tail or None)
        self.eval_seen = False
        self.probed = set()

    def line(self, i):
        if self._nl is None:
            self._nl = [m.start() for m in re.finditer("\n", self.s)]
        return bisect.bisect_left(self._nl, i) + 1

    # -- word reading ------------------------------------------------------
    def read_word(self, i):
        """Read one word. Returns (text, dynamic, i). Recurses into $( ) and
        backticks so commands inside them are collected."""
        s, n = self.s, self.n
        out = []
        dyn = False
        while i < n:
            c = s[i]
            if c in " \t\n;&|()<>":
                if c in "<>" and i + 1 < n and s[i + 1] == "(" and not out:
                    pass
                if c == "(" and out and out[-1] in "=+" and False:
                    pass
                break
            if c == "\\":
                if i + 1 < n and s[i + 1] != "\n":
                    out.append(s[i + 1])
                i += 2
                continue
            if c == "'":
                j = s.find("'", i + 1)
                j = n if j < 0 else j
                out.append(s[i + 1:j])
                dyn = dyn or False
                i = j + 1
                out.append("")
                continue
            if c == '"':
                i, txt = self.read_dq(i + 1)
                out.append(txt)
                continue
            if c == "$":
                i2, kind = self.read_dollar(i)
                out.append("\0")
                dyn = True
                i = i2
                continue
            if c == "`":
                i = self.read_backtick(i + 1)
                out.append("\0")
                dyn = True
                continue
            out.append(c)
            i += 1
        return "".join(out), dyn, i

    def read_dq(self, i):
        s, n = self.s, self.n
        out = []
        while i < n and s[i] != '"':
            c = s[i]
            if c == "\\":
                out.append(s[i + 1] if i + 1 < n else "")
                i += 2
            elif c == "$":
                i, _ = self.read_dollar(i)
                out.append("\0")
            elif c == "`":
                i = self.read_backtick(i + 1)
                out.append("\0")
            else:
                out.append(c)
                i += 1
        return i + 1, "".join(out)

    def read_dollar(self, i):
        s, n = self.s, self.n
        if i + 1 >= n:
            return i + 1, "lit"
        d = s[i + 1]
        if d == "(":
            if s.startswith("$((", i):
                j = self.skip_arith(i + 3)
                return j, "arith"
            j = self.parse_list(i + 2, ")")
            return j, "cmd"
        if d == "{":
            return self.skip_brace(i + 2), "param"
        if d == "'":
            j = i + 2
            while j < n and s[j] != "'":
                j += 2 if s[j] == "\\" else 1
            return j + 1, "ansi"
        if d == '"':
            j, _ = self.read_dq(i + 2)
            return j, "locale"
        m = re.compile(r"[A-Za-z_][A-Za-z0-9_]*|[0-9@*#?$!\-]").match(s, i + 1)
        return (m.end() if m else i + 1), "var"

    def skip_arith(self, i):
        depth = 1
        s, n = self.s, self.n
        while i < n and depth:
            if s.startswith("))", i) and depth == 1:
                return i + 2
            if s[i] == "(":
                depth += 1
            elif s[i] == ")":
                depth -= 1
            i += 1
        return i

    def skip_brace(self, i):
        """After '${': skip to the matching '}', honouring quotes and nested
        expansions (a nested $( ) is parsed so its commands count)."""
        s, n = self.s, self.n
        depth = 1
        while i < n and depth:
            c = s[i]
            if c == "\\":
                i += 2
                continue
            if c == "'":
                j = s.find("'", i + 1)
                i = (n if j < 0 else j) + 1
                continue
            if c == '"':
                i, _ = self.read_dq(i + 1)
                continue
            if c == "$" and i + 1 < n and s[i + 1] in "({":
                i, _ = self.read_dollar(i)
                continue
            if c == "`":
                i = self.read_backtick(i + 1)
                continue
            if c == "{":
                depth += 1
            elif c == "}":
                depth -= 1
            i += 1
        return i

    def read_backtick(self, i):
        s, n = self.s, self.n
        j = i
        while j < n and s[j] != "`":
            j += 2 if s[j] == "\\" else 1
        sub = Lexer(s[i:j])
        sub.parse_list(0, None)
        base = self.line(i) - 1
        self.cmds += [(w, ln + base) for w, ln in sub.cmds]
        self.defs |= sub.defs
        self.sources += [(a, ln + base, b) for a, ln, b in sub.sources]
        return j + 1

    # -- command list ------------------------------------------------------
    def parse_list(self, i, end):
        """Parse commands until the unmatched `end` char (')') or EOF.
        Returns the index after it."""
        s, n = self.s, self.n
        cmdpos = True
        heredocs = []          # pending (delim, strip_tabs)
        case_stack = []        # True = expecting a pattern
        dbr = False            # inside [[ ... ]]
        skip_args = False      # rest of the command is not command position
        wrapper = False
        wrapper_name = ""
        case_pending = False
        wrapper_arg = False
        fn_next = False
        for_mode = False
        while i < n:
            c = s[i]
            if c == "\n":
                i += 1
                for delim, strip in heredocs:
                    i = self.skip_heredoc(i, delim, strip)
                heredocs = []
                if not (case_stack and case_stack[-1]):
                    cmdpos = True
                    skip_args = False
                    wrapper = False
                    for_mode = False
                continue
            if c in " \t":
                i += 1
                continue
            if c == "\\" and i + 1 < n and s[i + 1] == "\n":
                i += 2
                continue
            if c == "#":
                while i < n and s[i] != "\n":
                    i += 1
                continue
            in_pat = bool(case_stack and case_stack[-1])
            if c == ")":
                if in_pat:
                    case_stack[-1] = False
                    cmdpos = True
                    skip_args = False
                    i += 1
                    continue
                if end == ")":
                    return i + 1
                cmdpos = True
                i += 1
                continue
            if in_pat:
                if c == "(":
                    i += 1
                    continue
                if c == ";" or c == "|":
                    i += 1
                    continue
                w, dyn, i2 = self.read_word(i)
                i = i2 if i2 > i else i + 1
                if w == "esac":
                    case_stack.pop()
                    cmdpos = False
                continue
            if dbr:
                w, dyn, i2 = self.read_word(i) if c not in "<>&|();" else (c, False, i + 1)
                if i2 == i:
                    i2 = i + 1
                i = i2
                if w == "]]":
                    dbr = False
                    cmdpos = False
                continue
            if s.startswith(";;", i) or s.startswith(";&", i):
                if case_stack:
                    case_stack[-1] = True
                    i += 2
                    if i < n and s[i] == "&":
                        i += 1
                    continue
            if c in ";&|":
                j = i + 1
                if s.startswith("&>", i):
                    # &> file redirect
                    j = i + 2
                    if j < n and s[j] == ">":
                        j += 1
                    w, _, j = self.read_word(self.skip_ws(j))
                    i = j
                    continue
                if s.startswith(">&", i):
                    pass
                while j < n and s[j] in "&|;" and not (s[i] == ";" and s[j] != ";"):
                    if s[j] in "&|":
                        j += 1
                    else:
                        break
                i = j
                cmdpos = True
                skip_args = False
                wrapper = False
                for_mode = False
                continue
            if c in "<>":
                i = self.read_redirect(i, heredocs)
                continue
            if c == "(":
                if s.startswith("((", i) and (cmdpos or skip_args):
                    i = self.skip_arith(i + 2)
                    cmdpos = False
                    continue
                i += 1
                cmdpos = True
                continue
            # a word
            start = i
            w, dyn, i = self.read_word(i)
            if i == start:
                i += 1
                continue
            # fd redirect like 2>file : digits glued to < or >
            if w.isdigit() and i < n and s[i] in "<>":
                i = self.read_redirect(i, heredocs)
                continue
            if fn_next:
                fn_next = False
                self.defs.add(w)
                # optional () after the name
                k = self.skip_ws(i)
                if s.startswith("()", k):
                    i = k + 2
                cmdpos = True
                continue
            if not cmdpos or skip_args:
                if for_mode and w in ("in", "do"):
                    pass
                if w == "in" and case_stack == [] and False:
                    pass
                self._arg(w, dyn)
                if ASSIGN.match(w) and w.endswith("=") and s.startswith("(", i):
                    i = self.skip_parens(i)
                # `case X in` -> enter pattern mode
                if w == "in" and case_pending:
                    case_pending = False
                    case_stack.append(True)
                    skip_args = False
                if w == "]]":
                    dbr = False
                continue
            # command position
            if w == "case" and not dyn:
                case_pending = True
                cmdpos = False
                skip_args = True
                continue
            if w in ("for", "select") and not dyn:
                cmdpos = False
                skip_args = True
                continue
            if w == "function" and not dyn:
                fn_next = True
                continue
            if w == "[[" and not dyn:
                dbr = True
                cmdpos = False
                continue
            if w in CMD_AFTER and not dyn:
                continue
            if w in ("fi", "done", "esac", "}") and not dyn:
                cmdpos = False
                continue
            if w == "]]" and not dyn:
                cmdpos = False
                continue
            # name() { ... } definition
            k = self.skip_ws(i)
            if (not dyn and NAME.match(w) and s.startswith("(", k)
                    and s[self.skip_ws(k + 1):self.skip_ws(k + 1) + 1] == ")"):
                self.defs.add(w)
                i = self.skip_ws(k + 1) + 1
                cmdpos = True
                continue
            if ASSIGN.match(w) and not (dyn and "\0" in w.split("=", 1)[0]):
                # array assignment: name=( ... ) -> skip body
                if w.endswith("=") and s.startswith("(", i):
                    i = self.skip_parens(i)
                continue  # still command position
            if dyn and w.startswith("\0"):
                cmdpos = False
                continue
            if wrapper:
                if wrapper_arg:
                    wrapper_arg = False
                    continue
                if w in ("-u", "-C", "-S", "-k", "-s") and wrapper_name == "env" or \
                        w in ("-k", "-s") and wrapper_name == "timeout" or \
                        w in ("-n",) and wrapper_name == "nice":
                    wrapper_arg = True
                    continue
                if w.startswith("-") or ASSIGN.match(w) or w.isdigit():
                    continue
                wrapper = False
            if w in SRC_WORDS and not dyn:
                self._source(i)
            if w == "eval" and not dyn:
                self.eval_seen = True
            self.cmds.append((w, self.line(start)))
            if w in WRAPPERS and not dyn:
                wrapper = True
                wrapper_name = w
                wrapper_arg = False
                if w == "command":
                    # `command -v x` / `command -p x`: lookups, not calls
                    wrapper = False
                    skip_args = True
                cmdpos = True
                continue
            cmdpos = False
        return i

    def _arg(self, w, dyn):
        pass

    def skip_ws(self, i):
        while i < self.n and self.s[i] in " \t":
            i += 1
        return i

    def skip_parens(self, i):
        s, n = self.s, self.n
        depth = 0
        while i < n:
            c = s[i]
            if c == "#" and i > 0 and s[i - 1] in " \t\n":
                while i < n and s[i] != "\n":
                    i += 1
                continue
            if c == "\\":
                i += 2
                continue
            if c == "'":
                j = s.find("'", i + 1)
                i = (n if j < 0 else j) + 1
                continue
            if c == '"':
                i, _ = self.read_dq(i + 1)
                continue
            if c == "$" and i + 1 < n and s[i + 1] == "(":
                i, _ = self.read_dollar(i)
                continue
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
                if depth == 0:
                    return i + 1
            i += 1
        return i

    def read_redirect(self, i, heredocs):
        s, n = self.s, self.n
        if s.startswith("<(", i) or s.startswith(">(", i):
            return self.parse_list(i + 2, ")")
        if s.startswith("<<<", i):
            j = i + 3
        elif s.startswith("<<", i):
            j = i + 2
            strip = False
            if j < n and s[j] == "-":
                strip = True
                j += 1
            j = self.skip_ws(j)
            k = j
            w, dyn, k = self.read_word(j)
            # the delimiter is read raw (quotes removed)
            heredocs.append((w.replace("\0", ""), strip))
            return k
        else:
            j = i + 1
            if j < n and s[j] in "&|>":
                j += 1
        j = self.skip_ws(j)
        if j < n and s[j] == "(":
            return self.parse_list(j + 1, ")")
        w, dyn, k = self.read_word(j)
        return k if k > j else j + 1

    def skip_heredoc(self, i, delim, strip):
        s, n = self.s, self.n
        while i < n:
            j = s.find("\n", i)
            j = n if j < 0 else j
            line = s[i:j]
            if strip:
                line = line.lstrip("\t")
            if line == delim:
                return j + 1
            i = j + 1
        return n

    def _source(self, i):
        """Capture the literal tail of the word following source / '.'."""
        k = self.skip_ws(i)
        save = (len(self.cmds), set(self.defs))
        w, dyn, _ = self.read_word(k)
        self.sources.append((w, self.line(k), w))


def literal_tail(w):
    """'\0/../lib/x.sh' -> '../lib/x.sh'; '' when nothing literal remains."""
    if "\0" in w:
        w = w.rsplit("\0", 1)[1]
        # a `$(dirname ..)` or `${..}` expansion followed by a literal path
        if not w.startswith("/"):
            return ""
        w = w.lstrip("/")
    return w


def analyse(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        text = f.read()
    lx = Lexer(text)
    lx.parse_list(0, None)
    # Functions lifted at run time (eval "$(sed -n '/^f() {/,/^}/p' ...)", a
    # generated lib file): the `name()` text is the evidence they exist.
    # A tool the file itself probes for (`command -v X`, `type X`, `which X`)
    # is a conditional dependency the author guards, not an undefined helper.
    lx.probed = set(re.findall(
        r"(?:command\s+-[vV]|type(?:\s+-[A-Za-z])?|which|hash)\s+[\"']?([A-Za-z_][\w.+-]*)", text))
    lx.defs |= set(re.findall(r"(?<![\w$])([A-Za-z_][A-Za-z0-9_]*)\(\)", text))
    return lx


class Repo:
    def __init__(self, root):
        self.root = root
        self.cache = {}
        self.closures = {}
        self.by_base = {}
        for dp, dn, fn in os.walk(root):
            dn[:] = [d for d in dn if d not in (".git", ".wt", "node_modules")]
            for f in fn:
                if f.endswith(".sh"):
                    self.by_base.setdefault(f, []).append(os.path.join(dp, f))

    def get(self, p):
        p = os.path.normpath(p)
        if p not in self.cache:
            self.cache[p] = analyse(p)
        return self.cache[p]

    def resolve(self, frm, w):
        """Return an existing path for a source word or None."""
        tail = literal_tail(w)
        if not tail or not tail.endswith(".sh"):
            return None
        cands = []
        d = os.path.dirname(frm)
        for base in (d, self.root):
            cands.append(os.path.join(base, tail))
        for c in cands:
            if os.path.isfile(c):
                return os.path.normpath(c)
        # fall back: a unique repo file whose path ends with the literal tail
        t = os.path.normpath(tail).lstrip("./")
        hits = [p for p in self.by_base.get(os.path.basename(t), [])
                if p.endswith(os.sep + t) or os.path.relpath(p, self.root) == t]
        if len(hits) == 1:
            return hits[0]
        return None

    def closure(self, path):
        """defs of path + everything it sources; list of unresolved sources."""
        key = os.path.normpath(path)
        if key in self.closures:
            return self.closures[key]
        self.closures[key] = self._closure(path)
        return self.closures[key]

    def _closure(self, path):
        seen, defs, unresolved = set(), set(), []
        stack = [os.path.normpath(path)]
        while stack:
            p = stack.pop()
            if p in seen:
                continue
            seen.add(p)
            lx = self.get(p)
            defs |= lx.defs
            for raw, ln, _ in lx.sources:
                r = self.resolve(p, raw)
                if r:
                    stack.append(r)
                else:
                    unresolved.append((os.path.relpath(p, self.root), ln,
                                       raw.replace("\0", "$")))
        return defs, unresolved, seen


def targets(root):
    out = []
    for dp, dn, fn in os.walk(root):
        dn[:] = [d for d in dn if d not in (".git", ".wt", "node_modules")]
        rel = os.path.relpath(dp, root)
        for f in fn:
            if not f.endswith(".sh"):
                continue
            if "selftest" in f or (rel + "/").startswith("scripts/tests/"):
                out.append(os.path.join(dp, f))
    return sorted(out)


def load_ci(path):
    with open(path) as f:
        return {ln.strip() for ln in f if ln.strip()}


def main(argv):
    root, ci_file, report, files = os.getcwd(), None, False, []
    no_global = False
    a = list(argv)
    while a:
        x = a.pop(0)
        if x == "--root":
            root = a.pop(0)
        elif x == "--ci-commands":
            ci_file = a.pop(0)
        elif x == "--no-global":
            no_global = True
        elif x == "--report":
            report = True
        elif x == "--files":
            files = a
            a = []
    if ci_file is None:
        ci_file = os.path.join(root, "scripts", "undefined-helper-ci-commands.txt")
    ci = load_ci(ci_file) | KEYWORDS | set(OTHER_IMAGE_TOOLS)
    repo = Repo(root)
    scan = [os.path.join(root, f) if not os.path.isabs(f) else f for f in files] \
        or targets(root)
    # every scanned file (and every lib it sources) is checked against the
    # union of definitions of each root that reaches it
    reach = {}
    info = {}
    for t in scan:
        defs, unres, seen = repo.closure(t)
        info[t] = (defs, unres)
        for p in seen:
            reach.setdefault(p, []).append(defs)
    # A file that lifts code at run time (eval, a source it cannot resolve)
    # may get its helper from any non-test script: it is checked against the
    # functions of all of them. Exact for every other file.
    global_defs = set()
    for paths in repo.by_base.values():
        for q in paths:
            rq = os.path.relpath(q, root)
            if "selftest" not in rq and not rq.startswith("scripts/tests/"):
                global_defs |= repo.get(q).defs
    findings, unresolved_files = [], {}
    dynamic_files = set()
    checked = set()
    for t in scan:
        for p in sorted(repo.closure(t)[2]):
            if p in checked:
                continue
            checked.add(p)
            lx = repo.get(p)
            defs = set()
            for d in reach.get(p, [lx.defs]):
                defs |= d
            defs |= lx.defs | lx.probed
            unres = repo.closure(p)[1]
            dynamic = bool(unres) or any(repo.get(q).eval_seen for q in repo.closure(p)[2])
            if dynamic and not no_global:
                defs |= global_defs
                dynamic_files.add(os.path.relpath(p, root))
            for w, ln in lx.cmds:
                if (w in defs or w in ci or "/" in w or "\0" in w
                        or w == "" or ASSIGN.match(w)):
                    continue
                rel = os.path.relpath(p, root)
                findings.append((rel, ln, w, False))
            if unres:
                unresolved_files[os.path.relpath(p, root)] = unres
    findings = sorted(set(findings))
    trusted = [f for f in findings if not f[3]]
    if report:
        print("files scanned: %d (dynamic: %d)" % (len(checked), len(dynamic_files)))
        for rel, ln, w, u in findings:
            print("%s:%d  %s%s" % (rel, ln, w, "  [file has unresolved source]" if u else ""))
        for rel, unres in sorted(unresolved_files.items()):
            for r, ln, raw in unres:
                print("UNRESOLVED %s:%d source %s" % (r, ln, raw))
        return 0
    for rel, ln, w, u in trusted:
        sys.stderr.write("undefined-helper: %s:%d command '%s' is neither defined "
                         "nor a known command\n" % (rel, ln, w))
    print("undefined-helper-check: %d file(s), %d finding(s)" % (len(checked), len(trusted)))
    return 1 if trusted else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
