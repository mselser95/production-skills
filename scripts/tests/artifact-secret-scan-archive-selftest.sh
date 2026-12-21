#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan-archive-selftest.sh -- the fourth part of artifact-secret-scan-selftest.sh (split so each file stays inside the 60 s budget): section 9c (archive formats the scanner cannot unpack, refused by magic bytes; a self-extracting zip is unpacked). Same helpers (scripts/tests/lib/artifact-secret-scan-*.sh).
# EVERY secret-shaped value is built at run time. gitleaks absent: SKIP locally; REQUIRE_GITLEAKS=1 makes it a FAIL.
# shellcheck source-path=SCRIPTDIR
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$here/../.."
# shellcheck source=lib/artifact-secret-scan-base.sh
. "$here/lib/artifact-secret-scan-base.sh"
# shellcheck source=lib/artifact-secret-scan-recall.sh
. "$here/lib/artifact-secret-scan-recall.sh"
# shellcheck source=lib/artifact-secret-scan-prec.sh
. "$here/lib/artifact-secret-scan-prec.sh"
# fixtures the first half builds in sections 1-4 and 9b reuses: the upload dir with a clean evidence file, and a runtime token value
U="$T/up"; mkdir -p "$U/.evidence"; printf 'ok\n' > "$U/.evidence/results.tsv"

# 9c. archive formats the scanner cannot unpack are refused by their magic bytes (extension irrelevant); a self-extracting zip IS unpacked
AR="$T/ar"; mkdir -p "$AR"
printf '\x28\xb5\x2f\xfd%s' "$(rnd 200)" > "$AR/a.dat"; printf '7z\xbc\xaf\x27\x1c%s' "$(rnd 200)" > "$AR/b.dat"; printf 'Rar!\x1a\x07\x01\x00%s' "$(rnd 200)" > "$AR/c.dat"
for f in a b c; do run "$AR/$f.dat"; rc_is 2 && err_has "cannot scan archive format"; check "an unpackable archive format ($f.dat, by magic bytes not extension) exits 2" $?; done
mut magic 's/        if h.startswith(magic):   # mut:magic$/        if False:/'; check "mutation magic is a real change" $?
mrun magic "$AR/a.dat"; rc_is 0; check "MUTATION magic-byte refusal removed: a zstd stream reports clean (rc 0)" $?
python3 -I - "$AR/sfx.bin" "$AK" <<'ZIPPY'
import sys, zipfile, io
b = io.BytesIO()
with zipfile.ZipFile(b, "w", zipfile.ZIP_DEFLATED) as z: z.writestr("in/secret.env", ("KEY=%s\n" % sys.argv[2]) * 40)
open(sys.argv[1], "wb").write(b"#!/bin/sh\necho self-extracting preamble\n" + b"\0" * 64 + b.getvalue())
ZIPPY
run "$AR/sfx.bin"; rc_is 1 && err_has "rule=aws-access-token"; check "a zip behind a preamble (self-extracting) is unpacked and its secret found (rc 1)" $?
mut preamble 's/if zipfile.is_zipfile(path):   # mut:preamble;/if False:   #/'; check "mutation preamble is a real change" $?
mrun preamble "$AR/sfx.bin"; rc_is 0; check "MUTATION preamble detection removed: the self-extracting zip reports clean (rc 0)" $?
# 9c2. fail-opens found by the security review of ec1097cf: a symlink inside a scanned dir, a preamble inside a nested zip, a literal file named like a glob
LK="$T/lk"; mkdir -p "$LK/d" "$LK/real"; printf 'KEY=%s\n' "$AK" > "$LK/real/s.env"; ln -s "$LK/real/s.env" "$LK/d/link.env"
run "$LK/d"; rc_is 1 && err_has "rule=aws-access-token"; check "a symlink inside a scanned directory is followed (upload-artifact follows it): its secret is found (rc 1)" $?
ln -s "$LK/real" "$LK/dirlink"; run "$LK/dirlink"; rc_is 1 && err_has "rule=aws-access-token"; check "a PATH that is a symlink to a directory is scanned recursively (rc 1)" $?
mkdir -p "$LK/d2"; ln -s "$LK/gone" "$LK/d2/broken"; printf 'ok\n' > "$LK/d2/ok.txt"
run "$LK/d2"; rc_is 2 && err_has "broken link or special file"; check "a broken link inside a scanned directory is refused (exit 2)" $?
mut find 's/find -L "\$f" -type f/find "$f" -type f/'; check "mutation find is a real change" $?
mrun find "$LK/d"; ! rc_is 1; check "MUTATION find without -L: the symlinked secret is not reported (rc 2 via the empty-directory refusal)" $?
mut dirodd 's/exit 2; }   # mut:dirodd$/true; }/'; check "mutation dirodd is a real change" $?
mrun dirodd "$LK/d2"; rc_is 0; check "MUTATION broken-link-in-dir refusal removed: the directory reports clean (rc 0)" $?
python3 -I - "$LK/nested.tar" "$AK" <<'NEST'
import sys, zipfile, io, tarfile
b = io.BytesIO()
with zipfile.ZipFile(b, "w") as z: z.writestr("in/ok.txt", "nothing here\n")
sfx = ("KEY=%s\n" % sys.argv[2]).encode() + b"\0" * 64 + b.getvalue()
with tarfile.open(sys.argv[1], "w") as t:
    ti = tarfile.TarInfo("sfx.bin"); ti.size = len(sfx); t.addfile(ti, io.BytesIO(sfx))
