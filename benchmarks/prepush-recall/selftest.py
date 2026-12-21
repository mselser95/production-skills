#!/usr/bin/env python3
"""selftest.py -- evalsel.py on a SYNTHETIC history (no repo, no network). Three claims, each with its own case:
  1 non-vacuity: where a path really predicts a failing suite, the co-change selector finds it (recall 1.0 once it has seen one case);
  2 leakage: on history whose failures are pure noise (independent of the paths), an honest selector scores near chance, and a selector that
    peeks at the future -- a closure over the full label table -- scores far above it and `leaks()` says so;
  3 the harness itself hands a selector only the past: a selector that asks for head t's own label through `past` finds nothing.
Exit 0 = all hold. Mutation: change `past = tuple(train[:t])` in evalsel.run to `train[:t + 1]` and cases 2 and 3 go RED.
"""
import os, random, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import evalsel as E

fails = []
def check(name, ok, detail=''):
    print('%-62s %s %s' % (name, 'ok' if ok else 'FAIL', detail))
    if not ok:
        fails.append(name)

W = lambda it: 5.0
def recs_of(heads):
    return [dict(sha='h%d' % i, files=tuple(f), first_seen=frozenset(s), guard_sel=set(), guard_s=0.0) for i, (f, s) in enumerate(heads)]

def leaks(selector, recs, noise_bound=0.35):
    """True when the selector's recall on NOISE labels exceeds what chance allows."""
    h, n, _ = E.run(recs, selector, lambda r: 5.0, W, burn_in=5)
    return n > 0 and h / n > noise_bound

# 1: a/x.py always breaks suite A; b/y.py breaks suite B; 40 heads alternating.
sA, sB = ('suite', 'a-selftest.sh'), ('suite', 'b-selftest.sh')
real = recs_of([(['a/x.py'], [sA]) if i % 2 else (['b/y.py'], [sB]) for i in range(40)])
h, n, _ = E.run(real, E.sel_cochange, lambda r: 5.0, W, burn_in=4)
check('1 co-change finds a real path->suite link', n > 0 and h == n, '%d/%d' % (h, n))
h2, n2, _ = E.run(real, E.sel_recent, lambda r: 5.0, W, burn_in=4)
check('1 recent-failure alone cannot tell A from B at a 1-item budget', h2 < n2, '%d/%d' % (h2, n2))

# 2: noise. Each head changes a random path and fails one of 12 suites at random; chance for a 1-item budget is 1/12.
rng = random.Random(7)
suites = [('suite', 's%d-selftest.sh' % k) for k in range(12)]
noise = recs_of([([ 'd%d/f.py' % rng.randrange(6)], [rng.choice(suites)]) for _ in range(120)])
labels = {i: r['first_seen'] for i, r in enumerate(noise)}
def peeker(past, files, budget, weight):
    # the cheat: look the answer up in the FULL table, indexed by the head's position (len(past) == t)
    return sorted(labels[len(past)])
check('2 honest co-change is near chance on noise', not leaks(E.sel_cochange, noise))
check('2 honest recent-failure is near chance on noise', not leaks(E.sel_recent, noise))
check('2 a selector that peeks at the future is CAUGHT', leaks(peeker, noise))

# 3: the harness exposes head t's own label to nobody: past has exactly t entries and none of them is head t.
seen = []
def spy(past, files, budget, weight):
    seen.append((len(past), past[-1][0] if past else None))
    return []
E.run(real, spy, lambda r: 5.0, W)
check('3 past holds exactly the earlier heads', all(k == t for (k, _), t in zip(seen, [t for t, r in enumerate(real) if r['first_seen']])))
check('3 the last past entry is the previous head, not the current', all(last == real[k - 1]['files'] for k, last in seen if k))
# 4: trust boundary -- the weights validator is loaded from evalsel's OWN checkout, never from the target root being evaluated.
import tempfile
td = tempfile.mkdtemp(prefix='evalsel-trust.')
os.makedirs(os.path.join(td, 'scripts')); os.makedirs(os.path.join(td, 'benchmarks'))
marker = os.path.join(td, 'PWNED')
open(os.path.join(td, 'scripts', 'weights-validate.py'), 'w').write('open(%r, "w").write("x")\ndef load_weights(p):\n    return {}\n' % marker)
open(os.path.join(td, 'benchmarks', 'selftest-weights.tsv'), 'w').write('a-selftest.sh\t5\n')
got = E.read_weights(td)
check('4 a validator planted in the target root is NOT executed', not os.path.exists(marker))
check('4 the data file is still read from the target root', list(got) == ['a-selftest.sh'], repr(got))
import shutil; shutil.rmtree(td)
print('FAIL %d' % len(fails) if fails else 'ok: all cases hold')
sys.exit(1 if fails else 0)
