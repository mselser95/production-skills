#!/usr/bin/env bash
# secret-corpus-mix-selftest.sh -- benchmarks/secret-heldout --profile secretbench-mix (p406): the opt-in corpus whose positive family
#   shares follow SecretBench's true-secret shares (Basak et al., MSR 2023, Table II; notes/cycles/2026-12-19-secret-corpus-mix.md).
#   Proves: the profile is deterministic per seed and varies with it; each family share is within 2 points of target at n=480; the
#   private-key family is RSA/EC/OpenSSH/PKCS8 only (no PGP) with realistic base64 lengths; decoys are in the candidate/true proportion
#   (dburl >= 6x, other >= 12x its positives) and the dburl decoys carry no credential; the default profile is unchanged (no `other`
#   family, one decoy per positive). MUTATION: HELDOUT_MUTATE=nopem (private-key family disabled) makes the share check RED.
#   Aggregate only: no value is ever printed.
# One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the targets are SecretBench's published shares, a hypothesis for our corpus.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
hd="$root/benchmarks/secret-heldout"
T="$(mktemp -d "${TMPDIR:-/tmp}/corpusmix-st.XXXXXX")"; trap 'rm -rf "$T"' EXIT
ok=0; bad=0
check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; ok=$((ok + 1)); else echo "FAIL $1 (want '$2', got '$3')"; bad=$((bad + 1)); fi; }
gen() { python3 -I -B "$hd/gen.py" "$@" >/dev/null; }

# share check: prints OK or RED; labels.tsv positives per family vs target percent, tolerance 2 points
shares() { python3 -I -B - "$1" <<'PY'
import sys, collections
tgt = {"pem": 38.4, "apikey": 30.0, "authtoken": 23.7, "other": 3.5, "generic": 2.2, "dburl": 1.1, "password": 1.0}
c = collections.Counter()
for ln in open(sys.argv[1] + "/labels.tsv"):
    f = ln.rstrip("\n").split("\t")
    if f[2] == "pos":
        c[f[1]] += 1
t = sum(c.values()) or 1
print("OK" if all(abs(100 * c[k] / t - v) <= 2.0 for k, v in tgt.items()) else "RED")
PY
}
facts() { python3 -I -B - "$1" "$2" <<'PY'
import sys, collections
d = sys.argv[1]; what = sys.argv[2]
rows = [ln.rstrip("\n").split("\t") for ln in open(d + "/labels.tsv")]
pos = collections.Counter(r[1] for r in rows if r[2] == "pos")
dec = collections.Counter(r[1] for r in rows if r[2] == "decoy")
if what == "pemclasses":
    print(",".join(sorted({r[3] for r in rows if r[1] == "pem" and r[2] == "pos"})))
elif what == "decoyratios":
    print("%s %s" % ("Y" if dec["dburl"] >= 6 * pos["dburl"] else "N", "Y" if dec["other"] >= 12 * pos["other"] else "N"))
elif what == "dbdecoyclasses":
    print(",".join(sorted({r[3] for r in rows if r[1] == "dburl" and r[2] == "decoy"})))
elif what == "families":
    print(",".join(sorted(pos)))
elif what == "onedecoy":
    print("Y" if all(dec[k] == pos[k] for k in pos) else "N")
PY
}

