#!/usr/bin/env bash
# card-coverage.sh -- what does the architect NOT know yet?
#   (1) every row of the cite index is COVERED, or is in the ledger. Covered iff (a) decision bullets (Choose / Avoid / Failure
#       modes; counted once per bullet, identical or struck-through or quoted text never) cite it in >= 2 DISTINCT live cards,
#       or (b) it is the header `cite:` of a live card that ALSO cites it in >= 1 of its own decision bullets. A header cite
#       alone, or any number of bullets in one card, covers nothing;
#   (2) every module under prod-new/modules (id from module.json) is a TOOL of >= 1 live card's decision (the header `tools:` or a
#       `[tools:]` on a Choose bullet; a mention in Alternatives or on an Avoid bullet is not a tool), or ledgered;
#   (3) every card's cites resolve (delegated: the card lint must pass);
#   (4) a superseded card (superseded_by set) is not coverage.
#   (5) THIN sources (covered by exactly the minimum: rule (b) with no second card, or rule (a) with exactly 2 cards and no
#       backed header) are listed with their cards; their count may fall, never rise past "# max-thin: N" in ratchet.tsv.
#   (5b) a card citing exactly ONE distinct source (header + decision bullets) counts toward "# max-single-source: N" in
#       ratchet.tsv: the count may fall, never rise (a tree without the key skips the check).
#   (6) every max-* of ratchet.tsv and the ledger's max-rows must not exceed the value on the base ref (--base REF, default
#       origin/master; CI=true makes an unreadable base a FAIL, else a NOTE); a rise needs a '# raise: <key> <old>-><new> <reason>' line.
# usage: card-coverage.sh [--cards DIR] [--index TSV] [--ledger TSV] [--ratchet TSV] [--base REF] [--repo DIR] [--base-ratchet FILE] [--base-ledger FILE] [--modules DIR] [--lint PY] [--today YYYY-MM-DD] [--allow-empty] [--report]
# --report prints one line per source: id, state, header cards, bullet count and the cards that made it covered (audit trail).
# Without the index file it FAILS unless --allow-empty (then sources are not checked, and zero cards are tolerated).
# Ledger TSV: kind(source|module) item owner reason expiry(YYYY-MM-DD, <= 90 days out); "# max-rows: N" must equal the row count.
# Output: one line per uncovered item, then "N sources, M covered, K ledgered; N modules, M covered, K ledgered". Exit 0 only clean; 1 a finding; 2 refused (bad arguments, no modules, no index or an empty one, a lint that refused): nothing was checked.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export CC_HERE="$here"
exec python3 -I -B - "$@" <<'PY'
import datetime, json, os, re, subprocess, sys
here = os.environ["CC_HERE"]
cards = os.path.join(here, "prod-architect", "cards")
opt = {"--cards": cards, "--index": os.path.join(cards, "index.tsv"), "--ledger": os.path.join(cards, "coverage-ledger.tsv"), "--ratchet": os.path.join(cards, "ratchet.tsv"), "--base": "origin/master", "--repo": here, "--base-ratchet": "", "--base-ledger": "",
       "--modules": os.path.join(here, "prod-new", "modules"), "--lint": os.path.join(here, "scripts", "card-lint.py"),
       "--today": datetime.date.today().isoformat()}
K = 2  # distinct live cards whose decision bullets must cite a source that no card backs from its header
allow_empty, report, a, i = False, False, sys.argv[1:], 0
bad = []
while i < len(a):
    if a[i] == "--allow-empty":
        allow_empty = True; i += 1
    elif a[i] == "--report":
        report = True; i += 1
    elif a[i] in opt and i + 1 < len(a):
        opt[a[i]] = a[i + 1]; i += 2
    else:
        print("card-coverage: bad argument %s" % a[i]); sys.exit(2)
try:
    today = datetime.date.fromisoformat(opt["--today"])
except ValueError:
    print("card-coverage: bad --today"); sys.exit(2)
out = []  # one line per problem

def csv(v): return [x for x in v.split(",") if x]

# modules, from the tree, through the lint's own reader (one function for both gates)
import importlib.util
spec = importlib.util.spec_from_file_location("card_lint", opt["--lint"])
cl = importlib.util.module_from_spec(spec); spec.loader.exec_module(cl)
mf = []
refused = False  # a FAIL that means "nothing was checked" (no modules, no index, a refusing lint): exit 2, never 1
mods = cl.module_ids(opt["--modules"], mf) or set()
out += ["FAIL " + x for x in mf]
if not mods:
    out.append("FAIL no modules under %s" % opt["--modules"]); refused = True
