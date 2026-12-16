#!/usr/bin/env python3
"""validate-findings.py -- check a review-findings JSON file against _shared/formats/review-findings.schema.json
and, with --repo DIR, check every evidence citation against the tree it names.

usage: python3 -I scripts/validate-findings.py FINDINGS.json [--repo DIR] [--schema FILE]
exit 0 = valid, 1 = violations (one line each on stdout), 2 = usage / unreadable input.

Dependency-free (stdlib only). Repo checks, per evidence record:
  - path is relative, has no NUL, and its REAL path (symlinks resolved) is a regular file inside the real DIR;
  - line is within the file (1-based);
  - quote (whitespace-collapsed, case-folded) is at least MIN_QUOTE characters (a shorter one must be the whole cited line),
    and occurs on that line or within +-2 lines of it, on token boundaries (no match inside a longer word).
Limits: input size, JSON depth, findings count, cited file size (see constants).
provenance: candidate  ttl: 2027-06-30  pinning: false
"""
import hashlib
import json
import os
import re
import sys

MAX_INPUT_BYTES = 1 << 20
MAX_DEPTH = 8
MAX_CITED_BYTES = 8 << 20
WINDOW = 2
MIN_QUOTE = 8
WORD = r"[A-Za-z0-9_]"
HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_SCHEMA = os.path.join(HERE, "..", "_shared", "formats", "review-findings.schema.json")


def norm(s):
    return re.sub(r"\s+", " ", s.strip()).lower()


def norm_path(p):
    p = p.strip().replace("\\", "/")
    while p.startswith("./"):
        p = p[2:]
    return p


def fingerprint(file, rule, symbol):
    key = "|".join([norm_path(file).lower(), norm(rule), norm(symbol)])
    return hashlib.sha256(key.encode("utf-8")).hexdigest()[:16]


def depth(v, d=1):
    if isinstance(v, dict):
        return max([depth(x, d + 1) for x in v.values()] + [d])
    if isinstance(v, list):
        return max([depth(x, d + 1) for x in v] + [d])
    return d


def jtype(v):
    if isinstance(v, bool):
        return "boolean"
    if isinstance(v, int):
        return "integer"
    if isinstance(v, float):
        return "number"
    if isinstance(v, str):
        return "string"
    if isinstance(v, list):
        return "array"
    if isinstance(v, dict):
        return "object"
    return "null"


def check(schema, v, root, at, out):
    """Interpret the schema keywords this repo uses; append one message per violation to out."""
    if "$ref" in schema:
        node = root
        for part in schema["$ref"].lstrip("#/").split("/"):
            node = node[part]
        return check(node, v, root, at, out)
    t = schema.get("type")
    if t and jtype(v) != t and not (t == "number" and jtype(v) == "integer"):
        out.append("%s: expected %s, got %s" % (at, t, jtype(v)))
        return
    if "const" in schema and v != schema["const"]:
        out.append("%s: must be %r" % (at, schema["const"]))
    if "enum" in schema and v not in schema["enum"]:
        out.append("%s: %r not one of %s" % (at, v, schema["enum"]))
    if isinstance(v, str):
        if len(v) < schema.get("minLength", 0):
            out.append("%s: shorter than %d" % (at, schema["minLength"]))
        if len(v) > schema.get("maxLength", 1 << 30):
            out.append("%s: longer than %d" % (at, schema["maxLength"]))
        if "pattern" in schema and not re.search(schema["pattern"], v):
            out.append("%s: does not match %s" % (at, schema["pattern"]))
    if jtype(v) in ("integer", "number") and v < schema.get("minimum", v):
        out.append("%s: below minimum %s" % (at, schema["minimum"]))
    if isinstance(v, list):
        if len(v) < schema.get("minItems", 0):
            out.append("%s: needs at least %d item(s)" % (at, schema["minItems"]))
        if len(v) > schema.get("maxItems", 1 << 30):
            out.append("%s: more than %d items" % (at, schema["maxItems"]))
        if "items" in schema:
            for i, x in enumerate(v):
                check(schema["items"], x, root, "%s[%d]" % (at, i), out)
    if isinstance(v, dict):
        props = schema.get("properties", {})
        for k in schema.get("required", []):
            if k not in v:
                out.append("%s: missing required field %r" % (at, k))
        if schema.get("additionalProperties") is False:
            for k in v:
                if k not in props:
                    out.append("%s: unknown field %r" % (at, k))
        for k, sub in props.items():
            if k in v:
                check(sub, v[k], root, "%s.%s" % (at, k), out)
    for br in schema.get("allOf", []):
        probe = []
        check(br["if"], v, root, at, probe)
        if not probe:
            check(br["then"], v, root, at, out)


def resolve_inside(repo_real, rel):
    """Return (real_path, error). The real path must be a regular file inside repo_real."""
    if "\0" in rel or os.path.isabs(rel) or re.match(r"^[A-Za-z]:", rel):
        return None, "path must be relative and free of NUL"
    real = os.path.realpath(os.path.join(repo_real, rel))
    if real != repo_real and not real.startswith(repo_real + os.sep):
        return None, "path resolves outside the repo (%s)" % rel
    if not os.path.isfile(real):
        return None, "not a regular file in the repo (%s)" % rel
    return real, None


