#!/usr/bin/env python3
"""provenance.py -- what produced a results row (p343). A row is reproducible only if it says which grader, skill tree, CLI and model made it.

  provenance.py cell --repo R --task-dir T --host H --arm A [--model M] [--model-used U] [--skill-tree SHA] [--prereg FILE]
      -> one JSON object on stdout, the row's "provenance" value:
         harness_version, repo_commit, repo_dirty, grader_digests {key: sha256}, grader_digest (one sha256 over them), skill_tree
         (the arm's skill tree hash; for an ext-* arm the installed snapshot's hash), host_cli {name, version}, model_requested,
         model_used (only when the CLI's JSON reported it), prereg {path (repo-relative or the base name), sha256} (only with EVAL_PREREG)
  provenance.py grader <corpus> <skill/task>  -> the grader digest alone (regrade.py)
  provenance.py capture <cache-file> <host>...  -> runs `<host> --version` once per host, stores the version token (the run's driver; a cell only reads it)

NEVER recorded: a token, an environment value, a path under the user's home (a path outside the repo is cut to its base name; the final JSON is
scrubbed of $HOME and of any credential-named variable's value). The CLI version is captured ONCE per run by the driver (live.sh / ext-ab.sh:
`capture` into the EVAL_PROV_CACHE file); a cell reads it and never executes the CLI (a direct run.sh has no cache: version "unknown")."""
import hashlib
import json
import os
import re
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import prereg  # noqa: E402

HARNESS_VERSION = 1
SECRET_NAME = re.compile(r"(TOKEN|KEY|SECRET|PASSWORD|PASSWD|CREDENTIAL|AUTH)", re.I)
VERSION_RX = re.compile(r"\d+(?:\.\d+)+[0-9A-Za-z.+_-]*")


def rel(path, repo):
    """repo-relative when inside the repo, else the base name: never an absolute path."""
    try:
        r = os.path.relpath(os.path.realpath(path), os.path.realpath(repo))
    except ValueError:
        return os.path.basename(path)
    return os.path.basename(path) if r.startswith("..") else r


def combined(digs):
    return hashlib.sha256("\n".join("%s %s" % kv for kv in sorted(digs.items())).encode()).hexdigest()


def grader_digests(corpus, skill_task):
    try:
        return prereg.digests(corpus, [skill_task])
    except (prereg.Refused, OSError):
        skill, tid = skill_task.split("/", 1)
        g = os.path.join(corpus, skill, tid, "grade.sh")
        return {"corpus/%s/grade.sh" % skill_task: prereg.sha256(g)} if os.path.isfile(g) else {}


def git(repo, *a):
    r = subprocess.run(["git", "-C", repo] + list(a), capture_output=True, text=True, timeout=30)
    return r.stdout.strip() if r.returncode == 0 else None


def read_cli_version(host, cache):
    """The version the driver captured for this run (EVAL_PROV_CACHE), never a call to the CLI: a cell must not execute the host CLI a second time."""
    if host not in ("claude", "codex"):
        return {"name": host, "version": host}   # the stub / a test host: no CLI
    try:
        c = json.load(open(cache)).get(host) if cache else None
    except (OSError, ValueError, AttributeError):
        c = None
    return {"name": host, "version": c if isinstance(c, str) and c else "unknown"}


def capture_cli_version(host, cache):
    """Run `<host> --version` ONCE (the run's driver: live.sh, ext-ab.sh) and store only the version token in the cache file."""
    ver = "unknown"
    try:
        env = {"PATH": os.environ.get("PATH", ""), "HOME": os.environ.get("TMPDIR", "/tmp"), "LANG": "C"}
        r = subprocess.run([host, "--version"], capture_output=True, text=True, timeout=15, env=env)
        m = VERSION_RX.search(r.stdout) if r.returncode == 0 else None
        if m:
            ver = m.group(0)[:40]
    except (OSError, subprocess.SubprocessError):
        pass
    try:
        c = json.load(open(cache))
    except (OSError, ValueError):
        c = {}
    c[host] = ver
    with open(cache, "w") as f:
        json.dump(c, f)
    return ver


def scrub(text):
    home = os.environ.get("HOME", "")
    if len(home) > 3:
        text = text.replace(home, "~")
    for k, v in os.environ.items():
        if SECRET_NAME.search(k) and len(v) >= 6:
            text = text.replace(v, "<redacted>")
    return text


def cell(a):
    repo, td = a["repo"], a["task-dir"]
    corpus = os.path.dirname(os.path.dirname(td))
    st = os.path.basename(os.path.dirname(td)) + "/" + os.path.basename(td)
    digs = grader_digests(corpus, st)
    p = {"harness_version": HARNESS_VERSION, "repo_commit": git(repo, "rev-parse", "HEAD") or "unknown",
         "repo_dirty": bool(git(repo, "status", "--porcelain")),
         "grader_digests": digs, "grader_digest": combined(digs),
         "skill_tree": a.get("skill-tree") or None,
         "host_cli": read_cli_version(a["host"], os.environ.get("EVAL_PROV_CACHE", "")),
         "model_requested": a.get("model") or None}
    if a.get("model-used"):
        p["model_used"] = a["model-used"]
    pf = a.get("prereg") or ""
    if pf and os.path.isfile(pf):
        p["prereg"] = {"path": rel(pf, repo), "sha256": prereg.sha256(pf)}
    return json.loads(scrub(json.dumps(p, sort_keys=True)))


def main(argv):
    if argv[:1] == ["grader"] and len(argv) == 3:
        print(combined(grader_digests(argv[1], argv[2])))
        return 0
    if argv[:1] == ["capture"] and len(argv) >= 3:
        for h in argv[2:]:
            capture_cli_version(h, argv[1])
        return 0
    if argv[:1] != ["cell"]:
        print(__doc__, file=sys.stderr)
        return 2
    a, it = {}, iter(argv[1:])
    for k in it:
        if not k.startswith("--"):
            print(__doc__, file=sys.stderr)
            return 2
        a[k[2:]] = next(it, "")
    for k in ("repo", "task-dir", "host"):
        if not a.get(k):
            print(__doc__, file=sys.stderr)
            return 2
    print(json.dumps(cell(a), sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
