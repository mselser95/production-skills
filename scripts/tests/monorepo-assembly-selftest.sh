#!/usr/bin/env bash
# monorepo-assembly-selftest.sh -- the modules assemble TOGETHER into one monorepo with the monorepo-root
# module, with the real manifests and no corrected copies: each manifest alone, the twelve-unit assembly
# (root, design-system, web-react, go x2, rust, python, db-postgres) with its generated repo.yaml, per-unit file ownership,
# the settings check, the unit list of check-fast, .gitignore anchoring, the db-postgres gate in the tree, the
# catalog invariant, the GENERATED lockfile (`make lock` under two scopes, then the frozen check), single layout
# unchanged (and "one service + database" in single layout, for go, rust and python), and one RED mutation per guarded thing, each with
# a green control. No known gap is pinned: the design-system packages are declared units, so repo.yaml lists
# them and the root settings check on the twelve-unit tree has no finding but lockfile-missing (GREEN once a lockfile exists).
# Sequential, no Docker; the network is used by ONE section only (make lock needs the npm registry; that section prints a
# SKIP, never an ok, when pnpm is absent or the registry unreachable). Needs python3 with PyYAML (PYTHON=<interpreter> to choose
# one; first of python3, python3.14, python3.13, python3.12 that imports yaml). Final line:
# `<N> ok, <M> failed[, K skipped]`. Exit: 0 all ok - 1 a case failed - 2 cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
mods="$here/prod-new/modules"
asm="$here/scripts/assemble.py"

py=""
for c in "${PYTHON:-}" python3 python3.14 python3.13 python3.12; do
  [[ -n "$c" ]] && command -v "$c" >/dev/null 2>&1 && "$c" -c 'import yaml' 2>/dev/null && { py="$c"; break; }
done
[[ -n "$py" ]] || { echo "FAIL: no python3 with PyYAML found; set PYTHON=" >&2; exit 2; }
export PYTHON="$py"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/monorepo-assembly.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export TMPDIR="$tmp" HOME="$tmp/home"; mkdir -p "$HOME"

ok=0; bad=0; skipped=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
skip() { skipped=$((skipped + 1)); echo "SKIP $1 -- $2"; }

# expect <name> <rc> <egrep pattern> <command...>: the command exits <rc> and its output matches the pattern
expect() {
  local name="$1" want="$2" pat="$3" out rc; shift 3
  out="$("$@" 2>&1)"; rc=$?
  local b0=$bad
  if [[ $rc -ne $want ]]; then fail "$name" "exit $rc, want $want: $(head -c 240 <<<"$out")"
  elif [[ -n "$pat" ]] && ! grep -Eq -- "$pat" <<<"$out"; then fail "$name" "output lacks /$pat/: $(head -c 240 <<<"$out")"
  else pass "$name"; fi
  if (( bad == b0 )); then case "$name" in mutation*|mutant*) echo "MUTATION-RED: $name" ;; esac; fi
}
SL=(--slot REPO=demo-repo --slot SCOPE=demo --slot SERVICE=catalog --slot PACKAGE=catalog --slot OWNER=demo-owner)
SLG=(--slot REPO=demo-repo --slot SCOPE=demo --slot SERVICE=catalog --slot OWNER=demo-owner) # no PACKAGE: no python module
# The twelve-unit instance monorepo: root + design-system + web-react + go, rust, python + a SECOND instance of service-go + db-postgres.
U7=(--module monorepo-root --module design-system --module web-react --unit service-go:catalog --unit service-rust:billing
    --unit "service-python:invoices,PACKAGE=invoices" --unit service-go:catalog-worker --module db-postgres
    --slot REPO=demo-repo --slot SCOPE=demo --slot OWNER=demo-owner)
U6=(--module monorepo-root --unit service-go:catalog --unit service-rust:billing
    --unit "service-python:invoices,PACKAGE=invoices" --unit service-go:catalog-worker --module db-postgres
    --slot REPO=demo-repo --slot OWNER=demo-owner) # the same without design-system
slots_for() { # the slots one module declares (an unknown or undeclared slot is exit 2)
  case "$1" in
    monorepo-root) echo "--slot REPO=demo-repo" ;;
    design-system | web-react | web-vue | mobile-react-native) echo "--slot SCOPE=demo" ;;
    service-go | service-rust) echo "--slot SERVICE=catalog --slot OWNER=demo-owner" ;;
    service-python) echo "--slot SERVICE=catalog --slot PACKAGE=catalog --slot OWNER=demo-owner" ;;
    *) echo "" ;;
  esac
}
# A <modules-dir> <args...>: the real assembler against a modules directory
A() { local md="$1"; shift; "$py" -I -B "$asm" --modules-dir "$md" "$@"; }
check() { bash "$1/scripts/monorepo-settings-check.sh" "$1"; }
# gitenv: git with no user/system configuration (check-ignore reads the .gitignore files only)
gitq() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"; }
# tree_hash <dir>: one sha over every path, mode and content (links by target)
tree_hash() { "$py" - "$1" <<'E'
import hashlib, os, sys
h, root = hashlib.sha256(), sys.argv[1]
for d, ds, fs in os.walk(root):
    ds.sort()
    for n in sorted(fs + [x for x in ds if os.path.islink(os.path.join(d, x))]):
        p = os.path.join(d, n)
        st = os.lstat(p)
        body = os.readlink(p).encode() if os.path.islink(p) else open(p, "rb").read()
        h.update(("%s %o\0" % (os.path.relpath(p, root), st.st_mode & 0o777)).encode() + body + b"\0")
print(h.hexdigest())
E
}
# gitignore_ok <assembled-tree>: the four ANCHORED service-go patterns ignore the paths under services/<id>/
# for both go instances and do NOT ignore the same names at the repository root (needs git)
gitignore_ok() {
  local t="$1" id p bad=0
  [[ -d "$t/.git" ]] || gitq -C "$t" init -q || return 2
  for id in catalog catalog-worker; do
    for p in data/x coverage.out benchmarks/profiles/a.prof .prod/verify-standard/z; do
      gitq -C "$t" check-ignore -q "services/$id/$p" || { echo "  services/$id/$p is not ignored"; bad=1; }
    done
  done
  for p in data/x coverage.out benchmarks/profiles/a.prof .prod/verify-standard/z; do
    gitq -C "$t" check-ignore -q "$p" && { echo "  $p IS ignored at the repository root"; bad=1; }
  done
  return $bad
}

# github_root_ok <assembled-tree> <1|0 python unit present>: the root's .github holds EXACTLY the monorepo-root module's
# root workflow (monorepo-ci.yml, always) plus, with a python unit, the one reusable python workflow: no other file, no
# other workflow. Prints the finding.
github_root_ok() {
  local t="$1" haspy="$2" found
  found="$(cd "$t" && find .github 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')"
  if [[ "$haspy" == 1 ]]; then
    [[ "$found" == ".github .github/workflows .github/workflows/monorepo-ci.yml .github/workflows/python-unit.yml " ]] || { echo "  root .github is: ${found:-absent}"; return 1; }
  else
    [[ "$found" == ".github .github/workflows .github/workflows/monorepo-ci.yml " ]] || { echo "  root .github is: ${found:-absent}"; return 1; }
  fi
}

# (perf: the scope/lock-integrity cases of B run as five more forked regions D1..D5.) The suite runs three independent regions side by side, each owning its own scratch directories and counters, and replays their output in the order
# the serial run printed it: region A (this point to the assembly: every manifest alone, the refusals, single layout), region B (the assembly, its
# per-unit rules, the settings checks, the lockfile section: the parent) and region C (the mutations on scratch copies of the modules). A child
# that dies leaves a FAIL line, never a silent pass. MR_ASM_SERIAL=1 runs the three one after the other.
fk_out="$tmp/fk"; exec 5>&1
fk_flush() { # A's lines, then the parent's own, then C's; adds the children's counters
  local f o b s
  exec 1>&5
  for f in A pre D1 D2 D3 D4 D5 L C; do
    [[ "$f" != pre && -e "$fk_out-$f.pid" ]] && wait "$(cat "$fk_out-$f.pid")" 2>/dev/null
    [[ -e "$fk_out-$f.out" ]] && cat "$fk_out-$f.out"
    [[ "$f" == pre || ! -e "$fk_out-$f.pid" ]] && continue
    if read -r o b s < "$fk_out-$f.cnt" 2>/dev/null; then ok=$((ok + o)); bad=$((bad + b)); skipped=$((skipped + s))
    else echo "FAIL region $f died without finishing"; bad=$((bad + 1)); fi
  done
}
fk_child() { # <name> <function>: run the function in a forked child (or in place with MR_ASM_SERIAL=1)
  if [[ -n "${MR_ASM_SERIAL:-}" ]]; then "$2"; return; fi
  ( ok=0; bad=0; skipped=0; "$2"; echo "$ok $bad $skipped" > "$fk_out-$1.cnt" ) > "$fk_out-$1.out" 2>&1 &
  echo $! > "$fk_out-$1.pid"
}
region_a() {
# ---- each manifest is accepted by the assembler on its own (one case per module)
# A package module REQUIRES monorepo-root (its manifest says so), and web-react also design-system (its app depends on
# @SCOPE/ui and @SCOPE/theme): "alone" for them means with what the manifest requires and nothing else.
for m in monorepo-root design-system web-react web-vue mobile-react-native mobile-swift mobile-flutter service-go service-rust service-python db-postgres; do
  req=(); lbl="alone"
  case "$m" in
    design-system) req=(--module monorepo-root --slot REPO=demo-repo); lbl="with the root and nothing else" ;;
    web-react) req=(--module monorepo-root --module design-system --slot REPO=demo-repo); lbl="with the root and design-system and nothing else" ;;
    web-vue | mobile-react-native) req=(--module monorepo-root --module design-system --module web-react --slot REPO=demo-repo); lbl="with the root, design-system and web-react (the packages it shares) and nothing else" ;;
    mobile-flutter) req=(--module monorepo-root --slot REPO=demo-repo); lbl="with the root and nothing else" ;;
    mobile-swift) req=(--module monorepo-root --module design-system --slot REPO=demo-repo --slot SCOPE=demo); lbl="with the root and design-system (the tokens it vendors) and nothing else" ;;
  esac
  # shellcheck disable=SC2046
  expect "manifest of $m is accepted $lbl (layout monorepo)" 0 "slots remaining: 0" \
    A "$mods" --dest "$tmp/alone-$m" --layout monorepo --module "$m" ${req[@]+"${req[@]}"} $(slots_for "$m")
done
# NEGATIVE: each package module WITHOUT the root is refused by the assembler (exit 1, the requires message) and writes no tree
for m in design-system web-react web-vue mobile-react-native; do
  expect "manifest of $m WITHOUT monorepo-root is refused (exit 1, requires message)" 1 "module $m requires module monorepo-root, which is not selected" \
    A "$mods" --dest "$tmp/noroot-$m" --layout monorepo --module "$m" --slot SCOPE=demo
  [[ ! -e "$tmp/noroot-$m" ]] && pass "$m without monorepo-root: no tree written" || fail "$m without monorepo-root: $tmp/noroot-$m exists"
done
# NEGATIVE: web-vue with the root and design-system but WITHOUT web-react is refused naming web-react (the format and api-client packages live there)
expect "web-vue with the root and design-system but WITHOUT web-react is refused (exit 1, the requires message names web-react)" 1 "module web-vue requires module web-react, which is not selected" \
  A "$mods" --dest "$tmp/nowr-web-vue" --layout monorepo --module monorepo-root --module design-system --module web-vue --slot REPO=demo-repo --slot SCOPE=demo
[[ ! -e "$tmp/nowr-web-vue" ]] && pass "web-vue without web-react: no tree written" || fail "web-vue without web-react: $tmp/nowr-web-vue exists"
# NEGATIVE: the mobile app with the root and design-system but WITHOUT web-react is refused naming web-react (the same shared packages)
expect "mobile-react-native with the root and design-system but WITHOUT web-react is refused (exit 1, the requires message names web-react)" 1 "module mobile-react-native requires module web-react, which is not selected" \
  A "$mods" --dest "$tmp/nowr-mobile" --layout monorepo --module monorepo-root --module design-system --module mobile-react-native --slot REPO=demo-repo --slot SCOPE=demo
[[ ! -e "$tmp/nowr-mobile" ]] && pass "mobile-react-native without web-react: no tree written" || fail "mobile-react-native without web-react: $tmp/nowr-mobile exists"
# NEGATIVE: the Swift app without the root is refused naming the root; with the root but WITHOUT design-system it is refused naming design-system (it vendors the tokens)
expect "mobile-swift WITHOUT monorepo-root is refused (exit 1, requires message)" 1 "module mobile-swift requires module monorepo-root, which is not selected" \
  A "$mods" --dest "$tmp/noroot-mobile-swift" --layout monorepo --module mobile-swift --slot REPO=demo-repo
