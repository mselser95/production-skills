#!/usr/bin/env bash
# repo-units-selftest.sh -- the ONE repo.yaml `units:` parser the module checks share (prod-new/modules/*/scripts/repo_units.py).
# Two things are proven here. (1) IDENTITY: every module ships the same bytes (a generated repository has no _shared/ and no scripts/ of
# this repo, so each module carries its own copy; the assembler accepts identical root files from several modules and refuses different
# ones). A copy that drifts is red HERE. (2) BEHAVIOUR: the probe table below, valid forms accepted, wrong inputs REFUSED with a message
# that names the construct (never a silent "not registered"), and the command-line exit codes. Mutation cases at the end prove both can fail.
# Needs bash, python3, cmp. Prints `N ok, M failed`; exit 1 on any failure.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/repo-units-selftest.XXXXXX"); trap 'rm -rf "$T"' EXIT
ok=0; failed=0
note() { if [ "$2" = 0 ]; then ok=$((ok+1)); echo "PASS $1"; else failed=$((failed+1)); echo "FAIL $1: ${3:-}"; fi; }

# identity <modules dir>: prints the copies that differ from the first one, or `none`; `count=N` first
identity() {
  local d=$1 first="" f n=0 bad=""
  for f in "$d"/*/scripts/repo_units.py; do
    [ -f "$f" ] || continue; n=$((n+1))
    if [ -z "$first" ]; then first=$f; elif ! cmp -s "$first" "$f"; then bad="$bad ${f#"$d"/}"; fi
  done
  echo "count=$n differ:${bad:- none}"
}
cp_modules() { mkdir -p "$1"; for f in "$root"/prod-new/modules/*/scripts/repo_units.py; do m=${f%/scripts/repo_units.py}; m=${m##*/}; mkdir -p "$1/$m/scripts"; cp "$f" "$1/$m/scripts/"; done; }

r=$(identity "${root}/prod-new/modules")
n=${r#count=}; n=${n%% *}
note "IDENTITY every module copy is byte-identical" "$([[ "$r" == *"differ: none" && "$n" -ge 5 ]] && echo 0 || echo 1)" "$r"
cp_modules "$T/ok"; r2=$(identity "$T/ok"); note "IDENTITY gate is green on a scratch copy of the copies" "$([[ "$r2" == *"differ: none" ]] && echo 0 || echo 1)" "$r2"
cp_modules "$T/drift"; first=$(ls "$T/drift" | head -n 1); last=$(ls "$T/drift" | tail -n 1)
printf '# drift\n' >> "$T/drift/$last/scripts/repo_units.py"
r3=$(identity "$T/drift"); note "IDENTITY mutant: one copy gains a line -> RED naming it" "$([[ "$r3" == *"differ: $last/scripts/repo_units.py"* || "$r3" == *"$last/scripts/repo_units.py"* ]] && echo 0 || echo 1)" "$r3 (first=$first last=$last)"
cp_modules "$T/gone"; rm -f "$T/gone/$last/scripts/repo_units.py"; r4=$(identity "$T/gone")
note "IDENTITY mutant: one copy removed -> the count drops below the five shipping modules" "$([[ "${r4#count=}" != "$r4" && "${r4%% *}" != "count=$n" ]] && echo 0 || echo 1)" "$r4"

SRC=$root/prod-new/modules/db-sqlite/scripts
IFS= read -r -d '' TABLE <<'PY'
import os, subprocess, sys
src, T = sys.argv[1], sys.argv[2]
sys.dont_write_bytecode = True; sys.path.insert(0, src)
import repo_units as r
W = {"id": "mysql", "kind": "database", "language": "mysql", "path": "mysql"}
def unit(extra=""): return "id: mysql\n    kind: database\n    language: mysql\n    path: mysql\n" + extra
cases = [  # name, text, expected: True registered | False not registered | str = refused, message contains
 ("block entry", "units:\n  - " + unit(), True),
 ("block entry, dash at the key's column", "units:\n- id: mysql\n  kind: database\n  language: mysql\n  path: mysql\n", True),
 ("flow entry (what the assembler writes)", 'repo: x\nunits:\n  - { id: "mysql", kind: "database", language: "mysql", path: "mysql" }\n', True),
 ("keys in another order, single quotes", "units:\n  - { path: 'mysql', language: mysql, kind: database, id: mysql }\n", True),
 ("inline units: [ { ... } ]", 'units: [ { id: mysql, kind: database, language: mysql, path: mysql } ]\n', True),
 ("flow map spanning two lines", 'units:\n  - { id: mysql, kind: database,\n      language: mysql, path: mysql }\n', True),
 ("flow sequence spanning lines", 'units: [\n  { id: other, kind: x },\n  { id: mysql, kind: database, language: mysql, path: mysql },\n]\n', True),
 ("leading document marker and comments", "# c\n---\nunits:   # the list\n  - " + unit().replace("kind: database", "kind: database # k"), True),
 ("a later unit matches", "units:\n  - id: a\n    kind: x\n  - " + unit(), True),
 ("no units key", "name: x\n", False),
 ("empty units list", "units: []\n", False),
 ("nested map's id does not overwrite the parent's", "units:\n  - id: other\n    kind: database\n    language: mysql\n    path: mysql\n    meta:\n      id: mysql\n", False),
 ("nested map does not add a missing key", "units:\n  - id: mysql\n    kind: database\n    language: mysql\n    meta:\n      path: mysql\n", False),
 ("sub-kind is not kind", "units:\n  - id: mysql\n    sub-kind: database\n    language: mysql\n    path: mysql\n", False),
 ("key suffix is not the key (xid)", "units:\n  - xid: mysql\n    kind: database\n    language: mysql\n    path: mysql\n", False),
 ("a sub-units: key is not units:", "sub-units:\n  - " + unit(), False),
 ("a nested units: key is not units:", "x:\n  units:\n    - " + unit(), False),
 ("value with a different case", "units:\n  - id: MySQL\n    kind: database\n    language: mysql\n    path: mysql\n", False),
 ("mismatched quotes 'mysql\"", "units:\n  - id: 'mysql\"\n    kind: database\n    language: mysql\n    path: mysql\n", "unterminated single quote"),
 ("mismatched quotes \"mysql'", "units:\n  - id: \"mysql'\n    kind: database\n    language: mysql\n    path: mysql\n", "unterminated double quote"),
 ("text after a closing quote", "units:\n  - id: 'mysql'x\n", "text after the closing quote"),
 ("plain `id: mysql, kind: ...` on a block line", "units:\n  - id: mysql, kind: database, language: mysql, path: mysql\n", "plain scalar holds"),
 ("tab indentation", "units:\n\t- id: mysql\n", "tab in the indentation"),
 ("tab after spaces", "units:\n  \t- id: mysql\n", "tab in the indentation"),
 ("indented item after ---", "units:\n  - id: other\n---\n  - " + unit(), "second document"),
 ("second document after content", "units: []\n---\nunits:\n  - " + unit(), "second document"),
 ("document end marker then more", "units: []\n...\nunits:\n  - " + unit(), "second document"),
 ("anchor on an entry", "units:\n  - &u { id: mysql, kind: database, language: mysql, path: mysql }\n", "anchor `&u`"),
 ("alias entry", "units:\n  - *u\n", "alias `*u`"),
 ("alias as a value", "units:\n  - id: *x\n", "alias `*x`"),
 ("tag", "units:\n  - !!map { id: mysql }\n", "tag `!!map`"),
 ("merge key", "units:\n  - <<: *base\n", "alias"),
 ("duplicate key in an entry", "units:\n  - id: mysql\n    id: other\n", "duplicate key `id`"),
 ("duplicate units key", "units: []\nunits: []\n", "duplicate top-level key"),
 ("scalar entry", "units:\n  - mysql\n", "not a `key: value` line"),
 ("scalar flow entry", "units: [ mysql ]\n", "must be a mapping"),
 ("unterminated flow map", "units:\n  - { id: mysql, kind: database\n", "unterminated flow map"),
 ("unterminated flow sequence", "units: [ { id: mysql }\n", "unterminated flow sequence"),
 ("entry indented under another", "units:\n  - id: mysql\n   kind: database\n", "indentation"),
 ("plain scalar continued on a deeper line", "units:\n  - id: mysql\n      x\n", "continues on a deeper line"),
 ("quoted scalar continued on a deeper line", "units:\n  - id: \"mysql\"\n      x\n", "continues on a deeper line"),
 ("units as a map, not a list", "units: { id: mysql, kind: database, language: mysql, path: mysql }\n", "must be a list"),
 ("BOM-prefixed file is read", "\ufeffunits:\n  - " + unit(), True),
 ("BOM then a tab is still refused", "\ufeffunits:\n\t- id: mysql\n", "tab in the indentation"),
 ("block scalar |", "units:\n  - id: |\n      mysql\n", "block scalar"),
 ("block scalar >-", "units:\n  - id: >-\n      mysql\n", "block scalar"),
 ("escape in double quotes", "units:\n  - id: \"\\x6dysql\"\n", "unsupported escape"),
 ("escaped quote in double quotes is read", "units:\n  - id: \"my\\\"sql\"\n", False),
 ("quoted value spanning lines", "units:\n  - id: \"mysql\n    kind: x\"\n", "unterminated double quote"),
]
bad = 0
def report(name, good, why=""):
    global bad
    print(("PASS " if good else "FAIL ") + name + ("" if good else ": " + why)); bad += (not good)
for name, text, want in cases:
    try: got = r.registered(text, W); msg = ""
    except r.RepoYamlError as e: got, msg = "refused", str(e)
    if isinstance(want, str): good = got == "refused" and want in msg and msg.startswith("repo.yaml line ")
    else: good = got is want
    report("PARSER " + name, good, "got %r %s" % (got, msg))
# the command line: exit 0 registered, 1 not registered, 2 refused with the message on stderr
def cli(text, *kv):
    p = T + "/cli.yaml"; open(p, "w").write(text)
    q = subprocess.run([sys.executable, "-I", "-B", src + "/repo_units.py", p] + list(kv), capture_output=True, text=True); return q.returncode, q.stderr
rc, _ = cli("units:\n  - " + unit(), "id=mysql", "kind=database"); report("CLI registered -> exit 0", rc == 0, rc)
rc, _ = cli("units:\n  - " + unit(), "id=nope"); report("CLI not registered -> exit 1", rc == 1, rc)
rc, err = cli("units:\n\t- id: mysql\n", "id=mysql"); report("CLI refused -> exit 2 with the message", rc == 2 and "tab in the indentation" in err, "%s %s" % (rc, err))
rc, err = cli("units: []\n"); report("CLI without key=value -> usage, exit 2", rc == 2 and "usage" in err, "%s %s" % (rc, err))
q = subprocess.run([sys.executable, "-I", "-B", src + "/repo_units.py", T + "/missing.yaml", "id=x"], capture_output=True, text=True)
report("CLI unreadable file -> exit 2", q.returncode == 2 and "repo_units:" in q.stderr, "%s %s" % (q.returncode, q.stderr))
print("RESULT %d" % bad)
PY
python3 -I -B -c "$TABLE" "$SRC" "$T" > "$T/py.out" 2>&1; py_rc=$?
cat "$T/py.out"
np=$(grep -c '^PASS ' "$T/py.out"); nf=$(grep -c '^FAIL ' "$T/py.out")
ok=$((ok+np)); failed=$((failed+nf))
if [ "$py_rc" != 0 ] || ! grep -q '^RESULT ' "$T/py.out"; then failed=$((failed+1)); echo "FAIL parser table did not complete (rc=$py_rc)"; fi

# MUTATIONS of the parser: each broken rule must turn a named probe RED (else the table proves nothing)
mutate_py() { # mutate_py NAME OLD NEW EXPECTED-FAIL-SUBSTRING
  local d="$T/mut-$1"; mkdir -p "$d"; cp "$SRC/repo_units.py" "$d/"
  python3 -I -B - "$d/repo_units.py" "$2" "$3" <<'PYM' || { failed=$((failed+1)); echo "FAIL MUTANT $1: anchor not found"; return; }
import sys
p, old, new = sys.argv[1:4]; s = open(p).read()
if old not in s: sys.exit(1)
open(p, "w").write(s.replace(old, new, 1))
PYM
  local o; o=$(python3 -I -B -c "$TABLE" "$d" "$T" 2>&1)
  mo=$ok
  if grep -q "^FAIL PARSER $4" <<<"$o"; then ok=$((ok+1)); echo "PASS MUTANT $1 is RED on '$4'"; else failed=$((failed+1)); echo "FAIL MUTANT $1: stayed green on '$4'"; fi
  if [[ $ok -gt $mo ]]; then echo "MUTATION-RED: $1"; fi
}
mutate_py exact-key 're.match(r"^units[ \t]*:(\s|$)", t)' 're.match(r"^[a-z-]*units[ \t]*:(\s|$)", t)' "a sub-units: key is not units:"
mutate_py own-column 'while j < len(lines) and lines[j][1] > col:' 'while j < len(lines) and False:' "nested map's id does not overwrite"
mutate_py quote-match 'if q:
        _err(n, "unterminated' 'if False:
        _err(n, "unterminated' 'mismatched quotes'
mutate_py tabs 'if "\t" in lead:' 'if False:' "tab indentation"
mutate_py second-doc 'if seen_content or ndoc:' 'if False:' "indented item after ---"
mutate_py scalar-continuation 'if isinstance(v, str) and cont:' 'if False:' "plain scalar continued"
mutate_py bom 'text.lstrip("\ufeff")' 'text' "BOM-prefixed file is read"
mutate_py escapes "if s[i + 1] not in" "if False and s[i + 1] not in" "escape in double quotes"
mutate_py anchors 'kind = {"&"' 'return; kind = {"&"' "anchor on an entry"
echo "$ok ok, $failed failed"
[ "$failed" = 0 ]
