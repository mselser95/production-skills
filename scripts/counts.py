#!/usr/bin/env python3
"""counts.py -- the numbers the README quotes, computed from the tree, never typed by hand.

Usage: python3 -I -B scripts/counts.py (--check | --write) [--root DIR] [--readme FILE] [--json FILE]

  --check   exit 0 when the README regions and the JSON both match the tree; exit 1 and name every
            stale region (and a stale JSON) otherwise. Writes nothing.
  --write   rewrite every region of the README and the JSON file from the tree.
  --root    the repo root (default: the root this script lives in).
  --readme  the file whose regions are checked (default: <root>/README.md).
  --json    the generated file (default: <root>/docs/counts.json).

A region in the README looks like  <!-- counts:modules -->39<!-- /counts -->  and holds exactly the
value of that key. A region whose key is not computed here is an error (exit 1), so a typo cannot pass.
A README with no region at all fails too: a check over nothing attests nothing.
RESIDUAL: the check-then-write race is open to a concurrent same-uid process only (docs/adr/0007-safe-file-writes.md, proposed).
Exit 2: usage, or a file that cannot be read. Standard library only.
"""
import glob
import json
import os
import re
import sys
import tempfile

REGION = re.compile(r"<!-- counts:([A-Za-z0-9_.-]+) -->(.*?)<!-- /counts -->", re.S)


def files(root, pattern):
    return sorted(p for p in glob.glob(os.path.join(root, pattern), recursive=True) if os.path.isfile(p))