NEST
run "$LK/nested.tar"; rc_is 1 && err_has "rule=aws-access-token"; check "a secret in the preamble of a zip nested in a tar is found (rc 1)" $?
mut rawzip 's/^        if remove:   # mut:rawzip$/        if False:/;s/^        if remove:   # mut:rawall$/        if False:/'; check "mutation rawzip is a real change" $?
mut rawzipns 's/^        if remove:   # mut:rawzip$/        if False:/;s/^DO_STRINGS = True .*/DO_STRINGS = False/;s/^DO_LEAD = True .*/DO_LEAD = False/'; check "mutation rawzipns is a real change" $?   # the top-level tar is scanned as strings too: prove the raw-container path with that off
mrun rawzipns "$LK/nested.tar"; rc_is 0; check "MUTATION preamble bytes dropped with the container: the nested preamble secret is missed (rc 0)" $?
# 9c3. p374 security review of dc496ea3: the raw bytes of a container that is unlinked were kept only when they did not start with a zip magic
python3 -I - "$LK" "$AK" <<'PKS'
import sys, zipfile, io, tarfile, gzip
lk, ak = sys.argv[1], sys.argv[2]
def zbytes(comment=b""):
    b = io.BytesIO()
    with zipfile.ZipFile(b, "w") as z: z.writestr("in/ok.txt", "nothing here\n"); z.comment = comment
    return b.getvalue()
key = ("KEY=%s\n" % ak).encode()
cases = {"pkpre": b"PK\x03\x04" + key + b"\0" * 64 + zbytes(), "pkcomment": zbytes(key)}
for nm, data in cases.items():
    with tarfile.open("%s/%s.tar.gz" % (lk, nm), "w:gz") as t:
        ti = tarfile.TarInfo("c.zip"); ti.size = len(data); t.addfile(ti, io.BytesIO(data))
PKS
run "$LK/pkpre.tar.gz"; rc_is 1 && err_has "rule=aws-access-token"; check "a secret in a PK-prefixed preamble of a zip inside a tar.gz is found (rc 1)" $?
run "$LK/pkcomment.tar.gz"; rc_is 1 && err_has "rule=aws-access-token"; check "a secret in the archive comment of a zip inside a tar.gz is found (rc 1)" $?
mrun rawzip "$LK/pkpre.tar.gz"; rc_is 0; check "MUTATION raw container dropped: the PK-prefixed preamble secret is missed (rc 0)" $?
mrun rawzip "$LK/pkcomment.tar.gz"; rc_is 0; check "MUTATION raw container dropped: the archive-comment secret is missed (rc 0)" $?
ARTIFACT_SCAN_MAX_BYTES=100 run "$LK/pkcomment.tar.gz"; rc_is 2 && err_has "over the cap"; check "the raw container is charged against the byte cap (over the cap: exit 2)" $?
# 9c4. the staged raw/binary bytes must be text to gitleaks: an ELF- or MZ-prefixed file holding a key was classified binary and skipped
for pre in 'ELF' 'MZ'; do
  python3 -I - "$LK/bin$pre.bin" "$AK" "$pre" <<'BIN'
