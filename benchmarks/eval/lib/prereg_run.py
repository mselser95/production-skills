#!/usr/bin/env python3
"""prereg_run.py -- the decision logic of run-prereg.sh (stdlib only, no network, no model call).  The shell runs cells; THIS file decides, from the
append-only results log alone, what happens next, so a re-run resumes from the log and never re-pays a cell.

  plan <prereg.yaml> <results.jsonl> --cap USD [--offset USD]
        one line on stdout:
          RUN<TAB><skill>/<task><TAB><arm><TAB><rep>            the next cell to pay for
          STOP<TAB><CODE><TAB><verdict line>                    CODE: EFFICACY | FUTILITY | FINAL | EXHAUSTED | CAP
  info <prereg.yaml>                    one TAB-separated line: tasks(comma) n arms(comma) host second-arm cost_estimate_usd
  spent <prereg.yaml> <results.jsonl>   the log's spend, 4 decimals (lib/spent.py's rule: a missing cost counts at the task's max_budget_usd)
  prefix snap <file>                  prints "<size> <sha256>" of the file as it is now (missing file = "0 <sha of empty>")
  prefix verify <file> <size> <sha>   exit 0 iff the first <size> bytes of the file still hash to <sha> (the log only ever grew), else 1
  prefix check <file> <size> <sha>    verify, and on success print the file's NEW "<size> <sha>" (one process per cell); exit 1 on a changed prefix

Design (the prereg's own, benchmarks/eval/prereg/2026-12-21-heldout-skill-vs-superpowers.yaml): arms [A, B] = [skill, ext-X], n 1, tasks in the
frozen order. A pair = the two cells of one task; the arm that goes first alternates per pair (even index: A first). A cell is DONE when a row of the
log carries a verdict (no `error`, metrics.behaviour_pass a boolean). A cell with no verdict is re-run ONCE; a second failure makes the cell DEAD and its
pair SKIPPED (logged by the final line, never counted as a tie, never replaced). Completed pairs are fed in the run order as "<B> <A>" (0/1) so w = A
(skill) passes and B fails; the looks are sequential_mcnemar.LOOKS cut to the pool: (25, 50, 75, N) with N = min(len(tasks), 96) and the shipped
bounds, the last bound on the last look. Spend: the log's actual cost_usd (a missing cost counts at the task's max_budget_usd, lib/spent.py's rule)
plus --offset (what earlier runs of the prereg spent that this log does not hold); the next cell starts only when spent + est <= cap, where est =
max(prereg cost_estimate_usd / cells, mean observed cost_usd of the log's verdict rows once there are 4).
"""
import hashlib
import importlib.util
import json
import math
import os
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
EVAL = os.path.dirname(HERE)
MAX_N = 96
MIN_OBSERVED = 4


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def rows_of(path):
    out = []
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                try:
                    r = json.loads(line)
                except ValueError:
                    continue
                if isinstance(r, dict):
                    out.append(r)
    except FileNotFoundError:
        pass
    return out


def has_verdict(r):
    m = r.get("metrics")
    return not r.get("error") and isinstance(m, dict) and isinstance(m.get("behaviour_pass"), bool)


def num_cost(r):
    c = r.get("cost_usd")
    return float(c) if isinstance(c, (int, float)) and not isinstance(c, bool) and math.isfinite(c) and c >= 0 else None


def schedule(sm, n_tasks):
    n = min(n_tasks, MAX_N)
    looks = tuple(x for x in sm.LOOKS[:-1] if x < n) + (n,)
    bounds = tuple(sm.BOUNDS[:len(looks) - 1]) + (sm.BOUNDS[-1],)
    return looks, bounds


def verdict_text(sm, code, n, w, l, looks, extra=""):
    p = sm.pvalue(w, l)
    if code == "EFFICACY":
        head = "SUPPORTED" if w > l else "NOT SUPPORTED (superpowers ahead)"
    elif code in ("FUTILITY", "FINAL"):
        head = "NOT SUPPORTED"
    elif code == "EXHAUSTED":
        head = "NOT SUPPORTED (the pairs ran out before the last look)"
    else:
        head = "NO DECISION (spend cap reached before a stop)"
    return "VERDICT: %s -- %s at pairs=%d w=%d l=%d diff=%d p=%.6f looks=%s%s" % (
        head, code, n, w, l, w - l, p, "/".join(str(x) for x in looks), extra)


def log_spent(d, rows):
    cap_of = {}
    for t in d["tasks"]:
        try:
            cap_of[t.split("/", 1)[1]] = float(json.load(open(os.path.join(EVAL, "corpus", t, "task.json")))["max_budget_usd"])
        except (OSError, ValueError, KeyError):
            raise ValueError("task %s has no readable max_budget_usd" % t)
    worst = max(cap_of.values())
    s = 0.0
    for r in rows:
        c = num_cost(r)
        s += c if c is not None else cap_of.get(r.get("task"), worst)
    return s


