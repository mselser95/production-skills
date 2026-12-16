#!/usr/bin/env python3
# provenance: candidate; ttl: 2027-06-01; pinning: true
"""runner-dataset.py -- ACCUMULATE the per-(run, shard) runner-speed dataset beside the shard wall-time model.

CI artifacts expire, so the covariate data of notes/cycles/2026-12-14-shard-time-model.md (runner.tsv: CPU model, sha256 calibration ms)
must be copied out while it exists. One row per (run_id, shard) is APPENDED to benchmarks/runner-shards.tsv (never rewritten):
  run_id shard cpu_model calib_ms job_wall_s suite_wall_sum_s suite_wall_max_s conclusion evidence_shards
job_wall_s = the shard job's completed_at - started_at (gh api .../jobs); suite walls = the exit-0 `selftest:` lines of the shard's
results.tsv (duration_ms / 1000), summed and maximum. A (run, shard) already in the file is skipped (idempotent); a shard with no
runner.tsv (a run older than the fingerprint), no job wall or no suite line is skipped with a note on stderr, never invented.
conclusion = the master run's conclusion (success, failure or cancelled: a red or cancelled run counts when its shard finished and
uploaded its artifacts); evidence_shards = the run's EVIDENCE_SHARDS, the number of `selftests (shard N)` matrix jobs it created
(the regime: 32 or 16). A run dir without meta.json (fetched by an older version) is skipped with a note, never guessed.

usage:
  runner-dataset.py live --runs N --out FILE [--since SHA] [--repo O/R]   fetch the last N concluded master PR-workflow runs (success|failure|cancelled) into a scratch dir
                                                                          (deleted afterwards), append the new rows to FILE
  runner-dataset.py fetch DIR --runs N [--since SHA] [--repo O/R]         only download: DIR/<run>/{jobs.jsonl,results-<shard>.tsv,runner-<shard>.tsv}
  runner-dataset.py collect DIR --out FILE                                no network: append the rows of such a DIR to FILE
--since SHA keeps only runs whose head contains SHA (git merge-base --is-ancestor). Exit 0 ok, 1 bad data, 2 usage.
"""
import datetime
import io
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile

HEADER = ["run_id", "shard", "cpu_model", "calib_ms", "job_wall_s", "suite_wall_sum_s", "suite_wall_max_s", "conclusion", "evidence_shards"]


def die(msg, rc=1):
    sys.stderr.write("runner-dataset: %s\n" % msg)
    sys.exit(rc)


def note(msg):
    sys.stderr.write("note: %s\n" % msg)


def ts(s):
    return datetime.datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").timestamp()


def read_runner(path):
    """-> (cpu_model, calib_ms) from the first well-formed v1 line of a runner.tsv, else None."""
    try:
        for raw in open(path, encoding="utf-8", errors="replace"):
            f = raw.rstrip("\n").split("\t")
            if len(f) == 10 and f[0] == "v1" and f[9].isdigit() and int(f[9]) > 0 and f[4].strip():
                return f[4], int(f[9])
    except OSError:
        pass
    return None


def read_suites(path):
    su = {}
    try:
        for raw in open(path, encoding="utf-8", errors="replace"):
            f = raw.rstrip("\n").split("\t")
            if len(f) == 14 and f[0] == "v3" and f[3] == "0" and f[4].isdigit() and f[1].startswith("selftest:"):
                su[f[1]] = max(su.get(f[1], 0.0), int(f[4]) / 1000.0)
    except OSError:
        pass
    return su


def read_walls(path):
    walls = {}
    try:
        for line in open(path, encoding="utf-8"):
            if line.strip():
                j = json.loads(line)
                if j.get("c") and j.get("s"):  # a job cancelled before it ran has no wall
                    walls[j["n"].split()[-1].rstrip(")")] = ts(j["c"]) - ts(j["s"])
    except (OSError, ValueError, KeyError):
        return {}
    return walls


def existing_keys(out):
    keys = set()
    if not os.path.exists(out) or os.path.getsize(out) == 0:
        return keys
    lines = open(out, encoding="utf-8").read().split("\n")
    if lines[0].split("\t") != HEADER:
        die("%s: header is not %s" % (out, "\t".join(HEADER)))
    for i, ln in enumerate(lines[1:], 2):
        if ln:
            f = ln.split("\t")
            if len(f) != len(HEADER):
                die("%s:%d: %d columns, want %d" % (out, i, len(f), len(HEADER)))
            keys.add((f[0], f[1]))
    return keys


def rows_of(root, only=None):
    """Yield (run_id, shard, row) for every complete (run, shard) of a fetched directory; note the incomplete ones."""
    for run in sorted(os.listdir(root) if only is None else [only]):
        d = os.path.join(root, run)
        if not os.path.isdir(d):
            continue
        try:
            meta = json.load(open(os.path.join(d, "meta.json")))
            concl, evs = str(meta["conclusion"]), str(int(meta["evidence_shards"]))
        except (OSError, ValueError, KeyError, TypeError):
            note("run %s: no usable meta.json (conclusion, evidence_shards), skipped" % run)
            continue
        walls = read_walls(os.path.join(d, "jobs.jsonl"))
        shards = sorted({fn[len("results-"):-4] for fn in os.listdir(d) if fn.startswith("results-") and fn.endswith(".tsv")},
                        key=lambda s: (not s.isdigit(), int(s) if s.isdigit() else 0, s))
        for sh in shards:
            rn = read_runner(os.path.join(d, "runner-%s.tsv" % sh))
            if rn is None:
                note("run %s shard %s: no usable runner.tsv, skipped" % (run, sh))
                continue
            if sh not in walls:
                note("run %s shard %s: no job wall, skipped" % (run, sh))
                continue
            su = read_suites(os.path.join(d, "results-%s.tsv" % sh))
            if not su:
                note("run %s shard %s: no suite line, skipped" % (run, sh))
                continue
            yield run, sh, [run, sh, rn[0], str(rn[1]), "%.0f" % walls[sh], "%.1f" % sum(su.values()), "%.1f" % max(su.values()), concl, evs]