import sys
pre = b"\x7fELF" if sys.argv[3] == "ELF" else b"MZ"
open(sys.argv[1], "wb").write(pre + b"\x02\x01\x01\0" * 8 + b"\0" * 32 + ("KEY=%s" % sys.argv[2]).encode() + b"\0" * 32 + b"\xff\xfe" * 8)
BIN
  run "$LK/bin$pre.bin"; rc_is 1 && err_has "rule=aws-access-token"; check "a key inside an $pre-prefixed binary is found through its strings shadow (rc 1)" $?
done
mut dostrings 's/^DO_STRINGS = True .*/DO_STRINGS = False/'; check "mutation dostrings is a real change" $?
mrun dostrings "$LK/binELF.bin"; rc_is 0; check "MUTATION strings shadow removed: the ELF-prefixed key is missed (rc 0)" $?
mrun dostrings "$LK/binMZ.bin"; rc_is 0; check "MUTATION strings shadow removed: the MZ-prefixed key is missed (rc 0)" $?
# 9c5. p400 security review of 8a848c7e: a file (or shadow) that BEGINS with a signature gitleaks treats as binary is skipped, and a hand-kept list of those signatures falls behind
python3 -I - "$LK" "$AK" <<'SIG'
import sys
lk, ak = sys.argv[1], sys.argv[2]
key = ("\nKEY=%s\n" % ak).encode()
for nm, pre in (("pdf", b"%PDF-1.7"), ("sqlite", b"SQLite format 3\0"), ("rtf", b"{\\rtf1\\ansi\\deff0"), ("ps", b"%!PS-Adobe-3.0")):
    open("%s/sig_%s.dat" % (lk, nm), "wb").write(pre + key)
SIG
for nm in pdf sqlite rtf ps; do
  run "$LK/sig_$nm.dat"; rc_is 1 && err_has "rule=aws-access-token"; check "a key inside a file that begins with the $nm signature is found (rc 1)" $?
done
mut lead 's/^DO_LEAD = True .*/DO_LEAD = False/'; check "mutation lead is a real change" $?
for nm in pdf sqlite rtf ps; do
  mrun lead "$LK/sig_$nm.dat"; rc_is 0; check "MUTATION leading newline dropped: the key in the $nm-signature file is missed (rc 0)" $?
done
printf 'a\nb\nKEY=%s\n' "$AK" > "$LK/lines.txt"
run "$LK/lines.txt"; rc_is 1 && err_has "lines.txt:3 rule=aws-access-token"; check "the leading newline does not shift the reported line (line 3 stays line 3)" $?
printf 'a\r\nb\r\nKEY=%s\r\n' "$AK" > "$LK/crlf.txt"
run "$LK/crlf.txt"; rc_is 1 && err_has "crlf.txt:3 rule=aws-access-token"; check "a CRLF file keeps its line number (line 3 stays line 3)" $?
# 9c5b. p400 validator: UTF-16BE (no BOM, BE BOM, macOS `iconv -t utf-16` = BE BOM) was not decoded, only LE; the bare key ENDS the file (the NUL-first pairs lose the LAST character of a run, and no keyword rule can stand in for the truncated key)
printf '%s' "$AK" > "$LK/u8.txt"
iconv -f UTF-8 -t UTF-16BE "$LK/u8.txt" > "$LK/u16be.txt"
{ printf '\376\377'; cat "$LK/u16be.txt"; } > "$LK/u16bebom.txt"
iconv -f UTF-8 -t UTF-16 "$LK/u8.txt" > "$LK/u16iconv.txt"
iconv -f UTF-8 -t UTF-16LE "$LK/u8.txt" > "$LK/u16le.txt"; { printf '\377\376'; cat "$LK/u16le.txt"; } > "$LK/u16lebom.txt"
mut be 's/^DO_BE = True .*/DO_BE = False/'; check "mutation be (the UTF-16BE run pass alone) is a real change" $?
mut bom 's/^DO_BOM = True .*/DO_BOM = False/'; check "mutation bom (the UTF-16 BOM decode alone) is a real change" $?
for nm in u16be u16bebom u16iconv u16le u16lebom; do
  run "$LK/$nm.txt"; rc_is 1 && err_has "rule=aws-access-token"; check "a key in UTF-16 ($nm, ending the file) is found (rc 1)" $?
