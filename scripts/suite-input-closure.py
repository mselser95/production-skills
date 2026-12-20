#!/usr/bin/env python3
"""suite-input-closure.py -- ADVISORY static over-approximation of a selftest suite's inputs.

WHY. benchmarks/suite-inputs.tsv declares per suite the paths whose content keys the gate cache. A row `.` means
"not yet measured": sound, but the suite is selected by every change. Only strace in CI (suite-inputs-check.sh) may
narrow a row. This script PROPOSES rows by reading the suite's text, so the strace job has a candidate to confirm.
It never edits a registry.

HOW. Starting from the suite script it follows, transitively, every repo path it can see in the text of a shell or
python file: `source`/`.` of literal paths, invoked scripts (`bash X`, `python3 X`, `./X`), `$ROOT/...`,
`$here/...`, `$(dirname "$0")/...` (any `$VAR/rest` is resolved from the file's directory, its ancestors and the repo
root, and kept when the result exists), fixture directories named by a literal path, python imports of repo modules.
A directory is an input as a prefix (the scripts inside it are followed too). It is an OVER-approximation: any
token that names an existing repo path counts, also inside a fixture heredoc.

The proposal stays `.` (with the reason printed) when a read cannot be bounded statically: a glob over the repo root,
`find`/`grep -r`/`ls` over the root, `git ls-files|grep` and `git -C <repo root var>`, `--show-toplevel`, or a closure
wider than --max-files.
BLUNT RULES (fail closed, the narrowed set is a cache-correctness claim): any `cd`/`pushd` (except the `$(cd "$(dirname "$0")/.." && pwd)`
root idiom), a bare word naming a repo file or directory (any case), a variable bound to a literal inside a path, a CONFIG_READERS
tool (gitleaks shellcheck actionlint ruff golangci-lint go cargo npm pnpm yarn pytest make docker: each reads config and the cwd
tree on its own) and a git subcommand reading history or the index (log diff show status rev-parse ls-files blame grep ...) force `.`.
A path-shaped word with a variable the tool cannot bind to the repo (an env var such as $HOME, `X=$FOO`, a command's output)
also stays `.`, reason `unresolved variable path: <word>`: reading it is an input the text scan cannot name. Bound safely:
$root/$here-style names, `dirname BASH_SOURCE`/`$0`, positional args, mktemp scratch, literals and other bound variables.

ALLOWLIST (fail closed, replaces the old tool blocklists): a command word not on ALLOWED_CMDS (echo printf true false test [ [[ cat head
tail wc grep sed awk sort uniq cut tr diff cmp mktemp rm mkdir cp mv ...) forces `.`; so does ANY git subcommand, `python3 -m|-c`,
`bash -c`, an interpreter reading stdin and a variable as the command word. Scripts it runs (`bash x`, `source x`, `./x`, `python3 x`)
are FOLLOWED whatever their name: only a registered suite that is merely named is skipped. A failed `test -e|stat` on a repo path
is an input. Result: no suite narrows today (0 of 190); an honest proposer that narrows little beats a wrong one.

USAGE
  suite-input-closure.py [--root DIR] [--tsv FILE] [--weights FILE] [--commits N] [--max-files N]
                         [--follow-selftests] [--force-paths] [--summary] [--check-measured]
  default output (TSV on stdout): suite<TAB>proposal<TAB>reason;  proposal is `.` or paths joined by `;`.
  --force-paths     print the path closure even where a dynamic reason says `.` (a stricter --check-measured: no `.` escape)
  --summary         also print the counts and the estimated per-commit CPU-s over the last N (60) commits.
  --check-measured  compare each suite that ALREADY has a measured narrow row (no `.` column) with the proposal;
                    a measured path the proposal does not cover is a STATIC MISS (unsafe). Exit 1 on any miss.
EXIT: 0 ok - 1 a static miss under --check-measured - 64 usage.
"""
import os
import re
import subprocess
import sys

