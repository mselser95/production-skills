#!/usr/bin/env bash
# registration-parity-selftest.sh -- every module's language/path/kind is registered in several hand-kept tables; this suite proves
# each table holds EXACTLY the entries the module manifests imply, in both directions (a module with no entry, an entry with no
# module). Discovers prod-new/modules/*/module.json, derives (kind, language, path) the way scripts/assemble.py reads a manifest
# (`units` list, or the single `unit` of a service), and checks: assemble.UNIT_DIRS and FIXED_PATHS, monorepo_check.KINDS and
# FIXED_PATHS, monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST (a language is in it iff its unit Makefile has `verify:` listing
# `check-fast`), and the generated monorepo-ci.yml: the unit-path regex alternation, the run-step `case "$LANGUAGE"` arms and the
# `docker version` toolchain steps. The .py tables are read with `ast` (never imported), the workflow structurally.
# Then every table is MUTATED (one module's entry removed; a phantom entry added) in a scratch overlay and must go RED naming the
# table and the entry. Hermetic, no Docker, one python process; target under 5 s.
# provenance: candidate; ttl: 2027-06-30; pinning: false
# Final line: "<N> ok, <M> failed". Exit: 0 ok - 1 a case failed.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/regparity.XXXXXX")" || exit 2
pid=""
# The scratch is removed on EVERY way out: a normal end, a failing case, a signal. (An `exec python3` here would have replaced the shell and skipped this trap: every
# run used to leave its scratch behind.) The python side runs as a CHILD; a signal is forwarded to it and the shell then leaves through the trap.
cleanup() { [[ -n "$pid" ]] && kill "$pid" 2>/dev/null; rm -rf "$tmp"; }
trap cleanup EXIT
trap 'exit 143' TERM INT HUP
leak="$tmp/leak.out"; : > "$leak"
# The scratch-leak cases: this suite, run as a CHILD in a quick mode with a private TMPDIR, must leave that directory EMPTY after a normal end, after a failing case and after
# SIGTERM. Not run by the children themselves.
if [[ -z "${REGPARITY_CHILD:-}" ]]; then
  priv="$(mktemp -d "${TMPDIR:-/tmp}/regparity-leak.XXXXXX")" || exit 2
  for mode in ok fail; do
    REGPARITY_CHILD=1 REGPARITY_QUICK="$mode" TMPDIR="$priv" bash "${BASH_SOURCE[0]}" >/dev/null 2>&1; lrc=$?
    left="$(find "$priv" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
    want=0; [[ "$mode" == fail ]] && want=1
    if [[ "$left" == 0 && "$lrc" == "$want" ]]; then echo "ok   scratch: a run in mode '$mode' (exit $lrc) leaves no regparity.* directory" >> "$leak"
    else echo "FAIL scratch: a run in mode '$mode' exited $lrc and left $left entries in its TMPDIR" >> "$leak"; fi
  done
  REGPARITY_CHILD=1 REGPARITY_QUICK=hold TMPDIR="$priv" bash "${BASH_SOURCE[0]}" >/dev/null 2>&1 &
  hpid=$!
  for ((n = 0; n < 100; n++)); do compgen -G "$priv/regparity.*/scratch/x" >/dev/null && break; sleep 0.1; done   # the child has made its scratch
  kill -TERM "$hpid" 2>/dev/null; wait "$hpid" 2>/dev/null
  left="$(find "$priv" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
  if [[ "$left" == 0 ]]; then echo "ok   scratch: a run killed with SIGTERM leaves no regparity.* directory" >> "$leak"
  else echo "FAIL scratch: a run killed with SIGTERM left $left entries in its TMPDIR" >> "$leak"; fi
  rm -rf "$priv"
fi
python3 -I - "${1:-$here}" "$tmp" "$leak" <<'PY' &
import ast, glob, json, os, re, shutil, signal, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

ROOT, TMP, LEAK = sys.argv[1], sys.argv[2], sys.argv[3]
signal.signal(signal.SIGTERM, lambda *a: sys.exit(143))   # finally-blocks run (a probe's process group is killed), then the shell's trap removes the scratch
_q = os.environ.get("REGPARITY_QUICK")
if _q:   # the scratch-leak cases run this file in a quick mode: make a scratch, then end / fail / wait to be killed
    os.makedirs(os.path.join(TMP, "scratch")); open(os.path.join(TMP, "scratch", "x"), "w").write("x")
    if _q == "hold":
        time.sleep(60)
    print("FAIL injected" if _q == "fail" else "0 ok, 0 failed")
    sys.exit(1 if _q == "fail" else 0)
MR = "prod-new/modules/monorepo-root"
F_ASM = "scripts/assemble.py"
F_MC = MR + "/scripts/monorepo_check.py"
F_MX = MR + "/scripts/monorepo-ci-matrix.py"
F_WF = MR + "/.github/workflows/monorepo-ci.yml"
# The only exception: a service language whose unit Makefile drives pinned containers (so the workflow installs no native
# toolchain for it, only checks the Docker engine). go/rust/python install a native toolchain instead.
SERVICE_DOCKER_TOOLCHAIN = {"node": "service-node's Makefile drives pinned containers (native-run); go and python install a native toolchain",
                            "rust": "service-rust's gates run through gates/in-rust.sh in the gate image built from image.lock (docker run); the leg asks image, fetch and gates and installs no native toolchain",
                            "dotnet": "service-dotnet's gates run through gates/in-dotnet.sh in the SDK image pinned by image.lock (docker run); no native toolchain",
                            "php": "service-php's gates run through gates/in-php.sh in the PHP image pinned by image.lock (docker run); no native toolchain",
                            "ruby": "service-ruby's gates run through gates/in-ruby.sh in the Ruby image pinned by image.lock (docker run); no native toolchain",
                            "java": "service-java's gates run through gates/in-jdk.sh in the JDK image pinned by image.lock (docker run); no native toolchain",
                            "kotlin": "service-kotlin's gates run through gates/in-jdk.sh in the JDK image pinned by image.lock (docker run); no native toolchain",
                            "elixir": "service-elixir's gates run through gates/in-elixir.sh in the Elixir image pinned by image.lock (docker run); no native toolchain",
                            "scala": "service-scala's gates run through gates/in-jdk.sh in the JDK image pinned by image.lock (docker run); no native toolchain",
                            "cpp": "service-cpp's gates run through gates/in-toolchain.sh in the Clang and GCC images pinned by image.lock (docker run); no native toolchain"}


# directories under prod-new/modules that are not modules (none today; an entry needs a reason string)
NON_MODULE_DIRS = {}
# the forms an arm body must contain to run the unit gate: the make form (go, the shared make arm) and the pnpm form (ts)
GATE_FORMS = ('make -C "$UNIT_PATH"', 'pnpm --dir "$UNIT_PATH"')


ROOT_TEXT, ROOT_EXISTS, TABLES, GLOBS = {}, {}, {}, {}   # per-run memos over the (read-only) ROOT: a mutation run re-reads and re-parses only what its overlay changes


class Tree:
    """Reads a file from the overlay first (a mutated copy), else from ROOT."""
    def __init__(self, overlay=None):
        self.overlay = overlay

    def rd(self, rel):
        if self.overlay and os.path.exists(os.path.join(self.overlay, rel)):
            return open(os.path.join(self.overlay, rel)).read()
        if rel not in ROOT_TEXT:   # ROOT is read-only for the whole run: each file is read ONCE, not once per mutation
            ROOT_TEXT[rel] = open(os.path.join(ROOT, rel)).read()
        return ROOT_TEXT[rel]

    def exists(self, rel):
        if self.overlay and os.path.exists(os.path.join(self.overlay, rel)):
            return True
        if rel not in ROOT_EXISTS:
            ROOT_EXISTS[rel] = os.path.exists(os.path.join(ROOT, rel))
        return ROOT_EXISTS[rel]


def table(src, name):
    key = (src, name)
    if key not in TABLES:   # a .py source is parsed once per DISTINCT text (the mutations change one file of five)
        for n in ast.parse(src).body:
            if isinstance(n, ast.Assign) and any(isinstance(t, ast.Name) and t.id == name for t in n.targets):
                TABLES[key] = ast.literal_eval(n.value)
                break
        else:
            raise KeyError(name)
    return TABLES[key]


def depth0_split(s, sep="|"):
    out, cur, d = [], "", 0
    for ch in s:
        if ch == "(":
            d += 1
        elif ch == ")":
            d -= 1
        if ch == sep and d == 0:
            out.append(cur)
            cur = ""
        else:
            cur += ch
    return out + [cur]


def manifests():
    mods = []
    for p in sorted(glob.glob(os.path.join(ROOT, "prod-new/modules/*/module.json"))):
        m = json.load(open(p))
        d = os.path.dirname(p)
        units = m.get("units") or ([m["unit"]] if m.get("unit") else [])
        for u in units:
            mods.append({"mod": m["id"], "dir": os.path.relpath(d, ROOT), "src": m.get("source", "."),
                         "kind": u["kind"], "lang": u["language"], "path": u.get("path")})
    return mods


def unit_makefile(t, u):
    base = os.path.normpath(os.path.join(u["dir"], u["src"], u["path"] or ""))
    rel = os.path.join(base, "Makefile")
    if not t.exists(rel):
        return None
    return t.rd(rel)


def verify_runs_check_fast(mk):
    if mk is None:
        return False
    for line in mk.splitlines():
        m = re.match(r"verify\s*:(?!=)([^#]*)", line)
        if m:
            return "check-fast" in m.group(1).split()
    return False


PROBE_CACHE = {}   # one probe per (module, opt-in, overlay content of that module): the ~250 mutation runs reuse it


