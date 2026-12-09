#!/usr/bin/env python3
"""monorepo-ci-matrix.py <root> [<github-output-file>] -- the units of <root>/repo.yaml as a JSON matrix.

Prints {"include":[{"id","path","kind","language","targets"}]} (targets: space-separated, in
run order) and, with a second argument, appends matrix=<json> to that file.
Reads repo.yaml through monorepo_check.py (the one reader) and asks it, for EVERY kind, whether a
unit has a target: the same make_target_state / unit_has the root `make` runner asks (nothing is
re-implemented here). Exit 1, a message naming the unit and nothing on stdout, for: an unreadable
or invalid repo.yaml (this includes an unknown language, a duplicate id or path, a path with .. or
an absolute path), no unit at all, a unit directory that is missing, not a directory or reached
through a symlink, a unit whose Makefile answers for any target name (catch-all) or cannot be
asked (unparsable, timed out), and a unit without a mandatory target of its kind. A unit that
lacks an OPTIONAL target is a visible skip (a `notice:` line on stderr), never a failure.
A service runs its mandatory targets only (check-fast, verify; `test` is part of verify and the
unit's own CI does not run it separately), and when `verify` is there and the language's template
`verify` has `check-fast` among its prerequisites (VERIFY_RUNS_CHECK_FAST; the selftest pins that
against each language's Makefile) only `verify` is emitted: the template's CI runs it once, not twice.
`check-fast` must still exist (a missing one is a failure). A `swift` or `dart` app (no package.json) is driven like a service: `make check-fast` then `make test` in its directory (mc.make_driven). An app or package runs its type check then its tests, both mandatory, each once: its `targets` are the
package.json script names behind check-fast and test (`typecheck test`; `verify` is those two, so it is not emitted); a database runs every one of ORDER the unit has.
With a second argument it appends FOUR lines: matrix=<json> (the line above, byte for byte what it was before the browser
tier existed), e2e=<json>, has_e2e=true|false and e2e_legs=<N>. e2e is {"include":[{"id","path","image","prepare","shard","label"}]}
for the units that have a browser tier (a TS app with an `e2e` script; monorepo_check.e2e_tier), ONE entry per (unit, shard) in
repo.yaml order then e2e/shards line order, or ONE entry with shard "" for a unit with no e2e/shards file; `label` is the id, or
`<id>/<shard>`: the leg's name is `e2e <label>` (the guard in `required` compares these names with the names of the successful jobs). `prepare` is true when the unit
declares `e2e:prepare`; `image` is the content of the unit's e2e/runner-image, validated by monorepo_check.image_problem (the
one anchored allow-list) before it is written: a missing, unpinned or malformed one is exit 1 naming the unit, and so is a
malformed e2e/shards (monorepo_check.read_shards, the one strict reader). e2e_legs is the number of entries. has_e2e is `false`
(and e2e {"include":[]}, e2e_legs 0) when no unit has a tier: the workflow skips the e2e job on it, an empty matrix being an
error there.
"""
import os
import shutil
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import monorepo_check as mc  # noqa: E402

ORDER = ("check-fast", "verify", "test")
# Database languages whose `test` target is the MANUAL LIVE LANE (it needs an opt-in variable or a person's licence acceptance, and pulls a vendor image
# under the vendor's terms; registration-parity pins this list to the live scripts that carry such a gate: `[ "${ACCEPT_EULA:-}" = Y ] ||` or `[ "${<NAME>_LIVE:-}" = 1 ] ||`): the leg never
# runs it, so `check-fast` / `verify` (the static check, the alert-rule tests) are all CI asks of such a unit.
LIVE_LANE_LANGUAGES = ("sqlserver", "oracle")
# Languages whose gates all run in the unit's own gate image through the unit's Makefile: the leg asks THESE targets, in this order, IN PLACE OF the
# mandatory `check-fast` / `verify` (host cargo for rust). `make gates` is a superset of what the host `verify` runs (fmt, clippy, the whole test suite
# are in it, judged by their summary lines, plus the unit's static rules and the dependency audit) and `verify` is `check-fast` alone, so asking both
# would run the same tests twice. The mandatory targets must still exist (a unit without them is refused, as for every service).
IMAGE_GATE_TARGETS = {"rust": ("image", "fetch", "gates")}
# Languages whose unit Makefile has `verify: check-fast ...` (pinned against the real Makefiles by monorepo-root-ci-selftest.sh, section 3d,
# and the three service templates in section 2). Left out ON PURPOSE: nats and rabbitmq (their verify scripts do not run check-fast, so both run).
VERIFY_RUNS_CHECK_FAST = ("go", "rust", "python", "node", "dotnet", "php", "ruby", "java", "kotlin", "elixir", "scala", "cpp", "mongodb", "mysql", "sqlite", "clickhouse", "opensearch", "cassandra", "sqlserver", "dynamodb", "redis", "memcached", "kafka", "pulsar", "sqs", "swift", "dart", "oracle", "ansible", "kubernetes", "terraform")


