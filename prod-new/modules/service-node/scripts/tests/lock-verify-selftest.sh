#!/usr/bin/env bash
# lock-verify-selftest.sh: runs lock-verify.py against a LOCAL fixture registry (packument JSON files in a
# directory, --registry file://DIR), so it is hermetic and offline. One green control, then one mutant per
# way a lockfile can lie about the registry; each mutant must exit 1 with its own message.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lv="$here/scripts/lock-verify.py"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }

cat >"$work/mk.py" <<'PY'
import json, os, sys
d, mut = sys.argv[1], sys.argv[2]
I = lambda c: "sha512-" + c * 86 + "=="
OLD, NEW = "2020-01-01T00:00:00.000Z", "2999-01-01T00:00:00.000Z"
def pk(name, ver, deps=None, peers=None, integ=None, when=OLD, extra=None):
    m = {"name": name, "version": ver, "dist": {"integrity": integ or I("A")}}
    if deps: m["dependencies"] = deps
    if peers: m["peerDependencies"] = peers
    m.update(extra or {})
    return {"name": name, "versions": {ver: m}, "time": {ver: when}}
reg = {
  "a": pk("a", "1.0.0", {"b": "^1.0.0", "c": "npm:d@^2.0.0"}, {"p": "*"}, I("B")),
  "b": pk("b", "1.2.0", None, None, I("C")),
  "d": pk("d", "2.0.0", None, None, I("D")),
}
lock = """lockfileVersion: '9.0'

importers:

  .:
    dependencies:
      a:
        specifier: 1.0.0
        version: 1.0.0

packages:

  a@1.0.0:
    resolution: {integrity: %s}

  b@1.2.0:
    resolution: {integrity: %s}

  d@2.0.0:
    resolution: {integrity: %s}

snapshots:

  a@1.0.0:
    dependencies:
      b: 1.2.0
      c: d@2.0.0

  b@1.2.0: {}

  d@2.0.0: {}
""" % (I("B"), I("C"), I("D"))
ws = "minimumReleaseAge: 10080\n"
def rep(a, b):
    global lock
    assert a in lock, a
    lock = lock.replace(a, b)
if mut == "evil-rename":   # pino -> atomic-sleep rewritten to a different, fully consistent package
    reg["evil"] = pk("evil", "1.2.0", None, None, I("C"))
    rep("      b: 1.2.0", "      b: evil@1.2.0"); rep("  b@1.2.0:", "  evil@1.2.0:")
elif mut == "young-in-range":  # b 1.3.0 satisfies ^1.0.0, integrity right, published in the future: age only
    reg["b"]["versions"]["1.3.0"] = pk("b", "1.3.0", None, None, I("E"))["versions"]["1.3.0"]
    reg["b"]["time"]["1.3.0"] = NEW
    rep("      b: 1.2.0", "      b: 1.3.0"); rep("  b@1.2.0:", "  b@1.3.0:"); rep(I("C"), I("E"))
elif mut == "young-excluded":  # control for the exemption: the same lock, b listed in minimumReleaseAgeExclude
    reg["b"]["versions"]["1.3.0"] = pk("b", "1.3.0", None, None, I("E"))["versions"]["1.3.0"]
    reg["b"]["time"]["1.3.0"] = NEW
    rep("      b: 1.2.0", "      b: 1.3.0"); rep("  b@1.2.0:", "  b@1.3.0:"); rep(I("C"), I("E"))
    ws += "minimumReleaseAgeExclude:\n  - b\n"
elif mut == "wrong-integrity":
    rep("resolution: {integrity: %s}\n\n  d@" % I("C"), "resolution: {integrity: %s}\n\n  d@" % I("Z"))
elif mut == "undeclared-edge":
    rep("      c: d@2.0.0", "      c: d@2.0.0\n      zz: 1.2.0")
elif mut == "out-of-range":
    reg["b"]["versions"]["2.0.0"] = pk("b", "2.0.0", None, None, I("E"))["versions"]["2.0.0"]
    reg["b"]["time"]["2.0.0"] = OLD
    rep("      b: 1.2.0", "      b: 2.0.0"); rep("  b@1.2.0:", "  b@2.0.0:"); rep(I("C"), I("E"))
elif mut == "missing-edge":
    rep("      b: 1.2.0\n", "")
elif mut == "alias-to-other":   # c is declared as an alias of d; the lock points it at b
    rep("      c: d@2.0.0", "      c: b@1.2.0")
elif mut == "unknown-range":    # a range syntax the script does not understand fails CLOSED
    reg["a"]["versions"]["1.0.0"]["dependencies"]["b"] = "github:evil/b#main"
