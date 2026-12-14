#!/usr/bin/env python3
"""plandiff.py <workdir>   plan/diff consistency of one materialised corpus fixture (lint.sh calls it; stdlib only).

The workdir is what lib/workdir.sh builds: a git repo whose one commit is fixture/ and whose tree carries the change under review
UNCOMMITTED. When it holds .prod/context/change-plan.yaml, the files the plan declares must equal what the diff does:
  create  absent from HEAD, present now      modify  in HEAD, present now, content differs      delete  in HEAD, absent now
and no path may change that the plan does not list. A plan path that is absolute, holds a `..` segment or resolves (through a symlink)
outside the workdir is a finding, and so is a path listed twice. A MODE-ONLY change and a SYMLINK RETARGET count as `modify` (git status
reports both as a change of a tracked path); a symlink is "present" when its name exists, even dangling. A prod-review reads any divergence as a blocker, so a fixture that diverges
turns every clean cell into a false positive by construction. Prints one problem per line (paths and actions only); exit 0 always
when it ran, 2 when the workdir is unreadable. No plan -> prints nothing and says `no-plan` on stderr.
"""
import os
import re
import subprocess
import sys

PLAN = ".prod/context/change-plan.yaml"
ACTIONS = ("create", "modify", "delete")


def git(wd, *a):
    # git auto-maintenance off (lib/gitenv.py, the one definition): lint.sh's selftests copy plandiff.py ALONE into a mutant
    # dir, so it cannot import a sibling; gitenv_selftest.py asserts these three pairs equal gitenv.KEYS.
    env = dict(os.environ, GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_COUNT="3",
               GIT_CONFIG_KEY_0="maintenance.auto", GIT_CONFIG_VALUE_0="false", GIT_CONFIG_KEY_1="gc.auto", GIT_CONFIG_VALUE_1="0",
               GIT_CONFIG_KEY_2="gc.autoDetach", GIT_CONFIG_VALUE_2="false")
    return subprocess.run(["git", "-C", wd, "-c", "core.quotepath=off"] + list(a), capture_output=True, env=env, check=True).stdout


def plan_files(text):
    """[(path, action)] from the `files:` list of the plan; a tiny reader for `- path:` / `action:` pairs, nothing else."""
    out, in_files, cur = [], False, None
    for line in text.splitlines():
        if re.match(r"^\S", line):
            in_files = line.startswith("files:")
            cur = None
            continue
        if not in_files:
            continue
        m = re.match(r"^\s*-\s*path:\s*(.+?)\s*$", line)
        if m:
            cur = [m.group(1).strip("'\""), None]
            out.append(cur)
            continue
        m = re.match(r"^\s+action:\s*(\S+)\s*$", line)
        if m and cur is not None:
            cur[1] = m.group(1).strip("'\"")
    return [(p, a) for p, a in out]


def main():
    if len(sys.argv) != 2 or not os.path.isdir(sys.argv[1]):
        print("plandiff: usage: plandiff.py <workdir>", file=sys.stderr)
        return 2
    wd = sys.argv[1]
    plan = os.path.join(wd, PLAN)
    if not os.path.isfile(plan):
        print("no-plan", file=sys.stderr)
        return 0
    with open(plan, encoding="utf-8", errors="replace") as f:
        declared = plan_files(f.read())
    head = set(git(wd, "ls-tree", "-r", "-z", "--name-only", "HEAD").decode("utf-8", "replace").split("\0")) - {""}
    st = git(wd, "status", "--porcelain", "-z", "--untracked-files=all", "--no-renames").decode("utf-8", "replace").split("\0")
    changed = {}
    for e in st:
        if len(e) > 3:
            changed[e[3:]] = e[:2]
    probs, listed = [], set()
    if not declared:
        probs.append("plan lists no files")
    root = os.path.realpath(wd)
    seen = set()
    for p, a in declared:
        if p in seen:
            probs.append("%s: the plan lists this path more than once" % p)
            continue
        seen.add(p)
        listed.add(p)
        if p.startswith("/") or ".." in p.split("/") or not (os.path.realpath(os.path.join(wd, os.path.dirname(p))) + os.sep).startswith(root + os.sep):
            probs.append("%s: the plan path is absolute, holds '..' or resolves outside the workdir" % p)
            continue
        if a not in ACTIONS:
            probs.append("%s: plan action '%s' is not create/modify/delete" % (p, a))
            continue
        full = os.path.join(wd, p)
        exists = os.path.lexists(full) and not os.path.isdir(full)
        if a == "create":
            if p in head:
                probs.append("%s: plan says create but the file already exists before the change" % p)
            elif not exists:
                probs.append("%s: plan says create but the diff does not add it" % p)
        elif a == "modify":
            if p not in head:
                probs.append("%s: plan says modify but the file does not exist before the change" % p)
            elif p not in changed or not exists:
                probs.append("%s: plan says modify but the diff does not change it" % p)
        elif a == "delete":
            if p not in head:
                probs.append("%s: plan says delete but the file does not exist before the change" % p)
            elif exists:
                probs.append("%s: plan says delete but the file is still there after the change" % p)
    for p in sorted(changed):
        if p not in listed:
            probs.append("%s: the diff changes it but the plan does not list it" % p)
    print("\n".join(probs))
    return 0


if __name__ == "__main__":
    sys.exit(main())