def state(root, u, target):
    """The checker's own verdict: 'present' | 'idle' | 'norule' | 'catch-all' | 'error' (+ why)."""
    p = os.path.join(root, u["path"])
    if mc.make_driven(u):
        st = mc.make_target_state(p, target)
        return st, (mc.unit_why(p) or "") if st == "error" else ""
    return ("present" if mc.unit_has(root, u, target) else "norule"), ""


def targets(root, u, errors):
    """The unit's targets in run order; appends to errors a message for every unit-level failure."""
    mandatory = mc.MANDATORY[u["kind"]]
    # a service asks its mandatory targets; a TS unit asks check-fast (the type check) and test and NOT verify (verify
    # is those two, derived: emitting it as well would run both twice); a database asks every target of ORDER
    asked = ([t for t in ORDER if t in mandatory] if mc.make_driven(u) and mc.MANDATORY[u["kind"]] else
             [t for t in ORDER if t != "verify"] if mc.ts_unit(u) else list(ORDER))
    gated = IMAGE_GATE_TARGETS.get(u["language"]) if u["kind"] == "service" else None
    if gated:
        asked = list(mandatory) + list(gated)
        mandatory = tuple(mandatory) + tuple(gated)   # a missing gate target is refused like a missing mandatory one
    out = []
    for t in asked:
        if t == "test" and u["language"] in LIVE_LANE_LANGUAGES:
            continue  # the manual live lane: never asked of the unit, so never run and never a notice
        st, why = state(root, u, t)
        if st == "present":
            out.append(t)
        elif st in ("catch-all", "error"):
            errors.append("unit %s: path %s: target %s cannot be decided (%s%s)" % (
                u["id"], u["path"], t, "Makefile answers for any target name" if st == "catch-all" else "make could not be asked",
                ": " + why if why else ""))
            return out
        elif t in mandatory:
            errors.append("unit %s: path %s: mandatory target %s is missing (%s)" % (u["id"], u["path"], t, st))
        else:
            print("notice: unit %s: no target %s, skipped" % (u["id"], t), file=sys.stderr)
    if gated:
        out = [t for t in out if t in gated]   # the host check-fast / verify are not asked: `gates` covers them
    if mc.ts_unit(u):
        # the entries a TS leg runs are the package.json SCRIPT names behind the targets (monorepo_check.ts_steps, the one
        # table): `typecheck` then `test`, so the workflow's `pnpm run <entry>` needs no mapping of its own
        out = [sc for t in out for sc in mc.ts_steps(t)]
    if mc.make_driven(u) and u["language"] in VERIFY_RUNS_CHECK_FAST and "verify" in out:
        out = [t for t in out if t != "check-fast"]
    return out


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
    if shutil.which("make") is None:
        print("monorepo-ci-matrix: make is not installed; cannot decide which targets the units have", file=sys.stderr)
        return 1
    mc.install_signal_handlers()
    include, e2e, problems = [], [], 0
    for u in data["units"]:
        pp = mc.path_problem(root, u["path"])
        if pp is None and not os.path.isdir(os.path.join(root, u["path"])):
            pp = "directory is missing"
        if pp:
            print("repo.yaml: unit %s: path %s: %s" % (u["id"], u["path"], pp), file=sys.stderr)
            problems += 1
            continue
        errors = []
        ts = targets(root, u, errors)
        for e in errors:
            print("repo.yaml: " + e, file=sys.stderr)
        problems += len(errors)
        include.append({"id": u["id"], "path": u["path"], "kind": u["kind"], "language": u["language"],
                        "targets": " ".join(ts)})
        tier, prep = mc.e2e_tier(root, u)
        if tier:
            image, why = mc.read_runner_image(os.path.join(root, u["path"]))
            if why:
                print("repo.yaml: unit %s: path %s: %s %s" % (u["id"], u["path"], mc.E2E_IMAGE_FILE, why), file=sys.stderr)
                problems += 1
                continue
            shards, bad = mc.read_shards(os.path.join(root, u["path"]))
            if bad:
                print("repo.yaml: unit %s: path %s: %s line %d %s" % (u["id"], u["path"], mc.E2E_SHARDS_FILE, bad[0], bad[1]),
                      file=sys.stderr)
                problems += 1
                continue
            for sh in shards or [""]:
                e2e.append({"id": u["id"], "path": u["path"], "image": image, "prepare": prep, "shard": sh,
                            "label": "%s/%s" % (u["id"], sh) if sh else u["id"]})
    if problems:
        return 1
    matrix = mc.json.dumps({"include": include}, separators=(",", ":"))
    print(matrix)
    if len(argv) == 3:
        with open(argv[2], "a", encoding="utf-8") as f:
            f.write("matrix=%s\n" % matrix)
            f.write("e2e=%s\n" % mc.json.dumps({"include": e2e}, separators=(",", ":")))
            f.write("has_e2e=%s\n" % ("true" if e2e else "false"))
            f.write("e2e_legs=%d\n" % len(e2e))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