def run(overlay=None):
    t = Tree(overlay)
    res = {"ok": [], "fail": [], "note": []}
    ok, fail = res["ok"].append, res["fail"].append
    mods = manifests()
    seen = set(os.listdir(os.path.join(ROOT, "prod-new/modules")))
    if overlay and os.path.isdir(os.path.join(overlay, "prod-new/modules")):
        seen |= set(os.listdir(os.path.join(overlay, "prod-new/modules")))
    for d in sorted(seen - set(NON_MODULE_DIRS)):
        if not any(os.path.exists(os.path.join(b, "prod-new/modules", d, "module.json")) for b in (ROOT, overlay or ROOT)):
            fail("discovery: prod-new/modules/%s has no module.json: a module directory the parity suite would silently ignore" % d)
    if not mods:
        fail("discovery: no module manifest found under prod-new/modules")
        return res
    asm, mc, mx, wf = t.rd(F_ASM), t.rd(F_MC), t.rd(F_MX), t.rd(F_WF)

    def compare(label, expected, actual, fmt=str):
        """expected: {entry: [module ids]}; actual: iterable of entries. Both directions."""
        actual = set(actual)
        bad = 0
        for e in sorted(expected, key=str):
            if e not in actual:
                bad += 1
                fail("%s: module %s has no entry %s" % (label, ",".join(sorted(set(expected[e]))), fmt(e)))
        for e in sorted(actual - set(expected), key=str):
            bad += 1
            fail("%s: entry %s has no module" % (label, fmt(e)))
        if not bad:
            ok("%s: %d entries == the manifests" % (label, len(expected)))

    def by(keyfn, pred=lambda u: True):
        d = {}
        for u in mods:
            if pred(u):
                d.setdefault(keyfn(u), []).append(u["mod"])
        return d

    unit_dirs = table(asm, "UNIT_DIRS")
    kinds = table(mc, "KINDS")
    fixed_kinds = {k for k, v in unit_dirs.items() if v is None}
    is_fixed = lambda u: unit_dirs.get(u["kind"], "") is None

    # assemble.UNIT_DIRS: the kind set; fixed-ness must agree with each unit's declared path
    compare("assemble.UNIT_DIRS", by(lambda u: u["kind"]), unit_dirs.keys())
    for u in mods:
        d = unit_dirs.get(u["kind"], "")
        if u["path"] and d is not None and d != "" and not u["path"].startswith(d + "/"):
            fail("assemble.UNIT_DIRS: module %s unit path %s is not under %s/ (kind %s)" % (u["mod"], u["path"], d, u["kind"]))
        if u["path"] and d is None and u["kind"] not in fixed_kinds:
            fail("assemble.UNIT_DIRS: module %s kind %s" % (u["mod"], u["kind"]))
    # fixed-path tables
    exp_fp = by(lambda u: ((u["kind"], u["lang"]), u["path"]), is_fixed)
    fmt_fp = lambda e: "%s/%s -> %s" % (e[0][0], e[0][1], e[1])
    compare("assemble.FIXED_PATHS", exp_fp, table(asm, "FIXED_PATHS").items(), fmt_fp)
    compare("monorepo_check.FIXED_PATHS", exp_fp, table(mc, "FIXED_PATHS").items(), fmt_fp)
    # monorepo_check.KINDS: kind -> (top, languages)
    exp_kl = by(lambda u: (u["kind"], u["lang"]))
    act_kl = [(k, l) for k, (_, langs) in kinds.items() for l in langs]
    compare("monorepo_check.KINDS", exp_kl, act_kl, lambda e: "%s/%s" % e)
    bad = [k for k, (top, _) in kinds.items() if k in unit_dirs and top != unit_dirs[k]]
    if bad:
        for k in bad:
            fail("monorepo_check.KINDS: kind %s top %r differs from assemble.UNIT_DIRS %r" % (k, kinds[k][0], unit_dirs[k]))
    else:
        ok("monorepo_check.KINDS: tops == assemble.UNIT_DIRS")
    # the matrix's check-fast table, derived from each unit's own Makefile
    make_kinds = table(mc, "MAKE_KINDS")
    make_app_langs = table(mc, "MAKE_APP_LANGUAGES")
    # a unit is make-driven when its kind is a MAKE_KINDS kind or it is an `app` of a MAKE_APP_LANGUAGES language (swift)
    is_make = lambda u: u["kind"] in make_kinds or (u["kind"] == "app" and u["lang"] in make_app_langs)
    exp_vr = by(lambda u: u["lang"], lambda u: is_make(u) and verify_runs_check_fast(unit_makefile(t, u)))
    compare("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", exp_vr, table(mx, "VERIFY_RUNS_CHECK_FAST"))
    # THE LIVE LANE, judged by BEHAVIOUR. A database unit whose `make test` cannot pass in the root's CI (it refuses without an opt-in variable or a person's licence
    # acceptance) must have its language in LIVE_LANE_LANGUAGES, or a generated repo with that unit is RED (the leg asks `test`). Reading the shell is whack-a-mole
    # (a function, a variable call, an `exec`, `eval`, two levels of `source`, a docker word inside an echo...), so the lane is RUN and watched:
    #  1. the unit makefile TEXT first: every `$(shell ...)` and every `!=` assignment is ONE plain awk / sed / cat / grep with no `;` `&&` `|` `$(` backtick or
    #     redirection. A violation is a parity failure BEFORE make is ever run (`make` executes `$(shell)` at parse time).
    #  2. then the REAL `make test` runs in a scratch COPY of the module, with `env -i` semantics: PATH = a directory of recording SHIMS (docker, podman, nerdctl and the
    #     per-engine clients) then a directory of symlinks to an enumerated set of harmless real tools, HOME and TMPDIR in the scratch, no network (the suite has none), a
    #     hard timeout. A program that is neither a shim nor an enumerated tool is logged (command_not_found_handle) and FAILS the probe loudly. The first shim call that
    #     is not a read-only probe (HARMLESS) is an ACTION: it is recorded and the whole process group is killed there.
    #  3. verdict: GATED = the run exits non-zero with no ACTION (it refused before touching a container); NOT GATED = an ACTION happened. A run that started no script
    #     (make failed on its own: a missing include) or that is neither fails the probe: the lane is never silently "empty".
    #  4. a GATED module is run AGAIN with its declared opt-in (LIVE_OPT_IN: the ONE place) and must now reach an ACTION: the gate is that variable, not a broken script.
    #  RULE: the GATED modules' languages == LIVE_LANE_LANGUAGES, both directions. One static requirement remains, for the listed modules only: the canonical gate line
    #  `[ "${ACCEPT_EULA:-}" = Y ] || { ...; exit N; }` / `[ "${<NAME>_LIVE:-}" = 1 ] || { ...; exit N; }` is a column-0 line of the lane's first script (readability).
    LIVE_GATE = re.compile(r'^\[ "\$\{(?:ACCEPT_EULA|[A-Z][A-Z0-9_]*_LIVE):-\}" = (?:Y|1) \] \|\|[^\n]*\bexit [0-9]+')
    LIVE_OPT_IN = {"db-sqlserver": {"ACCEPT_EULA": "Y"}, "db-oracle": {"ORACLE_LIVE": "1"}}
    SHIM_NAMES = ("docker", "podman", "nerdctl", "docker-compose", "sqlcmd", "sqlplus", "psql", "mongosh", "mongo", "mongorestore", "mongodump", "cqlsh", "mysql", "mysqldump",
                  "mariadb", "clickhouse-client", "clickhouse", "redis-cli", "curl", "wget", "nc", "ssh", "scp", "kubectl", "aws", "terraform", "ansible")
    TOOLS_OK = ("bash", "sh", "env", "make", "awk", "sed", "cat", "grep", "egrep", "mkdir", "rm", "cp", "mv", "ln", "ls", "chmod", "dirname", "basename", "date", "tr", "cut", "head",
                "tail", "wc", "sort", "uniq", "find", "mktemp", "python3", "openssl", "id", "uname", "sleep", "tee", "seq", "readlink", "touch", "xargs", "true", "false", "timeout",
                "dd", "printf", "echo", "cmp", "diff", "stat", "du", "nproc", "base64", "xxd", "od", "sha256sum", "cksum", "kill", "wait", "test", "expr", "tar", "gzip", "sync", "hostname")
    SHELL_OK = ("awk", "sed", "cat", "grep")
    PROBE_BUDGET = 0.5        # a gate refuses UP FRONT (measured: the two gated lanes refuse in 0.01 to 0.02 s, so the budget is >= 20x the slowest refusal); a lane still alive after it is past any gate: NOT GATED, killed
    PROBE_CEILING_KB = 51200  # a probe's scratch (the copy, its TMPDIR, its writes) may not pass 50 MB: past it the probe is killed and the module FAILS
    SHIM_BODY = r"""#!/bin/bash
n=${0##*/}
printf 'SHIM %s %s\n' "$n" "$*" >> "$SHIM_LOG"
h=0
if [ "$n" = docker ] || [ "$n" = podman ] || [ "$n" = nerdctl ]; then
  case "${1:-}" in
    ps|info|version|images|inspect) h=1;;
    image|volume|network|container|system) case "${2:-}" in ls|inspect|list|prune) h=1;; esac;;
    compose) case " $* " in *" down "*|*" ps "*|*" logs "*|*" config "*) h=1;; esac;;
  esac
fi
[ "$h" = 1 ] && exit 0
printf 'ACTION %s %s\n' "$n" "$*" >> "$SHIM_LOG"
kill -KILL -- "-$SHIM_PGID" 2>/dev/null
exit 0
"""
    NOTFOUND = ('command_not_found_handle() { printf "UNKNOWN %s\\n" "$1" >> "$SHIM_LOG"; return 127; }\n'
                'case "$0" in /*) _p=$0;; *) _p=$PWD/$0;; esac\nprintf "BASH %s\\n" "$_p" >> "$SHIM_LOG"\n')

    def shell_findings(text):
        """-> the `$(shell ...)` commands and `!=` assignments of a makefile that are not one read-only tool run on its own"""
        bad, pos = [], 0
        cmds = []
        while True:
            at = text.find("$(shell", pos)
            if at < 0:
                break
            depth, n, q = 1, at + 7, ""
            while n < len(text) and depth:
                c = text[n]
                if q:
                    q = "" if c == q else q
                elif c in "'\"":
                    q = c
                elif c == "(":
                    depth += 1
                elif c == ")":
                    depth -= 1
                n += 1
            cmds.append(text[at + 7:n - 1].strip())
            pos = n
        cmds += [m.group(1).strip() for m in re.finditer(r"(?m)^\s*[A-Za-z_][A-Za-z0-9_.]*\s*!=\s*(.*)$", text)]
        for cmd in cmds:
            plain = re.sub(r"'[^']*'|\"[^\"]*\"", "''", cmd)   # outside the quotes there must be no operator
            first = plain.split()[0] if plain.split() else ""
            if first not in SHELL_OK or re.search(r"[|;&<>`]|\$\(", plain):
                bad.append(cmd[:70])
        return bad

    def makefile_texts(u):
        base = os.path.normpath(os.path.join(u["dir"], u["src"], u["path"] or ""))
        out, todo, seen = [], [os.path.join(base, "Makefile")], set()
        while todo:
            rel = todo.pop()
            if rel in seen or not t.exists(rel):
                continue
            seen.add(rel)
            txt = t.rd(rel)
            out.append((rel, txt))
            todo += [os.path.normpath(os.path.join(base, x)) for x in re.findall(r"(?m)^-?include\s+(\S+)", txt)]
        return out

    def real_tool(n):
        for d in os.environ.get("PATH", "").split(os.pathsep):
            c = os.path.join(d, n)
            if os.path.isfile(c) and os.access(c, os.X_OK):
                return c
        return None

    def make_shims(root):
        shims, tools = os.path.join(root, "shims"), os.path.join(root, "tools")
        os.makedirs(shims, exist_ok=True); os.makedirs(tools, exist_ok=True)
        for n in SHIM_NAMES:
            f = os.path.join(shims, n)
            open(f, "w").write(SHIM_BODY); os.chmod(f, 0o755)
        for n in TOOLS_OK:
            r = real_tool(n)
            if r:
                os.symlink(r, os.path.join(tools, n))
        for sub in ("home", "tmp"):
            os.makedirs(os.path.join(root, sub), exist_ok=True)

    def probe_env(root, optin):
        """-> the scrubbed environment of a probe. Refuses (raises) unless the shim directory EXISTS and `command -v docker` inside the probe's PATH is that directory's shim."""
        shims, tools = os.path.join(root, "shims"), os.path.join(root, "tools")
        if not os.path.isdir(shims):
            raise RuntimeError("containment: the shim directory %s is missing" % shims)
        open(os.path.join(root, "benv.sh"), "w").write(NOTFOUND)
        env = {"PATH": shims + os.pathsep + tools, "HOME": os.path.join(root, "home"), "TMPDIR": os.path.join(root, "tmp"), "SHIM_LOG": os.path.join(root, "shim.log"),
               "BASH_ENV": os.path.join(root, "benv.sh"), "LANG": "C"}
        env.update(optin)
        r = subprocess.run(["/bin/bash", "-c", "command -v docker"], env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL)
        if r.stdout.strip() != os.path.join(shims, "docker"):
            raise RuntimeError("containment: `command -v docker` resolves to %r, not the shim" % r.stdout.strip())
        return env

    def exec_lane(d, base, optin, budget=None, ceiling_kb=None):
        """One run of the REAL `make test` inside the scratch `d` (the module copy is d/mod, the unit is d/mod/<base>), bounded by a TIME budget and a SCRATCH ceiling.
        -> {'rc', 'actions', 'unknown', 'scripts', 'alive' (still running at the budget: killed), 'oversize' (the scratch passed the ceiling: killed), 'secs', 'tail'}"""
        budget = PROBE_BUDGET if budget is None else budget
        ceiling_kb = PROBE_CEILING_KB if ceiling_kb is None else ceiling_kb
        make_shims(d)
        env = probe_env(d, optin)
        unit = os.path.join(d, "mod", base)
        res = {"rc": None, "actions": [], "unknown": [], "scripts": [], "alive": False, "oversize": False, "secs": 0.0, "tail": ""}
        pr, out, t0 = None, "", time.time()

        def dirsize_kb():
            n = 0
            for a, _, fs in os.walk(d):
                for f in fs:
                    try:
                        n += os.lstat(os.path.join(a, f)).st_blocks * 512   # ALLOCATED bytes (a pre-allocated or sparse file counts what it holds)
                    except OSError:
                        pass
            return n // 1024
        try:
            pr = subprocess.Popen(["/bin/bash", "-c", 'export SHIM_PGID=$$; exec make -C "$0" test', unit], env=env, cwd=unit, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, start_new_session=True)
            while True:
                try:
                    out, _ = pr.communicate(timeout=0.05)
                    break
                except subprocess.TimeoutExpired:
                    if dirsize_kb() > ceiling_kb:
                        res["oversize"] = True
                    elif time.time() - t0 > budget:
                        res["alive"] = True
                    else:
                        continue
                    try:
                        os.killpg(pr.pid, 9)
                    except OSError:
                        pass
                    out, _ = pr.communicate()
                    break
            res["secs"] = time.time() - t0
            res["rc"] = pr.returncode
            res["tail"] = out.strip()[-240:].replace("\n", " | ")
            logf = os.path.join(d, "shim.log")
            for ln in (open(logf).read().splitlines() if os.path.exists(logf) else []):
                if ln.startswith("ACTION "):
                    res["actions"].append(ln[7:])
                elif ln.startswith("UNKNOWN "):
                    res["unknown"].append(ln[8:])
                elif ln.startswith("BASH ") and ln.endswith(".sh"):
                    sp = os.path.normpath(ln[5:])
                    if sp.startswith(os.path.join(d, "mod") + os.sep):
                        res["scripts"].append(os.path.relpath(sp, os.path.join(d, "mod")))
            if dirsize_kb() > ceiling_kb:
                res["oversize"] = True
        finally:   # also on SIGTERM (SystemExit) or an exception: the probe's process group is killed
            if pr is not None and pr.poll() is None:
                try:
                    os.killpg(pr.pid, 9)
                except OSError:
                    pass
        return res

    def run_lane(u, optin):
        """-> exec_lane's result for the module's unit (a scratch copy of ONLY the unit directory and the module's scripts directory, removed afterwards); cached per content"""
        base = os.path.normpath(os.path.join(u["dir"], u["src"], u["path"] or ""))
        ovf = []
        if t.overlay:
            for a, _, fs in os.walk(os.path.join(t.overlay, u["dir"])):
                ovf += [os.path.join(a, f) for f in fs]
        import hashlib
        key = (u["dir"], tuple(sorted(optin.items())), tuple(sorted((os.path.relpath(f, t.overlay), hashlib.sha256(open(f, "rb").read()).hexdigest()) for f in ovf)))
        if key in PROBE_CACHE:
            return PROBE_CACHE[key]
        d = tempfile.mkdtemp(prefix="lane-", dir=TMP)
        try:
            for sub in sorted({base, os.path.join(u["dir"], "scripts")}):
                if os.path.isdir(os.path.join(ROOT, sub)):
                    shutil.copytree(os.path.join(ROOT, sub), os.path.join(d, "mod", sub), symlinks=True)
            for f in ovf:
                dst = os.path.join(d, "mod", os.path.relpath(f, t.overlay))
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                shutil.copy(f, dst)
            res = exec_lane(d, base, optin)
            if os.environ.get("REGPARITY_TRACE"):
                print("trace lane %s optin=%s %.2fs alive=%s rc=%s" % (u["mod"], bool(optin), res["secs"], res["alive"], res["rc"]), file=sys.stderr)
        finally:
            shutil.rmtree(d, ignore_errors=True)
        PROBE_CACHE[key] = res
        return res

    # the module probes are independent: the first run of each is done 4 at a time (each in its own scratch and process group), then judged in order
    def _prefetch(u):
        try:
            run_lane(u, {})
        except Exception:   # noqa: BLE001 -- the sequential pass below runs it again and reports the failure
            pass
    lane_units = [u for u in mods if u["kind"] == "database" and unit_makefile(t, u) is not None and not any(shell_findings(x) for _, x in makefile_texts(u))]
    with ThreadPoolExecutor(max_workers=4) as ex_:
        list(ex_.map(_prefetch, lane_units))
    exp_live = {}
    for u in mods:
        if u["kind"] != "database" or unit_makefile(t, u) is None:
            continue
        lbl = "monorepo-ci-matrix.LIVE_LANE_LANGUAGES"
        txtbad = [(rel, c) for rel, txt in makefile_texts(u) for c in shell_findings(txt)]
        for rel, c in txtbad:
            fail("%s: %s (%s) has a `$(shell %s)` or `!=` that is not one read-only awk/sed/cat/grep: `make` runs it at parse time, so the lane is not run" % (lbl, rel, u["mod"], c))
        if txtbad:
            continue
        r1 = run_lane(u, {})
        if r1["oversize"]:
            fail("%s: the `make test` probe of %s wrote more than %d MB of scratch within the %.0f s budget (a lane that writes gigabytes up front is a finding, not something to absorb)" % (lbl, u["mod"], PROBE_CEILING_KB // 1024, PROBE_BUDGET))
            continue
        if r1["unknown"] or not r1["scripts"]:
            why = ("ran an unknown program %s: give it a shim or add it to TOOLS_OK" % sorted(set(r1["unknown"])) if r1["unknown"] else "started no script (make failed on its own?): %s" % r1["tail"])
            fail("%s: the `make test` probe of %s (%s) is inconclusive: it %s; a lane that cannot be judged is never an empty lane" % (lbl, u["mod"], u["dir"], why))
            continue
        if r1["actions"] or r1["alive"] or r1["rc"] == 0:
            continue   # NOT GATED: a container action with no opt-in, still running at the budget (past any gate), or a lane that ran to the end and passed
        # GATED: it exited non-zero within the budget before touching a container. The declared opt-in must open it (a lane that fails fast for ANOTHER reason reads the same).
        oi = LIVE_OPT_IN.get(u["mod"])
        if not oi:
            fail("%s: the `make test` lane of %s exits early without a documented opt-in (LIVE_OPT_IN declares none for it); its output: %s" % (lbl, u["mod"], r1["tail"]))
            continue
        r2 = run_lane(u, oi)
        if r2["unknown"] or not (r2["actions"] or r2["alive"] or r2["rc"] == 0):
            fail("%s: the `make test` lane of %s (%s) exits early without the opt-in, but with the declared %s it still exits early with no container action: the gate is not that variable%s; its output: %s" % (
                lbl, u["mod"], u["dir"], ", ".join("%s=%s" % kv for kv in oi.items()), (" (unknown program %s)" % sorted(set(r2["unknown"]))) if r2["unknown"] else "", r2["tail"]))
            continue
        first = r1["scripts"][0] if r1["scripts"] else None
        if not first or not any(LIVE_GATE.match(x) for x in t.rd(first).splitlines()):
            fail("%s: %s (the first script of the `make test` lane of %s) has no canonical gate line at column 0: `[ \"${ACCEPT_EULA:-}\" = Y ] || { ...; exit N; }` or `[ \"${<NAME>_LIVE:-}\" = 1 ] || { ...; exit N; }`" % (lbl, first, u["mod"]))
        exp_live.setdefault(u["lang"], []).append(u["mod"])
    # containment of the probe itself (once, on the real tree): `docker` resolves to the shim; a missing shim directory FAILS the probe instead of falling through to a real
    # binary; a `$(shell ...; touch X)` is refused by TEXT, so X is never created
    if overlay is None:
        cd_ = tempfile.mkdtemp(prefix="contain-", dir=TMP)
        make_shims(cd_)
        try:
            probe_env(cd_, {})
            ok("probe containment: `command -v docker` inside the probe resolves to the shim")
        except RuntimeError as e:
            fail("probe containment: %s" % e)
        shutil.rmtree(os.path.join(cd_, "shims"))
        real = os.path.join(cd_, "realbin"); os.makedirs(real)
        open(os.path.join(real, "docker"), "w").write("#!/bin/sh\nexit 0\n"); os.chmod(os.path.join(real, "docker"), 0o755)
        saved = os.environ.get("PATH", "")
        os.environ["PATH"] = real + os.pathsep + saved
        try:
            probe_env(cd_, {})
            fail("probe containment: with the shim directory gone the probe fell through to a real `docker` instead of failing")
        except RuntimeError:
            ok("probe containment: a missing shim directory makes the probe FAIL, never fall through to a real binary")
        finally:
            os.environ["PATH"] = saved
        mk_ = os.path.join(cd_, "unit"); os.makedirs(mk_)
        open(os.path.join(mk_, "Makefile"), "w").write("X := $(shell awk 1 /dev/null; touch PWNED)\ntest:\n\t@true\n")
        if shell_findings(open(os.path.join(mk_, "Makefile")).read()) and not os.path.exists(os.path.join(mk_, "PWNED")):
            ok("probe containment: a `$(shell ...; touch X)` is refused by text and X does not exist (make was never run)")
        else:
            fail("probe containment: a `$(shell ...; touch X)` was not refused by text, or X exists")
        # the budget and the leash, on SYNTHETIC lanes (the real sqlite lane would write ~2.4 GB if left to run): a lane that outlives the budget is killed and reads NOT GATED;
        # a lane that writes past the ceiling is killed and flagged; a refusal exits at once and reads GATED
        for name, recipe, want in (("sleeps", "@sleep 30", "alive"), ("floods", "@dd if=/dev/zero of=big bs=1M count=120 2>/dev/null; sleep 30", "oversize"), ("refuses", "@exit 3", "refused")):
            sd = os.path.join(cd_, "syn-" + name)
            os.makedirs(os.path.join(sd, "mod", "m", "unit"))
            open(os.path.join(sd, "mod", "m", "unit", "Makefile"), "w").write("test:\n\t%s\n" % recipe)
            t0_ = time.time()
            rr = exec_lane(sd, os.path.join("m", "unit"), {}, budget=0.6, ceiling_kb=51200)
            took = time.time() - t0_
            good = {"alive": rr["alive"] and not rr["oversize"] and took < 3, "oversize": rr["oversize"] and took < 3, "refused": rr["rc"] not in (0, None) and not rr["alive"] and not rr["oversize"] and took < 3}[want]
            (ok if good else fail)("probe budget/leash: a synthetic lane that %s is %s within %.1f s" % (name, want, took) if good else "probe budget/leash: a synthetic lane that %s was not judged %s (%r)" % (name, want, {k: rr[k] for k in ("rc", "alive", "oversize")}))
            shutil.rmtree(sd, ignore_errors=True)
        shutil.rmtree(cd_, ignore_errors=True)
    compare("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", exp_live, table(mx, "LIVE_LANE_LANGUAGES"))
    # the generated workflow: unit-path regex
    m = re.search(r'UNIT_PATH"\s*=~\s*\^\((.*?)\)\$\s*\]\]', wf)
    if not m:
        fail("monorepo-ci.yml unit-path regex: not found")
    else:
        alts = depth0_split(m.group(1))
        dirs, paths = set(), set()
        for a in alts:
            g = re.match(r"\(([a-z|]+)\)/\[", a)
            if g:
                dirs |= set(g.group(1).split("|"))
            else:
                paths.add(a)
        exp = by(lambda u: u["path"], is_fixed)
        compare("monorepo-ci.yml unit-path regex (fixed paths)", exp, paths)
        compare("monorepo-ci.yml unit-path regex (unit dirs)",
                {d: [k] for k, d in unit_dirs.items() if d is not None}, dirs)
    # run-step case arms
    cm = re.search(r'case "\$LANGUAGE" in\n(.*?)\n\s*esac', wf, re.S)
    if not cm:
        fail('monorepo-ci.yml language case: `case "$LANGUAGE"` not found')
    else:
        lines = [l for l in cm.group(1).splitlines() if l.strip()]
        ind = min(len(l) - len(l.lstrip()) for l in lines)
        arms, cur = {}, None   # label -> body text
        for l in lines:
            g = re.match(r" {%d}([A-Za-z*][A-Za-z0-9_|*]*)\)(.*)" % ind, l)
            if g:
                cur = g.group(1)
                arms[cur] = g.group(2)
            elif cur:
                arms[cur] += "\n" + l
        if "*" not in arms:
            fail("monorepo-ci.yml language case: no `*` fallback arm")
        # an arm counts only if its BODY runs the unit gate, in one of the forms the real arms use today
        gated = set()
        for lab, body in arms.items():
            if lab == "*":
                continue
            if any(f in body for f in GATE_FORMS):
                gated |= set(lab.split("|"))
            else:
                fail("monorepo-ci.yml language case: arm %s body runs no unit gate (%s)" % (lab, " or ".join(GATE_FORMS)))
        compare("monorepo-ci.yml language case", by(lambda u: u["lang"]), gated)
    # the second path regex (the sql/db job): its unit-DIRECTORY group must be the assembler's UNIT_DIRS set; the fixed alternatives
    # there are a subset of the fixed paths (that job only handles the paths it lists)
    m2 = list(re.finditer(r'UNIT_PATH"\s*=~\s*\^\((.*?)\)\$\s*\]\]', wf))
    if len(m2) < 2:
        fail("monorepo-ci.yml second unit-path regex: not found")
    else:
        dirs2, fixed2 = set(), set()
        for a_ in depth0_split(m2[1].group(1)):
            g = re.match(r"\(([a-z|]+)\)/\[", a_)
            if g:
                dirs2 |= set(g.group(1).split("|"))
            else:
                fixed2.add(a_)
        compare("monorepo-ci.yml second unit-path regex (unit dirs)", {d: [k] for k, d in unit_dirs.items() if d is not None}, dirs2)
        for e in sorted(fixed2 - {u["path"] for u in mods if is_fixed(u)}):
            fail("monorepo-ci.yml second unit-path regex: entry %s has no module" % e)
    # toolchain steps that only check the Docker engine
    steps = re.split(r"\n      - name:", wf)
    act = set()
    for s in steps:
        g = re.search(r"\n\s+if: matrix\.language == '([a-z]+)'\s*\n\s+run: docker version", s)
        if g:
            act.add(g.group(1))
    exp_tc = {}
    for u in mods:
        if is_make(u) and unit_makefile(t, u) is not None:
            if u["kind"] != "service":
                exp_tc.setdefault(u["lang"], []).append(u["mod"])
            elif u["lang"] in SERVICE_DOCKER_TOOLCHAIN:
                exp_tc.setdefault(u["lang"], []).append(u["mod"])
                res["note"].append("exception %s: %s" % (u["lang"], SERVICE_DOCKER_TOOLCHAIN[u["lang"]]))
    compare("monorepo-ci.yml toolchain steps", exp_tc, act)

    # ---- tables that name a module's scripts / suites / docs (hand-kept, no code reads them to run a unit)
    def rel_files(pattern):
        if pattern not in GLOBS:
            GLOBS[pattern] = sorted(os.path.relpath(p, ROOT) for p in glob.glob(os.path.join(ROOT, pattern)))
        return GLOBS[pattern]

    def need(label, text, want, what):
        """every entry of `want` ({needle: description}) must occur in `text`; one ok or one FAIL per missing entry"""
        miss = [(n, d) for n, d in sorted(want.items()) if n not in text]
        for n, d in miss:
            fail("%s: %s has no entry %s" % (label, d, n.strip()))
        if not miss:
            ok("%s: all %d %s present" % (label, len(want), what))

    # probe-wiring.sh EXCEPT: the scripts a database module ships that this repo's Makefile never runs (check, live, live-mutants, neuter)
    MANUAL_LIVE_DB = ("db-oracle",)  # database modules with a manual live script (*-live.sh) and no *-live-mutants lane: this repo's gates never run it, the EXCEPT row says why
    pw = t.rd("_shared/probes/probe-wiring.sh")
    want = {}
    for u in mods:
        if u["kind"] != "database" or not rel_files(u["dir"] + "/scripts/tests/*-live-mutants.sh"):
            continue  # a database module without the manual live-mutants lane (db-postgres) has its scripts run by this repo's own gates
        for pat in ("scripts/*-check.sh", "scripts/*-live.sh", "scripts/tests/*-live-mutants.sh", "scripts/tests/*-neuter.sh"):
            for f in rel_files(u["dir"] + "/" + pat):
                want["[" + f + "]="] = "module %s script" % u["mod"]
    for u in mods:  # a service module with the manual neuter lane (service-php): its check wrapper and neuter lane are not run by this repo's Makefile either
        if u["kind"] == "service" and rel_files(u["dir"] + "/scripts/tests/*-neuter.sh"):
            for pat in ("scripts/*-check.sh", "scripts/*-repin.sh", "scripts/repin.sh", "scripts/tests/*-neuter.sh"):
                for f in rel_files(u["dir"] + "/" + pat):
                    want["[" + f + "]="] = "module %s script" % u["mod"]
    for u in mods:  # a mobile app module (mobile-react-native, mobile-swift): its check wrapper is run by the module's own selftest, not by this repo's Makefile
        if u["kind"] == "app" and u["mod"].startswith("mobile-"):
            for f in rel_files(u["dir"] + "/scripts/*-check.sh"):
                want["[" + f + "]="] = "module %s script" % u["mod"]
    for u in mods:  # the check and the live script of a MANUAL_LIVE_DB module: run by the unit's own Makefile in a scaffolded repo, by nothing here
        if u["kind"] == "database" and u["mod"] in MANUAL_LIVE_DB:
            for pat in ("scripts/*-check.sh", "scripts/*-live.sh"):
                for f in rel_files(u["dir"] + "/" + pat):
                    want["[" + f + "]="] = "module %s script" % u["mod"]
    keys = "\n".join(re.findall(r'(?m)^[ \t]*\[([^\]\n]+)\]="', pw))  # whole entries only: a comment, a longer name or a quoted mention is not an entry
    need("probe-wiring.EXCEPT", "\n" + keys + "\n", {"\n" + k[1:-2] + "\n": d for k, d in want.items()}, "module scripts")

    # benchmarks: every module selftest and every assembled-unit suite has a suite-inputs row and a weights row
    si, sw = t.rd("benchmarks/suite-inputs.tsv"), t.rd("benchmarks/selftest-weights.tsv")
    suites = rel_files("prod-new/modules/db-*/scripts/tests/*-selftest.sh") + rel_files("prod-new/modules/service-*/scripts/tests/*-selftest.sh") + rel_files("prod-new/modules/mobile-*/scripts/tests/*-selftest.sh") + rel_files("scripts/tests/assembled-unit-*-selftest.sh")
    need("suite-inputs.tsv", "\n" + si, {"\n" + f + "\t": "suite" for f in suites}, "suite rows")
    need("selftest-weights.tsv", "\n" + sw, {"\n" + f + "\t": "suite" for f in suites}, "suite rows")

    # module-rules-test-selftest.sh: the loop over modules that must raise no missing-rule finding
    # A module that ships NO alert rules may be exempted here (NO_ALERT_MODULES: name -> directory that must not exist). No module is exempt today: db-dynamodb ships rules
    # (dynamodb/observability/alerts) and is in the loop like every other database module.
    NO_ALERT_MODULES = {}
    def no_alerts(m):
        d = NO_ALERT_MODULES.get(m)
        return d is not None and not t.exists("prod-new/modules/%s/%s" % (m, d))
    mr = t.rd("scripts/tests/module-rules-test-selftest.sh")
    g = re.search(r"for mm in ([^;]+); do", mr)
    loop = set(g.group(1).split()) if g else set()
    need("module-rules-test.loop", " " + " ".join(sorted(loop)) + " ", {" %s " % u["mod"]: "database module" for u in mods if u["kind"] == "database" and not no_alerts(u["mod"])}, "database modules")

    # scripts/tests/lib/assembled-unit.sh: every database module has a RUN row (check-fast cases) and a ROWS row (make verify cases); db-postgres is
    # covered by its own suite (assembled-unit-db-selftest.sh), not by a lib row
    lib = t.rd("scripts/tests/lib/assembled-unit.sh")
    for arr in ("RUN", "ROWS"):
        blk = re.search(r"(?m)^%s=\(\n(.*?)^\)" % arr, lib, re.S)
        have = set(re.findall(r'(?m)^ "(db-[a-z]+)\|', blk.group(1))) if blk else set()
        need("assembled-unit.sh " + arr, " " + " ".join(sorted(have)) + " ", {" %s " % u["mod"]: "database module" for u in mods if u["kind"] == "database" and u["mod"] != "db-postgres"}, "database modules")

    # docs: repo-schema.md names each database language in its kinds row and each fixed path in the fixed-path sentence
    rs = t.rd(MR + "/docs/repo-schema.md")
    cells = [[c.strip() for c in l.split("|")] for l in rs.split("\n") if l.startswith("| database |")]
    langs = "\n" + "\n".join(x.strip() for c in cells for x in c[2].split(",")) + "\n"
    paths = "\n" + "\n".join(x.strip().strip("`") for c in cells for x in c[3].split(",")) + "\n"
    scells = [[c.strip() for c in l.split("|")] for l in rs.split("\n") if l.startswith("| service |")]
    slangs = "\n" + "\n".join(x.strip() for c in scells for x in c[2].split(",")) + "\n"
    acells = [[c.strip() for c in l.split("|")] for l in rs.split("\n") if l.startswith("| app |")]
    alangs = "\n" + "\n".join(x.strip() for c in acells for x in c[2].split(",")) + "\n"
    need("repo-schema.md app row (languages)", alangs, {"\n%s\n" % u["lang"]: "app language" for u in mods if u["kind"] == "app"}, "app languages")
    need("repo-schema.md service row (languages)", slangs, {"\n%s\n" % u["lang"]: "service language" for u in mods if u["kind"] == "service"}, "service languages")
    need("repo-schema.md kinds row (languages)", langs, {"\n%s\n" % u["lang"]: "database language" for u in mods if u["kind"] == "database"}, "database languages")
    need("repo-schema.md kinds row (paths)", paths, {"\n%s\n" % u["path"]: "database unit path" for u in mods if u["kind"] == "database"}, "database paths")
    sent = next((l for l in rs.split("\n") if l.startswith("A directory at a fixed path (")), "")
    need("repo-schema.md fixed paths", sent, {"`%s`" % u["path"]: "unit path of " + u["mod"] for u in mods if u["kind"] == "database"}, "database paths")

    # the monorepo-root README names each service language in its toolchain table; the decision card on layering lists every service module
    rd = t.rd(MR + "/README.md")
    LABEL = {"go": "Go", "python": "Python", "rust": "Rust", "node": "Node (service)", "php": "PHP (service)", "dotnet": ".NET (service)", "ruby": "Ruby (service)", "java": "Java (service)", "kotlin": "Kotlin (service)", "elixir": "Elixir (service)", "scala": "Scala (service)", "cpp": "C++ (service)"}
    for u in mods:
        if u["kind"] == "service" and u["lang"] not in LABEL:
            fail("README.md service rows: module %s has language %s with no README label known to this suite" % (u["mod"], u["lang"]))
    need("README.md service rows", "\n" + rd, {"\n| %s |" % LABEL[u["lang"]]: "service language row of " + u["mod"] for u in mods if u["kind"] == "service" and u["lang"] in LABEL}, "service rows")
    APP_LABEL = {"swift": "Swift (app)", "dart": "Dart (app)"}  # a make-driven app language has its own toolchain row (a pnpm `ts` app is the TS leg)
    need("README.md app rows", "\n" + rd, {"\n| %s |" % APP_LABEL[u["lang"]]: "app language row of " + u["mod"] for u in mods if u["kind"] == "app" and u["lang"] in APP_LABEL}, "app rows")
    card = t.rd("prod-architect/cards/end-to-end-and-layering.md")
    tl = next((l for l in card.split("\n") if l.startswith("tools:")), "")
    named = "\n" + "\n".join(x.strip() for x in tl[6:].split(",")) + "\n"
    need("card end-to-end-and-layering.tools", named, {"\n%s\n" % u["mod"]: "service module" for u in mods if u["kind"] == "service"}, "service modules")
    return res


# ---- the real tree
res = run()
okn, badn = len(res["ok"]), len(res["fail"])
for n in sorted(set(res["note"])):
    print("note " + n)
for m in res["ok"]:
    print("ok   " + m)
for m in res["fail"]:
    print("FAIL " + m)

# ---- mutations: each edits ONE file in a scratch overlay (the real tree is never touched) and must go RED naming table + entry
MUT = [
    ("assemble.FIXED_PATHS", F_ASM, ', ("database", "clickhouse"): "clickhouse"', "", "clickhouse", "remove"),
    ("assemble.FIXED_PATHS", F_ASM, ', ("database", "opensearch"): "opensearch"', "", "opensearch", "remove"),
    ("assemble.FIXED_PATHS", F_ASM, '("cache", "redis"): "redis",', '("database", "phantomdb"): "phantomdb", ("cache", "redis"): "redis",', "phantomdb", "phantom"),
    ("assemble.UNIT_DIRS", F_ASM, '"broker": None, "infra": None}', '"broker": None}', "infra", "remove"),
    ("assemble.UNIT_DIRS", F_ASM, '"infra": None}', '"infra": None, "queue": None}', "queue", "phantom"),
    ("monorepo_check.KINDS", F_MC, '"sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb")', '"sqlite", "opensearch", "cassandra", "sqlserver", "dynamodb")', "clickhouse", "remove"),
    ("monorepo_check.KINDS", F_MC, '"sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb")', '"sqlite", "clickhouse", "cassandra", "sqlserver", "dynamodb")', "opensearch", "remove"),
    ("monorepo_check.KINDS", F_MC, '"sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb")', '"sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "phantomdb")', "phantomdb", "phantom"),
    ("monorepo_check.FIXED_PATHS", F_MC, ', ("database", "clickhouse"): "clickhouse"', "", "clickhouse", "remove"),
    ("monorepo_check.FIXED_PATHS", F_MC, ', ("database", "opensearch"): "opensearch"', "", "opensearch", "remove"),
    ("monorepo_check.FIXED_PATHS", F_MC, '("cache", "redis"): "redis",', '("database", "phantomdb"): "phantomdb", ("cache", "redis"): "redis",', "phantomdb", "phantom"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb", "redis"', '"sqlite", "opensearch", "cassandra", "sqlserver", "dynamodb", "redis"', "clickhouse", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb", "redis"', '"sqlite", "clickhouse", "cassandra", "sqlserver", "dynamodb", "redis"', "opensearch", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"terraform")', '"terraform", "phantomdb")', "phantomdb", "phantom"),
    ("monorepo-ci.yml unit-path regex (fixed paths)", F_WF, "|sqlite|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|infra/terraform", "|sqlite|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|infra/terraform", "clickhouse", "remove"),
    ("monorepo-ci.yml unit-path regex (fixed paths)", F_WF, "|sqs|rabbitmq|infra/terraform", "|sqs|rabbitmq|phantomdb|infra/terraform", "phantomdb", "phantom"),
    ("monorepo-ci.yml language case", F_WF, "|sqlite|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|terraform", "|sqlite|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|terraform", "clickhouse", "remove"),
    ("monorepo-ci.yml language case", F_WF, "|sqs|rabbitmq|terraform|ansible", "|sqs|rabbitmq|phantomdb|terraform|ansible", "phantomdb", "phantom"),
    ("monorepo-ci.yml language case", F_WF, 'kubernetes) make -C "$UNIT_PATH" "$t";;', 'kubernetes) true;;', "clickhouse", "body emptied, label kept"),
    ("monorepo-ci.yml language case", F_WF, '|sqlite|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|terraform|ansible|kubernetes) make -C "$UNIT_PATH" "$t";;\n              ts)',
     '|sqlite|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|terraform|ansible|kubernetes) make -C "$UNIT_PATH" "$t";;\n              clickhouse) true;;\n              ts)', "clickhouse", "label moved to a true arm"),
    ("monorepo-ci.yml second unit-path regex (unit dirs)", F_WF, "(services|apps|packages)/[a-z0-9][a-z0-9._-]*|db)$", "(services|apps|packages|phantomdir)/[a-z0-9][a-z0-9._-]*|db)$", "phantomdir", "phantom"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'clickhouse'", "if: matrix.language == 'clickhouse' && false", "clickhouse", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'opensearch'", "if: matrix.language == 'opensearch' && false", "opensearch", "remove"),
    ("monorepo-ci.yml unit-path regex (fixed paths)", F_WF, "|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|infra/terraform", "|clickhouse|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|infra/terraform", "opensearch", "remove"),
    ("monorepo-ci.yml language case", F_WF, "|clickhouse|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|terraform", "|clickhouse|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|terraform", "opensearch", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "      - name: run the unit's targets\n",
     "      - name: phantomdb toolchain\n        if: matrix.language == 'phantomdb'\n        run: docker version --format x\n      - name: run the unit's targets\n", "phantomdb", "phantom"),
]
MUT += [
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/db-opensearch/scripts/opensearch-check.sh]=", "[prod-new/modules/db-opensearch/scripts/opensearch-checkX.sh]=", "opensearch-check.sh", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/db-clickhouse/scripts/clickhouse-live.sh]=", "[prod-new/modules/db-clickhouse/scripts/clickhouse-liveX.sh]=", "clickhouse-live.sh", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "\n  [prod-new/modules/db-opensearch/scripts/opensearch-live.sh]=", "\n  # [prod-new/modules/db-opensearch/scripts/opensearch-live.sh]=", "opensearch-live.sh", "commented out (the old substring match stayed green)"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/db-opensearch/scripts/opensearch-live.sh]=", "[prod-new/modules/db-opensearch/scripts/opensearch-live.sh.bak]=", "opensearch-live.sh", "a longer name does not satisfy it"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/db-opensearch/scripts/tests/opensearch-selftest.sh\t", "\nprod-new/modules/db-opensearch/scripts/tests/opensearch-selftestX.sh\t", "opensearch-selftest.sh", "remove"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nscripts/tests/assembled-unit-opensearch-selftest.sh\t", "\nscripts/tests/assembled-unit-opensearch-selftestX.sh\t", "assembled-unit-opensearch-selftest.sh", "remove"),
    ("module-rules-test.loop", "scripts/tests/module-rules-test-selftest.sh", " db-clickhouse db-opensearch db-cassandra ", " db-clickhouse db-cassandra ", "db-opensearch", "remove"),
    ("repo-schema.md kinds row (languages)", MR + "/docs/repo-schema.md", "sqlite, clickhouse, opensearch, cassandra, sqlserver, dynamodb |", "sqlite, clickhouse, cassandra, sqlserver, dynamodb |", "opensearch", "remove"),
    ("repo-schema.md kinds row (paths)", MR + "/docs/repo-schema.md", "`mysql`, `sqlite`, `clickhouse`, `opensearch`, `cassandra`, `sqlserver`, `dynamodb` |", "`mysql`, `sqlite`, `clickhouse`, `cassandra`, `sqlserver`, `dynamodb` |", "opensearch", "remove"),
    ("repo-schema.md fixed paths", MR + "/docs/repo-schema.md", "`clickhouse`, `opensearch`, `cassandra`, `sqlserver`, `dynamodb`, `redis`", "`clickhouse`, `cassandra`, `sqlserver`, `dynamodb`, `redis`", "opensearch", "remove"),
    ("assemble.FIXED_PATHS", F_ASM, ', ("database", "cassandra"): "cassandra"', "", "cassandra", "remove"),
    ("monorepo_check.FIXED_PATHS", F_MC, ', ("database", "cassandra"): "cassandra"', "", "cassandra", "remove"),
    ("monorepo_check.KINDS", F_MC, '"opensearch", "cassandra", "sqlserver", "dynamodb")', '"opensearch", "sqlserver", "dynamodb")', "cassandra", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"opensearch", "cassandra", "sqlserver", "dynamodb", "redis"', '"opensearch", "sqlserver", "dynamodb", "redis"', "cassandra", "remove"),
    ("monorepo-ci.yml unit-path regex (fixed paths)", F_WF, "|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|infra/terraform", "|opensearch|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|infra/terraform", "cassandra", "remove"),
    ("monorepo-ci.yml language case", F_WF, "|opensearch|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|terraform", "|opensearch|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|terraform", "cassandra", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'cassandra'", "if: matrix.language == 'cassandra' && false", "cassandra", "remove"),
]
MUT += [
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/db-cassandra/scripts/cassandra-check.sh]=", "[prod-new/modules/db-cassandra/scripts/cassandra-checkX.sh]=", "cassandra-check.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/db-cassandra/scripts/tests/cassandra-selftest.sh\t", "\nprod-new/modules/db-cassandra/scripts/tests/cassandra-selftestX.sh\t", "cassandra-selftest.sh", "row renamed"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nscripts/tests/assembled-unit-cassandra-selftest.sh\t", "\nscripts/tests/assembled-unit-cassandra-selftestX.sh\t", "assembled-unit-cassandra-selftest.sh", "row renamed"),
    ("module-rules-test.loop", "scripts/tests/module-rules-test-selftest.sh", " db-opensearch db-cassandra ", " db-opensearch ", "db-cassandra", "remove"),
    ("assembled-unit.sh RUN", "scripts/tests/lib/assembled-unit.sh", ' "db-cassandra|cassandra|cassandra-check.sh|', ' "db-cassandraX|cassandra|cassandra-check.sh|', "db-cassandra", "row renamed"),
    ("assembled-unit.sh ROWS", "scripts/tests/lib/assembled-unit.sh", ' "db-cassandra|cassandra|cassandra-selftest.sh|', ' "db-cassandraX|cassandra|cassandra-selftest.sh|', "db-cassandra", "row renamed"),
    ("assemble.FIXED_PATHS", F_ASM, ', ("database", "sqlserver"): "sqlserver"', "", "sqlserver", "remove"),
    ("monorepo_check.FIXED_PATHS", F_MC, ', ("database", "sqlserver"): "sqlserver"', "", "sqlserver", "remove"),
    ("monorepo_check.KINDS", F_MC, '"cassandra", "sqlserver", "dynamodb")', '"cassandra", "dynamodb")', "sqlserver", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"cassandra", "sqlserver", "dynamodb", "redis"', '"cassandra", "dynamodb", "redis"', "sqlserver", "remove"),
    ("monorepo-ci.yml unit-path regex (fixed paths)", F_WF, "|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|infra/terraform", "|cassandra|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|infra/terraform", "sqlserver", "remove"),
    ("monorepo-ci.yml language case", F_WF, "|cassandra|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|terraform", "|cassandra|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|terraform", "sqlserver", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'sqlserver'", "if: matrix.language == 'sqlserver' && false", "sqlserver", "remove"),
    ("repo-schema.md kinds row (languages)", MR + "/docs/repo-schema.md", "cassandra, sqlserver, dynamodb |", "cassandra, dynamodb |", "sqlserver", "remove"),
    ("repo-schema.md kinds row (paths)", MR + "/docs/repo-schema.md", "`cassandra`, `sqlserver`, `dynamodb` |", "`cassandra`, `dynamodb` |", "sqlserver", "remove"),
    ("repo-schema.md fixed paths", MR + "/docs/repo-schema.md", "`cassandra`, `sqlserver`, `dynamodb`, `redis`", "`cassandra`, `dynamodb`, `redis`", "sqlserver", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/db-sqlserver/scripts/sqlserver-check.sh]=", "[prod-new/modules/db-sqlserver/scripts/sqlserver-checkX.sh]=", "sqlserver-check.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/db-sqlserver/scripts/tests/sqlserver-selftest.sh\t", "\nprod-new/modules/db-sqlserver/scripts/tests/sqlserver-selftestX.sh\t", "sqlserver-selftest.sh", "row renamed"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nscripts/tests/assembled-unit-sqlserver-selftest.sh\t", "\nscripts/tests/assembled-unit-sqlserver-selftestX.sh\t", "assembled-unit-sqlserver-selftest.sh", "row renamed"),
    ("module-rules-test.loop", "scripts/tests/module-rules-test-selftest.sh", " db-cassandra db-sqlserver ", " db-cassandra ", "db-sqlserver", "remove"),
    ("module-rules-test.loop", "scripts/tests/module-rules-test-selftest.sh", " db-sqlserver db-dynamodb ", " db-sqlserver ", "db-dynamodb", "remove"),
    ("assembled-unit.sh RUN", "scripts/tests/lib/assembled-unit.sh", ' "db-sqlserver|sqlserver|sqlserver-check.sh|', ' "db-sqlserverX|sqlserver|sqlserver-check.sh|', "db-sqlserver", "row renamed"),
    ("assembled-unit.sh ROWS", "scripts/tests/lib/assembled-unit.sh", ' "db-sqlserver|sqlserver|sqlserver-selftest.sh|', ' "db-sqlserverX|sqlserver|sqlserver-selftest.sh|', "db-sqlserver", "row renamed"),
    ("assemble.FIXED_PATHS", F_ASM, ', ("database", "dynamodb"): "dynamodb"', "", "dynamodb", "remove"),
    ("monorepo_check.FIXED_PATHS", F_MC, ', ("database", "dynamodb"): "dynamodb"', "", "dynamodb", "remove"),
    ("monorepo_check.KINDS", F_MC, '"sqlserver", "dynamodb")', '"sqlserver")', "dynamodb", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"sqlserver", "dynamodb", "redis"', '"sqlserver", "redis"', "dynamodb", "remove"),
    ("monorepo-ci.yml unit-path regex (fixed paths)", F_WF, "|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|infra/terraform", "|sqlserver|redis|memcached|kafka|nats|sqs|rabbitmq|infra/terraform", "dynamodb", "remove"),
    ("monorepo-ci.yml language case", F_WF, "|sqlserver|dynamodb|redis|memcached|kafka|nats|sqs|rabbitmq|terraform", "|sqlserver|redis|memcached|kafka|nats|sqs|rabbitmq|terraform", "dynamodb", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'dynamodb'", "if: matrix.language == 'dynamodb' && false", "dynamodb", "remove"),
    ("repo-schema.md kinds row (languages)", MR + "/docs/repo-schema.md", "sqlserver, dynamodb |", "sqlserver |", "dynamodb", "remove"),
    ("repo-schema.md kinds row (paths)", MR + "/docs/repo-schema.md", "`sqlserver`, `dynamodb` |", "`sqlserver` |", "dynamodb", "remove"),
    ("repo-schema.md fixed paths", MR + "/docs/repo-schema.md", "`sqlserver`, `dynamodb`, `redis`", "`sqlserver`, `redis`", "dynamodb", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/db-dynamodb/scripts/dynamodb-check.sh]=", "[prod-new/modules/db-dynamodb/scripts/dynamodb-checkX.sh]=", "dynamodb-check.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/db-dynamodb/scripts/tests/dynamodb-selftest.sh\t", "\nprod-new/modules/db-dynamodb/scripts/tests/dynamodb-selftestX.sh\t", "dynamodb-selftest.sh", "row renamed"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nscripts/tests/assembled-unit-dynamodb-selftest.sh\t", "\nscripts/tests/assembled-unit-dynamodb-selftestX.sh\t", "assembled-unit-dynamodb-selftest.sh", "row renamed"),
    ("assembled-unit.sh RUN", "scripts/tests/lib/assembled-unit.sh", ' "db-dynamodb|dynamodb|dynamodb-check.sh|', ' "db-dynamodbX|dynamodb|dynamodb-check.sh|', "db-dynamodb", "row renamed"),
    ("assembled-unit.sh ROWS", "scripts/tests/lib/assembled-unit.sh", ' "db-dynamodb|dynamodb|dynamodb-selftest.sh|', ' "db-dynamodbX|dynamodb|dynamodb-selftest.sh|', "db-dynamodb", "row renamed"),
]
# service-php: the service kinds had no removal mutation before; one per table a service language is registered in
MUT += [
    ("README.md service rows", MR + "/README.md", "\n| PHP (service) |", "\n| PHP (svc) |", "PHP (service)", "remove"),
    ("README.md service rows", MR + "/README.md", "\n| .NET (service) |", "\n| .NET (svc) |", ".NET (service)", "remove"),
    ("card end-to-end-and-layering.tools", "prod-architect/cards/end-to-end-and-layering.md", "service-node, service-php, service-python", "service-node, service-python", "service-php", "remove"),
    ("card end-to-end-and-layering.tools", "prod-architect/cards/end-to-end-and-layering.md", "tools: service-cpp, service-dotnet, ", "tools: service-cpp, ", "service-dotnet", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-php/scripts/service-php-repin.sh]=", "[prod-new/modules/service-php/scripts/service-php-repinX.sh]=", "service-php-repin.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/service-node/scripts/tests/service-node-selftest.sh\t", "\nprod-new/modules/service-node/scripts/tests/service-node-selftestX.sh\t", "service-node-selftest.sh", "row renamed (a non-php service module)"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nprod-new/modules/service-node/scripts/tests/service-node-selftest.sh\t", "\nprod-new/modules/service-node/scripts/tests/service-node-selftestX.sh\t", "service-node-selftest.sh", "row renamed (a non-php service module)"),
    ("monorepo_check.KINDS", F_MC, '"node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")),', '"node", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")),', "dotnet", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"', '"node", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"', "dotnet", "remove"),
    ("monorepo-ci.yml language case", F_WF, "|node|dotnet|php|ruby|java|kotlin|elixir|scala|cpp|mongodb|", "|node|php|ruby|java|kotlin|elixir|scala|cpp|mongodb|", "dotnet", "remove"),
    ("repo-schema.md service row (languages)", MR + "/docs/repo-schema.md", "go, rust, python, node, dotnet, php, ruby, java, kotlin, elixir, scala, cpp |", "go, rust, python, node, php, ruby, java, kotlin, elixir, scala, cpp |", "dotnet", "remove"),
    ("monorepo_check.KINDS", F_MC, '"node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")),', '"node", "dotnet", "ruby", "java", "kotlin", "elixir", "scala", "cpp")),', "php", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"', '"node", "dotnet", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"', "php", "remove"),
    ("monorepo-ci.yml language case", F_WF, "|node|dotnet|php|ruby|java|kotlin|elixir|scala|cpp|mongodb|", "|node|dotnet|ruby|java|kotlin|elixir|scala|cpp|mongodb|", "php", "remove"),
    ("repo-schema.md service row (languages)", MR + "/docs/repo-schema.md", "go, rust, python, node, dotnet, php, ruby, java, kotlin, elixir, scala, cpp |", "go, rust, python, node, dotnet, ruby, java, kotlin, elixir, scala, cpp |", "php", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'dotnet'", "if: matrix.language == 'dotnet' && false", "dotnet", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'php'", "if: matrix.language == 'php' && false", "php", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-php/scripts/service-php-check.sh]=", "[prod-new/modules/service-php/scripts/service-php-checkX.sh]=", "service-php-check.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/service-php/scripts/tests/service-php-selftest.sh\t", "\nprod-new/modules/service-php/scripts/tests/service-php-selftestX.sh\t", "service-php-selftest.sh", "row renamed"),
    ("monorepo_check.KINDS", F_MC, '"app": ("apps", ("ts", "swift", "dart")),', '"app": ("apps", ("ts", "dart")),', "swift", "remove"),
    ("monorepo_check.KINDS", F_MC, '"app": ("apps", ("ts", "swift", "dart")),', '"app": ("apps", ("ts", "swift")),', "dart", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"sqs", "swift", "dart", "oracle", "ansible"', '"sqs", "swift", "oracle", "ansible"', "dart", "remove"),
    ("monorepo-ci.yml language case", F_WF, '              dart) make -C "$UNIT_PATH" "$t";;\n', "", "dart", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"sqs", "swift", "dart", "oracle", "ansible"', '"sqs", "swift", "dart", "ansible"', "oracle", "remove"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("oracle",)', "sqlserver", "remove"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("sqlserver",)', "oracle", "remove"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle", "mongodb")', "mongodb", "phantom"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", "prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh", '[ "${ACCEPT_EULA:-}" = Y ] ||', '[ "${ACCEPT_EULA:-}" = Z ] ||', "sqlserver", "phantom"),
    # a gate spelled differently is a failure naming the file (a lane gated in a form the rule cannot read would be missed, and a generated repo would be RED)
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", "prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh", '[ "${ACCEPT_EULA:-}" = Y ] ||', '[[ "${ACCEPT_EULA:-}" == Y ]] ||', "sqlserver-live.sh", "double-bracket gate"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", "prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh", '[ "${ACCEPT_EULA:-}" = Y ] ||', '[ -z "${ACCEPT_EULA:-}" ] &&', "sqlserver-live.sh", "-z gate"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", "prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh", '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }', 'if [ "${ACCEPT_EULA:-}" != Y ]; then echo "FAIL ACCEPT_EULA=Y must be exported"; exit 1; fi', "sqlserver-live.sh", "if-then-exit gate"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", "prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh", '[ "${ACCEPT_EULA:-}" = Y ] ||', '[ "${ACCEPT_TERMS:-}" = Y ] ||', "db-sqlserver", "another variable name"),
    # the lane reached INDIRECTLY, with sqlserver taken out of the list: the derivation still finds the gate (make -n follows it) and names the missing entry
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", [("prod-new/modules/db-sqlserver/sqlserver/Makefile", "test:\n\tbash $(SCRIPTS)/sqlserver-live.sh", "test: lane\nlane:\n\tbash $(SCRIPTS)/sqlserver-live.sh"), (F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("oracle",)')], None, None, "sqlserver", "lane behind a prerequisite"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", [("prod-new/modules/db-sqlserver/sqlserver/Makefile", "test:\n\tbash $(SCRIPTS)/sqlserver-live.sh", "test:\n\t$(MAKE) lane\nlane:\n\tbash $(SCRIPTS)/sqlserver-live.sh"), (F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("oracle",)')], None, None, "sqlserver", "lane behind $(MAKE)"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", [("prod-new/modules/db-sqlserver/sqlserver/Makefile", "test:\n\tbash $(SCRIPTS)/sqlserver-live.sh", "test:\n\tcd $(SCRIPTS) && ./sqlserver-live.sh"), (F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("oracle",)')], None, None, "sqlserver", "lane run as ./x.sh"),
    # the gate behind a function the top level calls first (the body is in scope), a `${X:?}` expansion, a file the script sources, a gate far below line 80,
    # and the lane in an INCLUDED makefile: each is still derived (sqlserver taken out of the list is named) or still refused (non-canonical forms)
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", "prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh", '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }', 'need_licence() {\n  [ "${ACCEPT_EULA:-}" != Y ] && { echo no; exit 1; }\n}\nneed_licence', "sqlserver-live.sh", "gate in a called function, non-canonical"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", [("prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh", '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }', 'need_licence() {\n  [ "${ACCEPT_EULA:-}" = Y ] || { echo no; exit 1; }\n}\nneed_licence'), (F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("oracle",)')], None, None, "sqlserver", "canonical gate in a called function"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", "prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh", '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }', ': "${ACCEPT_EULA:?must be exported}"', "sqlserver-live.sh", "${X:?} expansion"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", [("prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh", '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }', '. "$(dirname "$0")/lane-gate.sh"'), ("prod-new/modules/db-sqlserver/scripts/lane-gate.sh", None, '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }\n'), (F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("oracle",)')], None, None, "sqlserver", "gate in a sourced file"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", [("prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh", '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }', ':\n' * 90 + '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }'), (F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("oracle",)')], None, None, "sqlserver", "gate below line 80"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", [("prod-new/modules/db-sqlserver/sqlserver/Makefile", "test:\n\tbash $(SCRIPTS)/sqlserver-live.sh", "include lane.mk"), ("prod-new/modules/db-sqlserver/sqlserver/lane.mk", None, "test:\n\tbash $(SCRIPTS)/sqlserver-live.sh\n"), (F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("oracle",)')], None, None, "sqlserver", "test in an included makefile"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", [("prod-new/modules/db-sqlserver/sqlserver/Makefile", "test:\n\tbash $(SCRIPTS)/sqlserver-live.sh", "include missing-lane.mk\ntest:\n\tbash $(SCRIPTS)/sqlserver-live.sh")], None, None, "started no script", "make fails on its own (a missing include): the probe fails closed"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", "prod-new/modules/db-mysql/mysql/Makefile", "PROM := $(shell awk", "PROM2 := $(shell docker ps)\nPROM := $(shell awk", "$(shell docker ps)", "a $(shell docker ...) in a unit makefile"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", "prod-new/modules/db-mysql/mysql/Makefile", "PROM := $(shell awk", "PROM2 := $(shell cat image.lock | sort)\nPROM := $(shell awk", "cat image.lock | sort", "a piped $(shell ...) in a unit makefile"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", [('prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh', '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }', 'echo "this lane runs docker compose up"\n[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }'), (F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("oracle",)')], None, None, "sqlserver", "a docker word inside an echo before the gate"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", [('prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh', '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }', 'need_licence() { [ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }; }\nstep=need_licence\n"$step"'), (F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("oracle",)')], None, None, "sqlserver", "gate called through a variable"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", [('prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh', '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }', 'exec bash "$(dirname "$0")/sqlserver-live-real.sh" "$@"'), ('prod-new/modules/db-sqlserver/scripts/sqlserver-live-real.sh', None, '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }\ndocker compose up -d\n'), (F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("oracle",)')], None, None, "sqlserver", "exec to another script that holds the gate"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", [('prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh', '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }', '. "$(dirname "$0")/lane-gate-a.sh"'), ('prod-new/modules/db-sqlserver/scripts/lane-gate-a.sh', None, '. "$(dirname "$0")/lane-gate-b.sh"\n'), ('prod-new/modules/db-sqlserver/scripts/lane-gate-b.sh', None, '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }\n'), (F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("oracle",)')], None, None, "sqlserver", "gate two source levels down"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", [('prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh', '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }', 'eval \'[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }\''), (F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("oracle",)')], None, None, "sqlserver", "gate inside an eval"),
    ("monorepo-ci-matrix.LIVE_LANE_LANGUAGES", F_MX, 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")', 'LIVE_LANE_LANGUAGES = ("sqlserver", "oracle", "mongodb")', "mongodb", "a module that is NOT gated is listed (its run reaches a container action)"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'rust'", "if: matrix.language == 'rust' && false", "rust", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'oracle'", "if: matrix.language == 'oracle' && false", "oracle", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'dart'", "if: matrix.language == 'dart' && false", "dart", "remove"),
    ("repo-schema.md app row (languages)", MR + "/docs/repo-schema.md", "| app | dart |", "| app | dartX |", "dart", "remove"),
    ("README.md app rows", MR + "/README.md", "\n| Dart (app) |", "\n| Dart (application) |", "Dart (app)", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/mobile-flutter/scripts/mobile-flutter-check.sh]=", "[prod-new/modules/mobile-flutter/scripts/mobile-flutter-checkX.sh]=", "mobile-flutter-check.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/mobile-flutter/scripts/tests/mobile-flutter-selftest.sh\t", "\nprod-new/modules/mobile-flutter/scripts/tests/mobile-flutter-selftestX.sh\t", "mobile-flutter-selftest.sh", "row renamed"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nprod-new/modules/mobile-flutter/scripts/tests/mobile-flutter-selftest.sh\t", "\nprod-new/modules/mobile-flutter/scripts/tests/mobile-flutter-selftestX.sh\t", "mobile-flutter-selftest.sh", "row renamed"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"sqs", "swift", "dart", "oracle", "ansible"', '"sqs", "dart", "oracle", "ansible"', "swift", "remove"),
    ("monorepo-ci.yml language case", F_WF, '              swift) make -C "$UNIT_PATH" "$t";;\n', "", "swift", "remove"),
    ("README.md app rows", MR + "/README.md", "\n| Swift (app) |", "\n| Swift (application) |", "Swift (app)", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'swift'", "if: matrix.language == 'swift' && false", "swift", "remove"),
    ("repo-schema.md app row (languages)", MR + "/docs/repo-schema.md", "| app | swift |", "| app | swiftX |", "swift", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/mobile-swift/scripts/mobile-swift-check.sh]=", "[prod-new/modules/mobile-swift/scripts/mobile-swift-checkX.sh]=", "mobile-swift-check.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/mobile-swift/scripts/tests/mobile-swift-selftest.sh\t", "\nprod-new/modules/mobile-swift/scripts/tests/mobile-swift-selftestX.sh\t", "mobile-swift-selftest.sh", "row renamed"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nprod-new/modules/mobile-swift/scripts/tests/mobile-swift-selftest.sh\t", "\nprod-new/modules/mobile-swift/scripts/tests/mobile-swift-selftestX.sh\t", "mobile-swift-selftest.sh", "row renamed"),
    ("monorepo_check.KINDS", F_MC, '("sql", "oracle", "mongodb"', '("sql", "mongodb"', "oracle", "remove"),
    ("monorepo-ci.yml language case", F_WF, "rust|python|sql|oracle|node|", "rust|python|sql|node|", "oracle", "remove"),
    ("repo-schema.md kinds row (languages)", MR + "/docs/repo-schema.md", "| database | oracle, mongodb,", "| database | mongodb,", "oracle", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/db-oracle/scripts/oracle-live.sh]=", "[prod-new/modules/db-oracle/scripts/oracle-liveX.sh]=", "oracle-live.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/db-oracle/scripts/tests/oracle-selftest.sh\t", "\nprod-new/modules/db-oracle/scripts/tests/oracle-selftestX.sh\t", "oracle-selftest.sh", "row renamed"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nprod-new/modules/db-oracle/scripts/tests/oracle-selftest.sh\t", "\nprod-new/modules/db-oracle/scripts/tests/oracle-selftestX.sh\t", "oracle-selftest.sh", "row renamed"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-dotnet/scripts/repin.sh]=", "[prod-new/modules/service-dotnet/scripts/repinX.sh]=", "service-dotnet/scripts/repin.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/service-dotnet/scripts/tests/service-dotnet-selftest.sh\t", "\nprod-new/modules/service-dotnet/scripts/tests/service-dotnet-selftestX.sh\t", "service-dotnet-selftest.sh", "row renamed"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nprod-new/modules/service-dotnet/scripts/tests/service-dotnet-selftest.sh\t", "\nprod-new/modules/service-dotnet/scripts/tests/service-dotnet-selftestX.sh\t", "service-dotnet-selftest.sh", "row renamed"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nprod-new/modules/service-php/scripts/tests/service-php-selftest.sh\t", "\nprod-new/modules/service-php/scripts/tests/service-php-selftestX.sh\t", "service-php-selftest.sh", "row renamed"),
]
# service-ruby: the same tables, one removal mutation each
MUT += [
    ("README.md service rows", MR + "/README.md", "\n| Ruby (service) |", "\n| Ruby (svc) |", "Ruby (service)", "remove"),
    ("card end-to-end-and-layering.tools", "prod-architect/cards/end-to-end-and-layering.md", "service-python, service-ruby, service-rust", "service-python, service-rust", "service-ruby", "remove"),
    ("monorepo_check.KINDS", F_MC, '"php", "ruby", "java", "kotlin", "elixir", "scala", "cpp")),', '"php", "java", "kotlin", "elixir", "scala", "cpp")),', "ruby", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"', '"php", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"', "ruby", "remove"),
    ("monorepo-ci.yml language case", F_WF, "|php|ruby|java|kotlin|elixir|scala|cpp|mongodb|", "|php|java|kotlin|elixir|scala|cpp|mongodb|", "ruby", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'ruby'", "if: matrix.language == 'ruby' && false", "ruby", "remove"),
    ("repo-schema.md service row (languages)", MR + "/docs/repo-schema.md", "php, ruby, java, kotlin, elixir, scala, cpp |", "php, java, kotlin, elixir, scala, cpp |", "ruby", "remove"),
    ("monorepo_check.KINDS", F_MC, '"ruby", "java", "kotlin", "elixir", "scala", "cpp")),', '"ruby", "kotlin", "elixir", "scala", "cpp")),', "java", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"', '"ruby", "kotlin", "elixir", "scala", "cpp", "mongodb"', "java", "remove"),
    ("monorepo-ci.yml language case", F_WF, "|ruby|java|kotlin|elixir|scala|cpp|mongodb|", "|ruby|kotlin|elixir|scala|cpp|mongodb|", "java", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'java'", "if: matrix.language == 'java' && false", "java", "remove"),
    ("repo-schema.md service row (languages)", MR + "/docs/repo-schema.md", "ruby, java, kotlin, elixir, scala, cpp |", "ruby, kotlin |", "java", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-java/scripts/service-java-check.sh]=", "[prod-new/modules/service-java/scripts/service-java-checkX.sh]=", "service-java-check.sh", "key renamed"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-java/scripts/tests/service-java-neuter.sh]=", "[prod-new/modules/service-java/scripts/tests/service-java-neuterX.sh]=", "service-java-neuter.sh", "key renamed"),
    ("card end-to-end-and-layering.tools", "prod-architect/cards/end-to-end-and-layering.md", "service-go, service-java, service-kotlin, service-node", "service-go, service-kotlin, service-node", "service-java", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-ruby/scripts/service-ruby-check.sh]=", "[prod-new/modules/service-ruby/scripts/service-ruby-checkX.sh]=", "service-ruby-check.sh", "key renamed"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-ruby/scripts/tests/service-ruby-neuter.sh]=", "[prod-new/modules/service-ruby/scripts/tests/service-ruby-neuterX.sh]=", "service-ruby-neuter.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/service-ruby/scripts/tests/service-ruby-selftest.sh\t", "\nprod-new/modules/service-ruby/scripts/tests/service-ruby-selftestX.sh\t", "service-ruby-selftest.sh", "row renamed"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nprod-new/modules/service-ruby/scripts/tests/service-ruby-selftest.sh\t", "\nprod-new/modules/service-ruby/scripts/tests/service-ruby-selftestX.sh\t", "service-ruby-selftest.sh", "row renamed"),
]
# service-kotlin: the same tables, one removal mutation each
MUT += [
    ("README.md service rows", MR + "/README.md", "\n| Kotlin (service) |", "\n| Kotlin (svc) |", "Kotlin (service)", "remove"),
    ("card end-to-end-and-layering.tools", "prod-architect/cards/end-to-end-and-layering.md", "service-java, service-kotlin, service-node", "service-java, service-node", "service-kotlin", "remove"),
    ("monorepo_check.KINDS", F_MC, '"ruby", "java", "kotlin", "elixir", "scala", "cpp")),', '"ruby", "java", "elixir", "scala", "cpp")),', "kotlin", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb"', '"ruby", "java", "elixir", "scala", "cpp", "mongodb"', "kotlin", "remove"),
    ("monorepo-ci.yml language case", F_WF, "|ruby|java|kotlin|elixir|scala|cpp|mongodb|", "|ruby|java|elixir|scala|cpp|mongodb|", "kotlin", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'kotlin'", "if: matrix.language == 'kotlin' && false", "kotlin", "remove"),
    ("repo-schema.md service row (languages)", MR + "/docs/repo-schema.md", "ruby, java, kotlin, elixir, scala, cpp |", "ruby, java, elixir |", "kotlin", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-kotlin/scripts/service-kotlin-check.sh]=", "[prod-new/modules/service-kotlin/scripts/service-kotlin-checkX.sh]=", "service-kotlin-check.sh", "key renamed"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-kotlin/scripts/tests/service-kotlin-neuter.sh]=", "[prod-new/modules/service-kotlin/scripts/tests/service-kotlin-neuterX.sh]=", "service-kotlin-neuter.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/service-kotlin/scripts/tests/service-kotlin-selftest.sh\t", "\nprod-new/modules/service-kotlin/scripts/tests/service-kotlin-selftestX.sh\t", "service-kotlin-selftest.sh", "row renamed"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nprod-new/modules/service-kotlin/scripts/tests/service-kotlin-selftest.sh\t", "\nprod-new/modules/service-kotlin/scripts/tests/service-kotlin-selftestX.sh\t", "service-kotlin-selftest.sh", "row renamed"),
]
# service-elixir: the same tables, one removal mutation each (elixir is the last service language in every list)
MUT += [
    ("README.md service rows", MR + "/README.md", "\n| Elixir (service) |", "\n| Elixir (svc) |", "Elixir (service)", "remove"),
    ("card end-to-end-and-layering.tools", "prod-architect/cards/end-to-end-and-layering.md", "service-dotnet, service-elixir, service-go", "service-dotnet, service-go", "service-elixir", "remove"),
    ("monorepo_check.KINDS", F_MC, '"java", "kotlin", "elixir", "scala", "cpp")),', '"java", "kotlin", "scala", "cpp")),', "elixir", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"java", "kotlin", "elixir", "scala", "cpp", "mongodb"', '"java", "kotlin", "scala", "cpp", "mongodb"', "elixir", "remove"),
    ("monorepo-ci.yml language case", F_WF, "|java|kotlin|elixir|scala|cpp|mongodb|", "|java|kotlin|scala|cpp|mongodb|", "elixir", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'elixir'", "if: matrix.language == 'elixir' && false", "elixir", "remove"),
    ("repo-schema.md service row (languages)", MR + "/docs/repo-schema.md", "java, kotlin, elixir, scala, cpp |", "java, kotlin, scala |", "elixir", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-elixir/scripts/service-elixir-check.sh]=", "[prod-new/modules/service-elixir/scripts/service-elixir-checkX.sh]=", "service-elixir-check.sh", "key renamed"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-elixir/scripts/tests/service-elixir-neuter.sh]=", "[prod-new/modules/service-elixir/scripts/tests/service-elixir-neuterX.sh]=", "service-elixir-neuter.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/service-elixir/scripts/tests/service-elixir-selftest.sh\t", "\nprod-new/modules/service-elixir/scripts/tests/service-elixir-selftestX.sh\t", "service-elixir-selftest.sh", "row renamed"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nprod-new/modules/service-elixir/scripts/tests/service-elixir-selftest.sh\t", "\nprod-new/modules/service-elixir/scripts/tests/service-elixir-selftestX.sh\t", "service-elixir-selftest.sh", "row renamed"),
]
# service-scala: the same tables, one removal mutation each (scala sits before cpp in every list)
MUT += [
    ("README.md service rows", MR + "/README.md", "\n| Scala (service) |", "\n| Scala (svc) |", "Scala (service)", "remove"),
    ("card end-to-end-and-layering.tools", "prod-architect/cards/end-to-end-and-layering.md", "service-ruby, service-rust, service-scala", "service-ruby, service-rust", "service-scala", "remove"),
    ("monorepo_check.KINDS", F_MC, '"java", "kotlin", "elixir", "scala", "cpp")),', '"java", "kotlin", "elixir", "cpp")),', "scala", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"kotlin", "elixir", "scala", "cpp", "mongodb"', '"kotlin", "elixir", "cpp", "mongodb"', "scala", "remove"),
    ("monorepo-ci.yml language case", F_WF, "|kotlin|elixir|scala|cpp|mongodb|", "|kotlin|elixir|cpp|mongodb|", "scala", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'scala'", "if: matrix.language == 'scala' && false", "scala", "remove"),
    ("repo-schema.md service row (languages)", MR + "/docs/repo-schema.md", "kotlin, elixir, scala, cpp |", "kotlin, elixir, cpp |", "scala", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-scala/scripts/service-scala-check.sh]=", "[prod-new/modules/service-scala/scripts/service-scala-checkX.sh]=", "service-scala-check.sh", "key renamed"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-scala/scripts/tests/service-scala-neuter.sh]=", "[prod-new/modules/service-scala/scripts/tests/service-scala-neuterX.sh]=", "service-scala-neuter.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/service-scala/scripts/tests/service-scala-selftest.sh\t", "\nprod-new/modules/service-scala/scripts/tests/service-scala-selftestX.sh\t", "service-scala-selftest.sh", "row renamed"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nprod-new/modules/service-scala/scripts/tests/service-scala-selftest.sh\t", "\nprod-new/modules/service-scala/scripts/tests/service-scala-selftestX.sh\t", "service-scala-selftest.sh", "row renamed"),
]
# service-cpp: the same tables, one removal mutation each (cpp is the last service language in every list)
MUT += [
    ("README.md service rows", MR + "/README.md", "\n| C++ (service) |", "\n| C++ (svc) |", "C++ (service)", "remove"),
    ("card end-to-end-and-layering.tools", "prod-architect/cards/end-to-end-and-layering.md", "tools: service-cpp, ", "tools: ", "service-cpp", "remove"),
    ("monorepo_check.KINDS", F_MC, '"elixir", "scala", "cpp")),', '"elixir", "scala")),', "cpp", "remove"),
    ("monorepo-ci-matrix.VERIFY_RUNS_CHECK_FAST", F_MX, '"scala", "cpp", "mongodb"', '"scala", "mongodb"', "cpp", "remove"),
    ("monorepo-ci.yml language case", F_WF, "|scala|cpp|mongodb|", "|scala|mongodb|", "cpp", "remove"),
    ("monorepo-ci.yml toolchain steps", F_WF, "if: matrix.language == 'cpp'", "if: matrix.language == 'cpp' && false", "cpp", "remove"),
    ("repo-schema.md service row (languages)", MR + "/docs/repo-schema.md", "scala, cpp |", "scala |", "cpp", "remove"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-cpp/scripts/service-cpp-check.sh]=", "[prod-new/modules/service-cpp/scripts/service-cpp-checkX.sh]=", "service-cpp-check.sh", "key renamed"),
    ("probe-wiring.EXCEPT", "_shared/probes/probe-wiring.sh", "[prod-new/modules/service-cpp/scripts/tests/service-cpp-neuter.sh]=", "[prod-new/modules/service-cpp/scripts/tests/service-cpp-neuterX.sh]=", "service-cpp-neuter.sh", "key renamed"),
    ("suite-inputs.tsv", "benchmarks/suite-inputs.tsv", "\nprod-new/modules/service-cpp/scripts/tests/service-cpp-selftest.sh\t", "\nprod-new/modules/service-cpp/scripts/tests/service-cpp-selftestX.sh\t", "service-cpp-selftest.sh", "row renamed"),
    ("selftest-weights.tsv", "benchmarks/selftest-weights.tsv", "\nprod-new/modules/service-cpp/scripts/tests/service-cpp-selftest.sh\t", "\nprod-new/modules/service-cpp/scripts/tests/service-cpp-selftestX.sh\t", "service-cpp-selftest.sh", "row renamed"),
]
for i, (label, rel, old, new, entry, how) in enumerate(MUT):
    # a row with SEVERAL edits (a Makefile reaching a script indirectly AND the lane list changed): `rel` is a list of (file, old, new) triples
    edits = rel if isinstance(rel, list) else [(rel, old, new)]
    case = "mutation %s %s: %s" % (label, how, entry)
    # an edit whose `old` is None CREATES the file (an included makefile, a sourced script)
    srcs = [None if o is None else open(os.path.join(ROOT, f)).read() for f, o, _ in edits]
    if any(o is not None and src.count(o) != 1 for src, (_, o, _) in zip(srcs, edits)):
        print("FAIL %s -- the edit did not apply exactly once (%s); a mutation that did not apply is a failure" % (case, [None if src is None else src.count(o) for src, (_, o, _) in zip(srcs, edits)]))
        badn += 1
        continue
    ov = os.path.join(TMP, "m%d" % i)
    for src, (f, o, n) in zip(srcs, edits):
        os.makedirs(os.path.join(ov, os.path.dirname(f)), exist_ok=True)
        open(os.path.join(ov, f), "w").write(n if o is None else src.replace(o, n))
    r = run(ov)
    hit = [f for f in r["fail"] if f.startswith(label + ":") and entry in f]
    if hit:
        okn += 1
        print("ok   %s -> RED: %s" % (case, hit[0]))
    else:
        badn += 1
        print("FAIL %s -- went GREEN or unnamed (fails: %s)" % (case, r["fail"][:2]))
# a stray module directory without module.json
ov = os.path.join(TMP, "stray"); os.makedirs(os.path.join(ov, "prod-new/modules/zz-stray"))
hit = [f for f in run(ov)["fail"] if f.startswith("discovery:") and "zz-stray" in f]
if hit:
    okn += 1; print("ok   mutation discovery stray dir -> RED: %s" % hit[0][:120])
else:
    badn += 1; print("FAIL mutation discovery stray dir went GREEN")
# the "module without alerts" rule is witnessed by the MUT entry that removes db-dynamodb from the module-rules loop (db-dynamodb has no exemption any more)
for ln in open(LEAK).read().splitlines():   # the scratch-leak cases the shell ran before this process started
    if ln.startswith("ok   "):
        okn += 1
    else:
        badn += 1
    print(ln)
print("%d ok, %d failed" % (okn, badn))
sys.exit(1 if badn else 0)
PY
pid=$!
wait "$pid"; rc=$?
pid=""
exit "$rc"
