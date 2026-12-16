#!/usr/bin/env python3
"""clock-verdict-check.py -- flag a selftest whose PASS/FAIL verdict depends on the wall clock.

Under load a wall-clock bound breaks a correct test: ten flakes on 2026-12-14 shared this root cause (`timeout 4`
firing before a fake was ready, a 0.6 s cap, a 700 ms "exits at once" bound, real durations fed into a weight
generator, a `timeout` waiter whose watchdog rc raced). The fixes were event-based: wait for READY or a state change,
then act; assert on order and rc; keep a generous hang guard as a guard, never as the verdict.

Rules (scope: shell selftests, i.e. *selftest*.sh and scripts under a tests/ directory; heredoc bodies, which write a
fake, are skipped):
  timeout-rc   `timeout <N>` with N < 30 whose rc (124/137/143) is read within the next 4 lines: a verdict that the
               clock fired is the expected outcome.
  sleep-assert `sleep <N>` outside any while/until/for loop, followed within 3 lines by an assertion (`[[`, `[`, `test`,
               grep, cmp, want/pass/fail/assert ...): the state is asserted after a guess, not after a condition.
  poll-no-liveness  a `for`/`while`/`until` loop that polls a file or line (grep, cat, tail, wc, `-f`/`-s`/`-e` ...) with a `sleep`, bounded
               to >= 10 s in total (iterations x sleep, from seq N, {a..b}, `i < N`, `-lt N`, `-ge N`, a literal word list), whose
               loop has NO liveness check (`kill -0`, `wait -n`, /proc/, jobs, ps -p, pgrep, pidof, an *_alive helper): when the process
               that would emit the awaited line is dead, the loop still waits the whole bound (60 s a part in the java/kotlin
               selftests). Fix: also end when the emitter pid exits, then do ONE final check. Unbounded or short (< 10 s) polls,
               quoted strings, comments and heredoc bodies are not flagged.
  elapsed-cmp  a numeric comparison (`(( ))`, `-lt/-le/-gt/-ge`, `<`, `>`) of `$SECONDS`, `EPOCHREALTIME`, `date +%s`
               or a variable assigned from one of them.

An exception (a selftest of a timeout MECHANISM, a hang guard that is not the verdict) is allowlisted in
clock-verdict-allow.tsv: file<TAB>rule<TAB>fragment of the flagged line<TAB>reason. A row without a reason exits 2; a row
nothing matches is itself a finding.

--stale-only: judge ONLY the allowlist's stale rows (a row nothing flagged matches); a flagged line without a row is printed as a
note and does not fail. scripts/prepush-guard.sh runs it: a fix that makes a row obsolete must drop the row in the same commit
(af205efb/5992250c went red on master after landing), while a finding another commit owns is not this push's to refuse.

Usage: clock-verdict-check.py [--root DIR] [--allow FILE] [--list] [--stale-only]   exit 0 clean - 1 findings - 2 usage/IO error.
"""
import os
import re
import sys

SKIP_DIRS = {".git", ".wt", "node_modules", "fixtures"}
HEREDOC = re.compile(r"""<<-?\s*\\?['"]?([A-Za-z_]\w*)['"]?""")
TIMEOUT = re.compile(r"""(?:^|[\s;&|(])timeout\s+((?:-[ks]\s*\S+\s+|--?\w[\w=-]*\s+)*)(\d+(?:\.\d+)?)[smhd]?\b""")
RC124 = re.compile(r"""\b(?:124|137|143)\b""")
SLEEP = re.compile(r"""(?:^|[;&|]\s*|^\s*)sleep\s+\d+(?:\.\d+)?\b""")
ASSERT = re.compile(r"""^\s*(?:\[\[?\s|\(\(|test\s|grep\b|egrep\b|cmp\b|diff\b|want\b|pass\b|fail\b|assert\w*\b|check\w*\b|ok\b|expect\w*\b)""")
LOOP_OPEN = re.compile(r"""^\s*(?:while|until|for)\b""")
LOOP_DONE = re.compile(r"""(?:^|[;&|\s])done\b""")
CLOCK = r"""(?:\$SECONDS|\bSECONDS\b|EPOCHREALTIME|\$\(\s*date\s+\+%s[^)]*\))"""
CLOCK_RE = re.compile(CLOCK)
ASSIGN = re.compile(r"""(?<![-\w])([A-Za-z_]\w*)=("?\$(?:\{?SECONDS\b|\{?EPOCHREALTIME\b|\(\(\s*\$?\{?SECONDS|\(\s*date\s+\+%s)[^\s]*)""")
SEG = re.compile(r"""\(\(([^()]*(?:\([^()]*\)[^()]*)*)\)\)|\[\[\s(.*?)\s\]\]|\[\s(.*?)\s\]""")
ARITH_CMP = re.compile(r"""(?:^|[\s;&|(])test\s+\$\(\(([^()]*)\)\)\s+-(?:lt|le|gt|ge)\s""")  # `test $((T2 - T1)) -le 4` (the `test` form only; `[ ]`/`[[ ]]` are SEG's): the comparison sits OUTSIDE the arithmetic
CMP = re.compile(r"""\s-(?:lt|le|gt|ge)\s|\s[<>]=?\s""")
RULES = ("timeout-rc", "sleep-assert", "elapsed-cmp", "poll-no-liveness")
LOOP_TOK = re.compile(r"""(?<![\w./$-])(for|while|until|do|done)(?![\w-])""")
POLL_SLEEP = re.compile(r"""(?<![\w.-])sleep\s+(\d+(?:\.\d+)?)\b""")
POLL_COND = re.compile(r"""\b(?:grep|egrep|fgrep|cat|tail|head|wc|ls|stat|cmp|diff|find|compgen)\b|(?:^|\s)-[fsdeprSLwx]\s+["$/]""")
LIVENESS = re.compile(r"""\bkill\s+(?:-0|-n\s*0|-s\s*0)\b|\bwait\s+-n\b|/proc/|\bjobs\b|\bps\s+(?:-\w+\s+)*-p\b|\bpgrep\b|\bpidof\b|\b\w*(?:_alive|alive_|is_running|proc_running|still_running)\w*\b""")
POLL_MIN_SECONDS = 10


