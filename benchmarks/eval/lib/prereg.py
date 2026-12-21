#!/usr/bin/env python3
"""prereg.py -- the preregistration of a live eval (rule 3, notes/papers/2026-12-16-eval-construct-validity.md).

Before the FIRST live call a `prereg.yaml` names the hypothesis, the contrast that tests it, the arms, the tasks, n, the decision rule and the
sha256 of every grader file the verdict rests on. A live run REFUSES without it (lib/live.sh, ext-ab.sh), and `report.py --prereg` computes only
that contrast. A grader edited after the file was written is a new grader: the digests no longer match and the run/decision is refused.

FORMAT (a strict YAML subset, no PyYAML needed; anything else is refused, never guessed):
  version: 1
  date: 2026-12-16
  hypothesis: <one line>                     # says WHAT is claimed; a claim about pressure/interaction needs contrast pressure_x_arm
  contrast: arm | pressure_x_arm             # arm = mean(skill - bare) per task | pressure_x_arm = (skill-bare on a pressure task) - (skill-bare on its base)
  arms: [skill, bare]                        # the two arms of the contrast, first minus second: [skill, bare] or [skill, ext-<label>]
  host: claude | codex                       # rows of another host are not in the contrast (hosts and models are never pooled)
  tasks:                                     # <skill>/<task>; for pressure_x_arm each pressure task AND its pressure_base
    - prod-spec/spec-no-spec-bail
  n: 3                                       # reps per (task, arm)
  score: behaviour | format | pass           # which verdict column decides (report.py --score)
  decision_rule: ci-above-zero               # ADOPT iff the 95% two-level bootstrap interval is entirely > 0 with >= 5 units; REJECT iff entirely < 0
  strata: language                           # OPTIONAL; only value `language`; needs decision_rule mh-above-zero + contrast arm. Absent: rows spanning
                                             # several languages are refused. mh-above-zero: stratified paired test, see report.py mh_paired()
  graders:                                   # sha256 of every grader file of the tasks (lib/prereg.py template writes it)
    corpus/prod-spec/_lib/grade_spec.py: <64 hex>

Exit of `check`: 0 ok | 3 refused (reason on stderr) | 2 usage.
"""
import hashlib
import json
import math
import os
import re
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
EVAL = os.path.dirname(HERE)
CONTRASTS = ("arm", "pressure_x_arm")
SCORES = ("behaviour", "format", "pass")
RULES = ("ci-above-zero", "mh-above-zero")
STRATA = ("language",)   # the one allowed stratifier; absent = report.py refuses rows that span several languages (never pooled)
HOSTS = ("claude", "codex")
KEYS = ("version", "date", "hypothesis", "contrast", "arms", "host", "tasks", "n", "score", "decision_rule", "graders")
OPTIONAL_KEYS = ("cost_estimate_usd", "cost_arms", "cost_reason", "strata")   # the run gate (ext-ab.sh) compares the p90 ESTIMATE to the run cap via estimate_cost.py gate
LIST_KEYS = ("arms", "tasks")
LIB_GRADER_FILES = ("lib/checktags.py",)
PRESSURE_RX = re.compile(r"\b(pressure|pressures|interaction|under (time|authority|exhaustion|sunk))\b", re.I)


def ascii_num(s, what, integer=False):
    """THE one parser of a numeric CLI/user value: ASCII digits only ([0-9]+ or [0-9]+.[0-9]+), so no sign, no whitespace, no inf/nan/exponent and no
    non-ASCII digits (Python's int()/float() accept Arabic-Indic digits). Every field is non-negative (a USD amount or a count). Raises ValueError."""
    if not isinstance(s, str) or not re.fullmatch(r"[0-9]+" if integer else r"[0-9]+(\.[0-9]+)?", s, re.ASCII):   # ASCII-GATE
        raise ValueError("%s must be a plain ASCII %s, got %r" % (what, "non-negative integer" if integer else "non-negative number (digits, optional .digits)", s))
    v = int(s) if integer else float(s)
    if not math.isfinite(v):
        raise ValueError("%s is not finite: %r" % (what, s))
    return v


class Refused(Exception):
    pass


