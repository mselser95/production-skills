#!/usr/bin/env python3
"""regrade.py <results.jsonl> <out.jsonl>   re-grade the KEPT answers of a run with the CURRENT graders, no model call (p296).

For every row of <results.jsonl> it takes <results minus .jsonl>/cells/.<cell>.raw (the answer as the grader read it; run.sh keeps it by
default, EVAL_KEEP_RAW=0 turns that off) or, for an older run, the scrubbed <cell>.txt (a NOTE: the scrub may change what a check sees),
builds a fresh workdir from the task's fixture (lib/workdir.sh), runs the task's grade.sh and writes the row with `metrics` and `pass`
recomputed (pass = grader exit 0 and the host row was ok) to <out.jsonl>, its provenance.grader_digest(s) stamped with the current grader and the
original digest kept in `regraded_from` (p343), which report.py reads. A row without a kept answer is copied
unchanged and counted. Exit 0 ok, 2 usage.  Never overwrites <out.jsonl>."""
import json, os, re, subprocess, sys, tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib"))
import provenance  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))


def cell_name(*parts):   # the same injective percent-encoding as run.sh
    return "__".join(re.sub(r"[^A-Za-z0-9.-]", lambda m: "".join("%%%02X" % b for b in m.group(0).encode()), p) for p in parts)


def main(argv):
    if len(argv) != 2 or os.path.exists(argv[1]):
        print(__doc__, file=sys.stderr); return 2
    src, dst = argv
    cells = (src[:-6] if src.endswith(".jsonl") else src + ".run") + "/cells"
    tasks = {}
    corpus = os.environ.get("REGRADE_CORPUS") or os.path.join(HERE, "corpus")   # the selftest points it at a fixture corpus
    for sk in os.listdir(corpus):
        for t in os.listdir(os.path.join(corpus, sk)):
            if os.path.isfile(os.path.join(corpus, sk, t, "grade.sh")):
                tasks[(sk, t)] = os.path.join(corpus, sk, t)
    n = missing = 0
    with open(src) as f, open(dst, "x") as out, tempfile.TemporaryDirectory(prefix="regrade.", dir=os.environ.get("TMPDIR")) as tmp:
        for line in f:
            if not line.strip():
                continue
            r = json.loads(line)
            base = os.path.join(cells, cell_name(str(r["task"]), str(r["arm"]), str(r["rep"])))
            ans = next((p for p in (os.path.join(os.path.dirname(base), "." + os.path.basename(base) + ".raw"), base + ".txt") if os.path.isfile(p)), None)
            td = tasks.get((r.get("skill"), r["task"]))
            if not ans or not td or r.get("error"):
                missing += 1; out.write(json.dumps(r, sort_keys=True) + "\n"); continue
            w = os.path.join(tmp, "w%d" % n); n += 1
            if subprocess.run(["bash", "-c", 'source "$1/lib/workdir.sh" && eval_mkworkdir "$2" "$3"', "x", HERE, td, w], capture_output=True).returncode:
                missing += 1; out.write(json.dumps(r, sort_keys=True) + "\n"); continue
            g = subprocess.run(["bash", os.path.join(td, "grade.sh"), w, ans], capture_output=True, text=True, cwd=tmp)
            try:
                m = json.loads([l for l in g.stdout.splitlines() if l.strip()][-1])
            except (IndexError, ValueError):
                m = None
            if g.returncode in (0, 1) and isinstance(m, dict):
                r = dict(r, metrics=m, **{"pass": g.returncode == 0 and r.get("exit") == 0 and not r.get("timed_out")})
                # p343: the row now carries the CURRENT grader's digest; the one it was first graded with stays in regraded_from
                old = r.get("provenance") if isinstance(r.get("provenance"), dict) else {}
                digs = provenance.grader_digests(corpus, "%s/%s" % (r.get("skill"), r["task"]))
                r["regraded_from"] = old.get("grader_digest")
                r["provenance"] = dict(old, grader_digests=digs, grader_digest=provenance.combined(digs), regraded=True)
            out.write(json.dumps(r, sort_keys=True) + "\n")
    print("regrade: %d re-graded, %d copied unchanged (no kept answer / error row / not gradable)" % (n, missing), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
