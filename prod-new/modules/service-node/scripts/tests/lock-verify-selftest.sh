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
elif mut.startswith("peer-"):  # the peer-suffix shapes pnpm really writes (minimised from real locks) and the ones it never does
    # shared: q (a peer of b) and its snapshot; the importer points at a's peer-suffixed full key
    reg["q"] = pk("q", "1.0.0", None, None, I("F"))
    reg["b"]["versions"]["1.2.0"]["peerDependencies"] = {"q": "*"} if mut not in ("peer-undeclared", "peer-abbrev-ok", "peer-abbrev-version") else {}
    if mut in ("peer-abbrev-ok", "peer-abbrev-version"):
        reg["b"]["versions"]["1.2.0"]["peerDependencies"] = {"d": "^2.0.0"}
    def importer(v):
        rep("        version: 1.0.0\n", "        version: %s\n" % v)
    if mut in ("peer-abbrev-ok", "peer-abbrev-version"):
        # (a) the key's member is the short b@1.2.0 while the edge carries its own nested suffix, b: 1.2.0(d@2.0.0)
        mem = "b@1.2.0" if mut == "peer-abbrev-ok" else "b@1.1.0"
        importer("1.0.0(%s)" % mem)
        rep("snapshots:\n\n  a@1.0.0:", "snapshots:\n\n  a@1.0.0(%s):\n    dependencies:\n      b: 1.2.0(d@2.0.0)\n      c: d@2.0.0\n\n  b@1.2.0(d@2.0.0):\n    dependencies:\n      d: 2.0.0\n\n  a@1.0.0:" % mem)
    else:
        # (b) q is a peer of b bubbled up into a's key: no edge a -> q; b's own key carries it and b DECLARES q as a peer
        qv = {"peer-propagated-version": "1.0.1"}.get(mut, "1.0.0")
        importer("1.0.0(q@%s)" % qv)
        bkey = "      b: 1.2.0\n" if mut == "peer-unreachable" else "      b: 1.2.0(q@1.0.0)\n"
        lock = lock.replace("packages:\n\n", "packages:\n\n  q@1.0.0:\n    resolution: {integrity: %s}\n\n" % I("F"), 1)
        extra = "  q@1.0.0: {}\n\n  b@1.2.0(q@1.0.0):\n    dependencies:\n      q: 1.0.0\n\n"
        if mut in ("peer-deep", "peer-deep-ok"):   # the declarer (z) is two levels down: a -> b -> z. peer-deep-ok: b carries q in its key too (how pnpm bubbles it); peer-deep: b does not
            reg["z"] = pk("z", "1.0.0", {"q": "^1.0.0"}, {"q": "*"}, I("G"))
            reg["b"]["versions"]["1.2.0"]["peerDependencies"] = {}
            reg["b"]["versions"]["1.2.0"]["dependencies"] = {"z": "^1.0.0"}
            lock = lock.replace("packages:\n\n", "packages:\n\n  z@1.0.0:\n    resolution: {integrity: %s}\n\n" % I("G"), 1)
            bk = "b@1.2.0(q@1.0.0)" if mut == "peer-deep-ok" else "b@1.2.0"
            bkey = "      b: %s\n" % (bk[2:])
            lock = lock.replace("  b@1.2.0: {}", "")
            extra = "  q@1.0.0: {}\n\n  z@1.0.0(q@1.0.0):\n    dependencies:\n      q: 1.0.0\n\n  %s:\n    dependencies:\n      z: 1.0.0(q@1.0.0)\n\n" % bk
            if mut == "peer-deep-ok":
                extra += "  b@1.2.0:\n    dependencies:\n      z: 1.0.0(q@1.0.0)\n\n"   # the plain snapshot the unsuffixed a@1.0.0 still points at
        if mut == "peer-unreachable":   # the only snapshot carrying q in its key is not reachable from a
            reg["z"] = pk("z", "1.0.0", None, {"q": "*"}, I("G"))
            lock = lock.replace("packages:\n\n", "packages:\n\n  z@1.0.0:\n    resolution: {integrity: %s}\n\n" % I("G"), 1)
            extra = "  q@1.0.0: {}\n\n  z@1.0.0(q@1.0.0):\n    dependencies:\n      q: 1.0.0\n\n"
            reg["z"]["versions"]["1.0.0"]["dependencies"] = {"q": "^1.0.0"}
        rep("snapshots:\n\n  a@1.0.0:", "snapshots:\n\n  a@1.0.0(q@%s):\n    dependencies:\n%s      c: d@2.0.0\n\n%s  a@1.0.0:" % (qv, bkey, extra))
        if mut == "peer-undeclared":
            reg["b"]["versions"]["1.2.0"]["peerDependencies"] = {}
            reg["b"]["versions"]["1.2.0"]["optionalDependencies"] = {"q": "^1.0.0"}   # b has q as an (optional) dependency edge, but declares no PEER: nobody declares q as a peer
elif mut in ("dual-dep-bad", "dual-peer-bad"):  # a name declared as BOTH dependency and peer must satisfy BOTH ranges; the lock's own key never picks the looser one
    # dual-dep-bad is the REAL eslint-plugin-expo shape (eslint ^9.24.0 as a dependency, >=8.10 as a peer, locked eslint 10 as a peer): it IS outside its declared dependency range
    reg["e"] = pk("e", "1.0.0", {"x": "^9.0.0" if mut == "dual-dep-bad" else "^2.0.0"}, {"x": ">=1" if mut == "dual-dep-bad" else ">=3"}, I("H"))
    reg["x"] = pk("x", "2.0.0", None, None, I("J"))
    reg["a"]["versions"]["1.0.0"].setdefault("dependencies", {})["e"] = "^1.0.0"
    lock = lock.replace("packages:\n\n", "packages:\n\n  e@1.0.0:\n    resolution: {integrity: %s}\n\n  x@2.0.0:\n    resolution: {integrity: %s}\n\n" % (I("H"), I("J")), 1)
    rep("      c: d@2.0.0\n\n  b@1.2.0: {}", "      c: d@2.0.0\n      e: 1.0.0(x@2.0.0)\n\n  e@1.0.0(x@2.0.0):\n    dependencies:\n      x: 2.0.0\n\n  x@2.0.0: {}\n\n  b@1.2.0: {}")
