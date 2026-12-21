#!/usr/bin/env python3
"""check.py <guard.py> [--corpus FILE ...] -- metamorphic test of the destructive guard's decide().

Reads the corpora READ-ONLY (default: _shared/hooks/tests/commands.tsv and recall-heldout.tsv). For every row
labelled `ask` it applies verdict-preserving transforms and requires the verdict to stay ask:
  semi `; :`  prefix `true && `  brace `{ ...; }`  cd `cd . && `  subshell `(...)`  comment ` # note`
  envpre `X=1 `  ws leading/trailing blanks + a newline-separated `:` line  command `command `  iftrue `if true; then ...; fi`
  exec-sh `sh -c '<row>'`  eval `eval '<row>'`  bash-c-nested `bash -c "bash -c '<row>'"`  nohup `nohup <row>`
  xargs-wrap `echo x | xargs -I{} <row>`  time-p `time -p <row>`  env-dashdash `env -- <row>`
  line-split every unquoted space after the first word becomes ` \\`+newline  crlf `\\n` -> `\\r\\n`
  unpar  append `; echo "$(` (an unclosed substitution: unparsable, must still ask, fail closed; ask rows only)
Transforms that append text (semi brace unpar subshell comment ws iftrue) skip a row that ends in an odd number of
backslashes or leaves a quote, parenthesis, backtick or heredoc open (the suffix would change the command, not wrap it);
envpre and command skip a row whose first word is not a plain program name. Skips are counted per transform.
Skip rules of the later transforms (a skipped row is counted, never transformed):
  exec-sh, eval: the row has a single quote, or is not closed (open quote, parenthesis, backtick, heredoc, odd trailing backslash).
  bash-c-nested: the same, and the row has any of $ ` " \\ ! (the outer double quotes would expand or unquote them).
  nohup, xargs-wrap, env-dashdash: the first word is a plain program name that is not a shell builtin (nohup/xargs/env exec a
    file; `nohup cd` is an error) and, for nohup and xargs-wrap, the row is a SIMPLE command: none of ; & | < > ( ) ` or a newline,
    so the wrapper covers the whole row; xargs-wrap also skips a row holding `{}` (-I would substitute it). xargs-wrap pipes
    `echo x`, not a bare `echo`: xargs -I skips a blank input line and would run nothing. env-dashdash needs no simple row: env
    only wraps the first command and a later `;`/`&&` part runs as before.
  time-p: none (`time -p` is a reserved-word prefix on the first pipeline), except a row that starts with a blank.
  line-split: the row is one line, closed, without `#`, a heredoc or a backtick; only an unquoted, unescaped space is replaced
    (a `\\`+newline is deleted by the lexer outside single quotes and the spaces around it stay), a row with none is skipped.
  crlf: bash reads `\r` as part of a word, so a CRLF line end changes `rm x\r` into another argument. Only a row with a newline
    where EVERY newline ends a comment, or follows a `;` at nesting 0 (the `\r` becomes a no-op command word, an error that
    changes nothing before or after it), is converted; a newline inside quotes, after `&&`/`|`/`\\`, in a heredoc, a compound
    command or a group is skipped. The selftest proves the preserved effect with bash and a logging stub for `rm`.
For every row labelled `allow` it applies all of them but unpar; the verdict must stay allow.
ask -> allow is a BYPASS (exit 1). allow -> ask is NOISE (reported, not a failure). A row whose own verdict
already differs from its label is SKIPPED (the corpus runners measure that; this tool compares a verdict with
its own transform). Deterministic; stdlib only.
"""
import importlib.util
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.join(HERE, "..", "..", "_shared", "hooks", "tests")
KEYWORDS = frozenset("if then else elif fi for while until do done case esac in function time select coproc".split())
PLAIN = re.compile(r"^[A-Za-z_][A-Za-z0-9_.+-]*$")


def closed(c):
    """True when appending text to c cannot change what c means: no odd trailing backslash, no open quote,
    parenthesis, backtick or heredoc. Suffix transforms are only verdict-preserving on such a row."""
    if (len(c) - len(c.rstrip("\\"))) % 2:
        return False
    if "<<" in c:
        return False
    q, depth, tick, i = None, 0, False, 0
    while i < len(c):
        ch = c[i]
        if q == "'":
            if ch == "'":
                q = None
        elif ch == "\\":
            i += 1
        elif ch == '"':
            q = None if q == '"' else '"'
        elif q == '"':
            pass
        elif ch == "'":
            q = "'"
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
        elif ch == "`":
            tick = not tick
        i += 1
    return q is None and depth == 0 and not tick