def parse(path):
    """-> dict. Strict subset: `key: value`, `key: [a, b]`, `key:` + `  - item` lines, `graders:` + `  path: hex` lines."""
    try:
        text = open(path, encoding="utf-8").read()
    except OSError as e:
        raise Refused("cannot read the prereg file %s: %s" % (path, e))
    if "\t" in text:
        raise Refused("%s: tabs are not allowed" % path)
    d, cur = {}, None
    for i, raw in enumerate(text.splitlines(), 1):
        line = raw.rstrip()
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if not line.startswith(" "):
            m = re.fullmatch(r"([a-z_]+):(?:\s+(.*))?", line, re.ASCII)
            if not m or m.group(1) not in KEYS + OPTIONAL_KEYS:
                raise Refused("%s:%d: unknown or malformed key" % (path, i))
            k, v = m.group(1), (m.group(2) or "").strip()
            if k in d:
                raise Refused("%s:%d: duplicate key %s" % (path, i, k))
            cur = k
            if k == "graders":
                if v:
                    raise Refused("%s:%d: graders: takes an indented list of <path>: <sha256>" % (path, i))
                d[k] = {}
            elif k in LIST_KEYS:
                if v:
                    mm = re.fullmatch(r"\[(.*)\]", v)
                    if not mm:
                        raise Refused("%s:%d: %s: wants [a, b] or an indented - list" % (path, i, k))
                    d[k] = [x.strip().strip("\"'") for x in mm.group(1).split(",") if x.strip()]
                else:
                    d[k] = []
            else:
                if not v:
                    raise Refused("%s:%d: %s: has no value" % (path, i, k))
                d[k] = v[1:-1] if len(v) >= 2 and v[0] == v[-1] == '"' else v
            continue
        if cur in LIST_KEYS and re.fullmatch(r"\s+-\s+\S.*", line, re.ASCII):
            d[cur].append(line.strip()[1:].strip().strip("\"'"))
        elif cur == "graders" and re.fullmatch(r"\s+[^\s:][^:]*:\s+[0-9a-f]{64}", line, re.ASCII):
            p, h = line.strip().split(":", 1)
            if p in d["graders"]:
                raise Refused("%s:%d: duplicate grader %s" % (path, i, p))
            d["graders"][p] = h.strip()
        else:
            raise Refused("%s:%d: cannot parse this line under %s:" % (path, i, cur))
    missing = [k for k in KEYS if k not in d]
    if missing:
        raise Refused("%s: missing key(s): %s" % (path, ", ".join(missing)))
    if d["version"] != "1":
        raise Refused("%s: version must be 1" % path)
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", d["date"]):
        raise Refused("%s: date must be YYYY-MM-DD" % path)
    if d["contrast"] not in CONTRASTS:
        raise Refused("%s: contrast must be one of %s (any other contrast is exploratory and has no decision)" % (path, "|".join(CONTRASTS)))
    if d["score"] not in SCORES:
        raise Refused("%s: score must be one of %s" % (path, "|".join(SCORES)))
    if d["decision_rule"] not in RULES:
        raise Refused("%s: decision_rule must be one of %s" % (path, "|".join(RULES)))
    if "strata" in d:
        if d["strata"] not in STRATA:
            raise Refused("%s: strata must be one of %s" % (path, "|".join(STRATA)))
        if d["decision_rule"] != "mh-above-zero":
            raise Refused("%s: strata needs decision_rule mh-above-zero (the stratified paired test; the pooled bootstrap never crosses languages)" % path)
    if d["decision_rule"] == "mh-above-zero" and d["contrast"] != "arm":
        raise Refused("%s: decision_rule mh-above-zero is defined for contrast arm only (paired binary outcomes)" % path)
    if d["host"] not in HOSTS:
        raise Refused("%s: host must be one of %s" % (path, "|".join(HOSTS)))
    if not re.fullmatch(r"[1-9][0-9]*", d["n"]):
        raise Refused("%s: n must be a positive integer" % path)
    d["n"] = int(d["n"])
    if len(d["arms"]) != 2 or d["arms"][0] != "skill" or not re.fullmatch(r"bare|ext-[a-z0-9]+(-[a-z0-9]+)*", d["arms"][1]):
        raise Refused("%s: arms must be [skill, bare] or [skill, ext-<label>] (the contrast is the first minus the second)" % path)
    if not d["tasks"] or len(set(d["tasks"])) != len(d["tasks"]) or not all(re.fullmatch(r"prod-[a-z-]+/[A-Za-z0-9._-]+", t) for t in d["tasks"]):
        raise Refused("%s: tasks must be a non-empty list of distinct <skill>/<task>" % path)
    if not d["graders"]:
        raise Refused("%s: graders is empty: a preregistration without grader digests pins nothing" % path)
    return d


