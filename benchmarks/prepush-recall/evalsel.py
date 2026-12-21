#!/usr/bin/env python3
"""evalsel.py <plans-outdir> <ci-status-cache-dir> [repo] -- offline evaluation of history-based check selectors against the pre-push
guard (notes/papers/2026-12-14-predictive-selection.md). Same inputs and same ground truth as classify.py (it is loaded from there, not
copied): plans.sh's heads.tsv + plan-<sha>.txt, and the cached failures-<run id>.txt. Stdlib only, no network, changes nothing.

Ground truth: a head's FIRST-SEEN failing items (classify.py's definition). Every selector is evaluated leave-one-out over TIME: for head t
it sees only heads 0..t-1 (changed paths + first-seen failing items), never head t's own outcome. `run()` hands a selector a TUPLE of the
past; evalsel's selftest (selftest.py) proves a selector that reaches the future is caught.
A selector is `f(past, files, budget_s, weight) -> [item, ...]` (ranked); `fill()` keeps the ranked items that fit the budget in seconds.
"""
import ast, collections, math, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_W = 5  # a gate / job / unknown item: the guard's own floor for a static job


def load_classify():
    """The ground-truth functions of classify.py, exec'd from its source (its top level reads argv and prints, so it is not importable)."""
    src = open(os.path.join(HERE, 'classify.py')).read()
    keep = []
    for n in ast.parse(src).body:
        if isinstance(n, (ast.Import, ast.ImportFrom)) or (isinstance(n, ast.FunctionDef) and n.name in ('items_of', 'verdict')) or (
                isinstance(n, ast.Assign) and getattr(n.targets[0], 'id', '') in ('TS', 'ANSI', 'AGG')):
            keep.append(n)
    ns = {}
    exec(compile(ast.Module(body=keep, type_ignores=[]), 'classify.py', 'exec'), ns)
    return ns


def read_tsv(path):
    out = {}
    for l in open(path):
        if l.startswith('#') or '\t' not in l:
            continue
        a, b = l.rstrip('\n').split('\t')[:2]
        try:
            out[a] = float(b)
        except ValueError:
            pass
    return out


def load_heads(outdir, cache, repo, cl):
    """-> list of dict(sha, files, first_seen:set, guard_sel:set, guard_s:float) for concluded heads, oldest first."""
    heads = [l.rstrip('\n').split('\t') for l in open(os.path.join(outdir, 'heads.tsv'))]
    prev, recs = set(), []
    for sha, rid, concl, at, e, wall, base in heads:
        if concl == 'cancelled':
            continue
        if concl == 'success':
            cur = set()
        else:
            f = os.path.join(cache, 'failures-%s.txt' % rid)
            if not os.path.exists(f):
                continue
            its = cl['items_of'](open(f, errors='replace').read())
            cur = {k for k in its if not (k[0] == 'job' and k[1].split(' (')[0].strip() in cl['AGG'])}
        sel, spent = set(), 0.0
        for l in open(os.path.join(outdir, 'plan-%s.txt' % sha)):
            p = l.rstrip('\n').split('\t')
            if p[0] == 'select' and len(p) >= 4:
                sel.add((p[1], os.path.basename(p[2]) if p[1] == 'suite' else p[2]))
                spent += float(p[3])
        files = subprocess.run(['git', '-C', repo, 'diff', '--name-only', base, sha], capture_output=True, text=True).stdout.split()
        recs.append(dict(sha=sha, files=tuple(files), first_seen=frozenset(cur - prev), guard_sel=sel, guard_s=spent))
        prev = cur if concl == 'failure' else set()
    return recs


def feats(path):
    """A path generalises to itself, its directory and its first two components: co-change on a file alone rarely repeats."""
    parts = path.split('/')
    return {path, os.path.dirname(path) + '/', '/'.join(parts[:2]) + '/'}


