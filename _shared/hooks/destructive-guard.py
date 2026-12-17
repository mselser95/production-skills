#!/usr/bin/env python3
"""destructive-guard.py -- a Claude Code PreToolUse hook for the Bash tool.

Asks (never a silent deny) before a destructive command runs; every other command
passes with ZERO output and exit 0.

Contract (Claude Code hooks reference, https://code.claude.com/docs/en/hooks.md):
  stdin   {"tool_name": "Bash", "tool_input": {"command": "..."}, "cwd": "...", ...}
  stdout  {"hookSpecificOutput": {"hookEventName": "PreToolUse",
           "permissionDecision": "ask", "permissionDecisionReason": "..."}}
          permissionDecision is allow | deny | ask | defer; "ask" hands the call to the user.
  A hook that prints nothing and exits 0 leaves the normal permission flow untouched.
Invalid hook JSON on stdin fails OPEN (one line on stderr, exit 0): there is no command to judge.
A COMMAND the guard cannot analyse (unparsable, nested too deeply, an internal error, a repository or
directory it cannot resolve) fails CLOSED: it asks.

Run it as `python3 -I destructive-guard.py` (isolated: no cwd or PYTHONPATH import, no
dependency beyond the standard library). Idea adopted from gstack's careful hook; the
code, the rule set and the corpus are ours.

Scope: a best-effort screen over what the shell is ABOUT to run, not a sandbox. It parses
the command with shlex (&&, ||, ;, |, &, newlines, $( ), backticks, heredocs), unwraps
env / sudo / xargs / timeout / nice / ssh and shells run with -c (recursively), resolves
literal same-command assignments (`d=/; rm -rf $d`), and applies the rules below.
DESTRUCTIVE_GUARD_DISABLE=1 turns it off (the output then says nothing).
"""
import json
import os
import re
import shlex
import subprocess
import sys

MAX_DEPTH = 6
SHELLS = {"bash", "sh", "zsh", "dash", "ksh", "ash", "fish"}
class TooComplex(Exception):
    """The command uses shell syntax this guard does not model: it asks instead of guessing."""


REDIRECTS = {">", ">>", "<", ">&", "<&", "&>", "&>>", "<<", "<<-", "<<<", ">|", "<>"}
SPLIT = {";", "&&", "||", "|", "&", "(", ")", "|&", ";;", ";&", ";;&", "<(", ">("}
PROTECTED = {"main", "master"}
DB_CLIENTS = {"psql", "pgcli", "mysql", "mariadb", "sqlite3", "litecli", "sqlcmd", "sqlplus",
              "clickhouse-client", "cockroach", "duckdb", "mongosh", "mongo", "usql", "pg_restore"}
CHECKED = {"rm", "git", "docker", "podman", "nerdctl", "kubectl", "oc", "terraform", "tofu", "terragrunt",
           "chmod", "dd", "find", "ssh", "eval", "shred", "truncate", "rsync", "chown", "chgrp",
           "docker-compose"} | SHELLS
SAFE_READONLY = {"ls", "cat", "echo", "true", "false", "pwd", "whoami", "id", "date", "head", "tail", "grep", "wc",
                 "printenv", "uname", "df", "du", "ps", "which", "stat", "file", "sort", "uniq", "hostname", "sleep",
                 "test", "env", "printf", "diff", "jq", "less", "more", "basename", "dirname", "realpath", "readlink"}
SCRIPT_RUNNERS = {"python", "python3", "node", "ruby", "perl", "php", "deno", "bun"}
SQL_RE = re.compile(r"\bDROP\s+(TABLE|DATABASE|SCHEMA)\b|\bTRUNCATE\s+(TABLE\s+)?[\w\"'`.\[]", re.I)
ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
HEX_ID = re.compile(r"^[0-9a-f]{12,64}$")
GLOB_CHARS = set("*?[")
SYSTEM_TOP = re.compile(r"^/[^/]*/?$")  # "/" or one component: /usr, /tmp, /home


# ---------------------------------------------------------------- parsing