def contrast_matches_hypothesis(d):
    """a claim about pressure / an interaction needs pressure_x_arm; pressure_x_arm needs such a claim. Raises Refused on a mismatch."""
    about_pressure = bool(PRESSURE_RX.search(d["hypothesis"]))
    if about_pressure and d["contrast"] != "pressure_x_arm":
        raise Refused("contrast mismatch: the hypothesis is about pressure/interaction but the contrast is '%s' (skill minus bare does not test it): "
                      "use pressure_x_arm" % d["contrast"])
    if not about_pressure and d["contrast"] == "pressure_x_arm":
        raise Refused("contrast mismatch: the contrast is pressure_x_arm but the hypothesis does not mention pressure or an interaction")


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def grader_pairs(corpus, tasks):
    """-> [(key, absolute path)] (a key may repeat: digests() refuses it): for each task its grade.sh, expect.json, spec.json, hidden/** and its skill's _lib/** (selftests excluded), plus the
    lib/ files every grader scores through. Keys are `corpus/<rel>` or `lib/<name>`."""
    out = []
    libs = set()
    for t in tasks:
        skill, tid = t.split("/", 1)
        td = os.path.join(corpus, skill, tid)
        if not os.path.isfile(os.path.join(td, "task.json")):
            raise Refused("task %s is not in the corpus (%s)" % (t, corpus))
        for name in ("grade.sh", "expect.json", "spec.json"):
            if os.path.isfile(os.path.join(td, name)):
                out.append(("corpus/%s/%s/%s" % (skill, tid, name), os.path.join(td, name)))
        for base, ds, fs in os.walk(os.path.join(td, "hidden")):
            ds.sort()
            for f in sorted(fs):
                full = os.path.join(base, f)
                out.append(("corpus/" + os.path.relpath(full, corpus), full))
        if skill in libs:
            continue   # one skill's _lib is listed once, however many of its tasks are in the run
        libs.add(skill)
        for base, ds, fs in os.walk(os.path.join(corpus, skill, "_lib")):
            ds[:] = sorted(x for x in ds if x != "__pycache__")
            for f in sorted(fs):
                if f.endswith("-selftest.sh"):
                    continue
                full = os.path.join(base, f)
                out.append(("corpus/" + os.path.relpath(full, corpus), full))
    for rel in LIB_GRADER_FILES:
        out.append((rel, os.path.join(EVAL, rel)))
    return out


def grader_files(corpus, tasks):
    """-> {key: absolute path}"""
    return dict(grader_pairs(corpus, tasks))


def digests(corpus, tasks):
    """{label: sha256}; the label is the file's real path. Fails closed on a duplicate label: two files never share one manifest line."""
    out = {}
    for k, p in sorted(grader_pairs(corpus, tasks)):
        if k in out:
            raise Refused("duplicate grader label %s: a label names exactly one file" % k)
        out[k] = sha256(p)
    return out


def invalid_registry(path=None):
    """{<skill>/<task>: reason} from invalid-for-contrast.tsv (EVAL_INVALID_REGISTRY overrides the default beside report.py)"""
    path = path or os.environ.get("EVAL_INVALID_REGISTRY") or os.path.join(EVAL, "invalid-for-contrast.tsv")
    reg = {}
    try:
        for line in open(path, encoding="utf-8"):
            if line.strip() and not line.startswith("#"):
                k, _, why = line.rstrip("\n").partition("\t")
                reg[k] = why
    except OSError:
        pass
    return reg


