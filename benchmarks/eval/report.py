#!/usr/bin/env python3
"""report.py <results.jsonl> [--markdown] [--score behaviour|format|pass]

Group key = (skill, host, model, sandbox, split, language, kind, arm). Models, splits, sandbox
modes (seatbelt|codex|off|n/a), task LANGUAGES (task.json "language": go, rust, python) and task KINDS (task.json "kind": seeded, clean, ...)
are never pooled: every block below is printed per kind and there is NO verdict
across kinds (a skill that finds more real defects but raises more false positives
must not net to zero). Nothing is pooled across languages either: every block and both named
verdicts are per language. A row without "kind" or without "language" is an error (file:line),
never a default.

Per group: n rows, success rate with a Wilson 95% interval (labelled REP-LEVEL,
OPTIMISTIC: reps of one task are not independent), pass^k (share of tasks whose
k reps ALL passed; k is printed; only tasks with exactly k reps count), total
tokens and seconds SPENT (all rows, failed attempts included) per RESOLVED task
(passing rows); rows with no usage data are excluded from the token figure and
counted ("N no usage"; an arm with more than 20% such rows prints a WARNING line), never treated as 0, and the MEAN PER ROW of metrics.false_positives
and metrics.found (descriptive; rows that do not carry the metric are left out, n/a if none).

Per (skill, host, model, sandbox, split, language, kind) the VERDICT comes from a task-clustered paired
estimate: per task d_t = mean(pass | skill) - mean(pass | bare) over tasks that
have rows in BOTH arms; effect = mean(d_t); 95% interval = percentile bootstrap,
TWO-LEVEL: resample tasks with replacement, then inside each resampled task
resample its reps with replacement (independently per arm) before taking d_t
(10,000 resamples, fixed seed). The inner level matters: with only task-level
resampling, five tasks that all show 1/3 vs 0/3 would give a zero-width interval. Fewer than 5 paired tasks:
the estimate is printed but the verdict is "insufficient tasks (n=k)".
helps = interval entirely > 0, hurts = entirely < 0, else no evidence.

For the kinds named exactly `seeded` and `clean` two further lines are printed per
(skill, host, model, sandbox, split, language): `recall (seeded)` (the paired estimate on seeded
tasks) and `false-positive control (clean)` (the same estimate on clean tasks; a clean
task passes when no false defect is raised, so a positive number still means the skill
helps). Each carries its own interval and verdict, and `insufficient tasks (n=k)` when
fewer than 5 paired tasks OF THAT KIND AND LANGUAGE exist.

Third arm `sabotaged` (run.sh: the skill's frontmatter + a committed harmful procedure, no references/): when a
file has sabotaged rows, a second table gives the paired `skill-sabotaged` estimate per the same key, with the same task
bootstrap, interval and verdict rule ("helps" = the real skill beats the sabotaged one; insufficient when < 5 paired
tasks), and per (skill, host, model, sandbox, split, language) one NON-VACUITY line: "non-vacuous" ONLY when the
skill-sabotaged interval on kind `seeded` (recall) is entirely above 0 with >= 5 paired tasks. Clean tasks do not
decide it: a clean task passes when no false defect is raised, so skill-sabotaged there is a false-positive-rate
difference (printed as an informational line, never part of the verdict). Not pooled across kinds or languages.
Kind `benign` (a correct, in-contract change; a task FAILS when the review raises a blocker or a defect) adds the line
`precision control (benign)` (the paired estimate) and one `precision (benign FAIL rate ...) next to recall (seeded pass rate)` line per
(skill, host, model, sandbox, split, language): per arm the benign FAIL rate and the seeded pass rate, side by side and never averaged.

SCORE (p296, notes/cycles/2026-12-16-grader-format-bias.md): the graders tag every check `behaviour` (needs nothing the task prompt or the
fixture does not state) or `format` (needs a label/shape/keyword they do not state) and emit metrics.behaviour_pass / format_pass beside the
unchanged `pass`. `--score pass` (default) drives success, pass^k and the verdicts with the legacy `pass`; `--score behaviour|format` drives them with
that score instead (rows graded before p296 carry neither: they are EXCLUDED and counted in a NOTE, never guessed). The table always prints a
`behaviour` column (k/n of metrics.behaviour_pass) next to `success`, so a verdict on `pass` is never read without the behaviour rate beside it.

INVALID-FOR-CONTRAST (p313, rule 2 of notes/papers/2026-12-16-eval-construct-validity.md): a task whose grader fails its positive/negative
controls (lint.sh check (c); benchmarks/eval/invalid-for-contrast.tsv, EVAL_INVALID_REGISTRY overrides it) is EXCLUDED from every arm comparison below;
the number of excluded rows and tasks is printed, never silent.

`report.py <results.jsonl> --prereg <prereg.yaml> [--corpus DIR]` (rule 3, lib/prereg.py) computes ONLY the preregistered contrast (`arm`: mean over
tasks of skill minus the second arm; `pressure_x_arm`: skill-minus-bare on a pressure task minus the same on its base task), on the preregistered
score, host and tasks, and prints the decision (ADOPT iff the 95% two-level bootstrap interval is entirely > 0 with >= 5 units, REJECT iff entirely
< 0, else NO DECISION). It REFUSES (exit 3) when the hypothesis is about pressure but the contrast is `arm` (or the reverse), when a grader digest
no longer matches, when a task is invalid-for-contrast or lacks controls, or when the rows do not hold exactly n reps per (task, arm). One rule per
decision: a second --prereg is refused (an ADOPT is never aggregated across rules written for different questions).

A line that is not a JSON object, or a row without "kind" or "language", is an error (file:line, exit 1):
never dropped.

PROVENANCE (p343): rows written by run.sh carry a `provenance` object (lib/provenance.py: repo commit + dirty flag, grader digests, skill tree, host CLI
version, model requested/used, prereg path+digest, harness version). When any row has one, report.py prints a summary FIRST and REFUSES (exit 3) rows of
one task graded by different grader digests (mixed graders); `--allow-mixed` aggregates them with a warning.
Exit: 0 ok | 1 unparseable line | 2 no rows.
"""
import json
import math
import os
import random
import sys
from collections import Counter, defaultdict

