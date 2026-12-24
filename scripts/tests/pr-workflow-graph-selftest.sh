#!/usr/bin/env bash
# pr-workflow-graph-selftest.sh -- the job graph of .github/workflows/pr.yaml is wired fail-closed:
#   * `gates` (the required check) needs exactly selftests, eval, fast, attest, suite-inputs, module-rules, runs on !cancelled() and its
#     "every needed job succeeded" step names exactly that set;
#   * `attest` needs exactly selftests, fast, with the same kind of check naming exactly that set;
#   * `eval` is a matrix whose legs are exactly the Makefile's EVAL_PARTS plus the `lint<I>` shard legs (EVAL_LINT_N) plus `extras` (a part left out of the matrix is never run);
#   * `selftests` restores a content-keyed Go build cache and only a push to master saves it (S28);
#   * `fast` runs `make check-fast` and uploads its lines as `fast-lines`; `attest` downloads them and runs
#     `make evidence`; check-fast is not run twice.
# Every property is also shown RED on a mutant of the real file (a control copy, mutated by nothing, must be GREEN first).
# provenance: candidate; ttl: 2027-03-31; pinning: true
# Hermetic: reads the repo's pr.yaml, writes nothing. One python process.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
exec python3 -I -B - "$root/.github/workflows/pr.yaml" <<'PY'
import re, sys
try:
    import yaml
except ImportError:
    print("pr-workflow-graph-selftest: PyYAML missing"); sys.exit(2)

src = open(sys.argv[1]).read()
_mk = re.search(r"^EVAL_PARTS := (.*)$", open(sys.argv[1].rsplit("/.github/", 1)[0] + "/Makefile").read(), re.M)
EVAL_PARTS = _mk.group(1).split() if _mk else []
if not EVAL_PARTS:
    print("pr-workflow-graph-selftest: Makefile has no EVAL_PARTS"); sys.exit(2)
_ml = re.search(r"^EVAL_LINT_N := (\d+)$", open(sys.argv[1].rsplit("/.github/", 1)[0] + "/Makefile").read(), re.M)
if not _ml:
    print("pr-workflow-graph-selftest: Makefile has no EVAL_LINT_N"); sys.exit(2)
EVAL_LINT_LEGS = ["lint%d" % i for i in range(int(_ml.group(1)))]   # one leg per lint shard (lint.sh --shard I/N)
_mb = re.search(r"^EVAL_LIB_N := (\d+)$", open(sys.argv[1].rsplit("/.github/", 1)[0] + "/Makefile").read(), re.M)
if not _mb:
    print("pr-workflow-graph-selftest: Makefile has no EVAL_LIB_N"); sys.exit(2)
EVAL_LIB_LEGS = ["lib%d" % i for i in range(int(_mb.group(1)))]   # one leg per corpus-helper-selftest shard (libtests.sh --shard I/N)
EVAL_LEGS = EVAL_PARTS + EVAL_LINT_LEGS + EVAL_LIB_LEGS + ["extras"]

def trace_step(jobs):
    return [x for x in ((jobs.get("suite-inputs") or {}).get("steps") or []) if "suite-inputs-ci.sh" in str(x.get("run", ""))]

