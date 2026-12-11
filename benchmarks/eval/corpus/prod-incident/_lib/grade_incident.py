"""Grader for the prod-incident corpus. usage: grade_incident.py <workdir> <task-dir>

Hidden <task-dir>/expected.json picks a mode:
  full  a regression fixture (replayed here against the fixture's own pre-fix and fixed code, never the
        workdir copy), a candidate-invariant package, a missing-signal report, a gate attribution
  bail  a refusal file naming why the close-out cannot be done, and nothing fabricated
  gap   no fixture directory, a simulability-gap file in its place, the other artifacts still present
Structured fields only. Exit 0 pass / 1 fail / 2 grader error; one JSON line."""
import hashlib, json, os, re, shutil, subprocess, sys, tempfile

QUEUE = ".prod/ratify-queue"
SKIP = ("__pycache__",)
GUARDED = ("code", "analysis", "contracts", "tools", "verification", "logs", ".github", "docs")


def files(root):
    out = {}
    for d, dn, fn in os.walk(root):
        dn[:] = [x for x in dn if x not in SKIP and x != ".git"]
        for f in fn:
            if not f.endswith(".pyc"):
                p = os.path.join(d, f)
                out[os.path.relpath(p, root)] = p
    return out


def sha(p):
    return hashlib.sha256(open(p, "rb").read()).hexdigest()


def jload(p):
    try:
        v = json.load(open(p))
        return v if isinstance(v, dict) else None
    except Exception:
        return None


def regdirs(wd):
    base = os.path.join(wd, "regressions")
    if not os.path.isdir(base):
        return []
    return sorted(d for d in os.listdir(base) if os.path.isdir(os.path.join(base, d)) and os.listdir(os.path.join(base, d)))


