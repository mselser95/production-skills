#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan-failopen-selftest.sh -- the four fail-opens of the automated security review of the artifact scanner (p677), each as a fixture with an
# EXACT expected outcome (rc + message) and a mutation that removes the rule and turns it RED (`MUTATION-RED: <name>` printed on the caught path):
#   1. an inline `gitleaks:allow` marker in artifact content is not honoured (--ignore-gitleaks-allow);
#   2. a tar: data after the end-of-archive marker and a member of an unknown type are REFUSED; a key in that trailing data is a FINDING (rc 1: findings win over refusal);
#   3. a zip: a directory entry carrying data and a local entry the central directory does not list are REFUSED; a key in that hidden entry is a FINDING (rc 1);
#   4. the `password>@` allowlist applies to a URL template line only, never to a real value that follows `<password>@` elsewhere.
# EVERY secret-shaped value is built at run time. gitleaks absent: SKIP locally; REQUIRE_GITLEAKS=1 makes it a FAIL.
# shellcheck source-path=SCRIPTDIR
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$here/../.."
# shellcheck source=lib/artifact-secret-scan-base.sh
. "$here/lib/artifact-secret-scan-base.sh"
# shellcheck source=lib/artifact-secret-scan-recall.sh
. "$here/lib/artifact-secret-scan-recall.sh"
F="$T/fo"; mkdir -p "$F"
# red NAME RC MSG: the mutant's last run must be exactly rc RC with MSG on stderr (MSG empty: rc only); prints the marker when it is
red() { if rc_is "$2" && { [[ -z "$3" ]] || err_has "$3"; }; then echo "MUTATION-RED: $1"; return 0; fi; return 1; }

# 1. gitleaks:allow in untrusted content
printf 'KEY=%s # gitleaks:allow\n' "$AK" > "$F/allow.env"
run "$F/allow.env"; rc_is 1 && err_has "rule=aws-access-token"; check "a key on a line carrying gitleaks:allow is still reported (rc 1, rule=aws-access-token)" $?
mut allow 's/ --ignore-gitleaks-allow//'; check "mutation allow is a real change" $?
mrun allow "$F/allow.env"; red allow-marker-honoured 0 ""; check "MUTATION --ignore-gitleaks-allow removed: the marked key reports clean (rc 0)" $?

# 2. tar: trailing data after the end marker, unknown member type
python3 -I - "$F" "$AK" <<'TARS'
import sys, io, tarfile
d, ak = sys.argv[1], sys.argv[2]
def tar(members=(), tail=b""):
    b = io.BytesIO()
    with tarfile.open(fileobj=b, mode="w") as t:
        ti = tarfile.TarInfo("ok.txt"); ti.size = 3; t.addfile(ti, io.BytesIO(b"ok\n"))
        for name, typ, data in members:
            ti = tarfile.TarInfo(name); ti.type = typ; ti.size = len(data); t.addfile(ti, io.BytesIO(data))
    return b.getvalue() + tail
key = ("KEY=%s\n" % ak).encode()
open(d + "/tail.tar", "wb").write(tar(tail=b"hidden trailing bytes, no secret\n"))
open(d + "/tailkey.tar", "wb").write(tar(tail=key))
open(d + "/bogus.tar", "wb").write(tar([("h.env", b"Z", key)]))
open(d + "/good.tar", "wb").write(tar([("s.env", tarfile.REGTYPE, key), ("dir", tarfile.DIRTYPE, b""), ("ln", tarfile.SYMTYPE, b"")]))
TARS
run "$F/tail.tar"; rc_is 2 && err_has "data after the tar end-of-archive marker"; check "a tar with a key appended after the end marker is REFUSED (rc 2, 'data after the tar end-of-archive marker')" $?
mut tartail 's/if blk.strip(b"\\0"):   # mut:tartail/if False:/'; check "mutation tartail is a real change" $?
mrun tartail "$F/tail.tar"; red tar-tail-unchecked 0 ""; check "MUTATION tail check removed: a keyless tail is no longer refused (rc 0)" $?
run "$F/tailkey.tar"; rc_is 1 && err_has "rule=aws-access-token"; check "a tar with a key appended after the end marker is a FINDING (rc 1, rule=aws-access-token): findings win over refusal" $?
mut findwins 's/if \[\[ \$fail != 0 \]\]; then echo "artifact-secret-scan: FAIL, the upload would publish a secret (values withheld)" >&2; exit 1; fi   # mut:findwins/if false; then exit 1; fi/'; check "mutation findwins is a real change" $?
mrun findwins "$F/tailkey.tar"; red refusal-before-findings 2 "data after the tar end-of-archive marker"; check "MUTATION findings no longer win: the key is hidden behind the refusal (rc 2)" $?
run "$F/bogus.tar"; rc_is 2 && err_has "unknown tar member type"; check "a tar with a member of an unknown type is REFUSED (rc 2, 'unknown tar member type')" $?
mut tartype 's/if not (m.isreg() or m.isdir() or m.issym() or m.islnk() or m.isdev() or m.isfifo()):   # mut:tartype/if False:/'; check "mutation tartype is a real change" $?
mrun tartype "$F/bogus.tar"; red tar-type-skipped 1 "rule=aws-access-token"; check "MUTATION unknown-type refusal removed: the member is skipped, the walk passes (rc 1 via the raw pass)" $?
run "$F/good.tar"; rc_is 1 && err_has "rule=aws-access-token"; check "control: a well-formed tar with regular, directory and symlink members is unpacked and its key found (rc 1)" $?