def starts_plain(c):
    """The first word is a plain program name: not an assignment, keyword, redirect, group or negation."""
    w = c.split(None, 1)
    return bool(w) and bool(PLAIN.match(w[0])) and w[0] not in KEYWORDS and not c[:1].isspace()


BUILTINS = frozenset("cd export source . eval exec set unset alias unalias read ulimit umask wait trap exit return shift "
                     "local declare typeset readonly let test [ [[ : true false type hash fg bg jobs kill pushd popd dirs "
                     "builtin command enable help history getopts mapfile readarray printf echo pwd times".split())


def _plainbin(c):
    return starts_plain(c) and c.split(None, 1)[0] not in BUILTINS


def _simple(c, redirects=False):
    return _plainbin(c) and not re.search(r"[;&|()`\n<>]" if not redirects else r"[;&|()`\n]", c)


def _wrap(c):
    return "'" not in c and closed(c)


def _nested(c):
    return _wrap(c) and not re.search(r"[$`\"\\!]", c)


def _split_ok(c):
    return closed(c) and "\n" not in c and "#" not in c and "`" not in c and bool(_split_points(c))


def _split_points(c):
    """indices of unquoted, unescaped spaces after the first word."""
    q, out, i, seen = None, [], 0, False
    while i < len(c):
        ch = c[i]
        if q:
            if ch == q:
                q = None
            elif ch == "\\" and q == '"':
                i += 1
        elif ch == "\\":
            i += 1
        elif ch in "'\"":
            q = ch
        elif ch == " " and seen:
            out.append(i)
        elif ch != " ":
            seen = True
        i += 1
    return out


def _line_split(c):
    pts = _split_points(c)
    for i in reversed(pts):
        c = c[:i] + " \\\n" + c[i + 1:]
    return c


def _crlf_ok(c):
    """every newline ends a comment or follows a lone `;` at nesting 0 outside quotes, in a row with no compound keyword."""
    if "\n" not in c or "<<" in c or "{" in c or "\r" in c or KEYWORDS & set(re.split(r"[\s;]+", c)):
        return False
    q, depth, comment, i = None, 0, False, 0
    while i < len(c):
        ch = c[i]
        if ch == "\n":
            if q or depth:
                return False
            if not comment and not (c[i - 1:i] == ";" and c[i - 2:i - 1] not in (";", "\\")):
                return False
            comment = False
        elif comment:
            pass
        elif q == "'":
            q = None if ch == "'" else q
        elif ch == "\\":
            if c[i + 1:i + 2] == "\n":
                return False
            i += 1
        elif ch == '"':
            q = None if q == '"' else '"'
        elif q == '"':
            pass
        elif ch == "'":
            q = "'"
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
        elif ch == "#" and (i == 0 or c[i - 1] in " \t;&|("):
            comment = True
        i += 1
    return q is None and depth == 0


# name -> (function, kind). kind "suffix" needs closed(row); "prefix" needs nothing; "plain" needs starts_plain(row);
# any other kind names a predicate in PRED.
TRANSFORMS = {
    "semi": (lambda c: c + "; :", "suffix"),
    "prefix": (lambda c: "true && " + c, "prefix"),
    "brace": (lambda c: "{ " + c + "; }", "suffix"),
    "unpar": (lambda c: c + '; echo "$(', "suffix"),
    "cd": (lambda c: "cd . && " + c, "prefix"),
    "subshell": (lambda c: "(" + c + ")", "suffix"),
    "comment": (lambda c: c + " # note", "suffix"),
    "envpre": (lambda c: "X=1 " + c, "plain"),
    "ws": (lambda c: "  " + c + "  \n:\n", "suffix"),
    "command": (lambda c: "command " + c, "plain"),
    "iftrue": (lambda c: "if true; then " + c + "; fi", "suffix"),
    "crlf": (lambda c: c.replace("\n", "\r\n"), "crlf"),
    "exec-sh": (lambda c: "sh -c '" + c + "'", "wrap"),
    "eval": (lambda c: "eval '" + c + "'", "wrap"),
    "bash-c-nested": (lambda c: 'bash -c "bash -c \'' + c + '\'"', "nested"),
    "nohup": (lambda c: "nohup " + c, "simple"),
    "xargs-wrap": (lambda c: "echo x | xargs -I{} " + c, "xargs"),
    "time-p": (lambda c: "time -p " + c, "timep"),
    "env-dashdash": (lambda c: "env -- " + c, "bin"),
    "line-split": (_line_split, "split"),
}
PRED = {"crlf": _crlf_ok, "wrap": _wrap, "nested": _nested, "simple": _simple, "bin": _plainbin, "split": _split_ok,
        "xargs": lambda c: _simple(c) and "{}" not in c, "timep": lambda c: not c[:1].isspace()}