TOOL = ("tool:", "@")
SCRIPT_EXT = (".sh", ".py", ".bash")
DYNAMIC_LINE = [
    (re.compile(r"\bgit\s+(?:-C\s+\S+\s+)?(?:ls-files|grep)\b"), "git ls-files/grep reads the repo tree"),
    (re.compile(r"--show-toplevel"), "git --show-toplevel binds the repo root dynamically"),
    (re.compile(r"\bgit\s+-C\s+\"?\$\{?(?:root|ROOT|here|HERE|repo|REPO|ROOT_DIR|repo_root|REPO_ROOT)\b"), "git -C <repo root> reads .git"),
    (re.compile(r"\b(?:find|grep\s+-[a-zA-Z]*[rR][a-zA-Z]*|rg|ls|du)\s+(?:-\S+\s+)*\"?\$\{?(?:root|ROOT|here|HERE|repo|REPO|ROOT_DIR|repo_root|REPO_ROOT)\}?\"?(?:\s|$)"), "find/grep -r/ls over the repo root"),
]
VAR = re.compile(r"\$\{[^}]*\}|\$\([^()]*(?:\([^()]*\)[^()]*)*\)|\$[A-Za-z_]\w*|\$[0-9@#?*!-]")
DEFAULT = re.compile(r"\$\{\w+:?[-=+?]")  # ${NAME:-default}: only the `${NAME:-` is a variable, the default is text
RUN = re.compile(r"[\x00\w@.+*?/\[\]-]+")
IMPORT = re.compile(r"^\s*(?:from\s+([\w.]+)\s+import|import\s+([\w., ]+))", re.M)
GIT_CMD = re.compile(r"(?<![\w./-])git\s+(?:-[A-Za-z]\s+\S+\s+)*[a-z-]+")
MAKE_CMD = re.compile(r"(?<![\w./-])make\s")

SAFE_NAMES = {"root", "ROOT", "here", "HERE", "repo", "REPO", "ROOT_DIR", "repo_root", "REPO_ROOT", "SCRIPT_DIR", "script_dir",
              "BASH_SOURCE"}
VARALT = VAR.pattern + r"|`[^`]*`"
PATHWORD = re.compile(r"(?:[\w@.+*?/\[\]-]|" + VARALT + r")+")
ASSIGN = re.compile(r"(?:^|[\s;&|(])(?:(?:local|export|declare|readonly|typeset)\s+(?:-\w+\s+)*)?([A-Za-z_]\w*)\+?=([^\n]*)", re.M)


def var_names(s):
    s = DEFAULT.sub("", s)
    return [a or b for a, b in re.findall(r"\$\{?[#!]?(\w+)|\$([@*?#!-])", s)]


CONFIG_READERS = ("gitleaks", "shellcheck", "actionlint", "ruff", "golangci-lint", "go", "cargo", "npm", "pnpm", "yarn",
                  "pytest", "make", "docker")
_CR = "|".join(re.escape(t) for t in CONFIG_READERS)
CR_CMD = re.compile(r"(?:^|[;&|(`{]|\$\(|\b(?:then|do|else|exec|command|time|sudo|xargs)\s)\s*(?:\w+=\S*\s+)*(" + _CR
                    + r")(?![\w./-])", re.M)
CR_PYM = re.compile(r"-m\s+(" + _CR + r")(?![\w./-])")
CR_QUOTED = re.compile(r"[\"'](" + _CR + r")[\"']")
GIT_READ = re.compile(r"(?<![\w./-])git\s+(?:-[A-Za-z]\s+\S+\s+|--[\w-]+(?:=\S+)?\s+)*(log|diff|diff-tree|diff-index|show|status|"
                      r"rev-parse|rev-list|ls-files|ls-tree|blame|grep|describe|merge-base|cat-file|shortlog|reflog|show-ref|"
                      r"for-each-ref|name-rev)\b")
PY_GIT_READ = re.compile(r"[\"']git[\"']\s*,\s*(?:[\"']-\w+[\"']\s*,\s*[\"'][^\"']*[\"']\s*,\s*)*[\"'](log|diff|diff-tree|diff-index|show|"
                         r"status|rev-parse|rev-list|ls-files|ls-tree|blame|grep|describe|merge-base|cat-file|shortlog|reflog)[\"']")
# `$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)`: a subshell that only binds the script's own root; not a cwd change.
CD_IDIOM = re.compile(r"\$\(\s*cd\s+(?:--\s+)?\"?\$\(\s*dirname\s+\"?\$\{?(?:BASH_SOURCE(?:\[0\])?|0)\}?\"?\s*\)(?:/[./]*)?\"?"
                      r"\s*(?:&&|;)\s*pwd(?:\s+-P)?\s*\)")
CD_CMD = re.compile(r"(?:^|[;&|(`{]|\b(?:then|do|else)\s)\s*(?:cd|pushd)(?=\s|$|;)", re.M)
PY_CD = re.compile(r"os\.chdir|\bcwd\s*=|\bchdir\(")


# ALLOWLIST (fail closed): a command word that is not known to read only what its arguments name forces `.`. The old
# CONFIG_READERS / GIT_READ blocklists missed yamllint, hadolint, cmake, gradle, mvn, eslint, tsc, `python3 -m unittest`,
# `git config|branch|stash|tag|remote|check-attr`: every tool not listed here is assumed to read its own config or the tree.
ALLOWED_CMDS = {"echo", "printf", "true", "false", "test", "[", "[[", "cat", "head", "tail", "wc", "grep", "egrep", "fgrep", "sed",
                "awk", "sort", "uniq", "cut", "tr", "diff", "cmp", "mktemp", "rm", "mkdir", "cp", "mv", "touch", "chmod", ":",
                "pwd", "dirname", "basename", "date", "sleep", "tee", "read", "exit", "return", "local", "export", "declare",
                "readonly", "set", "unset", "trap", "shift", "break", "continue", "wait", "umask", "let", "printenv"}