def code_lines(text):
    """(lineno, line) outside heredoc bodies and full-line comments."""
    tag = None
    for n, ln in enumerate(text.split("\n"), 1):
        if tag is not None:
            if ln.strip() == tag:
                tag = None
            continue
        m = HEREDOC.search(ln)
        if m and "<<<" not in ln:
            tag = m.group(1)
        if ln.lstrip().startswith("#"):
            continue
        yield n, ln


def bare_sleep(ln):
    """a `sleep N` that is a command of this line, not text inside a quoted string handed to another shell"""
    for m in SLEEP.finditer(ln):
        pre = re.sub(r"\\.", "", ln[:m.start()])
        if pre.count("'") % 2 == 0 and pre.count('"') % 2 == 0:
            return True
    return False


def _unq(text, pos):
    """True when text[pos] is code: outside quotes and outside a trailing comment on its own line"""
    pre = re.sub(r"\\.", "", text[text.rfind("\n", 0, pos) + 1:pos])
    q = None
    for i, c in enumerate(pre):
        if q:
            if c == q:
                q = None
        elif c in "'\"":
            q = c
        elif c == "#" and (i == 0 or pre[i - 1] in " \t;"):
            return False
    return q is None


def _cmdpos(text, pos):
    """True when the keyword at pos starts a command: after a line start, ; & | ( { !, or then/do/else"""
    pre = text[:pos].rstrip(" \t")
    return pre == "" or pre[-1] in "\n;&|({!`" or re.search(r"(?<![\w-])(?:then|do|else|elif)$", pre) is not None


def _iterations(hdr, body):
    for src in (hdr, body):
        n = []
        for m in re.finditer(r"\bseq\s+(\d+)(?:\s+(\d+))?(?!\s+\d)", src):
            n.append(int(m.group(2) or m.group(1)))
        n += [int(b) - int(a) + 1 for a, b in re.findall(r"\{(\d+)\.\.(\d+)\}", src)]
        if src is hdr:
            n += [int(x) for x in re.findall(r"<\s*=?\s*(\d+)\b|-l[te]\s+(\d+)\b", src) for x in x if x]
            m = re.search(r"\bin\s+((?:\d+\s+)+)(?:;|\n|do\b)", src)
            if m:
                n.append(len(m.group(1).split()))
        else:
            n += [int(x) for x in re.findall(r"-g[te]\s+\"?(\d+)\b|>=?\s*(\d+)\b", src) for x in x if x]
        if n:
            return max(n)
    return None


def poll_loops(rows):
    """(lineno, line) of every bounded poll loop (>= POLL_MIN_SECONDS of sleeps, a file/line condition) whose body never checks that
    the process that would emit the awaited event is still alive."""
    out = []
    for i, (n, ln) in enumerate(rows):
        text = "\n".join(r[1] for r in rows[i:i + 40])
        for om in LOOP_TOK.finditer(ln):
            if om.group(1) in ("do", "done") or not _unq(ln, om.start()) or not _cmdpos(ln, om.start()):
                continue
            stack, nested, do_pos, end = [], [], None, None
            for tm in LOOP_TOK.finditer(text, om.start()):
                k, at = tm.group(1), tm.start()
                if not _unq(text, at) or not _cmdpos(text, at):
                    continue
                if k in ("for", "while", "until"):
                    stack.append(at)
                elif k == "do" and len(stack) == 1 and do_pos is None:
                    do_pos = at
                elif k == "done":
                    if not stack:
                        break
                    st = stack.pop()
                    if not stack:
                        end = tm.end()
                        break
                    if len(stack) == 1:
                        nested.append((st, tm.end()))
            if end is None or do_pos is None:
                continue
            hdr, loop = text[om.start():do_pos], text[om.start():end]
            own = "".join(c if not any(a <= j < b for a, b in nested) else " " for j, c in enumerate(text[om.start():end], om.start()))
            body = own[do_pos - om.start():]
            sl = [float(m.group(1)) for m in POLL_SLEEP.finditer(body) if _unq(own, m.start() + (do_pos - om.start()))]
            if not sl or not POLL_COND.search(own) or LIVENESS.search(loop):
                continue
            it = _iterations(hdr, body)
            total = it * max(sl) if it else 0
            if total >= POLL_MIN_SECONDS:
                out.append((n, "poll-no-liveness", ln))
    return out


