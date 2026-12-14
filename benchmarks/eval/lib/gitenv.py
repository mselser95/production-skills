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
    """env (default: os.environ) plus the NOMAINT keys; a caller's own GIT_CONFIG_COUNT is a bug here, so it is refused."""
    e = dict(os.environ if env is None else env)
    if "GIT_CONFIG_COUNT" in e and e["GIT_CONFIG_COUNT"] != NOMAINT["GIT_CONFIG_COUNT"]:
        raise RuntimeError("GIT_CONFIG_COUNT already set by the caller; merge it into gitenv.KEYS")
    e.update(NOMAINT)
    return e