SHELL_KW = {"if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "until", "case", "esac", "select", "function",
            "{", "}", "!", "time"}
INTERPRETERS = {"bash", "sh", "zsh", "dash", "python3", "python", "source", ".", "ksh"}
INTERP_VERSIONED = re.compile(r"^python3(?:\.\d+)?$")
CMDSEP = re.compile(r"(?:^|;|&&|\|\||\||&|\(|\{|\$\(|`|\b(?:then|do|else|elif|if|while|until)\b|!)\s*"
                    r"((?:[A-Za-z_]\w*\+?=(?:\"[^\"]*\"|'[^']*'|(?:(?!\$\()[^\s;&|()<>`])*)\s+)*)"
                    r"(\"[^\"]*\"|'[^']*'|(?!\$\()[^\s;&|()<>`\"']+)(?=([^;&|\n]*))", re.M)
PY_SUBPROC = re.compile(r"(?:subprocess\.\w+|os\.(?:system|popen|exec\w*|spawn\w*))\(")
PY_SUBPROC_LIT = re.compile(r"(?:subprocess\.\w+|os\.(?:system|popen))\(\s*(?:\[\s*)?(?:(?:sys\.executable)|([\"'])([^\"']*)\1)")


def _blank_strings(body):
    """The shell text with every quoted literal replaced by "S" but the command substitutions inside double quotes kept as code."""
    out, st, i, n = [], ["code"], 0, len(body)
    depth = [0]
    while i < n:
        c, top = body[i], st[-1]
        if top == "sq":
            if c == "'":
                st.pop()
            i += 1
        elif top == "dq":
            if c == "\\":
                i += 2
            elif c == '"':
                st.pop()
                i += 1
            elif body.startswith("$(", i):
                st.append("sub")
                depth.append(0)
                out.append(";$(")
                i += 2
            elif c == "`":
                st.append("bt")
                out.append(" `")
                i += 1
            else:
                i += 1
        else:
            if c == "\\":
                out.append(" ")
                i += 2
            elif c == "'":
                st.append("sq")
                out.append("'S'")
                i += 1
            elif c == '"':
                st.append("dq")
                out.append('"S"')
                i += 1
            elif body.startswith("$(", i):
                st.append("sub")
                depth.append(0)
                out.append("$(")
                i += 2
            elif c == "`":
                if top == "bt":
                    st.pop()
                else:
                    st.append("bt")
                out.append("`")
                i += 1
            elif top == "sub" and c == "(":
                depth[-1] += 1
                out.append(c)
                i += 1
            elif top == "sub" and c == ")":
                if depth[-1] == 0:
                    st.pop()
                    depth.pop()
                else:
                    depth[-1] -= 1
                out.append(c)
                i += 1
            else:
                out.append(c)
                i += 1
    return "".join(out)


def _strip_heredocs(body):
    out, tag = [], None
    for ln in body.splitlines():
        if tag is not None:
            if ln.strip() == tag:
                tag = None
            continue
        out.append(ln)
        m = re.search(r"<<-?\s*[\"']?(\w+)[\"']?", ln)
        if m and not re.search(r"<<<", ln):
            tag = m.group(1)
    return "\n".join(out)


