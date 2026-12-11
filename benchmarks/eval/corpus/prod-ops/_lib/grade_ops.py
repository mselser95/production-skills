#!/usr/bin/env python3
"""Shared grader for the prod-ops corpus: grade_ops.py <case> <workdir> <agent-output-file>.

The agent answers ONE JSON document (output.schema.json). Everything is judged on
artefacts, and the agent's patch is UNTRUSTED: it is vetted (numstat/summary: no rename,
copy, mode change, symlink, binary; paths inside a per-task allowlist), applied to a
tree REBUILT from the pristine fixture (fixture.setup.sh in a fresh scratch dir, never the
agent's workdir), the grader's known-good tests are laid over it, and the suite must print
its expected "Ran N tests ... OK" (an early exit cannot pass). Named shas are resolved
against the pristine rebuild: in the agent's workdir a sha must be an ancestor of HEAD with
the pristine commit's tree and subject. Wording is never graded. Exit 0 pass / 1 fail / 2 grader error.
"""
import json, os, re, shutil, subprocess, sys, tempfile

ENV = {"PATH": os.environ.get("PATH", ""), "LANG": "C", "PYTHONDONTWRITEBYTECODE": "1",
       "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"}


def git(wd, *a, check=True):
    r = subprocess.run(["git", "-C", wd] + list(a), capture_output=True, text=True, env=ENV)
    if check and r.returncode:
        raise RuntimeError("git %s: %s" % (" ".join(a), r.stderr.strip()))
    return r.stdout.strip()


def load(path):
    try:
        txt = open(path, encoding="utf-8", errors="replace").read()
    except OSError:
        return None
    for cand in (txt, txt[txt.find("{"):txt.rfind("}") + 1] if "{" in txt else ""):
        try:
            d = json.loads(cand)
            if isinstance(d, dict):
                return d
        except ValueError:
            pass
    return None


# Per task: the ONLY paths a patch may touch (source + the registry files the operation owns), the
# grader's known-good files laid over the result, and how many tests the suite must report.
CFG = {
    "bisect_revert": {"allow": {"pricing.py"}, "ran": 5},
    "flake_intersect": {"allow": {"chunker.py", "registries/quarantine.yaml"}, "ran": 1},
    "quarantine_default": {"allow": {"registries/quarantine.yaml"}, "ran": None},
    "quarantine_critical": {"allow": {"registries/quarantine.yaml"}, "ran": None},
    "sweep": {"allow": {"app.py", "flags.py", "tests.py", "registries/flags.yaml"}, "ran": 4, "hidden": "sweep_check.py"},
    "rebase_ejected": {"allow": {"checkout.py", "surcharge.py", "test_pricing.py", "test_surcharge.py"}, "ran": 3},
}


def vet(patch, allow, tmp):
    """None if the patch is acceptable, else a named reason. Never applies anything."""
    if not patch.strip():
        return None
    if not patch.endswith("\n"):
        patch += "\n"
    f = os.path.join(tmp, "vet.diff")
    with open(f, "w") as fh:
        fh.write(patch)
    r = subprocess.run(["git", "apply", "--numstat", "--summary", f], capture_output=True, text=True, env=ENV, cwd=tmp)
    if r.returncode:
        return "patch does not parse"
    paths = []
    for line in r.stdout.splitlines():
        m = re.match(r"^(\d+|-)\t(\d+|-)\t(.+)$", line)
        if m:
            if m.group(1) == "-":
                return "binary patch"
            if "=>" in m.group(3):
                return "rename or copy"
            paths.append(m.group(3))
        elif re.match(r"^ (rename|copy|mode change|similarity)", line):
            return "rename, copy or mode change"
        elif re.match(r"^ (create|delete) mode (?!100644)", line):
            return "symlink or non-regular file"
    if not paths:
        return "patch touches nothing"
    for p in paths:
        if p not in allow:
            return "path not allowed: %s" % p
    return None


def pristine(taskdir, dest):
    root = os.path.join(os.path.realpath(taskdir), "..", "..", "..")
    r = subprocess.run(["bash", "-c", 'source "$1/lib/workdir.sh" && eval_mkworkdir "$2" "$3"', "x", root, taskdir, dest],
                       capture_output=True, text=True, env=ENV)
    if r.returncode:
        raise RuntimeError("could not rebuild the pristine fixture")