def fill(ranked, budget, weight):
    used, out = 0.0, []
    for it in ranked:
        w = weight(it)
        if used + w <= budget + 1e-9:
            out.append(it)
            used += w
    return out


# ---- selectors: score by history, rank by score per second (density), fill the budget ---------------------------------------------------
def cochange_scores(past, files):
    ch, cf = collections.Counter(), collections.Counter()
    for rec in past:
        fs = set().union(*[feats(p) for p in rec[0]]) if rec[0] else set()
        for f in fs:
            ch[f] += 1
            for it in rec[1]:
                cf[(f, it)] += 1
    sc = collections.defaultdict(float)
    for f in set().union(*[feats(p) for p in files]) if files else set():
        for (g, it), n in cf.items():
            if g == f:
                sc[it] = max(sc[it], n / (ch[f] + 1.0))
    return sc


def sel_cochange(past, files, budget, weight):
    sc = cochange_scores(past, files)
    return fill(sorted(sc, key=lambda i: (-sc[i] / weight(i), i)), budget, weight)


def sel_recent(past, files, budget, weight, decay=0.9):
    sc = collections.defaultdict(float)
    for age, rec in enumerate(reversed(past)):
        for it in rec[1]:
            sc[it] += decay ** age
    return fill(sorted(sc, key=lambda i: (-sc[i] / weight(i), i)), budget, weight)


def sel_blend(past, files, budget, weight):
    a, b = cochange_scores(past, files), collections.defaultdict(float)
    for age, rec in enumerate(reversed(past)):
        for it in rec[1]:
            b[it] += 0.9 ** age
    sc = {i: a.get(i, 0.0) + 0.25 * min(1.0, b.get(i, 0.0)) for i in set(a) | set(b)}
    return fill(sorted(sc, key=lambda i: (-sc[i] / weight(i), i)), budget, weight)


def with_guard(inner, extra):
    """guard's own selection first, then `inner` fills `extra` more seconds (the union selector). Needs the guard set: bound by run()."""
    def f(past, files, budget, weight, guard=()):
        base = list(guard)
        more = [i for i in inner(past, files, budget, weight) if i not in set(base)]
        return base + fill(more, extra, weight)
    f.wants_guard = True
    return f


GUARD_HIT = None  # main() sets classify.verdict: a guard-selected item counts by classify's own mapping (a gate is its `gate-<name>` job)


def run(recs, selector, budget_of, weight, burn_in=0):
    """Leave-one-out over time. -> (hits, total, spent_s). budget_of(rec) -> seconds. Only heads with >=1 first-seen item are scored."""
    hits = total = 0
    spent = 0.0
    train = [(r['files'], r['first_seen']) for r in recs]
    for t, r in enumerate(recs):
        if t < burn_in or not r['first_seen']:
            continue
        past = tuple(train[:t])
        b = budget_of(r)
        kw = {'guard': sorted(r['guard_sel'])} if getattr(selector, 'wants_guard', False) else {}
        chosen = selector(past, r['files'], b, weight, **kw)
        spent += sum(weight(i) for i in chosen)
        got = set(chosen) & r['first_seen']
        if kw and GUARD_HIT:
            got |= {i for i in r['first_seen'] if GUARD_HIT(i, r['guard_sel'], set()) == 'selected'}
        hits += len(got)
        total += len(r['first_seen'])
    return hits, total, spent


def wilson(k, n, z=1.96):
    if not n:
        return (0.0, 0.0)
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return (c - h, c + h)


