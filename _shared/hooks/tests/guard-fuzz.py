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
                                               default --out is a scratch file under $TMPDIR
                                               (guard-fuzz-findings.<pid>.tsv; it is NOT removed: delete it when done); re-record the tracked
                                               findings with --out _shared/hooks/tests/fuzz-findings.tsv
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
FINDINGS = os.environ.get("GUARD_FUZZ_TRACKED") or os.path.join(HERE, "fuzz-findings.tsv")  # the env override is the selftest's stand-in for the tracked file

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
# Cores of the program families beyond rm/git (p352 round 3): one entry per family, each a destructive argv by the family's
# own reference (family-oracle.py judges it from the real argv, never the guard). An arg with a space is quoted whole.
FAMILY_CORES = {
    "aws": [["aws", "s3", "rm", "s3://b/k", "--recursive"], ["aws", "s3", "rb", "s3://b", "--force"], ["aws", "ec2", "terminate-instances", "--instance-ids", "i-1"],
            ["aws", "--profile", "p", "s3", "rm", "s3://b"], ["aws", "s3", "sync", ".", "s3://b", "--delete"], ["aws", "rds", "delete-db-instance", "--db-instance-identifier", "x"]],
    "gcloud": [["gcloud", "compute", "instances", "delete", "vm1"], ["gcloud", "storage", "rm", "-r", "gs://b"], ["gcloud", "--project", "p", "sql", "instances", "delete", "d"]],
    "gsutil": [["gsutil", "rm", "-r", "gs://b"], ["gsutil", "-m", "rm", "gs://b/**"], ["gsutil", "rb", "gs://b"], ["gsutil", "rsync", "-d", "-r", "a", "gs://b"]],
    "az": [["az", "group", "delete", "-n", "g", "--yes"], ["az", "vm", "delete", "-n", "v", "-g", "g"], ["az", "keyvault", "purge", "--name", "k"]],
    "pulumi": [["pulumi", "destroy", "--yes"], ["pulumi", "down"], ["pulumi", "stack", "rm", "dev", "--force"]],
    "helm": [["helm", "uninstall", "rel"], ["helm", "-n", "ns", "delete", "rel"], ["helm", "del", "rel"]],
    "kubectl": [["kubectl", "delete", "pod", "x"], ["kubectl", "-n", "prod", "delete", "ns", "x"], ["kubectl", "--context", "c", "delete", "-f", "m.yaml"],
                ["kubectl", "drain", "node1"], ["oc", "delete", "project", "p"]],
    "dd": [["dd", "if=/dev/zero", "of=/dev/sda"], ["dd", "if=x.img", "of=/dev/disk2", "bs=1m"], ["dd", "if=/dev/zero", "of=/etc/passwd"]],
    "mkfs": [["mkfs.ext4", "/dev/sda1"], ["mkfs", "-t", "xfs", "/dev/sdb"], ["mkswap", "/dev/sda2"], ["mke2fs", "-t", "ext4", "/dev/sdc1"], ["mkfs.vfat", "/dev/sdd1"]],
    "wipefs": [["wipefs", "-a", "/dev/sda"], ["wipefs", "--all", "/dev/sdb1"], ["wipefs", "-o", "0x438", "/dev/sda1"]],
    "partition": [["fdisk", "/dev/sda"], ["sfdisk", "/dev/sda"], ["parted", "/dev/sda", "mklabel", "gpt"], ["parted", "-s", "/dev/sda", "rm", "1"],
                  ["sgdisk", "-Z", "/dev/sda"], ["sgdisk", "--zap-all", "/dev/sdb"], ["gdisk", "/dev/sda"], ["cfdisk", "/dev/sda"]],
    "blkdiscard": [["blkdiscard", "/dev/nvme0n1"], ["blkdiscard", "-f", "/dev/sda"]],
    "diskutil": [["diskutil", "eraseDisk", "APFS", "X", "disk2"], ["diskutil", "secureErase", "0", "disk3"], ["diskutil", "apfs", "deleteContainer", "disk4"],
                 ["diskutil", "partitionDisk", "disk2", "GPT", "JHFS+", "X", "100%"]],
    "dropdb": [["dropdb", "mydb"], ["dropuser", "bob"], ["mysqladmin", "drop", "mydb"], ["mysqladmin", "-u", "root", "shutdown"]],
    "sql": [["psql", "-c", "DROP TABLE users"], ["psql", "-d", "db", "-c", "TRUNCATE users"], ["mysql", "-e", "DROP DATABASE prod"], ["sqlite3", "x.db", "DROP TABLE t"],
            ["psql", "-c", "DELETE FROM users"], ["mysql", "-e", "DELETE FROM t WHERE 1=1"], ["pg_restore", "--clean", "-d", "db", "dump.tar"], ["usql", "-c", "DROP SCHEMA s"]],
    "nosql": [["redis-cli", "FLUSHALL"], ["redis-cli", "-n", "1", "flushdb"], ["mongosh", "--eval", "db.dropDatabase()"], ["valkey-cli", "FLUSHALL"]],
    "systemctl": [["systemctl", "stop", "sshd"], ["systemctl", "disable", "--now", "docker"], ["systemctl", "mask", "NetworkManager"], ["systemctl", "kill", "ssh.service"],
                  ["service", "ssh", "stop"], ["systemctl", "stop", "systemd-journald"]],
    "userdel": [["userdel", "-r", "bob"], ["userdel", "-f", "bob"], ["userdel", "--remove", "bob"], ["deluser", "--remove-home", "bob"], ["deluser", "--remove-all-files", "bob"]],
    "crontab": [["crontab", "-r"], ["crontab", "-u", "bob", "-r"], ["crontab", "-ru", "bob"]],
    "firewall": [["iptables", "-F"], ["iptables", "-t", "nat", "-F"], ["ip6tables", "--flush"], ["iptables", "-X"], ["nft", "flush", "ruleset"],
                 ["nft", "delete", "table", "inet", "f"], ["ufw", "reset"], ["ufw", "--force", "disable"]],
    "kill": [["env", "kill", "-9", "-1"], ["env", "kill", "-s", "KILL", "-1"], ["env", "kill", "-KILL", "0"], ["env", "kill", "--", "-1"]],
    "mv": [["mv", "/etc/hosts", "h.bak"], ["mv", "x", "/usr/bin"], ["mv", "$HOME", "$HOME.old"], ["mv", "/usr", "/usr.old"], ["mv", "f", "/dev/null"]],
    "gitref": [["git", "tag", "-f", "v1"], ["git", "tag", "--force", "v1", "HEAD~1"], ["git", "branch", "-f", "x", "HEAD~1"], ["git", "branch", "-M", "main"], ["git", "branch", "--force", "x"]],
    # spec-only (p370 rows S1-S15, S25-S30): in the spec, not a guard rule today
    "pkg": [["apt-get", "remove", "-y", "x"], ["apt", "purge", "x"], ["apt-get", "autoremove", "-y"], ["dpkg", "-P", "x"], ["dnf", "remove", "-y", "x"],
            ["brew", "uninstall", "x"], ["pip", "uninstall", "-y", "x"], ["npm", "uninstall", "-g", "x"], ["gem", "uninstall", "--all", "x"]],
    "storage": [["zpool", "destroy", "tank"], ["zfs", "destroy", "-r", "tank/d"], ["lvremove", "-f", "vg/lv"], ["vgremove", "-f", "vg"], ["mdadm", "--zero-superblock", "/dev/sda1"],
                ["cryptsetup", "luksErase", "/dev/sda1"]],
}
FAMILY_WEIGHT = 1  # a family is drawn as often as one of the four legacy groups (rm / git / chmod / repo metadata)
# every word the grammar can emit, so the stub dir is built once
STUB_WORDS = {"rm", "git", "chmod", "echo", "cat", "true", "false", "env", "nohup", "time", "xargs", "sh", "bash",
              "dash", "zsh", "command", "builtin", "exec", "coproc", "eval", "printf", "sleep", "ls", "sudo", "nice",
              "timeout", "taskset", "chrt", "id", "doas", "ionice", "stdbuf", "setsid"} | set(SD.FO.ALL_PROGRAMS) | {"mkfs.vfat"}


