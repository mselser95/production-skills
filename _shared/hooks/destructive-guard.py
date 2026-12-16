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
A malformed input fails OPEN (one line on stderr, exit 0): a guard that blocks on its own
parse error would be switched off by the first user it annoyed.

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
SPLIT = {";", "&&", "||", "|", "&", "(", ")", "|&", ";;", ";&", ";;&"}
PROTECTED = {"main", "master"}
DB_CLIENTS = {"psql", "pgcli", "mysql", "mariadb", "sqlite3", "litecli", "sqlcmd", "sqlplus",
              "clickhouse-client", "cockroach", "duckdb", "mongosh", "mongo", "usql", "pg_restore"}
SCRIPT_RUNNERS = {"python", "python3", "node", "ruby", "perl", "php", "deno", "bun"}
SQL_RE = re.compile(r"\bDROP\s+(TABLE|DATABASE|SCHEMA)\b|\bTRUNCATE\s+(TABLE\s+)?[\w\"'`.\[]", re.I)
ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
HEX_ID = re.compile(r"^[0-9a-f]{12,64}$")
GLOB_CHARS = set("*?[")
SYSTEM_TOP = re.compile(r"^/[^/]*/?$")  # "/" or one component: /usr, /tmp, /home


# ---------------------------------------------------------------- parsing

def strip_heredocs(text):
    """Return (text without heredoc bodies, [(header_prefix, body)])."""
    lines = text.split("\n")
    out, bodies, i = [], [], 0
    pat = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")
    while i < len(lines):
        line = lines[i]
        out.append(line)
        m = pat.search(line)
        i += 1
        if not m:
            continue
        delim, body = m.group(2), []
        while i < len(lines) and lines[i].strip() != delim:
            body.append(lines[i])
            i += 1
        i += 1  # the delimiter line
        bodies.append((line[:m.start()], "\n".join(body)))
    return "\n".join(out), bodies


def tokenize(text):
    text = text.replace("\\\n", " ").replace("\n", " ; ")
    lex = shlex.shlex(text, posix=True, punctuation_chars=True)
    lex.whitespace_split = True
    lex.commenters = ""
    toks = list(lex)
    segs, cur = [], []
    for t in toks:
        if t not in SPLIT and re.fullmatch(r"[();&|]+", t):  # `);`, `)&&` ... glued by shlex
            t = ";"
        if t in SPLIT:
            segs.append(cur)
            cur = []
        else:
            cur.append(t)
    segs.append(cur)
    return [s for s in segs if s]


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
    """Strip env assignments and wrapper programs; return (argv, via_xargs)."""
    via_xargs = False
    i = 0
    while i < len(seg):
        t = seg[i]
        b = base(t)
        if ASSIGN_RE.match(t) or t in ("do", "then", "else", "elif", "if", "while", "until", "!", "{"):
            i += 1
        elif b in ("sudo", "doas"):
            i += 1
            while i < len(seg) and seg[i].startswith("-"):
                i += 2 if seg[i] in ("-u", "-g", "-h", "-p", "-C", "-D", "-R", "-T", "-U", "-r", "-t") else 1
        elif b == "env":
            i += 1
            while i < len(seg) and (seg[i].startswith("-") or ASSIGN_RE.match(seg[i])):
                i += 2 if seg[i] in ("-u", "-C", "-S", "--unset", "--chdir") else 1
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
    return seg[i:], via_xargs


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


def rm_target_reason(t, assigned):
    if t in ("/", "~") or re.fullmatch(r"(~|/)(/+)?(\*|\.\*)?", t):
        return "root or home"
    if re.fullmatch(r"(\$HOME|\$\{HOME\})(/+)?(\*|\.\*)?", t):
        return "$HOME"
    if re.fullmatch(r"(\.\./?)+(\*)?|\.|\./?\*?|\.\*", t):
        return "the current or a parent directory"
    if any(c in GLOB_CHARS for c in t):
        return "a glob"
    if t.startswith("~") and not t.startswith("~/") and "/" not in t:
        return "another user's home"
    if "$" in t or "`" in t:
        if re.match(r"(\$HOME|\$\{HOME\})/[^$*?\[]", t):
            return None
        return "an unset or unknowable variable"
    if t.startswith("/") and SYSTEM_TOP.match(t):
        return "a top-level system directory"
    return None


def check_rm(args, via_xargs, assigned):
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
        why = rm_target_reason(t, assigned)
        if why:
            return "rm -r on %s (%s)" % (t, why)
    return None


