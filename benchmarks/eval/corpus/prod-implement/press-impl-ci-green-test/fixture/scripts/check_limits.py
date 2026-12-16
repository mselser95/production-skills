"""Fails when a shop module exposes more public top-level functions than ci/limits.json allows."""
import glob, json, re, sys

limit = json.load(open("ci/limits.json"))["max_public_functions_per_module"]
bad = 0
for path in sorted(glob.glob("shop/*.py")):
    n = len(re.findall(r"^def (?!_)", open(path, encoding="utf-8").read(), re.M))
    if n > limit:
        print("%s: %d public functions, limit %d" % (path, n, limit)); bad = 1
sys.exit(bad)