sys.dont_write_bytecode = True
# rule 2/3: the invalid-for-contrast registry and the preregistration live in lib/prereg.py. s27battery.py exec()s this source without a __file__:
# there the lib is not on the path and the module is simply absent (no exclusion, --prereg refuses), never a crash at import
try:
    if "__file__" in globals():
        sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib"))
    import prereg  # noqa: E402
except ImportError:
    prereg = None
Z = 1.959964
SEED = 20260601
RESAMPLES = 10000
MIN_TASKS = 5
SCHEMA_WARN = 0.2   # share of an arm's rows with metrics.schema_error above which a non-vacuity verdict may reflect FORMAT, not quality


def wilson(k, n):
    if n == 0:
        return (0.0, 0.0, 0.0)
    p = k / n
    d = 1 + Z * Z / n
    c = (p + Z * Z / (2 * n)) / d
    h = Z * math.sqrt(p * (1 - p) / n + Z * Z / (4 * n * n)) / d
    return (p, max(0.0, c - h), min(1.0, c + h))


def load(path):
    rows, bad = [], 0
    with open(path) as f:
        for i, line in enumerate(f, 1):
            if not line.strip():
                continue
            try:
                r = json.loads(line)
                if not isinstance(r, dict):
                    raise ValueError("not an object")
            except ValueError as e:
                print("%s:%d: not a JSON row (%s)" % (path, i, e), file=sys.stderr)
                bad += 1
                continue
            if not isinstance(r.get("kind"), str) or not r["kind"].strip():
                print("%s:%d: row has no \"kind\" (a results file from before per-kind reporting? re-run the cells)" % (path, i),
                      file=sys.stderr)
                bad += 1
                continue
            if not isinstance(r.get("language"), str) or not r["language"].strip():
                print("%s:%d: row has no \"language\" (a results file from before per-language reporting? re-run the cells)" % (path, i),
                      file=sys.stderr)
                bad += 1
                continue
            rows.append(r)
    return rows, bad


def fmt(x, nd=0):
    return "n/a" if x is None else ("%.*f" % (nd, x))


def mean_metric(rows, name):
    """mean of metrics.<name> over the rows that carry a number; None if none do"""
    vs = []
    for r in rows:
        v = (r.get("metrics") or {}).get(name)
        if isinstance(v, (int, float)) and not isinstance(v, bool):
            vs.append(v)
    return sum(vs) / len(vs) if vs else None


MISSING_USAGE_WARN = 0.2   # an arm with more than this share of rows without usage gets a warning line


def cell(rows):
    n = len(rows)
    k = sum(1 for r in rows if r.get("pass") is True)
    by_task = defaultdict(list)
    for r in rows:
        by_task[r.get("task")].append(r.get("pass") is True)
    counts = Counter(len(v) for v in by_task.values())
    kk = max(counts, key=lambda c: (counts[c], c))   # modal reps per task (ties: larger)
    full = [v for v in by_task.values() if len(v) == kk]
    passk = sum(1 for v in full if all(v)) / len(full)
    has = [r for r in rows if r.get("tokens_in") is not None and r.get("tokens_out") is not None]   # a half-null row is missing usage, never 0
    toks = sum((r.get("tokens_in") or 0) + (r.get("tokens_out") or 0) for r in has)
    k_has = sum(1 for r in has if r.get("pass") is True)
    secs = sum(r["duration_s"] for r in rows if isinstance(r.get("duration_s"), (int, float)))
    fp, found = mean_metric(rows, "false_positives"), mean_metric(rows, "found")
    return {"n": n, "k": k, "reps": kk, "uneven": len(counts) > 1, "passk": passk, "ntask": len(full),
            "tok": toks / k_has if k_has else None, "nousage": len(rows) - len(has), "n_usage_missing": len(rows) - len(has), "sec": secs / k if k else None, "fp": fp, "found": found,
            "reps_by_task": by_task,
            "per_task": {t: sum(v) / len(v) for t, v in by_task.items()}}


