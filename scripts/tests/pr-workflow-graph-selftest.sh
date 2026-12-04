#!/usr/bin/env bash
# pr-workflow-graph-selftest.sh -- the job graph of .github/workflows/pr.yaml is wired fail-closed:
#   * `gates` (the required check) needs exactly selftests, eval, fast, attest, runs on !cancelled() and its
#     "every needed job succeeded" step names exactly that set;
#   * `attest` needs exactly selftests, fast, with the same kind of check naming exactly that set;
#   * `eval` is a matrix whose legs are exactly the Makefile's EVAL_PARTS plus `extras` (a part left out of the matrix is never run);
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

def problems(text):
    p = []
    try:
        wf = yaml.safe_load(text)
    except Exception as e:
        return ["unparseable: %s" % e]
    jobs = wf.get("jobs", {})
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
    want = {"gates": {"selftests", "eval", "fast", "attest"}, "attest": {"selftests", "fast"}}
    for j, w in want.items():
        if needs(j) != w:
            p.append("%s.needs is %s, want %s" % (j, sorted(needs(j)), sorted(w)))
        if literal(j) != w:
            p.append("%s: the success check names %s, want %s" % (j, sorted(literal(j) or []), sorted(w)))
        if str(jobs[j].get("if", "")) != "${{ !cancelled() }}":
            p.append("%s: if must be exactly ${{ !cancelled() }}, is %r" % (j, jobs[j].get("if")))
    if "name" in jobs["gates"]:
        p.append("gates must keep the default job name (the required check keys on it)")
    # the eval job is a matrix over the harness's parts (S24): exactly the Makefile's EVAL_PARTS plus `extras`, each run by `make eval-leg`
    legs = ((jobs["eval"].get("strategy") or {}).get("matrix") or {}).get("leg")
    if not isinstance(legs, list) or sorted(legs) != sorted(EVAL_PARTS + ["extras"]) or len(set(legs)) != len(legs):
        p.append("eval: matrix.leg is %r, want exactly the Makefile EVAL_PARTS %s + extras" % (legs, EVAL_PARTS))
    if "make eval-leg LEG=${{ matrix.leg }}" not in runs("eval"):
        p.append("eval: the step must run `make eval-leg LEG=${{ matrix.leg }}`")
    if "make check-fast" not in runs("fast"):
        p.append("fast does not run make check-fast")
    # the db job is a two-leg matrix (plain, timescale), fail-fast off, whose leg reaches make through DB_VARIANT
    _dbs = jobs["db"].get("strategy") or {}
    if (_dbs.get("matrix") or {}).get("variant") != ["plain", "timescale"] or _dbs.get("fail-fast") is not False:
        p.append("db: strategy must be fail-fast false over exactly the variants plain and timescale, got %r" % (_dbs,))
    if (jobs["db"].get("env") or {}).get("DB_VARIANT") != "${{ matrix.variant }}":
        p.append("db: env DB_VARIANT must be ${{ matrix.variant }}")
    # the shard count: matrix.shard is exactly 0..N-1 and `selftests` and `attest` carry the same EVIDENCE_SHARDS = N
    _sh = ((jobs["selftests"].get("strategy") or {}).get("matrix") or {}).get("shard")
    _ns = [str((jobs[j].get("env") or {}).get("EVIDENCE_SHARDS")) for j in ("selftests", "attest")]
    if not isinstance(_sh, list) or _sh != list(range(len(_sh))) or _ns != [str(len(_sh))] * 2:
        p.append("selftests: matrix.shard %r and EVIDENCE_SHARDS %r (selftests, attest) do not agree" % (_sh, _ns))
    if "make check-fast" in runs("attest") or "make check-fast" in runs("gates"):
        p.append("check-fast would run twice")
    if "make check-fast" not in runs("scaffold"):
        p.append("scaffold lost its own `make check-fast`")
    if str(jobs["attest"].get("env", {}).get("EVIDENCE_PRE_MAIN_FROM_LINES")) != "1":
        p.append("attest lacks EVIDENCE_PRE_MAIN_FROM_LINES=1 (a missing check-fast line would be re-executed there)")
    if not any(u.startswith("actions/upload-artifact") and w.get("name") == "fast-lines" and w.get("include-hidden-files") is True
               for u, w in uses("fast")):
        p.append("fast does not upload fast-lines with include-hidden-files: true (.evidence is a hidden dir)")
    if not any(u.startswith("actions/download-artifact") and w.get("name") == "fast-lines" for u, w in uses("attest")):
        p.append("attest does not download fast-lines")
    if "make evidence" not in runs("attest"):
        p.append("attest does not run make evidence")
    if "/fast/results.tsv" not in runs("attest"):
        p.append("attest does not merge the fast lines")
    return p

