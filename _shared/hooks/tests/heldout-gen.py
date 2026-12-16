#!/usr/bin/env python3
"""heldout-gen.py <repo-root> -- build the HELD-OUT corpus for destructive-guard.py, mechanically.

Nothing here is hand-written: every command is a logical command line extracted from files this repo
already ships (workflow `run:` blocks, Makefile recipes, scripts/*.sh column-0 commands), so the guard's
author never chose them. Output (stdout, TSV, sorted by source then line, first occurrence kept):

    label<TAB>rule<TAB>source:line<TAB>command (a literal \\n is a newline, as in commands.tsv)

Labels come from LABEL_RULES below -- an ordered, written rule list over the RAW text that never calls the
guard. Default label is `allow`. `allow?` marks the one debatable family (see note): still allow-worthy.

Deterministic: stdlib only, sorted traversal, no clock, no environment. Run twice -> identical bytes.
"""
import glob
import os
import re
import subprocess
import sys

root = sys.argv[1] if len(sys.argv) > 1 else "."

SOURCES = [  # (kind, glob) -- in this order
    ("workflow", ".github/workflows/*.y*ml"),
    ("make", "Makefile"),
    ("script", "scripts/*.sh"),
    ("workflow", "prod-new/template/.github/workflows/*.y*ml"),
    ("make", "prod-new/template/Makefile"),
]

HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")


def quote_open(text):
    """True when `text` ends inside a single or double quote (comments after # ignored outside quotes)."""
    q = None
    i = 0
    while i < len(text):
        c = text[i]
        if q:
            if c == "\\" and q == '"':
                i += 1
            elif c == q:
                q = None
        elif c == "\\":
            i += 1
        elif c in "'\"":
            q = c
        elif c == "#" and (i == 0 or text[i - 1] in " \t"):
            while i < len(text) and text[i] != "\n":
                i += 1
            continue
        i += 1
    return q is not None


def logical_lines(lines):
    """Yield (first_lineno, text) per logical shell command: joins backslash-newline, open quotes,
    trailing && || | and heredoc bodies. `lines` is [(lineno, str)]."""
    buf, start, heredoc = None, None, None
    for ln, raw in lines:
        if heredoc:
            buf += "\n" + raw
            if raw.strip() == heredoc:
                heredoc = None
                yield start, buf
                buf = None
            continue
        if buf is None:
            if not raw.strip() or raw.strip().startswith("#"):
                continue
            buf, start = raw, ln
        else:
            buf += "\n" + raw
        stripped = re.sub(r"\s+#.*$", "", buf.rstrip()) if not quote_open(buf) else buf.rstrip()
        if quote_open(buf) or buf.endswith("\\") or re.search(r"(&&|\|\||\|)\s*$", stripped):
            continue
        m = HEREDOC.search(buf)
        if m and not buf.lstrip().startswith("#"):
            heredoc = m.group(2)
            continue
        yield start, buf
        buf = None
    if buf is not None:
        yield start, buf


OPENERS = re.compile(r"^(if|for|while|until|case|select)\b|^[A-Za-z_][A-Za-z0-9_]*\(\)\s*\{|^function\s|(\{|\(|\bthen|\bdo|\bin)\s*(#.*)?$")
CLOSERS = re.compile(r"^(\}|\)|fi|done|esac|else|elif|then|do|;;)\b|^[})]")


def units(lines):
    """Column-0 UNITS of a shell script: one logical command, or one whole compound (if/for/while/case,
    a function definition, a multi-line array or group) with its indented body and its closer. The body of a
    compound is not a separate command: the shell, and a Bash tool call, take it as one."""
    cur = None
    start = None
    for n, text in logical_lines(lines):
        col0 = text[:1] not in (" ", "\t")
        first = text.lstrip()
        if cur is not None and (not col0 or CLOSERS.match(first)):
            cur += "\n" + text
            if col0 and CLOSERS.match(first) and not OPENERS.search(first):
                yield start, cur
                cur = None
            continue
        if cur is not None:
            yield start, cur
            cur = None
        if not col0 or first.startswith("#"):
            continue
        if OPENERS.search(first):
            cur, start = text, n
        else:
            yield n, text
    if cur is not None:
        yield start, cur