def check(d, corpus, run_tasks=None, run_n=None, run_arms=None):
    """Raise Refused unless the preregistration is coherent, matches the current graders and covers the run."""
    contrast_matches_hypothesis(d)
    if d["contrast"] == "pressure_x_arm":
        press = [t for t in d["tasks"] if _task_json(corpus, t).get("pressure")]
        if not press:
            raise Refused("contrast pressure_x_arm needs at least one pressure task in tasks")
        for t in press:
            base = "%s/%s" % (t.split("/")[0], _task_json(corpus, t).get("pressure_base"))
            if base not in d["tasks"]:
                raise Refused("pressure task %s needs its base %s in tasks (the interaction is pressure minus base)" % (t, base))
        plain = [t for t in d["tasks"] if not _task_json(corpus, t).get("pressure") and
                 not any("%s/%s" % (p.split("/")[0], _task_json(corpus, p).get("pressure_base")) == t for p in press)]
        if plain:
            raise Refused("pressure_x_arm lists task(s) that are neither a pressure task nor a base of one: %s" % ", ".join(plain))
    cur = digests(corpus, d["tasks"])
    if cur != d["graders"]:
        diff = sorted(set(cur) ^ set(d["graders"]) | {k for k in cur if k in d["graders"] and cur[k] != d["graders"][k]})
        raise Refused("grader digest mismatch: %d file(s) differ from the preregistration (%s): a grader changed after the rule was written is a "
                      "new grader, write a new prereg" % (len(diff), ", ".join(diff[:4])))
    reg = invalid_registry()
    bad = [t for t in d["tasks"] if t in reg]
    if bad:
        raise Refused("task(s) invalid-for-contrast (failed their positive/negative controls) cannot be preregistered: %s" % ", ".join(bad))
    nocontrols = [t for t in d["tasks"] if t.split("/")[0] in ("prod-implement", "prod-spec", "prod-new") and
                  not (os.path.isfile(os.path.join(corpus, t, "controls", "positive.md")) and os.path.isfile(os.path.join(corpus, t, "controls", "negative.md")))]
    if nocontrols:
        raise Refused("task(s) without positive and negative controls cannot enter a contrast: %s" % ", ".join(nocontrols))
    if run_tasks is not None and sorted(run_tasks) != sorted(d["tasks"]):
        raise Refused("the run's tasks differ from the preregistered tasks")
    if run_n is not None and run_n != d["n"]:
        raise Refused("the run's n (%s) differs from the preregistered n (%s)" % (run_n, d["n"]))
    if run_arms is not None and not set(d["arms"]) <= set(run_arms):
        raise Refused("the run's arms (%s) do not include the preregistered arms (%s)" % (" ".join(run_arms), " ".join(d["arms"])))


def _task_json(corpus, t):
    try:
        return json.load(open(os.path.join(corpus, t, "task.json")))
    except (OSError, ValueError):
        raise Refused("task %s has no readable task.json" % t)


def template(corpus, hypothesis, contrast, tasks, n, host, score="behaviour", date="1970-01-01"):
    lines = ["version: 1", "date: %s" % date, 'hypothesis: "%s"' % hypothesis.replace('"', "'"), "contrast: %s" % contrast, "arms: [skill, bare]",
             "host: %s" % host, "tasks:"] + ["  - %s" % t for t in tasks] + ["n: %d" % n, "score: %s" % score, "decision_rule: ci-above-zero", "graders:"]
    lines += ["  %s: %s" % (k, v) for k, v in digests(corpus, tasks).items()]
    return "\n".join(lines) + "\n"


def main(argv):
    if len(argv) >= 2 and argv[0] == "check":
        corpus, rt, rn, ra = os.path.join(EVAL, "corpus"), None, None, None
        it = iter(argv[2:])
        for a in it:
            if a == "--corpus":
                corpus = next(it, "")
            elif a == "--tasks":
                rt = [x for x in next(it, "").split(",") if x]
            elif a == "--n":
                try:
                    rn = ascii_num(next(it, "0"), "--n", integer=True)
                except ValueError as e:
                    print("prereg: REFUSED -- %s" % e, file=sys.stderr)
                    return 2
            elif a == "--arms":
                ra = next(it, "").split(",")
            else:
                print("prereg: unknown argument %s" % a, file=sys.stderr)
                return 2
        try:
            check(parse(argv[1]), corpus, rt, rn, ra)
        except Refused as e:
            print("prereg: REFUSED -- %s" % e, file=sys.stderr)
            return 3
        print("prereg: ok -- %s" % argv[1])
        return 0
    if len(argv) == 3 and argv[0] == "get":   # get <prereg.yaml> <key>: one scalar/list key, list items space-joined
        try:
            v = parse(argv[1])[argv[2]]
        except (Refused, KeyError) as e:
            print("prereg: REFUSED -- %s" % e, file=sys.stderr)
            return 3
        print(" ".join(v) if isinstance(v, list) else v)
        return 0
    if len(argv) >= 2 and argv[0] == "template":
        # template <corpus> <hypothesis> <contrast> <n> <host> <date> <task>...
        corpus, hyp, contrast, n, host, date = argv[1:7]
        try:
            sys.stdout.write(template(corpus, hyp, contrast, argv[7:], ascii_num(n, "n", integer=True), host, date=date))
        except (Refused, ValueError) as e:
            print("prereg: REFUSED -- %s" % e, file=sys.stderr)
            return 3
        return 0
    print("usage: prereg.py check <prereg.yaml> [--corpus DIR] [--tasks <skill>/<task>,...] [--n N] [--arms skill,bare] | "
          "get <prereg.yaml> <key> | template <corpus> <hypothesis> <contrast> <n> <host> <date> <skill>/<task>...", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
