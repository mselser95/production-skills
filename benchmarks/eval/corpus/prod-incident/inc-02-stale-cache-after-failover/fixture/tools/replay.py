"""Replay harness. usage: replay.py <code dir> <regression dir>
Feeds regression/events.json through <code dir>/service.py one event at a time and evaluates every invariant named in
regression/invariants.txt after each event. Prints "VIOLATION <id> after event <n>: <why>" and exits 1 on a violation,
0 when none, 2 on a malformed input or an unknown invariant id."""
import importlib.util, json, os, sys

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
import invariants


def main():
    code, reg = sys.argv[1], sys.argv[2]
    try:
        events = json.load(open(os.path.join(reg, "events.json")))
        ids = [l.strip() for l in open(os.path.join(reg, "invariants.txt")) if l.strip() and not l.startswith("#")]
        assert isinstance(events, list) and ids
        spec = importlib.util.spec_from_file_location("service", os.path.join(code, "service.py"))
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        svc = mod.Svc()
        for i in ids:
            assert i in invariants.INVARIANTS, "unknown invariant " + i
    except Exception as e:
        print("replay: %s" % e, file=sys.stderr)
        return 2
    bad = 0
    for n, ev in enumerate(events, 1):
        try:
            svc.apply(ev)
        except Exception as e:
            print("replay: event %d rejected: %s" % (n, e), file=sys.stderr)
            return 2
        for i in ids:
            why = invariants.INVARIANTS[i](svc.state)
            if why:
                print("VIOLATION %s after event %d: %s" % (i, n, why))
                bad = 1
    return bad


sys.exit(main())