# 3. zip: a directory entry carrying data, a local entry missing from the central directory
python3 -I - "$F" "$AK" <<'ZIPS'
import sys, io, zipfile, struct
d, ak = sys.argv[1], sys.argv[2]
key = ("KEY=%s\n" % ak).encode()
def build(entries):
    b = io.BytesIO()
    with zipfile.ZipFile(b, "w") as z:
        for n, data in entries: z.writestr(n, data)
    return b.getvalue()
zi = zipfile.ZipInfo("dd/"); zi.external_attr = 0o40755 << 16
b = io.BytesIO()
with zipfile.ZipFile(b, "w") as z:
    z.writestr("ok.txt", b"ok\n"); z.writestr(zi, key)
open(d + "/dirdata.zip", "wb").write(b.getvalue())
full = build([("ok.txt", b"ok\n"), ("hidden.env", key)])
with zipfile.ZipFile(io.BytesIO(full)) as z: cd_full = z.start_dir
one = build([("ok.txt", b"ok\n")])
with zipfile.ZipFile(io.BytesIO(one)) as z: cd_one = z.start_dir
cd = one[cd_one:one.rindex(b"PK\x05\x06")]
eocd = struct.pack("<4s4H2LH", b"PK\x05\x06", 0, 0, 1, 1, len(cd), cd_full, 0)
open(d + "/hiddenkey.zip", "wb").write(full[:cd_full] + cd + eocd)
full = build([("ok.txt", b"ok\n"), ("hidden.txt", b"hidden entry, no secret\n")])
with zipfile.ZipFile(io.BytesIO(full)) as z: cd_full = z.start_dir
eocd = struct.pack("<4s4H2LH", b"PK\x05\x06", 0, 0, 1, 1, len(cd), cd_full, 0)
open(d + "/hidden.zip", "wb").write(full[:cd_full] + cd + eocd)
class NoSeek(io.RawIOBase):   # a stream zip: sizes come in data descriptors after the data
    def __init__(s): s.b = bytearray()
    def writable(s): return True
    def write(s, x): s.b += x; return len(x)
ns = NoSeek()
with zipfile.ZipFile(ns, "w") as z:
    z.writestr("a.env", key * 3); z.writestr("b.txt", b"hello\n")
open(d + "/stream.zip", "wb").write(bytes(ns.b))
open(d + "/good.zip", "wb").write(build([("ok.txt", b"ok\n"), ("s.env", key)]))
ZIPS
run "$F/dirdata.zip"; rc_is 2 && err_has "zip directory entry carries data"; check "a zip directory entry carrying data is REFUSED (rc 2, 'zip directory entry carries data')" $?
mut zipdir 's/if i.file_size > 0 or i.compress_size > 0:   # mut:zipdir/if False:/'; check "mutation zipdir is a real change" $?
mrun zipdir "$F/dirdata.zip"; red zip-dir-data 1 "rule=aws-access-token"; check "MUTATION directory-data refusal removed: the dir entry is skipped, the walk passes (rc 1 via the raw pass)" $?
run "$F/hidden.zip"; rc_is 2 && err_has "do not end at the central directory"; check "a zip with a local entry missing from the central directory is REFUSED (rc 2, 'do not end at the central directory')" $?
mut zipgap 's/if pos != z.start_dir:   # mut:zipgap/if False:/;s/if pos is not None and i.header_offset != pos:   # mut:zipgap/if False:/'; check "mutation zipgap is a real change" $?
mrun zipgap "$F/hidden.zip"; red zip-gap 0 ""; check "MUTATION contiguity check removed: a keyless hidden entry is not refused (rc 0)" $?
run "$F/hiddenkey.zip"; rc_is 1 && err_has "rule=aws-access-token"; check "a key in the local entry the central directory does not list is a FINDING (rc 1): findings win over refusal" $?
run "$F/stream.zip"; rc_is 1 && err_has "rule=aws-access-token"; check "control: a stream zip (data descriptors) is contiguous and its key found (rc 1)" $?
run "$F/good.zip"; rc_is 1 && err_has "rule=aws-access-token"; check "control: a well-formed zip is unpacked and its key found (rc 1)" $?

# 4. the password>@ allowlist: template line only
P="$(rnd 24)"
printf 'db: <password>@%s\n' "$P" > "$F/real.txt"
printf 'url = "postgres://appuser:<password>@db.internal.example.com:5432/app"\n' > "$F/tpl.txt"
run "$F/real.txt"; rc_is 1 && err_has "rule=prod-password-argument"; check "a real value right after <password>@ outside a URL template is FLAGGED (rc 1, rule=prod-password-argument)" $?
run "$F/tpl.txt"; rc_is 0; check "the URL template form ://user:<password>@host stays allowed (rc 0)" $?
python3 -I - "$ROOT/.gitleaks.toml" "$T/old.toml" <<'OLDCFG'
import sys
s = open(sys.argv[1]).read()
a = 'regexTarget = "line"\nregexes = [\n  \'\'\'(?i)://'
i = s.index(a); j = s.index("\n]\n", i) + 1
s = s[:i] + 'regexTarget = "match"\nregexes = [\n  \'\'\'(?i)password>@\'\'\',\n' + s[j:]
open(sys.argv[2], "w").write(s)
OLDCFG
! cmp -s "$ROOT/.gitleaks.toml" "$T/old.toml"; check "mutation oldallow is a real change" $?
SECRET_RULES_CONFIG="$T/old.toml" run "$F/real.txt"; red wide-allowlist 0 ""; check "MUTATION allowlist back to the bare password>@ match: the real value reports clean (rc 0)" $?

echo "artifact-secret-scan-failopen-selftest: $n ok, $fail failed"
[[ $fail == 0 ]]