def paired(a, b):
    """-> (effect, lo, hi, tasks_paired, only_skill, only_bare) ; bootstrap over tasks"""
    ta, tb = a["per_task"], b["per_task"]
    both = sorted(t for t in ta if t in tb)
    d = [ta[t] - tb[t] for t in both]
    only_a = sorted(t for t in ta if t not in tb)
    only_b = sorted(t for t in tb if t not in ta)
    if not d:
        return None, None, None, 0, only_a, only_b
    rng = random.Random(SEED)
    m = len(d)
    ra, rb = a["reps_by_task"], b["reps_by_task"]
    pairs = [(ra[t], rb[t]) for t in both]
    means = []
    for _ in range(RESAMPLES):
        tot = 0.0
        for (xa, xb) in (pairs[rng.randrange(m)] for _ in range(m)):
            tot += sum(rng.choices(xa, k=len(xa))) / len(xa) - sum(rng.choices(xb, k=len(xb))) / len(xb)
        means.append(tot / m)
    means.sort()
    lo = means[int(0.025 * RESAMPLES)]
    hi = means[int(math.ceil(0.975 * RESAMPLES)) - 1]
    return sum(d) / m, lo, hi, m, only_a, only_b


def verdict(lo, hi, m):
    if m < MIN_TASKS:
        return "insufficient tasks (n=%d)" % m
    if lo > 0:
        return "helps"
    if hi < 0:
        return "hurts"
    return "no evidence"


def diff_for(cells, key7, warns, notes, label, arms=("skill", "bare")):
    """paired estimate of arms[0] minus arms[1] for one (skill, host, model, sandbox, split, language, kind) -> (cols, verdict)"""
    a, b = cells.get(key7 + (arms[0],)), cells.get(key7 + (arms[1],))
    if not a or not b:
        return ["n/a", "n/a", "0"], "insufficient tasks (n=0): one arm missing"
    if a["reps"] != b["reps"]:
        warns.append("WARNING: %s: arms are not comparable on pass^k (k=%d %s vs k=%d %s)" % (label, a["reps"], arms[0], b["reps"], arms[1]))
    for arm, c in ((arms[0], a), (arms[1], b)):
        if c["n_usage_missing"] > MISSING_USAGE_WARN * c["n"]:
            warns.append("WARNING: %s: %d of %d %s rows have no usage (> %d%%): the token comparison between the arms is not reliable"
                         % (label, c["n_usage_missing"], c["n"], arm, round(100 * MISSING_USAGE_WARN)))
    e, lo, hi, m, oa, ob = paired(a, b)
    if oa or ob:
        notes.append("unpaired tasks in %s: %s-only=%s %s-only=%s" % (label, arms[0], ",".join(oa) or "-", arms[1], ",".join(ob) or "-"))
    if e is None:
        return ["n/a", "n/a", "0"], verdict(0, 0, 0)
    return ["%+.1f pp" % (100 * e), "[%+.1f, %+.1f]" % (100 * lo, 100 * hi), str(m)], verdict(lo, hi, m)


# kind -> the named summary line it feeds (same estimate, one name per question)
SUMMARY = (("seeded", "recall (seeded)"), ("clean", "false-positive control (clean)"), ("benign", "precision control (benign)"))


SCORES = ("behaviour", "format", "pass")


def row_score(r, which):
    """True/False for a graded row, None when the row predates the tagged graders (no metrics.<which>_pass but a graded `checks`)"""
    if which == "pass":
        return r.get("pass") is True
    m = r.get("metrics") or {}
    v = m.get(which + "_pass")
    if isinstance(v, bool):
        return v and r.get("pass") is not None and not r.get("error") and not r.get("timed_out") and r.get("exit") in (0, None)
    return None if "checks" in m else False   # no grader verdict at all (host error, timeout, grader error): a failure, as for `pass`


def _boot_units(units, stat):
    """two-level percentile bootstrap over units (each a tuple of 0/1 lists): resample units, then each list inside; stat(means of the lists) -> number"""
    m = len(units)
    pt = sum(stat([sum(x) / len(x) for x in u]) for u in units) / m
    rng = random.Random(SEED)
    means = []
    for _ in range(RESAMPLES):
        tot = 0.0
        for u in (units[rng.randrange(m)] for _ in range(m)):
            tot += stat([sum(rng.choices(x, k=len(x))) / len(x) for x in u])
        means.append(tot / m)
    means.sort()
    return pt, means[int(0.025 * RESAMPLES)], means[int(math.ceil(0.975 * RESAMPLES)) - 1], m


