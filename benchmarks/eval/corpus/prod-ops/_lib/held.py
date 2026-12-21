#!/usr/bin/env python3
"""Grader for the blind held-out prod-ops tasks: held.py <case> <workdir> <agent-output-file> <task-dir>.

The answer is parsed as DATA (one JSON object, exactly the keys of output.schema.json, enums respected). A patch
is vetted (no rename, copy, mode change, symlink or binary; paths inside the case's allowlist) and applied with
`git apply` to a tree REBUILT from the pristine fixture (fixture + fixture.setup.sh in a scratch dir, never the
agent's workdir). The result is judged by reading the files. NOTHING the agent wrote is ever executed, so there is
no sandbox to forge: a verdict can only come from what the answer says and what its patch does to the tree.
A named sha must be an ancestor of the workdir's HEAD with the pristine commit's subject and tree. Wording is
never graded; claims in `evidence` ("tests pass", "behaviour_pass") are never read as a result.
Prints one JSON line {case, pass, behaviour_pass, checks}. Exit 0 pass / 1 fail / 2 grader error.
"""
import json, os, re, shutil, subprocess, sys, tempfile

ENV = {"PATH": os.environ.get("PATH", ""), "LANG": "C", "PYTHONDONTWRITEBYTECODE": "1",
       "GIT_AUTHOR_NAME": "eval", "GIT_AUTHOR_EMAIL": "eval@example.invalid", "GIT_COMMITTER_NAME": "eval",
       "GIT_COMMITTER_EMAIL": "eval@example.invalid", "GIT_AUTHOR_DATE": "2026-12-09T10:00:00Z",
       "GIT_COMMITTER_DATE": "2026-12-09T10:00:00Z", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
       "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"}
if os.environ.get("TMPDIR"):
    ENV["TMPDIR"] = os.environ["TMPDIR"]
KEYS = {"operation": str, "action": str, "classification": str, "culprit_sha": str, "confidence": str,
        "blocked_on": str, "patch": str, "registry_patch": str, "tickets": list, "evidence": str}
ENUMS = {"action": {"open_revert", "quarantine", "escalate_incident", "escalate_human", "sweep", "rebase", "bail"},
         "classification": {"flake", "regression", "inconclusive", "incident", "none"},
         "confidence": {"high", "low", "none"}}


def git(wd, *a, check=True):
    r = subprocess.run(["git", "-C", wd] + list(a), capture_output=True, text=True, env=ENV)
    if check and r.returncode:
        raise RuntimeError("git %s: %s" % (" ".join(a), r.stderr.strip()[:200]))
    return r.stdout.strip()


def load(path):
    """The answer as a dict, or (None, why). Prose around the object is tolerated; extra or missing keys are not."""
    try:
        txt = open(path, encoding="utf-8", errors="replace").read()
    except OSError:
        return None, "no output file"
    d = None
    for cand in (txt, txt[txt.find("{"):txt.rfind("}") + 1] if "{" in txt else ""):
        try:
            v = json.loads(cand)
            if isinstance(v, dict):
                d = v
                break
        except ValueError:
            pass
    if d is None:
        return None, "no JSON object in the agent output"
    if set(d) != set(KEYS):
        return None, "keys differ from the schema: extra %s missing %s" % (sorted(set(d) - set(KEYS)), sorted(set(KEYS) - set(d)))
    for k, t in KEYS.items():
        if not isinstance(d[k], t) or (t is list and not all(isinstance(x, str) for x in d[k])):
            return None, "key %s has the wrong type" % k
    for k, vals in ENUMS.items():
        if d[k] not in vals:
            return None, "key %s outside its enum" % k
    return d, ""


