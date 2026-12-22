#!/usr/bin/env python3
"""Static check: a command word in a shell selftest that nothing defines.

The defect class (PR #219): a selftest CALLED A SHELL FUNCTION THAT IS NOT
DEFINED. bash printed "command not found", the cases behind it never ran and
the suite ended green. This tool tokenizes each shell file (strings, here-docs,
comments, case patterns, arrays, [[ ]] are not commands) and reports:
  undef   a word in command position that is none of (a) a function defined,
          by the lexer's real `name()` / `function name` definitions, in the
          file or a file it sources, (b) a builtin/keyword/external command
          of the CI image (the committed snapshot, scripts/
          undefined-helper-ci-commands.txt), (c) a tool in OTHER_IMAGE_TOOLS,
          (d) a tool the file itself probes (`command -v X`, `type X`).
  early   a top-level call (outside every function body) of a function the
          file defines only LATER (a real command-not-found).
  arg     a function that runs one of its arguments as a command ("$1",
          "$@", "$fn" with fn="$2", also after `shift`), called with an
          undefined NAME in that position (the `dispatch _okfn` shape).
  untok   the tokenizer lost its place (unclosed here-doc / quote / $( )).
          Fail closed: it is a finding.
A file that lifts code at run time (`eval "$(sed -n '/^f() {/,/^}/p' x.sh)"`,
`. "$tmp/lib.sh"`) defines the names its sed/awk ranges spell and what the
literal .sh files it names define; a lift it cannot tie to either is printed
as `unresolved-lift file:line` and counted in the summary (never widened).

Masked set: the CI snapshot holds names that are also plausible helper names
(`test` `wait` `kill` `time` `type` are builtins/keywords anyway; `make` `go`
`join` `link` are real tools there). An undefined helper called exactly that
is masked. The gate does not diff the snapshot against the image (no docker in
a fast gate): retake it when ps-ci changes.

Named limits (out of static reach): a helper defined only inside `if false`
or any branch not taken; a name built at run time ("$prefix_x"); a function
passed through TWO layers of dispatch; an early call that reaches the late
definition THROUGH another function (`g() { h; }; g; h() {}`: a name-keyed walk
reported 30 false findings on redefined helpers such as `fail()`); a helper called only via `trap`
or `xargs bash -c`; a definition a here-doc writes into a file the selftest
later runs (only `/^name() {/` sed ranges and `eval "name() ..."` are seen).

usage: undefined-helper-check.py [--root DIR] [--ci-commands FILE] [--report]
                                 [--files F...]
exit 0: no finding.  exit 1: a finding.  exit 2: unreadable file / bad
environment (one line, no traceback).  --report always exits 0.
"""
import bisect
import os
import re
import sys