def check_evidence(repo_real, fid, i, ev, out, cache):
    at = "%s.evidence[%d]" % (fid, i)
    real, err = resolve_inside(repo_real, ev["path"])
    if err:
        out.append("%s: %s" % (at, err))
        return
    if real not in cache:
        if os.path.getsize(real) > MAX_CITED_BYTES:
            cache[real] = None
        else:
            with open(real, "rb") as fh:
                cache[real] = fh.read().decode("utf-8", "replace").splitlines()
    lines = cache[real]
    if lines is None:
        out.append("%s: cited file larger than %d bytes" % (at, MAX_CITED_BYTES))
        return
    nlines = len(lines)
    line = ev["line"]
    if line > nlines:  # MUT:line-range
        out.append("%s: line %d is past the end of %s (%d lines)" % (at, line, ev["path"], nlines))
        return
    lo, hi = min(max(1, line - WINDOW), nlines), min(nlines, line + WINDOW)
    want = norm(ev["quote"])
    if not want:  # MUT:quote-empty
        out.append("%s: quote is empty after whitespace normalisation" % at)
        return
    if len(want) < MIN_QUOTE and want != (norm(lines[line - 1]) if line <= nlines else ""):  # MUT:quote-min
        out.append("%s: quote shorter than %d characters must be the whole cited line %s:%d" % (at, MIN_QUOTE, ev["path"], line))
        return
    pat = ("(?<!%s)" % WORD if re.match(WORD, want[:1]) else "") + re.escape(want) + ("(?!%s)" % WORD if re.match(WORD, want[-1:]) else "")
    if not any(re.search(pat, norm(lines[n - 1])) for n in range(lo, hi + 1)):  # MUT:token-boundary
        out.append("%s: quote not found on token boundaries within %d lines of %s:%d" % (at, WINDOW, ev["path"], line))


def main(argv):
    args, repo, schema_path = [], None, DEFAULT_SCHEMA
    it = iter(argv)
    for a in it:
        if a == "--repo":
            repo = next(it, None)
        elif a == "--schema":
            schema_path = next(it, None)
        elif a.startswith("-"):
            args = []
            break
        else:
            args.append(a)
    if len(args) != 1 or (repo is None and "--repo" in argv) or schema_path is None:
        print("usage: validate-findings.py FINDINGS.json [--repo DIR] [--schema FILE]", file=sys.stderr)
        return 2
    try:
        if os.path.getsize(args[0]) > MAX_INPUT_BYTES:
            print("input larger than %d bytes" % MAX_INPUT_BYTES)
            return 1
        with open(args[0], "rb") as fh:
            data = json.loads(fh.read().decode("utf-8"))
        with open(schema_path, "rb") as fh:
            schema = json.loads(fh.read().decode("utf-8"))
    except RecursionError:
        print("JSON nested deeper than the interpreter allows (limit %d)" % MAX_DEPTH)
        return 1
    except (OSError, ValueError) as e:
        print("cannot read input: %s" % e, file=sys.stderr)
        return 2
    out = []
    if depth(data) > MAX_DEPTH:
        print("JSON nested deeper than %d" % MAX_DEPTH)
        return 1
    check(schema, data, schema, "$", out)
    findings = data.get("findings") if isinstance(data, dict) else None
    if isinstance(findings, list):
        seen_id, seen_fp = {}, {}
        repo_real = os.path.realpath(repo) if repo else None
        if repo_real and not os.path.isdir(repo_real):
            print("--repo is not a directory: %s" % repo, file=sys.stderr)
            return 2
        cache = {}
        for f in findings:
            if not isinstance(f, dict) or not isinstance(f.get("id"), str):
                continue
            fid = f["id"]
            if fid in seen_id:
                out.append("%s: duplicate id" % fid)
            seen_id[fid] = 1
            if all(isinstance(f.get(k), str) for k in ("file", "rule", "symbol", "fingerprint")):
                want = fingerprint(f["file"], f["rule"], f["symbol"])
                if f["fingerprint"] != want:
                    out.append("%s: fingerprint %s is not sha256(file|rule|symbol)[:16] = %s" % (fid, f["fingerprint"], want))
                if f["fingerprint"] in seen_fp:
                    out.append("%s: same fingerprint as %s (one root cause, one record)" % (fid, seen_fp[f["fingerprint"]]))
                seen_fp[f["fingerprint"]] = fid
            if repo_real and isinstance(f.get("evidence"), list):
                for i, ev in enumerate(f["evidence"]):
                    if isinstance(ev, dict) and isinstance(ev.get("path"), str) and isinstance(ev.get("line"), int) \
                            and not isinstance(ev["line"], bool) and ev["line"] >= 1 and isinstance(ev.get("quote"), str):
                        check_evidence(repo_real, fid, i, ev, out, cache)
    for m in out:
        print(m)
    return 1 if out else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