elif mut == "importer-alias":
    reg["evil"] = pk("evil", "1.0.0", None, None, I("A"))
    rep("        version: 1.0.0\n", "        version: evil@1.0.0\n"); rep("  a@1.0.0:\n    resolution", "  evil@1.0.0:\n    resolution"); rep("  a@1.0.0:\n    dep", "  evil@1.0.0:\n    dep")
elif mut == "no-packument":
    del reg["d"]
elif mut in ("quoted-header-evil", "quoted-header-ok"):  # a header a line scanner misses; the real YAML grammar sees it
    rep("\nsnapshots:\n", "\n'snapshots': # x\n")
    if mut == "quoted-header-evil":
        reg["evil"] = pk("evil", "1.2.0", None, None, I("C"))
        rep("      b: 1.2.0", "      b: evil@1.2.0"); rep("  b@1.2.0:", "  evil@1.2.0:")
elif mut == "deep-optional":     # entries at 8 spaces under a 4-space key: pnpm installs them
    rep("      c: d@2.0.0", "      c: d@2.0.0\n    optionalDependencies:\n        zz: 1.2.0")
elif mut == "indented-snapshots":
    rep("\nsnapshots:\n", "\n  snapshots:\n")
elif mut == "peer-suffix-bypass":  # a bad edge on a peer-suffixed key the importer points at, ahead of the clean key
    rep("        version: 1.0.0\n", "        version: 1.0.0(b@1.2.0)\n")
    rep("snapshots:\n\n  a@1.0.0:", "snapshots:\n\n  a@1.0.0(b@1.2.0):\n    dependencies:\n      b: 1.2.0\n      c: d@2.0.0\n      zz: 1.2.0\n\n  a@1.0.0:")
elif mut == "peer-member-not-edge":
    rep("        version: 1.0.0\n", "        version: 1.0.0(q@1.0.0)\n")
    rep("snapshots:\n\n  a@1.0.0:", "snapshots:\n\n  a@1.0.0(q@1.0.0):\n    dependencies:\n      b: 1.2.0\n      c: d@2.0.0\n\n  a@1.0.0:")
elif mut == "missing-full-key":
    rep("        version: 1.0.0\n", "        version: 1.0.0(b@1.2.0)\n")
elif mut == "dup-key":
    rep("  b@1.2.0: {}\n", "  b@1.2.0: {}\n\n  b@1.2.0: {}\n")
elif mut == "anchor":
    rep("  b@1.2.0: {}", "  b@1.2.0: &x {}")
elif mut == "empty":
    lock = ""
elif mut == "zero-packages":
    lock = "lockfileVersion: '9.0'\n\nimporters:\n\n  .:\n    dependencies:\n      a:\n        specifier: 1.0.0\n        version: 1.0.0\n\npackages: {}\n\nsnapshots: {}\n"
elif mut == "complex-key":
    lock += "\n? [a]\n: b\n"
elif mut == "unknown-top-key":
    lock += "\noverrides:\n  b: 9.9.9\n"
elif mut != "control":
    sys.exit("unknown mutation " + mut)
os.makedirs(d + "/reg", exist_ok=True)
for n, doc in reg.items():
    json.dump(doc, open("%s/reg/%s.json" % (d, n.replace("/", "__")), "w"))
open(d + "/pnpm-lock.yaml", "w").write(lock)
open(d + "/pnpm-workspace.yaml", "w").write(ws)
PY