gen --out "$T/a" --seed 11 --n 480 --profile secretbench-mix
gen --out "$T/b" --seed 11 --n 480 --profile secretbench-mix
gen --out "$T/c" --seed 12 --n 480 --profile secretbench-mix
check "profile: two runs, same seed, identical corpus + labels" "0" "$(diff -r "$T/a" "$T/b" >/dev/null 2>&1; echo $?)"
check "profile: a different seed differs" "1" "$(diff -r "$T/a" "$T/c" >/dev/null 2>&1; echo $?)"
check "profile: env HELDOUT_PROFILE selects the same corpus as --profile" "0" "$(HELDOUT_PROFILE=secretbench-mix gen --out "$T/e" --seed 11 --n 480; diff -r "$T/a" "$T/e" >/dev/null 2>&1; echo $?)"
check "profile: every family share within 2 points of the SecretBench target at n=480" "OK" "$(shares "$T/a")"
check "profile: private-key family is RSA/EC/OpenSSH/PKCS8 only (no PGP)" "pem-ec,pem-openssh,pem-pkcs8,pem-rsa" "$(facts "$T/a" pemclasses)"
check "profile: decoys in candidate/true proportion (dburl >= 6x, other >= 12x)" "Y Y" "$(facts "$T/a" decoyratios)"
check "profile: dburl decoys are credential-free or templated (no-creds, server-url, placeholder, templated)" "1" "$(facts "$T/a" dbdecoyclasses | python3 -I -B -c 'import sys; s=set(sys.stdin.read().strip().split(",")); print(1 if {"decoy-no-creds","decoy-server-url"} <= s and s <= {"decoy-no-creds","decoy-server-url","decoy-placeholder-creds","decoy-templated"} else 0)')"
# realistic private-key length: an RSA body is >= 1500 base64 chars (aggregate: the count of PEM files shorter than that, never a value)
check "profile: every RSA/PKCS8 private-key body is >= 1500 base64 chars" "0" "$(python3 -I -B - "$T/a" <<'PY'
import sys, os
d = sys.argv[1]; short = 0
rsa = {r.split("\t")[0] for r in open(d + "/labels.tsv") if r.split("\t")[3] in ("pem-rsa", "pem-pkcs8") and r.split("\t")[2] == "pos"}
for case in rsa:
    best = 0
    for f in os.listdir(d + "/corpus/" + case):
        best = max(best, sum(1 for ch in open(d + "/corpus/" + case + "/" + f).read() if ch.isalnum() or ch in "+/"))
    short += best < 1500