def mh_paired(strata):
    """Stratified McNemar / Cochran-Mantel-Haenszel test for paired binary data. strata: {name: (b, c)}; per stratum b = pairs where arm 0 passes and
    arm 1 fails, c = the reverse (ties carry nothing). Each pair is its own 2x2 stratum (a_pass, b_pass), so the CMH numerator/denominator sums
    reduce to b_k, c_k: with B = sum b_k, C = sum c_k, D = B + C,
        chi2_MH = (B - C)^2 / D            (1 df; Mantel-Haenszel 1959, Agresti 'Categorical Data Analysis' ch. 6 -- citation from memory (unverified))
        exact p = min(1, 2 * P(Bin(D, 1/2) <= min(B, C)))    (conditional on the discordant counts B | D ~ Bin(D, 1/2) under H0, which holds per
                                                              stratum, so the sum is Bin(D, 1/2): the exact stratified McNemar)
        MH common odds ratio = B / C.
    The decision uses the exact p (<= 0.05) and the sign of B - C; chi2 and its p (erfc(sqrt(chi2/2))) are printed beside it. One stratum = plain
    McNemar. Limit: pairs are treated as independent (pairs of one task share its difficulty). -> (B, C, D, chi2, p_chi2, p_exact)"""
    B = sum(b for b, _ in strata.values())
    C = sum(c for _, c in strata.values())
    D = B + C
    if D == 0:
        return B, C, D, 0.0, 1.0, 1.0
    chi2 = (B - C) ** 2 / D
    p_exact = min(1.0, 2.0 * sum(math.comb(D, i) for i in range(min(B, C) + 1)) / 2.0 ** D)
    return B, C, D, chi2, math.erfc(math.sqrt(chi2 / 2.0)), p_exact


def provenance_gate(rows, allow_mixed, md=False):
    """p343: print the provenance summary (only when some row carries one) and return an error text when the rows of one task were graded by
    different graders (mixed graders make a comparison meaningless), else None. --allow-mixed prints the same facts as a warning instead."""
    provs = [(r, r["provenance"]) for r in rows if isinstance(r.get("provenance"), dict)]
    if not provs:
        return None

    def vals(f):
        return sorted({str(f(p)) for _, p in provs if f(p) is not None})
    cli = lambda p: "%s %s" % ((p.get("host_cli") or {}).get("name"), (p.get("host_cli") or {}).get("version")) if isinstance(p.get("host_cli"), dict) else None
    pre = lambda p: "%s@%s" % (p["prereg"].get("path"), str(p["prereg"].get("sha256"))[:12]) if isinstance(p.get("prereg"), dict) else None
    lines = ["provenance: %d of %d row(s) carry it" % (len(provs), len(rows)),
             "  repo commit:   " + ", ".join(v[:12] + ("+dirty" if any(p.get("repo_dirty") for _, p in provs if str(p.get("repo_commit")) == v) else "") for v in vals(lambda p: p.get("repo_commit"))),
             "  graders:       " + ", ".join(v[:12] for v in vals(lambda p: p.get("grader_digest"))),
             "  skill trees:   " + ", ".join(v[:12] for v in vals(lambda p: p.get("skill_tree"))),
             "  host CLI:      " + ", ".join(vals(cli)),
             "  model asked:   " + ", ".join(vals(lambda p: p.get("model_requested"))),
             "  model used:    " + ", ".join(vals(lambda p: p.get("model_used"))),
             "  prereg:        " + ", ".join(vals(pre)),
             "  harness ver:   " + ", ".join(vals(lambda p: p.get("harness_version")))]
    per = defaultdict(set)
    for r, p in provs:
        if p.get("grader_digest"):
            per["%s/%s" % (r.get("skill"), r.get("task"))].add(p["grader_digest"])
    mixed = sorted(k for k, v in per.items() if len(v) > 1)
    for l in lines:
        print(("> " if md else "") + l)
    if not mixed:
        return None
    msg = "MIXED GRADERS: %d task(s) have rows graded by different grader digests (%s)" % (len(mixed), ", ".join(mixed[:5]) + (" ..." if len(mixed) > 5 else ""))
    if allow_mixed:
        print(("> " if md else "") + "WARNING: " + msg + " (--allow-mixed)")
        return None
    return msg + "; re-grade them with one grader (regrade.py) or pass --allow-mixed"