def read(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def section(text, heading):
    """The lines under `## <heading...>` up to the next `## `."""
    out, on = [], False
    for line in text.splitlines():
        if line.startswith("## "):
            on = line.startswith("## " + heading)
            continue
        if on:
            out.append(line)
    return out


def compute(root):
    c = {}
    c["skills"] = len(files(root, "prod-*/SKILL.md"))
    c["agents"] = len(files(root, "agents/*.md"))

    kinds = {}
    for p in files(root, "prod-new/modules/*/module.json"):
        kind = json.loads(read(p)).get("unit_kind") or "none"
        kinds[kind] = kinds.get(kind, 0) + 1
    c["modules"] = sum(kinds.values())
    for k in sorted(kinds):
        c["modules." + k] = kinds[k]

    sh = files(root, "_shared/probes/*.sh")
    c["probes"] = len([p for p in sh if not p.endswith("-selftest.sh")])
    suites = set()
    for pat in ("_shared/probes/*-selftest.sh", "_shared/probes/tests/*-selftest.sh",
                "scripts/tests/*-selftest.sh", "prod-new/modules/*/scripts/tests/*-selftest.sh"):
        suites.update(files(root, pat))
    c["selftests"] = len(suites)

    rec = read(os.path.join(root, "scripts", "evidence-record.sh"))
    gates = re.search(r"^GATES=\(\n(.*?)^\)", rec, re.S | re.M)
    c["gates"] = len(re.findall(r'^\s*"[a-z0-9-]+\|', gates.group(1), re.M)) if gates else 0

    c["skill_optimizer_dirs"] = len([d for d in glob.glob(os.path.join(root, "prod-*", ".skill-optimizer")) if os.path.isdir(d)])
    c["skills_without_optimizer"] = c["skills"] - c["skill_optimizer_dirs"]
    wv = os.path.join(root, "registries", "waivers.yaml")
    c["skill_weight_waivers"] = len(re.findall(r"^\s*obligation:\s*skill-weight\s*$", read(wv), re.M)) if os.path.isfile(wv) else 0

    c["workflows"] = len(files(root, ".github/workflows/*.y*ml"))
    pr = os.path.join(root, ".github", "workflows", "pr.yaml")
    if os.path.isfile(pr):
        m = re.search(r"^jobs:\s*\n((?:[ \t].*\n|\n|#.*\n)*)", read(pr), re.M)
        c["ci_jobs"] = len(re.findall(r"^  [A-Za-z0-9_-]+:\s*$", m.group(1), re.M)) if m else 0
    else:
        c["ci_jobs"] = 0

    hooks = files(root, "_shared/hooks/*.sh")
    c["hooks"] = len([p for p in hooks if not p.endswith("-selftest.sh")])
    c["formats"] = len(files(root, "_shared/formats/*.md"))

    idx = os.path.join(root, "demos", "INDEX.md")
    c["demos"] = len(re.findall(r"^\| \d+ \| \[", read(idx), re.M)) if os.path.isfile(idx) else 0

    rd = os.path.join(root, "_shared", "review-depth.md")
    c["review_areas"] = len([ln for ln in section(read(rd), "Review areas") if re.match(r"^\d+\. \*\*", ln)]) if os.path.isfile(rd) else 0
    cl = os.path.join(root, "_shared", "chaos-load-framework.md")
    c["chaos_steps"] = len([ln for ln in section(read(cl), "The procedure") if re.match(r"^### \d+\. ", ln)]) if os.path.isfile(cl) else 0
    return c


def safe_write(path, data, root):
    """Write data to path atomically (temp in the same directory + os.replace), keeping the file mode.
    Refuses (OSError) when path or any directory above it inside root is a symlink, when the real parent
    directory is outside the real root, or when path is a directory (CWE-59).
    RESIDUAL: check-then-write is not atomic; only a concurrent same-uid process can win that race
    (docs/adr/0007-safe-file-writes.md, proposed)."""
    path = os.path.abspath(path)
    root = os.path.abspath(root)
    rel = os.path.relpath(path, root)
    cur = root
    parts = rel.split(os.sep)
    for part in parts:
        cur = os.path.join(cur, part)
        if os.path.islink(cur):
            raise OSError("refusing to write: %s is a symlink (CWE-59)" % os.path.relpath(cur, root))
    if os.path.islink(path):
        raise OSError("refusing to write: %s is a symlink (CWE-59)" % path)
    real_root = os.path.realpath(root)
    real_parent = os.path.realpath(os.path.dirname(path))
    if real_parent != real_root and not real_parent.startswith(real_root + os.sep):
        raise OSError("refusing to write: %s is outside the root (CWE-59)" % path)
    if os.path.isdir(path):
        raise OSError("refusing to write: %s is a directory" % path)
    d = os.path.dirname(path)
    os.makedirs(d, exist_ok=True)
    try:
        mode = os.stat(path).st_mode & 0o7777
    except FileNotFoundError:
        mode = 0o644
    fd, tmp = tempfile.mkstemp(dir=d, prefix=os.path.basename(path) + ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(data)
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def render_json(c):
    return json.dumps(c, indent=2, sort_keys=True) + "\n"


def main(argv):
    mode, root, readme, jpath = None, None, None, None
    args = list(argv)
    while args:
        a = args.pop(0)
        if a in ("--check", "--write") and mode is None:
            mode = a
        elif a in ("--root", "--readme", "--json") and args:
            v = args.pop(0)
            if a == "--root":
                root = v
            elif a == "--readme":
                readme = v
            else:
                jpath = v
        else:
            print(__doc__.split("\n\n")[0], file=sys.stderr)
            return 2
    if mode is None:
        print(__doc__.split("\n\n")[0], file=sys.stderr)
        return 2
    root = os.path.abspath(root or os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    readme = readme or os.path.join(root, "README.md")
    jpath = jpath or os.path.join(root, "docs", "counts.json")
    try:
        counts = compute(root)
        text = read(readme)
    except (OSError, ValueError) as e:
        print("counts: cannot read the tree: %s" % e, file=sys.stderr)
        return 2

    regions = list(REGION.finditer(text))
    problems = []
    if not regions:
        problems.append("%s has no counts region: nothing to check" % os.path.basename(readme))
    for m in regions:
        key, have = m.group(1), m.group(2)
        if key not in counts:
            problems.append("region '%s' is not a computed count" % key)
        elif have != str(counts[key]):
            problems.append("region '%s' says %r, the tree says %d" % (key, have, counts[key]))
    want_json = render_json(counts)
    try:
        have_json = read(jpath)
    except OSError:
        have_json = None
    if have_json != want_json:
        problems.append("%s is stale or missing" % os.path.relpath(jpath, root))

    if mode == "--check":
        for p in problems:
            print("counts: STALE " + p)
        if problems:
            print("counts: FAIL %d stale item(s); run: python3 -I -B scripts/counts.py --write" % len(problems))
            return 1
        print("counts: ok -- %d region(s), %d count(s)" % (len(regions), len(counts)))
        return 0

    unknown = [p for p in problems if p.endswith("is not a computed count")]
    if unknown or not regions:
        for p in unknown or problems[:1]:
            print("counts: " + p, file=sys.stderr)
        return 1
    new = REGION.sub(lambda m: "<!-- counts:%s -->%d<!-- /counts -->" % (m.group(1), counts[m.group(1)]), text)
    try:
        if new != text:
            safe_write(readme, new, root)
        safe_write(jpath, want_json, root)
    except OSError as e:
        print("counts: cannot write: %s" % e, file=sys.stderr)
        return 2
    print("counts: wrote %d region(s) and %s" % (len(regions), os.path.relpath(jpath, root)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
