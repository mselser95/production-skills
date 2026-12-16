#!/usr/bin/env python3
"""Live trigger eval: ask a REAL model which skill it would invoke for each routing item.

Run: python3 -I -B benchmarks/routing/live.py [--split dev] [--max-calls N] [--max-usd X] [--dry-run]

WHY.  score.py is a lexical proxy (BM25).  Claude Code picks a skill with a MODEL reading the skill list,
so this shows the model the same list the way Claude Code presents it (a system-reminder with one
`- name: description` line per skill) and asks which skill, or none, it would invoke.  Idea and shape from
Anthropic's skill-creator (anthropics/skills, scripts/run_loop.py, Apache-2.0): should-trigger and
should-not-trigger queries, a train/test split.  Nothing is copied from it.

MODEL CHOICE.  Host: Claude only (`claude -p`).  Default model `haiku`: skill selection is a short
classification over a list the model reads, the cheapest Claude model does it, and the cost is ~1/10 of
sonnet.  `--model` overrides it; the model name is part of the cache key.

SPEND.  `--max-calls` (default 120) is a hard cap on UNCACHED calls: a run that needs more is refused
before any call (exit 3).  The estimated USD prints before the first call; `--max-usd` (default 2.0)
refuses a run whose estimate exceeds it, and stops a run whose measured spend reaches it.  Keys are never
read or printed: the `claude` binary owns its own auth.

CACHE.  One file per sha256(model, rendered skill list, query, prompt version) under `--cache-dir`.
A changed description changes every key; an unchanged one is free to re-run.

SPLITS.  `dev` is the default.  `heldout` is refused (exit 2) unless `--heldout` is given, and a held-out
run prints and records counts and rates only, never item ids or text (benchmarks/routing/README.md).

FAKE MODEL.  `--model-cmd 'cmd args'` replaces `claude`: the prompt goes on stdin, the answer comes on
stdout.  live-selftest.sh uses it; nothing else should.
"""
import argparse
import concurrent.futures
import datetime
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import score  # noqa: E402  (stdlib-only sibling: the lexical proxy and the description reader)

PROMPT_VERSION = "v1"
# USD per million tokens (input, output).  Deliberately on the high side: the estimate must not undershoot.
PRICES = {"haiku": (1.0, 5.0), "sonnet": (3.0, 15.0), "opus": (15.0, 75.0)}
OUT_TOKENS = 20
OVERHEAD_TOKENS = 600  # the instruction text and the framing around the list


def skill_list(skills_dir):
    out = []
    for d in sorted(os.listdir(skills_dir)):
        p = os.path.join(skills_dir, d, "SKILL.md")
        if d.startswith("prod-") and os.path.isfile(p):
            out.append((d, score.description(p)))
    if not out:
        raise ValueError(f"no prod-*/SKILL.md under {skills_dir}")
    return out


def render_list(skills):
    """The list as Claude Code's system-reminder carries it."""
    lines = "\n".join(f"- {n}: {d}" for n, d in skills)
    return ("<system-reminder>\nThe following skills are available for use with the Skill tool:\n\n"
            f"{lines}\n</system-reminder>")


def build_prompt(listing, request):
    return (f"{listing}\n\nA user sends this message:\n\n<message>\n{request}\n</message>\n\n"
            "Decide whether to invoke one of the skills above with the Skill tool before answering. "
            "Reply with ONLY the exact name of the single skill you would invoke, or the word none if "
            "no skill fits. No other text.")


def cache_key(model, listing, request):
    h = hashlib.sha256()
    for part in (PROMPT_VERSION, model, listing, request):
        h.update(part.encode("utf-8"))
        h.update(b"\0")
    return h.hexdigest()


def parse_answer(text, names):
    """(skill|'none'|'unparsed')."""
    t = (text or "").strip().strip("`*\"' .\n").lower()
    if t in names or t == "none":
        return t
    found = sorted({n for n in names if re.search(r"(?<![a-z-])" + re.escape(n) + r"(?![a-z-])", t)})
    if len(found) == 1:
        return found[0]
    if not found and re.search(r"\bnone\b", t):
        return "none"
    return "unparsed"


def estimate_usd(model, listing, requests):
    pin, pout = PRICES.get(model, PRICES["sonnet"])
    total = 0.0
    for r in requests:
        tin = (len(listing) + len(r)) / 3.5 + OVERHEAD_TOKENS
        total += (tin * pin + OUT_TOKENS * pout) / 1e6
    return total