[[ ! -e "$tmp/noroot-mobile-swift" ]] && pass "mobile-swift without monorepo-root: no tree written" || fail "mobile-swift without monorepo-root: $tmp/noroot-mobile-swift exists"
expect "mobile-swift with the root but WITHOUT design-system is refused (exit 1, the requires message names design-system)" 1 "module mobile-swift requires module design-system, which is not selected" \
  A "$mods" --dest "$tmp/nods-mobile-swift" --layout monorepo --module monorepo-root --module mobile-swift --slot REPO=demo-repo
[[ ! -e "$tmp/nods-mobile-swift" ]] && pass "mobile-swift without design-system: no tree written" || fail "mobile-swift without design-system: $tmp/nods-mobile-swift exists"
expect "mobile-flutter WITHOUT monorepo-root is refused (exit 1, requires message)" 1 "module mobile-flutter requires module monorepo-root, which is not selected" \
  A "$mods" --dest "$tmp/noroot-mobile-flutter" --layout monorepo --module mobile-flutter --slot REPO=demo-repo
[[ ! -e "$tmp/noroot-mobile-flutter" ]] && pass "mobile-flutter without monorepo-root: no tree written" || fail "mobile-flutter without monorepo-root: $tmp/noroot-mobile-flutter exists"
# NEGATIVE: web-react with the root but WITHOUT design-system is refused naming design-system (its app depends on @SCOPE/ui and @SCOPE/theme)
expect "web-react with the root but WITHOUT design-system is refused (exit 1, the requires message names design-system)" 1 "module web-react requires module design-system, which is not selected" \
  A "$mods" --dest "$tmp/nods-web-react" --layout monorepo --module monorepo-root --module web-react --slot REPO=demo-repo --slot SCOPE=demo
[[ ! -e "$tmp/nods-web-react" ]] && pass "web-react without design-system: no tree written" || fail "web-react without design-system: $tmp/nods-web-react exists"

# ---- single layout still works for each service module alone, and no file moved: in layout single root
# and unit are both the repository root, so the real manifest equals the same manifest with every
# placement set to root; and equals the tree built from the manifests (committed fixtures, no git history) of the
# commit before the per-unit placement (231d25f)
# single_base_equal <module> <modules dir holding the module under test> <base commit> <tag>: 0 when the module's single-layout tree equals the tree built from
# its manifest AS COMMITTED AT THE BASE COMMIT, plus the keys the module gained since (placed at root: the single layout puts everything at the root) and ONLY
# THE LATER exclusions: a current `exclude` pattern that MATCHES any path the base manifest placed is NOT applied (whatever its first segment: `**/x` included),
# except the pinned allowances below (each with its reason). The base manifests are FIXTURES (scripts/tests/fixtures/base-manifests/<module>@<sha>.json, each the
# byte-identical `git show <sha>:prod-new/modules/<module>/module.json`), so the case needs no git history and runs on every event.
#   service-rust: scripts/**  -- the module's own check and selftest live in scripts/, which the module now keeps out of the placed tree (they are the module's
#                 tooling, proven by service-rust-selftest.sh); every other pre-existing key still places its files.
single_base_equal() {
  local m="$1" md="$2" mbase="$3" r="$tmp/sbe-$4-$1" allow=""   # $4 names the scratch directory (current / each mutant)
  [[ "$m" == service-rust ]] && allow="scripts/**"
  rm -rf "$r"; mkdir -p "$r/modules"; cp -R "$here/prod-new/template" "$r/template"; cp -R "$md/$m" "$r/modules/$m"
  cp "$here/scripts/tests/fixtures/base-manifests/$m@$mbase.json" "$r/modules/$m/module.json" || return 1
  "$py" -c 'import json,os,re,sys
cur=json.load(open(sys.argv[1])); p=sys.argv[2]; d=json.load(open(p)); allow=set(filter(None, sys.argv[3].split(","))); mdir=sys.argv[4]
def rx(g):  # a placement / exclude glob: `**` crosses directories, `*` does not
    return re.compile("".join(".*" if c == "**" else "[^/]*" if c == "*" else re.escape(c) for c in re.split(r"(\*\*|\*)", g)) + "$")
base=[rx(k) for k in d["placement"]]
files=[os.path.relpath(os.path.join(a, f), mdir) for a, _, fs in os.walk(mdir) for f in fs]
placed=[f for f in files if any(b.match(f) for b in base)]
for k in cur["placement"]:
    d["placement"].setdefault(k, "root")
ex=[e for e in cur.get("exclude", []) if e in allow or not any(rx(e).match(f) for f in placed)]
if ex: d["exclude"]=ex
json.dump(d,open(p,"w"))' "$md/$m/module.json" "$r/modules/$m/module.json" "$allow" "$md/$m"
  # shellcheck disable=SC2046
  A "$r/modules" --dest "$r/out-base" --layout single --module "$m" $(slots_for "$m") >/dev/null 2>&1 || return 1
  # shellcheck disable=SC2046
  A "$md" --dest "$r/out-cur" --layout single --module "$m" $(slots_for "$m") >/dev/null 2>&1 || return 1
  [[ -d "$r/out-base" && -d "$r/out-cur" && "$(tree_hash "$r/out-cur")" == "$(tree_hash "$r/out-base")" ]]
}
SBASE=231d25f
# service-python gained files after that commit (ci/**, gates/**, unit.mk), which its manifest there cannot
# place: its base is the last manifest before the per-unit placement that knows the module's current files
SBASE_PY=9602de2
b="$tmp/b"; mkdir -p "$b/modules"; cp -R "$here/prod-new/template" "$b/template"
for m in service-go service-rust service-python; do cp -R "$mods/$m" "$b/modules/$m"; done
for m in service-go service-rust service-python; do
  # shellcheck disable=SC2046
  expect "single layout: $m alone assembles" 0 "layout single, slots remaining: 0" \
    A "$mods" --dest "$tmp/single-$m" --layout single --module "$m" $(slots_for "$m")
  "$py" -c 'import json,sys;p=sys.argv[1];d=json.load(open(p));d["placement"]={k:"root" for k in d["placement"]};d.pop("root_merge",None);json.dump(d,open(p,"w"))' "$b/modules/$m/module.json"
  # shellcheck disable=SC2046
  A "$b/modules" --dest "$tmp/single-allroot-$m" --layout single --module "$m" $(slots_for "$m") >/dev/null 2>&1
  [[ -d "$tmp/single-allroot-$m" && "$(tree_hash "$tmp/single-$m")" == "$(tree_hash "$tmp/single-allroot-$m")" ]] \
    && pass "single layout: $m tree equals the all-root-placement tree (no file moved by unit placement)" \
    || fail "single layout: $m tree differs from the all-root-placement tree"
  mbase="$SBASE"; [[ "$m" == service-python ]] && mbase="$SBASE_PY"
  # The base manifests are fixtures, not git history: this runs on every event (a push to master included).
  single_base_equal "$m" "$mods" "$mbase" cur \
    && pass "single layout: $m tree equals the tree of the manifest at $mbase" \
    || fail "single layout: $m tree differs from the tree of the manifest at $mbase"
done
# the base case must not be blind to a file that existed at the base: a module copy that drops a pre-existing placement, or EXCLUDES a pre-existing path (by a
# plain pattern or by a `**/` pattern, whose first segment is not a directory name), is RED against the unmodified base manifest
for mm in drop-key exclude-existing exclude-glob-existing; do
  rm -rf "$tmp/mm-$mm"; mkdir -p "$tmp/mm-$mm"; cp -R "$mods/service-rust" "$tmp/mm-$mm/service-rust"
  "$py" -c 'import json,sys
p=sys.argv[1]; d=json.load(open(p))
if sys.argv[2] == "drop-key": d["placement"].pop("src/**")
elif sys.argv[2] == "exclude-existing": d["exclude"]=list(d.get("exclude", []))+["src/**"]
else: d["exclude"]=list(d.get("exclude", []))+["**/domain/**"]
json.dump(d,open(p,"w"))' "$tmp/mm-$mm/service-rust/module.json" "$mm"
  b0=$bad
  if single_base_equal service-rust "$tmp/mm-$mm" "$SBASE" "mm-$mm"; then fail "mutation: service-rust $mm still equals the base tree (the case is blind to a pre-existing file)"
  else pass "mutation: service-rust $mm (a pre-existing path dropped or excluded) -> RED against the tree of the manifest at $SBASE"; fi
  if (( bad == b0 )); then echo "MUTATION-RED: service-rust $mm pre-existing path dropped"; fi
done

# ---- db-postgres in layout single: its README lives at db/README.md in both layouts (never a root README.md that
# would collide with a service's), and its gate runs in the assembled tree. "One service + database" follows below.
expect "single layout: db-postgres alone assembles and generates no inventory" 0 "layout single" \
  A "$mods" --dest "$tmp/single-db" --layout single --module db-postgres
[[ ! -e "$tmp/single-db/repo.yaml" && -f "$tmp/single-db/db/README.md" && ! -e "$tmp/single-db/README.md" ]] \
  && pass "single layout: db-postgres lands db/README.md and has no root README.md and no repo.yaml" || fail "single layout: db-postgres alone has a root README.md or a repo.yaml, or lacks db/README.md"
expect "single layout: db-postgres alone: db-pin-check.sh passes in the assembled tree" 0 "^OK db-pin-check" \
  env PATH="$(dirname "$(command -v "$py")"):$PATH" bash "$tmp/single-db/scripts/db-pin-check.sh" "$tmp/single-db/db/image.lock" --compose "$tmp/single-db/db/compose.yml" "$tmp/single-db/db/compose.timescale.yml"

# ---- "one service + database" in layout single (the assembler lets a module's declared units coexist with a service
# whose unit directory is the root): for each service module, the tree with db-postgres is the service-alone tree plus
# EXACTLY the files db-postgres places (db/** and scripts/**, both `root`), nothing generated, and its pin gate passes.
# tree_list <dir>: `path mode sha256` per file or link, sorted
tree_list() { "$py" - "$1" <<'E'
import hashlib, os, sys
root, out = sys.argv[1], []
for d, ds, fs in os.walk(root):
    for n in fs + [x for x in ds if os.path.islink(os.path.join(d, x))]:
        p = os.path.join(d, n); st = os.lstat(p)
        body = os.readlink(p).encode() if os.path.islink(p) else open(p, "rb").read()
        out.append("%s %o %s" % (os.path.relpath(p, root), st.st_mode & 0o777, hashlib.sha256(body).hexdigest()))
print("\n".join(sorted(out)))
E
}
# svcdb_ok <alone-tree> <with-db-tree>: alone is a subset (same mode and digest) of with-db, the extra paths are exactly
# the db-postgres module's own files under db/ and scripts/, db/README.md among them, none generated
svcdb_ok() {
  local a="$1" w="$2" extra want
  [[ -z "$(comm -23 <(tree_list "$a") <(tree_list "$w"))" ]] || { echo "  a service file differs or is missing"; return 1; }
  extra="$(comm -13 <(tree_list "$a" | cut -d' ' -f1) <(tree_list "$w" | cut -d' ' -f1))"
  want="$(cd "$mods/db-postgres" && find db scripts -type f | sort)"
  [[ "$extra" == "$want" ]] || { echo "  extra files differ from the module's db/ and scripts/ files"; return 1; }
  [[ -f "$w/db/README.md" && ! -e "$w/repo.yaml" ]] || { echo "  no db/README.md, or a repo.yaml exists"; return 1; }
  grep -qx 'db/README.md' <<<"$extra" || return 1
}
for m in service-go service-rust service-python; do
  # shellcheck disable=SC2046
  expect "single layout: $m alone assembles (baseline for the database case)" 0 "layout single" \
    A "$mods" --dest "$tmp/sd-alone-$m" --layout single --module "$m" $(slots_for "$m")
  # shellcheck disable=SC2046
  expect "single layout: $m + db-postgres assembles (exit 0)" 0 "layout single" \
    A "$mods" --dest "$tmp/sd-$m" --layout single --module "$m" --module db-postgres $(slots_for "$m")
  out="$(svcdb_ok "$tmp/sd-alone-$m" "$tmp/sd-$m" 2>&1)" \
    && pass "single layout: $m + db-postgres = $m alone (same files, modes, digests) + db/** and scripts/** of db-postgres, db/README.md, no inventory" \
    || fail "single layout: $m + db-postgres tree" "$out"
  expect "single layout: $m + db-postgres: db-pin-check.sh passes in the assembled tree" 0 "^OK db-pin-check" \
    env PATH="$(dirname "$(command -v "$py")"):$PATH" bash "$tmp/sd-$m/scripts/db-pin-check.sh" "$tmp/sd-$m/db/image.lock" --compose "$tmp/sd-$m/db/compose.yml" "$tmp/sd-$m/db/compose.timescale.yml"
done

}
fk_child A region_a
[[ -n "${MR_ASM_SERIAL:-}" ]] || exec 1>"$fk_out-pre.out"
# ---- the assembly: monorepo-root + design-system + a service, real manifests, no corrected copies
D="$tmp/repo"
expect "assemble monorepo-root + design-system + web-react + web-vue + mobile-react-native + service-python" 0 "slots remaining: 0" \
  A "$mods" --dest "$D" --layout monorepo --module monorepo-root --module design-system --module web-react --module web-vue --module mobile-react-native --module service-python "${SL[@]}"