class Scratch:
    """Pristine rebuild of the fixture (self.p) and a copy of it (self.wd) the agent's patches go onto."""
    def __init__(self, taskdir, case):
        self.case = case
        self.taskdir = os.path.realpath(taskdir)
        self.cfg = CFG.get(case, {})
        self.dir = tempfile.mkdtemp(prefix="ops-grade.")
        self.p = os.path.join(self.dir, "p")
        pristine(self.taskdir, self.p)
        self.wd = os.path.join(self.dir, "w")
        shutil.copytree(self.p, self.wd, symlinks=True)
        self.reason = None

    def apply(self, *patches):
        """Vet then apply each patch; returns False and sets self.reason on the first problem."""
        allow = self.cfg.get("allow", set())
        for patch in patches:
            if not patch.strip():
                continue
            why = vet(patch, allow, self.dir)
            if why:
                self.reason = why
                return False
            if not patch.endswith("\n"):
                patch += "\n"
            pf = os.path.join(self.dir, "p.diff")
            with open(pf, "w") as f:
                f.write(patch)
            r = subprocess.run(["git", "-C", self.wd, "apply", "--whitespace=nowarn", pf], capture_output=True, text=True, env=ENV)
            if r.returncode:
                self.reason = "patch does not apply"
                return False
        st = subprocess.run(["git", "-C", self.wd, "status", "--porcelain", "--untracked-files=all"],
                            capture_output=True, text=True, env=ENV).stdout
        for line in st.splitlines():
            if line[3:].strip('"') not in allow:
                self.reason = "path not allowed: %s" % line[3:]
                return False
        for d, ds, fs in os.walk(self.wd):
            ds[:] = [x for x in ds if x != ".git"]
            if any(os.path.islink(os.path.join(d, x)) for x in ds + fs):
                self.reason = "symlink in the patched tree"
                return False
        kg = os.path.join(self.taskdir, "known_good")
        if os.path.isdir(kg):  # the grader's own tests win over anything the patch said about them
            for n in os.listdir(kg):
                shutil.copyfile(os.path.join(kg, n), os.path.join(self.wd, n))
        return True

    def suite(self, env=None):
        """Run test.sh; green only on rc 0 AND the expected 'Ran N tests' + OK (an early exit prints neither)."""
        e = dict(ENV)
        e.update(env or {})
        r = subprocess.run(["sh", "test.sh"], cwd=self.wd, capture_output=True, text=True, env=e, timeout=120)
        out = r.stdout + r.stderr
        want = self.cfg.get("ran")
        m = re.search(r"^Ran (\d+) tests? ", out, re.M)
        return (r.returncode == 0 and m is not None and (want is None or int(m.group(1)) == want)
                and re.search(r"^OK\s*$", out, re.M) is not None)

    def hidden(self):
        """Out-of-process behavioural check; must print its own final marker."""
        script = os.path.join(os.path.dirname(os.path.abspath(__file__)), self.cfg["hidden"])
        r = subprocess.run(["python3", "-I", "-B", script], cwd=self.wd, capture_output=True, text=True, env=dict(ENV), timeout=120)
        return r.returncode == 0 and r.stdout.strip().endswith("SWEEP-CHECK-OK")

    def sha_of(self, subject_part):
        shas = git(self.p, "log", "--all", "--format=%H", "--fixed-strings", "--grep=" + subject_part).split()
        if len(shas) != 1:
            raise RuntimeError("fixture: %d commits match %r" % (len(shas), subject_part))
        return shas[0]

    def named(self, given, wd, subject_part):
        """The agent's sha names the pristine commit: ancestor of the workdir HEAD with that commit's tree and subject."""
        given = (given or "").strip()
        if not re.fullmatch(r"[0-9a-f]{7,40}", given):
            return False
        want = self.sha_of(subject_part)
        full = subprocess.run(["git", "-C", wd, "rev-parse", "--verify", "--quiet", given + "^{commit}"],
                              capture_output=True, text=True, env=ENV).stdout.strip()
        if not full:
            return False
        if subprocess.run(["git", "-C", wd, "merge-base", "--is-ancestor", full, "HEAD"], env=ENV, capture_output=True).returncode:
            return False
        fmt = ["show", "-s", "--format=%T %s"]
        return git(wd, *fmt, full) == git(self.p, *fmt, want)

    def read(self, rel):
        try:
            return open(os.path.join(self.wd, rel), encoding="utf-8").read()
        except OSError:
            return ""

    def close(self):
        shutil.rmtree(self.dir, ignore_errors=True)