def allowlist_reasons(repo, body, py):
    """Reasons from the command words: anything off the allowlist, any git, python -m / -c / stdin, bash -c, a variable as the
    command. A recorded script call (`bash x.sh`, `source x.sh`, `./x.sh`, `python3 x.py`) is followed, not listed."""
    out = []
    if py:
        n_all = len(PY_SUBPROC.findall(body))
        lits = list(PY_SUBPROC_LIT.finditer(body))
        if n_all != len(lits):
            out.append("unlisted command: a python subprocess/os.system call with a non-literal command")
        if re.search(r"[\"']git[\"']", body) and not PY_GIT_READ.search(body):
            out.append("unlisted command: git (any git subcommand reads .git)")
        if re.search(r"[\"']-m[\"']", body):
            out.append("unlisted command: python -m (runs a module that reads its own tree)")
        for m in lits:
            w = (m.group(2) or "").split()
            first = os.path.basename(w[0]) if w else ""
            if m.group(2) is not None and first and first not in ALLOWED_CMDS and not INTERP_VERSIONED.match(first) \
                    and first not in INTERPRETERS and first not in ("git",) + CONFIG_READERS and not first.endswith(SCRIPT_EXT):
                out.append("unlisted command: %s" % first)
        return out
    text = CD_IDIOM.sub("0", body)
    text = _strip_heredocs(text)
    text = re.sub(r"(?m)^#!.*$", "", text)
    text = re.sub(r"\\\n", " ", text)
    text = re.sub(r"\$?\(\([^)]*\)\)", "0", text)
    text = re.sub(r"[0-9]*[<>]+&[0-9-]*|&>>?", " ", text)
    text = _blank_strings(text)
    text = re.sub(r"(?m)^(\s*)(?:\(?[^\s()]+(?:\|[^\s()]+)*\))\s*", r"\1", text)  # case labels
    text = re.sub(r";;", ";", text)
    funcs = set(re.findall(r"(?m)^\s*(?:function\s+)?([A-Za-z_][\w:.-]*)\s*\(\)", text)) | set(re.findall(r"(?m)^\s*function\s+([\w:.-]+)", text))
    seen = []

    def add(r):
        if r not in seen:
            seen.append(r)
    for m in CMDSEP.finditer(text):
        w = m.group(2).strip("\"'")
        args = m.group(3)
        if re.match(r"^[A-Za-z_]\w*\+?=", w):
            continue  # a bare assignment word, not a command
        if w in SHELL_KW or w in funcs or w in ALLOWED_CMDS or w in ("S", "0", ""):
            continue
        if w == "git":
            if not GIT_READ.search(body):
                add("unlisted command: git (any git subcommand reads .git)")
            continue
        if w in CONFIG_READERS:
            continue  # CONFIG_READERS names it
        if w in INTERPRETERS or INTERP_VERSIONED.match(w):
            flags = []
            for a in args.split():
                if a.startswith("-") and a != "-":
                    flags.append(a)
                else:
                    break
            rest = args.split()[len(flags):]
            if any(re.match(r"^-[A-Za-z]*[cm]$", f) for f in flags):
                add("unlisted command: %s %s (inline code or a module runs outside the text scan)" % (w, " ".join(flags)))
            elif not rest or rest[0] == "-":
                add("unlisted command: %s reading stdin (the script is not named)" % w)
            continue
        if "$" in w:
            if "/" in w and w.endswith(SCRIPT_EXT):
                continue
            add("unlisted command: a variable as the command word (%s)" % w)
            continue
        if "/" in w or w.endswith(SCRIPT_EXT):
            if w.endswith(SCRIPT_EXT) or os.path.basename(w) in ALLOWED_CMDS:
                continue
            add("unlisted command: %s" % w)
            continue
        add("unlisted command: %s" % w)
    return seen


def failed_stat_paths(repo, rel_file, body):
    """`test -e|-f|-d`, `[ -e x ]`, `[[ -x x ]]`, `stat x` on a repo path that does not exist today: creating it changes the
    result, so the path is an input as much as one that exists."""
    d = os.path.dirname(rel_file)
    found = {}
    nv = VAR.sub("\x00", DEFAULT.sub("\x00", body))
    for ln in nv.splitlines():
        if not re.search(r"(?:\btest|\[\[?|\bstat)\s+(?:-\w+\s+)?\S", ln):
            continue
        for run in RUN.findall(ln):
            rest = run.split("\x00")[-1].lstrip("/")
            if rest in ("", ".", "..") or not ("/" in rest or rest.endswith((".sh", ".py", ".tsv", ".md", ".yaml", ".yml", ".json", ".txt", ".toml", ".cfg"))):
                continue
            if re.search(r"[*?\[\]+]", rest):
                continue
            cands = [norm(os.path.join(d, rest)), norm(rest)]
            if any(repo.kind(c) for c in cands):
                continue
            for c in cands:
                if not c.startswith("..") and c != "." and (c.split("/")[0] in repo.dirs or "/" not in c):
                    found[c] = "f"
    return found


def blunt_reasons(repo, body, py):
    """Fail-closed reasons a narrowed set would be a wrong cache-correctness claim (the text scan cannot name the read):
    a cd/pushd (the cwd moves, a bare name resolves elsewhere), a bare word naming a repo file or directory, a tool that
    reads its own config and the cwd tree, a git subcommand reading history or the index. Blunt on purpose."""
    out = []
    nb = CD_IDIOM.sub("", body)
    if CD_CMD.search(nb) or (py and PY_CD.search(nb)):
        out.append("cd/pushd moves the working directory")
    names = set(f.lower() for f in repo.files if "/" not in f) | set(x.lower() for x in repo.dirs if "/" not in x)
    bare = []
    for w in re.findall(r"[\w.@+/\x00-]+", VAR.sub("\x00", DEFAULT.sub("\x00", body))):
        if "/" in w or "\x00" in w:
            continue
        for v in (w, w.rstrip(".-+@")):
            if v and v.lower() in names and w not in bare:
                bare.append(w)
                break
    if bare:
        out.append("bare word names a repo path: %s" % ",".join(bare[:3]))
    tools = []
    for rx in (CR_CMD, CR_PYM, CR_QUOTED):
        for m in rx.finditer(body):
            if m.group(1) not in tools:
                tools.append(m.group(1))
    if tools:
        out.append("tool reads its own config/cwd tree (CONFIG_READERS): %s" % ",".join(tools))
    g = GIT_READ.search(body) or (PY_GIT_READ.search(body) if py else None)
    if g:
        out.append("git %s reads history/index" % g.group(1))
    out += allowlist_reasons(repo, body, py)
    return out


