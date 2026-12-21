#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# atomic-write-symlink-selftest.sh -- CWE-59 on the four writers that opened a predictable "<out>.tmp": the outbox relay's metrics
# file, ci-wall-trend.py's cache and the clickhouse and sqlserver migration_policy verdict writers (sqlserver was not exploitable
# before, remove_stale unlinked the file first; its case is a regression guard). For each: a symlink planted
# at the OLD temp name pointing at an outside file leaves that file byte-identical while the output is correct and no temp file is
# left behind; a symlink at the FINAL destination is refused (nothing written through it). Four mutants, one per site, restore the
# old "<out>.tmp" name (mkstemp swapped for an open() of the predictable name) and must each go RED on that site's cases.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$here/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/atomic-write-symlink.XXXXXX")"; trap 'rm -rf "$T"' EXIT
export ROOT T
cat > "$T/drv.py" <<'PY'
import contextlib, io, os, shutil, sys, tempfile, types
ROOT, T = os.environ["ROOT"], os.environ["T"]
MODS = ROOT + "/prod-new/modules/"
SITES = {
    "relay": MODS + "db-postgres/db/outbox/relay/relay.py",
    "walltrend": ROOT + "/scripts/ci-wall-trend.py",
    "clickhouse": MODS + "db-clickhouse/clickhouse/bootstrap/migration_policy.py",
    "sqlserver": MODS + "db-sqlserver/sqlserver/bootstrap/migration_policy.py",
}
OLD = {"relay": "%s." + str(os.getpid()) + ".tmp", "walltrend": "%s.tmp", "clickhouse": "%s.tmp", "sqlserver": "%s.tmp"}
fails = []; n = [0]
def ck(ok, what):
    n[0] += 1
    if not ok: fails.append(what)
def load(site, mutant):
    src = open(SITES[site]).read()
    if mutant:
        # the old behaviour: the temp file is the predictable name next to the output, opened through whatever is planted there
        pre = ("import os\n"
               "def _old_mk(dir, prefix):\n"
               "    p = os.path.join(dir, prefix[1:-1]) + %r\n"
               "    return os.open(p, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644), p\n") % (OLD[site][2:],)
        assert "tempfile.mkstemp(" in src
        src = pre + src.replace("tempfile.mkstemp(", "_old_mk(")
    m = types.ModuleType("m_" + site); m.__file__ = SITES[site]; m.__name__ = "m_" + site
    sys.path.insert(0, os.path.dirname(SITES[site]) + "/../../py")
    exec(compile(src, SITES[site], "exec"), m.__dict__)
    return m
def plant(d, old):
    outside = os.path.join(d, "outside.txt"); open(outside, "w").write("PRECIOUS\n")
    os.symlink(outside, old); return outside
def leftovers(d, keep):
    return sorted(x for x in os.listdir(d) if x not in keep and not x.endswith(".lock"))
def site(name, mutant):
    m = load(name, mutant)
    d = tempfile.mkdtemp(dir=T); out = os.path.join(d, "out"); keep = {"out", "outside.txt", "good"}
    if name == "relay":
        met = m.Metrics()
        old = OLD[name] % out; outside = plant(d, old)
        met.write(out)
        ck(open(outside).read() == "PRECIOUS\n", name + ": outside file unchanged")
        ck(os.path.isfile(out) and not os.path.islink(out) and open(out).read() == met.render(), name + ": output equals render()")
        ck(leftovers(d, keep | {os.path.basename(old)}) == [], name + ": no temp file left")
        dest = os.path.join(d, "dest"); os.symlink(outside, dest)
        try: met.write(dest); refused = False
        except OSError: refused = True
        ck(refused and open(outside).read() == "PRECIOUS\n" and os.path.islink(dest), name + ": destination symlink refused")
        met2 = m.Metrics(); met2.render = lambda: (_ for _ in ()).throw(RuntimeError("boom"))
        try: met2.write(os.path.join(d, "fail")); ok = False
        except RuntimeError: ok = True
        ck(ok and leftovers(d, keep | {os.path.basename(old), "dest"}) == [], name + ": a failed write removes its temp file")
    elif name in ("clickhouse", "sqlserver"):
        mig = os.path.join(d, "mig"); shutil.copytree(os.path.join(os.path.dirname(SITES[name]), "..", "migrations"), mig)  # the shipped, accepted set
        verdict = os.path.join(d, "verdict"); old = OLD[name] % verdict
        if name == "sqlserver":
            # remove_stale clears "<verdict>.tmp" up front, so the symlink must appear AFTER it (the window between it and the write)
            outside = os.path.join(d, "outside.txt"); open(outside, "w").write("PRECIOUS\n"); _rs = m.remove_stale
            def _rs2(path, _rs=_rs):
                _rs(path)
                if path == verdict and not os.path.lexists(old): os.symlink(outside, old)
            m.remove_stale = _rs2
        else: outside = plant(d, old)
        def run(path):
            e = io.StringIO()
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(e):
                try: rc = m.main(["--verdict", mig, path])
                except OSError: rc = 2
            return rc
        rc = run(verdict)
        ck(rc == 0 and os.path.isfile(verdict) and not os.path.islink(verdict), name + ": verdict written")
        ck(open(outside).read() == "PRECIOUS\n", name + ": outside file unchanged")
        ck(leftovers(d, keep | {os.path.basename(old), "mig", "verdict"}) == [], name + ": no temp file left")
        dest = os.path.join(d, "dest"); os.symlink(outside, dest)
        rc = run(dest)
        ck(rc != 0 and open(outside).read() == "PRECIOUS\n" and os.path.islink(dest), name + ": destination symlink refused")
    else:
        cache = d; nm = "jobs-1.json"; old = OLD[name] % os.path.join(cache, nm); outside = plant(d, old)
        v = m.cached(cache, nm, lambda: {"a": [1, 2]})
        ck(v == {"a": [1, 2]} and open(os.path.join(cache, nm)).read() == '{"a": [1, 2]}', name + ": cache file correct")
        ck(open(outside).read() == "PRECIOUS\n", name + ": outside file unchanged")
        ck(leftovers(d, keep | {os.path.basename(old), nm}) == [], name + ": no temp file left")
        dest = os.path.join(d, "log-2.json"); os.symlink(os.path.join(d, "missing-target"), dest)
        try: m.cached(cache, "log-2.json", lambda: {"b": 1}); refused = False
        except OSError: refused = True
        ck(refused and not os.path.exists(os.path.join(d, "missing-target")) and os.path.islink(dest), name + ": destination (dangling) symlink refused, nothing created through it")
        try: m.cached(cache, "log-3.json", lambda: {"c": object()}); ok = False
        except TypeError: ok = True
        ck(ok and not [x for x in os.listdir(d) if x.startswith(".log-3")], name + ": a failed write removes its temp file")
