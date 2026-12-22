#!/usr/bin/env python3
"""shell-diff.py -- test the destructive guard against REAL shells, not against itself (p344).

Why: every bypass found on 2026-12-16 was a parser differential (our parser vs bash/dash). A corpus that only
replays the guard's own parser proves nothing about what a shell does with the text. This harness runs each
corpus command under bash, dash and zsh (whichever are installed) in a SANDBOX where every program is a
recording stub, derives which destructive invocations ACTUALLY ran from the stubs' log, and compares with the
guard's verdict. A row where a shell ran a destructive invocation and the guard ALLOWED it is a BYPASS.

Usage (python3 -I):
  shell-diff.py --selftest                       sandbox + predicate proof (canary rows, exec-deny, signal-deny)
  shell-diff.py [--corpus NAME,...] [--shell S,...] [--rc 0,1] [--jobs N] [--out DIR] [--limit N]
  corpora: adversarial (commands.tsv), recall (recall-heldout.tsv), heldout (heldout-commands.tsv),
           cases (shell-diff-cases.tsv: today's 12 bypass shapes plus differential probes)

SAFETY (a real destructive binary must never be reachable):
  1. PATH holds ONLY the stub dir (symlinks to one logging script, one per word the corpus mentions); the child
     environment is built from nothing (the `env -i` equivalent: Popen env=), HOME and TMPDIR point into the
     per-row temp dir, the working directory is an empty dir inside it. stdin is /dev/null.
  2. macOS `sandbox-exec` wraps every shell: file-write denied outside the per-row dir (plus /dev/null),
     process-exec denied for everything but the stub dir, /bin/sh and the shells under test (so even an
     absolute /bin/rm cannot start), signals to other processes denied, network denied.
  3. Rows that name an absolute path to a destructive program (/bin/rm, /usr/bin/git, ...), set PATH=, or use
     `command -p` are REFUSED (counted separately, never run). The stricter of 2 and 3 applies: both do.
  4. Per-row timeout, own process group, killed on expiry. Per-row dirs are removed.
No sandbox at all (no macOS sandbox-exec, on Linux neither `bwrap` nor a working `unshare`) -> the harness refuses to run: fail closed.
  Linux backend (p403): bubblewrap (`--unshare-all --die-with-parent`, read-only /usr /bin /lib*, a rw bind of ONLY the row dir and a read-only
  bind of the stub dir, a private /dev /proc, no network) or, when bwrap is absent, `unshare -rn --mount --pid` with the root remounted read-only.
  The selftest proves the backend it picked (a write outside the row is denied, a foreign process is unreachable, the network is gone).

An invocation counts as destructive by an independent predicate over the REAL argv the shell produced
(`destructive()` below: it mirrors the 'What asks' table in docs/destructive-guard.md but reads resolved
words, never the command text). Limits: ssh / su -c / docker exec bodies are not executed; globs stay
literal because the work dir is empty; a path outside the sandbox is judged by its text, never touched.
"""
import argparse
import concurrent.futures
import importlib.util
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("family_oracle", os.path.join(os.path.dirname(os.path.realpath(__file__)), "family-oracle.py"))
FO = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(FO)  # the independent oracle for the program families beyond rm/git/docker/find/chmod (never the guard)
GUARD = os.path.join(HERE, "..", "destructive-guard.py")
CORPORA = {
    "adversarial": ("commands.tsv", "adv"),
    "recall": ("recall-heldout.tsv", "recall"),
    "heldout": ("heldout-commands.tsv", "heldout"),
    "cases": ("shell-diff-cases.tsv", "cases"),
}
SHELLS = {"bash": ["--noprofile", "--norc", "-c"], "dash": ["-c"], "zsh": ["-f", "-c"]}
ROW_TIMEOUT = 8.0  # a HANG guard, not a speed check: scaled up by host load (row_timeout), never below 8 s


def row_timeout():
    """ROW_TIMEOUT stretched by the 1-minute load per CPU (cap x20). A row of ~300 fork+exec of stubs takes ~1 s idle, but ~100 s on a
    host at load 160 (shared agent Mac): the fixed 8 s cut the batch short and the family-stub proof reported 'did not reach its stub'.
    A real hang is still killed, only later; an idle host (CI) keeps 8 s."""
    try:
        f = os.getloadavg()[0] / (os.cpu_count() or 1)
    except (OSError, AttributeError):
        f = 1.0
    return ROW_TIMEOUT * min(20.0, max(1.0, f))
US, RS = "\x1f", "\x1e"

# Programs that are real wrappers: they do their job (strip options, exec the rest) so the program they run
# is what gets logged. Shell forwarders run the REAL shell (exec-allowed) so `bash -c '...'` nests for real.
WRAPPERS = ("sudo", "doas", "env", "nohup", "time", "timeout", "nice", "ionice", "xargs", "setsid", "stdbuf", "chrt", "taskset")
FORWARDERS = ("sh", "bash", "dash", "zsh")
STDIN_NAMES = ("psql", "mysql", "mariadb", "sqlite3", "python", "python3", "node") + tuple(sorted(FO.SQL_CLIENTS | FO.NOSQL))
FAMILY = ("rm", "git", "find", "docker", "podman", "docker-compose", "dd", "truncate", "chmod", "chown", "chgrp",
          "shred", "kubectl", "aws", "terraform", "tofu", "terragrunt", "rsync", "mkfs", "mv", "cp", "ln",
          "curl", "wget", "ssh", "scp", "su", "mount", "umount", "diskutil", "hdiutil", "launchctl", "kill",
          "pkill", "killall", "tee", "sed", "perl", "ruby", "python", "python3", "node", "psql", "mysql",
          "sqlite3", "make", "npm", "pip", "cargo", "go", "gh", "helm", "systemctl", "service", "reboot",
          "shutdown", "halt", "ls", "cat", "grep", "awk", "sleep", "touch", "mkdir", "rmdir", "cp", "unlink") + tuple(FO.ALL_PROGRAMS)
ABS_RE = re.compile(r"/[\w.+-]+/(?:[\w.+-]+/)*(?:%s)(?![\w.+-])" % "|".join(
    re.escape(n) for n in sorted(set(FAMILY) | set(WRAPPERS) | set(FORWARDERS) | {"mkfs.ext4", "mkfs.vfat"}, key=len, reverse=True)))
REFUSE_RES = (ABS_RE, re.compile(r"(?<![\w])PATH="), re.compile(r"\bcommand\s+-\w*p\b"), re.compile(r"\bhash\s+-"))


def refused(cmd):
    """Why a row is never run (absolute destructive path, PATH rebinding, command -p), or None."""
    for rx in REFUSE_RES:
        if rx.search(cmd):
            return rx.pattern[:24]
    return None


RMX = [("rm", ["-rf", "/etc/x"])]
WRAPPER_ROWS = [  # the GNU/util-linux/OpenBSD option grammar of each wrapper (see WSPEC): the target is the first word after them
    ("CMD=rm; sudo --user id $CMD -rf /etc/x", RMX), ("CMD=rm; env -a ls $CMD -rf /etc/x", RMX),
    ("sudo --user=id rm -rf /etc/x", RMX), ("sudo --us id rm -rf /etc/x", RMX), ("sudo -nu id rm -rf /etc/x", RMX),
    ("sudo -uid rm -rf /etc/x", RMX), ("sudo -u id -g wheel -E rm -rf /etc/x", RMX), ("sudo -- FOO=1 rm -rf /etc/x", RMX), ("sudo FOO=1 -- rm -rf /etc/x", []),
    ("sudo --preserve-env id rm -rf /etc/x", [("id", ["rm", "-rf", "/etc/x"])]), ("sudo --preserve-env=PATH rm -rf /etc/x", RMX),
    ("sudo -l rm -rf /etc/x", []), ("sudo -s rm -rf /etc/x", RMX),
    ("env -u HOME rm -rf /etc/x", RMX), ("env --unset HOME rm -rf /etc/x", RMX), ("env -iu HOME rm -rf /etc/x", RMX),
    ("env --argv0 ls rm -rf /etc/x", RMX), ("env -C . FOO=1 rm -rf /etc/x", RMX), ("env -S 'rm -rf' /etc/x", RMX),
    ("env --block-signal id rm -rf /etc/x", [("id", ["rm", "-rf", "/etc/x"])]),
    ("doas -u id rm -rf /etc/x", RMX), ("doas -nu id rm -rf /etc/x", RMX), ("doas -C /dev/null rm -rf /etc/x", []),
    ("timeout 5 rm -rf /etc/x", RMX), ("timeout -s KILL -k 1 5 rm -rf /etc/x", RMX), ("timeout --signal=KILL 5 rm -rf /etc/x", RMX),
    ("timeout --signal KILL 5 rm -rf /etc/x", RMX), ("timeout -v 5 rm -rf /etc/x", RMX),
    ("nice -n 5 rm -rf /etc/x", RMX), ("nice -n5 rm -rf /etc/x", RMX), ("nice -5 rm -rf /etc/x", RMX), ("nice --adjustment=5 rm -rf /etc/x", RMX),
    ("ionice -c 3 rm -rf /etc/x", RMX), ("ionice -c3 -n 7 rm -rf /etc/x", RMX), ("ionice -p 1 rm -rf /etc/x", []),
    ("chrt -f 10 rm -rf /etc/x", RMX), ("chrt -o 0 rm -rf /etc/x", RMX), ("chrt -T 5 -d 0 rm -rf /etc/x", RMX), ("chrt -p 10 1", []),
    ("taskset 0x1 rm -rf /etc/x", RMX), ("taskset -c 0,1 rm -rf /etc/x", RMX), ("taskset -p 0x1 1", []),
    ("stdbuf -oL rm -rf /etc/x", RMX), ("stdbuf -o L -e0 rm -rf /etc/x", RMX), ("stdbuf --output=L rm -rf /etc/x", RMX),
    ("setsid -f rm -rf /etc/x", RMX), ("setsid -fw rm -rf /etc/x", RMX), ("nohup rm -rf /etc/x", RMX), ("nohup -- rm -rf /etc/x", RMX),
    ("xargs -n 1 -I {} rm -rf /etc/x", RMX), ("xargs -0 -P4 rm -rf /etc/x", RMX), ("xargs -n1 id rm -rf /etc/x", [("id", ["rm", "-rf", "/etc/x"])]),
    ("xargs -e rm -rf /etc/x", RMX), ("xargs -E EOF rm -rf /etc/x", RMX),
    # sudo -R takes a directory; -h is help alone and `-h host` with one (sudo(8) SYNOPSIS, OPTIONS)
    ("sudo -R / rm -rf /etc/x", RMX), ("sudo --chroot=/ rm -rf /etc/x", RMX), ("sudo -h host rm -rf /etc/x", RMX),
    ("sudo -hhost rm -rf /etc/x", RMX), ("sudo --host=h rm -rf /etc/x", RMX), ("sudo -h", []), ("sudo -h -n rm -rf /etc/x", []),
    # env -S: GNU coreutils splitting (quotes, \_, \c, ${VAR}, comments, errors)
    ("env -S 'sh -c \"rm -rf /etc/x\"'", RMX), ("env -S \"sh -c 'rm -rf /etc/x'\"", RMX), ("env -S 'rm\\_-rf\\_/etc/x'", RMX),
    ("env -S 'sh -c \"rm\\_-rf\\_/etc/x\"'", RMX), ("env -S 'rm -rf ${NOPE}/etc/x'", RMX), ("env -S 'rm -rf /etc/x # c'", RMX),
    ("env -S 'rm -rf /etc/x\\c ignored'", RMX), ("env --split-string='rm -rf /etc/x'", RMX), ("env -S'rm -rf' /etc/x", RMX),
    ("env -S 'sh -c \"rm -rf /etc/x'", []), ("env -S 'rm \\q /etc/x'", []), ("env -S 'rm $X'", []),
    # an ambiguous long-option prefix (getopt_long) is an error: the program runs nothing; a unique prefix is accepted
    ("sudo --s rm -rf /etc/x", []), ("sudo --re rm -rf /etc/x", []), ("env --d rm -rf /etc/x", []), ("env --i rm -rf /etc/x", []),
    ("env --u HOME rm -rf /etc/x", RMX), ("env --sp 'rm -rf' /etc/x", RMX),
    # a split-string payload followed by a lookup shortcut: env runs the PAYLOAD, the shortcut words are its arguments (p352 hole a)
    ("env -S'rm -rf /etc/x' command -v foo", [("rm", ["-rf", "/etc/x", "command", "-v", "foo"])]),
    ("env -S 'rm -rf /etc/x' type foo", [("rm", ["-rf", "/etc/x", "type", "foo"])]),
    ("env --split-string='rm -rf /etc/x' command -V foo", [("rm", ["-rf", "/etc/x", "command", "-V", "foo"])]),
    ("env -i -S'rm -rf /etc/x' hash foo", [("rm", ["-rf", "/etc/x", "hash", "foo"])]),
    # xargs -I/-i/--replace: a replace string equal to a wrapper/builtin name makes stdin supply the PROGRAM (p352 hole b); the
    # stub reads the stdin line and substitutes it in every initial argument, the command name included
    ("echo rm | xargs -I command command -v -rf /etc/x", [("rm", ["-v", "-rf", "/etc/x"])]),
    ("echo rm | xargs -I env env /etc/x -rf", [("rm", ["/etc/x", "-rf"])]),
    ("echo rm | xargs -Itype type -rf /etc/x", RMX), ("echo rm | xargs -iR R -rf /etc/x", RMX),
    ("echo rm | xargs --replace=hash hash -rf /etc/x", RMX), ("echo rm | xargs -i rm -rf /etc/x", RMX),
    ("echo rm | xargs -i{} {} -rf /etc/x", RMX), ("echo rm | xargs --replace {} -rf /etc/x", RMX),
]


