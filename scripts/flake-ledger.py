#!/usr/bin/env python3
"""flake-ledger.py -- find suites whose verdict flipped between master runs on the SAME inputs. Never retries anything.

The repo rule is "a flake is a finding, never a retry". Retrying hides a flake; so does not looking. This reads the evidence
the CI already records (run-once.sh's results.tsv, one line per suite that really ran, with its exit code) for the last N
master runs and looks for the signature of nondeterminism in the history: the same suite, on inputs that did not change,
passed in one run and failed in another. (Method and sources: notes/papers/2026-12-13-flake-ledger.md.)

  flake-ledger.py fetch  --runs N [--cache DIR]      one `gh run download` per run NOT already cached; a finished run never changes
  flake-ledger.py build  [--cache DIR] [--out FILE]  read the cache, write the ledger and print the summary
  flake-ledger.py all    --runs N ...                fetch then build

THE EVIDENCE: shard-*/results.tsv (v3 lines: id, command, rc, ms, output-sha, utc, epoch, commit, run-attempt, cases, evidence ...),
shard-*/cache-keys.tsv (v1: suite, 12-hex digest of the suite's declared inputs, run-attempt) and fast-lines/results.tsv.
The cache holds one small file per run (runs/<run id>.tsv): a header `#run<TAB>id<TAB>sha<TAB>conclusion<TAB>created`, then
`suite<TAB>rc<TAB>key-or-dash<TAB>evidence`. A run whose artifacts are gone (expired) is cached with no lines: it is not
asked again and it observes nothing.

"SAME INPUTS" for two consecutive observations of one suite, strongest first:
  same-commit  the same commit sha (a re-run of one tree);
  key          both runs recorded the suite's input digest (cache-keys.tsv) and it is equal; different digests = different inputs;
  git-inputs   neither of the above decides, and `git diff --quiet A B -- <the suite's pathspecs of suite-inputs.tsv>` is empty.
               A suite with no row, or the row `.`, is keyed on the whole tree. A commit git cannot see is NOT the same inputs.
An observation chain is cut wherever the inputs are not the same. Inside one chain, a PASS and a FAIL are a flake: a red
that is followed by a green only because the suite's inputs changed in between is a fix, and a failure with no green
counterpart on the same inputs is a failure, not evidence of nondeterminism. The ledger lists only the first kind.

THE CASE column: results.tsv is per suite, not per case. The case is the `FAIL ...` text of the failing line's evidence when
it has one, else `-` (the whole suite). A flip is attributed to the case of the failing side.
"""
import argparse
import collections
import json
import os
import subprocess
import sys

HEADER = "suite\tcase\tfirst_seen\tlast_seen\tflips\truns\tbasis\tevidence_run_ids"


def die(msg, code=2):
    print("flake-ledger: " + msg, file=sys.stderr)
    sys.exit(code)