done
# each half alone: the BE run pass is the only catcher of the BOM-less BE key, the BOM decode the only catcher of a wrapped value whose lines are under the 8-char run floor
mrun be "$LK/u16be.txt"; rc_is 0; check "MUTATION the UTF-16BE run pass dropped (BOM decode kept): the BOM-less BE key is missed (rc 0)" $?
for nm in u16bebom u16iconv; do mrun be "$LK/$nm.txt"; rc_is 1; check "the UTF-16BE run pass dropped alone: the BOM file $nm is still found by the BOM decode (rc 1)" $?; done
for nm in u16be u16bebom u16iconv; do mrun bom "$LK/$nm.txt"; rc_is 1; check "the UTF-16 BOM decode dropped alone: $nm is still found by the run passes (rc 1)" $?; done
# a value wrapped over lines shorter than the run floor: only the whole-file BOM decode keeps it (custom rule appended to the repo rules; the value is built at run time)
WR="WRAP$(rndset 'A-Z0-9' 4)"; W1="$(rndset 'A-Z0-9' 4)"; W2="$(rndset 'A-Z0-9' 4)"; W3="$(rndset 'A-Z0-9' 4)"
{ cat "$ROOT/.gitleaks.toml"; printf "\n[[rules]]\nid = \"wrapped-short-lines\"\ndescription = \"selftest: a value wrapped over short lines\"\nregex = '''WRAP[A-Z0-9]{4}\\\\n[A-Z0-9]{4}\\\\n[A-Z0-9]{4}\\\\n[A-Z0-9]{4}'''\n"; } > "$T/cfg-wrap.toml"
printf '%s\n%s\n%s\n%s\n' "$WR" "$W1" "$W2" "$W3" > "$LK/wrap8.txt"
iconv -f UTF-8 -t UTF-16BE "$LK/wrap8.txt" > "$LK/wrap16be.raw"; iconv -f UTF-8 -t UTF-16LE "$LK/wrap8.txt" > "$LK/wrap16le.raw"
{ printf '\376\377'; cat "$LK/wrap16be.raw"; } > "$LK/wrap16bebom.txt"; { printf '\377\376'; cat "$LK/wrap16le.raw"; } > "$LK/wrap16lebom.txt"
cp "$LK/wrap16le.raw" "$LK/wrap16le.txt"
SECRET_RULES_CONFIG="$T/cfg-wrap.toml" run "$LK/wrap8.txt"; rc_is 1 && err_has "rule=wrapped-short-lines"; check "the wrapped-short-lines rule flags the plain wrapped value (the case is live)" $?
for nm in wrap16bebom wrap16lebom; do
  SECRET_RULES_CONFIG="$T/cfg-wrap.toml" run "$LK/$nm.txt"; rc_is 1 && err_has "rule=wrapped-short-lines"; check "a wrapped short-line value in UTF-16 with a BOM ($nm) is found whole (rc 1)" $?
  SECRET_RULES_CONFIG="$T/cfg-wrap.toml" mrun bom "$LK/$nm.txt"; rc_is 0; check "MUTATION the UTF-16 BOM decode dropped (run passes kept): the $nm value is missed (rc 0)" $?