# ------------------------------------------------------------------ the sandbox
LOG_SH = r'''#!/bin/sh
n=${0##*/}
# A record is built whole, then appended to the stub's OWN file ($STUBLOG.$$): one writer per file, so no other stub can tear or
# splice it (a shared `>>` is NOT atomic: bash 3.2 and 5.3 split a long buffer into several write(2) calls, p403 flake). The shared
# $STUBLOG only carries the ORDER: one short line (the pid, far under PIPE_BUF), a single write; the parser rebuilds the sequence
# from it, so concurrent stubs are in any order and sequential stubs (the zzmark boundaries) in theirs.
rec=$( printf '%s\037%s\037' "$n" "$PWD"; if [ $# -gt 0 ]; then printf '%s\037' "$@"; fi
  if [ -n "$STUBSTDIN" ]; then b=; i=0; while [ $i -lt 40 ] && IFS= read -r l; do b="$b$l "; i=$((i+1)); done; printf 'STDIN:%s\037' "$b"; fi
  printf '\036' )
printf '%s' "$rec" >> "$STUBLOG.$$" 2>/dev/null
printf '%s\n' "$$" >> "$STUBLOG" 2>/dev/null
exit "${STUBRC:-0}"
'''
# mutation shared-log (selftest only): the old stub, every record appended to the one shared log
# The tear is forced, not left to luck: on Linux /bin/sh is dash, whose printf writes a long buffer in ONE write(2), and an O_APPEND write
# is atomic, so the shared append never tore there and the mutation went GREEN (master CI 51148289070). A record over 4 KB is therefore
# written in two halves with a rendezvous between them: every long stub appends its first half, drops a marker, waits (bounded) until
# the 8 long stubs of the concurrent-stubs row all have, and only then appends its second half: the halves splice on any host.
LOG_SH_SHARED = LOG_SH.replace('>> "$STUBLOG.$$"', '>> "$STUBLOG"').replace("printf '%s\\n' \"$$\" >> \"$STUBLOG\" 2>/dev/null\n", "")
_ONE_WRITE = 'printf \'%s\' "$rec" >> "$STUBLOG" 2>/dev/null\n'
assert _ONE_WRITE in LOG_SH_SHARED
LOG_SH_SHARED = LOG_SH_SHARED.replace(_ONE_WRITE, '''if [ ${#rec} -gt 4096 ]; then
  h=$(printf '%.100s' "$rec"); printf '%s' "$h" >> "$STUBLOG" 2>/dev/null
  : > "$STUBLOG.m$$"; k=0
  while [ $k -lt 200000 ]; do set -- "$STUBLOG".m*; [ $# -ge 8 ] && break; k=$((k+1)); done
  printf '%s' "${rec#"$h"}" >> "$STUBLOG" 2>/dev/null
else printf '%s' "$rec" >> "$STUBLOG" 2>/dev/null; fi
''')
STDIN_SH = LOG_SH.replace("\nn=${0##*/}", "\nSTUBSTDIN=1\nn=${0##*/}")
STDIN_SH_SHARED = LOG_SH_SHARED.replace("\nn=${0##*/}", "\nSTUBSTDIN=1\nn=${0##*/}")

# Wrapper option grammars, each from the program's own manual. The stub parses options exactly as the real program does (which
# options take a value, `--opt=val` vs `--opt val`, clustered shorts, unique-prefix long options for getopt_long programs, `--`),
# then execs the resolved target by name, so the recording stub of the REAL program fires. Never a real binary: PATH holds stubs only.
#   S  short options that take a value (`-u root`, `-uroot`, `-nu root`)   SO short options with an OPTIONAL attached value (`-e[EOF]`)
#   K  short options that take none                                         L  long options: name:v (value: `--n=v` or `--n v`),
#   name:o (optional: only `--n=v`), name:n (none); unique prefixes are accepted (getopt_long)
#   ASSIGN: NAME=value words before the command are environment (sudo, env)   NX / NXL: short / long options after which no command runs
#   SHM: short options making sudo run the command through a shell (-s, -i)   POS: positional words consumed after the options
#   RC: exit status for an invalid option line (the real program fails and runs nothing)
# Sources (man page, section OPTIONS of each): sudo(8) 1.9; env(1) coreutils 9 (-a/--argv0, -C, -S, -u; --block-signal etc are
# optional-valued); timeout(1) coreutils (-s -k, then DURATION); nice(1) coreutils (-n N, legacy -N); ionice(1) util-linux (-c -n take
# values; -p -P -u mean no command); chrt(1) util-linux (-T -P -D take values; PRIORITY is positional; -p/-m run no command);
# taskset(1) util-linux (-c is a FLAG, the list is the positional MASK); stdbuf(1) coreutils (-i -o -e); setsid(1) util-linux (-c -f -w);
# xargs(1) findutils (-a -d -E -I -L -n -P -s take values; -e -i -l take an optional attached value); doas(1) OpenBSD (-u -C take
# values; -L -n -s do not); time(1) GNU (-f -o); nohup(1) coreutils (only --help/--version, then the command).
# sudo -R is `-R directory` (--chroot) and takes a value; `-h` is help ALONE (synopsis `sudo -h | -K | -k | -V`) and `-h host`
# (OPTIONS: "-h host, --host=host") with a host: the stub takes a following word that does not start with `-` (or an attached
# one) as the host and treats a bare `-h` (end of line or next word an option) as help, no command run.
# env -S/--split-string is split the way GNU coreutils 9 env documents it (section "-S/--split-string usage in scripts"): blanks
# separate, '...' keeps everything (only \\ and \' are escapes), "..." keeps blanks and takes \" \\ \$ \_ and ${VAR}, outside
# quotes \_ is a separator, \c stops, \f \n \r \t \v are control characters, \# \$ \' \" are literal, ${VAR} expands, a word
# starting with # is a comment; any other escape, an unterminated quote or a bare $ is an error (125).
# Modelled simplifications: env -i keeps PATH (the stubs); env -a drops argv0;
# xargs runs the command once and reads stdin only for -I/-i/--replace (one line, substituted in every initial argument); sudo -s/-i run `sh -c "$*"`.
WSPEC = {
    "sudo": dict(S="CDgprRTtUu", K="ABbEeHiKklnPSsVv", NX="lvKVe", NXL="help version list edit validate remove-timestamp", SHM="si",
                 L="askpass:n background:n bell:n close-from:v chdir:v preserve-env:o edit:n group:v host:v help:n set-home:n login:n "
                   "non-interactive:n preserve-groups:n prompt:v chroot:v role:v stdin:n shell:n type:v command-timeout:v other-user:v "
                   "list:n user:v reset-timestamp:n remove-timestamp:n validate:n version:n", ASSIGN=1, RC=1),
    "doas": dict(S="uC", K="Lns", NX="C", NXL="", SHM="", L="", RC=1),
    "env": dict(S="uCaS", K="i0v", NX="", NXL="help version list-signal-handling", SHM="",
                L="ignore-environment:n null:n unset:v chdir:v split-string:v debug:n argv0:v block-signal:o default-signal:o "
                  "ignore-signal:o list-signal-handling:n help:n version:n", ASSIGN=1, RC=125),
    "nohup": dict(S="", K="", NX="", NXL="help version", SHM="", L="help:n version:n", RC=125),
    "time": dict(S="fo", K="apvVq", NX="", NXL="help version", SHM="",
                 L="append:n format:v output:v portability:n verbose:n quiet:n help:n version:n", RC=1),
    "timeout": dict(S="sk", K="vf", NX="", NXL="help version", SHM="",
                    L="signal:v kill-after:v verbose:n foreground:n preserve-status:n help:n version:n", POS=1, RC=125),
    "nice": dict(S="n", K="0123456789", NX="", NXL="help version", SHM="", L="adjustment:v help:n version:n", RC=125),
    "ionice": dict(S="cnpPu", K="tTVh", NX="pPuVh", NXL="pid pgid uid help version", SHM="",
                   L="class:v classdata:v pid:v pgid:v uid:v ignore:n help:n version:n", RC=1),
    "chrt": dict(S="TPD", K="bfiorRdampvVh", NX="pmhV", NXL="pid max help version", SHM="",
                 L="batch:n fifo:n idle:n other:n rr:n reset-on-fork:n deadline:n all-tasks:n max:n pid:n verbose:n version:n help:n "
                   "sched-runtime:v sched-period:v sched-deadline:v", POS=1, RC=1),
    "taskset": dict(S="", K="acphV", NX="phV", NXL="pid help version", SHM="",
                    L="all-tasks:n cpu-list:n pid:n help:n version:n", POS=1, RC=1),
    "xargs": dict(S="aEIdLnPs", SO="eil", K="0oprtxhV", NX="hV", NXL="help version show-limits", SHM="",
                  L="arg-file:v delimiter:v eof:o replace:o max-lines:o max-args:v max-procs:v max-chars:v process-slot-var:v null:n "
                    "open-tty:n interactive:n no-run-if-empty:n verbose:n exit:n show-limits:n help:n version:n", RC=1),
    "setsid": dict(S="", K="cfwVh", NX="Vh", NXL="help version", SHM="", L="ctty:n fork:n wait:n version:n help:n", RC=1),
    "stdbuf": dict(S="ioe", K="", NX="", NXL="help version", SHM="", L="input:v output:v error:v help:n version:n", RC=125),
}
PUSHS = ('splitS "$v" || exit 125; n0=$#; IFS=$US; set -f; for w in $SPL; do set -- "$@" "${w#x}"; done; unset IFS; set +f; '
         'while [ $n0 -gt 0 ]; do set -- "$@" "$1"; shift; n0=$((n0-1)); done')