# sources, from the index
src, have_index = [], os.path.isfile(opt["--index"])
doc_auth = {}  # doc:<id> row -> the card ids its authoritative_for column names (column 8)
if have_index:
    for l in open(opt["--index"], encoding="utf-8").read().split("\n"):
        if l.strip() and not l.startswith("#"):
            fl = [x.strip() for x in l.split("\t")]
            src.append(fl[0])
            if fl[0].startswith(("doc:", "bench:")):
                doc_auth[fl[0]] = csv(fl[7]) if len(fl) > 7 else []
if have_index and not src:
    out.append("FAIL index %s has no data rows (--allow-empty is for a MISSING index only)" % opt["--index"]); refused = True
elif not have_index and not allow_empty:
    out.append("FAIL no index at %s (pass --allow-empty only until the index lands)" % opt["--index"]); refused = True
# cards, through the lint's own parser (--dump)
live_tools = set()
live_ids = set()
seen_bullets = set()
single_cards = []  # live cards citing exactly ONE distinct source
hdr_cards, bul_n = {}, {}  # src -> [card ids with it as header cite]; src -> {card id: bullets citing it}
ncards = len([f for r, _, fs in os.walk(opt["--cards"]) for f in fs if f.endswith(".md") and f != "SCHEMA.md"]) if os.path.isdir(opt["--cards"]) else 0
if ncards == 0 and allow_empty:
    pass
else:
    cmd = [sys.executable, "-I", "-B", opt["--lint"], opt["--cards"], "--modules", opt["--modules"], "--dump"]
    cmd += ["--index", opt["--index"]] if have_index else ["--no-index"]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        if r.returncode == 2: refused = True  # the lint refused (nothing checked): so does this
        out.append("FAIL card-lint failed (rc %d): %s" % (r.returncode, " | ".join(r.stdout.strip().split("\n")[-3:] + r.stderr.strip().split("\n")[-1:])[:300]))
    for l in sorted(r.stdout.split("\n")):
        if l.startswith("CARD\t"):
            f = l.split("\t")
            if len(f) != 9:
                out.append("FAIL unparsable lint dump line: %s" % l[:80]); continue
            if f[4]:
                continue  # superseded: not coverage
            live_ids.add(f[1])
            live_tools.update(csv(f[8]))  # decision tools: header + [tools:] bullets; a module only named in Alternatives is not a tool of any decision
            if f[5]:
                hdr_cards.setdefault(f[5], []).append(f[1])
            card_srcs = set(csv(f[2]))  # the lint's own "cites": header cite + Choose/Avoid cites, distinct
            if len(card_srcs) == 1:
                single_cards.append(f[1])
            for hs in csv(f[7]):  # one bullet text counts ONCE across the whole library (a copied card covers nothing)
                h, _, cs = hs.partition("=")
                if h in seen_bullets:
                    continue
                seen_bullets.add(h)
                for sname in cs.split("+"):
                    bul_n.setdefault(sname, {})[f[1]] = bul_n.get(sname, {}).get(f[1], 0) + 1
# ledger
led, rows = {}, 0
pin = None
if os.path.isfile(opt["--ledger"]):
    for n, l in enumerate(open(opt["--ledger"], encoding="utf-8", newline="").read().split("\n"), 1):
        if not l.strip():
            continue
        if "\r" in l:
            rows += 1
            out.append("FAIL ledger line %d: CR in line (malformed, use LF)" % n); continue
        m = re.match(r"^#\s*max-rows:\s*(\d+)\s*$", l)
        if m:
            pin = int(m.group(1)); continue
        if l.startswith("#"):
            continue
        f = l.split("\t")
        rows += 1
        if len(f) != 5 or not all(x.strip() for x in f):
            out.append("FAIL ledger line %d: need kind, item, owner, reason, expiry" % n); continue
        kind, item, owner, reason, exp = [x.strip() for x in f]
        if kind not in ("source", "module"):
            out.append("FAIL ledger line %d: kind %r not source|module" % (n, kind)); continue
        if not re.fullmatch(r"[a-z][a-z0-9-]{2,}", owner) or owner in ("tbd", "todo", "none", "unknown", "owner", "team", "n-a", "xxx", "unassigned"):
            out.append("FAIL ledger line %d: owner %r is not a name" % (n, owner))
        try:
            d = datetime.date.fromisoformat(exp)
            if d < today:
                out.append("FAIL ledger %s %s: expired %s" % (kind, item, exp))
            elif (d - today).days > 90:
                out.append("FAIL ledger %s %s: expiry %s is more than 90 days out" % (kind, item, exp))
        except ValueError:
            out.append("FAIL ledger line %d: bad expiry %r" % (n, exp))
        if (kind, item) in led:
            out.append("FAIL ledger %s %s: duplicate row" % (kind, item))
        led[(kind, item)] = 1
    if pin is None:
        out.append("FAIL ledger has no '# max-rows: N' pin")
    elif pin != rows:
        out.append("FAIL ledger has %d rows but pins max-rows %d" % (rows, pin))