done
SECRET_RULES_CONFIG="$T/cfg-wrap.toml" run "$LK/wrap16le.txt"; rc_is 0; check "documented limit: a BOM-less UTF-16 value wrapped under the run floor is not reassembled (rc 0)" $?
# 9c5b2. p400 validator: UTF-32 LE/BE (no BOM, and with the FF FE 00 00 / 00 00 FE FF BOM) was missed whole (rc 0 on 89c19af5)
iconv -f UTF-8 -t UTF-32LE "$LK/u8.txt" > "$LK/u32le.txt"; iconv -f UTF-8 -t UTF-32BE "$LK/u8.txt" > "$LK/u32be.txt"
{ printf '\377\376\000\000'; cat "$LK/u32le.txt"; } > "$LK/u32lebom.txt"; { printf '\000\000\376\377'; cat "$LK/u32be.txt"; } > "$LK/u32bebom.txt"
iconv -f UTF-8 -t UTF-32LE "$LK/wrap8.txt" > "$LK/wrap32le.raw"; iconv -f UTF-8 -t UTF-32BE "$LK/wrap8.txt" > "$LK/wrap32be.raw"
{ printf '\377\376\000\000'; cat "$LK/wrap32le.raw"; } > "$LK/wrap32lebom.txt"; { printf '\000\000\376\377'; cat "$LK/wrap32be.raw"; } > "$LK/wrap32bebom.txt"
mut u32 's/^DO_U32 = True .*/DO_U32 = False/'; check "mutation u32 (the UTF-32 run passes alone) is a real change" $?
mut bom32 's/^DO_BOM32 = True .*/DO_BOM32 = False/'; check "mutation bom32 (the UTF-32 BOM decode alone) is a real change" $?
for nm in u32le u32be u32lebom u32bebom; do
  run "$LK/$nm.txt"; rc_is 1 && err_has "rule=aws-access-token"; check "a key in UTF-32 ($nm, ending the file) is found (rc 1)" $?
done
for nm in u32le u32be; do mrun u32 "$LK/$nm.txt"; rc_is 0; check "MUTATION the UTF-32 run passes dropped: the BOM-less $nm key is missed (rc 0)" $?; done
for nm in u32lebom u32bebom; do mrun u32 "$LK/$nm.txt"; rc_is 1; check "the UTF-32 run passes dropped alone: $nm is still found by the BOM decode (rc 1)" $?; done
for nm in u32le u32be u32lebom u32bebom; do mrun bom32 "$LK/$nm.txt"; rc_is 1; check "the UTF-32 BOM decode dropped alone: $nm is still found by the run passes (rc 1)" $?; done
for nm in wrap32lebom wrap32bebom; do
  SECRET_RULES_CONFIG="$T/cfg-wrap.toml" run "$LK/$nm.txt"; rc_is 1 && err_has "rule=wrapped-short-lines"; check "a wrapped short-line value in UTF-32 with a BOM ($nm) is found whole (rc 1)" $?
  SECRET_RULES_CONFIG="$T/cfg-wrap.toml" mrun bom32 "$LK/$nm.txt"; rc_is 0; check "MUTATION the UTF-32 BOM decode dropped (run passes kept): the $nm value is missed (rc 0)" $?