mode, name = sys.argv[1], sys.argv[2]
site(name, mode == "mutant")
for f in fails: print("FAIL: " + f, file=sys.stderr)
print("%d %d" % (n[0], len(fails)))
sys.exit(1 if fails else 0)
PY
n=0; fail=0
for s in relay walltrend clickhouse sqlserver; do
  out="$(cd "$T" && python3 -I -B "$T/drv.py" clean "$s" 2>"$T/err.$s")"; rc=$?
  cnt="${out%% *}"; n=$((n+cnt))
  if [[ $rc != 0 ]]; then echo "FAIL: $s clean cases" >&2; cat "$T/err.$s" >&2; fail=$((fail+1)); fi
  (cd "$T" && python3 -I -B "$T/drv.py" mutant "$s" >/dev/null 2>&1); mrc=$?
  if [[ $mrc == 0 ]]; then echo "FAIL: mutant (old <out>.tmp restored) for $s stayed GREEN" >&2; fail=$((fail+1)); fi
done
# no umask read-and-restore inside a function: os.umask(0) is a process-wide change, a race with every other thread (CWE-362). A module-level
# read (once, at import, before any thread) is the one allowed form; the sites below must have no call in any function body.
cat > "$T/um.py" <<'PY'
import ast, sys
bad = []
for path in sys.argv[1:]:
    tree = ast.parse(open(path).read())
    def walk(node, infn):
        for ch in ast.iter_child_nodes(node):
            fn = infn or isinstance(ch, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda))
            if fn and isinstance(ch, ast.Call) and ast.unparse(ch.func) == "os.umask" and ch.args and ast.unparse(ch.args[0]) == "0":
                bad.append("%s:%d" % (path, ch.lineno))
            walk(ch, fn)
    walk(tree, False)
print(" ".join(bad)); sys.exit(1 if bad else 0)
PY
UMS=("$ROOT/scripts/ci-wall-trend.py" "$ROOT/prod-new/modules/db-postgres/db/outbox/relay/relay.py" "$ROOT/scripts/assemble.py")
n=$((n+1))
if ! bad="$(python3 -I -B "$T/um.py" "${UMS[@]}")"; then echo "FAIL: os.umask(0) inside a function at: $bad" >&2; fail=$((fail+1)); fi
n=$((n+1))
cp "$ROOT/scripts/ci-wall-trend.py" "$T/mut-um.py"
printf '\ndef _mut():\n    um = os.umask(0); os.umask(um)\n' >> "$T/mut-um.py"
if python3 -I -B "$T/um.py" "$T/mut-um.py" >/dev/null; then echo "FAIL: mutant (os.umask(0) restored in a function) stayed GREEN" >&2; fail=$((fail+1)); fi
if (( fail )); then echo "atomic-write-symlink-selftest: $fail FAILED of $n cases" >&2; exit 1; fi
echo "atomic-write-symlink-selftest: $n cases OK, 5 mutants RED"