elif not allow_empty:
    out.append("FAIL no ledger at %s" % opt["--ledger"])
# ratchet: values, duplicate/garbage keys, and the base-ref comparison (a max-* may fall, never rise without a raise line)
rvals, rraises, rerrs = cl.read_ratchet(opt["--ratchet"])
out += ["FAIL " + e for e in rerrs]
max_thin = rvals.get("max-thin")
max_single = rvals.get("max-single-source")  # absent: the single-source check is off (a tree without the pin)
if max_thin is None and not allow_empty:
    out.append("FAIL no '# max-thin: N' in ratchet file %s" % opt["--ratchet"])
def base_text(override, path):
    """text of PATH at the base ref, '' when the file is new there, None when no comparison is possible (note emitted)."""
    if override:
        return open(override, encoding="utf-8").read() if os.path.isfile(override) else ""
    ap = os.path.abspath(path)
    repo = os.path.abspath(opt["--repo"])
    if not ap.startswith(repo + os.sep):
        print("NOTE base comparison skipped for %s: outside the repo tree" % path); return None
    git = ["git", "-C", opt["--repo"]]
    if subprocess.run(git + ["rev-parse", "--git-dir"], capture_output=True).returncode != 0:
        print("NOTE base comparison skipped: not a git tree"); return None
    ref = opt["--base"]
    if subprocess.run(git + ["rev-parse", "--verify", "-q", ref + "^{commit}"], capture_output=True).returncode != 0:
        if os.environ.get("CI") == "true":
            out.append("FAIL cannot read base ref %s in CI (fetch-depth 0?): the ratchets cannot be compared, so they cannot be trusted" % ref)
        else:
            print("NOTE base comparison skipped: no ref %s" % ref)
        return None
    r = subprocess.run(git + ["show", "%s:%s" % (ref, os.path.relpath(ap, repo))], capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else ""
def compare_base(label, path, override, cur, raises):
    txt = base_text(override, path)
    if txt is None:
        return
    import tempfile
    with tempfile.NamedTemporaryFile("w", suffix=".tsv", delete=False) as t:
        t.write(txt)
    base, braises, _ = cl.read_ratchet(t.name); os.unlink(t.name)
    # a raise line authorises a rise only when it is NEW in this change (absent from the base, reason included) and its numbers are
    # exactly base -> current. A line already on the base authorises nothing and is not an error (master stays green after a merge).
    valid, seen_new = [], set()
    for r in raises:
        k, old, new, why = r
        if r in braises:
            print("NOTE %s: raise line '%s %d->%d' already on base, no longer needed: delete at leisure" % (label, k, old, new)); continue
        if (k, old, new) in seen_new:
            out.append("FAIL %s: duplicate new raise line '# raise: %s %d->%d ...': keep one" % (label, k, old, new)); continue
        seen_new.add((k, old, new))
        if k in cur and k in base and cur[k] == new and base[k] == old and new > old:
            valid.append(r)
        else:
            out.append("FAIL %s: stale raise line '# raise: %s %d->%d ...' matches no change (base %s, current %s): delete that line"
                       % (label, k, old, new, base.get(k, "-"), cur.get(k, "-")))
    for k, v in sorted(cur.items()):
        if k not in base:
            print("NOTE %s: %s is new (no value on the base ref)" % (label, k)); continue
        if v > base[k]:
            ok = [r for r in valid if r[0] == k]
            if ok:
                print("RAISE %s %s %d->%d: %s" % (label, k, base[k], v, ok[0][3]))
            else:
                out.append("FAIL %s: %s rose %d->%d on the base ref with no '# raise: %s %d->%d <reason>' line" % (label, k, base[k], v, k, base[k], v))
        elif v < base[k]:
            print("NOTE %s: %s fell %d->%d (good)" % (label, k, base[k], v))
compare_base("ratchet.tsv", opt["--ratchet"], opt["--base-ratchet"], rvals, rraises)
if os.path.isfile(opt["--ledger"]):
    lv, lr, le = cl.read_ratchet(opt["--ledger"])
    out += ["FAIL " + e for e in le]
    compare_base("coverage-ledger.tsv", opt["--ledger"], opt["--base-ledger"], lv, lr)
# coverage
def ncards(s): return len(bul_n.get(s, {}))
def backed(s): return [c for c in hdr_cards.get(s, []) if c in bul_n.get(s, {})]
def doc_live(s): return [c for c in doc_auth.get(s, []) if c in live_ids]
# a doc: or bench: source (vendor documentation, a measurement of ours) is covered by ONE live card its row names as authoritative for the figure (the lint has
# already proved that card cites it); the 2-card rule is for books and papers, whose value is breadth. Never THIN.
def covered(s): return bool(doc_live(s)) if s.startswith(("doc:", "bench:")) else bool(backed(s)) or ncards(s) >= K
def thin(s):
    return not s.startswith(("doc:", "bench:")) and covered(s) and ((len(backed(s)) == 1 and ncards(s) == 1) or (not backed(s) and ncards(s) == K))
def why(s):
    if s.startswith(("doc:", "bench:")):
        return "doc authoritative_for=%s live=%s" % ("+".join(doc_auth.get(s, [])) or "-", "+".join(doc_live(s)) or "-")
    h, b = hdr_cards.get(s, []), bul_n.get(s, {})
    return "header=%s backed=%s bullet-cards=%d in %s" % ("+".join(sorted(h)) or "-", "+".join(sorted(backed(s))) or "-", len(b), ",".join("%s:%d" % kv for kv in sorted(b.items())) or "-")
live_cites = {s for s in src if covered(s)}
def judge(kind, items, covered_by):
    cov = led_n = 0
    for it in sorted(items):
        if it in covered_by:
            cov += 1
            if (kind, it) in led:
                out.append("FAIL stale ledger row: %s %s is covered now, remove the row" % (kind, it))
        elif (kind, it) in led:
            led_n += 1
        else:
            out.append("UNCOVERED %s %s%s" % (kind, it, (" (a doc: row needs a live card in its authoritative_for column: %s)" % why(it) if it.startswith(("doc:", "bench:")) else " (needs a header cite its own card backs with a decision bullet, or decision bullets in %d distinct cards: %s)" % (K, why(it))) if kind == "source" else ""))
    for (k, it) in led:
        if k == kind and it not in items and (kind == "module" or have_index):
            out.append("FAIL ledger row for unknown %s %s" % (kind, it))
    return cov, led_n
if report:
    for s in sorted(set(src)):
        print("SOURCE %s %s %s" % (s, "THIN" if thin(s) else "covered" if covered(s) else "UNCOVERED", why(s)))
sc, sl = judge("source", set(src), live_cites)
thins = sorted(s for s in set(src) if thin(s))
for s in thins:
    print("THIN %s: %s" % (s, why(s)))
if max_thin is not None:
    print("thin: %d (ratchet max-thin %d)" % (len(thins), max_thin))
    if len(thins) > max_thin:
        out.append("FAIL %d thin sources exceed ratchet max-thin %d: add the missing decision bullets or edit ratchet.tsv in the same change" % (len(thins), max_thin))
    elif len(thins) < max_thin:
        print("NOTE thin sources fell to %d: lower max-thin in ratchet.tsv to lock the gain" % len(thins))
if max_single is not None:
    print("single-source: %d (ratchet max-single-source %d)" % (len(single_cards), max_single))
    if len(single_cards) > max_single:
        out.append("FAIL %d cards cite exactly one distinct source, over ratchet max-single-source %d: cite a second source in the card or edit ratchet.tsv in the same change" % (len(single_cards), max_single))
    elif len(single_cards) < max_single:
        print("NOTE single-source cards fell to %d: lower max-single-source in ratchet.tsv to lock the gain" % len(single_cards))
mc, ml = judge("module", mods, live_tools)
print("ratchets: thin %d (max %s), ledger rows %d (max %s), raise lines: %s" % (len(thins), max_thin, rows, pin, ", ".join("%s %d->%d" % (r[0], r[1], r[2]) for r in rraises + (cl.read_ratchet(opt["--ledger"])[1] if os.path.isfile(opt["--ledger"]) else [])) or "none"))
if out: print("\n".join(out))
print("%d sources, %d covered, %d ledgered; %d modules, %d covered, %d ledgered" % (len(set(src)), sc, sl, len(mods), mc, ml))
sys.exit(2 if refused else 1 if out else 0)
PY
