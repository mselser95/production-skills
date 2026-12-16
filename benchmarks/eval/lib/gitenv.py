"""gitenv.py -- the one place a grader/fixture turns git's AUTOMATIC background maintenance off.

git detaches `maintenance run --auto` / `gc --auto` after commits, fetches and clones; in a temporary repo that the
caller then copies (shutil.copytree) or deletes (rmtree) the detached process creates/removes objects/maintenance.lock,
gc.pid, packs ... mid-walk, and the copy raises (grader exit 2, intermittent, rare locally). Prevent the process, never
ignore its files. NOMAINT is merged into every git env of a corpus grader/selftest; lib/workdir.sh persists the same three
keys in the fixture repo's own config so a later git call without this env is covered too.
"""
import os

KEYS = (("maintenance.auto", "false"), ("gc.auto", "0"), ("gc.autoDetach", "false"))
NOMAINT = {"GIT_CONFIG_COUNT": str(len(KEYS))}
for _i, (_k, _v) in enumerate(KEYS):
    NOMAINT["GIT_CONFIG_KEY_%d" % _i] = _k
    NOMAINT["GIT_CONFIG_VALUE_%d" % _i] = _v


def with_nomaint(env=None):
    """env (default: os.environ) plus the NOMAINT keys. A caller that already uses GIT_CONFIG_COUNT (run.sh's grader env does:
    it neutralises executing keys that way) keeps its own pairs; the NOMAINT pairs it does not already carry are APPENDED after
    them. A malformed caller count is a bug and is refused (it was the whole of the old rule, which crashed every grader under
    run.sh: exit 1, no JSON, indistinguishable from a graded fail)."""
    e = dict(os.environ if env is None else env)
    raw = e.get("GIT_CONFIG_COUNT")
    if raw is None:
        e.update(NOMAINT)
        return e
    try:
        n = int(raw)
        if n < 0 or str(n) != raw.strip():
            raise ValueError
    except ValueError:
        raise RuntimeError("GIT_CONFIG_COUNT is not a non-negative integer: %r" % raw)
    have = {(e.get("GIT_CONFIG_KEY_%d" % i), e.get("GIT_CONFIG_VALUE_%d" % i)) for i in range(n)}
    for k, v in KEYS:
        if (k, v) not in have:
            e["GIT_CONFIG_KEY_%d" % n] = k
            e["GIT_CONFIG_VALUE_%d" % n] = v
            n += 1
    e["GIT_CONFIG_COUNT"] = str(n)
    return e