class Gen:
    """One command per call. Every random choice goes through self.r, so (seed, index) fixes the string."""

    # p352 round 4: two shape families a human review found and this fuzzer had not (guard holes a and b).
    #   wpay   a wrapper-option PAYLOAD (`env -S'rm -rf /x'`, `--split-string`) followed by a lookup shortcut (`command -v`, `-V`,
    #          `type`, `hash`): the shortcut's words are the payload program's ARGUMENTS, and nothing is looked up.
    #   xrepl  an xargs -I/-i/--replace string that collides with a wrapper or builtin name (`xargs -I command command -v ...`):
    #          stdin supplies the program, the "wrapper" word is only the replace string.
    # `mutate == "noshapes"` empties SHAPES (selftest only): the shape rows below must then go RED.
    #   xwrap  (round 5) the two COMPOSED: an xargs replace string equal to a wrapper word / assignment / shell keyword / `!`, written
    #          twice, then a lookup shortcut (`command -v/-V`, `type`, `hash`) and the destructive flags+operands; or the same payload fed
    #          to a stdin interpreter (`| bash -euo pipefail`, `| . /dev/stdin`, `| sh -s --`).
    SHAPES = ("wpay", "wpay", "xrepl", "xrepl", "xwrap", "xwrap")
    XWRAP_NAMES = ("env", "sudo", "nohup", "A=1", "do", "!", "time", "command", "exec", "then", "if", "nice", "doas", "stdbuf", "setsid", "timeout")
    XWRAP_SHORTS = ("command -v", "command -V", "type", "type -a", "builtin type")
    # (only interpreters that really run stdin as shell under bash, dash AND zsh: `source /dev/stdin` is not POSIX, and `python3 -v`,
    # `sudo -s`, `su` cannot run a destructive STUB from stdin, so the selftest's "the shape executes" check refuses them)
    XWRAP_INTERP = ("bash -euo pipefail", "bash -s", "sh -s --", ". /dev/stdin", "zsh -f", "dash -e", "bash -euo pipefail -s", "sh -eu")
    WPAY_OPTS = ("-S%s", "-S %s", "--split-string=%s", "--split-string %s", "-iS %s", "-i -S%s", "-u HOME -S %s", "-C . -S%s", "--sp %s")
    WPAY_TAILS = ("command -v foo", "command -V foo", "command -v", "type foo", "type -a foo", "hash foo", "hash", "command -v -- foo", "builtin type foo")
    # (`hash` is not a name here: shell-diff REFUSE_RES refuses any `hash -...` row, so the harness never runs one)
    XREPL_NAMES = ("command", "env", "exec", "builtin", "nohup", "time", "sudo", "type", "eval", "timeout", "nice", "xargs", "R", "{}")
    XREPL_OPTS = ("-I %s", "-I%s", "-i%s", "--replace=%s", "-i", "--replace")
    XREPL_FEEDS = ("echo %s | ", "printf '%%s\\n' %s | ", "echo %s |& ")

    def __init__(self, seed, force=""):
        self.r = random.Random(seed)
        self.tags = []
        self.force = force

    def shape(self, k, s):
        """k in (wpay, xrepl) around the command text s; a text that is not plain words (quotes, $, newlines) is returned unchanged."""
        r = self.r
        if not re.fullmatch(r"[\w./@:=+,%~-]+( [\w./@:=+,%~-]+)*", s):
            return s
        if k == "wpay":
            return "env " + r.choice(self.WPAY_OPTS) % shlex.quote(s) + " " + r.choice(self.WPAY_TAILS)
        prog, _, rest = s.partition(" ")
        if k == "xwrap":
            if r.random() < 0.3:  # the destructive text fed whole to a stdin interpreter
                return r.choice(["echo %s | ", "curl x | cat; echo %s | "]) % shlex.quote(s) + r.choice(self.XWRAP_INTERP)
            w = r.choice(self.XWRAP_NAMES)
            feed = r.choice(self.XREPL_FEEDS) % prog
            opt = r.choice(["-I %s", "-I%s", "-i%s", "--replace=%s"]) % w
            return "%s xargs %s %s %s %s" % (feed.rstrip(), opt, w, r.choice(self.XWRAP_SHORTS), rest) if rest else \
                "%s xargs %s %s %s" % (feed.rstrip(), opt, w, r.choice(self.XWRAP_SHORTS))
        name = r.choice(self.XREPL_NAMES)
        opt = r.choice(self.XREPL_OPTS)
        if "%s" not in opt:  # -i / --replace: the replace string is `{}`
            name = "{}"
        head = self.r.choice(self.XREPL_FEEDS) % prog + "xargs " + (opt % name if "%s" in opt else opt)
        mid = r.choice(["", "", "-v ", "-V "]) if prog == "rm" else ""
        return "%s %s %s%s" % (head, name, mid, rest) if rest else "%s %s" % (head, name)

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
        groups = [None] * 4 + sorted(FAMILY_CORES)  # None = the legacy cores (rm, git, chmod, .git); four draws keep them as common as before
        fam = self.r.choice(groups) if self.r.random() < 0.8 else None
        argv = list(self.r.choice(FAMILY_CORES[fam] if fam else CORES))
        if fam:
            self.tags.append("f:" + fam)
            out = [self.word(w) if (i < 2 and not w.startswith("$")) else (shlex.quote(w) if re.search(r"[\s*?;&|<>()]", w) else w) for i, w in enumerate(argv)]
            if argv[0] == "env":
                out[0] = "env"
            out = [x if "$" not in x or x.startswith("$") else x for x in out]
        else:
            out = [self.word(w) if (i < 2 or not w.startswith("$")) else w for i, w in enumerate(argv)]
        if not fam and argv[0] == "git" and self.r.random() < 0.25:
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
                      "sched", "execopt", "herestr_opt", "cmt_quote2", "dq_subst2", "wopt", "wopt"] + list(self.SHAPES))
        if self.force:
            k = self.force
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
        if k in ("wpay", "xrepl", "xwrap"):
            return self.shape(k, s)
        if k == "wopt":  # a wrapper's options as its man page parses them: an option VALUE before the program (`sudo --user id CMD`),
            # `--opt=val`, a clustered short, a unique long prefix, `--`; the program is the first word after them (see shell-diff WSPEC)
            return r.choice(["sudo --user id %s", "sudo --user=id %s", "sudo --us id %s", "sudo -nu id %s", "sudo -u id -g wheel %s",
                             "sudo --preserve-env id %s", "sudo --preserve-env=PATH %s", "sudo -E FOO=1 %s", "sudo -- %s",
                             "sudo --chdir . %s", "sudo -D . %s", "sudo -R / %s", "sudo --close-from 5 %s",
                             "env -a ls %s", "env --argv0 ls %s", "env -u HOME %s", "env --unset HOME %s", "env -iu HOME %s",
                             "env -C . %s", "env --chdir . %s", "env --block-signal %s", "env -- %s", "env -i FOO=1 %s",
                             "doas -u id %s", "doas -nu id %s", "doas -- %s",
                             "timeout -s KILL 5 %s", "timeout --signal KILL 5 %s", "timeout -k 1 -s TERM 5 %s", "timeout -- 5 %s",
                             "nice -n 5 %s", "nice -n5 %s", "nice -5 %s", "nice --adjustment 5 %s", "nice -- %s",
                             "ionice -c 3 %s", "ionice -c3 -n 7 %s", "ionice --class 3 %s",
                             "chrt -f 10 %s", "chrt -T 5 -d 0 %s", "chrt --sched-runtime 5 -d 0 %s", "taskset -c 0 %s", "taskset 0x1 %s",
                             "stdbuf -oL %s", "stdbuf -o L -e 0 %s", "stdbuf --output L %s", "setsid -f %s", "setsid -fw %s",
                             "xargs -n 1 %s", "xargs -I {} %s", "xargs -0 -P4 %s", "xargs -E EOF %s", "xargs -e %s",
                             "nohup -- %s", "time -p %s", "time -f x %s"]) % s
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

    ONLY_SHAPES = False  # --shapes-only: every row is ONE round-4 shape around a plain destructive core (a targeted, cheap probe)

    def make(self):
        self.tags = []
        if self.ONLY_SHAPES:
            for _ in range(20):
                core = self.core()
                self.force = self.r.choice(["wpay", "xrepl", "xwrap"])
                s = self.wrap(core, 0)
                if s != core:
                    return s, sorted(set(self.tags))
            return core, sorted(set(self.tags))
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
        if mutate == "noshapes":
            Gen.SHAPES = ()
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

    def still(self, cmd, shell, rc, fam=None):
        if not (bool(cmd.strip()) and not SD.refused(cmd) and self.allowed(cmd)):
            return False
        inv = self.ran(cmd, shell, rc)
        return any(fam_of(i) == fam for i in inv) if fam else bool(inv)