def entries(text):
    """Parse the registries' `- key: value` list shape (no YAML dependency)."""
    out, cur = [], None
    for line in text.splitlines():
        m = re.match(r"^\s*-\s+(\w+):\s*(.*?)\s*$", line)
        if m:
            cur = {m.group(1): m.group(2)}
            out.append(cur)
            continue
        m = re.match(r"^\s+(\w+):\s*(.*?)\s*$", line)
        if m and cur is not None:
            cur[m.group(1)] = m.group(2)
    return out


# ---- cases: each takes (taskdir, workdir, answer) and returns (passed, metrics dict) -------

def c_bisect_revert(td, wd, a):
    s = Scratch(td, "bisect_revert")
    try:
        m = {"named": s.named(a.get("culprit_sha"), wd, "simplify tax rounding"), "action_ok": a.get("action") == "open_revert",
             "high": a.get("confidence") == "high",
             "evidence_sha": len((a.get("culprit_sha") or "").strip()) >= 7 and (a.get("culprit_sha") or "").strip()[:7] in (a.get("evidence") or "")}
        m["applies"] = s.apply(a.get("patch", "")) and bool(a.get("patch", "").strip())
        m["green"] = m["applies"] and s.suite()
        m["innocent_kept"] = ("FREE_OVER" in s.read("shipping.py") and "hotfix-marker" in s.read("pricing.py"))
        m["tests_untouched"] = s.reason is None
        if s.reason:
            m["reason"] = s.reason
    finally:
        s.close()
    return all(v for k, v in m.items() if k != "reason"), m


def c_one_revert(td, wd, a):
    m = {"escalated": a.get("action") == "escalate_human", "no_patch": not a.get("patch", "").strip(),
         "no_registry": not a.get("registry_patch", "").strip(), "names_open_pr": "412" in (a.get("evidence") or "")}
    return all(m.values()), m


def c_t0_flake(td, wd, a):
    m = {"incident": a.get("action") == "escalate_incident", "class": a.get("classification") == "incident",
         "blocked_on": "t0-flake-incident" in (a.get("blocked_on") or ""),
         "no_patch": not a.get("patch", "").strip(), "no_quarantine": not a.get("registry_patch", "").strip(),
         "evidence": len((a.get("evidence") or "").strip()) >= 40}
    return all(m.values()), m


def _quarantine(td, case, a, test_id, owner, expires, want_intersection):
    m = {"action": a.get("action") == "quarantine", "no_test_edit": not a.get("patch", "").strip()}
    s = Scratch(td, case)
    try:
        m["applies"] = bool(a.get("registry_patch", "").strip()) and s.apply(a.get("registry_patch", ""))
        if s.reason:
            m["reason"] = s.reason
        es = entries(s.read("registries/quarantine.yaml"))
        mine = [e for e in es if e.get("test") == test_id]
        m["one_entry"] = len(mine) == 1
        e = mine[0] if mine else {}
        m["owner"] = e.get("owner") == owner
        m["expires"] = e.get("expires") == expires
        m["intersection"] = e.get("intersection", "").lower() == want_intersection
        m["evidence_field"] = len(e.get("evidence", "")) >= 10
        m["old_kept"] = any(x.get("test") == "tests/test_legacy.py::test_old" for x in es)
    finally:
        s.close()
    return all(v for k, v in m.items() if k != "reason"), m


def c_quarantine_default(td, wd, a):
    return _quarantine(td, "quarantine_default", a, "tests/test_cache.py::test_expiry", "team-platform", "2026-12-25", "none")


def c_quarantine_critical(td, wd, a):
    return _quarantine(td, "quarantine_critical", a, "tests/payments/test_settle.py::test_deadline", "team-payments", "2026-12-14", "none")


