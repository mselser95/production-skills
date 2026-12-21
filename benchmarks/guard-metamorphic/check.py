#!/usr/bin/env python3
"""check.py <guard.py> [--corpus FILE ...] -- metamorphic test of the destructive guard's decide().

Reads the corpora READ-ONLY (default: _shared/hooks/tests/commands.tsv and recall-heldout.tsv). For every row
labelled `ask` it applies verdict-preserving transforms and requires the verdict to stay ask:
  semi `; :`  prefix `true && `  brace `{ ...; }`  cd `cd . && `  subshell `(...)`  comment ` # note`
  envpre `X=1 `  ws leading/trailing blanks + a newline-separated `:` line  command `command `  iftrue `if true; then ...; fi`
  unpar  append `; echo "$(` (an unclosed substitution: unparsable, must still ask, fail closed; ask rows only)
Transforms that append text (semi brace unpar subshell comment ws iftrue) skip a row that ends in an odd number of
backslashes or leaves a quote, parenthesis, backtick or heredoc open (the suffix would change the command, not wrap it);
envpre and command skip a row whose first word is not a plain program name. Skips are counted per transform.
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


# name -> (function, kind). kind "suffix" needs closed(row); "prefix" needs nothing; "plain" needs starts_plain(row).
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
}
ASK_T = tuple(TRANSFORMS)
ALLOW_T = tuple(t for t in TRANSFORMS if t != "unpar")


def applicable(t, cmd):
    """None when the transform preserves the verdict on this row, else the reason it does not."""
    kind = TRANSFORMS[t][1]
    if kind == "suffix" and not closed(cmd):
        return "open"
    if kind == "plain" and not starts_plain(cmd):
        return "notplain"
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
    print("%-9s %8s %8s %8s %8s" % ("transform", "tried", "bypass", "noise", "skipped"))
    for t in TRANSFORMS:
        print("%-9s %8d %8d %8d %8d" % (t, tried[t], len(bypass[t]), noise[t], notapplic[t]))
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
