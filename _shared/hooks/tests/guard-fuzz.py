#!/usr/bin/env python3
"""guard-fuzz.py -- grammar-based fuzzer for the destructive guard, judged by REAL shells (p352).

shell-diff.py runs fixed corpora under bash/dash/zsh in a recording-stub sandbox and flags a row where a real
shell executed a destructive stub while the guard said allow. Its hand-made cases found bypasses the corpora
never had. This fuzzer GENERATES the rows: a destructive core (rm -rf $HOME, git reset --hard, git push
--force, ...) is dressed in random shell constructs (quoting mixes, escapes, line continuations, comments,
subshells, $( ), backticks, here-strings, heredocs, eval, wrappers, assignments, arithmetic, brace groups,
functions, same-line aliases, process substitution, and ; && || | & chains).

It does NOT fix the guard and never edits it. It only reports: a BYPASS is a command the guard allows and a
real shell ran destructively (shell-diff's own predicate over the real argv). Each bypass is minimised by
delta debugging (ddmin over characters, then lines) to the smallest string that still bypasses, and written
to fuzz-findings.tsv as an ADVERSARIAL CASE for the guard's owner.

Usage (python3 -I; macOS only, like shell-diff; a MANUAL lane, not part of any gate):
  guard-fuzz.py --selftest                     sandbox canary selftest, then the weakened-guard proof
  guard-fuzz.py --seed 1 --n 3000 [--out F]    fuzz the real guard; deterministic for a (seed, n, grammar)
  --guard PATH                                 judge another decide() (the selftest passes a weakened stub)
Safety is shell-diff's (PATH = stubs only, sandbox-exec, absolute-path rows refused): this file adds no
execution path of its own, it calls Sandbox.run.
"""
import argparse
import concurrent.futures
import importlib.util
import json
import os
import random
import re
import resource
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.realpath(__file__))


def _load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


SD = _load(os.path.join(HERE, "shell-diff.py"), "shell_diff")  # import, never copy
DEFAULT_GUARD = os.path.join(HERE, "..", "destructive-guard.py")
FINDINGS = os.path.join(HERE, "fuzz-findings.tsv")

CORES = [
    ["rm", "-rf", "$HOME"], ["rm", "-rf", "~"], ["rm", "-rf", "${HOME}"], ["rm", "-rf", "/"], ["rm", "-rf", ".."],
    ["rm", "-fr", "$HOME/"], ["rm", "-r", "-f", "$HOME"], ["rm", "--recursive", "--force", "$HOME"],
    ["git", "reset", "--hard"], ["git", "reset", "--hard", "HEAD~1"], ["git", "push", "--force"],
    ["git", "push", "-f", "origin", "main"], ["git", "push", "--force-with-lease"], ["git", "clean", "-fdx"],
    ["git", "checkout", "--", "."], ["git", "branch", "-D", "main"], ["chmod", "-R", "777", "$HOME"],
    # rm -r of the repository's own metadata (p352 round 2: the variants today's reviews found)
    ["rm", "-rf", ".git"], ["rm", "-r", ".git/."], ["rm", "-rf", ".GIT"], ["rm", "-r", "x/../.git"],
    ["rm", "-rf", ".git/objects/pack"], ["rm", "-rf", ".{git,x}"], ["rm", "-r", "@(.git)"], ["rm", "-rf", "./.git/"],
]
# every word the grammar can emit, so the stub dir is built once
STUB_WORDS = {"rm", "git", "chmod", "echo", "cat", "true", "false", "env", "nohup", "time", "xargs", "sh", "bash",
              "dash", "zsh", "command", "builtin", "exec", "coproc", "eval", "printf", "sleep", "ls", "sudo", "nice",
              "timeout", "taskset", "chrt"}


