#!/usr/bin/env python3
"""The case driver of mobile-flutter-selftest.sh: runs every recorded case in ONE process. It imports the module check once, edits ONE working
copy of the fixture, runs the check in-process (`run(module_dir)` resets the findings), and restores the edited file after every case. A case
is vacuous when its edit does not apply exactly once, and that is a failure. `python3 -I -B mobile_flutter_selftest.py CHECK_PY_DIR FIX PLAN`.
Prints `FAIL <label> -- <why>` per failed case and `RESULT <ok> <failed>`."""
import importlib.util
import os
import sys

sys.dont_write_bytecode = True
check_dir, fix, plan = sys.argv[1], sys.argv[2], sys.argv[3]
sys.path.insert(0, check_dir)
spec = importlib.util.spec_from_file_location("mobile_flutter_check", os.path.join(check_dir, "mobile_flutter_check.py"))
chk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(chk)
MODDIR = os.path.join(fix, "prod-new", "modules", "mobile-flutter")

fields = open(plan, "rb").read().split(b"\0")
cases = [tuple(f.decode("utf-8") for f in fields[i:i + 6]) for i in range(0, len(fields) - 5, 6)]
ok = failed = 0


def run():
    res = chk.run(MODDIR)
    return [] if res is None else res


def verdict(rule, findings):
    return bool(findings) and any(f.startswith("FAIL %s: " % rule) for f in findings)


for kind, rule, label, path, old, new in cases:
    name = ("%s %s" % (rule, label)) if kind in ("red", "op") else ("green %s" % label if kind == "green" else label)
    target = os.path.join(fix, path) if path else None
    saved = None
    existed = target is not None and os.path.exists(target)
    created_dirs = []
    try:
        if kind in ("red", "green"):
            text = open(target, encoding="utf-8").read()
            n = text.count(old)
            if n != 1:
                failed += 1
                print("FAIL %s -- the mutation did not apply exactly once (APPLIED %d)" % (name, n))
                continue
            saved = text
            open(target, "w", encoding="utf-8").write(text.replace(old, new, 1))
        elif kind == "op":
            if old == "add":
                d = os.path.dirname(target)
                while not os.path.isdir(d):
                    created_dirs.append(d)
                    d = os.path.dirname(d)
                os.makedirs(os.path.dirname(target), exist_ok=True)
                open(target, "w", encoding="utf-8").write(new)
            elif old == "rm":
                saved = open(target, "rb").read()
                os.unlink(target)
            elif old == "append":
                saved = open(target, "rb").read()
                open(target, "ab").write(new.encode("utf-8"))
        findings = run()
        if kind == "green":
            good = findings == []
        elif kind == "control":
            good = findings == []
        else:
            good = verdict(rule, findings)
        if good:
            ok += 1
        else:
            failed += 1
            print("FAIL %s -- %s" % (name, "; ".join(findings[:3])[:300] or "no finding"))
    except Exception as e:  # a crash of the check or of the case is a failed case, never a skipped one
        failed += 1
        print("FAIL %s -- %s: %s" % (name, type(e).__name__, e))
    finally:
        if target is not None:
            if kind in ("red", "green"):
                if saved is not None:
                    open(target, "w", encoding="utf-8").write(saved)
            elif kind == "op":
                if old == "add":
                    if os.path.exists(target):
                        os.unlink(target)
                    for d in created_dirs:
                        if os.path.isdir(d) and not os.listdir(d):
                            os.rmdir(d)
                elif saved is not None:
                    open(target, "wb").write(saved)
print("RESULT %d %d" % (ok, failed))