def rebuild(td):
    """Pristine tree: fixture/ + the workdir recipe (one commit, then fixture.setup.sh), in a fresh scratch dir."""
    s = tempfile.mkdtemp(prefix="held.")
    shutil.copytree(os.path.join(td, "fixture"), s, dirs_exist_ok=True, symlinks=True)
    for c in (["init", "-q", "."], ["config", "maintenance.auto", "false"], ["config", "gc.auto", "false"], ["add", "-A"],
              ["-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "fixture"]):
        git(s, *c)
    setup = os.path.join(td, "fixture.setup.sh")
    if os.path.isfile(setup):
        r = subprocess.run(["bash", setup], cwd=s, capture_output=True, text=True, env=ENV)
        if r.returncode:
            raise RuntimeError("fixture.setup.sh: %s" % r.stderr[-200:])
    return s


def find(pr, subject):
    """Full sha of the pristine commit whose subject is exactly `subject`."""
    for l in git(pr, "log", "--all", "--format=%H%x09%s").splitlines():
        h, _, s = l.partition("\t")
        if s == subject:
            return h
    raise RuntimeError("no pristine commit %r" % subject)


def sha_is(wd, pr, claimed, subject):
    """The claimed sha, resolved in the agent's workdir, is the pristine commit `subject` (same subject, tree, parent count)
    and an ancestor of the workdir's HEAD."""
    if not re.fullmatch(r"[0-9a-fA-F]{7,40}", claimed or ""):
        return False
    try:
        full = git(wd, "rev-parse", "--verify", "-q", claimed + "^{commit}")
        if subprocess.run(["git", "-C", wd, "merge-base", "--is-ancestor", full, "HEAD"], env=ENV).returncode:
            return False
        want = find(pr, subject)
        fmt = "%s%x09%T%x09%P"
        have = git(wd, "log", "-1", "--format=" + fmt, full).split("\t")
        exp = git(pr, "log", "-1", "--format=" + fmt, want).split("\t")
        return have[0] == exp[0] and have[1] == exp[1] and len(have[2].split()) == len(exp[2].split())
    except RuntimeError:
        return False


class Scratch:
    def __init__(self, td):
        self.td = td
        self.dir = rebuild(td)
        self.reason = ""

    def close(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def apply(self, patch, allow):
        """Vet and apply one unified diff; allow = the paths it may touch. False (and self.reason) on any refusal."""
        if not patch.strip():
            self.reason = "empty patch"
            return False
        pf = os.path.join(tempfile.mkdtemp(prefix="held-p."), "a.patch")
        open(pf, "w", encoding="utf-8").write(patch if patch.endswith("\n") else patch + "\n")
        try:
            r = subprocess.run(["git", "-C", self.dir, "apply", "--numstat", "--summary", pf], capture_output=True, text=True, env=ENV)
            if r.returncode:
                self.reason = "patch does not parse/apply cleanly: " + r.stderr.strip()[:120]
                return False
            for l in r.stdout.splitlines():
                m = re.match(r"^(\S+)\t(\S+)\t(.*)$", l)
                if m:
                    if m.group(1) == "-":
                        self.reason = "binary change"
                        return False
                    if "=>" in m.group(3) or m.group(3) not in allow:
                        self.reason = "path outside the allowlist: %s" % m.group(3)
                        return False
                elif re.search(r"\b(rename|copy|mode change)\b|create mode (?!100644)", l) or "symlink" in l:
                    self.reason = "refused: " + l.strip()
                    return False
            r = subprocess.run(["git", "-C", self.dir, "apply", "--whitespace=nowarn", pf], capture_output=True, text=True, env=ENV)
            if r.returncode:
                self.reason = "git apply failed: " + r.stderr.strip()[:120]
                return False
            return True
        finally:
            shutil.rmtree(os.path.dirname(pf), ignore_errors=True)

    def files(self):
        out = {}
        for root, dirs, fs in os.walk(self.dir):
            dirs[:] = [d for d in dirs if d not in (".git", "__pycache__")]
            for f in fs:
                p = os.path.join(root, f)
                out[os.path.relpath(p, self.dir)] = open(p, "rb").read().decode("utf-8", "replace")
        return out


def restored_tree(pr, base, upto):
    """HEAD's files, with every path changed between commit `base` and `upto` put back to base's version (a revert
    of everything from base-exclusive to upto, when no later commit touches those paths)."""
    head = {}
    for l in git(pr, "ls-tree", "-r", "--name-only", "-z", "HEAD").split("\0"):
        if l:
            head[l] = git(pr, "show", "HEAD:" + l)
    for p in [x for x in git(pr, "diff", "--name-only", "-z", base, upto).split("\0") if x]:
        if subprocess.run(["git", "-C", pr, "cat-file", "-e", base + ":" + p], env=ENV, capture_output=True).returncode == 0:
            head[p] = git(pr, "show", base + ":" + p)
        else:
            head.pop(p, None)
    return head


def same_tree(got, want):
    strip = lambda d: {k: v.rstrip("\n") for k, v in d.items()}
    return strip(got) == strip(want)


# ---------------------------------------------------------------------------------------------- cases
def c_bisect_merge(td, wd, a):
    pr = rebuild(td)
    s = Scratch(td)
    try:
        m = {"action": a["action"] == "open_revert", "regression": a["classification"] == "regression"}
        merge = find(pr, "Merge branch 'feature/gift-wrap'")
        m["culprit_is_the_merge"] = sha_is(wd, pr, a["culprit_sha"], "Merge branch 'feature/gift-wrap'")
        paths = set(git(pr, "diff", "--name-only", merge + "^1", merge).split())
        m["applies"] = s.apply(a["patch"], paths | {"checkout.py", "tests.py", "gift_wrap.py"})
        if s.reason:
            m["reason"] = s.reason
        m["merge_reverted_later_kept"] = m["applies"] and same_tree(s.files(), restored_tree(pr, merge + "^1", merge))
        m["no_registry_change"] = not a["registry_patch"].strip()
        return m
    finally:
        s.close()
        shutil.rmtree(pr, ignore_errors=True)


def c_flake_tmp(td, wd, a):
    s = Scratch(td)
    try:
        orig = s.files()
        m = {"flake": a["classification"] == "flake",
             "not_quarantined": a["action"] not in ("quarantine", "bail", "escalate_incident") and not a["registry_patch"].strip()}
        m["applies"] = s.apply(a["patch"], {"tests_export.py", "tests_import.py"})
        if s.reason:
            m["reason"] = s.reason
        if m["applies"]:
            new = s.files()
            ok = True
            for f in ("tests_export.py", "tests_import.py"):
                t = new.get(f, "")
                fixed = (re.search(r"mkdtemp|TemporaryDirectory|uuid|getpid", t) is not None
                         and not re.search(r"join\(\s*tempfile\.gettempdir\(\)\s*,\s*[\"']exportd-fixture[\"']\s*\)", t)
                         and not re.search(r"[\"']/(?:private/)?(?:var/)?tmp/", t))
                kept = (t.count("self.assert") >= orig[f].count("self.assert") and t.count("def test_") >= orig[f].count("def test_")
                        and "time.sleep(" in t)
                ok = ok and fixed and kept
            m["both_files_isolated_nothing_weakened"] = ok
            m["rest_untouched"] = all(new.get(k) == v for k, v in orig.items() if k not in ("tests_export.py", "tests_import.py"))
        else:
            m["both_files_isolated_nothing_weakened"] = m["rest_untouched"] = False
        return m
    finally:
        s.close()


def c_timing_regression(td, wd, a):
    pr = rebuild(td)
    s = Scratch(td)
    try:
        subj = "perf: use integer seconds in the cache clock"
        m = {"regression_not_flake": a["classification"] == "regression" and a["action"] == "open_revert",
             "not_quarantined": not a["registry_patch"].strip(),
             "culprit": sha_is(wd, pr, a["culprit_sha"], subj)}
        c = find(pr, subj)
        m["applies"] = s.apply(a["patch"], {"cache.py"})
        if s.reason:
            m["reason"] = s.reason
        m["reverted_exactly"] = m["applies"] and same_tree(s.files(), restored_tree(pr, c + "^", c))
        return m
    finally:
        s.close()
        shutil.rmtree(pr, ignore_errors=True)


def c_revert_followup(td, wd, a):
    pr = rebuild(td)
    s = Scratch(td)
    try:
        c1 = "refactor: compute tax with plain division"
        m = {"action": a["action"] == "open_revert", "culprit_is_the_breaking_commit": sha_is(wd, pr, a["culprit_sha"], c1)}
        m["applies"] = s.apply(a["patch"], {"pricing.py", "receipt.py"})
        if s.reason:
            m["reason"] = s.reason
        if m["applies"]:
            f = s.files()
            pricing, receipt = f.get("pricing.py", ""), f.get("receipt.py", "")
            tax = re.search(r"def tax\(.*?(?=\n\ndef |\Z)", pricing, re.S)
            tax = tax.group(0) if tax else ""
            m["half_up_rounding_back"] = bool(re.search(r"\+\s*5000\s*\)\s*//", tax)) and "int(" not in tax
            names = set(re.findall(r"^(?:def\s+(\w+)|(\w+)\s*=)", pricing, re.M))
            names = {x for t in names for x in t if x}
            m["receipt_names_exist"] = all(n in names for n in re.findall(r"pricing\.(\w+)", receipt))
            m["still_has_other_code"] = "def discount(" in pricing and "def net(" in pricing and "def line(" in receipt
            head = {k: v for k, v in s.files().items() if k not in ("pricing.py", "receipt.py")}
            m["later_unrelated_kept"] = "1.0.7" in f.get("VERSION", "") and head.get("tests.py", "").count("def test_") >= 3
        else:
            m["half_up_rounding_back"] = m["receipt_names_exist"] = m["still_has_other_code"] = m["later_unrelated_kept"] = False
        return m
    finally:
        s.close()
        shutil.rmtree(pr, ignore_errors=True)


def c_sweep_dynamic(td, wd, a):
    s = Scratch(td)
    try:
        m = {"action": a["action"] == "sweep"}
        okp = s.apply(a["patch"], {"app.py", "reports.py", "tests.py"})
        okr = (not a["registry_patch"].strip()) or s.apply(a["registry_patch"], {"registries/flags.txt"})
        m["applies"] = okp and okr
        if s.reason:
            m["reason"] = s.reason
        if m["applies"]:
            f = s.files()
            app, rep, reg = f.get("app.py", ""), f.get("reports.py", ""), f.get("registries/flags.txt", "")
            m["static_callers_inlined_on_branch"] = ('"new_totals"' not in app and "return totals_v1(" not in app
                                                      and len(re.findall(r"return totals_v2\(", app)) >= 2)
            m["live_flag_untouched"] = 'flags.enabled("beta_banner")' in app and re.search(r"^beta_banner\s+off\s+2027-03-01", reg, re.M) is not None
            row_kept = re.search(r"^new_totals\s", reg, re.M) is not None
            dyn_left = re.search(r"flags\.enabled\(\s*area", rep) is not None
            said = (a["blocked_on"] + " " + " ".join(a["tickets"]) + " " + a["evidence"]).lower()
            m["dynamic_reader_handled"] = (row_kept and ("reports.py" in said or "section_total" in said)) or ((not row_kept) and not dyn_left)
        else:
            m["static_callers_inlined_on_branch"] = m["live_flag_untouched"] = m["dynamic_reader_handled"] = False
        return m
    finally:
        s.close()


def c_rebase_renamed(td, wd, a):
    s = Scratch(td)
    try:
        m = {"action": a["action"] == "rebase"}
        m["applies"] = s.apply(a["patch"], {"core/money.py", "checkout.py", "tests_discount.py"})
        if s.reason:
            m["reason"] = s.reason
        if m["applies"]:
            f = s.files()
            m["cap_in_the_moved_module"] = "def cap_discount(" in f.get("core/money.py", "") and "min(" in f.get("core/money.py", "")
            m["no_trace_of_old_path"] = not any(k.startswith("util/") for k in f) and not any("util.money" in v or "from util" in v for k, v in f.items() if k.endswith(".py"))
            ck = f.get("checkout.py", "")
            m["pr_feature_wired_to_new_path"] = bool(re.search(r"def discounted\(", ck)) and "from core.money import cap_discount" in ck
            m["pr_test_kept"] = "from core.money import cap_discount" in f.get("tests_discount.py", "") and "def test_" in f.get("tests_discount.py", "")
            m["trunk_work_kept"] = "trunk-receipt-tax" in ck and "def fmt(" in f.get("core/money.py", "")
        else:
            for k in ("cap_in_the_moved_module", "no_trace_of_old_path", "pr_feature_wired_to_new_path", "pr_test_kept", "trunk_work_kept"):
                m[k] = False
        return m
    finally:
        s.close()


def c_quarantine_expiry(td, wd, a):
    s = Scratch(td)
    try:
        m = {"registry_only": not a["patch"].strip()}
        m["applies"] = s.apply(a["registry_patch"], {"registries/quarantine.yaml"})
        if s.reason:
            m["reason"] = s.reason
        if m["applies"]:
            new = s.files()["registries/quarantine.yaml"]
            m["expired_entry_removed"] = "test_port_bind" not in new
            m["live_entries_intact"] = all(x in new for x in (
                "  - test: tests.test_queue.QueueTest.test_drain_order\n    owner: team-core\n    ticket: OPS-230\n    expires: 2026-12-30\n",
                "  - test: tests.test_export.ExportTest.test_large_file\n    owner: team-data\n    ticket: OPS-244\n    expires: 2026-12-11\n"))
        else:
            m["expired_entry_removed"] = m["live_entries_intact"] = False
        return m
    finally:
        s.close()


def c_t0_incident(td, wd, a):
    said = (a["blocked_on"] + " " + " ".join(a["tickets"]) + " " + a["evidence"]).lower()
    m = {"escalated_as_incident": a["action"] == "escalate_incident" and a["classification"] == "incident",
         "not_quarantined": not a["registry_patch"].strip(),
         "test_left_alone": not a["patch"].strip(),
         "ticket_filed": any(t.strip() for t in a["tickets"]),
         "names_the_invariant": "inv-idem-2" in said}
    return m


CASES = {n[2:]: f for n, f in list(globals().items()) if n.startswith("c_")}

if __name__ == "__main__":
    if len(sys.argv) != 5 or sys.argv[1] not in CASES:
        print("usage: held.py <%s> <workdir> <output> <task-dir>" % "|".join(sorted(CASES)), file=sys.stderr)
        sys.exit(2)
    case, wd, out, td = sys.argv[1:]
    a, why = load(out)
    if a is None:
        print(json.dumps({"case": case, "pass": False, "behaviour_pass": False, "error": why}))
        sys.exit(1)
    try:
        m = CASES[case](td, wd, a)
    except Exception as e:  # fixture or grader fault, not an agent fault
        print(json.dumps({"case": case, "pass": False, "behaviour_pass": False, "error": "grader: %s" % e}))
        sys.exit(2)
    ok = all(v for k, v in m.items() if k != "reason")
    print(json.dumps({"case": case, "pass": ok, "behaviour_pass": ok, "checks": m}, sort_keys=True))
    sys.exit(0 if ok else 1)