def call_model(model, model_cmd, prompt, scratch):
    """-> (answer text, usd).  Real path: claude -p, no tools, no skills, no settings, no session."""
    if model_cmd:
        argv = shlex.split(model_cmd)
    else:
        argv = ["claude", "-p", "--model", model, "--tools", "", "--disable-slash-commands",
                "--no-session-persistence", "--setting-sources", "", "--strict-mcp-config",
                "--system-prompt", "You pick which skill to invoke. Answer with a skill name or none only.",
                "--output-format", "json"]
    r = subprocess.run(argv, input=prompt, capture_output=True, text=True, cwd=scratch, timeout=180)
    if r.returncode != 0:
        raise RuntimeError(f"model command exit {r.returncode}: {r.stderr.strip()[:200]}")
    out, usd = r.stdout, 0.0
    try:
        o = json.loads(out)
        if isinstance(o, dict) and "result" in o:
            out = str(o["result"])
            usd = float(o.get("total_cost_usd") or 0.0)
    except ValueError:
        pass
    return out, usd


def metrics(rows, names):
    """rows: [(expected, alternates, got)].  Pure.  Per skill n/recall/precision and the two global rates.

    right = got is expected or an alternate.  Under-trigger = should-trigger (expected != none) answered
    none or another skill (split into under_none / under_other).  Over-trigger = expected none, answered
    a skill.
    """
    per = {}
    for s in names:
        exp = [r for r in rows if r[0] == s]
        tp = sum(1 for e, a, g in exp if g == e or g in a)
        pred = [r for r in rows if r[2] == s]
        right = sum(1 for e, a, g in pred if g == e or g in a)
        per[s] = {"n": len(exp), "tp": tp, "pred": len(pred), "right": right,
                  "recall": tp / len(exp) if exp else None,
                  "precision": right / len(pred) if pred else None}
    trig = [r for r in rows if r[0] != "none"]
    neg = [r for r in rows if r[0] == "none"]
    ok = lambda r: r[2] == r[0] or r[2] in r[1]  # noqa: E731
    under_none = sum(1 for r in trig if r[2] in ("none", "unparsed"))
    under_other = sum(1 for r in trig if not ok(r) and r[2] not in ("none", "unparsed"))
    over = sum(1 for r in neg if r[2] not in ("none", "unparsed"))
    return {"n": len(rows), "top1": sum(1 for r in rows if ok(r)) / len(rows) if rows else None,
            "per_skill": per, "n_trigger": len(trig), "n_negative": len(neg),
            "under_none": under_none, "under_other": under_other,
            "under_rate": (under_none + under_other) / len(trig) if trig else None,
            "over": over, "over_rate": over / len(neg) if neg else None}


