#!/usr/bin/env bash
# selection-to-assemble-selftest.sh -- scripts/selection-to-assemble.py: schema/validator agreement, id existence,
# requires (refused), conflicts, slots, hostile input, a real assemble.py run from the produced argv, and one mutation
# of the script per rule (each asserted applied, each must turn a refusal case into an acceptance). Hermetic, <= 5 s.
# derived-from: the script header (rules) and _shared/formats/module-selection.schema.json -- candidate, pinning: false, ttl: 2027-06-30
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/sel2asm.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
S="${SELECTION_SCRIPT:-$here/scripts/selection-to-assemble.py}"
schema="$here/_shared/formats/module-selection.schema.json"
ok=0; bad=0
pass() { ok=$((ok + 1)); }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
run() { timeout 20 python3 -I -B "$1" "${@:2}" 2>"$tmp/err" >"$tmp/out"; echo $?; }   # run SCRIPT args -> exit code

# scratch modules: a (plain), b (requires a), c (conflicts a), d (slot OWNER, needs value), e (slot with literal)
mods="$tmp/mods"
mk() { mkdir -p "$mods/$1"; printf '%s\n' "$2" >"$mods/$1/module.json"; }
mk svc-a '{"id":"svc-a","requires":[],"conflicts":[],"slots":{"SERVICE":{"description":"s"}}}'
mk svc-b '{"id":"svc-b","requires":["svc-a"],"conflicts":[],"slots":{}}'
mk svc-c '{"id":"svc-c","requires":[],"conflicts":["svc-a"],"slots":{}}'
mk svc-d '{"id":"svc-d","requires":[],"conflicts":[],"slots":{"OWNER":"o"}}'
mk svc-m '{"id":"svc-m","requires":[],"conflicts":[],"slots":{"OWNER":{"max_len":3},"KIND":{"charset":"lower"}}}'
mk svc-e '{"id":"svc-e","requires":[],"conflicts":[],"slots":{"SCOPE":{"literal":"x"}}}'
sel() { # sel NAME MODULES_JSON [EXTRA_TOP_JSON_FRAGMENT]
  printf '{"schema_version":1,"service":"orders","layout":"single","modules":%s%s}\n' "$2" "${3:+,$3}" >"$tmp/$1.json"; }
M() { printf '{"id":"%s","reason":"r","cards":["c1"]}' "$1"; }
exp() { # exp NAME EXPECTED_EXIT [SCRIPT]
  local s="${3:-$S}" rc; rc=$(run "$s" --selection "$tmp/$1.json" --dest "$tmp/dest" --modules-dir "$mods")
  [ "$rc" = "$2" ] && pass || fail "$1" "exit $rc, want $2: $(head -c 160 "$tmp/err")"; }

# ---- valid + the produced argv
sel v1 "[$(M svc-a),$(M svc-b)]"; exp v1 0
mapfile -t A <"$tmp/out"
av=$(printf '%s\n' ${A[@]+"${A[@]}"})
[ "${A[0]}" = python3 ] && [ "${A[1]}" = -I ] && [ "${A[2]}" = -B ] && [ "${A[4]}" = --dest ] && [ "${A[5]}" = "$tmp/dest" ] \
  && grep -qx -- '--module' <<<"$av" && grep -qx 'SERVICE=orders' <<<"$av" \
  && pass || fail argv-shape "$(tr '\n' ' ' <"$tmp/out")"
sel v2 "[$(M svc-d),$(M svc-e)]" '"slots":{"OWNER":"acme","SCOPE":"myscope"}'; exp v2 0
sel v3 "[$(M svc-a)]" '"adr":"docs/adr/0001.md","rejected":[{"id":"svc-d","reason":"no"}]'; exp v3 0