# the same without the mobile app (DM): the combined assembly must hold every file of the web apps and the design system EXACTLY as that one does
DM="$tmp/repo-nomobile"
expect "assemble the same without mobile-react-native" 0 "slots remaining: 0" \
  A "$mods" --dest "$DM" --layout monorepo --module monorepo-root --module design-system --module web-react --module web-vue --module service-python "${SL[@]}"
[[ -d "$D" ]] || { fk_flush; echo "$ok ok, $((bad + 1)) failed (nothing assembled, later cases not run)"; exit 1; }
G="$tmp/repo-go"
expect "assemble monorepo-root + design-system + web-react + service-go" 0 "slots remaining: 0" \
  A "$mods" --dest "$G" --layout monorepo --module monorepo-root --module design-system --module web-react --module service-go "${SLG[@]}"
# the same two without web-react (DN), and web-react with exactly what it requires (WR: root + design-system + web-react)
DN="$tmp/repo-nowr"
expect "assemble monorepo-root + design-system + service-python (no web-react)" 0 "slots remaining: 0" \
  A "$mods" --dest "$DN" --layout monorepo --module monorepo-root --module design-system --module service-python "${SL[@]}"
WR="$tmp/repo-wr"
expect "assemble monorepo-root + design-system + web-react alone (what web-react requires, no service)" 0 "slots remaining: 0" \
  A "$mods" --dest "$WR" --layout monorepo --module monorepo-root --module design-system --module web-react --slot REPO=demo-repo --slot SCOPE=demo
S7="$tmp/seven"
expect "twelve-unit assembly (root, design-system, web-react, go x2 as catalog and catalog-worker, rust, python, db-postgres) exits 0" 0 "slots remaining: 0" \
  A "$mods" --dest "$S7" --layout monorepo "${U7[@]}"
S6="$tmp/six"
expect "the same without design-system exits 0" 0 "slots remaining: 0" \
  A "$mods" --dest "$S6" --layout monorepo "${U6[@]}"
[[ -d "$S7" && -d "$S6" && -d "$DN" && -d "$WR" ]] || { fk_flush; echo "$ok ok, $((bad + 1)) failed (eleven-unit tree missing, later cases not run)"; exit 1; }
# whether the lockfile section can run (pnpm and the registry): decided once, before the regions split, for B (the section) and C (a mutation of it)
tools_ok=1
if ! command -v pnpm >/dev/null 2>&1; then tools_ok=0; reason="pnpm is not installed"
elif ! command -v curl >/dev/null 2>&1 || ! curl -sS -m 5 -o /dev/null https://registry.npmjs.org/ 2>/dev/null; then tools_ok=0; reason="the npm registry is unreachable"; fi
# minlock <tree>: the minimal lockfile the settings check accepts (B writes it into copies, C into its own copies)
SA="$tmp/scope-a"; SB="$tmp/scope-b"   # the two scope trees: written by region L, read by C after L
minlock() { printf "lockfileVersion: '9.0'\n\nsettings:\n  autoInstallPeers: true\n  excludeLinksFromLockfile: false\n\nimporters:\n\n  .: {}\n" > "$1/pnpm-lock.yaml"; }
# ---- the lockfile is GENERATED (never shipped): `make lock` writes it, `make lock-check` (frozen, lockfile-only,
# offline) passes right after, under two different scopes; the registry is needed for `make lock` only
# pnpm_env: a private HOME, store and caches, so nothing of the user's pnpm state is read or written
pnpm_env() { env HOME="$tmp/home" npm_config_store_dir="$tmp/home/store" XDG_CACHE_HOME="$tmp/home/cache" XDG_DATA_HOME="$tmp/home/data" \
  XDG_STATE_HOME="$tmp/home/state" npm_config_update_notifier=false "$@"; }