def fmt(x):
    return "-" if x is None else f"{x:.3f}"


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--skills-dir", default=os.path.join(HERE, "..", ".."))
    ap.add_argument("--items", default=os.path.join(HERE, "items.jsonl"))
    ap.add_argument("--split", default="dev", choices=("dev", "heldout"))
    ap.add_argument("--heldout", action="store_true", help="required to run the sealed held-out split")
    ap.add_argument("--model", default="haiku")
    ap.add_argument("--model-cmd", default=None, help="replace `claude` (selftest fake): prompt on stdin")
    ap.add_argument("--cache-dir", default=os.path.join(HERE, ".live-cache"))
    ap.add_argument("--max-calls", type=int, default=120)
    ap.add_argument("--max-usd", type=float, default=2.0)
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--dry-run", action="store_true", help="print the estimate and stop")
    ap.add_argument("--tsv", default=None, help="write the result TSV here")
    a = ap.parse_args(argv)

    if a.split == "heldout" and not a.heldout:
        print("live: the held-out split is sealed; pass --heldout to run it (numbers only)", file=sys.stderr)
        return 2
    try:
        skills = skill_list(a.skills_dir)
        items = [it for it in score.load_items(a.items) if it["split"] == a.split]
    except (ValueError, OSError) as e:
        print(f"live: {e}", file=sys.stderr)
        return 2
    if not items:
        print("live: no items in that split", file=sys.stderr)
        return 2
    names = [n for n, _ in skills]
    listing = render_list(skills)
    keyed = [(it, cache_key(a.model, listing, it["request"])) for it in items]
    os.makedirs(a.cache_dir, exist_ok=True)
    cpath = lambda k: os.path.join(a.cache_dir, k + ".json")  # noqa: E731
    todo = {}
    for it, k in keyed:
        if not os.path.exists(cpath(k)):
            todo.setdefault(k, it["request"])
    est = estimate_usd(a.model, listing, list(todo.values()))
    print(f"live: split={a.split} items={len(items)} cached={len(items) - len(todo)} calls_needed={len(todo)} "
          f"model={a.model} estimated_usd={est:.4f} max_calls={a.max_calls} max_usd={a.max_usd}")
    if len(todo) > a.max_calls:
        print(f"live: REFUSED: {len(todo)} calls needed exceeds --max-calls {a.max_calls}", file=sys.stderr)
        return 3
    if est > a.max_usd:
        print(f"live: REFUSED: estimate {est:.4f} USD exceeds --max-usd {a.max_usd}", file=sys.stderr)
        return 3
    if a.dry_run:
        return 0

    spent, calls, stop = 0.0, 0, False
    scratch = tempfile.mkdtemp(prefix="live-eval.", dir=os.environ.get("TMPDIR") or None)

    def one(kv):
        k, req = kv
        text, usd = call_model(a.model, a.model_cmd, build_prompt(listing, req), scratch)
        got = parse_answer(text, names)
        tmp = cpath(k) + f".{os.getpid()}.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump({"model": a.model, "answer": got, "raw": text.strip()[:200], "usd": usd}, f)
        os.replace(tmp, cpath(k))
        return usd

    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, a.workers)) as ex:
            pending = list(todo.items())
            while pending and not stop:
                batch, pending = pending[:a.workers], pending[a.workers:]
                for usd in ex.map(one, batch):
                    spent += usd
                    calls += 1
                if spent >= a.max_usd:
                    stop = True
    finally:
        try:
            os.rmdir(scratch)
        except OSError:
            pass
    print(f"live: calls_made={calls} spent_usd={spent:.4f}")
    if stop and pending:
        print(f"live: STOPPED: measured spend reached --max-usd {a.max_usd}; {len(pending)} calls not made",
              file=sys.stderr)
        return 3

    got_by_id = {}
    for it, k in keyed:
        with open(cpath(k), encoding="utf-8") as f:
            got_by_id[it["id"]] = json.load(f)["answer"]
    rows = [(it["expected"], it.get("alternates", []), got_by_id[it["id"]]) for it in items]
    m = metrics(rows, names + ["none"])

    # lexical proxy on the same items, for agreement
    _, _, lexrows = score.predict(a.skills_dir, a.items)
    lex = {it["id"]: (g, ok) for it, g, ok in lexrows[a.split]}
    agree = sum(1 for it in items if lex[it["id"]][0] == got_by_id[it["id"]])
    both_ok = sum(1 for it in items if lex[it["id"]][1] and (got_by_id[it["id"]] == it["expected"]
                  or got_by_id[it["id"]] in it.get("alternates", [])))
    lex_ok = sum(1 for it in items if lex[it["id"]][1])
    live_ok = sum(1 for r in rows if r[2] == r[0] or r[2] in r[1])
    n = len(items)
    unparsed = sum(1 for r in rows if r[2] == "unparsed")

    print(f"live: {a.split} n={n} live_top1={fmt(m['top1'])} lexical_top1={fmt(lex_ok / n)} "
          f"unparsed={unparsed}")
    print(f"live: under-trigger {m['under_none'] + m['under_other']}/{m['n_trigger']} = {fmt(m['under_rate'])} "
          f"(answered none {m['under_none']}, another skill {m['under_other']}); "
          f"over-trigger {m['over']}/{m['n_negative']} = {fmt(m['over_rate'])}")
    print(f"live: lexical-vs-live same answer {agree}/{n} = {agree / n:.3f}; both right {both_ok}; "
          f"lexical right only {lex_ok - both_ok}; live right only {live_ok - both_ok}")
    print(f"{'skill':16} {'n':>3} {'recall':>7} {'prec':>7} {'pred':>4}")
    for s in names + ["none"]:
        p = m["per_skill"][s]
        print(f"{s:16} {p['n']:>3} {fmt(p['recall']):>7} {fmt(p['precision']):>7} {p['pred']:>4}")

    if a.tsv:
        sealed = a.split == "heldout"
        with open(a.tsv, "w", encoding="utf-8") as f:
            f.write(f"# live trigger eval {datetime.date.today().isoformat()} split={a.split} model={a.model} "
                    f"prompt={PROMPT_VERSION} spent_usd={spent:.4f} calls={calls}\n")
            f.write("kind\tkey\tn\ttp\tpred\tright\trecall\tprecision\n")
            for s in names + ["none"]:
                p = m["per_skill"][s]
                f.write(f"skill\t{s}\t{p['n']}\t{p['tp']}\t{p['pred']}\t{p['right']}\t{fmt(p['recall'])}\t"
                        f"{fmt(p['precision'])}\n")
            f.write(f"rate\tunder_trigger\t{m['n_trigger']}\t{m['under_none'] + m['under_other']}\t-\t-\t"
                    f"{fmt(m['under_rate'])}\t-\n")
            f.write(f"rate\tover_trigger\t{m['n_negative']}\t{m['over']}\t-\t-\t{fmt(m['over_rate'])}\t-\n")
            f.write(f"agree\tlexical_vs_live\t{n}\t{agree}\t-\t-\t{agree / n:.3f}\t-\n")
            if not sealed:
                f.write("# item rows: id expected live lexical\nkind\tkey\texpected\tlive\tlexical\n")
                for it in items:
                    f.write(f"item\t{it['id']}\t{it['expected']}\t{got_by_id[it['id']]}\t{lex[it['id']][0]}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