elif mut == "many-findings":    # 45 undeclared edges: the summary says how many there are, never a silent cap
    rep("      c: d@2.0.0", "      c: d@2.0.0\n" + "".join("      zz%d: 1.2.0\n" % i for i in range(45)).rstrip("\n"))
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
  if [ "$2" -eq 1 ] && [ "$rc" -eq "$2" ] && grep -q -- "$3" <<<"$out"; then echo "MUTATION-RED: $4"; fi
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
run "peer (a): a key member abbreviated against an edge that carries its nested suffix (expo shape) -> green" 0 "lock-verify: ok" peer-abbrev-ok
run "peer (a): a key member whose version differs from the edge's base -> RED"           1 "is not an edge of this snapshot" peer-abbrev-version
run "peer (b): a peer of a dependency bubbled up into the key (no direct edge; typescript / vue shape) -> green" 0 "lock-verify: ok" peer-propagated-ok
run "peer (b): a bubbled-up peer at a version the dependency does not resolve -> RED"    1 "no package reachable" peer-propagated-version
run "peer (b): a member declared as a peer by nobody in the subtree -> RED"             1 "no package reachable" peer-undeclared
run "peer (b): a declarer two levels down, every snapshot on the way carries the member -> green" 0 "lock-verify: ok" peer-deep-ok
run "peer (b): a declarer two levels down behind an intermediate snapshot that does NOT carry the member -> RED" 1 "no package reachable" peer-deep
run "peer (b): a member carried only by a snapshot that is not reachable -> RED"        1 "no package reachable" peer-unreachable
run "dual dependency and peer (the real eslint-plugin-expo shape), resolved as a peer outside its DEPENDENCY range -> RED: the key's suffix never picks the looser range" 1 "does not satisfy the declared range" dual-dep-bad
run "dual dependency and peer, inside the dependency range but outside the PEER range -> RED (both must hold)" 1 "does not satisfy the declared peer range" dual-peer-bad
run "more findings than the cap: the summary names the real total -> RED"              1 "showing 40 of 4" many-findings
# a mutant of the verifier itself: <name> <fixture mutation> <expected rc of the MUTANT on that fixture> <old> <new> [a pattern the mutant's output must NOT contain]
vmut() { rm -rf "$work/f" "$work/lvm.py"; mkdir "$work/f"
  python3 -I -B "$work/mk.py" "$work/f" "$2" || { bad "$1: fixture build failed"; return; }
  python3 -I -B -c 'import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
sys.exit(3) if s.count(old) != 1 else open(sys.argv[4], "w").write(s.replace(old, new, 1))' "$lv" "$4" "$5" "$work/lvm.py" || { bad "$1: the mutation did not apply exactly once"; return; }
  out="$(python3 -I -B "$work/lvm.py" "$work/f/pnpm-lock.yaml" "$work/f/pnpm-workspace.yaml" --registry "file://$work/f/reg" 2>&1)"; rc=$?
  if [ "$rc" -eq "$3" ] && { [ -z "${6:-}" ] || ! grep -q -- "$6" <<<"$out"; }; then ok "mutant: $1 -> $( [ "$3" -eq 0 ] && echo 'the bad fixture passes' || echo 'the good fixture fails')"; else bad "mutant: $1 (rc=$rc, want $3): $out"; fi
}
vmut "the abbreviated-member relaxation removed (exact edge value only)" peer-abbrev-ok 1 "if val is not None and val.split('(', 1)[0] in (bv, mem.split('(', 1)[0]):" "if val is not None and val in (pv, mem):"
vmut "the base-version comparison dropped (any version of the edge's name)" peer-abbrev-version 0 "val.split('(', 1)[0] in (bv, mem.split('(', 1)[0])" "True"
vmut "the propagated-peer relaxation removed (every non-edge member refused)" peer-propagated-ok 1 "elif not propagated(key, pn, bv):" "elif True:"
vmut "the propagated check accepts everything" peer-undeclared 0 "elif not propagated(key, pn, bv):" "elif False:"
vmut "the propagated version match dropped" peer-propagated-version 0 "m2[k2 + 1:].split('(', 1)[0] == bv" "True"
vmut "the declared-as-a-peer requirement dropped" peer-undeclared 0 "isinstance(mm.get('peerDependencies'), dict) and pn in mm['peerDependencies']" "True"
vmut "the intermediate-carries requirement dropped (any depth qualifies)" peer-deep 0 "            if carries:
                stack.extend(child_keys(cs))" "            stack.extend(child_keys(cs))"
vmut "reachability dropped (every snapshot counts)" peer-unreachable 0 "seen, stack = {key}, child_keys(snaps[key])" "seen, stack = {key}, [k for k in snaps if k != key]"
vmut "the both-ranges check removed (a dual-declared name checked against its dependency range only)" dual-peer-bad 0 "if isinstance(prng, str) and prng != decl[d][0] and not prng.startswith('npm:') and not satisfies(tv, prng):" "if False:"
vmut "the total printed is the cap again" many-findings 1 'if len(errs) <= 40 else ", showing 40 of %d" % len(errs)' 'if True else ""' "showing 40 of"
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
