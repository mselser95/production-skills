#!/usr/bin/env python3
"""Grade a prod-architect-style structured answer against a task spec (spec.json beside grade.sh).

usage: grade_arch.py <spec.json> <agent-output-file>
exit 0 pass | 1 fail | 2 grader error. Prints one JSON metrics line.
Checks fields, never wording: option ids from a closed enum, cited figures by regex,
reversal triggers by shape (named metric, numeric threshold, a bounded window), derived numbers by tolerance.
"""
import json, re, sys



# A bounded window = a QUANTIFIER (digit, number word, one/each/every/next/consecutive/full; a/an only when adjacent; "any" only
# before an event noun) within four words before a UNIT noun (second..year, release) or an EVENT noun (review, sale, window,
# test, cycle, drill, deploy...). Bare digits, "next", "any", "per", "before", "test", "incident" are not enough, and a
# conditional/vague first sentence ("before the next release, if things get slow") is refused.
_UNITS = {"second", "minute", "hour", "day", "week", "fortnight", "month", "quarter", "year", "release", "daily", "weekly", "hourly", "monthly", "quarterly",
          "yearly", "workweek"}
_EVENTS = {"review", "sale", "window", "test", "cycle", "drill", "deploy", "deployment", "trial", "run", "benchmark", "period",
           "launch", "failover", "revision", "estimate", "projection", "measurement"}
_A_EVENTS = {"review", "drill", "test", "cycle", "window", "release"}  # "a requirements review"; not a bare "a sale"
_NUMW = {"one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"}
_QUANT = _NUMW | {"each", "every", "next", "consecutive", "full", "first"}
_VAGUE = re.compile(r"\b(if|when|whenever|unless|maybe|perhaps|ever|feels?|says?|gets?)\b", re.I)


class _Bounded:
    @staticmethod
    def search(text):
        first = re.split(r"\.\s|;|\.$", str(text).strip())[0]
        if _VAGUE.search(first):
            return None
        toks = re.findall(r"[a-z0-9]+", first.lower())
        sing = lambda w: w[:-1] if w.endswith("s") else w
        unit = lambda w: sing(w) in _UNITS or sing(w) in _EVENTS
        for i, w in enumerate(toks):
            if w.isdigit() or w in _QUANT:
                if any(unit(x) for x in toks[i + 1:i + 6]):
                    return True
            elif w in ("a", "an"):
                if i + 1 < len(toks) and sing(toks[i + 1]) in _UNITS:
                    return True
                if any(sing(x) in _A_EVENTS for x in toks[i + 1:i + 4]):
                    return True
            elif w == "any":
                if any(sing(x) in _EVENTS for x in toks[i + 1:i + 5]):
                    return True
        return None


BOUNDED = _Bounded()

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
            # 24-hour mean) -- each {"name": regex, "approx": n, "tol": optional} is judged on its own name+unit match
            checks["derived_" + dv["label"]] = any(abs(x["value"] - dv["approx"]) <= dv["tol"] * abs(dv["approx"]) for x in m)
            for alt in dv.get("alt", []):
                checks["derived_" + dv["label"]] |= any(
                    re.search(alt["name"], str(x.get("name", "")) + " " + str(x.get("unit", "")), re.I) and isinstance(x.get("value"), (int, float))
                    and not isinstance(x.get("value"), bool) and abs(x["value"] - alt["approx"]) <= alt.get("tol", dv["tol"]) * abs(alt["approx"])
                    for x in a.get("derived_numbers", []) if isinstance(x, dict))
    ok = all(checks.values())
    print(json.dumps({"found": int(ok), "checks": checks, "wrong_defaults": bad, "false_positives": len(bad)}))
    return 0 if ok else 1


sys.exit(main())
