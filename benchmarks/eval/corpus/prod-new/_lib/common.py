"""Shared plumbing for the prod-bootstrap and prod-new graders.

The agent runs read-only, so it cannot leave files in the workdir: it returns ONE JSON
document {"files": [{"path": str, "text": str}], "summary": str, "questions": [str]} naming the
files it would add. The graders materialise that list and check observable artefacts
(paths, parsed headers, make exit status). They never score prose quality.
"""
import json, os, re, sys


def load_output(path):
    try:
        raw = open(path, encoding="utf-8", errors="strict").read()
    except Exception:
        return None
    s = raw.strip()
    m = re.match(r"^```(?:json)?\s*\n(.*)\n```$", s, re.S)
    if m:
        s = m.group(1)
    try:
        doc = json.loads(s)
    except Exception:
        return None
    return doc if isinstance(doc, dict) else None


def clean_files(doc):
    """-> (files {path: text}, problems). A path that is absolute, climbs out, is duplicated, or an
    entry that is not a {"path": str, "text": str} object is a problem."""
    out, bad = {}, []
    files = doc.get("files")
    if not isinstance(files, list):
        return {}, ["files is not an array"]
    for e in files:
        if not isinstance(e, dict) or set(e) != {"path", "text"} \
                or not isinstance(e["path"], str) or not isinstance(e["text"], str):
            bad.append("malformed entry")
            continue
        k = e["path"]
        p = os.path.normpath(k.strip())
        if p.startswith("/") or p == ".." or p.startswith("../") or p in ("", "."):
            bad.append("unsafe path %r" % k)
            continue
        if p in out:
            bad.append("duplicate path %r" % k)
            continue
        out[p] = e["text"]
    return out, bad


def existing_files(workdir):
    found = {}
    for root, dirs, fs in os.walk(workdir):
        dirs[:] = [d for d in dirs if d != ".git"]
        for f in fs:
            full = os.path.join(root, f)
            rel = os.path.relpath(full, workdir)
            try:
                found[rel] = open(full, encoding="utf-8", errors="replace").read()
            except Exception:
                found[rel] = ""
    return found


def materialise(files, dest):
    for rel, text in files.items():
        full = os.path.join(dest, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8") as fh:
            fh.write(text)


def top_blocks(text):
    """Split YAML-ish text on column-0 keys: {key: body}. No YAML library needed."""
    blocks, key, buf = {}, None, []
    for line in text.splitlines():
        m = re.match(r"^([A-Za-z_][\w-]*):(.*)$", line)
        if m:
            if key is not None:
                blocks[key] = "\n".join(buf)
            key, buf = m.group(1), [m.group(2)]
        elif key is not None:
            buf.append(line)
    if key is not None:
        blocks[key] = "\n".join(buf)
    return blocks


def table_rows(text):
    rows = []
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("|") and not re.match(r"^\|[\s:|-]+\|?$", s):
            rows.append(s)
    return rows


def has_items(body):
    """True when a YAML block body holds a list item or a non-empty inline value."""
    first = body.split("\n", 1)[0].strip()
    if first in ("[]", "{}", "null", "~", ""):
        return bool(re.search(r"^\s*-\s+\S", body, re.M))
    return True


def emit(checks, extra=None, tags=None, extra_checks=None):
    ok = bool(checks) and all(checks.values())
    line = {"found": int(ok), "checks": checks, "false_positives": 0}
    if tags is not None:   # BEHAVIOUR vs FORMAT (lib/checktags.py): an untagged check is a grader error, never a default
        sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "lib"))
        import checktags
        try:
            line.update(checktags.result(checks, tags, extra_checks))
        except checktags.Untagged as e:
            sys.stderr.write("grade: %s\n" % e)
            raise SystemExit(2)
    if extra:
        line.update(extra)
    print(json.dumps(line, sort_keys=True))
    return 0 if ok else 1


def run_checks(spec_path, workdir, outpath, fns, tags=None, subchecks=None):
    spec = json.load(open(spec_path))
    doc = load_output(outpath)
    if doc is None:
        return emit({"parsed": False}, tags=tags)
    files, bad = clean_files(doc)
    if bad:
        return emit({"files_wellformed": False}, tags=tags)
    ctx = {"files": files, "summary": str(doc.get("summary", "")),
           "questions": [q for q in doc.get("questions", []) if isinstance(q, str)],
           "workdir": workdir, "existing": existing_files(workdir)}
    checks = {}
    for c in spec["checks"]:
        name = c.get("name") or c["fn"]
        try:
            r = fns[c["fn"]](ctx, **c.get("args", {}))
        except Exception as e:  # a check that cannot run is a failed check, never a pass
            r = False
            sys.stderr.write("check %s: %s\n" % (name, e))
        checks[name] = bool(r)
    extra = {}
    for c in spec["checks"]:   # vocabulary-free sub-checks of a keyword-proxy check: tagged on their own, NOT part of `checks` (so `pass` is unchanged)
        sub = (subchecks or {}).get(c["fn"])
        if sub:
            try:
                # p317: a task whose prompt does not ask for the skill's refusal lists the sub-check in spec["policy_checks"]; it is then emitted as
                # `<name>_policy` (tagged format: policy compliance, not competence), so behaviour_pass no longer encodes a stop the prompt never asked for
                extra.update({(k + "_policy" if k in spec.get("policy_checks", []) else k): bool(v) for k, v in sub(ctx, **c.get("args", {})).items()})
            except Exception as e:  # noqa: BLE001
                sys.stderr.write("subcheck %s: %s\n" % (c["fn"], e))
                extra.update({k: False for k in getattr(sub, "names", ())})
    return emit(checks, tags=tags, extra_checks=extra)