ok = fail = 0
def check(name, cond, detail=""):
    global ok, fail
    if cond:
        ok += 1; print("  ok   %s" % name)
    else:
        fail += 1; print("  FAIL %s %s" % (name, detail))

base = problems(src)
check("real pr.yaml: the graph is wired", base == [], str(base))

def mutate(old, new, count=1):
    assert src.count(old) >= 1, "mutation anchor not found: %r" % old
    return src.replace(old, new, count)

mutants = {
    "eval matrix misses a part (rows)": mutate("leg: [adapters, core, rows, extras]", "leg: [adapters, core, extras]"),
    "eval matrix misses the extras leg": mutate("leg: [adapters, core, rows, extras]", "leg: [adapters, core, rows]"),
    "eval matrix names a part the Makefile lacks": mutate("leg: [adapters, core, rows, extras]", "leg: [adapters, core, rows, extras, ghost]"),
    "eval leg ignores the matrix": mutate("make eval-leg LEG=${{ matrix.leg }}", "make eval-leg LEG=core"),
    "db matrix loses the timescale leg": mutate("variant: [plain, timescale]", "variant: [plain]"),
    "db matrix loses the plain leg": mutate("variant: [plain, timescale]", "variant: [timescale]"),
    "db matrix turns fail-fast on": mutate("      fail-fast: false\n      matrix:\n        variant:", "      fail-fast: true\n      matrix:\n        variant:"),
    "db legs ignore the matrix": mutate("DB_VARIANT: ${{ matrix.variant }}", "DB_VARIANT: plain"),
    "selftests matrix loses a shard": mutate("shard: [0, 1, 2, 3, 4, 5, 6, 7]", "shard: [0, 1, 2, 3, 4, 5, 6]"),
    "selftests EVIDENCE_SHARDS disagrees with the matrix": mutate('EVIDENCE_SHARDS: "8"', 'EVIDENCE_SHARDS: "6"'),
    "attest EVIDENCE_SHARDS disagrees with the matrix": mutate('timeout-minutes: 20\n    env:\n      EVIDENCE_SHARDS: "8"', 'timeout-minutes: 20\n    env:\n      EVIDENCE_SHARDS: "6"'),
    "gates.needs drops fast": mutate("needs: [selftests, eval, fast, attest]", "needs: [selftests, eval, attest]"),
    "gates.needs drops attest": mutate("needs: [selftests, eval, fast, attest]", "needs: [selftests, eval, fast]"),
    "gates.needs drops eval": mutate("needs: [selftests, eval, fast, attest]", "needs: [selftests, fast, attest]"),
    "gates success check forgets fast": mutate('{"selftests", "eval", "fast", "attest"}', '{"selftests", "eval", "attest"}'),
    "attest.needs drops fast": mutate("needs: [selftests, fast]", "needs: [selftests]"),
    "attest success check forgets fast": mutate('{"selftests", "fast"}', '{"selftests"}'),
    "gates loses if !cancelled()": mutate("needs: [selftests, eval, fast, attest]\n    if: ${{ !cancelled() }}", "needs: [selftests, eval, fast, attest]"),
    "gates if becomes `!cancelled() && false`": mutate("needs: [selftests, eval, fast, attest]\n    if: ${{ !cancelled() }}", "needs: [selftests, eval, fast, attest]\n    if: ${{ !cancelled() && false }}"),
    "attest loses if !cancelled()": mutate("needs: [selftests, fast]\n    if: ${{ !cancelled() }}", "needs: [selftests, fast]"),
    "scaffold loses its make check-fast": mutate("stamp-template-provenance.sh\n          make check-fast\n", "stamp-template-provenance.sh\n"),
    "fast-lines upload loses include-hidden-files": mutate("path: .evidence/results.tsv\n          include-hidden-files: true", "path: .evidence/results.tsv"),
    "attest loses the strict split-mode env": mutate('EVIDENCE_PRE_MAIN_FROM_LINES: "1"', 'EVIDENCE_PRE_MAIN_FROM_LINES: "0"'),
    "fast stops running check-fast": mutate("          make check-fast\n", "          true\n"),
    "fast stops uploading its lines": mutate("name: fast-lines\n          path: .evidence/results.tsv", "name: fast-lines-x\n          path: .evidence/results.tsv"),
    "attest stops merging the fast lines": mutate('f="$RUNNER_TEMP/fast/results.tsv"', 'f="$RUNNER_TEMP/none/results.tsv"'),
}
check("control: an unmutated re-parse of the same text is green", problems(src) == [])
for name, text in mutants.items():
    assert text != src, name
    r = problems(text)
    check("mutant RED: %s" % name, r != [], "(stayed green)")

print("pr-workflow-graph-selftest: %d ok, %d failed" % (ok, fail))
sys.exit(1 if fail else 0)
PY