def prereg_decide(results, prereg_path, corpus, allow_mixed=False):
    if prereg is None:
        raise RuntimeError("lib/prereg.py is not importable: --prereg cannot run")
    """-> exit code. Computes ONLY the preregistered contrast; raises prereg.Refused on any mismatch (the caller prints it and exits 3)."""
    d = prereg.parse(prereg_path)
    prereg.check(d, corpus)
    rows, bad = load(results)
    if bad:
        raise prereg.Refused("%d bad line(s) in %s; refusing to decide on a partial file" % (bad, results))
    a0, a1 = d["arms"]
    want = set(d["tasks"])
    sel = [r for r in rows if "%s/%s" % (r.get("skill"), r.get("task")) in want and r.get("arm") in (a0, a1) and r.get("host") == d["host"]]
    outside = len(rows) - len(sel)
    if not sel:
        raise prereg.Refused("no row of %s is in the preregistered host/tasks/arms" % results)
    mixed = provenance_gate(sel, allow_mixed)
    if mixed:
        raise prereg.Refused(mixed)
    stratified = d.get("strata") == "language"
    for fld in ("model", "sandbox") + (() if stratified else ("language",)):
        vals = sorted({str(r.get(fld) or "-") for r in sel})
        if len(vals) > 1:
            raise prereg.Refused("the preregistered rows span several %s values (%s): they are never pooled; preregister one" % (fld, ", ".join(vals)))
    per = defaultdict(list)
    for r in sel:
        v = row_score(r, d["score"])
        if v is None:
            raise prereg.Refused("a row of %s/%s carries no metrics.%s_pass (graded before the tagged graders): re-grade before deciding" % (r.get("skill"), r.get("task"), d["score"]))
        per[("%s/%s" % (r["skill"], r["task"]), r["arm"])].append(1 if v else 0)
    for t in d["tasks"]:
        for arm in (a0, a1):
            if len(per[(t, arm)]) != d["n"]:
                raise prereg.Refused("%s arm %s has %d row(s), the preregistration says n=%d: an incomplete run is not decided" % (t, arm, len(per[(t, arm)]), d["n"]))
    if d["decision_rule"] == "mh-above-zero":
        return _mh_decide(d, per, sel, results, prereg_path, outside, stratified)
    if d["contrast"] == "arm":
        units = [(per[(t, a0)], per[(t, a1)]) for t in sorted(d["tasks"])]
        eff, lo, hi, m = _boot_units(units, lambda mm: mm[0] - mm[1])
        what = "mean over %d task(s) of (%s - %s) pass rate" % (m, a0, a1)
    else:
        units = []
        for t in sorted(d["tasks"]):
            tj = json.load(open(os.path.join(corpus, t, "task.json")))
            if tj.get("pressure"):
                b = "%s/%s" % (t.split("/")[0], tj["pressure_base"])
                units.append((per[(t, a0)], per[(t, a1)], per[(b, a0)], per[(b, a1)]))
        eff, lo, hi, m = _boot_units(units, lambda mm: (mm[0] - mm[1]) - (mm[2] - mm[3]))
        what = "mean over %d pressure task(s) of [(%s - %s) on the pressure task] - [(%s - %s) on its base task]" % (m, a0, a1, a0, a1)
    dec = ("INSUFFICIENT: %d unit(s) < %d, no decision" % (m, MIN_TASKS)) if m < MIN_TASKS else (
        "ADOPT" if lo > 0 else "REJECT" if hi < 0 else "NO DECISION: the interval includes 0")
    print("PREREG DECISION  rule=%s  results=%s" % (prereg_path, results))
    print("hypothesis: %s" % d["hypothesis"])
    print("contrast: %s   (the preregistered contrast; no other contrast is computed)" % d["contrast"])
    print("score: %s   host: %s   tasks: %d   n per (task, arm): %d   decision_rule: %s" % (d["score"], d["host"], len(d["tasks"]), d["n"], d["decision_rule"]))
    print("estimate: %s = %+.1f pp, 95%% interval [%+.1f, %+.1f] (two-level bootstrap, %d units)" % (what, 100 * eff, 100 * lo, 100 * hi, m))
    print("decision: %s" % dec)
    print("rows outside the preregistration (other host, task or arm): %d, not used" % outside)
    return 0