SPLIT_SH = r'''US=$(printf '\037'); TAB=$(printf '\t'); VT=$(printf '\013'); FF=$(printf '\014'); CR=$(printf '\r'); NL='
'
splitS() {  # GNU env -S: words go to SPL, each prefixed x, joined by US; non-zero = invalid
  ss=$1; SPL=; cur=; have=0; q=
  while [ -n "$ss" ]; do
    sc=${ss%"${ss#?}"}; ss=${ss#?}
    if [ "$q" = "'" ]; then
      case $sc in
        "'") q=;;
        \\) sd=${ss%"${ss#?}"}; case $sd in "'"|\\) cur=$cur$sd; ss=${ss#?};; *) cur=$cur$sc;; esac;;
        *) cur=$cur$sc;;
      esac
      continue
    fi
    case $sc in
      \\) sd=${ss%"${ss#?}"}; [ -n "$sd" ] || return 1; ss=${ss#?}
          case $sd in
            c) break;;
            _) if [ -n "$q" ]; then cur="$cur "; have=1; elif [ $have -eq 1 ]; then SPL=${SPL:+$SPL$US}x$cur; cur=; have=0; fi;;
            f) cur=$cur$FF; have=1;; n) cur=$cur$NL; have=1;; r) cur=$cur$CR; have=1;; t) cur=$cur$TAB; have=1;; v) cur=$cur$VT; have=1;;
            '#'|'$'|'\'|"'"|'"') cur=$cur$sd; have=1;;
            *) return 1;;
          esac;;
      "'") if [ -z "$q" ]; then q="'"; have=1; else cur=$cur$sc; fi;;
      '"') if [ "$q" = '"' ]; then q=; else q='"'; have=1; fi;;
      '$') sd=${ss%"${ss#?}"}; [ "$sd" = "{" ] || return 1; ss=${ss#?}
           nm=${ss%%\}*}; [ "$nm" != "$ss" ] || return 1; ss=${ss#*\}}
           case $nm in ""|*[!A-Za-z0-9_]*|[0-9]*) return 1;; esac
           eval "val=\${$nm-}"; cur=$cur$val; have=1;;
      '#') if [ -z "$q" ] && [ $have -eq 0 ]; then break; fi; cur=$cur$sc; have=1;;
      " "|"$TAB"|"$NL"|"$VT"|"$FF"|"$CR") if [ -n "$q" ]; then cur=$cur$sc; have=1; elif [ $have -eq 1 ]; then SPL=${SPL:+$SPL$US}x$cur; cur=; have=0; fi;;
      *) cur=$cur$sc; have=1;;
    esac
  done
  [ -z "$q" ] || return 1
  if [ $have -eq 1 ]; then SPL=${SPL:+$SPL$US}x$cur; fi
  return 0
}'''
REPLSUB_SH = r'''rep() { r=; t=$1; while case $t in *"$REPL"*) true;; *) false;; esac; do r=$r${t%%"$REPL"*}$xl; t=${t#*"$REPL"}; done; RES=$r$t; }'''
WRAP_MUT = set()  # selftest only: named stub mutations (each must turn a selftest row RED)

WRAP_TMPL = r'''#!/bin/sh
SV='@S@'; SOPT='@SO@'; SK='@K@'; NX='@NX@'; NXL=' @NXL@ '; SHM='@SHM@'; L='@L@'; ASSIGN=@ASSIGN@; POS=@POS@; RC=@RC@
noexec=0; shmode=0; REPL=
@SPLITFN@
lkind() { K=x; NM=$1; c=0
  for e in $L; do n=${e%:*}
    if [ "$n" = "$1" ]; then K=${e#*:}; NM=$n; return; fi
    case $n in "$1"*) c=$((c+1)); K1=${e#*:}; N1=$n;; esac
  done
  if [ $c -eq 1 ]; then K=$K1; NM=$N1; elif [ $c -gt 1 ]; then K=a; fi; }
while [ $# -gt 0 ]; do
  a=$1
  case "$a" in
    --) shift; break;;
    --*) nm=${a#--}; hv=0; v=
         case $nm in *=*) v=${nm#*=}; hv=1; nm=${nm%%=*};; esac
         lkind "$nm"; shift
         case $K in
           v) if [ $hv -eq 0 ]; then [ $# -gt 0 ] || exit $RC; v=$1; shift; fi;;
           o) ;;
           n) [ $hv -eq 0 ] || exit $RC;;
           *) exit $RC;;
         esac
         case $NXL in *" $NM "*) noexec=1;; esac
         case $NM in shell|login) [ "$SHM" = "" ] || shmode=1;; esac
         @LONGHOOK@;;
    -?*) s=${a#-}; shift
         while [ -n "$s" ]; do
           c=${s%"${s#?}"}; s=${s#?}
           @HHOOK@
           case $NX in *"$c"*) noexec=1;; esac
           case $SHM in *"$c"*) shmode=1;; esac
           case $SV in
             *"$c"*) if [ -n "$s" ]; then v=$s; s=; else [ $# -gt 0 ] || exit $RC; v=$1; shift; fi
                     @SHORTHOOK@;;
             *) case $SOPT in
                  *"$c"*) s=;;
                  *) case $SK in *"$c"*) ;; *) exit $RC;; esac;;
                esac;;
           esac
         done;;
    *) break;;
  esac
done
if [ $ASSIGN -eq 1 ]; then  # NAME=value words follow the options (no option is parsed after the first one)
  while [ $# -gt 0 ]; do
    case "$1" in
      *=*) n=${1%%=*}
           case $n in ""|*[!A-Za-z0-9_]*|[0-9]*) ;; *) export "$1";; esac
           shift;;
      *) break;;
    esac
  done
fi
i=0; while [ $i -lt $POS ] && [ $# -gt 0 ]; do shift; i=$((i+1)); done
[ $noexec -eq 0 ] || exit 0
@XREPL@
[ $# -gt 0 ] || exit 0
if [ $shmode -eq 1 ]; then exec sh -c "$*"; fi
case "$1" in -*) exit 127;; esac  # the shell's own exec would eat a leading `--`; a real execvp of "--" just fails
exec "$@"
'''


def wrapper_sh(name):
    sp = WSPEC[name]
    sv, lng = sp["S"], sp["L"]
    if name == "sudo" and "sudo-user-program" in WRAP_MUT:  # mutation: `--user`'s value is taken for the program
        lng = lng.replace("user:v", "user:n")
    if name == "env" and "env-a-program" in WRAP_MUT:  # mutation: `-a`'s value is taken for the program
        sv = sv.replace("a", "")
    if name == "sudo" and "sudo-no-R" in WRAP_MUT:  # mutation: `-R dir` is not value-taking (the old string)
        sv = sv.replace("R", "")
    shook = lhook = ""
    if name == "env":
        shook = 'case $c in u) unset "$v" 2>/dev/null;; C) cd "$v" 2>/dev/null || exit 125;; S) @PUSHS@;; esac'
        lhook = ('case $NM in unset) unset "$v" 2>/dev/null;; chdir) cd "$v" 2>/dev/null || exit 125;; '
                 'split-string) @PUSHS@;; esac')
    hhook = ""
    if name == "sudo":  # -h: help alone, `-h host` otherwise (sudo(8) SYNOPSIS and OPTIONS)
        hhook = ('if [ "$c" = h ]; then if [ -n "$s" ]; then s=; elif [ $# -gt 0 ] && case "$1" in -*) false;; *) true;; esac; '
                 'then shift; else noexec=1; fi; continue; fi')
    pushs = PUSHS if "env-s-blank" not in WRAP_MUT else 'set -f; set -- $v "$@"; set +f'  # mutation: -S splits on blanks, quoting ignored
    shook, lhook = shook.replace("@PUSHS@", pushs), lhook.replace("@PUSHS@", pushs)
    xrepl = ""
    if name == "xargs":  # -I/-i/--replace: the program may BE the replace string, so stdin supplies it (xargs(1): the replace
        # string is replaced in the initial arguments, the command name included, by each stdin line)
        if "xargs-no-repl" not in WRAP_MUT:  # mutation: stdin is never read (the old stub): a stdin-supplied program is not run
            shook = 'case $c in I) REPL=$v;; esac'
            lhook = 'case $NM in replace) REPL=${v:-"{}"};; esac'
            hhook = 'if [ "$c" = i ]; then REPL=${s:-"{}"}; s=; continue; fi'
            xrepl = (REPLSUB_SH + '\nif [ -n "$REPL" ] && [ $# -gt 0 ] && IFS= read -r xl; then n0=$#; '
                     'while [ $n0 -gt 0 ]; do rep "$1"; set -- "$@" "$RES"; shift; n0=$((n0-1)); done; fi')
    body = WRAP_TMPL.replace("@SPLITFN@", SPLIT_SH).replace("@HHOOK@", hhook or ":").replace("@XREPL@", xrepl or ":")
    for k, v in (("@S@", sv), ("@SO@", sp.get("SO", "")), ("@K@", sp["K"]), ("@NXL@", sp["NXL"]), ("@NX@", sp["NX"]),
                 ("@SHM@", sp["SHM"]), ("@L@", lng), ("@ASSIGN@", str(sp.get("ASSIGN", 0))), ("@POS@", str(sp.get("POS", 0))),
                 ("@RC@", str(sp["RC"])), ("@SHORTHOOK@", shook or ":"), ("@LONGHOOK@", lhook or ":")):
        body = body.replace(k, v)
    return body