def find_heredoc(line):
    """First `<<[-]DELIM` OUTSIDE quotes and not a `<<<` here-string: (start, delim) or None."""
    q, i = None, 0
    while i < len(line):
        c = line[i]
        if q:
            if c == q:
                q = None
            elif c == "\\" and q == '"':
                i += 1
        elif c == "\\":
            i += 1
        elif c in "'\"":
            q = c
        elif line.startswith("<<<", i):
            i += 3
            continue
        elif line.startswith("<<", i):
            m = re.match(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1", line[i:])
            if m:
                return i, m.group(2)
            i += 2
            continue
        i += 1
    return None


def strip_heredocs(text):
    """Return (text without heredoc bodies, [(header_prefix, body)])."""
    lines = text.split("\n")
    out, bodies, i = [], [], 0
    while i < len(lines):
        line = lines[i]
        out.append(line)
        hd = find_heredoc(line)
        i += 1
        if not hd:
            continue
        start, delim = hd
        body = []
        while i < len(lines) and lines[i].strip() != delim:
            body.append(lines[i])
            i += 1
        i += 1  # the delimiter line
        bodies.append((line[:start], "\n".join(body)))
    return "\n".join(out), bodies


def narrow_syntax(body):
    """Drop two forms that cannot run anything by themselves, so the strict operator check does not ask on them:
    an empty array `name=()` and the header `name()` / `function name()` of a brace function definition. Only
    the HEADER goes: the body stays in the text and is analysed as if run in place (a superset of a later call)."""
    body = re.sub(r"(^|[\s;&|({])([A-Za-z_][A-Za-z0-9_]*)=\(\)(?=[\s;&|)}]|$)", r"\1\2=", body)
    body = re.sub(r"(^|[;&|\n{]\s*|^\s*)(?:function\s+[A-Za-z_][A-Za-z0-9_:-]*(?:\s*\(\))?|[A-Za-z_][A-Za-z0-9_:-]*\s*\(\))\s*(?=\{)", r"\1", body)
    return body


def tokenize(text):
    text = text.replace("\\\n", " ").replace("\n", " ; ")
    lex = shlex.shlex(text, posix=True, punctuation_chars=True)
    lex.whitespace_split = True
    lex.commenters = ""
    toks = list(lex)
    segs, cur, depth = [], [], 0
    for t in toks:
        if re.fullmatch(r"[();<>|&]+", t) and t not in SPLIT and t not in REDIRECTS:
            raise TooComplex("unknown operator %r" % t)
        if t in SPLIT:
            segs.append(cur)
            cur = []
            depth += 1 if t in ("(", "<(", ">(") else -1 if t == ")" else 0
            if depth < 0:
                raise TooComplex("unbalanced )")
        else:
            cur.append(t)
    segs.append(cur)
    if depth != 0:
        raise TooComplex("unbalanced (")
    return [sg for sg in segs if sg]


def not_literal(word):
    """A program word that is still a pattern, expansion or quoted after parsing is not a name we can judge."""
    if word in ("[", "[[", "]]", "}", "{"):  # test and group builtins
        return False
    return bool(re.search(r"[$`\\'\"*?\[\]{}~]", word))


VAR_PATH = re.compile(r"\$(?:\{[A-Za-z_]\w*\}|[A-Za-z_]\w*)(?:/[A-Za-z0-9_.+-]+)+")


def quoted_var_path(word, text):
    """`"$bin/tool"`: a command name that is a variable directory plus a literal file name. The program run is the
    literal tail whatever the variable holds, so it is judged by that tail (base()). Only when every occurrence of
    the word in the command is inside double quotes: unquoted, the variable could split into words."""
    return bool(VAR_PATH.fullmatch(word)) and text.count(word) == text.count('"' + word + '"') > 0


def drop_redirects(seg):
    out, skip = [], False
    for t in seg:
        if skip:
            skip = False
            continue
        if re.fullmatch(r"\d*[<>]+&?\d*-?", t):  # `>`, `2>`, `>>`, `>&`, `2>&1`
            if not re.search(r"&\d", t) and not t.endswith("&"):
                skip = not re.search(r"[<>]\S", t)
            elif t.endswith("&"):
                skip = True
            continue
        out.append(t)
    return out


def base(tok):
    return os.path.basename(tok.rstrip("/")) if "/" in tok else tok


def subst(tok, env):
    """Replace $NAME / ${NAME} the same command assigned to a literal."""
    def rep(m):
        name = m.group(1) or m.group(2)
        return env.get(name, m.group(0))
    return re.sub(r"\$(?:\{([A-Za-z_]\w*)\}|([A-Za-z_]\w*))", rep, tok)


def unwrap(seg):
    """Strip wrapper programs; return (argv, via_xargs, alt, why).

    argv is what the wrappers leave when their options are parsed as we understand them. When a wrapper
    carried an option we cannot be sure how many words it consumed, so `alt` is the same words re-aligned on
    the first program we have rules for; the caller checks BOTH, never one instead of the other. `why` is a
    reason to ask outright (an ambiguous wrapper, su / runuser with options)."""
    via_xargs = False
    i = 0
    opt_wrapper = False  # a wrapper carried an option: we cannot be sure how many words it consumed
    why = None
    while i < len(seg):
        t = seg[i]
        b = base(t)
        if ASSIGN_RE.match(t) or t in ("do", "then", "else", "elif", "if", "while", "until", "!", "{", "}"):
            i += 1
        elif b in ("sudo", "doas"):
            i += 1
            while i < len(seg) and seg[i].startswith("-"):
                CTX["cwd_moved"] = opt_wrapper = True  # ANY option of a wrapper may change the directory (-D, -i, -iu, --login ...)
                i += 2 if seg[i] in ("-u", "-g", "-h", "-p", "-C", "-D", "-R", "-T", "-U", "-r", "-t") else 1
        elif b == "env":
            i += 1
            while i < len(seg) and (seg[i].startswith("-") or ASSIGN_RE.match(seg[i])):
                if seg[i].startswith("-"):
                    CTX["cwd_moved"] = opt_wrapper = True  # ANY env option (-C, -iC, --chdir ...) may change the directory
                i += 2 if seg[i] in ("-u", "-C", "-S", "--unset", "--chdir") else 1
        elif b in ("su", "runuser"):  # login shells: any option moves the directory and hides the command
            i += 1
            if any(x.startswith("-") for x in seg[i:]):  # -c CMD, -cCMD, --command, -l, - ...: ask, do not parse
                CTX["cwd_moved"] = True
                why = "%s with options (it may run a command string or a login shell)" % b
            opt_wrapper = True
            while i < len(seg) and seg[i].startswith("-"):
                i += 1
        elif b in ("command", "builtin", "nohup", "time", "exec", "stdbuf", "setsid", "caffeinate", "unbuffer"):
            i += 1
            while i < len(seg) and seg[i].startswith("-"):
                i += 1
        elif b in ("nice", "ionice"):
            i += 1
            while i < len(seg) and seg[i].startswith("-"):
                i += 2 if seg[i] in ("-n", "-c") else 1
        elif b == "timeout":
            i += 1
            while i < len(seg) and seg[i].startswith("-"):
                i += 2 if seg[i] in ("-s", "-k", "--signal", "--kill-after") else 1
            i += 1  # the duration
        elif b == "xargs":
            via_xargs = True
            i += 1
            while i < len(seg) and seg[i].startswith("-"):
                i += 2 if seg[i] in ("-I", "-n", "-P", "-d", "-L", "-s", "-E", "-a") else 1
        else:
            break
    rest = seg[i:]
    alt = None
    if opt_wrapper and rest and base(rest[0]) not in CHECKED:
        for j, tok in enumerate(rest):  # re-align on the first program we have rules for
            if base(tok) in CHECKED or tok.startswith("mkfs"):
                alt = rest[j:]
                break
        if alt is None and not why and base(rest[0]) not in SAFE_READONLY | DB_CLIENTS | SCRIPT_RUNNERS:
            why = "wrapper options make the command ambiguous (%s)" % rest[0]
    return rest, via_xargs, alt, why


# ---------------------------------------------------------------- rules

def flags_of(args):
    """(set of long flags, string of all short-flag letters) up to a bare `--`."""
    longs, shorts = set(), ""
    for a in args:
        if a == "--":
            break
        if a.startswith("--"):
            longs.add(a.split("=", 1)[0])
        elif a.startswith("-") and len(a) > 1 and not a[1].isdigit():
            shorts += a[1:]
    return longs, shorts


def positionals(args):
    out, dashdash = [], False
    for a in args:
        if dashdash or not a.startswith("-") or a == "-":
            out.append(a)
        elif a == "--":
            dashdash = True
    return out


def norm(p):
    n = os.path.normpath(p)
    return "/" + n.lstrip("/") if n.startswith("//") else n  # POSIX keeps exactly two leading slashes


def home_dir():
    return norm(os.environ.get("HOME") or os.path.expanduser("~") or "/")


def expand_home(t):
    h = home_dir()
    for pre in ("$HOME", "${HOME}"):
        if t == pre or t.startswith(pre + "/"):
            return h + t[len(pre):]
    if t == "~" or t.startswith("~/"):
        return h + t[1:]
    return t


# A recursive delete of a system tree or of a top-level entry of a user's home destroys data nobody can rebuild
# from the repository (a database directory, Documents, a mounted volume). Scratch and cache trees are exempt.
SYSTEM_TREES = ("/etc", "/usr", "/var", "/opt", "/lib", "/lib32", "/lib64", "/libexec", "/bin", "/sbin", "/boot",
                "/srv", "/Library", "/System", "/Applications", "/Volumes", "/mnt", "/media", "/private/etc",
                "/private/var", "/snap", "/nix")
SCRATCH_TREES = ("/var/tmp", "/var/folders", "/var/cache", "/private/var/folders", "/private/var/tmp",
                 "/private/var/db")
HOME_PARENTS = ("/home", "/Users", "/root")


def data_root_reason(n):
    """Why the normalised absolute path `n` is a tree whose deletion is not scratch work, or None."""
    if any(n == s or n.startswith(s + "/") for s in SCRATCH_TREES):
        return None
    for s in SYSTEM_TREES:
        if n == s or n.startswith(s + "/"):
            return "a system tree (%s)" % s
    parent = os.path.dirname(n)
    if parent == home_dir() or parent in HOME_PARENTS or os.path.dirname(parent) in ("/home", "/Users"):
        return "a user's home or a top-level entry of it (documents, keys, dotfiles)"
    return None


def rm_target_reason(t, assigned, cwd=None):
    e = expand_home(t)
    if not any(c in e for c in "$`*?["):
        if not e.startswith("/") and cwd is None:
            return "a relative path while the working directory is unknown"
        n = norm(e if e.startswith("/") else os.path.join(cwd, e))
        h = home_dir()
        if n == "/" or n == h or h.startswith(n.rstrip("/") + "/") or n.count("/") <= 1:
            return "a path that resolves to %s (root, home, an ancestor of home or a top-level directory)" % n
        if e.startswith("/"):
            dr = data_root_reason(n)
            if dr:
                return "%s: %s" % (n, dr)
    if t in ("/", "~") or re.fullmatch(r"(~|/)(/+)?(\*|\.\*)?", t):
        return "root or home"
    if re.fullmatch(r"(\$HOME|\$\{HOME\})(/+)?(\*|\.\*)?", t):
        return "$HOME"
    if re.fullmatch(r"(\./)*(\.\./?)+(\*)?|\.|\./?\*?|\.\*", t):
        return "the current or a parent directory"
    if any(c in GLOB_CHARS for c in t):
        return "a glob"
    if t.startswith("~") and not t.startswith("~/") and "/" not in t:
        return "another user's home"
    if "$" in t or "`" in t:
        if re.match(r"(\$HOME|\$\{HOME\})/[^$*?\[]", t):
            return None
        return "an unset or unknowable variable"
    return None


def check_rm(args, via_xargs, assigned, cwd=None):
    longs, shorts = flags_of(args)
    recursive = "r" in shorts or "R" in shorts or "--recursive" in longs
    if "--no-preserve-root" in longs:
        return "rm --no-preserve-root"
    if not recursive:
        return None
    targets = positionals(args)
    if via_xargs and not targets:
        return "rm -r on paths read from stdin"
    for t in targets:
        why = rm_target_reason(t, assigned, cwd)
        if why:
            return "rm -r on %s (%s)" % (t, why)
    return None


# Set once per command by decide(): the command moves the working directory (cd / pushd / popd) or the
# repository (-C, --git-dir, --work-tree, GIT_DIR, GIT_WORK_TREE) anywhere in its text, nested included.
# Tracking those is a state machine a review kept breaking, so the guard stops trying: the cwd becomes
# unknown and an implicit `git push` asks; with a moved repository EVERY `git push` asks.
CTX = {"git_moved": False, "cwd_moved": False}


def current_branch(cwd):
    """The checked-out branch ("" when detached), or None when the repository cannot be resolved."""
    if cwd is None:
        return None
    try:
        r = subprocess.run(["git", "-C", cwd, "symbolic-ref", "--short", "-q", "HEAD"],
                           capture_output=True, text=True, timeout=3)
    except Exception:
        return None
    if r.returncode == 0:
        return r.stdout.strip()
    return "" if r.returncode == 1 and not r.stderr.strip() else None


def ref_is_protected(ref):
    ref = ref.lstrip("+")
    dst = ref.split(":", 1)[1] if ":" in ref else ref
    dst = re.sub(r"^refs/heads/", "", dst)
    return dst in PROTECTED


def check_git_push(args, cwd):
    longs, shorts = flags_of(args)
    if "--force" in longs or "--force-with-lease" in longs or "--force-if-includes" in longs \
            or "--mirror" in longs or "f" in shorts:
        return "git push --force"
    pos = positionals(args)
    refs = pos[1:]  # pos[0] is the remote (or the only arg)
    if "--delete" in longs or "d" in shorts:
        return "git push --delete (removes a ref on the remote)"
    if "--prune" in longs:
        return "git push --prune (removes remote refs that have no local counterpart)"
    for r in refs:
        if r.startswith(":") and len(r) > 1:
            return "git push of an empty source (%s deletes the remote ref)" % r
    for r in refs:
        if r.startswith("+"):
            return "git push with a +refspec (forced)"
        if ref_is_protected(r):
            return "git push to %s" % r.split(":")[-1]
    if "--all" in longs:
        return "git push --all"
    # No explicit destination: the push goes where HEAD is. Ask only if HEAD is protected.
    implicit = not refs or all(r == "HEAD" or r == "@" for r in refs)
    if CTX["git_moved"]:
        return "git push while the repository may have been moved (-C, --git-dir, --work-tree, GIT_DIR)"
    if implicit:
        b = current_branch(cwd)
        if b is None:
            return "git push whose repository or branch cannot be resolved"
        if b in PROTECTED:
            return "git push from the %s branch" % b
    return None


def check_git(args, cwd, via_xargs):
    i = 0
    while i < len(args) and args[i].startswith("-"):  # git global options (their values are skipped)
        i += 2 if args[i] in ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path") else 1
    if i >= len(args):
        return None
    sub, rest = args[i], args[i + 1:]
    longs, shorts = flags_of(rest)
    pos = positionals(rest)
    if sub == "push":
        return check_git_push(rest, cwd)
    if sub == "reset":
        if "--hard" in longs:
            return "git reset --hard"
        if ("--soft" in longs or "--mixed" in longs) and any(re.match(r"(origin|upstream|remotes?)/", p) for p in pos):
            return "git reset to a remote-tracking ref (drops local commits from the branch)"
        return None
    if sub == "clean":
        if "f" in shorts or "--force" in longs:
            if "n" not in shorts and "--dry-run" not in longs and {"d", "x", "X"} & set(shorts):
                return "git clean -f with -d/-x"
        return None
    if sub == "gc":
        for a in rest:
            if a.startswith("--prune=") and a.split("=", 1)[1] != "never":
                return "git gc %s (drops unreachable objects, so the reflog stops being a way back)" % a
        return None
    if sub == "prune":
        if "n" not in shorts and "--dry-run" not in longs:
            return "git prune (drops every unreachable object now)"
        return None
    if sub == "reflog":
        if pos[:1] in (["expire"], ["delete"]) and "--dry-run" not in longs and "n" not in shorts:
            return "git reflog %s (erases the way back to earlier commits)" % pos[0]
        return None
    if sub in ("filter-branch", "filter-repo"):
        return "git %s (rewrites every commit of the history)" % sub
    if sub == "update-ref":
        if "d" in shorts or "--delete" in longs:
            return "git update-ref -d (deletes a ref)"
        return None
    if sub == "switch":
        if "f" in shorts or "--force" in longs or "--discard-changes" in longs:
            return "git switch --force (discards local changes)"
        return None
    if sub == "checkout":
        if "f" in shorts or "--force" in longs:
            return "git checkout --force (discards local changes)"
        if "--" in rest and rest[-1] == "." or rest == ["."] or ("--" in rest and "." in rest[rest.index("--"):]):
            return "git checkout -- . (discards all unstaged changes)"
        if "--" in rest and rest[rest.index("--") + 1:]:
            return "git checkout [<tree>] -- <path> (overwrites the working-tree file, local edits are lost)"
        return None
    if sub == "restore":
        if "." in pos and "--staged" not in longs and "S" not in shorts or ("--worktree" in longs and "." in pos):
            return "git restore . (discards all unstaged changes)"
        staged_only = ("--staged" in longs or "S" in shorts) and "--worktree" not in longs and "W" not in shorts
        if pos and not staged_only:
            return "git restore <path> (overwrites the working-tree file, local edits are lost)"
        return None
    if sub == "branch":
        if "D" in shorts or (("d" in shorts or "--delete" in longs) and ("f" in shorts or "--force" in longs)):
            return "git branch -D"
        return None
    if sub == "worktree":
        if pos[:1] == ["remove"]:
            targets = pos[1:]
            if not targets and via_xargs:
                return "git worktree remove on paths read from stdin"
            if "f" in shorts or "--force" in longs:
                return "git worktree remove --force"
            for t in targets:
                if any(c in GLOB_CHARS for c in t) or "$" in t or "`" in t:
                    return "git worktree remove with a pattern or variable (%s)" % t
            if not targets:
                return "git worktree remove with no named path"
        if pos[:1] == ["prune"]:
            return None
        return None
    if sub == "stash":
        if pos[:1] in (["drop"], ["clear"]):
            return "git stash %s" % pos[0]
        return None
    return None


def check_docker(args, via_xargs):
    pos = positionals(args)
    longs, shorts = flags_of(args)
    if not pos:
        return None
    if pos[0] == "system" and pos[1:2] == ["prune"]:
        return "docker system prune"
    if pos[0] in ("container", "image", "volume", "network", "builder") and pos[1:2] == ["prune"]:
        return "docker %s prune" % pos[0]
    if pos[0] == "volume" and pos[1:2] in (["rm"], ["remove"]):
        return "docker volume rm (deletes persisted data)"
    if pos[0] == "compose" and pos[1:2] == ["down"] and ("v" in shorts or "--volumes" in longs):
        return "docker compose down --volumes (deletes persisted data)"
    verb = pos[0]
    rest = pos[1:]
    if verb == "container" and rest[:1] in (["rm"], ["kill"]):
        verb, rest = rest[0], rest[1:]
    if verb in ("rm", "kill") and (verb == "kill" or "f" in shorts or "--force" in longs):
        if not rest:
            return "docker %s of containers read from stdin" % verb if via_xargs else None
        for t in rest:
            if not HEX_ID.match(t):
                return "docker %s of a container not named by ID (%s)" % (verb, t)
    return None


def strips_all_access(mode):
    """A numeric or symbolic mode that leaves nobody any access: 0 / 000 / 0000, a-rwx, ugo-rwx, a=, ugo=."""
    if re.fullmatch(r"0{1,4}", mode):
        return True
    m = re.fullmatch(r"([ugoa]*)([-=])([rwxXst]*)", mode)
    if not m or m.group(1) not in ("", "a", "ugo"):
        return False
    return m.group(2) == "=" and not m.group(3) or m.group(2) == "-" and set("rwx") <= set(m.group(3))


def check_chmod(args):
    longs, shorts = flags_of(args)
    recursive = "R" in shorts or "--recursive" in longs
    if recursive and any(re.fullmatch(r"0?777|a\+rwx|ugo\+rwx", p) for p in positionals(args)):
        return "chmod -R 777"
    if recursive and any(strips_all_access(p) for p in positionals(args)):
        return "chmod -R removing every permission"
    return None


def outside_project(t):
    """A target that is not a plain relative path under the working directory: absolute, home, a variable, a glob,
    or a `..` path. Truncating or re-owning a file inside the project is ordinary work; anywhere else is not."""
    return (t.startswith(("/", "~")) or any(c in t for c in "$`*?[") or ".." in t.split("/"))


def check_chown(prog, args, via_xargs):
    longs, shorts = flags_of(args)
    if "R" in shorts or "--recursive" in longs:
        if via_xargs and not positionals(args):
            return "%s -R on paths read from stdin" % prog
        for t in positionals(args):
            if outside_project(t):
                return "%s -R on %s (the previous owners are not recorded anywhere)" % (prog, t)
    return None


def check_truncate(args, via_xargs):
    targets = positionals(args)
    if via_xargs and not targets:
        return "truncate on paths read from stdin"
    for t in targets:
        if outside_project(t):
            return "truncate of %s (cuts a file outside the project, losing the rest)" % t
    return None


def check_rsync(args):
    longs, shorts = flags_of(args)
    if "n" in shorts or "--dry-run" in longs:
        return None
    for lf in sorted(longs):
        if lf.startswith("--del") or lf in ("--remove-source-files", "--remove-sent-files"):
            return "rsync %s (deletes files on the destination or the source)" % lf
    return None


def check_program(argv, cwd, via_xargs, assigned):
    if not argv:
        return None
    prog, args = base(argv[0]), argv[1:]
    if prog == "rm":
        return check_rm(args, via_xargs, assigned, cwd)
    if prog == "git":
        return check_git(args, cwd, via_xargs)
    if prog in ("docker", "podman", "nerdctl"):
        return check_docker(args, via_xargs)
    if prog == "docker-compose":
        return check_docker(["compose"] + args, via_xargs)
    if prog == "kubectl" or prog == "oc":
        if "delete" in positionals(args)[:2]:
            return "kubectl delete"
        return None
    if prog in ("terraform", "tofu", "terragrunt"):
        p = positionals(args)
        if p[:1] == ["destroy"] or "-destroy" in args or "--destroy" in args or p[:2] == ["run-all", "destroy"]:
            return "%s destroy" % prog
        return None
    if prog == "chmod":
        return check_chmod(args)
    if prog in ("chown", "chgrp"):
        return check_chown(prog, args, via_xargs)
    if prog == "rsync":
        return check_rsync(args)
    if prog == "shred":
        return "shred (overwrites the file so it cannot be recovered)"
    if prog == "truncate":
        return check_truncate(args, via_xargs)
    if prog.startswith("mkfs"):
        return "mkfs"
    if prog == "dd":
        for a in args:
            if a.startswith("of=/dev/") and a not in ("of=/dev/null", "of=/dev/stdout", "of=/dev/stderr", "of=/dev/zero"):
                return "dd to a device"
        return None
    return None


# ---------------------------------------------------------------- driver

def find_subshells(text):
    """Bodies of $( ), <( ), >( ) (balanced, quote-aware) and backticks; nested ones are found on recursion."""
    out, i, n = [], 0, len(text)
    while i < n:
        c = text[i]
        if c == "`":
            j = text.find("`", i + 1)
            out.append(text[i + 1:] if j < 0 else text[i + 1:j])
            i = n if j < 0 else j + 1
        elif c in "$<>" and text.startswith("(", i + 1):
            depth, j, q = 1, i + 2, None
            while j < n and depth:
                d = text[j]
                if q:
                    if d == q:
                        q = None
                    elif d == "\\" and q == '"':
                        j += 1
                elif d == "\\":
                    j += 1
                elif d in "'\"":
                    q = d
                elif d == "(":
                    depth += 1
                elif d == ")":
                    depth -= 1
                j += 1
            out.append(text[i + 2:j - 1] if depth == 0 else text[i + 2:])
            i = j
        else:
            i += 1
    return out


def find_roots(argv, end):
    roots = []
    for a in argv[1:end]:
        if a.startswith(("-", "!", "(")):
            break
        roots.append(a)
    return roots or ["."]


def analyze(text, cwd, depth=0):
    """Return the first reason string for a destructive command in `text`, or None."""
    if not text.strip():
        return None
    if depth > MAX_DEPTH:
        return "command nested too deeply to analyse"
    body, heredocs = strip_heredocs(text)
    body = narrow_syntax(body)
    unparsed = False
    try:
        segs = tokenize(body)
    except TooComplex as e:
        return "command too complex to analyze (%s)" % e
    except ValueError:  # unbalanced quote: drop the quote marks and split again
        try:
            segs = tokenize(body.replace("'", " ").replace('"', " "))
        except TooComplex as e:
            return "command too complex to analyze (%s)" % e
        except ValueError:
            return "command could not be parsed"
        unparsed = True
    env = {}
    db_gate = False
    for seg in segs:
        seg = drop_redirects(seg)
        # same-command literal assignments, applied to everything after them
        for t in seg:
            m = ASSIGN_RE.match(t)
            if not m:
                break
            name, _, val = t.partition("=")
            if val and "$" not in val and "`" not in val:
                env[name] = val
            elif not val:
                env.pop(name, None)
        seg = [subst(t, env) for t in seg]
        argv, via_xargs, alt, wrap_why = unwrap(seg)
        if wrap_why:
            return wrap_why
        # What the PARSED words say (quotes and backslashes already removed): a cd, a moved repository.
        if any(re.match(r"GIT_(DIR|WORK_TREE)(=|$)", t) for t in seg):
            CTX["git_moved"] = True
        if argv and base(argv[0]) in ("cd", "pushd", "popd"):
            CTX["cwd_moved"] = True
        if argv and base(argv[0]) == "git" and any(a == "-C" or re.match(r"--(git-dir|work-tree)(=|$)", a) for a in argv[1:]):
            CTX["git_moved"] = True
        if argv and not ASSIGN_RE.match(argv[0]) and not_literal(argv[0]) and not quoted_var_path(argv[0], body):
            return "command name not literal (%s)" % argv[0]
        # a cwd change hidden in a wrapper's option: unwrap() flags ANY option of sudo / doas / env / su / runuser;
        # find -execdir runs in each directory it visits
        if any(t == "--chdir" or t.startswith("--chdir=") for t in seg) or \
                (argv and base(argv[0]) == "find" and "-execdir" in argv):
            CTX["cwd_moved"] = True
        if argv and ASSIGN_RE.match(argv[0]) and not argv[1:]:
            continue
        why = check_program(argv, cwd, via_xargs, env)
        if not why and alt:
            why = check_program(alt, cwd, via_xargs, env)
        if why:
            return why
        # su / runuser anywhere in the segment (not only where unwrap() reached them): any option after it asks
        for k, t in enumerate(seg):
            if base(t) in ("su", "runuser") and any(x.startswith("-") for x in seg[k + 1:]):
                return "%s with options (it may run a command string or a login shell)" % base(t)
        orig_argv = argv
        if alt:  # the structured checks below read argv[0]: give them the re-aligned words (orig_argv keeps the rest)
            argv = alt
        if argv and base(argv[0]) == "find" and "-delete" in argv:
            for root in find_roots(argv, len(argv)):
                if rm_target_reason(root, env, cwd):
                    return "find -delete rooted at %s" % root
        if argv and base(argv[0]) == "ssh":
            host = None
            j = 1
            while j < len(argv):
                if argv[j].startswith("-"):
                    j += 2 if argv[j] in ("-i", "-p", "-l", "-o", "-F", "-J", "-L", "-R", "-D", "-b", "-c", "-E", "-S", "-W") else 1
                else:
                    host = j
                    break
            if host is not None and host + 1 < len(argv):
                why = analyze(" ".join(argv[host + 1:]), cwd, depth + 1)
                if why:
                    return why
        if argv and base(argv[0]) == "eval":
            why = analyze(" ".join(argv[1:]), cwd, depth + 1)
            if why:
                return why
        if argv and base(argv[0]) == "trap":  # the handler is a command string the shell runs later: analyse it
            for a in argv[1:]:
                if not a.startswith("-"):
                    why = analyze(a, cwd, depth + 1)
                    if why:
                        return why
                    break
        if "-exec" in argv or "-execdir" in argv:
            k = argv.index("-exec") if "-exec" in argv else argv.index("-execdir")
            inner = argv[k + 1:]
            if inner and not_literal(inner[0]):
                return "command name not literal (%s)" % inner[0]
            why = check_program(inner, cwd, False, env)
            if why:
                return why
            if inner and base(inner[0]) == "rm" and {"r", "R"} & set(flags_of(inner[1:])[1]):
                # an unbounded recursive delete: judge it by where find starts
                for root in find_roots(argv, k):
                    if rm_target_reason(root, env, cwd):
                        return "find -exec rm -r rooted at %s" % root
        # shells run with -c, at any position (docker exec c bash -c '...', sudo -u x sh -c '...')
        for k, t in enumerate(argv):
            if base(t) in SHELLS:
                for m in range(k + 1, len(argv)):
                    a = argv[m]
                    if re.fullmatch(r"-[a-zA-Z]*c[a-zA-Z]*", a) and m + 1 < len(argv):
                        why = analyze(argv[m + 1], cwd, depth + 1)
                        if why:
                            return why
                        break
                    if not a.startswith("-"):
                        break
        if any(base(t) in DB_CLIENTS for t in orig_argv):
            db_gate = True
        if any(base(t) in SCRIPT_RUNNERS for t in orig_argv) and any(a in ("-c", "-e") for a in orig_argv):
            db_gate = True
    for inner in find_subshells(text):
        why = analyze(inner, cwd, depth + 1)
        if why:
            return why
    for prefix, hbody in heredocs:
        pw = prefix.split()
        why = analyze(hbody, cwd, depth + 1)  # whatever command it feeds
        if why:
            return why
        if any(base(w) in DB_CLIENTS for w in pw):
            db_gate = True
    if db_gate and SQL_RE.search(text):
        return "destructive SQL (DROP/TRUNCATE) through a database client"
    return "command could not be parsed (unbalanced quote)" if unparsed else None


def decide(command, cwd=None):
    if os.environ.get("DESTRUCTIVE_GUARD_DISABLE") == "1":
        return None
    cwd = cwd or os.getcwd()
    # Raw-text triggers (an EXTRA trigger, ORed with the parsed ones the analysis sets as it walks the command).
    CTX["git_moved"] = bool(re.search(r"GIT_DIR|GIT_WORK_TREE|(?<![\w-])-C(?![\w-])|--git-dir|--work-tree", command))
    CTX["cwd_moved"] = bool(re.search(r"""(^|[\s;&|(){}`'"\\]|\$\()(cd|pushd|popd)(?![\w./-])""", command)) or "chdir" in command
    # Pass 1 walks the whole command (nested bodies included) and sets the flags; every flag only ADDS asks,
    # so a reason found here is final, and a clean pass 1 is re-run once with the flags it found.
    why = analyze(command, None if CTX["cwd_moved"] else cwd)
    if why or not (CTX["cwd_moved"] or CTX["git_moved"]):
        return why
    return analyze(command, None if CTX["cwd_moved"] else cwd)


# ---------------------------------------------------------------- how an ask is worded and logged
# decide() returns the reason string and is the ONLY thing that decides. Everything below reads that string
# afterwards: it never feeds back into allow / ask. Two kinds of ask, and they must not look alike:
#   found    -- a destructive construct was found (a verb and a target the guard can name)
#   unparsed -- the guard could not tell what the command does (a shape it does not model, a target or a
#               context it cannot resolve). Nothing destructive was found; the guard gave up and asks.
# (regex on the reason, reason id, kind, verb). First match wins; "target" is a named group when the reason holds one.
REASONS = [
    (r"command nested too deeply", "unparsed-depth", "unparsed", "nested more than %d levels deep" % MAX_DEPTH),
    (r"command too complex to analyze \(unknown operator", "unparsed-operator", "unparsed", "a shell operator the guard does not model"),
    (r"command too complex to analyze", "unparsed-parenthesis", "unparsed", "unbalanced parentheses"),
    (r"command could not be parsed", "unparsed-quote", "unparsed", "an unbalanced quote or a trailing backslash"),
    (r"command name not literal", "unparsed-command-name", "unparsed", "a command name built at run time"),
    (r"wrapper options make the command ambiguous", "unparsed-wrapper", "unparsed", "a wrapper option that hides which program runs"),
    (r"(su|runuser) with options", "unparsed-su", "unparsed", "su / runuser that may run a command string"),
    (r"internal analysis error", "unparsed-internal", "unparsed", "an internal analysis error"),
    (r"git push (whose repository or branch cannot be resolved|while the repository may have been moved)",
     "unparsed-git-context", "unparsed", "git push whose repository or branch it cannot resolve"),
    (r"rm -r on (?P<target>.*?) \((a relative path while the working directory is unknown|an unset or unknowable variable)\)",
     "unparsed-rm-target", "unparsed", "rm -r whose target it cannot resolve"),
    (r"rm -r on paths read from stdin", "found-rm-stdin", "found", "rm -r"),
    (r"rm -r on (?P<target>.*?) \(", "found-rm-recursive", "found", "rm -r"),
    (r"rm --no-preserve-root", "found-rm-no-preserve-root", "found", "rm --no-preserve-root"),
    (r"git push --force", "found-push-force", "found", "git push --force"),
    (r"git push --delete", "found-push-delete", "found", "git push --delete"),
    (r"git push --prune", "found-push-prune", "found", "git push --prune"),
    (r"git push of an empty source \((?P<target>\S+) ", "found-push-empty-source", "found", "git push (deletes a remote ref)"),
    (r"git push with a \+refspec", "found-push-plus-refspec", "found", "git push +refspec"),
    (r"git push to (?P<target>\S+)", "found-push-protected", "found", "git push to a protected branch"),
    (r"git push --all", "found-push-all", "found", "git push --all"),
    (r"git push from the (?P<target>\S+) branch", "found-push-from-protected", "found", "git push from a protected branch"),
    (r"git reset --hard", "found-git-reset-hard", "found", "git reset --hard"),
    (r"git reset to a remote-tracking ref", "found-git-reset-remote", "found", "git reset to a remote-tracking ref"),
    (r"git clean -f", "found-git-clean", "found", "git clean -f"),
    (r"git gc ", "found-git-gc", "found", "git gc --prune"),
    (r"git prune", "found-git-prune", "found", "git prune"),
    (r"git reflog ", "found-git-reflog", "found", "git reflog expire / delete"),
    (r"git \S+ \(rewrites every commit", "found-git-rewrite-history", "found", "git history rewrite"),
    (r"git update-ref -d", "found-git-update-ref-d", "found", "git update-ref -d"),
    (r"git (switch|checkout) --force", "found-git-force-switch", "found", "git checkout / switch --force"),
    (r"git checkout -- \.", "found-git-checkout-all", "found", "git checkout -- ."),
    (r"git checkout \[", "found-git-checkout-path", "found", "git checkout -- <path>"),
    (r"git restore \.", "found-git-restore-all", "found", "git restore ."),
    (r"git restore <path>", "found-git-restore-path", "found", "git restore <path>"),
    (r"git branch -D", "found-git-branch-D", "found", "git branch -D"),
    (r"git worktree remove", "found-git-worktree-remove", "found", "git worktree remove"),
    (r"git stash ", "found-git-stash", "found", "git stash drop / clear"),
    (r"docker (system )?\S* ?prune|docker \S+ prune", "found-docker-prune", "found", "docker prune"),
    (r"docker volume rm", "found-docker-volume-rm", "found", "docker volume rm"),
    (r"docker compose down", "found-docker-compose-down", "found", "docker compose down --volumes"),
    (r"docker \S+ of containers read from stdin", "found-docker-stdin", "found", "docker rm / kill of containers from stdin"),
    (r"docker \S+ of a container not named by ID \((?P<target>[^)]*)\)", "found-docker-rm-unnamed", "found", "docker rm / kill"),
    (r"chmod -R", "found-chmod", "found", "chmod -R"),
    (r"(chown|chgrp) -R on (?P<target>.+?)(?: \(|$)", "found-chown", "found", "chown / chgrp -R"),
    (r"truncate on paths read from stdin", "found-truncate-stdin", "found", "truncate"),
    (r"truncate of (?P<target>\S+) \(", "found-truncate", "found", "truncate"),
    (r"rsync ", "found-rsync-delete", "found", "rsync --delete"),
    (r"kubectl delete", "found-kubectl-delete", "found", "kubectl delete"),
    (r"\S+ destroy", "found-iac-destroy", "found", "terraform destroy"),
    (r"shred", "found-shred", "found", "shred"),
    (r"mkfs", "found-mkfs", "found", "mkfs"),
    (r"dd to a device", "found-dd-device", "found", "dd of=/dev/..."),
    (r"find -delete rooted at (?P<target>.*)", "found-find-delete", "found", "find -delete"),
    (r"find -exec rm -r rooted at (?P<target>.*)", "found-find-exec-rm", "found", "find -exec rm -r"),
    (r"destructive SQL", "found-sql-drop", "found", "DROP / TRUNCATE through a database client"),
]
REASONS = [(re.compile(rx), i, k, v) for rx, i, k, v in REASONS]
_TARGET_SKIP = {"sudo", "doas", "env", "nohup", "time", "timeout", "nice", "xargs", "command", "exec"}


def target_hint(command, verb):
    """Best-effort: the non-flag words after the verb's program in the command, for a reason that names none."""
    prog = verb.split()[0]
    for part in re.split(r"[;&|\n]+", command):
        try:
            words = shlex.split(part)
        except ValueError:
            words = part.split()
        words = [w for w in words if base(w) not in _TARGET_SKIP and not ASSIGN_RE.match(w)]
        if words and base(words[0]) == prog:
            args = [w for w in words[1:] if not w.startswith("-")]
            if prog == "dd":
                args = [w[3:] for w in words[1:] if w.startswith("of=")]
            else:  # drop the subcommand / mode / owner word(s): they are part of the verb, not the target
                skip = {"git": 2 if args[:1] in (["reflog"], ["stash"], ["worktree"]) else 1, "kubectl": 1, "terraform": 1, "tofu": 1, "terragrunt": 1, "chmod": 1, "chown": 1, "chgrp": 1,
                        "docker": 2 if len(args) > 1 and args[0] in ("system", "image", "volume", "container", "compose") else 1,
                        "podman": 1, "nerdctl": 1, "docker-compose": 1, "rsync": 0}.get(prog, 0)
                args = args[skip:]
            if args:
                return " ".join(args[:3])[:80]
    return ""


def classify(why, command=""):
    """(kind, reason id, verb, target) of a reason string decide() returned. Pure: no effect on the decision."""
    for rx, rid, kind, verb in REASONS:
        m = rx.search(why)
        if m:
            target = (m.groupdict().get("target") or "").strip()
            if kind == "found" and not target:
                target = target_hint(command, verb)
            return kind, rid, verb, target
    return "unparsed", "unparsed-other", "a shape the guard has no name for", ""


def ask_message(why, command=""):
    """Line 1 names the verb and target (found) or the unparsed shape; the detail follows, then the reason id."""
    kind, rid, verb, target = classify(why, command)
    if kind == "found":
        head = "destructive-guard: FOUND %s%s" % (verb, " on " + target if target else "")
    else:
        head = "destructive-guard: COULD NOT PARSE, not a destructive finding: %s%s" % (verb, " (" + target + ")" if target else "")
    return "%s\n%s. Confirm it is intended. [reason: %s]" % (head, why, rid)


def log_decision(command, why, session=None):
    """DESTRUCTIVE_GUARD_LOG=<path> appends one JSON line per decision: time, decision, kind, reason id, verb,
    a hash of the command and of the session. NEVER the command itself (it may hold a secret). Off by default;
    a log that cannot be written never changes the decision."""
    path = os.environ.get("DESTRUCTIVE_GUARD_LOG")
    if not path:
        return
    try:
        import hashlib
        import time
        kind, rid, verb = ("none", "none", "")
        if why:
            kind, rid, verb, _ = classify(why, command)
        row = {"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "decision": "ask" if why else "allow",
               "kind": kind, "reason": rid, "verb": verb,
               "cmd_sha256": hashlib.sha256(command.encode("utf-8", "replace")).hexdigest()[:16],
               "session": hashlib.sha256(str(session or "").encode("utf-8", "replace")).hexdigest()[:12]}
        with open(path, "a") as f:
            f.write(json.dumps(row, sort_keys=True) + "\n")
    except Exception as e:
        sys.stderr.write("destructive-guard: decision log not written (%s)\n" % type(e).__name__)


def main():
    raw = sys.stdin.read()
    try:
        data = json.loads(raw)
        if not isinstance(data, dict):
            raise ValueError("not an object")
    except ValueError as e:
        sys.stderr.write("destructive-guard: unreadable hook input (%s); allowing\n" % e)
        return 0
    if data.get("tool_name") != "Bash":
        return 0
    cmd = (data.get("tool_input") or {}).get("command")
    if not isinstance(cmd, str):
        return 0
    try:
        why = decide(cmd, data.get("cwd"))
    except Exception as e:  # a guard fails CLOSED on what it cannot analyse
        sys.stderr.write("destructive-guard: internal error (%s: %s); asking\n" % (type(e).__name__, e))
        why = "internal analysis error (%s)" % type(e).__name__
    if os.environ.get("DESTRUCTIVE_GUARD_DISABLE") != "1":
        log_decision(cmd, why, data.get("session_id"))
    if why:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "ask",
            "permissionDecisionReason": ask_message(why, cmd)}}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