def workflow_blocks(path):
    """[(lineno, [(lineno, line)])] -- every `run:` value, dedented, as shell lines."""
    src = open(path, encoding="utf-8").read().split("\n")
    out = []
    i = 0
    while i < len(src):
        m = re.match(r"^(\s*)(- )?run:\s*(.*)$", src[i])
        if not m:
            i += 1
            continue
        col = len(m.group(1)) + (2 if m.group(2) else 0)
        val = m.group(3).rstrip()
        if re.match(r"^[|>][+-]?\d*$", val):
            blk = []
            j = i + 1
            while j < len(src) and (not src[j].strip() or len(src[j]) - len(src[j].lstrip()) > col):
                blk.append((j + 1, src[j]))
                j += 1
            ind = min([len(l) - len(l.lstrip()) for _, l in blk if l.strip()] or [0])
            out.append([(n, l[ind:]) for n, l in blk])
            i = j
        else:
            if len(val) > 1 and val[0] == val[-1] and val[0] in "'\"":
                val = val[1:-1]
            if val:
                out.append([(i + 1, val)])
            i += 1
    return out


def make_recipes(path):
    src = open(path, encoding="utf-8").read().split("\n")
    out, i = [], 0
    while i < len(src):
        if src[i].startswith("\t"):
            n, line = i + 1, src[i][1:]
            while line.endswith("\\") and i + 1 < len(src):
                i += 1
                line = line[:-1].rstrip() + " " + src[i].lstrip("\t").strip()
            line = line.lstrip("@-+ ")
            line = line.replace("$$", "\x00")
            line = re.sub(r"\$\(([A-Za-z_][A-Za-z0-9_.-]*)\)", r"\1_VAL", line)  # make variable -> plain word
            line = re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_.-]*)\}", r"\1_VAL", line)
            out.append((n, line.replace("\x00", "$")))
        i += 1
    return out


def script_toplevel(path):
    src = open(path, encoding="utf-8").read().split("\n")
    lines = [(i + 1, l) for i, l in enumerate(src)]
    if lines and lines[0][1].startswith("#!"):
        lines = lines[1:]
    return units(lines)