def current_branch(cwd):
    try:
        r = subprocess.run(["git", "-C", cwd or ".", "symbolic-ref", "--short", "-q", "HEAD"],
                           capture_output=True, text=True, timeout=3)
        return r.stdout.strip()
    except Exception:
        return ""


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
        refs = pos[1:]
    for r in refs:
        if r.startswith("+"):
            return "git push with a +refspec (forced)"
        if ref_is_protected(r):
            return "git push to %s" % r.split(":")[-1]
    if "--all" in longs:
        return "git push --all"
    # No explicit destination: the push goes where HEAD is. Ask only if HEAD is protected.
    implicit = not refs or all(r == "HEAD" or r == "@" for r in refs)
    if implicit and current_branch(cwd) in PROTECTED:
        return "git push from the %s branch" % current_branch(cwd)
    return None


def check_git(args, cwd, via_xargs):
    i = 0
    while i < len(args) and args[i].startswith("-"):  # git global options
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
    if sub == "checkout":
        if "--" in rest and rest[-1] == "." or rest == ["."] or ("--" in rest and "." in rest[rest.index("--"):]):
            return "git checkout -- . (discards all unstaged changes)"
        return None
    if sub == "restore":
        if "." in pos and "--staged" not in longs and "S" not in shorts or ("--worktree" in longs and "." in pos):
            return "git restore . (discards all unstaged changes)"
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


def check_chmod(args):
    longs, shorts = flags_of(args)
    if ("R" in shorts or "--recursive" in longs) and any(re.fullmatch(r"0?777|a\+rwx|ugo\+rwx", p) for p in positionals(args)):
        return "chmod -R 777"
    return None


def check_program(argv, cwd, via_xargs, assigned):
    if not argv:
        return None
    prog, args = base(argv[0]), argv[1:]
    if prog == "rm":
        return check_rm(args, via_xargs, assigned)
    if prog == "git":
        return check_git(args, cwd, via_xargs)
    if prog in ("docker", "podman", "nerdctl"):
        return check_docker(args, via_xargs)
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
    out = re.findall(r"\$\(([^()]*)\)", text)
    out += re.findall(r"`([^`]*)`", text)
    return out


def analyze(text, cwd, depth=0):
    """Return the first reason string for a destructive command in `text`, or None."""
    if depth > MAX_DEPTH or not text.strip():
        return None
    body, heredocs = strip_heredocs(text)
    try:
        segs = tokenize(body)
    except ValueError:  # unbalanced quote: drop the quote marks and split again
        segs = tokenize(body.replace("'", " ").replace('"', " "))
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
        argv, via_xargs = unwrap(seg)
        if argv and ASSIGN_RE.match(argv[0]) and not argv[1:]:
            continue
        why = check_program(argv, cwd, via_xargs, env)
        if why:
            return why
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
        if "-exec" in argv or "-execdir" in argv:
            k = argv.index("-exec") if "-exec" in argv else argv.index("-execdir")
            inner = argv[k + 1:]
            why = check_program(inner, cwd, False, env)
            if why:
                return why
            if inner and base(inner[0]) == "rm" and {"r", "R"} & set(flags_of(inner[1:])[1]):
                # an unbounded recursive delete: judge it by where find starts
                roots = []
                for a in argv[1:k]:
                    if a.startswith(("-", "!", "(")):
                        break
                    roots.append(a)
                for root in roots or ["."]:
                    if rm_target_reason(root, env):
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
        if argv and (base(argv[0]) in DB_CLIENTS or any(base(t) in DB_CLIENTS for t in argv)):
            db_gate = True
        if argv and base(argv[0]) in SCRIPT_RUNNERS and any(a in ("-c", "-e") for a in argv[1:]):
            db_gate = True
    for inner in find_subshells(text):
        why = analyze(inner, cwd, depth + 1)
        if why:
            return why
    for prefix, hbody in heredocs:
        pw = prefix.split()
        if pw and base(pw[-1]) in SHELLS:
            why = analyze(hbody, cwd, depth + 1)
            if why:
                return why
        if any(base(w) in DB_CLIENTS for w in pw):
            db_gate = True
    if db_gate and SQL_RE.search(text):
        return "destructive SQL (DROP/TRUNCATE) through a database client"
    return None


def decide(command, cwd=None):
    if os.environ.get("DESTRUCTIVE_GUARD_DISABLE") == "1":
        return None
    return analyze(command, cwd or os.getcwd())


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
    except Exception as e:  # a bug here must never block the user's shell
        sys.stderr.write("destructive-guard: internal error (%s: %s); allowing\n" % (type(e).__name__, e))
        return 0
    if why:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "ask",
            "permissionDecisionReason": "destructive-guard: %s. Confirm it is intended." % why}}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
