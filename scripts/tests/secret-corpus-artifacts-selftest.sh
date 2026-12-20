#!/usr/bin/env bash
# secret-corpus-artifacts-selftest.sh -- benchmarks/secret-heldout --profile artifacts (p406c): the opt-in corpus whose positives place the
#   same synthetic secrets inside containers and encodings (zip, tar, tar.gz, zip-in-tar.gz, jar with a nested jar, gzip member name and FCOMMENT,
#   tar PAX header and long name, zip comment and extra field, UTF-16LE, UTF-16BE with and without BOM, UTF-32, base64 in a text file, PDF /
#   SQLite / ELF magic prefix, CRLF), one family each at equal weight, with high-entropy non-secret negatives in the same containers.
#   Proves: deterministic per seed and varying with it; exactly the 20 families, equal positives and one decoy per positive; every archive
#   parses; a planted marker value (built at run time) round-trips out of EVERY container; the default and secretbench-mix profiles are
#   byte-identical to the generator before this profile (the committed digests). MUTATION: HELDOUT_MUTATE=drop:zipextra (one family
#   dropped) makes the family-coverage check RED. Aggregate only: no corpus value is ever printed.
# One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the container list is the p406c dispatch's, a hypothesis about what a leaked artifact looks like.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
hd="$root/benchmarks/secret-heldout"
T="$(mktemp -d "${TMPDIR:-/tmp}/corpusart-st.XXXXXX")"; trap 'rm -rf "$T"' EXIT
ok=0; bad=0
check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; ok=$((ok + 1)); else echo "FAIL $1 (want '$2', got '$3')"; bad=$((bad + 1)); fi; }
gen() { python3 -I -B "$hd/gen.py" "$@" >/dev/null; }
FAMS="b64text,crlf,gzcomment,gzname,jar,magic-elf,magic-pdf,magic-sqlite,tar,targz,tarlongname,tarpax,utf16be,utf16be-bom,utf16le,utf32,zip,zipcomment,zipextra,ziptargz"

# coverage: prints the sorted family list, or "UNEVEN" if positives differ by more than 1 or a family's decoys differ from its positives
coverage() { python3 -I -B - "$1" <<'PY'
import sys, collections
rows = [ln.rstrip("\n").split("\t") for ln in open(sys.argv[1] + "/labels.tsv")]
pos = collections.Counter(r[1] for r in rows if r[2] == "pos")
dec = collections.Counter(r[1] for r in rows if r[2] == "decoy")
if not pos or max(pos.values()) - min(pos.values()) > 1 or any(dec[k] != pos[k] for k in pos):
    print("UNEVEN")
else:
    print(",".join(sorted(pos)))
PY
}
# every archive file parses (aggregate: count of failures)
parses() { python3 -I -B - "$1" <<'PY'
import sys, os, zipfile, tarfile, gzip
d = sys.argv[1]; bad = 0; n = 0
for case in os.listdir(d + "/corpus"):
    for fn in os.listdir("%s/corpus/%s" % (d, case)):
        p = "%s/corpus/%s/%s" % (d, case, fn); n += 1
        try:
            if fn.endswith((".zip", ".jar")): zipfile.ZipFile(p).testzip()
            elif fn.endswith((".tar", ".tar.gz")): tarfile.open(p).getmembers()
            elif fn.endswith(".gz"): gzip.open(p).read()
        except Exception:
            bad += 1
print(bad if n else "EMPTY")
PY
}
# round trip: a marker built here goes into every container through gen.art_files; peeling the layers (zip, tar, gzip, UTF-16/32, base64) finds it
roundtrip() { python3 -I -B - "$hd" <<'PY'
import sys, io, zipfile, tarfile, gzip, base64, random
sys.path.insert(0, sys.argv[1])
import gen
spec = gen.load_spec()
marker = "mk" + "Q" * 24 + "z9"
def peel(b, depth=0):
    out = [b]
    if depth > 4: return out
    for enc in ("utf-16-le", "utf-16-be", "utf-32-le"):
        try: out.append(b.decode(enc).encode())
        except Exception: pass
    try: out.append(base64.b64decode(b"".join(b.split(b"\n")[1:]), validate=False))
    except Exception: pass
    try:
        z = zipfile.ZipFile(io.BytesIO(b)); out.append(z.comment)
        for zi in z.infolist():
            out.append(zi.extra); out += peel(z.read(zi), depth + 1)
    except Exception: pass
    try:
        t = tarfile.open(fileobj=io.BytesIO(b))
        for m in t.getmembers():
            out.append(m.name.encode()); out.append(repr(m.pax_headers).encode()); out += peel(t.extractfile(m).read(), depth + 1)
    except Exception: pass
    try:
        g = gzip.GzipFile(fileobj=io.BytesIO(b)); out.append(g.read())
        out.append(b[10:300]); out += peel(out[-2], depth + 1)
    except Exception: pass
    return out
miss = 0
for fam in sorted(spec["profiles"]["artifacts"]["families"]):
    rng = random.Random(1)
    text = "# c\nkey = %s\n" % marker
    got = False
    for fn, data in gen.art_files(fam, text, "tok", marker, rng, spec["filler"]):
        got = got or any(marker.encode() in x for x in peel(data))
    miss += not got
print(miss)
PY
}

gen --out "$T/a" --seed 11 --n 200 --profile artifacts
gen --out "$T/b" --seed 11 --n 200 --profile artifacts
gen --out "$T/c" --seed 12 --n 200 --profile artifacts
check "artifacts: two runs, same seed, identical corpus + labels" "0" "$(diff -r "$T/a" "$T/b" >/dev/null 2>&1; echo $?)"
check "artifacts: a different seed differs" "1" "$(diff -r "$T/a" "$T/c" >/dev/null 2>&1; echo $?)"
check "artifacts: env HELDOUT_PROFILE selects the same corpus as --profile" "0" "$(HELDOUT_PROFILE=artifacts gen --out "$T/e" --seed 11 --n 200; diff -r "$T/a" "$T/e" >/dev/null 2>&1; echo $?)"
check "artifacts: exactly the 20 container families, equal positives, one decoy per positive" "$FAMS" "$(coverage "$T/a")"
check "artifacts: every zip / jar / tar / tar.gz / gz parses" "0" "$(parses "$T/a")"
check "artifacts: a planted marker round-trips out of every one of the 20 containers" "0" "$(roundtrip)"
# the other profiles are unchanged: digests of the corpus tree + labels, computed with the generator before this profile (HEAD of 17e5694c's gen.py and spec.json)
digest() { (cd "$1" && find . -type f | LC_ALL=C sort | while read -r f; do printf '%s ' "$f"; shasum -a 256 < "$f"; done | shasum -a 256 | cut -c1-16); }
gen --out "$T/d" --seed 387 --n 480
gen --out "$T/x" --seed 387 --n 480 --profile secretbench-mix
check "default: corpus digest unchanged since before the artifacts profile" "c84ad572a1900af1" "$(digest "$T/d")"
check "secretbench-mix: corpus digest unchanged since before the artifacts profile" "dc8734213f8d7d2f" "$(digest "$T/x")"
# MUTATION: one family dropped -> the family-coverage check must not report all 20
HELDOUT_MUTATE=drop:zipextra gen --out "$T/m" --seed 11 --n 200 --profile artifacts
check "MUTATION drop:zipextra (one family dropped): family coverage no longer the 20 families" "RED" "$([[ "$(coverage "$T/m")" == "$FAMS" ]] && echo GREEN || echo RED)"

echo "$ok ok, $bad failed"
[[ "$bad" -eq 0 ]]