mklock() { pnpm_env make -C "$1" lock; }
lockchk() { pnpm_env make -C "$1" lock-check; }
region_b() {

for t in "$D" "$G"; do
  n="${t##*/}"
  if grep -rIlE '<(REPO|SERVICE|PACKAGE|OWNER|SCOPE)>|repo-name|ds-scope' "$t" >/dev/null; then fail "$n: slot placeholders or literals left"; else pass "$n: no slot placeholder or literal left"; fi
  [[ -f "$t/packages/tokens/package.json" && -f "$t/packages/theme/package.json" && ! -e "$t/services/catalog/packages" ]] \
    && pass "$n: design-system packages are at packages/, none under services/" || fail "$n: design-system packages misplaced"
  [[ -f "$t/packages/format/package.json" && -f "$t/packages/api-client/package.json" && ! -e "$t/services/catalog/packages" && ! -e "$t/packages/README.md" ]] \
    && pass "$n: web-react packages (format, api-client) are at packages/, none under services/" || fail "$n: web-react packages misplaced"
  grep -q '"name": "@demo/format"' "$t/packages/format/package.json" && grep -q '"name": "@demo/api-client"' "$t/packages/api-client/package.json" \
    && pass "$n: the SCOPE slot is applied to web-react's package names (@demo/format, @demo/api-client)" || fail "$n: web-react package names not scoped"
  [[ -f "$t/apps/web/package.json" && -f "$t/apps/web/vite.config.ts" && ! -e "$t/services/catalog/apps" && ! -e "$t/apps/README.md" && ! -e "$t/packages/web" ]] \
    && pass "$n: the web-react app is at apps/web (not under packages/ or services/)" || fail "$n: web-react app misplaced"
  if grep -q '"name": "@demo/web"' "$t/apps/web/package.json" && grep -q '"@demo/ui": "workspace:\*"' "$t/apps/web/package.json" \
    && grep -q '"@demo/theme": "workspace:\*"' "$t/apps/web/package.json" && grep -qF "import '@demo/theme/css';" "$t/apps/web/src/main.tsx"; then
    pass "$n: the SCOPE slot is applied to the app (@demo/web, its @demo/ui and @demo/theme dependencies, the @demo/theme/css import)"
  else fail "$n: web-react app not scoped"; fi
  [[ -f "$t/services/catalog/Makefile" && ! -e "$t/services/catalog/package.json" ]] \
    && pass "$n: the service is under services/catalog" || fail "$n: service not under services/catalog"
done
if grep -rIlE '<(REPO|SERVICE|PACKAGE|OWNER|SCOPE)>|repo-name|ds-scope' "$S7" "$S6" "$DN" "$WR" >/dev/null; then fail "eleven/six-unit trees, no-web-react and web-react-with-its-requirements trees: slot placeholders or literals left"; else pass "eleven/six-unit trees, no-web-react and web-react-with-its-requirements trees: no slot placeholder or literal left"; fi
# ---- the mobile app in the combined assembly: where it lands, how it is scoped, and that it moves nothing of the web apps or the design system
if [[ -d "$DM" && -f "$D/apps/mobile/package.json" && -f "$D/apps/mobile/app.json" && -f "$D/apps/mobile/index.ts" && ! -e "$D/apps/README.md" && ! -e "$D/packages/mobile" && ! -e "$D/apps/mobile/node_modules" ]] \
  && grep -q '"name": "@demo/mobile"' "$D/apps/mobile/package.json" && grep -q '"@demo/tokens": "workspace:\*"' "$D/apps/mobile/package.json" \
  && grep -q '"@demo/api-client": "workspace:\*"' "$D/apps/mobile/package.json" && grep -q '"react": "catalog:rn"' "$D/apps/mobile/package.json" \
  && grep -qF "from '@demo/tokens/json'" "$D/apps/mobile/src/ui/tokens.ts" && grep -qF -- "--filter @demo/tokens run build" "$D/apps/mobile/package.json"; then
  pass "combined assembly: the mobile app is at apps/mobile, scoped (@demo/mobile, @demo/tokens, @demo/api-client, the rn catalog), with no module README or script placed"
else fail "combined assembly: the mobile app is misplaced or not scoped"; fi
[[ ! -e "$D/scripts/mobile-react-native-check.sh" && ! -e "$D/scripts/mobile_react_native_check.py" && ! -e "$D/scripts/tests/mobile-react-native-selftest.sh" ]] \
  && pass "combined assembly: the mobile module's own check and selftest are not placed (exclude scripts/**)" || fail "combined assembly: a mobile module script was placed"
mv_out=""
for p in apps/web apps/web-vue packages/format packages/api-client packages/tokens packages/theme packages/ui apps/gallery; do
  diff -r "$DM/$p" "$D/$p" >/dev/null 2>&1 || mv_out+=" $p"
done
[[ -z "$mv_out" ]] && pass "combined assembly: adding mobile-react-native moves no file of the web apps, web-react's packages or the design system (every one is byte-identical to the assembly without it)" || fail "combined assembly: files moved by adding the mobile app:$mv_out"
diff <(cd "$DM" && find . -type f -not -path './apps/mobile/*' | sort) <(cd "$D" && find . -type f -not -path './apps/mobile/*' | sort) >/dev/null 2>&1 \
  && pass "combined assembly: the only files the mobile app adds are under apps/mobile (the root files differ only by content: catalog, inventory)" || fail "combined assembly: the mobile app adds files outside apps/mobile"
grep -q 'mobile' "$D/repo.yaml" && grep -q '{ id: "mobile", kind: "app", language: "ts", path: "apps/mobile" }' "$D/repo.yaml" \
  && pass "combined assembly: the generated repo.yaml lists the mobile unit (app, ts, apps/mobile)" || fail "combined assembly: repo.yaml has no mobile unit"
# ---- the Swift app (a make-driven app: no package.json, no pnpm workspace member): where it lands, and that it moves nothing of what it sits beside
SW="$tmp/repo-swift"; SWN="$tmp/repo-noswift"
expect "assemble monorepo-root + design-system + web-react + mobile-swift" 0 "slots remaining: 0" \
  A "$mods" --dest "$SW" --layout monorepo --module monorepo-root --module design-system --module web-react --module mobile-swift --slot REPO=demo-repo --slot SCOPE=demo
expect "assemble the same without mobile-swift" 0 "slots remaining: 0" \
  A "$mods" --dest "$SWN" --layout monorepo --module monorepo-root --module design-system --module web-react --slot REPO=demo-repo --slot SCOPE=demo
if [[ -f "$SW/apps/mobile-swift/Package.swift" && -f "$SW/apps/mobile-swift/Makefile" && -f "$SW/apps/mobile-swift/image.lock" && -x "$SW/apps/mobile-swift/gates/in-swift.sh" \
  && -f "$SW/.github/workflows/mobile-swift.yml" && ! -e "$SW/apps/mobile-swift/package.json" && ! -e "$SW/apps/README.md" ]]; then
  pass "swift assembly: the Swift package, its Makefile, image.lock and gate wrapper are at apps/mobile-swift (no package.json) and its workflow is at the root"
else fail "swift assembly: the Swift app is misplaced"; fi
[[ ! -e "$SW/scripts/mobile-swift-check.sh" && ! -e "$SW/scripts/mobile_swift_check.py" && ! -e "$SW/scripts/tests/mobile-swift-selftest.sh" && ! -e "$SW/scripts/module-files.txt" ]] \
  && pass "swift assembly: the module's own check, file list and selftest are not placed (exclude scripts/**)" || fail "swift assembly: a mobile-swift module script was placed"
mv_out=""
for p in apps/web apps/gallery packages/format packages/api-client packages/tokens packages/theme packages/ui; do
  diff -r "$SWN/$p" "$SW/$p" >/dev/null 2>&1 || mv_out+=" $p"
done
[[ -z "$mv_out" ]] && pass "swift assembly: adding mobile-swift moves no file of the web app, web-react's packages or the design system (byte-identical to the assembly without it)" || fail "swift assembly: files moved by adding the Swift app:$mv_out"
diff <(cd "$SWN" && find . -type f | sort) <(cd "$SW" && find . -type f -not -path './apps/mobile-swift/*' -not -path './.github/workflows/mobile-swift.yml' | sort) >/dev/null 2>&1 \
  && pass "swift assembly: the only files the Swift app adds are under apps/mobile-swift and its one workflow" || fail "swift assembly: the Swift app adds files outside apps/mobile-swift"
grep -qF '{ id: "mobile-swift", kind: "app", language: "swift", path: "apps/mobile-swift" }' "$SW/repo.yaml" \
  && pass "swift assembly: the generated repo.yaml lists the Swift unit (app, swift, apps/mobile-swift)" || fail "swift assembly: repo.yaml has no mobile-swift unit"
# ---- the Flutter app (a make-driven app, language dart): root + the app only, no slot; where it lands and that its workflow is placed once
FL="$tmp/repo-flutter"; FLN="$tmp/repo-noflutter"
expect "assemble monorepo-root + mobile-flutter (no slot but REPO)" 0 "slots remaining: 0" \
  A "$mods" --dest "$FL" --layout monorepo --module monorepo-root --module mobile-flutter --slot REPO=demo-repo
expect "assemble monorepo-root alone (the baseline of the Flutter assembly)" 0 "slots remaining: 0" \
  A "$mods" --dest "$FLN" --layout monorepo --module monorepo-root --slot REPO=demo-repo
if [[ -f "$FL/apps/mobile-flutter/Makefile" && -f "$FL/apps/mobile-flutter/image.lock" && -f "$FL/.github/workflows/mobile-flutter.yml" && ! -e "$FL/apps/mobile-flutter/package.json" && ! -e "$FL/apps/README.md" ]]; then
  pass "flutter assembly: the Flutter app, its Makefile and image.lock are at apps/mobile-flutter (no package.json) and its workflow is at the root, once"
else fail "flutter assembly: the Flutter app is misplaced"; fi
[[ "$(find "$FL" -name 'mobile-flutter.yml' | wc -l | tr -d ' ')" == 1 && ! -e "$FL/scripts/mobile-flutter-check.sh" && ! -e "$FL/scripts/module-files.txt" && ! -e "$FL/scripts/tests/mobile-flutter-selftest.sh" ]] \
  && pass "flutter assembly: the workflow lands exactly once and the module's own check, file list and selftest are not placed (exclude scripts/**)" || fail "flutter assembly: workflow count or a module script placed"
diff <(cd "$FLN" && find . -type f | sort) <(cd "$FL" && find . -type f -not -path './apps/mobile-flutter/*' -not -path './.github/workflows/mobile-flutter.yml' | sort) >/dev/null 2>&1 \
  && pass "flutter assembly: the only files the Flutter app adds are under apps/mobile-flutter and its one workflow" || fail "flutter assembly: the Flutter app adds files outside apps/mobile-flutter"
grep -qF '{ id: "mobile-flutter", kind: "app", language: "dart", path: "apps/mobile-flutter" }' "$FL/repo.yaml" \
  && pass "flutter assembly: the generated repo.yaml lists the Flutter unit (app, dart, apps/mobile-flutter)" || fail "flutter assembly: repo.yaml has no mobile-flutter unit"
# ---- the Oracle database (check-fast is the static check; `test` is the manual live lane, never in CI)
OR="$tmp/repo-oracle"
expect "assemble monorepo-root + db-oracle (no slot but REPO)" 0 "slots remaining: 0" \
  A "$mods" --dest "$OR" --layout monorepo --module monorepo-root --module db-oracle --slot REPO=demo-repo
if [[ -f "$OR/oracle/compose.yml" && -f "$OR/oracle/image.lock" && -f "$OR/scripts/oracle-check.sh" && -f "$OR/oracle/Makefile" && ! -e "$OR/module.json" ]]; then
  pass "oracle assembly: the unit is at oracle/ with its Makefile, and the check and live scripts are at scripts/"
else fail "oracle assembly: the Oracle unit is misplaced"; fi
grep -qF '{ id: "oracle", kind: "database", language: "oracle", path: "oracle" }' "$OR/repo.yaml" \
  && pass "oracle assembly: the generated repo.yaml lists the Oracle unit (database, oracle, oracle)" || fail "oracle assembly: repo.yaml has no oracle unit"
expect "settings check GREEN on the assembled tree ${OR##*/} (check-fast of the unit is the static check), no manual edit" 0 "^OK monorepo-settings-check" check "$OR"
out="$("$py" -B "$OR/scripts/monorepo-ci-matrix.py" "$OR" 2>/dev/null)"
[[ "$out" == '{"include":[{"id":"oracle","path":"oracle","kind":"database","language":"oracle","targets":"verify"}]}' ]] \
  && pass "oracle assembly: the CI matrix has one leg for the unit that asks verify only (the live lane, the test target, which pulls the vendor image, is never asked)" || fail "oracle assembly: matrix is $out"
# ---- the Pulsar broker (verify = check-fast + the hermetic selftest + the live run on a real broker; `test` is hermetic, not a gated lane) and the resilience patterns (no unit)
PU="$tmp/repo-pulsar"
expect "assemble monorepo-root + broker-pulsar + resilience-patterns (no slot but REPO)" 0 "slots remaining: 0" \
  A "$mods" --dest "$PU" --layout monorepo --module monorepo-root --module broker-pulsar --module resilience-patterns --slot REPO=demo-repo
if [[ -f "$PU/pulsar/compose.yml" && -f "$PU/pulsar/image.lock" && -f "$PU/scripts/pulsar-check.sh" && -f "$PU/scripts/pulsar-live.sh" && -f "$PU/pulsar/Makefile" && ! -e "$PU/module.json" ]]; then
  pass "pulsar assembly: the unit is at pulsar/ with its Makefile, and the check and live scripts are at scripts/"
else fail "pulsar assembly: the Pulsar unit is misplaced"; fi
[[ -d "$PU/resilience" && -f "$PU/scripts/resilience-patterns-check.sh" ]] \
  && pass "resilience assembly: the patterns are under resilience/ and their check is at scripts/ (a patterns module declares no unit)" || fail "resilience assembly: the patterns module is misplaced"
grep -qF '{ id: "pulsar", kind: "broker", language: "pulsar", path: "pulsar" }' "$PU/repo.yaml" \
  && pass "pulsar assembly: the generated repo.yaml lists the Pulsar unit (broker, pulsar, pulsar)" || fail "pulsar assembly: repo.yaml has no pulsar unit"
expect "settings check GREEN on the assembled tree ${PU##*/}, no manual edit" 0 "^OK monorepo-settings-check" check "$PU"
out="$("$py" -B "$PU/scripts/monorepo-ci-matrix.py" "$PU" 2>/dev/null)"
[[ "$out" == '{"include":[{"id":"pulsar","path":"pulsar","kind":"broker","language":"pulsar","targets":"verify"}]}' ]] \
  && pass "pulsar assembly: the CI matrix has one leg for the unit that asks verify (check-fast + the hermetic selftest; the live run is `make live`, never in the leg)" || fail "pulsar assembly: matrix is $out"
"$py" - "$D" "$G" "$S7" "$WR" <<'E' && pass "one root package.json with packageManager, one pnpm-workspace.yaml, no lockfile shipped (it is generated by make lock), all at the root" || fail "root files: see above"
import os, sys, json
bad = []
for root in sys.argv[1:]:
    found = {"package.json": [], "pnpm-workspace.yaml": [], "pnpm-lock.yaml": [], "tsconfig.base.json": []}
    for d, _, fs in os.walk(root):
        for f in fs:
            if f in found:
                found[f].append(os.path.relpath(os.path.join(d, f), root))
    pms = [p for p in found["package.json"] if "packageManager" in json.load(open(os.path.join(root, p)))]
    if pms != ["package.json"]: bad.append("%s: packageManager in %s" % (root, pms))
    if found["pnpm-workspace.yaml"] != ["pnpm-workspace.yaml"]: bad.append("%s: workspace files %s" % (root, found["pnpm-workspace.yaml"]))
    if found["pnpm-lock.yaml"] != []: bad.append("%s: lockfiles %s" % (root, found["pnpm-lock.yaml"]))
    if found["tsconfig.base.json"] != ["tsconfig.base.json"]: bad.append("%s: tsconfig.base.json %s" % (root, found["tsconfig.base.json"]))
for b in bad: print("  " + b)
sys.exit(1 if bad else 0)
E
# the root .gitignore is monorepo-root's alone: no service contributes to it any more
cmp -s "$S7/.gitignore" "$mods/monorepo-root/.gitignore" && pass "root .gitignore is monorepo-root's file, byte for byte (the services' .gitignore are unit files)" || fail "root .gitignore differs from monorepo-root's"
for u in catalog catalog-worker billing invoices; do
  [[ -f "$S7/services/$u/.gitignore" ]] && pass "services/$u/.gitignore is the service's own" || fail "services/$u/.gitignore missing"
done

# ---- per-unit files belong to the unit: nothing of a service at the repository root
bad_root=""
for p in AGENTS.md CODEOWNERS registries .prod docs/RUNBOOK.md scripts/verify-standard.sh scripts/coverage-floors.txt; do [[ -e "$S7/$p" ]] && bad_root+=" $p"; done
[[ -z "$bad_root" ]] && pass "no service file at the repository root (AGENTS.md, CODEOWNERS, registries/, .prod/, verify-standard.sh ...)" || fail "service files at the root:$bad_root"
# the one per-unit exception: service-python's workflow. The root's .github always holds the root workflow
# (workflows/monorepo-ci.yml); with a python unit it holds exactly that and workflows/python-unit.yml, without one
# exactly workflows/monorepo-ci.yml
for t in "$S7" "$S6" "$D"; do
  gh_msg="$(github_root_ok "$t" 1)" && pass "${t##*/}: the root .github holds exactly workflows/monorepo-ci.yml and workflows/python-unit.yml (a python unit is present)" || fail "${t##*/}: root .github" "$gh_msg"
done
gh_msg="$(github_root_ok "$G" 0)" && pass "repo-go: the root .github holds exactly workflows/monorepo-ci.yml (no python unit)" || fail "repo-go: root .github" "$gh_msg"
miss=""
for u in catalog catalog-worker; do for p in AGENTS.md CODEOWNERS .github/workflows/pr.yaml registries/waivers.yaml .prod/context/change-plan.yaml scripts/verify-standard.sh docs/RUNBOOK.md; do [[ -f "$S7/services/$u/$p" ]] || miss+=" $u:$p"; done; done
for p in registries/waivers.yaml .gitignore; do [[ -f "$S7/services/billing/$p" ]] || miss+=" billing:$p"; done
[[ -z "$miss" ]] && pass "each service's own files are under services/<id>/" || fail "service files missing under services/<id>:$miss"
# nothing of one service inside another's directory
"$py" - "$S7" <<'E' && pass "no unit's directory mentions another unit's id (paths and contents)" || fail "cross-unit mention: see above"
import os, re, sys
root = sys.argv[1]
ids = ["catalog", "catalog-worker", "billing", "invoices"]
bad = []
for me in ids:
    for other in ids:
        if other == me: continue
        # an id is a whole word: neighbours in [a-z0-9_-] make it part of another name (catalog vs catalog-worker)
        rx = re.compile(rb"(?<![a-z0-9_-])" + re.escape(other.encode()) + rb"(?![a-z0-9_-])")
        for d, _, fs in os.walk(os.path.join(root, "services", me)):
            for f in fs:
                p = os.path.join(d, f)
                if rx.search(os.path.relpath(p, root).encode()) or rx.search(open(p, "rb").read()):
                    bad.append("%s mentions %s: %s" % (me, other, os.path.relpath(p, root)))
for b in bad[:20]: print("  " + b)
sys.exit(1 if bad else 0)
E

# ---- repo.yaml written by the assembler: the services (instances), the database, the five packages and the app (declared units)
inv_ok() { "$py" - "$1" <<'E'
import sys, yaml
got = sorted((u["id"], u["kind"], u["language"], u["path"]) for u in yaml.safe_load(open(sys.argv[1]))["units"])
want = sorted([("db", "database", "sql", "db"), ("tokens", "package", "ts", "packages/tokens"),
               ("theme", "package", "ts", "packages/theme"), ("ui", "package", "ts", "packages/ui"),
               ("format", "package", "ts", "packages/format"), ("api-client", "package", "ts", "packages/api-client"),
               ("web", "app", "ts", "apps/web"), ("gallery", "app", "ts", "apps/gallery"), ("billing", "service", "rust", "services/billing"),
               ("invoices", "service", "python", "services/invoices"), ("catalog", "service", "go", "services/catalog"),
               ("catalog-worker", "service", "go", "services/catalog-worker")])
for g in got:
    if g not in want: print("  unexpected", g)
for w in want:
    if w not in got: print("  missing", w)
sys.exit(0 if got == want else 1)
E
}
inv_ok "$S7/repo.yaml" && pass "repo.yaml lists exactly twelve units: db, tokens, theme, ui, format, api-client, web, gallery, billing, invoices, catalog, catalog-worker (id, kind, language, path)" || fail "repo.yaml units differ"

# ---- the root module's settings check on the assembled trees: no manual edit anywhere, the assembler wrote
# every entry (the design-system packages are declared units)
# The trees with JS packages (the design-system) have no lockfile until `make lock` has run: exactly ONE finding,
# lockfile-missing, and GREEN once a lockfile exists. The lockfile here is written by hand (minimal; the check only tests
# that the file exists and never parses it), so this proves the rule's presence test, NOT pnpm's acceptance of it (the
# network section below proves that with the generated lockfile). S6 has no JS package: GREEN with no lockfile.
expect "settings check GREEN on the assembled tree ${S6##*/} (no JS package, so no lockfile needed), no manual edit" 0 "^OK monorepo-settings-check" check "$S6"
expect "settings check GREEN on the assembled tree ${FL##*/} (no JS package, so no lockfile needed), no manual edit" 0 "^OK monorepo-settings-check" check "$FL"
for t in "$S7" "$D" "$G" "$DN" "$WR" "$SW"; do
  out="$(check "$t" 2>&1)"; rc=$?; found="$(grep -E '^[^ :]+:[0-9]+: ' <<<"$out")"
  if [[ $rc -eq 1 && "$found" == "pnpm-lock.yaml:1: lockfile-missing "* && $(wc -l <<<"$found") -eq 1 ]]; then
    pass "settings check on the fresh assembled tree ${t##*/}: exactly ONE finding, lockfile-missing"
  else fail "settings check on the fresh assembled tree ${t##*/}: exactly ONE finding, lockfile-missing" "exit $rc: $(head -c 300 <<<"$out")"; fi
  cp -R "$t" "$tmp/lk-${t##*/}"; minlock "$tmp/lk-${t##*/}"
  expect "settings check GREEN on the assembled tree ${t##*/} once a (hand-written) lockfile exists, no other edit" 0 "^OK monorepo-settings-check" check "$tmp/lk-${t##*/}"
done

# ---- make -n check-fast at the root, and the unit list it runs (no toolchain is started)
out="$(make --no-print-directory -n -C "$S7" check-fast 2>&1)"   # GNU make 4 prints Entering/Leaving directory with -C
[[ "$(grep -n . <<<"$out" | sed -n 1p | cut -d: -f2-)" == "bash scripts/monorepo-settings-check.sh" && "$(grep -n . <<<"$out" | sed -n 2p | cut -d: -f2-)" == "bash scripts/monorepo-run.sh check-fast" ]] \
  && pass "root make -n check-fast shows the settings check first, then the unit runner" || fail "root make -n check-fast order" "$out"
units="$("$py" -B "$S7/scripts/monorepo_check.py" units "$S7" check-fast 2>&1)"
"$py" - "$units" <<'E' && pass "check-fast covers the four services (billing, catalog, catalog-worker, invoices), the five TS packages (tokens, theme, ui, format, api-client) and the two TS apps (web, gallery): the type check; only db has none; twelve units listed" || fail "check-fast unit list wrong: $units"
import sys
rows = [l.split("\t") for l in sys.argv[1].splitlines() if l]
has = sorted(r[0] for r in rows if r[3] == "1")
sys.exit(0 if has == ["api-client", "billing", "catalog", "catalog-worker", "format", "gallery", "invoices", "theme", "tokens", "ui", "web"] and all(r[5] == "typecheck" for r in rows if r[1] in ("package", "app")) and {r[0] for r in rows} == {"db", "theme", "tokens", "ui", "format", "api-client", "web", "gallery", "billing", "invoices", "catalog", "catalog-worker"} else 1)
E
# `verify`: the five TS packages and the TS app carry the derived verify (type check, then tests) as present and mandatory
uver="$("$py" -B "$S7/scripts/monorepo_check.py" units "$S7" verify 2>&1)"
"$py" - "$uver" <<'E' && pass "units verify lists the five TS packages and the apps web and gallery with verify present and mandatory (scripts typecheck then test), db without it" || fail "units verify list wrong: $uver"
import sys
rows = {l.split("\t")[0]: l.split("\t") for l in sys.argv[1].splitlines() if l}
ts = ("tokens", "theme", "ui", "format", "api-client", "web", "gallery")
sys.exit(0 if all(rows[k][1] == ("app" if k in ("web", "gallery") else "package") and rows[k][3] == "1" and rows[k][4] == "1" and rows[k][5] == "typecheck,test" for k in ts) and rows["db"][3] == "0" else 1)
E
# mutation: the type-check script removed from one REAL package of the assembled tree (the control is the GREEN S7 check)
# (the assembled tree has no lockfile: the generated one is not shipped, so a minimal one is written, as the root suite does)
cp -R "$S7" "$tmp/s7-tc-ctl"
printf "lockfileVersion: '9.0'\n\nsettings:\n  autoInstallPeers: true\n  excludeLinksFromLockfile: false\n\nimporters:\n\n  .: {}\n" > "$tmp/s7-tc-ctl/pnpm-lock.yaml"
expect "control: the settings check on a copy of the assembled tree S7 with a minimal lockfile is OK (every TS package has its typecheck script)" 0 "^OK monorepo-settings-check" check "$tmp/s7-tc-ctl"
# lock-integrity (root pnpm-lock.yaml): GREEN with sha512 on every package entry; RED on an entry with no integrity and on a sha1 one
# (a stripped or weak hash lets a tampered tarball install). The lockfiles are hand-written fixtures, only `packages:` is read.
lkint() { # $1 dir  $2 integrity line (empty = none)
  cp -R "$tmp/s7-tc-ctl" "$1"
  { printf "lockfileVersion: '9.0'\n\nimporters:\n\n  .: {}\n\npackages:\n\n  zod@4.6.7:\n    resolution: {%s}\n" "$2"; } > "$1/pnpm-lock.yaml"; }
# `check` is settings-check (the rules a hand-built tree can meet); `scopechk` is the STRICT `scope` subcommand the unit runner runs before every
# target (it adds scope-unscoped and the missing pin, for a tree that opted into scoping).
scopechk() { "$py" -B "$1/scripts/monorepo_check.py" scope "$1"; }
SCOPE_CMD=check
scopecase() { # name rule-pattern  edit-python  [file-relative-to-tree]  -> a copy of the control with ONE edit, expected RED
  local n="$1" pat="$2" py_edit="$3" file="${4:-packages/format/package.json}" t="$tmp/sc-$scrg-$RANDOM$RANDOM"
  cp -R "$tmp/s7-tc-ctl" "$t"
  "$py" -c 'import json,sys;p=sys.argv[1];d=json.load(open(p));exec(sys.argv[2]);json.dump(d,open(p,"w"),indent=2)' "$t/$file" "$py_edit" \
    && expect "$n" 1 "$pat" "$SCOPE_CMD" "$t" || fail "$n: could not apply the edit"
}
unscope_all() { "$py" - "$1" <<'PYE'
import json,glob,os,sys
r=sys.argv[1]
for p in glob.glob(r+"/*/*/package.json"):
    d=json.load(open(p))
    d["name"]=d["name"].replace("@demo/","")
    for k in ("dependencies","devDependencies","peerDependencies","optionalDependencies"):
        if k in d: d[k]={n.replace("@demo/",""):v for n,v in d[k].items()}
    json.dump(d,open(p,"w"),indent=2)
PYE
}
# The scope/lock-integrity cases below only READ s7-tc-ctl (each copies it), so they run in five forked regions D1..D5 (perf), side by side with C and L;
# scopecase names its copy by region (scrg) because forked children share one RANDOM sequence.
region_d1() {
scrg=d1
lkint "$tmp/s7-lk-ok" "integrity: sha512-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=="
expect "lock-integrity control: a root lockfile whose package has a sha512 integrity raises no lock-integrity finding" 0 "^OK monorepo-settings-check" check "$tmp/s7-lk-ok"
lkint "$tmp/s7-lk-none" ""
expect "mutation: a package entry with no integrity: the settings check is RED lock-integrity" 1 "pnpm-lock.yaml:1: lock-integrity package zod@4.6.7" check "$tmp/s7-lk-none"
lkint "$tmp/s7-lk-sha1" "integrity: sha1-AAAAAAAAAAAAAAAAAAAAAAAAAAA="
expect "mutation: a package entry with a sha1 integrity: the settings check is RED lock-integrity" 1 "pnpm-lock.yaml:1: lock-integrity package zod@4.6.7" check "$tmp/s7-lk-sha1"
expect "scope control: the assembled tree ships a root .npmrc pinning @demo and is GREEN" 0 "^OK monorepo-settings-check" check "$tmp/s7-tc-ctl"
grep -q '^@demo:registry=https://' "$tmp/s7-tc-ctl/.npmrc" && pass "scope control: .npmrc carries the @demo registry pin" || fail "scope control: .npmrc has no @demo pin"
scopecase "mutation: an internal dep with a ^1.0.0 range: RED internal-dep-range" "apps/web/package.json:[0-9]+: internal-dep-range dependencies @demo/ui" \
  'd["dependencies"]["@demo/ui"]="^1.0.0"' apps/web/package.json
scopecase "mutation: an internal dep through catalog: RED internal-dep-range" "apps/web/package.json:[0-9]+: internal-dep-range dependencies @demo/ui" \
  'd["dependencies"]["@demo/ui"]="catalog:"' apps/web/package.json
}
region_d2() {
scrg=d2
SCOPE_CMD=scopechk
scopecase "mutation: an unscoped internal package: RED scope-unscoped (strict scope)" "packages/format/package.json:1: scope-unscoped internal package 'format'" 'd["name"]="format"'
SCOPE_CMD=check
scopecase "mutation: a second internal scope: RED scope-mixed" "scope-mixed internal packages use 2 scopes" 'd["name"]="@other/format"'
SCOPE_CMD=scopechk
scopecase "mutation: a dependency inside the internal scope with no workspace package: RED workspace-dangling (strict scope)" "workspace-dangling dependencies @demo/ghost" \
  'd["dependencies"]["@demo/ghost"]="1.0.0"' apps/web/package.json
scopecase "mutation: workspace:* naming no package: RED workspace-dangling (strict scope)" "workspace-dangling dependencies leftpad" 'd["dependencies"]["leftpad"]="workspace:*"' apps/web/package.json
SCOPE_CMD=check
scopecase "mutation: a postinstall script in a workspace package: RED install-script" "packages/format/package.json:[0-9]+: install-script scripts.postinstall" 'd["scripts"]["postinstall"]="node x.js"'
}
region_d3() {
scrg=d3
t="$tmp/sc-nopin"; cp -R "$tmp/s7-tc-ctl" "$t"; rm "$t/.npmrc"
expect "mutation: no .npmrc (the scope pin is missing): RED scope-pin (strict scope)" 1 "\.npmrc:1: scope-pin internal scope @demo is not pinned" scopechk "$t"
expect "mutation: no .npmrc: the unit runner stops before any unit runs (make check-fast / verify)" 1 "the scope check failed.*no unit ran" bash "$t/scripts/monorepo-run.sh" check-fast
expect "control: the settings check alone does not judge a tree with scoped members and no .npmrc (the hand-built trees of the root suite)" 0 "^OK monorepo-settings-check" check "$t"
t="$tmp/sc-allunscoped"; cp -R "$tmp/s7-tc-ctl" "$t"; rm "$t/.npmrc"; unscope_all "$t"
expect "mutation (p155): an all-unscoped multi-package workspace with no .npmrc: RED scope-unscoped (strict scope, always)" 1 "scope-unscoped internal package 'format'" scopechk "$t"
expect "mutation (p155): the same tree: the unit runner stops before any unit runs" 1 "the scope check failed.*no unit ran" bash "$t/scripts/monorepo-run.sh" check-fast
t="$tmp/sc-single"; cp -R "$tmp/s7-tc-ctl" "$t"; rm "$t/.npmrc"; unscope_all "$t"
for m in "$t"/*/*; do [ "${m%/packages/format}" = "$m" ] && [ -f "$m/package.json" ] && rm -rf "$m"; done
expect "control (p155): a single-member unscoped workspace with no .npmrc has no internal package set: the strict scope rule does not apply" 0 "" scopechk "$t"
}
region_d4() {
scrg=d4
for v in 'registry=https://evil.example/' '@demo:registry=http://registry.example/' '@demo:registry=${REG}' '//registry.npmjs.org/:_authToken=abc' '@demo:registry=https://registry.npmjs.org/'$'\n''@demo:registry=https://other.example/'; do
  t="$tmp/sc-npmrc-$RANDOM"; cp -R "$tmp/s7-tc-ctl" "$t"; printf '%s\n' "$v" >> "$t/.npmrc"
  expect "mutation: .npmrc gains ${v%%$'\n'*}: RED (supply-override, or scope-pin for a repeated pin)" 1 "\.npmrc:[0-9]+: (supply-override|scope-pin)" check "$t"
done
}
region_d5() {
scrg=d5
t="$tmp/sc-lkbuild"; cp -R "$tmp/s7-tc-ctl" "$t"
printf "lockfileVersion: '9.0'\n\nimporters:\n\n  .: {}\n\npackages:\n\n  evilbuild@1.0.0:\n    resolution: {integrity: sha512-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==}\n    requiresBuild: true\n" > "$t/pnpm-lock.yaml"
expect "mutation: a locked dependency that runs an install script and is not allowlisted: RED install-script" 1 "pnpm-lock.yaml:1: install-script package evilbuild " check "$t"
"$py" - "$t/pnpm-workspace.yaml" <<'E'
import re,sys
p=sys.argv[1]; s=open(p).read()
s=s.replace("onlyBuiltDependencies: []", "onlyBuiltDependencies:\n  - evilbuild # reason: fixture, allowlisted on purpose")
open(p,"w").write(s)
E
expect "control: the same locked build dependency IS allowlisted in onlyBuiltDependencies: no install-script finding" 0 "^OK monorepo-settings-check" check "$t"
# the mutation proof of the rule itself: with the workspace-protocol rule dropped from a COPY of the checker, the same ^1.0.0 fixture no longer
# reports internal-dep-range (the case above would go RED), so the case is not vacuous.
t="$tmp/sc-mut"; cp -R "$tmp/s7-tc-ctl" "$t"
"$py" -c 'import json,sys;p=sys.argv[1];d=json.load(open(p));d["dependencies"]["@demo/ui"]="^1.0.0";json.dump(d,open(p,"w"),indent=2)' "$t/apps/web/package.json"
sed -i.bak 's/if name in names and ver != "workspace:\*":/if False:/' "$t/scripts/monorepo_check.py" && rm -f "$t/scripts/monorepo_check.py.bak"
mut_out="$(check "$t" 2>&1 || true)"
b0=$bad
if grep -q 'if False:' "$t/scripts/monorepo_check.py" && ! grep -q 'internal-dep-range' <<<"$mut_out"; then pass "mutant: the workspace-protocol rule dropped: the ^1.0.0 fixture no longer reports internal-dep-range (the guarding case goes RED)"
else fail "mutant: dropping the workspace-protocol rule still reports internal-dep-range, or the edit changed nothing"; fi
if (( bad == b0 )); then echo "MUTATION-RED: workspace-protocol rule dropped"; fi
for tsp in format tokens; do
  cp -R "$tmp/s7-tc-ctl" "$tmp/s7-no-tc-$tsp"
  jedit_pkg() { "$py" -c 'import json,sys;p=sys.argv[1];d=json.load(open(p));del d["scripts"]["typecheck"];json.dump(d,open(p,"w"),indent=2)' "$1"; }
  jedit_pkg "$tmp/s7-no-tc-$tsp/packages/$tsp/package.json" \
    && expect "mutation: typecheck removed from the real package $tsp: the settings check is RED naming the unit and the script" 1 "packages/$tsp/package.json:1: unit-target unit $tsp: package.json has no .typecheck. script" check "$tmp/s7-no-tc-$tsp" \
    || fail "mutation: could not remove typecheck from $tsp"
done
}
fk_child D1 region_d1; fk_child D2 region_d2; fk_child D3 region_d3; fk_child D4 region_d4; fk_child D5 region_d5
# the `test` target: the two web-react packages and the app list with the target present and mandatory (what `make test` at the root runs for them)
utest="$("$py" -B "$S7/scripts/monorepo_check.py" units "$S7" test 2>&1)"
"$py" - "$utest" <<'E' && pass "units test lists format, api-client (package) and web (app) with the test target present (the `test` target runs the test script)" || fail "units test list wrong: $utest"
import sys
rows = {l.split("\t")[0]: l.split("\t") for l in sys.argv[1].splitlines() if l}
sys.exit(0 if all(k in rows and rows[k][1] == "package" and rows[k][2] == "packages/" + k and rows[k][3] == "1" for k in ("format", "api-client")) \
         and "web" in rows and rows["web"][1] == "app" and rows["web"][2] == "apps/web" and rows["web"][3] == "1" else 1)
E
utest="$("$py" -B "$WR/scripts/monorepo_check.py" units "$WR" test 2>&1)"
"$py" - "$utest" <<'E' && pass "web-react with what it requires (root + design-system): units test lists exactly the five packages and the apps web and gallery, each with the test target" || fail "web-react-with-requirements units test list wrong: $utest"
import sys
rows = [l.split("\t") for l in sys.argv[1].splitlines() if l]
sys.exit(0 if sorted((r[0], r[1], r[3]) for r in rows) == [("api-client", "package", "1"), ("format", "package", "1"), ("gallery", "app", "1"), ("theme", "package", "1"), ("tokens", "package", "1"), ("ui", "package", "1"), ("web", "app", "1")] else 1)
E

# ---- .gitignore: the service's anchored patterns follow the service into services/<id>/
if command -v git >/dev/null 2>&1; then
  out="$(gitignore_ok "$S7" 2>&1)" && pass ".gitignore: the four anchored patterns ignore services/<id>/... for both go instances, and nothing at the repository root" || fail ".gitignore anchoring" "$out"
else skip ".gitignore check-ignore cases" "git is not installed"; fi

# ---- db-postgres in the assembled tree: its files, and its hermetic gate resolves its own paths there
miss=""
for p in db/image.lock db/compose.yml db/README.md db/bootstrap/README.md scripts/db-pin-check.sh scripts/db_pin_compose.py scripts/tests/db-pin-check-selftest.sh; do [[ -f "$S7/$p" ]] || miss+=" $p"; done
[[ -z "$miss" && ! -e "$S7/db/db" && ! -e "$S7/README.md" ]] && pass "db-postgres lands at db/ (its README is db/README.md, none at the repository root) and scripts/" || fail "db-postgres files misplaced:$miss"
expect "db-postgres: db-pin-check.sh runs in the assembled tree (no Docker) and finds db/image.lock" 0 "^OK db-pin-check" \
  env PATH="$(dirname "$(command -v "$py")"):$PATH" bash "$S7/scripts/db-pin-check.sh" "$S7/db/image.lock" --compose "$S7/db/compose.yml" "$S7/db/compose.timescale.yml"
expect "db-postgres: db-pin-check.sh finds its default lock ($here/../db/image.lock)" 0 "^OK db-pin-check" \
  env PATH="$(dirname "$(command -v "$py")"):$PATH" bash "$S7/scripts/db-pin-check.sh"

# ---- F4: every dependency is catalog:, and the catalog holds exact versions.
# DECISION (a): "a catalog entry used by no package is an error" holds only for an assembly that contains EVERY module that owns
# packages and apps (design-system and web-react: $D, $G, $S7), because the one root catalog is written for all of them. In a smaller
# assembly (no web-react) the entries fast-check and zod are legitimately unused (the design-system's gallery uses the browser runner, the scanner, the bundler and its plugin), and the settings check has no unused-catalog
# rule: that case is pinned below on $DN, so the difference between the two is explicit rather than a deleted check.
"$py" - "$D" <<'E' && pass "design-system and web-react packages and the web app hold only catalog: / workspace:*; the catalog holds exact versions, covers every one, and every entry is used (assembly with every package-owning module)" || fail "catalog invariant"
import sys, os, json, glob, re, yaml
root = sys.argv[1]
_ws = yaml.safe_load(open(root + "/pnpm-workspace.yaml"))
cat = _ws["catalog"]
named_cats = _ws.get("catalogs") or {}
used_named = set()
names, bad = set(), []
manifests = sorted(glob.glob(root + "/packages/*/package.json") + glob.glob(root + "/apps/*/package.json"))
if not any("/apps/" in m for m in manifests): bad.append("no app manifest found: the invariant must read apps/*/package.json too")
for p in manifests:
    d = json.load(open(p))
    for f in ("dependencies", "devDependencies", "peerDependencies", "optionalDependencies"):
        for k, v in d.get(f, {}).items():
            if v == "catalog:": names.add(k)
            elif isinstance(v, str) and v.startswith("catalog:") and v[8:] in named_cats: used_named.add((v[8:], k))   # a NAMED catalog (web-vue's typescript: catalog:ts6)
            elif v != "workspace:*": bad.append("%s %s=%s" % (p, k, v))
for k in sorted(names):
    if not re.fullmatch(r"\d+\.\d+\.\d+", str(cat.get(k))): bad.append("catalog %s=%r is not an exact version" % (k, cat.get(k)))
# the entries only the web-vue module's app uses: unused in an assembly without web-vue, exactly as fast-check and zod are without web-react
VUE_ONLY = ['@testing-library/vue', '@vitejs/plugin-vue', '@vue/compiler-sfc', '@vue/eslint-config-typescript', '@vue/test-utils', 'eslint', 'eslint-plugin-vue', 'typescript-eslint', 'vue', 'vue-eslint-parser', 'vue-tsc']
for c, ent in named_cats.items():
    for k, v in ent.items():
        if not re.fullmatch(r"\d+\.\d+\.\d+", str(v)): bad.append("named catalog %s: %s=%r is not an exact version" % (c, k, v))
        if (c, k) not in used_named and os.path.isdir(root + "/apps/" + ("mobile" if c == "rn" else "web-vue")): bad.append("named catalog entry %s/%s is used by no package" % (c, k))
# the entries only the mobile module's app uses: unused in an assembly without it, the same way
MOBILE_ONLY = ['@babel/core', '@react-native/eslint-plugin', '@react-native/jest-preset', '@testing-library/react-native', '@types/jest', 'babel-preset-expo', 'eslint-plugin-react-hooks', 'expo', 'expo-build-properties', 'expo-secure-store', 'expo-system-ui', 'jest', 'jest-expo', 'react-native', 'react-native-safe-area-context', 'react-server-dom-webpack', 'test-renderer']
for k in cat:
    if k in MOBILE_ONLY and not os.path.isdir(root + "/apps/mobile"): continue
    if k in VUE_ONLY and not os.path.isdir(root + "/apps/web-vue"): continue
    if k not in names: bad.append("catalog entry %s is used by no package" % k)
for b in bad: print("  " + b)
sys.exit(1 if bad or not names else 0)
E
"$py" - "$DN" <<'E' && pass "assembly WITHOUT web-react: the catalog entries used by no package are exactly fast-check, zod and the entries only the web-vue and mobile apps use (the gallery of the design-system uses the browser runner, the scanner, the bundler and its plugin) (accepted: the settings check has no unused-catalog rule; the invariant above needs web-react)" || fail "catalog in the assembly without web-react"
import sys, json, glob, yaml
root = sys.argv[1]
cat = yaml.safe_load(open(root + "/pnpm-workspace.yaml"))["catalog"]
names = set()
for p in glob.glob(root + "/packages/*/package.json") + glob.glob(root + "/apps/*/package.json"):
    d = json.load(open(p))
    for f in ("dependencies", "devDependencies", "peerDependencies", "optionalDependencies"):
        names.update(k for k, v in d.get(f, {}).items() if v == "catalog:")
unused = sorted(k for k in cat if k not in names)
print("  unused:", unused)
# without web-vue and mobile the entries only their apps use are unused too (the same lists as the invariant above)
VUE_ONLY = ['@testing-library/vue', '@vitejs/plugin-vue', '@vue/compiler-sfc', '@vue/eslint-config-typescript', '@vue/test-utils', 'eslint', 'eslint-plugin-vue', 'typescript-eslint', 'vue', 'vue-eslint-parser', 'vue-tsc']
MOBILE_ONLY = ['@babel/core', '@react-native/eslint-plugin', '@react-native/jest-preset', '@testing-library/react-native', '@types/jest', 'babel-preset-expo', 'eslint-plugin-react-hooks', 'expo', 'expo-build-properties', 'expo-secure-store', 'expo-system-ui', 'jest', 'jest-expo', 'react-native', 'react-native-safe-area-context', 'react-server-dom-webpack', 'test-renderer']
sys.exit(0 if unused == sorted(["fast-check", "zod"] + VUE_ONLY + MOBILE_ONLY) else 1)
E

expect "root Makefile: make -n lock runs pnpm install --lockfile-only --ignore-scripts" 0 "pnpm install --lockfile-only --ignore-scripts" make -n -C "$S7" lock
expect "root Makefile: make -n lock-check runs the frozen, lockfile-only, offline install" 0 "pnpm install --frozen-lockfile --lockfile-only --ignore-scripts --offline" make -n -C "$S7" lock-check

}
region_l() {
# the lockfile section on its own (perf): it needs only the assembler and pnpm, so it runs beside B and C; C waits for it only where it reads $SA
if [[ $tools_ok -eq 0 ]]; then
  skip "make lock under two scopes, then make lock-check (not reported ok)" "$reason"
else
  mkws() { A "$mods" --dest "$1" --layout monorepo --module monorepo-root --module design-system --unit service-go:catalog \
    --slot REPO=demo-repo --slot SCOPE="$2" --slot OWNER=demo-owner >/dev/null 2>&1; }
  mkws "$SA" acme; mkws "$SB" other
  expect "make lock-check on a fresh assembly (no lockfile yet) is RED" 2 "" lockchk "$SA"
  expect "make lock generates the lockfile under scope acme" 0 "" mklock "$SA"
  expect "make lock generates the lockfile under scope other" 0 "" mklock "$SB"
  grep -q '@acme/tokens' "$SA/pnpm-lock.yaml" && grep -q '@other/tokens' "$SB/pnpm-lock.yaml" && ! grep -q '@acme/' "$SB/pnpm-lock.yaml" \
    && pass "each generated lockfile names its own scope (@acme/*, @other/*), none the other's" || fail "generated lockfile scope names"
  expect "make lock-check (frozen, offline) passes right after make lock, scope acme" 0 "" lockchk "$SA"
  expect "make lock-check (frozen, offline) passes right after make lock, scope other" 0 "" lockchk "$SB"
  expect "the settings check stays GREEN once the lockfile is generated" 0 "^OK monorepo-settings-check" check "$SA"
  c="$tmp/m14"; cp -R "$SA" "$c"
  sed -i.b 's|^  vitest: .*|  vitest: 5.1.0|' "$c/pnpm-workspace.yaml"; rm "$c/pnpm-workspace.yaml.b"
  expect "mutation: a catalog version changed without regenerating the lockfile makes make lock-check RED (control: scope acme above is GREEN)" 2 "" lockchk "$c"
  c="$tmp/m15"; cp -R "$SA" "$c"; cp "$SB/pnpm-lock.yaml" "$c/pnpm-lock.yaml"
  expect "mutation: another scope's lockfile in the tree makes make lock-check RED (control: scope acme above is GREEN)" 2 "" lockchk "$c"
fi

}
region_c() {
# the mutations only read the assembled trees, except the one git init on the six-unit tree: that one is a private copy here
cp -R "$S6" "$tmp/six-c" && S6="$tmp/six-c"
# ---- mutations on scratch copies of the modules: each one is RED, and each has a GREEN control (the same
# scenario on the unmutated copy, placed the same way) that runs first and must pass
M="$tmp/x/modules"; mkdir -p "$M" "$tmp/x"
cp -R "$here/prod-new/template" "$tmp/x/template"
for m in monorepo-root design-system web-react service-go service-rust service-python db-postgres; do cp -R "$mods/$m" "$M/$m"; done
# jedit <manifest> <python statements>: edits the parsed manifest (d) and may touch files (dd = module dir);
# fails when the edit changed neither the manifest nor... the statements raise or leave d unchanged AND no file
jedit() { "$py" -c '
import copy, json, os, sys
p = sys.argv[1]; dd = os.path.dirname(p); d = json.load(open(p)); o = copy.deepcopy(d)
before = sorted(os.listdir(dd))
exec(sys.argv[2])
if d == o and sorted(os.listdir(dd)) == before: sys.exit(3)
json.dump(d, open(p, "w"), indent=2)' "$1" "$2"; }
reset_mod() { rm -rf "${M:?}/$1"; cp -R "$mods/$1" "$M/$1"; }
mi=0
# mut_asm <name> <rc> <pattern> <module> <edit> <assembler args...>: control, edit, expect, reset
mut_asm() {
  local name="$1" want="$2" pat="$3" mod="$4" edit="$5"; shift 5; mi=$((mi + 1))
  if A "$M" --dest "$tmp/ctl$mi" "$@" >/dev/null 2>&1; then pass "control for the next mutation: the unmutated copy assembles (exit 0)"
  else fail "control for: $name" "the unmutated scratch copy does not assemble"; fi
  if jedit "$M/$mod/module.json" "$edit"; then expect "$name" "$want" "$pat" A "$M" --dest "$tmp/mut$mi" "$@"
  else fail "$name" "the edit changed nothing"; fi
  reset_mod "$mod"
}
MROOT=(--layout monorepo --module monorepo-root --slot REPO=demo-repo)

# requires: the "without the root is refused" predicate (exit 1, the requires message, no tree written), on a modules dir
noroot_refused() { # <modules-dir> <module> <dest>
  local out rc; out="$(A "$1" --dest "$3" --layout monorepo --module "$2" --slot SCOPE=demo 2>&1)"; rc=$?
  [[ $rc -eq 1 && ! -e "$3" ]] && grep -Fq "module $2 requires module monorepo-root, which is not selected" <<<"$out"
}
for m in design-system web-react; do
  noroot_refused "$M" "$m" "$tmp/nrc-$m" && pass "control for the next mutation: $m without the root is refused on the unmutated copy" \
    || fail "control for the requires mutation of $m" "the unmutated copy does not refuse"
  if jedit "$M/$m/module.json" 'd["requires"]=[]'; then
    b0=$bad
    noroot_refused "$M" "$m" "$tmp/nrm-$m" && fail "mutation: requires emptied in $m/module.json is NOT detected (the without-root refusal still holds)" \
      || pass "mutation: requires emptied in $m/module.json: the without-root refusal goes RED"
    if (( bad == b0 )); then echo "MUTATION-RED: requires emptied in $m"; fi
  else fail "mutation: requires emptied in $m/module.json" "the edit changed nothing"; fi
  reset_mod "$m"
done

mut_asm "mutation: design-system placement back to unit is refused (it would land under services/)" 2 "SERVICE slot" design-system \
  'd["placement"]["packages/**"]="unit"' --layout monorepo --module monorepo-root --module design-system --module service-python "${SL[@]}"

mut_asm "mutation: design-system root package.json not excluded collides with the root module's" 1 "package.json" design-system \
  'open(dd + "/package.json", "w").write("{\"name\": \"design-system-workspace\", \"private\": true}\n"); d["placement"]["package.json"]="root"' \
  --layout monorepo --module monorepo-root --module design-system --module service-python "${SL[@]}"

mut_asm "mutation: a declared design-system unit path changed (packages/tok is not packages/tokens) is exit 2" 2 "packages/tok" design-system \
  'd["units"][0]["path"]="packages/tok"' --layout monorepo "${U7[@]}"

# the design-system units removed: it assembles, but the root settings check is RED (the control is the GREEN S7 above)
jedit "$M/design-system/module.json" 'del d["units"]' && A "$M" --dest "$tmp/mu" --layout monorepo "${U7[@]}" >/dev/null 2>&1
[[ -d "$tmp/mu" ]] && expect "mutation: units removed from the design-system manifest: the settings check on the assembled tree is RED (unit-unlisted)" 1 "unit-unlisted packages/(theme|tokens)" check "$tmp/mu" \
  || fail "mutation: design-system without units should still assemble"
reset_mod design-system

c="$tmp/m3"; cp -R "$D" "$c"
sed -i.b 's|"typescript": "catalog:"|"typescript": "7.0.2"|' "$c/packages/tokens/package.json"; rm "$c/packages/tokens/package.json.b"
expect "mutation: a dependency back to an exact version makes the settings check RED (control: the unmutated tree is GREEN above)" 1 "non-catalog-dep .*7\.0\.2" check "$c"

c="$tmp/m4"; cp -R "$D" "$c"
sed -i.b 's|"private": true,|"private": true, "devEngines": {"runtime": {"name": "node"}},|' "$c/packages/tokens/package.json"; rm "$c/packages/tokens/package.json.b"
grep -q devEngines "$c/packages/tokens/package.json" && expect "mutation: a workspace package.json gaining devEngines makes the settings check RED (control: the unmutated tree is GREEN above)" 1 "devEngines" check "$c" \
  || fail "mutation devEngines: the edit changed nothing"

mut_asm "mutation: the unit key removed from service-python is refused (unit files, repo.yaml present)" 2 "declares no .unit." service-python \
  'del d["unit"]' --layout monorepo "${U7[@]}"

expect "the unmutated service-go refuses the id Orders (charset lower-digits-dash)" 2 "" \
  A "$mods" --dest "$tmp/m7ok" --layout monorepo --module monorepo-root --unit service-go:Orders --slot REPO=demo-repo --slot OWNER=demo-owner
jedit "$M/service-go/module.json" 'del d["slots"]["SERVICE"]["charset"]' \
  && expect "mutation: with the charset removed the id Orders is STILL refused (second guard: the inventory id grammar, exit 2)" 2 "does not match" \
    A "$M" --dest "$tmp/m7" --layout monorepo --module monorepo-root --unit service-go:Orders --slot REPO=demo-repo --slot OWNER=demo-owner \
  || fail "mutation: the charset edit changed nothing"
reset_mod service-go

mut_asm "mutation: a slot-dependent service-go file (AGENTS.md) back at root collides between two instances" 1 "AGENTS.md" service-go \
  'd["placement"]["AGENTS.md"]="root"' "${MROOT[@]}" --slot OWNER=demo-owner --unit service-go:catalog --unit service-go:catalog-worker

A "$M" --dest "$tmp/ctlreg" "${MROOT[@]}" --slot OWNER=demo-owner --unit service-go:catalog --unit service-rust:billing >/dev/null 2>&1 \
  && pass "control for the next mutation: the unmutated copies of service-go and service-rust assemble (exit 0)" || fail "control for the registries mutation"
jedit "$M/service-rust/module.json" 'd["placement"]["registries/**"]="root"' && jedit "$M/service-go/module.json" 'd["placement"]["registries/**"]="root"' \
  && expect "mutation: the registries of service-go and service-rust back at root collide" 1 "registries/" \
    A "$M" --dest "$tmp/mreg" "${MROOT[@]}" --slot OWNER=demo-owner --unit service-go:catalog --unit service-rust:billing || fail "registries mutation: the edit changed nothing"
reset_mod service-go; reset_mod service-rust

jedit "$M/service-go/module.json" 'd["placement"][".gitignore"]="root"; d["root_merge"]={".gitignore":"union-lines"}'
if A "$M" --dest "$tmp/m10" --layout monorepo "${U6[@]}" >/dev/null 2>&1 && command -v git >/dev/null 2>&1; then
  b0=$bad
  gitignore_ok "$S6" >/dev/null 2>&1 && pass "control for the next mutation: the unmutated six-unit tree passes the anchored .gitignore check" || fail "control for the .gitignore mutation"
  out="$(gitignore_ok "$tmp/m10" 2>&1)" && fail "mutation: .gitignore back to root+merge should break the anchored patterns" \
    || { [[ "$out" == *"is not ignored"* ]] && pass "mutation: .gitignore back to root+merge leaves services/<id>/ unignored (check-ignore RED)" || fail "mutation .gitignore: unexpected output" "$out"; }
  if (( bad == b0 )); then echo "MUTATION-RED: gitignore back to root+merge"; fi
elif command -v git >/dev/null 2>&1; then fail "mutation: .gitignore root+merge assembly should still assemble"
else skip "mutation: .gitignore back to root+merge" "git is not installed"; fi
reset_mod service-go

mut_asm "mutation: db-postgres manifest with an unknown key is exit 2" 2 "unknown key" db-postgres \
  'd["summary"]="x"' "${MROOT[@]}" --module db-postgres

mut_asm "mutation: a db-postgres declared unit of kind service (path db is not services/db) is exit 2" 2 "db" db-postgres \
  'd["units"][0]["kind"]="service"' "${MROOT[@]}" --module db-postgres

# the README back at the module root: in layout single it lands at the repository root (where a service's README.md
# would collide with it) instead of db/README.md; the unmutated copy lands db/README.md only (control, same args)
A "$M" --dest "$tmp/ctlrd" --layout single --module db-postgres >/dev/null 2>&1 && [[ -f "$tmp/ctlrd/db/README.md" && ! -e "$tmp/ctlrd/README.md" ]] \
  && pass "control for the next mutation: the unmutated db-postgres lands db/README.md and no root README.md" || fail "control for the README mutation"
jedit "$M/db-postgres/module.json" 'os.rename(dd + "/db/README.md", dd + "/README.md"); d["placement"]["README.md"]="root"' \
  && A "$M" --dest "$tmp/mrd" --layout single --module db-postgres >/dev/null 2>&1
b0=$bad
[[ -f "$tmp/mrd/README.md" && ! -e "$tmp/mrd/db/README.md" ]] && pass "mutation: db-postgres README back at the module root lands a root README.md (the service collision), RED against the case above" \
  || fail "mutation: the README at the module root should land at the repository root"
if (( bad == b0 )); then echo "MUTATION-RED: db-postgres README at module root"; fi
reset_mod db-postgres

# db `units` removed: it assembles, but repo.yaml lacks db (the same comparison as the case above is RED)
jedit "$M/db-postgres/module.json" 'del d["units"]' && A "$M" --dest "$tmp/mdb" --layout monorepo "${U7[@]}" >/dev/null 2>&1
b0=$bad
if [[ -f "$tmp/mdb/repo.yaml" ]]; then inv_ok "$tmp/mdb/repo.yaml" >/dev/null 2>&1 && fail "mutation: db units removed should drop db from repo.yaml" \
  || pass "mutation: units removed from the db-postgres manifest: repo.yaml no longer lists db (inventory comparison RED)"
  if (( bad == b0 )); then echo "MUTATION-RED: db units removed"; fi
else fail "mutation: db-postgres without units should still assemble"; fi
reset_mod db-postgres

mut_asm "mutation: a root file of the root module inside another unit's directory (services/catalog/) is refused" 1 "root file inside the unit directory" monorepo-root \
  'os.makedirs(dd + "/services/catalog"); open(dd + "/services/catalog/x.txt", "w").write("x\n"); d["placement"]["services/**"]="root"' \
  --layout monorepo "${U7[@]}"

# the lock target removed from the root Makefile: make lock has no rule (the control is the make -n lock case above)
sed -i.b -e '/^lock:/,/^$/d' -E -e 's/ lock lock-check( |$)/ lock-check\1/' "$M/monorepo-root/Makefile"; rm "$M/monorepo-root/Makefile.b"
if A "$M" --dest "$tmp/mlock" --layout monorepo "${U7[@]}" >/dev/null 2>&1; then
  expect "mutation: the lock target removed from the root Makefile makes make lock fail" 2 "No rule to make target" make -n -C "$tmp/mlock" lock
else fail "mutation: root Makefile without lock should assemble"; fi
reset_mod monorepo-root

if [[ $tools_ok -eq 1 ]]; then
  # $SA/pnpm-lock.yaml is region L's product: wait for L to finish (it always writes its counters; a dead L leaves a FAIL line in the flush)
  if [[ -z "${MR_ASM_SERIAL:-}" ]]; then while [[ ! -e "$fk_out-L.cnt" ]] && kill -0 "$(cat "$fk_out-L.pid")" 2>/dev/null; do sleep 0.2; done; fi
  # the lockfile placement restored: a lockfile generated under scope acme ships in monorepo-root, and an
  # assembly under scope other fails the frozen check (the control: the scope acme assembly passes it, above)
  cp "$SA/pnpm-lock.yaml" "$M/monorepo-root/pnpm-lock.yaml"
  jedit "$M/monorepo-root/module.json" 'd["placement"]["pnpm-lock.yaml"]="root"'
  A "$M" --dest "$tmp/mshipped" --layout monorepo --module monorepo-root --module design-system --slot REPO=demo-repo --slot SCOPE=other >/dev/null 2>&1
  [[ -f "$tmp/mshipped/pnpm-lock.yaml" ]] && expect "mutation: the lockfile placement restored: a shipped acme lockfile fails the frozen check under scope other" 2 "" lockchk "$tmp/mshipped" \
    || fail "mutation: the shipped-lockfile assembly did not produce a lockfile"
  reset_mod monorepo-root
fi

mut_asm "mutation: an unknown key in the design-system manifest is exit 2" 2 "unknown key" design-system \
  'd["description"]="x"' --layout monorepo --module monorepo-root --module design-system --slot REPO=demo-repo --slot SCOPE=demo

# the root-workflow rule must DEMAND the file when python is present, and refuse anything else under .github:
# control = the unmutated copy passes; mutants = the workflow key back to "unit", then a stray workflow / stray root file
pyargs=(--layout monorepo --module monorepo-root --unit "service-python:invoices,PACKAGE=invoices" --slot REPO=demo-repo --slot OWNER=demo-owner)
if A "$M" --dest "$tmp/mwfc" "${pyargs[@]}" >/dev/null 2>&1 && github_root_ok "$tmp/mwfc" 1 >/dev/null; then
  pass "control for the next mutations: the unmutated copy puts exactly monorepo-ci.yml and python-unit.yml under the root .github"
  : >"$tmp/mwfc/.github/workflows/other.yml"
  b0=$bad
  github_root_ok "$tmp/mwfc" 1 >/dev/null && fail "mutation: a second root workflow is accepted" || pass "mutation: a second workflow under the root .github is RED"
  if (( bad == b0 )); then echo "MUTATION-RED: second root workflow"; fi
  rm "$tmp/mwfc/.github/workflows/other.yml"; : >"$tmp/mwfc/.github/CODEOWNERS"
  b0=$bad
  github_root_ok "$tmp/mwfc" 1 >/dev/null && fail "mutation: a stray root .github file is accepted" || pass "mutation: a stray file under the root .github is RED"
  if (( bad == b0 )); then echo "MUTATION-RED: stray root .github file"; fi
  mv "$tmp/mwfc/.github/CODEOWNERS" "$tmp/mwfc-stray"; mv "$tmp/mwfc/.github/workflows/monorepo-ci.yml" "$tmp/mwfc-ci.yml"
  b0=$bad
  github_root_ok "$tmp/mwfc" 1 >/dev/null && fail "mutation: a root without monorepo-ci.yml is accepted" || pass "mutation: a root .github without the root workflow monorepo-ci.yml is RED"
  if (( bad == b0 )); then echo "MUTATION-RED: root without monorepo-ci.yml"; fi
else fail "control for the root-workflow mutations" "the unmutated copy does not pass"; fi
if jedit "$M/service-python/module.json" 'd["placement"][".github/workflows/python-unit.yml"]="unit"' \
  && A "$M" --dest "$tmp/mwfm" "${pyargs[@]}" >/dev/null 2>&1; then
  b0=$bad
  github_root_ok "$tmp/mwfm" 1 >/dev/null && fail "mutation: python-unit.yml placed in the unit is accepted" || pass "mutation: python-unit.yml placed in the unit leaves the root without it, RED"
  if (( bad == b0 )); then echo "MUTATION-RED: python-unit.yml placed in the unit"; fi
else fail "mutation: python-unit.yml placed in the unit" "the edit changed nothing or the copy does not assemble"; fi
reset_mod service-python
b0=$bad
G0="$tmp/mwfg"; A "$M" --dest "$G0" --layout monorepo --module monorepo-root --unit service-go:catalog --slot REPO=demo-repo --slot OWNER=demo-owner >/dev/null 2>&1 \
  && { mkdir -p "$G0/.github/workflows"; : >"$G0/.github/workflows/python-unit.yml"; github_root_ok "$G0" 0 >/dev/null && fail "mutation: python-unit.yml at the root without a python unit is accepted" || pass "mutation: python-unit.yml under the root .github with no python unit is RED"; } \
  || fail "mutation: the go-only assembly for the no-python check did not assemble"
if (( bad == b0 )); then echo "MUTATION-RED: python-unit.yml at root without python unit"; fi

# ---- web-react mutations (each: green control = the unmutated tree/copy, placed the same way, first)
# units: format removed from web-react/module.json -> the package is on disk but not a listed unit
jedit "$M/web-react/module.json" 'd["units"]=[u for u in d["units"] if u["id"]!="format"]' && A "$M" --dest "$tmp/mwu" --layout monorepo "${U7[@]}" >/dev/null 2>&1
[[ -d "$tmp/mwu" ]] && expect "mutation: the format unit removed from web-react/module.json: the settings check on the assembled tree is RED (unit-unlisted packages/format; control: S7 is GREEN above)" 1 "unit-unlisted packages/format" check "$tmp/mwu" \
  || fail "mutation: web-react without the format unit should still assemble"
reset_mod web-react
# a web-react package depending on a name with no catalog entry
c="$tmp/mw1"; cp -R "$WR" "$c"; minlock "$c"
expect "control for the next mutation: the web-react tree with what it requires with a lockfile is GREEN" 0 "^OK monorepo-settings-check" check "$c"
sed -i.b 's|"zod": "catalog:"|"zod": "catalog:", "left-pad": "catalog:"|' "$c/packages/api-client/package.json"; rm "$c/packages/api-client/package.json.b"
grep -q left-pad "$c/packages/api-client/package.json" && expect "mutation: a web-react package depends on a name with no catalog entry: the settings check is RED (catalog-missing)" 1 "catalog-missing .*left-pad" check "$c" \
  || fail "mutation catalog-missing: the edit changed nothing"
# zod removed from the catalog
c="$tmp/mw2"; cp -R "$WR" "$c"; minlock "$c"
sed -i.b '/^  zod: /d' "$c/pnpm-workspace.yaml"; rm "$c/pnpm-workspace.yaml.b"
grep -q 'zod:' "$c/pnpm-workspace.yaml" && fail "mutation: zod still in the catalog" \
  || expect "mutation: zod removed from the catalog: the settings check is RED and names zod (control: the same tree with zod is GREEN above)" 1 "catalog-missing .*zod" check "$c"
# the scope literal left unsubstituted in a web-react file: the SCOPE slot removed from the manifest, so the assembler never replaces the
# literal, and the leftover-literal grep (the one used on every tree above) is RED. Control: the unmutated web-react tree with what it requires is clean.
if grep -rIlE '<(REPO|SERVICE|PACKAGE|OWNER|SCOPE)>|repo-name|ds-scope' "$WR" >/dev/null; then fail "control for the literal mutation: the web-react tree with what it requires is clean"; else pass "control for the next mutation: the web-react tree with what it requires has no scope literal left"; fi
if jedit "$M/web-react/module.json" 'del d["slots"]' && A "$M" --dest "$tmp/mwl" --layout monorepo --module monorepo-root --module design-system --module web-react --slot REPO=demo-repo --slot SCOPE=demo >/dev/null 2>&1; then
  b0=$bad
  grep -rIlE '<(REPO|SERVICE|PACKAGE|OWNER|SCOPE)>|repo-name|ds-scope' "$tmp/mwl" >/dev/null && pass "mutation: the scope literal left unsubstituted in the web-react files is found by the leftover-literal grep (RED)" || fail "mutation: an unsubstituted scope literal in web-react went unnoticed"
  if (( bad == b0 )); then echo "MUTATION-RED: scope literal unsubstituted"; fi
else fail "mutation: web-react without the SCOPE slot should still assemble"; fi
reset_mod web-react

# ---- web-react APP mutations (apps/web is the twelfth unit; each mutant has its green control first)
# the web unit removed from the manifest: the app is on disk but not a listed unit
jedit "$M/web-react/module.json" 'd["units"]=[u for u in d["units"] if u["id"]!="web"]' && A "$M" --dest "$tmp/mwa" --layout monorepo "${U7[@]}" >/dev/null 2>&1
[[ -d "$tmp/mwa" ]] && expect "mutation: the web unit removed from web-react/module.json: the settings check on the assembled tree is RED (unit-unlisted apps/web; control: S7 is GREEN above)" 1 "unit-unlisted apps/web" check "$tmp/mwa" \
  || fail "mutation: web-react without the web unit should still assemble"
reset_mod web-react
# vite removed from the catalog (only the app uses it): catalog-missing names vite
c="$tmp/mw3"; cp -R "$WR" "$c"; minlock "$c"
expect "control for the next mutation: the web-react tree (with design-system) and a lockfile is GREEN" 0 "^OK monorepo-settings-check" check "$c"
sed -i.b '/^  vite: /d' "$c/pnpm-workspace.yaml"; rm "$c/pnpm-workspace.yaml.b"
grep -q '^  vite:' "$c/pnpm-workspace.yaml" && fail "mutation: vite still in the catalog" \
  || expect "mutation: vite removed from the catalog: the settings check is RED and names vite (control above)" 1 "catalog-missing .*vite" check "$c"
# the apps/** placement removed: the app's files are no longer placed, so the declared unit has no file inside its directory
mut_asm "mutation: the apps/** placement removed from web-react: the declared unit web has no placed file (exit 2)" 2 "declares unit web at apps/web, but places no file inside that directory" web-react \
  'del d["placement"]["apps/**"]' --layout monorepo "${U7[@]}"
# requires without design-system: web-react with the root alone must be REFUSED (control: the unmutated copy refuses, naming design-system)
nods_refused() { # <modules-dir> <dest>
  local out rc; out="$(A "$1" --dest "$2" --layout monorepo --module monorepo-root --module web-react --slot REPO=demo-repo --slot SCOPE=demo 2>&1)"; rc=$?
  [[ $rc -eq 1 && ! -e "$2" ]] && grep -Fq "module web-react requires module design-system, which is not selected" <<<"$out"
}
nods_refused "$M" "$tmp/ndc" && pass "control for the next mutation: web-react without design-system is refused on the unmutated copy" \
  || fail "control for the design-system requires mutation" "the unmutated copy does not refuse"
if jedit "$M/web-react/module.json" 'd["requires"]=["monorepo-root"]'; then
  b0=$bad
  nods_refused "$M" "$tmp/ndm" && fail "mutation: requires without design-system in web-react/module.json is NOT detected (the refusal still holds)" \
    || pass "mutation: requires without design-system in web-react/module.json: the without-design-system refusal goes RED"
  if (( bad == b0 )); then echo "MUTATION-RED: requires without design-system"; fi
else fail "mutation: requires without design-system" "the edit changed nothing"; fi
reset_mod web-react

# ---- mutation on a scratch copy of the ASSEMBLER (placed where it finds template/: $tmp/x/scripts): the single-layout
# exemption removed (an instance's root unit directory is compared with a declared directory again) makes each
# "service + db-postgres" assembly exit 2. The control is the UNMUTATED copy, same place, same scenario: it must assemble.
mkdir -p "$tmp/x/scripts"; cp "$asm" "$tmp/x/scripts/assemble.py"
XA() { "$py" -I -B "$tmp/x/scripts/assemble.py" --modules-dir "$M" "$@"; }
for m in service-go service-rust service-python; do
  # shellcheck disable=SC2046
  XA --dest "$tmp/xctl-$m" --layout single --module "$m" --module db-postgres $(slots_for "$m") >/dev/null 2>&1 \
    && pass "control for the next mutation: the unmutated assembler copy assembles $m + db-postgres in single (exit 0)" \
    || fail "control for the exemption mutation: $m + db-postgres" "the unmutated copy does not assemble"
done
if "$py" -I -B - "$tmp/x/scripts/assemble.py" <<'E'
import sys
p = sys.argv[1]; s = open(p).read()
old = '            if a.layout == "single" and x["decl"] != y["decl"]:\n                continue\n'
if old not in s: sys.exit(3)
open(p, "w").write(s.replace(old, ""))
E
then
  for m in service-go service-rust service-python; do
    # shellcheck disable=SC2046
    expect "mutation: single-layout exemption removed: $m + db-postgres is refused (exit 2, shared unit directory)" 2 "would share the unit directory" \
      XA --dest "$tmp/xmut-$m" --layout single --module "$m" --module db-postgres $(slots_for "$m")
  done
else
  fail "mutation: single-layout exemption removed" "the edit changed nothing"
fi
}
# L, C and B run side by side; C reads the lockfile L generates ($SA) only after L finished. Serial: B, L, C in order.
if [[ -n "${MR_ASM_SERIAL:-}" ]]; then region_b; region_l; region_c
else fk_child L region_l; fk_child C region_c; region_b; fi
fk_flush
summary="$ok ok, $bad failed"; [[ $skipped -gt 0 ]] && summary+=", $skipped skipped"
echo "$summary"
[[ $bad -eq 0 ]]
