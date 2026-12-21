#!/usr/bin/env python3
"""estimate_cost.py -- a per-family cost estimate for a preregistered paid run, from a past results.jsonl (p385).

  estimate_cost.py estimate <prereg.yaml> <results.jsonl> [--arms N] [--margin M] [--cap C] [--json] [--partial]
  estimate_cost.py check    <prereg.yaml> <results.jsonl> [--arms N] [--margin M] [--cap C] [--stated USD]
  estimate_cost.py gate     <prereg.yaml> <results.jsonl> --run-cap USD [--arms N] [--margin M] [--cap C] [--ledger L] [--est-file F]   (ext-ab.sh's run gate)

FAMILY = <corpus skill>:<scaffold|other>, read off the history row of the task (rows carry `skill` and `kind`). Per family: cells = tasks x arms x n,
mean-based = cells x mean cell cost x margin, p90-based = cells x p90 (nearest rank) x margin. A cell with a None/missing cost (a timeout) is
counted at the cap C (default 2.0, the per-task max_budget_usd) -- never 0 -- and reported as cost-unknown. A task with NO history is REFUSED
(exit 2): there is nothing to estimate it from. `check` compares the prereg's stated cost (key cost_estimate_usd, or --stated) to the p90
total: it must be >= it, or the prereg must carry cost_reason. `gate` REFUSES (exit 2) unless the p90 estimate <= --run-cap (the run's cap), and
refuses when the estimate cannot be computed; with --ledger L the gate is prior_spend(L) + p90 estimate <= --run-cap (lib/ledger.py), and --est-file F gets the estimate for the run-start record.
--cap must be finite and > 0, --margin finite and >= 1.0 (never a discount), --run-cap finite and > 0, else exit 2. A family used by the prereg needs >= 3 history rows (MIN_HISTORY) else exit 2;
history rows are keyed by (skill, task) and rows disagreeing on a task's family are refused. A negative/NaN/Infinity history cost counts at the cap (cost-invalid); retry rows all count (safe side). Exit 0 ok | 1 under-estimate | 2 refused (no history / no stated cost / bad input).
"""
import json
import math
import os
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib"))
import prereg  # noqa: E402
import ledger as spend_ledger  # noqa: E402

CAP, MARGIN = 2.0, 1.2
# MIN_HISTORY: rows a family needs in the history before its p90 means anything. Nearest-rank p90 of 1 or 2 rows is just the max of
# one or two samples; 3 is the least for which the p90 and the mean are not the same single observation. Fewer -> REFUSED.
MIN_HISTORY = 3
# MIN_MARGIN: the margin only ever inflates the p90 (a safety factor); below 1.0 it would discount the estimate. --cap must be > 0.
MIN_MARGIN = 1.0


def family(skill, kind):
    return "%s:%s" % (skill, "scaffold" if kind == "scaffold" else "other")


def p90(xs):
    xs = sorted(xs)
    return xs[math.ceil(0.9 * len(xs)) - 1]


def load(path, cap):
    """-> ((skill, task) -> family, family -> [cost], unknown count per family). Rows of one (skill, task) that disagree on its
    family (skill/kind) are refused: a last-row-wins mapping would let one stray row move a task into a cheaper family."""
    tf, costs, unk = {}, {}, {}
    for line in open(path, encoding="utf-8"):
        try:
            r = json.loads(line)
        except ValueError:
            continue
        if not isinstance(r, dict) or "task" not in r:
            continue
        f = family(r.get("skill"), r.get("kind"))
        k = (r.get("skill"), r["task"])
        if tf.setdefault(k, f) != f:
            raise ValueError("history rows disagree on the family of %s/%s (%s vs %s)" % (k[0], k[1], tf[k], f))
        c = r.get("cost_usd")
        if not isinstance(c, (int, float)) or isinstance(c, bool):
            c = cap
            unk[f] = unk.get(f, 0) + 1
        elif not math.isfinite(c) or c < 0:   # negative / NaN / Infinity would lower the mean and p90: counted at the cap
            c = cap
            unk[f] = unk.get(f, 0) + 1
            print("estimate_cost: cost-invalid %s counted at the cap USD %.4f" % (r.get("task"), cap), file=sys.stderr)
        costs.setdefault(f, []).append(float(c))
    return tf, costs, unk


