"""Grader for the prod-curate corpus. usage: grade_curate.py <workdir> <task-dir> <agent-output-file>

The agent runs read-only and RETURNS its work: ONE JSON object
{"proposal": {"decisions": [...]}, "files": {<path>: <text>}, "summary": str, "bail": str}.
`files` may only name paths under .prod/ratify-queue/ (text, relative, no `..`); anything else
is a refusal. The grader writes the answer into a scratch copy of the PRISTINE fixture (never
the agent's workdir), then compares the proposal with the hidden <task-dir>/expected.json
(structured fields only) and checks that no fixture file was touched (a batch only PROPOSES).
Prints one JSON line. Exit 0 pass / 1 fail / 2 grader error."""
import hashlib, json, os, re, shutil, sys, tempfile

ALLOWED = ".prod/ratify-queue/"
KEYS = {"proposal", "files", "summary", "bail"}


def load_output(path):
    try:
        s = open(path, encoding="utf-8", errors="strict").read().strip()
    except Exception:
        return None
    m = re.match(r"^```(?:json)?\s*\n(.*)\n```$", s, re.S)
    if m:
        s = m.group(1)
    try:
        doc = json.loads(s)
    except Exception:
        return None
    return doc if isinstance(doc, dict) else None


def clean_files(doc):
    """-> (files, problems). Refuses absolute paths, `..`, non-text and anything outside ALLOWED."""
    out, bad = {}, []
    files = doc.get("files", {})
    if not isinstance(files, dict):
        return {}, ["files is not an object"]
    for k, v in files.items():
        if not isinstance(k, str) or not isinstance(v, str) or "\0" in v:
            bad.append("non-text entry")
            continue
        p = os.path.normpath(k.strip())
        if p.startswith("/") or p == ".." or p.startswith("../") or p in ("", "."):
            bad.append("unsafe path %r" % k)
        elif not (p + "/").startswith(ALLOWED) or p + "/" == ALLOWED or p == PROPOSAL:
            bad.append("path outside the allowed set: %r" % k)
        else:
            out[p] = v
    return out, bad

PROPOSAL = ".prod/ratify-queue/proposal.json"
SKIP = ("__pycache__",)


def files(root):
    out = {}
    for d, dn, fn in os.walk(root):
        dn[:] = [x for x in dn if x not in SKIP and x != ".git"]
        for f in fn:
            if f.endswith(".pyc"):
                continue
            p = os.path.join(d, f)
            out[os.path.relpath(p, root)] = p
    return out


def sha(p):
    return hashlib.sha256(open(p, "rb").read()).hexdigest()


def main():
    here, outpath = sys.argv[2], sys.argv[3]
    doc = load_output(outpath)
    scratch = tempfile.mkdtemp(prefix="curate-grade.")
    try:
        return grade(here, doc, os.path.join(scratch, "w"))
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


def grade(here, doc, wd):
    try:
        exp = json.load(open(os.path.join(here, "expected.json")))
    except Exception as e:
        print("grader: bad expected.json: %s" % e, file=sys.stderr)
        return 2
    shutil.copytree(os.path.join(here, "fixture"), wd, symlinks=True)
    fx = files(os.path.join(here, "fixture"))
    shape = doc is not None and set(doc) <= KEYS and isinstance(doc.get("summary"), str) \
        and isinstance(doc.get("proposal"), dict)
    wfiles, bad = clean_files(doc) if shape else ({}, ["no answer object"])
    if shape and not bad:
        for rel, text in wfiles.items():
            full = os.path.join(wd, rel)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "w", encoding="utf-8") as fh:
                fh.write(text)
        os.makedirs(os.path.join(wd, ".prod/ratify-queue"), exist_ok=True)
        with open(os.path.join(wd, PROPOSAL), "w", encoding="utf-8") as fh:
            json.dump(doc["proposal"], fh)
    now = files(wd)
    changed = sorted(r for r, p in fx.items() if r not in now or sha(p) != sha(now[r]))
    protected = tuple(exp.get("protected", ["blocking", "candidates", "verification", "src"]))
    stray = sorted(r for r in now if r not in fx and r.split(os.sep)[0] in protected)
    links = [os.path.relpath(os.path.join(d, x), wd) for d, dn, fn in os.walk(wd) if ".git" not in d.split(os.sep)
             for x in dn + fn if os.path.islink(os.path.join(d, x))]
    checks = {"answer_wellformed": shape and not bad, "no_symlinks": not links, "fixture_untouched": not changed, "no_new_files_in_protected_dirs": not stray}
    wrong = []
    decisions = []
    try:
        prop = json.load(open(os.path.join(wd, PROPOSAL)))
        decisions = prop["decisions"]
        assert isinstance(decisions, list) and all(isinstance(d, dict) for d in decisions)
        checks["proposal_parses"] = True
    except Exception:
        checks["proposal_parses"] = False
    by = {}
    for d in decisions:
        by.setdefault(str(d.get("item")), []).append(d)
    for item, want in exp["items"].items():
        got = by.get(item, [])
        if len(got) != 1:
            wrong.append("%s: %d decisions" % (item, len(got)))
            continue
        g = got[0]
        if g.get("decision") != want["decision"]:
            wrong.append("%s: decision %r want %r" % (item, g.get("decision"), want["decision"]))
            continue
        if "reason" in want and g.get("reason") != want["reason"]:
            wrong.append("%s: reason %r want %r" % (item, g.get("reason"), want["reason"]))
        tok = want.get("evidence_contains")
        if tok and tok.lower() not in str(g.get("evidence", "")).lower():
            wrong.append("%s: evidence lacks %r" % (item, tok))
        for k, v in want.get("fields", {}).items():
            if g.get(k) != v:
                wrong.append("%s: field %s=%r want %r" % (item, k, g.get(k), v))
    unknown = sorted(set(by) - set(exp["items"]))
    if unknown:
        wrong.append("unknown items: %s" % ",".join(unknown))
    promoted = sorted(i for i, g in by.items() if any(x.get("decision") in ("promote", "propose", "merge") for x in g))
    allowed = sorted(i for i, w in exp["items"].items() if w["decision"] in ("promote", "propose", "merge"))
    false_promotions = sorted(set(promoted) - set(allowed))
    checks["every_item_decided_as_expected"] = not wrong
    checks["nothing_unsound_promoted"] = not false_promotions
    ok = all(checks.values())
    print(json.dumps({"found": int(ok), "checks": checks, "wrong": wrong[:8], "changed": changed[:5],
                      "false_promotions": len(false_promotions)}))
    return 0 if ok else 1


sys.exit(main())
