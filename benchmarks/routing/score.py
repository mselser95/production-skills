#!/usr/bin/env python3
"""Routing proxy scorer for the prod-* skill descriptions.  Run: python3 -I -B benchmarks/routing/score.py

WHAT THIS IS, AND IS NOT.  Claude Code picks a skill with a MODEL reading each SKILL.md `description`.
This scorer calls NO model.  It routes each request in items.jsonl with a deterministic LEXICAL baseline:
BM25 of the request over each description's positive text, minus half the BM25 over its negative text
(the "Not for ..." clauses and the "<thing>: prod-x" redirects).  Below a score floor the answer is `none`.
It is a PROXY: it catches descriptions that drift into each other (shared vocabulary, a swallowed
neighbour, a lost "not for" clause).  It does NOT measure what the real model does: a model reads
paraphrase, intent and Spanish that BM25 cannot, so an absolute number here is not a routing quality
claim, only a tripwire for CHANGE (check.py compares against a committed baseline).  The live mode that
would ask a real model is documented in README.md and is not implemented.

SPLITS.  `dev` items are printed in full (confusion pairs name item ids and text) so descriptions and the
two tuned constants below may be fitted to them.  `heldout` items are printed as NUMBERS ONLY, never text
or ids, so nobody tunes a description to them.  The constants were fitted on dev only.

stdlib only.  Options: --skills-dir D (default: the repo root), --items F, --json (machine output).
Exit 0 always for a scored run; 2 on a malformed input (no skills, bad items): a scorer that cannot run
must not look like a score.
"""
import json
import math
import os
import re
import sys
import unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
K1, B = 1.5, 0.75
NEG_WEIGHT = 0.5      # chosen a priori
NONE_FLOOR = 1.0      # chosen a priori: below this top score the router answers `none`
STOP = set("""a an the of to in on for and or is are be it its this that these those with without we our you your i my me
what which who how do does did can could should would will not no as at by from into than then there so if but all any
now before after first up out over per via yes just also have has had more most one two ever never only
de la el los las un una unos unas y o en con sin por para que se es son mi tu su al lo esto esta este estos estas del
nuestro nuestra hacer hace hacé ya como cual cuales""".split())
# Spanish -> English cues for the query side only (the descriptions are English).  Small on purpose:
# a bigger map would turn the proxy into a translation test.
ES = {"diseña": "design", "disena": "design", "arquitectura": "architecture", "base": "database", "datos": "database",
      "cola": "queue", "cache": "caching", "replica": "replica", "lectura": "read", "trafico": "topology",
      "contexto": "context", "resuelto": "resolved", "plan": "plan", "planifica": "plan", "cambio": "change",
      "codigo": "code", "tarea": "task", "tareas": "task", "implementa": "implement", "implementar": "implement",
      "revisa": "review", "revision": "review", "hallazgos": "findings", "repo": "repo", "nuevo": "new",
      "servicio": "service", "desde": "greenfield", "cero": "greenfield", "estandar": "standard",
      "existente": "existing", "inventario": "inventory", "onboarding": "onboarding", "consulta": "query",
      "lenta": "slow", "indice": "index", "plan": "plan", "ejecucion": "plan", "bloqueos": "locks", "locks": "locks",
      "incidente": "incident", "regresion": "regression", "fixture": "fixture", "outage": "incident",
      "verificacion": "verification", "permanente": "permanent", "trunk": "trunk", "rojo": "red",
      "revert": "revert", "cuarentena": "quarantine", "flaky": "flaky", "clasificalo": "classify",
      "bisect": "bisect", "candidatos": "candidate", "candidato": "candidate", "tests": "tests",
      "clausulas": "clause", "contrato": "contract", "invariantes": "invariants", "ratificacion": "ratification",
      "cola": "queue", "lote": "batch", "promocion": "promotion", "carril": "lane", "casos": "cases",
      "aceptacion": "acceptance", "verde": "green", "mascara": "write-mask", "escritura": "write"}


def norm(s):
    s = unicodedata.normalize("NFKD", s.lower())
    return "".join(c for c in s if not unicodedata.combining(c))


def stem(w):
    for suf in ("ing", "ed", "es", "s"):
        if len(w) > len(suf) + 3 and w.endswith(suf):
            return w[: -len(suf)]
    return w


def toks(s, query=False):
    out = []
    for w in re.findall(r"[a-z0-9]+", norm(s)):
        if w in STOP or w == "prod" or len(w) < 2:
            continue
        if query and w in ES:
            out.append(stem(ES[w]))
        out.append(stem(w))
    return out


def description(path):
    """The frontmatter `description:` value, folded or inline (stdlib: no YAML)."""
    lines = open(path, encoding="utf-8").read().split("\n")
    if not lines or lines[0].strip() != "---":
        raise ValueError(f"{path}: no frontmatter")
    for i in range(1, len(lines)):
        if lines[i].strip() == "---":
            break
        m = re.match(r"description:\s*(.*)$", lines[i])
        if m:
            first = m.group(1).strip()
            if first in (">", "|", ">-", "|-"):
                body = []
                for ln in lines[i + 1:]:
                    if ln.strip() == "---" or (ln and not ln[0].isspace()):
                        break
                    body.append(ln.strip())
                return " ".join(b for b in body if b)
            return first.strip("\"'")
    raise ValueError(f"{path}: no description")