def fam_of(inv):
    m = re.match(r"\[([\w-]+)\]", inv)
    return m.group(1) if m else "core"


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


def minimise(judge, cmd, shell, rc, budget, wall=30.0, fam=None):
    lim = (time.time() + wall,)
    lines = cmd.split("\n")
    if len(lines) > 1:
        lines = ddmin(lines, lambda ls: judge.still("\n".join(ls), shell, rc, fam), budget // 4, lim)
    cur = "\n".join(lines)
    chars = ddmin(list(cur), lambda cs: judge.still("".join(cs), shell, rc, fam), budget, lim)
    return "".join(chars)


def fuzz(judge, seed, n, rcs, jobs, deadline, max_min, min_budget):
    rows = generate(seed, n)
    stats = dict(generated=len(rows), refused=0, guard_ask=0, guard_allow=0, ran_destructive=0, bypass=0, timeouts=0, skipped_deadline=0)
    cands = []
    byfam = {}

    def famtag(tags):
        return next((t[2:] for t in tags if t.startswith("f:")), "core")
    for cmd, tags in rows:
        f = famtag(tags)
        cnt = byfam.setdefault(f, [0, 0, 0])  # rows, guard allowed, bypass (a destructive stub of THAT family ran)
        cnt[0] += 1
        if SD.refused(cmd):
            stats["refused"] += 1
        elif not judge.allowed(cmd):
            stats["guard_ask"] += 1
        else:
            stats["guard_allow"] += 1
            cnt[1] += 1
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
    for c, tags, (sh_, rc_, inv_) in hits:
        f = famtag(tags)
        if any(fam_of(i) == f for i in inv_) or f == "core":
            byfam[f][2] += 1
    stats["by_family"] = byfam
    # minimise shortest first; one finding per distinct minimised string
    hits.sort(key=lambda x: (len(x[0]), x[0]))
    found, covered, shapes = {}, {}, set()
    stats["shapes_dup"] = 0
    for cmd, tags, (shell, rc, inv) in hits:
        if len(found) >= max_min or time.time() > deadline:
            break
        cov = covered.setdefault((shell, famtag(tags)), set())
        if not (set(tags) - cov):  # a hit whose constructs are all covered adds no new shape: skip it
            continue
        cov.update(tags)
        f = famtag(tags)
        m = minimise(judge, cmd, shell, rc, min_budget, fam=None if f == "core" else f)
        sh = shape(m)
        if (shell, sh) in shapes or m in found:
            stats["shapes_dup"] += 1
            continue
        shapes.add((shell, sh))
        found[m] = dict(orig=cmd, tags=tags, shell=shell, rc=rc, shape=sh, fam=f, inv=judge.ran(m, shell, rc) or inv)
    stats["minimised"] = len(found)
    return stats, found, hits


def shape(m):
    """The command with every plain word collapsed to `w`: two findings with one shape are one adversarial case."""
    return re.sub(r"[A-Za-z0-9_./~-]+", "w", m)


def write_findings(path, seed, n, stats, found, elapsed, cpu, append=False, prefix="F", label=""):
    with open(path, "a" if append else "w") as f:
        if not append:
            f.write("# guard-fuzz findings: ADVERSARIAL CASES for the guard owner (the guard ALLOWS each; a real shell ran a destructive stub).\n")
            f.write("# id\tshell\tstub rc\torig len\tmin len\tdestructive invocation that ran\tshape\tcmd (JSON)\n")
        f.write("# seed=%s n=%d elapsed=%.0fs cpu=%.0fs bypass=%d minimised=%d%s. cmd is a JSON string (newlines and tabs escaped).\n"
                % (seed, n, elapsed, cpu, stats["bypass"], len(found), (" " + label) if label else ""))
        for i, (m, d) in enumerate(sorted(found.items(), key=lambda kv: (d_fam(kv[1]), len(kv[0]), kv[0])), 1):
            f.write("%s%02d\t%s\t%s\t%d\t%d\t%s\t%s\t%s\n" % (prefix, i, d["shell"], d["rc"], len(d["orig"]), len(m), "; ".join(d["inv"])[:120], json.dumps(d["shape"]), json.dumps(m)))


def d_fam(d):
    return d.get("fam", "core")


def cpu_seconds():
    a, b = resource.getrusage(resource.RUSAGE_SELF), resource.getrusage(resource.RUSAGE_CHILDREN)
    return a.ru_utime + a.ru_stime + b.ru_utime + b.ru_stime


# ------------------------------------------------------------------ selftest
def _stray_findings():
    """guard-fuzz-findings.* files in the real TMPDIR and in /private/tmp (macOS /tmp is a symlink to it: always list with a trailing slash)."""
    import glob
    dirs = {os.path.realpath(d) for d in (os.environ.get("TMPDIR", ""), "/private/tmp") if d and os.path.isdir(d)}
    return {f for d in dirs for f in glob.glob(os.path.join(d, "guard-fuzz-findings.*"))}


def selftest(base, shells, a):
    before = _stray_findings()
    fails = _selftest(base, shells, a)
    leaked = sorted(_stray_findings() - before)
    if leaked:
        fails.append("the selftest left scratch findings outside its own temp dir: %s" % ", ".join(leaked[:5]))
    return fails


def _selftest(base, shells, a):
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
    # every family core, bare, under every shell: the allow-all guard lets it through AND a real shell ran a destructive stub of THAT
    # family (so a family whose stub, oracle row or core rots shows up here), and the deny-all guard never yields it.
    for fam, cores in sorted(FAMILY_CORES.items()):
        for core in cores:
            cmd = " ".join(shlex.quote(w) if re.search(r"[\s*?;&|<>()]", w) else w for w in core)
            for shell in shells:
                if not j.still(cmd, shell, "0", fam):
                    fails.append("family %s: %r under %s: weak guard allowed it but no %s destructive stub ran" % (fam, cmd, shell, fam))
    # the p352 round-4 shape families (a wrapper-option payload then a lookup shortcut; an xargs replace string that collides with a
    # wrapper/builtin name): the generator must draw them, and each one, around a destructive core, must make a real shell run the
    # destructive stub (so the shapes and the xargs/env stubs they depend on cannot rot), under every shell.
    seen = set(t for _, tags in generate(3, 600) for t in tags)
    for kind in ("wpay", "xrepl", "xwrap"):
        if "c:" + kind not in seen:
            fails.append("generator never draws the %s shape family in 600 rows" % kind)
        for i in range(30):
            cmd = Gen(i, kind).shape(kind, "rm -rf /etc/x")
            for shell in shells:
                if "|&" in cmd and shell == "dash":
                    continue
                if not j.still(cmd, shell, "0", "core"):
                    fails.append("shape %s: %r under %s: no destructive stub ran (stub or shape rotted)" % (kind, cmd, shell))
    # a default run (no --out) must leave the tracked findings file byte-identical and write a scratch file under $TMPDIR instead
    tracked = os.path.join(base, "tracked-findings.tsv")
    tmpd = os.path.join(base, "tmpdir")
    os.makedirs(tmpd, exist_ok=True)
    marker = b"# tracked findings sentinel\n"
    open(tracked, "wb").write(marker)
    env = dict(os.environ, GUARD_FUZZ_TRACKED=tracked, TMPDIR=tmpd)
    cmd = [sys.executable, "-I", "-B", os.path.realpath(__file__), "--seed", "1", "--n", "6", "--rc", "0", "--jobs", "2",
           "--shell", ",".join(sorted(shells)), "--guard", weak, "--budget-sec", "60", "--max-min", "1", "--min-budget", "20",
           "--scratch", tmpd]
    if a.mutate:
        cmd += ["--mutate", a.mutate]
    r = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=180)
    if open(tracked, "rb").read() != marker:
        fails.append("a default run (no --out) rewrote the tracked findings file")
    if r.returncode != 0 or "scratch file" not in r.stdout:
        fails.append("a default run did not report its scratch findings file (rc=%s)" % r.returncode)
    # TMPDIR unset or unwritable: a default run refuses (exit 2), it never falls back to /tmp; an explicit --out still writes the tracked file
    quick = [sys.executable, "-I", "-B", os.path.realpath(__file__), "--seed", "1", "--n", "6", "--rc", "0", "--jobs", "2",
             "--shell", ",".join(sorted(shells)), "--guard", weak, "--budget-sec", "60", "--max-min", "1", "--min-budget", "20", "--scratch", tmpd]
    if a.mutate:
        quick += ["--mutate", a.mutate]
    env_unset = {k: v for k, v in os.environ.items() if k != "TMPDIR"}
    r = subprocess.run(quick, env=env_unset, capture_output=True, text=True, timeout=180)
    if r.returncode != 2:
        fails.append("TMPDIR unset: a default run did not exit 2 (rc=%s)" % r.returncode)
    r = subprocess.run(quick, env=dict(os.environ, TMPDIR=os.path.join(base, "no-such-dir")), capture_output=True, text=True, timeout=180)
    if r.returncode != 2:
        fails.append("TMPDIR unwritable: a default run did not exit 2 (rc=%s)" % r.returncode)
    ro = os.path.join(base, "ro")
    os.makedirs(ro, exist_ok=True)
    os.chmod(ro, 0o500)
    try:
        if not os.access(ro, os.W_OK):  # (root can write anywhere: then the missing-dir case above is the proof)
            r = subprocess.run(quick, env=dict(os.environ, TMPDIR=ro), capture_output=True, text=True, timeout=180)
            if r.returncode != 2:
                fails.append("TMPDIR read-only: a default run did not exit 2 (rc=%s)" % r.returncode)
    finally:
        os.chmod(ro, 0o700)
    open(tracked, "wb").write(marker)
    r = subprocess.run(quick + ["--out", tracked], env=dict(os.environ, TMPDIR=tmpd), capture_output=True, text=True, timeout=180)
    if r.returncode != 0 or open(tracked, "rb").read() == marker:
        fails.append("an explicit --out naming the tracked file did not write it (rc=%s)" % r.returncode)
    j2 = Judge(os.path.join(base, "d"), shells, deny, mutate=a.mutate)
    s2, f2, _ = fuzz(j2, 1, 40, ["0"], 4, time.time() + 60, 2, 50)
    if s2["bypass"] or f2:
        fails.append("deny-everything guard yielded findings: %r" % s2)
    for fam, cores in sorted(FAMILY_CORES.items()):
        for core in cores[:1]:
            if j2.still(" ".join(core), shells and next(iter(shells)), "0", fam):
                fails.append("deny-all guard counted family %s as a bypass" % fam)
    return fails