run() { # name expected-rc pattern mutation
  rm -rf "$work/f"; mkdir "$work/f"
  python3 -I -B "$work/mk.py" "$work/f" "$4" || { bad "$1: fixture build failed"; return; }
  out="$(python3 -I -B "$lv" "$work/f/pnpm-lock.yaml" "$work/f/pnpm-workspace.yaml" --registry "file://$work/f/reg" 2>&1)"; rc=$?
  if [ "$rc" -eq "$2" ] && grep -q -- "$3" <<<"$out"; then ok "$1"; else bad "$1 (rc=$rc): $out"; fi
}
run "control: a consistent lock passes (alias edge, omitted peer)"             0 "lock-verify: ok"                          control
run "evil rename of a transitive edge -> RED"                                  1 "manifest declares b"                      evil-rename
run "in-range transitive bump to a young version -> RED on age only"           1 "younger than minimumReleaseAge"           young-in-range
run "control: the same young bump is green when its package is excluded"       0 "lock-verify: ok"                          young-excluded
run "wrong integrity -> RED"                                                   1 "!= registry dist.integrity"               wrong-integrity
run "edge to a dependency the manifest does not declare -> RED"                1 "not a dependency its manifest declares"   undeclared-edge
run "edge locked outside the declared range -> RED"                            1 "does not satisfy the declared range"      out-of-range
run "declared dependency missing from the snapshot -> RED"                     1 "missing from its snapshot"                missing-edge
run "an npm: alias edge pointing at another package -> RED"                    1 "but its manifest declares d"              alias-to-other
run "range syntax the script does not understand -> RED (fail closed)"         1 "unsupported range token"                  unknown-range
run "importer rewritten to an alias of another package -> RED"                 1 "does not match its specifier"             importer-alias
run "a package the registry has no packument for -> RED"                       1 "cannot read the packument"                no-packument
run "quoted 'snapshots' header with an evil edge -> RED (a line scanner never saw this section)" 1 "manifest declares b" quoted-header-evil
run "control: the same quoted header on a clean lock passes"                   0 "lock-verify: ok"                          quoted-header-ok
run "entries at 8 spaces in an optionalDependencies block -> RED"              1 "not a dependency its manifest declares"   deep-optional
run "an indented snapshots section -> RED"                                     1 "lock-verify: FAIL"                        indented-snapshots
run "bad edge on a peer-suffixed key the importer points at -> RED"            1 "not a dependency its manifest declares"   peer-suffix-bypass
run "a peer-suffix member that is not an edge of the snapshot -> RED"          1 "is not an edge of this snapshot"          peer-member-not-edge
run "an importer version whose full key has no snapshot -> RED"                1 "resolves to no snapshot key"              missing-full-key
run "a duplicate yaml key -> RED"                                              1 "duplicate yaml key"                       dup-key
run "a yaml anchor -> RED"                                                     1 "anchors are refused"                      anchor
run "an empty lockfile -> RED"                                                 1 "empty or not a mapping"                   empty
run "importer dependencies with no packages -> RED"                            1 "no packages"                              zero-packages
run "a complex (non-string) mapping key -> RED with a message, no traceback"   1 "non-string yaml mapping key"            complex-key
run "an unknown top-level key (overrides) -> RED"                              1 "unknown key"                              unknown-top-key
rm -rf "$work/f"; mkdir "$work/f"; python3 -I -B "$work/mk.py" "$work/f" control
out="$(LOCK_VERIFY_REGISTRY="file://$work/f/reg" python3 -I -B "$lv" "$work/f/pnpm-lock.yaml" "$work/f/pnpm-workspace.yaml" 2>&1)"; rc=$?
[ "$rc" -eq 1 ] && ok "LOCK_VERIFY_REGISTRY without the selftest flag is ignored (npmjs is used) -> RED" || bad "env registry honoured without the flag (rc=$rc): $out"
out="$(LOCK_VERIFY_SELFTEST=1 LOCK_VERIFY_REGISTRY="file://$work/f/reg" python3 -I -B "$lv" "$work/f/pnpm-lock.yaml" "$work/f/pnpm-workspace.yaml" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && ok "control: with LOCK_VERIFY_SELFTEST=1 the env registry is honoured" || bad "env registry with the flag (rc=$rc): $out"
out="$(python3 -I -B -c 'import sys; sys.modules["yaml"] = None; sys.argv = ["lv"]; exec(compile(open(sys.argv[0] if False else "'"$lv"'").read(), "lv", "exec"), {"__name__": "__main__"})' 2>&1)"; rc=$?
[ "$rc" -eq 2 ] && grep -q "PyYAML is required" <<<"$out" && ok "no PyYAML -> exit 2, never a skip" || bad "missing PyYAML (rc=$rc): $out"
rm -rf "$work/r"; mkdir "$work/r"; printf 'minimumReleaseAge: 10080\npackages:\n  - apps/*\n' >"$work/r/pnpm-workspace.yaml"
echo '{"name":"r","private":true}' >"$work/r/package.json"
out="$(python3 -I -B "$lv" --root "$work/r" "$work/r/pnpm-lock.yaml" "$work/r/pnpm-workspace.yaml" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && ok "control: no lockfile and no declared dependencies -> nothing to verify" || bad "root control (rc=$rc): $out"
mkdir -p "$work/r/apps/w"; echo '{"name":"w","dependencies":{"x":"1.0.0"}}' >"$work/r/apps/w/package.json"
out="$(python3 -I -B "$lv" --root "$work/r" "$work/r/pnpm-lock.yaml" "$work/r/pnpm-workspace.yaml" 2>&1)"; rc=$?
[ "$rc" -eq 1 ] && grep -q "declare dependencies" <<<"$out" && ok "no lockfile while a workspace package declares dependencies -> RED" || bad "root mutant (rc=$rc): $out"
out="$(python3 -I -B "$lv" 2>&1)"; rc=$?; [ "$rc" -eq 2 ] && ok "no arguments -> usage, exit 2" || bad "usage rc=$rc"
echo "lock-verify-selftest: $pass ok, $fail failed"
[ "$fail" -eq 0 ]
