#!/usr/bin/env python3
"""heldout-lint.py -- the sealed held-out batch (heldout-2.jsonl) is well formed, unseen and unspent.

Hermetic, no model.  Checks: every item has the corpus fields and split=heldout; ids unique and h2-NNN;
expected is a real prod-* skill dir or none; >= MIN_PER_SKILL items per skill and >= MIN_NONE none items;
confuses names a real skill; no request duplicates (case/space-folded) an items.jsonl request or another
heldout-2 request; provenance json names author, ISO date, no_live_model_saw/no_lexical_scorer_saw true and a
`consumed` list whose rows are {ab, date, commit}; no live-*.tsv, baseline.json or notes file prints a heldout-2
id or request (it would be seen).  A batch is consumed ONCE per description A/B: once `consumed` has a row,
a second row for the same `ab` is refused.
Usage: heldout-lint.py [--dir DIR] [--skills-dir DIR] [--notes-dir DIR]   Exit 0 ok | 1 findings | 2 missing input
"""
import argparse, datetime, glob, json, os, re, sys

MIN_PER_SKILL, MIN_NONE = 10, 20
HERE = os.path.dirname(os.path.abspath(__file__))
fold = lambda s: re.sub(r"\s+", " ", s.strip().lower())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", default=HERE)
    ap.add_argument("--skills-dir", default=os.path.join(HERE, "..", ".."))
    ap.add_argument("--notes-dir", default=os.path.join(HERE, "..", "..", "notes"))
    a = ap.parse_args()
    paths = {k: os.path.join(a.dir, v) for k, v in (("items", "heldout-2.jsonl"), ("prov", "heldout-2.provenance.json"),
                                                    ("dev", "items.jsonl"))}
    for p in paths.values():
        if not os.path.isfile(p):
            print(f"heldout-lint: missing {p}", file=sys.stderr); return 2
    skills = {os.path.basename(os.path.dirname(f)) for f in glob.glob(os.path.join(a.skills_dir, "prod-*", "SKILL.md"))}
    if not skills:
        print("heldout-lint: no prod-* skills found", file=sys.stderr); return 2
    bad = []
    items = []
    for n, ln in enumerate(open(paths["items"], encoding="utf-8"), 1):
        if not ln.strip():
            continue
        try:
            o = json.loads(ln)
        except ValueError:
            bad.append(f"line {n}: not JSON"); continue
        items.append(o)
        for k in ("id", "request", "expected", "alternates", "split", "lang", "confuses"):
            if k not in o:
                bad.append(f"line {n}: missing {k}")
        if o.get("split") != "heldout":
            bad.append(f"{o.get('id')}: split must be heldout (it is the seal)")
        if not re.fullmatch(r"h2-\d{3}", str(o.get("id"))):
            bad.append(f"line {n}: id must be h2-NNN")
        if o.get("expected") != "none" and o.get("expected") not in skills:
            bad.append(f"{o.get('id')}: expected {o.get('expected')!r} is not a skill")
        if o.get("confuses") is not None and o["confuses"] not in skills:
            bad.append(f"{o.get('id')}: confuses {o['confuses']!r} is not a skill")
        if o.get("lang") not in ("en", "es"):
            bad.append(f"{o.get('id')}: lang must be en|es")
        if not str(o.get("request", "")).strip():
            bad.append(f"{o.get('id')}: empty request")
    ids = [o.get("id") for o in items]
    if len(set(ids)) != len(ids):
        bad.append("duplicate ids")
    count = {}
    for o in items:
        count[o.get("expected")] = count.get(o.get("expected"), 0) + 1
    for s in sorted(skills):
        if count.get(s, 0) < MIN_PER_SKILL:
            bad.append(f"{s}: {count.get(s, 0)} items, need >= {MIN_PER_SKILL}")
    if count.get("none", 0) < MIN_NONE:
        bad.append(f"none: {count.get('none', 0)} items, need >= {MIN_NONE}")
    dev = [json.loads(l)["request"] for l in open(paths["dev"], encoding="utf-8") if l.strip()]
    seen = {fold(r) for r in dev}
    mine = set()
    for o in items:
        r = fold(str(o.get("request", "")))
        if r in seen:
            bad.append(f"{o.get('id')}: request duplicates an items.jsonl request")
        if r in mine:
            bad.append(f"{o.get('id')}: request duplicates another heldout-2 request")
        mine.add(r)
    pv = json.load(open(paths["prov"], encoding="utf-8"))
    for k in ("author", "written_from", "sealed"):
        if not str(pv.get(k, "")).strip():
            bad.append(f"provenance: {k} missing")
    try:
        datetime.date.fromisoformat(str(pv.get("date")))
    except ValueError:
        bad.append("provenance: date is not ISO")
    for k in ("no_live_model_saw", "no_lexical_scorer_saw"):
        if pv.get(k) is not True:
            bad.append(f"provenance: {k} must be true while the batch is unspent")
    ab_seen = set()
    for row in pv.get("consumed", []):
        if not (isinstance(row, dict) and row.get("ab") and row.get("commit") and re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(row.get("date", "")))):
            bad.append(f"provenance: consumed row malformed: {row!r}"); continue
        if row["ab"] in ab_seen:
            bad.append(f"provenance: A/B {row['ab']!r} consumed twice (once per A/B)")
        ab_seen.add(row["ab"])
    # unseen: nothing printed elsewhere may carry an id or a request of the batch
    if not pv.get("consumed"):
        probes = {o["id"] for o in items} | {fold(o["request"]) for o in items}
        files = glob.glob(os.path.join(a.dir, "live*.tsv")) + [os.path.join(a.dir, "baseline.json")] + \
            glob.glob(os.path.join(a.notes_dir, "cycles", "*.md"))
        for f in files:
            if not os.path.isfile(f):
                continue
            txt = open(f, encoding="utf-8", errors="replace").read()
            low = fold(txt)
            for p in probes:
                if (p.startswith("h2-") and re.search(r"\b" + re.escape(p) + r"\b", txt)) or (not p.startswith("h2-") and p in low):
                    bad.append(f"seen: {os.path.basename(f)} prints a heldout-2 id or request ({p[:30]})"); break
    for b in bad:
        print("FAIL", b)
    if bad:
        return 1
    print("heldout-lint ok: %d items, %d per skill min, %d none" % (len(items), min(count.get(s, 0) for s in skills), count.get("none", 0)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