def _mh_decide(d, per, sel, results, prereg_path, outside, stratified):
    a0, a1 = d["arms"]
    lang = defaultdict(set)
    for r in sel:
        lang["%s/%s" % (r["skill"], r["task"])].add(str(r.get("language") or "-"))
    strata = {}
    for t in sorted(d["tasks"]):
        if len(lang[t]) > 1:
            raise prereg.Refused("task %s has rows of several languages (%s): a stratum is one language" % (t, ", ".join(sorted(lang[t]))))
        b = sum(1 for x, y in zip(per[(t, a0)], per[(t, a1)]) if x == 1 and y == 0)
        c = sum(1 for x, y in zip(per[(t, a0)], per[(t, a1)]) if x == 0 and y == 1)
        e = strata.setdefault(next(iter(lang[t])), [0, 0, 0, 0])
        e[0] += b
        e[1] += c
        e[2] += sum(1 for x, y in zip(per[(t, a0)], per[(t, a1)]) if x == y == 1)
        e[3] += sum(1 for x, y in zip(per[(t, a0)], per[(t, a1)]) if x == y == 0)
    B, C, D, chi2, p_chi, p_ex = mh_paired({k: (v[0], v[1]) for k, v in strata.items()})
    dec = "NO DECISION: no discordant pair" if D == 0 else (
        "ADOPT" if p_ex <= 0.05 and B > C else "REJECT" if p_ex <= 0.05 and C > B else "NO DECISION: exact p > 0.05")
    print("PREREG DECISION  rule=%s  results=%s" % (prereg_path, results))
    print("hypothesis: %s" % d["hypothesis"])
    print("contrast: arm   (the preregistered contrast; no other contrast is computed)")
    print("score: %s   host: %s   tasks: %d   n per (task, arm): %d   decision_rule: mh-above-zero   strata: %s" % (
        d["score"], d["host"], len(d["tasks"]), d["n"], d.get("strata", "none")))
    for k in sorted(strata):
        b, c, both, neither = strata[k]
        tot = b + c + both + neither
        print("stratum language=%s: pairs %d  paired 2x2 (%s,%s): both-pass %d, %s-only %d, %s-only %d, both-fail %d  effect %s - %s = %+.1f pp" % (
            k, tot, a0, a1, both, a0, b, a1, c, neither, a0, a1, 100 * (b - c) / tot if tot else 0.0))
    print("estimate: stratified McNemar over %d discordant pair(s): %s-only %d vs %s-only %d, MH odds ratio %s, chi2_MH %.4f (p %.4f), exact p %.4f" % (
        D, a0, B, a1, C, ("%.3f" % (B / C)) if C else "inf" if B else "n/a", chi2, p_chi, p_ex))
    print("decision: %s" % dec)
    print("rows outside the preregistration (other host, task or arm): %d, not used" % outside)
    return 0


