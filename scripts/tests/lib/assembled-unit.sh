#!/usr/bin/env bash
# shellcheck disable=SC2154  # tmp, here, mods_dir, ok, bad, skipped are set by au_init in the sourcing suite
# lib/assembled-unit.sh -- shared library of the assembled-unit suites (scripts/tests/assembled-unit-*-selftest.sh). SOURCED, never run.
# One module table (RUN / SKIP), the registration check (a unit module that ships check-fast and is in neither list fails), the
# per-module check-fast cases (layouts monorepo and single: assemble ONCE per layout, copy per mutation) and the per-module
# `make verify` cases (layout monorepo only, docker shim). A thin suite file picks its modules and calls au_* functions.
# Every module-selftest run whose result is asserted keeps its FULL output: on a failure the last 40 lines are printed.
# derived-from: scripts/assemble.py (module.json at a module root is always excluded; repo.yaml is generated in layout monorepo) -- candidate, pinning: false, ttl: 2027-06-30

# The monorepo layout is assembled WITH a real sibling service unit: a unit check that walks the repository root instead of its own directory
# reads the service's scripts and goes red here, which a lone-unit repository never shows.
# It also carries three modules that OWN root scripts/ files (cache-redis, broker-nats, broker-rabbitmq): a check that scans the shared root scripts/ judges their
# files and goes red. A row for one of those two modules leaves it out of its own sibling list (no module twice).
AU_SIBLING=(--unit service-go:catalog --slot OWNER=acme --slot SERVICE=catalog)
au_siblings() { local x; printf '%s\n' "${AU_SIBLING[@]}"; for x in cache-redis broker-nats broker-rabbitmq; do [ "$x" = "$1" ] || printf '%s\n%s\n' --module "$x"; done; }
# `norepo:<reason>` is a deviation, so it is narrow: a non-empty reason, and only a module listed here (a unit whose check never reads repo.yaml).
AU_NOREPO_ALLOW=" db-opensearch "
# au_norepo_ok MODULE TOL: 0 when TOL is a well-formed norepo declaration of an allowed module
au_norepo_ok() { local reason=${2#norepo:}; [ "$reason" != "$2" ] && [ -n "${reason//[[:space:]]/}" ] && case "$AU_NOREPO_ALLOW" in *" $1 "*) return 0;; esac; return 1; }
au_init() {
  umask 022
  here="$(cd "$(dirname "${BASH_SOURCE[1]}")/../.." && pwd)"
  mods_dir="$here/prod-new/modules"
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/assembled-unit.XXXXXX")" || exit 2
  trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
  ok=0; bad=0; skipped=0
}
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1${2:+ -- $2}"; }
green() { if [ "$3" -eq 0 ] && grep -Eq -- "$4" "$2"; then pass "$1"; else fail "$1" "rc=$3 $(tail -n 2 "$2" | tr '\n' ' ')"; fi; }
red() { if [ "$3" -ne 0 ] && grep -Eq -- "$5" "$2" && ! grep -Eq -- "$4" "$2"; then pass "$1"; else fail "$1" "rc=$3 want /$5/, got $(tail -n 2 "$2" | tr '\n' ' ')"; fi; }
subst() { python3 -I - "$1" "$2" "$3" <<'PY'
import sys
p, a, b = sys.argv[1:4]; s = open(p).read()
sys.exit(1) if s.count(a) != 1 else open(p, "w").write(s.replace(a, b))
PY
}

# module|unit|check|module selftest|green line|file to delete|manifest-on flip (old|new)|unit breakage (old|new)|root-arg style|unit kind|unit language|tol
# tol: `1` = the unit's own check-fast reads a repo.yaml in block style / reordered keys, so those two cases RUN. Anything else is the REASON they
# are skipped (a string without `|`; `norepo:<reason>` for a unit whose check never reads repo.yaml: it skips all four repo.yaml cases, each visibly): each skipped case prints `skip <module>: <case>: <reason>` and counts in the final `skipped` total. A bare `0`
# or an empty field is a FAIL: a skip with no stated reason is silent by another name.
RUN=(
 "db-sqlite|sqlite|sqlite-check.sh|sqlite-selftest-core.sh|^FAIL 0\$|pragmas.sql|ONLY=\"\"; MANIFEST=\"\"|ONLY=\"\"; MANIFEST=1|\"language\":\"sqlite\"|\"language\":\"zz\"|flag|database|sqlite|1"
 "db-mongo|mongo|mongo-check.sh|mongo-selftest-core.sh|^FAIL 0\$|image.lock|MANIFEST=\"\"|MANIFEST=1|\"language\": \"mongodb\"|\"language\": \"zz\"|flag|database|mongodb|1"
 "broker-nats|nats|nats-check.sh|nats-selftest.sh|^nats-check: FAIL 0\$|README.md|manifest=\"\"; dir=\"\"|manifest=1; dir=\"\"|\"kind\": \"broker\"|\"kind\": \"zz\"|pos|broker|nats|1"
 "broker-rabbitmq|rabbitmq|rabbitmq-check.sh|rabbitmq-selftest.sh|^rabbitmq-check: FAIL 0\$|README.md|manifest=\"\"; dir=\"\"|manifest=--manifest; dir=\"\"|\"kind\": \"broker\"|\"kind\": \"zz\"|pos|broker|rabbitmq|1"
 "cache-redis|redis|cache-check.sh|cache-selftest.sh|^cache-check: OK\$|README.md|MANIFEST=\"\"; DIR=\"\"|MANIFEST=1; DIR=\"\"|\"language\": \"redis\"|\"language\": \"zz\"|pos|cache|redis|1"
 "db-mysql|mysql|mysql-check.sh|mysql-selftest.sh|^FAIL 0\$|image.lock|MANIFEST=0; ONLY=|MANIFEST=1; ONLY=|\"language\": \"mysql\"|\"language\": \"zz\"|flag|database|mysql|1"
 "db-opensearch|opensearch|opensearch-check.sh|opensearch-selftest.sh|^FAIL 0\$|image.lock|MANIFEST=0; ONLY=|MANIFEST=1; ONLY=|\"language\": \"opensearch\"|\"language\": \"zz\"|flag|database|opensearch|norepo:the unit check-fast does not read repo.yaml (the root monorepo_check owns the unit entry)"
 "db-cassandra|cassandra|cassandra-check.sh|cassandra-selftest.sh|^FAIL 0\$|image.lock|MANIFEST=0; ONLY=|MANIFEST=1; ONLY=|\"language\": \"cassandra\"|\"language\": \"zz\"|flag|database|cassandra|1"
 "db-sqlserver|sqlserver|sqlserver-check.sh|sqlserver-selftest.sh|^FAIL 0\$|image.lock|MANIFEST=0; ONLY=|MANIFEST=1; ONLY=|\"language\": \"sqlserver\"|\"language\": \"zz\"|flag|database|sqlserver|1"
 "db-oracle|oracle|oracle-check.sh|oracle-selftest.sh|^FAIL 0\$|image.lock|MANIFEST=0; ONLY=|MANIFEST=1; ONLY=|\"language\": \"oracle\"|\"language\": \"zz\"|flag|database|oracle|1"
 "db-dynamodb|dynamodb|dynamodb-check.sh|dynamodb-selftest.sh|^FAIL 0\$|image.lock|ONLY=\"\"; MANIFEST=\"\"|ONLY=\"\"; MANIFEST=1|\"language\":\"dynamodb\"|\"language\":\"zz\"|flag|database|dynamodb|1"
 "db-clickhouse|clickhouse|clickhouse-check.sh|clickhouse-selftest.sh|^FAIL 0\$|image.lock|MANIFEST=0; ONLY=|MANIFEST=1; ONLY=|\"language\": \"clickhouse\"|\"language\": \"zz\"|flag|database|clickhouse|repo.yaml reader accepts flow style only until it adopts the shared parser"
 "broker-sqs|sqs|sqs-check.sh|-|^sqs-check: 0 FAIL\$|image.lock||||||||"
)
SKIP=(
 "broker-kafka|its check-fast runs a pinned container (Docker)"
 "broker-pulsar|its check-fast runs a pinned container (Docker)"
 "cache-memcached|its check-fast runs a pinned container (Docker)"
)

au_registration() {
# discovery: a unit module (database/cache/broker/infra) whose shipped Makefile has a check-fast target
found=()
for d in "$mods_dir"/*/; do
  m=$(basename "$d")
  grep -Eq '"unit_kind": *"(database|cache|broker|infra)"' "$d/module.json" 2>/dev/null || continue
  grep -lE '^check-fast:' "$d"*/Makefile >/dev/null 2>&1 || continue
  found+=("$m")
done
declared=" "; for r in "${RUN[@]}" "${SKIP[@]}"; do declared="$declared${r%%|*} "; done
for m in "${found[@]}"; do case "$declared" in *" $m "*) ;; *) fail "discovery: $m ships check-fast and is in neither RUN nor SKIP" ;; esac; done
for r in "${RUN[@]}"; do m=${r%%|*}; case " ${found[*]} " in *" $m "*) ;; *) fail "discovery: RUN lists $m but it is not a discovered check-fast module" ;; esac; done
for r in "${SKIP[@]}"; do m=${r%%|*}; case " ${found[*]} " in *" $m "*) echo "skip $m: ${r#*|}" ;; esac; done
  pass "discovery: ${#found[@]} check-fast modules, every one declared"
}
au_vrow() { local r; for r in "${ROWS[@]}"; do [ "${r%%|*}" = "$1" ] && { echo "$r"; return; }; done; }
au_tally() { cat "$1"; ok=$((ok + $(grep -c '^ok   ' "$1"))); bad=$((bad + $(grep -c '^FAIL ' "$1"))); skipped=$((skipped + $(grep -c '^skip ' "$1"))); }
au_row() { local r; for r in "${RUN[@]}"; do [ "${r%%|*}" = "$1" ] && { echo "$r"; return; }; done; }
au_check_body() {
  local row=$1 o
  IFS='|' read -r m u chk st gl victim flipold flipnew brkold brknew style kind lang tol <<<"$row"
  mod="$mods_dir/$m"; o="$tmp/o-$m"
  [ -f "$mod/scripts/$chk" ] || { fail "$m: module present" "$mod"; return; }
  runchk() { local root=$1; shift; if [ "$style" = flag ]; then bash "$root/scripts/$chk" "$@" --root "$root"; else bash "$root/scripts/$chk" "$@" "$root"; fi; }

  local sib; mapfile -t sib < <(au_siblings "$m")
  # assemble both layouts serially (cheap), then run the layouts, the repo.yaml cases and the module-tree cases as background jobs
  # (disjoint dirs and per-job log files; outputs concatenated in a fixed order, so the case set and the ok count are unchanged)
  for layout in monorepo single; do
    asm="$tmp/$m-$layout"
    if [ "$layout" = monorepo ]; then extra=(--module monorepo-root --module "$m" --slot REPO=demo-repo "${sib[@]}"); else extra=(--module "$m"); fi
    if ! python3 -I -B "$here/scripts/assemble.py" --modules-dir "$mods_dir" --dest "$asm" --layout "$layout" "${extra[@]}" >"$o.asm" 2>&1; then
      fail "$m/$layout: assemble" "$(tail -n 1 "$o.asm")"; return; fi
    [ ! -e "$asm/module.json" ] && [ ! -e "$asm/$u/module.json" ] || { fail "$m/$layout: premise: module.json is not placed"; return; }
  done
  cp -R "$tmp/$m-monorepo" "$tmp/pm-$m"  # pristine monorepo for the repo.yaml cases (the layout jobs run make in the original)
  au_layout_part() {
    local layout=$1 asm="$tmp/$m-$1" o="$tmp/o-$m-$1"
    make -C "$asm/$u" check-fast >"$o" 2>&1; green "$m/$layout: assembled unit make check-fast is green" "$o" $? "$gl"
    if [ -n "$flipold" ]; then
      cp -R "$asm" "$tmp/a-$m-$layout"
      if subst "$tmp/a-$m-$layout/scripts/$chk" "$flipold" "$flipnew"; then
        make -C "$tmp/a-$m-$layout/$u" check-fast >"$o" 2>&1; red "$m/$layout: (a) manifest rule on by default -> RED naming module.json" "$o" $? "$gl" 'module\.json'
      else fail "$m/$layout: (a) mutation applied"; fi
    fi
    cp -R "$asm" "$tmp/b-$m-$layout"
    if [ -f "$tmp/b-$m-$layout/$u/$victim" ] && rm "$tmp/b-$m-$layout/$u/$victim"; then
      make -C "$tmp/b-$m-$layout/$u" check-fast >"$o" 2>&1; red "$m/$layout: (b) placed file $victim deleted -> RED" "$o" $? "$gl" 'FAIL|RED'
    else fail "$m/$layout: (b) mutation applied"; fi
  }
  au_ry_part() {
  ry() { # name, want (green|red), python body editing `t` (the file text)
    local o="$tmp/o-$m-y$1" c="$tmp/y-$m-$1"; rm -rf "$c"; cp -R "$tmp/pm-$m" "$c"
    python3 -I - "$c/repo.yaml" "$u" "$kind" "$lang" "$3" <<'PY' || { fail "$m: repo.yaml case $1 applied"; return; }
import re, sys
p, u, kind, lang, mode = sys.argv[1:6]; t = open(p).read()
flow = '  - { id: "%s", kind: "%s", language: "%s", path: "%s" }' % (u, kind, lang, u)
assert flow in t
new = {"block": '  - id: "%s"\n    kind: "%s"\n    language: "%s"\n    path: "%s"' % (u, kind, lang, u),
       "reorder": '  - { path: "%s", language: "%s", kind: "%s", id: "%s" }' % (u, lang, kind, u),
       "badlang": flow.replace('language: "%s"' % lang, 'language: "zz"'),
       "badpath": flow.replace('path: "%s"' % u, 'path: "zz"'),
       "badkind": flow.replace('kind: "%s"' % kind, 'kind: "zz"')}[mode]
open(p, "w").write(t.replace(flow, new))
PY
    make -C "$c/$u" check-fast >"$o" 2>&1; local rc=$?
    if [ "$2" = green ]; then green "$m: repo.yaml $3 accepted" "$o" $rc "$gl"; else red "$m: repo.yaml $3 refused" "$o" $rc "$gl" 'repo\.yaml|REPO-YAML|repo-yaml'; fi
  }
  if [ "${tol#norepo:}" != "$tol" ] && ! au_norepo_ok "$m" "$tol"; then fail "$m: tol '$tol' is refused: norepo needs a non-empty reason and a module on the allowlist ($AU_NOREPO_ALLOW)"
  elif [ "${tol#norepo:}" != "$tol" ]; then  # the unit's check never reads repo.yaml: all four repo.yaml cases are skipped, each visibly, with the reason
    for c in "block style accepted" "reordered keys accepted" "wrong language refused" "wrong path refused"; do echo "skip $m: repo.yaml $c: ${tol#norepo:}"; done
  elif [ "$tol" = 1 ]; then ry 1 green block >"$tmp/ry-$m-1" 2>&1 & ry 2 green reorder >"$tmp/ry-$m-2" 2>&1 &
    wait; cat "$tmp/ry-$m-1" "$tmp/ry-$m-2"
  elif [ -z "$tol" ] || [ "$tol" = 0 ]; then fail "$m: tol is '${tol}': a skipped repo.yaml case needs a reason string"
  else echo "skip $m: repo.yaml block style accepted: $tol"; echo "skip $m: repo.yaml reordered keys accepted: $tol"; fi
  if [ "${tol#norepo:}" = "$tol" ]; then ry 3 red badlang >"$tmp/ry-$m-3" 2>&1 & ry 4 red badpath >"$tmp/ry-$m-4" 2>&1 &
    wait; cat "$tmp/ry-$m-3" "$tmp/ry-$m-4"; fi
  }
  au_tree_part() {
  local o="$tmp/o-$m-tree"
  # module tree
  cp -R "$mod" "$tmp/t-$m"; runchk "$tmp/t-$m" --manifest >"$o" 2>&1; green "$m: module tree --manifest is green" "$o" $? "$gl"
  cp -R "$mod" "$tmp/d-$m"
  if rm "$tmp/d-$m/module.json"; then
    runchk "$tmp/d-$m" --manifest >"$o" 2>&1; red "$m: --manifest without module.json -> RED naming it" "$o" $? "$gl" 'module\.json'
    runchk "$tmp/d-$m" >"$o" 2>&1; green "$m: no flag, no module.json -> the manifest rule is not evaluated" "$o" $? "$gl"
    grep -q 'module\.json' "$o" && fail "$m: no flag prints nothing about module.json"
  else fail "$m: module.json deletion applied"; fi
  cp -R "$mod" "$tmp/j-$m"
  if subst "$tmp/j-$m/module.json" "$brkold" "$brknew"; then
    runchk "$tmp/j-$m" --manifest >"$o" 2>&1; red "$m: --manifest with a broken unit declaration -> RED" "$o" $? "$gl" 'module\.json|MODULE-JSON'
  else fail "$m: broken unit declaration applied"; fi

  # the module selftest keeps its manifest cases in the module tree: announced on its first lines (read with head, which ends the
  # selftest early: the full run is assembled-unit-verify-selftest.sh), and its source passes the flag on a non-comment line
  probe() { SELFTEST_ANNOUNCE_ONLY=1 timeout -s KILL 8 bash "$1/scripts/tests/$st" >"$o.probe" 2>&1; grep -qx 'manifest cases: run' "$o.probe"; }
  probe "$tmp/t-$m" && pass "$m: the module tree selftest announces 'manifest cases: run'" || fail "$m: the module tree selftest announces 'manifest cases: run'"
  probe "$tmp/d-$m" && fail "$m: mutation: the same assertion on a copy without module.json goes RED" || pass "$m: mutation: the same assertion on a copy without module.json goes RED"
  code=$(grep -v '^[[:space:]]*#' "$mod/scripts/tests/$st")
  # two spellings, recognised by au_flag_passed (below): the flag array, or, for a check that runs one process over a batch file, MF=1 whose value
  # is WRITTEN INTO the batch line
  au_flag_passed "$code" \
    && pass "$m: the module selftest passes --manifest on a non-comment invocation" || fail "$m: the module selftest passes --manifest on a non-comment invocation" "$st"
  }
  local j
  for j in monorepo single; do au_layout_part "$j" >"$tmp/lp-$m-$j" 2>&1 & done
  if [ -n "$flipold" ]; then au_ry_part >"$tmp/lp-$m-ry" 2>&1 & au_tree_part >"$tmp/lp-$m-tree" 2>&1 & fi
  wait
  cat "$tmp/lp-$m-monorepo" "$tmp/lp-$m-single"
  if [ -n "$flipold" ]; then cat "$tmp/lp-$m-ry" "$tmp/lp-$m-tree"; fi
  return 0
}