def plan(prereg_path, log, cap, offset):
    pre = _load("prereg", os.path.join(HERE, "prereg.py"))
    sm = _load("sequential_mcnemar", os.path.join(EVAL, "sequential_mcnemar.py"))
    d = pre.parse(prereg_path)
    if d["host"] != "claude" or d["contrast"] != "arm" or len(d["arms"]) != 2 or d["n"] != 1:
        raise pre.Refused("run-prereg runs a two-arm paired contrast on host claude with n 1 (this prereg: host %s, contrast %s, arms %s, n %s)" % (
            d["host"], d["contrast"], d["arms"], d["n"]))
    try:
        est0 = float(d["cost_estimate_usd"]) / (len(d["tasks"]) * int(d.get("cost_arms") or 2))
    except (KeyError, ValueError):
        raise pre.Refused("the prereg states no cost_estimate_usd: the per-cell cost estimate cannot be computed")
    arm_a, arm_b = d["arms"]
    looks, bounds = schedule(sm, len(d["tasks"]))
    sm.LOOKS, sm.BOUNDS = looks, bounds
    rows = rows_of(log)
    spent = offset + log_spent(d, rows)
    costs = [num_cost(r) for r in rows if has_verdict(r) and num_cost(r) is not None]
    est = max(est0, sum(costs) / len(costs)) if len(costs) >= MIN_OBSERVED else est0

    def cell(skill, task, arm):
        rs = [r for r in rows if r.get("skill") == skill and r.get("task") == task and r.get("arm") == arm]
        v = [r for r in rs if has_verdict(r)]
        if v:
            return "done", 1 if v[-1]["metrics"]["behaviour_pass"] else 0
        return ("dead" if len(rs) >= 2 else "todo"), None

    seq, skipped, todo = [], [], None
    for i, t in enumerate(d["tasks"]):
        skill, task = t.split("/", 1)
        order = (arm_a, arm_b) if i % 2 == 0 else (arm_b, arm_a)
        st = {a: cell(skill, task, a) for a in order}
        if any(s[0] == "dead" for s in st.values()):
            skipped.append(t)
            continue
        if all(s[0] == "done" for s in st.values()):
            a, b = st[arm_a][1], st[arm_b][1]
            seq.append("w" if (a, b) == (1, 0) else "l" if (a, b) == (0, 1) else "t")   # w: A (skill) passes and B fails
            continue
        if todo is None:
            nxt = next(a for a in order if st[a][0] == "todo")
            todo = (t, nxt)
    v, n, w, l, k, _ign = sm.replay(seq)
    extra = " spent=%.4f skipped=%d" % (spent, len(skipped))
    if v != "CONTINUE":
        code = v.split("-")[-1]   # STOP-EFFICACY | STOP-FUTILITY | FINAL
        return "STOP\t%s\t%s" % (code, verdict_text(sm, code, n, w, l, looks, extra))
    if todo is None:
        return "STOP\tEXHAUSTED\t" + verdict_text(sm, "EXHAUSTED", n, w, l, looks, extra)
    if spent + est > cap + 1e-9:
        return "STOP\tCAP\t" + verdict_text(sm, "CAP", n, w, l, looks, extra + " est_cell=%.4f cap=%.2f" % (est, cap))
    return "RUN\t%s\t%s\t1" % todo


def main(argv):
    try:
        if argv[:1] == ["plan"]:
            pre = _load("prereg", os.path.join(HERE, "prereg.py"))
            rest = argv[3:]
            opts = {}
            while rest:
                if rest[0] in ("--cap", "--offset") and len(rest) > 1:
                    opts[rest[0]] = pre.ascii_num(rest[1], rest[0]); rest = rest[2:]
                else:
                    raise ValueError("unknown argument %s" % rest[0])
            if "--cap" not in opts:
                raise ValueError("plan needs --cap")
            print(plan(argv[1], argv[2], opts["--cap"], opts.get("--offset", 0.0)))
            return 0
        if argv[:1] == ["info"] and len(argv) == 2:
            d = _load("prereg", os.path.join(HERE, "prereg.py")).parse(argv[1])
            print("\t".join([",".join(d["tasks"]), str(d["n"]), ",".join(d["arms"]), d["host"], d["arms"][-1], str(d.get("cost_estimate_usd", ""))]))
            return 0
        if argv[:1] == ["spent"] and len(argv) == 3:
            print("%.4f" % log_spent(_load("prereg", os.path.join(HERE, "prereg.py")).parse(argv[1]), rows_of(argv[2])))
            return 0
        if argv[:2] == ["prefix", "snap"] and len(argv) == 3:
            data = b""
            if os.path.exists(argv[2]):
                data = open(argv[2], "rb").read()
            print(len(data), hashlib.sha256(data).hexdigest())
            return 0
        if argv[:2] == ["prefix", "verify"] and len(argv) == 5:
            size = int(argv[3])
            data = open(argv[2], "rb").read() if os.path.exists(argv[2]) else b""
            ok = len(data) >= size and hashlib.sha256(data[:size]).hexdigest() == argv[4]
            return 0 if ok else 1
        if argv[:2] == ["prefix", "check"] and len(argv) == 5:
            size = int(argv[3])
            data = open(argv[2], "rb").read() if os.path.exists(argv[2]) else b""
            if not (len(data) >= size and hashlib.sha256(data[:size]).hexdigest() == argv[4]):
                return 1
            print(len(data), hashlib.sha256(data).hexdigest())
            return 0
        raise ValueError("usage: plan <prereg> <log> --cap USD [--offset USD] | prefix snap <file> | prefix verify <file> <size> <sha>")
    except (ValueError, OSError) as e:
        print("prereg_run: %s" % e, file=sys.stderr)
        return 2
    except Exception as e:  # noqa: BLE001  (prereg.Refused and friends: a refusal, never a traceback)
        print("prereg_run: REFUSED -- %s" % e, file=sys.stderr)
        return 3


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