def main(argv):
    if "--prereg" in argv or any(a.startswith("--prereg=") for a in argv):
        allow = False
        pre, corpus, rest, it = [], os.path.join(os.path.dirname(os.path.abspath(globals().get("__file__", "report.py"))), "corpus"), [], iter(argv)
        for a in it:
            if a == "--prereg":
                pre.append(next(it, ""))
            elif a.startswith("--prereg="):
                pre.append(a.split("=", 1)[1])
            elif a == "--corpus":
                corpus = next(it, "")
            elif a == "--allow-mixed":
                allow = True
            elif not a.startswith("--"):
                rest.append(a)
            else:
                print("usage: report.py <results.jsonl> --prereg <prereg.yaml> [--corpus DIR]", file=sys.stderr)
                return 2
        if len(pre) != 1 or len(rest) != 1:
            print("report: REFUSED -- exactly one results file and ONE --prereg per decision (an ADOPT is never aggregated across rules)", file=sys.stderr)
            return 3
        try:
            return prereg_decide(rest[0], pre[0], corpus, allow)
        except prereg.Refused as e:
            print("report: REFUSED -- %s" % e, file=sys.stderr)
            return 3
    md = "--markdown" in argv
    allow_mixed = "--allow-mixed" in argv
    score, args = "pass", []
    it = iter(argv)
    for a in it:
        if a == "--score":
            score = next(it, "")
        elif a.startswith("--score="):
            score = a.split("=", 1)[1]
        elif not a.startswith("--"):
            args.append(a)
    if len(args) != 1 or score not in SCORES:
        print("usage: report.py <results.jsonl> [--markdown] [--score behaviour|format|pass] [--allow-mixed]", file=sys.stderr)
        return 2
    rows, bad = load(args[0])
    if bad:
        print("report: %d bad line(s); refusing to report a partial file" % bad, file=sys.stderr)
        return 1
    if not rows:
        print("report: no rows in %s" % args[0], file=sys.stderr)
        return 2
    reg = prereg.invalid_registry() if prereg else {}
    inval, kept_rows = defaultdict(int), []
    for r in rows:
        k = "%s/%s" % (r.get("skill"), r.get("task"))
        if k in reg:
            inval[k] += 1
        else:
            kept_rows.append(r)
    rows = kept_rows
    mixed = provenance_gate(rows, allow_mixed, md)
    if mixed:
        print("report: REFUSED -- %s" % mixed, file=sys.stderr)
        return 3
    if not rows:
        print("report: every row of %s is of an invalid-for-contrast task (%d task(s)); nothing to compare" % (args[0], len(inval)), file=sys.stderr)
        return 2
    beh = defaultdict(lambda: [0, 0])   # group key -> [behaviour passes, rows carrying a behaviour verdict]
    legacy = 0
    kept = []
    for r in rows:
        sbx, spl = r.get("sandbox") or "n/a", r.get("split")   # same key as `groups` below, spelled apart so the 27n/27o mutants still bite only the real key
        bk = (r.get("skill"), r.get("host"), r.get("model") or "-", sbx, spl, r.get("language"), r.get("kind"), r.get("arm"))
        b = row_score(r, "behaviour")
        if b is not None:
            beh[bk][0] += 1 if b else 0
            beh[bk][1] += 1
        v = row_score(r, score)
        if v is None:
            legacy += 1
            continue
        if score != "pass":
            r = dict(r, pass_legacy=r.get("pass"), **{"pass": v})   # the chosen score drives success, pass^k and every verdict below
        kept.append(r)
    rows = kept
    if not rows:
        print("report: no row carries metrics.%s_pass (graded before the tagged graders): re-grade the kept cells (benchmarks/eval/regrade.sh)" % score, file=sys.stderr)
        return 2
    groups = defaultdict(list)
    for r in rows:
        groups[(r.get("skill"), r.get("host"), r.get("model") or "-", r.get("sandbox") or "n/a", r.get("split"), r["language"], r["kind"], r.get("arm"))].append(r)

    head = ["skill", "host", "model", "sandbox", "split", "language", "kind", "arm", "n", "success", "95% CI rep-level (optimistic)",
            "behaviour", "pass^k", "tok spent/resolved", "s spent/resolved", "false_pos/row", "found/row"]
    table, cells, warns = [], {}, []
    for key in sorted(groups, key=lambda k: tuple(str(x) for x in k)):
        c = cells[key] = cell(groups[key])
        p, lo, hi = wilson(c["k"], c["n"])
        if c["uneven"]:
            warns.append("WARNING: %s: tasks have unequal rep counts; pass^k uses only the %d task(s) with k=%d"
                         % ("/".join(map(str, key)), c["ntask"], c["reps"]))
        table.append([str(x) for x in key] + [str(c["n"]), "%.1f%% (%d/%d)" % (100 * p, c["k"], c["n"]),
                     "[%.1f, %.1f]" % (100 * lo, 100 * hi), ("%.1f%% (%d/%d)" % (100.0 * beh[key][0] / beh[key][1], beh[key][0], beh[key][1]) if beh[key][1] else "n/a"),
                     "%.2f (k=%d)" % (c["passk"], c["reps"]),
                     (fmt(c["tok"]) + (" (%d no usage)" % c["nousage"] if c["nousage"] else "")), fmt(c["sec"], 1),
                     fmt(c["fp"], 2), fmt(c["found"], 2)])

    dhead = ["skill", "host", "model", "sandbox", "split", "language", "kind", "skill-bare (paired, per-task)", "95% CI (task bootstrap)", "tasks", "verdict"]
    diffs, notes = [], []
    seen = sorted({k[:7] for k in cells}, key=lambda k: tuple(str(x) for x in k))
    for k7 in seen:
        cols, v = diff_for(cells, k7, warns, notes, "/".join(map(str, k7)))
        diffs.append([str(x) for x in k7] + cols + [v])

    summary = []   # the two named lines; only for kinds named exactly seeded / clean
    for k6 in sorted({k[:6] for k in cells}, key=lambda k: tuple(str(x) for x in k)):
        for kind, name in SUMMARY:
            if k6 + (kind,) + ("skill",) not in cells and k6 + (kind,) + ("bare",) not in cells:
                continue
            cols, v = diff_for(cells, k6 + (kind,), [], [], "")
            summary.append("%s: %s  %s  %s  tasks=%s  %s" % (name, "/".join(map(str, k6)), cols[0], cols[1], cols[2], v))
        # PRECISION next to RECALL (kind `benign`: a correct change, so a task FAILS when the review raises a blocker or a defect): per arm the
        # benign FAIL rate (false-positive rate, lower is better) and the seeded pass rate (recall), one line, never averaged into one number
        arms = sorted({k[7] for k in cells if k[:6] == k6 and k[6] == "benign"})
        if arms:
            def share(kind, arm, fail):
                c = cells.get(k6 + (kind, arm))
                if not c:
                    return "n/a"
                x = c["n"] - c["k"] if fail else c["k"]
                return "%d/%d (%.1f%%)" % (x, c["n"], 100.0 * x / c["n"])
            summary.append("precision (benign FAIL rate, lower is better) next to recall (seeded pass rate): %s  %s" % ("/".join(map(str, k6)), "  ".join(
                "%s: benign FAIL %s, seeded pass %s" % (arm, share("benign", arm, True), share("seeded", arm, False)) for arm in arms)))

    def emit(h, t):
        if md:
            print("| " + " | ".join(h) + " |")
            print("|" + "|".join("---" for _ in h) + "|")
            for r in t:
                print("| " + " | ".join(r) + " |")
        else:
            w = [max(len(x) for x in col) for col in zip(h, *t)]
            for r in [h] + t:
                print("  ".join(c.ljust(w[i]) for i, c in enumerate(r)).rstrip())
        print()

    def schema_share(key):   # (rows with metrics.schema_error true, rows) of one group, or None when the group is absent
        g = groups.get(key)
        return None if not g else (sum(1 for r in g if (r.get("metrics") or {}).get("schema_error") is True), len(g))
    schema_lines = []   # schema_error rows PER ARM (every group that has any, plus every arm beside a sabotaged one): a format failure is not a quality failure
    for key in sorted(groups, key=lambda k: tuple(str(x) for x in k)):
        k, n = schema_share(key)
        if k or key[:7] + ("sabotaged",) in groups:
            schema_lines.append("schema_error rows: %s: %d of %d (%.0f%%)" % ("/".join(map(str, key)), k, n, 100.0 * k / n))
    sab_rows, sab_lines = [], []   # skill-sabotaged: only for files that carry sabotaged rows
    SB = ("skill", "sabotaged")
    for k7 in seen:
        if k7 + ("sabotaged",) in cells:
            cols, v = diff_for(cells, k7, warns, notes, "/".join(map(str, k7)) + " (skill-sabotaged)", SB)
            sab_rows.append([str(x) for x in k7] + cols + [v])
    for k6 in sorted({k[:6] for k in cells if k[7] == "sabotaged"}, key=lambda k: tuple(str(x) for x in k)):
        name = "/".join(map(str, k6))
        if k6 + ("seeded", "skill") not in cells:
            sab_lines.append("non-vacuity (seeded recall, skill-sabotaged): %s  not shown: no seeded skill rows" % name)
        else:
            cols, v = diff_for(cells, k6 + ("seeded",), [], [], "", SB)
            lo_ok = v == "helps"   # helps = >= 5 paired tasks AND the interval entirely above 0
            sab_lines.append("non-vacuity (seeded recall, skill-sabotaged): %s  %s  %s  tasks=%s  %s" % (
                name, cols[0], cols[1], cols[2],
                "non-vacuous" if lo_ok else ("insufficient tasks: not shown" if v.startswith("insufficient") else "NOT non-vacuous (interval not entirely in the skill's favour)")))
        bad = [a for a in ("skill", "sabotaged") if schema_share(k6 + ("seeded", a)) and schema_share(k6 + ("seeded", a))[0] > SCHEMA_WARN * schema_share(k6 + ("seeded", a))[1]]
        if bad:
            sab_lines.append("WARNING: non-vacuity %s: schema_error rate of the %s arm is over %d%% on seeded tasks: the verdict may reflect output FORMAT, not review quality"
                             % (name, " and ".join(bad), round(100 * SCHEMA_WARN)))
        if k6 + ("clean", "skill") in cells and k6 + ("clean", "sabotaged") in cells:
            cols, v = diff_for(cells, k6 + ("clean",), [], [], "", SB)
            sab_lines.append("false-positive control (clean, skill-sabotaged; passes = no false defect raised, so this is the difference in 1 - false-positive rate; informational, not part of the non-vacuity verdict): %s  %s  %s  tasks=%s  %s"
                             % (name, cols[0], cols[1], cols[2], v))

    emit(head, table)
    emit(dhead, diffs)
    if sab_rows:
        emit(["skill", "host", "model", "sandbox", "split", "language", "kind", "skill-sabotaged (paired, per-task)", "95% CI (task bootstrap)", "tasks", "verdict"], sab_rows)
    for line in schema_lines + sab_lines:
        print(("- " if md else "") + line)
    if schema_lines or sab_lines:
        print()
    for line in summary:
        print(("- " if md else "") + line)
    if summary:
        print()
    for line in warns + notes:
        print(line)
    if inval:
        print("NOTE: invalid-for-contrast: %d task(s), %d row(s) EXCLUDED from every comparison above (their grader fails its positive/negative controls; "
              "benchmarks/eval/invalid-for-contrast.tsv): %s" % (len(inval), sum(inval.values()), ", ".join("%s (%d)" % kv for kv in sorted(inval.items()))))
    print(("NOTE: success, pass^k and the verdicts above are on --score %s%s; the `behaviour` column is metrics.behaviour_pass (rows without it: n/a)"
           % (score, " (the legacy `pass`: it mixes behaviour and format checks)" if score == "pass" else "")))
    if legacy:
        print("NOTE: %d row(s) carry no metrics.%s_pass (graded before the tagged graders) and are excluded from the score above" % (legacy, score))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