def default_cache():
    return os.path.join(os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"), "flake-ledger")


def case_of(evidence):
    ev = evidence.strip()
    i = ev.find("FAIL")
    if i < 0:
        return "-"
    return " ".join(ev[i:i + 80].split()) or "-"


def parse_downloaded(root):
    """root = a directory of downloaded artifacts -> [(suite, rc:int, key|'-', evidence)]. Malformed lines are skipped."""
    keys = {}
    for dp, _dn, fns in os.walk(root):
        if "cache-keys.tsv" in fns:
            with open(os.path.join(dp, "cache-keys.tsv"), errors="replace") as f:
                for ln in f:
                    c = ln.rstrip("\n").split("\t")
                    if len(c) >= 3 and c[0] == "v1":
                        keys[c[1]] = c[2]
    out = []
    for dp, _dn, fns in sorted(os.walk(root)):
        if "results.tsv" not in fns:
            continue
        with open(os.path.join(dp, "results.tsv"), errors="replace") as f:
            for ln in f:
                c = ln.rstrip("\n").split("\t")
                if len(c) < 5 or c[0] != "v3":  # MUT:anyversion
                    continue
                try:
                    rc = int(c[3])
                except ValueError:
                    continue
                sid = c[1][len("selftest:"):] if c[1].startswith("selftest:") else c[1]
                ev = c[11] if len(c) > 11 else ""
                out.append((sid, rc, keys.get(sid, "-"), ev.replace("\t", " ")))
    return out


def write_run(cache, run_id, sha, conclusion, created, lines):
    d = os.path.join(cache, "runs")
    os.makedirs(d, exist_ok=True)
    tmp = os.path.join(d, ".%s.tmp" % run_id)
    with open(tmp, "w") as f:
        f.write("#run\t%s\t%s\t%s\t%s\n" % (run_id, sha, conclusion, created))
        for sid, rc, key, ev in lines:
            f.write("%s\t%d\t%s\t%s\n" % (sid, rc, key, ev.replace("\t", " ").replace("\n", " ")))
    os.replace(tmp, os.path.join(d, "%s.tsv" % run_id))


def read_runs(cache):
    runs = []
    d = os.path.join(cache, "runs")
    if not os.path.isdir(d):
        return runs
    for fn in sorted(os.listdir(d)):
        if not fn.endswith(".tsv") or fn.startswith("."):
            continue
        with open(os.path.join(d, fn)) as f:
            head = f.readline().rstrip("\n").split("\t")
            if len(head) < 5 or head[0] != "#run":
                continue
            obs = []
            for ln in f:
                c = ln.rstrip("\n").split("\t")
                if len(c) < 3:
                    continue
                try:
                    obs.append((c[0], int(c[1]), c[2], c[3] if len(c) > 3 else ""))
                except ValueError:
                    continue
        runs.append({"id": head[1], "sha": head[2], "conclusion": head[3], "created": head[4], "obs": obs})
    runs.sort(key=lambda r: (r["created"], r["id"]))
    return runs


def load_inputs(path):
    specs = {}
    if path and os.path.isfile(path):
        with open(path) as f:
            for ln in f:
                if ln.startswith("#") or not ln.strip():
                    continue
                c = ln.rstrip("\n").split("\t")
                specs[c[0]] = [p for p in c[1:] if p] or ["."]
    return specs


class Same:
    """Are two observations of one suite on the same inputs? Answers are cached per (suite, sha, sha)."""

    def __init__(self, repo, specs):
        self.repo, self.specs, self.memo = repo, specs, {}

    def __call__(self, suite, a, b):
        if a["sha"] == b["sha"]:
            return "same-commit"  # MUT:nosamecommit
        if a["key"] != "-" and b["key"] != "-":
            return "key" if a["key"] == b["key"] else None  # MUT:keyignored
        ps = tuple(self.specs.get(suite) or ["."])
        k = (ps, a["sha"], b["sha"])  # suites with one pathspec list share the answer
        if k not in self.memo:
            self.memo[k] = self._git(ps, a["sha"], b["sha"])
        return "git-inputs" if self.memo[k] else None  # MUT:gitalways

    def _git(self, ps, x, y):
        if not self.repo:
            return False
        ps = list(ps)
        try:
            r = subprocess.run(["git", "-C", self.repo, "diff", "--quiet", x, y, "--"] + ps,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
        except (OSError, subprocess.SubprocessError):
            return False
        return r.returncode == 0


def analyse(runs, same):
    """-> (ledger rows dict, stats). Segments are cut where inputs differ; a flip needs a pass and a fail in one segment."""
    per = collections.defaultdict(list)
    for r in runs:
        for sid, rc, key, ev in r["obs"]:
            per[sid].append({"run": r["id"], "sha": r["sha"], "created": r["created"], "rc": rc, "key": key, "ev": ev})
    ledger = {}
    st = {"suites": len(per), "observations": sum(len(v) for v in per.values()), "failed_no_green": 0, "cut_flips": 0, "blind": 0}
    for sid, obs in sorted(per.items()):
        segs, cur, basis = [], [], set()
        for o in obs:
            if cur:
                why = same(sid, cur[-1], o)
                if why is None:
                    if (cur[-1]["rc"] == 0) != (o["rc"] == 0):
                        st["cut_flips"] += 1  # a verdict change the inputs may explain: shown, never counted as a flake
                    segs.append((cur, basis))
                    cur, basis = [], set()
                else:
                    basis.add(why)
            cur.append(o)
        if cur:
            segs.append((cur, basis))
        for seg, bs in segs:
            verdicts = {o["rc"] == 0 for o in seg}
            if verdicts != {True, False}:
                if verdicts == {False}:
                    st["failed_no_green"] += 1
                continue
            for i in range(1, len(seg)):
                p, q = seg[i - 1], seg[i]
                if (p["rc"] == 0) == (q["rc"] == 0):  # MUT:passpassflip
                    continue
                bad = q if q["rc"] != 0 else p
                row = ledger.setdefault((sid, case_of(bad["ev"])), {"first": q["created"], "last": p["created"], "flips": 0,
                                                                  "runs": set(), "basis": set(), "ids": collections.OrderedDict()})
                row["flips"] += 1
                row["first"] = min(row["first"], p["created"])
                row["last"] = max(row["last"], q["created"])
                row["basis"] |= bs
                for o in (p, q):
                    row["runs"].add(o["run"])
                    row["ids"].setdefault(("fail:" if o["rc"] != 0 else "pass:") + o["run"], 1)
    return ledger, st


def render(ledger, st, runs):
    lines = ["# flake ledger: suites whose verdict flipped between master runs on the SAME inputs (scripts/flake-ledger.py).",
             "# Evidence only: nothing was retried. A row is a finding to root-cause, not a suite to skip.",
             "# window: %d runs (%s .. %s), %d suites observed, %d observations; %d suites failed with no green counterpart (not counted)."
             % (len(runs), runs[0]["id"] if runs else "-", runs[-1]["id"] if runs else "-", st["suites"], st["observations"],
                st["failed_no_green"]),
             "# %d verdict change(s) across a change of inputs (a fix or a regression, not counted); %d observed suites declare no narrower"
             " input than the whole tree (`.`), so only a re-run of the SAME commit or a recorded digest can show a flake in them."
             % (st["cut_flips"], st["blind"]),
             "# flaky (suite, case) rows: %d" % len(ledger), HEADER]
    for (sid, case), r in sorted(ledger.items()):
        lines.append("\t".join([sid, case, r["first"], r["last"], str(r["flips"]), str(len(r["runs"])), ",".join(sorted(r["basis"])),
                                ";".join(r["ids"])]))
    return "\n".join(lines) + "\n"


def gh(*args):
    r = subprocess.run(["gh"] + list(args), capture_output=True, text=True, timeout=300)
    if r.returncode != 0:
        die("gh %s failed: %s" % (args[0], r.stderr.strip()[:300]), 1)
    return r.stdout


def cmd_fetch(a):
    cache = a.cache
    listing = json.loads(gh("run", "list", "-w", a.workflow, "-b", a.branch, "-e", "push", "-L", str(a.runs),
                            "--json", "databaseId,headSha,conclusion,createdAt,status"))
    todo = [r for r in listing if r["status"] == "completed"
            and not os.path.exists(os.path.join(cache, "runs", "%d.tsv" % r["databaseId"]))]
    print("flake-ledger: %d runs listed, %d to download (the rest are cached)" % (len(listing), len(todo)), file=sys.stderr)
    os.makedirs(cache, exist_ok=True)
    for r in todo:
        import tempfile
        with tempfile.TemporaryDirectory(dir=cache, prefix=".dl-") as d:
            root = os.path.join(d, "x")
            os.mkdir(root)
            p = subprocess.run(["gh", "run", "download", str(r["databaseId"]), "-D", root, "-p", "shard-*", "-p", "fast-lines"],
                               capture_output=True, text=True, timeout=500)
            if p.returncode != 0 and "no valid artifacts" not in p.stderr:
                die("download of run %d failed: %s" % (r["databaseId"], p.stderr.strip()[:200]), 1)
            write_run(cache, r["databaseId"], r["headSha"], r["conclusion"] or "-", r["createdAt"], parse_downloaded(root))


def cmd_build(a):
    runs = read_runs(a.cache)
    if a.max_runs:
        runs = runs[-a.max_runs:]
    specs = load_inputs(a.inputs or os.path.join(a.repo, "benchmarks", "suite-inputs.tsv"))
    ledger, st = analyse(runs, Same(a.repo, specs))
    seen = {sid for r in runs for sid, _rc, _k, _e in r["obs"]}
    st["blind"] = sum(1 for sid in seen if specs.get(sid, ["."]) == ["."])
    text = render(ledger, st, runs)
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    with open(a.out, "w") as f:
        f.write(text)
    print("\n".join(l for l in text.splitlines() if l.startswith("#")))
    for (sid, case), r in sorted(ledger.items()):
        print("FLAKE %s [%s]: %d flip(s) over %d run(s), basis %s" % (sid, case, r["flips"], len(r["runs"]), ",".join(sorted(r["basis"]))))
    print("flake-ledger: %d flaky row(s) -> %s" % (len(ledger), a.out))


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("fetch", "build", "all"):
        p = sub.add_parser(name)
        p.add_argument("--cache", default=default_cache())
        p.add_argument("--runs", type=int, default=40)
        p.add_argument("--workflow", default="pr.yaml")
        p.add_argument("--branch", default="master")
        p.add_argument("--repo", default=".")
        p.add_argument("--inputs", default="")
        p.add_argument("--out", default="benchmarks/flake-ledger.tsv")
        p.add_argument("--max-runs", type=int, default=0, help="build: only the newest K cached runs")
    a = ap.parse_args(argv)
    if a.cmd in ("fetch", "all"):
        cmd_fetch(a)
    if a.cmd in ("build", "all"):
        cmd_build(a)


if __name__ == "__main__":
    main(sys.argv[1:])