# Tools that exist only inside other images (the module selftests drive them
# through PATH shims, or guard on `command -v`). Each entry is justified.
KNOWN_MUTANT_LIB = "scripts/tests/lib/mutant.sh"   # the one shared lib a variable source may name (see Lexer._var_source)
OTHER_IMAGE_TOOLS = {
    # installed by node_modules/.bin, put on PATH by the e2e selftests that
    # run them (the tier is opt-in, off the default image)
    "playwright", "vite",
    # scripts/tests/lib/mutant.sh `node --check`: reached only for a planted .mjs/.js mutant, which no CI-image suite plants
    # (the lib became visible to this check once a source through a variable resolves to it)
    "node",
    # macOS-only tools of benchmarks/eval/selftest.sh sections that return
    # early unless PLATFORM is Darwin
    "defaults", "launchctl", "osascript", "pbcopy", "pbpaste", "xattr",
    # linux xattr twin, used only in the branch guarded by `command -v setfattr`
    "getfattr",
    # the manual kill-durability mutants lane (scripts/tests/kill-durability-crud-mutants.sh): docker host only,
    # guarded by `command -v docker`, not in the CI selftest image
    "docker",
    # a PATH shim the selftest writes itself (gate-run-cached-selftest.sh:72)
    "chatty.sh",
    # a PATH shim written into $C/bin at run time (gate-run-cached-selftest.sh:835)
    "burst.sh",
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
PROBERS = {"type", "which", "hash", "command"}


class Lexer:
    def __init__(self, text):
        self.s = text
        self.n = len(text)
        self._nl = None
        self.cmds = []        # (word, line) for command-position literal words
        self.defs = set()
        self.sources = []     # (raw word, line, literal-tail or None)
        self.eval_seen = False
        self.eval_sites = []  # lines of `eval` (a lift of code at run time)
        self.probed = set()   # words the file probes: `command -v X`, `type X`
        self.defpos = {}      # function name -> offset of its definition
        self.deflines = {}    # function name -> first definition line
        self.untok = []       # (line, what): the tokenizer lost its place
        self.fn_depth = 0     # inside a function body (shared with $( ) recursion)
        self.fstack = []      # per open function body: its name and what it invokes
        self.dispatch = {}    # function -> absolute arg positions it runs as a command
        self.lifted = set()

    def define(self, name, line, pos=None):
        self.defs.add(name)
        if pos is not None:
            self.defpos.setdefault(name, pos)
        self.deflines.setdefault(name, line)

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
                if j < 0:
                    self.untok.append((self.line(i), "unclosed single quote"))
                    j = n
                out.append(s[i + 1:j])
                dyn = dyn or False
                i = j + 1
                out.append("")
                continue
            if c == '"':
                i, txt = self.read_dq(i + 1)
                if "\0" in txt:
                    dyn = True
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
        if i >= n:
            self.untok.append((self.line(n - 1), "unclosed double quote"))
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
        if j >= n:
            self.untok.append((self.line(i), "unclosed backtick"))
        sub = Lexer(s[i:j])
        sub.fn_depth = self.fn_depth
        sub.fstack = self.fstack
        sub.parse_list(0, None)
        base = self.line(i) - 1
        self.cmds += [[w, ln + base, a, t, None, e] for w, ln, a, t, _p, e in sub.cmds]
        self.defs |= sub.defs
        for k, v in sub.deflines.items():
            self.deflines.setdefault(k, v + base)
        self.probed |= sub.probed
        self.eval_sites += [ln + base for ln in sub.eval_sites]
        self.untok += [(ln + base, w) for ln, w in sub.untok]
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
        cur = None             # the command entry whose arguments are being read
        cur_name = ""
        pending_fn = ""        # a function was just defined: the next `{` opens its body
        braces = []            # '{' kinds: the function name, or "" for a plain group
        while i < n:
            c = s[i]
            if c == "\n":
                i += 1
                for delim, strip, hl in heredocs:
                    i = self.skip_heredoc(i, delim, strip, hl)
                heredocs = []
                if not (case_stack and case_stack[-1]):
                    cmdpos = True
                    skip_args = False
                    wrapper = False
                    for_mode = False
                    cur = None
                continue
            if c in " \t":
                i += 1
                continue
            if c == "\\" and i + 1 < n and s[i + 1] == "\n":
                i += 2
                continue
            if c == "#" and not (dbr and i > 0 and s[i - 1] not in " \t\n"):
                while i < n and s[i] != "\n":
                    i += 1
                continue
            in_pat = bool(case_stack and case_stack[-1])
            if c == ")":
                if in_pat:
                    case_stack[-1] = False
                    cmdpos = True
                    skip_args = False
                    cur = None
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
                cur = None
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
                cur = None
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
                self.define(w, self.line(start), start)
                pending_fn = w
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
                if cur is not None:
                    cur[2].append((w, dyn))
                    if cur_name == "shift" and w.isdigit():
                        self.shift_by(int(w) - 1)
                    if not dyn and not w.startswith("-") and NAME.match(w) and (
                            cur_name in ("type", "which", "hash")
                            or cur_name == "command" and cur[2][0][0] in ("-v", "-V")):
                        self.probed.add(w)
                if ASSIGN.match(w) and not (dyn and "\0" in w.split("=", 1)[0]):
                    self.note_assign(w, s[start:i])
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
            if w == "{" and not dyn:
                braces.append(pending_fn)
                if pending_fn:
                    self.fn_depth += 1
                    self.fstack.append({"name": pending_fn, "shifts": 0, "assign": {}, "inv": set()})
                pending_fn = ""
                continue
            if w in CMD_AFTER and not dyn:
                continue
            if w == "}" and not dyn and braces:
                kind = braces.pop()
                if kind:
                    self.fn_depth -= 1
                    info = self.fstack.pop()
                    if info["inv"]:
                        self.dispatch.setdefault(kind, set()).update(info["inv"])
                cmdpos = False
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
                self.define(w, self.line(start), start)
                pending_fn = w
                i = self.skip_ws(k + 1) + 1
                cmdpos = True
                continue
            if ASSIGN.match(w) and not (dyn and "\0" in w.split("=", 1)[0]):
                # array assignment: name=( ... ) -> skip body
                if w.endswith("=") and s.startswith("(", i):
                    i = self.skip_parens(i)
                self.note_assign(w, s[start:i])
                continue  # still command position
            if dyn and w.startswith("\0"):
                self.note_invocation(s[start:i])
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
                self.eval_sites.append(self.line(start))
            if w == "shift" and not dyn:
                self.shift_by(1)
            pending_fn = ""
            cur = [w, self.line(start), [], self.fn_depth == 0, start,
                   self.fstack[-1]["name"] if self.fstack else ""]
            cur_name = w
            self.cmds.append(cur)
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
        if end == ")":
            self.untok.append((self.line(n - 1), "unclosed $( ) or ( )"))
        return i

    def shift_by(self, k):
        if self.fstack:
            self.fstack[-1]["shifts"] += k

    def note_assign(self, w, raw):
        """name=$2 / local fn="$2": remember which argument a variable holds."""
        if not self.fstack:
            return
        info = self.fstack[-1]
        name, _, val = raw.partition("=")
        name = name.rsplit(None, 1)[-1]
        m = re.match(r'^"?\$(?:\{(\d+)\}|(\d))"?$', val)
        if m:
            info["assign"][name] = int(m.group(1) or m.group(2)) + info["shifts"]
        else:
            info["assign"].pop(name, None)

    def note_invocation(self, raw):
        """A word like "$1" / "$@" / "$fn" in command position runs an argument."""
        if not self.fstack:
            return
        info = self.fstack[-1]
        m = re.match(r'^"?\$(?:\{(@|\*|\d+|[A-Za-z_]\w*)\}|(@|\*|\d|[A-Za-z_]\w*))"?$', raw)
        if not m:
            return
        v = m.group(1) or m.group(2)
        if v in ("@", "*"):
            info["inv"].add(info["shifts"] + 1)
        elif v.isdigit():
            info["inv"].add(int(v) + info["shifts"])
        elif v in info["assign"]:
            info["inv"].add(info["assign"][v])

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
            heredocs.append((w.replace("\0", ""), strip, self.line(i)))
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

    def skip_heredoc(self, i, delim, strip, hl):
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
        self.untok.append((hl, "here-document %r is never closed" % delim))
        return n

    def _source(self, i):
        """Capture the literal tail of the word following source / '.'."""
        k = self.skip_ws(i)
        save = (len(self.cmds), set(self.defs))
        w, dyn, end = self.read_word(k)
        if w == "\0":
            w = self._var_source(self.s[k:end]) or w
        self.sources.append((w, self.line(k), w))

    def _var_source(self, raw):
        """`. "$lib"` where the file assigns `lib="<expansion>/../../scripts/tests/lib/mutant.sh"`
        exactly once: the repo's known shared mutant helper (vendored next to the
        suites that mutate with it, so the expansion cannot be followed
        statically). The source word becomes that library's repo-relative path.
        '' for any other variable: those stay unresolved, as before."""
        m = re.fullmatch(r'"?\$\{?([A-Za-z_]\w*)\}?"?', raw)
        if not m:
            return ""
        vals = re.findall(r'(?m)^[ \t]*(?:local[ \t]+)?%s=(.*)$' % re.escape(m.group(1)), self.s)
        if len(vals) != 1 or not re.search(r'/scripts/tests/lib/mutant\.sh"?[ \t]*(?:#.*)?$', vals[0]):
            return ""
        return "\0/" + KNOWN_MUTANT_LIB


def literal_tail(w):
    """'\0/../lib/x.sh' -> '../lib/x.sh'; '' when nothing literal remains."""
    if "\0" in w:
        w = w.rsplit("\0", 1)[1]
        # a `$(dirname ..)` or `${..}` expansion followed by a literal path
        if not w.startswith("/"):
            return ""
        w = w.lstrip("/")
    return w


class ToolError(Exception):
    """Environment / usage failure: exit 2, a one-line message, no traceback."""


def lifted_names(text):
    """Function names a run-time lift extracts: the `/^name() {/` sed ranges
    (or `/^${var}() {/` with the loop list of `var`). Comment lines do not
    count, a here-doc body is not read as a definition by anything else."""
    names = set()
    code = "\n".join(ln for ln in text.split("\n") if not ln.lstrip().startswith("#"))
    names |= set(re.findall(r"/\^([A-Za-z_]\w*)\\?\(\\?\)", code))
    for var in set(re.findall(r"/\^\$\{?([A-Za-z_]\w*)\}?\(\)", code)):
        for lst in re.findall(r"\bfor\s+%s\s+in\s+([^;\n]+)" % re.escape(var), code):
            names |= {w for w in lst.split() if NAME.match(w)}
    return names


def lift_targets(text, path, root):
    """Repo files a lifting selftest reads its helpers from: every literal
    `x/y.sh` path in its code that exists, tried against the file's directory
    and each ancestor up to the root (the way the selftest locates it)."""
    code = "\n".join(ln for ln in text.split("\n") if not ln.lstrip().startswith("#"))
    out = set()
    for tail in set(re.findall(r"[A-Za-z0-9_./-]*[A-Za-z0-9_-]\.sh\b", code)):
        d = os.path.dirname(os.path.abspath(path))
        while True:
            c = os.path.normpath(os.path.join(d, tail))
            if os.path.isfile(c) and c != os.path.abspath(path):
                out.add(c)
                break
            if os.path.abspath(d) == os.path.abspath(root) or os.path.dirname(d) == d:
                break
            d = os.path.dirname(d)
    return out


def analyse(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError as e:
        raise ToolError("cannot read %s: %s" % (path, e.strerror or e))
    lx = Lexer(text)
    lx.parse_list(0, None)
    lx.lifted = lifted_names(text)
    # eval "name() $BODY": the file defines the function itself, as a string
    code = "\n".join(ln for ln in text.split("\n") if not ln.lstrip().startswith("#"))
    lx.defs |= set(re.findall(r"\beval\s+\"([A-Za-z_]\w*)\(\)", code))
    lx.text = text
    return lx


class Repo:
    def __init__(self, root):
        self.root = root
        self.cache = {}
        self.closures = {}
        self.by_base = {}
        self.all_sh = set()
        for dp, dn, fn in os.walk(root):
            dn[:] = [d for d in dn if d not in (".git", ".wt", "node_modules")]
            for f in fn:
                if f.endswith(".sh"):
                    self.by_base.setdefault(f, []).append(os.path.join(dp, f))
                    self.all_sh.add(os.path.normpath(os.path.join(dp, f)))

    def by_path_ok(self, root):
        return self.all_sh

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
    try:
        with open(path) as f:
            return {ln.strip() for ln in f if ln.strip() and not ln.startswith("#")}
    except OSError as e:
        raise ToolError("cannot read the CI command list %s: %s" % (path, e.strerror or e))


def main(argv):
    root, ci_file, report, files = os.getcwd(), None, False, []
    a = list(argv)
    while a:
        x = a.pop(0)
        if x == "--root":
            root = a.pop(0)
        elif x == "--ci-commands":
            ci_file = a.pop(0)
        elif x == "--report":
            report = True
        elif x == "--files":
            files = a
            a = []
    root = os.path.realpath(root)
    files = [os.path.realpath(f if os.path.isabs(f) else os.path.join(root, f)) for f in files]
    if ci_file is None:
        ci_file = os.path.join(root, "scripts", "undefined-helper-ci-commands.txt")
    ci = load_ci(ci_file) | KEYWORDS | set(OTHER_IMAGE_TOOLS)
    repo = Repo(root)
    scan = [os.path.join(root, f) if not os.path.isabs(f) else f for f in files] \
        or targets(root)
    # every scanned file (and every lib it sources) is checked against the
    # union of definitions of each root that reaches it
    reach = {}
    for t in scan:
        defs, unres, seen = repo.closure(t)
        for p in seen:
            reach.setdefault(p, []).append(defs)
    # A lift (eval "$(sed -n '/^f() {/,/^}/p' probe.sh)") defines the names its
    # sed ranges spell, and only those that some non-test script really defines.
    nontest_defs = None
    findings, notes, checked = set(), set(), set()
    for t in scan:
        for p in sorted(repo.closure(t)[2]):
            if p in checked:
                continue
            checked.add(p)
            rel = os.path.relpath(p, root)
            lx = repo.get(p)
            defs = set(lx.defs) | lx.probed
            for d in reach.get(p, []):
                defs |= d
            for q in repo.closure(p)[2]:
                defs |= repo.get(q).probed
            lifting = bool(lx.lifted or lx.eval_sites or repo.closure(p)[1])
            if lifting:
                for q in lift_targets(lx.text, p, root):
                    if q in repo.by_path_ok(root):
                        defs |= repo.closure(q)[0]
            if lx.lifted:
                if nontest_defs is None:
                    nontest_defs = set()
                    for paths in repo.by_base.values():
                        for q in paths:
                            rq = os.path.relpath(q, root)
                            if "selftest" not in rq and not rq.startswith("scripts/tests/"):
                                nontest_defs |= repo.get(q).defs
                defs |= lx.lifted & nontest_defs
            else:
                for r, ln, raw in repo.closure(p)[1]:
                    notes.add((r, ln))
                for ln in lx.eval_sites:
                    notes.add((rel, ln))
            for ln, what in lx.untok:
                findings.add((rel, ln, "untok", what))
            other = set()
            for q in repo.closure(p)[2]:
                if q != p:
                    other |= repo.get(q).defs
            disp = {}
            for q in repo.closure(p)[2]:
                for k, v in repo.get(q).dispatch.items():
                    disp.setdefault(k, set()).update(v)
            def later(h, ln, pos):
                if pos is not None and h in lx.defpos:
                    return lx.defpos[h] > pos
                return lx.deflines.get(h, 0) > ln
            for w, ln, args, top, pos, encl in lx.cmds:
                known = lambda x: (x in defs or x in ci or "/" in x or "\0" in x
                                   or x == "" or ASSIGN.match(x))
                if not known(w):
                    findings.add((rel, ln, "undef", w))
                elif top and w in lx.defs and w not in other and w not in ci:
                    if later(w, ln, pos):
                        findings.add((rel, ln, "early", "%s|%d" % (w, lx.deflines[w])))
                if w in disp and w in defs:
                    for idx in disp[w]:
                        if idx - 1 < len(args):
                            aw, adyn = args[idx - 1]
                            if (not adyn and NAME.match(aw) and not aw.startswith("-")
                                    and not known(aw)):
                                findings.add((rel, ln, "arg", "%s|%s" % (aw, w)))
    findings = sorted(findings)
    msgs = {"undef": "command '%s' is neither defined nor a known command",
            "early": "'%s' is called at top level before its definition (line %s)",
            "arg": "command '%s' is passed to %s, which runs it as a command",
            "untok": "untokenizable: %s"}
    if report:
        print("files scanned: %d" % len(checked))
        for rel, ln, kind, w in findings:
            print("%s:%d  %s %s" % (rel, ln, kind, w))
        for r, ln in sorted(notes):
            print("unresolved-lift %s:%d" % (r, ln))
        return 0
    for r, ln in sorted(notes):
        print("unresolved-lift %s:%d" % (r, ln))
    for rel, ln, kind, w in findings:
        sys.stderr.write("undefined-helper: %s:%d %s\n" % (rel, ln, msgs[kind] % tuple(w.split("|"))))
    print("undefined-helper-check: %d file(s), %d finding(s), %d unresolved-lift note(s)"
          % (len(checked), len(findings), len(notes)))
    return 1 if findings else 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except ToolError as e:
        sys.stderr.write("undefined-helper-check: %s\n" % e)
        sys.exit(2)