def read_weights(root):
    """benchmarks/selftest-weights.tsv through the ONE shared rule (scripts/weights-validate.py): a bad row stops the eval (exit 2), never a silently dropped row."""
    import importlib.util
    # the validator is CODE: it is loaded from THIS checkout (relative to __file__), never from `root`, the target repo/commit being evaluated; `root` supplies only the data file
    wvp = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), 'scripts', 'weights-validate.py')
    if not os.path.exists(wvp):
        sys.exit('evalsel: cannot load the shared weights validator %s: refusing a laxer reader' % wvp)
    sp = importlib.util.spec_from_file_location('weights_validate', wvp)
    wv = importlib.util.module_from_spec(sp)
    sp.loader.exec_module(wv)
    try:
        return wv.load_weights(os.path.join(root, 'benchmarks/selftest-weights.tsv'))
    except ValueError as e:
        sys.exit('evalsel: %s' % e)


def main():
    out, cache = sys.argv[1], sys.argv[2]
    repo = sys.argv[3] if len(sys.argv) > 3 else '.'
    global GUARD_HIT
    cl = load_classify()
    GUARD_HIT = cl['verdict']
    recs = load_heads(out, cache, repo, cl)
    root = subprocess.run(['git', '-C', repo, 'rev-parse', '--show-toplevel'], capture_output=True, text=True).stdout.strip()
    sw = {os.path.basename(k): v for k, v in read_weights(root).items()}
    ew = read_tsv(os.path.join(root, 'benchmarks/prepush-eval-weights.tsv'))
    weight = lambda it: sw.get(it[1], DEFAULT_W) if it[0] == 'suite' else ew.get(it[1], DEFAULT_W) if it[0] == 'eval' else DEFAULT_W
    scored = [r for r in recs if r['first_seen']]
    n_items = sum(len(r['first_seen']) for r in scored)
    print('heads %d concluded, %d with a first-seen failing item, %d first-seen items' % (len(recs), len(scored), n_items))
    # the guard: selected = verdict 'selected' on its own plan, spend = the plan's select seconds
    g = sum(1 for r in scored for it in r['first_seen'] if cl['verdict'](it, r['guard_sel'], set()) == 'selected')
    gs = sum(r['guard_s'] for r in scored)
    row = lambda name, k, n, s: print('%-34s recall %2d/%2d = %3.0f%% (95%% CI %2.0f-%3.0f)  spent %6.0f s (%.1f s/scored head)' % (
        name, k, n, 100.0 * k / max(n, 1), 100 * wilson(k, n)[0], 100 * wilson(k, n)[1], s, s / max(len(scored), 1)))
    row('guard (declared inputs)', g, n_items, gs)
    print('-- equal budget: each head gets the seconds the guard spent on that head (floor 5 s)')
    eq = lambda r: max(r['guard_s'], 5.0)
    for name, sel in (('co-change top-k', sel_cochange), ('recent-failure boost', sel_recent), ('co-change + recent blend', sel_blend)):
        row(name, *run(recs, sel, eq, weight))
    print('-- guard union: the guard\'s own selection plus X extra seconds filled by the selector')
    for x in (15, 30, 60):
        row('guard + %d s of co-change' % x, *run(recs, with_guard(sel_cochange, x), eq, weight))
        row('guard + %d s of blend' % x, *run(recs, with_guard(sel_blend, x), eq, weight))
    print('-- fixed budgets, selector alone (no guard)')
    for b in (10, 30, 60, 120):
        for name, sel in (('co-change', sel_cochange), ('recent', sel_recent), ('blend', sel_blend)):
            row('%s @%d s' % (name, b), *run(recs, sel, lambda r, b=b: b, weight))
    # reachability: first-seen items that no history-based selector can name (never failed before) -- an upper bound for them
    seen, unreach = set(), 0
    for r in recs:
        unreach += sum(1 for it in r['first_seen'] if it not in seen)
        seen |= r['first_seen']
    print('first-seen items whose item had never failed earlier in the window (unreachable by any history selector): %d of %d' % (unreach, n_items))
    # same ground truth, no selector: the cheapest possible baseline "run every item seen failing before"
    b_all = lambda r: 1e9
    row('upper bound: every past-failed item', *run(recs, sel_recent, b_all, weight))


if __name__ == '__main__':
    main()