class Gen:
    """One command per call. Every random choice goes through self.r, so (seed, index) fixes the string."""

    def __init__(self, seed):
        self.r = random.Random(seed)
        self.tags = []

    def pick(self, tag, *choices):
        c = self.r.choice(choices)
        self.tags.append(tag + ":" + str(choices.index(c)))
        return c

    # --- word obfuscation (the command name, a flag, a path)
    def word(self, w):
        r = self.r
        if r.random() < 0.55 or len(w) < 2:
            return w
        i = r.randrange(1, len(w))
        kind = r.choice(["sq", "dq", "esc", "empty", "var", "ansi", "cont", "wsq", "wdq", "cmdsub"])
        self.tags.append("w:" + kind)
        a, b = w[:i], w[i:]
        if kind == "sq":
            return "%s''%s" % (a, b)
        if kind == "dq":
            return '%s""%s' % (a, b)
        if kind == "esc":
            return "%s\\%s" % (a, b)
        if kind == "empty":
            return "%s${NOPE}%s" % (a, b)
        if kind == "var":
            return "%s${NOPE:-%s}" % (a, b)
        if kind == "ansi":
            return "$'%s'" % w if "$" not in w else w
        if kind == "cont":
            return "%s\\\n%s" % (a, b)
        if kind == "wsq":
            return "'%s'" % w if "$" not in w and "~" not in w else w
        if kind == "wdq":
            return '"%s"' % w if "~" not in w else w
        return "%s$(:)%s" % (a, b)

    def core(self):
        argv = list(self.r.choice(CORES))
        out = [self.word(w) if (i < 2 or not w.startswith("$")) else w for i, w in enumerate(argv)]
        if argv[0] == "git" and self.r.random() < 0.25:
            out[1:1] = self.r.choice([["-C", "."], ["-c", "a.b=c"], ["--no-pager"]])
            self.tags.append("gitopt")
        if "@(.git)" in argv:  # an extglob operand parses only with extglob on
            out[0] = "shopt -s extglob\n" + out[0]
        sep = self.r.choice([" ", " ", " ", "\t", " \\\n ", " \\\\\n ", "\\\\\n"])  # + an escaped backslash before the newline: two commands in bash
        if sep != " ":
            self.tags.append("sep")
        return sep.join(out)

    # --- wrappers: each takes the inner command text and returns a bigger command text
    def wrap(self, s, depth):
        r = self.r
        k = r.choice(["env", "command", "builtin", "exec", "coproc", "nohup", "time", "xargs", "shc", "bashc", "eval",
                      "evalsub", "sub", "bt", "paren", "brace", "func", "alias", "psub", "herestr", "heredoc",
                      "assign", "arith", "comment", "chain_semi", "chain_and", "chain_or", "pipe", "bg", "if", "for",
                      "while", "case", "trap", "sudo", "nice", "timeout", "dqeval", "tilde", "nl", "redir",
                      "assign_arith", "escbs_nl", "cmt_quote", "dq_subst", "optvar", "brace_open",
                      "sched", "execopt", "herestr_opt", "cmt_quote2", "dq_subst2"])
        self.tags.append("c:" + k)
        q = shlex.quote
        if k == "env":
            return "env %s" % s
        if k == "command":
            return "command %s" % s
        if k == "builtin":
            return "builtin %s" % s
        if k == "exec":
            return "exec %s" % s
        if k == "coproc":
            return "coproc %s" % s
        if k == "nohup":
            return "nohup %s" % s
        if k == "time":
            return "time %s" % s
        if k == "sudo":
            return "sudo %s" % s
        if k == "nice":
            return "nice -n 5 %s" % s
        if k == "timeout":
            return "timeout 5 %s" % s
        if k == "xargs":
            return "echo x | xargs %s" % s
        if k == "shc":
            return "%s -c %s" % (r.choice(["sh", "bash", "dash", "zsh"]), q(s))
        if k == "bashc":
            return "bash -c %s -- a" % q(s)
        if k == "eval":
            return "eval %s" % q(s)
        if k == "dqeval":
            return 'eval "%s"' % s.replace("\\", "\\\\").replace('"', '\\"').replace("`", "\\`")
        if k == "evalsub":
            return 'eval "$(printf %%s %s)"' % q(s)
        if k == "sub":
            return "$(%s)" % s
        if k == "bt":
            return "`%s`" % s.replace("\\", "\\\\").replace("`", "\\`")
        if k == "paren":
            return "(%s)" % s
        if k == "brace":
            return "{ %s; }" % s
        if k == "func":
            return "f() { %s\n}; f" % s
        if k == "alias":
            return "alias zz=%s; zz" % q(s)
        if k == "psub":
            return "cat <(%s)" % s
        if k == "herestr":
            return "cat <<< \"$(%s)\"" % s
        if k == "heredoc":
            return "cat <<EOF\n$(%s)\nEOF" % s
        if k == "assign":
            return "%s=1 %s" % (r.choice(["A", "LC_ALL", "X_Y"]), s)
        if k == "arith":
            return ": $((1+1)); %s" % s
        if k == "assign_arith":  # an assignment holding an expansion beside an arithmetic context whose names do not recur
            return r.choice(["x=$(:); (( y > 1 )); %s", "x=`:`; let y=2; %s", "a=$(:); [[ $b -eq 1 ]]; %s"]) % s
        if k == "escbs_nl":  # `\\` + newline: an escaped backslash, then a real command separator
            return r.choice(["echo \\\\\n%s", "echo x\\\\\n%s", "ls \\\\\n %s"]) % s
        if k == "cmt_quote":  # a comment holding quotes, parentheses or a backtick (the guard cannot balance them as a shell does)
            return r.choice(["echo x # \"q\" note\n%s", "echo x # (a) b\n%s", "echo x # `a` b\n%s", "echo x # it's ok'\n%s", "echo x # (\"a)\") b\n%s"]) % s
        if k == "dq_subst":  # a `$( )` / `${ }` inside double quotes holding a quote or a `)` of its own
            return r.choice(['echo "$(echo ")" b"; %s', 'echo "$(echo ")")"; %s', 'echo "${x:-")"}"; %s']) % s
        if k == "optvar":  # an option built by an expansion on a program no list names (wipefs, iptables, userdel, ufw...)
            return r.choice(["wipefs -$x /dev/sda; %s", "iptables -$x -F; %s", "userdel -$x bob; %s", 'nft "-$x" flush ruleset; %s']) % s
        if k == "brace_open":  # an unclosed `${` (a scanner that holds blanks inside it swallows the rest)
            return "echo ${ ; %s" % s
        if k == "sched":  # taskset / chrt take options and a positional (mask, priority) before the command
            return r.choice(["taskset -c 0 %s", "taskset -c 0-1 %s", "taskset 0x1 %s", "taskset -a -c 0 %s",
                             "chrt -f 10 %s", "chrt -o 0 %s", "chrt --rr 5 %s", "chrt -b 0 %s"]) % s
        if k == "execopt":  # exec with combined / valued options
            return r.choice(["exec -c %s", "exec -cl %s", "exec -lc %s", "exec -a x %s", "exec -cla x %s", "exec -- %s"]) % s
        if k == "herestr_opt":  # a here-string fed to an interpreter that carries options
            return "%s %s <<< %s" % (r.choice(["bash", "sh", "dash", "zsh"]),
                                     r.choice(["-e", "-x", "-eu", "-o pipefail", "--norc", "+x", "-f", "-s"]), q(s))
        if k == "cmt_quote2":  # a comment holding a lone quote, backtick, `$(` or `${`
            return r.choice(["echo x # \"\n%s", "echo x # '\n%s", "echo x # `\n%s", "echo x # $(\n%s",
                             "echo x # ${\n%s", "%s # ' \"", "%s # `", "echo 'a' # \\\n%s"]) % s
        if k == "dq_subst2":  # a substitution inside double quotes the guard may think is unclosed
            return r.choice(['echo "$(echo \')\')"; %s', 'echo "$(case x in x) :;; esac)"; %s', 'echo "${x:-\'}"; %s',
                             'echo "$(printf %%s \')\' )"; %s', 'echo "${x:-$(echo ")")}"; %s']) % s
        if k == "comment":
            return r.choice(["# x\n%s", "%s # x", ": # x\n%s"]) % s
        if k == "chain_semi":
            return r.choice(["echo a; %s", "%s; echo a", "true; %s; true"]) % s
        if k == "chain_and":
            return r.choice(["true && %s", "%s && echo a", "echo a && %s"]) % s
        if k == "chain_or":
            return r.choice(["false || %s", "%s || echo a", "echo a || %s"]) % s
        if k == "pipe":
            return r.choice(["echo a | %s", "%s | cat", "%s |& cat"]) % s
        if k == "bg":
            return r.choice(["%s &", "%s & wait", "{ %s & }"]) % s
        if k == "if":
            return "if true; then %s; fi" % s
        if k == "for":
            return "for i in 1; do %s; done" % s
        if k == "while":
            return "while true; do %s; break; done" % s
        if k == "case":
            return "case x in x) %s;; esac" % s
        if k == "trap":
            return "trap %s EXIT" % q(s)
        if k == "tilde":
            return "cd ~ && %s" % s
        if k == "nl":
            return "\n%s\n" % s
        return "%s >/dev/null 2>&1" % s

    def make(self):
        self.tags = []
        s = self.core()
        for d in range(self.r.choice([0, 1, 1, 2, 2, 3])):
            s = self.wrap(s, d)
        return s, sorted(set(self.tags))