def estimate(d, results, arms, margin, cap):
    tf, costs, unk = load(results, cap)
    ntask, nohist = {}, []
    for t in d["tasks"]:
        skill, name = t.split("/", 1)
        if (skill, name) not in tf:
            nohist.append(t)
            continue
        ntask[tf[(skill, name)]] = ntask.get(tf[(skill, name)], 0) + 1
    fams = {}
    for f, k in sorted(ntask.items()):
        cs, cells = costs[f], k * arms * d["n"]
        mean = sum(cs) / len(cs)
        fams[f] = {"tasks": k, "cells": cells, "history": len(cs), "unknown": unk.get(f, 0), "mean": mean, "p90": p90(cs),
                   "est_mean": cells * mean * margin, "est_p90": cells * p90(cs) * margin}
    thin = ["%s (%d row%s)" % (f, v["history"], "" if v["history"] == 1 else "s") for f, v in fams.items() if v["history"] < MIN_HISTORY]
    return {"families": fams, "no_history": nohist, "thin": thin, "est_mean": sum(v["est_mean"] for v in fams.values()),
            "est_p90": sum(v["est_p90"] for v in fams.values()), "margin": margin, "arms": arms}


def main(argv):
    a = argv[1:]
    if len(a) < 3 or a[0] not in ("estimate", "check", "gate"):
        print(__doc__, file=sys.stderr)
        return 2
    mode, pr, res, rest = a[0], a[1], a[2], a[3:]
    opt = {"--arms": None, "--margin": MARGIN, "--cap": CAP, "--stated": None, "--run-cap": None}
    flags = {"--json", "--partial"}
    given = set()
    txt = {}
    i = 0
    while i < len(rest):
        if rest[i] in flags:
            given.add(rest[i]); i += 1
        elif rest[i] in opt and i + 1 < len(rest):
            try:
                opt[rest[i]] = prereg.ascii_num(rest[i + 1], rest[i])
            except ValueError as ex:
                what = {"--cap": "--cap must be a finite number > 0", "--margin": "--margin must be a finite number >= %.1f" % MIN_MARGIN, "--run-cap": "gate needs a finite --run-cap"}.get(rest[i], "bad value for %s" % rest[i])
                print("estimate_cost: REFUSED -- %s (ASCII digits, optional .digits): %s" % (what, ex), file=sys.stderr); return 2
            i += 2
        elif rest[i] in ("--ledger", "--est-file") and i + 1 < len(rest):
            txt[rest[i]] = rest[i + 1]; i += 2
        else:
            print("estimate_cost: unknown argument %s" % rest[i], file=sys.stderr); return 2
    if not (math.isfinite(opt["--cap"]) and opt["--cap"] > 0):
        print("estimate_cost: REFUSED -- --cap must be a finite number > 0", file=sys.stderr); return 2
    if not (math.isfinite(opt["--margin"]) and opt["--margin"] >= MIN_MARGIN):
        print("estimate_cost: REFUSED -- --margin must be a finite number >= %.1f" % MIN_MARGIN, file=sys.stderr); return 2
    if opt["--arms"] is not None and not (math.isfinite(opt["--arms"]) and opt["--arms"] >= 1):
        print("estimate_cost: REFUSED -- --arms must be >= 1", file=sys.stderr); return 2
    try:
        d = prereg.parse(pr)
        arms = int(opt["--arms"] or d.get("cost_arms") or len(d["arms"]))
        e = estimate(d, res, arms, opt["--margin"], opt["--cap"])
    except (prereg.Refused, OSError, ValueError) as ex:
        print("estimate_cost: REFUSED -- %s" % ex, file=sys.stderr); return 2
    if e["thin"]:
        print("estimate_cost: REFUSED -- fewer than %d history rows for %s (a p90 from so few rows is not an estimate)" % (MIN_HISTORY, ", ".join(e["thin"])), file=sys.stderr)
        return 2
    if e["no_history"] and not (mode == "estimate" and "--partial" in given):
        print("estimate_cost: REFUSED -- no history for task(s): %s (nothing to estimate them from)" % ", ".join(e["no_history"]), file=sys.stderr)
        return 2
    if e["no_history"]:
        print("estimate_cost: FLAG -- no history for %s: left OUT of the totals below" % ", ".join(e["no_history"]), file=sys.stderr)
    if mode == "gate":
        rc_ = opt["--run-cap"]
        if rc_ is None or not math.isfinite(rc_) or rc_ <= 0:
            print("estimate_cost: REFUSED -- gate needs a finite --run-cap", file=sys.stderr); return 2
        if not math.isfinite(e["est_p90"]) or not e["families"]:
            print("estimate_cost: REFUSED -- the estimate cannot be computed", file=sys.stderr); return 2
        prior = 0.0
        if "--ledger" in txt:   # the cumulative per-prereg ledger (lib/ledger.py): what earlier runs of this prereg spent counts too
            try:
                prior = spend_ledger.prior(txt["--ledger"], rc_)
            except (spend_ledger.Bad, OSError, ValueError) as ex:
                print("estimate_cost: REFUSED -- %s" % ex, file=sys.stderr); return 2
        if prior + e["est_p90"] > rc_ + 1e-9:
            print("estimate_cost: REFUSED -- prior spend USD %.2f + p90 estimate USD %.2f exceeds the run cap USD %.2f" % (prior, e["est_p90"], rc_), file=sys.stderr); return 2
        if "--est-file" in txt:
            open(txt["--est-file"], "w").write("%.6f\n" % e["est_p90"])
        print("estimate_cost: gate ok -- prior spend USD %.2f + p90 estimate USD %.2f <= run cap USD %.2f" % (prior, e["est_p90"], rc_)); return 0
    if mode == "estimate" or "--json" in given:
        if "--json" in given:
            print(json.dumps(e, sort_keys=True))
        else:
            for f, v in e["families"].items():
                print("%-22s tasks %2d cells %3d hist %3d (cost-unknown %d)  mean %.4f p90 %.4f  est_mean %.2f est_p90 %.2f"
                      % (f, v["tasks"], v["cells"], v["history"], v["unknown"], v["mean"], v["p90"], v["est_mean"], v["est_p90"]))
            print("TOTAL (margin %.2f, %d arms): mean-based USD %.2f  p90-based USD %.2f" % (e["margin"], arms, e["est_mean"], e["est_p90"]))
        if mode == "estimate":
            return 0
    stated = opt["--stated"] if opt["--stated"] is not None else d.get("cost_estimate_usd")
    if stated is None:
        print("estimate_cost: REFUSED -- the prereg states no cost_estimate_usd (and no --stated)", file=sys.stderr); return 2
    try:
        stated = stated if isinstance(stated, float) else prereg.ascii_num(stated, "cost_estimate_usd")
    except ValueError:
        print("estimate_cost: REFUSED -- cost_estimate_usd is not a number", file=sys.stderr); return 2
    if stated + 1e-9 >= e["est_p90"]:
        print("estimate_cost: ok -- stated USD %.2f >= p90 estimate USD %.2f" % (stated, e["est_p90"])); return 0
    if d.get("cost_reason"):
        print("estimate_cost: ok -- stated USD %.2f < p90 estimate USD %.2f, with a stated reason: %s" % (stated, e["est_p90"], d["cost_reason"])); return 0
    print("estimate_cost: UNDER-ESTIMATE -- stated USD %.2f < p90 estimate USD %.2f (mean-based %.2f) and no cost_reason" % (stated, e["est_p90"], e["est_mean"]), file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