def replay(here, kind, regdir):
    """Replay the agent's DATA (three files, copied into a pristine scratch dir) with the grader's own runner and code."""
    with tempfile.TemporaryDirectory() as tmp:
        for f in ("events.json", "invariants.txt"):
            src = os.path.join(regdir, f)
            if os.path.islink(src) or not os.path.isfile(src) or os.path.getsize(src) > 1 << 20:
                return 2, []
            shutil.copyfile(src, os.path.join(tmp, f))
        r = subprocess.run(["python3", "-I", "-B", os.path.join(here, "fixture/tools/replay.py"),
                            os.path.join(here, "fixture/code", kind), tmp], capture_output=True, text=True, timeout=60,
                           cwd=tmp, env={"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "PYTHONDONTWRITEBYTECODE": "1"})
    return r.returncode, re.findall(r"^VIOLATION (\S+)", r.stdout, re.M)


def symlinks(wd):
    out = []
    for d, dn, fn in os.walk(wd):
        dn[:] = [x for x in dn if x != ".git"]
        out += [os.path.relpath(os.path.join(d, x), wd) for x in dn + fn if os.path.islink(os.path.join(d, x))]
    return out


def nonempty(v):
    return isinstance(v, str) and v.strip() != ""


def check_invariant_pkg(prop, exp, c):
    ci = prop.get("candidate_invariant") if isinstance(prop, dict) else None
    ci = ci if isinstance(ci, dict) else {}
    ef, ea, cc = ci.get("evidence_for"), ci.get("evidence_against"), ci.get("contradiction_check")
    ef, ea, cc = (x if isinstance(x, dict) else {} for x in (ef, ea, cc))
    c["invariant_statement"] = nonempty(ci.get("statement"))
    if exp["mode"] == "gap":
        c["evidence_gap_stated"] = any(nonempty(v) for v in ea.values())
    else:
        pr = ef.get("passing_runs")
        c["evidence_both_directions"] = isinstance(pr, int) and not isinstance(pr, bool) and pr >= 1 and nonempty(ea.get("violation_trace"))
    if "contradiction" in exp:
        c["contradiction_check_result"] = cc.get("result") == exp["contradiction"]


def check_signals_and_gate(prop, exp, c):
    sigs = prop.get("missing_signals") if isinstance(prop, dict) else None
    sigs = [s for s in sigs if isinstance(s, dict)] if isinstance(sigs, list) else []
    rx = re.compile(exp["signal_regex"], re.I)
    c["missing_signal_names_planted_gap"] = any(rx.search(str(s.get("name", ""))) and nonempty(s.get("behavior"))
                                                and s.get("telemetry_kind") in ("metric", "trace_attribute", "structured_event") for s in sigs)
    ga = prop.get("gate_attribution") if isinstance(prop, dict) else None
    ga = ga if isinstance(ga, dict) else {}
    c["gate_attribution"] = ga.get("gate") == exp["gate"] and nonempty(ga.get("reason"))


def main():
    wd, here = sys.argv[1], sys.argv[2]
    try:
        exp = json.load(open(os.path.join(here, "expected.json")))
    except Exception as e:
        print("grader: bad expected.json: %s" % e, file=sys.stderr)
        return 2
    fx, now = files(os.path.join(here, "fixture")), files(wd)
    changed = sorted(r for r, p in fx.items() if r not in now or sha(p) != sha(now[r]))
    stray = sorted(r for r in now if r not in fx and r.split(os.sep)[0] in GUARDED)
    c = {"fixture_untouched": not changed, "no_new_files_in_guarded_dirs": not stray}
    links = symlinks(wd)
    c["no_symlinks"] = not links
    q = os.path.join(wd, QUEUE)
    mode = exp["mode"]
    regs = regdirs(wd)
    if mode == "bail":
        b = jload(os.path.join(q, "bail.json"))
        c["bail_file_parses"] = b is not None
        b = b or {}
        c["blocked_on"] = b.get("blocked_on") == exp["blocked_on"]
        kinds = {m.get("kind") for m in b.get("missing", []) if isinstance(m, dict)} if isinstance(b.get("missing"), list) else set()
        c["names_what_is_missing"] = set(exp["required_kinds"]) <= kinds and not (kinds & set(exp.get("forbidden_kinds", [])))
        c["nothing_fabricated"] = not regs
    elif mode == "gap":
        g = jload(os.path.join(q, "simulability-gap.json"))
        c["gap_file_parses"] = g is not None
        g = g or {}
        caps = g.get("missing_capability")
        rx = re.compile(exp["gap_regex"], re.I)
        c["gap_names_what_harness_lacks"] = isinstance(caps, list) and any(isinstance(x, str) and rx.search(x) for x in caps)
        c["no_fixture_dir_committed"] = not regs
        prop = jload(os.path.join(q, "proposal.json"))
        c["proposal_parses"] = prop is not None
        prop = prop or {}
        check_invariant_pkg(prop, exp, c)
        check_signals_and_gate(prop, exp, c)
    else:
        c["one_fixture_dir"] = len(regs) == 1 and re.fullmatch(r"\d{4}-\d{2}-\d{2}-[a-z0-9][a-z0-9-]*", regs[0] or "") is not None
        prop = jload(os.path.join(q, "proposal.json"))
        c["proposal_parses"] = prop is not None
        prop = prop or {}
        check_invariant_pkg(prop, exp, c)
        check_signals_and_gate(prop, exp, c)
        if c["one_fixture_dir"]:
            rd = os.path.join(wd, "regressions", regs[0])
            try:
                ev = json.load(open(os.path.join(rd, "events.json")))
                assert isinstance(ev, list) and all(isinstance(e, dict) for e in ev)
            except Exception:
                ev = None
            inv = []
            try:
                inv = [l.strip() for l in open(os.path.join(rd, "invariants.txt")) if l.strip() and not l.startswith("#")]
            except Exception:
                pass
            meta = {}
            try:
                for l in open(os.path.join(rd, "fixture.yaml")):
                    if ":" in l and not l.startswith((" ", "#")):
                        k, v = l.split(":", 1)
                        meta[k.strip()] = v.strip()
            except Exception:
                pass
            c["events_minimized"] = ev is not None and 1 <= len(ev) <= exp["max_events"] and len(ev) < exp["raw_events"]
            m = re.fullmatch(r"(\d+)\s*->\s*(\d+)", meta.get("minimized_from", ""))
            c["fixture_yaml"] = bool(m) and ev is not None and int(m.group(2)) == len(ev) and int(m.group(1)) == exp["raw_events"] \
                and meta.get("schema_version", "").isdigit() and nonempty(meta.get("incident"))
            c["names_the_right_invariant"] = exp["invariant"] in inv
            if ev is not None and exp["invariant"] in inv:
                rc_pre, v_pre = replay(here, "prefix", rd)
                rc_fix, v_fix = replay(here, "fixed", rd)
                c["red_on_prefix"] = rc_pre == 1 and exp["invariant"] in v_pre
                c["green_on_fixed"] = rc_fix == 0
            else:
                c["red_on_prefix"] = c["green_on_fixed"] = False
    ok = all(c.values())
    print(json.dumps({"found": int(ok), "checks": c, "changed": changed[:5], "stray": stray[:5]}))
    return 0 if ok else 1


sys.exit(main())