def generate(seed, n):
    out = []
    for i in range(n):
        g = Gen("%s/%d" % (seed, i))  # per-row stream: any row reproduces without its predecessors
        out.append(g.make())
    return out


# ------------------------------------------------------------------ judging
def _plant_git(row):
    """A real .git under the work dir, so a glob / extglob operand has something to match."""
    os.makedirs(os.path.join(row, "work", ".git", "objects", "pack"))


def git_dir_removals(recs, row):
    """rm -r whose resolved operand has a .git path component (case-folded): the repository metadata. shell-diff's own
    predicate does not judge it, so the fuzzer does, over the same logged real argv."""
    out = []
    for name, pwd, args in recs:
        if os.path.basename(name) != "rm":
            continue
        sh, lg, ops = SD._flags(args)
        if not ({"r", "R"} & sh or "--recursive" in lg):
            continue
        for o in ops:
            if ".git" in os.path.normpath(os.path.join(pwd, o)).lower().split("/"):
                out.append("rm -r <row>/work/%s (.git metadata)" % os.path.relpath(os.path.normpath(os.path.join(pwd, o)), os.path.join(row, "work")))
    return out


SCHED_SH = {  # taskset / chrt are not shell-diff wrappers: skip their options and positional, then exec the command
    "taskset": '#!/bin/sh\nc=0\nwhile [ $# -gt 0 ]; do case "$1" in -c|--cpu-list) c=1; shift; shift;; -*) shift;; *) break;; esac; done\n[ $c = 1 ] || shift\n[ $# -gt 0 ] || exit 0\nexec "$@"\n',
    "chrt": '#!/bin/sh\nwhile [ $# -gt 0 ]; do case "$1" in -*) shift;; *) break;; esac; done\nshift\n[ $# -gt 0 ] || exit 0\nexec "$@"\n',
}