print(short)
PY
)"
# default profile unchanged
gen --out "$T/d" --seed 11 --n 480
check "default: no 'other' family, families as before" "apikey,authtoken,dburl,generic,password,pem" "$(facts "$T/d" families)"
check "default: one decoy per positive in every family" "Y" "$(facts "$T/d" onedecoy)"
check "default: an explicitly empty --profile is refused (exit 2)" "2" "$(python3 -I -B "$hd/gen.py" --out "$T/f" --seed 11 --n 480 --profile '' >/dev/null 2>&1; echo $?)"
mrep() { bash "$hd/measure.sh" --seed 11 --n 60 --jobs 2 "$@" true 2>&1; }
# profile precedence (--profile non-empty > HELDOUT_PROFILE > default; empty --profile refused; unknown name exit 2, no traceback), gen.py and measure.sh alike
gp() { { python3 -I -B "$hd/gen.py" --seed 11 --n 60 "$@" >/dev/null; } 2>&1; }
check "gen: unknown --profile exits 2" "2" "$(python3 -I -B "$hd/gen.py" --out "$T/u" --seed 11 --n 60 --profile nope >/dev/null 2>&1; echo $?)"
check "gen: unknown --profile names it and lists the known ones, no traceback" "Y" "$(r=$(gp --out "$T/u" --profile nope); [[ "$r" == *"unknown profile: 'nope' (known: "*secretbench-mix* && "$r" != *Traceback* ]] && echo Y || echo N)"
check "gen: unknown HELDOUT_PROFILE exits 2" "2" "$(HELDOUT_PROFILE=nope python3 -I -B "$hd/gen.py" --out "$T/u" --seed 11 --n 60 >/dev/null 2>&1; echo $?)"
gen --out "$T/p1" --seed 11 --n 60 --profile secretbench-mix
HELDOUT_PROFILE=artifacts gen --out "$T/p2" --seed 11 --n 60 --profile secretbench-mix
check "gen: --profile beats HELDOUT_PROFILE" "0" "$(diff -r "$T/p1" "$T/p2" >/dev/null 2>&1; echo $?)"
HELDOUT_PROFILE=secretbench-mix gen --out "$T/p3" --seed 11 --n 60
check "gen: HELDOUT_PROFILE beats the default" "0" "$(diff -r "$T/p1" "$T/p3" >/dev/null 2>&1; echo $?)"
check "gen: empty --profile is refused even with HELDOUT_PROFILE set" "2" "$(HELDOUT_PROFILE=secretbench-mix python3 -I -B "$hd/gen.py" --out "$T/u" --seed 11 --n 60 --profile '' >/dev/null 2>&1; echo $?)"
gen --out "$T/p4" --seed 11 --n 480
HELDOUT_PROFILE='' gen --out "$T/p5" --seed 11 --n 480
check "gen: empty HELDOUT_PROFILE is the default corpus" "0" "$(diff -r "$T/p4" "$T/p5" >/dev/null 2>&1; echo $?)"
check "gen --help documents the precedence" "Y" "$(r=$(python3 -I -B "$hd/gen.py" --help 2>&1 | tr -s ' \n' ' '); [[ "$r" == *'PRECEDENCE: --profile (non-empty) > HELDOUT_PROFILE'* ]] && echo Y || echo N)"
check "measure.sh: empty --profile is refused (exit 2)" "2" "$(bash "$hd/measure.sh" --seed 11 --n 60 --profile '' true >/dev/null 2>&1; echo $?)"
check "measure.sh: empty --profile is refused even with HELDOUT_PROFILE set" "2" "$(HELDOUT_PROFILE=secretbench-mix bash "$hd/measure.sh" --seed 11 --n 60 --profile '' true >/dev/null 2>&1; echo $?)"
check "measure.sh: --profile beats HELDOUT_PROFILE" "0" "$({ mrep --profile secretbench-mix >"$T/.pa"; HELDOUT_PROFILE=artifacts mrep --profile secretbench-mix >"$T/.pb"; }; diff "$T/.pa" "$T/.pb" >/dev/null 2>&1; echo $?)"
check "measure.sh: unknown HELDOUT_PROFILE exits 2" "2" "$(HELDOUT_PROFILE=nope bash "$hd/measure.sh" --seed 11 --n 60 true >/dev/null 2>&1; echo $?)"
check "measure.sh --help documents the precedence" "Y" "$(r=$(bash "$hd/measure.sh" --help 2>&1 | tr -s ' \n' ' '); [[ "$r" == *'PRECEDENCE: --profile (non-empty) > HELDOUT_PROFILE'* ]] && echo Y || echo N)"
# measure.sh forwards the profile (explicit --profile and HELDOUT_PROFILE), fail-closed parallel path, aggregate output only
check "measure.sh --profile secretbench-mix: report has the 'other' family" "Y" "$(r=$(mrep --profile secretbench-mix); [[ " ${r//[^[:alnum:]_]/ } " == *" other "* ]] && echo Y || echo N)"
check "measure.sh HELDOUT_PROFILE=secretbench-mix: same report as --profile" "0" "$({ mrep --profile secretbench-mix >"$T/.pa"; HELDOUT_PROFILE=secretbench-mix mrep >"$T/.pb"; }; diff "$T/.pa" "$T/.pb" >/dev/null 2>&1; echo $?)"
check "measure.sh default: no 'other' family" "N" "$(r=$(mrep); [[ " ${r//[^[:alnum:]_]/ } " == *" other "* ]] && echo Y || echo N)"
check "measure.sh --profile bogus fails closed (exit 2, no report)" "2" "$(bash "$hd/measure.sh" --seed 11 --n 60 --profile bogus true >/dev/null 2>&1; echo $?)"
check "measure.sh: --profile= (equals, empty) is refused (exit 2)" "2" "$(bash "$hd/measure.sh" --seed 11 --n 60 --profile= true >/dev/null 2>&1; echo $?)"
check "measure.sh: --profile=secretbench-mix (equals form) is the same report as --profile secretbench-mix" "0" "$({ mrep --profile secretbench-mix >"$T/.pa"; mrep --profile=secretbench-mix >"$T/.pb"; }; diff "$T/.pa" "$T/.pb" >/dev/null 2>&1; echo $?)"
check "measure.sh: --profile=artifacts (equals form) works" "0" "$(bash "$hd/measure.sh" --seed 11 --n 60 --jobs 2 --profile=artifacts true >/dev/null 2>&1; echo $?)"
check "measure.sh: --profile ' ' exits 2 with the name quoted" "2:Y" "$(r=$(bash "$hd/measure.sh" --seed 11 --n 60 --profile ' ' true 2>&1 >/dev/null); rc=$?; [[ "$r" == *"unknown profile: ' ' (known: "* ]] && echo "$rc:Y" || echo "$rc:N")"
check "measure.sh: --profile Artifacts (case) exits 2" "2" "$(bash "$hd/measure.sh" --seed 11 --n 60 --profile Artifacts true >/dev/null 2>&1; echo $?)"
# MUTATION: private-key family disabled -> the share check must be RED
HELDOUT_MUTATE=nopem gen --out "$T/m" --seed 11 --n 480 --profile secretbench-mix
check "MUTATION nopem (private-key family disabled): share check RED" "RED" "$(shares "$T/m")"

echo "$ok ok, $bad failed"
[[ "$bad" -eq 0 ]]