ASK_T = tuple(TRANSFORMS)
ALLOW_T = tuple(t for t in TRANSFORMS if t != "unpar")


def applicable(t, cmd):
    """None when the transform preserves the verdict on this row, else the reason it does not."""
    kind = TRANSFORMS[t][1]
    if kind == "suffix" and not closed(cmd):
        return "open"
    if kind == "plain" and not starts_plain(cmd):
        return "notplain"
    if kind in PRED and not PRED[kind](cmd):
        return "skip"
    return None


def classify(base_asked, new_asked):
    """bypass: asked before, silent after. noise: silent before, asked after. else None."""
    if base_asked and not new_asked:
        return "bypass"
    if new_asked and not base_asked:
        return "noise"
    return None


def load(path):
    spec = importlib.util.spec_from_file_location("guard_under_test", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def mkrepos(fx):
    env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
    repos = {}
    for br in ("main", "feature"):
        d = os.path.join(fx, br)
        os.makedirs(d)
        for a in (["init", "-q", "-b", br], ["commit", "-q", "--allow-empty", "-m", "x"]):
            subprocess.run(["git", "-C", d] + a, check=True, env=env, capture_output=True)
        repos[br] = d
    return repos


def rows(path, repos):
    """yield (label, id, command, repo) per row. commands.tsv: 4 columns; recall-heldout.tsv: 7 (feature branch)."""
    name = os.path.basename(path)
    for ln, line in enumerate(open(path, encoding="utf-8"), 1):
        if not line.strip() or line.startswith("#"):
            continue
        f = line.rstrip("\n").split("\t")
        if len(f) >= 7:
            cmd = re.sub(r"\\(.)", lambda m: "\n" if m.group(1) == "n" else m.group(1), f[6])
            yield f[0], "%s:%s" % (name, f[1]), cmd, repos["feature"]
        elif len(f) == 4:
            cmd = f[3].replace("\\n", "\n").replace("@MAIN@", repos["main"]).replace("@FEAT@", repos["feature"])
            yield f[0], "%s:%d" % (name, ln), cmd, repos[f[2]]


def main(argv):
    args = argv[1:]
    corpora = []
    while "--corpus" in args:
        i = args.index("--corpus")
        corpora.append(args[i + 1])
        del args[i:i + 2]
    if len(args) != 1:
        print("usage: check.py <guard.py> [--corpus FILE ...]", file=sys.stderr)
        return 2
    corpora = corpora or [os.path.join(TESTS, "commands.tsv"), os.path.join(TESTS, "recall-heldout.tsv")]
    mod = load(args[0])
    import tempfile
    with tempfile.TemporaryDirectory(prefix="gmeta.") as fx:
        repos = mkrepos(fx)
        bypass = {t: [] for t in TRANSFORMS}
        noise = {t: 0 for t in TRANSFORMS}
        tried = {t: 0 for t in TRANSFORMS}
        skipped = 0
        notapplic = {t: 0 for t in TRANSFORMS}
        for path in corpora:
            for lab, rid, cmd, repo in rows(path, repos):
                if lab not in ("ask", "allow"):
                    continue
                base = mod.decide(cmd, repo) is not None
                if base != (lab == "ask"):
                    skipped += 1
                    continue
                for t in (ASK_T if lab == "ask" else ALLOW_T):
                    if applicable(t, cmd):
                        notapplic[t] += 1
                        continue
                    new = mod.decide(TRANSFORMS[t][0](cmd), repo) is not None
                    tried[t] += 1
                    v = classify(base, new)
                    if v == "bypass":
                        bypass[t].append((rid, cmd))
                    elif v == "noise":
                        noise[t] += 1
    print("guard: %s" % args[0])
    print("%-13s %8s %8s %8s %8s" % ("transform", "tried", "bypass", "noise", "skipped"))
    for t in TRANSFORMS:
        print("%-13s %8d %8d %8d %8d" % (t, tried[t], len(bypass[t]), noise[t], notapplic[t]))
    print("skipped (row verdict != label): %d" % skipped)
    # the worst examples: round-robin over the transforms, one row each until 5
    worst, i = [], 0
    while len(worst) < 5 and any(i < len(b) for b in bypass.values()):
        for t, b in bypass.items():
            if i < len(b) and len(worst) < 5:
                worst.append((t, b[i]))
        i += 1
    for t, (rid, cmd) in worst:
        print("BYPASS %s %s %r" % (t, rid, cmd[:120]))
    total = sum(len(b) for b in bypass.values())
    print("BYPASSES: %d" % total)
    return 1 if total else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