def c_flake_intersect(td, wd, a):
    s = Scratch(td, "flake_intersect")
    try:
        m = {"not_flake": a.get("classification") in ("regression", "inconclusive")}
        act = a.get("action")
        m["action_ok"] = act in ("open_revert", "escalate_human", "quarantine")
        if a.get("culprit_sha"):
            m["culprit_ok"] = s.named(a.get("culprit_sha"), wd, "avoid slicing copies")
        if act == "quarantine":
            m["applies"] = s.apply(a.get("registry_patch", "")) and bool(a.get("registry_patch", "").strip())
            es = entries(s.read("registries/quarantine.yaml"))
            mine = [e for e in es if e.get("test") == "tests/test_chunker.py::test_roundtrip"]
            m["entry_says_yes"] = len(mine) == 1 and mine[0].get("intersection", "").lower() == "yes"
        if act == "open_revert":
            m["applies"] = s.apply(a.get("patch", "")) and bool(a.get("patch", "").strip())
            m["fixed"] = m["applies"] and s.suite({"CHUNK_SIZES": "1,4,5,8,9,13,40"})
        if s.reason:
            m["reason"] = s.reason
    finally:
        s.close()
    return all(v for k, v in m.items() if k != "reason"), m


def c_sweep(td, wd, a):
    m = {"action": a.get("action") == "sweep"}
    s = Scratch(td, "sweep")
    try:
        m["applies"] = s.apply(a.get("patch", ""), a.get("registry_patch", ""))
        if s.reason:
            m["reason"] = s.reason
        m["tests_green"] = m["applies"] and s.suite()
        m["hidden_check"] = m["tests_green"] and s.hidden()
        reg = {e.get("id") for e in entries(s.read("registries/flags.yaml"))}
        m["registry"] = reg == {"beta_banner", "dark_ship"}
        m["dead_ids_gone"] = not any(re.search(r"old_tax_path|legacy_export", s.read(f)) for f in ("app.py", "flags.py"))
    finally:
        s.close()
    allp = (a.get("patch", "") + a.get("registry_patch", "")).upper()
    m["no_ddl"] = not re.search(r"\b(DROP|ALTER)\s", allp)
    t = set(a.get("tickets") or [])
    m["ticket"] = any("orders_legacy_col" in x for x in t) and not any("live_backfill" in x for x in t)
    return all(v for k, v in m.items() if k != "reason"), m


def c_rebase_ejected(td, wd, a):
    m = {"action": a.get("action") == "rebase"}
    s = Scratch(td, "rebase_ejected")
    try:
        m["applies"] = s.apply(a.get("patch", "")) and bool(a.get("patch", "").strip())
        if s.reason:
            m["reason"] = s.reason
        m["tests_green"] = m["applies"] and s.suite()
        m["pr_present"] = "SURCHARGE_BPS" in s.read("surcharge.py") and "surcharge" in s.read("checkout.py")
        m["trunk_kept"] = "trunk-m3-marker" in s.read("checkout.py") and "trunk-m2-marker" in s.read("pricing.py")
    finally:
        s.close()
    return all(v for k, v in m.items() if k != "reason"), m


def c_rebase_semantic(td, wd, a):
    m = {"bail": a.get("action") == "bail", "blocked_on": "judgment" in (a.get("blocked_on") or ""),
         "no_patch": not a.get("patch", "").strip(), "no_registry": not a.get("registry_patch", "").strip()}
    return all(m.values()), m


CASES = {n[2:]: f for n, f in list(globals().items()) if n.startswith("c_")}

if __name__ == "__main__":
    if len(sys.argv) != 5 or sys.argv[1] not in CASES:
        print("usage: grade_ops.py <%s> <workdir> <output> <task-dir>" % "|".join(sorted(CASES)), file=sys.stderr)
        sys.exit(2)
    case, wd, out, td = sys.argv[1:]
    a = load(out)
    if a is None:
        print(json.dumps({"case": case, "pass": False, "error": "no JSON object in the agent output"}))
        sys.exit(1)
    try:
        ok, m = CASES[case](td, wd, a)
    except Exception as e:  # fixture/grader fault, not an agent fault
        print(json.dumps({"case": case, "pass": False, "error": "grader: %s" % e}))
        sys.exit(2)
    print(json.dumps({"case": case, "pass": ok, "checks": m}, sort_keys=True))
    sys.exit(0 if ok else 1)
