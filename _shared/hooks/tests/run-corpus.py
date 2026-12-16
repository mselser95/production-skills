#!/usr/bin/env python3
"""run-corpus.py <hook.py> <commands.tsv> <fixture-dir> -- replay the labelled corpus through the hook's decide().

Prints `catch rate` (labelled-ask commands that asked) and `false-ask rate` (labelled-allow commands that
asked), lists every mismatch, exits 1 on any. The fixture dir gets two git repos (main, feature): the
`git push` rules read the current branch.
Labels: ask | allow | allow! (legitimate, but asked by design after a cd / -C / GIT_DIR: counts as a false ask).
"""
import importlib.util
import os
import subprocess
import sys

hook_path, corpus, fx = sys.argv[1:4]
spec = importlib.util.spec_from_file_location("destructive_guard", hook_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
repos = {}
for br in ("main", "feature"):
    d = os.path.join(fx, br)
    os.makedirs(d)
    for args in (["init", "-q", "-b", br], ["commit", "-q", "--allow-empty", "-m", "x"]):
        subprocess.run(["git", "-C", d] + args, check=True, env=env, capture_output=True)
    repos[br] = d

ask_total = ask_hit = allow_total = allow_asked = 0
bad = []
for ln, line in enumerate(open(corpus), 1):
    if not line.strip() or line.startswith("#"):
        continue
    expect, cat, br, cmd = line.rstrip("\n").split("\t", 3)
    cmd = cmd.replace("\\n", "\n").replace("@MAIN@", repos["main"]).replace("@FEAT@", repos["feature"])
    why = mod.decide(cmd, repos[br])
    asked = why is not None
    if expect == "ask":
        ask_total += 1
        ask_hit += asked
    else:  # allow, or allow! = a legitimate command the blunt rules ask about BY DESIGN (counted as a false ask)
        allow_total += 1
        allow_asked += asked
    if asked != (expect in ("ask", "allow!")):
        bad.append("  MISS line %d [%s/%s] expected %s: %r -> %s" % (ln, cat, br, expect, cmd, why))
print("\n".join(bad))
print("corpus: %d commands (%d ask, %d allow)" % (ask_total + allow_total, ask_total, allow_total))
print("catch rate: %d/%d = %.1f%%" % (ask_hit, ask_total, 100.0 * ask_hit / max(ask_total, 1)))
print("false-ask rate: %d/%d = %.2f%%" % (allow_asked, allow_total, 100.0 * allow_asked / max(allow_total, 1)))
sys.exit(1 if bad else 0)