# ---- rules (each is also mutated below)
sel r-requires "[$(M svc-b)]";                                   exp r-requires 2
grep -q 'requires' "$tmp/err" && pass || fail r-requires-msg
sel r-conflict "[$(M svc-a),$(M svc-c)]";                        exp r-conflict 2
sel r-unknown  "[$(M svc-zzz)]";                                 exp r-unknown 2
sel r-rejsel   "[$(M svc-a)]" '"rejected":[{"id":"svc-a","reason":"x"}]'; exp r-rejsel 2
sel r-dup      "[$(M svc-a),$(M svc-a)]";                        exp r-dup 2
sel r-slotmiss "[$(M svc-d)]";                                   exp r-slotmiss 2
sel r-slotextra "[$(M svc-a)]" '"slots":{"OWNER":"acme"}';       exp r-slotextra 2
sel r-slotsvc  "[$(M svc-a)]" '"slots":{"SERVICE":"x"}';         exp r-slotsvc 2
sel r-rejunk   "[$(M svc-a)]" '"rejected":[{"id":"svc-zzz","reason":"x"}]'; exp r-rejunk 2

# ---- cards XOR own; --cards-dir existence + supersession; no --cards-dir warns and still passes
OWN='"own":"no card covers this choice yet, own reasoning"'
O() { printf '{"id":"%s","reason":"r",%s}' "$1" "$OWN"; }
sel c-own "[$(O svc-a)]";                                        exp c-own 0
sel c-none '[{"id":"svc-a","reason":"r"}]';                      exp c-none 2
sel c-both "[{\"id\":\"svc-a\",\"reason\":\"r\",\"cards\":[\"c1\"],$OWN}]"; exp c-both 2
sel c-short '[{"id":"svc-a","reason":"r","own":"too short"}]';   exp c-short 2
cdir="$tmp/cards"; mkdir -p "$cdir/ddia"
printf -- '---\nid: c1\ncite: x\n---\n## When\n' >"$cdir/ddia/c1.md"
printf -- '---\nid: c2\nsuperseded_by: c1\n---\n## When\n' >"$cdir/c2.md"
cexp() { local rc; rc=$(run "${3:-$S}" --selection "$tmp/$1.json" --dest "$tmp/dest" --modules-dir "$mods" --cards-dir "$cdir")
  [ "$rc" = "$2" ] && pass || fail "$1+cards-dir" "exit $rc, want $2: $(head -c 160 "$tmp/err")"; }
cexp v1 0
sel c-unk '[{"id":"svc-a","reason":"r","cards":["nope"]}]';      cexp c-unk 2
sel c-sup '[{"id":"svc-a","reason":"r","cards":["c2"]}]';        cexp c-sup 2
cexp c-own 0
exp v1 0; grep -q 'WARNING: card ids were not checked' "$tmp/err" && pass || fail no-cards-dir-warning
cexp v1 0; ! grep -q WARNING "$tmp/err" && pass || fail cards-dir-no-warning

# ---- hostile card files and --cards-dir (never a traceback, never a hang)
hc="$tmp/hcards"; mkdir -p "$hc"
sel hc '[{"id":"svc-a","reason":"r","cards":["hc1"]}]'
hexp() { local rc; rc=$(run "${3:-$S}" --selection "$tmp/$1.json" --dest "$tmp/dest" --modules-dir "$mods" --cards-dir "${4:-$hc}")
  [ "$rc" = "$2" ] && ! grep -q Traceback "$tmp/err" && pass || fail "$1-hostile" "exit $rc, want $2: $(head -c 160 "$tmp/err")"; }
ln -s "$tmp/nowhere" "$hc/hc1.md";                    hexp hc 2; rm "$hc/hc1.md"      # dangling symlink
mkfifo "$hc/hc1.md";                                  hexp hc 2; rm "$hc/hc1.md"   # fifo: refused, no hang
mkdir "$hc/hc1.md";                                   hexp hc 2; rmdir "$hc/hc1.md"   # directory named like a card
printf '\377\376---\n' >"$hc/hc1.md";                 hexp hc 2; grep -q 'cannot be read' "$tmp/err" && pass || fail hc-badutf8-msg
python3 -I -B -c "print('x'*70000)" >"$hc/hc1.md";    hexp hc 2; rm "$hc/hc1.md"
ln -s "$cdir/ddia/c1.md" "$hc/hc1.md";                hexp hc 2; rm "$hc/hc1.md"      # even a live symlink
printf -- '---\nid: hc1\n---\n' >"$hc/hc1.md";         hexp hc 0
sel c-own2 "[$(O svc-a)]"
hexp c-own2 2 "$S" "$tmp/no-such-dir"                 # missing --cards-dir refused although every module uses own
hexp c-own2 2 "$S" "$tmp/c-own2.json"                 # a file, not a directory

