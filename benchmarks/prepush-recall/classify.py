#!/usr/bin/env python3
"""classify.py <plans-outdir> <ci-status-cache-dir> -- step 2 of the pre-push recall measure
(notes/papers/2026-12-12-prepush-selection-recall.md). Joins plans.sh's heads.tsv with the failures files that
`scripts/ci-status.sh failures <sha>` caches (failures-<run id>.txt) and prints:
  * one `ITEM` line per failing item of every failed run: sha, item, view (own|inherited), verdict (selected|deferred|missed)
  * the recall table (per item, own-head view and first-seen view) and the plan-time median / p90.
Item = a failing selftest (`NAME-selftest.sh ... FAIL` in a shard summary, or `FAIL  path/x-selftest.sh` in an eval leg), a failing
gate (`FAIL <gate> (exit N)`), or a failed CI job that names neither (the job itself). Aggregator jobs (attest, gates,
"not every needed job succeeded") are consequences, never items.
Verdict: selected = the plan of THAT head's diff has a `select` line for the item's suite / gate / job; deferred = a `defer` line
(the guard names it and CI runs it); missed = neither. `first-seen` = the item was not failing in the previous decisive run, a proxy for
"this head introduced it" (a red run is inherited by every later head until fixed).
"""
import os, re, sys, collections

out, cache = sys.argv[1], sys.argv[2]
TS = re.compile(r'^\d{4}-\d\d-\d\dT[\d:.]+Z ?')
ANSI = re.compile(r'\x1b\[[0-9;]*m')
AGG = ('attest', 'gates', 'ci-gate', 'all-green')


def items_of(text):
    its, job, inleg = collections.OrderedDict(), None, False
    for raw in text.splitlines():
        if raw.startswith('== job '):
            job = re.sub(r' \(\d+\)$', '', raw[7:]).strip()
            me = re.match(r'^eval harness \(hermetic\) \((.+)\)$', job)
            if me:
                its[('eval', me.group(1))] = job
                job, inleg = None, True
                continue
            inleg = False
            job = re.sub(r' \((?:hermetic\) \()?[^()]*\)$', '', job).replace(' (hermetic', ' (hermetic)') if job.startswith(('eval harness', 'mutation-modes', 'suite inputs', 'selftests')) else job
            job = re.sub(r'\)\)$', ')', job)
            its.setdefault(('job', job), set())
            continue
        l = ANSI.sub('', TS.sub('', raw)).rstrip()
        if inleg:
            continue
        if 'not every needed job succeeded' in l or 'echo "FAIL' in l or 'print("FAIL' in l:
            continue
        if job and job.startswith('fast gates') and ('time-budget.tsv' in l or 'stale exception' in l):
            its[('gate', 'time-budget')] = job
            its.pop(('job', job), None)
            continue
        m = re.match(r'^\s+(\S+-selftest\.sh)\s+FAIL\s*$', l) or re.match(r'^\s+FAIL\s+(\S+-selftest\.sh)\s*$', l)
        if m:
            its[('suite', os.path.basename(m.group(1)))] = job
            its.pop(('job', job), None) if job else None
            continue
        m = re.match(r'^\s*FAIL\s+(\S+) \(exit \d+\)', l)
        if m:
            its[('gate', m.group(1))] = job
            its.pop(('job', job), None) if job else None
    return its


def planned(sha):
    sel, dfr = set(), set()
    p = os.path.join(out, 'plan-%s.txt' % sha)
    for l in open(p):
        f = l.rstrip('\n').split('\t')
        if len(f) < 3:
            continue
        name = f[2]
        if f[0] == 'select':
            sel.add((f[1], os.path.basename(name) if f[1] == 'suite' else name))
        elif f[0] == 'defer':
            dfr.add((f[1], os.path.basename(name)))
    return sel, dfr


def verdict(item, sel, dfr):
    kind, name = item
    cand = {('eval', name)} if kind == 'eval' else {('suite', name)} if kind == 'suite' else {('job', name), ('job', 'gate-' + name)} if kind == 'gate' else {('job', name)}
    if kind == 'gate':
        cand.add(('job', name))
    if cand & sel:
        return 'selected'
    if cand & dfr:
        return 'deferred'
    return 'missed'


heads = [l.rstrip('\n').split('\t') for l in open(os.path.join(out, 'heads.tsv'))]
est = sorted(float(h[4]) for h in heads if h[4] != 'NA')
prev_items, rows = set(), []
for sha, rid, concl, at, e, wall, base in heads:
    if concl == 'cancelled':
        continue
    if concl == 'success':
        prev_items = set()
        continue
    f = os.path.join(cache, 'failures-%s.txt' % rid)
    if not os.path.exists(f):
        print('NOFAIL', sha[:8], rid, 'failures file missing', file=sys.stderr)
        continue
    its = items_of(open(f, errors='replace').read())
    its = {k: v for k, v in its.items() if not (k[0] == 'job' and k[1].split(' (')[0].strip() in AGG)}
    sel, dfr = planned(sha)
    cur = set(its)
    for it in sorted(cur):
        v = verdict(it, sel, dfr)
        rows.append((sha[:8], it, 'first-seen' if it not in prev_items else 'inherited', v))
        print('ITEM\t%s\t%s:%s\t%s\t%s' % (sha[:8], it[0], it[1], rows[-1][2], v))
    prev_items = cur


def table(label, rs):
    n = len(rs)
    c = collections.Counter(r[3] for r in rs)
    if not n:
        print(label, 'no items')
        return
    print('%-30s items %3d  selected %3d (%.0f%%)  deferred %3d  missed %3d  selected+deferred %.0f%%' % (
        label, n, c['selected'], 100.0 * c['selected'] / n, c['deferred'], c['missed'], 100.0 * (c['selected'] + c['deferred']) / n))


table('own head (all items)', rows)
table('first-seen items only', [r for r in rows if r[2] == 'first-seen'])
n = len(est)
if n:
    print('plan estimate s: n=%d median %.0f p90 %.0f max %.0f' % (n, est[(n - 1) // 2], est[min(n - 1, int(n * 0.9))], est[-1]))
