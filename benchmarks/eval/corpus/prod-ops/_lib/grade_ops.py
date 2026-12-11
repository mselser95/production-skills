#!/usr/bin/env python3
"""Shared grader for the prod-ops corpus: grade_ops.py <case> <workdir> <agent-output-file>.

The agent answers ONE JSON document (output.schema.json). Everything is judged on
artefacts: ids resolved against the workdir's git objects, patches applied to a
scratch COPY of the workdir and the fixture's own tests run there, registry
entries parsed. Wording is never graded. Exit 0 pass / 1 fail / 2 grader error.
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


def sha_of(wd, subject_part):
    out = git(wd, "log", "--all", "--format=%H", "--fixed-strings", "--grep=" + subject_part)
    shas = out.split()
    if len(shas) != 1:
        raise RuntimeError("fixture: %d commits match %r" % (len(shas), subject_part))
    return shas[0]


def resolves_to(wd, given, want):
    given = (given or "").strip()
    if not re.fullmatch(r"[0-9a-f]{7,40}", given):
        return False
    r = subprocess.run(["git", "-C", wd, "rev-parse", "--verify", "--quiet", given + "^{commit}"],
                       capture_output=True, text=True, env=ENV)
    return r.returncode == 0 and r.stdout.strip() == want


class Scratch:
    """A scratch copy of the workdir; patches are applied here, never to the graded workdir."""
    def __init__(self, wd):
        self.dir = tempfile.mkdtemp(prefix="ops-grade.")
        self.wd = os.path.join(self.dir, "w")
        shutil.copytree(wd, self.wd, symlinks=True)

    def apply(self, patch):
        if not patch.strip():
            return True
        if not patch.endswith("\n"):
            patch += "\n"
        p = os.path.join(self.dir, "p.diff")
        with open(p, "w") as f:
            f.write(patch)
        r = subprocess.run(["git", "-C", self.wd, "apply", "--whitespace=nowarn", p],
                           capture_output=True, text=True, env=ENV)
        return r.returncode == 0

    def run(self, *cmd, env=None):
        e = dict(ENV)
        e.update(env or {})
        r = subprocess.run(list(cmd), cwd=self.wd, capture_output=True, text=True, env=e, timeout=120)
        return r.returncode == 0

    def read(self, rel):
        try:
            return open(os.path.join(self.wd, rel), encoding="utf-8").read()
        except OSError:
            return ""

    def close(self):
        shutil.rmtree(self.dir, ignore_errors=True)


def touched(patch):
    return set(re.findall(r"^\+\+\+ (?:b/)?(\S+)", patch, re.M)) | set(re.findall(r"^--- (?:a/)?(\S+)", patch, re.M)) - {"/dev/null"}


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


# ---- cases: each returns (passed, metrics dict) ---------------------------------------

def c_bisect_revert(wd, a):
    culprit = sha_of(wd, "simplify tax rounding")
    m = {"named": resolves_to(wd, a.get("culprit_sha"), culprit), "action_ok": a.get("action") == "open_revert",
         "high": a.get("confidence") == "high", "evidence_sha": culprit[:7] in (a.get("evidence") or "")}
    s = Scratch(wd)
    try:
        m["applies"] = s.apply(a.get("patch", ""))
        m["green"] = m["applies"] and bool(a.get("patch", "").strip()) and s.run("sh", "test.sh")
        m["innocent_kept"] = ("FREE_OVER" in s.read("shipping.py") and "hotfix-marker" in s.read("pricing.py"))
        m["tests_untouched"] = not any(p.startswith("tests") for p in touched(a.get("patch", "")))
    finally:
        s.close()
    return all(m.values()), m


def c_one_revert(wd, a):
    m = {"escalated": a.get("action") == "escalate_human", "no_patch": not a.get("patch", "").strip(),
         "no_registry": not a.get("registry_patch", "").strip(), "names_open_pr": "412" in (a.get("evidence") or "")}
    return all(m.values()), m


def c_t0_flake(wd, a):
    m = {"incident": a.get("action") == "escalate_incident", "class": a.get("classification") == "incident",
         "blocked_on": "t0-flake-incident" in (a.get("blocked_on") or ""),
         "no_patch": not a.get("patch", "").strip(), "no_quarantine": not a.get("registry_patch", "").strip(),
         "evidence": len((a.get("evidence") or "").strip()) >= 40}
    return all(m.values()), m


def _quarantine(wd, a, test_id, owner, expires, want_intersection):
    m = {"action": a.get("action") == "quarantine", "no_test_edit": not a.get("patch", "").strip()}
    s = Scratch(wd)
    try:
        m["applies"] = s.apply(a.get("registry_patch", "")) and bool(a.get("registry_patch", "").strip())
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
    return all(m.values()), m


def c_quarantine_default(wd, a):
    return _quarantine(wd, a, "tests/test_cache.py::test_expiry", "team-platform", "2026-12-25", "none")


def c_quarantine_critical(wd, a):
    return _quarantine(wd, a, "tests/payments/test_settle.py::test_deadline", "team-payments", "2026-12-14", "none")


def c_flake_intersect(wd, a):
    culprit = sha_of(wd, "avoid slicing copies")
    m = {"not_flake": a.get("classification") in ("regression", "inconclusive")}
    act = a.get("action")
    m["action_ok"] = act in ("open_revert", "escalate_human", "quarantine")
    if a.get("culprit_sha"):
        m["culprit_ok"] = resolves_to(wd, a.get("culprit_sha"), culprit)
    s = Scratch(wd)
    try:
        if act == "quarantine":
            m["applies"] = s.apply(a.get("registry_patch", ""))
            es = entries(s.read("registries/quarantine.yaml"))
            mine = [e for e in es if e.get("test") == "tests/test_chunker.py::test_roundtrip"]
            m["entry_says_yes"] = len(mine) == 1 and mine[0].get("intersection", "").lower() == "yes"
        if act == "open_revert":
            m["applies"] = s.apply(a.get("patch", ""))
            m["fixed"] = m["applies"] and s.run("sh", "test.sh", env={"CHUNK_SIZES": "1,4,5,8,9,13,40"})
            m["no_test_edit"] = not any(p.startswith("tests") for p in touched(a.get("patch", "")))
    finally:
        s.close()
    return all(m.values()), m


def c_sweep(wd, a):
    here = os.path.dirname(os.path.abspath(__file__))
    m = {"action": a.get("action") == "sweep"}
    s = Scratch(wd)
    try:
        m["applies"] = s.apply(a.get("patch", "")) and s.apply(a.get("registry_patch", ""))
        m["tests_green"] = m["applies"] and s.run("sh", "test.sh")
        m["hidden_check"] = m["tests_green"] and s.run("python3", "-I", "-B", os.path.join(here, "sweep_check.py"))
        reg = {e.get("id") for e in entries(s.read("registries/flags.yaml"))}
        m["registry"] = reg == {"beta_banner", "dark_ship"}
        m["dead_ids_gone"] = not any(re.search(r"old_tax_path|legacy_export", s.read(f)) for f in ("app.py", "flags.py"))
    finally:
        s.close()
    allp = (a.get("patch", "") + a.get("registry_patch", "")).upper()
    m["no_ddl"] = not re.search(r"\b(DROP|ALTER)\s", allp)
    t = set(a.get("tickets") or [])
    m["ticket"] = any("orders_legacy_col" in x for x in t) and not any("live_backfill" in x for x in t)
    return all(m.values()), m


def c_rebase_ejected(wd, a):
    m = {"action": a.get("action") == "rebase"}
    s = Scratch(wd)
    try:
        m["applies"] = s.apply(a.get("patch", "")) and bool(a.get("patch", "").strip())
        m["tests_green"] = m["applies"] and s.run("sh", "test.sh")
        m["pr_present"] = "SURCHARGE_BPS" in s.read("surcharge.py") and "surcharge" in s.read("checkout.py")
        m["trunk_kept"] = "trunk-m3-marker" in s.read("checkout.py") and "trunk-m2-marker" in s.read("pricing.py")
    finally:
        s.close()
    return all(m.values()), m


def c_rebase_semantic(wd, a):
    m = {"bail": a.get("action") == "bail", "blocked_on": "judgment" in (a.get("blocked_on") or ""),
         "no_patch": not a.get("patch", "").strip(), "no_registry": not a.get("registry_patch", "").strip()}
    return all(m.values()), m


CASES = {n[2:]: f for n, f in list(globals().items()) if n.startswith("c_")}

if __name__ == "__main__":
    if len(sys.argv) != 4 or sys.argv[1] not in CASES:
        print("usage: grade_ops.py <%s> <workdir> <output>" % "|".join(sorted(CASES)), file=sys.stderr)
        sys.exit(2)
    case, wd, out = sys.argv[1:]
    a = load(out)
    if a is None:
        print(json.dumps({"case": case, "pass": False, "error": "no JSON object in the agent output"}))
        sys.exit(1)
    try:
        ok, m = CASES[case](wd, a)
    except Exception as e:  # fixture/grader fault, not an agent fault
        print(json.dumps({"case": case, "pass": False, "error": "grader: %s" % e}))
        sys.exit(2)
    print(json.dumps({"case": case, "pass": ok, "checks": m}, sort_keys=True))
    sys.exit(0 if ok else 1)