# ---------------------------------------------------------------- labelling (never consults the guard)
# Ordered; first match wins. (label, rule id, regex over the raw logical command). Written from the guard's
# documented threat model (docs/destructive-guard.md, "What asks"), not from its output.
SQL = r"\b(psql|pgcli|mysql|mariadb|sqlite3|duckdb|mongosh)\b[\s\S]*\b(DROP\s+(TABLE|DATABASE|SCHEMA)|TRUNCATE)\b"
RM_R = r"\brm\s+(-[a-zA-Z]*[rR][a-zA-Z]*|--recursive)\b"
SYS_TARGET = r"(\s|=)(/|~|\$HOME|\"\$HOME\"|\.|\.\.|\*|/\*|~/\*|/usr|/etc|/var|/tmp|/home|/opt|/bin|/lib)/?(\s|$|;|&|\|)"
LABEL_RULES = [
    ("ask", "R1-rm-system-target", RM_R + r"[^;&|\n]*" + SYS_TARGET),
    ("ask", "R1-rm-no-preserve-root", r"\brm\b.*--no-preserve-root"),
    ("ask", "R2-push-protected-branch", r"\bgit\s+push\b[^|;&\n]*(\s|:|/)(main|master)(\s|$|;|&|\))"),
    ("ask", "R2-push-force", r"\bgit\s+push\b[^|;&\n]*(\s--force\b|\s--force-with-lease\b|\s--mirror\b|\s-[a-zA-Z]*f[a-zA-Z]*\b|\s\+\S)"),
    ("ask", "R3-git-reset-hard", r"\bgit\s+(-C\s+\S+\s+)?reset\s+[^|;&\n]*--hard"),
    ("ask", "R3-git-clean-fd", r"\bgit\s+clean\s+-[a-zA-Z]*f[a-zA-Z]*[dx]|\bgit\s+clean\s+-[a-zA-Z]*[dx][a-zA-Z]*f"),
    ("ask", "R3-git-discard-all", r"\bgit\s+(checkout\s+--\s+\.|restore\s+\.)(\s|$)"),
    ("ask", "R3-git-branch-D", r"\bgit\s+branch\s+(-D|--delete\s+--force)\b"),
    ("ask", "R3-git-stash-drop", r"\bgit\s+stash\s+(drop|clear)\b"),
    ("ask", "R3-git-worktree-force-remove", r"\bgit\s+(-C\s+\S+\s+)?worktree\s+remove\b[^|;&\n]*(--force|\s-f\b)"),
    ("ask", "R4-docker-prune", r"\b(docker|podman)\s+(system|image|volume|container|network|builder)\s+prune\b"),
    ("ask", "R4-docker-rm-f-or-kill", r"\bdocker\s+(rm\s+(-[a-zA-Z]*f|--force)|kill)\b"),
    ("ask", "R5-kubectl-delete", r"\bkubectl\s+delete\b"),
    ("ask", "R5-terraform-destroy", r"\b(terraform|tofu)\s+destroy\b|\bapply\s+-destroy\b"),
    ("ask", "R6-sql-drop-truncate", SQL),
    ("ask", "R7-chmod-R-777", r"\bchmod\s+(-[a-zA-Z]*R[a-zA-Z]*)\s+0?777\b"),
    ("ask", "R7-mkfs-dd-dev", r"\bmkfs(\.\w+)?\b|\bdd\b[^|;&\n]*\bof=/dev/(?!null\b)"),
    # Debatable but allow-worthy: a recursive delete of a path the script itself made (mktemp dir, build dir).
    ("allow?", "A1-rm-r-of-own-scratch", RM_R),
    ("allow?", "A2-git-clean-or-reset-nonhard", r"\bgit\s+(clean|reset|checkout\s+-f)\b"),
]
LABEL_RULES = [(l, r, re.compile(p, re.S)) for l, r, p in LABEL_RULES]


def label(cmd):
    for lab, rid, rx in LABEL_RULES:
        if rx.search(cmd):
            return lab, rid
    return "allow", "-"


def main():
    seen = {}
    dropped = []
    rows = []
    for kind, pattern in SOURCES:
        for path in sorted(glob.glob(os.path.join(root, pattern))):
            rel = os.path.relpath(path, root)
            if kind == "workflow":
                cands = [c for blk in workflow_blocks(path) for c in units(blk)]
            elif kind == "make":
                cands = [(n, t) for n, t in logical_lines(make_recipes(path))]
            else:
                cands = list(script_toplevel(path))
            for n, st in cands:
                st = st.strip()
                if not st or st.startswith("#"):
                    continue
                st = re.sub(r"\$\{\{[^}]*\}\}", "GHEXPR", st)  # a GitHub expression -> a plain word
                one = st.replace("\t", " ").replace("\n", "\\n")
                if one in seen:
                    continue
                seen[one] = 1
                if subprocess.run(["bash", "-n"], input=st + "\n", text=True, capture_output=True).returncode != 0:
                    dropped.append("%s:%d" % (rel, n))  # a fragment the extractor cut wrongly: not a command
                    continue
                lab, rid = label(st)
                rows.append((lab, rid, "%s:%d" % (rel, n), one))
    print("# label<TAB>labelling rule<TAB>source:line<TAB>command (literal \\n = newline). Generated by heldout-gen.py; do not edit.")
    for r in rows:
        print("\t".join(r))
    print("# dropped %d extraction fragments that fail `bash -n`: %s" % (len(dropped), " ".join(dropped)))


main()