def scan(text):
    rows = list(code_lines(text))
    clock_vars = set()
    for _, ln in rows:
        for m in ASSIGN.finditer(ln):
            clock_vars.add(m.group(1))
    depth, out = 0, []
    for i, (n, ln) in enumerate(rows):
        nxt = [r[1] for r in rows[i + 1:i + 5] if r[0] <= n + 6]
        tm = TIMEOUT.search(ln)
        if tm and float(tm.group(2)) < 30 and any(RC124.search(x) for x in [ln.split("timeout", 1)[1]] + nxt):
            out.append((n, "timeout-rc", ln))
        if LOOP_OPEN.match(ln):
            depth += 1
        if depth == 0 and bare_sleep(ln) and any(ASSERT.match(x) for x in nxt[:3]):
            out.append((n, "sleep-assert", ln))
        depth = max(0, depth - len(LOOP_DONE.findall(ln)))
        for sg in SEG.finditer(ln):
            seg = next(g for g in sg.groups() if g is not None)
            if CMP.search(seg) and (CLOCK_RE.search(seg) or any(re.search(r"\$\{?%s\b|(?<![-\w])%s\b" % (v, v) if sg.group(1) is not None or "$((" in seg else r"\$\{?%s\b" % v, seg) for v in clock_vars)):
                out.append((n, "elapsed-cmp", ln))
                break
        if not out or out[-1][:2] != (n, "elapsed-cmp"):
            for am in ARITH_CMP.finditer(ln):
                inner = am.group(1)
                if CLOCK_RE.search(inner) or any(re.search(r"(?<![-\w])%s\b" % v, inner) for v in clock_vars):
                    out.append((n, "elapsed-cmp", ln))
                    break
    out += poll_loops(rows)
    return out, len(rows)


def candidates(root):
    for d, dirs, files in os.walk(root):
        dirs[:] = [x for x in dirs if x not in SKIP_DIRS]
        for f in files:
            if f.endswith(".sh") and ("selftest" in f or "/tests" in d + "/"):
                yield os.path.join(d, f)


def load_allow(path):
    rows = []
    if os.path.exists(path):
        for n, ln in enumerate(open(path), 1):
            if not ln.strip() or ln.startswith("#"):
                continue
            p = ln.rstrip("\n").split("\t")
            if len(p) < 4 or not p[3].strip() or p[1] not in RULES or not p[2]:
                print(f"{path}:{n}: allowlist row needs file<TAB>rule<TAB>fragment<TAB>reason (rule in {RULES})", file=sys.stderr)
                sys.exit(2)
            rows.append([p[0], p[1], p[2], 0])
    return rows


def main(argv):
    root, allow, listing, stale_only = ".", None, False, False
    a = iter(argv)
    for x in a:
        if x == "--root":
            root = next(a, None)
        elif x == "--allow":
            allow = next(a, None)
        elif x == "--list":
            listing = True
        elif x == "--stale-only":
            stale_only = True
        else:
            print(__doc__, file=sys.stderr)
            return 2
    if root is None:
        return 2
    allow = allow or os.path.join(root, "scripts", "clock-verdict-allow.tsv")
    rows = load_allow(allow)
    bad, files, hits, allowed = [], 0, 0, 0
    for path in sorted(candidates(root)):
        rel = os.path.relpath(path, root)
        try:
            text = open(path, errors="replace").read()
        except OSError as e:
            print(f"{rel}: {e}", file=sys.stderr)
            return 2
        files += 1
        for n, rule, ln in scan(text)[0]:
            hits += 1
            row = next((r for r in rows if r[0] == rel and r[1] == rule and r[2] in ln), None)
            if row:
                row[3] += 1
                allowed += 1
                if listing:
                    print(f"{rel}:{n}: [{rule}] allowlisted: {ln.strip()[:100]}")
                continue
            bad.append(f"{rel}:{n}: [{rule}] {ln.strip()[:100]} -- wait for an event (READY / state change) and assert on order and rc, "
                       f"or allowlist with a reason in {os.path.relpath(allow, root)}")
    for r in rows:
        if r[3] == 0:
            bad.append(f"{os.path.relpath(allow, root)}: stale allowlist row {r[0]} {r[1]} '{r[2]}' (nothing flagged matches)")
    if stale_only:
        stale = [b for b in bad if "stale allowlist row" in b]
        for b in stale:
            print(b)
        print(f"clock-verdict-check --stale-only: {files} files, {len(rows)} allowlist rows, {len(stale)} stale")
        return 1 if stale else 0
    for b in bad:
        print(b)
    print(f"clock-verdict-check: {files} files, {hits} hits, {allowed} allowlisted, {len(bad)} findings")
    return 1 if bad and not listing else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