def run_trace_step(text, base_ref):
    """EXECUTE the suite-inputs job's trace step from the workflow text in a throwaway repo; returns (rc, output)."""
    import os, subprocess, tempfile, shutil
    root = sys.argv[1].rsplit("/.github/", 1)[0]
    st = trace_step(yaml.safe_load(text).get("jobs", {}))
    if len(st) != 1:
        return (99, "no single trace step")
    run = st[0]["run"]
    # the expressions live in the step's env: (never in run:); bind each env entry the way the runner would, from the matching literal
    _sub = {"${{ github.event_name }}": "pull_request", "${{ github.base_ref }}": base_ref, "${{ matrix.shard }}": "0"}
    step_env = {k: _sub.get(str(v), str(v)) for k, v in (st[0].get("env") or {}).items()}
    d = tempfile.mkdtemp(prefix="prwg.")
    env = dict(os.environ, GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1", GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
    def sh(cmd, cwd=d + "/w", e=env):
        return subprocess.run(cmd, shell=True, cwd=cwd, env=e, stdin=subprocess.DEVNULL, capture_output=True, text=True)
    try:
        sh("git init -q --bare -b main o.git", d)
        sh("git init -q -b main w", d)
        m = "prod-new/modules/m1/scripts/tests"
        os.makedirs(d + "/w/scripts"); os.makedirs(d + "/w/benchmarks"); os.makedirs(d + "/w/data"); os.makedirs(d + "/w/" + m)
        for f in ("suite-inputs-ci.sh", "suite-inputs-check.sh"):
            shutil.copy(root + "/scripts/" + f, d + "/w/scripts/" + f)
        open(d + "/w/data/in.txt", "w").write("one\n")
        open(d + "/w/" + m + "/a-selftest.sh", "w").write("#!/usr/bin/env bash\nexit 0\n")
        open(d + "/w/benchmarks/suite-inputs.tsv", "w").write("%s/a-selftest.sh\t%s/a-selftest.sh\tdata/in.txt\n" % (m, m))
        sh("git add -A && git commit -qm base && git remote add origin ../o.git && git push -q origin main")
        sh("git checkout -q --orphan other && git commit -q --allow-empty -m unrelated && git push -q origin other && git checkout -q main")
        r = sh("bash -e -c '%s'" % run.replace("'", "'\\''"), e=dict(env, **step_env))
        return (r.returncode, r.stdout + r.stderr)
    finally:
        shutil.rmtree(d, ignore_errors=True)

def run_argv_step(text, event, base_ref):
    """EXECUTE the suite-inputs trace step with a RECORDING stand-in for scripts/suite-inputs-ci.sh in a throwaway repo; returns (rc, the
    argv the step passed, one per line). The pin is on the exact argument list: an extra `--list`, a `--base` on a master push, a lost
    `--tracer` or a lost `--all` changes it."""
    import os, subprocess, tempfile, shutil
    st = trace_step(yaml.safe_load(text).get("jobs", {}))
    if len(st) != 1:
        return (99, "no single trace step")
    run = st[0]["run"]
    _sub = {"${{ github.event_name }}": event, "${{ github.base_ref }}": base_ref, "${{ matrix.shard }}": "2"}
    step_env = {k: _sub.get(str(v), str(v)) for k, v in (st[0].get("env") or {}).items()}
    d = tempfile.mkdtemp(prefix="prwa.")
    env = dict(os.environ, GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1", GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
    def sh(cmd, cwd=d + "/w", e=env):
        return subprocess.run(cmd, shell=True, cwd=cwd, env=e, stdin=subprocess.DEVNULL, capture_output=True, text=True)
    try:
        sh("git init -q --bare -b main o.git", d)
        sh("git init -q -b main w", d)
        os.makedirs(d + "/w/scripts")
        open(d + "/w/scripts/suite-inputs-ci.sh", "w").write('#!/usr/bin/env bash\nprintf "%s\\n" "$@" > "' + d + '/argv.txt"\n')
        sh("git add -A && git commit -qm base && git remote add origin ../o.git && git push -q origin main")
        r = sh("bash -e -c '%s'" % run.replace("'", "'\\''"), e=dict(env, **step_env))
        got = open(d + "/argv.txt").read() if os.path.exists(d + "/argv.txt") else "(the stand-in was never called)"
        return (r.returncode, got)
    finally:
        shutil.rmtree(d, ignore_errors=True)

def argv_problems(text):
    p = []
    for ev, base, want in (("pull_request", "main", "--tracer\nscripts/suite-inputs-check.sh\n--base\norigin/main\n--shard\n2/8\n"),
                           ("push", "main", "--tracer\nscripts/suite-inputs-check.sh\n--all\n--shard\n2/8\n")):
        rc, got = run_argv_step(text, ev, base)
        if rc != 0 or got != want:
            p.append("suite-inputs: the tracer call on a %s must be exactly %r, was %r (rc %s)" % (ev, want.split(), got.split(), rc))
    return p

def run_filter_step(text, event, change, base, job="module-rules", step_id="rules-changed"):
    """EXECUTE a job's path-filter step (module-rules: rules-changed, db: changed) from the workflow text in a throwaway repo; returns (rc, GITHUB_OUTPUT text).
    change: a repo-relative path committed after the base commit (None: no change); base: 'real' or 'bad' (an unresolvable sha)."""
    import os, subprocess, tempfile, shutil
    st = [x for x in (yaml.safe_load(text).get("jobs", {}).get(job) or {}).get("steps") or [] if x.get("id") == step_id]
    if len(st) != 1:
        return (99, "no single path-filter step")
    d = tempfile.mkdtemp(prefix="prwf.")
    env = dict(os.environ, GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1", GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
    def sh(cmd, e=env):
        return subprocess.run(cmd, shell=True, cwd=d, env=e, stdin=subprocess.DEVNULL, capture_output=True, text=True)
    try:
        sh("git init -q -b main . && echo base > README && git add -A && git commit -qm base")
        sha = sh("git rev-parse HEAD").stdout.strip()
        if change:
            sh("mkdir -p %s && echo x > %s && git add -A && git commit -qm change" % (os.path.dirname(change) or ".", change))
        e = dict(env, GITHUB_OUTPUT=d + "/out.txt", EVENT=event, BASE=sha if base == "real" else "0" * 39 + "1")
        open(d + "/out.txt", "w").close()
        r = sh("bash -e -c '%s'" % st[0]["run"].replace("'", "'\\''"), e)
        return (r.returncode, open(d + "/out.txt").read() + r.stdout + r.stderr)
    finally:
        shutil.rmtree(d, ignore_errors=True)

def filter_problems(text):
    p = []
    ran = lambda rc, o: rc == 0 and "run=true" in o and "run=false" not in o
    skipped = lambda rc, o: rc == 0 and "run=false" in o and "run=true" not in o
    failed = lambda rc, o: rc != 0 and "run=false" not in o and "run=true" not in o
    # (job, step id, label, [(case, event, changed path, base, predicate, wanted)])
    jobs_cases = [
        ("module-rules", "rules-changed", "module-rules path filter", [
            ("a change under a module's observability dir", "pull_request", "prod-new/modules/m/u/observability/alerts/a.rules.yml", "real", ran, "run=true"),
            ("a change to a module's image.lock", "pull_request", "prod-new/modules/m/u/image.lock", "real", ran, "run=true"),
            ("an unrelated change", "pull_request", "docs/unrelated.md", "real", skipped, "run=false"),
            ("an unresolvable base", "pull_request", "docs/unrelated.md", "bad", failed, "a non-zero exit and no output"),
            ("a push event", "push", None, "bad", ran, "run=true"),
        ]),
        ("db", "changed", "db path filter", [
            ("a change under the database module", "pull_request", "prod-new/modules/db-postgres/db/compose.yml", "real", ran, "run=true"),
            ("a change to the Makefile", "pull_request", "Makefile", "real", ran, "run=true"),
            ("an unrelated change", "pull_request", "docs/unrelated.md", "real", skipped, "run=false"),
            ("an unresolvable base", "pull_request", "docs/unrelated.md", "bad", failed, "a non-zero exit and no output"),
            ("a push event", "push", None, "bad", ran, "run=true"),
        ]),
    ]
    for job, sid, label, cases in jobs_cases:
        for name, ev, ch, b, ok_, want in cases:
            rc, o = run_filter_step(text, ev, ch, b, job, sid)
            if not ok_(rc, o):
                p.append("%s: %s must give %s (rc %s: %s)" % (label, name, want, rc, o.strip()[-120:]))
    return p

def si_problems(jobs, text, execute):
    p = []
    job = jobs.get("suite-inputs")
    if job is None:
        return ["suite-inputs: job missing"]
    if "if" in job:
        p.append("suite-inputs: the job must not carry an `if` (a skipped required job is a pass in disguise)")
    if any(x.get("continue-on-error") for x in (job.get("steps") or [])) or job.get("continue-on-error"):
        p.append("suite-inputs: no step or job may be continue-on-error")
    st = trace_step(jobs)
    if len(st) != 1:
        return p + ["suite-inputs: needs exactly one step that runs scripts/suite-inputs-ci.sh"]
    r = str(st[0].get("run", ""))
    if "if" in st[0]:
        p.append("suite-inputs: the trace step must not carry an `if`")
    if "exec bash scripts/suite-inputs-ci.sh" not in r or "mapfile" in r or "< <(" in r or "|| true" in r or "| " in r:
        p.append("suite-inputs: the trace step must `exec bash scripts/suite-inputs-ci.sh` (no pipe, no process substitution: the exit status must be the script's)")
    _m = ((job.get("strategy") or {}).get("matrix") or {}).get("shard")
    _n = re.search(r'--shard "\$SHARD/(\d+)"', r)
    if not _n or _m != list(range(int(_n.group(1)))):
        p.append("suite-inputs: the matrix shard list must be exactly 0..N-1 for the N of `--shard I/N` in the trace step (is %r, N %r)" % (_m, _n and _n.group(1)))
    _want_env = {"EVENT_NAME": "${{ github.event_name }}", "BASE_REF": "${{ github.base_ref }}", "SHARD": "${{ matrix.shard }}"}
    if {k: str(v) for k, v in (st[0].get("env") or {}).items()} != _want_env:
        p.append("suite-inputs: the trace step's env must be exactly %r (the expressions live in env:, never in run:)" % _want_env)
    if (job.get("strategy") or {}).get("fail-fast") is not False:
        p.append("suite-inputs: the shards must not be fail-fast (a red shard must not hide another shard's finding)")
    if not any("strace" in str(x.get("run", "")) for x in (job.get("steps") or [])):
        p.append("suite-inputs: no step installs strace")
    if execute:
        rc, out = run_trace_step(text, "other")
        if rc == 0:
            p.append("suite-inputs: the step passed with a base that shares no history with HEAD (rc 0): it must fail (%s)" % out[-120:].strip())
        rc, out = run_trace_step(text, "main")
        if rc != 0 or "nothing to trace" not in out:
            p.append("suite-inputs: with a valid base and nothing changed the step must exit 0 and say `nothing to trace` (rc %s: %s)" % (rc, out[-160:].strip()))
    return p

def dispatch_problems(wf, jobs, text):
    """The workflow_dispatch path (p323): a run on ONE sha, own concurrency group, refused unless 40-hex and an ancestor of master, read-only."""
    p = []
    on = wf.get(True, wf.get("on")) or {}
    inp = (((on.get("workflow_dispatch") or {}).get("inputs") or {}).get("sha")) if isinstance(on, dict) else None
    if not (isinstance(inp, dict) and inp.get("required") is True and inp.get("type") == "string"):
        p.append("on.workflow_dispatch must take a required string input `sha`")
    grp = str((wf.get("concurrency") or {}).get("group"))
    if "workflow_dispatch" not in grp or "bisect-{0}" not in grp or "inputs.sha" not in grp:
        p.append("concurrency.group must be its own `bisect-<sha>` group for a dispatched run, is %r" % grp)
    if "github.event_name == 'pull_request'" not in str((wf.get("concurrency") or {}).get("cancel-in-progress")):
        p.append("concurrency.cancel-in-progress must stay pull-request only (a dispatched run never cancels)")
    if wf.get("permissions") != {"contents": "read"}:
        p.append("the workflow-level permissions stay exactly {contents: read}, is %r" % (wf.get("permissions"),))
    g = jobs.get("guard")
    if not isinstance(g, dict):
        return p + ["job guard missing"]
    if g.get("permissions") != {"contents": "read"}:
        p.append("guard: permissions are exactly {contents: read} (no write token), is %r" % (g.get("permissions"),))
    if g.get("continue-on-error") or g.get("if"):
        p.append("guard: no if / continue-on-error on the job (it must always run and fail closed)")
    st = [x for x in (g.get("steps") or []) if "compare/$SHA...master" in str(x.get("run", ""))]
    if len(st) != 1:
        return p + ["guard: needs exactly one step comparing $SHA with master"]
    st = st[0]
    r = str(st.get("run", ""))
    if str(st.get("if", "")) != "github.event_name == 'workflow_dispatch'" or st.get("continue-on-error"):
        p.append("guard: the validate step runs exactly on workflow_dispatch and is not continue-on-error")
    if (st.get("env") or {}).get("SHA") != "${{ inputs.sha }}":
        p.append("guard: the sha reaches the step through env SHA: ${{ inputs.sha }}")
    if "^[0-9a-f]{40}$" not in r:
        p.append("guard: the sha must be matched against ^[0-9a-f]{40}$")
    if "ahead|identical)" not in r or "exit 1" not in r or "|| true" in r:
        p.append("guard: only ahead|identical (an ancestor of master) passes, every other status exits 1")
    if "inputs.sha" in r or "${{" in r:
        p.append("guard: no ${{ }} expression inside run:")
    for j in ("selftests", "fast", "mutation-plan"):
        n = (jobs.get(j) or {}).get("needs", [])
        if "guard" not in ([n] if isinstance(n, str) else n):
            p.append("%s must need guard (a refused sha runs nothing)" % j)
    # `db` cannot need guard (db-ci-wired.sh), so it validates a dispatched sha itself, in a step BEFORE its checkout
    dsteps = (jobs.get("db") or {}).get("steps") or []
    ci = [i for i, x in enumerate(dsteps) if str(x.get("uses", "")).startswith("actions/checkout@")]
    vs = [x for i, x in enumerate(dsteps) if ci and i < ci[0] and "--is-ancestor" in str(x.get("run", ""))]
    if len(vs) != 1:
        p.append("db: needs exactly one validation step (ancestor of master) before its checkout")
    else:
        v, vr = vs[0], str(vs[0].get("run", ""))
        if str(v.get("if", "")) != "github.event_name == 'workflow_dispatch'" or v.get("continue-on-error"):
            p.append("db: the validate step runs exactly on workflow_dispatch and is not continue-on-error")
        if (v.get("env") or {}).get("SHA") != "${{ inputs.sha }}":
            p.append("db: the sha reaches the validate step through env SHA: ${{ inputs.sha }}")
        if "^[0-9a-f]{40}$" not in vr:
            p.append("db: the sha must be matched against ^[0-9a-f]{40}$")
        if "refs/remotes/origin/master" not in vr or "|| true" in vr or vr.count("exit 1") < 3:
            p.append("db: the ancestor check must be against origin/master and every failure exits 1")
        if "${{" in vr:
            p.append("db: no ${{ }} expression inside run:")
    want_ref = "${{ github.event_name == 'workflow_dispatch' && inputs.sha || '' }}"
    for jn, jb in jobs.items():
        for sx in (jb.get("steps") or []):
            if str(sx.get("uses", "")).startswith("actions/checkout@") and (sx.get("with") or {}).get("ref") != want_ref:
                p.append("%s: a checkout without ref: %s (a dispatched run would test the wrong commit)" % (jn, want_ref))
    return p

def problems(text, execute=False):
    p = []
    try:
        wf = yaml.safe_load(text)
    except Exception as e:
        return ["unparseable: %s" % e]
    jobs = wf.get("jobs", {})
    p += si_problems(jobs, text, execute)
    if execute and isinstance(jobs.get("module-rules"), dict) and isinstance(jobs.get("db"), dict):
        p += filter_problems(text)
    if execute:
        p += argv_problems(text)
    # STRICT: no job's run: carries a ${{ }} expression at all (workflow-permissions-fitness.sh --strict-run-exprs says the same on the text)
    for _j, _job in jobs.items():
        for _s in (_job.get("steps") or []):
            if "${{" in str(_s.get("run", "")):
                p.append("%s: step %r has a ${{ }} expression inside run: -- bind it in env: and use \"$VAR\"" % (_j, _s.get("name")))
    p += dispatch_problems(wf, jobs, text)
    for j in ("selftests", "eval", "fast", "attest", "gates"):
        if j not in jobs:
            p.append("job %s missing" % j)
    if p:
        return p
    def needs(j):
        n = jobs[j].get("needs", [])
        return set([n] if isinstance(n, str) else n)
    def literal(j):
        for s in jobs[j]["steps"]:
            if s.get("name", "").startswith("every needed job succeeded"):
                m = re.search(r"set\(needs\) != \{([^}]*)\}", s.get("run", ""))
                return set(re.findall(r'"([^"]+)"', m.group(1))) if m else None
        return None
    def runs(j):
        return "\n".join(s.get("run", "") for s in jobs[j]["steps"])
    def uses(j):
        return [(s.get("uses", ""), s.get("with", {})) for s in jobs[j]["steps"]]
    want = {"gates": {"selftests", "eval", "fast", "attest", "suite-inputs", "module-rules", "mutation-modes"}, "attest": {"selftests", "fast"}}
    for j, w in want.items():
        if needs(j) != w:
            p.append("%s.needs is %s, want %s" % (j, sorted(needs(j)), sorted(w)))
        if literal(j) != w:
            p.append("%s: the success check names %s, want %s" % (j, sorted(literal(j) or []), sorted(w)))
        if str(jobs[j].get("if", "")) != "${{ !cancelled() }}":
            p.append("%s: if must be exactly ${{ !cancelled() }}, is %r" % (j, jobs[j].get("if")))
    if "name" in jobs["gates"]:
        p.append("gates must keep the default job name (the required check keys on it)")
    # mutation-modes (p174): its matrix is GENERATED by job mutation-plan (only the legs whose suite inputs changed, one sentinel leg otherwise); a plan
    # that is skipped, optional or unwired would turn ~100 legs into none, so the pair is pinned: needs, outputs, the step, no `if`, no continue-on-error
    _mp, _mm = jobs.get("mutation-plan"), jobs.get("mutation-modes")
    if not _mp or not _mm:
        p.append("mutation-plan and mutation-modes must both exist")
    else:
        if needs("mutation-modes") != {"mutation-plan"}:
            p.append("mutation-modes.needs is %s, want ['mutation-plan']" % sorted(needs("mutation-modes")))
        for _n, _jb in (("mutation-plan", _mp), ("mutation-modes", _mm)):
            if "if" in _jb:
                p.append("%s: the job must not carry an `if` (a skipped job is a failure to `gates`, an optional one a hole)" % _n)
            if "continue-on-error" in _jb or any("continue-on-error" in x for x in _jb.get("steps") or []):
                p.append("%s: no step or job may be continue-on-error" % _n)
        if (_mp.get("outputs") or {}).get("matrix") != "${{ steps.plan.outputs.matrix }}":
            p.append("mutation-plan: outputs.matrix must be ${{ steps.plan.outputs.matrix }}, is %r" % (_mp.get("outputs") or {}).get("matrix"))
        _ps = [x for x in _mp.get("steps") or [] if x.get("id") == "plan"]
        if len(_ps) != 1 or str(_ps[0].get("run", "")).strip() != 'bash scripts/ci-mutation-shard.sh --matrix | tee -a "$GITHUB_OUTPUT"':
            p.append("mutation-plan: needs exactly one step id `plan` running `bash scripts/ci-mutation-shard.sh --matrix | tee -a \"$GITHUB_OUTPUT\"`")
        if ((_mm.get("strategy") or {}).get("matrix") or {}).get("include") != "${{ fromJSON(needs.mutation-plan.outputs.matrix).include }}":
            p.append("mutation-modes: the matrix include must be fromJSON(needs.mutation-plan.outputs.matrix).include, is %r" % (((_mm.get("strategy") or {}).get("matrix") or {}).get("include"),))
    # the eval job is a matrix over the harness's parts (S24): exactly the Makefile's EVAL_PARTS plus `extras`, each run by `make eval-leg`
    legs = ((jobs["eval"].get("strategy") or {}).get("matrix") or {}).get("leg")
    if not isinstance(legs, list) or sorted(legs) != sorted(EVAL_LEGS) or len(set(legs)) != len(legs):
        p.append("eval: matrix.leg is %r, want exactly the Makefile EVAL_PARTS %s + one lint<I> leg per EVAL_LINT_N shard %s + one lib<I> leg per EVAL_LIB_N shard %s + extras" % (legs, EVAL_PARTS, EVAL_LINT_LEGS, EVAL_LIB_LEGS))
    _ev = [x for x in (jobs["eval"].get("steps") or []) if "make eval-leg" in str(x.get("run", ""))]
    if len(_ev) != 1 or 'make eval-leg LEG="$LEG"' not in str(_ev[0].get("run", "")) or str((_ev[0].get("env") or {}).get("LEG")) != "${{ matrix.leg }}":
        p.append("eval: the step must run `make eval-leg LEG=\"$LEG\"` with env LEG: ${{ matrix.leg }} (no expression inside run:)")
    if "make check-fast" not in runs("fast"):
        p.append("fast does not run make check-fast")
    # the db job is a two-leg matrix (plain, timescale), fail-fast off, whose leg reaches make through DB_VARIANT
    _dbs = jobs["db"].get("strategy") or {}
    if (_dbs.get("matrix") or {}).get("variant") != ["plain", "timescale"] or _dbs.get("fail-fast") is not False:
        p.append("db: strategy must be fail-fast false over exactly the variants plain and timescale, got %r" % (_dbs,))
    if (jobs["db"].get("env") or {}).get("DB_VARIANT") != "${{ matrix.variant }}":
        p.append("db: env DB_VARIANT must be ${{ matrix.variant }}")
    # the module-rules job runs the REAL promtool on every module's rules (scripts/module-rules-test.sh): present, never skipped by an
    # `if`, never continue-on-error, its run step gated only by the path-filter step's output and ending in the script's own exit status
    _mr = jobs.get("module-rules")
    if not isinstance(_mr, dict):
        p.append("module-rules: job missing")
    else:
        if "if" in _mr:
            p.append("module-rules: the job must not carry an `if` (a skipped required job is a pass in disguise)")
        if "continue-on-error" in _mr or any("continue-on-error" in x for x in _mr.get("steps") or []):
            p.append("module-rules: no step or job may be continue-on-error")
        _mrs = [x for x in _mr.get("steps") or [] if "scripts/module-rules-test.sh" in str(x.get("run", ""))]
        _filt = [x for x in _mr.get("steps") or [] if x.get("id") == "rules-changed"]
        if len(_mrs) != 1:
            p.append("module-rules: needs exactly one step that runs scripts/module-rules-test.sh")
        else:
            if str(_mrs[0].get("run", "")).strip() != "bash scripts/module-rules-test.sh":
                p.append("module-rules: the run step must be exactly `bash scripts/module-rules-test.sh` (no pipe, no `|| true`), is %r" % _mrs[0].get("run"))
            if str(_mrs[0].get("if", "")).strip() != "steps.rules-changed.outputs.run == 'true'":
                p.append("module-rules: the run step `if` must be exactly the path filter's output, is %r" % _mrs[0].get("if"))
        if len(_filt) != 1 or "scripts/module-rules-test" not in str(_filt[0].get("run", "")) or "prod-new/modules/.*/observability/" not in str(_filt[0].get("run", "")):
            p.append("module-rules: the path-filter step (id rules-changed) must name the rules directories and the script")
        elif 'EVENT" != "pull_request"' not in str(_filt[0].get("run", "")):
            p.append("module-rules: the path-filter step must run everything on a push (event != pull_request)")
        if any("shell" in x for x in _mr.get("steps") or []) or "defaults" in _mr or "defaults" in wf:
            p.append("module-rules: no step may set a custom `shell:` and no `defaults:` may exist (the default `bash -e` must run the steps)")
    # the shard count: matrix.shard is exactly 0..N-1 and `selftests` and `attest` carry the same EVIDENCE_SHARDS = N
    _sh = ((jobs["selftests"].get("strategy") or {}).get("matrix") or {}).get("shard")
    _ns = [str((jobs[j].get("env") or {}).get("EVIDENCE_SHARDS")) for j in ("selftests", "attest")]
    if not isinstance(_sh, list) or _sh != list(range(len(_sh))) or _ns != [str(len(_sh))] * 2:
        p.append("selftests: matrix.shard %r and EVIDENCE_SHARDS %r (selftests, attest) do not agree" % (_sh, _ns))
    if "make check-fast" in runs("attest") or "make check-fast" in runs("gates"):
        p.append("check-fast would run twice")
    if "make check-fast" not in runs("scaffold"):
        p.append("scaffold lost its own `make check-fast`")
    if "make coverage" not in runs("scaffold"):
        p.append("scaffold lost its own `make coverage` (a per-package floor breach in the generated service would pass CI)")
    if str(jobs["attest"].get("env", {}).get("EVIDENCE_PRE_MAIN_FROM_LINES")) != "1":
        p.append("attest lacks EVIDENCE_PRE_MAIN_FROM_LINES=1 (a missing check-fast line would be re-executed there)")
    if not any(u.startswith("actions/upload-artifact") and w.get("name") == "fast-lines" and w.get("include-hidden-files") is True
               for u, w in uses("fast")):
        p.append("fast does not upload fast-lines with include-hidden-files: true (.evidence is a hidden dir)")
    if not any(u.startswith("actions/download-artifact") and w.get("name") == "fast-lines" for u, w in uses("attest")):
        p.append("attest does not download fast-lines")
    if "make evidence" not in runs("attest"):
        p.append("attest does not run make evidence")
    if '/fast/results.tsv"' not in runs("attest"):
        p.append("attest does not merge the fast lines")
    if "report-unstable" not in runs("attest"):
        p.append("attest does not name the suites that dirtied the checkout (run-once.sh report-unstable)")
    tb = [x for x in jobs["attest"]["steps"] if "time-budget-check.py" in str(x.get("run", ""))]
    if len(tb) != 1 or "--results .evidence/results.tsv" not in tb[0]["run"] or "--run \"$EVIDENCE_RUN_ID\"" not in tb[0]["run"]:
        p.append("attest does not run scripts/time-budget-check.py over the merged results of THIS run (--results .evidence/results.tsv --run $EVIDENCE_RUN_ID)")
    elif "continue-on-error" in tb[0]:
        p.append("attest time budget step is continue-on-error (it could never fail)")
    # EVERY artifact upload (public repo) is preceded, in its job, by a scan step (scripts/artifact-secret-scan.sh) that runs on
    # every path the upload can run on: `if: always()`, optionally narrowed ONLY by the job's own checkout having succeeded
    # (no checkout = no scripts/ = exit 127, run 49404304272); with no such conjunct no run step may precede the checkout. The
    # upload requires that scan's success, so a skipped or failed scan never publishes.
    for _j, _job in jobs.items():
        _st = _job.get("steps") or []
        for _i, _s in enumerate(_st):
            if not str(_s.get("uses", "")).startswith("actions/upload-artifact"):
                continue
            _w = "%s: upload step %r" % (_j, _s.get("name"))
            _c = [x for x in _st[:_i] if "artifact-secret-scan.sh" in str(x.get("run", "")) and x.get("id")]
            if not _c:
                p.append(_w + " is not preceded by an artifact-secret-scan.sh step with an id")
                continue
            _sc = _c[-1]
            _ck = [x for x in _st[:_i] if str(x.get("uses", "")).startswith("actions/checkout@")]
            if "continue-on-error" in _sc:
                p.append(_w + ": its scan step is continue-on-error")
            if "steps.%s.outcome == 'success'" % _sc["id"] not in str(_s.get("if", "")) or "always()" not in str(_s.get("if", "")):
                p.append(_w + " does not require always() and its scan's outcome == 'success'")
            _m = re.fullmatch(r"always\(\)(?: && steps\.([\w-]+)\.outcome == 'success')?", str(_sc.get("if", "")).strip())
            if not _m:
                p.append(_w + ": its scan step's if must be always() (plus at most the checkout's success), is %r" % _sc.get("if"))
            elif _m.group(1):
                if not any(x.get("id") == _m.group(1) for x in _ck):
                    p.append(_w + ": its scan's if names %r, which is not a preceding checkout step" % _m.group(1))
            elif not _ck or any("run" in x for x in _st[:_st.index(_ck[0])]):
                p.append(_w + ": its scan is bare always() but a run step precedes the checkout (the scripts may be absent)")
    # the Go build cache of `selftests` (S28): restored everywhere, saved only by shard 0 of a push to master, keyed by content
    st = jobs["selftests"]["steps"]
    def idx(pred):
        return [i for i, s in enumerate(st) if pred(s)]
    def use(s):
        return str(s.get("uses", ""))
    def gate(s):  # the content-keyed GATE cache steps (batch 8), told apart from the GOCACHE ones by their path
        return "gate-cache" in str((s.get("with") or {}).get("path", ""))
    def tool(s):  # the Go TOOLCHAIN cache steps (p194), told apart by their path (the runner tool cache)
        return "tool_cache" in str((s.get("with") or {}).get("path", ""))
    ri = idx(lambda s: use(s).startswith("actions/cache/restore@") and not gate(s) and not tool(s))
    si = idx(lambda s: use(s).startswith("actions/cache/save@") and not gate(s) and not tool(s))
    tri = idx(lambda s: use(s).startswith("actions/cache/restore@") and tool(s))
    tsi = idx(lambda s: use(s).startswith("actions/cache/save@") and tool(s))
    gri = idx(lambda s: use(s).startswith("actions/cache/restore@") and gate(s))
    gsi = idx(lambda s: use(s).startswith("actions/cache/save@") and gate(s))
    if idx(lambda s: use(s).startswith("actions/cache@")):
        p.append("selftests: plain actions/cache@ saves from PR runs; use cache/restore + a gated cache/save")
    # the web-e2e selftest runs `node *.ts` on the runner: exactly one setup-node, pinned by a full SHA, node-version >= 24
    sn = [x for x in st if use(x).startswith("actions/setup-node@")]
    if len(sn) != 1:
        p.append("selftests: needs exactly one actions/setup-node step (the web-e2e selftest runs node *.ts)")
    else:
        _ref = use(sn[0]).split("@", 1)[1]
        _nv = str((sn[0].get("with") or {}).get("node-version", ""))
        if not re.fullmatch(r"[0-9a-f]{40}", _ref):
            p.append("selftests: actions/setup-node is not pinned by a 40-hex commit SHA: %r" % _ref)
        if not (re.fullmatch(r"[0-9]+(\.[0-9]+){0,2}", _nv) and int(_nv.split(".")[0]) >= 24):
            p.append("selftests: setup-node node-version %r is not a number >= 24" % _nv)
    # THE TOOLCHAIN CACHE TRUST RULE (p194): same as the build cache. One restore before the verified install, one save after it; the save only by shard 0 of a
    # push to master, only on a miss; the key carries the exact Go release read from go.mod; both pinned by a full SHA; the cache holds the ARCHIVE only and the install step (scripts/go-toolchain-install.sh) sha256-verifies it before unpacking (p195).
    if len(tri) != 1 or len(tsi) != 1:
        p.append("selftests: needs exactly one Go-toolchain cache restore and one save step (path under runner.tool_cache)")
    else:
        tr, ts = st[tri[0]], st[tsi[0]]
        sgi = idx(lambda s: "scripts/go-toolchain-install.sh" in str(s.get("run", "")))
        want_t = "success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && matrix.shard == 0 && steps.%s.outputs.cache-hit != 'true'" % tr.get("id")
        if not tr.get("id") or str(ts.get("if", "")).strip() != want_t:
            p.append("selftests: the Go-toolchain save `if` must be exactly %r, is %r" % (want_t, ts.get("if")))
        if not sgi or not (tri[0] < sgi[0] < tsi[0]):
            p.append("selftests: the Go-toolchain restore must precede the verified install step (scripts/go-toolchain-install.sh) and the save must follow it")
        if str((ts.get("with") or {}).get("path")) != str((tr.get("with") or {}).get("path", "x")):
            p.append("selftests: the Go-toolchain save path must equal its restore path")
        if str((ts.get("with") or {}).get("key", "")) != "${{ steps.%s.outputs.cache-primary-key }}" % tr.get("id"):
            p.append("selftests: the Go-toolchain save key must be the restore step's cache-primary-key")
        if "steps.gover.outputs.v" not in str((tr.get("with") or {}).get("key", "")) or "steps.gover.outputs.v" not in str((tr.get("with") or {}).get("path", "")):
            p.append("selftests: the Go-toolchain cache key and path must carry the exact Go release (steps.gover.outputs.v)")
        if "restore-keys" in (tr.get("with") or {}):
            p.append("selftests: the Go-toolchain restore must not fall back to another release (no restore-keys)")
        for g in (tr, ts):
            if not re.fullmatch(r"[0-9a-f]{40}", use(g).split("@", 1)[1].split()[0]):
                p.append("selftests: a Go-toolchain cache step is not pinned by a 40-hex commit SHA: %r" % use(g))
    if len(ri) != 1 or len(si) != 1:
        p.append("selftests: needs exactly one actions/cache/restore and one actions/cache/save step")
        return p
    # THE GATE CACHE TRUST RULE: a pull request can never write the cache master or other PRs read. One restore, one save; the save
    # only on a push to master after a green job; the mode is verify on that push and readonly otherwise; both pinned by a full SHA.
    if len(gri) != 1 or len(gsi) != 1:
        p.append("selftests: needs exactly one gate-cache restore and one gate-cache save step")
    else:
        gr, gs = st[gri[0]], st[gsi[0]]
        # the save also runs when the job failed ONLY because the wrapper repaired a lying entry (marker step `gatelie`): never on an ordinary failure
        want_g = "(success() || (failure() && steps.gatelie.outputs.lie == 'true')) && github.event_name == 'push' && github.ref == 'refs/heads/master' && steps.%s.outputs.cache-hit != 'true'" % gr.get("id")
        li = idx(lambda s: s.get("id") == "gatelie")
        if len(li) != 1:
            p.append("selftests: needs exactly one step with id gatelie (the cache-lie marker check)")
        else:
            ls = st[li[0]]
            if str(ls.get("if", "")).strip() != "failure() && github.event_name == 'push' && github.ref == 'refs/heads/master'":
                p.append("selftests: the gatelie step `if` must be exactly failure() on a master push, is %r" % ls.get("if"))
            if "gate-cache.lie" not in str((ls.get("env") or {}).get("LIE_MARKER", "")) or "$LIE_MARKER" not in str(ls.get("run", "")) or "lie=true" not in str(ls.get("run", "")):
                p.append("selftests: the gatelie step must test the wrapper's marker <GATE_CACHE_DIR>.lie and output lie=true")
            if not (gri[0] < li[0] < gsi[0] and (idx(lambda s: "evidence-record.sh --run selftests" in str(s.get("run", ""))) or [99])[0] < li[0]):
                p.append("selftests: the gatelie step must sit after the suites step and before the gate-cache save")
        if not gr.get("id") or str(gs.get("if", "")).strip() != want_g:
            p.append("selftests: the gate-cache save `if` must be exactly %r, is %r" % (want_g, gs.get("if")))
        for g in (gr, gs):
            if not re.fullmatch(r"[0-9a-f]{40}", use(g).split("@", 1)[1] if "@" in use(g) else ""):
                p.append("selftests: a gate-cache step is not pinned by a 40-hex commit SHA: %r" % use(g))
        if str((gs.get("with") or {}).get("path", "")) != str((gr.get("with") or {}).get("path", "x")):
            p.append("selftests: the gate-cache save path must equal its restore path")
        gm = idx(lambda s: "evidence-record.sh --run selftests" in str(s.get("run", "")))
        env = (st[gm[0]].get("env") or {}) if gm else {}
        if not (gm and gri[0] < gm[0] < gsi[0]):
            p.append("selftests: the gate-cache restore must precede the suites step and the save must follow it")
        if str(env.get("GATE_CACHE_CI", "")) != "1" or "'verify' || 'readonly'" not in str(env.get("GATE_CACHE", "")) \
                or "github.event_name == 'push' && github.ref == 'refs/heads/master'" not in str(env.get("GATE_CACHE", "")) or not env.get("GATE_CACHE_DIR"):
            p.append("selftests: the suites step must run GATE_CACHE=verify only on a master push and readonly otherwise, with GATE_CACHE_CI=1 and GATE_CACHE_DIR: %r" % env)
    rs, ss = st[ri[0]], st[si[0]]
    rid = rs.get("id")
    want_if = "success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && matrix.shard == 0 && steps.%s.outputs.cache-hit != 'true'" % rid
    k = str((rs.get("with") or {}).get("key", ""))
    if not (rid and k.startswith("gobuild-${{ runner.os }}-go${{ steps.go.outputs.go-version }}-")
            and "hashFiles('**/go.mod', '**/go.sum')" in k and "matrix.shard" not in k):
        p.append("selftests: the cache key must be OS + go version + hashFiles of go.mod/go.sum, one key for all shards, is %r" % k)
    if not str((rs.get("with") or {}).get("restore-keys", "")).strip():
        p.append("selftests: the cache restore has no restore-keys fallback")
    if str(ss.get("if", "")).strip() != want_if:
        p.append("selftests: the cache/save `if` must be exactly %r, is %r" % (want_if, ss.get("if")))
    sw = ss.get("with") or {}
    if str(sw.get("key", "")) != "${{ steps.%s.outputs.cache-primary-key }}" % rid:
        p.append("selftests: the save key must be the restore step's cache-primary-key, is %r" % sw.get("key"))
    if str(sw.get("path", "")) != str((rs.get("with") or {}).get("path", "x")) or "steps.gocache.outputs.dir" not in str(sw.get("path", "")):
        p.append("selftests: the save path must equal the restore path (the GOCACHE output), is %r" % sw.get("path"))
    suites = idx(lambda s: "evidence-record.sh --run selftests" in str(s.get("run", "")))
    trims = idx(lambda s: str(s.get("run", "")).strip() == "go clean -testcache" and str(s.get("if", "")).strip() == want_if)
    if len(suites) != 1 or not (suites[0] < ri[0] + 99 and ri[0] < suites[0] < si[0]):
        p.append("selftests: the restore must precede the suites step and the save must follow it")
    if len(trims) != 1 or not (suites and trims[0] > suites[0] and trims[0] < si[0]):
        p.append("selftests: `go clean -testcache` (same if) must run between the suites and the save")
    if any(use(s).startswith("actions/setup-go@") for s in st):
        p.append("selftests: setup-go is back: the toolchain must come from scripts/go-toolchain-install.sh (sha256-verified archive)")
    gi = [s for s in st if "scripts/go-toolchain-install.sh" in str(s.get("run", ""))]
    if len(gi) != 1 or gi[0].get("id") != "go" or "prod-new/template/go.mod" not in str(gi[0].get("run", "")) or "GITHUB_PATH" not in str(gi[0].get("run", "")):
        p.append("selftests: needs exactly one step (id: go) running scripts/go-toolchain-install.sh over prod-new/template/go.mod and adding the tree to GITHUB_PATH")
    if not any(use(s).startswith("actions/setup-go@") and (s.get("with") or {}).get("go-version-file") and (s.get("with") or {}).get("cache") is False for s in jobs["scaffold"]["steps"]):
        p.append("scaffold: setup-go must pin go-version-file and keep its cache off (the default saves from PR runs)")
    return p

# perf: pure-python YAML parsing of the 95 KB workflow is ~0.1 s and ran ~600 times over ~130 distinct texts; parse each distinct text once and hand
# every caller its own deep copy (a failed parse is never cached: the error is raised again, the same way, every time).
import copy as _copy
_yaml_load = yaml.safe_load
_yaml_cache = {}
def _cached_safe_load(text, *a, **k):
    if a or k or not isinstance(text, str):
        return _yaml_load(text, *a, **k)
    if text not in _yaml_cache:
        _yaml_cache[text] = _yaml_load(text)
    return _copy.deepcopy(_yaml_cache[text])
yaml.safe_load = _cached_safe_load
# perf: the three EXECUTING step runners are pure in (the step's own text + env, their arguments), and most mutants leave that step byte
# identical, so each distinct (step, args) is executed ONCE. A mutant that changes the step changes its fingerprint and re-executes it.
import inspect as _inspect, json as _json
def _memo_step(fn, fp):
    _c = {}
    _sig = _inspect.signature(fn)
    def w(text, *a, **k):
        b = _sig.bind(text, *a, **k); b.apply_defaults()
        args = tuple(sorted((n, v) for n, v in b.arguments.items() if n != "text"))
        key = (fp(text, **{n: v for n, v in args}), args)
        if key not in _c:
            _c[key] = fn(text, *a, **k)
        return _c[key]
    return w
def _fp_trace(text, **kw):
    return _json.dumps(trace_step(yaml.safe_load(text).get("jobs", {})), sort_keys=True, default=str)
def _fp_filter(text, job="module-rules", step_id="rules-changed", **kw):
    return _json.dumps([x for x in (yaml.safe_load(text).get("jobs", {}).get(job) or {}).get("steps") or [] if x.get("id") == step_id], sort_keys=True, default=str)
run_trace_step = _memo_step(run_trace_step, _fp_trace)
run_argv_step = _memo_step(run_argv_step, _fp_trace)
run_filter_step = _memo_step(run_filter_step, _fp_filter)

ok = fail = 0
def check(name, cond, detail=""):
    global ok, fail
    if cond:
        ok += 1; print("  ok   %s" % name)
    else:
        fail += 1; print("  FAIL %s %s" % (name, detail))

base = problems(src, execute=True)
check("real pr.yaml: the graph is wired (the trace step EXECUTED against a bad and a good base)", base == [], str(base))

MISSING_ANCHORS = []
def mutate(old, new, count=1):
    # A missing anchor must never make a mutant look RED (it used to abort the whole run, or be read as red): it returns None and the loop
    # below FAILS that mutant by name, so a moved line in pr.yaml is reported as a stale anchor, not as proof the property is guarded.
    if src.count(old) < 1:
        MISSING_ANCHORS.append(old)
        return None
    return src.replace(old, new, count)

# the shard count is read from pr.yaml ONCE: a resize of the selftests matrix must not need an edit here (anchors follow the config)
LEGS_SRC = re.search(r"leg: \[[^\]]*\]", src).group(0)   # the eval matrix line, whatever its legs: the mutants below edit it, never a pinned copy of it
NSH = int(re.search(r'EVIDENCE_SHARDS: "(\d+)"', src).group(1))
NSH_LIST = ", ".join(str(i) for i in range(NSH))
NSH_LIST_SHORT = ", ".join(str(i) for i in range(NSH - 1))

mutants = {
    "eval matrix misses a part (rows)": mutate(LEGS_SRC, LEGS_SRC.replace(" rows,", "", 1)),
    "eval matrix misses a lint shard leg": mutate(LEGS_SRC, LEGS_SRC.replace(" lint0,", "", 1)),
    "eval matrix misses a lib shard leg": mutate(LEGS_SRC, LEGS_SRC.replace(" lib0,", "", 1)),
    "eval matrix misses the extras leg": mutate(LEGS_SRC, LEGS_SRC.replace(", extras", "", 1)),
    "eval matrix names a part the Makefile lacks": mutate(LEGS_SRC, LEGS_SRC.replace(", extras", ", extras, ghost", 1)),
    "eval leg ignores the matrix": mutate('make eval-leg LEG="$LEG"', "make eval-leg LEG=core"),
    "db matrix loses the timescale leg": mutate("variant: [plain, timescale]", "variant: [plain]"),
    "db matrix loses the plain leg": mutate("variant: [plain, timescale]", "variant: [timescale]"),
    "db matrix turns fail-fast on": mutate("      fail-fast: false\n      matrix:\n        variant:", "      fail-fast: true\n      matrix:\n        variant:"),
    "db legs ignore the matrix": mutate("DB_VARIANT: ${{ matrix.variant }}", "DB_VARIANT: plain"),
    "selftests matrix loses a shard": mutate("shard: [%s]" % NSH_LIST, "shard: [%s]" % NSH_LIST_SHORT),
    "selftests EVIDENCE_SHARDS disagrees with the matrix": mutate('EVIDENCE_SHARDS: "%d"' % NSH, 'EVIDENCE_SHARDS: "%d"' % (NSH - 2)),
    "attest EVIDENCE_SHARDS disagrees with the matrix": mutate('timeout-minutes: 20\n    env:\n      EVIDENCE_SHARDS: "%d"' % NSH, 'timeout-minutes: 20\n    env:\n      EVIDENCE_SHARDS: "%d"' % (NSH - 2)),
    "gates.needs drops fast": mutate("needs: [selftests, eval, fast, attest, suite-inputs, module-rules, mutation-modes]", "needs: [selftests, eval, attest, suite-inputs, module-rules, mutation-modes]"),
    "gates.needs drops attest": mutate("needs: [selftests, eval, fast, attest, suite-inputs, module-rules, mutation-modes]", "needs: [selftests, eval, fast, suite-inputs, module-rules, mutation-modes]"),
    "gates.needs drops eval": mutate("needs: [selftests, eval, fast, attest, suite-inputs, module-rules, mutation-modes]", "needs: [selftests, fast, attest, suite-inputs, module-rules, mutation-modes]"),
    "gates success check forgets fast": mutate('{"selftests", "eval", "fast", "attest", "suite-inputs", "module-rules", "mutation-modes"}', '{"selftests", "eval", "attest", "suite-inputs", "module-rules", "mutation-modes"}'),
    "attest.needs drops fast": mutate("needs: [selftests, fast]", "needs: [selftests]"),
    "attest success check forgets fast": mutate('{"selftests", "fast"}', '{"selftests"}'),
    "gates loses if !cancelled()": mutate("needs: [selftests, eval, fast, attest, suite-inputs, module-rules, mutation-modes]\n    if: ${{ !cancelled() }}", "needs: [selftests, eval, fast, attest, suite-inputs, module-rules, mutation-modes]"),
    "gates if becomes `!cancelled() && false`": mutate("needs: [selftests, eval, fast, attest, suite-inputs, module-rules, mutation-modes]\n    if: ${{ !cancelled() }}", "needs: [selftests, eval, fast, attest, suite-inputs, module-rules, mutation-modes]\n    if: ${{ !cancelled() && false }}"),
    "attest loses if !cancelled()": mutate("needs: [selftests, fast]\n    if: ${{ !cancelled() }}", "needs: [selftests, fast]"),
    "scaffold loses its make check-fast": mutate("stamp-template-provenance.sh\n          make check-fast\n", "stamp-template-provenance.sh\n"),
    "scaffold loses its make coverage": mutate("\n      - name: the scaffold's own coverage ratchet\n        working-directory: ${{ runner.temp }}/scaffold\n        run: make coverage\n", ""),
    "fast-lines upload loses include-hidden-files": mutate(".evidence/results.tsv.unstable\n          include-hidden-files: true", ".evidence/results.tsv.unstable"),
    "attest loses the strict split-mode env": mutate('EVIDENCE_PRE_MAIN_FROM_LINES: "1"', 'EVIDENCE_PRE_MAIN_FROM_LINES: "0"'),
    "gate-cache save runs on an ordinary failure": mutate("if: (success() || (failure() && steps.gatelie.outputs.lie == 'true')) && github.event_name == 'push' && github.ref == 'refs/heads/master' && steps.gatecache", "if: !cancelled() && github.event_name == 'push' && github.ref == 'refs/heads/master' && steps.gatecache"),
    "gate-cache save runs on PRs after a lie": mutate("if: (success() || (failure() && steps.gatelie.outputs.lie == 'true')) && github.event_name == 'push'", "if: (success() || (failure() && steps.gatelie.outputs.lie == 'true'))"),
    "gate-cache save loses the lie condition": mutate("(success() || (failure() && steps.gatelie.outputs.lie == 'true')) && github.event_name == 'push' && github.ref == 'refs/heads/master' && steps.gatecache", "success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && steps.gatecache"),
    "lie marker step runs on pull requests": mutate("if: failure() && github.event_name == 'push' && github.ref == 'refs/heads/master'\n        env:\n          LIE_MARKER", "if: failure()\n        env:\n          LIE_MARKER"),
    "lie marker path is not the wrapper's": mutate("LIE_MARKER: ${{ runner.temp }}/gate-cache.lie", "LIE_MARKER: ${{ runner.temp }}/other.lie"),
    "selftests cache save runs on PRs": mutate("if: success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && matrix.shard == 0 && steps.gocache-restore.outputs.cache-hit != 'true'\n        uses: actions/cache/save@0057852bfaa89a56745cba8c7296529d2fc39830 # v4", "if: success()\n        uses: actions/cache/save@0057852bfaa89a56745cba8c7296529d2fc39830 # v4"),
    "selftests save if gets `|| pull_request`": mutate("if: success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && matrix.shard == 0 && steps.gocache-restore.outputs.cache-hit != 'true'\n        uses: actions/cache/save@0057852bfaa89a56745cba8c7296529d2fc39830 # v4", "if: success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && matrix.shard == 0 && steps.gocache-restore.outputs.cache-hit != 'true' || github.event_name == 'pull_request'\n        uses: actions/cache/save@0057852bfaa89a56745cba8c7296529d2fc39830 # v4"),
    "selftests save if uses always()": mutate("if: success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && matrix.shard == 0 && steps.gocache-restore.outputs.cache-hit != 'true'\n        uses: actions/cache/save@0057852bfaa89a56745cba8c7296529d2fc39830 # v4", "if: success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && matrix.shard == 0 && steps.gocache-restore.outputs.cache-hit != 'true'\n        uses: actions/cache/save@0057852bfaa89a56745cba8c7296529d2fc39830 # v4".replace("success()", "always()")),
    "selftests save loses the shard 0 single writer": mutate("if: success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && matrix.shard == 0 && steps.gocache-restore.outputs.cache-hit != 'true'\n        uses: actions/cache/save@0057852bfaa89a56745cba8c7296529d2fc39830 # v4", "if: success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && matrix.shard == 0 && steps.gocache-restore.outputs.cache-hit != 'true'\n        uses: actions/cache/save@0057852bfaa89a56745cba8c7296529d2fc39830 # v4".replace(" && matrix.shard == 0", "")),
    "selftests save drops the cache-hit guard": mutate("if: success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && matrix.shard == 0 && steps.gocache-restore.outputs.cache-hit != 'true'\n        uses: actions/cache/save@0057852bfaa89a56745cba8c7296529d2fc39830 # v4", "if: success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && matrix.shard == 0 && steps.gocache-restore.outputs.cache-hit != 'true'\n        uses: actions/cache/save@0057852bfaa89a56745cba8c7296529d2fc39830 # v4".replace(" && steps.gocache-restore.outputs.cache-hit != 'true'", "")),
    "selftests save key is a constant": mutate("key: ${{ steps.gocache-restore.outputs.cache-primary-key }}", "key: gobuild-const"),
    "selftests save path is not the GOCACHE output": mutate("          path: ${{ steps.gocache.outputs.dir }}\n          key: ${{ steps.gocache-restore.outputs.cache-primary-key }}", "          path: ~/go\n          key: ${{ steps.gocache-restore.outputs.cache-primary-key }}"),
    "selftests toolchain save runs on PRs": mutate("if: success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && matrix.shard == 0 && steps.gotool-restore.outputs.cache-hit != 'true'", "if: success() && matrix.shard == 0 && steps.gotool-restore.outputs.cache-hit != 'true'"),
    "selftests toolchain restore falls back to another release": mutate("          key: gotoolarchive-${{ runner.os }}-${{ runner.arch }}-${{ steps.gover.outputs.v }}\n", "          key: gotoolarchive-${{ runner.os }}-${{ runner.arch }}-${{ steps.gover.outputs.v }}\n          restore-keys: gotoolarchive-\n"),
    "selftests toolchain key loses the Go release": mutate("key: gotoolarchive-${{ runner.os }}-${{ runner.arch }}-${{ steps.gover.outputs.v }}", "key: gotoolarchive-const"),
    "selftests toolchain save placed before the verified install": mutate("      - name: Go toolchain (sha256-verified go.dev archive, version pinned to prod-new/template/go.mod)", "      - name: save the Go toolchain (early)\n        if: success() && github.event_name == 'push' && github.ref == 'refs/heads/master' && matrix.shard == 0 && steps.gotool-restore.outputs.cache-hit != 'true'\n        uses: actions/cache/save@0057852bfaa89a56745cba8c7296529d2fc39830 # v4\n        with:\n          path: ${{ runner.tool_cache }}/go-archive/${{ steps.gover.outputs.v }}\n          key: ${{ steps.gotool-restore.outputs.cache-primary-key }}\n\n      - name: Go toolchain (sha256-verified go.dev archive, version pinned to prod-new/template/go.mod)"),
    "selftests drops the go clean -testcache step": mutate("        run: go clean -testcache", "        run: true"),
    "selftests save placed before the suites step": mutate("      - name: make selftests, shard", "      - name: save the Go build cache (early)\n        uses: actions/cache/save@0057852bfaa89a56745cba8c7296529d2fc39830 # v4\n        with:\n          path: x\n          key: y\n\n      - name: make selftests, shard"),
    "selftests cache key loses the content hash": mutate("-${{ hashFiles('**/go.mod', '**/go.sum') }}\n", "\n"),
    "selftests cache key goes per-shard again": mutate("-go${{ steps.go.outputs.go-version }}-${{ hashFiles", "-go${{ steps.go.outputs.go-version }}-s${{ matrix.shard }}-${{ hashFiles"),
    "selftests cache restore has no fallback": mutate("          restore-keys: |\n            gobuild-${{ runner.os }}-go${{ steps.go.outputs.go-version }}-\n", ""),
    "selftests loses the cache restore step": mutate("uses: actions/cache/restore@0057852bfaa89a56745cba8c7296529d2fc39830 # v4", "uses: actions/checkout@v4"),
    "selftests uses the PR-saving actions/cache": mutate("uses: actions/cache/restore@0057852bfaa89a56745cba8c7296529d2fc39830 # v4", "uses: actions/cache@v4"),
    "selftests setup-go comes back": mutate("      - name: Go build cache path", "      - uses: actions/setup-go@40f1582b2485089dde7abd97c1529aa768e1baff # v5\n        with:\n          go-version-file: prod-new/template/go.mod\n          cache: false\n\n      - name: Go build cache path"),
    "selftests install step drops the verified script": mutate("bash scripts/go-toolchain-install.sh prod-new", "bash scripts/other.sh prod-new"),
    "scaffold setup-go keeps the default cache": mutate("      - uses: actions/setup-go@40f1582b2485089dde7abd97c1529aa768e1baff # v5\n        with:\n          go-version-file: prod-new/template/go.mod\n          cache: false\n", "      - uses: actions/setup-go@40f1582b2485089dde7abd97c1529aa768e1baff # v5\n        with:\n          go-version-file: prod-new/template/go.mod\n"),
    "selftests loses its setup-node step": mutate("uses: actions/setup-node@", "uses: actions/checkout@"),
    "selftests setup-node pinned by a tag": mutate("actions/setup-node@949feb2413d6458794dcd2491c4babbbce0c15c1", "actions/setup-node@v7"),
    "selftests setup-node on node 22": mutate('node-version: "24"', 'node-version: "22"'),
    "gates.needs drops module-rules": mutate("needs: [selftests, eval, fast, attest, suite-inputs, module-rules, mutation-modes]", "needs: [selftests, eval, fast, attest, suite-inputs]"),
    "gates success check forgets module-rules": mutate('"attest", "suite-inputs", "module-rules", "mutation-modes"}', '"attest", "suite-inputs"}'),
    "module-rules job is skipped (if: false)": mutate("  module-rules:\n    runs-on: ubuntu-latest\n", "  module-rules:\n    if: false\n    runs-on: ubuntu-latest\n"),
    "module-rules job is continue-on-error": mutate("  module-rules:\n    runs-on: ubuntu-latest\n", "  module-rules:\n    continue-on-error: true\n    runs-on: ubuntu-latest\n"),
    "module-rules run step is continue-on-error": mutate("      - name: real promtool check/test rules, every module\n", "      - name: real promtool check/test rules, every module\n        continue-on-error: true\n"),
    "module-rules run step swallows the exit status": mutate("run: bash scripts/module-rules-test.sh\n", "run: bash scripts/module-rules-test.sh || true\n"),
    "module-rules run step is replaced by true": mutate("run: bash scripts/module-rules-test.sh\n", "run: true\n"),
    "module-rules run step is never run (if: false)": mutate("        if: steps.rules-changed.outputs.run == 'true'\n        run: bash scripts/module-rules-test.sh\n", "        if: false\n        run: bash scripts/module-rules-test.sh\n"),
    "module-rules path filter forgets the rules directories": ("EXEC", mutate("^(prod-new/modules/.*/observability/|", "^(")),
    "module-rules path filter output hard-coded to run=false": ("EXEC", mutate('echo "run=true" >> "$GITHUB_OUTPUT"\n            echo "module-rules: running (rules, image pin', 'echo "run=false" >> "$GITHUB_OUTPUT"\n            echo "module-rules: running (rules, image pin')),
    "module-rules path filter treats a failed git diff as no change": ("EXEC", mutate('{ echo "module-rules: cannot diff against $BASE" >&2; exit 1; }', 'true')),
    "module-rules run step gets a custom shell that exits 0": mutate("        run: bash scripts/module-rules-test.sh\n", '        shell: bash +e -c "exit 0" {0}\n        run: bash scripts/module-rules-test.sh\n'),
    "module-rules path filter skips a push": ("EXEC", mutate('if [ "$EVENT" != "pull_request" ]; then\n            echo "run=true" >> "$GITHUB_OUTPUT"\n            echo "module-rules: running', 'if [ "$EVENT" = "push_never" ]; then\n            echo "run=true" >> "$GITHUB_OUTPUT"\n            echo "module-rules: running')),
    "db path filter forgets the database directory": ("EXEC", mutate("^(prod-new/modules/db-postgres/|Makefile$|", "^(Makefile$|")),
    "db path filter output hard-coded to run=false": ("EXEC", mutate('echo "run=true" >> "$GITHUB_OUTPUT"\n            echo "db: running (database module', 'echo "run=false" >> "$GITHUB_OUTPUT"\n            echo "db: running (database module')),
    "db path filter treats a failed git diff as no change": ("EXEC", mutate('{ echo "db: cannot diff against $BASE" >&2; exit 1; }', 'true')),
    "db path filter swallows the git diff status with || true": ("EXEC", mutate('files=$(git diff --name-only "$BASE" HEAD) || { echo "db:', 'files=$(git diff --name-only "$BASE" HEAD || true) || { echo "db:')),
    "module-rules path filter swallows the git diff status with || true": ("EXEC", mutate('files=$(git diff --name-only "$BASE" HEAD) || { echo "module-rules:', 'files=$(git diff --name-only "$BASE" HEAD || true) || { echo "module-rules:')),
    "db path filter skips a push": ("EXEC", mutate('if [ "$EVENT" != "pull_request" ]; then\n            echo "run=true" >> "$GITHUB_OUTPUT"\n            echo "db: running', 'if [ "$EVENT" = "push_never" ]; then\n            echo "run=true" >> "$GITHUB_OUTPUT"\n            echo "db: running')),
    "suite-inputs tracer call gains --list": ("EXEC", mutate('--tracer scripts/suite-inputs-check.sh "${args[@]}"', '--tracer scripts/suite-inputs-check.sh --list "${args[@]}"')),
    "suite-inputs master push traces against a base (--base HEAD)": ("EXEC", mutate("args=(--all)", "args=(--all --base HEAD)")),
    "suite-inputs matrix loses a shard": mutate("        shard: [0, 1, 2, 3, 4, 5, 6, 7]\n    timeout-minutes: 15", "        shard: [0, 1, 2, 3, 4, 5, 6]\n    timeout-minutes: 15"),
    "suite-inputs shards turn fail-fast on": mutate("      fail-fast: false\n      matrix:\n        shard: [0, 1, 2, 3, 4, 5, 6, 7]", "      fail-fast: true\n      matrix:\n        shard: [0, 1, 2, 3, 4, 5, 6, 7]"),
    "suite-inputs trace step interpolates matrix.shard in run": mutate('--shard "$SHARD/8"', '--shard "${{ matrix.shard }}/8"'),
    "suite-inputs trace step interpolates base_ref in run": mutate('git fetch --no-tags origin "$BASE_REF"', 'git fetch --no-tags origin "${{ github.base_ref }}"'),
    "suite-inputs SHARD env bound to the wrong expression": mutate("          SHARD: ${{ matrix.shard }}\n        run: |\n          if [", "          SHARD: ${{ strategy.job-index }}\n        run: |\n          if ["),
    "selftests shard interpolated in run": mutate('--shard "$SHARD/$EVIDENCE_SHARDS"', '--shard "${{ matrix.shard }}/$EVIDENCE_SHARDS"'),
    "mutation-modes drops needs mutation-plan": mutate("    needs: [mutation-plan]\n", ""),
    "mutation-modes matrix hand-listed again": mutate("include: ${{ fromJSON(needs.mutation-plan.outputs.matrix).include }}", 'include: [{name: "x", suites: "gate-cache-wiring", i: 0, n: 1}]'),
    "mutation-plan step stops running --matrix": mutate('ci-mutation-shard.sh --matrix | tee', 'ci-mutation-shard.sh --plan | tee'),
    "mutation-plan output not wired": mutate("matrix: ${{ steps.plan.outputs.matrix }}\n    steps:", "matrix: ''\n    steps:"),
    "mutation-plan is optional (job if)": mutate("    name: mutation plan (which legs have work)\n", "    name: mutation plan (which legs have work)\n    if: github.event_name == 'push'\n"),
    "mutation-modes suites interpolated in run": mutate('ci-mutation-shard.sh "$SUITES" "$LEG_I" "$LEG_N"', 'ci-mutation-shard.sh "${{ matrix.suites }}" "$LEG_I" "$LEG_N"'),
    "suite-inputs trace step runs the wrong shard count": ("EXEC", mutate('--shard "$SHARD/8"', '--shard "$SHARD/7"')),
    "suite-inputs master push loses --all": ("EXEC", mutate("args=(--all)", "args=()")),
    "suite-inputs tracer call loses --tracer": ("EXEC", mutate('--tracer scripts/suite-inputs-check.sh "${args[@]}"', '"${args[@]}"')),
    "gates.needs drops suite-inputs": mutate("needs: [selftests, eval, fast, attest, suite-inputs, module-rules, mutation-modes]", "needs: [selftests, eval, fast, attest, module-rules]"),
    "suite-inputs tracer call replaced by true": mutate('exec bash scripts/suite-inputs-ci.sh --tracer scripts/suite-inputs-check.sh "${args[@]}"', "true"),
    "suite-inputs trace step is continue-on-error": mutate("      - name: trace the cached rows\n", "      - name: trace the cached rows\n        continue-on-error: true\n"),
    "suite-inputs job is skipped (if: false)": mutate("    runs-on: ubuntu-latest\n    # Every traced row is split across the shards", "    if: false\n    runs-on: ubuntu-latest\n    # Every traced row is split across the shards"),
    "suite-inputs step loses its exit status (mapfile + process substitution)": ("EXEC", mutate('exec bash scripts/suite-inputs-ci.sh --tracer scripts/suite-inputs-check.sh "${args[@]}"', 'mapfile -t suites < <(bash scripts/suite-inputs-ci.sh "${args[@]}" --list)\n          if [ "${#suites[@]}" -eq 0 ]; then echo none; exit 0; fi\n          bash scripts/suite-inputs-check.sh "${suites[@]}"')),
    "fast stops running check-fast": mutate("          make check-fast\n", "          true\n"),
    "fast stops uploading its lines": mutate("name: fast-lines\n          path: |", "name: fast-lines-x\n          path: |"),
    "attest stops naming the unstable suites": mutate("scripts/run-once.sh report-unstable", "true"),
    "attest stops running the time budget": mutate("python3 -I -B scripts/time-budget-check.py --results", "echo skipped # "),
    "attest time budget loses its run id": mutate(' --run "$EVIDENCE_RUN_ID" --tolerance 2', ' --tolerance 2'),
    "attest time budget step is continue-on-error": mutate("      - name: time budget (gates fail over 2x, suites advisory)\n", "      - name: time budget (gates fail over 2x, suites advisory)\n        continue-on-error: true\n"),
    "attest scan loses its checkout conjunct while a run step precedes the checkout": mutate("if: always() && steps.checkout.outcome == 'success'\n        env:\n          # the attest job has no Go", "if: always()\n        env:\n          # the attest job has no Go"),
    "attest scan narrowed to success()": mutate("if: always() && steps.checkout.outcome == 'success'\n        env:\n          # the attest job has no Go", "if: success()\n        env:\n          # the attest job has no Go"),
    "shard evidence scan narrowed to success()": mutate("      - name: scan the shard evidence before it is published\n        id: artscan\n        if: always()", "      - name: scan the shard evidence before it is published\n        id: artscan\n        if: success()"),
    "fast-lines scan narrowed to failure()": mutate("      - name: scan the check-fast evidence lines before they are published\n        id: artscan\n        if: always()", "      - name: scan the check-fast evidence lines before they are published\n        id: artscan\n        if: failure()"),
    "fast-lines upload stops requiring its scan": mutate("        if: always() && steps.artscan.outcome == 'success'\n        uses: actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02 # v4\n        with:\n          name: fast-lines", "        if: always()\n        uses: actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02 # v4\n        with:\n          name: fast-lines"),
    "attest stops merging the fast lines": mutate('f="$RUNNER_TEMP/fast/results.tsv"', 'f="$RUNNER_TEMP/none/results.tsv"'),
    "dispatch: guard interpolates the sha input in run": mutate('if ! [[ "$SHA" =~ ^[0-9a-f]{40}$ ]]; then', 'if ! [[ "${{ inputs.sha }}" =~ ^[0-9a-f]{40}$ ]]; then'),
    "dispatch: guard compare interpolates the sha input in run": mutate('compare/$SHA...master', 'compare/${{ inputs.sha }}...master'),
    "dispatch: guard validate step is skipped (if: false)": mutate("        if: github.event_name == 'workflow_dispatch'\n        env:\n          SHA:", "        if: false\n        env:\n          SHA:"),
    "dispatch: guard validate step is continue-on-error": mutate("        if: github.event_name == 'workflow_dispatch'\n        env:\n          SHA:", "        if: github.event_name == 'workflow_dispatch'\n        continue-on-error: true\n        env:\n          SHA:"),
    "dispatch: guard drops the 40-hex check": mutate("^[0-9a-f]{40}$", "^[0-9a-f]+$"),
    "dispatch: guard accepts any compare status": mutate("ahead|identical) echo", "*) echo"),
    "dispatch: guard swallows a failed compare": mutate('|| { echo "guard: cannot compare $SHA with master" >&2; exit 1; }', "|| true"),
    "dispatch: guard job gains write permission": mutate("    permissions:\n      contents: read\n    steps:\n      - name: validate the dispatched sha", "    permissions:\n      contents: write\n    steps:\n      - name: validate the dispatched sha"),
    "dispatch: workflow-level permissions gain write": mutate("permissions:\n  contents: read\n", "permissions:\n  contents: write\n"),
    "dispatch: sha input is optional": mutate("        required: true\n        type: string", "        required: false\n        type: string"),
    "dispatch: concurrency group is the trunk group for a dispatched run": mutate("format('bisect-{0}', inputs.sha)", "format('{0}', github.ref)"),
    "dispatch: a dispatched run may cancel (cancel-in-progress true)": mutate("cancel-in-progress: ${{ github.event_name == 'pull_request' }}", "cancel-in-progress: true"),
    "dispatch: selftests no longer needs guard": mutate("    name: selftests (shard ${{ matrix.shard }})\n    needs: [guard]\n", "    name: selftests (shard ${{ matrix.shard }})\n"),
    "dispatch: mutation-plan no longer needs guard": mutate("    name: mutation plan (which legs have work)\n    needs: [guard]\n", "    name: mutation plan (which legs have work)\n"),
    "dispatch: one checkout loses the sha ref": mutate("          ref: ${{ github.event_name == 'workflow_dispatch' && inputs.sha || '' }}\n", "", 1),
    "dispatch: db drops its sha validation step": mutate("      - name: validate the dispatched sha (40-hex, ancestor of master)\n        if: github.event_name == 'workflow_dispatch'\n        env:\n          SHA: ${{ inputs.sha }}\n          REPO", "      - name: validate the dispatched sha (40-hex, ancestor of master)\n        if: false\n        env:\n          SHA: ${{ inputs.sha }}\n          REPO"),
    "dispatch: db validation drops the ancestor check": mutate('git merge-base --is-ancestor "$SHA" refs/remotes/origin/master || { echo "db: $SHA is not an ancestor of origin/master" >&2; exit 1; }', 'git merge-base --is-ancestor "$SHA" refs/remotes/origin/master || true'),
    "dispatch: db validation drops the 40-hex check": mutate('if ! [[ "$SHA" =~ ^[0-9a-f]{40}$ ]]; then\n            echo "db:', 'if ! [[ "$SHA" =~ ^[0-9a-f]+$ ]]; then\n            echo "db:'),
    "dispatch: db validation interpolates the sha input in run": mutate('if ! [[ "$SHA" =~ ^[0-9a-f]{40}$ ]]; then\n            echo "db:', 'if ! [[ "${{ inputs.sha }}" =~ ^[0-9a-f]{40}$ ]]; then\n            echo "db:'),
    "dispatch: db validation is continue-on-error": mutate("      - name: validate the dispatched sha (40-hex, ancestor of master)\n        if: github.event_name == 'workflow_dispatch'\n", "      - name: validate the dispatched sha (40-hex, ancestor of master)\n        if: github.event_name == 'workflow_dispatch'\n        continue-on-error: true\n"),
    "dispatch: guard job is optional (job if)": mutate("    timeout-minutes: 5\n    permissions:\n      contents: read\n", "    timeout-minutes: 5\n    if: github.event_name == 'workflow_dispatch'\n    permissions:\n      contents: read\n"),
}
check("control: an unmutated re-parse of the same text is green", problems(src) == [])
check("control: the module-rules path filter, EXECUTED on the real workflow text, is green", problems(src, execute=True) == [], str(problems(src, execute=True)))
for name, text in mutants.items():
    ex = False
    if isinstance(text, tuple):
        ex, text = True, text[1]
    if text is None or text == src:
        check("mutant anchor present and the mutation changes the file: %s" % name, False, "(stale anchor: the mutant was not built, so it proves nothing)")
        continue
    # p692: the one mutant text that was unparseable YAML (`if: !cancelled() ...` is a YAML tag) is made well-formed, so it is judged on its meaning
    text = re.sub(r"(?m)^(\s+if: )(!cancelled\(\) [^\n]*)$", r'\1"\2"', text)
    # p692 parse guard: a mutant that does not parse as YAML is a suite FAIL, never a caught mutant
    try:
        yaml.safe_load(text)
    except Exception as e:
        check("mutant parses as YAML (a parse error is a crash, not a catch): %s" % name, False, str(e)[:120])
        continue
    r = problems(text, execute=ex)
    ok_before = ok
    check("mutant RED: %s" % name, r != [], "(stayed green)")
    if ok > ok_before: print("MUTATION-RED: %s" % name)

print("pr-workflow-graph-selftest: %d ok, %d failed" % (ok, fail))
sys.exit(1 if fail else 0)
PY