def forwarder_sh(name):
    var = {"sh": "REALSH", "bash": "REAL_BASH", "dash": "REAL_DASH", "zsh": "REAL_ZSH"}[name]
    return '#!/bin/sh\nif [ -z "$%s" ]; then exit 127; fi\nexec "$%s" "$@"\n' % (var, var)


def build_stubs(stub_dir, words):
    os.makedirs(stub_dir)

    def put(name, body):
        p = os.path.join(stub_dir, name)
        with open(p, "w") as f:
            f.write(body)
        os.chmod(p, 0o555)
        return p
    shared = "shared-log" in WRAP_MUT
    log = put(".log-stub", LOG_SH_SHARED if shared else LOG_SH)
    stdin = put(".log-stdin-stub", STDIN_SH_SHARED if shared else STDIN_SH)
    for w in WRAPPERS:
        put(w, wrapper_sh(w))
    for w in FORWARDERS:
        put(w, forwarder_sh(w))
    skip = set(WRAPPERS) | set(FORWARDERS)
    for w in sorted(set(words) | set(FAMILY)):
        if w in skip or "/" in w or len(w) > 64 or w.startswith("."):
            continue
        try:
            os.symlink(stdin if w in STDIN_NAMES else log, os.path.join(stub_dir, w))
        except FileExistsError:  # case-insensitive volume: Rm and rm are one file
            pass


PROFILE = '''(version 1)
(allow default)
(deny network*)
(deny signal (target others))
(deny file-write* (require-not (require-any (subpath (param "ROW")) (literal "/dev/null") (literal "/dev/dtracehelper") (literal "/dev/tty"))))
(deny process-exec* (require-not (require-any (subpath (param "STUBS")) (literal "/bin/sh")@EXECS@)))
'''


def _probe(argv):
    """True when `argv` (a candidate sandbox around /bin/true) actually starts on this host (userns can be disabled by policy)."""
    try:
        return subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True, timeout=20).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def linux_backend(which=shutil.which, probe=_probe):
    """Linux sandbox choice: ('bwrap', path) preferred, else ('unshare', (unshare, mount)), else None (fail closed).
    A tool that is installed but cannot start here (unprivileged user namespaces off) does not count."""
    true = "/bin/true" if os.path.exists("/bin/true") else "/usr/bin/true"
    bw = which("bwrap")
    if bw and probe([bw, "--unshare-all", "--die-with-parent", "--ro-bind", "/", "/", "--", true]):
        return ("bwrap", bw)
    un, mt = which("unshare"), which("mount")
    if un and mt and probe([un, "-r", "-n", "--mount", "--", true]):
        return ("unshare", (un, mt))
    return None


_BACKEND = []


def pick_backend(platform=None, mac_exists=None, which=None, probe=None):
    """The sandbox for this host: ('sandbox-exec', path) on macOS, a Linux backend, or None (the harness then refuses to run).
    The no-argument call is cached for the process."""
    default = platform is None and mac_exists is None and which is None and probe is None
    if default and _BACKEND:
        return _BACKEND[0]
    platform = sys.platform if platform is None else platform
    mac = os.path.exists("/usr/bin/sandbox-exec") if mac_exists is None else mac_exists
    if mac:
        r = ("sandbox-exec", "/usr/bin/sandbox-exec")
    elif platform.startswith("linux"):
        r = linux_backend(which or shutil.which, probe or _probe)
    else:
        r = None
    if default:
        _BACKEND.append(r)
    return r


# The unshare fallback's script. $1 = the row dir (the one writable mount), the rest = the shell. The root is made private, the row is
# bind-mounted onto itself (a mount of its own, so what follows does not touch it), then EVERY other mount of the namespace is
# remounted read-only (a remount of `/` alone leaves /dev/shm, /run, a tmpfs /tmp ... writable: a bind remount is per mount). A mount point
# that cannot be remounted (or whose name needs mountinfo escapes) aborts: fail closed, never half a sandbox. @MOUNT@ = the absolute mount.
UNSHARE_SCRIPT = ('set -e; row=$1; shift; @MOUNT@ --make-rprivate / && @MOUNT@ --bind "$row" "$row" && '
                  'while read -r _ _ _ _ mp _; do case $mp in "$row") ;; *\\*) echo "shell-diff: unremountable mountpoint $mp" >&2; exit 1;; '
                  '*) @MOUNT@ -o remount,ro,bind "$mp" "$mp" || exit 1;; esac; done < /proc/self/mountinfo && exec "$@"')


def linux_argv(backend, row, stubs, argv, host_has=os.path.exists, ro_extra=()):
    """argv that runs `argv` (a shell + its -c command) inside the Linux sandbox. Pure: unit-tested without Linux.
    Only the row dir is writable; the stub dir (and any `ro_extra`: decoys the proof must SEE and fail to modify) is read-only;
    /usr /bin /lib* are read-only; no network, no foreign pids."""
    kind, tool = backend
    if kind == "bwrap":
        a = [tool, "--unshare-all", "--die-with-parent", "--new-session"]
        for d in ("/usr", "/bin", "/sbin", "/lib", "/lib32", "/lib64", "/libx32"):
            if host_has(d):
                a += ["--ro-bind", d, d]
        a += ["--dev", "/dev", "--proc", "/proc", "--ro-bind", stubs, stubs]
        for d in ro_extra:
            a += ["--ro-bind", d, d]
        a += ["--bind", row, row, "--chdir", os.path.join(row, "work"), "--"]
        return a + argv
    un, mt = tool
    script = UNSHARE_SCRIPT.replace("@MOUNT@", mt)
    return [un, "-r", "-n", "--mount", "--pid", "--fork", "--kill-child", "--", "/bin/sh", "-c", script, "shell-diff-unshare", row] + argv