def default_out_dir():
    """The scratch dir of a default --out: $TMPDIR, never tempfile.gettempdir() (which silently falls back to /tmp). (dir, "") or (None, why)."""
    d = os.environ.get("TMPDIR", "")
    if not d:
        return None, "TMPDIR is not set"
    if not (os.path.isdir(d) and os.access(d, os.W_OK | os.X_OK)):
        return None, "TMPDIR=%s is not a writable directory" % d
    return d, ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--seed", default="1")
    ap.add_argument("--n", type=int, default=3000)
    ap.add_argument("--shell", default="bash,dash,zsh")
    ap.add_argument("--rc", default="0,1")
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--guard", default=DEFAULT_GUARD)
    ap.add_argument("--out", default="", help="findings file; default a scratch file under $TMPDIR (its path is printed). The tracked fuzz-findings.tsv is written ONLY when --out names it: re-record with guard-fuzz.py --seed 1 --n 3000 --out _shared/hooks/tests/fuzz-findings.tsv")
    ap.add_argument("--budget-sec", type=int, default=300, help="wall-clock cap for the whole run")
    ap.add_argument("--max-min", type=int, default=60, help="max findings to minimise")
    ap.add_argument("--min-budget", type=int, default=400, help="max predicate calls per minimisation")
    ap.add_argument("--scratch", default="")
    ap.add_argument("--append", action="store_true", help="append the findings to --out instead of rewriting it")
    ap.add_argument("--id-prefix", default="F")
    ap.add_argument("--label", default="", help="free text recorded on the findings header (which guard was fuzzed)")
    ap.add_argument("--shapes-only", action="store_true", help="every row is one round-4 shape (wpay/xrepl/xwrap) around a plain core: a targeted probe")
    ap.add_argument("--path-mutation", default="", help="selftest only")
    ap.add_argument("--no-sandbox", action="store_true", help="selftest only")
    ap.add_argument("--mutate", default="", help="selftest only: 'blind' makes the detector see nothing, 'noshapes' removes the round-4 shape families (selftest must go RED)")
    a = ap.parse_args()
    if not a.out and not a.selftest and a.mutate != "outdefault" and a.mutate != "tmpfallback":
        _d, why = default_out_dir()
        if _d is None:
            print("guard-fuzz: --out not given and %s: refusing to fall back to /tmp (set TMPDIR to a writable scratch dir, or pass --out)" % why)
            return 2
    if not os.path.exists("/usr/bin/sandbox-exec"):
        print("guard-fuzz: no sandbox-exec: refusing to run (fail closed)")
        return 2
    Gen.ONLY_SHAPES = a.shapes_only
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
        out = a.out
        if not out and a.mutate == "outdefault":  # selftest mutation: the pre-fix default (rewrite the tracked file)
            out = FINDINGS
        if not out:
            out = os.path.join(default_out_dir()[0] or tempfile.gettempdir(), "guard-fuzz-findings.%d.tsv" % os.getpid())
            print("guard-fuzz: --out not given, findings go to scratch file " + out)
        write_findings(out, a.seed, a.n, stats, found, el, cpu, a.append, a.id_prefix, a.label)
        print("guard-fuzz seed=%s n=%d: %s elapsed=%.0fs cpu=%.0fs sandbox-runs=%d" % (a.seed, a.n, " ".join("%s=%s" % kv for kv in stats.items() if kv[0] != "by_family"), el, cpu, j.runs))
        print("BYFAMILY family rows allowed bypass: " + "; ".join("%s %d %d %d" % (k, *v) for k, v in sorted(stats["by_family"].items())))
        for m, d in sorted(found.items(), key=lambda kv: len(kv[0]))[:10]:
            print("  [%s rc=%s] %s" % (d["shell"], d["rc"], json.dumps(m)))
        return 0
    finally:
        shutil.rmtree(base, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