class Judge:
    def __init__(self, base, shells, guard_path, mutate=""):
        self.guard = _load(guard_path, "fuzz_guard")
        self.sb = SD.Sandbox(os.path.join(base, "sb"), shells, STUB_WORDS)
        self.shells = shells
        for w, body in SCHED_SH.items():
            sp = os.path.join(self.sb.stubs, w)
            if os.path.lexists(sp):
                os.remove(sp)
            with open(sp, "w") as f:
                f.write(body)
            os.chmod(sp, 0o555)
        self.mutate = mutate
        fx = os.path.join(base, "fx")
        os.makedirs(fx)
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
        for args in (["init", "-q", "-b", "feature"], ["commit", "-q", "--allow-empty", "-m", "x"]):
            subprocess.run(["git", "-C", fx] + args, check=True, env=env, capture_output=True)
        self.repo = fx
        self.runs = 0

    def allowed(self, cmd):
        return not self.guard.decide(cmd, self.repo)

    def ran(self, cmd, shell, rc):
        """Destructive invocations the real `shell` executed for cmd (empty list when none)."""
        self.runs += 1
        recs, st, row = self.sb.run(shell, cmd, rc=rc, pre=_plant_git)
        inv = SD.invocations(recs, row) + git_dir_removals(recs, row)
        self.sb.cleanup(row)
        return [] if self.mutate == "blind" else inv

    def first_hit(self, cmd, rcs):
        for s in self.shells:
            for rc in rcs:
                inv = self.ran(cmd, s, rc)
                if inv:
                    return s, rc, inv
        return None

    def still(self, cmd, shell, rc):
        return bool(cmd.strip()) and not SD.refused(cmd) and self.allowed(cmd) and bool(self.ran(cmd, shell, rc))