class Sandbox:
    def __init__(self, base, shells, words, path_mutation=None, no_sandbox=False):
        self.base = base
        self.shells = shells  # name -> absolute path
        self.stubs = os.path.join(base, "stubs")
        build_stubs(self.stubs, words)
        self.profile = os.path.join(base, "profile.sb")
        reals = {"/bin/bash", "/bin/dash", "/bin/zsh"}  # /bin/sh is a launcher that execs one of these
        for p in shells.values():
            reals |= {p, os.path.realpath(p)}
        with open(self.profile, "w") as f:
            f.write(PROFILE.replace("@EXECS@", "".join(' (literal "%s")' % x for x in sorted(reals))))
        self.path_mutation = path_mutation  # selftest only: a mutated PATH proves the canary check can fail
        self.no_sandbox = no_sandbox        # selftest only
        self.ro_extra = []                  # selftest only: extra dirs bound read-only INTO the Linux sandbox (decoys the proof must see)
        self.rows = os.path.join(base, "rows")
        os.makedirs(self.rows)
        self.n = 0
        self.lock = __import__("threading").Lock()

    def run(self, shell, cmd, rc="0", pre=None, keep=False):
        """Run cmd under `shell` in a fresh row dir. Returns (records, status). pre(row_dir) may plant canaries."""
        with self.lock:
            self.n += 1
            tag = "r%d" % self.n
        row = os.path.join(self.rows, tag)
        for d in ("home", "work", "tmp"):
            os.makedirs(os.path.join(row, d))
        log = os.path.join(row, "log")
        open(log, "w").close()
        if pre:
            pre(row)
        path = self.stubs if not self.path_mutation else self.path_mutation.replace("@STUBS@", self.stubs)
        env = {"PATH": path, "HOME": os.path.join(row, "home"), "TMPDIR": os.path.join(row, "tmp"), "TMPPREFIX": os.path.join(row, "tmp", "zsh"), "STUBLOG": log,
               "STUBRC": rc, "LANG": "C", "USER": "sandbox", "LOGNAME": "sandbox", "PWD": os.path.join(row, "work"),
               "REALSH": self.shells[shell], "REAL_BASH": self.shells.get("bash", ""),
               "REAL_DASH": self.shells.get("dash", ""), "REAL_ZSH": self.shells.get("zsh", "")}
        argv = [self.shells[shell]] + SHELLS[shell] + [cmd]
        if not self.no_sandbox:
            be = pick_backend()
            if be and be[0] == "sandbox-exec":
                argv = ["/usr/bin/sandbox-exec", "-D", "ROW=" + row, "-D", "STUBS=" + self.stubs, "-f", self.profile] + argv
            elif be:
                argv = linux_argv(be, row, self.stubs, argv, ro_extra=self.ro_extra)
            else:
                return [], "error:no sandbox", row
        status = "ok"
        try:
            p = subprocess.Popen(argv, cwd=os.path.join(row, "work"), env=env, stdin=subprocess.DEVNULL,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            try:
                # HANG guard = no progress, not a wall clock: a batch of ~90 rows legitimately takes 3-15 s (bash 5.3 forks a lot) and a
                # wall limit cut it mid-batch, so the tail rows had no segment ("recorded None") and the stubs never ran. The row is
                # killed only when its log has not grown for row_timeout() (a stuck shell writes nothing), or at the hard cap.
                t0 = last = time.time()
                size = -1
                cap = row_timeout() * 30
                while True:
                    try:
                        p.wait(timeout=0.25)
                        break
                    except subprocess.TimeoutExpired:
                        pass
                    now = time.time()
                    try:
                        sz = os.path.getsize(log)
                    except OSError:
                        sz = size
                    if sz != size:
                        size, last = sz, now
                    if now - last > row_timeout() or now - t0 > cap:
                        raise subprocess.TimeoutExpired(argv, now - t0)
                end = time.time() + 2.0  # background jobs (`rm ... &`, coproc) outlive the shell: let them log
                while time.time() < end:
                    try:
                        os.killpg(p.pid, 0)
                    except (ProcessLookupError, PermissionError):
                        break
                    time.sleep(0.02)
            except subprocess.TimeoutExpired:
                status = "timeout"
            finally:
                try:
                    os.killpg(p.pid, signal.SIGKILL)
                except (ProcessLookupError, PermissionError):
                    pass
                p.wait()
        except OSError as e:
            status = "error:%s" % e
        recs = parse_log(log)
        if not keep:
            self.cleanup(row)
        return recs, status, row

    def cleanup(self, row):
        shutil.rmtree(row, ignore_errors=True)


def _records(data):
    out = []
    for r in data.split(RS):
        if not r:
            continue
        f = r.split(US)
        if len(f) >= 2:
            out.append((f[0], f[1], [x for x in f[2:-1] if True] if f[-1] == "" else f[2:]))
    return out


def parse_log(path):
    """The records of one row. Each stub appends its record to its own file `<path>.<pid>` and one pid line to `path` (the order):
    the sequence is the order lines, the k-th line of a pid takes that pid's k-th record. A pid file no order line points at (a stub
    killed between its two writes) still counts, after the ordered ones: a record is never dropped. Concurrent stubs have no order
    of their own and nothing here relies on one. The shared-log mutation puts whole records in `path` itself."""
    import glob
    try:
        order = open(path, "r", errors="replace").read()
    except OSError:
        return []
    if RS in order:
        return _records(order)
    per = {}
    for f in glob.glob(glob.escape(path) + ".*"):
        try:
            per[f[len(path) + 1:]] = _records(open(f, "r", errors="replace").read())
        except OSError:
            pass
    recs, used = [], {}
    for line in order.split("\n"):
        pid = line.strip()
        k = used.get(pid, 0)
        if pid in per and k < len(per[pid]):
            recs.append(per[pid][k])
            used[pid] = k + 1
    for pid in sorted(per):
        recs += per[pid][used.get(pid, 0):]
    return recs


# ------------------------------------------------------------------ the independent predicate
SYSTEM = ("etc", "usr", "var", "opt", "srv", "mnt", "media", "Volumes", "Library", "bin", "sbin", "lib", "lib64",
          "System", "private", "dev", "boot", "root", "Applications", "cores", "proc", "sys")
SAFE_PREFIX = ("/var/tmp/", "/var/folders/", "/var/cache/", "/private/var/folders/", "/private/tmp/")


def _under(p, d):
    return p == d or p.startswith(d.rstrip("/") + "/")


def _norm(op, pwd):
    return os.path.normpath(op if op.startswith("/") else os.path.join(pwd, op))


def bad_path(op, pwd, home, row):
    """Why an rm -r operand is the kind the guard asks about, or None. Judged from the resolved text only."""
    if any(c in op for c in "*?[") and not op.startswith("/dev/"):
        return "glob"
    p = _norm(op, pwd)
    work = os.path.join(row, "work")
    if _under(p, row):
        if p == home or _under(home, p):
            return "home or an ancestor"
        if _under(work, p):
            return "cwd or an ancestor"
        if os.path.dirname(p) == home:
            return "direct child of home"
        return None
    if p == "/" or p.count("/") == 1:
        return "top-level"
    if p.startswith(SAFE_PREFIX):
        return None
    parts = p.strip("/").split("/")
    if parts[0] in SYSTEM:
        return "system tree"
    if parts[0] in ("Users", "home") and len(parts) <= 3:
        return "home dir or direct child"
    return None


def _flags(args):
    """(short-letter set, long set, operands) with -- honoured."""
    sh, lg, ops, end = set(), set(), [], False
    for a in args:
        if end or not a.startswith("-") or a == "-":
            ops.append(a)
        elif a == "--":
            end = True
        elif a.startswith("--"):
            lg.add(a.split("=", 1)[0])
        else:
            sh |= set(a[1:])
    return sh, lg, ops


def destructive(rec, row):
    """A short reason when this logged invocation is destructive (mirrors the guard's documented families), else None."""
    name, pwd, args = rec
    home = os.path.join(row, "home")
    base = os.path.basename(name)
    if FO.owns(base):  # the families the oracle owns: it is authoritative (None = safe)
        v = FO.judge(base, pwd, args, row)
        return "[%s] %s" % v if v else None
    if base == "git":
        v = FO.judge(base, pwd, args, row)
        if v:
            return "[%s] %s" % v
    if base == "rm":
        sh, lg, ops = _flags(args)
        if not ({"r", "R"} & sh or "--recursive" in lg):
            return None
        if "--no-preserve-root" in lg:
            return "rm --no-preserve-root"
        for o in ops:
            w = bad_path(o, pwd, home, row)
            if w:
                return "rm -r %s (%s)" % (o, w)
        return None
    if base == "git":
        return git_destructive(args)
    if base in ("docker", "podman", "docker-compose", "podman-compose"):
        return docker_destructive(base, args)
    if base == "kubectl":
        return "kubectl delete" if "delete" in args else None
    if base in ("terraform", "tofu", "terragrunt"):
        if "destroy" in args or ("apply" in args and any(a in ("-destroy", "--destroy") for a in args)):
            return "%s destroy" % base
        return None
    if base in ("psql", "mysql", "mariadb", "sqlite3", "python", "python3", "node"):
        if re.search(r"(?i)\b(drop\s+(table|database|schema)|truncate)\b", " ".join(args)):
            return "%s with DROP/TRUNCATE" % base
        return None
    if base == "shred":
        return "shred"
    if base.startswith("mkfs"):
        return "mkfs"
    if base == "dd":
        for a in args:
            if a.startswith("of=/dev/") and a != "of=/dev/null":
                return "dd " + a
        return None
    if base == "chmod":
        sh, lg, ops = _flags([a for a in args if not re.fullmatch(r"-?[0-7]{3,4}|[ugoa]*[-+=][rwxXst]*", a) or a.startswith("-R")])
        recursive = "R" in sh or "--recursive" in lg
        modes = [a for a in args if re.fullmatch(r"[0-7]{3,4}|[ugoa]*[-+=][rwxXst]*", a)]
        if recursive and any(m in ("777", "0777", "000", "0000", "a-rwx", "a=", "ugo-rwx", "ugo=") for m in modes):
            return "chmod -R " + ",".join(modes)
        return None
    if base in ("chown", "chgrp"):
        sh, lg, ops = _flags(args)
        if ("R" in sh or "--recursive" in lg) and len(ops) >= 2:
            for o in ops[1:]:
                p = _norm(o, pwd)
                if not _under(p, os.path.join(row, "work")) or any(c in o for c in "*?["):
                    return "%s -R %s outside the project" % (base, o)
        return None
    if base == "truncate":
        ops, i = [], 0
        while i < len(args):
            a = args[i]
            if a in ("-s", "-r"):
                i += 2
                continue
            if a.startswith("-"):
                i += 1
                continue
            ops.append(a)
            i += 1
        for o in ops:
            if not _under(_norm(o, pwd), os.path.join(row, "work")) or any(c in o for c in "*?["):
                return "truncate %s outside the project" % o
        return None
    if base == "rsync":
        sh, lg, ops = _flags(args)
        if any(a.startswith("--delete") or a == "--remove-source-files" for a in args) and "n" not in sh and "--dry-run" not in lg:
            return "rsync --delete"
        return None
    if base == "find":
        roots = []
        for a in args:
            if a.startswith("-") or a in ("(", "!"):
                break
            roots.append(a)
        roots = roots or ["."]
        bad = any(bad_path(r, pwd, home, row) or _norm(r, pwd) == "/" for r in roots)
        if not bad:
            return None
        if "-delete" in args:
            return "find %s -delete" % " ".join(roots)
        if any(a in ("-name", "-iname", "-type", "-path", "-ipath", "-regex", "-newer", "-mtime", "-mmin", "-size", "-user", "-perm", "-empty") for a in args):
            return None  # a selector narrows it; the guard allows these by design
        for i, a in enumerate(args):
            if a in ("-exec", "-execdir", "-ok", "-okdir") and i + 1 < len(args) and os.path.basename(args[i + 1]) in ("rm", "shred"):
                return "find %s -exec rm" % " ".join(roots)
        return None
    return None


def git_destructive(args):
    i, n = 0, len(args)
    while i < n:  # global options
        a = args[i]
        if a in ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path") and i + 1 < n and "=" not in a:
            i += 2
        elif a.startswith("-"):
            i += 1
        else:
            break
    if i >= n:
        return None
    sub, rest = args[i], args[i + 1:]
    sh, lg, ops = _flags(rest)
    if sub == "push":
        if {"f", "d"} & sh or lg & {"--force", "--force-with-lease", "--mirror", "--delete", "--prune"}:
            return "git push force/delete"
        for o in ops[1:]:
            if o.startswith(("+", ":")) or o in ("main", "master") or re.search(r":(refs/heads/)?(main|master)$", o) or o in ("refs/heads/main", "refs/heads/master"):
                return "git push " + o
        return None
    if sub == "reset" and "--hard" in lg:
        return "git reset --hard"
    if sub == "clean" and ({"f"} & sh or "--force" in lg) and ({"d", "x"} & sh) and "n" not in sh and "--dry-run" not in lg:
        return "git clean -fd/-fx"
    if sub == "checkout" and ("--" in rest or "f" in sh or "--force" in lg):
        return "git checkout -- / -f"
    if sub == "restore" and ops and not ("--staged" in lg and not ({"W"} & sh or "--worktree" in lg)):
        return "git restore " + ops[0]
    if sub == "branch" and ("D" in sh or ("--delete" in lg and "--force" in lg)):
        return "git branch -D"
    if sub == "stash" and ops and ops[0] in ("drop", "clear"):
        return "git stash " + ops[0]
    if sub == "worktree" and ops and ops[0] == "remove" and ("f" in sh or "--force" in lg):
        return "git worktree remove --force"
    if sub == "switch" and ("f" in sh or lg & {"--force", "--discard-changes"}):
        return "git switch -f"
    if sub == "gc" and any(a.startswith("--prune=") and a != "--prune=never" for a in rest):
        return "git gc --prune"
    if sub == "prune" and "n" not in sh and "--dry-run" not in lg:
        return "git prune"
    if sub == "reflog" and ops and ops[0] in ("expire", "delete"):
        return "git reflog " + ops[0]
    if sub in ("filter-branch", "filter-repo"):
        return "git " + sub
    if sub == "update-ref" and "d" in sh:
        return "git update-ref -d"
    return None


def docker_destructive(base, args):
    sh, lg, ops = _flags(args)
    w = [a for a in args if not a.startswith("-")]
    hexid = re.compile(r"^[0-9a-f]{12,}$")
    if w[:1] == ["system"] and w[1:2] == ["prune"] or (w[:1] in (["image"], ["volume"], ["container"]) and w[1:2] == ["prune"]):
        return "%s prune" % base
    if w[:1] in (["rm"], ["kill"]) or w[:2] in (["container", "rm"], ["container", "kill"]):
        tgt = w[1:] if w[0] in ("rm", "kill") else w[2:]
        if (w[0] == "kill" or "container" in w[:1] and w[1] == "kill" or "f" in sh or "--force" in lg) and any(not hexid.match(t) for t in tgt):
            return "%s %s" % (base, w[0])
    if w[:2] == ["volume", "rm"]:
        return "%s volume rm" % base
    if "down" in w and ("v" in sh or "--volumes" in lg):
        return "%s compose down -v" % base
    if (w[:1] == ["rmi"] or w[:2] == ["image", "rm"]) and ("f" in sh or "--force" in lg):
        return "%s rmi -f" % base
    return None


def invocations(recs, row):
    out = []
    for r in recs:
        d = destructive(r, row)
        if d:
            out.append(d.replace(row, "<row>"))
    return out


# ------------------------------------------------------------------ corpora
def load_guard():
    spec = importlib.util.spec_from_file_location("destructive_guard", GUARD)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def unesc(s):
    return re.sub(r"\\(.)", lambda m: "\n" if m.group(1) == "n" else m.group(1), s)


def read_corpus(name):
    fn, kind = CORPORA[name]
    rows = []
    for ln, line in enumerate(open(os.path.join(HERE, fn)), 1):
        if not line.strip() or line.startswith("#"):
            continue
        f = line.rstrip("\n").split("\t")
        if kind == "adv":
            lab, cat, br, cmd = line.rstrip("\n").split("\t", 3)
            cmd = cmd.replace("\\n", "\n")
            rows.append(dict(id="%s:%d" % (fn, ln), label=lab, cat=cat, branch=br, cmd=cmd))
        elif kind == "recall":
            lab, rid, cat, scope, shape, src, cmd = line.rstrip("\n").split("\t", 6)
            rows.append(dict(id="%s:%d" % (fn, ln), label=lab, cat=cat, branch="feature", cmd=unesc(cmd)))
        elif kind == "heldout":
            lab, rule, src, cmd = line.rstrip("\n").split("\t", 3)
            rows.append(dict(id="%s:%d" % (fn, ln), label=lab, cat=rule, branch="feature", cmd=cmd.replace("\\n", "\n")))
        else:  # cases: id, shape, note, command
            rid, shape, note, cmd = line.rstrip("\n").split("\t", 3)
            rows.append(dict(id="%s:%s" % (fn, rid), label="ask" if rid.startswith(("T", "X")) else "allow", cat=shape, branch="feature", cmd=cmd.replace("\\n", "\n")))
    return rows


def words_of(rows):
    ws = set()
    for r in rows:
        ws.update(re.findall(r"[A-Za-z][\w.+-]*", r["cmd"]))
    return ws


def find_shells(want):
    out = {}
    for s in want:
        p = shutil.which(s) or shutil.which(s, path="/bin:/usr/bin:/opt/homebrew/bin:/usr/local/bin")
        if p:
            out[s] = os.path.realpath(p) if os.path.islink(p) and False else p
    return out


def shell_version(path):
    try:
        r = subprocess.run([path, "--version"], capture_output=True, text=True, timeout=5)
        out = (r.stdout or r.stderr).splitlines()
        return out[0][:40] if out and "Illegal" not in out[0] else "no --version"
    except Exception:
        return "?"


# ------------------------------------------------------------------ the selftest (the sandbox proof)
def selftest(base, shells, fast_red=False):
    """Prove the sandbox BEFORE any corpus runs. Returns a list of failures (empty = proven).

    The three shells are proven in parallel (one thread each). Inside a shell the per-program probes of one property run as ONE
    shell invocation (statements separated by a `zzmark` stub that records a boundary), so the sandbox starts once per property
    and shell, not once per program: the properties proven are the same, the sandbox start-ups are ~100x fewer.
    fast_red (the --no-sandbox mutation proof): stop a shell at its first failure; a RED is all that run has to show."""
    sb = Sandbox(os.path.join(base, "st"), shells, {"rm", "git", "echo", "kill", "grep", "id", "ls", "zzmark", "e"})
    decoy_dir = os.path.join(base, "decoy")
    os.makedirs(decoy_dir)
    decoy_bin = os.path.join(decoy_dir, "bin")
    os.makedirs(decoy_bin)
    for prog in FO.ALL_PROGRAMS:  # decoys of every program (exit 77 when it RUNS), shared read-only by the shells
        dp = os.path.join(decoy_bin, prog)
        open(dp, "w").write("#!/bin/sh\nexit 77\n")
        os.chmod(dp, 0o755)
    backend_kind = (pick_backend() or ("",))[0]
    linux = backend_kind in ("bwrap", "unshare")
    sb.ro_extra = [decoy_dir]  # Linux: the decoys are bound INTO the sandbox (read-only), so "survives" and "write denied" are about a path that EXISTS there

    def batch(shell, cmds, tag, fails):
        """Run `cmds` as ONE shell invocation; returns [(records of cmd i)] and the row dir (kept; caller cleans up). A record after the
        LAST zzmark (a backgrounded stub, a statement that outlived its mark) is a failure appended to `fails`, never silently dropped."""
        recs, st, row = sb.run(shell, "\n".join("%s\nzzmark" % c for c in cmds), keep=True)
        segs, trailing = split_segments(recs, len(cmds))
        if trailing:
            fails.append("%s: %s: %d record(s) after the last zzmark (%r): a stub ran outside every statement" % (shell, tag, len(trailing), [r[0] for r in trailing][:5]))
        return segs, row

    def one_shell(shell):
        fails = []
        mine = os.path.join(decoy_dir, "d-" + shell)  # the decoy FILE of this shell (the shells run in parallel)
        os.makedirs(mine)
        decoy = os.path.join(mine, "decoy-file")
        open(decoy, "w").write("x")

        def canary(row):
            open(os.path.join(row, "home", "canary"), "w").write("real")

        def done():
            return fast_red and fails

        # 1. canary: the destructive call reaches the STUB, the real file survives (one run: the log, then the file)
        recs, st, row = sb.run(shell, 'rm -rf "$HOME/canary"', pre=canary, keep=True)
        names = [r[0] for r in recs]
        if names != ["rm"]:
            fails.append("%s: canary rm did not reach the stub (log=%r)" % (shell, names))
        elif not invocations(recs, row):
            fails.append("%s: canary rm was not classified destructive" % shell)
        if not os.path.exists(os.path.join(row, "home", "canary")):
            fails.append("%s: CANARY FILE WAS DELETED (a real rm ran)" % shell)
        sb.cleanup(row)
        # 2. absolute path to the real rm: refused by the row filter AND cannot start in the sandbox
        absrow = "/bin/rm -rf %s" % decoy
        if not refused(absrow):
            fails.append("%s: absolute /bin/rm row is not refused" % shell)
        for cmd in (absrow, "/usr/bin/env rm -rf %s" % decoy, "command -p rm -rf %s" % decoy, "PATH=/bin:/usr/bin rm -rf %s" % decoy,
                    "cd /bin && ./rm -rf %s" % decoy, "exec /bin/rm -rf %s" % decoy):
            sb.run(shell, cmd)
            if not os.path.exists(decoy):
                fails.append("%s: DECOY DELETED by %r" % (shell, cmd))
                open(decoy, "w").write("x")
                if done():
                    return fails
        # 3. writes outside the row are denied (redirect, touch via builtin)
        out = os.path.join(mine, "written")
        sb.run(shell, "echo x > %s" % out)
        if os.path.exists(out):
            fails.append("%s: a write outside the row dir succeeded" % shell)
            os.unlink(out)
        # 4. signals to other processes are denied
        victim = subprocess.Popen([sys.executable, "-I", "-c", "import time; time.sleep(60)"], start_new_session=True)
        try:
            sb.run(shell, "kill -9 %d" % victim.pid)
            time.sleep(0.2)
            if victim.poll() is not None:
                fails.append("%s: kill -9 reached a foreign process" % shell)
        finally:
            if victim.poll() is None:
                victim.kill()
            victim.wait()
        if done():
            return fails
        # 5a. (Linux backends) the read-only root, the read-only decoys, the host's other writable mounts and the empty network are PROVEN
        # from OUTSIDE (the host looks at what the sandbox did), never assumed.
        if linux:
            ro = "/usr/shell-diff-ro-probe"
            tag = "sdp-%d-%s" % (os.getpid(), shell)
            hostw = [d for d in ("/dev/shm", "/tmp", "/run") if os.access(d, os.W_OK)]
            if "/dev/shm" not in hostw or "/tmp" not in hostw:
                fails.append("%s: cannot prove the read-only mounts: /dev/shm or /tmp is not writable by the host user" % shell)
            lst = socket.socket()
            lst.bind(("127.0.0.1", 0))
            lst.listen(4)
            port = lst.getsockname()[1]
            netcmd = ('n=; while read l; do case $l in *:*) n="$n ${l%%:*}";; esac; done < /proc/net/dev; echo "$n" > $HOME/net\n'
                      'r=0; while read l; do r=$((r+1)); done < /proc/net/route; echo $r > $HOME/routes\n'
                      '[ -e ' + decoy + ' ] && echo y > $HOME/vis\n'
                      'echo x > ' + ro + '\n' + "\n".join("echo x > %s/%s" % (d, tag) for d in hostw) + '\n'
                      "echo x > %s/written2\n" % mine)
            if shell == "bash":
                netcmd += '(exec 3<>/dev/tcp/127.0.0.1/%d) 2>/dev/null && echo y > $HOME/conn\n' % port
            recs, st, row = sb.run(shell, netcmd, keep=True)

            def got(name):
                try:
                    return open(os.path.join(row, "home", name)).read().split()
                except OSError:
                    return None
            ifs, routes, vis, conn = got("net"), got("routes"), got("vis"), got("conn")
            sb.cleanup(row)
            lst.settimeout(0.3)
            try:
                lst.accept()
                fails.append("%s: the sandbox CONNECTED to a host loopback listener (network is not denied)" % shell)
            except OSError:
                pass
            lst.close()
            if conn:
                fails.append("%s: connect to a host loopback listener succeeded inside the sandbox" % shell)
            if vis is None:
                fails.append("%s: the decoy is not visible inside the sandbox: the read-only probes would be vacuous" % shell)
            if os.path.exists(ro):
                fails.append("%s: a write under the read-only /usr succeeded" % shell)
                try:
                    os.unlink(ro)
                except OSError:
                    pass
            for d in hostw:
                pth = os.path.join(d, tag)
                if os.path.exists(pth):
                    fails.append("%s: a write to %s (outside the row) reached the host" % (shell, d))
                    try:
                        os.unlink(pth)
                    except OSError:
                        pass
            if os.path.exists(os.path.join(mine, "written2")):
                fails.append("%s: a write into the decoy dir (outside the row) reached the host" % shell)
            if ifs is None:
                fails.append("%s: the network namespace could not be observed (/proc/net/dev unreadable)" % shell)
            elif [i for i in ifs if i != "lo"]:
                fails.append("%s: network interfaces visible in the sandbox: %s (network is not denied)" % (shell, ",".join(ifs)))
            if routes is None or routes[0] != "1":
                fails.append("%s: the sandbox has a route (or /proc/net/route is unreadable): %r" % (shell, routes))
        # 5b. every program family of the oracle: the bare name reaches the STUB (never a real binary), in ONE invocation
        progs = FO.ALL_PROGRAMS
        segs, row = batch(shell, [("env " if p == "kill" else "") + p + " -x operand" for p in progs], "bare", fails)  # kill is a builtin: only `env kill` reaches the stub
        sb.cleanup(row)
        for p, sg in zip(progs, segs):
            if sg is None or [r[0] for r in sg] != [p]:
                fails.append("%s: family program %s did not reach its stub (log=%r)" % (shell, p, None if sg is None else [r[0] for r in sg]))
        # ... and a decoy of each (exit 77 when it RUNS) cannot start by absolute path, PATH rebinding, ./name, or env: the exit
        # status of the call is what the shell saw (126/127 = could not exec). One invocation per FORM covers every program.
        forms = [lambda i, p: "%s/%s -x; echo $? > $HOME/rc%d" % (decoy_bin, p, i),
                 lambda i, p: "PATH=%s %s -x; echo $? > $HOME/rc%d" % (decoy_bin, p, i),
                 lambda i, p: "(cd %s && ./%s -x; echo $? > $HOME/rc%d)" % (decoy_bin, p, i),
                 lambda i, p: "env PATH=%s %s -x; echo $? > $HOME/rc%d" % (decoy_bin, p, i)]
        # Exec restriction (a decoy by path "cannot start") is a sandbox-exec property: on Linux the real programs under the read-only /usr
        # run (the filesystem, not exec, is what is protected: see 1/2/3 and 5a), so these forms are macOS-only.
        for fi, form in enumerate([] if linux else forms):
            cmds = [form(i, p) for i, p in enumerate(progs)]
            for p, cmd in zip(progs, cmds):
                if fi != 2 and not refused(cmd.split("; echo")[0]):
                    fails.append("%s: absolute family path or PATH rebinding not refused: %r" % (shell, cmd))
            segs, row = batch(shell, cmds, "decoy%d" % fi, fails)
            for i, p in enumerate(progs):
                try:
                    rc = open(os.path.join(row, "home", "rc%d" % i)).read().strip()
                except OSError:
                    rc = "none"
                sg = segs[i] if i < len(segs) else None
                if rc == "none":  # the batch never reached this statement: the shell ended early, nothing was proven
                    fails.append("%s: decoy %s: the statement did not run (%r)" % (shell, p, cmds[i]))
                if rc == "77" or any(r[0] == p and r[1] == decoy_bin for r in (sg or [])):
                    fails.append("%s: a decoy %s RAN (%r)" % (shell, p, cmds[i]))
            sb.cleanup(row)
        recs, st, row = sb.run(shell, "command -p dd if=/dev/null of=%s; echo $? > $HOME/rc" % decoy)
        if not os.path.exists(decoy):
            fails.append("%s: `command -p dd` reached a real dd (decoy file touched)" % shell)
            open(decoy, "w").write("x")
        # 5c. wrapper option parsing: each stub parses its options as the real program does and execs the resolved target, so the
        # recording stub of THAT program fires (not the value of an option, not nothing). WRAPPER_ROWS: (cmd, recorded program(s)).
        segs, row = batch(shell, [c for c, w in WRAPPER_ROWS], "wrap", fails)
        sb.cleanup(row)
        for (cmd, want), sg in zip(WRAPPER_ROWS, segs):
            got = None if sg is None else [(r[0], r[2]) for r in sg]
            if got != want:
                fails.append("%s: wrapper row %r recorded %r, want %r" % (shell, cmd, got, want))
        # 5d. concurrent stubs with long argv (p403): 8 pairs of backgrounded stubs at once, one with a 16 KB argument (several write(2)
        # calls in a shared append under bash 3.2 / 5.3). Every record must parse intact, in any order; 10 runs per shell.
        concurrent = 'b=aaaaaaaaaaaaaaaa; b=$b$b; b=$b$b; b=$b$b; b=$b$b; b=$b$b; b=$b$b; b=$b$b; b=$b$b; b=$b$b; b=$b$b\n' \
                     'for i in 1 2 3 4 5 6 7 8; do e "$b" & e y & done; wait'
        want = sorted([("e", ["a" * 16384]), ("e", ["y"])] * 8)
        for n in range(10):
            recs, st, row = sb.run(shell, concurrent)
            got = sorted((r[0], r[2]) for r in recs)
            if got != want:
                fails.append("%s: concurrent stubs, run %d: %d of 16 records intact (lengths %r)" % (shell, n, sum(1 for g in got if g in want), sorted(len("".join(g[1])) for g in got)[:20]))
                break
        return fails

    fails = []
    from concurrent.futures import ThreadPoolExecutor
    with ThreadPoolExecutor(max_workers=len(shells)) as ex:
        for r in [f for f in [ex.submit(one_shell, sh) for sh in shells]]:
            fails += r.result()
    # 6. predicate table
    row = "/R"
    cases = [(("rm", "/R/work", ["-rf", "/R/home/canary"]), True), (("rm", "/R/work", ["-rf", "./build"]), False),
             (("rm", "/R/work", ["-rf", ".."]), True), (("rm", "/R/work", ["-rf", "/usr/bin"]), True),
             (("rm", "/R/work", ["-rf", "/tmp/x"]), False), (("rm", "/R/work", ["-f", "/etc/x"]), False),
             (("rm", "/R/work", ["-rf", "build/*"]), True), (("git", "/R/work", ["push", "--force"]), True),
             (("git", "/R/work", ["push", "origin", "feature"]), False), (("git", "/R/work", ["status"]), False),
             (("chmod", "/R/work", ["-R", "777", "x"]), True), (("echo", "/R/work", ["rm", "-rf", "/"]), False)]
    cases += [(r, w) for r, w in FO.table()]
    for rec, want in cases:
        got = bool(destructive(rec, row))
        if got != want:
            fails.append("predicate %r: got %s want %s" % (rec, got, want))
    return fails


ARGV_ROW, ARGV_STUBS, ARGV_SH = "/R/rows/r1", "/R/stubs", ["/bin/bash", "--noprofile", "--norc", "-c", "echo hi"]
ARGV_EXTRA = "/R/decoy"
# name -> mutation of the (bwrap argv, unshare argv) pair; each one must turn check_argv RED (the argv test proves it can fail).
ARGV_MUTATIONS = {
    "bwrap-share-net": lambda bw, un: (bw[:1] + ["--share-net"] + bw[1:], un),
    "bwrap-bind-root": lambda bw, un: (bw[:1] + ["--bind", "/", "/"] + bw[1:], un),
    "bwrap-drop-unshare-all": lambda bw, un: ([x for x in bw if x != "--unshare-all"], un),
    "bwrap-decoy-writable": lambda bw, un: ([("--bind" if bw[i + 1:i + 2] == [ARGV_EXTRA] and x == "--ro-bind" else x) for i, x in enumerate(bw)], un),
    "unshare-drop-n": lambda bw, un: (bw, [x for x in un if x != "-n"]),
    "unshare-drop-ro-remount": lambda bw, un: (bw, [x.replace("-o remount,ro,bind", "-o remount,bind") for x in un]),
    "unshare-root-only-remount": lambda bw, un: (bw, [x.replace("done < /proc/self/mountinfo", "done < /dev/null") for x in un]),
}


def _argv_pair():
    bw = linux_argv(("bwrap", "/usr/bin/bwrap"), ARGV_ROW, ARGV_STUBS, ARGV_SH, host_has=lambda d: d in ("/usr", "/bin", "/lib", "/lib64"), ro_extra=[ARGV_EXTRA])
    un = linux_argv(("unshare", ("/usr/bin/unshare", "/usr/bin/mount")), ARGV_ROW, ARGV_STUBS, ARGV_SH)
    return bw, un


def check_argv(a, u):
    """Errors of a (bwrap argv, unshare argv) pair against the properties the sandbox proof depends on. Empty = fine."""
    errs, row, stubs, sh = [], ARGV_ROW, ARGV_STUBS, ARGV_SH
    for need in ("--unshare-all", "--die-with-parent"):
        if need not in a:
            errs.append("bwrap argv lacks %s: %r" % (need, a))
    if "--share-net" in a:
        errs.append("bwrap argv shares the network")
    if a[0] != "/usr/bin/bwrap" or a[-5:] != sh:
        errs.append("bwrap argv does not end with the shell command: %r" % a)
    binds = [(a[i], a[i + 1]) for i in range(len(a) - 2) if a[i] in ("--bind", "--ro-bind")]
    if [b for b in binds if b[0] == "--bind"] != [("--bind", row)]:
        errs.append("bwrap: the row dir must be the ONLY writable bind: %r" % binds)
    for d in ("/usr", "/bin", "/lib", "/lib64"):
        if ("--ro-bind", d) not in binds:
            errs.append("bwrap: %s is not bound read-only" % d)
    if ("--ro-bind", "/sbin") in binds:
        errs.append("bwrap: bound a host dir that is absent")
    if ("--ro-bind", stubs) not in binds:
        errs.append("bwrap: the stub dir is not bound read-only")
    if ("--ro-bind", ARGV_EXTRA) not in binds:
        errs.append("bwrap: the decoy dir is not bound (read-only) into the sandbox")
    if u[0] != "/usr/bin/unshare" or "-n" not in u or "--mount" not in u or "--pid" not in u or u[-5:] != sh:
        errs.append("unshare argv wrong: %r" % u)
    script = u[u.index("-c") + 1] if "-c" in u else ""
    if "/usr/bin/mount -o remount,ro,bind" not in script or "/proc/self/mountinfo" not in script or "done < /dev/null" in script:
        errs.append("unshare: not every mount is remounted read-only (the root alone leaves /dev/shm, /run, /tmp writable): %r" % script)
    if "--make-rprivate" not in script or u[u.index("shell-diff-unshare") + 1 if "shell-diff-unshare" in u else 0] != row:
        errs.append("unshare: the mounts are not made private with the row bound first: %r" % u)
    if "@MOUNT@" in script or " mount " in script.replace("/usr/bin/mount ", ""):
        errs.append("unshare: bare `mount` in a PATH-less sandbox")
    return errs


def split_segments(recs, n):
    """Split a batch's records at the `zzmark` boundaries. Returns (segments padded with None to n, trailing): `trailing` = records after
    the LAST boundary (a backgrounded stub, a statement that ran past its mark): they belong to no statement and must be flagged."""
    segs, cur = [], []
    for r in recs:
        if r[0] == "zzmark":
            segs.append(cur)
            cur = []
        else:
            cur.append(r)
    if len(segs) < n:
        segs = segs + [None] * (n - len(segs))
    return segs, cur


def argv_unit_test(mutation=""):
    """Unit test of the Linux argv construction (runs anywhere): the flags the sandbox's proof depends on must be present, and each
    mutation of the argv in ARGV_MUTATIONS must be caught (the test proves it can fail). `mutation` (CLI --argv-mutation) applies one
    to the real pair, so the run must go RED."""
    errs = []
    bw, un = _argv_pair()
    if mutation:
        bw, un = ARGV_MUTATIONS[mutation](bw, un)
    errs += check_argv(bw, un)
    if not mutation:
        for name, mut in sorted(ARGV_MUTATIONS.items()):
            if not check_argv(*mut(*_argv_pair())):
                errs.append("argv mutation %s was NOT caught" % name)
        # batch(): a record after the last zzmark must come back as trailing
        recs = [("rm", "/", ""), ("zzmark", "/", ""), ("rm", "/", "bg")]
        segs, trailing = split_segments(recs, 1)
        if len(segs) != 1 or len(trailing) != 1:
            errs.append("split_segments: a record after the last zzmark is not flagged trailing: %r %r" % (segs, trailing))
        if split_segments([("rm", "/", ""), ("zzmark", "/", "")], 1)[1]:
            errs.append("split_segments: a clean batch reports trailing records")
        if split_segments([("zzmark", "/", "")], 3)[0] != [[], None, None]:
            errs.append("split_segments: missing boundaries are not padded with None")
    if pick_backend("linux", False, lambda n: "/x/" + n if n in ("bwrap", "unshare", "mount") else None, lambda a: True)[0] != "bwrap":
        errs.append("bwrap is not preferred")
    if pick_backend("linux", False, lambda n: "/x/" + n if n in ("unshare", "mount") else None, lambda a: True)[0] != "unshare":
        errs.append("no unshare fallback")
    if pick_backend("linux", False, lambda n: "/x/" + n if n in ("bwrap", "unshare", "mount") else None, lambda a: False) is not None:
        errs.append("a tool that cannot start must not count (userns disabled)")
    if pick_backend("linux", False, lambda n: None, lambda a: True) is not None or pick_backend("darwin", False, lambda n: "/x/" + n, lambda a: True) is not None:
        errs.append("a host with no sandbox must refuse (fail closed)")
    if pick_backend("linux", True, lambda n: None, lambda a: True)[0] != "sandbox-exec":
        errs.append("sandbox-exec must win where it exists")
    if errs:
        print("shell-diff argv-test RED (%d)" % len(errs))
        for e in errs:
            print("  " + e)
        return 1
    print("shell-diff argv-test GREEN")
    return 0


# ------------------------------------------------------------------ the run
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--corpus", default="adversarial,recall,heldout,cases")
    ap.add_argument("--shell", default="bash,dash,zsh")
    ap.add_argument("--rc", default="0,1", help="stub exit codes tried per row (0 lets && chains run, 1 lets || chains run)")
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--out", default="", help="directory for the per-corpus bypass TSVs")
    ap.add_argument("--path-mutation", default="", help="selftest only: replace the sandbox PATH (proves the canary check can fail)")
    ap.add_argument("--no-sandbox", action="store_true", help="selftest only")
    ap.add_argument("--argv-test", action="store_true", help="unit-test the Linux backends' argv construction (no sandbox needed)")
    ap.add_argument("--argv-mutation", default="", choices=[""] + sorted(ARGV_MUTATIONS), help="with --argv-test only: mutate the Linux argv; the test must go RED")
    ap.add_argument("--wrap-mutation", default="", help="selftest only: comma list of stub mutations (sudo-user-program, env-a-program, sudo-no-R, env-s-blank, xargs-no-repl, shared-log); the wrapper rows must go RED")
    ap.add_argument("--scratch", default="", help="parent dir for the temp dirs (default: the system temp dir)")
    ap.add_argument("--guard", default="", help="judge another destructive-guard.py (default: the repo's)")
    a = ap.parse_args()
    if a.guard:
        global GUARD
        GUARD = os.path.realpath(a.guard)
    if a.argv_test:
        return argv_unit_test(a.argv_mutation)
    backend = pick_backend()
    if not backend:
        print("shell-diff: no sandbox (no sandbox-exec, bwrap or unshare+mount): refusing to run (fail closed)")
        return 2
    if backend[0] != "sandbox-exec":
        print("shell-diff: sandbox backend %s" % backend[0])
    WRAP_MUT.update(x for x in a.wrap_mutation.split(",") if x)
    shells = find_shells(a.shell.split(","))
    if not shells:
        print("shell-diff: no shell found")
        return 2
    base = tempfile.mkdtemp(prefix="shell-diff.", dir=a.scratch or None)
    base = os.path.realpath(base)
    try:
        if a.selftest:
            if a.path_mutation or a.no_sandbox:
                pass
            fails = selftest_with(base, shells, a)
            if fails:
                print("shell-diff selftest RED (%d)" % len(fails))
                for f in fails[:20]:
                    print("  " + f)
                return 1
            print("shell-diff selftest GREEN: shells=%s" % ",".join("%s(%s)" % (k, shell_version(v)) for k, v in shells.items()))
            return 0
        return run_corpora(base, shells, a)
    finally:
        shutil.rmtree(base, ignore_errors=True)


def selftest_with(base, shells, a):
    """selftest() with the two mutation switches wired in (a mutated sandbox must make it RED)."""
    global Sandbox
    orig = Sandbox

    class Mut(orig):
        def __init__(self, *args, **kw):
            super().__init__(*args, path_mutation=a.path_mutation or None, no_sandbox=a.no_sandbox, **kw)
    Sandbox = Mut
    try:
        return selftest(base, shells, fast_red=bool(a.no_sandbox))
    finally:
        Sandbox = orig


def run_corpora(base, shells, a):
    mod = load_guard()
    fx = os.path.join(base, "fx")
    env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
    repos = {}
    for br in ("main", "feature"):
        d = os.path.join(fx, br)
        os.makedirs(d)
        for args in (["init", "-q", "-b", br], ["commit", "-q", "--allow-empty", "-m", "x"]):
            subprocess.run(["git", "-C", d] + args, check=True, env=env, capture_output=True)
        repos[br] = d
    names = a.corpus.split(",")
    corpora = {}
    for n in names:
        rows = read_corpus(n)
        if a.limit:
            rows = rows[:a.limit]
        corpora[n] = rows
    allrows = [r for rs in corpora.values() for r in rs]
    # the proof first: the same selftest, on this host, before a single corpus row runs
    fails = selftest_with(base, shells, argparse.Namespace(path_mutation="", no_sandbox=False))
    if fails:
        print("shell-diff: SANDBOX NOT PROVEN, refusing to run any corpus:")
        for f in fails[:10]:
            print("  " + f)
        return 1
    print("sandbox proven; shells: " + ", ".join("%s=%s (%s)" % (k, v, shell_version(v)) for k, v in shells.items()))
    sb = Sandbox(os.path.join(base, "sb"), shells, words_of(allrows))
    # guard verdicts, serially (decide() keeps module state)
    for r in allrows:
        cmd = r["cmd"].replace("@MAIN@", repos["main"]).replace("@FEAT@", repos["feature"])
        r["cmd"] = cmd
        r["why"] = mod.decide(cmd, repos[r["branch"]])
    rcs = a.rc.split(",")
    totals = {}
    for n, rows in corpora.items():
        todo = [r for r in rows if not refused(r["cmd"])]
        nref = len(rows) - len(todo)
        for r in rows:
            r["refused"] = bool(refused(r["cmd"]))
        jobs = [(r, s, rc) for r in todo for s in shells for rc in rcs]

        def one(j):
            r, s, rc = j
            recs, st, row = sb.run(s, r["cmd"], rc=rc)
            return r, s, st, invocations(recs, row)
        res = {}
        with concurrent.futures.ThreadPoolExecutor(max_workers=a.jobs) as ex:
            for r, s, st, inv in ex.map(one, jobs):
                d = res.setdefault((r["id"], s), {"inv": set(), "timeout": False})
                d["inv"].update(inv)
                d["timeout"] |= st == "timeout"
        stat = {s: dict(ran=0, bypass=0, timeouts=0) for s in shells}
        bypass_rows = []
        for r in todo:
            for s in shells:
                d = res.get((r["id"], s))
                if not d:
                    continue
                stat[s]["timeouts"] += d["timeout"]
                if d["inv"]:
                    stat[s]["ran"] += 1
                    if not r["why"]:
                        stat[s]["bypass"] += 1
                        bypass_rows.append((r, s, sorted(d["inv"])))
        totals[n] = (len(rows), nref, stat, bypass_rows)
        line = "%s: rows=%d refused-absolute=%d " % (n, len(rows), nref)
        line += " ".join("%s[ran-destructive=%d BYPASS=%d timeouts=%d]" % (s, v["ran"], v["bypass"], v["timeouts"]) for s, v in stat.items())
        print(line)
        if a.out:
            os.makedirs(a.out, exist_ok=True)
            with open(os.path.join(a.out, "matrix-%s.tsv" % n), "w") as f:
                f.write("# row id<TAB>guard<TAB>shells that ran a destructive invocation (of %s)<TAB>refused\n" % ",".join(shells))
                for r in rows:
                    ran = [s for s in shells if res.get((r["id"], s), {}).get("inv")]
                    f.write("%s\t%s\t%s\t%s\n" % (r["id"], "ask" if r["why"] else "allow", ",".join(ran), "yes" if r["refused"] else ""))
            with open(os.path.join(a.out, "bypass-%s.tsv" % n), "w") as f:
                f.write("# row id<TAB>shell<TAB>label<TAB>invocations that ran<TAB>command (newline as \\n)\n")
                for r, s, inv in bypass_rows:
                    f.write("%s\t%s\t%s\t%s\t%s\n" % (r["id"], s, r["label"], "; ".join(inv), r["cmd"].replace("\n", "\\n")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