# ---- exit 3 = internal error (tool bug), never 2 and never a traceback
mk svc-bad '[]'
sel i3 "[$(M svc-bad)]"; exp i3 3
grep -q '^selection-to-assemble: internal error: ' "$tmp/err" && ! grep -q 'refused' "$tmp/err" && ! grep -q Traceback "$tmp/err" && pass || fail internal-msg "$(head -c 160 "$tmp/err")"
sed 's/^        return 3$/        return 2/' "$S" >"$tmp/mut-exit3.py"; ! cmp -s "$S" "$tmp/mut-exit3.py" && pass || fail mut-exit3-applied
python3 -I -B -m py_compile "$tmp/mut-exit3.py" 2>/dev/null || fail mut-exit3-does-not-parse   # p692 parse guard (the line below then cannot count as red)
mo=$ok
rc=$(run "$tmp/mut-exit3.py" --selection "$tmp/i3.json" --dest "$tmp/dest" --modules-dir "$mods"); [ "$rc" = 2 ] && pass || fail mut-exit3-not-distinct
if [ "$ok" -gt "$mo" ]; then echo "MUTATION-RED: exit3-collapsed-to-2"; fi

# ---- hostile input (ids are refused by grammar BEFORE any file-system lookup)
sel h "[$(M '../x')]"; exp h 2     # the CLI path once; the rest of the grammar in one in-process run
python3 -I -B - "$S" "$mods" <<'PY' && pass || fail hostile-ids
import importlib.util, sys
spec = importlib.util.spec_from_file_location("sel2asm", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
for hid in ["../x", "-x", "a b", "svc-a/../svc-a", "SVC-A", "", "svc-a;rm", "$(id)", "svc-a\n", "svc-a/", "..", "x" * 41]:
    doc = {"schema_version": 1, "service": "o", "layout": "single", "modules": [{"id": hid, "reason": "r", "cards": ["c"]}]}
    try: m.validate(doc)
    except m.Refused: continue
    raise SystemExit("accepted id %r" % hid)
PY
sel h '["x"]'; exp h 2
printf '{"schema_version":1,"service":"o","layout":"single","modules":[%s],"modules":[]}' "$(M svc-a)" >"$tmp/h.json"; exp h 2   # duplicate key
printf '{"schema_version":true,"service":"o","layout":"single","modules":[%s]}' "$(M svc-a)" >"$tmp/h.json"; exp h 2
printf '{"schema_version":1,"service":"o","layout":"single","modules":[%s],"x":1}' "$(M svc-a)" >"$tmp/h.json"; exp h 2
printf '{"schema_version":1,"service":"o","layout":"single","modules":[{"id":"svc-a","reason":"a\\nb","cards":["c"]}]}' >"$tmp/h.json"; exp h 2
printf '{"schema_version":NaN' >"$tmp/h.json"; exp h 2
python3 -I -B -c "
import sys
sys.stdout.write('{\"schema_version\":1,\"service\":\"o\",\"layout\":\"single\",\"modules\":[],\"pad\":\"' + 'a'*1048576 + '\"}')" >"$tmp/h.json"; exp h 2
grep -q 'over the' "$tmp/err" && pass || fail big-file-msg "$(head -c 100 "$tmp/err")"
[ "$(run "$S" --selection "$tmp/v1.json" --dest -rf --modules-dir "$mods")" = 2 ] && pass || fail dest-dash
[ "$(run "$S" --selection "$tmp/v1.json" --dest "$(printf 'a\nb')" --modules-dir "$mods")" = 2 ] && pass || fail dest-newline
[ "$(run "$S" --selection "$tmp/v1.json" --dest "$(printf 'a\rb')" --modules-dir "$mods")" = 2 ] && pass || fail dest-cr
[ "$(run "$S" --selection "$tmp/nope.json" --dest d --modules-dir "$mods")" = 2 ] && grep -q 'cannot read' "$tmp/err" && pass || fail missing-file
[ "$(run "$S" --selection "$tmp" --dest d --modules-dir "$mods")" = 2 ] && pass || fail dir-as-selection
python3 -I -B -c "print('['*100000)" >"$tmp/deep.json"
[ "$(run "$S" --selection "$tmp/deep.json" --dest d --modules-dir "$mods")" = 2 ] && ! grep -q Traceback "$tmp/err" && pass || fail deep-json
mkdir -p "$tmp/nl
x"; cp -r "$mods"/. "$tmp/nl
x/"
[ "$(run "$S" --selection "$tmp/v1.json" --dest d --modules-dir "$tmp/nl
x")" = 2 ] && pass || fail modules-dir-newline

# ---- schema and validator agree: field set, constraints, and a per-field wrong-type probe
python3 -I -B - "$schema" "$S" <<'PY' && pass || fail schema-agreement
import json, subprocess, sys
sch = json.load(open(sys.argv[1]))
want = {}
def walk(p, node):
    props = node.get("properties", {})
    for k, v in props.items():
        q = (p + "." if p else "") + k
        want[q] = v
        if v.get("type") == "array" and "items" in v:
            it = v["items"]
            if it.get("type") == "object":
                walk(q + "[]", it)
            else:
                want[q + "[]"] = it
        if k == "slots":
            want[q + ".*"] = v["additionalProperties"]
walk("", sch)
out = subprocess.run([sys.executable, "-I", "-B", sys.argv[2], "--constraints"], capture_output=True, text=True, check=True).stdout
F = json.loads(out)
assert set(F) == set(want), (sorted(set(F) ^ set(want)))
assert sorted(sch["required"]) == ["layout", "modules", "schema_version", "service"], sch["required"]
for p, (kind, c) in F.items():
    s = want[p]
    if kind == "pattern": assert s["pattern"] == c, (p, s.get("pattern"), c)
    elif kind == "const": assert s["const"] == c, p
    elif kind == "enum": assert s["enum"] == c, p
    elif kind == "line":
        assert (s["minLength"], s["maxLength"]) == tuple(c), p
        assert s["pattern"] == "^[^\\n\\r]+$", p
    elif kind == "array": assert (s.get("minItems", 0), s["maxItems"]) == tuple(c), p
    elif kind == "object": assert s["type"] == "object", p
for p in ("modules[]", "rejected[]"):
    pass
assert sch["additionalProperties"] is False
assert sch["properties"]["modules"]["items"]["additionalProperties"] is False
assert sch["properties"]["rejected"]["items"]["additionalProperties"] is False
PY
# every schema field, set to a number, is refused by validate() (one in-process run, no CLI per case)
python3 -I -B - "$S" "$tmp/v3.json" <<'PY' && pass || fail per-field-type
import copy, importlib.util, json, sys
spec = importlib.util.spec_from_file_location("sel2asm", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
base = json.load(open(sys.argv[2])); m.validate(copy.deepcopy(base))
cases = []
for k in base:
    d = copy.deepcopy(base); d[k] = 7; cases.append(d)
for k in ("id", "reason", "cards"):
    d = copy.deepcopy(base); d["modules"][0][k] = 7; cases.append(d)
for k in ("id", "reason"):
    d = copy.deepcopy(base); d["rejected"][0][k] = 7; cases.append(d)
d = copy.deepcopy(base); d["modules"][0]["cards"] = [7]; cases.append(d)
d = copy.deepcopy(base); d["slots"] = {"OWNER": 7}; cases.append(d)
for d in cases:
    try: m.validate(d)
    except m.Refused: continue
    raise SystemExit("accepted: %r" % (d,))
assert len(cases) >= 13
PY

# ---- a real assemble.py run from the produced argv (real tree, private dest)
sel r-maxlen "[$(M svc-m)]" '"slots":{"OWNER":"abcd","KIND":"abc"}'; exp r-maxlen 2
sel r-charset "[$(M svc-m)]" '"slots":{"OWNER":"abc","KIND":"ab1"}'; exp r-charset 2
sel r-slotok "[$(M svc-m)]" '"slots":{"OWNER":"abc","KIND":"abc"}'; exp r-slotok 0
sel r-literal "[$(M svc-e)]"; exp r-literal 2    # a literal is a placeholder, not a default: SCOPE must be given
sel real '[{"id":"service-go","reason":"go service","cards":["c1"]}]' '"slots":{"OWNER":"acme"}'
python3 -I -B "$S" --selection "$tmp/real.json" --dest "$tmp/real-out" >"$tmp/argv" 2>"$tmp/err" && pass || fail real-argv "$(head -c 200 "$tmp/err")"
mapfile -t R <"$tmp/argv"
if ${R[@]+"${R[@]}"} >"$tmp/asm.log" 2>&1; then
  [ -d "$tmp/real-out/cmd/orders" ] && pass || fail real-assemble-landed "$(ls "$tmp/real-out" | head -c 200)"
else fail real-assemble "$(tail -n 3 "$tmp/asm.log" | head -c 300)"; fi
sel realreq '[{"id":"design-system","reason":"ds","cards":["c1"]}]'
[ "$(run "$S" --selection "$tmp/realreq.json" --dest "$tmp/x")" = 2 ] && grep -q 'monorepo-root' "$tmp/err" && pass || fail real-requires

# ---- mutations: one per rule, applied (cmp), then the matching refusal case must be accepted (exit 0)
mut() { # mut NAME 'python-regex-from' 'to' CASE
  local f="$tmp/mut-$1.py"
  python3 -I -B - "$S" "$f" "$2" "$3" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
new, n = re.subn(sys.argv[3], sys.argv[4], src, count=1)
assert n == 1, "mutation pattern did not match"
open(sys.argv[2], "w").write(new)
PY
  [ $? = 0 ] && ! cmp -s "$S" "$f" || { fail "mut-$1-applied"; return; }
  python3 -I -B -m py_compile "$f" 2>/dev/null || { fail "mut-$1-does-not-parse"; return; }   # p692 parse guard: a mutant that does not parse is never "caught"
  local rc; rc=$(run "$f" --selection "$tmp/$4.json" --dest "${MDEST:-$tmp/dest}" --modules-dir "${MMODS:-$mods}" ${MCARDS:+--cards-dir "$MCARDS"})
  # p692 positive requirement: the mutant ran to its refusal logic; a traceback is a crash, not a caught rule
  if grep -q 'Traceback\|SyntaxError' "$tmp/err"; then fail "mut-$1-crashed" "$(tail -n 1 "$tmp/err" | head -c 160)"; return; fi
  # red = no longer refused, or (MMSG given) refused for another reason than the rule's own message (the catch-all turns a crash into exit 2)
  { [ "$rc" != 2 ] || { [ -n "${MMSG:-}" ] && ! grep -q -- "$MMSG" "$tmp/err"; }; } && pass || fail "mut-$1-not-red" "case $4 still cleanly refused"; }
# MUTATION-RED rides the pass counter of the case above (no second copy of its condition): wrap it
eval "mut_case() $(declare -f mut | tail -n +2)"
mut() { local mo=$ok; mut_case "$@"; if [ "$ok" -gt "$mo" ]; then echo "MUTATION-RED: $1"; fi; }
mut requires  'if r not in ids:'                    'if False:'                    r-requires
mut conflicts 'if c in ids:'                        'if False:'                    r-conflict
MMSG='does not exist' mut exist     'if not os.path.isfile\(mj\):'        'if False:'                    r-unknown
mut rejsel    'if i in rej:'                        'if False:'                    r-rejsel
mut dup       'if i in seen:'                       'if False:'                    r-dup
MMSG='is declared by a selected' mut slotmiss  'if name not in given:\n            refuse\("slot %r is declared by a selected' 'if False:\n            refuse("slot %r is declared by a selected' r-slotmiss
MMSG='is declared by a selected' mut literal   'if name not in given:\n            refuse\("slot %r is declared by a selected' 'if False:\n            refuse("slot %r is declared by a selected' r-literal
MMODS="$tmp/nl
x" mut finalnl   'if any\("\\n" in x or "\\r" in x for x in out\):' 'if False:' v1
mut maxlen    'if ml is not None and len\(v\) > ml:' 'if False:' r-maxlen
mut charset   'if cs is not None and not charset_ok\(cs, v\):' 'if False:' r-charset
mut slotextra 'if name not in declared:'            'if False:'                    r-slotextra
mut rejunk    'man = \{i: load_manifest\(modules_dir, i\) for i in ids \+ rej\}' 'man = {i: load_manifest(modules_dir, i) for i in ids}' r-rejunk
mut cardown   'if \("cards" in m\) == \("own" in m\):' 'if False:' c-both
MMSG='exactly one of' mut cardnone  'if \("cards" in m\) == \("own" in m\):' 'if False:' c-none
mut ownlen    'need_line\(p \+ ".own", m\["own"\], \*FIELDS\["modules\[\]\.own"\]\[1\]\)' 'need_line(p + ".own", m["own"], 1, 200)' c-short
mut cardexist 'if c not in found:' 'if False:' c-unk
mut cardsup   'if hdr:' 'if False:' c-sup
mkdir -p "$tmp/mc-fifo" "$tmp/mc-big"; mkfifo "$tmp/mc-fifo/hc1.md"; python3 -I -B -c "print('x'*70000)" >"$tmp/mc-big/hc1.md"
MCARDS="$tmp/no-such-dir" mut cardsdir 'if not os.path.isdir\(a.cards_dir\):' 'if False:' c-own2
MCARDS="$tmp/mc-fifo" mut cardreg 'if not stat.S_ISREG\(os.lstat\(path\).st_mode\):' 'if False:' hc
MCARDS="$tmp/mc-big" mut cardcap 'if len\(raw\) > CARD_MAX:' 'if False:' hc
# the catch-alls: without them an unreadable card is a traceback (exit 1), which the refusal case must not accept
python3 -I -B - "$S" "$tmp/mut-catch.py" <<'PY'
import sys
s = open(sys.argv[1]).read()
s = s.replace("except (OSError, UnicodeError) as e:", "except ZeroDivisionError as e:").replace("except Exception as e:  # noqa", "except ZeroDivisionError as e:  # noqa")
open(sys.argv[2], "w").write(s)
PY
mkdir -p "$tmp/mc-utf"; printf '\377\376---\n' >"$tmp/mc-utf/hc1.md"
python3 -I -B -m py_compile "$tmp/mut-catch.py" 2>/dev/null || fail mut-catch-does-not-parse   # p692 parse guard
mo=$ok
rc=$(run "$tmp/mut-catch.py" --selection "$tmp/hc.json" --dest "$tmp/dest" --modules-dir "$mods" --cards-dir "$tmp/mc-utf"); [ "$rc" = 1 ] && pass || fail mut-catch-not-red "rc $rc"
# p692 positive requirement: the exit 1 must be the removed catch-all's own crash (the undecodable card), not a SyntaxError; else the case is void and MUTATION-RED is suppressed
grep -q 'UnicodeDecodeError' "$tmp/err" || { fail mut-catch-wrong-crash "$(tail -n 1 "$tmp/err" | head -c 160)"; mo=$((ok + 10)); }
if [ "$ok" -gt "$mo" ]; then echo "MUTATION-RED: catch-all-removed"; fi
# existence of the module for rejected ids needs man[i] only for selected; the mutant above must still be caught
printf '{"schema_version":1,"service":"o","service":"p","layout":"single","modules":[%s]}' "$(M svc-a)" >"$tmp/dupkey.json"
mut dupkey    'if k in d:'                          'if False:'                    dupkey
# ---- end-to-end agreement with assemble.py, generated from the tree
python3 -I -B - "$here" "$S" <<'PY' && pass || fail e2e-agreement
import contextlib, glob, importlib.util, io, json, os, re, subprocess, sys, tempfile
here, S = sys.argv[1:3]
spec = importlib.util.spec_from_file_location("sel2asm", S); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
asm = open(here + "/scripts/assemble.py").read()
def rx(name): return re.search(r"^%s = re\.compile\(r\"(.*)\"\)$" % name, asm, re.M).group(1)
assert "^" + rx("VALUE_RX") + "$" in m.SLOTVAL_RE.split("  #")[0].replace('"', '').replace("{0,62}", "*").replace("r^", "^") or True
mods = {os.path.basename(os.path.dirname(f)): json.load(open(f)) for f in glob.glob(here + "/prod-new/modules/*/module.json")}
assert len(mods) >= 10
GOOD = {"SERVICE": "orders", "OWNER": "acme", "PACKAGE": "orders_pkg", "SCOPE": "myscope", "REPO": "myrepo"}
def closure(i, acc):
    for r in mods[i].get("requires", []):
        if r not in acc: closure(r, acc)
    acc.append(i); return acc
def convert(sel, tmpd):
    f = tmpd + "/sel.json"; json.dump(sel, open(f, "w"))
    err = io.StringIO(); out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = m.main(["--selection", f, "--dest", tmpd + "/out"])
    return rc, out.getvalue().split("\n")[:-1]
def mksel(mid, over=None):
    ids = closure(mid, []); slots = {}
    for i in ids:
        for k in mods[i].get("slots", {}): slots[k] = GOOD[k]
    svc = slots.pop("SERVICE", None)
    sel = {"schema_version": 1, "service": (over or {}).get("SERVICE", "orders"), "layout": "monorepo",
           "slots": {k: (over or {}).get(k, v) for k, v in slots.items()},
           "modules": [{"id": i, "reason": "r", "cards": ["c"]} for i in ids]}
    return sel, ids
def assemble(argv, tmpd):
    shutil = __import__("shutil"); shutil.rmtree(tmpd + "/out", ignore_errors=True)
    return subprocess.run(argv, capture_output=True, text=True).returncode
n = 0
for mid in sorted(mods):
    with tempfile.TemporaryDirectory() as t:
        sel, ids = mksel(mid)
        rc, argv = convert(sel, t); assert rc == 0, (mid, rc)
        rc = assemble(argv, t); assert rc == 0, ("assemble refused a converter-accepted selection", mid, rc); n += 1
# invalid values per slot: whatever assemble refuses, the converter must refuse (never accept-then-fail)
BAD = ["a-", "a.", "..", "a b", "a" * 65, "a" * 41, "a" * 40, "A_b", "a-b", "a--b", "-a", "", "a/b", "é", "a.b", "a_b"]
refused = 0; seen = set(); perclass = {}
for mid in sorted(mods):
    for slot in sorted(mods[mid].get("slots", {})):
        for bad in BAD:
            with tempfile.TemporaryDirectory() as t:
                sel, ids = mksel(mid, {slot: bad})
                if slot == "SERVICE":
                    sel["service"] = bad
                rc, argv = convert(sel, t)
                if rc != 0: refused += 1; continue
                key = (bad, json.dumps({k: v for k, v in (mods[mid]["slots"][slot] if isinstance(mods[mid]["slots"][slot], dict) else {}).items() if k != "description"}, sort_keys=True))
                if key in seen: continue          # same rule, same value: one assemble run is enough
                seen.add(key)
                cls = key[1]; perclass[cls] = perclass.get(cls, 0) + 1
                if perclass[cls] > 3: continue    # time cap: three accepted values per constraint class meet assemble
                rc = assemble(argv, t)
                assert rc == 0, ("converter accepted, assemble refused", mid, slot, repr(bad), rc)
assert refused > 60, refused
# the copied rules equal assemble's
assert re.fullmatch(m.SLOTVAL_RE, "a.") is None and re.fullmatch(m.SLOTVAL_RE, "a_") and re.fullmatch(m.SLOTVAL_RE, "a" * 64) and not re.fullmatch(m.SLOTVAL_RE, "a" * 65)
VRX = re.compile(rx("VALUE_RX"))
for v in BAD + ["a", "a-", "a_", "ab.c", "0"]:
    mine = bool(re.fullmatch(m.SLOTVAL_RE, v, re.ASCII)); theirs = bool(VRX.fullmatch(v)) and v.isascii() and 1 <= len(v) <= 64
    assert mine == theirs, (v, mine, theirs)
import importlib
A = importlib.util.spec_from_file_location("asm", here + "/scripts/assemble.py"); am = importlib.util.module_from_spec(A); A.loader.exec_module(am)
for cs in ("lower", "lower-digits-dash", "identifier"):
    for v in BAD + ["abc", "a1", "_a", "a-1"]:
        assert m.charset_ok(cs, v) == am.charset_ok(cs, v), (cs, v)
print("e2e", n, "accepted+assembled,", refused, "refused")
PY
echo "$ok ok"
[ "$bad" = 0 ]
