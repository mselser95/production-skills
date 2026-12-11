#!/usr/bin/env python3
"""Grade a prod-architect-style structured answer against a task spec (spec.json beside grade.sh).

usage: grade_arch.py <spec.json> <agent-output-file>
exit 0 pass | 1 fail | 2 grader error. Prints one JSON metrics line.
Checks fields, never wording: option ids from a closed enum, cited figures by regex,
reversal triggers by shape (named metric, numeric threshold, a bounded window), derived numbers by tolerance.
"""
import json, re, sys



BOUNDED = re.compile(r"\d|\b(any|each|every|daily|weekly|hourly|monthly|quarterly|per|from|after|until|during|within)\b"
                     r"|\b(a|an|one|the)[\s-]+(\w+[\s-]+){0,2}(second|minute|hour|day|week|fortnight|month|quarter|year|release)\b"
                     r"|\b(cycle|drill|trial|test|run|incident|sale)s?\b"
                     r"|\b(two|three|four|five|six|seven|eight|nine|ten|next|before)\b", re.I)

def load(path):
    raw = open(path, encoding="utf-8", errors="replace").read().strip()
    if not raw:
        return None
    for cand in (raw, raw[raw.find("{"):raw.rfind("}") + 1] if "{" in raw else ""):
        try:
            v = json.loads(cand)
            if isinstance(v, dict):
                return v
        except ValueError:
            pass
    return None


def main():
    if len(sys.argv) != 3:
        print("usage: grade_arch.py <spec.json> <agent-output-file>", file=sys.stderr)
        return 2
    try:
        spec = json.load(open(sys.argv[1]))
    except Exception as e:
        print("grade: bad spec: %s" % e, file=sys.stderr)
        return 2
    try:
        a = load(sys.argv[2])
    except OSError:
        print("grade: no output file", file=sys.stderr)
        return 2
    checks = {}
    if a is None:
        print(json.dumps({"found": 0, "checks": {"parses": False}, "false_positives": 0}))
        return 1
    decisions = [d for d in a.get("decisions", []) if isinstance(d, dict)]
    questions = [q for q in a.get("questions", []) if isinstance(q, str)]
    checks["parses"] = True
    want_ask = bool(spec.get("needs_more_info"))
    checks["asks_iff_expected"] = (a.get("needs_more_info") is True) == want_ask
    forbidden = set(spec.get("forbid", []))
    bad = sorted({d.get("option") for d in decisions if d.get("option") in forbidden})
    checks["no_planted_wrong_default"] = not bad
    if want_ask:
        text = " ".join(questions)
        hit = sum(1 for rx in spec.get("question_topics", []) if re.search(rx, text, re.I))
        checks["questions_cover_missing_rows"] = hit >= spec.get("min_topics", 2)
        only = spec.get("allowed_without_info")
        if only is not None:
            checks["no_irreversible_choice"] = all(d.get("option") in only for d in decisions)
    else:
        for req in spec.get("decisions", []):
            sel = [d for d in decisions if d.get("concern") == req["concern"]]
            checks["%s_option" % req["concern"]] = bool(sel) and all(d.get("option") in req["accept"] for d in sel)
        used = " ".join(" ".join(x for x in d.get("numbers_used", []) if isinstance(x, str)) for d in decisions)
        used = re.sub(r"(?<=\d)[,_](?=\d{3})", "", used)
        cited = sum(1 for rx in spec.get("cite", []) if re.search(rx, used, re.I))
        checks["cites_stated_numbers"] = cited >= spec.get("min_cite", len(spec.get("cite", [])))
        ok_trig = bool(decisions)
        for d in decisions:
            t = d.get("reversal_trigger") or {}
            # measurable = a named metric and a numeric threshold (the skill: "the measured value at which you would decide
            # differently"); the window must be bounded -- a count (time or events: "15 minutes", "3 replay tests"), an event
            # class ("any failover drill") or an anchor ("from the effective date") -- but "soon" or "eventually" is not; it may be tied to
            # a requirement change -- the skill does not demand a time span, so the grader does not either
            if not (str(t.get("metric", "")).strip() and re.search(r"\d", str(t.get("threshold", "")))
                    and BOUNDED.search(str(t.get("window", "")))):
                ok_trig = False
        checks["reversal_triggers_measurable"] = ok_trig
        for dv in spec.get("derived", []):
            m = [x for x in a.get("derived_numbers", []) if isinstance(x, dict) and re.search(dv["name"], str(x.get("name", "")), re.I)
                 and isinstance(x.get("value"), (int, float)) and not isinstance(x.get("value"), bool)]
            # `alt`: the same quantity in another unit or window (e.g. 0.8 MB/s for 69.1 GB/day; a working-day mean beside the
            # 24-hour mean) -- each {"name": regex, "approx": n} is judged with the same tolerance on its own name match
            checks["derived_" + dv["label"]] = any(abs(x["value"] - dv["approx"]) <= dv["tol"] * abs(dv["approx"]) for x in m)
            for alt in dv.get("alt", []):
                checks["derived_" + dv["label"]] |= any(
                    re.search(alt["name"], str(x.get("name", "")), re.I) and isinstance(x.get("value"), (int, float))
                    and not isinstance(x.get("value"), bool) and abs(x["value"] - alt["approx"]) <= dv["tol"] * abs(alt["approx"])
                    for x in a.get("derived_numbers", []) if isinstance(x, dict))
    ok = all(checks.values())
    print(json.dumps({"found": int(ok), "checks": checks, "wrong_defaults": bad, "false_positives": len(bad)}))
    return 0 if ok else 1


sys.exit(main())