def cmd_collect(root, out, only=None, quiet=False):
    keys = existing_keys(out)
    new = []
    for run, sh, row in rows_of(root, only):
        if (run, sh) in keys:  # IDEMPOTENCE: a (run, shard) already recorded is never written twice
            continue
        keys.add((run, sh))
        new.append(row)
    if new or not os.path.exists(out) or os.path.getsize(out) == 0:
        fresh = not os.path.exists(out) or os.path.getsize(out) == 0
        os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
        with open(out, "a", encoding="utf-8") as fh:
            if fresh:
                fh.write("\t".join(HEADER) + "\n")
            for r in new:
                fh.write("\t".join(r) + "\n")
    if not quiet:
        print("runner-dataset: %d new row(s), %d (run, shard) row(s) in %s" % (len(new), len(keys), out))
    return 0


def gh(args, binary=False):
    r = subprocess.run(["gh", "api"] + args, capture_output=True)
    if r.returncode != 0:
        die("gh api %s failed: %s" % (args[0], r.stderr.decode()[:200]))
    return r.stdout if binary else r.stdout.decode()


def cmd_fetch(root, n, repo, since, known=frozenset(), on_run=None):
    import zipfile
    if not repo:
        repo = subprocess.run(["gh", "repo", "view", "--json", "nameWithOwner", "--jq", ".nameWithOwner"], capture_output=True, text=True).stdout.strip()
    if not repo:
        die("no repo (pass --repo)")
    lst = gh(["repos/%s/actions/runs?branch=master&status=completed&event=push&per_page=%d" % (repo, min(100, n)), "--jq",
              '.workflow_runs[]|select(.name=="PR" and (.conclusion=="success" or .conclusion=="failure" or .conclusion=="cancelled"))|"\\(.id) \\(.head_sha) \\(.conclusion)"']).split("\n")
    for line in [x for x in lst if x][:n]:
        rid, sha, concl = line.split()
        if rid in known:  # already in the dataset: no API calls for it
            continue
        if since and subprocess.run(["git", "merge-base", "--is-ancestor", since, sha], capture_output=True).returncode != 0:
            continue
        d = os.path.join(root, rid)
        os.makedirs(d, exist_ok=True)
        jq = '.jobs[]|select(.name|startswith("selftests (shard"))|{n:.name,s:.started_at,c:.completed_at}'
        jobs = gh(["repos/%s/actions/runs/%s/jobs?per_page=100" % (repo, rid), "--paginate", "--jq", jq])
        open(os.path.join(d, "jobs.jsonl"), "w").write(jobs)
        json.dump({"conclusion": concl, "evidence_shards": len([x for x in jobs.split("\n") if x.strip()])}, open(os.path.join(d, "meta.json"), "w"))
        for a in json.loads(gh(["repos/%s/actions/runs/%s/artifacts?per_page=100" % (repo, rid)]))["artifacts"]:
            if a["name"].startswith("shard-") and not a["expired"]:
                sh = a["name"][len("shard-"):]
                z = zipfile.ZipFile(io.BytesIO(gh(["repos/%s/actions/artifacts/%d/zip" % (repo, a["id"])], True)))
                for member, dest in (("results.tsv", "results-%s.tsv"), ("runner.tsv", "runner-%s.tsv")):
                    if member in z.namelist():
                        open(os.path.join(d, dest % sh), "wb").write(z.read(member))
        if on_run:
            on_run(rid)  # rows land per run, so a kill or a timeout keeps what was fetched
    return 0


def main(argv):
    if not argv or argv[0] not in ("live", "fetch", "collect"):
        die("usage: runner-dataset.py live|fetch|collect (see the header)", 2)
    opt = {"--runs": "10", "--out": None, "--since": None, "--repo": None}
    pos, it = [], iter(argv[1:])
    for x in it:
        if x in opt:
            opt[x] = next(it, None)
        else:
            pos.append(x)
    if not (opt["--runs"] or "").isdigit() or int(opt["--runs"]) < 1:
        die("--runs wants a positive integer", 2)
    n = int(opt["--runs"])
    if argv[0] == "collect":
        if len(pos) != 1 or not opt["--out"]:
            die("collect DIR --out FILE", 2)
        return cmd_collect(pos[0], opt["--out"])
    if argv[0] == "fetch":
        if len(pos) != 1:
            die("fetch DIR --runs N", 2)
        return cmd_fetch(pos[0], n, opt["--repo"], opt["--since"])
    if pos or not opt["--out"]:
        die("live --runs N --out FILE", 2)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))  # the scratch dir is deleted on a kill too
    scratch = tempfile.mkdtemp(prefix="runner-dataset.")
    try:
        cmd_fetch(scratch, n, opt["--repo"], opt["--since"], {k[0] for k in existing_keys(opt["--out"])},
                  lambda rid: cmd_collect(scratch, opt["--out"], rid, True))
        return cmd_collect(scratch, opt["--out"])
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
