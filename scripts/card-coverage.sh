#!/usr/bin/env bash
# card-coverage.sh -- what does the architect NOT know yet?
#   (1) every row of the cite index is cited by >= 1 live card, or is in the ledger;
#   (2) every module under prod-new/modules (id from module.json) is named as a tool/alternative by >= 1 live card, or ledgered;
#   (3) every card's cites resolve (delegated: the card lint must pass);
#   (4) a superseded card (superseded_by set) is not coverage.
# usage: card-coverage.sh [--cards DIR] [--index TSV] [--ledger TSV] [--modules DIR] [--lint PY] [--today YYYY-MM-DD] [--allow-empty]
# Without the index file it FAILS unless --allow-empty (then sources are not checked, and zero cards are tolerated).
# Ledger TSV: kind(source|module) item owner reason expiry(YYYY-MM-DD, <= 90 days out); "# max-rows: N" must equal the row count.
# Output: one line per uncovered item, then "N sources, M covered, K ledgered; N modules, M covered, K ledgered". Exit 0 only clean.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export CC_HERE="$here"
exec python3 -I -B - "$@" <<'PY'
import datetime, json, os, re, subprocess, sys
here = os.environ["CC_HERE"]
cards = os.path.join(here, "prod-architect", "cards")
opt = {"--cards": cards, "--index": os.path.join(cards, "index.tsv"), "--ledger": os.path.join(cards, "coverage-ledger.tsv"),
       "--modules": os.path.join(here, "prod-new", "modules"), "--lint": os.path.join(here, "scripts", "card-lint.py"),
       "--today": datetime.date.today().isoformat()}
allow_empty, a, i = False, sys.argv[1:], 0
bad = []
while i < len(a):
    if a[i] == "--allow-empty":
        allow_empty = True; i += 1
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
mods = cl.module_ids(opt["--modules"], mf) or set()
out += ["FAIL " + x for x in mf]
if not mods:
    out.append("FAIL no modules under %s" % opt["--modules"])
# sources, from the index
src, have_index = [], os.path.isfile(opt["--index"])
if have_index:
    for l in open(opt["--index"], encoding="utf-8").read().split("\n"):
        if l.strip() and not l.startswith("#"):
            src.append(l.split("\t")[0].strip())
if have_index and not src:
    out.append("FAIL index %s has no data rows (--allow-empty is for a MISSING index only)" % opt["--index"])
elif not have_index and not allow_empty:
    out.append("FAIL no index at %s (pass --allow-empty only until the index lands)" % opt["--index"])
# cards, through the lint's own parser (--dump)
live_cites, live_tools = set(), set()
ncards = len([f for r, _, fs in os.walk(opt["--cards"]) for f in fs if f.endswith(".md") and f != "SCHEMA.md"]) if os.path.isdir(opt["--cards"]) else 0
if ncards == 0 and allow_empty:
    pass
else:
    cmd = [sys.executable, "-I", "-B", opt["--lint"], opt["--cards"], "--modules", opt["--modules"], "--dump"]
    cmd += ["--index", opt["--index"]] if have_index else ["--no-index"]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        out.append("FAIL card-lint failed (rc %d): %s" % (r.returncode, " | ".join(r.stdout.strip().split("\n")[-3:] + r.stderr.strip().split("\n")[-1:])[:300]))
    for l in r.stdout.split("\n"):
        if l.startswith("CARD\t"):
            f = l.split("\t")
            if len(f) != 5:
                out.append("FAIL unparsable lint dump line: %s" % l[:80]); continue
            if f[4]:
                continue  # superseded: not coverage
            live_cites.update(csv(f[2])); live_tools.update(csv(f[3]))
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
# coverage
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
            out.append("UNCOVERED %s %s" % (kind, it))
    for (k, it) in led:
        if k == kind and it not in items and (kind == "module" or have_index):
            out.append("FAIL ledger row for unknown %s %s" % (kind, it))
    return cov, led_n
sc, sl = judge("source", set(src), live_cites)
mc, ml = judge("module", mods, live_tools)
if out: print("\n".join(out))
print("%d sources, %d covered, %d ledgered; %d modules, %d covered, %d ledgered" % (len(set(src)), sc, sl, len(mods), mc, ml))
sys.exit(1 if out else 0)
PY
