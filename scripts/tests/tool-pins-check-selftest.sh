#!/usr/bin/env bash
# tool-pins-check-selftest.sh -- scripts/tool-pins-check.py over benchmarks/tool-pins.tsv. Every case runs on a COPY of the files the registry
# names (a fixture root), with the clock injected (--today), so none reads the real clock and the suite stays green at +365 days:
#   control green; a code pin the registry lacks FAILs; a registry row the code lacks FAILs; a detector that matches nothing FAILs;
#   a duplicate row FAILs; age 90 ok, 91 WARN, 180 WARN, 181 FAIL; a waiver is honoured, an expired one FAILs (even on a young pin),
#   a waiver with no reason FAILs; a pin dated in the future FAILs; the REAL tree (registry vs code) is green at the recorded date.
# One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the 90/180-day limits and the fixture dates are the hypothesis.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
chk="$root/scripts/tool-pins-check.py"; reg="$root/benchmarks/tool-pins.tsv"
T="$(mktemp -d "${TMPDIR:-/tmp}/toolpins.XXXXXX")"; trap 'rm -rf "$T"' EXIT
ok=0; bad=0; TODAY=2026-12-14
check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; ok=$((ok + 1)); else echo "FAIL $1 (want '$2', got '$3')"; bad=$((bad + 1)); fi; }
mk() { # fresh fixture root $T/r: the real registry and a copy of every file it names
  rm -rf "$T/r"; mkdir -p "$T/r/benchmarks"; cp "$reg" "$T/r/benchmarks/tool-pins.tsv"
  while IFS= read -r f; do mkdir -p "$T/r/$(dirname "$f")"; cp "$root/$f" "$T/r/$f"; done < <(grep -v '^#' "$reg" | cut -f4 | sort -u)
}
run() { # [extra args] -> "rc|first FAIL/WARN/ok/WAIVED word counts" into $T/o
  env -u GITHUB_ACTIONS python3 -I -B "$chk" --root "$T/r" --today "${TODAY_OVR:-$TODAY}" "$@" >"$T/o" 2>&1; echo $?
}
nlines() { grep -c "$1" "$T/o"; }
rowfile=$T/r/benchmarks/tool-pins.tsv
setrow() { # set the columns pinned_on/waiver_until/waiver_reason of that row in the fixture registry
  python3 -I -B - "$rowfile" "$1" "${2:-}" "${3:-}" <<'PY'
import sys
p, d, wu, wr = sys.argv[1:5]
out = []
for l in open(p).read().split("\n"):
    f = l.split("\t")
    if not l.startswith("#") and len(f) >= 6 and f[0] == "grype":
        f = f[:8] + [""] * (8 - len(f)); f[2] = d; f[6] = wu; f[7] = wr; l = "\t".join(f)
    out.append(l)
open(p, "w").write("\n".join(out))
PY
}
daysago() { python3 -I -c 'import sys,datetime as d; print(d.date.fromisoformat(sys.argv[1])-d.timedelta(days=int(sys.argv[2])))' "$TODAY" "$1"; }