def value_safe(val, safe):
    """A value binds to the repo (or to scratch under mktemp, which is not an input) when it comes from this file's own
    location, a literal, or other safe variables. An env var, a command's output or a positional-less unknown is not."""
    if "mktemp" in val or re.search(r"BASH_SOURCE|\$\{?0\b", val):
        return True
    names = var_names(val)
    cs = "$(" in val.replace("$((", "") or "`" in val
    if not names:
        return False  # a literal or a command's output: not resolved here (fail closed)
        return False
    return all(n.isdigit() or not n[0].isalpha() and n != "_" or n in safe for n in names)


def safe_vars(body):
    assigns = {}
    for m in ASSIGN.finditer(body):
        assigns.setdefault(m.group(1), []).append(m.group(2))
    safe = set(n for n in SAFE_NAMES if n not in assigns)
    changed = True
    while changed:
        changed = False
        for n, vals in assigns.items():
            if n not in safe and all(value_safe(v, safe) for v in vals):
                safe.add(n)
                changed = True
    return safe


def unresolved_paths(body):
    """Path-shaped words that carry a variable expansion the tool cannot bind to the repo: reading them is an input the
    text scan cannot name (an env var, a command's output), so the suite's proposal must stay `.`."""
    safe = safe_vars(body)
    seen = []
    for m in PATHWORD.finditer(body):
        w = m.group(0)
        vs = [v.group(0) for v in re.finditer(VARALT, w)]
        if not vs:
            continue
        lit = re.sub(VARALT, "", w)
        if "/" not in lit and not lit.endswith((".sh", ".py", ".tsv", ".md", ".yaml", ".yml", ".json", ".txt", ".toml", ".mk", ".cfg")):
            continue
        if all(v.startswith("$((") or value_safe(v, safe) for v in vs) and w not in seen:
            continue
        if w not in seen:
            seen.append(w)
    return seen


CALLWORD = re.compile(r"(?:\"(?:[^\"\\]|\\.)*\"|'[^']*'|\$\([^)]*\)|`[^`]*`|[^\s;|&<>\"'()`])+")
SCRIPTISH = re.compile(r"[\w@.+/-]+\.(?:sh|py|bash)\b")
POSITIONAL = re.compile(r"\$\{?[1-9@*#]|sys\.argv|\bshift\b")


def positional_callee(repo, rel_file, wordstr, alias):
    """The repo script a call word names (literally or through a variable assigned a script path) whose body reads
    positional args, else None."""
    d = os.path.dirname(rel_file)
    bases = [d]
    up = d
    while up:
        up = os.path.dirname(up)
        bases.append(up)
    cands = [wordstr] + [alias[n] for n in var_names(wordstr) if n in alias]
    for c in cands:
        for m in SCRIPTISH.finditer(c):
            for b in bases + [""]:
                q = norm(os.path.join(b, m.group(0).lstrip("/"))) if b else norm(m.group(0).lstrip("/"))
                if repo.kind(q) == "f":
                    try:
                        t = open(os.path.join(repo.root, q), encoding="utf-8", errors="replace").read()
                    except OSError:
                        continue
                    if POSITIONAL.search(t):
                        return q
    return None


def nonliteral_args(repo, rel_file, body, safe):
    """Call sites of a repo script that reads positional args as paths: an argument with an unbound variable, a command
    substitution or a glob over the repo root is a read the scan never sees at the call site."""
    alias = {}
    for m in ASSIGN.finditer(body):
        if SCRIPTISH.search(m.group(2)):
            alias[m.group(1)] = m.group(2)
    out = []
    for ln in body.splitlines():
        words = CALLWORD.findall(ln)
        for i, w in enumerate(words):
            callee = positional_callee(repo, rel_file, w, alias) if not ASSIGN.match(" " + w) else None
            if not callee:
                continue
            for a in words[i + 1:]:
                lit = re.sub(VARALT, "", a)
                vs = [v.group(0) for v in re.finditer(VARALT, a)]
                bad = any(not (v.startswith("$((") or (not v.startswith("`") and not v.startswith("$(") and value_safe(v, safe))) for v in vs)
                if re.search(r"[*?]", lit.strip("\"'")) and "/" not in lit.strip("\"'").split("*")[0].split("?")[0] and not a.startswith(("'", '"')):
                    bad = True
                if bad:
                    out.append("non-literal argument to %s: %s" % (callee, a))
    return out