# au_flag_passed SOURCE: does a module selftest (comment lines already removed) pass the manifest flag to its check? Two spellings.
# (1) flag array: MANI=--manifest / MF=(--manifest) set, and a `CHECK`/`check` invocation that expands it.
# (2) batch: MF=1 set under the module.json test, the check run with `--batch <file>`, and the batch line written by an `open(batch, "w").write(`
#     whose argument (before any inline comment) carries the EXACT tuple `(r, 1 if MF else 0)` for each root: the VALUE written must be that
#     expression (a 0 beside a dead `_k = 1 if MF else 0`, or `0 * (1 if MF else 0)`, is refused). A text match, by design: the cheap behavioural
#     probe (the count-only hook) never runs the batch, so it cannot see the column; the full behaviour is the module's own CI job.
# one docker call carrying `promtool check rules <args without ; | &> && promtool test rules`: the test runs whenever the check passes
AU_PROMTOOL_BOTH='check rules[^;|&]*&&[^;|&]*promtool test rules'
au_flag_passed() {
  { grep -Eq '(MANI=--manifest|MF=\(--manifest\))' <<<"$1" && grep -Eq '(CHECK|check)" .*\$\{(MANI|MF)' <<<"$1"; } \
    || { grep -Eq 'if \[ -f "\$MOD/module\.json" \]; then MF=1;' <<<"$1" && grep -Eq '"--batch", *batch' <<<"$1" \
         && grep -Eq 'open\(batch, *"w"\)\.write\([^#]*\(r, 1 if MF else 0\) for r, _, _ in roots' <<<"$1"; } \
    || au_flag_passed_rows "$1"
}
# the third spelling (db-sqlserver): the shell announces MF=1 and hands "$MF" to the one python process, whose mutant rows are appended with
# `1 if MF else 0` and checked by `--batch` calls over chunks of those rows (the batch is split into concurrent chunks, each a `--batch` call). Every line is anchored at both ends, so a trailing `; _k = ...`, an inline comment or a dead copy of
# the expression elsewhere does not satisfy it.
# au_live_lines TEXT: TEXT without comment lines and without the bodies of DEAD heredocs (`: <<'X' ... X`, the no-op command); the body of a heredoc a real
# command reads (`python3 - ... <<'PY'`, with or without a leading `exec`) is live code and stays.
au_live_lines() {
  awk -v q="'" '
    dead { t = $0; if (dh_dash) sub(/^[ \t]+/, "", t); if (t == tag) dead = 0; next }
    /^[[:space:]]*#/ { next }
    match($0, /^[[:space:]]*:[[:space:]]+<<-?[[:space:]]*["\047]?[A-Za-z_][A-Za-z0-9_]*["\047]?/) {
      d = substr($0, RSTART, RLENGTH); dh_dash = (d ~ /<<-/); gsub(/^.*<<-?[[:space:]]*["\047]?|["\047]$/, "", d); tag = d; dead = 1; next }
    { print }' <<<"$1"
}
au_flag_passed_rows() {
  local live; live=$(au_live_lines "$1"); set -- "$live"
  grep -Eq '^if \[ -f "\$MOD/module\.json" \]; then MF=1;' <<<"$1" \
    && grep -Eq '^(exec )?python3 -I - "\$MOD" "\$CHECK" "\$T" "\$MF" ' <<<"$1" \
    && grep -Eq '^MOD, CHECK, T, MF, ONLY = sys\.argv\[1\], sys\.argv\[2\], sys\.argv\[3\], sys\.argv\[4\] == "1", sys\.argv\[5\]$' <<<"$1" \
    && grep -Eq '^[[:space:]]*lines\.append\("%s\\t%d\\t" % \(d, 1 if MF else 0\)\); meta\.append\(\(kind, name, rule, frag, d\)\)$' <<<"$1" \
    && grep -Eq '^    procs\.append\(subprocess\.Popen\(\["bash", CHECK, "--batch", bf\], ' <<<"$1"
}
# au_lib_selftest: the recogniser above against the real selftest (accepted) and the evasions (each refused). Called by three suites (clickhouse, cassandra, sqlserver), so its cases count once in each.
au_lib_selftest() {
  au_norepo_ok db-opensearch "norepo:a reason" && pass "lib: norepo with a reason on an allowed module is accepted" || fail "lib: norepo with a reason on an allowed module is accepted"
  au_norepo_ok db-opensearch "norepo:" && fail "lib: norepo with an EMPTY reason is refused" || pass "lib: norepo with an EMPTY reason is refused"
  au_norepo_ok db-opensearch "norepo:   " && fail "lib: norepo with a blank reason is refused" || pass "lib: norepo with a blank reason is refused"
  au_norepo_ok db-mysql "norepo:a reason" && fail "lib: norepo on a module outside the allowlist is refused" || pass "lib: norepo on a module outside the allowlist is refused"

  local f="$mods_dir/db-clickhouse/scripts/tests/clickhouse-selftest.sh" src
  src=$(grep -v '^[[:space:]]*#' "$f")
  au_flag_passed "$src" && pass "lib: the real clickhouse selftest passes the manifest flag (accepted)" || fail "lib: the real clickhouse selftest is recognised"
  # evasion 1: the batch line carries 0 and a dead `_keep = 1 if MF else 0` line satisfies a loose grep
  local ev1=${src//\(r, 1 if MF else 0\)/(r, 0)}
  [ "$ev1" != "$src" ] || { fail "lib: evasion 1 applied"; return; }
  ev1="$ev1"$'\n_keep = 1 if MF else 0'
  au_flag_passed "$ev1" && fail "lib: evasion (batch writes 0, dead '1 if MF else 0' line) is refused" || pass "lib: evasion (batch writes 0, dead '1 if MF else 0' line) is refused"
  # evasion 2: the expression only in an inline comment of the write line
  local ev2=${src//\(r, 1 if MF else 0\)/(r, 0)  # 1 if MF else 0}
  [ "$ev2" != "$src" ] || { fail "lib: evasion 2 applied"; return; }
  au_flag_passed "$ev2" && fail "lib: evasion (expression only in an inline comment) is refused" || pass "lib: evasion (expression only in an inline comment) is refused"
  # evasion 3: the value is multiplied away; evasion 4: a 0 in the tuple, the expression on the same line after a `;`
  local ev3=${src//\(r, 1 if MF else 0\)/(r, 0 * (1 if MF else 0))}
  [ "$ev3" != "$src" ] || { fail "lib: evasion 3 applied"; return; }
  au_flag_passed "$ev3" && fail "lib: evasion (0 * (1 if MF else 0)) is refused" || pass "lib: evasion (0 * (1 if MF else 0)) is refused"
  local ev4=${src//\(r, 1 if MF else 0\)/(r, 0)}; ev4=${ev4//for r, _, _ in roots))/for r, _, _ in roots)); _k = 1 if MF else 0}
  [ "$ev4" != "$src" ] || { fail "lib: evasion 4 applied"; return; }
  au_flag_passed "$ev4" && fail "lib: evasion (0 in the tuple, '; _k = 1 if MF else 0' on the same line) is refused" || pass "lib: evasion (0 in the tuple, '; _k = 1 if MF else 0' on the same line) is refused"
  # the db-sqlserver spelling (rows appended with `1 if MF else 0`, one --batch call): the real selftest is accepted, each evasion refused
  local f2="$mods_dir/db-sqlserver/scripts/tests/sqlserver-selftest.sh" src2 ev
  src2=$(grep -v '^[[:space:]]*#' "$f2")
  au_flag_passed "$src2" && pass "lib: the real sqlserver selftest passes the manifest flag (accepted)" || fail "lib: the real sqlserver selftest is recognised"
  ev=${src2//\(d, 1 if MF else 0\)); meta/\(d, 0)); meta}
  [ "$ev" != "$src2" ] || { fail "lib: rows evasion 1 applied"; return; }
  au_flag_passed "$ev" && fail "lib: rows evasion (the mutant rows carry 0) is refused" || pass "lib: rows evasion (the mutant rows carry 0) is refused"
  ev=${src2//\(d, 1 if MF else 0\)); meta.append\(\(kind, name, rule, frag, d\)\)/\(d, 0)); meta.append((kind, name, rule, frag, d))  # (d, 1 if MF else 0)}
  [ "$ev" != "$src2" ] || { fail "lib: rows evasion 2 applied"; return; }
  au_flag_passed "$ev" && fail "lib: rows evasion (the expression only in an inline comment) is refused" || pass "lib: rows evasion (the expression only in an inline comment) is refused"
  ev=${src2//then MF=1;/then MF=0;}
  [ "$ev" != "$src2" ] || { fail "lib: rows evasion 3 applied"; return; }
  au_flag_passed "$ev" && fail "lib: rows evasion (the shell announces MF=0) is refused" || pass "lib: rows evasion (the shell announces MF=0) is refused"
  local pb='"--batch", bf' pn='"--batchless", bf'; ev=${src2//"$pb"/"$pn"}
  [ "$ev" != "$src2" ] || { fail "lib: rows evasion 4 applied"; return; }
  au_flag_passed "$ev" && fail "lib: rows evasion (no --batch call) is refused" || pass "lib: rows evasion (no --batch call) is refused"
  # the interpreter line may or may not start with `exec` (the module dropped it so its EXIT trap can remove the temp dir): both accepted; the property is that the python process is handed "$MF"
  local pa=$'\npython3 -I - "$MOD"' pb2=$'\nexec python3 -I - "$MOD"' pm='"$MF" "${SELFTEST_ONLY_RULE:-}"' pn2='"${SELFTEST_ONLY_RULE:-}"'
  ev=${src2//"$pa"/"$pb2"}
  [ "$ev" != "$src2" ] || { fail "lib: shape case (exec form) applied"; return; }
  au_flag_passed "$ev" && pass "lib: the sqlserver interpreter line WITH exec is accepted" || fail "lib: the sqlserver interpreter line WITH exec is accepted"
  ev=${src2//"$pm"/"$pn2"}
  [ "$ev" != "$src2" ] || { fail "lib: shape case (no MF argument) applied"; return; }
  au_flag_passed "$ev" && fail "lib: the interpreter line that is not handed the manifest flag is refused" || pass "lib: the interpreter line that is not handed the manifest flag is refused"
  # the dead-heredoc evasion: the five anchored lines present only inside `: <<'X' ... X` (the real script's own python heredoc is live and kept)
  ev=$(grep -Ev '^(if \[ -f "\$MOD/module\.json"|(exec )?python3 -I - |MOD, CHECK, T, MF, ONLY = |[[:space:]]*lines\.append\("%s\\t%d|r = subprocess\.run\(\["bash", CHECK, "--batch")' <<<"$src2")
  [ "$ev" != "$src2" ] || { fail "lib: rows evasion 5 applied"; return; }
  ev=$(printf '%s\n' "$ev" ": <<'X'" "$(grep -E '^(if \[ -f "\$MOD/module\.json"|(exec )?python3 -I - |MOD, CHECK, T, MF, ONLY = |[[:space:]]*lines\.append\("%s\\t%d|r = subprocess\.run\(\["bash", CHECK, "--batch")' <<<"$src2")" "X")
  au_flag_passed "$ev" && fail "lib: rows evasion (the five lines only inside a dead : <<'X' heredoc) is refused" || pass "lib: rows evasion (the five lines only inside a dead : <<'X' heredoc) is refused"
  # the promtool single-call form: `&&` keeps the test reachable (accepted); `||`, `;`, `|` are refused. NOTE `check rules a ; true ; promtool test rules` in ONE call
  # was never accepted on origin/master either (master required two calls, n>=2); it stays refused here.
  local sep
  printf '%s\n' "sh -c promtool check rules a.yml && promtool test rules t.yml" | grep -Eq "$AU_PROMTOOL_BOTH" && pass "lib: promtool check && test in one call is accepted" || fail "lib: promtool check && test in one call is accepted"
  for sep in '||' ';' '| tee x ;' '& ' '; true ;'; do
    printf '%s\n' "sh -c promtool check rules a.yml $sep promtool test rules t.yml" | grep -Eq "$AU_PROMTOOL_BOTH" && fail "lib: promtool check '$sep' test in one call is refused" || pass "lib: promtool check '$sep' test in one call is refused"
  done
}

au_shim() {
mkdir -p "$tmp/shim"
printf '#!/bin/sh\necho "$*" >> "$DOCKER_SHIM_LOG"\nexit 0\n' > "$tmp/shim/docker"; chmod +x "$tmp/shim/docker"
}
count() { grep -oE '[0-9]+ ok' "$1" | tail -n 1 | grep -oE '[0-9]+'; }
# tcount FILE: the `would run: N ok` line a module selftest prints under SELFTEST_COUNT_ONLY=1 (it counts the cases of the SAME table that drives the
# full run, with the same --manifest gate, and executes none). The full tree run is the module's own CI job; this suite takes the tree-side facts from the hook.
tcount() { sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p' "$1" | tail -n 1; }
# guard TREE_FACTS ASM_OUT cnt: the tree announces the manifest cases and WOULD run strictly more cases than the assembled repo ran
# (broker-nats has no case that reads module.json beyond the --manifest rule itself, so its count is the same either way: marker only)
guard() { local t; grep -qx 'manifest cases: run' "$1" && grep -qx 'manifest cases: skipped (no module.json: assembled repository)' "$2" \
  && { [ "$3" = 0 ] || { t=$(tcount "$1"); [ -n "$t" ] && [ "$t" -gt "$(count "$2")" ]; }; }; }
# facts DIR OUT cnt: tree-side facts without running the cases (count-only hook, or the announcement alone where the count is not compared)
facts() { local h=SELFTEST_ANNOUNCE_ONLY; [ "$3" = 0 ] || h=SELFTEST_COUNT_ONLY; env "$h=1" timeout -s KILL 30 bash "$1/scripts/tests/$st" >"$2" 2>&1; }

# module|unit|module selftest|lock (relative to the unit)|verify under the shim (1)|verify runs the module selftest (1)|counts differ (1)
ROWS=(
 "db-sqlite|sqlite|sqlite-selftest-core.sh|image.lock|1|1|1"
 "db-mongo|mongo|mongo-selftest-core.sh|observability/image.lock|1|1|1"
 "broker-nats|nats|nats-selftest.sh||0|0|0"
 "broker-rabbitmq|rabbitmq|rabbitmq-selftest.sh||0|0|0"
 "cache-redis|redis|cache-selftest.sh|observability/image.lock|1|0|1"
 "db-mysql|mysql|mysql-selftest.sh|observability/image.lock|1|1|1"
 "db-clickhouse|clickhouse|clickhouse-selftest.sh|observability/image.lock|1|1|1"
 "db-opensearch|opensearch|opensearch-selftest.sh|observability/image.lock|1|1|1"
 "db-cassandra|cassandra|cassandra-selftest.sh|observability/image.lock|1|1|1"
 "db-sqlserver|sqlserver|sqlserver-selftest.sh|observability/image.lock|1|1|0"
 "db-oracle|oracle|oracle-selftest.sh|observability/image.lock|1|1|1"
 "db-dynamodb|dynamodb|dynamodb-selftest.sh||0|0|1"
)
# au_identical MOD ASM: prints every file under the module tree's directories (unit dir, scripts/; root-level files -- module.json, README.md, .gitignore -- are not placed as such by assemble.py) that is missing from, or differs
# byte-for-byte in, the assembled repo at the SAME relative path (a unit dir and scripts/ land at the repo root in both layouts). The assembled
# repo may hold MORE files (scripts/ is shared with siblings); that is not drift. Empty output = identical.
au_identical() { local f; ( cd "$1" && find . -mindepth 2 -type f | sed 's|^\./||' | LC_ALL=C sort ) | while IFS= read -r f; do cmp -s "$1/$f" "$2/$f" || echo "$f"; done; }
# au_verify_body: the assembled layer does NOT re-run the module's mutation selftest (that is the module's own suite, on the tree). The assembled copy is
# proved byte-identical to the tree (au_identical), so the tree run's verdict carries over to it; what only the assembled layout can break (assembly
# placement, the unit Makefile's wiring and relative paths, check-fast from the assembled root, the docker-shimmed promtool calls) is exercised for real:
# `make verify` runs check-fast and the lint for real, and reaches the selftest, which runs under SELFTEST_COUNT_ONLY=1 (path resolution, the manifest-skip
# announcement and the case count, no case executed). The shared-scripts / layout cases of the selftest run in the module's own tree suite, and
# assembled-unit-<module>-selftest.sh runs check-fast per layout with its mutations.
au_verify_body() {
  local row=$1 sib
  IFS='|' read -r m u st lock verify stinv cnt <<<"$row"
  mod="$mods_dir/$m"; asm="$tmp/v-$m"; mapfile -t sib < <(au_siblings "$m")
  if ! python3 -I -B "$here/scripts/assemble.py" --modules-dir "$mods_dir" --dest "$asm" --layout monorepo --module monorepo-root --module "$m" --slot REPO=demo-repo "${sib[@]}" >"$tmp/$m.asmout" 2>&1; then
    fail "$m: assemble" "$(tail -n 1 "$tmp/$m.asmout")"; return; fi
  cp -R "$mod" "$tmp/vt-$m"
  : >"$tmp/$m.dlog"
  if [ "$verify" = 1 ]; then
    ( PATH="$tmp/shim:$PATH" DOCKER_SHIM_LOG="$tmp/$m.dlog" SELFTEST_COUNT_ONLY=1 make -C "$asm/$u" verify >"$tmp/$m.vout" 2>&1; echo $? >"$tmp/$m.vout.rc" ) &
  fi
  if [ "$stinv" = 1 ]; then cp "$tmp/$m.vout" "$tmp/$m.asm" 2>/dev/null; else
    ( SELFTEST_COUNT_ONLY=1 bash "$asm/scripts/tests/$st" >"$tmp/$m.asm" 2>&1; echo $? >"$tmp/$m.asm.rc" ) &
  fi
  wait
  if [ "$stinv" = 1 ]; then cp "$tmp/$m.vout" "$tmp/$m.asm"; cp "$tmp/$m.vout.rc" "$tmp/$m.asm.rc"; fi
  if [ "$verify" = 1 ]; then [ "$(cat "$tmp/$m.vout.rc")" = 0 ] && pass "$m: assembled make verify (docker shim) exits 0" || fail "$m: assembled make verify (docker shim) exits 0" "$(tail -n 3 "$tmp/$m.vout" | tr '\n' ' ')"; fi
  [ "$(cat "$tmp/$m.asm.rc")" = 0 ] && pass "$m: the module selftest is wired and starts in the assembled repo (count-only)" || fail "$m: the module selftest is wired and starts in the assembled repo (count-only)" "$(tail -n 3 "$tmp/$m.asm" | tr '\n' ' ')"
  facts "$tmp/vt-$m" "$tmp/$m.tree" "$cnt"
  guard "$tmp/$m.tree" "$tmp/$m.asm" "$cnt" && pass "$m: tree announces the manifest cases$([ -n "$(tcount "$tmp/$m.tree")" ] && echo " and would run $(tcount "$tmp/$m.tree") ok" || echo " (this module has no count hook, so no would-run figure)"), the assembled repo ran $(count "$tmp/$m.asm") (skips them)" \
    || fail "$m: manifest-case guard" "tree=$(tcount "$tmp/$m.tree") asm=$(count "$tmp/$m.asm")"
  # the assembled copy is the tree, byte for byte (module.json aside): the module's full selftest, run on the tree in its own suite, covers it
  d=$(au_identical "$mod" "$asm"); [ -z "$d" ] && pass "$m: the assembled module files are byte-identical to the module tree (module.json aside)" \
    || fail "$m: assembled copy drifted from the module tree" "$(head -n 3 <<<"$d" | tr '\n' ' ')"
  # mutation: a drifted byte, and a dropped file, in a copy of the assembled repo must be seen by the identity check
  f=$(cd "$mod" && find . -mindepth 2 -type f | sed 's|^\./||' | LC_ALL=C sort | head -n 1); cp -R "$asm" "$tmp/vx-$m"
  printf 'x' >>"$tmp/vx-$m/$f"; d=$(au_identical "$mod" "$tmp/vx-$m"); [ "$d" = "$f" ] && pass "$m: mutation: a byte appended to an assembled file trips the identity check" || fail "$m: mutation: byte drift not seen" "got '$d' want '$f'"
  rm "$tmp/vx-$m/$f"; d=$(au_identical "$mod" "$tmp/vx-$m"); [ "$d" = "$f" ] && pass "$m: mutation: a file dropped at assembly trips the identity check" || fail "$m: mutation: a dropped file not seen" "got '$d' want '$f'"; rm -rf "$tmp/vx-$m"
  # mutation: a tree copy that lost module.json must trip the guard
  cp -R "$mod" "$tmp/vd-$m"; rm "$tmp/vd-$m/module.json"
  facts "$tmp/vd-$m" "$tmp/$m.lost" "$cnt"
  guard "$tmp/$m.lost" "$tmp/$m.asm" "$cnt" && fail "$m: mutation: a module tree without module.json trips the guard" || pass "$m: mutation: a module tree without module.json trips the guard"
  if [ "$verify" = 1 ]; then
    exp=$(python3 -I - "$asm/$u/$lock" <<'PY'
import sys
d = {}
for l in open(sys.argv[1]):
    if " = " in l and not l.lstrip().startswith("#"):
        k, v = l.split(" = ", 1); d[k.strip()] = v.strip()
print("%s:%s@%s" % (d.get("prometheus.image", "quay.io/prometheus/prometheus"), d["prometheus.tag"], d["prometheus.digest"]))
PY
)
    n=$(grep -c "promtool" "$tmp/$m.dlog"); c=$(grep -c "check rules" "$tmp/$m.dlog"); t=$(grep -c "test rules" "$tmp/$m.dlog"); e=$(grep -c -F -- "$exp" "$tmp/$m.dlog"); b=$(grep -Ec "$AU_PROMTOOL_BOTH" "$tmp/$m.dlog")
    # two docker calls (check, test), or ONE call whose single command line runs both, sequenced with `&&` so the test cannot be skipped
    # (db-sqlserver: `promtool check rules ... && promtool test rules ...`); `||`, `;`, `|` or `&` between them is refused
    { [ "$n" -ge 2 ] || [ "$b" -ge 1 ]; } && [ "$c" -ge 1 ] && [ "$t" -ge 1 ] && [ "$e" = "$n" ] && pass "$m: verify called docker $n times, promtool check+test rules, every call on $exp" \
      || fail "$m: docker calls" "promtool=$n check=$c test=$t onimage=$e want $exp"
  fi
}

# au_run_parallel FUNC ROW...: one background job per row, outputs concatenated in order, ok/bad tallied from the lines
au_run_parallel() {
  local fn=$1 row m; shift
  for row in "$@"; do m=${row%%|*}; "$fn" "$row" >"$tmp/res-$fn-$m" 2>&1 & done
  wait
  for row in "$@"; do m=${row%%|*}; cat "$tmp/res-$fn-$m"; ok=$((ok + $(grep -c '^ok   ' "$tmp/res-$fn-$m"))); bad=$((bad + $(grep -c '^FAIL ' "$tmp/res-$fn-$m"))); skipped=$((skipped + $(grep -c '^skip ' "$tmp/res-$fn-$m"))); done
}
au_finish() {
  echo "$ok ok, $bad failed${skipped:+, $skipped skipped}"
  [ $((ok + bad)) -gt 0 ] || exit 2
  [ "$bad" -eq 0 ]
}