mk; check "control: the fixture registry and code agree: exit 0" 0 "$(run)"
check "control: says ok" 1 "$(nlines '^ok tool-pins')"
# --- drift
mk; grep -v $'^grype\t' "$rowfile" >"$T/x"; mv "$T/x" "$rowfile"
check "code pin (grype) with no registry row: exit 1" 1 "$(run)"
check "  and names the code pin" 1 "$(nlines 'FAIL .*code pin grype 0.122.1 has no row')"
mk; printf 'nosuchtool\t9.9.9\t2026-12-01\tMakefile\t1\tinvented\t\t\n' >>"$rowfile"
check "registry row with no code pin: exit 1" 1 "$(run)"
check "  and names the row" 1 "$(nlines 'FAIL .*registry row nosuchtool 9.9.9 in Makefile has no code pin')"
mk; sed -i.b 's/^GRYPE_VERSION=0.122.1/GRYPE_VERSION=0.999.0/' "$T/r/prod-new/template/scripts/vuln-scan.sh"
check "code pin raised, registry not: exit 1" 1 "$(run)"
check "  both sides named (new pin has no row, old row has no pin)" 2 "$(grep -cE 'FAIL .*(grype 0.999.0 has no row|registry row grype 0.122.1 .* has no code pin)' "$T/o")"
mk; sed -i.b 's/^GRYPE_VERSION=.*/GRYPE_VERSION=latest/' "$T/r/prod-new/template/scripts/vuln-scan.sh"
check "a pin that became unparseable (detector matches nothing): exit 1" 1 "$(run)"
check "  says it is a check of nothing" 1 "$(nlines 'matches nothing')"
mk; grep -m1 $'^grype\t' "$rowfile" >"$T/dup"; cat "$T/dup" >>"$rowfile"
check "duplicate row: exit 1" 1 "$(run)"
check "  names the duplicate" 1 "$(nlines 'FAIL .*duplicate row for grype 0.122.1')"
mk; setrow not-a-date
check "bad pinned_on: exit 1" 1 "$(run)"
check "  names the bad date" 1 "$(nlines 'FAIL .*pinned_on .not-a-date. is not YYYY-MM-DD')"
# --- age, one row (grype) moved; the other rows keep their recorded dates (all <= 115 days at $TODAY, so they WARN but never FAIL)
mk; setrow "$(daysago 90)"; check "age 90: exit 0" 0 "$(run)"
check "  no WARN for grype" 0 "$(nlines '^WARN grype')"
mk; setrow "$(daysago 91)"; check "age 91: exit 0" 0 "$(run)"
check "  WARN for grype" 1 "$(nlines '^WARN grype 0.122.1 .* 91 days old')"
mk; setrow "$(daysago 180)"; check "age 180: exit 0 (still WARN)" 0 "$(run)"
check "  WARN, no FAIL" 1 "$(nlines '^WARN grype 0.122.1 .* 180 days old')"
mk; setrow "$(daysago 181)"; check "age 181: exit 1" 1 "$(run)"
check "  FAIL names the pin and the limit" 1 "$(nlines 'FAIL .*grype 0.122.1 pinned .* 181 days old .*(limit 180)')"
# --- waivers
mk; setrow "$(daysago 400)" 2027-01-31 "bump blocked on the vendor release"; check "waiver honoured on a 400-day pin: exit 0" 0 "$(run)"
check "  reported as WAIVED with its reason" 1 "$(nlines 'WAIVED grype 0.122.1 is 400 days old until 2027-01-31: bump blocked')"
mk; setrow "$(daysago 400)" 2027-01-31 "bump blocked on the vendor release"; check "waiver honoured ON its last day: exit 0" 0 "$(TODAY_OVR=2027-01-31 run | tail -1)"
mk; setrow "$(daysago 400)" 2026-12-13 "bump blocked on the vendor release"; check "expired waiver (yesterday): exit 1" 1 "$(run)"
check "  names the expiry" 1 "$(nlines 'FAIL .*waiver of grype 0.122.1 expired 2026-12-13')"
mk; setrow "$(daysago 5)" 2026-12-01 "stale waiver left on a fresh pin"; check "expired waiver on a YOUNG pin still FAILs: exit 1" 1 "$(run)"
mk; setrow "$(daysago 400)" 2027-01-31 ""; check "waiver with no reason: exit 1" 1 "$(run)"
mk; setrow "$(daysago 400)" "soon" "x"; check "waiver with a bad date: exit 1" 1 "$(run)"
mk; setrow 2026-12-20; check "pin dated in the future: exit 1" 1 "$(run)"
# --- clock injection and usage
mk; check "bad --today: exit 2" 2 "$(TODAY_OVR=yesterday run)"
mk; check "missing registry: exit 2" 2 "$(run --registry "$T/nope.tsv")"
# --- the real tree
python3 -I -B "$chk" --today "$TODAY" >"$T/o" 2>&1; check "REAL tree: registry and code agree at the recorded date: exit 0" 0 "$?"
# --- p743: real mutation proofs of the gate itself. Each mutant is ONE copy of tool-pins-check.py in its OWN fresh scratch root (the proof, its crash and its
# neuter each get a new one), with ONE edit; the anchor must hit EXACTLY once, an empty or identical mutant and one that does not compile (py_compile) are
# refused, and the caught check asserts the exact rc AND the text of the grype row for the real gate and for the degraded one. mcase runs each mutant also
# as a CRASH and as a NEUTER: neither may print MUTATION-RED.
mobs() { # gate root -> "rc|<ok marker count>|<the grype lines, joined by ~>"
  local o rc t='~'; o="$(env -u GITHUB_ACTIONS python3 -I -B "$1" --root "$2" --today "$TODAY" 2>&1)"; rc=$?
  printf '%s|%s|%s' "$rc" "$(grep -c '^ok tool-pins' <<<"$o")" "$(grep grype <<<"$o" | sed -E 's/tsv:[0-9]+:/tsv:N:/' | tr '\n' "$t")"
}
mutant() { # name old new pinned-days-ago waiver_until waiver_reason real-want mutant-want
  local md r m red=0; md="$(mktemp -d "$T/mp-$1.XXXXXX")" || { echo "FAIL [mutation $1]: no scratch root"; bad=$((bad + 1)); return 0; }
  mk; setrow "$(daysago "$4")" "$5" "$6"; mv "$T/r" "$md/r"; cp "$chk" "$md/real.py"
  if ! OLD="$2" NEW="$3" SRC="$md/real.py" OUT="$md/mut.py" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))'; then echo "FAIL [mutation $1]: anchor not found exactly once"; bad=$((bad + 1)); return 0; fi
  if [[ ! -s "$md/mut.py" ]] || cmp -s "$md/real.py" "$md/mut.py"; then echo "FAIL [mutation $1]: the mutant is empty or identical to the original"; bad=$((bad + 1)); return 0; fi
  if ! python3 -I -B -c 'import py_compile, sys; py_compile.compile(sys.argv[1], cfile=sys.argv[1] + ".pyc-check", doraise=True)' "$md/mut.py" >/dev/null 2>&1; then echo "FAIL [mutation $1]: the mutant does not compile"; bad=$((bad + 1)); return 0; fi
  r="$(mobs "$md/real.py" "$md/r")"; m="$(mobs "$md/mut.py" "$md/r")"
  if [[ "$r" == "$7" && "$m" == "$8" ]]; then red=1; fi
  if [[ "$red" == 1 ]]; then echo "MUTATION-RED: $1"; echo "ok   mutation $1: real '$r', mutant '$m'"; ok=$((ok + 1)); else echo "FAIL [mutation $1 not RED]: real='$r' want '$7'; mutant='$m' want '$8'"; bad=$((bad + 1)); fi
}
mcase() { # same arguments as mutant; also a CRASH (syntax error planted on its own line) and a NEUTER (replacement == original)
  local a=("$@") o
  mutant "$@"
  a[2]="${a[2]}"$'\n@@@ ( syntax error'
  o="$(mutant "${a[@]}" 2>&1)"
  if [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]]; then echo "ok   mutation $1: the CRASH proof is refused"; ok=$((ok + 1)); else echo "FAIL [mutation $1]: the CRASH proof was not refused: ${o:0:200}"; bad=$((bad + 1)); fi
  a=("$@"); a[2]="${a[1]}"
  o="$(mutant "${a[@]}" 2>&1)"
  if [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]]; then echo "ok   mutation $1: the NEUTER proof is refused"; ok=$((ok + 1)); else echo "FAIL [mutation $1]: the NEUTER proof was not refused: ${o:0:200}"; bad=$((bad + 1)); fi
}
mcase waiver-reason-ignored 'if not wr:' 'if False:' 400 2027-01-31 "" '1|0|FAIL benchmarks/tool-pins.tsv:N: grype 0.122.1 carries a waiver with no reason~' '0|1|WAIVED grype 0.122.1 is 400 days old until 2027-01-31: ~'
mcase fail-age-ignored 'elif age > FAIL_DAYS:' 'elif False:' 181 "" "" '1|0|FAIL benchmarks/tool-pins.tsv:N: grype 0.122.1 pinned 2026-06-16 is 181 days old at 2026-12-14 (limit 180): raise the pin (version AND sha256), or waive it with a dated reason~' '0|1|WARN grype 0.122.1 pinned 2026-06-16 is 181 days old at 2026-12-14 (warn over 90, fail over 180): prod-new/template/scripts/vuln-scan.sh~'
mcase waiver-expiry-ignored 'if today > wd:' 'if False:' 400 2026-12-13 "bump blocked on the vendor release" '1|0|FAIL benchmarks/tool-pins.tsv:N: the waiver of grype 0.122.1 expired 2026-12-13 (1 days ago): raise the pin or renew the waiver with a reason~' '0|1|WAIVED grype 0.122.1 is 400 days old until 2026-12-13: bump blocked on the vendor release~'
echo "tool-pins-check-selftest: $ok ok, $bad failed"; [[ $bad -eq 0 ]]
