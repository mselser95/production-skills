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
import fnmatch
import functools
import os
import re
import shlex
import signal
import subprocess
import sys
import time

MAX_DEPTH = 6
# p408z3g: two fail-closed caps at the entry of decide(). A hook that outlives its timeout may fail OPEN, so a command the guard cannot finish in time asks.
# MAX_COMMAND_CHARS: the longest legitimate corpus row is 39,452 characters (commands.tsv, a nested `bash -c`); 50,000 is above it. A longer command asks (command-too-long).
# ANALYSIS_BUDGET_S: the repo's sibling hooks are configured with "timeout": 10 (README.md), so analysis gets 4 s: every _analyze() entry checks the clock and a SIGALRM timer cuts a level that runs long; past it the command asks (analysis-timeout).
# DESTRUCTIVE_GUARD_BUDGET_S can only LOWER the budget (the selftest uses -1 and 0.3 to prove the deadline and the timer); an unreadable value is ignored.
MAX_COMMAND_CHARS = 50000
ANALYSIS_BUDGET_S = 4.0
_DEADLINE = [None]


class AnalysisTimeout(BaseException):
    """Raised at an _analyze() entry past the deadline. A BaseException, so no `except Exception` inside the analysis can swallow it; decide() catches it."""
# Arithmetic EXPANSION `$(( ))` and a command substitution nested in another are still refused as unparsed until
# the owner relabels the two pinned corpus rows (commands.tsv `echo $((1+2))`, `echo $(echo $(date))`):
# True is the one-line flip, the relabel is the other.
UNDERSTAND_ARITH_EXPANSION = False
SHELLS = {"bash", "sh", "zsh", "dash", "ksh", "ash", "fish"}
class TooComplex(Exception):
    """The command uses shell syntax this guard does not model: it asks instead of guessing."""


REDIRECTS = {">", ">>", "<", ">&", "<&", "&>", "&>>", "<<", "<<-", "<<<", ">|", "<>"}
SPLIT = {";", "&&", "||", "|", "&", "(", ")", "|&", ";;", ";&", ";;&", "<(", ">("}
PROTECTED = {"main", "master"}
DB_CLIENTS = {"psql", "pgcli", "mysql", "mariadb", "sqlite3", "litecli", "sqlcmd", "sqlplus",
              "clickhouse-client", "cockroach", "duckdb", "mongosh", "mongo", "usql", "pg_restore",
              "cqlsh", "mysqlsh", "redis-cli", "valkey-cli", "keydb-cli"}
# Statement-carrying options of a database client: the value is the SQL / script / command the server runs.
DB_STATEMENT_OPTS = ("-c", "-e", "--command", "--execute", "--eval")
CLOUD_CLIS = {"aws", "gcloud", "gsutil", "az"}
DISK_TOOLS = {"wipefs", "fdisk", "sfdisk", "parted", "gdisk", "sgdisk", "cgdisk", "cfdisk", "blkdiscard", "diskutil",
              "mke2fs", "mkswap", "mkdosfs", "mkntfs", "newfs"}
DB_CLI_DROPS = {"dropdb", "dropuser", "mysqladmin"}
SYSTEM_TOOLS = {"systemctl", "service", "rc-service", "userdel", "deluser", "groupdel", "sc", "net", "net1", "crontab", "iptables", "ip6tables", "iptables-legacy",
                "ip6tables-legacy", "iptables-nft", "ip6tables-nft", "nft", "ufw", "kill", "pkill", "killall", "mv", "pulumi", "helm",
                "delgroup", "killall5", "skill", "snice", "invoke-rc.d", "format", "reg", "vssadmin", "del", "erase", "rd", "diskpart"}  # p408p
CHECKED = {"rm", "git", "docker", "podman", "nerdctl", "kubectl", "oc", "terraform", "tofu", "terragrunt",
           "chmod", "dd", "find", "ssh", "eval", "shred", "truncate", "rsync", "chown", "chgrp",
           "docker-compose", "ln", "scp"} | SHELLS | CLOUD_CLIS | DISK_TOOLS | DB_CLI_DROPS | (SYSTEM_TOOLS - {"systemctl", "service", "rc-service"})
P408T_TOOLS = {"reboot", "halt", "poweroff", "shutdown", "init", "telinit", "umount", "swapoff", "dmsetup", "redis-cli", "valkey-cli", "keydb-cli", "wmic", "bcdedit", "robocopy", "rpm", "loginctl"}  # p408t: system-level programs judged by check_p408t
SAFE_READONLY = {"ls", "cat", "echo", "true", "false", "pwd", "whoami", "id", "date", "head", "tail", "grep", "wc",
                 "printenv", "uname", "df", "du", "ps", "which", "stat", "file", "sort", "uniq", "hostname", "sleep",
                 "test", "env", "printf", "diff", "jq", "less", "more", "basename", "dirname", "realpath", "readlink"}
FIND_UNFILTERED = {"-type", "-maxdepth", "-mindepth", "-depth", "-xdev", "-mount", "-L", "-P", "-H", "-follow",
                   "-print", "-print0", "-true", "-d", "-a", "-and"}
# The only readers of a here-string that cannot run it: each only shows, counts, filters or stores the text (cat, head,
# tail, wc, sort, tr, grep, jq read it as data; `read` puts a line in a variable; tee copies it). Anything else asks.
HERESTRING_READERS = {"cat", "grep", "wc", "head", "tail", "sort", "jq", "tr", "read", "tee"}
DESTRUCTIVE_WORDS = {"rm", "git", "chmod", "chown", "chgrp", "dd", "shred", "truncate", "rsync", "mkfs", "kubectl", "terraform",
                     "docker", "mv", "kill", "pkill", "killall", "find", "aws", "gcloud", "gsutil", "az", "helm", "pulumi", "systemctl"}
SCRIPT_RUNNERS = {"python", "python3", "node", "ruby", "perl", "php", "deno", "bun"}
SQL_RE = re.compile(r"\bDROP\s+(TABLE|DATABASE|SCHEMA|KEYSPACE|TABLESPACE|COLUMN)\b|\bTRUNCATE\s+(TABLE\s+)?[\w\"'`.\[]"
                    r"|\bFLUSH(ALL|DB)\b|\bdropDatabase\s*\(|\.drop\s*\(\s*\)|\.dropCollection\s*\("
                    r"|\.(deleteMany|remove)\s*\(\s*\{\s*\}\s*\)", re.I)
DELETE_RE = re.compile(r"\bDELETE\s+FROM\s+(?:ONLY\s+)?[\w\"'`.\[\]]+", re.I)
WHERE_RE = re.compile(r"\bWHERE\b(?!\s*(?:1\s*=\s*1|true)\b)", re.I)
ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*\+?=")  # p408h: `NAME+=v` is an assignment word exactly like `NAME=v` (bash and zsh export it)
ASSIGN_PLAIN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")  # the literal-tracking sites (env of same-command assignments) read only `NAME=`: `NAME+=` appends, its old literal is stale
HEX_ID = re.compile(r"^[0-9a-f]{12,64}$")
GLOB_CHARS = set("*?[")
SYSTEM_TOP = re.compile(r"^/[^/]*/?$")  # "/" or one component: /usr, /tmp, /home


class Reason(str):
    """An ask reason. It IS the text decide() has always returned (every comparison, truthiness and hash is the
    text's), and it carries what the detecting site knew: a stable id, the kind (found = a destructive construct
    named, unparsed = the guard could not tell), the verb and the target OF THE FLAGGED SEGMENT. The wording and
    the log read these fields; nothing re-parses the text or the command."""
    def __new__(cls, text, rid, kind, verb, target=""):
        o = str.__new__(cls, text)
        o.rid, o.kind, o.verb, o.target = rid, kind, verb, (target or "")[:80]
        return o


R = Reason
UNKNOWN_CWD = "a relative path while the working directory is unknown"
UNKNOWN_VAR = "an unset or unknowable variable"


def tgt(args, n=4):
    """The positional words of the flagged segment's arguments: what the verb acts on."""
    return " ".join(positionals(args)[:n])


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
    body = re.sub(r"(^|[;&|\n{(]\s*|^\s*|\b(?:then|do|else)\s+)(?:function\s+[A-Za-z_][A-Za-z0-9_:-]*(?:\s*\(\))?|[A-Za-z_][A-Za-z0-9_:-]*\s*\(\))\s*(?=\{)", r"\1", body)
    return body


OPERATORS = sorted(SPLIT | REDIRECTS, key=len, reverse=True)


def split_operators(t):
    """A run of operator characters cut into operators the guard models (longest first), or the run itself
    when some part is not one (the caller then refuses it as an unknown operator)."""
    parts, i = [], 0
    while i < len(t):
        for op in OPERATORS:
            if t.startswith(op, i):
                parts.append(op)
                i += len(op)
                break
        else:
            return [t]
    return parts


class _Bail(Exception):
    """A construct `understand` could not read to its end: the text stays as it was."""


_AFTER_KW = re.compile(r"(?:^|[\s;&|({])(?:then|do|else|elif|if|while|until|!|time)$")
_ARRAY_ASSIGN = re.compile(r"[A-Za-z_]\w*(?:\[[^\]\n]*\])?\+?=\(")


def understand(s, judge=None):
    """Read the constructs the tokenizer cannot, and say what they run. Arithmetic (`$(( ))`, `(( ))`),
    `[[ ]]`, array assignments (`a=(...)`) and `case` heads and patterns never run anything themselves, so they
    are replaced by a no-op word; the commands INSIDE a `case` clause stay in the text, in place. A command
    substitution inside any of them is still found by find_subshells() on the original text, so what they
    hold is judged by the normal rules. A construct that does not read to its end stays verbatim and the
    tokenizer asks, as before."""
    n = len(s)
    if "$'" in s:  # ANSI-C quoting ends a quote where bash does and this scanner does not: read nothing
        return s

    def dq_end(j):
        k = j + 1
        while k < n:
            if s[k] == "\\":
                k += 2
            elif s[k] == '"':
                return k + 1
            else:
                k += 1
        return -1

    def sq_end(j):
        k = s.find("'", j + 1)
        return -1 if k < 0 else k + 1

    def pmatch(i):
        depth, j = 0, i
        while j < n:
            c = s[j]
            if c == "\\":
                j += 2
                continue
            if c == "'":
                j = sq_end(j)
                if j < 0:
                    return -1
                continue
            if c == '"':
                j = dq_end(j)
                if j < 0:
                    return -1
                continue
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
                if depth == 0:
                    return j
            j += 1
        return -1

    def cmdpos(i):
        j = i
        while j > 0 and s[j - 1] in " \t\n":
            if s[j - 1] == "\n":
                return True
            j -= 1
        return j == 0 or s[j - 1] in ";&|({" or bool(_AFTER_KW.search(s[:j]))

    def boundary(j):
        return j >= n or s[j] in " \t\n;&|)}"

    def plain_match(i):
        """The ')' matching s[i] == '(' counting parentheses only (no quote or comment handling), else -1."""
        depth = 0
        for j in range(i, n):
            if s[j] == "(":
                depth += 1
            elif s[j] == ")":
                depth -= 1
                if depth == 0:
                    return j
        return -1

    def arith_end(i, is_for=False):
        """s[i:i+2] == '((' : the index of the last ')' of an arithmetic `(( ... ))` whose body provably holds no
        command (no '#', newline, ';' (a `for ((a;b;c))` header excepted), '&', '|', quote with a parenthesis in
        it, single quote or backslash), else -1 (a nested subshell, or text kept verbatim)."""
        m = plain_match(i)
        if m < 0 or plain_match(i + 1) != m - 1:
            return -1
        body = s[i + 2:m - 1]
        # strictly arithmetic: names, numbers, operators; `$name` / `${name}`; no quote, backtick, `$(`, `[`, `]`
        # (an array subscript is evaluated as arithmetic and may run a command substitution)
        if not re.fullmatch(r"[\w\s+\-*/%<>=!^~?:,()]*", re.sub(r"\$(?:\w+|\{\w+\})", "0", body)) and not (
                is_for and ";" in body and re.fullmatch(r"[\w\s+\-*/%<>=!^~?:,();]*", re.sub(r"\$(?:\w+|\{\w+\})", "0", body))):
            return -1
        if judge and judge(body):  # sh / dash / ash read `((cmd))` as a nested subshell: it must be harmless as one
            return -1
        return m

    def dbl_bracket_end(j):
        """Index after the `]]` closing a `[[ ... ]]` that starts its interior at j, or -1 when the interior could
        hold more than a test: an unquoted ';', newline, backtick, a '&' or '|' that is not `&&` / `||` (or a '|'
        inside a regex group), an unbalanced ')'. The FIRST `]]` after blank or ')' closes it."""
        depth = 0
        while j < n:
            c = s[j]
            if c == "\\":
                j += 2
                continue
            if c in "'\"":
                j = sq_end(j) if c == "'" else dq_end(j)
                if j < 0:
                    return -1
                continue
            if c in ";\n`":
                return -1
            if c == "&" and s[j:j + 2] != "&&" and s[j - 1:j + 1] != "&&":
                return -1
            if c == "|" and depth == 0 and s[j:j + 2] != "||" and s[j - 1:j + 1] != "||":
                return -1
            if c == "(":
                depth += 1
            elif c == ")":
                if depth == 0:
                    return -1
                depth -= 1
            elif c == "]" and s.startswith("]]", j) and (s[j - 1] in " \t)") and boundary(j + 2) and depth == 0:
                return j + 2
            j += 1
        return -1

    def parse_case(i):
        j = i + 4
        while j < n and s[j] in " \t\n":
            j += 1
        while j < n and s[j] not in " \t\n":  # the word being matched
            c = s[j]
            if c == "\\":
                j += 2
            elif c == "'":
                j = sq_end(j)
            elif c == '"':
                j = dq_end(j)
            elif c == "$" and s.startswith("(", j + 1):
                j = pmatch(j + 1) + 1
                if j <= 0:
                    raise _Bail()
            elif c in ";&|()<>":
                raise _Bail()
            else:
                j += 1
            if j < 0:
                raise _Bail()
        while j < n and s[j] in " \t\n":
            j += 1
        if not (s.startswith("in", j) and boundary(j + 2)):
            raise _Bail()
        j += 2
        bodies = []
        while True:
            while j < n and s[j] in " \t\n":
                j += 1
            if j >= n:
                raise _Bail()
            if s.startswith("esac", j) and boundary(j + 4):
                return "true ; " + " ; ".join(bodies) + " ;", j + 4
            if s[j] == "(":
                j += 1
            start, d = j, 0
            while j < n:
                c = s[j]
                if c == "\\":
                    j += 2
                    continue
                if c == "'" or c == '"':
                    j = sq_end(j) if c == "'" else dq_end(j)
                    if j < 0:
                        raise _Bail()
                    continue
                if c == "(":
                    d += 1
                elif c == ")":
                    if d == 0:
                        break
                    d -= 1
                elif d == 0 and c in ";\n&<>":
                    raise _Bail()
                j += 1
            if j >= n:
                raise _Bail()
            bare = re.sub(r"""'[^']*'|"(?:\\.|[^"\\])*\"""", "", re.sub(r"\s*\|\s*", "|", s[start:j].strip()))
            if re.search(r"\s", bare):  # a pattern has no unquoted blanks: this is not one
                raise _Bail()
            body, j, term = run(j + 1, True)
            if term is None:
                raise _Bail()
            bodies.append(body)

    def run(i, in_case):
        out, depth = [], 0
        while i < n:
            c = s[i]
            if c == "\\":
                out.append(s[i:i + 2])
                i += 2
            elif c == "'" or c == '"':
                k = sq_end(i) if c == "'" else dq_end(i)
                k = n if k < 0 else k
                out.append(s[i:k])
                i = k
            elif UNDERSTAND_ARITH_EXPANSION and s.startswith("$((", i) and arith_end(i + 1) > 0:
                out.append("0")
                i = plain_match(i + 1) + 1
            elif s.startswith("((", i) and (cmdpos(i) or re.search(r"(?:^|[\s;&|({])for\s*$", s[:i])) and \
                    arith_end(i, bool(re.search(r"(?:^|[\s;&|({])for\s*$", s[:i]))) > 0:
                out.append("true")
                i = plain_match(i) + 1
            elif s.startswith("[[", i) and cmdpos(i) and i + 2 < n and s[i + 2] in " \t\n":
                k = dbl_bracket_end(i + 2)
                if k > 0:
                    out.append("true")
                    i = k
                else:
                    out.append("[[")
                    i += 2
            elif (i == 0 or s[i - 1] in " \t\n;&|({") and (m := _ARRAY_ASSIGN.match(s, i)):
                k = pmatch(m.end() - 1)
                if k < 0:
                    out.append(c)
                    i += 1
                else:
                    out.append(s[i:m.end() - 2].rstrip("+") + "=")
                    i = k + 1
            elif s.startswith("case", i) and i + 4 < n and s[i + 4] in " \t\n" and cmdpos(i):
                try:
                    text, k = parse_case(i)
                except _Bail:
                    out.append("case")
                    i += 4
                else:
                    out.append(text)
                    i = k
            elif in_case and depth == 0 and (s.startswith(";;", i) or s.startswith(";&", i)):
                return "".join(out), i + (3 if s.startswith(";;&", i) else 2), "sep"
            elif in_case and depth == 0 and s.startswith("esac", i) and boundary(i + 4) and cmdpos(i):
                return "".join(out), i, "esac"
            else:
                if c == "(":
                    depth += 1
                elif c == ")":
                    depth = max(0, depth - 1)
                out.append(c)
                i += 1
        return "".join(out), i, None

    try:
        return run(0, False)[0]
    except (_Bail, RecursionError):
        return s



def tokenize(text):
    text = text.replace("\n", " ; ")
    lex = shlex.shlex(text, posix=True, punctuation_chars=True)
    lex.whitespace_split = True
    lex.commenters = ""
    toks = []
    for t in lex:
        if re.fullmatch(r"[();<>|&]+", t) and t not in SPLIT and t not in REDIRECTS:
            if not UNDERSTAND_ARITH_EXPANSION and ("((" in t or "))" in t):
                raise TooComplex("unknown operator %r" % t)
            toks.extend(split_operators(t))  # `);` `))` `()` `(<`: runs of operators the guard knows one by one
        else:
            toks.append(t)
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


def heredoc_delims(text):
    """p408r2: the delimiters of the REAL heredocs in `text` (an unquoted `<<[-]DELIM`, the one strip_heredocs found on each line)."""
    out = set()
    for line in text.split("\n"):
        hd = find_heredoc(line)
        if hd:
            out.add(hd[1])
    return out


def drop_redirects(seg, delims=frozenset()):
    out, skip = [], False
    for n, t in enumerate(seg):
        if skip:
            skip = False
            continue
        if re.fullmatch(r"\d*[<>]+&?\d*-?", t):  # `>`, `2>`, `>>`, `>&`, `2>&1`
            if not re.search(r"&\d", t) and not t.endswith("&"):
                nxt = seg[n + 1] if n + 1 < len(seg) else ""
                skip = (t in ("<<", "<<-") and (nxt in delims or nxt[:1] == "-" and nxt[1:] in delims)) or t in (">>", "&>>") or not re.search(r"[<>]\S", t)  # p408r2: only a REAL heredoc's delimiter (a quoted `'<<' rm` is a word); p408r: the tokenizer splits `<<-EOF` into `<<` `-EOF`: the delimiter is the operator's target, not an argument (`bash <<-EOF` is not `bash -EOF`)
            elif t.endswith("&"):
                skip = True
            continue
        out.append(t)
    return out


def base(tok):
    """p408h: the ONE head-name helper: basename, case folded, a Windows executable suffix (.exe .com .bat .cmd) stripped (`SUDO`, `ENV`, `Bash`, `ssh.exe`, `C:\\x\\Bash.EXE`); every program / wrapper lookup goes through it."""
    return _pn(os.path.basename(str(tok).rstrip("/").replace("\\", "/")))


def raw_base(tok):
    return os.path.basename(tok.rstrip("/")) if "/" in tok else tok


REBINDERS = {"export", "declare", "local", "readonly", "typeset", "read", "mapfile", "readarray", "getopts", "let", "unset",
             "for", "select", "printf", "eval", "source", "."}


def forget_rebound(seg, env):
    """p408v: the old pops (`_forget_rebound`), then what the segment assigns is recorded again (literals in the env map, run-time ones in CTX["rt"])."""
    _forget_rebound(seg, env)
    track_assignments(seg, env)


_REBINDER_WORD = re.compile(r"(?<![\w./-])(?:declare|typeset|local|read|mapfile|readarray|getopts|eval|source|let|unset|shift|select|for)(?![\w./-])|\(\(|(?<![\w./-])(?:printf|print)\s+(?:-\S+\s+)*-\w*v|(?:^|[;&|(\s])\.\s|(?<![\w./-])set\s+(?:--|[-+]\w*A)|(?<![\w./-])(?:vared|integer|float|sysread|coproc|zparseopts|sysopen)(?![\w./-])|(?<![\w./-])wait\s+(?:-\S+\s+)*-\w*p|(?<![\w./-])strftime\s+(?:-\S+\s+)*-\w*s|(?<![\w./-])zstyle\s+-\w*[sab]|\$\{(?:\([^)]*\))?[A-Za-z_]\w*(?:\[[^\]]*\])?:{0,2}=")
_EXPORT_WORD = re.compile(r"(?<![\w./-])(?:export|readonly)(?![\w./-])")
_PLAIN_EXPORT = re.compile(r"(?:\s+[A-Za-z_]\w*=[A-Za-z0-9_./:@%+,-]*)+\s*")


def line_rebinds(text):
    """p408v3: ONE blunt rule instead of a model of the shell's variable builtins. True when the command line holds, anywhere and at any nesting depth, `declare` / `typeset` / `local` / `read` / `mapfile` /
    `readarray` / `getopts` / `eval` / `source` / `.` / `let` / `((` / `for` / `select` / `unset` / `shift` / `set --` / `printf -v`, or `export` / `readonly` with anything other than plain `NAME=literal` words: every variable
    of that line is then unknown and hostile (no literal value is used, a variable in a path of more than one component asks)."""
    if _REBINDER_WORD.search(text):
        return True
    for m in _EXPORT_WORD.finditer(text):
        rest = re.split(r"[;&|\n)]", text[m.end():], 1)[0]
        if not _PLAIN_EXPORT.fullmatch(rest):
            return True
    return False


_SEG_HEADS = ("do", "then", "else", "elif", "if", "while", "until", "!", "{", "}", "time")  # p408z3f: the words a compound puts in front of the first command of a segment


def lead_start(words):
    """p408z3f: the index of the first word of the segment's own command: past the compound-head words (`{`, `then`, `do`, `else`,
    `if`, `while` ...) a body segment starts with. The ONE place that says where a segment's leading NAME=value assignments begin, so a
    body segment (`{ X=1 cmd; }`, `if c; then X=1 cmd; fi`, `while c; do X=1 cmd; done`) is judged exactly like the top-level `X=1 cmd`."""
    i = 0
    while i < len(words) and isinstance(words[i], str) and words[i] in _SEG_HEADS:
        i += 1
        if words[i - 1] == "time":  # p408z3h: `time -p X=1 cmd` / `time -- X=1 cmd`: the keyword's own options (the table unwrap() reads) are not the command; an unknown one stops here (unwrap() asks)
            while i < len(words) and isinstance(words[i], str) and words[i].startswith("-") and words[i] != "-":
                j, ok, _ = wrap_opt(words, i, "time")
                if not ok or j <= i or j > len(words):
                    break
                i = j
    return i


def track_assignments(seg, env):
    """p408v: CTX["rt"] holds the names this command line assigns from something the guard cannot read (`X=$(cmd)`, a backtick, `NAME+=`, `NAME[i]=`, an assignment word that is not at the start of the segment);
    a plain `export` / `readonly NAME=literal` is recorded in the env map `X=v` uses. On a line that line_rebinds() flags nothing is recorded and the env map is emptied: every variable is unknown."""
    if CTX.get("hostile"):
        env.clear()
        return
    rt = CTX.setdefault("rt", set())
    words = [t for t in seg if isinstance(t, str)]
    lead = lead_start(words)
    proven = set()
    while lead < len(words) and ASSIGN_PLAIN_RE.match(words[lead]):
        name, _, val = words[lead].partition("=")
        if val and "$" not in val and "`" not in val and not val.startswith("("):
            proven.add(lead)
        lead += 1
    if lead < len(words) and base(words[lead]) in ("export", "readonly"):
        for k, t in enumerate(words[lead + 1:], lead + 1):
            m = re.match(r"([A-Za-z_]\w*)=([A-Za-z0-9_./:@%+,-]*)\Z", t)
            if m and m.group(2) and m.group(1) not in CTX.get("unres", ()):  # p408v4: pass 1 records every literal; pass 2 leaves the names of rt unresolved
                env[m.group(1)] = m.group(2)
                proven.add(k)
    for i, w in enumerate(words):
        if i in proven:
            continue
        m = re.match(r"([A-Za-z_]\w*)(?:\[[^\]]*\])?\+?=(.*)\Z", w, re.S)
        if m and (m.group(2) or i >= lead):
            if m.group(2) or "[" in w or "+" in w.split("=")[0]:
                rt.add(m.group(1))


def _forget_rebound(seg, env):
    """A variable rebound by means the guard cannot read (export / declare / local / readonly / typeset / read /
    mapfile / for / select / getopts / printf -v / let / unset, a `${X:=v}`, an eval or a sourced file) must not
    keep its old literal: pop every name such a segment mentions (all of them after an eval or a source), so a
    later use is unknown and asks."""
    words = [t for t in seg if isinstance(t, str)]
    lead = lead_start(words)
    while lead < len(words) and ASSIGN_PLAIN_RE.match(words[lead]):
        lead += 1
    for t in words[lead:]:  # `NAME=` / `NAME+=` / `NAME[i]=` in ANY later word: some builtin or wrapper may bind it
        m = re.match(r"([A-Za-z_]\w*)(?:\[[^\]]*\])?\+?=", t)
        if m:
            env.pop(m.group(1), None)
    heads = {base(t) for t in words}
    if "eval" in heads or "source" in heads or "." in heads:
        env.clear()
        return
    if heads & REBINDERS:
        for t in words:
            for m in re.finditer(r"[A-Za-z_]\w*", t.split("=", 1)[0]):
                env.pop(m.group(0), None)
    for t in words:
        for m in re.finditer(r"\$\{([A-Za-z_]\w*)(?::?[=+?-]|\[)", t):
            env.pop(m.group(1), None)
        for m in re.finditer(r"\$\(\(\s*([A-Za-z_]\w*)\s*[-+*/%&|^]?=", t):
            env.pop(m.group(1), None)


def subst(tok, env):
    """Replace $NAME / ${NAME} the same command assigned to a literal."""
    def rep(m):
        name = m.group(1) or m.group(2)
        return env.get(name, m.group(0))
    return re.sub(r"\$(?:\{([A-Za-z_]\w*)\}|([A-Za-z_]\w*))", rep, tok)


_BARE_VAR = re.compile(r"\$(?:\{([A-Za-z_]\w*)\}|([A-Za-z_]\w*))")


@functools.lru_cache(maxsize=8)
def dq_vars(text):
    """p408r2 (p500: memoised on the text, so a run of N segments of one command scans it once, not N times): the names of the variables that occur INSIDE double quotes somewhere in `text` (a small quote-state walk: single quotes and backslashes honoured)."""
    out, q, i = set(), None, 0
    while i < len(text):
        c = text[i]
        if q == "'":
            q = None if c == "'" else q
        elif c == "\\":
            i += 1
        elif q == '"':
            if c == '"':
                q = None
            elif c == "$":
                m = _BARE_VAR.match(text, i)
                if m:
                    out.add(m.group(1) or m.group(2))
        elif c in "'\"":
            q = c
        i += 1
    return frozenset(out)


def subst_variants(seg, env, text=""):
    """p408r2: the readings of a segment after variable substitution, [(words, introduced)]. The tokens carry no quote, and the two shell readings of a
    variable whose literal value holds whitespace differ (`bash -c "$p"` is ONE word, `$p` splits). A variable that is never inside double quotes in `text`
    is split (`r="rm -rf"; $r ~/proj`); one that may be quoted is judged both ways: whole (`introduced` = the words that now hold whitespace: a program
    name built that way asks) and split. The caller judges every reading and asks if any asks."""
    quoted = dq_vars(text)
    whole, split, introduced, differ = [], [], set(), False
    for t in seg:
        u = subst(t, env)
        m = _BARE_VAR.fullmatch(t)
        v = env.get(m.group(1) or m.group(2)) if m else None
        names = [x.group(1) or x.group(2) for x in _BARE_VAR.finditer(t)]
        may_whole = any(n in quoted for n in names)
        if v is not None and v.split() != [v]:  # the whole word is one variable holding several words
            if may_whole:
                whole.append(u)
                introduced.add(u)
            else:
                whole.extend(v.split())
            split.extend(v.split())
            differ = differ or may_whole
        elif m is None and u != t and any(re.search(r"\s", env.get(n) or "") for n in names):  # a word that only CONTAINS one (`${r}x`, `a$r`)
            if may_whole:
                whole.append(u)
                introduced.add(u)
            else:
                whole.extend(u.split())
            split.extend(u.split())
            differ = differ or may_whole
        else:
            whole.append(u)
            split.append(u)
    if not differ:
        return [(whole, set())]
    return [(whole, introduced), (split, set())]


# Value-taking options of the wrappers unwrap() strips, from their man pages (GNU coreutils / util-linux / sudo 1.9 / doas /
# findutils, plus the BSD / macOS spellings where they differ). sv = short options that take a value (attached or the next
# word), sf = short flags, so = short options whose value is ATTACHED only (xargs -e / -i / -l), lv = long options that take
# a value (`--opt=V` or `--opt V`), lf = long flags, lo = long options with an optional `=V`. An option outside its wrapper's
# table is UNMODELLED: the wrapper asks whatever the next word is (a program name can be an option's value: `sudo --user git
# $CMD` runs $CMD as the user `git`).
_WRAP = {
    "sudo": dict(sv="CDghpRrTtUuc", sf="ABbEeHiKklnPSsVvNh", lv={"close-from", "chdir", "group", "host", "prompt", "chroot", "role", "type", "command-timeout", "other-user", "user", "login-class"},
                 lf={"askpass", "background", "bell", "edit", "set-home", "help", "login", "remove-timestamp", "reset-timestamp", "list", "non-interactive", "preserve-groups", "stdin", "shell", "validate", "version", "no-update"}, lo={"preserve-env"}),
    "doas": dict(sv="Cu", sf="Lns", lv=set(), lf=set(), lo=set()),
    "env": dict(sv="uCa", sf="i0v-", lv={"unset", "chdir", "argv0"}, lf={"ignore-environment", "null", "debug", "list-signal-handling"}, lo={"block-signal", "default-signal", "ignore-signal"}),
    "nice": dict(sv="n", sf="0123456789", lv={"adjustment"}, lf={"help", "version"}, lo=set()),
    "ionice": dict(sv="cnpPu", sf="thV", lv={"class", "classdata", "pid", "pgid", "uid"}, lf={"ignore", "help", "version"}, lo=set()),
    "chrt": dict(sv="TPD", sf="bdfiorRmvah", lv={"sched-runtime", "sched-period", "sched-deadline"}, lf={"batch", "deadline", "fifo", "idle", "other", "rr", "reset-on-fork", "max", "verbose", "all-tasks"}, lo=set()),
    "taskset": dict(sv="", sf="ac", lv=set(), lf={"all-tasks", "cpu-list"}, lo=set()),
    "timeout": dict(sv="sk", sf="vfp", lv={"signal", "kill-after"}, lf={"foreground", "preserve-status", "verbose"}, lo=set()),
    "stdbuf": dict(sv="ioe", sf="", lv={"input", "output", "error"}, lf=set(), lo=set()),
    "setsid": dict(sv="", sf="cfw", lv=set(), lf={"ctty", "fork", "wait"}, lo=set()),
    "nohup": dict(sv="", sf="", lv=set(), lf=set(), lo=set()),
    "xargs": dict(sv="adEILnPsJRS", sf="0oprtxh", so="eil", lv={"arg-file", "delimiter", "max-args", "max-procs", "max-chars", "process-slot-var"},
                  lf={"null", "interactive", "no-run-if-empty", "open-tty", "verbose", "exit", "show-limits"}, lo={"eof", "replace", "max-lines"}),
    "time": dict(sv="fo", sf="pavlhq", lv={"format", "output"}, lf={"append", "verbose", "portability", "quiet"}, lo=set()),
    "command": dict(sv="", sf="pvV", lv=set(), lf=set(), lo=set()),
    "builtin": dict(sv="", sf="", lv=set(), lf=set(), lo=set()),
    "caffeinate": dict(sv="tw", sf="dimsu", lv=set(), lf=set(), lo=set()),
    "unbuffer": dict(sv="", sf="p", lv=set(), lf=set(), lo=set()),
    "noglob": dict(sv="", sf="", lv=set(), lf=set(), lo=set()),
    "nocorrect": dict(sv="", sf="", lv=set(), lf=set(), lo=set()),
    "coproc": dict(sv="", sf="", lv=set(), lf=set(), lo=set()),
    # p408p: wrappers that run a command: pkexec [--user U] CMD, unshare [ns options] [--] CMD, nsenter [-t PID ...] [--] CMD, chroot [opts] DIR CMD, flock [opts] FILE CMD (flock -c is indirect: unmodelled, asks)
    "pkexec": dict(sv="u", sf="", lv={"user"}, lf={"disable-internal-agent", "help", "version"}, lo=set()),
    "run0": dict(sv="", sf="", lv=set(), lf=set(), lo=set()),
    "unshare": dict(sv="RwSG", sf="mutinpUCTrfc", lv={"propagation", "setgroups", "map-user", "map-group", "map-users", "map-groups", "root", "wd", "setuid", "setgid", "monotonic", "boottime", "load-interp"},
                    lf={"fork", "map-root-user", "map-current-user", "map-auto", "kill-child", "keep-caps", "mount-proc", "help", "version"}, lo={"mount", "uts", "ipc", "net", "pid", "user", "cgroup", "time"}),
    "nsenter": dict(sv="tSG", sf="aFUCiumnpT", so="mnuipUCTrwce", lv={"target", "setuid", "setgid", "wdns"}, lf={"all", "no-fork", "preserve-credentials", "help", "version"}, lo={"mount", "uts", "ipc", "net", "pid", "user", "cgroup", "time", "root", "wd"}),
    "chroot": dict(sv="", sf="", lv={"userspec", "groups"}, lf={"skip-chdir"}, lo=set()),
    # p408r: wrappers that run a command: tracers (strace / ltrace), firejail (every option is one --word[=value]), fakeroot, setpriv, gosu / su-exec (one user operand), arch (macOS: -arm64 ... words)
    "strace": dict(sv="abeEIoOpPsSuUX", sf="AcCdDfFhHijJkNnqrtTvVwxyYzZ", lv={"output", "env", "attach", "string-limit", "columns", "inject", "user", "trace", "abbrev", "verbose", "raw", "signal", "status", "summary-sort-by", "summary-columns", "trace-path", "decode-pids", "detach-on-execve", "interruptible", "read", "write", "fault", "const-print-style", "kvm", "syscall-limit"},
                   lf={"follow-forks", "output-separately", "output-append-mode", "summary-only", "summary", "summary-wall-clock", "debug", "successful-only", "failed-only", "no-abbrev", "help", "version", "stack-traces", "syscall-number", "tips", "seccomp-bpf", "no-follow-forks", "instruction-pointer", "quiet", "silent", "kill-on-exit", "no-fork", "print-pids"},
                   lo={"secontext", "daemonize", "decode-fds", "absolute-timestamps", "relative-timestamps", "syscall-times", "stack-trace", "tips"}),
    "ltrace": dict(sv="aAeDFlnopsuwx", sf="bcCdfhiLrStTV", lv={"align", "indent", "library", "output"}, lf={"help", "version", "no-signals", "demangle", "no-plt", "summary", "debug"}, lo={"debug", "tips"}),
    "firejail": dict(sv="", sf="", lv=set(), lf=set(), lo=set(), lany=True),
    "fakeroot": dict(sv="lisb", sf="uhV", lv={"lib", "faked", "save-file", "load-file", "fd-base"}, lf={"unknown-is-real", "version", "help"}, lo=set()),
    "setpriv": dict(sv="", sf="dVh", lv={"reuid", "regid", "ruid", "rgid", "euid", "egid", "groups", "inh-caps", "bounding-set", "ambient-caps", "securebits", "selinux-label", "apparmor-profile", "pdeathsig", "landlock-access", "landlock-rule"},
                    lf={"keep-groups", "init-groups", "clear-groups", "nnp", "no-new-privs", "reset-env", "dump", "list-caps", "help", "version"}, lo=set()),
    "gosu": dict(sv="", sf="", lv=set(), lf=set(), lo=set()),
    "su-exec": dict(sv="", sf="", lv=set(), lf=set(), lo=set()),
    "arch": dict(sv="de", sf="c", lv=set(), lf=set(), lo=set(), sw=frozenset(("-arm64", "-arm64e", "-x86_64", "-x86_64h", "-i386", "-ppc", "-ppc64", "-ppc7400", "-ppc970", "-32", "-64")), swv=frozenset(("-arch",))),
    "flock": dict(sv="wE", sf="sxounF", lv={"timeout", "wait", "conflict-exit-code"}, lf={"shared", "exclusive", "unlock", "nonblock", "nb", "no-fork", "close", "verbose"}, lo=set()),
}
_OPT_BAD = re.compile(r"[$`\\'\"*?\[\]{}~]")


_TRACERS = frozenset(("strace", "ltrace", "fakeroot", "setpriv", "firejail"))
_VALUE_PROGRAMS = frozenset(("rm", "git", "docker", "podman", "kubectl", "dd", "mv", "cp", "chmod", "chown", "shred", "truncate", "find", "systemctl", "kill", "pkill", "killall", "psql", "mysql", "terraform", "aws", "gcloud", "az", "helm", "make", "rsync", "ssh", "scp", "eval", "env", "sudo", "doas", "xargs", "wsl", "unlink", "rmdir", "mkfs", "fdisk", "diskutil", "crontab", "launchctl", "npm", "pip", "brew", "apt", "apt-get", "yum", "dnf", "gh", "curl", "wget", "python", "python3", "perl", "ruby", "node", "awk", "sed", "tee", "ln", "install")) | SHELLS


def _value_is_program(seg, i, name):
    """p408r2: a tracer's / sandbox's option takes the NEXT word, and that word is a program the guard checks (`strace -o rm rm -rf ~/x`): the table may be
    wrong about how many words the option takes, so the wrapper asks (inexact) instead of trusting it."""
    return name in _TRACERS and i + 1 < len(seg) and base(seg[i + 1]) in _VALUE_PROGRAMS


def wrap_opt(seg, i, name):
    """Parse the option word seg[i] of wrapper `name`: (next index, exact, replstr). exact is False when the option is
    outside the wrapper's table, so how many words it takes is unknown; replstr is an xargs replace string it set."""
    sp = _WRAP[name]
    w = seg[i]
    if w in sp.get("sw", ()):  # p408r: a one-dash WORD that is a flag (`arch -arm64`)
        return i + 1, True, None
    if w in sp.get("swv", ()):  # ... or takes the next word (`arch -arch arm64e`)
        return i + 2, True, None
    if w == "--":
        return i + 1, True, None  # the end of options: the next word is the program
    if w.startswith("--"):
        nm, eq, val = w[2:].partition("=")
        if _OPT_BAD.search(nm):
            return i + 1, False, None
        if sp.get("lany"):  # p408r: every option is one word (`firejail --private --net=eth0 CMD`)
            return i + 1, True, None
        if nm in sp["lv"]:
            if not eq and _value_is_program(seg, i, name):
                return i + 2, False, None
            return (i + 1 if eq else i + 2), True, None
        if nm in sp["lo"]:
            return i + 1, True, ((val if eq else "{}") if nm == "replace" else None)
        if nm in sp["lf"] and not eq:
            return i + 1, True, None
        return i + 1, False, None
    if len(w) == 1:  # a lone `-`
        return i + 1, "-" in sp["sf"], None
    j = 1
    while j < len(w):
        c = w[j]
        if _OPT_BAD.search(c):
            return i + 1, False, None
        if c in sp["sv"]:
            rep = None
            if name == "xargs" and c in "IJR":
                rep = w[j + 1:] if j + 1 < len(w) else (seg[i + 1] if i + 1 < len(seg) else None)
            if j + 1 == len(w) and _value_is_program(seg, i, name):
                return i + 2, False, None
            return (i + 1 if j + 1 < len(w) else i + 2), True, rep  # the value is attached, or the next word
        if c in sp.get("so", ""):
            return i + 1, True, ((w[j + 1:] or "{}") if c == "i" else None)
        if c in sp["sf"]:
            j += 1
            continue
        return i + 1, False, None
    return i + 1, True, None


LOOP_KEYWORDS = ("do", "then", "else", "elif", "if", "while", "until", "!", "{", "}")
# the only programs whose xargs command line may hold a replace string without an ask: read-only, never an interpreter (fail-closed allowlist)
XARGS_READONLY = frozenset(("echo", "printf", "ls", "cat", "head", "tail", "wc", "grep", "stat", "file", "basename", "dirname", "test", "[", "true"))


def lookup_shortcut_ok(seg, i, replstr, xargs_end):
    """`command -v NAME` runs nothing, but under xargs a replace string may spell ANY word in front of `command` (a wrapper, an assignment, a keyword, `!`):
    `xargs -I env env command -v -rf /etc/x` ran `rm -v -rf /etc/x`, and so would `-I A=1 A=1 command ...`. With an xargs anywhere in the segment the shortcut
    applies only when nothing but the xargs words themselves (and `command` words) stand in front of `command`, and no replace string occurs from it on. Without
    xargs nothing is substituted: the caller's `not inexact` test is the guard. (The corpus row `xargs -i command command -v ...` is a lookup and stays allowed.)"""
    if not any(base(w) == "xargs" for w in seg):
        return True
    if replstr and any(r in w for w in seg[i:] for r in replstr):
        return False
    xe = xargs_end if xargs_end is not None else 0
    return all(k < xe or w == "command" for k, w in enumerate(seg[:i]))


def unwrap(seg):
    """Strip wrapper programs; return (argv, via_xargs, alt, why).

    argv is what the wrappers leave when their options are parsed as we understand them. When a wrapper
    carried an option we cannot be sure how many words it consumed, so `alt` is the same words re-aligned on
    the first program we have rules for; the caller checks BOTH, never one instead of the other. `why` is a
    reason to ask outright (an ambiguous wrapper, su / runuser with options)."""
    via_xargs = False
    i = 0
    opt_wrapper = False  # a wrapper carried an option: we cannot be sure how many words it consumed
    inexact = False  # an option outside the wrapper's table (wrap_opt): the program is unknown whatever rest[0] is
    replstr = set()  # xargs replace strings, from the FIRST xargs that defines one to the end of the segment (nesting cannot reset it)
    xargs_end = None  # where the first xargs command line starts
    why = None
    while i < len(seg):
        t = seg[i]
        b = base(t)
        if ASSIGN_RE.match(t) or t in ("do", "then", "else", "elif", "if", "while", "until", "!", "{", "}"):
            i += 1
        elif b in ("sudo", "doas"):
            i += 1
            while i < len(seg) and seg[i].startswith("-"):
                CTX["cdx"] = CTX["cwd_moved"] = CTX["hard_moved"] = opt_wrapper = True  # ANY option of a wrapper may change the directory (-D, -i, -iu, --login ...)
                if seg[i] == "--":
                    i += 1
                    break
                i, ok, _ = wrap_opt(seg, i, b)
                inexact = inexact or not ok
        elif b == "env":
            i += 1
            while i < len(seg) and (seg[i].startswith("-") or ASSIGN_RE.match(seg[i])):
                if seg[i].startswith("-"):
                    CTX["cdx"] = CTX["cwd_moved"] = CTX["hard_moved"] = opt_wrapper = True  # ANY env option (-C, -iC, --chdir ...) may change the directory
                    if seg[i] == "--":
                        i += 1
                        continue
                    i, ok, _ = wrap_opt(seg, i, b)
                    inexact = inexact or not ok
                else:
                    i += 1
        elif b in ("su", "runuser"):  # login shells: any option moves the directory and hides the command
            i += 1
            if any(x.startswith("-") for x in seg[i:]):  # -c CMD, -cCMD, --command, -l, - ...: ask, do not parse
                CTX["cdx"] = CTX["cwd_moved"] = CTX["hard_moved"] = True
                why = R("%s with options (it may run a command string or a login shell)" % b, "unparsed-su", "unparsed", "su / runuser that may run a command string", b)
            opt_wrapper = True
            while i < len(seg) and seg[i].startswith("-"):
                i += 1
        elif b == "command" and not inexact and i + 1 < len(seg) and seg[i + 1] in ("-v", "-V", "-pv", "-pV") and lookup_shortcut_ok(seg, i, replstr, xargs_end):  # p402b: with an xargs in the segment only the xargs words and `command` itself may stand in front of it
            return [], False, None, why  # `command -v NAME` looks a name up: it runs nothing -- unless an earlier unmodelled wrapper option (`env -S'rm -rf /x' command -v f`) may have hidden the program: then no shortcut
        elif b in ("pkexec", "run0", "unshare", "nsenter", "chroot", "flock"):  # p408p: each runs the command that follows its options (and, for chroot / flock, one DIR / FILE operand)
            i += 1
            if b != "flock":
                CTX["cdx"] = CTX["cwd_moved"] = CTX["hard_moved"] = opt_wrapper = True  # a new root, namespace or user: relative paths and `/etc` no longer mean what they mean here
            while i < len(seg) and seg[i].startswith("-"):
                if seg[i] == "--":
                    i += 1
                    break
                i, ok, _ = wrap_opt(seg, i, b)
                inexact = inexact or not ok
            if b in ("chroot", "flock") and not inexact:
                i += 1  # the new root / the lock file
                if b == "flock" and i < len(seg) and (seg[i] in ("-c", "--command") or seg[i].startswith("--command=")):
                    inexact = True  # `flock FILE -c CMD`: the command is a string a shell runs
        elif b == "exec":
            i += 1
            while i < len(seg) and seg[i].startswith("-"):
                if seg[i] == "-a":
                    i += 2  # `exec -a NAME prog`: the next word is the name
                elif seg[i] in ("-c", "-l"):
                    i += 1
                else:  # combined options (`-ca NAME`, `-la NAME`): how many words they take is not ours to guess
                    CTX["cdx"] = CTX["cwd_moved"] = CTX["hard_moved"] = opt_wrapper = inexact = True
                    i += 1
        elif b in ("command", "builtin", "nohup", "time", "stdbuf", "setsid", "caffeinate", "unbuffer",
                   "noglob", "nocorrect", "coproc"):
            i += 1
            if b == "coproc" and i + 1 < len(seg) and seg[i + 1] in ("{", "(") and not seg[i].startswith("-"):
                i += 1  # `coproc NAME { ...; }`: the name is not a program
            while i < len(seg) and seg[i].startswith("-"):
                if seg[i] == "--":
                    i += 1
                    break
                i, ok, _ = wrap_opt(seg, i, b)
                inexact = inexact or not ok
        elif b in ("strace", "ltrace", "firejail", "fakeroot", "setpriv", "gosu", "su-exec", "arch"):  # p408r: each runs the command that follows its options (gosu / su-exec: after one USER operand)
            i += 1
            if b == "firejail":
                CTX["cdx"] = CTX["cwd_moved"] = CTX["hard_moved"] = True  # --private / --chroot / --private-home change what a path means
            while i < len(seg) and seg[i].startswith("-"):
                if seg[i] == "--":
                    i += 1
                    break
                i, ok, _ = wrap_opt(seg, i, b)
                inexact = inexact or not ok
            if b in ("gosu", "su-exec") and not inexact:
                i += 1  # the user[:group]
        elif b in ("chrt", "taskset"):  # chrt PRIO cmd / taskset MASK cmd (or -c LIST cmd)
            i += 1
            if i < len(seg) and seg[i].startswith("-"):
                CTX["cdx"] = CTX["cwd_moved"] = CTX["hard_moved"] = opt_wrapper = True
            while i < len(seg) and seg[i].startswith("-"):
                if seg[i] == "--":
                    i += 1
                    break
                i, ok, _ = wrap_opt(seg, i, b)  # -p (a pid, no command) is outside the table: unmodelled
                inexact = inexact or not ok
            if not inexact:
                i += 1  # the priority / the CPU mask, then the command (after an unmodelled option the alignment finds the program)
        elif b in ("nice", "ionice"):
            i += 1
            while i < len(seg) and seg[i].startswith("-"):
                if seg[i] == "--":
                    i += 1
                    break
                i, ok, _ = wrap_opt(seg, i, b)
                inexact = inexact or not ok
        elif b == "timeout":
            i += 1
            while i < len(seg) and seg[i].startswith("-"):
                if seg[i] == "--":
                    i += 1
                    break
                i, ok, _ = wrap_opt(seg, i, b)
                inexact = inexact or not ok
            i += 1  # the duration
        elif b == "xargs":
            via_xargs = True
            i += 1
            while i < len(seg) and seg[i].startswith("-"):
                if seg[i] == "--":
                    i += 1
                    break
                i, ok, rep = wrap_opt(seg, i, b)
                inexact = inexact or not ok
                if rep:
                    replstr.add(rep)
            if xargs_end is None:
                xargs_end = i  # the words from here on are the xargs command line's program and its wrappers' arguments
        else:
            break
    rest = seg[i:]
    alt = None
    if replstr and xargs_end is not None and any(r in w for w in seg[xargs_end:] for r in replstr):
        # xargs substitutes a replace string into SUBSTRINGS of every later word (program, wrapper args, operands, `sh -c` bodies, option words): the
        # text around it is not what runs. Words stay intact; the command asks unless the final program is read-only and only flag-only wrappers sit between
        held = any(r in w for w in seg[xargs_end:i] for r in replstr) or (rest and any(r in rest[0] for r in replstr))
        if inexact or opt_wrapper or held or not rest or base(rest[0]) not in XARGS_READONLY:
            why = why or R("xargs replace string inside the command line (%s): its text is filled from stdin" % (rest[0] if rest else ""), "unparsed-wrapper", "unparsed", "a wrapper option that hides which program runs", rest[0] if rest else "")
    if (opt_wrapper or inexact) and rest and (inexact or base(rest[0]) not in CHECKED):
        stopped = inexact  # an option outside the wrapper's table, or the alignment gave up on a word it cannot name: rest[0] may be an option's VALUE (`sudo --user git $CMD ...`), never the program
        for j, tok in enumerate(rest):  # re-align on the first program we have rules for
            if base(tok) in ("systemctl", "service") or not_literal(tok):  # re-aligning past a word we cannot name would judge a LATER word (`ssh`) and miss the real program
                stopped = True
                break
            if base(tok) in CHECKED or tok.startswith("mkfs"):
                alt = rest[j:]
                break
        if not why and (inexact or (alt is None and (stopped or base(rest[0]) not in SAFE_READONLY | DB_CLIENTS | SCRIPT_RUNNERS))):  # an unmodelled option asks WHATEVER rest[0] is or was re-aligned to
            why = R("wrapper options make the command ambiguous (%s)" % rest[0], "wrapper-option" if inexact else "unparsed-wrapper", "unparsed", "a wrapper option that hides which program runs", rest[0])
    if inexact and not rest and not why:  # `env --split-string='rm -rf /x'`, `env -S'rm\_-rf\_/x'`: the program rides INSIDE the unmodelled option's own word, nothing follows it
        why = R("a wrapper option outside its table with no program after it (its value may be a command line)", "wrapper-option", "unparsed", "a wrapper option that hides which program runs", "")
    CTX["xargs_repl"] = bool(replstr)  # p408o: with a replace string xargs SUBSTITUTES (one line per run) instead of appending operands; p408o2: only _unwrap5 reads it, at once
    return rest, via_xargs, alt, why


def _unwrap5(seg):
    """p408o2: unwrap() plus the replace-string flag as a LOCAL of the caller: the flag is taken out of CTX the moment unwrap() returns (nothing nested runs in between), so a nested analyze() can never overwrite what a later read sees."""
    r = unwrap(seg)
    return r + (bool(CTX.pop("xargs_repl", False)),)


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
    if t == "":
        return "an empty operand (a variable that may be unset, read as nothing)"
    e = expand_home(t)
    if not any(c in e for c in "$`*?["):
        if not e.startswith("/") and cwd is None:
            return UNKNOWN_CWD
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
        return UNKNOWN_VAR
    return None


def unresolved_pattern(t):
    """A brace list or an extglob in an operand (`.{git,x}`, `.gi{t,}`, `@(.git)`, `!(src)`): the shell expands it into names this
    guard never sees, and it does not expand it itself."""
    return re.search(r"[{}]|[?*+@!]\(", t) is not None


def pattern_reason(prog, t):
    return R("%s on %s (a brace list or extglob: the names it expands to are not known)" % (prog, t), "unparsed-pattern-target", "unparsed", prog + " whose target is a brace or extglob pattern", t)


GIT_CORE = ("objects", "refs", "logs", "packed-refs", "head", "index")


def git_dir_target(t, cwd=None):
    """`rm -r` of a .git directory (`.git`, `.git/`, `.git/.`, `.git/./`, `./.git`, `$PWD/.git`, `x/../.git`, `.GIT`: the
    path is normalised, `~` expanded, the working directory joined when it is known, and compared case-folded because
    APFS is case-insensitive), of the contents of one (`.git/*`), of its object / ref / log store or a glob under it, or
    a glob that could match `.git` (`.[gG]*`, `.g?t`, `.*`). A single file inside (`.git/hooks/x`) is not."""
    e = expand_home(t)
    if cwd and not e.startswith("/") and not e.startswith("$"):
        e = os.path.join(cwd, e)
    parts = [x for x in os.path.normpath(e).split("/") if x not in ("", ".")]
    folded = [x.casefold() for x in parts]
    for k, x in enumerate(folded):  # EVERY .git component: `a/.git/x/.git` and `.git/../repo/.git` are two repositories
        if not (x == ".git" or (any(c in x for c in "*?[") and fnmatch.fnmatchcase(".git", x))):
            continue
        rest = folded[k + 1:]
        # the repository itself, a core entry at any depth below it, or a glob below it. Only `.git/hooks/...` is ordinary work.
        if not rest or any(r in GIT_CORE or any(c in r for c in "*?[") for r in rest):
            return True
    return False


def check_rm(args, via_xargs, assigned, cwd=None):
    longs, shorts = flags_of(args)
    recursive = "r" in shorts or "R" in shorts or "--recursive" in longs
    if "--no-preserve-root" in longs:
        return R("rm --no-preserve-root", "found-rm-no-preserve-root", "found", "rm --no-preserve-root", tgt(args))
    if not recursive:
        return None
    targets = positionals(args)
    if via_xargs and not targets:
        return R("rm -r on paths read from stdin", "found-rm-stdin", "found", "rm -r", "paths read from stdin")
    for t in targets:
        if unresolved_pattern(t):
            return pattern_reason("rm -r", t)
        if git_dir_target(t, cwd):  # the repository itself or its object / ref / log store: every commit not pushed is gone
            return R("rm -r on %s (the repository's whole history)" % t, "found-rm-git-dir", "found", "rm -r .git", t)
        why = rm_target_reason(t, assigned, cwd)
        if why:
            if why in (UNKNOWN_CWD, UNKNOWN_VAR):
                return R("rm -r on %s (%s)" % (t, why), "unparsed-rm-target", "unparsed", "rm -r whose target it cannot resolve", t)
            return R("rm -r on %s (%s)" % (t, why), "found-rm-recursive", "found", "rm -r", t)
    return None


# Set once per command by decide(): the command moves the working directory (cd / pushd / popd) or the
# repository (-C, --git-dir, --work-tree, GIT_DIR, GIT_WORK_TREE) anywhere in its text, nested included.
# Tracking those is a state machine a review kept breaking, so the guard stops trying: the cwd becomes
# unknown and an implicit `git push` asks; with a moved repository EVERY `git push` asks.
CTX = {"cdx": False, "kcd": False, "kcd_any": False, "git_moved": False, "cwd_moved": False, "sudo": False, "cwd": None, "argv0": ""}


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
        return R("git push --force", "found-push-force", "found", "git push --force", tgt(args))
    pos = positionals(args)
    refs = pos[1:]  # pos[0] is the remote (or the only arg)
    if "--delete" in longs or "d" in shorts:
        return R("git push --delete (removes a ref on the remote)", "found-push-delete", "found", "git push --delete", tgt(args))
    if "--prune" in longs:
        return R("git push --prune (removes remote refs that have no local counterpart)", "found-push-prune", "found", "git push --prune", tgt(args))
    for r in refs:
        if r.startswith(":") and len(r) > 1:
            return R("git push of an empty source (%s deletes the remote ref)" % r, "found-push-empty-source", "found", "git push (deletes a remote ref)", r)
    for r in refs:
        if _unlit(r):  # p408k: a refspec that is not fully literal (`$B`, `"ma$X"`, `ma*`) may name a protected branch: it is compared with PROTECTED only when literal
            return R("git push of a refspec it cannot read (%s)" % r, "unparsed-refspec", "unparsed", "git push of a refspec built at run time", r)
    for r in refs:
        if r.startswith("+"):
            return R("git push with a +refspec (forced)", "found-push-plus-refspec", "found", "git push +refspec", r)
        if ref_is_protected(r):
            return R("git push to %s" % r.split(":")[-1], "found-push-protected", "found", "git push to a protected branch", r)
    if "--all" in longs:
        return R("git push --all", "found-push-all", "found", "git push --all", tgt(args))
    # No explicit destination: the push goes where HEAD is. Ask only if HEAD is protected.
    implicit = not refs or all(r == "HEAD" or r == "@" for r in refs)
    if CTX["git_moved"]:
        return R("git push while the repository may have been moved (-C, --git-dir, --work-tree, GIT_DIR)", "unparsed-git-context", "unparsed", "git push whose repository it cannot resolve", tgt(args))
    if implicit:
        b = current_branch(cwd)
        if b is None:
            return R("git push whose repository or branch cannot be resolved", "unparsed-git-context", "unparsed", "git push whose branch it cannot resolve", tgt(args))
        if b in PROTECTED:
            return R("git push from the %s branch" % b, "found-push-from-protected", "found", "git push from a protected branch", b)
    return None


def check_git(args, cwd, via_xargs):
    args = git_canon(args)  # p408t: abbreviated long options (`--ha`, `--forc`) are the options they abbreviate
    return _check_git_core(args, cwd, via_xargs) or check_git_p408t_args(args)


def _check_git_core(args, cwd, via_xargs):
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
            return R("git reset --hard", "found-git-reset-hard", "found", "git reset --hard", tgt(rest))
        if ("--soft" in longs or "--mixed" in longs) and any(re.match(r"(origin|upstream|remotes?)/", p) for p in pos):
            return R("git reset to a remote-tracking ref (drops local commits from the branch)", "found-git-reset-remote", "found", "git reset to a remote-tracking ref", tgt(rest))
        return None
    if sub == "clean":
        if "f" in shorts or "--force" in longs:
            if "n" not in shorts and "--dry-run" not in longs and {"d", "x", "X"} & set(shorts):
                return R("git clean -f with -d/-x", "found-git-clean", "found", "git clean -f", tgt(rest))
        return None
    if sub == "gc":
        for a in rest:
            if a.startswith("--prune=") and a.split("=", 1)[1] != "never":
                return R("git gc %s (drops unreachable objects, so the reflog stops being a way back)" % a, "found-git-gc", "found", "git gc --prune", a)
        return None
    if sub == "prune":
        if "n" not in shorts and "--dry-run" not in longs:
            return R("git prune (drops every unreachable object now)", "found-git-prune", "found", "git prune", tgt(rest))
        return None
    if sub == "reflog":
        if pos[:1] in (["expire"], ["delete"]) and "--dry-run" not in longs and "n" not in shorts:
            return R("git reflog %s (erases the way back to earlier commits)" % pos[0], "found-git-reflog", "found", "git reflog " + pos[0], " ".join(pos[1:4]))
        return None
    if sub in ("filter-branch", "filter-repo"):
        return R("git %s (rewrites every commit of the history)" % sub, "found-git-rewrite-history", "found", "git " + sub, "")
    if sub == "update-ref":
        if "d" in shorts or "--delete" in longs:
            return R("git update-ref -d (deletes a ref)", "found-git-update-ref-d", "found", "git update-ref -d", tgt(rest))
        return None
    if sub == "switch":
        if "f" in shorts or "--force" in longs or "--discard-changes" in longs:
            return R("git switch --force (discards local changes)", "found-git-force-switch", "found", "git switch --force", tgt(rest))
        return None
    if sub == "checkout":
        if "f" in shorts or "--force" in longs:
            return R("git checkout --force (discards local changes)", "found-git-force-switch", "found", "git checkout --force", tgt(rest))
        if rest and rest[-1] == "--":
            return R("git checkout -- with no path named", "found-git-checkout-all", "found", "git checkout --", "")
        if "--" in rest and rest[-1] == "." or rest == ["."] or ("--" in rest and "." in rest[rest.index("--"):]):
            return R("git checkout -- . (discards all unstaged changes)", "found-git-checkout-all", "found", "git checkout -- .", ".")
        if "--" in rest and rest[rest.index("--") + 1:]:
            return R("git checkout [<tree>] -- <path> (overwrites the working-tree file, local edits are lost)", "found-git-checkout-path", "found", "git checkout -- <path>", " ".join(rest[rest.index("--") + 1:][:4]))
        return None
    if sub == "restore":
        if "." in pos and "--staged" not in longs and "S" not in shorts or ("--worktree" in longs and "." in pos):
            return R("git restore . (discards all unstaged changes)", "found-git-restore-all", "found", "git restore .", ".")
        staged_only = ("--staged" in longs or "S" in shorts) and "--worktree" not in longs and "W" not in shorts
        if pos and not staged_only:
            return R("git restore <path> (overwrites the working-tree file, local edits are lost)", "found-git-restore-path", "found", "git restore <path>", tgt(rest))
        return None
    if sub == "tag":
        return check_git_refs(sub, rest, longs, shorts, pos)
    if sub == "branch":
        if "D" in shorts or (("d" in shorts or "--delete" in longs) and ("f" in shorts or "--force" in longs)):
            return R("git branch -D", "found-git-branch-D", "found", "git branch -D", tgt(rest))
        return check_git_refs(sub, rest, longs, shorts, pos)
    if sub == "worktree":
        if pos[:1] == ["remove"]:
            targets = pos[1:]
            if not targets and via_xargs:
                return R("git worktree remove on paths read from stdin", "found-git-worktree-remove", "found", "git worktree remove", "paths read from stdin")
            if "f" in shorts or "--force" in longs:
                return R("git worktree remove --force", "found-git-worktree-remove", "found", "git worktree remove --force", " ".join(targets[:4]))
            for t in targets:
                if any(c in GLOB_CHARS for c in t) or "$" in t or "`" in t:
                    return R("git worktree remove with a pattern or variable (%s)" % t, "found-git-worktree-remove", "found", "git worktree remove", t)
            if not targets:
                return R("git worktree remove with no named path", "found-git-worktree-remove", "found", "git worktree remove (no named path)", "")
        if pos[:1] == ["prune"]:
            return None
        return None
    if sub == "stash":
        if pos[:1] in (["drop"], ["clear"]):
            return R("git stash %s" % pos[0], "found-git-stash", "found", "git stash " + pos[0], "")
        return None
    return None


_DOCKER_GLOBAL_VALUED = frozenset(("-H", "--host", "-c", "--context", "--config", "-l", "--log-level", "--tlscacert", "--tlscert", "--tlskey", "--url", "--connection", "--identity", "--root", "--runroot", "--storage-driver", "--storage-opt",
                                   "--cgroup-manager", "--events-backend", "--hooks-dir", "--namespace", "-n", "--network-cmd-path", "--runtime", "--tmpdir", "--imagestore", "--conmon", "--cni-config-dir", "--address", "-a", "--data-root",
                                   "--snapshotter", "--hosts-dir", "--cni-path", "--cni-netconfpath", "--log-driver", "--log-opt", "--ssh"))
_DOCKER_GLOBAL_FLAGS = frozenset(("-D", "--debug", "--tls", "--tlsverify", "-v", "--version", "-h", "--help", "-r", "--remote", "--transient-store", "--insecure", "--cgroup", "--insecure-registry", "--syslog"))
_DOCKER_SUBCOMMANDS = frozenset(("system", "container", "image", "volume", "network", "builder", "compose", "stack", "service", "swarm", "buildx", "node", "config", "secret", "plugin", "context", "manifest", "trust", "checkpoint", "pod", "machine", "farm", "rm", "rmi", "kill", "ps", "run", "exec", "images", "build", "pull", "push", "start", "stop", "restart", "logs", "inspect", "info", "version", "login", "logout", "create", "events", "export", "import", "load", "save", "tag", "top", "stats", "cp", "diff", "commit", "attach", "wait", "pause", "unpause", "rename", "update", "port", "history", "search", "kube", "generate", "play", "unshare", "mount", "umount", "completion", "help"))
_DOCKER_DESTRUCTIVE_PAIRS = (("system", "prune"), ("system", "reset"), ("volume", "rm"), ("volume", "remove"), ("volume", "prune"), ("stack", "rm"), ("stack", "remove"), ("stack", "down"), ("service", "rm"), ("service", "remove"), ("swarm", "leave"), ("buildx", "prune"), ("buildx", "rm"), ("container", "prune"), ("image", "prune"), ("network", "prune"), ("builder", "prune"), ("pod", "rm"), ("pod", "prune"), ("machine", "rm"), ("machine", "reset"), ("container", "rm"), ("image", "rm"), ("network", "rm"))


def docker_globals(args, shield=False):
    """p408p: the options before the subcommand (`docker -H host system prune`): (the words from the subcommand on, None) or (args, an ask reason) when an option is not one we know the width of."""
    i = 0
    while i < len(args) and str(args[i]).startswith("-") and args[i] != "--":
        a = str(args[i])
        nm = a.split("=", 1)[0]
        if nm in _DOCKER_GLOBAL_VALUED:
            i += 1 if "=" in a or (shield and i + 1 < len(args) and str(args[i + 1]) in _DOCKER_SUBCOMMANDS) else 2  # p408q: the real CLI ALWAYS takes the next word as the value (`docker --context system rm -f x` runs `rm`); shield=True is the other reading (the value is absent), tried too
        elif nm in _DOCKER_GLOBAL_FLAGS or re.fullmatch(r"-[Hcl].+", a):  # -Hhost: the value is attached
            i += 1
        else:
            return args, R("container tool with a global option it does not model (%s)" % a, "unparsed-verb", "unparsed", "container tool global option", a)
    return args[i:], None


_COMPOSE_GLOBAL_VALUED = frozenset(("-f", "--file", "-p", "--project-name", "--project-directory", "--env-file", "--profile", "--ansi", "--parallel", "--progress"))
_COMPOSE_GLOBAL_FLAGS = frozenset(("--compatibility", "--dry-run", "--verbose", "--no-ansi", "--all-resources", "-h", "--help", "-v", "--version", "--debug", "--log-level"))
_COMPOSE_SUBCOMMANDS = frozenset(("down", "up", "ps", "rm", "run", "exec", "logs", "build", "pull", "push", "start", "stop", "restart", "kill", "config", "create", "events", "images", "ls", "pause", "unpause", "port", "top", "version", "watch", "cp", "convert", "scale", "wait", "attach", "stats", "publish", "alpha", "bridge"))


def compose_globals(args, shield=False):
    """p408v: the options between `compose` and its subcommand: (the words from the subcommand on, None) or (args, an ask reason) for an option whose width is not known (fail closed, as docker_globals does)."""
    i = 0
    while i < len(args) and str(args[i]).startswith("-") and args[i] != "--":
        a = str(args[i])
        nm = a.split("=", 1)[0]
        if nm in _COMPOSE_GLOBAL_VALUED:
            i += 1 if "=" in a or (shield and i + 1 < len(args) and str(args[i + 1]) in _COMPOSE_SUBCOMMANDS) else 2  # the real CLI always takes the next word; shield is the other reading
        elif nm in _COMPOSE_GLOBAL_FLAGS or re.fullmatch(r"-[fp].+", a):  # -fx.yml: the value is attached
            i += 1
        else:
            return args, R("docker compose with a global option it does not model (%s)" % a, "unparsed-verb", "unparsed", "container tool global option", a)
    return args[i:], None


def check_docker(args, via_xargs):
    for shield in (False, True):  # p408q: BOTH readings of a valued global option whose next word looks like a subcommand: either one flagging asks
        why = _check_docker(args, via_xargs, shield)
        if why is not None:
            return why
    raw = [str(x) for x in args if not str(x).startswith("-")]
    opts = [str(x) for x in args if str(x).startswith("-")]
    forced = any(o in ("-f", "--force") or (not o.startswith("--") and "f" in o[1:]) for o in opts)
    for k in range(min(2, len(raw))):  # p408q: backstop for the single-word removals among the first words (a swallowed option value shifts the subcommand by one); same judgement as the main check: a forced rm / any kill of a target that is not a hex id, rmi -f
        if (raw[k] in ("rm", "kill") and (forced or raw[k] == "kill") and any(not HEX_ID.match(w) for w in raw[k + 1:])) or (raw[k] == "rmi" and forced):
            return R("container tool with %s among its first words (removes or kills containers or images)" % raw[k], "found-docker-rm-unnamed", "found", "docker " + raw[k], " ".join(raw[k + 1:k + 4]))
    if any(o in ("-v", "--volumes") or (not o.startswith("--") and "v" in o[1:]) for o in opts) and any((raw[k], raw[k + 1]) == ("compose", "down") for k in range(len(raw) - 1)):
        return R("container tool compose down with --volumes among its words", "found-docker-compose-down", "found", "docker compose down --volumes", "")
    all_opt = any(o == "--all" or (not o.startswith("--") and "a" in o[1:]) for o in opts)
    for k in range(min(3, len(raw))):  # p408s: `podman rm -af`, `rm --all`, `rmi -a`, `volume rm -a`, `pod rm -a`, `kill -a`: every container / image / volume / pod, whatever the force flag and the option widths
        if all_opt and raw[k] in ("rm", "rmi", "remove", "kill"):
            return R("container tool %s with -a / --all (removes every container, image, volume or pod)" % raw[k], "found-docker-rm-all", "found", "docker %s --all" % raw[k], " ".join(raw[k + 1:k + 4]))
    for k in range(len(raw) - 1):  # p408p2: backstop independent of option widths: a destructive subcommand pair anywhere among the words asks
        if (raw[k], raw[k + 1]) in _DOCKER_DESTRUCTIVE_PAIRS:
            return R("container tool with %s %s among its words (removes data, a stack or a service)" % (raw[k], raw[k + 1]), "found-docker-prune", "found", "docker %s %s" % (raw[k], raw[k + 1]), "")
    return None


def _check_docker(args, via_xargs, shield=False):
    args, bad = docker_globals(list(args), shield)
    if bad is not None:
        return bad
    pos = positionals(args)
    longs, shorts = flags_of(args)
    if not pos:
        return None
    if _verb_unlit(pos, ("system", "container", "image", "volume", "network", "builder", "compose")):  # p408l: `docker $V prune` -- the subcommand is compared as a word, so a word that is not literal cannot be judged
        return R("docker with a subcommand it cannot read (%s)" % " ".join(str(x) for x in pos[:2]), "unparsed-verb", "unparsed", "docker subcommand built at run time", " ".join(str(x) for x in pos[:2]))
    if pos[0] == "system" and pos[1:2] == ["prune"]:
        return R("docker system prune", "found-docker-prune", "found", "docker system prune", "")
    if pos[0] == "system" and pos[1:2] == ["reset"]:  # p408p
        return R("%s system reset (removes every container, image and volume)" % "container tool", "found-docker-prune", "found", "system reset", "")
    if (pos[:2] in (["stack", "rm"], ["stack", "remove"], ["stack", "down"], ["service", "rm"], ["service", "remove"], ["swarm", "leave"], ["swarm", "ca"]) or pos[:2] == ["buildx", "prune"] or pos[:2] == ["buildx", "rm"]):  # p408p
        return R("docker %s %s (removes a swarm stack / service, leaves the swarm or prunes the build cache)" % tuple(pos[:2]), "found-docker-prune", "found", "docker %s %s" % tuple(pos[:2]), " ".join(pos[2:4]))
    if pos[0] in ("container", "image", "volume", "network", "builder") and pos[1:2] == ["prune"]:
        return R("docker %s prune" % pos[0], "found-docker-prune", "found", "docker %s prune" % pos[0], "")
    if pos[0] == "volume" and pos[1:2] in (["rm"], ["remove"]):
        return R("docker volume rm (deletes persisted data)", "found-docker-volume-rm", "found", "docker volume rm", " ".join(pos[2:5]))
    if pos[0] == "compose":  # p408v: compose's own global options sit between `compose` and its subcommand (`compose -f x.yml down -v`); read past them
        sargs = [str(a) for a in args]
        cargs, bad = compose_globals(list(args)[sargs.index("compose") + 1:], shield) if "compose" in sargs else (list(args), None)  # the ORIGINAL words, so `nonlit` survives
        if bad is not None:
            return bad
        cpos = positionals(cargs)
        if cpos and _unlit(cpos[0]):
            return R("docker compose with a subcommand it cannot read (%s)" % cpos[0], "unparsed-verb", "unparsed", "docker subcommand built at run time", str(cpos[0]))
        clongs, cshorts = flags_of(cargs)
        if cpos[:1] == ["down"] and ("v" in cshorts or "--volumes" in clongs):
            return R("docker compose down --volumes (deletes persisted data)", "found-docker-compose-down", "found", "docker compose down --volumes", "")
    if (pos[0] == "rmi" or pos[:2] in (["image", "rm"], ["image", "remove"])) and ("f" in shorts or "--force" in longs):
        return R("docker image removal with --force (images in use are removed too)", "found-docker-rmi", "found", "docker rmi -f", " ".join(pos[1:5]) or "images read from stdin")
    verb = pos[0]
    rest = pos[1:]
    if verb == "container" and rest[:1] in (["rm"], ["kill"]):
        verb, rest = rest[0], rest[1:]
    if verb in ("rm", "kill") and (verb == "kill" or "f" in shorts or "--force" in longs):
        if not rest and ("a" in shorts or "--all" in longs):
            return R("container tool %s --all (removes every container)" % verb, "found-docker-rm-all", "found", "docker %s --all" % verb, "")
        if not rest:
            return R("docker %s of containers read from stdin" % verb, "found-docker-stdin", "found", "docker " + verb, "containers read from stdin") if via_xargs else None
        for t in rest:
            if not HEX_ID.match(t):
                return R("docker %s of a container not named by ID (%s)" % (verb, t), "found-docker-rm-unnamed", "found", "docker " + verb, t)
    return None


def strips_all_access(mode):
    """A numeric or symbolic mode that leaves nobody any access: 0 / 000 / 0000, a-rwx, ugo-rwx, a=, ugo=."""
    if re.fullmatch(r"0{1,4}", mode):
        return True
    m = re.fullmatch(r"([ugoa]*)([-=])([rwxXst]*)", mode)
    if not m or m.group(1) not in ("", "a", "ugo"):
        return False
    return m.group(2) == "=" and not m.group(3) or m.group(2) == "-" and set("rwx") <= set(m.group(3))


# p408s: the trees the OS owns. chmod / chown / chgrp judge these, not the data trees of SYSTEM_TREES (/var, /opt, /srv, /mnt ...): the existing corpus allows `chmod 755 /var/www/x`.
OS_TREES = ("/etc", "/usr", "/lib", "/lib32", "/lib64", "/libexec", "/bin", "/sbin", "/boot", "/System", "/Library", "/private/etc")


def dotdot_glob(c):
    """p408u2: a path component that may expand to `..`: it starts with `[`, or with `.` followed by nothing, `.` or a glob / expansion character, and holds a glob or expansion character (`*?[$` or a backtick).
    Not evaluated (fnmatch does not model shell brackets): `.[^a]`, `.[[:punct:]]`, `.$X?`, `.?`. A `.x*` or `.a?` needs a literal second character and cannot be `..`."""
    if not any(x in c for x in "*?[$`"):
        return False
    return c[:1] == "[" or (c[:1] == "." and (c[1:2] == "" or c[1:2] == "." or c[1:2] in NONLIT))


_PLAIN_VAR = re.compile(r"\$(?:[A-Za-z_]\w*|\{[A-Za-z_]\w*\})")
_EXPANSIVE = "$`"


def runtime_assigned_why(comps):
    """p408v: ONE rule for both path judges (operands: blunt_operand; `>>` targets: _runtime_append_asks). A plain variable that is a component of a path with more than one component and
    that the SAME command line assigned at run time from something the guard cannot read (`X=$(cmd)`, a backtick, `read X`, `for X in ...`, `printf -v X`) may hold `../etc` or a whole path:
    unknown and hostile, so ask. An environment variable no assignment of the line touches stays lenient, and a literal assignment is resolved by value before this runs."""
    rt = CTX.get("rt")
    hostile = CTX.get("hostile")
    if not (rt or hostile) or len(comps) < 2:
        return None
    for c in comps:
        m = re.fullmatch(r"\$(?:([A-Za-z_]\w*)|\{([A-Za-z_]\w*)\})", c)
        if m and (hostile or (m.group(1) or m.group(2)) in rt):
            return "the variable %s was assigned at run time by this command line: what it holds (a `..`, a whole path) is not known" % c
    return None


def blunt_operand(e, trees, remote=False):
    """p408u3: ONE allowlist for a path operand with anything run-time in it (no modelling of what a variable may hold). Judged leniently ONLY if (a) fully literal (the caller's own check),
    (b) one bare plain variable as the whole word, or (c) a literal prefix, then components that are each fully literal without `..` or a single plain `$NAME` / `${NAME}`; a plain variable
    FOLLOWED by more components is treated as possibly `..` (or a path): every ancestor of the literal prefix plus the literal remainder must not name a system tree. Everything else
    (`${X:-..}`, `$(cmd)`, backticks, a glob or brace after the variable, a second variable, a component mixing literal and expansion such as `$E..` / `$E.`, a literal `..` after the first expansion) asks: returns the reason, else None."""
    if not any(c in e for c in _EXPANSIVE):
        return None
    comps = [c for c in e.split("/")]
    why_rt = runtime_assigned_why(comps)  # p408v
    if why_rt:
        return why_rt
    kinds = []
    for c in comps:
        if c == "":
            kinds.append("e")
        elif _PLAIN_VAR.fullmatch(c):
            kinds.append("v")
        elif any(x in c for x in _EXPANSIVE):
            return "the component %s holds an expansion that is not one plain variable" % c  # p408u4: a glob beside an expansion is no longer exempt
        elif c == ".." and "v" in kinds:
            kinds.append("g")  # a literal `..` after a variable stays with the older cut rule below
        else:
            kinds.append("l")
    if "v" not in kinds:
        return None
    fv = kinds.index("v")
    if kinds.count("v") > 1:  # p408u4: a variable followed by another variable (`/tmp/$X/$Y`) may be anything
        return "more than one variable in the path: what they hold is not known"
    for c in comps[fv + 1:]:
        if any(x in c for x in "*?[{"):  # p408u4: after the variable a glob / brace component may be `..` or a system name (`/tmp/$X/e*/passwd`)
            return "the component %s after a variable holds a pattern: the path it reaches is not known" % c
    if any(k == "g" and c == ".." for c, k in zip(comps, kinds)):
        return None  # a literal `..` after a variable: the older cut rule asks
    if fv == 0:
        return None  # the whole word starts with a variable: the caller's start-with-expansion rule decides
    if all(k in ("e",) for k in kinds[fv + 1:]) or "l" not in kinds[fv + 1:]:
        return None
    pre = [c for c, k in zip(comps[:fv], kinds[:fv]) if k == "l"]
    pe = "/".join(comps[:fv])
    if pe.startswith("/"):
        base = norm(pe)
    elif remote:
        base = "/"
    else:
        cwd = CTX.get("cwd")
        base = norm(os.path.join(cwd, pe)) if cwd else "/"
    parts = [x for x in base.split("/") if x]
    ancestors = ["/" + "/".join(parts[:k]) if k else "/" for k in range(len(parts) + 1)]
    lit = [c for c, k in zip(comps[fv + 1:], kinds[fv + 1:]) if k == "l" and c != "."]
    for a in ancestors:
        for j in range(len(lit)):
            n = norm(a.rstrip("/") + "/" + "/".join(lit[j:]))
            if any(n == s or n.startswith(s + "/") for s in SCRATCH_TREES + SCRATCH_ABS):
                continue
            for s in (trees or SYSTEM_TREES):
                if n == s or n.startswith(s + "/"):
                    return "a variable that may be `..` followed by %s reaches a system tree (%s)" % ("/".join(lit[j:]), s)
    return None


def system_operand(t, trees=None, remote=False, lenient_rel=False, lenient_exp=False):
    """p408s3: why the operand `t` may name a system path (SYSTEM_TREES, the set mv / cp judge, or `trees`; scratch trees exempt), or None. Blunt and fail closed:
    a word that STARTS with an expansion (`$D/x`, `"$P"`, `` `cmd` ``, `~user`), on the remote side too, is unreadable: ask (`lenient_exp`: the caller creates, not replaces, and does not ask);
    a brace list or an extglob anywhere (`{/etc,/x}/passwd`, `/e{t,x}c`) is a set of names never seen: ask; a word with an expansion later is judged by its literal
    DIRECTORY prefix (`/etc/$F` -> /etc), and when that prefix was CUT it asks if it is an ancestor of (or equal to) a judged tree (`/e*` -> `/`, `/private/e*`);
    a relative word resolves against the known working directory (unknown: ask, unless `lenient_rel`, the mode / owner word of chmod / chown); a `remote` path (`host:b`) is
    relative to the remote home, never expanded with the local one: absolute forms are judged, a relative or `~/` one asks when it climbs above its start (`../../etc`)."""
    t = str(t)
    e = t if remote else expand_home(t)
    if (e.startswith(("$", "`")) or (e.startswith("~") and e != "~" and not (remote and e.startswith("~/")))) and not lenient_exp:
        return "%s starts with a run-time expansion the guard cannot read" % t
    why_b = blunt_operand(e, trees or SYSTEM_TREES, remote)  # p408u3: the one allowlist, before every older rule
    if why_b:
        return "%s: %s" % (t, why_b)
    if e.startswith(("$", "`")) or (e.startswith("~") and e != "~" and not (remote and e.startswith("~/"))):
        return None
    if unresolved_pattern(re.sub(r"\$\{[^}]*\}", "", e)):
        return "%s holds a brace list or extglob: the names it expands to are not known" % t
    cut = next((k for k, c in enumerate(e) if c in NONLIT), None)
    if cut is not None and any(c[:1] in (".", "[") and any(x in c for x in "*?[") and fnmatch.fnmatchcase("..", c) for c in e[e.rfind("/", 0, cut) + 1:].split("/")):  # p408u: a glob component that can match `..` (`.?`, `.[.]`, `.*`) climbs like a literal one
        return "%s climbs with a glob that can match `..` after a run-time expansion or pattern: the path it reaches is not known" % t
    if cut is not None and any(dotdot_glob(c) and not fnmatch.fnmatchcase("..", c) for c in e[e.rfind("/", 0, cut) + 1:].split("/")):  # p408u2: the same, for what fnmatch does not model (`.[^a]`, `.[[:punct:]]`, `.$X?`): blunt, never evaluated
        return "%s climbs with a glob or expansion that may be `..` after a run-time expansion or pattern: the path it reaches is not known" % t
        return "%s climbs with a glob that can match `..` after a run-time expansion or pattern: the path it reaches is not known" % t
    if cut is not None and ".." in e[e.rfind("/", 0, cut) + 1:].split("/"):  # p408s4: a `..` in the part the cut discards (`/tmp/$X/../../etc`) climbs out of the literal prefix: ask, ahead of the remote and scratch branches
        return "%s climbs with `..` after a run-time expansion or pattern: the path it reaches is not known" % t
    if cut is not None:
        e = e[:e.rfind("/", 0, cut) + 1] or "."
        if e == "." and t.startswith("/"):
            e = "/"
    if remote and not e.startswith("/"):
        rel = e[2:] if e.startswith("~/") else e
        if rel in ("~", ""):
            return None
        np = os.path.normpath(rel)
        return "the remote path %s climbs above its start" % t if np == ".." or np.startswith("../") else None
    if e == "~":
        return None
    if not e.startswith("/"):
        cwd = CTX.get("cwd")
        if not cwd:
            return None if lenient_rel else "the relative path %s with the working directory unknown" % t
        e = os.path.join(cwd, e)
    n = norm(e)
    if n == "/":
        return "the root directory"
    if any(n == s or n.startswith(s + "/") for s in SCRATCH_TREES + SCRATCH_ABS):
        return None
    for s in (trees or SYSTEM_TREES):
        if n == s or n.startswith(s + "/"):
            return "%s: a system tree (%s)" % (n, s)
        if cut is not None and s.startswith(n + "/"):
            return "%s: the literal part of a pattern, an ancestor of a system tree (%s)" % (n, s)
    return None


_MODE_WORD = re.compile(r"[0-7]{1,4}|[ugoa]*[-+=][rwxXstugo]*(,[ugoa]*[-+=][rwxXstugo]*)*|[\w.-]*(:[\w.-]*)?")


def check_system_perms(prog, args):
    """p408s2: chmod / chown / chgrp of ANYTHING on a system path (`chmod 000 /etc/passwd`, `chmod -w /etc/passwd`, `chmod 000 /etc/$F`), recursive or not. EVERY positional is judged (a `-w` mode is not a positional, so no operand is the mode by position):
    a mode / owner word never starts with `/` or `~`, and a relative one is the one thing exempted, only while the working directory is unknown and another operand follows."""
    ops = positionals(args)
    for i, t in enumerate(ops):
        why = system_operand(t, OS_TREES, lenient_rel=(i == 0 and len(ops) >= 2 and bool(_MODE_WORD.fullmatch(str(t)))))
        if why:
            return R("%s on %s (%s)" % (prog, t, why), "found-perms-system", "found", prog, str(t))
    return None


def check_chmod(args):
    longs, shorts = flags_of(args)
    recursive = "R" in shorts or "--recursive" in longs
    if recursive and any(re.fullmatch(r"0?777|a\+rwx|ugo\+rwx", p) for p in positionals(args)):
        return R("chmod -R 777", "found-chmod", "found", "chmod -R 777", " ".join(positionals(args)[1:5]))
    if recursive and any(strips_all_access(p) for p in positionals(args)):
        return R("chmod -R removing every permission", "found-chmod", "found", "chmod -R (removes every permission)", " ".join(positionals(args)[1:5]))
    if recursive:
        for t in positionals(args)[1:]:  # the first positional is the mode
            if unresolved_pattern(t):
                return pattern_reason("chmod -R", t)
            if outside_project(t):
                return R("chmod -R on %s (the previous modes are not recorded anywhere)" % t, "found-chmod-outside", "found", "chmod -R", t)
    return check_system_perms("chmod", args)  # p408s: after the recursive rules, so a recursive ask keeps its own id


def outside_project(t):
    """A target that is not a plain relative path under the working directory: absolute, home, a variable, a glob,
    or a `..` path. Truncating or re-owning a file inside the project is ordinary work; anywhere else is not."""
    return (t.startswith(("/", "~")) or any(c in t for c in "$`*?[") or ".." in t.split("/"))


def check_chown(prog, args, via_xargs):
    longs, shorts = flags_of(args)
    if "R" in shorts or "--recursive" in longs:
        if via_xargs and not positionals(args):
            return R("%s -R on paths read from stdin" % prog, "found-chown", "found", prog + " -R", "paths read from stdin")
        for t in positionals(args):
            if unresolved_pattern(t):
                return pattern_reason(prog + " -R", t)
            if outside_project(t):
                return R("%s -R on %s (the previous owners are not recorded anywhere)" % (prog, t), "found-chown", "found", prog + " -R", t)
    return check_system_perms(prog, args)  # p408s


def check_truncate(args, via_xargs):
    targets = positionals(args)
    if via_xargs and not targets:
        return R("truncate on paths read from stdin", "found-truncate-stdin", "found", "truncate", "paths read from stdin")
    for t in targets:
        if unresolved_pattern(t):
            return pattern_reason("truncate", t)
        if outside_project(t):
            return R("truncate of %s (cuts a file outside the project, losing the rest)" % t, "found-truncate", "found", "truncate", t)
    return None


def remote_dest_path(w):
    """p408s: the path part of a scp / rsync operand: `host:/etc/x`, `user@host:/etc/x`, `[::1]:/etc/x`, or None when the word is local."""
    m = re.match(r"^(?:[^/@:]*@)?(?:\[[^\]]*\]|[^/:]+):(.*)$", str(w), re.S)
    return m.group(1) if m else None


_RSYNC_LONG_FLAGS = frozenset("""--verbose --quiet --no-motd --checksum --archive --recursive --relative --backup --update --inplace --append --append-verify
--dirs --old-dirs --mkpath --links --copy-links --copy-unsafe-links --safe-links --munge-links --copy-dirlinks --keep-dirlinks --hard-links --perms
--executability --acls --xattrs --owner --group --devices --copy-devices --write-devices --specials --times --atimes --open-noatime --crtimes
--omit-dir-times --omit-link-times --super --fake-super --sparse --preallocate --dry-run --whole-file --one-file-system --existing --ignore-existing
--remove-source-files --delete --delete-before --delete-during --delete-delay --delete-after --delete-excluded --delete-missing-args --ignore-missing-args
--ignore-errors --force --prune-empty-dirs --numeric-ids --stats --human-readable --progress --partial --itemize-changes --protect-args --secluded-args
--from0 --cvs-exclude --compress --list-only --8-bit-output --blocking-io --fuzzy --ipv4 --ipv6 --help --version --daemon --no-detach --size-only
--ignore-times --msgs2stderr --remove-sent-files --trust-sender --fsync""".split())
# p408s2: long options that take a value (`--exclude x`, `--backup-dir d`): the next word is that value, never an operand. The value of a WRITING one is itself judged as a path.
_RSYNC_LONG_VALUED = frozenset("""--exclude --exclude-from --include --include-from --files-from --filter --rsh --rsync-path --backup-dir --suffix --link-dest --copy-dest
--compare-dest --chmod --chown --usermap --groupmap --max-delete --max-size --min-size --block-size --modify-window --temp-dir --partial-dir --log-file
--log-file-format --out-format --compress-level --compress-choice --skip-compress --bwlimit --timeout --contimeout --port --sockopts --address
--password-file --info --debug --checksum-choice --checksum-seed --iconv --read-batch --write-batch --only-write-batch --outbuf --stop-after --stop-at
--time-limit --early-input --protocol --max-alloc --remote-option --copy-as --log-format""".split())
_RSYNC_LONG_WRITES = frozenset(("--backup-dir", "--link-dest", "--copy-dest", "--compare-dest", "--temp-dir", "--partial-dir", "--log-file", "--write-batch", "--only-write-batch"))


def copy_operands(prog, args):
    """p408s4: (operands, written_values, odd, remote_option, dry) of scp / rsync; `dry` is true only for a real `n` flag letter or a standalone `--dry-run`, never an `n` that is an option's value (`-en`, `-Tn`).
    p408s2: (operands, written_values, odd) of scp / rsync. Short clusters walk letter by letter with the client's own valued table; a long option is matched against the
    table (rsync) or is `odd` (scp has none): an unknown long option or a URI / daemon operand makes the caller ask."""
    valued = _REMOTE_VALUED.get(prog, "")
    ops, writes, odd, i, dd, ro, dry = [], [], None, 0, False, False, False
    while i < len(args):
        a = str(args[i])
        if dd or a == "-" or not a.startswith("-"):
            ops.append(a)
        elif a == "--":
            dd = True
        elif a.startswith("--"):
            name, eq, val = a.partition("=")
            if prog == "rsync" and name == "--dry-run" and not eq:
                dry = True
            if prog == "rsync" and name == "--remote-option":  # p408s3: the remote side's own options (`--log-file=/etc/x`) are not modelled
                odd = odd or a
                ro = True
            elif prog == "rsync" and (name in _RSYNC_LONG_FLAGS or name.startswith("--no-")) and not eq:
                pass
            elif prog == "rsync" and name in _RSYNC_LONG_VALUED:
                if not eq and i + 1 < len(args):
                    i += 1
                    val = str(args[i])
                if name in _RSYNC_LONG_WRITES:
                    writes.append(val)
            elif odd is None:
                odd = a
        else:
            j = 1
            while j < len(a):
                if prog == "rsync" and a[j] == "M":  # p408s3: -M is --remote-option
                    odd = odd or a
                    ro = True
                if prog == "rsync" and a[j] == "n":
                    dry = True
                if a[j] in valued:
                    if j == len(a) - 1:
                        i += 1
                    break
                j += 1
        i += 1
    for o in ops:
        if re.match(r"^(scp|sftp|rsync|ssh)://", o, re.I) or (prog == "rsync" and "::" in o):
            odd = odd or o
    return ops, writes, odd, ro, dry


def check_copy_dest(prog, args):
    """p408s2: scp / rsync writing onto a system path, locally or on the remote (`scp x host:/etc/passwd`, `rsync -a x/ /etc/`). Blunt: EVERY operand after the first is a possible destination
    (an option's separate value, a second source, the real destination), the values of the writing long options are judged too, a URI operand (`scp://`, `sftp://`, `rsync://`, `host::module`)
    or an unknown long option asks without being modelled."""
    ops, writes, odd, _ro, _dry = copy_operands(prog, args)
    if odd is not None:
        return R("%s with %s (a form the guard does not model: URI operand or unknown long option)" % (prog, odd), "found-copy-system", "found", prog, odd)
    for d in writes + ops[1:]:
        rp = remote_dest_path(d)
        why = system_operand(d if rp is None else rp, remote=rp is not None)
        if why:
            return R("%s onto %s (%s)" % (prog, d, why), "found-copy-system", "found", prog, d)
    return None


_LN_LONGS = ("--symbolic", "--force", "--interactive", "--backup", "--suffix", "--target-directory", "--no-target-directory", "--logical", "--physical",
             "--relative", "--no-dereference", "--directory", "--verbose", "--help", "--version")


def ln_long(name):
    """p408s2: the ln long option `name` (GNU getopt: the exact name, else the one unambiguous prefix), or None when it is unknown or ambiguous."""
    if name in _LN_LONGS:
        return name
    hits = [o for o in _LN_LONGS if len(name) > 2 and o.startswith(name)]
    return hits[0] if len(hits) == 1 else None


def check_ln(args):
    """p408s: a FORCED link (`ln -sf`, `-f`, `--force`, any unambiguous abbreviation of it) replaces whatever is at the link name; on a system path it asks. The link name is the last operand, or the -t / --target-directory value.
    p408s2: an unknown or ambiguous long option asks; a link name is judged like every other operand (expansions, relative, literal prefix)."""
    ops, tdir, force, i, dd = [], None, False, 0, False
    while i < len(args):
        a = str(args[i])
        if dd or a == "-" or not a.startswith("-"):
            ops.append(a)
        elif a == "--":
            dd = True
        elif a.startswith("--"):
            name, eq, val = a.partition("=")
            full = ln_long(name)
            if full is None:
                return R("ln with %s (an option the guard does not model)" % a, "found-ln-system", "found", "ln", a)
            if full == "--force":
                force = True
            elif full == "--target-directory":
                if eq:
                    tdir = val
                elif i + 1 < len(args):
                    tdir = str(args[i + 1])
                    i += 1
            elif full == "--suffix" and not eq:
                i += 1
        else:
            for j in range(1, len(a)):
                if a[j] in "fF":  # p408s3: BSD / macOS -F is force-replace of a directory
                    force = True
                elif a[j] == "t":
                    if j == len(a) - 1 and i + 1 < len(args):
                        tdir = str(args[i + 1])
                        i += 1
                    else:
                        tdir = a[j + 1:]
                    break
                elif a[j] == "S":
                    if j == len(a) - 1:
                        i += 1
                    break
        i += 1
    d = tdir if tdir is not None else (ops[-1] if len(ops) >= 2 else None)
    if d is None and len(ops) == 1 and (unresolved_pattern(str(ops[0])) or any(c in NONLIT for c in str(ops[0]))):  # p408u: the lone operand is judged RAW before its basename is taken: a glob / brace / expansion names several words (`{/tmp/x,/etc}/passwd`, `/x/*`), ask
        return R("ln with the operand %s (a glob, brace list or expansion: the names it makes are not known)" % ops[0], "found-ln-system", "found", "ln", str(ops[0]))
    if d is None and len(ops) == 1:  # p408s4: `ln -sf /x` creates ./x in the working directory
        d = "./" + (os.path.basename(str(ops[0]).rstrip("/")) or ".")
    why = system_operand(d, lenient_rel=not force, lenient_exp=not force) if d is not None else None  # p408s3: without force the link is still a NEW file in a system tree
    if why:
        return R("ln onto %s (%s: %s)" % (d, "replaces it" if force else "creates a file in a system tree", why), "found-ln-system", "found", "ln", d)
    return None


_FIND_WRITERS = ("-fprint", "-fprint0", "-fprintf", "-fls")


def check_find_writers(args):
    """p408s: find actions that open the named file for writing and truncate it."""
    for a in args:
        if str(a) in _FIND_WRITERS:
            return R("find %s (truncates and writes the named file)" % a, "found-find-fprint", "found", "find " + str(a), "")
    return None


def check_rsync(args):
    longs, shorts = flags_of(args)
    _ops, _writes, _odd, ro, dry = copy_operands("rsync", args)
    if ro:  # p408s4: the remote side's own options run even in a dry run: asked before the dry-run exemption
        return R("rsync with -M / --remote-option (the remote side's own options are not modelled)", "found-copy-system", "found", "rsync", _odd or "")
    if _odd is not None and not ro:  # p408u: the dry-run exemption holds only when the whole option line parsed (an option not understood may be anything)
        dry = False
    if dry:  # p408s4: a real `n` flag letter or a standalone --dry-run, not an `n` that is an option value
        for w in ([] if ro else _writes):  # p408u2: a dry run still WRITES --log-file / --write-batch / --backup-dir ...: each written value gets the system-path check before the exemption holds
            rp = remote_dest_path(w)
            why = system_operand(w if rp is None else rp, remote=rp is not None)
            if why:
                return R("rsync onto %s (%s)" % (w, why), "found-copy-system", "found", "rsync", w)
        return None
    for lf in sorted(longs):
        if lf.startswith("--del") or lf in ("--remove-source-files", "--remove-sent-files"):
            return R("rsync %s (deletes files on the destination or the source)" % lf, "found-rsync-delete", "found", "rsync " + lf, tgt(args))
    return check_copy_dest("rsync", args)  # p408s: after the delete rules, so a delete ask keeps its own reason


# ---------------------------------------------------------------- cloud, orchestration, disk, database, system rules
# Written from the threat model (what the command destroys, and whether the destroyed thing comes back) and the
# vendors' own references, cited in docs/destructive-guard.md "Families added from the threat model". Judge STRUCTURE:
# the verb word in the verb's own position, never a substring of the text; a verb or a target the guard cannot read
# (a variable where the verb sits) asks, as `rm` of an unset variable does.

# Options whose NEXT word is their value: a profile or a namespace is not the service or the verb.
VALUED_LONG = {"--profile", "--region", "--project", "--subscription", "--account", "--endpoint-url", "--output",
               "--query", "--configuration", "--context", "--kube-context", "--kubeconfig", "--namespace",
               "--cluster", "--zone", "--format", "--impersonate-service-account", "--ca-bundle", "--cloud",
               "--tenant", "--resource-group", "--stack", "--cwd", "--config", "--cli-input-json"}
VALUED_SHORT = {"-n", "-o", "-p", "-g", "-s", "-c", "-f"}


def cli_words(args):
    """The command words of a cloud / orchestration CLI: positionals without the values of its global options."""
    out, i = [], 0
    while i < len(args):
        a = args[i]
        if a == "--":
            out += args[i + 1:]
            break
        if a.startswith("--"):
            i += 2 if (a in VALUED_LONG and "=" not in a) else 1
        elif a.startswith("-") and len(a) > 1 and not a[1].isdigit():
            i += 2 if a in VALUED_SHORT else 1
        else:
            out.append(a)
            i += 1
    return out


def verb_unreadable(prog, words, n):
    """A variable, substitution or glob in a verb position: the guard cannot tell what the CLI will do."""
    for w in words[:n]:
        if not_literal(w):
            return R("%s with a verb it cannot read (%s)" % (prog, w), "unparsed-cli-verb", "unparsed", "%s with a verb built at run time" % prog, w)
    return None


def check_cloud(prog, args):
    longs, shorts = flags_of(args)
    w = cli_words(args)
    if not w:
        return None
    if prog == "aws":
        if "--dry-run" in longs or "--dryrun" in longs:
            return None  # the CLI's own rehearsal: nothing is changed
        why = verb_unreadable(prog, w, 2)
        if why:
            return why
        # an option this table does not know may take a value and shift the service: search, never index
        for i, svc in enumerate(w[:8]):
            op = w[i + 1] if i + 1 < len(w) else ""
            if svc == "s3" and (op in ("rm", "rb") or (op == "sync" and "--delete" in longs)):
                return R("aws s3 %s (objects and buckets are gone unless the bucket is versioned)" % op, "found-aws-s3-delete", "found", "aws s3 " + op, " ".join(w[i + 2:i + 5]))
            if re.match(r"(delete|terminate|purge)-", op):
                return R("aws %s %s (deletes cloud resources)" % (svc, op), "found-aws-delete", "found", "aws %s %s" % (svc, op), " ".join(w[i + 2:i + 5]))
        return None
    if prog == "gcloud":
        why = verb_unreadable(prog, w, 3)
        if why:
            return why
        for i, x in enumerate(w[:6]):
            if x == "delete" or (x == "storage" and w[i + 1:i + 2] == ["rm"]):
                return R("gcloud %s (deletes cloud resources)" % " ".join(w[:i + 2]), "found-gcloud-delete", "found", "gcloud " + " ".join(w[:i + 2]), " ".join(w[i + 2:i + 5]))
        return None
    if prog == "gsutil":
        why = verb_unreadable(prog, w, 1)
        if why:
            return why
        for i, x in enumerate(w[:4]):
            if x in ("rm", "rb") or (x == "rsync" and "d" in shorts and "n" not in shorts):
                return R("gsutil %s (deletes objects or buckets)" % x, "found-gsutil-delete", "found", "gsutil " + x, " ".join(w[i + 1:i + 4]))
        return None
    if prog == "az":
        why = verb_unreadable(prog, w, 3)
        if why:
            return why
        for i, x in enumerate(w[:6]):
            if x in ("delete", "purge") or x.startswith("delete-"):
                return R("az %s (deletes cloud resources)" % " ".join(w[:i + 1]), "found-az-delete", "found", "az " + " ".join(w[:i + 1]), " ".join(w[i + 1:i + 4]))
    return None


def check_orchestration(prog, args):
    longs, shorts = flags_of(args)
    w = cli_words(args)
    if _verb_unlit(w, ("stack",)):
        return R("%s with a subcommand it cannot read (%s)" % (prog, " ".join(str(x) for x in w[:2])), "unparsed-verb", "unparsed", "%s subcommand built at run time" % prog, " ".join(str(x) for x in w[:2]))
    if prog == "pulumi":
        for i, x in enumerate(w[:4]):
            if x in ("destroy", "down") or (x == "stack" and w[i + 1:i + 2] in (["rm"], ["remove"])):
                return R("pulumi %s (destroys the stack's resources)" % x, "found-iac-destroy", "found", "pulumi " + x, "")
        return None
    if prog == "helm":
        for i, x in enumerate(w[:4]):
            if x in ("uninstall", "delete", "del", "un") and "--dry-run" not in longs:
                return R("helm %s (removes the release and everything it deployed)" % x, "found-helm-uninstall", "found", "helm " + x, " ".join(w[i + 1:i + 4]))
        return None
    return None


def check_kubectl_delete(prog, args):
    w = cli_words(args)
    if "delete" in w[:4]:
        return R("kubectl delete", "found-kubectl-delete", "found", prog + " delete", " ".join(w[w.index("delete") + 1:][:4]))
    return None


SCRATCH_ABS = ("/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp", "/var/folders", "/private/var/folders")


def outside_project_or_scratch(t):
    """outside_project() minus a literal path under a scratch tree: a scratch file is ordinary work."""
    return outside_project(t) and not (not any(c in t for c in "$`*?[") and ".." not in t.split("/") and
                                       any(t == s or t.startswith(s + "/") for s in SCRATCH_ABS))


def check_dd(args):
    for a in args:
        if not a.startswith("of="):
            continue
        t = a[3:]
        if t.startswith("/dev/"):
            if t not in ("/dev/null", "/dev/stdout", "/dev/stderr", "/dev/zero"):
                return R("dd to a device", "found-dd-device", "found", "dd of=/dev/...", t)
        elif outside_project_or_scratch(t):
            return R("dd of=%s (overwrites a file outside the project)" % t, "found-dd-file", "found", "dd of=<file>", t)
    return None


def check_disk(prog, args):
    longs, shorts = flags_of(args)
    pos = positionals(args)
    helpish = bool({"h", "V"} & set(shorts)) or bool({"--help", "--version"} & longs)
    if prog == "wipefs":
        erases = bool({"a", "o"} & set(shorts)) or bool({"--all", "--offset"} & longs)
        if erases and "n" not in shorts and "--no-act" not in longs:
            return R("wipefs (erases the signatures that make a filesystem or a partition table readable)", "found-wipefs", "found", "wipefs", " ".join(pos[:3]))
        return None
    if prog == "blkdiscard":
        return None if helpish else R("blkdiscard (discards every sector of the device)", "found-blkdiscard", "found", "blkdiscard", " ".join(pos[:3]))
    if prog == "fdisk":
        if "l" in shorts or "s" in shorts or "--list" in longs or helpish:
            return None
        return R("fdisk (writes a partition table)", "found-partition-write", "found", "fdisk", " ".join(pos[:3]))
    if prog == "sfdisk":
        writes = {"--delete", "--activate", "--part-label", "--part-type", "--part-uuid", "--part-attrs", "--relocate", "--move-data"} & longs or "A" in shorts
        reads = {"l", "s", "d", "J", "F", "V", "h"} & set(shorts) or {"--list", "--show-size", "--dump", "--json", "--list-free", "--verify", "--help", "--version"} & longs
        if reads and not writes:
            return None
        return R("sfdisk (writes a partition table)", "found-partition-write", "found", "sfdisk", " ".join(pos[:3]))
    if prog == "parted":
        if {"l", "h", "v"} & set(shorts) or {"--list", "--help", "--version"} & longs:
            return None
        writes = {"mklabel", "mktable", "mkpart", "mkpartfs", "rm", "resizepart", "resize", "move", "set", "name", "toggle",
                  "rescue", "cp", "disk_set", "disk_toggle"}
        if writes & set(pos) or len(pos) <= 1:  # a write command, or none named: the interactive prompt writes too
            return R("parted (writes a partition table)", "found-partition-write", "found", "parted", " ".join(pos[:4]))
        return None
    if prog in ("gdisk", "cgdisk", "cfdisk"):
        if "l" in shorts or "--list" in longs or helpish:
            return None
        return R("%s (writes a partition table)" % prog, "found-partition-write", "found", prog, " ".join(pos[:3]))
    if prog == "sgdisk":
        if set(shorts) <= set("pivEFfDOlLPVhb") and not (longs - {"--print", "--info", "--verify", "--version", "--help", "--list-types", "--backup", "--end-of-largest", "--first-in-largest", "--first-aligned-in-largest", "--largest-new"}):
            return None
        return R("sgdisk (writes a partition table)", "found-partition-write", "found", "sgdisk", " ".join(pos[:3]))
    if prog == "diskutil":
        v = pos[0] if pos else ""
        if re.match(r"(erase|zero|secureErase|partitionDisk|repartition|reformat)", v, re.I) or (v == "apfs" and re.match(r"delete", pos[1] if len(pos) > 1 else "", re.I)):
            return R("diskutil %s (erases a disk or a volume)" % v, "found-diskutil-erase", "found", "diskutil " + v, " ".join(pos[1:4]))
        return None
    if prog in ("mke2fs", "mkswap", "mkdosfs", "mkntfs", "newfs"):
        return R(prog + " (writes a new filesystem over the target)", "found-mkfs", "found", prog, " ".join(pos[:3]))
    return None


def check_db_cli(prog, args):
    pos = positionals(args)
    if prog == "dropdb":
        return R("dropdb (drops the database and everything in it)", "found-dropdb", "found", "dropdb", " ".join(pos[:3]))
    if prog == "dropuser":
        return R("dropuser (drops a database role)", "found-dropdb", "found", "dropuser", " ".join(pos[:3]))
    if prog == "mysqladmin" and any(re.fullmatch(r"drop|flush-.*|shutdown|kill", p, re.I) for p in pos):
        return R("mysqladmin %s (drops a database or stops the server)" % " ".join(pos[:2]), "found-dropdb", "found", "mysqladmin", " ".join(pos[:3]))
    return None


def db_statement_unreadable(argv):
    """`psql -c "$SQL"`: the statement the server runs is built at run time, so no rule can judge it."""
    for i, a in enumerate(argv):
        val = None
        for o in DB_STATEMENT_OPTS:
            if a == o and i + 1 < len(argv):
                val = argv[i + 1]
            elif a.startswith(o + "=") and o.startswith("--"):
                val = a.split("=", 1)[1]
            elif not o.startswith("--") and a.startswith(o) and len(a) > 2 and a[2] != "-" and i > 0:
                val = a[2:]  # `-c"DROP ..."`, `-e"..."`: the value is glued to the option
        if val is not None and re.search(r"[$`]", val):
            return R("database statement not literal (%s)" % val[:40], "unparsed-db-statement", "unparsed", "a database statement built at run time", val[:40])
    if base(argv[0]) in ("redis-cli", "valkey-cli", "keydb-cli"):  # the command words are positionals: a built one is unreadable
        skip = False
        for a in argv[1:]:
            if skip:
                skip = False
            elif a in ("-h", "-p", "-a", "-n", "-u", "-s", "-r", "-i", "-d", "-t", "--user", "--pass", "--bigkeys"):
                skip = a != "--bigkeys"
            elif not a.startswith("-") and not_literal(a):
                return R("redis command not literal (%s)" % a[:40], "unparsed-db-statement", "unparsed", "a database command built at run time", a[:40])
    return None


DELETE_TOKEN = re.compile(r"(?<![A-Za-z0-9_])DELETE(?![A-Za-z0-9_])", re.I)


def simple_delete(word):
    """A string whose every DELETE the guard can judge with confidence: no quote, no comment marker, one statement, a
    WHERE after the DELETE that is not always true. Anything else is not read (SQL quoting and comments are the
    server's grammar, not ours), so a DELETE in it asks."""
    if re.search(r"['\"`]|--|/\*|#", word):
        return False
    stmts = [x for x in word.split(";") if x.strip()]
    if len(stmts) != 1:
        return False
    m = DELETE_TOKEN.search(stmts[0])
    return bool(m) and bool(WHERE_RE.search(stmts[0][m.end():]))


def delete_unjudged(text, words):
    """The DELETE the guard cannot show is simple: any DELETE token of the whole command text (here-strings and heredocs
    included) that is not inside exactly one simple word of the command, or any DELETE-bearing word that is not simple."""
    in_text = len(DELETE_TOKEN.findall(text))
    if not in_text:
        return None
    bearing = [re.sub(r"^-[ce](?=[^-])", "", w) for w in words]
    bearing = [w for w in bearing if DELETE_TOKEN.search(w)]
    if sum(len(DELETE_TOKEN.findall(w)) for w in bearing) != in_text or not all(simple_delete(w) for w in bearing):
        return DELETE_TOKEN.search(text).group(0)
    return None


SQL_COMMENT_BLOCK = re.compile(r"/\*.*?(?:\*/|\Z)", re.S)
SQL_COMMENT_DASH = re.compile(r"--[^\n]*")
SQL_COMMENT_HASH = re.compile(r"#[^\n]*")


def sql_variants(t):
    """p408s: the text as the server reads it once its comments are gone (`DROP/**/TABLE x`, `DROP -- c` + newline + `TABLE x`, mysql `#`): a comment is whitespace, so the keywords touch. The raw text is judged too (a variant only ADDS asks)."""
    a = SQL_COMMENT_DASH.sub(" ", SQL_COMMENT_BLOCK.sub(" ", t))
    return (t, a, SQL_COMMENT_HASH.sub(" ", a), SQL_COMMENT_HASH.sub(" ", SQL_COMMENT_BLOCK.sub(" ", t)))


SQL_COMMENT_MARK = re.compile(r"/\*|--|#")
SQL_VERB_ANY = re.compile(r"\b(DROP|TRUNCATE|DELETE|ALTER)\b", re.I)


def sql_comment_verb(text, words):
    """p408s2: BLUNT. A payload with a comment marker (`/*`, `--`, `#`) AND a DROP / TRUNCATE / DELETE / ALTER word anywhere asks: stripping comments by regex is a parser the guard cannot get right (quotes, nested comments, MySQL's executable `/*! ... */`, `#`)."""
    blob = "\n".join([text] + [str(w) for w in words])
    return bool(SQL_COMMENT_MARK.search(blob) and SQL_VERB_ANY.search(blob))


def sql_destructive(text, words=()):
    """DROP / TRUNCATE / FLUSH / dropDatabase, or a DELETE FROM with no WHERE (or a WHERE that is always true)."""
    if any(SQL_RE.search(v) for v in sql_variants(text)) or any(SQL_RE.search(v) for w in words for v in sql_variants(re.sub(r"^-[ce](?=[^-])", "", w))):
        return R("destructive SQL (DROP/TRUNCATE) through a database client", "found-sql-drop", "found", "DROP / TRUNCATE through a database client")
    hit = delete_unjudged(text, words)
    if hit:
        return R("DELETE FROM with no WHERE through a database client (every row goes)", "found-sql-delete", "found", "DELETE without WHERE through a database client", hit)
    if sql_comment_verb(text, words):  # p408s2: last, so a DROP or a DELETE the other rules read keeps its own id
        return R("destructive SQL word beside a comment marker through a database client (comments are not parsed)", "found-sql-drop", "found", "DROP / TRUNCATE through a database client")
    return None


CRITICAL_UNIT = re.compile(r"(ssh|sshd|ssh@.*|sshd@.*|networking|network|networkmanager|systemd-.+|dbus|dbus-broker|dbus-daemon|"
                           r"cron|crond|cronie|rsyslog|syslog|polkit|polkitd|firewalld|ufw|nftables|iptables|docker|containerd|"
                           r"kubelet|k3s|k3s-agent|rke2-server|rke2-agent|getty|getty@.*|serial-getty@.*|tailscaled|auditd|sssd|"
                           r"gdm|gdm3|lightdm|sddm|display-manager|apparmor|chronyd|ntp|ntpd|wpa_supplicant|dhcpcd|udev|"
                           r"nscd|lvm2-.+|multipathd|.+\.target)", re.I)


_SCHEDULERS = {"at", "batch", "systemd-run", "launchctl", "schtasks"}
_LAUNCHCTL_READ = frozenset(("list", "print", "print-cache", "print-disabled", "blame", "version", "help"))


def _pn(name):
    """p408e: a program name as the rules compare it: case folded, a Windows executable suffix stripped (`AT`, `Launchctl`, `schtasks.exe`)."""
    n = str(name).casefold()
    for suf in (".exe", ".com", ".bat", ".cmd"):
        if n.endswith(suf) and len(n) > len(suf):
            return n[:-len(suf)]
    return n


def check_scheduler(prog, args):
    """p408e: DENY by default: a command that makes another command run later or elsewhere. Allowed: `at -l`, `launchctl` with a literal read-only subcommand (list print print-cache print-disabled blame version help), `schtasks /query`. batch and systemd-run never."""
    pos = positionals(args)
    a = [str(x) for x in args]
    lit = not any(getattr(x, "nonlit", False) for x in args)
    ok = False
    if prog == "at":
        ok = lit and a == ["-l"]
    elif prog == "launchctl":
        ok = bool(pos) and lit and str(pos[0]) in _LAUNCHCTL_READ
    elif prog == "schtasks":
        ok = lit and bool(a) and a[0].casefold() in ("/query", "-query")
    if ok:
        return None
    return R("%s (queues, loads or schedules a command to run later, or the guard cannot read the subcommand)" % prog, "found-scheduler", "found", prog, " ".join(str(x) for x in pos[:2]))


def _unlit(w):
    """p408k: a unit or action word that is not fully literal: an expansion, a backtick, a glob, a brace, a tilde, a leftover quote or backslash, or a word the parser marked `nonlit`."""
    return bool(getattr(w, "nonlit", False)) or not_literal(str(w))


def _verb_unlit(words, grouped):
    """p408k: the subcommand of a tool whose destructive verbs are compared as words (`docker system prune`, `terraform destroy`, `helm uninstall`): the first word, and the second after a group word, must be literal."""
    if not words:
        return False
    if _unlit(words[0]):
        return True
    return str(words[0]) in grouped and len(words) > 1 and _unlit(words[1])


_SYSTEMCTL_VALUED_LONG = frozenset(("--type", "--property", "--state", "--signal", "--kill-whom", "--kill-value", "--host", "--machine", "--root", "--image", "--output", "--lines", "--job-mode", "--check-inhibitors", "--preset-mode",
                                    "--timestamp", "--message", "--when", "--boot-loader-entry", "--boot-loader-menu", "--drop-in", "--reboot-argument", "--root-hash", "--what", "--capsule"))
_SYSTEMCTL_FLAG_LONG = frozenset(("--no-block", "--now", "--force", "--all", "--full", "--quiet", "--no-pager", "--no-ask-password", "--no-legend", "--no-reload", "--runtime", "--system", "--user", "--global", "--failed", "--plain",
                                  "--show-types", "--value", "--dry-run", "--wait", "--no-wall", "--recursive", "--reverse", "--after", "--before", "--ignore-inhibitors", "--version", "--help", "--firmware-setup", "--show-transaction",
                                  "--fail", "--no-warn", "--no-ask-password", "--read-only", "--stdin", "--mkdir", "--marked", "--with-dependencies", "--jobs"))
_SYSTEMCTL_VALUED_SHORT = "tpsHMonNP"
_SYSTEMCTL_FLAG_SHORT = "aflqrihTm"
_SYSTEMCTL_BACKSTOP_VERBS = ("stop", "disable", "mask", "kill", "isolate", "poweroff", "reboot", "halt", "kexec", "rescue", "emergency")
_SYSTEMCTL_MUTATING = ("stop", "disable", "mask", "kill", "restart", "poweroff", "reboot", "halt", "isolate", "kexec", "rescue", "emergency", "try-restart", "force-reload")


def systemctl_words(args):
    """p408p: (the words from the verb on, remote?, unknown option or None). The options BEFORE the verb are skipped by their width (`-t service`, `-H host`, `--signal 9`, `--root=/x`); an option not in either table is unknown (ask)."""
    i, remote = 0, False
    while i < len(args) and str(args[i]).startswith("-") and len(str(args[i])) > 1:
        a = str(args[i])
        if a == "--":
            i += 1
            break
        if a.startswith("--"):
            nm = a.split("=", 1)[0]
            if nm in _SYSTEMCTL_VALUED_LONG:
                remote = remote or nm in ("--host", "--machine", "--root", "--image")
                i += 1 if "=" in a else 2
            elif nm in _SYSTEMCTL_FLAG_LONG and "=" not in a:
                i += 1
            else:
                return args[i:], remote, a
        else:
            j, step = 1, 1
            while j < len(a):
                c = a[j]
                if c in _SYSTEMCTL_VALUED_SHORT:
                    remote = remote or c in "HM"
                    step = 1 if j + 1 < len(a) else 2
                    break
                if c in _SYSTEMCTL_FLAG_SHORT:
                    j += 1
                    continue
                return args[i:], remote, a
            i += step
    return args[i:], remote, None


def check_systemd(prog, args):
    why = _systemd_power(args) or _check_systemd(prog, args)
    if why is not None or prog in ("service", "rc-service") or "--user" in args or "--help" in args:
        return why
    words = [str(a) for a in args if not str(a).startswith("-")]  # p408p2: backstop independent of option parsing: a mutating verb among the words and a critical unit after it asks
    for k, w in enumerate(words):
        if w in _SYSTEMCTL_BACKSTOP_VERBS:
            for u in words[k + 1:]:
                if CRITICAL_UNIT.fullmatch(re.sub(r"\.(service|socket|timer)$", "", u)) or u.endswith(".target"):
                    return R("systemctl %s %s (a unit the machine's login, network or logging depends on)" % (w, u), "found-systemctl-critical", "found", "systemctl %s" % w, u)
    return None


def _check_systemd(prog, args):
    longs, shorts = flags_of(args)
    pos = positionals(args)
    if prog in ("service", "rc-service"):  # service UNIT ACTION
        bad = next((w for w in pos[:2] if _unlit(w)), None)  # p408k: the UNIT and the ACTION are judged only when literal (`service s$(:)sh stop` reaches here as `service s$`: one word, no action)
        if bad is not None:
            return R("%s with a unit or action it cannot read (%s)" % (prog, bad), "unparsed-unit", "unparsed", "%s of a unit or action built at run time" % prog, bad)
        if len(pos) >= 2 and pos[1] in ("stop", "disable"):
            units, verb = pos[:1], pos[1]
        else:
            return None
    else:
        if "--user" in longs or "--help" in longs:
            return None
        sw, remote, unk = systemctl_words(list(args))
        if unk is not None:
            return R("systemctl with an option it does not model before the verb (%s)" % unk, "unparsed-unit", "unparsed", "systemctl option before the verb", unk)
        pos = positionals(sw)
        if remote and pos[:1] and str(pos[0]) in _SYSTEMCTL_MUTATING:  # p408p: -H / -M / --root / --image act on ANOTHER machine or tree: the local unit list does not describe it, so any mutating verb asks
            return R("systemctl %s on another host, machine or root (%s)" % (pos[0], " ".join(str(x) for x in pos[1:3])), "found-systemctl-critical", "found", "systemctl %s (remote)" % pos[0], " ".join(str(x) for x in pos[1:3]))
        if pos and _unlit(pos[0]):
            return R("%s with an action it cannot read (%s)" % (prog, pos[0]), "unparsed-unit", "unparsed", "%s action built at run time" % prog, pos[0])
        if not pos or pos[0] not in ("stop", "disable", "mask", "kill"):
            return None
        verb, units = pos[0], pos[1:]
    for u in units:
        if not_literal(u):
            return R("%s %s of a unit it cannot read (%s)" % (prog, verb, u), "unparsed-unit", "unparsed", "%s %s of a unit built at run time" % (prog, verb), u)
        if CRITICAL_UNIT.fullmatch(re.sub(r"\.(service|socket|timer)$", "", u)) or u.endswith(".target"):
            return R("%s %s %s (a unit the machine's login, network or logging depends on)" % (prog, verb, u), "found-systemctl-critical", "found", "%s %s" % (prog, verb), u)
    return None


_INITD_CRIT_VERBS = ("stop", "restart", "force-stop", "force-reload", "force-restart", "disable", "reload")


def check_initd(units, acts):
    """p408p: invoke-rc.d UNIT ACTION and /etc/init.d/UNIT ACTION (also rc.d forms): judged like `service`, plus restart (a restart takes the unit down)."""
    for w in list(units) + list(acts):
        if _unlit(w):
            return R("init script with a unit or action it cannot read (%s)" % w, "unparsed-unit", "unparsed", "init script unit or action built at run time", str(w))
    if units and acts and str(acts[0]) in _INITD_CRIT_VERBS:
        u = str(units[0])
        if CRITICAL_UNIT.fullmatch(re.sub(r"\.(service|socket|timer)$", "", u)) or u.endswith(".target"):
            return R("%s %s (a unit the machine's login, network or logging depends on)" % (u, acts[0]), "found-systemctl-critical", "found", "init script " + str(acts[0]), u)
    return None


def _only_dq_words(p):
    """p408p2: every RAW word of the command that mentions the expansion P is exactly `"P"` (and there is one): substring counts were fooled by `""$P""` (empty quotes around an unquoted word)."""
    try:
        lex = shlex.shlex(CTX.get("cmd", "").replace("\n", " ; "), posix=False, punctuation_chars=True)
        lex.whitespace_split = True
        lex.commenters = ""
        hits = [t for t in lex if p in t]
    except ValueError:
        return False
    inner = p[2:-1] if p.startswith("${") else p[1:]
    return bool(hits) and all(t in ('"' + p + '"', '"${' + inner + '}"') for t in hits)


def check_kill(args):
    sig, pids, i, specs, extra = False, [], 0, [], 0  # p408n: signal 0 sends nothing (`kill -0 $P` only tests that the pid exists) but ONLY when it is the one and only signal spec: a later `-9` / `-s KILL` / `-TERM` still sends
    while i < len(args):
        a = args[i]
        if a in ("-l", "-L", "--list", "--table"):
            return None
        if a == "--":
            pids += args[i + 1:]
            break
        if a in ("-s", "-n", "--signal"):
            sig, i = True, i + 2
            specs.append(args[i - 1] if i - 1 < len(args) else "")
            continue
        if a.startswith("-") and len(a) > 1 and not sig:
            sig = True
            specs.append(a)
        else:
            extra += a.startswith("-") and len(a) > 1  # a second dash word before or among the operands
            pids.append(a)
        i += 1
    pids = [str(x) for x in pids]
    zero = len(specs) == 1 and specs[0] in ("-0", "0") and not extra
    zero = zero and all(not _unlit(p) or (re.fullmatch(r"\$(?:\{[A-Za-z_]\w*\}|[A-Za-z_]\w*)", p) and _only_dq_words(p)) for p in pids)  # p408p: only when every pid word is literal or ONE double-quoted expansion: an unquoted `$P` word-splits into more signal / pid words
    for p in pids:
        m = re.fullmatch(r"([+-]?)(\d+)", p)
        if m and (m.group(1) == "-" or int(m.group(2)) == 0):  # p408p: any zero-padded / signed spelling of 0 (this process group), -1 (everyone) or a negative pid (a process group)
            return R("kill of pid %s (every process, or every process of this process group)" % p, "found-kill-all", "found", "kill " + p, "")
        if m and m.group(1) != "-" and int(m.group(2)) == 1 and not zero:  # p408t: pid 1 (init / systemd): signalling it can take the machine down (signal 0 only tests it)
            return R("kill of pid 1 (init: the whole machine)", "found-kill-all", "found", "kill 1", "")
        if _unlit(p) and not zero and not re.fullmatch(r"\"?\$!\"?|%(?:\d+|[+-])", str(p)):  # p408m: a pid word that is not literal can expand to -1 (every process the user owns); `$!` (a child's positive pid) and job specs (%1 %+ %-) cannot
            return R("kill of a pid it cannot read (%s; it can expand to -1, every process the user owns)" % p, "unparsed-pid", "unparsed", "kill of a pid built at run time", str(p))
    return None


_SIGNAL_OPT = re.compile(r"-(?:\d+|SIG\w+|[A-Z]{2,}\d*)")


_PKILL_SEL_LONG = frozenset(("--euid", "--uid", "--user", "--group", "--pgroup", "--parent", "--session", "--terminal", "--inverse", "--ns", "--nslist", "--cgroup"))
_KILLALL_SEL_LONG = frozenset(("--user", "--process-group"))
_PKILL_SEL_SHORT = r"[GgPsUutTv]"  # p408p: -v is the inverse match (everything BUT the pattern); a signal name (-USR1) is skipped before this is applied


def check_pkill(prog, args):
    """p408m: pkill / killall. A literal name pattern is the normal use (stop what I started, by name) and stays silent. Asks: any option selecting by USER (-u / -U / --euid / --uid / --user, any value: `pkill -u $U` with no pattern signals everything that user owns), and a name pattern that is not literal (`pkill $N` with N=`.` matches every process)."""
    regex = False
    for a in (str(x) for x in args):
        if a == "--":
            break
        if prog == "killall" and (a == "--regexp" or (a.startswith("-") and not a.startswith("--") and "r" in a and not _SIGNAL_OPT.fullmatch(a))):
            regex = True
        sel = _PKILL_SEL_LONG if prog == "pkill" else _KILLALL_SEL_LONG
        # p408n: pkill selects by group / pgroup / parent / session / terminal / user (-G -g -P -s -t -U -u); killall by user / process group (-u -g). Any value: with no pattern they signal the whole selection.
        by_user = (len(a.split("=", 1)[0]) >= 3 and any(x.startswith(a.split("=", 1)[0]) for x in sel)) if a.startswith("--") else (a.startswith("-") and len(a) > 1 and not _SIGNAL_OPT.fullmatch(a) and re.search(_PKILL_SEL_SHORT if prog == "pkill" else r"[uUg]", a) is not None)
        if by_user:
            return R("%s by user, group, parent, session or terminal (%s: signals everything that selection owns)" % (prog, a), "found-kill-all", "found", prog + " -u", "")
    for a in positionals(args):
        if _unlit(a):
            return R("%s of a pattern it cannot read (%s; it can match every process)" % (prog, a), "unparsed-pid", "unparsed", "%s pattern built at run time" % prog, str(a))
        if (prog == "pkill" or regex) and (str(a) == "" or re.search(r"[*?+|(){}\[\]^\\.]", str(a))):  # p408p: ANY regex metacharacter asks (`$` was asked above as a non-literal word; `.?`, `a*`, `x|.`, `(.)`, `.{0}` all match every name); only an all-literal pattern allows
            return R("%s with a regular-expression pattern (%r: it can match every process)" % (prog, a), "found-kill-all", "found", prog + " regex pattern", str(a))
    return None


def check_system(prog, args):
    longs, shorts = flags_of(args)
    pos = positionals(args)
    if prog in ("systemctl", "service", "rc-service"):
        return check_systemd(prog, args)
    prog = "groupdel" if prog == "delgroup" else prog  # p408p: Debian spelling
    if prog in ("userdel", "deluser", "groupdel") and any(_unlit(w) for w in pos):  # p408l: the account or group to remove is not literal
        return R("%s of a name it cannot read (%s)" % (prog, next(str(w) for w in pos if _unlit(w))), "unparsed-account", "unparsed", "%s of a name built at run time" % prog, next(str(w) for w in pos if _unlit(w)))
    if prog in ("sc", "net", "net1"):  # p408l: Windows service control: `sc stop|delete|config|failure|create SVC`, `net stop SVC` (query / qc / start are reads or starts)
        sp = pos[1:] if pos[:1] and str(pos[0]).startswith("\\\\") else pos  # `sc \\host stop svc`
        v = str(sp[0]).lower() if sp else ""
        if sp and _unlit(sp[0]):
            return R("%s with an action it cannot read (%s)" % (prog, sp[0]), "unparsed-unit", "unparsed", "%s action built at run time" % prog, str(sp[0]))
        if (prog == "sc" and v in ("stop", "delete", "config", "failure", "create")) or (prog != "sc" and v == "stop"):
            return R("%s %s (stops, removes or reconfigures a Windows service)" % (prog, v), "found-sc-service", "found", "%s %s" % (prog, v), " ".join(str(x) for x in sp[1:2]))
        if prog != "sc":  # p408m / p408n: `net user|localgroup|group|share|use ... /delete`, `net user NAME /active:no`, `net user NAME *` or a password that is not literal
            low = [re.sub(r"\.exe$", "", str(x).lower()) for x in sp]
            low = ["/delete" if re.fullmatch(r"/d(e(l(e(t(e)?)?)?)?)?", x) else x for x in low]  # p408n: Windows net takes any unambiguous prefix of /delete
            if any(x in ("/delete", "/del") for x in low):
                return R("%s %s ... /delete (removes an account, group, share or mapping)" % (prog, v), "found-net-delete", "found", "%s /delete" % prog, " ".join(str(x) for x in sp[:3]))
            if v == "user" and len(sp) >= 2 and any(re.fullmatch(r"/ac(t(i(v(e)?)?)?)?:(no?)", x) for x in low):
                return R("%s user /active:no (disables an account)" % prog, "found-net-delete", "found", "%s user /active:no" % prog, str(sp[1]))
            if v == "user" and len(sp) >= 3 and (str(sp[2]) == "*" or _unlit(sp[2])):
                return R("%s user NAME with a password it cannot read (%s)" % (prog, sp[2]), "found-net-delete", "found", "%s user password" % prog, str(sp[1]))
    if prog in ("killall5", "skill", "snice") and (args or prog == "killall5"):  # p408p: killall5 signals every process outside its session; skill / snice take a user, tty, command or pid selector (`skill nginx` may name a USER): any use asks
        return R("%s (signals every process of a user, terminal or session)" % prog, "found-kill-all", "found", prog, " ".join(str(x) for x in args[:2]))
    if prog == "invoke-rc.d":
        return check_initd(pos[:1], pos[1:2])
    if prog == "format":  # p408p: Windows format X: (erases the volume)
        return R("format (erases a volume)", "found-win-destroy", "found", "format", " ".join(str(x) for x in args[:2]))
    if prog == "diskpart":
        return R("diskpart (partitions and wipes disks)", "found-win-destroy", "found", "diskpart", "")
    if prog == "vssadmin" and any(str(x).lower() in ("delete", "resize") for x in args[:1]):
        return R("vssadmin %s (removes the shadow copies)" % args[0], "found-win-destroy", "found", "vssadmin delete", " ".join(str(x) for x in args[1:3]))
    if prog == "reg" and any(str(x).lower() in ("delete", "import", "restore", "load") for x in args[:1]):
        return R("reg %s (changes the registry)" % args[0], "found-win-destroy", "found", "reg " + str(args[0]).lower(), " ".join(str(x) for x in args[1:3]))
    if prog in ("del", "erase", "rd"):  # p408p: Windows del / erase / rd: literal RELATIVE names with no switch (`del a.txt`) allow; any switch (/f /s /q), wildcard, drive, absolute or parent path asks
        bad = next((x for x in args if _unlit(x) or re.match(r"[/\\]|\.\.|[A-Za-z]:", str(x)) or "\\" in str(x) or "/" in str(x)), None)
        if bad is not None or not args:
            return R("%s of %s (a switch, wildcard, drive or path outside the working directory)" % (prog, bad), "found-win-destroy", "found", prog, str(bad or ""))
    if prog == "userdel" and ("r" in shorts or "f" in shorts or {"--remove", "--force"} & longs):
        return R("userdel -r (deletes the account's home directory and mail)", "found-userdel", "found", "userdel -r", " ".join(pos[:2]))
    if prog == "deluser" and {"--remove-home", "--remove-all-files"} & longs:
        return R("deluser removing the user's files", "found-userdel", "found", "deluser --remove-home", " ".join(pos[:2]))
    if prog == "crontab" and "r" in shorts and "i" not in shorts:
        return R("crontab -r (removes the whole crontab without asking)", "found-crontab-r", "found", "crontab -r", "")
    if prog == "crontab" and not _crontab_lists([str(a) for a in args]) and not (shorts == "ir" and not pos and not longs):
        return R("crontab that is not a plain listing (a file or stdin replaces the whole crontab, -e edits it, either installs commands that run later)", "found-crontab-install", "found", "crontab (not -l)", " ".join(pos[:2]))
    if prog.startswith(("iptables", "ip6tables")) and ("F" in shorts or "X" in shorts or {"--flush", "--delete-chain"} & longs):
        return R("%s -F (flushes the firewall rules)" % prog, "found-iptables-flush", "found", prog + " -F", "")
    if prog == "nft" and pos[:1] == ["flush"]:
        return R("nft flush (removes firewall rules)", "found-iptables-flush", "found", "nft flush", " ".join(pos[1:3]))
    if prog == "ufw" and pos[:1] in (["reset"], ["disable"]):
        return R("ufw %s (removes the firewall)" % pos[0], "found-iptables-flush", "found", "ufw " + pos[0], "")
    if prog == "kill":
        return check_kill(args)
    if prog in ("pkill", "killall"):
        return check_pkill(prog, args)
    if prog == "mv":
        return check_mv(args)
    return None


def mv_operand_reason(t):
    e = expand_home(t)
    if e.startswith("/") and not any(c in e for c in "$`*?["):
        n = norm(e)
        if n == "/":
            return "the root directory"
        if any(n == s or n.startswith(s + "/") for s in SCRATCH_TREES + SCRATCH_ABS):
            return None
        for sysdir in SYSTEM_TREES:
            if n == sysdir or n.startswith(sysdir + "/"):
                return "%s: a system tree (%s)" % (n, sysdir)
        if n == home_dir():
            return "the home directory"
        if SYSTEM_TOP.match(n):
            return "%s, a top-level directory" % n
        return None
    if re.match(r"/(\$|`|\*|\?|\[)", e):
        return "a path under / built at run time"
    return None


def check_mv(args):
    for t in positionals(args):
        if unresolved_pattern(t):
            return pattern_reason("mv", t)
        why = mv_operand_reason(t)
        if why:
            return R("mv of or onto %s (%s)" % (t, why), "found-mv-system", "found", "mv", t)
    return None


def check_git_refs(sub, rest, longs, shorts, pos):
    if sub == "tag" and ("f" in shorts or "--force" in longs):
        return R("git tag --force (moves an existing tag to another commit)", "found-git-tag-force", "found", "git tag -f", tgt(rest))
    if sub == "branch" and ("f" in shorts or "--force" in longs or "M" in shorts or "C" in shorts):
        return R("git branch --force (moves or overwrites a branch pointer)", "found-git-branch-force", "found", "git branch -f", tgt(rest))
    return None


_SELF_FOLDING = _SCHEDULERS | {"crontab"}  # p408h: these two names fold case / .exe inside their own lookups (_pn), so the folded second pass skips them


def check_program(argv, cwd, via_xargs, assigned):
    why = _check_program_once(argv, cwd, via_xargs, assigned)
    if why or not argv:
        return why
    nb = base(argv[0])
    if nb != raw_base(argv[0]) and nb not in _SELF_FOLDING:  # p408h: a head spelled `RM` / `Git.EXE` is the program it names (case-insensitive file systems, Windows hosts): judged a second time folded
        return _check_program_once([nb] + list(argv[1:]), cwd, via_xargs, assigned)
    return None


def _check_program_once(argv, cwd, via_xargs, assigned):
    why = check_program_base(argv, cwd, via_xargs, assigned)
    if why or not argv:
        return why
    CTX["argv0"] = argv[0]
    return check_extra(raw_base(argv[0]), argv[1:], cwd, assigned)


def check_program_base(argv, cwd, via_xargs, assigned):
    if not argv:
        return None
    prog, args = raw_base(argv[0]), argv[1:]
    if prog == "rm":
        return check_rm(args, via_xargs, assigned, cwd)
    if prog == "git":
        return check_git(args, cwd, via_xargs)
    if prog in P408T_TOOLS:
        return check_p408t(prog, args)
    if "/init.d/" in str(argv[0]) or "/rc.d/" in str(argv[0]):  # p408p: /etc/init.d/NAME ACTION, /etc/rc.d/NAME ACTION, /usr/local/etc/rc.d/NAME ACTION
        return check_initd([prog], args[:1])
    if prog in ("docker", "podman", "nerdctl"):
        return check_docker(args, via_xargs)
    if prog == "docker-compose":
        return check_docker(["compose"] + args, via_xargs)
    if prog == "kubectl" or prog == "oc":
        if "delete" in positionals(args)[:2]:
            return R("kubectl delete", "found-kubectl-delete", "found", prog + " delete", " ".join(positionals(args)[1:5]))
        return check_kubectl_delete(prog, args)
    if prog in ("terraform", "tofu", "terragrunt"):
        p = positionals(args)
        if _verb_unlit(p, ("run-all",)):
            return R("%s with a subcommand it cannot read (%s)" % (prog, " ".join(str(x) for x in p[:2])), "unparsed-verb", "unparsed", "%s subcommand built at run time" % prog, " ".join(str(x) for x in p[:2]))
        if p[:1] == ["destroy"] or "-destroy" in args or "--destroy" in args or p[:2] == ["run-all", "destroy"]:
            return R("%s destroy" % prog, "found-iac-destroy", "found", prog + " destroy", "")
        return None
    if prog == "find":
        return check_find_writers(args)
    if prog == "ln":
        return check_ln(args)
    if prog == "scp":
        return check_copy_dest("scp", args)
    if prog == "chmod":
        return check_chmod(args)
    if prog in ("chown", "chgrp"):
        return check_chown(prog, args, via_xargs)
    if prog == "rsync":
        return check_rsync(args)
    if prog == "shred":
        for t in positionals(args):
            if unresolved_pattern(t):
                return pattern_reason("shred", t)
        return R("shred (overwrites the file so it cannot be recovered)", "found-shred", "found", "shred", tgt(args))
    if prog == "truncate":
        return check_truncate(args, via_xargs)
    if prog.startswith("mkfs"):
        return R("mkfs", "found-mkfs", "found", prog, tgt(args))
    if prog == "dd":
        return check_dd(args)
    if prog in CLOUD_CLIS:
        return check_cloud(prog, args)
    if prog in ("pulumi", "helm"):
        return check_orchestration(prog, args)
    if prog in DISK_TOOLS:
        return check_disk(prog, args)
    if prog in DB_CLI_DROPS:
        return check_db_cli(prog, args)
    if prog in SYSTEM_TOOLS:
        return check_system(prog, args)
    if _pn(prog) == "crontab":
        return check_system("crontab", args)
    if _pn(prog) in _SCHEDULERS:
        return check_scheduler(_pn(prog), args)
    return None


# ---------------------------------------------------------------- p370 rules: packages, file overwrite, volumes, k8s, git
# Every rule below judges the PARSED words of one segment (never the raw text), and asks on a target it cannot read.
# A dry-run flag exempts only when it is a token of the SAME command. See docs/destructive-guard.md, "p370 rules".
CRED_DIRS = {".ssh", ".gnupg", ".aws"}
RC_FILES = {".bashrc", ".bash_profile", ".bash_login", ".profile", ".zshrc", ".zprofile", ".zshenv", ".zlogin", ".bash_logout"}
ENV_TEMPLATE = (".example", ".sample", ".template", ".dist")
SYSTEM_FIRST = {"etc", "usr", "bin", "sbin", "lib", "lib32", "lib64", "boot", "var", "opt", "System", "Library", "private"}
SAFE_DEVICES = {"/dev/null", "/dev/zero", "/dev/stdout", "/dev/stderr", "/dev/stdin", "/dev/tty"}
INSTALL_TREES = ("/usr/bin", "/usr/sbin", "/usr/lib", "/bin", "/sbin", "/etc", "/boot", "/lib", "/lib32", "/lib64")
NONLIT = set("$`*?[{")


def nonlit(t):
    return any(c in t for c in NONLIT) or (t.startswith("~") and t != "~" and not t.startswith("~/"))


def cred_name(t):
    comps = [c for c in t.split("/") if c]
    if not comps:
        return False
    if any(c in CRED_DIRS for c in comps):
        return True
    b = comps[-1]
    return b in RC_FILES or b == ".env" or (b.startswith(".env.") and not b.endswith(ENV_TEMPLATE))


_KERNEL_BASENAMES = frozenset("""sysrq-trigger sysrq panic panic_on_oops drop_caches core_pattern modprobe hostname domainname ip_forward shmmax randomize_va_space
overcommit_memory swappiness nr_hugepages printk dmesg_restrict kptr_restrict state mem_sleep disk wakeup_count pm_trace ptrace_scope modules_disabled
perf_event_paranoid unprivileged_userns_clone max_map_count min_free_kbytes sched_rt_runtime_us""".split())


BARE_VAR = re.compile(r"\$(?:\{[A-Za-z_]\w*\}|[A-Za-z_]\w*)")
_KERNEL_ROOTS = ("/proc/", "/sys/power/", "/sys/kernel/")
_KERNEL_COMPS = frozenset("proc sys power kernel fs vm net dev sysrq-trigger".split())


def _cwd_in_kernel_tree(cwd):
    n = norm(cwd)
    return n in ("/proc", "/sys") or n.startswith(("/proc/", "/sys/"))
_KERNEL_REL = re.compile(r"/(?:proc/(?:sysrq-trigger|sys)|sys/(?:power|kernel))(?:/|$)")


def _could_be_kernel_abs(p):
    """p408t3: an absolute LITERAL PREFIX of a target built at run time: could the full path land in /proc, /sys/power or /sys/kernel?"""
    n = norm(p) if p else p
    if p.endswith("/") and not n.endswith("/"):
        n += "/"
    return any(n.startswith(r) or r.startswith(n) or (n + "/").startswith(r) for r in _KERNEL_ROOTS)


def _safe_base(d):
    """p408t6: a directory a run-time `>>` target may hang off: not `/`, not inside /proc or /sys, not under a system tree."""
    n = norm(d)
    return n != "/" and not _cwd_in_kernel_tree(n) and not any(n == t or n.startswith(t + "/") for t in SYSTEM_TREES)


def _runtime_append_asks(e):
    """p408t6: ONE blunt allowlist for a `>>` target built at run time (`e`, home already expanded). It passes only as (b) exactly one bare variable (`$X`, `${X}`), or
    (c) a known-safe literal prefix (`./`, a relative path when the working directory is known and `_safe_base`, an absolute path that is `_safe_base` and not `/dev`, `/proc`,
    `/sys`), or none at all (`$LOG_DIR/out.log`), followed by components that are each fully literal (no `..`, no glob, no tilde) or ONE plain `$NAME` / `${NAME}`, the last
    one included, where no component after a variable is a kernel name. Any tilde form, glob, `${..}` operator, substitution, backtick, brace list, or component that mixes
    literal and expansion asks."""
    cwd = CTX.get("cwd")
    absolute = e.startswith("/")
    if not cwd and (CTX.get("kcd") or CTX.get("kcd_any")) and not absolute:  # after a cd the guard cannot read: a relative or expansion-led target asks
        return True
    comps = e.split("/")
    if runtime_assigned_why(comps):  # p408v: the same rule as the operands
        return True
    if sum(1 for c in comps if BARE_VAR.fullmatch(c)) > 1:  # p408v: a second variable component (`$D/$E/x`, `/tmp/$D/$E`) may be anything: ask, as the operands do (the glob / expansion rules are the loop below)
        return True
    if cwd and BARE_VAR.fullmatch(comps[0]) and _cwd_in_kernel_tree(cwd):  # a known cwd inside /proc or /sys: an expansion-led target is a kernel file whatever it expands to
        return True
    if BARE_VAR.fullmatch(e):
        return False
    lit = lambda c: not any(ch in c for ch in "$`*?[{~") and c != ".."
    k = next((i for i, c in enumerate(comps) if not lit(c)), len(comps))
    pre = comps[:k]  # the fully literal leading components
    if k:
        prefix = "/".join(pre) + "/"
        if absolute:
            if k == 1 or pre[1] in _KERNEL_COMPS or not _safe_base(prefix):
                return True
        elif any(c in _KERNEL_COMPS for c in pre) or not (pre[0] == "." and not cwd or cwd and _safe_base(cwd) and _safe_base(os.path.join(cwd, prefix))):
            return True
    seen_var = False
    for c in comps[k:]:
        if BARE_VAR.fullmatch(c):
            seen_var = True
        elif not lit(c) or c == "":
            return True
        if seen_var and (c in _KERNEL_COMPS or c in _KERNEL_BASENAMES):
            return True
    return False


def _kernel_target(t, runtime=False):
    """p408t2/p408t3: is the redirect / write target `t` a kernel control file? An absolute path is matched as is; a relative one is resolved against the known
    working directory; with the directory unknown (after a `cd`) it is judged by its basename, by `proc/sys` / `sys/power` / `sys/kernel` components, and by
    a preceding `cd` that may have landed in / /proc /sys (CTX kcd, from the parsed cd words). A target built at run time is judged by its literal
    prefix: it asks when that prefix could resolve into a kernel tree."""
    e = expand_home(t)
    if nonlit(e):
        if not runtime:  # the other write targets: a target built at run time is asked about by its own rule (protected_reason's last line)
            return False
        return _runtime_append_asks(e)
    n = norm(e)
    if n.startswith("/"):
        return bool(KERNEL_CTL.fullmatch(n))
    cwd = CTX.get("cwd")
    if cwd:
        return bool(KERNEL_CTL.fullmatch(norm(os.path.join(cwd, n))))
    if _KERNEL_REL.search("/" + n):  # p408t3: `proc/sys/...`, `sys/power/...`: the components say it whatever the directory is
        return True
    return bool(CTX.get("kcd")) or os.path.basename(n) in _KERNEL_BASENAMES


def _append_after_unreadable_cd(t):
    """p408t3: `>> FILE` with a relative FILE after a cd / pushd / popd that may have landed in / /proc /sys or that the guard cannot read (CTX kcd_any):
    the shell may be in a kernel tree, and the basename list is not the whole of /proc/sys. The other write targets keep the narrower rule."""
    return bool(CTX.get("kcd_any")) and not CTX.get("cwd") and not nonlit(expand_home(t)) and not expand_home(t).startswith("/")


def _cd_words_risky(prog, args):
    """p408t3: may this cd / pushd / popd leave the shell in / /proc /sys (or anywhere the guard cannot name)? Judged from the PARSED words (after
    substitution and norm), not the raw text: 2 = an absolute target that normalises into /proc or /sys, 1 = a target built at run time, a relative
    one, `-`, a missing one (popd, a bare pushd), or `/`; 0 = a literal absolute target elsewhere."""
    words, done = [], False
    for a in (str(x) for x in args):
        if not done and a == "--":
            done = True
        elif not done and a.startswith("-") and a != "-":
            continue
        else:
            words.append(a)
    if not words:
        return 0 if prog == "cd" else 1
    e = expand_home(words[0])
    if nonlit(e) or not e.startswith("/"):
        return 1
    n = norm(e)
    if n in ("/proc", "/sys") or n.startswith(("/proc/", "/sys/")):
        return 2
    return 1 if n == "/" else 0


def protected_reason(t, trees=None):
    """Why writing over `t` needs a human, or None: a system tree, a credential or shell-startup file, a device,
    or a target the guard cannot read (a bare variable, a substitution, a glob). `$VAR/literal/tail` is read by
    its tail: a tail that names a system tree, a credential, or climbs with `..` is not."""
    if _kernel_target(t):  # p408t: /proc/sysrq-trigger, /proc/sys/*, /sys/power/*: a write is a kernel command
        return "a kernel control file (%s)" % t
    if t.startswith("/dev/"):
        if t in SAFE_DEVICES or t.startswith(("/dev/fd/", "/dev/pts/")):
            return None
        return "a device (%s)" % t
    e = expand_home(t)
    if not nonlit(e):
        n = norm(e)
        j = n
        if not n.startswith("/"):
            cwd = CTX.get("cwd")
            if not cwd:  # a relative path with the working directory unknown (after a cd): cannot be judged
                return "a relative path (%s) with the working directory unknown" % t
            j = norm(os.path.join(cwd, n))
        if j.startswith("/"):
            if any(j == s or j.startswith(s + "/") for s in SCRATCH_TREES + SCRATCH_ABS):
                if n.startswith("/"):
                    return None
            else:
                for s in (trees or SYSTEM_TREES):
                    if j == s or j.startswith(s + "/"):
                        return "%s is under a system tree (%s)" % (j, s)
        if trees is None and cred_name(n):
            cwd = CTX.get("cwd")
            if not n.startswith("/") and cwd and not os.path.exists(os.path.join(cwd, n)):
                return None  # a relative credential name that does not exist yet is created, not overwritten
            return "%s is a credential or shell-startup file" % n
        return None
    if VAR_PATH.fullmatch(e) and ".." not in e.split("/"):
        tail = e.split("/")[1:]
        if tail[0] in SYSTEM_FIRST and trees is None:
            return "%s ends in a system tree" % e
        if trees is None and cred_name("/".join(tail)):
            return "%s ends in a credential or shell-startup file" % e
        return None
    return "a target built at run time (%s)" % t


def seg_has_sudo():
    return bool(CTX.get("sudo"))


CP_LONGS = frozenset("""--no-clobber --interactive --force --backup --suffix --update --verbose --recursive --archive --link
--symbolic-link --preserve --no-preserve --parents --dereference --no-dereference --remove-destination
--no-target-directory --strip-trailing-slashes --one-file-system --copy-contents --attributes-only --reflink --sparse
--context --debug --help --version --directory --compare --mode --owner --group --strip --strip-program
--preserve-timestamps --target-directory --keep-directory-symlink --exchange --noreplace""".split())


CP_SHORT = {"cp": ("abdfHiLlnPpRrsTuvxZz", "St"), "mv": ("abdfHiLlnPpRrsTuvxZz", "St"),
            "install": ("bCcdDpsTvZ", "Smogt")}
CP_LONG_VALUE = frozenset(("--suffix", "--mode", "--owner", "--group", "--strip-program", "--no-preserve", "--sparse"))  # getopt required_argument: `--no-preserve -n` consumes `-n`


def cp_walk(prog, args):
    """Walk the operands of cp / mv / install the way getopt does: a short cluster is read letter by letter,
    a value-taking letter (cp / mv: S t; install: S m o g t) swallows the rest of the cluster or the next
    word, so its value is never read as an option letter or as an operand. Returns (target, pos, odd, opts):
    `target` the -t / --target-directory value, `pos` the operands, `odd` the first option the guard does not
    model (an unknown letter, a digit option, an unknown long): the caller asks. `opts` is the ordered list of
    option letters / long names that really are options."""
    plain, valued = CP_SHORT[prog]
    odd, target, pos, opts = None, None, [], []
    i = 0
    while i < len(args):
        a = args[i]
        i += 1
        if a == "--":
            pos.extend(args[i:])
            break
        if a.startswith("--"):
            name, eq, val = a.partition("=")
            if len(name) >= 3 and "--target-directory".startswith(name):
                if eq:
                    target = val
                elif i < len(args):
                    target = args[i]
                    i += 1
                opts.append("t")
            elif name in CP_LONGS:
                opts.append(name)
                if name in CP_LONG_VALUE and not eq and i < len(args):
                    i += 1
            elif odd is None:
                odd = a
        elif a.startswith("-") and len(a) > 1:
            j = 1
            while j < len(a):
                c = a[j]
                j += 1
                if c in valued:
                    opts.append(c)
                    val = a[j:]
                    if not val and i < len(args):
                        val = args[i]
                        i += 1
                    if c == "t":
                        target = val
                    break
                if c in plain:
                    opts.append(c)
                elif odd is None:
                    odd = a
        else:
            pos.append(a)
    return target, pos, odd, opts


def dest_of(args, prog="cp"):
    """(destination, odd) for cp / mv / install: the -t / --target-directory value (GNU takes any unambiguous
    abbreviation: `--target-dir=/etc`, `--targ /etc`), else the last operand. `odd` names an option the guard
    does not model (see cp_walk): the caller asks."""
    target, pos, odd, _ = cp_walk(prog, args)
    if target is not None:
        return target, odd
    return (pos[-1] if pos else None), odd


def clobber_exempt(args, prog="mv"):
    """mv is exempt only when the LAST of -f / -i / -n is -n / --no-clobber (GNU: the
    last one wins; `-i` is answered by `yes |` or a non-tty, so it never exempts). Only real option letters
    count (cp_walk): a letter inside a value-taking option's value is not one, and a command with a
    value-taking option letter (S, t) in it is never exempt."""
    _, _, odd, opts = cp_walk(prog, args)
    if odd or "S" in opts or "t" in opts:
        return False
    last = None
    for o in opts:
        if o in ("f", "--force"):
            last = "f"
        elif o in ("i", "--interactive"):
            last = "i"
        elif o in ("n", "--no-clobber"):
            last = "n"
    return last == "n"


def clobber_last(opts):
    """The LAST of -f / -i / -n among real option letters (GNU: the last one wins): "f", "i", "n" or None."""
    last = None
    for o in opts:
        if o in ("f", "--force"):
            last = "f"
        elif o in ("i", "--interactive"):
            last = "i"
        elif o in ("n", "--no-clobber"):
            last = "n"
    return last


def cp_exempt(args):
    """cp -n / -i when it is the LAST of -f / -i / -n (mv's rule: `cp -i -f x ~/.bashrc` overwrites), a real option
    letter, and the command has no value-taking letter (S, t) and nothing unmodelled. A bare -i still exempts: the
    labelled-allow rows `cp -i a /etc/hosts` and `yes | cp -i a /etc/hosts` are the owner's to relabel."""
    _, _, odd, opts = cp_walk("cp", args)
    if odd or "S" in opts or "t" in opts:
        return False
    return bool({"n", "i"} & {clobber_last(opts)})


def check_pkg(prog, args, assigned):
    longs, shorts = flags_of(args)
    pos = positionals(args)
    sudo = seg_has_sudo()
    if prog in ("apt", "apt-get", "aptitude"):
        dry = {"--simulate", "--just-print", "--dry-run", "--recon", "--no-act"} & longs or "s" in shorts
        if dry:
            return None
        for v in pos[:4]:
            if v in ("autoremove", "autopurge"):
                return R("%s %s (removes every package nothing needs any more; the list is not shown to the caller)" % (prog, v), "found-pkg-autoremove", "found", prog + " " + v, "")
            if v in ("remove", "purge"):
                return R("%s %s (removes the package and anything that depends on it%s)" % (prog, v, "; purge also deletes its configuration" if v == "purge" else ""), "found-pkg-apt-remove", "found", prog + " " + v, " ".join(pos[pos.index(v) + 1:][:3]))
        return None
    if prog == "dpkg":
        if {"--simulate", "--dry-run", "--no-act"} & longs:
            return None
        if "P" in shorts or "--purge" in longs:
            return R("dpkg --purge (removes the package and its configuration)", "found-pkg-dpkg-purge", "found", "dpkg --purge", " ".join(pos[:3]))
        if "r" in shorts or {"--remove", "--pending"} & longs:
            return R("dpkg --remove (removes the package; --force-depends / --force-remove-essential override its safety checks)", "found-pkg-dpkg-remove", "found", "dpkg --remove", " ".join(pos[:3]))
        return None
    if prog in ("yum", "dnf", "dnf5", "microdnf"):
        if "--assumeno" in longs:
            return None
        for v in pos[:4]:
            if v == "autoremove":
                return R("%s autoremove (removes every leaf package that looks unneeded)" % prog, "found-pkg-dnf-autoremove", "found", prog + " autoremove", "")
            if v in ("remove", "erase", "rm"):
                return R("%s %s (removes the package and the packages that depend on it)" % (prog, v), "found-pkg-dnf-remove", "found", prog + " " + v, " ".join(pos[pos.index(v) + 1:][:3]))
        return None
    if prog == "brew":
        if "--dry-run" in longs or "n" in shorts:
            return None
        if "autoremove" in pos[:2]:
            return R("brew autoremove (uninstalls every dependency nothing needs any more)", "found-pkg-brew-autoremove", "found", "brew autoremove", "")
        if pos[:1] in (["uninstall"], ["remove"], ["rm"]):
            return R("brew %s (uninstalls the formula or cask%s)" % (pos[0], "; --zap also deletes its app data" if "--zap" in longs else ""), "found-pkg-brew-uninstall", "found", "brew " + pos[0], " ".join(pos[1:4]))
        if pos[:1] == ["cleanup"]:
            prune = [a.split("=", 1)[1] for a in args if a.startswith("--prune=")]
            prune += [args[i + 1] for i, a in enumerate(args[:-1]) if a == "--prune"]
            if "s" in shorts or any(p in ("all", "0") or nonlit(p) for p in prune):
                return R("brew cleanup -s / --prune=all (scrubs the whole download cache and every old version)", "found-pkg-brew-cleanup", "found", "brew cleanup", " ".join(args[:3]))
        return None
    pipm = re.fullmatch(r"pip[0-9.]*", prog) or (re.fullmatch(r"(python[0-9.]*|py)", prog) and args[:2] == ["-m", "pip"])
    if pipm:
        if "uninstall" in pos[:3]:
            yes = "y" in shorts or "--yes" in longs or "PIP_YES" in assigned
            if yes:
                return R("pip uninstall -y (no prompt: it removes the package from the interpreter's whole environment)", "found-pkg-pip-uninstall", "found", "pip uninstall -y", " ".join(pos[pos.index("uninstall") + 1:][:3]))
        return None
    if prog in ("npm", "pnpm", "yarn"):
        if "--dry-run" in longs:
            return None
        un = {"uninstall", "remove", "rm", "un", "r", "unlink"}
        glob = "g" in shorts or "--global" in longs or any(a == "--location=global" for a in args)
        if prog == "yarn" and pos[:2] == ["global", "remove"]:
            glob = True
        if any(v in un for v in pos[:3]) or (prog == "yarn" and pos[:2] == ["global", "remove"]):
            if glob:
                return R("%s uninstall -g (removes a package for every project on the machine)" % prog, "found-pkg-npm-global", "found", prog + " uninstall -g", " ".join(pos[1:4]))
            if CTX.get("cwd") and os.path.normpath(CTX["cwd"]) in (home_dir(), "/"):
                return R("%s uninstall with the working directory at %s (there is no project to edit)" % (prog, CTX["cwd"]), "found-pkg-npm-nohome", "found", prog + " uninstall", " ".join(pos[1:4]))
        if "prune" in pos[:3] and glob:
            return R("%s prune -g (removes global packages)" % prog, "found-pkg-npm-prune-global", "found", prog + " prune -g", "")
        return None
    if prog == "cargo":
        if "uninstall" in pos[:2]:
            root = None
            for i, a in enumerate(args):
                if a.startswith("--root="):
                    root = a.split("=", 1)[1]
                elif a == "--root" and i + 1 < len(args):
                    root = args[i + 1]
            if root is not None:
                e = expand_home(root)
                if nonlit(e) or not (norm(e) == home_dir() or norm(e).startswith(home_dir() + "/")):
                    return R("cargo uninstall --root %s (outside the home directory)" % root, "found-pkg-cargo-root", "found", "cargo uninstall --root", root)
        return None
    if prog == "gem":
        if pos[:1] == ["uninstall"]:
            if {"a", "I"} & set(shorts) or {"--all", "--force", "--ignore-dependencies"} & longs or sudo:
                return R("gem uninstall (--all / --force / -I / sudo: removes versions or ignores dependents system-wide)", "found-pkg-gem-uninstall", "found", "gem uninstall", " ".join(pos[1:4]))
        return None
    return None


def check_files(prog, args, assigned):
    longs, shorts = flags_of(args)
    pos = positionals(args)
    if prog == "truncate":
        for t in pos:
            why = protected_reason(t)
            if why:
                return R("truncate of %s (%s)" % (t, why), "found-truncate-protected", "found", "truncate", t)
        return None
    if prog == "cp":
        d, odd = dest_of(args, "cp")
        if odd:
            return R("cp with the option %s (it may name the target directory)" % odd, "found-cp-longopt", "found", "cp", odd)
        if cp_exempt(args):
            return None
        why = protected_reason(d) if d else None
        if why:
            return R("cp onto %s (overwrites it silently: %s)" % (d, why), "found-cp-overwrite", "found", "cp", d)
        return None
    if prog == "mv":
        if any(t == "/dev/null" for t in pos):
            return R("mv to /dev/null (the data is discarded)", "found-mv-devnull", "found", "mv", "/dev/null")
        d, odd = dest_of(args, "mv")
        if odd:
            return R("mv with the option %s (it may name the target directory)" % odd, "found-mv-longopt", "found", "mv", odd)
        if clobber_exempt(args):
            return None
        why = protected_reason(d) if d else None
        if why:
            return R("mv onto %s (overwrites it silently: %s)" % (d, why), "found-mv-overwrite", "found", "mv", d)
        return None
    if prog == "install":
        _, _, iodd, iopts = cp_walk("install", args)
        if not iodd and ({"d", "C", "--directory", "--compare"} & set(iopts)) and not {"S", "m", "o", "g", "t"} & set(iopts):
            return None
        d, odd = dest_of(args, "install")
        if odd:
            return R("install with the option %s (it may name the target directory)" % odd, "found-install-longopt", "found", "install", odd)
        why = protected_reason(d, INSTALL_TREES) if d else None
        if why:
            return R("install onto %s (replaces the file there: %s)" % (d, why), "found-install-system", "found", "install", d)
        return None
    if prog == "tee":
        if "a" in shorts or "--append" in longs:
            return None
        for t in pos:
            why = protected_reason(t)
            if why:
                return R("tee onto %s (truncates it: %s)" % (t, why), "found-tee-overwrite", "found", "tee", t)
        return None
    if prog == "sed" or prog == "perl" or prog == "awk" or prog == "gawk":
        files = inplace_files(prog, args)
        for t in files or []:
            why = protected_reason(t)
            if why:
                return R("%s editing %s in place (%s)" % (prog, t, why), "found-inplace-edit", "found", prog + " -i", t)
        return None
    return None


def inplace_files(prog, args):
    """The file operands of an in-place editor (sed -i, perl -pi, awk -i inplace), or None when it is not in place."""
    inplace, script, files, i = False, False, [], 0
    while i < len(args):
        a = args[i]
        if a == "--":
            files += args[i + 1:]
            break
        if prog == "sed":
            if a == "--in-place" or a.startswith("--in-place="):
                inplace = True
            elif a in ("--expression", "--file"):
                script = True
                i += 1
            elif a.startswith(("--expression=", "--file=")):
                script = True
            elif a.startswith("--"):
                pass
            elif a.startswith("-") and len(a) > 1:
                rest = a[1:]
                for k, ch in enumerate(rest):
                    if ch == "i":
                        inplace = True
                        break
                    if ch in "ef":
                        script = True
                        if k == len(rest) - 1:
                            i += 1
                        break
                    if ch == "l" and k == len(rest) - 1:
                        i += 1
            else:
                files.append(a)
        elif prog == "perl":
            if a in ("-e", "-E"):
                script = True
                i += 1
            elif a.startswith("-") and not a.startswith("--") and len(a) > 1:
                if "i" in a[1:].split("e")[0] or re.match(r"-[0-9A-Za-z]*i", a):
                    inplace = True
                if re.match(r"-[A-Za-z0-9]*[eE]$", a):
                    script = True
                    i += 1
            elif not a.startswith("-"):
                files.append(a)
        else:  # awk / gawk
            if a in ("-i", "--include") and args[i + 1:i + 2] == ["inplace"]:
                inplace = True
                i += 1
            elif a == "-iinplace" or a == "--include=inplace":
                inplace = True
            elif a in ("-f", "--file"):
                script = True
                i += 1
            elif a in ("-v", "-F"):
                i += 1
            elif not a.startswith("-"):
                files.append(a)
        i += 1
    if not inplace:
        return None
    files = [f for f in files if f]
    if not script and files and prog in ("sed", "awk", "gawk"):
        files = files[1:]
    return files


_DIRWORD_RE = re.compile(r"(?<![\w./-])(cd|pushd|popd|chdir|chroot)(?![\w-])")
_CLEAN_CD_RE = re.compile(r"(?:^|[;\n]|&&|\|\|)[ \t]*(?:cd|pushd)[ \t]+(?:-[LPe@]+[ \t]+)*(?:--[ \t]+)?(/[A-Za-z0-9_./+@%,:=-]*)[ \t]*(?=$|[;\n&|])")
_DIROPT_RE = re.compile(r"(?<![\w-])(?:-[A-Za-z]*[CwW][^\s]*|--[\w-]*(?:dir|cwd)[\w-]*(?:=[^\s]*)?|--prefix(?:=[^\s]*)?|--work-tree(?:=[^\s]*)?|--git-dir(?:=[^\s]*)?|--chdir(?:=[^\s]*)?|-execdir)(?![\w-])")
_NESTED_SHELL_RE = re.compile(r"(?<![\w./-])(?:sh|bash|zsh|dash|ksh|fish|eval|source|exec)(?![\w-])|(?:^|[\s;&|(){}`'\"])\.(?=\s)")
_SUBSHELL_RE = re.compile(r"[(`]")


def word_changes_dir(w):
    """p408z: a PARSED word (quotes removed) that names a directory change: a cd-like word or a cwd option."""
    return bool(_DIRWORD_RE.fullmatch(w) or re.fullmatch(_DIROPT_RE, w) or w == "-execdir")


_CWD_FLAG_PROGS = ("git", "make", "gmake", "tar", "gtar", "bsdtar", "cmake", "ninja", "cpio", "rsync", "pax", "docker", "podman", "nerdctl", "npm", "pnpm", "yarn", "cargo", "go", "mvn", "gradle")


def argv_moves_cwd(prog, a):
    """p408z2: the option of a program that really names ANOTHER working directory (the set the removed _CWD_FLAG_PROGS block used, plus docker's -w / --workdir); --backup-dir, --target-dir and chmod's -w are not."""
    a = str(a)
    if re.fullmatch(r"-[A-Za-z]*C.*", a) or re.match(r"--(directory|chdir|cwd|prefix|work-tree|git-dir)(=|$)", a) or _long_dir(a):
        return True
    return prog in ("docker", "podman", "nerdctl") and (re.fullmatch(r"-[A-Za-z]*w.*", a) is not None or re.match(r"--workdir(=|$)", a) is not None)


def mark_dir_changed():
    """p408z2: ONE place for a parsed directory-changing word or option (make -C, tar -C, git -C, pnpm -C, yarn --cwd, docker -w ...): it feeds the relative `>>` rule (cdx) AND every rule that resolves a relative operand against the cwd (cwd_moved)."""
    CTX["cdx"] = CTX["cwd_moved"] = True


_PKG_FIRST = {
    "npm": frozenset(("install", "i", "ci", "add", "test", "t", "run", "uninstall", "prune", "-v", "--version")),
    "pnpm": frozenset(("install", "i", "add", "test", "t", "run", "build", "lint", "dev", "start", "typecheck", "format", "remove", "-v", "--version")),
    "yarn": frozenset(("install", "add", "test", "run", "build", "lint", "dev", "start", "typecheck", "format", "-v", "--version")),
    "bun": frozenset(("install", "i", "add", "-v", "--version")),
    "deno": frozenset(("-v", "--version", "--help")),
}  # npx / pnpx / bunx are absent: they ask always
_PKG_SCRIPTS = frozenset(("build", "test", "lint", "dev", "start", "typecheck", "format", "check", "ci", "t"))
_PKG_OPTS_OK = frozenset(("-D", "--save-dev", "-E", "--save-exact", "--frozen-lockfile", "--immutable", "--prefer-offline", "--silent", "-s", "-g", "--dry-run", "--omit", "--production"))  # -g, --dry-run, --omit, --production: the corpus near-misses of `npm uninstall` / `npm prune` (the npm -g rule judges them first)
# positional words that make a line a runner invocation (`x` / `m` are package names as later words: `pnpm remove x`)
_PKG_BAD_WORDS = frozenset(("exec", "dlx", "workspace", "workspaces", "recursive", "multi", "foreach"))
_PKG_PLAIN_RE = re.compile(r"[A-Za-z0-9_@%+=:,./^-]+")


def _pkg_allowed(prog, rest, via_xargs):
    """p408z2: may a package runner line pass unjudged? Only when: not fed by xargs; the first word is in the runner's own allowlist (bun / deno nearly nothing; npx / pnpx / bunx never); every later word starting with `-` is a listed option (name before `=`); every word is a plain literal; no positional word is exec / dlx / workspace ...; `run` has a script name (on yarn only `[a-z0-9:_-]`). bun / deno also run a script FILE (`bun x.js`: the stdin-interpreter rule owns it)."""
    if prog == "deno" and len(rest) >= 2 and rest[0] == "run" and not via_xargs and re.fullmatch(r"[\w./-]+\.[cm]?[jt]sx?", rest[1]) and all(_PKG_PLAIN_RE.fullmatch(w) and not w.startswith("-") for w in rest):
        return True  # `deno run script.ts`: a script FILE like `bun x.js`; the stdin-interpreter rule owns it
    first = _PKG_FIRST.get(prog)
    if via_xargs or first is None or not rest:
        return False
    if not (rest[0] in first or (prog in ("bun", "deno") and re.fullmatch(r"[\w./-]+\.[cm]?[jt]sx?", rest[0]) is not None)):
        return False
    if not all(_PKG_PLAIN_RE.fullmatch(w) for w in rest):
        return False
    for w in rest[1:]:
        if w.startswith("-"):
            if w.split("=", 1)[0] not in _PKG_OPTS_OK:
                return False
        elif w in _PKG_BAD_WORDS:
            return False
    pos = [w for w in rest[1:] if not w.startswith("-")]
    if rest[0] == "run":  # `run` allows only a FIXED script name and nothing else positional: `yarn run rimraf`, `npm run env rm x` execute programs
        if len(pos) != 1 or rest[1] != pos[0] or pos[0] not in _PKG_SCRIPTS:
            return False
    elif rest[0] in _PKG_SCRIPTS and pos:  # the bare-script form (`yarn build`, `npm test`): no extra positional words
        return False
    return True

_PKG_RUNNERS = frozenset(("npm", "npx", "pnpm", "pnpx", "yarn", "bun", "bunx", "deno"))
_DIR_RUN_PROGS = frozenset(("npm", "npx", "pnpm", "pnpx", "yarn", "bun", "bunx", "deno", "cargo", "go", "mvn", "gradle", "cmake", "ninja"))
_DIR_RUN_DESTRUCTIVE = frozenset(("rm", "rmdir", "unlink", "shred", "truncate", "dd", "mv", "chmod", "chown", "chgrp"))


def _long_dir(w):
    """p408z2: `--directory` or an unambiguous abbreviation of it (`--dir=/etc`, `--di /etc`): getopt_long accepts any prefix."""
    n = str(w).split("=", 1)[0]
    return len(n) >= 4 and n.startswith("--di") and "--directory".startswith(n)


def _dir_operands(prog, rest):
    """p408z2: the directory operand of every cwd option among the words (`-C DIR`, `-CDIR`, `--directory DIR`, `--dir=DIR`, docker `-w DIR`, `--workdir DIR`)."""
    out = []
    for k, w in enumerate(rest):
        if not (argv_moves_cwd(prog, w) or _long_dir(w)):
            continue
        if "=" in w and w.startswith("--"):
            out.append(w.split("=", 1)[1])
        elif re.fullmatch(r"-[A-Za-z]*[Cw]", w) or w in ("--chdir", "--cwd", "--prefix", "--workdir") or _long_dir(w):
            out.append(rest[k + 1] if k + 1 < len(rest) else "")
        else:
            m = re.fullmatch(r"-[A-Za-z]*[Cw](.+)", w)
            out.append(m.group(1) if m else "")
    return out


def _sys_or_ancestor(d):
    """p408z2: a literal absolute directory that IS, sits under, or CONTAINS a system tree (`/`, `/usr`, `/etc/ssh`): else None."""
    if not d.startswith("/") or nonlit(d):
        return None
    n = norm(d)
    why = _tree_of(n)
    if why:
        return why
    for x in SYSTEM_TREES:
        if n == "/" or x.startswith(n.rstrip("/") + "/"):
            return x
    return None


def _tar_dir_option(rest):
    """p408z2: does a tar line carry ANY directory option? `-C…`, a `C` in a dashed or dashless-first short bundle, an abbreviation (4+ characters) of `--directory`, `--cd`, `--chdir` or `--one-top-level`, with or without `=`. EVERY word is scanned (no stop at `--`; an option VALUE such as `--exclude -Cx` is a word too: the guard does not model tar, so it asks). Returns the word, else None."""
    for k, w in enumerate(rest):
        if w.startswith("--"):
            n = w.split("=", 1)[0]
            if len(n) >= 4 and any(f.startswith(n) for f in ("--directory", "--cd", "--chdir", "--one-top-level")):
                return w
        elif w.startswith("-C") or (w.startswith("-") and "C" in w[1:]) or (k == 0 and re.fullmatch(r"[A-Za-z]+", w) and "C" in w):
            return w
    return None


def dir_option_run_reason(argv, via_xargs=False):
    """p408z2: a program given a SYSTEM directory (make -C /etc, tar -C /etc, docker run -w /etc ... rm) acts on files the guard cannot see from the words alone. Asks. The directory counts as system when it is a system tree, sits under one, or CONTAINS one (`/`, `/usr`). A directory that is not a literal system path (`-C "$dir"`, `-C build`) is the ordinary use for make / docker and stays allowed. tar is blunter (`_tar_dir_option`: ANY directory option asks, whatever its operands) and `--remove-files` (any `--rem…` prefix) asks always: it deletes the SOURCE files."""
    if not argv:
        return None
    prog, rest = base(argv[0]), [str(a) for a in argv[1:]]
    if prog in ("tar", "gtar", "bsdtar"):
        if any(w.startswith("--rem") and len(w.split("=")[0]) >= 5 and "--remove-files".startswith(w.split("=")[0]) for w in rest):
            return R("%s --remove-files deletes the source files" % prog, "unparsed-dir-tar", "unparsed", "%s --remove-files" % prog, " ".join(rest[:4]))
        w = _tar_dir_option(rest)
        return R("%s with a directory option (%s): the guard does not model it" % (prog, w), "unparsed-dir-tar", "unparsed", "%s with a directory option" % prog, " ".join(rest[:4])) if w else None
    if prog in _DIR_RUN_PROGS:  # p408z2: the guard does not model a package runner. (a) ANY directory option asks, whatever the operands: `-C` in any attached form (`-C=/etc`, `-rC`), or a 3+ letter prefix of --prefix / --dir / --directory / --cwd, with or without a value. (b) The words after exec / dlx / x / -c / --call / -- (or a bare npx / pnpx / bunx command) are judged as a direct command line with the cwd UNKNOWN; none to find asks.
        for w in rest:
            n = w.split("=", 1)[0]
            if (w.startswith("-C") or (w.startswith("-") and not w.startswith("--") and "C" in w[1:])) or (w.startswith("--") and len(n) >= 5 and any(f.startswith(n) for f in ("--prefix", "--dir", "--directory", "--cwd"))):
                return R("%s with a directory option (%s): the guard does not model a package runner" % (prog, w), "unparsed-dir-runner", "unparsed", "%s with a directory option" % prog, " ".join(rest[:6]))
        if prog not in _PKG_RUNNERS:
            return None
        # p408z2 (final): a package runner is a PER-RUNNER PURE ALLOWLIST (`_pkg_allowed`), never modelled. npx / pnpx / bunx, every exec / dlx / x / workspace line and every option outside the small list ask.
        if not _pkg_allowed(prog, rest, via_xargs):
            return R("%s line outside the plain build / install / test allowlist: the guard does not model a package runner" % prog, "unparsed-dir-runner", "unparsed", "%s outside the allowlist" % prog, " ".join(rest[:6]))
        return None
    dirs = _dir_operands(prog, rest)
    if not dirs:
        return None
    sys_dir = None
    for d in dirs:
        sys_dir = sys_dir or _sys_or_ancestor(d)
    if not sys_dir:
        return None
    if prog in _MAKES:
        return R("%s runs a Makefile in %s" % (prog, sys_dir), "unparsed-dir-make", "unparsed", "%s with a directory option" % prog, " ".join(rest[:4]))
    if prog in ("docker", "podman", "nerdctl") and any(base(w) in _DIR_RUN_DESTRUCTIVE for w in rest):
        return R("%s runs a destructive program in the working directory %s" % (prog, sys_dir), "unparsed-dir-docker", "unparsed", "%s with -w / --workdir" % prog, " ".join(rest[:6]))
    return None


def dirchange_raw(command):
    """p408z: (cdx, cds_raw): may anything on the line change the directory a relative `>>` target means?
    cdx is True when the RAW text holds a cd-like word that is not a plain `cd /abs` statement, a cwd option, a nested shell payload, a subshell, a backtick or `$(`.
    cds_raw is the literal absolute operand of every plain `cd /abs` / `pushd /abs` statement (candidates for the target)."""
    clean = _CLEAN_CD_RE.findall(command)
    n_words = len(_DIRWORD_RE.findall(command))
    n_clean = len(re.findall(r"(?:^|[;\n]|&&|\|\|)[ \t]*(?:cd|pushd)(?![\w-])", command)) if clean else 0
    cdx = n_words > min(len(clean), n_clean) or bool(_DIROPT_RE.search(command) or _NESTED_SHELL_RE.search(command) or _SUBSHELL_RE.search(command))
    return cdx, [norm(c) for c in clean]


def _append_system_tree(t):
    """p408v4: the system tree a LITERAL `>>` / `&>>` target (variables already resolved) sits under, else None: appending to /etc/sudoers or /etc/hosts is as real a risk as truncating it.
    The set is the one `>` uses (SYSTEM_TREES, minus the scratch trees inside it). A target built at run time is the other rules' business."""
    e = expand_home(t)
    if nonlit(e):
        return None
    n = norm(e)
    if not n.startswith("/"):  # p408z: ONE blunt rule. Judge the target against EVERY directory it could mean: the hook's original cwd, the cwd the walk holds, and every literal absolute cd / pushd operand on the line (parsed or read from the raw text); then ask outright when the line holds ANYTHING that might change the directory (CTX["cdx"], set by dirchange_raw / the walk)
        cands = [c for c in (CTX.get("cwd0"), CTX.get("cwd")) if c] + [c for c in (CTX.get("cds") or ()) if c] + list(CTX.get("cds_raw") or ())
        for c in cands:
            why = _tree_of(norm(os.path.join(c, n)))
            if why:
                return why
        if CTX.get("cdx") or not cands:
            return "a working directory the guard cannot read"
        return None
    return _tree_of(n)


def _tree_of(n):
    if any(n == x or n.startswith(x + "/") for x in SCRATCH_TREES + SCRATCH_ABS):
        return None
    for x in SYSTEM_TREES:
        if n == x or n.startswith(x + "/"):
            return x
    return None


def _cd_operand_count(args):
    """p408v6: how many operands (words that are not options) a cd / pushd carries."""
    words, done = 0, False
    for a in (str(x) for x in args):
        if not done and a == "--":
            done = True
        elif not done and a.startswith("-") and a != "-":
            continue
        else:
            words += 1
    return words


def _cd_literal_target(args):
    """p408v5: the normalised LITERAL absolute directory a cd / pushd names, else None (relative, `-`, missing, built at run time)."""
    words, done = [], False
    for a in (str(x) for x in args):
        if not done and a == "--":
            done = True
        elif not done and a.startswith("-") and a != "-":
            continue
        else:
            words.append(a)
    if not words:
        return None
    e = expand_home(words[0])
    if nonlit(e) or not e.startswith("/"):
        return None
    return norm(e)


def check_redirects(raw_seg, assigned):
    """`> FILE`, `>| FILE`, `&> FILE`, `>& FILE` truncate FILE before the command starts. `>>`, `>/dev/null` and a
    descriptor duplication (`2>&1`) do not."""
    for k, t in enumerate(raw_seg[:-1]):  # p408t: `>>` and `&>>` too, but only onto a kernel control file
        if re.fullmatch(r"\d*>>|&>>", t) and (_kernel_target(subst(raw_seg[k + 1], assigned), True) or _append_after_unreadable_cd(subst(raw_seg[k + 1], assigned))):
            return R("redirect `%s %s` writes a kernel control file" % (t, raw_seg[k + 1]), "found-redirect-overwrite", "found", "> " + raw_seg[k + 1], raw_seg[k + 1])
        if re.match(r"(?:\d*>>|&>>)\Z", t):
            sys_tree = _append_system_tree(subst(raw_seg[k + 1], assigned))
            if sys_tree:
                return R("redirect `%s %s` appends to a file under a system tree (%s)" % (t, raw_seg[k + 1], sys_tree), "found-redirect-append-system", "found", ">> " + raw_seg[k + 1], raw_seg[k + 1])
            continue
        if re.fullmatch(r"\d*>|>\||&>|\d*>&", t) is None:
            continue
        nxt = subst(raw_seg[k + 1], assigned)
        if t.endswith("&") and t != "&>" and re.fullmatch(r"\d+-?|-", nxt):
            continue
        why = protected_reason(nxt)
        if why:
            return R("redirect `%s %s` truncates the file (%s)" % (t, nxt, why), "found-redirect-overwrite", "found", "> " + nxt, nxt)
    return None


def check_volumes(prog, args):
    longs, shorts = flags_of(args)
    pos = positionals(args)
    if prog == "zpool":
        if pos[:1] == ["destroy"] or (pos[:1] in (["labelclear"], ["export"]) and ("f" in shorts or "--force" in longs)):
            return R("zpool %s (destroys the pool or its labels; no dry run exists)" % pos[0], "found-vol-zpool", "found", "zpool " + pos[0], " ".join(pos[1:3]))
        return None
    if prog == "zfs":
        if pos[:1] == ["destroy"] and "n" not in shorts and "--dry-run" not in longs:
            return R("zfs destroy (destroys the dataset; -n shows what it would do)", "found-vol-zfs", "found", "zfs destroy", " ".join(pos[1:3]))
        return None
    if prog in ("lvremove", "vgremove", "pvremove", "pvmove", "lvreduce"):
        if "t" in shorts or "--test" in longs:
            return None
        return R("%s (removes or shrinks LVM volumes; they are gone without a backup)" % prog, "found-vol-" + prog, "found", prog, " ".join(pos[:3]))
    if prog == "mdadm":
        if {"--zero-superblock", "--create", "--stop", "--remove", "--fail", "--grow"} & longs or {"C", "S", "r", "f"} & set(shorts):
            return R("mdadm (erases RAID metadata, builds over, stops or fails members)", "found-vol-mdadm", "found", "mdadm", " ".join(pos[:3]))
        return None
    if prog == "cryptsetup":
        if {"luksErase", "erase", "luksFormat", "luksKillSlot", "luksRemoveKey", "reencrypt", "luksHeaderRestore"} & set(pos):
            return R("cryptsetup (erases keyslots or rewrites the LUKS header: the data becomes unreadable)", "found-vol-cryptsetup", "found", "cryptsetup", " ".join(pos[:3]))
        return None
    return None


VERB_FIRST = {"apt", "apt-get", "aptitude", "dpkg", "yum", "dnf", "dnf5", "microdnf", "brew", "npm", "pnpm", "yarn", "cargo", "gem",
              "zpool", "zfs", "cryptsetup", "diskutil", "nft", "mysqladmin", "ufw", "kubectl", "oc"}
PROD_WORD = re.compile(r"(?<![a-z0-9])(prod|production|prd|live|bloxroute-prod)(?![a-z0-9])", re.I)
SYSTEM_NS = re.compile(r"(kube-system|kube-public|flux-system|cert-manager|monitoring|ingress.*)", re.I)


def k8s_scope(args, assigned):
    """A production marker among the connection options of one kubectl / helm command, or a value that is built at
    run time (then the target cluster is unknown). `--context`, `--cluster`, `--kube-context`, `--kubeconfig`,
    `-n` / `--namespace` and a literal KUBECONFIG assignment are all that a text-only guard can read."""
    vals = []
    if "KUBECONFIG" in assigned:
        vals.append(assigned["KUBECONFIG"])
    for i, a in enumerate(args):
        for opt in ("--context", "--cluster", "--kube-context", "--kubeconfig", "--namespace"):
            if a == opt and i + 1 < len(args):
                vals.append(args[i + 1])
            elif a.startswith(opt + "="):
                vals.append(a.split("=", 1)[1])
        if a == "-n" and i + 1 < len(args):
            vals.append(args[i + 1])
        elif re.fullmatch(r"-n.+", a):
            vals.append(a[2:])
    for v in vals:
        if nonlit(v):
            return "a cluster or namespace built at run time (%s)" % v
        if PROD_WORD.search(v) or SYSTEM_NS.fullmatch(v):
            return "the production marker %s" % v
    return None


def k8s_dry(args):
    for a in args:
        if a.startswith("--dry-run"):
            v = a.split("=", 1)[1] if "=" in a else "client"
            if v in ("client", "server", "true"):
                return True
    return False


def check_k8s(prog, args, assigned):
    w = cli_words(args)
    if prog in ("kubectl", "oc"):
        if k8s_dry(args):
            return None
        if "drain" in w[:2]:
            return R("%s drain (evicts every pod of the node; --disable-eviction skips the disruption budgets)" % prog, "found-k8s-drain", "found", prog + " drain", " ".join(w[w.index("drain") + 1:][:2]))
        if "scale" in w[:2]:
            longs, _ = flags_of(args)
            reps = [a.split("=", 1)[1] for a in args if a.startswith("--replicas=")]
            reps += [args[i + 1] for i, a in enumerate(args[:-1]) if a == "--replicas"]
            if "--all" in longs:
                return R("%s scale --all (scales every resource of the type)" % prog, "found-k8s-scale-zero", "found", prog + " scale --all", "")
            scope = k8s_scope(args, assigned)
            if scope and any(nonlit(r) or re.fullmatch(r"0+", r) for r in reps):
                return R("%s scale --replicas=0 against %s (takes the workload offline)" % (prog, scope), "found-k8s-scale-zero", "found", prog + " scale --replicas=0", " ".join(w[w.index("scale") + 1:][:2]))
        return None
    if prog == "helm":
        if "--dry-run" in args or "rollback" not in w[:2]:
            return None
        scope = k8s_scope(args, assigned)
        if scope:
            return R("helm rollback against %s (re-runs hooks, may change CRDs and data)" % scope, "found-k8s-helm-rollback", "found", "helm rollback", " ".join(w[w.index("rollback") + 1:][:2]))
    return None


def git_globals(args):
    """(index of the subcommand, the -c key=value pairs) of a git command line."""
    i, cfg = 0, []
    while i < len(args) and args[i].startswith("-"):
        if args[i] == "-c" and i + 1 < len(args):
            cfg.append(args[i + 1])
        i += 2 if args[i] in ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path") else 1
    return i, cfg


def check_git_more(args):
    args = git_canon(args)
    i, cfg = git_globals(args)
    if i >= len(args):
        return None
    sub, rest = args[i], args[i + 1:]
    longs, shorts = flags_of(rest)
    pos = positionals(rest)
    if sub in ("gc", "reflog", "prune"):
        for c in cfg:
            k, _, v = c.partition("=")
            if k.lower() in ("gc.pruneexpire", "gc.reflogexpire", "gc.reflogexpireunreachable") and v.lower() in ("now", "all", "0") and "--dry-run" not in longs:
                return R("git -c %s (expires the objects or reflog entries that are the way back)" % c, "found-git-expire-config", "found", "git -c " + k, v)
    if sub == "rm":
        if "--cached" in longs or "--dry-run" in longs or "n" in shorts:
            return None
        if "f" in shorts or "--force" in longs:
            return R("git rm -f (removes files with uncommitted changes without the up-to-date check)", "found-git-rm-force", "found", "git rm -f", " ".join(pos[:4]))
        broad = [p for p in pos if p in (".", "*", "./") or nonlit(p)]
        if broad:
            return R("git rm on %s (a pathspec the guard cannot bound)" % broad[0], "found-git-rm-broad", "found", "git rm", broad[0])
        if "r" in shorts and (len(pos) > 3 or any("/" not in p.rstrip("/") for p in pos)):
            return R("git rm -r on a top-level directory or more than three paths", "found-git-rm-broad", "found", "git rm -r", " ".join(pos[:4]))
        return None
    if sub == "update-ref":
        if "d" in shorts or "--delete" in longs:
            return None
        if "--stdin" in longs:
            return R("git update-ref --stdin (a batch of ref updates the guard cannot read)", "found-git-update-ref-set", "found", "git update-ref --stdin", "")
        refs = [p for p in pos[:3] if p == "HEAD" or p.startswith(("refs/heads/", "refs/tags/", "refs/remotes/")) or nonlit(p)]
        if refs and len(pos) >= 2:
            return R("git update-ref %s (moves a branch, tag or remote-tracking ref, orphaning commits)" % refs[0], "found-git-update-ref-set", "found", "git update-ref", refs[0])
        return None
    if sub == "reflog" and pos[:1] == ["drop"]:
        return R("git reflog drop (erases reflog entries, the way back to earlier commits)", "found-git-reflog-drop", "found", "git reflog drop", " ".join(pos[1:4]))
    return None


def check_extra(prog, args, cwd, assigned):
    CTX["cwd"] = cwd
    if prog in VERB_FIRST or re.fullmatch(r"pip[0-9.]*", prog):
        pos = cli_words(args) if prog in ("kubectl", "oc") else positionals(args)
        if pos and not_literal(pos[0]):
            return R("%s with a verb it cannot read (%s)" % (prog, pos[0]), "unparsed-cli-verb", "unparsed", "%s with a verb built at run time" % prog, pos[0])
    if prog in ("apt", "apt-get", "aptitude", "dpkg", "yum", "dnf", "dnf5", "microdnf", "brew", "npm", "pnpm", "yarn",
                "cargo", "gem") or re.fullmatch(r"pip[0-9.]*|py|python[0-9.]*", prog):
        return check_pkg(prog, args, assigned)
    if prog in ("cp", "mv", "install", "tee", "sed", "perl", "awk", "gawk", "truncate"):
        return check_files(prog, args, assigned)
    if prog == "nft" and positionals(args)[:1] == ["delete"]:
        return R("nft delete (removes firewall tables, chains or rules)", "found-nft-delete", "found", "nft delete", " ".join(positionals(args)[1:3]))
    if prog == "pg_restore":
        longs, shorts = flags_of(args)
        if "c" in shorts or "--clean" in longs:
            return R("pg_restore --clean (drops each database object before recreating it)", "found-pg-restore-clean", "found", "pg_restore --clean", " ".join(positionals(args)[:2]))
        return None
    if prog in ("zpool", "zfs", "lvremove", "vgremove", "pvremove", "pvmove", "lvreduce", "mdadm", "cryptsetup"):
        return check_volumes(prog, args)
    if prog in ("kubectl", "oc", "helm"):
        return check_k8s(prog, args, assigned)
    if prog == "git":
        return check_git_more(args)
    if prog == "java" and any(re.match(r"bfg[\w.-]*\.jar$", base(a)) for a in args):
        return R("java -jar bfg (rewrites the history of every commit)", "found-git-rewrite-history", "found", "bfg", "")
    if prog in ("bfg", "git-filter-repo"):
        return R("%s (rewrites the history of every commit)" % prog, "found-git-rewrite-history", "found", prog, "")
    return None


# ---------------------------------------------------------------- driver

def is_arith_body(body):
    """`(...)`: the body of a `$(( ))` whose first parenthesis closes at its very last character."""
    if not (body.startswith("(") and body.endswith(")")):
        return False
    depth = 0
    for k, ch in enumerate(body):
        depth += 1 if ch == "(" else -1 if ch == ")" else 0
        if depth == 0:
            return k == len(body) - 1
    return False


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
            body = text[i + 2:j - 1] if depth == 0 else text[i + 2:]
            if UNDERSTAND_ARITH_EXPANSION and c == "$" and depth == 0 and is_arith_body(body):
                i += 3  # `$(( ))` is arithmetic: look inside it for command substitutions, not for a command
                continue
            out.append(body)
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


def TOO_COMPLEX(e):
    m = re.match(r"unknown operator '([^']*)'", str(e))
    if m:
        return R("command too complex to analyze (%s)" % e, "unparsed-operator", "unparsed", "a shell operator the guard does not model", m.group(1))
    return R("command too complex to analyze (%s)" % e, "unparsed-parenthesis", "unparsed", "unbalanced parentheses")


def comment_risk(text):
    """A reason to ask when a `#` that COULD start a comment (the start of the text, or after a blank, a separator,
    `)` or `}`; outside the plain quotes) has anything on its line but letters, digits and `. , : _ / = + @ % -`:
    shlex does not know comments, bash does, and a quote or a bracket opened there can pair with one on a later line
    and hide the lines between (`# it's` ... `# it's`, `# ((` ... `# ))`). Comment text is NEVER deleted: it stays
    in the input and is read like any other text, and a comment of plain words cannot open anything."""
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == "\\":
            i += 2
        elif c in "'\"":
            j = i + 1
            while j < n and text[j] != c:
                j += 2 if (c == '"' and text[j] == "\\") else 1
            i = j + 1
        elif c == "#" and (i == 0 or text[i - 1] in " \t\n;&|()}"):
            j = text.find("\n", i)
            if not re.fullmatch(r"[A-Za-z0-9 \t.,:_/=+@%-]*", text[i + 1:n if j < 0 else j]):
                return R("a comment holding more than words (it can open a quote or a construct the next lines close)", "unparsed-comment", "unparsed", "a # whose line holds anything but letters, digits and . , : _ / = + @ % -")
            i += 1
        else:
            i += 1
    return None


ASSIGNMENT = re.compile(r"(?:^|[\s;&|(])[A-Za-z_]\w*\+?=")
ARITH_TEST = re.compile(r"\[\[[^\n]*?\s-(?:eq|ne|lt|le|gt|ge)\s")
LET_WORD = re.compile(r"(?:^|[\s;&|(])let\s")


def arith_var_risk(text):
    """bash evaluates a variable named in `(( ))`, `let` or an arithmetic `[[ a -eq b ]]` as an expression, and
    `a[$(cmd)]` in its value runs cmd. The guard does not follow values: a command line that has ANY assignment AND any
    arithmetic context asks (so arithmetic is never read as harmless next to an assignment). A value set elsewhere
    (the environment, an earlier command) is out of scope: this is a mistake-guard, not a boundary."""
    if (("((" in text or LET_WORD.search(text) or ARITH_TEST.search(text))) and ASSIGNMENT.search(text):
        return R("an assignment on a line with arithmetic (the variable may hold a command substitution)", "unparsed-arith-var", "unparsed", "arithmetic on a line that assigns a variable")
    return None


# ---------------------------------------------------------------- raw words: what shlex cannot see
# shlex reads `rm $'-r' /` as `rm $-r /` and `g''it` as `git`, so a flag or a program name built by an expansion never
# reaches a rule. These blunt rules read the RAW words (quotes and expansions still in place) and ask on the shapes
# whose expanded form is unknowable: no refinement, the cost is measured on the real-command corpus.
SEG_BREAK = set(";&|(){}\n")
EXPANSION = re.compile(r"\$\(|\$\{|`|\$'|\$\"|''|\"\"")
PROGRAM_PREFIX = {"nice", "ionice", "nohup", "time", "exec", "command", "builtin", "coproc", "noglob", "nocorrect", "sudo", "doas",
                  "env", "stdbuf", "timeout", "setsid", "chrt", "taskset", "xargs", "then", "do", "else", "elif", "if", "while",
                  "until", "!", "eval", "caffeinate", "unbuffer"}
# p408z3h: the wrappers unwrap() strips that raw_words() must read THROUGH (their options and operands are not the program): the table words of _WRAP
# (the exec / time / command spellings too) and the number of positional OPERANDS each takes after its options (`timeout 5 CMD`, `taskset 0x1 CMD`,
# `chrt 0 CMD`, `chroot DIR CMD`, `flock FILE CMD`, `gosu USER CMD`).
PROGRAM_PREFIX = PROGRAM_PREFIX | set(_WRAP) | {"exec", "su", "runuser"}
_WRAP_OPERANDS = {"timeout": 1, "taskset": 1, "chrt": 1, "chroot": 1, "flock": 1, "gosu": 1, "su-exec": 1}


def raw_words(text):
    """[(raw word, is the first word of its command, segment index)] and whether a backslash-newline stands outside quotes.
    Quote- and `$( )` / `${ }` / backtick-aware; a word ends at unquoted blanks and command separators."""
    out, cur, i, n = [], [], 0, len(text)
    first, seg, cont = True, 0, False
    q = None  # the open quote: ' or "
    depth = 0  # open $( or ${ inside a word
    segw, wname, wskip, wops = [], None, 0, 0  # p408z3h: the segment's raw words, the wrapper being read, the index its options end at, the operands it still takes
    def flush():
        nonlocal cur, first, segw, wname, wskip, wops
        if cur:
            w = "".join(cur)
            out.append((w, first, seg))
            idx = len(segw)
            segw.append(w)
            if not first:
                pass
            elif idx < wskip:  # the value word of the wrapper's option
                pass
            elif wname and w.startswith("-") and w != "-":  # an option of the wrapper just read: parsed by the SAME table unwrap() uses (an unknown one asks there)
                if wname == "exec":
                    wskip = idx + (2 if w == "-a" else 1)
                else:
                    wskip = wrap_opt(segw, idx, wname)[0]
                if w == "--":
                    wops = 0
                    wname = None
            elif wname and wops > 0 and not ASSIGN_RE.match(w):  # the duration / mask / priority / directory / file / user operand
                wops -= 1
            elif ASSIGN_RE.match(w):
                pass
            elif base(w.strip("'\"")) in PROGRAM_PREFIX:
                nm = base(w.strip("'\""))
                wname = nm if (nm in _WRAP or nm == "exec") else None
                wops = _WRAP_OPERANDS.get(nm, 0)
            else:
                first = False
            if not first:
                wname = None
            cur = []
    while i < n:
        c = text[i]
        if q:
            cur.append(c)
            if c == "\\" and i + 1 < n and text[i + 1] == "\n":
                cont = True  # inside a quote too: `sh -c 'r\\<newline>m ...'` is read again by the inner shell
            if c == "\\" and q == '"' and i + 1 < n:
                cur.append(text[i + 1])
                i += 1
            elif c == q:
                q = None
        elif c == "\\":
            if i + 1 < n and text[i + 1] == "\n":
                cont = True
            cur.append(c)
            if i + 1 < n:
                cur.append(text[i + 1])
                i += 1
        elif c in "'\"":
            q = c
            cur.append(c)
        elif c == "$" and i + 1 < n and text[i + 1] in "({":
            close = ")" if text[i + 1] == "(" else "}"
            j, d = i + 2, 1
            while j < n and d:
                d += (text[j] == text[i + 1]) - (text[j] == close)
                j += 1
            cur.append(text[i:j])
            i = j - 1
        elif c == "`":
            j = text.find("`", i + 1)
            j = n - 1 if j < 0 else j
            cur.append(text[i:j + 1])
            i = j
        elif c == "(" and cur and "".join(cur)[-1] in "?*+@!":  # an extglob (`@(.git)`, `!(src)`): one word, not a subshell
            j, d = i + 1, 1
            while j < n and d:
                d += (text[j] == "(") - (text[j] == ")")
                j += 1
            cur.append(text[i:j])
            i = j - 1
        elif c in " \t":
            flush()
        elif c in SEG_BREAK:
            flush()
            first, seg = True, seg + 1
            segw, wname, wskip, wops = [], None, 0, 0
        else:
            cur.append(c)
        i += 1
    flush()
    return out, cont


def dq_subst_unreadable(text):
    """True when a `$( )` or `${ }` stands inside double quotes and its body (to the first closer, counted without quotes)
    holds a quote, a backslash or a backtick, or has no closer: the shell reads the quotes inside the substitution afresh,
    so a `"` there does not end the outer string, and a naive reader splits the text at the wrong place. Blunt: ask."""
    i, n, q = 0, len(text), None
    while i < n:
        c = text[i]
        if q == '"':
            if c == "\\" and i + 1 < n:
                i += 2
                continue
            if c == '"':
                q = None
            elif c == "$" and i + 1 < n and text[i + 1] in "({":
                o, cl = text[i + 1], ")" if text[i + 1] == "(" else "}"
                j, d = i + 2, 1
                while j < n and d:
                    d += (text[j] == o) - (text[j] == cl)
                    j += 1
                if d or re.search(r"[\"'\\`]", text[i + 2:j]):
                    return True
        elif q == "'":
            if c == "'":
                q = None
        elif c == "\\" and i + 1 < n:
            i += 2
            continue
        elif c in "'\"":
            q = c
        i += 1
    return False


def raw_word_risk(text, tail=False):
    words, cont = raw_words(text)
    if re.search(r"\\\n", text):  # any backslash directly before a newline, in a quote or not, even after another backslash
        cont = True
    if dq_subst_unreadable(text):
        return R("a command or parameter substitution inside double quotes that holds a quote, a backslash or a backtick", "unparsed-word", "unparsed", "a substitution inside double quotes the guard cannot split", "")
    if cont:
        return R("a backslash-newline outside quotes (a word can be split across lines)", "unparsed-continuation", "unparsed", "a backslash-newline the guard does not read", "")
    for w, first, seg in words:
        if first and not ASSIGN_RE.match(w) and (EXPANSION.search(w) or ("\\" in w and re.search(r"[A-Za-z]", w))):
            return R("a program name built by an expansion or a quote splice (%s)" % w[:30], "unparsed-command-name", "unparsed", "a command name built at run time", w[:30])
        optionlike = re.match(r"""['"]?-""", w) is not None or w.startswith(("$'", '$"'))
        if optionlike and (EXPANSION.search(w) or re.search(r"\$[A-Za-z_]", w)):
            return R("an option built by an expansion (%s)" % w[:30], "unparsed-option", "unparsed", "an option built at run time", w[:30])
    if not tail:  # a `$( )` or a backtick (in a quote too) opens a command list we do not delimit: read the rest as one, blunt
        for m in re.finditer(r"\$\(|`", text):
            body = text[m.end():]
            if m.group(0) == "`" and "`" in body:
                body = body[:body.index("`")]  # a backtick pair ends at the next backtick
            why = raw_word_risk(body, True)
            if why:
                return why
    if tail and any(w == "case" for w, _, _ in words):  # a `case` pattern's `)` ends a `$( )` early: the body is not delimited
        return R("a case inside a command substitution (its pattern parenthesis ends the substitution early)", "unparsed-word", "unparsed", "a case inside $( )", "")
    prog_segs = set()
    for w, first, seg in words:
        if base(re.sub(r"[\\'\"]", "", w)) in DESTRUCTIVE_WORDS:  # any word of the segment: `nice - git ...`, `xargs git ...`
            prog_segs.add(seg)
    for w, first, seg in words:
        if seg in prog_segs and not first and not w.startswith(("'", '"')) and (EXPANSION.search(w) or re.search(r"[?*+@!]\(", w)):
            return R("a word of a destructive command built by an expansion (%s)" % w[:30], "unparsed-word", "unparsed", "a word built at run time in a destructive command", w[:30])
    return None


def splice_continuations(text):
    """What the shell reads once every backslash-newline is gone (`r\\<newline>m` is the word `rm`). Outside single quotes
    only, and a backslash that is itself escaped (`\\\\<newline>`) is not a continuation."""
    out, i, sq, dq = [], 0, False, False
    while i < len(text):
        c = text[i]
        if sq:
            sq = c != "'"
        elif c == "\\" and i + 1 < len(text):
            if text[i + 1] == "\n":
                i += 2
                continue
            out.append(c)
            c = text[i + 1]
            i += 1
        elif c == '"':
            dq = not dq
        elif c == "'" and not dq:
            sq = True
        out.append(c)
        i += 1
    return "".join(out)


# p414 item 2 (one splice, at the entry): a backslash-newline is gone before the shell cuts a word, but every reader of this file (the pre-scans, decide's
# raw triggers, CTX["cmd"], `_only_dq_words`, the tokenizer) must see the SAME text, so the line is spliced ONCE, in decide(), and every reader gets the
# spliced string. Only in a blunt safe subset; anything else keeps its backslash-newlines and asks (raw_word_risk's `cont`) exactly as before.
_SPLICE_BAIL = re.compile(r"""[#`]|<<|\$\(|<\(|>\(|\$['"]""")


def splice_entry(text):
    """The text with every backslash-newline removed, or the text itself when it is not in the safe subset. Safe: the text has no `#`, no heredoc `<<`,
    no `$(` / backtick / `<(` / `>(` / `$'` / `$"` anywhere; every backslash-newline is outside all quotes and has exactly ONE backslash before it; and the
    word it sits in (the run of text around the join, cut at whitespace and `;&|(){}<>`) holds no `=` (an assignment name split or joined by it)."""
    if "\\\n" not in text:
        return text
    if _SPLICE_BAIL.search(text) or re.search(r"\\\\\n", text):
        return text
    out, i, sq, dq, joins = [], 0, False, False, 0
    while i < len(text):
        c = text[i]
        if sq:
            sq = c != "'"
        elif c == "\\" and i + 1 < len(text):
            if text[i + 1] == "\n":
                if dq:
                    return text
                joins += 1
                out.append("\x00")  # a mark for the join, cut out below
                i += 2
                continue
            out.append(c)
            c = text[i + 1]
            i += 1
        elif c == '"':
            dq = not dq
        elif c == "'" and not dq:
            sq = True
        out.append(c)
        i += 1
    if sq or dq or joins != len(re.findall(r"\\\n", text)):
        return text
    marked = "".join(out)
    for w in re.split(r"[\s;&|(){}<>]+", marked):
        if "\x00" in w and "=" in w:
            return text
    return marked.replace("\x00", "")


# p402: a command line that feeds stdin anywhere (`|`, `<`, `<<`, `<<<`, `<(`, `>(`, an fd `<`) AND names a shell or interpreter anywhere (any word, any nesting: `$( )`,
# backticks, eval / ssh / trap / `-c` bodies) asks. WHOLE-LINE text rule, no segment bookkeeping: what a segment receives cannot be read reliably from the tokens.
# The one exemption is the pre-p402 case: the whole line is `<shell> <<[-]WORD` and nothing else; the heredoc rule analyses the body, and the body is judged by this rule too.
INTERPRETERS = {"sh", "bash", "rbash", "dash", "zsh", "ksh", "mksh", "pdksh", "ash", "fish", "csh", "tcsh", "yash", "posh", "busybox", "perl", "ruby", "node", "nodejs", "deno", "bun",
                "php", "lua", "tclsh", "rscript", "pwsh", "osascript", "source", "python", "python3"}  # lower-case: the basename is casefolded
# versioned names (`bash-5.2`, `python3.11`, `perl5.38`, `zsh5`), an ENUMERATED shell list: never a generic `*sh` (`ssh`, `push`, `hash`, `flush`, `refresh` are not interpreters)
INTERPRETERS |= {"pypy", "pypy3", "luajit", "wish"}
# p408: the stdin-exec tools a validator found (a program on stdin runs): editors in ex mode, debuggers, macro processors, REPLs, schedulers, other shells and runtimes
# HEAD-ONLY: short or common words (`r`, `rc=$?`, `at`, `ed`) would ask as an argument anywhere on a stdin-fed line, so they count only as the head word of a command (after wrappers)
HEAD_INTERPRETERS = {"ex", "vim", "vi", "nvim", "ed", "expect", "gdb", "m4", "irb", "julia", "r", "groovy", "at", "batch", "crontab", "xonsh", "nu", "elvish", "rc", "guile", "racket", "ghci", "runhaskell",
                     "scala", "jshell", "kotlin", "raku", "swift", "pipx", "bunx", "tcl"}
HEAD_INTERP_RE = re.compile(r"(?:%s)[-0-9.]*$" % "|".join(sorted((re.escape(n) for n in HEAD_INTERPRETERS), key=len, reverse=True)))
INTERP_RE = re.compile(r"(?:%s)(?:[-0-9.]*(?:(?<=[0-9])[tdm]|-dbg)?)$" % "|".join(sorted((re.escape(n) for n in INTERPRETERS if n not in ("source", "busybox")), key=len, reverse=True)))  # one list, versioned suffixes (`bash-5.2`, `python3.13t`, `tclsh8.6`); never a generic `*sh`
HEREDOC_SHELLS = ("sh", "bash", "dash", "zsh", "ksh")
STDIN_PATH_RE = re.compile(r"/dev/(?:stdin|fd/[0-9]+)|/proc/(?:self|[0-9]+)/fd/[0-9]+")


def stdin_feeds(text):
    """True when the raw text holds a stdin-feeding construct: a pipe (incl. `|&`, also before a newline), any `<` (fd, `<>`, `<&`, `<<`, `<<<`, `<(`), or `>(`."""
    return re.search(r"(?<![|])[|](?![|])|<|>\(", text) is not None


def _words(text):
    t = re.sub(r"[\\'\"]", "", text)
    return t, re.findall(r"[^\s;&|<>(){}`$=,:!]+", t)


def interpreter_word(text):
    """The first word of the text, dequoted, at any position or nesting, whose casefolded basename is a shell or an interpreter, else None."""
    for w in _words(text)[1]:
        b = os.path.basename(w.rstrip("/")).casefold() or w
        if b in INTERPRETERS or INTERP_RE.match(b):
            return b
    return None


def is_stdin_path(w):
    """`//dev/stdin` keeps its double slash through normpath on POSIX: collapse leading slashes first."""
    return w.startswith("/") and STDIN_PATH_RE.fullmatch(os.path.normpath(re.sub(r"^/+", "/", w)).casefold()) is not None


def stdin_word(text):
    """A stdin path (`/dev/stdin`, `/dev/fd/N`, `/proc/self/fd/N`, `/proc/PID/fd/N`; `//`, `/./`, `..`, a trailing `/`, case normalised), or `.` / `source` followed by `-` or `<(`."""
    t, words = _words(text)
    for w in words:
        if is_stdin_path(w):
            return w
    if re.search(r"(?:^|[;&|({`\n]|\b(?:then|do|else))\s*\.(?=\s|$)", t):  # `.` at a command start, whatever its operand: it runs a file the guard cannot read (`find . |` is an argument)
        return "."
    if re.search(r"(?:^|[\s;&|({`])(?:\.|source)[ \t]+(?:--[ \t]+)?(?:<\(|-(?=[\s;&|)]|$))", t, re.I):
        return "."
    return None


AWK_NAME_RE = re.compile(r"(?:g|m|n|go|original-)?awk[-0-9.]*$")
SED_NAME_RE = re.compile(r"g?sed[-0-9.]*$")
_AWK_TEXT_RE = re.compile(r"system|getline|@include|@load|close\(", re.I)
_SED_FILELIKE = re.compile(r"[A-Za-z0-9_./+-]+")  # an in-place word that is not a script may be the BSD suffix or a file
_SED_NOARG = set("pPdDnNgGhHx=zFv")
_SED_NUMARG = set("qQlL")


def _sed_script_state(x):
    """ALLOWLIST GRAMMAR for a sed script (p407b): True only when the whole text parses as a sequence of known commands: addresses (number, `$`, `/re/` or `\\cREc` with I/M, `first~step`,
    `addr,+N`, `addr,~N`, blanks allowed), `!`, `{` `}`, `s` (any delimiter, flags g p i I m M digits w-file, NOT e), `y`, p P d D q Q n N g G h H x = l z F v, a/i/c text, r/R/w/W file, b/t/T label,
    `:label`, `#` comment. Returns "ok", "exec" (the `e` command or the `s///e` flag was met) or "bad" (anything else that does not fully parse): only "ok" is allowed."""
    n = len(x)
    i = 0
    if x.endswith("\\") or "\\\n" in x:  # a script (or a fragment) ending in a backslash, or ANY backslash-newline (a/i/c text included): sed and the guard may split the lines differently: refuse
        return "bad"

    def blanks(j):
        while j < n and x[j] in " \t":
            j += 1
        return j

    def delim_part(j, d):
        """j is just after an opening delimiter d: return the index after the closing one (or -1)."""
        while j < n:
            if x[j] == "\n" or (x[j] == "\\" and x[j + 1:j + 2] == "\n"):  # a newline inside a delimited part: sed and the guard may disagree on where it ends: refuse
                return -1
            if x[j] == "\\":
                j += 2
                continue
            if x[j] == d:
                return j + 1
            j += 1
        return -1

    def address(j):
        """index after one address starting at j, or j when there is none, or -1 when malformed."""
        if j >= n:
            return j
        m = re.compile(r"[0-9]+(?:[ \t]*~[ \t]*[0-9]+)?|\$").match(x, j)
        if m:
            return m.end()
        if x[j] == "/" or x[j] == "\\":
            if x[j] == "\\":
                if j + 1 >= n or x[j + 1] in "\n\\":
                    return -1
                d, j = x[j + 1], j + 2
            else:
                d, j = "/", j + 1
            j = delim_part(j, d)
            if j < 0:
                return -1
            return re.compile(r"[ \t]*[IM]*").match(x, j).end()
        return j

    def rest_of_line(j):  # `#`, r R w W and `s///w` names end at the FIRST newline, no escape handling (a backslash-newline does not continue them)
        k = x.find("\n", j)
        return n if k < 0 else k

    def text_of_line(j):  # a / i / c text is the one place a backslash-newline continues the line
        while j < n:
            if x[j] == "\\" and j + 1 < n:
                j += 2
                continue
            if x[j] == "\n":
                return j
            j += 1
        return n

    depth_open = 0
    while True:
        while i < n and x[i] in " \t\n;":
            i += 1
        if i >= n:
            return "ok" if depth_open == 0 else "bad"
        j = address(i)
        if j < 0:
            return "bad"
        if j > i:
            j = blanks(j)
            if j < n and x[j] == ",":
                j = blanks(j + 1)
                m = re.compile(r"[+~][ \t]*[0-9]+").match(x, j)
                k = m.end() if m else address(j)
                if k < 0 or k == j:
                    return "bad"
                j = k
            j = blanks(j)
        while j < n and x[j] == "!":
            j = blanks(j + 1)
        if j >= n:
            return "bad"
        c = x[j]
        j += 1
        if c == "{":
            depth_open += 1
            i = j
            continue
        if c == "}":
            depth_open -= 1
            if depth_open < 0:
                return "bad"
        elif c == "#":
            j = rest_of_line(j)
        elif c in "aic":
            j = text_of_line(j)
        elif c in "rRwW":
            j = rest_of_line(j)
        elif c in "btT":
            m = re.compile(r"[ \t]*[^;\s}]*").match(x, j)
            j = m.end()
        elif c == ":":
            m = re.compile(r"[ \t]*[^;\s}]+").match(x, j)
            if not m:
                return "bad"
            j = m.end()
        elif c in _SED_NOARG:
            pass
        elif c in _SED_NUMARG:
            j = re.compile(r"[ \t]*[0-9]*").match(x, j).end()
        elif c == "y" or c == "s":
            if j >= n or x[j] in "\n\\":
                return "bad"
            d = x[j]
            j = delim_part(j + 1, d)
            if j < 0:
                return "bad"
            j = delim_part(j, d)
            if j < 0:
                return "bad"
            if c == "s":
                while j < n and (x[j] in "gpiImM" or x[j].isdigit() and x[j].isascii()):
                    j += 1
                if j < n and x[j] == "e":  # the `e` flag (`s/a/b/e`, `s/a/b/ge`): it runs the pattern space
                    return "exec"
                if j < n and x[j] == "w":
                    j = rest_of_line(j + 1)
        else:  # `e`, an unknown letter, anything else
            return "exec" if c == "e" else "bad"
        j = blanks(j)
        if j < n and x[j] not in ";\n}#":
            return "bad"
        i = j

_SED_SHORT = set("nErsuz")
_SED_LONG = {"--posix", "--quiet", "--silent", "--regexp-extended", "--separate", "--unbuffered", "--null-data"}


class _W(str):
    """A shell word after dequoting; `ansi` marks a `$'..'` / `$".."` word (its escapes are not decoded here); `nonlit` marks a word the shell may expand: an unquoted or double-quoted `$` or backtick, an unquoted brace list, or an unquoted glob in option position (single-quoted and backslash-escaped text is literal)."""
    ansi = False
    nonlit = False


def _shell_commands(text):
    """Shell-tokenise TEXT into commands (lists of dequoted words). An unquoted `;` `&` `|` `(` `)` backtick or newline ends a command; `<` `>` (and `&` of `>&` `&>`) only break a word; a quote left open runs to the end."""
    cmds, cur, w, has, ansi = [], [], [], False, False
    nl, dash, glob, brace, skip, quoted = False, False, False, False, False, False
    n, i = len(text), 0

    def marker():
        m = _W("`")
        m.nonlit = True
        cur.append(m)

    def flush():
        nonlocal w, has, ansi, nl, dash, glob, brace, skip, quoted
        if has:
            x = _W("".join(w))
            x.ansi = ansi
            x.nonlit = nl or (dash and glob) or brace
            if skip:  # the target word of a redirection: the shell takes it out of the argument list
                skip = False
                if x.nonlit or x.ansi:
                    marker()
            else:
                cur.append(x)
        w, has, ansi, nl, dash, glob, brace, quoted = [], False, False, False, False, False, False, False

    def end():
        nonlocal cur, skip
        flush()
        skip = False  # a command ends: a redirection operator left waiting for its target does not reach the next command
        if cur:
            cmds.append(cur)
        cur = []

    while i < n:
        c = text[i]
        if c == "\\":
            if i + 1 < n and text[i + 1] != "\n":
                w.append(text[i + 1])
                has = True
                quoted = True
            i += 2
            continue
        if c == "$" and text[i + 1:i + 2] in ("'", '"'):
            ansi = True
            quoted = True
            i += 1
            continue
        if c == "'":
            quoted = True
            j = text.find("'", i + 1)
            j = n if j < 0 else j
            w.append(text[i + 1:j])
            has = True
            i = j + 1
            continue
        if c == '"':
            quoted = True
            i += 1
            while i < n and text[i] != '"':
                if text[i] == "\\" and i + 1 < n and text[i + 1] in '$`"\\\n':
                    if text[i + 1] != "\n":
                        w.append(text[i + 1])
                    i += 2
                    continue
                if text[i] in "$`":
                    nl = True
                w.append(text[i])
                i += 1
            has = True
            i += 1
            continue
        if c in " \t\r":
            flush()
        elif c in "<>":
            if has and not quoted and re.fullmatch(r"[0-9]", "".join(w)):  # `2>file`: only a SINGLE entirely UNQUOTED ASCII digit attached to the operator is a file descriptor; `'1'>f` / `\\1>f` stay words
                w, has, nl, dash, glob, brace = [], False, False, False, False, False
            flush()
            i += 1
            while i < n and text[i] in "<>&|":
                i += 1
            if text[i:i + 1] == "(":  # `<(cmd)` / `>(cmd)`: a process substitution, never literal
                marker()
                end()
                i += 1
                continue
            while i < n and text[i] in " \t":
                i += 1
            skip = True
            continue
        elif c == "&" and (text[i - 1:i] in ("<", ">") or text[i + 1:i + 2] == ">"):
            flush()
        elif c == "`":
            flush()
            marker()
            end()
        elif c in ";&|()\n":
            end()
        else:
            if c == "$":
                nl = True
            elif c == "-" and not has:
                dash = True
            elif c in "*?[":
                glob = True
            elif c == "{":
                brace = True
            w.append(c)
            has = True
        i += 1
    end()
    return cmds


def _awk_allowlist_hit(args):
    """ALLOWLIST: only `-F<sep>` / `-F <sep>`, `-v name=value` / `-vname=value` (no `|` in the value) and `--` are options; any other word starting with `-` asks. Then every other word holding a single `|` (`||` pairs are the or-operator), `system`, `getline`, `@include`, `@load` or `close(` asks."""
    if any(a.ansi or a.nonlit for a in args):
        return True
    rest, k = [], 0
    while k < len(args):
        a = args[k]
        k += 1
        if a == "--":
            rest += args[k:]
            break
        if a == "-F":
            k += 1
        elif a.startswith("-F") and not a.startswith("--"):
            pass
        elif a == "-v" or (a.startswith("-v") and not a.startswith("--")):
            v = args[k] if a == "-v" and k < len(args) else a[2:]
            k += 1 if a == "-v" else 0
            if "=" not in v:
                return True
            rest.append(v)
        elif a.startswith("-") and a != "-":
            return True
        else:
            rest.append(a)
    return any("|" in x.replace("||", "") or _AWK_TEXT_RE.search(x) for x in rest)


def _sed_script_ok(x):
    return _sed_script_state(x) == "ok"


def _sed_allowlist_hit(args):
    """ALLOWLIST: only the short options n E r s u z (bundled), the exact long names of the same, `-e SCRIPT` / `--expression=SCRIPT` / `--expression SCRIPT`, and `-i` / `--in-place[=SUF]` (the in-place guard judges the file) are options; any other asks (`-f`, `-l N`, `--expr=`, `--file`). Then every word that can be the script asks when it holds an `e` command / flag (a standalone `e`, or an `s` command whose flags hold an `e`): with the options allowlisted nothing but `-e` takes an operand, so the script is each `-e` operand, else the first non-option word; EVERY non-option word when `-i` is present (BSD `-i SUFFIX` makes the suffix a word before the script)."""
    if any(b.ansi or b.nonlit for b in args):
        return True
    words, files, inplace, k = [], [], False, 0
    while k < len(args):
        a = args[k]
        k += 1
        if a == "--":
            files += args[k:]
            break
        if a == "--expression":
            if k >= len(args):
                return True
            words.append(args[k])
            k += 1
        elif a.startswith("--expression="):
            words.append(a[13:])
        elif a == "--in-place" or a.startswith("--in-place="):
            inplace = True
        elif a in _SED_LONG:
            pass
        elif a.startswith("--"):
            return True
        elif a.startswith("-") and a != "-":
            rest = a[1:]
            for m, ch in enumerate(rest):
                if ch == "e":
                    if m + 1 < len(rest):
                        words.append(rest[m + 1:])
                    elif k < len(args):
                        words.append(args[k])
                        k += 1
                    else:
                        return True
                    break
                if ch == "i":
                    inplace = True
                    break
                if ch not in _SED_SHORT:
                    return True
        else:
            files.append(a)
    joined = ["\n".join(words)] if len(words) > 1 else []  # sed joins the -e fragments with newlines: the JOINED script must parse too
    words = words + files if inplace else words or files[:1]
    words = words + joined
    if inplace:  # a word of an in-place command is the script, the BSD suffix or a file: a file-like word that is not a script is not one
        return any(st != "ok" and (st == "exec" or not _SED_FILELIKE.fullmatch(x)) for st, x in ((_sed_script_state(x), x) for x in words))
    return any(not _sed_script_ok(x) for x in words)


def _program_exec_word(text, depth):
    for cmd in _shell_commands(text):
        for i, w in enumerate(cmd):
            b = os.path.basename(w.rstrip("/")).casefold()
            if AWK_NAME_RE.match(b) and _awk_allowlist_hit(cmd[i + 1:]):
                return b
            if SED_NAME_RE.match(b) and _sed_allowlist_hit(cmd[i + 1:]):
                return b
            if depth < 3 and re.search(r"\s|\$\(|`", w):
                r = _program_exec_word(str(w), depth + 1)
                if r:
                    return r
    return None


def program_exec_word(text):
    """awk-family / sed with a program the guard cannot judge. ALLOWLISTS over the shell-tokenised words of the command (and, recursively, of any word that holds blanks or a substitution: `sh -c '...'`): anything outside the options and program text listed is asked."""
    return _program_exec_word(text, 0)


# ANYWHERE in the raw text (quotes, substitutions, nested bodies, a backtick): the bluntest rule, false asks accepted (`awk '$12>3'`)
MULTIDIGIT_FD = re.compile(r"[0-9]{2,}[<>]")


# p408: indirect execution. BLUNT rules over the shell-tokenised commands (`_shell_commands`), allowlists over denylists, no parsing of the inner program.
_HEAD_WRAP = set(_WRAP) | {"exec", "pkexec", "run0", "!", "eval", "then", "do", "else", "elif", "if", "while", "until", "{", "}"}
_SUDOS = {"sudo", "doas", "pkexec", "run0"}
_KEYWORDS = {"!", "then", "do", "else", "elif", "if", "while", "until", "{", "}"}
_DURATION = re.compile(r"[0-9.]+[smhd]?|0x[0-9a-fA-F]+")
_DOT_WORDS = {".", "source"}
_DOT_AT_START = re.compile("(?:^|[;&|({`\\n]|\\b(?:then|do|else))" + "\\s*\\.(?=\\s|$)")
_FIND_EXEC = {"-exec", "-execdir", "-ok", "-okdir"}
_FIND_READONLY = {"ls", "stat", "file", "grep", "wc", "head", "cat", "echo", "printf", "test"}
_FIND_JUDGED = {"rm", "git", "docker", "podman", "nerdctl", "kubectl", "oc", "terraform", "tofu", "terragrunt", "chmod", "dd", "shred", "truncate", "rsync", "chown", "chgrp", "docker-compose"}  # the guard's own destructive-command checks already judge these (`find -exec rm`)
_BUSYBOX_READONLY = {"ls", "stat", "cat", "echo", "printf", "head", "tail", "wc", "grep", "test", "true", "false", "pwd", "date", "id", "whoami", "basename", "dirname", "sort", "uniq", "tr", "cut"}
_GIT_INERT_KEYS = frozenset(("color.ui", "color.diff", "color.status", "color.branch", "core.quotepath", "user.name", "user.email", "advice.detachedhead", "log.decorate", "format.pretty", "init.defaultbranch", "safe.directory", "gc.auto", "gc.autodetach", "gc.autopacklimit"))  # p408d: the ONLY keys `git -c` / `--config-env` / `git config` may set without an ask (an allowlist, no wildcard)
_GIT_ENV_INERT = frozenset(("GIT_DIR", "GIT_WORK_TREE", "GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL", "GIT_COMMITTER_NAME", "GIT_COMMITTER_EMAIL", "GIT_AUTHOR_DATE", "GIT_COMMITTER_DATE", "GIT_TERMINAL_PROMPT"))
_ENV_ASK_NAMES = frozenset(("EDITOR", "VISUAL", "PAGER", "MANPAGER", "LESSOPEN", "LESSCLOSE", "SSH_ASKPASS"))
_ENV_LOADERS = frozenset(("ZDOTDIR", "PERLLIB", "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS", "JDK_JAVA_OPTIONS", "BASH_ENV", "ENV", "BASHOPTS", "SHELLOPTS", "PS4", "PROMPT_COMMAND", "GCONV_PATH", "IFS"))
_ENV_LOADER_PREFIXES = ("LD_", "DYLD_", "PYTHON", "PERL5", "RUBY", "NODE_")  # p408f: whole families of names that make a program load code (PYTHONPATH, PYTHONHOME, PYTHONSTARTUP, PERL5LIB, RUBYLIB, NODE_PATH ...)
_ENV_LOADER_INERT = frozenset(("PYTHONUNBUFFERED", "PYTHONDONTWRITEBYTECODE", "NODE_ENV"))  # p408f: EXACT names, each a plain switch that loads nothing and is a common repo pattern; never a prefix
_ENV_INERT = frozenset(("LANG", "TZ", "TERM", "COLUMNS", "LINES", "NO_COLOR", "CLICOLOR", "CLICOLOR_FORCE")) | _ENV_LOADER_INERT
_ENV_SENSITIVE_HEADS = frozenset(("man", "less", "more", "most", "emacs", "emacsclient", "nano", "pico", "rnano", "ed", "view"))


def _env_inert(name):
    return name in _ENV_INERT or name.startswith("LC_") or name in _GIT_ENV_INERT


_ENV_GIT_ASK = frozenset(("HOME", "XDG_CONFIG_HOME", "PATH", "BROWSER", "SHELL", "MANPATH", "MANOPT", "LESSKEY"))  # `git` keeps a denylist: commands.tsv on master allows `env FOO=1 git push origin feature`


def _env_sensitive_head(hb):
    return hb in _ENV_SENSITIVE_HEADS or hb in _VIM_FAMILY or _is_interp_base(hb)


_ENV_ASSIGN = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)\+?=")
_GIT_CONFIG_READ = frozenset(("--get", "--get-all", "--get-regexp", "--get-urlmatch", "--get-color", "--get-colorbool", "--list", "-l"))
_GIT_CONFIG_VALUED = ("--file", "--blob", "--type", "--comment", "--default", "--value", "--url")
_GIT_CONFIG_EDIT = frozenset(("-e", "--edit"))
_PLAUSIBLE_HEAD = re.compile(r"[A-Za-z0-9_.+:@%,/\[\]=-]+")
_GIT_VALUED_GLOBAL = {"-C", "--git-dir", "--work-tree", "--namespace", "--super-prefix", "--attr-source"}
_GIT_EXEC_LONG = ("--upload-pack", "--receive-pack", "--exec", "--extcmd")
_VIM_FAMILY = {"vim", "nvim", "vi", "ex", "view", "gvim", "rvim", "rview", "vimdiff", "nvi", "evim"}
_VIM_CMDS = frozenset(("set nu", "set number", "q", "wq", "x"))  # p408d: the only ex commands an editor may be started with
_VIM_PATTERN = re.compile(r"\+/[A-Za-z0-9_ .-]*")
_SSH_REMOTE_META = re.compile(r"[;|&<>$`()\n*?\[\]\\]")
_SSH_STDIN_OK = frozenset(("ls", "cat", "echo", "true", "uname", "hostname", "id", "whoami"))
_ALWAYS_ASK_HEADS = {"script", "expect", "watch", "parallel"}
_SSH_INERT_O = frozenset(k.casefold() for k in ("Port", "User", "BatchMode", "StrictHostKeyChecking", "ConnectTimeout", "ServerAliveInterval", "ServerAliveCountMax", "IdentityFile", "IdentitiesOnly", "LogLevel", "Compression", "ConnectionAttempts", "UserKnownHostsFile", "PasswordAuthentication", "PubkeyAuthentication", "TCPKeepAlive", "AddressFamily"))  # p408h: the ONLY `-o` keys of ssh / scp / sftp that run nothing local (an allowlist: ProxyCommand, LocalCommand, PermitLocalCommand, KnownHostsCommand, Include, ... ask)
_REMOTE_FLAGS = {"ssh": "1246AaCfGgKkMNnqsTtVvXxYy", "scp": "12346ABCOpqRrsTv", "sftp": "12464AaCfNpqrsv", "rsync": "0468AaCcDdEFgHhIiJKkLlmNnOoPpqRrSstUuVvWXxyz"}  # p408i: the explicit per-tool tables of every short flag / valued option each client knows (OpenSSH / rsync usage lines); a letter in neither asks
_REMOTE_VALUED = {"ssh": "BbcDEeFIiJLlmOoPpQRSWw", "scp": "cDFiJloPSX", "sftp": "BbcDFiJloPRSsX", "rsync": "eBTMf@"}
_SSH_VALUED = tuple("-" + c for c in _REMOTE_VALUED["ssh"])  # p408j: derived from the one table
_WINDOWS_SHELLS = frozenset(("cmd", "powershell", "pwsh", "powershell_ise"))
_RSYNC_RSH_OK = re.compile(r"ssh(?: -p [0-9]+)?")


def _ssh_host_index(words, start=0):
    """p408j: THE ssh option walker (the indirect-execution check and analyze() share it; before it three tables disagreed and `ssh -P x host 'rm -rf /etc/x'` took `x` for the host). Built from _REMOTE_VALUED / _REMOTE_FLAGS: bundled flags
    (`-vp22`, `-vp 22`), attached values (`-p22`, `-oProxyCommand=x`). Returns the index of the host word, -1 when there is none, None when an option's value is missing (unparsed: the caller asks); an option letter outside the table is `_remote_exec_asks`'s ask."""
    valued = _REMOTE_VALUED["ssh"]
    k = start
    while k < len(words):
        a = str(words[k])
        if a == "--":
            return k + 1 if k + 1 < len(words) else -1
        if a.startswith("-") and len(a) > 1:
            c = 1
            while c < len(a):
                ch = a[c]
                if ch in valued:
                    if c + 1 >= len(a):
                        k += 1
                        if k >= len(words):
                            return None
                    break
                c += 1  # an unknown letter is skipped here: `_remote_exec_asks` owns the ask on it (one place), so the walk still reaches the host
            k += 1
            continue
        return k
    return -1


def _ssh_cmd_index(words, host):
    """p408o: where the REMOTE COMMAND starts: the walk of _ssh_host_index continued after the host (options may follow it, valued ones take their value, `--` ends them). Returns len(words) when there is no command, None when an option's value is missing."""
    valued = _REMOTE_VALUED["ssh"]
    k = host + 1
    while k < len(words):
        a = str(words[k])
        if a == "--":
            return k + 1
        if a.startswith("-") and len(a) > 1:
            c = 1
            while c < len(a):
                if a[c] in valued:
                    if c + 1 >= len(a):
                        k += 1
                        if k >= len(words):
                            return None
                    break
                c += 1
            k += 1
            continue
        return k
    return k


def _starts_expanded(w):
    """p408o2: True unless the word BEGINS with a literal character that is not `-` (`./$X`, `host:$P`, `a$X` pass): an expansion, glob, brace, tilde or backtick at the start may yield `-oProxyCommand=...`."""
    t = str(w)
    return not t or t[0] in "$`~*?[{<>-!%=" or not (t[0].isalnum() or t[0] in "./_@+,:")


def _remote_exec_asks(hb, args):
    """p408h / p408i: options of ssh / scp / sftp / rsync that make the client run a LOCAL program (ProxyCommand, LocalCommand, KnownHostsCommand, -F config, scp / sftp -S, scp / sftp -D, -I pkcs11, rsync -e / --rsh / --rsync-path), and the
    Windows shells (cmd, powershell, pwsh), whose body is not shell the guard reads. Allowlists, over EVERY word of the command line (an option may follow the host, the paths, even a remote command; getopt may permute): a short option letter
    outside the tool's table asks, an ssh `-o` key outside _SSH_INERT_O asks, rsync's shell is the literal `ssh` (optionally `-p N`). Only `--` ends the options."""
    if hb in _WINDOWS_SHELLS:
        return hb + " (a Windows shell: its command language is not read here)"
    if hb not in _REMOTE_VALUED:
        return None
    words = [str(a) for a in args]
    nl = [getattr(a, "nonlit", False) for a in args]
    valued = _REMOTE_VALUED[hb]
    known = valued + _REMOTE_FLAGS[hb]
    if hb in ("ssh", "scp", "sftp", "rsync"):  # p408o2: rsync too; p408o: a word the shell expands at run time may BE an option (`ssh $OPTS host`, `-p $P`, `scp $O a h:b`: `-oProxyCommand=...`): ssh asks on any before the remote command, scp / sftp on any word that starts with an expansion
        if hb == "ssh":
            hi = _ssh_host_index(args)
            ci = len(args) if hi is None or hi < 0 else _ssh_cmd_index(args, hi)
            ci = len(args) if ci is None else ci
            bad_nl = any(nl[x] for x in range(min(ci, len(args))))
        else:
            bad_nl = any(nl[x] and _starts_expanded(args[x]) for x in range(len(args)))  # p408o3: rsync like scp / sftp, no `/` or `:` restriction (`rsync $O h:y` may be `-e 'sh -c ...'`)
        if bad_nl:
            return hb + " with an option word the shell expands at run time (it may be -oProxyCommand=...)"
    k = 0
    while k < len(words):
        a = words[k]
        if a == "--":
            break
        if hb == "rsync" and a.startswith("--"):
            name, eq, val = a.partition("=")
            if len(name) > 4 and "--rsync-path".startswith(name) and not "--rsh".startswith(name):
                return "rsync --rsync-path"
            if len(name) > 3 and "--rsh".startswith(name):
                if not eq:
                    val, bad = (words[k + 1], nl[k + 1]) if k + 1 < len(words) else ("", True)
                    k += 1
                else:
                    bad = nl[k]
                if bad or not _RSYNC_RSH_OK.fullmatch(val):
                    return "rsync --rsh with a remote shell other than plain ssh"
            k += 1
            continue
        if a.startswith("-") and len(a) > 1 and not a.startswith("--"):
            c = 1
            while c < len(a):
                ch = a[c]
                if ch not in known:
                    return "%s with an option letter outside its table (-%s)" % (hb, ch)
                if ch not in valued:
                    c += 1
                    continue
                if c + 1 < len(a):
                    val, bad = a[c + 1:], nl[k]
                else:
                    val, bad = (words[k + 1], nl[k + 1]) if k + 1 < len(words) else ("", True)
                    k += 1
                if ch == "o" and hb != "rsync":
                    key = re.split(r"[=\s]", val.strip().strip("'\"").strip(), 1)[0].casefold()
                    if bad or key not in _SSH_INERT_O:
                        return hb + " -o with an option outside the inert allowlist (it may run a local program)"
                elif ch == "F" and hb != "rsync":
                    return hb + " -F (a config file can set ProxyCommand)"
                elif ch == "S" and hb in ("scp", "sftp"):
                    return hb + " -S (a program to run)"
                elif ch == "D" and hb in ("scp", "sftp"):
                    return hb + " -D (a local sftp-server program)"
                elif ch == "b" and hb == "sftp":
                    return "sftp -b (a batch file or stdin whose !cmd lines run locally)"
                elif ch == "I" and hb != "rsync":
                    return hb + " -I (a PKCS#11 library is loaded)"
                elif ch == "e" and hb == "rsync":
                    if bad or not _RSYNC_RSH_OK.fullmatch(val):
                        return "rsync -e with a remote shell other than plain ssh"
                break
            k += 1
            continue
        k += 1
    return None
_WSL_VALUED = frozenset(("-d", "--distribution", "-u", "--user", "--cd", "--distribution-id", "--shell-type"))
_WSL_READONLY = frozenset(("-l", "--list", "-v", "--verbose", "--running", "--all", "-q", "--quiet", "--online", "-o", "--status", "--version", "--help", "-?"))


def _wsl_inner(argv, cwd, depth, text):
    """p408i: `wsl [-d D] [-u U] [--cd P] [--system] [-e|--exec|--] CMD ARGS`: the command is judged as if run here (`-e`: the words are the argv; otherwise the launcher joins them and the distribution's shell reads the line).
    Listing / status options alone pass; any other option, a non-literal word, no command at all (an interactive shell reading stdin) or an inner interpreter on a stdin-fed line asks."""
    words = [str(a) for a in argv[1:]]
    k, exec_mode, opts = 0, False, 0
    while k < len(words):
        w = words[k]
        if w == "--":
            k += 1
            break
        if w in ("-e", "--exec"):
            exec_mode = True
            k += 1
            break
        if w in _WSL_VALUED or w.partition("=")[0] in _WSL_VALUED and w.startswith("--"):
            opts += 1
            k += 1 if "=" in w and w.startswith("--") else 2
            continue
        if w == "--system":
            opts += 1
            k += 1
            continue
        if w in _WSL_READONLY:
            k += 1
            continue
        if w.startswith("-"):
            return R("wsl with an option the guard does not model (%s)" % w, "unparsed-wsl", "unparsed", "a WSL management option", w)
        break
    inner = argv[1 + k:]
    if opts:
        CTX["cdx"] = CTX["cwd_moved"] = CTX["hard_moved"] = True
    if not inner:
        if exec_mode or k == 0 or any(w not in _WSL_READONLY for w in words):
            return R("wsl with no command (an interactive shell that reads stdin)", "unparsed-wsl", "unparsed", "wsl with no command", "wsl")
        return None
    if any(not_literal(a) for a in inner):
        return R("wsl command built at run time", "unparsed-wsl", "unparsed", "a wsl command built at run time", "wsl")
    iw = [str(a) for a in inner]
    line = " ".join(shlex.quote(x) for x in iw) if exec_mode else " ".join(iw)
    return analyze(line, cwd, depth + 1)


_MAKES = {"make", "gmake", "gnumake", "bmake"}


def _crontab_lists(args):
    """p408d: exactly `crontab -l`, optionally with `-u USER` (before or after it): nothing else is a listing."""
    if args == ["-l"]:
        return True
    return len(args) == 3 and (args[:2] == ["-u", args[1]] and args[2] == "-l" or args[0] == "-l" and args[1] == "-u")


def _is_head_interp(b):
    return b in HEAD_INTERPRETERS or HEAD_INTERP_RE.match(b) is not None


def _is_interp_base(b):
    return INTERP_RE.match(b) is not None or b in INTERPRETERS or _is_head_interp(b)


def _long_is(a, *fulls):
    """p408d: `--x[=V]` is the long option FULL or an abbreviation of it (getopt_long and parse-options accept any unambiguous prefix); p408e: any `--` word with at least one letter after it that is a prefix of one counts."""
    name = str(a).split("=", 1)[0]
    return name.startswith("--") and len(name) > 2 and any(f.startswith(name) for f in fulls)


def _head(cmd):
    """(index of the first word that is not an assignment or a wrapper / builtin / keyword with its options, whether a sudo-class word was skipped).
    p408d: the SAME wrapper parser as `unwrap()` (options, `exec -a`, `env -`, timeout / chrt / taskset operands); only pkexec / run0 / eval, which it does not model, are skipped here."""
    words = [str(w) for w in cmd]
    off, sudo = 0, False
    while True:
        saved = dict(CTX)
        try:
            rest = unwrap(words[off:])[0]
        finally:
            CTX.clear()
            CTX.update(saved)
        j = len(words) - len(rest)
        sudo = sudo or any(base(w).casefold() in _SUDOS for w in words[off:j])
        for q in range(off, j):
            if base(words[q]).casefold() in ("su", "runuser"):  # unwrap() skips su / runuser as a wrapper: here it IS the head
                return q, sudo
        if j < len(words) and base(words[j]).casefold() in ("pkexec", "run0", "eval"):
            sudo = sudo or base(words[j]).casefold() in _SUDOS
            j += 1
            while j < len(words) and words[j].startswith("-") and len(words[j]) > 1:
                j += 1
            off = j
            continue
        return j, sudo


def _dot_in_text(text, depth):
    """True when TEXT, read as shell commands, has a `.` / `source` command word (after any wrappers), also inside a nested eval / trap."""
    for cmd in _shell_commands(text):
        i, _ = _head(cmd)
        if i < len(cmd) and str(cmd[i]).casefold() in _DOT_WORDS:
            return True
        if depth < 3:
            for j, w in enumerate(cmd):
                if str(w) in ("eval", "trap") and _dot_in_text(" ".join(str(x) for x in _eval_text(cmd, j)), depth + 1):
                    return True
    return False


def _eval_text(cmd, j):
    args = [str(x) for x in cmd[j + 1:]]
    if str(cmd[j]) == "trap":
        args = [a for a in args if not a.startswith("-")][:1]
    return args


_EVAL_ASSIGN = re.compile(r"(?:^|[\s;&|(){}`'\"])[A-Za-z_]\w*\+?=")
_EVAL_SPLIT = re.compile(r"[\s;&|(){}`'\"]+")


def _eval_assign_interp(text):
    """p495: BLUNT. The text an `eval` runs holds an assignment to ANY name (`ZDOTDIR=x`, `FOO=1`, `a=1;`) followed, later in the text, by an interpreter word: the env code-loading gate reads only a command it can see, and an eval's quoted text hides `ZDOTDIR=x zsh a/b.sh` from it. Returns that interpreter word or None."""
    m = _EVAL_ASSIGN.search(text)
    if not m:
        return None
    for tok in _EVAL_SPLIT.split(text[m.end():]):
        b = os.path.basename(tok.rstrip("/")).casefold()
        if b and (_is_interp_base(b) or b == "."):  # p516: `.` runs a file in this shell, so it counts as an interpreter word (`source` already is one)
            return b
    return None


def _git_key_asks(key):
    return bool(getattr(key, "nonlit", False)) or str(key).split("=", 1)[0].casefold() not in _GIT_INERT_KEYS


def _git_asks(args):
    k, n = 0, len(args)
    while k < n and str(args[k]).startswith("-"):
        a = str(args[k])
        if a == "-c":
            if k + 1 >= n or _git_key_asks(args[k + 1]):
                return "git -c"
            k += 2
        elif a.startswith("-c") and not a.startswith("--"):
            if _git_key_asks(a[2:]):
                return "git -c"
            k += 1
        elif a.startswith("--config-env"):
            if "=" not in a:
                k += 1
            if k >= n or _git_key_asks(a.split("=", 1)[1] if "=" in a else str(args[k])):
                return "git --config-env"
            k += 1
        elif a.startswith("--exec-path"):
            return "git --exec-path"
        elif a in _GIT_VALUED_GLOBAL:
            k += 2
        else:
            k += 1
    if k >= n:
        return None
    sub, rest = str(args[k]), [str(x) for x in args[k + 1:]]
    if sub == "config":
        r = _git_config_asks(args[k + 1:])
        if r:
            return r
    if sub == "help" and any(_long_is(a, "--man") or (a.startswith("-") and not a.startswith("--") and "m" in a[1:]) for a in rest):
        return "git help -m"
    if sub == "rebase" and any(_long_is(a, "--exec") or (a.startswith("-") and not a.startswith("--") and "x" in a[1:]) for a in rest):
        return "git rebase --exec"
    if sub == "bisect" and "run" in rest:
        return "git bisect run"
    if sub == "submodule" and "foreach" in rest:
        return "git submodule foreach"
    if sub == "difftool" and any(_long_is(a, "--extcmd") or (a.startswith("-") and not a.startswith("--") and "x" in a[1:]) for a in rest):
        return "git difftool --extcmd"
    if sub == "clone" and any(a.startswith("-") and not a.startswith("--") and "u" in a[1:] for a in rest):
        return "git clone -u"
    if any(_long_is(a, *_GIT_EXEC_LONG) for a in rest):
        return "git --upload-pack / --receive-pack / --exec"
    return None


def _git_config_asks(args):
    """p408d: `git config` with a WRITE of a key outside the inert allowlist (or an edit) asks; a real read (a `--get*` / `--list` / `get` / `list` that is an option of its own, not the value
    of another option) is exempt. Options are read in order, `--` ends them, and the values of the valued options are skipped."""
    args = list(args)
    n, k = len(args), 0
    read = edit = False
    pos = []
    while k < n:
        a = str(args[k])
        k += 1
        if a == "--":
            pos.extend(args[k:])
            break
        if a.startswith("--"):
            nm, eq, _ = a.partition("=")
            if nm in _GIT_CONFIG_READ:
                read = True
            elif nm in _GIT_CONFIG_EDIT:
                edit = True
            elif len(nm) > 2 and any(v.startswith(nm) for v in _GIT_CONFIG_VALUED):
                if not eq:
                    k += 1  # the value is the next word, whatever it spells (`--comment --get`)
            continue
        if a.startswith("-") and len(a) > 1:
            for c_i, c in enumerate(a[1:]):
                if c == "l":
                    read = True
                elif c == "e":
                    edit = True
                elif c in "ft":
                    if c_i == len(a) - 2:
                        k += 1
                    break
            continue
        pos.append(args[k - 1])
    if edit:
        return "git config --edit"
    w = [str(x) for x in args]
    if w[:1] and w[0] in ("--global", "--local", "--system"):
        w = w[1:]
    if w[:1] in (["--get"], ["--get-all"], ["--get-regexp"], ["--list"], ["-l"], ["get"], ["list"]) and len(w) <= 2 and not any(getattr(x, "nonlit", False) for x in args) and (len(w) == 1 or not w[1].startswith("-")):
        return None  # p408e: a read is EXACTLY `git config [scope] (--get|--get-all|--get-regexp|--list|-l|get|list) [KEY]`: git stops reading options at the first word that is not one, so a read flag after a positional is a positional
    if pos and str(pos[0]) in ("set", "unset", "edit", "rename-section", "remove-section", "replace-all"):
        if str(pos[0]) == "edit":
            return "git config edit"
        pos = pos[1:2] if str(pos[0]) in ("set", "unset") else ["?"]
    if pos and (getattr(pos[0], "nonlit", False) or str(pos[0]).casefold() not in _GIT_INERT_KEYS):
        return "git config of a key that runs a program"
    return None


def _make_asks(args):
    n = len(args)
    for k, a in enumerate(args):
        a = str(a)
        val = None
        if a in ("-f", "--file", "--makefile"):
            val = args[k + 1] if k + 1 < n else None
        elif a.startswith(("--file=", "--makefile=")):
            val = a.split("=", 1)[1]
        elif a.startswith("-") and not a.startswith("--") and "f" in a[1:]:
            tail = a[a.index("f", 1) + 1:]
            val = tail if tail else (args[k + 1] if k + 1 < n else None)
        if val is not None and (str(val) == "-" or getattr(val, "nonlit", False) or is_stdin_path(str(val))):
            return "make -f of a program read from stdin"
    return None


def _vim_asks(args):
    """p408d: an editor of the vi family may be started with a file name, `+N`, `+/pattern` and `-c` / `+` commands from _VIM_CMDS: nothing else (`-s`, `-u`, `-S`, `--cmd`, `+!cmd`, `-` ...)."""
    k, n, files_only = 0, len(args), False
    while k < n:
        a = args[k]
        k += 1
        if files_only or not (a.startswith("-") or a.startswith("+")):
            continue
        if a == "--":
            files_only = True
        elif a == "-c":
            if k >= n or args[k] not in _VIM_CMDS:
                return True
            k += 1
        elif a.startswith("-c") and not a.startswith("--"):
            if a[2:] not in _VIM_CMDS:
                return True
        elif a.startswith("+"):
            if not (re.fullmatch(r"\+[0-9]+", a) or _VIM_PATTERN.fullmatch(a) or a[1:] in _VIM_CMDS):
                return True
        else:
            return True
    return False


def _editor_asks(hb, args):
    args = [str(a) for a in args]
    if hb in _VIM_FAMILY and _vim_asks(args):
        return hb + " started with an option or command outside the file / +N / +/pattern / set nu / q / wq / x allowlist"
    if hb.startswith("emacs") and any(_emacs_exec(a) for a in args):
        return hb + " evaluating or loading code"
    if hb in ("nano", "pico", "rnano") and any(_long_is(a, "--speller") or (a.startswith("-") and not a.startswith("--") and "s" in a[1:]) for a in args):
        return hb + " --speller"
    if hb == "man" and any(_long_is(a, "--pager", "--html") or (a.startswith("-") and not a.startswith("--") and ("P" in a[1:] or "H" in a[1:])) for a in args):
        return "man -P / --pager / -H"
    if hb in ("less", "more", "most", "man", "view") and any(a.startswith("+") and "!" in a for a in args):
        return hb + " running a command"
    return None


def _emacs_exec(a):
    if not a.startswith("-") or a == "-":
        return False
    nm = a.lstrip("-").split("=", 1)[0]
    return nm in ("l", "f", "e") or (len(nm) > 1 and any(f.startswith(nm) for f in ("eval", "execute", "load", "funcall", "script")))


_LOADER_NAME = "(?:%s)\\w*|%s" % ("|".join(re.escape(p) for p in _ENV_LOADER_PREFIXES), "|".join(sorted(map(re.escape, _ENV_LOADERS))))
_LOADER_ASSIGN = re.compile("(?:^|[\\s;&|(){}`'\"])(" + _LOADER_NAME + ")\\+?=")
_SETENV_LOADER = re.compile("(?:^|[\\s;&|(){}`'\"])setenv\\s+(" + _LOADER_NAME + ")(?!\\w)")


def loader_assigned(text):
    """p516: BLUNT. A code-loading env name (the guard's own `_ENV_LOADERS` / `_ENV_LOADER_PREFIXES`) is ASSIGNED anywhere in the command text: `NAME=`, `export NAME=`, `declare -x NAME=`, `env NAME=`, `setenv NAME`, inside an eval, `bash -c` or any quote, in any statement and any position, whatever follows. Returns the name or None."""
    for m in _LOADER_ASSIGN.finditer(text):
        name = m.group(1)
        if name in _ENV_LOADER_INERT:
            continue
        if name == "IFS" and re.match("\\s|$|''|\"\"|[;&|)]", text[m.end():]):
            continue  # `IFS= read`: an empty IFS loads nothing
        return name
    m = _SETENV_LOADER.search(text)
    if m and m.group(1) not in _ENV_LOADER_INERT:
        return m.group(1)
    return None


def indirect_exec_word(text, feeds, depth=0):
    """p408: the first word of TEXT (read as shell commands) that runs a program the guard cannot read: a `.` / `source` head word after wrappers or an eval / trap with one (stdin-fed lines only), sudo-class
    + an interpreter / su, git config / alias / pager / exec options, find -exec of anything outside a read-only allowlist, editors and pagers that run commands, script / expect / watch / parallel,
    busybox of an applet outside a read-only allowlist, ssh <host> <interpreter>, make -f from stdin, go run -."""
    ssh_n = 0
    if depth == 0:
        r = loader_assigned(text)
        if r:
            return r  # p516
    for cmd in _shell_commands(text):
        i, sudo = _head(cmd)
        words = [str(w) for w in cmd]
        envwords = words[:i] + (words[i + 1:] if i < len(words) and words[i] in ("export", "declare", "typeset", "local", "readonly") else [])
        for w in envwords:  # an assignment (prefix, `env X=`, `export X=`), not an argument that merely starts with the name
            m = _ENV_ASSIGN.match(w)
            if m and (m.group(1) in _ENV_ASK_NAMES or (m.group(1).startswith("GIT_") and m.group(1) not in _GIT_ENV_INERT)):
                return m.group(1)
            if m and m.group(1) not in _ENV_LOADER_INERT and w != "IFS=" and (m.group(1) in _ENV_LOADERS or m.group(1).startswith(_ENV_LOADER_PREFIXES)):
                return m.group(1)  # p408e: names that make ANY program load code
            if m and i < len(words) and ((_env_sensitive_head(_pn(os.path.basename(words[i].rstrip("/")))) and not _env_inert(m.group(1))) or (_pn(os.path.basename(words[i].rstrip("/"))) == "git" and m.group(1) in _ENV_GIT_ASK)):
                return m.group(1)  # p408e: in front of an editor / pager / man / git / interpreter only the inert names pass
        for j, w in enumerate(words[:i + 1]):  # p495: `eval`, `builtin eval`, `command eval`: an assignment to any name, then an interpreter, inside the eval's text
            if w == "eval" and j + 1 < len(words):
                r = _eval_assign_interp(" ".join(words[j + 1:]))
                if r:
                    return "eval text with an assignment before " + r
        if feeds and i < len(cmd) and words[i].casefold() in _DOT_WORDS and (i > 0 or not _DOT_AT_START.search(_words(text)[0])):  # a bare `.` at a command start the older whole-line rule reads stays that rule's
            return words[i]
        if feeds:
            for j, w in enumerate(words):
                if w in ("eval", "trap") and _dot_in_text(" ".join(_eval_text(cmd, j)), 0):
                    return w
        if i >= len(cmd):
            continue
        hb = _pn(os.path.basename(words[i].rstrip("/")))
        args = cmd[i + 1:]
        if any(not ASSIGN_RE.match(w) and w not in _KEYWORDS and w != "eval" for w in words[:i]) and (getattr(cmd[i], "nonlit", False) or not _PLAUSIBLE_HEAD.fullmatch(words[i])):  # behind a wrapper
            return "a command word that is not a plausible program name"  # p408d
        if sudo and (_is_interp_base(hb) or hb in ("su", "runuser")):
            return hb
        if feeds and _is_head_interp(hb) and not (hb == "crontab" and _crontab_lists([str(a) for a in args])):
            return hb  # a program on stdin runs: ex / vim / R / gdb / m4 ... as the head of any command of a stdin-fed line (`crontab -l | grep` only lists)
        r = _remote_exec_asks(hb, args)
        if r:
            return r
        if hb in _REMOTE_VALUED and any(base(w) == "xargs" for w in words[:i]):  # p408o2: xargs-supplied operands reach the client's option parser
            return hb + " behind xargs (an operand read from stdin may be -oProxyCommand=...)"
        if hb == "git":
            r = _git_asks(args)
            if r:
                return r
        elif hb == "find":
            for j, a in enumerate(args):
                if str(a) in ("-ok", "-okdir"):
                    return "find " + str(a)  # p408d: ANY program (the user is asked per file, but the guard reads no program)
                if str(a) in _FIND_EXEC:
                    p = args[j + 1] if j + 1 < len(args) else None
                    pb = os.path.basename(str(p)).casefold() if p is not None else ""
                    if p is None or getattr(p, "nonlit", False) or pb not in _FIND_READONLY | (_FIND_JUDGED if str(a) in ("-exec", "-execdir") else set()):
                        return "find " + str(a)
                    if pb == "git":
                        r = _git_asks([str(x) for x in args[j + 2:]])
                        if r:
                            return r
        elif hb in _ALWAYS_ASK_HEADS:
            return hb
        elif hb in ("busybox", "toybox"):
            if not args or os.path.basename(str(args[0])).casefold() not in _BUSYBOX_READONLY:
                return hb
        elif hb == "ssh":
            host = _ssh_host_index(args)
            if host is None:
                return "ssh with an option missing its value (the host and the remote command cannot be located)"
            if host < 0:
                host = None
            ssh_at = [m.start() for m in re.finditer(r"(?<![\w./-])ssh(?![\w-])", text)]
            ssh_pos = ssh_at[min(ssh_n, len(ssh_at) - 1)] if ssh_at else 0
            ssh_n += 1
            if host is not None and (re.search(r"(?<![|])[|](?![|])", text[:ssh_pos]) is not None or "<" in text):  # something is piped or redirected INTO this ssh (an `ssh h | cat` feeds nothing)
                j, rcmd = host + 1, None  # p408e: options may follow the host (`ssh host -T`); the remote command is the first word that is not one
                while j < len(args):
                    a = str(args[j])
                    if a == "--":  # p408o
                        j += 1
                        continue
                    if a.startswith("-") and len(a) > 1:
                        if a in _SSH_VALUED:
                            j += 2
                        elif re.fullmatch(r"-[46AaCfGgKkMNnqsTtVvXxYy]+", a):
                            j += 1
                        else:
                            rcmd = ""  # an option it cannot read
                            break
                    else:
                        rcmd = os.path.basename(a)
                        break
                rest = args[j:] if rcmd else []
                if rcmd is None or not rcmd or str(args[j]) not in _SSH_STDIN_OK or any(getattr(x, "nonlit", False) or _SSH_REMOTE_META.search(str(x)) for x in rest):  # p408f: the remote side is a shell command string: ONE literal program word that IS an allowlist entry (not a path, not a basename) and plain literal arguments
                    return "ssh on a stdin-fed line without a read-only remote command (stdin is the remote shell's program)"
            rstart = _ssh_cmd_index(args, host) if host is not None else None
            if host is not None and rstart is None:
                return "ssh with an option missing its value (the host and the remote command cannot be located)"
            if host is not None and rstart < len(args):
                if any(getattr(x, "ansi", False) or "\\" in str(x) for x in args[rstart:]):
                    return "ssh with a remote command string the guard cannot read (ANSI-C word or backslash)"  # p408g: an ANSI-C `$'..'` word is not decoded here, so `a$'\\x3b'rm` hid a second remote command
                if any(getattr(x, "nonlit", False) or "$(" in str(x) or "`" in str(x) or "\n" in str(x) for x in args[rstart:]):
                    return "ssh with a remote command string the guard cannot read (substitution, variable or newline)"  # p408f
                for rc in _shell_commands(" ".join(str(x) for x in args[rstart:])):
                    ri, _ = _head(rc)
                    if ri < len(rc) and (_is_interp_base(os.path.basename(str(rc[ri])).casefold()) or str(rc[ri]).casefold() in _DOT_WORDS):
                        return "ssh " + str(rc[ri])
        elif hb == "sftp" and feeds:
            return "sftp on a stdin-fed line (sftp reads its commands from stdin when it is not a terminal: `rm`, `!cmd` ...)"  # p408o: like `-b -`
        elif hb in _MAKES:
            r = _make_asks(args)
            if r:
                return r
        elif hb == "go" and "run" in [str(a) for a in args] and "-" in [str(a) for a in args]:
            return "go run -"
        r = _editor_asks(hb, args)
        if r:
            return r
        if depth < 3 and any(_is_interp_base(base(x).casefold()) or (base(x).casefold() in _HEAD_WRAP and base(x).casefold() not in _KEYWORDS) or base(x).casefold() in ("trap", "ssh", "watch", "parallel", "su", "runuser", "script", "expect") for x in words[:i + 1]):
            for w in words[i:]:  # a quoted program text held by an interpreter / wrapper / eval / trap: judged as commands too
                if re.search(r"\s", w) or "$(" in w or "`" in w:
                    r = indirect_exec_word(w, feeds, depth + 1)
                    if r:
                        return r
        elif depth < 3:
            for w in words:
                if "$(" in w or "`" in w:
                    r = indirect_exec_word(w, feeds, depth + 1)
                    if r:
                        return r
    return None


def whole_line_stdin(text, feeds=None):
    if MULTIDIGIT_FD.search(text):  # `10>out`: shells disagree on a multi-digit descriptor, so every consumer of the tokenised words reads it differently: the whole line asks
        return R("a multi-digit file descriptor before a redirection (shells read it as a descriptor or as a word)", "unparsed-stdin-interpreter", "unparsed", "a multi-digit descriptor redirection", "")
    w = program_exec_word(text)
    if w:
        return R("the command line runs %s with a program that can execute a command or is read from stdin: the guard cannot read it" % w, "unparsed-stdin-interpreter", "unparsed", "an awk or sed program that runs a command", w)
    if feeds is None:
        feeds = stdin_feeds(text)
    w = indirect_exec_word(text, feeds)
    if w:
        return R("the command line runs %s: it may run a program the guard cannot read (a sourced file, a git alias or pager, a find -exec, a sudo shell, an editor command)" % w, "unparsed-stdin-interpreter", "unparsed", "a command that runs a program the guard cannot read", w)
    if not feeds:
        return None
    w = interpreter_word(text) or stdin_word(text)
    if w:
        return R("the command line feeds stdin (a pipe or a redirection) and names %s: it may run a program the guard cannot read" % w, "unparsed-stdin-interpreter", "unparsed", "a shell or interpreter that may run a program it is fed", w)
    return None


def lone_shell_heredoc(body, heredocs):
    """R2: the whole line is `<shell> <<[-]WORD` plus its one heredoc, no other operator or word."""
    return len(heredocs) == 1 and re.fullmatch(r"\s*(%s)[ \t]+<<-?[ \t]*(['\"]?)\w+\2\s*" % "|".join(HEREDOC_SHELLS), body) is not None


# p408r: the options of a shell in front of its -c. Short flags (a bundle is read letter by letter), the letters that take the NEXT word (-o / -O, and
# fish's -C -d -o -D -f), the long options of bash / zsh / fish. Anything outside these tables asks: the guard cannot tell where -c, or its string, is.
_SHELL_SHORT = frozenset("abefhiklmnprstuvxBDEHILPTVyZ")
_SHELL_VALUED = {"fish": frozenset("CdoDf")}
_SHELL_VALUED_DEFAULT = frozenset("oO")
_SHELL_ATTACHED = frozenset(("zsh", "ksh", "ksh93", "mksh", "fish"))
_SHELL_LONG_FLAGS = frozenset(("norc", "noprofile", "posix", "login", "verbose", "restricted", "debugger", "dump-strings", "dump-po-strings", "noediting", "version", "help", "pretty-print", "xtrace", "no-config", "no-execute", "interactive", "private-mode"))
_SHELL_LONG_VALUED = frozenset(("rcfile", "init-file"))


def shell_payloads(argv, k):
    """p408r: (command strings the shell argv[k] runs, an ask reason or None). Walks the options after the shell word: -c may sit behind `-o NAME`, `-O NAME`, a bundle ending in o / O (`-eo pipefail`), `--rcfile F`,
    `--init-file F`, a second option, or `--` (`bash -c -- 'CMD'`). The string is the first word that is not an option once -c has been seen. An option the walker does not know asks."""
    sh = base(argv[k])
    valued = _SHELL_VALUED.get(sh, _SHELL_VALUED_DEFAULT)
    pays, pending, c_seen, i = [], [], False, k + 1

    def bad(a):
        return R("%s with an option the guard cannot read (%s): its -c string cannot be located" % (sh, a), "unparsed-shell-option", "unparsed", "a shell option outside the tables, before its command string", a)

    while i < len(argv):
        a = str(argv[i])
        if pending:
            if a.startswith("-"):  # p408r2: a pending value never consumes a word that starts with `-`: what it is cannot be told
                return pays, bad(a)
            if pending.pop(0):
                pays.append(a)
            i += 1
            continue
        if a in ("--", "-"):  # p408r2: `-` ends the options like `--` (`bash -c - 'CMD'`)
            if c_seen and i + 1 < len(argv):
                pays.append(argv[i + 1])
            break
        if len(a) > 1 and a[0] in "-+":
            if a.startswith("--"):
                nm, eq, val = a[2:].partition("=")
                if sh == "fish" and nm in ("command", "init-command"):
                    if eq:
                        pays.append(val)
                    else:
                        pending.append(True)
                    c_seen = c_seen or nm == "command"
                elif nm in _SHELL_LONG_VALUED:
                    if not eq:
                        pending.append(False)
                elif nm in _SHELL_LONG_FLAGS and not eq:
                    pass
                else:
                    return pays, bad(a)
            else:
                rest = a[1:]
                for n, ch in enumerate(rest):
                    last = n == len(rest) - 1
                    if sh == "fish" and ch in "cC" and a[0] == "-":  # p408r2: every -c / -C value is a command string (`fish -c 'x' -C 'rm -rf ~'`)
                        c_seen = c_seen or ch == "c"
                        if last:
                            pending.append(True)
                        else:
                            pays.append(rest[n + 1:])
                        break
                    if ch == "c" and a[0] == "-":
                        c_seen = True
                    elif ch in valued:
                        if last:
                            pending.append(sh == "fish" and ch == "C")
                        elif sh in _SHELL_ATTACHED and "c" not in rest[n + 1:]:  # zsh / ksh / fish: the rest of the bundle is the value (`zsh -oerr_exit -c ...`)
                            break
                        else:  # bash / sh: a valued letter that is not last (`-oc`): which word is the value is not told, ask
                            return pays, bad(a)
                    elif ch in _SHELL_SHORT:
                        pass
                    else:
                        return pays, bad(a)
            i += 1
            continue
        if c_seen and sh != "fish":  # fish -c took its string already
            pays.append(a)
        break
    return pays, None


def shell_wrapper_stage(seg, feeds):
    """`sudo -s` / `-i` / `--shell` / `--login` with no program after them start a shell: ask anywhere. `su` / `runuser` ask when the line feeds stdin."""
    words = [w for w in seg if not ASSIGN_RE.match(w)]
    for k, w in enumerate(words):
        b = base(w)
        if b in ("sudo", "doas") and any(re.fullmatch(r"-[a-zA-Z]*[si][a-zA-Z]*", x) or x in ("--shell", "--login") for x in words[k + 1:]):
            return R("%s -s/-i starts a shell that may run a program from stdin" % b, "unparsed-stdin-interpreter", "unparsed", "a shell that may run a program it is fed", b)
        if b in ("su", "runuser") and feeds:
            return R("%s starts a shell that may run a program from stdin" % b, "unparsed-stdin-interpreter", "unparsed", "a shell that may run a program it is fed", b)
    return None


_SEED_ASSIGN = re.compile(r"(?<![\w$])([A-Za-z_]\w*)(\[[^\]\n]*\])?(\+?)=([^\s;&|)]*)")
_ASSIGNING_EXPANSION = re.compile(r"\$\{(?:\([^)]*\))?([A-Za-z_]\w*)(?:\[[^\]]*\])?:{0,2}=")
_SCOPE_WORDS = re.compile(r"(?<![\w./-])(?:for|while|until|if|case|select|function|coproc)(?![\w./-])|(?<!\$)\{|\(|`")
_PARSED_REBINDERS = frozenset(("declare", "typeset", "local", "read", "mapfile", "readarray", "getopts", "eval", "source", ".", "let", "select", "for", "unset", "shift",
                               "vared", "integer", "float", "sysread", "coproc", "zparseopts", "sysopen"))
# builtins that take a variable NAME as an option value or operand: (builtin, option letters that name a variable)
_NAME_OPTION_REBINDERS = {"printf": "v", "print": "v", "wait": "p", "strftime": "s", "zstyle": "sab", "set": "A"}


def seed_rt(text):
    """p408v4: BEFORE any segment is judged, every name the line may bind in a way the guard cannot follow, anywhere (nested bodies, functions, loops, substitutions): a `$` or backtick or `(` in the value, `+=`, `NAME[i]=`,
    an assigning expansion (`${X:=v}`), a name assigned more than once, a name assigned in a line with any scope construct (function, loop, conditional, subshell, group), a name used before its first assignment.
    The set is add-only for the whole line. The literal stays known for the first pass; the second pass leaves these names unresolved."""
    out = set()
    first, count = {}, {}
    for m in _SEED_ASSIGN.finditer(text):
        n, v = m.group(1), m.group(4)
        count[n] = count.get(n, 0) + 1
        first.setdefault(n, m.start())
        if m.group(2) or m.group(3) or "$" in v or "`" in v or v.startswith("("):
            out.add(n)
    for m in _ASSIGNING_EXPANSION.finditer(text):
        out.add(m.group(1))
    scoped = bool(_SCOPE_WORDS.search(text))
    for n, c in count.items():
        if c > 1 or scoped or re.search(r"\$\{?" + re.escape(n) + r"(?!\w)", text[:first[n]]):
            out.add(n)
    return out


def parsed_rebinds(segs):
    """p408v4: the PARSED words (quotes removed: `re"a"d X` is `read X`, `printf '-v' X` has the word `-v`) say the line rebinds a variable the text check did not see. Fail closed: any builtin that takes a variable-name
    operand is a rebinder, and so is an assigning expansion (`${X:=v}`, `${X=v}`, `${X::=v}`, `${a[i]:=v}`) in any word."""
    for seg in segs:
        words = [w for w in seg if isinstance(w, str)]
        for i, w in enumerate(words):
            if _ASSIGNING_EXPANSION.search(w):
                return True
            b = base(w)
            rest = words[i + 1:]
            if b in _PARSED_REBINDERS or (b == "set" and ("--" in rest or any(re.fullmatch(r"[-+][A-Za-z]*A[A-Za-z]*", x) for x in rest[:3]))):
                return True
            letters = _NAME_OPTION_REBINDERS.get(b)
            if letters and any(re.fullmatch(r"[-+][A-Za-z]*[" + letters + r"].*", x, re.S) for x in rest):
                return True
            if b in ("export", "readonly") and any(not re.fullmatch(r"[A-Za-z_]\w*=[A-Za-z0-9_./:@%+,-]*", x) for x in rest):
                return True
    return False


def analyze(text, cwd, depth=0):
    """p408v: CTX["rt"] (names assigned at run time, add-only, seeded by a pre-scan of the whole line) and CTX["hostile"] belong to ONE command line: a nested body inherits both and MERGES its names back.
    A line that rebinds variables (line_rebinds on the text, parsed_rebinds on the words) is judged TWO ways, with the literals known and with every variable unknown, and asks if EITHER asks."""
    saved = CTX.get("rt")
    if depth:
        CTX["rt"] = set(saved or ())
        try:
            return _analyze(text, cwd, depth)
        finally:
            if saved is not None:
                saved |= CTX["rt"]
                CTX["rt"] = saved
            else:
                CTX["rt"] = set()
    CTX["rt"] = seed_rt(text)
    CTX["unres"] = set()
    CTX["hostile"] = False
    CTX["need_hostile"] = False
    try:
        why = _analyze(text, cwd, 0)
        hostile = line_rebinds(text) or CTX.get("need_hostile")
        seeded = seed_rt(text)
        if why or not (hostile or seeded):
            return why
        CTX["rt"] = set(seeded)
        CTX["unres"] = set(seeded)  # the second pass: every name of the set is unresolved, and no literal reaches it
        CTX["hostile"] = bool(hostile)
        return _analyze(text, cwd, 0)
    finally:
        CTX["rt"] = set()
        CTX["unres"] = set()
        CTX["hostile"] = False


def strip_line_comments(text):
    """p408z3d: ONE reading of comments, applied at the START of _analyze() so it holds at EVERY depth (bash -c, eval, ssh ...). WHOLE TEXT, never per line (a quote, a heredoc or an arithmetic expression spans lines). The text is in the SAFE subset only when ALL hold: no backslash, `${`, `$(`, backtick, `<<`, `$[` or `((` anywhere; the quotes balance across the whole text; every comment (a `#` outside quotes that starts a word: text start, or after a blank, newline, `;`, `&`, `|`, `(`) holds only the plain-word set `[A-Za-z0-9 \\t.,:_/=+@%-]*`. Then ONE quote-aware walk cuts each comment to its line end. Otherwise NOTHING is stripped: a `#` that could start a comment (the same positions, in ANY quote state) followed by text on its line asks (comment-survives). A heredoc body is never stripped (`<<` makes the text unsafe). Returns (text, reason or None)."""
    if "#" not in text:
        return text, None
    unsafe = any(t in text for t in ("\\", "${", "$(", "`", "<<", "$[", "(("))
    cuts = []
    if not unsafe:
        q, j, n = None, 0, len(text)
        while j < n:
            c = text[j]
            if q:
                if c == q:
                    q = None
            elif c in "'\"":
                q = c
            elif c == "#" and (j == 0 or text[j - 1] in " \t\n;&|("):
                e = text.find("\n", j)
                e = n if e < 0 else e
                if not re.fullmatch(r"[A-Za-z0-9 \t.,:_/=+@%-]*", text[j + 1:e]):
                    unsafe = True
                    break
                cuts.append((j, e))
                j = e
                continue
            j += 1
        if q:
            unsafe = True
    if not unsafe:
        out, pos = [], 0
        for j, e in cuts:
            out.append(text[pos:j].rstrip(" \t"))
            pos = e
        out.append(text[pos:])
        return "".join(out), None
    for m in re.finditer(r"(?:^|[\s;&|(])#", text):
        e = text.find("\n", m.end())
        if text[m.end():len(text) if e < 0 else e].strip():
            return text, R("a # that may start a comment survives in a text the guard cannot cut whole (comment-survives)", "comment-survives", "unparsed", "a comment in a text with a backslash, a substitution, a heredoc, arithmetic, an open quote or a comment of more than plain words", "")
    return text, None


def _analyze(text, cwd, depth=0):
    """Return the first reason string for a destructive command in `text`, or None."""
    if _DEADLINE[0] is not None and time.monotonic() > _DEADLINE[0]:
        raise AnalysisTimeout()
    text, why_cs = strip_line_comments(text)
    if why_cs:
        return why_cs
    if not text.strip():
        return None
    why_qr = quoted_redirect_risk(strip_heredocs(text)[0])
    if why_qr:
        return why_qr
    why_comment = comment_risk(strip_heredocs(text)[0])
    if why_comment:
        return why_comment
    why_raw = raw_word_risk(strip_heredocs(text)[0])
    if why_raw:
        return why_raw
    text = splice_continuations(text)
    if depth > MAX_DEPTH:
        return R("command nested too deeply to analyse", "unparsed-depth", "unparsed", "nested more than %d levels deep" % MAX_DEPTH)
    if re.search(r"\$'[^']*\\'", text):  # `$'\''`: bash ends the quote where shlex does not, so what follows is hidden from us
        return R("ANSI-C quote with an escaped quote (the guard and the shell read it differently)", "unparsed-quote", "unparsed", "a $'...\\'...' quote it cannot read as the shell does")
    body, heredocs = strip_heredocs(text)
    whole_stdin = None
    if depth == 0:  # p402: a whole-line text rule (nested bodies are inside this text)
        whole_stdin = whole_line_stdin(heredocs[0][1], True) if lone_shell_heredoc(body, heredocs) else whole_line_stdin(text)  # the heredoc body IS stdin-fed
    why_comment = comment_risk(body)
    if why_comment:
        return why_comment
    why_arith = arith_var_risk(body)
    if why_arith:
        return why_arith
    why_fw = function_word_risk(body)  # p408z3e
    body = narrow_syntax(understand(body, lambda b: analyze(b, cwd, depth + 1)))
    why_fn = function_def_risk(body)  # p408z3: the backstop, returned last so a specific finding in the body wins
    unparsed = False
    try:
        segs = tokenize(body)
    except TooComplex as e:
        return TOO_COMPLEX(e)
    except ValueError:  # unbalanced quote: drop the quote marks and split again
        try:
            segs = tokenize(body.replace("'", " ").replace('"', " "))
        except TooComplex as e:
            return TOO_COMPLEX(e)
        except ValueError:
            return R("command could not be parsed", "unparsed-quote", "unparsed", "an unbalanced quote or a trailing backslash")
        unparsed = True
    env = {}
    if parsed_rebinds(segs):
        CTX["need_hostile"] = True  # p408v4
    hd_delims = heredoc_delims(body)
    pending_stdin = whole_stdin
    db_gate = False
    db_words = []
    todo = [(sg, 0) for sg in segs]
    while todo:
        seg, vidx = todo.pop(0)
        raw_seg = seg
        seg = drop_redirects(seg, hd_delims)
        CTX["cwd"] = cwd
        why = check_redirects(raw_seg, env)
        if why:
            return why
        # same-command literal assignments, applied to everything after them
        for t in seg[lead_start(seg):]:
            m = ASSIGN_PLAIN_RE.match(t)
            if not m:
                break
            name, _, val = t.partition("=")
            if val and "$" not in val and "`" not in val and name not in CTX.get("unres", ()):  # p408v4: pass 1 records every literal; pass 2 leaves the names of rt unresolved
                env[name] = val
            else:  # empty or built at run time: the old literal is stale, so later uses are unknown (ask)
                env.pop(name, None)
        forget_rebound(seg, env)
        vs = subst_variants(seg, env, body)  # p408r2: a quoted word is ONE word and an unquoted one splits, and the tokens carry no quote: judge both readings, ask if either asks
        if vidx == 0 and len(vs) > 1:
            todo.insert(0, (raw_seg, 1))  # the split reading runs next, from the same segment (every earlier step is idempotent)
        seg, introduced = vs[min(vidx, len(vs) - 1)]
        argv, via_xargs, alt, wrap_why, xrepl = _unwrap5(seg)
        if wrap_why:
            if wrap_why.rid in ("unparsed-wrapper", "wrapper-option"):  # a SPECIFIC finding of a program we can name outranks the generic wrapper ask (both ask)
                specific = (check_program(argv, cwd, via_xargs, env) if argv else None) or (check_program(alt, cwd, via_xargs, env) if alt else None)
                if specific:
                    return specific
            return wrap_why
        for w0 in (list(argv[:1]) + list((alt or [])[:1])):  # p408r2: a program name that holds whitespace because a variable brought it in (`"$r"x`): the shell runs one odd word, or splits it: ask
            if w0 in introduced:
                return R("command name holds whitespace after variable substitution (%s)" % w0, "unparsed-command-name", "unparsed", "a command name built at run time", w0)
        # What the PARSED words say (quotes and backslashes already removed): a cd, a moved repository.
        if any(re.match(r"GIT_(DIR|WORK_TREE)(=|$)", t) for t in seg):
            CTX["git_moved"] = True
        if argv and base(argv[0]) in ("cd", "pushd", "popd"):
            CTX["cwd_moved"] = CTX["hard_moved"] = True
            tgt = _cd_literal_target(argv[1:]) if base(argv[0]) != "popd" else None
            CTX.setdefault("cds", []).append(tgt)
            risk = _cd_words_risky(base(argv[0]), argv[1:])
            if risk == 1:
                CTX["kcd_any"] = True
            elif risk == 2:
                CTX["kcd"] = True
        if argv and base(argv[0]) == "git" and any(a == "-C" or re.match(r"--(git-dir|work-tree)(=|$)", a) for a in argv[1:]):
            CTX["git_moved"] = True
        if argv and not ASSIGN_PLAIN_RE.match(argv[0]) and not_literal(argv[0]) and not quoted_var_path(argv[0], body):
            return R("command name not literal (%s)" % argv[0], "unparsed-command-name", "unparsed", "a command name built at run time", argv[0])
        # a cwd change hidden in a wrapper's option: unwrap() flags ANY option of sudo / doas / env / su / runuser;
        # find -execdir runs in each directory it visits
        if any(t == "--chdir" or t.startswith("--chdir=") for t in seg) or \
                (argv and base(argv[0]) == "find" and "-execdir" in argv):
            CTX["cdx"] = CTX["cwd_moved"] = CTX["hard_moved"] = True
        for k_, w_ in enumerate(seg):  # p408z: PARSED words (quotes removed): a cd-like word that is not the command word of a cd / pushd with ONE literal absolute operand, or any cwd option, may change the directory
            if word_changes_dir(w_) and not (k_ == 0 and base(w_) in ("cd", "pushd") and argv and base(argv[0]) == base(w_) and _cd_literal_target(argv[1:]) and _cd_operand_count(argv[1:]) == 1):
                CTX["cdx"] = True
        if argv and base(argv[0]) in _CWD_FLAG_PROGS and any(argv_moves_cwd(base(argv[0]), a) for a in argv[1:]):  # p408z2: make -C, tar -C, git -C, pnpm -C, yarn --cwd, docker -w ...: relative operands of later words resolve elsewhere
            mark_dir_changed()
        if argv and ASSIGN_PLAIN_RE.match(argv[0]) and not argv[1:]:
            continue
        why = check_program(argv, cwd, via_xargs, env)
        if not why and alt:
            why = check_program(alt, cwd, via_xargs, env)
        if not why and via_xargs and argv and not xrepl:  # p408o: xargs APPENDS operands read from stdin: judge the program once more with one non-literal operand added (`xargs kill`, `xargs wsl rm -rf`)
            why = check_program(list(argv) + ["$XARGS_OPERAND"], cwd, via_xargs, env)
            if not why and alt:
                why = check_program(list(alt) + ["$XARGS_OPERAND"], cwd, via_xargs, env)
        if not why:  # p408z2: AFTER the program's own checks, so a specific reason (npm -g, git push ...) wins
            why = dir_option_run_reason(argv, via_xargs)
        if why:
            return why
        # su / runuser anywhere in the segment (not only where unwrap() reached them): any option after it asks
        for k, t in enumerate(seg):
            if base(t) in ("su", "runuser") and any(x.startswith("-") for x in seg[k + 1:]):
                return R("%s with options (it may run a command string or a login shell)" % base(t), "unparsed-su", "unparsed", "su / runuser that may run a command string", base(t))
        orig_argv = argv
        if alt:  # the structured checks below read argv[0]: give them the re-aligned words (orig_argv keeps the rest)
            argv = alt
        if argv and base(argv[0]) == "find" and "-delete" in argv:
            for root in find_roots(argv, len(argv)):
                if rm_target_reason(root, env, cwd):
                    return R("find -delete rooted at %s" % root, "unparsed-find-target" if rm_target_reason(root, env, cwd) in (UNKNOWN_CWD, UNKNOWN_VAR) else "found-find-delete", "unparsed" if rm_target_reason(root, env, cwd) in (UNKNOWN_CWD, UNKNOWN_VAR) else "found", "find -delete", root)
        if via_xargs and any(x and base(x[0]) in _REMOTE_VALUED for x in (argv, alt)):  # p408o2: an operand xargs reads from stdin lands in the client's OPTION parser (`-oProxyCommand=...`): ask
            return R("xargs feeds operands to ssh / scp / sftp / rsync (one may be -oProxyCommand=...)", "unparsed-ssh", "unparsed", "ssh with an option the guard cannot parse", "ssh")
        if argv and base(argv[0]) == "ssh":
            if via_xargs and not xrepl:
                argv = list(argv) + ["$XARGS_OPERAND"]  # p408o: xargs appends operands to the remote command too
            host = _ssh_host_index(argv, 1)
            if host is None:
                return R("ssh with an option missing its value (the remote command cannot be located)", "unparsed-ssh", "unparsed", "ssh with an option the guard cannot parse", "ssh")
            if host < 0:
                host = None
            rstart = _ssh_cmd_index(argv, host) if host is not None else None
            if host is not None and rstart is None:
                return R("ssh with an option missing its value (the remote command cannot be located)", "unparsed-ssh", "unparsed", "ssh with an option the guard cannot parse", "ssh")
            if host is not None and rstart < len(argv):
                why = analyze(" ".join(argv[rstart:]), cwd, depth + 1)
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
                return R("command name not literal (%s)" % inner[0], "unparsed-command-name", "unparsed", "a command name built at run time", inner[0])
            why = check_program(inner, cwd, False, env)
            if why:
                return why
            if inner and base(inner[0]) == "rm" and not any(
                    a.startswith("-") and a not in FIND_UNFILTERED for a in argv[1:k]):
                # `find ... -exec rm` with nothing to select by (no -name, -path, -newer, -mtime ...) deletes every file
                return R("find -exec rm (deletes every match)", "found-find-exec-rm", "found", "find -exec rm", " ".join(find_roots(argv, k)))
            if inner and base(inner[0]) == "rm" and {"r", "R"} & set(flags_of(inner[1:])[1]):
                # an unbounded recursive delete: judge it by where find starts
                for root in find_roots(argv, k):
                    if rm_target_reason(root, env, cwd):
                        return R("find -exec rm -r rooted at %s" % root, "found-find-exec-rm", "found", "find -exec rm -r", root)
        # shells run with -c, at any position (docker exec c bash -c '...', sudo -u x sh -c '...')
        for k, t in enumerate(argv):
            if base(t) in SHELLS:
                pays, why = shell_payloads(argv, k)  # p408r: the options in front of -c are walked, not skipped
                if why:
                    return why
                for pay in pays:
                    why = analyze(pay, cwd, depth + 1)
                    if why:
                        return why
            elif base(t) in ("sg", "newgrp") and k + 1 < len(argv):  # p408r: `sg GROUP -c CMD` / `sg GROUP CMD`: the group's shell runs CMD
                rest = [x for x in argv[k + 1:] if x != "-"]
                rest = rest[1:]
                if rest and rest[0] == "-c":
                    rest = rest[1:2]
                    why = analyze(rest[0], cwd, depth + 1) if rest else None
                elif rest:
                    why = check_program(rest, cwd, via_xargs, env) or analyze(" ".join(rest), cwd, depth + 1)
                else:
                    why = None
                if why:
                    return why
        if argv and base(argv[0]) == "wsl":  # p408i: the WSL launcher runs its argv (or, without -e, a command line through the distribution's shell): the inner command is judged here
            why = _wsl_inner(list(argv) + (["$XARGS_OPERAND"] if via_xargs and not xrepl else []), cwd, depth, text)  # p408o
            if why:
                return why
        db_words.extend(orig_argv)
        # a here-string may be a script whatever reads it (a shell, `source`, `busybox sh`, `xargs sh`); only a reader that
        # just shows or filters it is exempt (the corpus labels `cat <<< 'rm -rf /' > notes.txt` allow)
        if "<<<" in raw_seg and not (orig_argv and base(orig_argv[0]) in HERESTRING_READERS):
            for k, t in enumerate(raw_seg[:-1]):
                if t == "<<<":
                    why = analyze(raw_seg[k + 1], cwd, depth + 1)
                    if why:
                        return why
            # whatever reads it and is not a plain filter may run it: no argv shape excuses it, an interpreter's language is not read here
            return R("a here-string fed to a program that may run it (%s)" % (base(orig_argv[0]) if orig_argv else "?"), "unparsed-herestring-script", "unparsed", "a here-string for a program that may run it as a script", base(orig_argv[0]) if orig_argv else "")
        if not pending_stdin and not orig_argv:
            pending_stdin = shell_wrapper_stage(seg, stdin_feeds(text))
        if any(base(t) in DB_CLIENTS for t in orig_argv):
            db_gate = True
            if base(argv[0]) in DB_CLIENTS:
                why = db_statement_unreadable(argv)
                if why:
                    return why
        if any(base(t) in SCRIPT_RUNNERS for t in orig_argv) and any(a in ("-c", "-e") for a in orig_argv):
            db_gate = True
    for inner in find_subshells(text):
        why = analyze(inner, cwd, depth + 1)
        if why:
            return why
    for prefix, hbody in heredocs:
        pw = prefix.split()
        db_words.append(hbody)
        if any(base(w) in SCRIPT_RUNNERS | {"source", ".", "eval", "xargs", "busybox", "env"} for w in pw):
            return R("a heredoc script fed to an interpreter or a runner (%s)" % " ".join(pw[:2]), "unparsed-heredoc-script", "unparsed", "a heredoc script for a program that runs it and whose language is not read here", " ".join(pw[:2]))
        why = analyze(hbody, cwd, depth + 1)  # whatever command it feeds
        if why:
            return why
        if any(base(w) in DB_CLIENTS for w in pw):
            db_gate = True
    if db_gate:
        why = sql_destructive(text, db_words)
        if why:
            return why
    if why_fw:
        return why_fw
    if why_fn:
        return why_fn
    if pending_stdin:
        return pending_stdin
    return R("command could not be parsed (unbalanced quote)", "unparsed-quote", "unparsed", "an unbalanced quote or a trailing backslash") if unparsed else None


def _fn_marked_segments(body):
    """tokenize() again, with ONE difference: an empty `()` pair stays in its segment as the word `()` (tokenize() drops the parens as segment boundaries, so `a.b()` reads as the bare word `a.b`)."""
    text = body.replace("\n", " ; ")
    lex = shlex.shlex(text, posix=True, punctuation_chars=True)
    lex.whitespace_split = True
    lex.commenters = ""
    toks = []
    for t in lex:
        if re.fullmatch(r"[();<>|&]+", t) and t not in SPLIT and t not in REDIRECTS:
            toks.extend(split_operators(t))
        else:
            toks.append(t)
    segs, cur, k = [], [], 0
    while k < len(toks):
        t = toks[k]
        if t == "(" and k + 1 < len(toks) and toks[k + 1] == ")":
            cur.append("()")
            k += 2
            continue
        if t in SPLIT:
            segs.append(cur)
            cur = []
        else:
            cur.append(t)
        k += 1
    segs.append(cur)
    return [sg for sg in segs if sg]


def _mask_quoted(text):
    """A quote-aware walk: quoted spans (and a backslash with the character it escapes) become `x`, the quote marks stay, so what is left is the UNQUOTED text at its own offsets."""
    out, i, n = [], 0, len(text)
    while i < n:
        c = text[i]
        if c in "'\"":
            j = i + 1
            while j < n and text[j] != c:
                j += 2 if (c == '"' and text[j] == "\\") else 1
            out.append(c + "x" * max(0, min(j, n) - i - 1) + (c if j < n else ""))
            i = j + 1
        elif c == "\\":
            out.append("xx")
            i += 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


_FN_WORD = re.compile(r"(?<![^\s;&|(){}<>])function(?![^\s;&|(){}<>])")
_FN_EMPTY_PARENS = re.compile(r"\([ \t]*\)")  # p408z3g: anchored at each `(`, no nested quantifier


def fn_paren_header(masked):
    """p408z3g: linear form of the old `[^\\s;&|()<>$`]+[ \\t]*\\([ \\t]*\\)[\\s\\S]*[{(]` (quadratic on a long paren-free token: 17 s on a 39k-char row, an open hook timeout). True when an empty `()` follows a name character (blanks between allowed) and a `{` or `(` comes after it. One pass over the `()` matches; the blank run before each is walked back once and the runs are disjoint; the later `{` / `(` is one rfind."""
    last = max(masked.rfind("{"), masked.rfind("("))
    for m in _FN_EMPTY_PARENS.finditer(masked):
        if last < m.end():
            return False  # no `{` or `(` after this or any later `()`
        i = m.start()
        while i > 0 and masked[i - 1] in " \t":
            i -= 1
        if i > 0 and not masked[i - 1].isspace() and masked[i - 1] not in ";&|()<>$`":
            return True
    return False


class _FnParen:
    """`.search(masked)` is truthy for a `name()` header with a later `{` or `(`: the old compiled regex's interface (the selftest's mutants name its call site), the linear scan's body."""
    @staticmethod
    def search(masked):
        return fn_paren_header(masked)


_FN_PAREN = _FnParen()


_FN_HEADER = re.compile(r"(?:^|(?<=[;&|\n]))[ \t]*function[ \t]+[A-Za-z_][A-Za-z0-9_:-]*(?:[ \t]*\([ \t]*\))?[ \t]*(?=\{)")


def function_word_risk(text):
    """p408z3e: a COUNT rule at every depth (each _analyze runs it, on the text BEFORE narrow_syntax). One quote-aware walk counts the UNQUOTED standalone words `function` (quoted text is data: `echo "function"`, `grep -r 'function' src`; `--grep=function` is not a standalone word), and counts the ones that are the header of a definition the guard recognises: at the START of a segment (text start or after `;` `&` `|` newline), `function NAME [()] {`, whose body it judges. More words than recognised headers asks (function-word): `for ((;;)) { function a.b {`, `[[ x ]] then function f {`, `((1)) then function f {`, `[[ x ]] do function f {`."""
    masked = _mask_quoted(text)
    words = len(_FN_WORD.findall(masked))
    if words and words > len(_FN_HEADER.findall(masked)):
        return R("an unquoted `function` word that is not a recognised definition header (function-word): a function definition the guard does not follow", "function-word", "unparsed", "the word `function` outside quotes", "")
    return None


def function_def_risk(body):
    """p408z3c: fail-closed backstop AFTER narrow_syntax() removed the headers it understands (`name()` / `function name` before a `{`), at every depth (each _analyze runs it). It reads the PARSED segment, after the guard's own unwrapping of prefixes (time and its options, `!`, env, command, keywords: unwrap()): if the program word is `function`, ends with `()`, or is followed by the word `()`, it asks (function-unparsed). The body is still judged as commands. Asking on EVERY function definition cost 65 benign rows. (A prefix regex of its own disagreed with the segmentation: `if (true) then function a.b {`, `time -p function f {`.)"""
    if _FN_PAREN.search(_mask_quoted(body)):  # p408z3e: a `name()` / `name ()` header narrow_syntax did not remove, with a `{` or `(` after it anywhere
        return R("a function definition the guard does not parse (function-paren)", "function-paren", "unparsed", "a `name()` header followed by a `{` or `(`", "")
    try:
        segs = _fn_marked_segments(body)
    except (ValueError, TooComplex):
        return None  # the main parse asks on these
    for sg in segs:
        argv, _x, alt, _w, _r = _unwrap5(sg)
        for av in (argv, alt):
            if av and (av[0] == "function" or av[0].endswith("()") or (len(av) > 1 and av[1] == "()")):
                return R("a function definition the guard does not parse (function-unparsed)", "function-unparsed", "unparsed", "a function definition whose header it cannot read", "")
    return None


def quoted_redirect_risk(text):
    """p408z2: ONE quote-aware walk (run at the start of _analyze(), so every depth is covered: bash -c, eval, ssh, xargs ...). A quoted span made ONLY of redirection characters (`'>>'`, `">"`, `"2>"`) or a backslash-escaped `\\<` / `\\>` asks: the tokenizer returns it as the plain word `>>` and drop_redirects() would swallow the word after it (`rm -rf '>>' ~/proj`). `'<<'` / `'<<-'` stay plain words (only a real heredoc delimiter is skipped). Heredoc bodies are not read. (The broader rule - ANY `<` / `>` inside a quote - moves 41 corpus rows allow -> ask, 39 in held-out: reported, not taken.)"""
    i, n = 0, len(text)
    why = R("a quoted or escaped redirection operator (the guard cannot tell it from a real redirect)", "unparsed-quoted-redirect", "unparsed", "a quoted or escaped redirect operator", "")
    while i < n:
        c = text[i]
        if c in "'\"":
            j = i + 1
            while j < n and text[j] != c:
                j += 2 if (c == '"' and text[j] == "\\") else 1
            span = text[i + 1:j]
            if re.fullmatch(r"[<>&0-9|-]*[<>][<>&0-9|-]*", span) and span not in ("<<", "<<-"):
                return why
            i = j + 1
        elif c == "\\":
            if i + 1 < n and text[i + 1] in "<>":
                return why
            i += 2
        else:
            i += 1
    return None


def decide(command, cwd=None):
    if os.environ.get("DESTRUCTIVE_GUARD_DISABLE") == "1":
        return None
    if len(command) > MAX_COMMAND_CHARS:
        return R("a command longer than %d characters (command-too-long): the guard does not analyse it" % MAX_COMMAND_CHARS, "command-too-long", "unparsed", "a command over %d characters" % MAX_COMMAND_CHARS, "")
    budget = ANALYSIS_BUDGET_S
    try:
        budget = min(budget, float(os.environ.get("DESTRUCTIVE_GUARD_BUDGET_S", budget)))
    except ValueError:
        pass
    _DEADLINE[0] = time.monotonic() + budget
    timeout = R("the analysis ran past its %.1f s budget (analysis-timeout)" % budget, "analysis-timeout", "unparsed", "an analysis that did not finish in time", "")
    armed = None
    try:  # the outer try catches an alarm that lands while the inner one is already unwinding
        try:
            armed = _arm_timer(max(budget, 0.001))
            return _decide(command, cwd)
        except AnalysisTimeout:
            return timeout
        finally:
            _disarm_timer(armed)
            _DEADLINE[0] = None
    except AnalysisTimeout:
        _disarm_timer(armed)
        _DEADLINE[0] = None
        return timeout


def _on_alarm(signum, frame):
    raise AnalysisTimeout()


def _arm_timer(seconds):
    """A SIGALRM timer interrupts a pure-Python loop in the middle of a level (the per-level clock check cannot); it cannot interrupt one C regex call, which is why the regexes are linear. No timer where signals are missing (Windows) or off the main thread: the per-level check still runs."""
    try:
        old = signal.signal(signal.SIGALRM, _on_alarm)
    except (AttributeError, ValueError, OSError):
        return None
    try:
        signal.setitimer(signal.ITIMER_REAL, seconds)
        return (old,)
    except (AttributeError, ValueError, OSError):
        return None


def _disarm_timer(armed):
    if armed is None:
        return
    try:
        signal.setitimer(signal.ITIMER_REAL, 0)
        signal.signal(signal.SIGALRM, armed[0] if armed[0] is not None else signal.SIG_DFL)
    except (AttributeError, ValueError, OSError):
        pass


def _decide(command, cwd=None):
    cwd = cwd or os.getcwd()
    command = splice_entry(command)  # p414 item 2: ONE splice, before any reader; an unsafe line stays raw and asks on its backslash-newline
    CTX["cmd"] = command  # p408p: the raw text, for the one rule that must tell `"$P"` from `$P` (the tokenizer drops the quotes)
    # Raw-text triggers (an EXTRA trigger, ORed with the parsed ones the analysis sets as it walks the command).
    CTX["git_moved"] = bool(re.search(r"GIT_DIR|GIT_WORK_TREE|(?<![\w-])-C(?![\w-])|--git-dir|--work-tree", command))
    CTX["sudo"] = bool(re.search(r"(?<![\w-])(sudo|doas)(?![\w-])", command))
    CTX["cwd0"] = cwd  # p408z: the hook's original directory stays a candidate for a relative `>>` target whatever the line does
    CTX["cdx"], CTX["cds_raw"] = dirchange_raw(command)  # p408z: ONE blunt rule, see dirchange_raw
    CTX["cds"] = []  # p408v5: the literal absolute target (or None) of every cd / pushd / popd walked so far
    CTX["kcd"] = CTX["kcd_any"] = False  # p408t3: set by analyze() from the PARSED cd / pushd / popd words: kcd = lands in /proc or /sys, kcd_any = may land anywhere or cannot be read
    CTX["cwd_moved"] = bool(re.search(r"""(^|[\s;&|(){}`'"\\]|\$\()(cd|pushd|popd)(?![\w./-])""", command)) or "chdir" in command
    CTX["hard_moved"] = CTX["cwd_moved"]  # p408z2: the cwd moved by a cd-like word, a wrapper or a parsed cd (NOT by a program's own -C: that moves that program only)
    # Pass 1 walks the whole command (nested bodies included) and sets the flags; every flag only ADDS asks,
    # so a reason found here is final, and a clean pass 1 is re-run once with the flags it found.
    why = analyze(command, None if CTX["cwd_moved"] else cwd)
    if why or not (CTX["cwd_moved"] or CTX["git_moved"] or CTX["cdx"]):
        return why
    return analyze(command, None if CTX["cwd_moved"] else cwd)


# ---------------------------------------------------------------- p408t: git system rules, power / init / mount / kernel / redis / Windows

KERNEL_CTL = re.compile(r"/proc/(?:sysrq-trigger|sys(?:/.*)?)|/sys/power/.*|/sys/kernel/(?:mm|security)/.*")
_POWER_VERBS = ("poweroff", "reboot", "halt", "kexec", "suspend", "hibernate", "hybrid-sleep", "suspend-then-hibernate", "soft-reboot", "sleep", "exit")
_POWER_TARGET = re.compile(r"(?:poweroff|reboot|halt|kexec|shutdown|suspend|suspend-then-hibernate|hibernate|hybrid-sleep|soft-reboot|sleep|exit|ctrl-alt-del|rescue|emergency|runlevel[016])(?:\.target)?")
_GIT_SUBS = frozenset(("reset", "clean", "checkout", "restore", "switch", "push", "gc", "prune", "reflog", "update-ref", "filter-branch", "filter-repo", "branch", "tag", "stash", "rm", "fetch", "pull", "checkout-index", "read-tree", "worktree", "rebase", "merge", "commit", "cherry-pick", "revert", "am", "apply", "mv", "submodule", "remote", "config", "replace", "notes", "symbolic-ref"))
_REDIS_VALUED = frozenset(("-h", "-p", "-a", "-n", "-u", "-s", "-r", "-i", "-d", "-t", "--user", "--pass", "--cacert", "--cacertdir", "--cert", "--key", "--sni", "--tls-ciphers", "--tls-ciphersuites", "--host", "--port", "--count", "--pattern", "--memkeys-samples", "--keystats-samples", "--top"))
_REDIS_FLAGS = frozenset(("-c", "-x", "-e", "-2", "-3", "-4", "-6", "-v", "--tls", "--no-auth-warning", "--raw", "--no-raw", "--csv", "--json", "--quoted-json", "--verbose", "--insecure", "--askpass", "--no-motd", "--quoted-input", "--help", "--version", "--resp2", "--resp3", "--bigkeys", "--memkeys", "--keystats", "--hotkeys", "--scan", "--latency", "--latency-history", "--latency-dist", "--stat"))
_REDIS_BAD = {"shutdown", "debug",  # FLUSHALL / FLUSHDB are the SQL rule's (found-sql-drop)
               "replicaof", "slaveof", "failover", "module", "bgrewriteaof", "swapdb"}


# p408t2: per subcommand, every long option a git rule tests (a destructive one), in the order a prefix resolves to the first match.
_GIT_DESTR_BY_SUB = {
    "push": ("--force", "--force-with-lease", "--force-if-includes", "--mirror", "--delete", "--prune", "--all"),
    "reset": ("--hard", "--soft", "--mixed"),
    "clean": ("--force",),
    "checkout": ("--force", "--force-create", "--discard-changes"),
    "switch": ("--force", "--force-create", "--discard-changes"),
    "restore": ("--staged", "--worktree"),
    "branch": ("--force", "--delete", "--move", "--copy"),
    "tag": ("--force", "--delete"),
    "rm": ("--force",),
    "fetch": ("--force", "--prune", "--prune-tags"),
    "pull": ("--force", "--prune", "--prune-tags"),
    "gc": ("--prune",),
    "worktree": ("--force",),
    "read-tree": ("--reset",),
    "checkout-index": ("--force", "--all"),
    "submodule": ("--force", "--all"),
    "update-ref": ("--delete", "--stdin"),
    "symbolic-ref": ("--delete",),
    "replace": ("--delete",),
    "mv": ("--force",),
    "stash": ("--all", "--include-untracked"),
    "prune": ("--expire",),
    "reflog": ("--expire", "--all", "--rewrite"),
}
_GIT_DESTRUCTIVE_LONGS = tuple(dict.fromkeys(o for v in _GIT_DESTR_BY_SUB.values() for o in v))


def _git_sub_index(args):
    i = 0
    while i < len(args) and str(args[i]).startswith("-"):
        i += 2 if args[i] in ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path") else 1
    return i


def git_canon(args):
    """git accepts any unambiguous prefix of a long option: `--ha` is `--hard`, `--force-w` is `--force-with-lease`. A word that is a
    prefix of a long option a git rule tests (per subcommand; every destructive one) becomes that option. An exact option is
    kept; an AMBIGUOUS prefix (git itself refuses it) resolves to the destructive candidate, so the rules ask (fail closed).
    An unknown subcommand falls back to the union of all of them."""
    args = [str(a) for a in args]
    k = _git_sub_index(args)
    table = _GIT_DESTR_BY_SUB.get(args[k], _GIT_DESTRUCTIVE_LONGS) if k < len(args) else _GIT_DESTRUCTIVE_LONGS
    out, done = [], False
    for n, a in enumerate(args):
        if a == "--":
            done = True
        if not done and n > k and a.startswith("--") and len(a) > 2:
            name, eq, val = a.partition("=")
            full = name if name in table else next((f for f in table if f.startswith(name)), None)
            if full and name != full:
                a = full + eq + val
        out.append(a)
    return out


def check_git_p408t_args(args):
    i = 0
    while i < len(args) and args[i].startswith("-"):
        i += 2 if args[i] in ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path") else 1
    if i >= len(args):
        return None
    sub, rest = args[i], args[i + 1:]
    if re.search(r"[$`*?\[{]", str(sub)) and (not rest or any(str(w) in _GIT_SUBS for w in rest)):  # `git $X reset --hard`: the subcommand is built at run time and a real subcommand follows it (`git $CMD -rf x`, an option word, stays the alignment rules' business)
        return R("git with a subcommand it cannot read (%s)" % sub, "unparsed-git-sub", "unparsed", "git subcommand built at run time", str(sub))
    longs, shorts = flags_of(rest)
    return check_git_p408t(sub, rest, longs, shorts, positionals(rest))


def check_git_p408t(sub, rest, longs, shorts, pos):
    ALLP = (".", "./", "*", ":/", ":/*", ":(top)", ":/.")
    if sub == "checkout":
        if "B" in shorts or "--force-create" in longs:
            return R("git checkout -B (resets an existing branch to another commit)", "found-git-branch-reset", "found", "git checkout -B", tgt(rest))
        if any(p in ALLP for p in pos):
            return R("git checkout [<tree>] . (overwrites every working-tree file, local edits are lost)", "found-git-checkout-all", "found", "git checkout .", ".")
    if sub == "switch" and ("C" in shorts or "--force-create" in longs):
        return R("git switch -C (resets an existing branch to another commit)", "found-git-branch-reset", "found", "git switch -C", tgt(rest))
    if sub == "checkout-index" and ("f" in shorts or "--force" in longs):
        return R("git checkout-index -f (overwrites working-tree files)", "found-git-checkout-index", "found", "git checkout-index -f", tgt(rest))
    if sub == "read-tree" and "--reset" in longs:
        return R("git read-tree --reset (throws away the index and, with -u, the working tree)", "found-git-read-tree-reset", "found", "git read-tree --reset", tgt(rest))
    if sub in ("fetch", "pull"):
        for p in pos:
            if str(p).startswith("+"):
                return R("git %s with a +refspec (forces a ref to move, local commits on it are orphaned)" % sub, "found-git-fetch-force", "found", "git %s +refspec" % sub, str(p))
        if ("f" in shorts or "--force" in longs) and any(":" in str(p) for p in pos):
            return R("git %s --force into a named ref (moves it even when that discards commits)" % sub, "found-git-fetch-force", "found", "git %s --force" % sub, tgt(rest))
    return None


def _systemd_power(args):
    for w in (str(a) for a in args):
        if w.startswith("-"):
            continue
        if w in _POWER_VERBS:
            return R("systemctl %s (stops or suspends the whole machine)" % w, "found-power", "found", "systemctl " + w, "")
        if _POWER_TARGET.fullmatch(w):
            return R("systemctl ... %s (a target that stops the machine or drops it to a rescue shell)" % w, "found-power", "found", "systemctl " + w, "")
    return None


def _kernel_word(w):
    return bool(KERNEL_CTL.fullmatch(w))


def _p408t_umount(args):
    ulongs, ushorts = flags_of([str(x) for x in args])
    if {"a", "A"} & set(ushorts) or any(len(l) > 2 and (f.startswith(l)) for l in ulongs for f in ("--all", "--all-targets")):  # p408t2: bundled short flags and abbreviated long ones
        return R("umount -a (unmounts every file system)", "found-umount", "found", "umount -a", "")
    for a in (str(x) for x in positionals(args)):
        if re.search(r"[$`*?\[{]", a):
            return R("umount of a target it cannot read (%s)" % a, "unparsed-umount", "unparsed", "umount of a target built at run time", a)
        n = norm(expand_home(a))
        if n in ("/", ".", "..") or ".." in n.split("/") or any(n == s or n.startswith(s + "/") for s in SYSTEM_TREES if s not in ("/mnt", "/media", "/Volumes", "/srv")) or n in ("/proc", "/sys", "/dev", "/run", "/home", "/root", "/tmp"):
            return R("umount %s (a system mount)" % a, "found-umount", "found", "umount", a)
    return None


def check_p408t(prog, args):
    args = [str(a) for a in args]
    low = [a.lower() for a in args]
    pos = positionals(args)
    if prog in ("reboot", "halt", "poweroff", "shutdown"):
        if prog == "shutdown" and low and low[0] in ("-c", "/a", "--cancel") and not any(a.startswith(("-", "/")) for a in low[1:]):
            return None  # p408t2: only the exact cancel forms (`-c [message]`, `--cancel`, `/a`); the cancel flag anywhere else, or any other option beside it, asks
        if any(a in ("--help", "--version", "-h") and prog != "shutdown" for a in low):
            return None
        return R("%s (stops or restarts the whole machine)" % prog, "found-power", "found", prog, " ".join(args[:2]))
    if prog in ("init", "telinit"):
        if not pos:
            return None
        v = pos[0]
        if re.search(r"[$`*?\[{]", v) or v.lower() not in ("q", "u"):
            return R("%s %s (changes the run level: 0 halts, 6 reboots)" % (prog, v), "found-power", "found", "%s %s" % (prog, v), v)
        return None
    if prog == "umount":
        return _p408t_umount(args)
    if prog == "swapoff":
        slongs, sshorts = flags_of(args)
        if "a" in sshorts or any(len(l) > 2 and "--all".startswith(l) for l in slongs) or any(re.search(r"[$`*?\[{]", a) for a in pos):
            return R("swapoff -a (takes every swap area away; memory pressure can kill the machine)", "found-swapoff", "found", "swapoff -a", "")
        return None
    if prog == "dmsetup":
        if not pos or pos[0].lower() in ("ls", "status", "info", "table", "deps", "targets", "version", "help", "stats", "mangle", "udevcomplete", "splitname"):
            return None
        return R("dmsetup %s (changes or removes device-mapper devices)" % pos[0], "found-dmsetup", "found", "dmsetup " + pos[0], " ".join(pos[1:3]))
    if prog in ("redis-cli", "valkey-cli", "keydb-cli"):
        # p408t2: an option this table does not model (it may take a value, which would hide the command word) asks; and a bad verb at ANY word position asks, whatever the options before it were.
        words, skip = [], False
        for a in args:
            if skip:
                skip = False
                continue
            base = a.split("=", 1)[0]
            if a == "--":
                continue
            if a.startswith("--"):
                if base in _REDIS_VALUED:
                    skip = "=" not in a
                elif base not in _REDIS_FLAGS:
                    return R("%s with an option it does not model (%s) before the command" % (prog, a), "unparsed-redis-option", "unparsed", "%s with an unmodelled option" % prog, a)
            elif a.startswith("-") and len(a) > 1:
                if a in _REDIS_VALUED:
                    skip = True
                elif a in _REDIS_FLAGS or (a[1] in "hpasnu" and len(a) > 2):  # `-p6379`, `-n1`, `-ahunter2`: the value is glued on
                    pass
                else:
                    return R("%s with an option it does not model (%s) before the command" % (prog, a), "unparsed-redis-option", "unparsed", "%s with an unmodelled option" % prog, a)
            else:
                words += a.strip("'\"").split()
        w = [x.lower() for x in words]
        for i, x in enumerate(w):
            nxt = w[i + 1:i + 2]
            if x in _REDIS_BAD or (x == "config" and nxt in (["set"], ["rewrite"], ["resetstat"])) or (x == "cluster" and nxt in (["reset"], ["flushslots"], ["failover"], ["delslots"], ["forget"])) or (x == "acl" and nxt in (["setuser"], ["deluser"])):
                return R("%s %s (stops the server, wipes its data or rewires it)" % (prog, " ".join(w[i:i + 2])), "found-redis-admin", "found", "%s %s" % (prog, x), " ".join(w[i + 1:i + 3]))
        return None
    if prog == "wmic":
        if any(x in ("delete", "terminate") for x in low):
            return R("wmic ... delete / terminate (removes shadow copies, processes or settings)", "found-win-destroy", "found", "wmic delete", " ".join(args[:3]))
        return None
    if prog == "bcdedit":
        ok = {"/enum", "-enum", "/v", "-v", "/?", "-?"}
        if any(a not in ok and a.startswith(("/", "-")) for a in low) or pos and not low[0].startswith(("/", "-")):
            return R("bcdedit %s (rewrites the boot configuration)" % " ".join(args[:2]), "found-win-destroy", "found", "bcdedit", " ".join(args[:3]))
        return None
    if prog == "robocopy":
        if any(re.sub(r"^[/-]", "", a) in ("mir", "purge", "move", "mov") for a in low if a.startswith(("/", "-"))):
            return R("robocopy /mir /purge /move (deletes in the destination or the source)", "found-win-destroy", "found", "robocopy /mir", " ".join(args[:3]))
        return None
    if prog == "rpm":
        longs, shorts = flags_of(args)
        erase = "e" in shorts or any(len(l) > 3 and "--erase".startswith(l) for l in longs)
        nod = any(len(l) > 4 and f.startswith(l) for l in longs for f in ("--nodeps", "--noscripts", "--notriggers"))
        if erase and nod:
            return R("rpm -e --nodeps (removes a package and what depends on it)", "found-rpm-nodeps", "found", "rpm -e --nodeps", " ".join(pos[:2]))
        return None
    if prog == "loginctl":
        if any(x in ("poweroff", "reboot", "halt", "suspend", "hibernate", "hybrid-sleep", "kill-user", "terminate-user") for x in low):
            return R("loginctl power or session termination", "found-power", "found", "loginctl", " ".join(args[:2]))
        return None
    return None


# ---------------------------------------------------------------- how an ask is worded and logged
# decide() returns a Reason (a str subclass carrying id, kind, verb, target) and is the ONLY thing that decides. Everything below reads those fields
# afterwards: it never feeds back into allow / ask. Two kinds of ask, and they must not look alike:
#   found    -- a destructive construct was found (a verb and a target the guard can name)
#   unparsed -- the guard could not tell what the command does (a shape it does not model, a target or a
#               context it cannot resolve). Nothing destructive was found; the guard gave up and asks.
def classify(why, command=""):
    """(kind, reason id, verb, target) from the structured reason the detecting site built. Pure, and it reads
    no text: a plain string (a site that forgot to build a Reason) is an unparsed ask, never a guessed finding."""
    if isinstance(why, Reason):
        return why.kind, why.rid, why.verb, why.target
    return "unparsed", "unparsed-other", "a shape the guard has no name for", ""


def ask_message(why, command=""):
    """Line 1 names the verb and the flagged segment's target (found) or the unparsed shape; the detail follows,
    then the reason id. A command with several segments says so: only the first finding is named."""
    kind, rid, verb, target = classify(why, command)
    if kind == "found":
        head = "destructive-guard: FOUND %s%s" % (verb, " on " + target if target else "")
    else:
        head = "destructive-guard: COULD NOT PARSE, not a destructive finding: %s%s" % (verb, " (" + target + ")" if target else "")
    segs = [x for x in re.split(r"[;&|\n]+", command) if x.strip()]
    if len(segs) > 1:
        head += " [command has %d segments: this names the first finding, check the rest]" % len(segs)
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
        try:
            msg = ask_message(why, cmd)
        except Exception as e:  # p408z3g: building the message must not turn an ask into a crash
            msg = "destructive-guard: COULD NOT PARSE, not a destructive finding: internal error (%s)" % type(e).__name__
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "ask",
            "permissionDecisionReason": msg}}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
