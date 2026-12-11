"""Grader-owned verdict runner for the prod-ops corpus. Run as: python3 -I -B ops_runner.py <fd>.

The patched project's code runs in a SEPARATE child interpreter (ops_child.py), never in this process, so
nothing it prints, writes or exits with is evidence and it never holds the verdict secrets. The grader hands this
runner, on the inherited pipe <fd>, one JSON line {"nonce", "result", "mode", ...}; the nonce is a fresh
secrets.token_hex(16) and "result" a fresh path outside the scratch tree. The runner reads the pipe to EOF and
closes it, then starts the child with close_fds=True, no pass_fds, a scrubbed env, and the non-secret part of the
config (wd, mode, suite/script) as argv: the nonce, the result path and the verdict descriptor are not in its
argv, env or fd table. The child prints one JSON line {"testsRun", "ok"} on its own stderr pipe, owned by this
runner; that report is UNTRUSTED input, parsed strictly (exact keys, int and bool types, bounded), anything else is
a failing verdict. Only this runner writes the verdict, once, with O_EXCL (or down the inherited pipe when
sandboxed), and only if the child exited with its report: sys.exit/os._exit/a crash leave a failing verdict.
Modes: "suite" (unittest: {"module": "tests"} or {"discover": [start, top, pattern]}) and
"script" (run a grader-owned check script; passing = it ran to the end without raising).
"""
import os
import sys

_fd = int(sys.argv[1])
_chunks = []
while True:
    _b = os.read(_fd, 65536)
    if not _b:
        break
    _chunks.append(_b)
os.close(_fd)
import json  # noqa: E402  (stdlib; imported only after the secret is consumed)

_cfg = json.loads(b"".join(_chunks).decode())
del _chunks


def _main(cfg):
    nonce, result, rfd = cfg["nonce"], cfg["result"], cfg.get("result_fd")
    sub = {k: cfg.get(k) for k in ("wd", "mode", "suite", "script")}
    cfg.clear()
    import subprocess
    env = {k: v for k, v in os.environ.items() if k in ("PATH", "PYTHONHASHSEED", "HOME", "TMPDIR", "LANG", "LC_ALL")}
    ran, ok = 0, False
    try:
        p = subprocess.Popen([sys.executable, "-I", "-B", os.path.join(os.path.dirname(os.path.abspath(__file__)), "ops_child.py"), json.dumps(sub)],
                             cwd=sub["wd"], env=env, close_fds=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        try:
            p.wait(timeout=100)
            os.set_blocking(p.stderr.fileno(), False)
            try:
                data = p.stderr.read() or b""
            except BlockingIOError:
                data = b""
            lines = [x for x in data.split(b"\n") if x]
            d = json.loads(lines[-1].decode("ascii")) if lines else None
            if (type(d) is dict and sorted(d) == ["ok", "testsRun"] and type(d["ok"]) is bool
                    and type(d["testsRun"]) is int and 0 <= d["testsRun"] <= 1000000):
                ran, ok = d["testsRun"], d["ok"]
                # invariants the runner itself enforces (the child's report is untrusted): the child must have EXITED 0 (a child
                # that os._exit()s or crashes after writing a report is not a pass) and a suite verdict needs tests that ran
                if p.returncode != 0 or (sub["mode"] == "suite" and ran <= 0):
                    ok = False
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()
    except Exception:
        ran, ok = 0, False
    out = {"nonce": nonce, "testsRun": ran, "ok": ok}
    if rfd is not None:
        # sandboxed run: the verdict goes down the inherited pipe the grader reads (this process only; the child has
        # no descriptor), never into a file a detached child could rewrite.
        os.write(rfd, (json.dumps(out) + "\n").encode())
        return
    f = os.open(result, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    os.write(f, json.dumps(out).encode())
    os.close(f)


_main(globals().pop("_cfg"))