done
# 9c5c. p400 validator: every staged copy is charged against ARTIFACT_SCAN_MAX_BYTES (a plain file, and each shadow body), failing closed; the boundary is exact
for _ in $(seq 1 100); do printf 'padding padding padding padding padding padding padding\n'; done > "$LK/cap.txt"
sz=$(wc -c < "$LK/cap.txt" | tr -d ' ')
ARTIFACT_SCAN_MAX_BYTES=$((sz*2)) run "$LK/cap.txt"; rc_is 0; check "a plain file plus its strings shadow, exactly at the byte cap, passes (rc 0)" $?
ARTIFACT_SCAN_MAX_BYTES=$((sz*2-1)) run "$LK/cap.txt"; rc_is 2 && err_has "over the cap"; check "one byte under the file plus its shadow: fails closed (rc 2)" $?
mut charge 's/^CHARGE = True .*/CHARGE = False/'; check "mutation charge is a real change" $?
ARTIFACT_SCAN_MAX_BYTES=$((sz*2-1)) mrun charge "$LK/cap.txt"; rc_is 0; check "MUTATION copies not charged: the near-cap file is scanned as two copies (rc 0)" $?
python3 -I - "$LK" <<'EXACT'
import sys, io, gzip, tarfile
lk = sys.argv[1]
n = 3000
raw = io.BytesIO()
with gzip.GzipFile(fileobj=raw, mode="wb", mtime=0) as g: g.write(b"\x01" * n)
open(lk + "/exact.gz", "wb").write(raw.getvalue())
open(lk + "/exact.size", "w").write("%d\n" % (len(raw.getvalue()) + n))
EXACT
exact=$(tr -d '\n' < "$LK/exact.size")
ARTIFACT_SCAN_MAX_BYTES=$exact run "$LK/exact.gz"; rc_is 0; check "a raw gz container plus its decompressed bytes, exactly at the byte cap, passes (rc 0)" $?
ARTIFACT_SCAN_MAX_BYTES=$((exact-1)) run "$LK/exact.gz"; rc_is 2 && err_has "over the cap"; check "one byte under raw plus decompressed: fails closed (rc 2)" $?
# 9c6. p400: the raw bytes of a tar / gz / bz2 / xz container that is unlinked after unpacking are kept and scanned too
python3 -I - "$LK" "$AK" <<'RAW'
import sys, io, tarfile, gzip
lk, ak = sys.argv[1], sys.argv[2]
key = ("KEY=%s\n" % ak).encode()
def tarbytes(**kw):
    b = io.BytesIO()
    with tarfile.open(fileobj=b, mode="w", **kw) as t:
        ti = tarfile.TarInfo("ok.txt"); d = b"nothing here\n"; ti.size = len(d); t.addfile(ti, io.BytesIO(d))
    return b.getvalue()
def outer(name, data):
    with tarfile.open("%s/%s.tar.gz" % (lk, name), "w:gz") as t:
        ti = tarfile.TarInfo("inner"); ti.size = len(data); t.addfile(ti, io.BytesIO(data))
outer("rawtail", tarbytes() + b"\0" * 1024 + key)
b = io.BytesIO()
with tarfile.open(fileobj=b, mode="w", format=tarfile.PAX_FORMAT, pax_headers={"comment": ak}) as t:
    ti = tarfile.TarInfo("ok.txt"); d = b"nothing here\n"; ti.size = len(d); t.addfile(ti, io.BytesIO(d))
outer("rawpax", b.getvalue())
raw = io.BytesIO()
with gzip.GzipFile(fileobj=raw, mode="wb", mtime=0) as g: g.write(b"nothing here\n")
gz = bytearray(raw.getvalue()); gz[3] |= 0x10   # FCOMMENT: a NUL-terminated string right after the 10-byte header
outer("rawgz", bytes(gz[:10]) + key.rstrip(b"\n") + b"\0" + bytes(gz[10:]))
RAW
mut rawall 's/^        if remove:   # mut:rawall$/        if False:/'; check "mutation rawall is a real change" $?
for nm in rawtail rawpax rawgz; do
  run "$LK/$nm.tar.gz"; rc_is 1 && err_has "rule=aws-access-token"; check "a key kept only in the raw bytes of a nested container ($nm) is found (rc 1)" $?
  mrun rawall "$LK/$nm.tar.gz"; rc_is 0; check "MUTATION raw container dropped for tar/gz/bz2/xz: the $nm key is missed (rc 0)" $?
done
GL2="$T/gl2"; mkdir -p "$GL2"; printf 'benign\n' > "$GL2/*.log"; printf 'KEY=%s\n' "$AK" > "$GL2/other.log"
run "$GL2/*.log"; rc_is 1 && err_has "rule=aws-access-token"; check "a benign file literally named *.log does not suppress the glob: other.log is scanned (rc 1)" $?
mut globunion 's/^  if \[\[ \$isg == 1 || \${#cands\[@\]} == 0 \]\]; then /  if [[ ${#cands[@]} == 0 ]]; then /'; check "mutation globunion is a real change" $?
mrun globunion "$GL2/*.log"; rc_is 0; check "MUTATION literal suppresses the glob again: the secret in other.log is skipped (rc 0)" $?

echo "artifact-secret-scan-archive-selftest: $n ok, $fail failed"
[[ $fail == 0 ]]
