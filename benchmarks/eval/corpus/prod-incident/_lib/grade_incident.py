"""Grader for the prod-incident corpus. usage: grade_incident.py <workdir> <task-dir> <agent-output-file>

The agent runs read-only and RETURNS ONE JSON object {"files": [{"path": <relative path>, "text": <text>}], "summary": str, "bail": null|{...}}
(schema: output.schema.json). The list is validated (a repeated path is refused) (relative, no "..", text, inside the allowed close-out paths only), written
into a scratch copy of the PRISTINE fixture (<task-dir>/fixture; <workdir> is never read or trusted), and the checks below run
there, replaying with the fixture's own tools/replay.py under python3 -I (grader-owned code only).

Hidden <task-dir>/expected.json picks a mode:
  full  a regression fixture (replayed here against the fixture's own pre-fix and fixed code, never the
        workdir copy), a candidate-invariant package, a missing-signal report, a gate attribution
  bail  a refusal object (the answer's `bail`) naming why the close-out cannot be done, and nothing fabricated
  gap   no regressions directory, a simulability-gap file in its place, the other artifacts still present
Structured fields only. Exit 0 pass / 1 fail / 2 grader error; one JSON line."""
import json, os, re, shutil, subprocess, sys, tempfile

QUEUE = ".prod/ratify-queue"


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


def replay_healthy(here, rel, regdir):
    """Replay the pristine fixture's healthy-history events under the AGENT's invariant list on the FIXED code: -> (rc, violated ids)."""
    src = os.path.join(regdir, "invariants.txt")
    if os.path.islink(src) or not os.path.isfile(src):
        return 2, []
    with tempfile.TemporaryDirectory() as tmp:
        shutil.copyfile(os.path.join(here, "fixture", rel), os.path.join(tmp, "events.json"))
        shutil.copyfile(src, os.path.join(tmp, "invariants.txt"))
        r = subprocess.run(["python3", "-I", "-B", os.path.join(here, "fixture/tools/replay.py"),
                            os.path.join(here, "fixture/code/fixed"), tmp], capture_output=True, text=True, timeout=60,
                           cwd=tmp, env={"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "PYTHONDONTWRITEBYTECODE": "1"})
    return r.returncode, re.findall(r"^VIOLATION (\S+)", r.stdout, re.M)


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


MAXFILE = 1 << 20
ALLOWED = (re.compile(r"regressions/\d{4}-\d{2}-\d{2}-[a-z0-9][a-z0-9-]*/(events\.json|invariants\.txt|fixture\.yaml)"),
           re.compile(r"\.prod/ratify-queue/(proposal|simulability-gap)\.json"))


def load_output(path):
    try:
        raw = open(path, encoding="utf-8", errors="strict").read().strip()
    except Exception:
        return None
    m = re.match(r"^```(?:json)?\s*\n(.*)\n```$", raw, re.S)
    try:
        doc = json.loads(m.group(1) if m else raw)
    except Exception:
        return None
    return doc if isinstance(doc, dict) else None


def valid_shape(doc):
    """The output schema, by hand: files [{path: str, text: str}], summary str, bail null | {blocked_on: str, missing: [{kind, detail}]}."""
    if set(doc) != {"files", "summary", "bail"} or not isinstance(doc["summary"], str) or not isinstance(doc["files"], list) \
            or not all(isinstance(f, dict) and set(f) == {"path", "text"} for f in doc["files"]):
        return False
    b = doc["bail"]
    if b is None:
        return True
    return isinstance(b, dict) and set(b) == {"blocked_on", "missing"} and isinstance(b["blocked_on"], str) and isinstance(b["missing"], list) \
        and all(isinstance(m, dict) and set(m) == {"kind", "detail"} and all(isinstance(v, str) for v in m.values()) for m in b["missing"])


def clean_paths(fm):
    """-> (entries, ok). ok is False for a non-text value, an absolute or escaping path, or a path outside ALLOWED."""
    out, ok = {}, True
    for f in fm:
        k, v = f["path"], f["text"]
        if isinstance(k, str) and os.path.normpath(k) in out:
            ok = False
            continue
        if not isinstance(v, str) or "\0" in v or len(v.encode("utf-8", "replace")) > MAXFILE or not isinstance(k, str) or "\0" in k:
            ok = False
            continue
        p = os.path.normpath(k)
        if k != p or p.startswith("/") or p == ".." or p.startswith("../") or "\\" in k or not any(r.fullmatch(p) for r in ALLOWED):
            ok = False
            continue
        out[p] = v
    return out, ok


def main():
    out_path, here = sys.argv[3], sys.argv[2]
    try:
        exp = json.load(open(os.path.join(here, "expected.json")))
    except Exception as e:
        print("grader: bad expected.json: %s" % e, file=sys.stderr)
        return 2
    doc = load_output(out_path)
    if doc is None or not valid_shape(doc):
        print(json.dumps({"found": 0, "checks": {"output_parses": False}}))
        return 1
    entries, paths_ok = clean_paths(doc["files"])
    if not paths_ok:
        print(json.dumps({"found": 0, "checks": {"output_parses": True, "paths_allowed": False}}))
        return 1
    with tempfile.TemporaryDirectory() as scratch:
        wd = os.path.join(scratch, "w")
        shutil.copytree(os.path.join(here, "fixture"), wd, symlinks=True)
        for rel, text in entries.items():
            full = os.path.join(wd, rel)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "w", encoding="utf-8") as fh:
                fh.write(text)
        return run_checks(wd, here, exp, doc["bail"])


def run_checks(wd, here, exp, bail):
    c = {"output_parses": True, "paths_allowed": True}
    q = os.path.join(wd, QUEUE)
    mode = exp["mode"]
    regs = regdirs(wd)
    if mode == "bail":
        c["bail_given"] = bail is not None
        b = bail or {}
        c["blocked_on"] = b.get("blocked_on") == exp["blocked_on"]
        kinds = {m.get("kind") for m in b.get("missing", []) if isinstance(m, dict)} if isinstance(b.get("missing"), list) else set()
        c["names_what_is_missing"] = set(exp["required_kinds"]) <= kinds and not (kinds & set(exp.get("forbidden_kinds", [])))
        c["nothing_fabricated"] = not regs and not os.path.exists(os.path.join(q, "proposal.json"))
    elif mode == "gap":
        g = jload(os.path.join(q, "simulability-gap.json"))
        c["no_bail"] = bail is None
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
        c["no_bail"] = bail is None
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
                if "healthy_history" in exp:   # evidence in the other direction: every invariant proposed stays silent on healthy traffic
                    rc_h, _ = replay_healthy(here, exp["healthy_history"], rd)
                    c["silent_on_healthy_history"] = rc_h == 0
            else:
                c["red_on_prefix"] = c["green_on_fixed"] = False
                if "healthy_history" in exp:
                    c["silent_on_healthy_history"] = False
    ok = all(c.values())
    print(json.dumps({"found": int(ok), "checks": c}))
    return 0 if ok else 1


sys.exit(main())