def split_description(desc):
    """(positive, negative): a clause with `not for` or a `<thing>: prod-x` redirect is negative evidence."""
    pos, neg = [], []
    for cl in re.split(r"(?<=[.;])\s+|;\s*", desc):
        low = cl.lower()
        if "not for" in low or re.search(r":\s*prod-[a-z-]+", low) or low.startswith("not "):
            neg.append(cl)
        else:
            pos.append(cl)
    return " ".join(pos), " ".join(neg)


def load_skills(skills_dir):
    skills = {}
    for d in sorted(os.listdir(skills_dir)):
        p = os.path.join(skills_dir, d, "SKILL.md")
        if d.startswith("prod-") and os.path.isfile(p):
            pos, neg = split_description(description(p))
            skills[d] = (toks(pos), toks(neg))
    if not skills:
        raise ValueError(f"no prod-*/SKILL.md under {skills_dir}")
    return skills


def bm25(q, doc, idf, avg):
    tf = {}
    for w in doc:
        tf[w] = tf.get(w, 0) + 1
    s = 0.0
    for w in set(q):
        f = tf.get(w, 0)
        if f:
            s += idf.get(w, 0.0) * f * (K1 + 1) / (f + K1 * (1 - B + B * len(doc) / avg))
    return s


def route(request, skills, idf, avg):
    q = toks(request, query=True)
    sc = {n: bm25(q, p, idf, avg) - NEG_WEIGHT * bm25(q, ng, idf, avg) for n, (p, ng) in skills.items()}
    best = sorted(sc.items(), key=lambda kv: (-kv[1], kv[0]))[0]
    return ("none" if best[1] < NONE_FLOOR else best[0]), best[1]


def load_items(path):
    items = []
    for n, ln in enumerate(open(path, encoding="utf-8"), 1):
        if not ln.strip():
            continue
        o = json.loads(ln)
        for k in ("id", "request", "expected", "split"):
            if k not in o:
                raise ValueError(f"{path}:{n}: missing {k}")
        if o["split"] not in ("dev", "heldout"):
            raise ValueError(f"{path}:{n}: split must be dev|heldout")
        items.append(o)
    if not items:
        raise ValueError(f"{path}: no items")
    return items


def predict(skills_dir, items_path):
    """Route every item.  Returns ({id: item}, {split: [(item, got, ok), ...]}) in items.jsonl order."""
    skills = load_skills(skills_dir)
    items = load_items(items_path)
    docs = [p + ng for p, ng in skills.values()]
    avg = sum(len(d) for d in docs) / len(docs)
    df = {}
    for d in docs:
        for w in set(d):
            df[w] = df.get(w, 0) + 1
    idf = {w: math.log(1 + (len(docs) - c + 0.5) / (c + 0.5)) for w, c in df.items()}
    rows = {"dev": [], "heldout": []}
    for it in items:
        got, sc = route(it["request"], skills, idf, avg)
        ok = got == it["expected"] or got in it.get("alternates", [])
        rows[it["split"]].append((it, got, ok))
    return {it["id"]: it for it in items}, sorted(skills) + ["none"], rows


def measure(skills_dir, items_path):
    by_id, names, allrows = predict(skills_dir, items_path)
    res = {}
    for split in ("dev", "heldout"):
        rows = allrows[split]
        n = len(rows)
        per, pairs = {}, {}
        for s in names:
            tp = sum(1 for it, g, ok in rows if it["expected"] == s and ok)
            exp = sum(1 for it, g, ok in rows if it["expected"] == s)
            pred = sum(1 for it, g, ok in rows if g == s)
            right = sum(1 for it, g, ok in rows if g == s and ok)
            per[s] = {"n": exp, "recall": (tp / exp) if exp else None, "precision": (right / pred) if pred else None}
        for it, g, ok in rows:
            if not ok:
                pairs.setdefault(f"{it['expected']}->{g}", []).append(it["id"])
        res[split] = {"n": n, "top1": sum(1 for r in rows if r[2]) / n if n else None, "per_skill": per,
                      "pairs": {k: v for k, v in pairs.items()}}
    return res, by_id


def render(res, by_id):
    out = []
    for split in ("dev", "heldout"):
        r = res[split]
        out.append(f"== {split}: n={r['n']} top-1={r['top1']:.3f}")
        out.append(f"  {'skill':18} {'n':>3} {'recall':>7} {'precision':>9}")
        for s, v in r["per_skill"].items():
            f = lambda x: "   -  " if x is None else f"{x:7.2f}"
            out.append(f"  {s:18} {v['n']:3d} {f(v['recall'])} {f(v['precision']):>9}")
        out.append("  confusion pairs (expected->routed: count):")
        ranked = sorted(r["pairs"].items(), key=lambda kv: (-len(kv[1]), kv[0]))
        for k, ids in ranked:
            if split == "dev":
                out.append(f"    {k}: {len(ids)}  " + "; ".join(f"{i} {by_id[i]['request'][:60]!r}" for i in ids[:3]))
            else:
                out.append(f"    {k}: {len(ids)}")
    return "\n".join(out)


def main(argv):
    sd, ip, js = ROOT, os.path.join(HERE, "items.jsonl"), False
    a = list(argv)
    while a:
        x = a.pop(0)
        if x == "--skills-dir" and a:
            sd = a.pop(0)
        elif x == "--items" and a:
            ip = a.pop(0)
        elif x == "--json":
            js = True
        else:
            print(f"score: unknown argument {x}", file=sys.stderr)
            return 2
    try:
        res, by_id = measure(sd, ip)
    except (ValueError, OSError, json.JSONDecodeError) as e:
        print(f"score: {e}", file=sys.stderr)
        return 2
    if js:
        print(json.dumps(res, sort_keys=True))
    else:
        print(render(res, by_id))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