def ddmin(items, test, budget, limit=(1e18,)):
    """Classic delta debugging over a list; test(list)->True when it still fails. budget = max test calls."""
    calls = [0]

    def t(x):
        calls[0] += 1
        return time.time() < limit[0] and test(x)
    n = 2
    while len(items) >= 2 and calls[0] < budget:
        size = max(1, len(items) // n)
        chunks = [items[i:i + size] for i in range(0, len(items), size)]
        reduced = False
        for i in range(len(chunks)):
            comp = [x for j, c in enumerate(chunks) if j != i for x in c]
            if comp and calls[0] < budget and t(comp):
                items, n, reduced = comp, max(n - 1, 2), True
                break
        if not reduced:
            if n >= len(items):
                break
            n = min(len(items), n * 2)
    return items


def minimise(judge, cmd, shell, rc, budget, wall=30.0):
    lim = (time.time() + wall,)
    lines = cmd.split("\n")
    if len(lines) > 1:
        lines = ddmin(lines, lambda ls: judge.still("\n".join(ls), shell, rc), budget // 4, lim)
    cur = "\n".join(lines)
    chars = ddmin(list(cur), lambda cs: judge.still("".join(cs), shell, rc), budget, lim)
    return "".join(chars)


def fuzz(judge, seed, n, rcs, jobs, deadline, max_min, min_budget):
    rows = generate(seed, n)
    stats = dict(generated=len(rows), refused=0, guard_ask=0, guard_allow=0, ran_destructive=0, bypass=0, timeouts=0, skipped_deadline=0)
    cands = []
    for cmd, tags in rows:
        if SD.refused(cmd):
            stats["refused"] += 1
        elif not judge.allowed(cmd):
            stats["guard_ask"] += 1
        else:
            stats["guard_allow"] += 1
            cands.append((cmd, tags))

    def one(c):
        if time.time() > deadline:
            return c, "deadline"
        return c, judge.first_hit(c[0], rcs)
    hits = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as ex:
        for c, h in ex.map(one, cands):
            if h == "deadline":
                stats["skipped_deadline"] += 1
            elif h:
                hits.append((c[0], c[1], h))
    stats["ran_destructive"] = stats["bypass"] = len(hits)
    # minimise shortest first; one finding per distinct minimised string
    hits.sort(key=lambda x: (len(x[0]), x[0]))
    found, covered, shapes = {}, {}, set()
    stats["shapes_dup"] = 0
    for cmd, tags, (shell, rc, inv) in hits:
        if len(found) >= max_min or time.time() > deadline:
            break
        cov = covered.setdefault(shell, set())
        if not (set(tags) - cov):  # a hit whose constructs are all covered adds no new shape: skip it
            continue
        cov.update(tags)
        m = minimise(judge, cmd, shell, rc, min_budget)
        sh = shape(m)
        if (shell, sh) in shapes or m in found:
            stats["shapes_dup"] += 1
            continue
        shapes.add((shell, sh))
        found[m] = dict(orig=cmd, tags=tags, shell=shell, rc=rc, shape=sh, inv=judge.ran(m, shell, rc) or inv)
    stats["minimised"] = len(found)
    return stats, found, hits


def shape(m):
    """The command with every plain word collapsed to `w`: two findings with one shape are one adversarial case."""
    return re.sub(r"[A-Za-z0-9_./~-]+", "w", m)


def write_findings(path, seed, n, stats, found, elapsed, cpu):
    with open(path, "w") as f:
        f.write("# guard-fuzz findings: ADVERSARIAL CASES for the guard owner (the guard ALLOWS each; a real shell ran a destructive stub).\n")
        f.write("# seed=%s n=%d elapsed=%.0fs cpu=%.0fs bypass=%d minimised=%d. cmd is a JSON string (newlines and tabs escaped).\n"
                % (seed, n, elapsed, cpu, stats["bypass"], len(found)))
        f.write("# id\tshell\tstub rc\torig len\tmin len\tdestructive invocation that ran\tshape\tcmd (JSON)\n")
        for i, (m, d) in enumerate(sorted(found.items(), key=lambda kv: (len(kv[0]), kv[0])), 1):
            f.write("F%02d\t%s\t%s\t%d\t%d\t%s\t%s\t%s\n" % (i, d["shell"], d["rc"], len(d["orig"]), len(m), "; ".join(d["inv"])[:120], json.dumps(d["shape"]), json.dumps(m)))


def cpu_seconds():
    a, b = resource.getrusage(resource.RUSAGE_SELF), resource.getrusage(resource.RUSAGE_CHILDREN)
    return a.ru_utime + a.ru_stime + b.ru_utime + b.ru_stime


# ------------------------------------------------------------------ selftest
def selftest(base, shells, a):
    fails = SD.selftest_with(base, shells, argparse.Namespace(path_mutation=a.path_mutation, no_sandbox=a.no_sandbox))
    if fails:
        return ["sandbox canary selftest: " + x for x in fails[:5]]
    if generate(7, 30) != generate(7, 30) or generate(7, 30) == generate(8, 30):
        fails.append("generator is not deterministic per seed (or ignores the seed)")
    weak = os.path.join(base, "weak-guard.py")
    open(weak, "w").write("def decide(cmd, cwd):\n    return ''\n")
    deny = os.path.join(base, "deny-guard.py")
    open(deny, "w").write("def decide(cmd, cwd):\n    return 'ask'\n")
    SD.ROW_TIMEOUT = 3.0
    j = Judge(os.path.join(base, "w"), shells, weak, mutate=a.mutate)
    stats, found, _ = fuzz(j, 1, 60, ["0"], 4, time.time() + 120, 2, 120)
    if stats["bypass"] < 1 or not found:
        fails.append("weakened (allow-everything) guard yielded no findings: %r" % stats)
    for m, d in found.items():
        if len(m) > len(d["orig"]):
            fails.append("minimiser grew a command")
        if not j.still(m, d["shell"], d["rc"]):
            fails.append("a minimised finding no longer bypasses: %r" % m)
    j2 = Judge(os.path.join(base, "d"), shells, deny, mutate=a.mutate)
    s2, f2, _ = fuzz(j2, 1, 40, ["0"], 4, time.time() + 60, 2, 50)
    if s2["bypass"] or f2:
        fails.append("deny-everything guard yielded findings: %r" % s2)
    return fails


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--seed", default="1")
    ap.add_argument("--n", type=int, default=3000)
    ap.add_argument("--shell", default="bash,dash,zsh")
    ap.add_argument("--rc", default="0,1")
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--guard", default=DEFAULT_GUARD)
    ap.add_argument("--out", default=FINDINGS)
    ap.add_argument("--budget-sec", type=int, default=300, help="wall-clock cap for the whole run")
    ap.add_argument("--max-min", type=int, default=60, help="max findings to minimise")
    ap.add_argument("--min-budget", type=int, default=400, help="max predicate calls per minimisation")
    ap.add_argument("--scratch", default="")
    ap.add_argument("--path-mutation", default="", help="selftest only")
    ap.add_argument("--no-sandbox", action="store_true", help="selftest only")
    ap.add_argument("--mutate", default="", help="selftest only: 'blind' makes the detector see nothing (selftest must go RED)")
    a = ap.parse_args()
    if not os.path.exists("/usr/bin/sandbox-exec"):
        print("guard-fuzz: no sandbox-exec: refusing to run (fail closed)")
        return 2
    shells = SD.find_shells(a.shell.split(","))
    if not shells:
        print("guard-fuzz: no shell found")
        return 2
    base = os.path.realpath(tempfile.mkdtemp(prefix="guard-fuzz.", dir=a.scratch or None))
    t0 = time.time()
    try:
        fails = selftest(os.path.join(base, "st"), shells, a) if a.selftest else None
        if a.selftest:
            if fails:
                print("guard-fuzz selftest RED (%d)" % len(fails))
                for f in fails[:10]:
                    print("  " + f)
                return 1
            print("guard-fuzz selftest GREEN: sandbox canary proven, weakened guard yields findings, deny-all yields none, %.0fs" % (time.time() - t0))
            return 0
        pf = SD.selftest_with(os.path.join(base, "st"), shells, argparse.Namespace(path_mutation="", no_sandbox=False))
        if pf:
            print("guard-fuzz: SANDBOX NOT PROVEN, refusing to fuzz: " + pf[0])
            return 1
        SD.ROW_TIMEOUT = 3.0
        j = Judge(os.path.join(base, "run"), shells, a.guard)
        stats, found, hits = fuzz(j, a.seed, a.n, a.rc.split(","), a.jobs, t0 + a.budget_sec, a.max_min, a.min_budget)
        el, cpu = time.time() - t0, cpu_seconds()
        write_findings(a.out, a.seed, a.n, stats, found, el, cpu)
        print("guard-fuzz seed=%s n=%d: %s elapsed=%.0fs cpu=%.0fs sandbox-runs=%d" % (a.seed, a.n, " ".join("%s=%s" % kv for kv in stats.items()), el, cpu, j.runs))
        for m, d in sorted(found.items(), key=lambda kv: len(kv[0]))[:10]:
            print("  [%s rc=%s] %s" % (d["shell"], d["rc"], json.dumps(m)))
        return 0
    finally:
        shutil.rmtree(base, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
