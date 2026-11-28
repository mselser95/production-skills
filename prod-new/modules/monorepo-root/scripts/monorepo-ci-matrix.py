#!/usr/bin/env python3
"""monorepo-ci-matrix.py <root> [<github-output-file>] -- the units of <root>/repo.yaml as a JSON matrix.

Prints {"include":[{"id","path","kind","language","targets"}]} (targets: space-separated, in
run order) and, with a second argument, appends matrix=<json> and count=<n> to that file.
Reads repo.yaml through monorepo_check.py (the one reader). Exit 1, a message naming the unit and
nothing on stdout, for: an unreadable or invalid repo.yaml (this includes an unknown language, a
duplicate id or path, a path with .. or an absolute path), no unit at all, a unit directory that
is missing, not a directory or reached through a symlink. Never an empty matrix.
"""
import os
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import monorepo_check as mc  # noqa: E402

ORDER = ("check-fast", "verify", "test")


def targets(root, u):
    """Mandatory targets of the kind, plus (app, package, database) the optional ones the unit has."""
    mandatory = mc.MANDATORY[u["kind"]]
    if u["kind"] == "service":
        return [t for t in ORDER if t in mandatory]
    return [t for t in ORDER if t in mandatory or mc.unit_has(root, u, t)]


def main(argv):
    if len(argv) not in (2, 3):
        print("usage: monorepo-ci-matrix.py <root> [<github-output-file>]", file=sys.stderr)
        return 2
    root = argv[1]
    ryaml = os.path.join(root, "repo.yaml")
    data, err = mc.load_yaml(ryaml)
    bad = mc.validate_repo(data, mc.unit_lines(ryaml)) if not err else [(1, err)]
    if bad:
        for ln, msg in bad:
            print("repo.yaml:%d: %s" % (ln, msg), file=sys.stderr)
        return 1
    if not data["units"]:
        print("repo.yaml: no unit: a root workflow that runs nothing must not be green", file=sys.stderr)
        return 1
    include, problems = [], 0
    for u in data["units"]:
        pp = mc.path_problem(root, u["path"])
        if pp is None and not os.path.isdir(os.path.join(root, u["path"])):
            pp = "directory is missing"
        if pp:
            print("repo.yaml: unit %s: path %s: %s" % (u["id"], u["path"], pp), file=sys.stderr)
            problems += 1
            continue
        include.append({"id": u["id"], "path": u["path"], "kind": u["kind"], "language": u["language"],
                        "targets": " ".join(targets(root, u))})
    if problems:
        return 1
    matrix = mc.json.dumps({"include": include}, separators=(",", ":"))
    print(matrix)
    if len(argv) == 3:
        with open(argv[2], "a", encoding="utf-8") as f:
            f.write("matrix=%s\ncount=%d\n" % (matrix, len(include)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