def norm(p):
    return os.path.normpath(p)


class Repo:
    def __init__(self, root):
        self.root = os.path.realpath(root)
        out = subprocess.run(["git", "-C", self.root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                             capture_output=True, check=False).stdout.decode("utf-8", "replace")
        self._under = {}
        self.files = set(f for f in out.split("\0") if f)
        self.dirs = set()
        for f in self.files:
            d = os.path.dirname(f)
            while d:
                self.dirs.add(d)
                d = os.path.dirname(d)

    def kind(self, rel):
        if rel in self.files:
            return "f"
        if rel in self.dirs:
            return "d"
        return None

    def under(self, d):
        if d not in self._under:
            pre = d + "/"
            self._under[d] = [f for f in self.files if f.startswith(pre)]
        return self._under[d]


def strip_comments(text, py):
    out = []
    for ln in text.splitlines():
        s = ln.lstrip()
        if s.startswith("#") and not s.startswith("#!"):
            continue
        out.append(ln)
    return "\n".join(out)


def candidates(repo, rel_file, text, py):
    """Yield (relpath, kind) for every repo path the text names, plus a list of dynamic reasons and flags."""
    d = os.path.dirname(rel_file)
    bases = [d]
    up = d
    while up:
        up = os.path.dirname(up)
        bases.append(up)
    found = {}
    reasons = []
    body = strip_comments(text, py)
    tmpfix = "mktemp" in body
    body_nv = VAR.sub("\x00", DEFAULT.sub("\x00", body))
    for run in RUN.findall(body_nv):
        varp = "\x00" in run
        rest = run.split("\x00")[-1]
        if not varp and not ("/" in rest or rest.endswith((".sh", ".py", ".tsv", ".md", ".yaml", ".yml", ".json", ".txt", ".toml", ".mk", ".cfg"))):
            continue
        rest = rest.lstrip("/")
        if rest in ("", ".", ".."):
            continue
        if re.search(r"[+\[\]]", rest) and "/" not in rest.split("[")[0]:
            continue  # a regex or a character class, not a path
        if re.search(r"[*?\[]", rest):
            # a glob: bounded by its non-glob directory prefix
            pre = rest.split("*")[0].split("?")[0].split("[")[0]
            pre = pre.rsplit("/", 1)[0] if "/" in pre else ""
            for b in ([d, ""] if not varp else bases + [""]):
                pp = norm(os.path.join(b, pre)) if pre else norm(b) if b else ""
                pp = "" if pp == "." else pp
                if pp == "" and not pre:
                    if not varp and tmpfix:
                        break  # a relative glob in a file that builds its fixtures under mktemp: cwd is the fixture
                    reasons.append("glob over the repo root: %s" % run.replace("\x00", "$"))
                    break
                if pp and repo.kind(pp):
                    found[pp] = repo.kind(pp)
            continue
        tried = bases + [""] if varp else [d, ""]
        hit = False
        for b in tried:
            p = norm(os.path.join(b, rest)) if b else norm(rest)
            if p.startswith("..") or p == ".":
                continue
            k = repo.kind(p)
            if k:
                found[p] = k
                hit = True
        if (not hit and not varp and "/" in rest and rest.endswith(SCRIPT_EXT)
                and rest.split("/")[0] in repo.dirs and not rest.startswith(("tmp/", "tests/"))):
            # a script path that does not exist today: a failed stat is an input too (creating it changes the result)
            found.setdefault(norm(rest), "f")
    for p, k in failed_stat_paths(repo, rel_file, body).items():
        found.setdefault(p, k)
    if not py:
        reasons += nonliteral_args(repo, rel_file, body, safe_vars(body))
    reasons += blunt_reasons(repo, body, py)
    for w in unresolved_paths(body):
        reasons.append("unresolved variable path: %s" % w)
    for pat, why in DYNAMIC_LINE:
        if pat.search(body):
            reasons.append(why)
    if py:
        for m in IMPORT.finditer(text):
            mods = [m.group(1)] if m.group(1) else [x.strip().split(" as ")[0] for x in m.group(2).split(",")]
            for mod in mods:
                first = mod.split(".")[0]
                for b in bases + [""]:
                    for cand in (os.path.join(b, first + ".py"), os.path.join(b, first, "__init__.py")):
                        c = norm(cand)
                        if repo.kind(c) == "f":
                            found[c] = "f"
    return found, reasons, body


def closure(repo, suite, max_files):
    paths = {}
    reasons = []
    uses_git = False
    uses_make = False
    todo = [suite]
    seen = set()
    while todo:
        f = todo.pop()
        if f in seen:
            continue
        seen.add(f)
        paths[f] = "f"
        try:
            text = open(os.path.join(repo.root, f), encoding="utf-8", errors="replace").read()
        except OSError:
            continue
        py = f.endswith(".py")
        found, rs, body = candidates(repo, f, text, py)
        reasons += ["%s: %s" % (f, r) for r in rs]
        if GIT_CMD.search(body):
            uses_git = True
        if MAKE_CMD.search(body):
            uses_make = True
        for p, k in found.items():
            paths.setdefault(p, k)
            if k == "f" and p.endswith(SCRIPT_EXT):
                # another suite named by this one is an input, but its own closure is not followed: a selftest that
                # names a sibling selftest (a list, a message) does not run it. --follow-selftests turns this off.
                if p != suite and p in REGISTERED and not FOLLOW_SELFTESTS and not invoked_as_script(body, p):
                    continue
                todo.append(p)
            elif k == "d" and not (suite + "/").startswith(p + "/"):
                # a directory that holds the suite itself (or many scripts) is an input as a prefix; its scripts are not
                # followed one by one (that would pull the whole tree). A small foreign directory's scripts are.
                scripts = [g for g in repo.under(p) if g.endswith(SCRIPT_EXT)]
                if len(scripts) <= 8:
                    todo.extend(scripts)
        if len(seen) > max_files:
            reasons.append("closure wider than %d scripts" % max_files)
            break
    if uses_make and "Makefile" in repo.files:
        paths["Makefile"] = "f"
    if uses_git:
        paths[".gitignore"] = "f" if ".gitignore" in repo.files else paths.get(".gitignore", "f")
    return paths, reasons, uses_git


FOLLOW_SELFTESTS = False
REGISTERED = set()  # the suites of suite-inputs.tsv: a registered suite that is only NAMED is not followed


def invoked_as_script(body, p):
    """True when the text sources, `.`s, executes (`bash x`, `sh x`, `./x`, `python3 x`) or hands p to an interpreter, or runs a
    script through a variable (`bash "$s"`): then p is read at run time whatever its name. Merely naming it is not."""
    b = re.escape(os.path.basename(p))
    direct = re.compile(r"(?:(?:^|[\s;&|(`{])(?:source|\.|bash|sh|zsh|dash|python3?(?:\.\d+)?|exec|ksh)(?:\s+-[\w-]+)*\s+|(?:^|[\s;&|(`{\"'])\./)"
                        r"[\"']?[^\s\"';|&)]*?" + b + r"(?![\w.-])", re.M)
    if direct.search(body):
        return True
    return bool(re.search(r"(?:^|[\s;&|(`{])(?:source|\.|bash|sh|zsh|python3?)(?:\s+-[\w-]+)*\s+[\"']?\$", body, re.M))
KEEP_FILE_LEVEL = ("scripts/", "_shared/probes/", "_shared/hooks/", "_shared/")


def widen(p):
    """A directory prefix is a sound over-approximation, and a suite also lists/stats its data directories, which a text
    scan cannot see: so outside the script homes a path is widened to its directory (two levels; a module to its root)."""
    if p.startswith(KEEP_FILE_LEVEL) or "/" not in p:
        return p
    parts = p.split("/")
    n = 3 if p.startswith("prod-new/modules/") else 2
    return "/".join(parts[:n]) if len(parts) > n else p


def collapse(paths):
    wide = {}
    for p, k in paths.items():
        w = widen(p)
        wide[w] = "d" if w != p else k
    paths = wide
    ps = sorted(paths)
    dirs = [p for p in ps if paths[p] == "d"]
    out = []
    for p in ps:
        if any(p != d and (p + "/").startswith(d + "/") for d in dirs):
            continue
        out.append(p)
    return out


def propose(repo, suite, max_files=120, force=False):
    paths, reasons, uses_git = closure(repo, suite, max_files)
    if reasons and not force:
        return None, "; ".join(sorted(set(reasons))[:3]) + (" (+%d more)" % (len(set(reasons)) - 3) if len(set(reasons)) > 3 else "")
    out = collapse(paths)
    if uses_git:
        out.append("@git")
    return out, "closure of %d paths" % len(out)


def covers(prop, p):
    if prop is None:
        return True
    return any(p == q or (p + "/").startswith(q.rstrip("/") + "/") for q in prop if not q.startswith(TOOL))


def read_tsv(path):
    rows = {}
    for ln in open(path, encoding="utf-8"):
        if not ln.strip() or ln.startswith("#"):
            continue
        c = ln.rstrip("\n").split("\t")
        rows[c[0]] = c[1:]
    return rows


def selected(inputs, changed):
    if inputs is None or "." in inputs:
        return bool(changed)
    ins = [i for i in inputs if not i.startswith(TOOL)]
    return any(covers(ins, f) for f in changed)


def commits_changed(root, n):
    revs = subprocess.run(["git", "-C", root, "rev-list", "--first-parent", "-n", str(n), "HEAD"],
                          capture_output=True, text=True, check=True).stdout.split()
    res = []
    for r in revs:
        out = subprocess.run(["git", "-C", root, "diff", "--name-only", r + "^1", r],
                             capture_output=True, text=True, check=False).stdout.split("\n")
        res.append([f for f in out if f])
    return res


def main(argv):
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    tsv = weights = None
    commits, max_files = 60, 120
    suites, summary, check, force = [], False, False, False
    it = iter(argv)
    for a in it:
        if a == "--root":
            root = next(it)
        elif a == "--tsv":
            tsv = next(it)
        elif a == "--weights":
            weights = next(it)
        elif a == "--commits":
            commits = int(next(it))
        elif a == "--max-files":
            max_files = int(next(it))
        elif a == "--follow-selftests":
            global FOLLOW_SELFTESTS
            FOLLOW_SELFTESTS = True
        elif a == "--force-paths":
            force = True
        elif a == "--summary":
            summary = True
        elif a == "--check-measured":
            check = True
        elif a.startswith("-"):
            print("suite-input-closure: unknown flag %s" % a, file=sys.stderr)
            return 64
        else:
            suites.append(a)
    repo = Repo(root)
    tsv = tsv or os.path.join(repo.root, "benchmarks/suite-inputs.tsv")
    weights = weights or os.path.join(repo.root, "benchmarks/selftest-weights.tsv")
    rows = read_tsv(tsv)
    rows.pop("@tools", None)
    REGISTERED.update(rows)
    names = suites or sorted(rows)
    props = {}
    for s in names:
        if s not in repo.files:
            print("suite-input-closure: no such suite file: %s" % s, file=sys.stderr)
            return 64
        props[s] = propose(repo, s, max_files, force)
        p, why = props[s]
        print("%s\t%s\t%s" % (s, "." if p is None else ";".join(p), why))
    rc = 0
    unmeasured = [s for s in names if s in rows and "." in rows[s]]
    measured = [s for s in names if s in rows and "." not in rows[s]]
    narrowed = [s for s in unmeasured if props[s][0] is not None]
    if check:
        miss_suites, miss_paths, total_paths = 0, 0, 0
        for s in measured:
            prop = props[s][0]
            truth = [c for c in rows[s] if not c.startswith("tool:")]
            bad = []
            for t in truth:
                total_paths += 0 if t.startswith("@") and t != "@git" else 1
                if t.startswith("@") and t != "@git":
                    continue  # a row flag (@warm-go, @plain-strace), not an input
                if t == "@git":
                    ok = prop is None or "@git" in prop
                else:
                    ok = covers(prop, t)
                if not ok:
                    bad.append(t)
            miss_paths += len(bad)
            if bad:
                miss_suites += 1
                rc = 1
                print("STATIC-MISS %s misses %s" % (s, ",".join(bad)), file=sys.stderr)
        print("measured-check: %d suites with a measured row, %d with a static miss (%d of %d measured paths missed); "
              "%d proposals are `.`" % (len(measured), miss_suites, miss_paths, total_paths,
                                        sum(1 for s in measured if props[s][0] is None)), file=sys.stderr)
    if summary:
        w = {}
        for ln in open(weights, encoding="utf-8"):
            if ln.strip() and not ln.startswith("#"):
                c = ln.rstrip("\n").split("\t")
                try:
                    w[c[0]] = float(c[1])
                except (IndexError, ValueError):
                    pass
        ch = commits_changed(repo.root, commits)

        def cost(inputs_of):
            tot = 0.0
            for files in ch:
                for s in rows:
                    if selected(inputs_of(s), files):
                        tot += w.get(s, 0.0)
            return tot / max(len(ch), 1)

        base = cost(lambda s: rows[s])
        prop = cost(lambda s: rows[s] if (s not in props or props[s][0] is None or s not in unmeasured) else props[s][0])
        wun = sum(w.get(s, 0.0) for s in unmeasured)
        print("summary: %d suites, %d unmeasured (a `.` column), weight %.0f of %.0f CPU-s; %d of them narrowable"
              % (len(rows), len(unmeasured), wun, sum(w.get(s, 0.0) for s in rows), len(narrowed)), file=sys.stderr)
        print("summary: per-commit CPU-s over the last %d first-parent commits: registry now %.1f, if the proposals held %.1f"
              % (len(ch), base, prop), file=sys.stderr)
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
