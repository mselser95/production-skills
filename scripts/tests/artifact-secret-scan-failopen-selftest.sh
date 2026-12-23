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
# hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
F="$T/fo"; mkdir -p "$F"; mrun() { if bash -n "$T/mut-$1.sh" 2>/dev/null; then tmo bash "$T/mut-$1.sh" "${@:2}" >"$T/out" 2>"$T/err"; echo $? > "$T/rc"; else : >"$T/out"; echo "mutant $1 does not parse" >"$T/err"; echo 99 > "$T/rc"; fi; }   # a mutant that does not parse is not a catch: it never runs (rc 99)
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
# the template `://user:<password>@host` never matches the rule: its XML branch needs a character that is not `:` before `<`
python3 -I - "$ROOT/.gitleaks.toml" "$T/old.toml" <<'OLDCFG'
import sys
s = open(sys.argv[1]).read()
lt = chr(60); g = "(?:^|[^:])" + lt + "(?:[a-z0-9_.-]*)(?:password"
assert s.count(g) == 1
open(sys.argv[2], "w").write(s.replace(g, lt + "(?:[a-z0-9_.-]*)(?:password"))
OLDCFG
! cmp -s "$ROOT/.gitleaks.toml" "$T/old.toml"; check "mutation notemplate-guard is a real change" $?
SECRET_RULES_CONFIG="$T/old.toml" "$GL" detect --no-git --no-banner -c "$T/old.toml" -s "$F/tpl.txt" >/dev/null 2>&1; [[ $? == 1 ]] && _rc=0 || _rc=1; check "mutant config parses and runs (rc 1, not a crash)" "$_rc"
SECRET_RULES_CONFIG="$T/old.toml" run "$F/tpl.txt"; red template-guard 1 "rule=prod-password-argument"; check "MUTATION colon guard removed: the URL template is flagged (rc 1, rule=prod-password-argument)" $?

# 5. (p691) no line-wide exemption exists: a real value on the same line as the template is FLAGGED, whatever the shape
TP="<pass""word>"   # split so these source lines are not themselves template-plus-flag lines
printf 'psql --password %s postgres://appuser:%s@db.internal.example.com/app\n' "$P" "$TP" > "$F/tplreal.txt"
printf '<a><password>%s</password></a><u>postgres://u:%s@h.example.com/x</u>\n' "$P" "$TP" > "$F/tplmin.txt"
printf -- '--password=%s,postgres://u:%s@h.example.com/x\n' "$P" "$TP" > "$F/tplcomma.txt"
printf 'postgres://u:%s@h.example.com/x?--password=%s\n' "$TP" "$P" > "$F/tpltail.txt"
for f in tplreal tplmin tplcomma tpltail; do run "$F/$f.txt"; rc_is 1 && err_has "rule=prod-password-argument"; check "template URL plus a real password on one line ($f) is FLAGGED (rc 1, rule=prod-password-argument)" $?; done
run "$F/tpl.txt"; rc_is 0; check "control: the template line alone stays clean (rc 0)" $?
printf '<password>%s</password>\n' "$P" > "$F/xmlreal.txt"; run "$F/xmlreal.txt"; rc_is 1 && err_has "rule=prod-password-argument"; check "control: an XML <password> element with a real value is FLAGGED (rc 1)" $?
# 5b. (p704) a real element value right after a colon is FLAGGED; the colon alternative does not take the template's `@`
printf 'body:<password>%s</password>\n' "$P" > "$F/xmlcolon.txt"
printf 'x:<db_password>%s</db_password>\n' "$P" > "$F/xmlcolon2.txt"
for f in xmlcolon xmlcolon2; do run "$F/$f.txt"; rc_is 1 && err_has "rule=prod-password-argument"; check "a real value in an XML element right after a colon ($f) is FLAGGED (rc 1, rule=prod-password-argument)" $?; done
run "$F/tpl.txt"; rc_is 0; check "control: the template line stays clean with the colon alternative present (rc 0)" $?
python3 -I - "$ROOT/.gitleaks.toml" "$T/nocolon.toml" <<'COLONCFG'
import sys
s = open(sys.argv[1]).read()
g = "(?i):<" "(?:[a-z0-9_.-]*)(?:password|passwd|passphrase)>("
assert s.count(g) == 1
i = s.index(g); j = s.index("|(?:--", i)
open(sys.argv[2], "w").write(s[:i] + "(?i)" + s[j + 1:])
COLONCFG
! cmp -s "$ROOT/.gitleaks.toml" "$T/nocolon.toml"; check "mutation colon-alternative is a real change" $?
SECRET_RULES_CONFIG="$T/nocolon.toml" "$GL" detect --no-git --no-banner -c "$T/nocolon.toml" -s "$F/tpl.txt" >/dev/null 2>&1; [[ $? == 0 ]] && _rc=0 || _rc=1; check "mutant config parses and runs (rc 0 on the template, not a crash)" "$_rc"
SECRET_RULES_CONFIG="$T/nocolon.toml" run "$F/xmlcolon.txt"; red colon-alternative 0 ""; check "MUTATION colon alternative removed: body:<password>REAL reports clean (rc 0)" $?

# 6. (p691) zip: a hidden first entry, an empty central directory over an orphan entry, trailing bytes after the end record, slack after a deflate stream
python3 -I - "$F" "$AK" <<'ZIPS2'
import sys, io, struct, zipfile, zlib
d, ak = sys.argv[1], sys.argv[2]
key = ("KEY=%s\n" % ak).encode()
def build(entries, method=zipfile.ZIP_DEFLATED):
    b = io.BytesIO()
    with zipfile.ZipFile(b, "w", method) as z:
        for n, data in entries: z.writestr(n, data)
    return b.getvalue()
def cdoff(z):
    e = z.rindex(b"PK\x05\x06")
    return struct.unpack("<I", z[e + 16:e + 20])[0]
ok = build([("ok.txt", b"ok\n")])
for tag, data in (("", b"no secret here\n"), ("key", key)):
    hid = build([("hid.txt", data)], zipfile.ZIP_STORED)
    open(d + "/prefirst%s.zip" % tag, "wb").write(hid + ok)
    one = build([("orph.txt", data)], zipfile.ZIP_STORED)
    open(d + "/emptycd%s.zip" % tag, "wb").write(one[:cdoff(one)] + b"PK\x05\x06" + b"\0" * 18)
    open(d + "/trail%s.zip" % tag, "wb").write(ok + (b"junk bytes\n" if not tag else key))
    pl = b"payload text\n"; co = zlib.compressobj(9, zlib.DEFLATED, -15); st = co.compress(pl) + co.flush()
    sl = st + (b"SLACK bytes\n" if not tag else key)
    crc = zlib.crc32(pl); nm = b"s.txt"
    loc = struct.pack("<4sHHHHHIIIHH", b"PK\x03\x04", 20, 0, 8, 0, 0x21, crc, len(sl), len(pl), len(nm), 0) + nm + sl
    cd = struct.pack("<4sHHHHHHIIIHHHHHII", b"PK\x01\x02", 20, 20, 0, 8, 0, 0x21, crc, len(sl), len(pl), len(nm), 0, 0, 0, 0, 0, 0) + nm
    eo = struct.pack("<4sHHHHIIH", b"PK\x05\x06", 0, 0, 1, 1, len(cd), len(loc), 0)
    open(d + "/slack%s.zip" % tag, "wb").write(loc + cd + eo)
ZIPS2
run "$F/prefirst.zip"; rc_is 2 && err_has "zip preamble holds a local entry"; check "a zip whose first local entry is absent from the central directory is REFUSED (rc 2, 'zip preamble holds a local entry')" $?
run "$F/prefirstkey.zip"; rc_is 1 && err_has "rule=aws-access-token"; check "a key in that hidden first entry is a FINDING (rc 1)" $?
run "$F/emptycd.zip"; rc_is 2 && err_has "empty central directory carries data"; check "a zip with an empty central directory and an orphan entry is REFUSED (rc 2, 'empty central directory carries data')" $?
run "$F/emptycdkey.zip"; rc_is 1 && err_has "rule=aws-access-token"; check "a key in the orphan entry is a FINDING (rc 1)" $?
run "$F/trail.zip"; rc_is 2 && err_has "not the end of the file"; check "a zip with bytes after the end-of-central-directory record is REFUSED (rc 2, 'not the end of the file')" $?
run "$F/trailkey.zip"; rc_is 1 && err_has "rule=aws-access-token"; check "a key after the end record is a FINDING (rc 1)" $?
run "$F/slack.zip"; rc_is 2 && err_has "slack bytes after its compressed stream"; check "a zip entry with slack bytes after its deflate stream is REFUSED (rc 2, 'slack bytes after its compressed stream')" $?
run "$F/slackkey.zip"; rc_is 1 && err_has "rule=aws-access-token"; check "a key in the slack after a deflate stream is a FINDING (rc 1)" $?
# hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
zmut() { mut "$@" && bash -n "$T/mut-$1.sh"; }   # a mutant that does not parse never counts as caught
zmut zippre 's/if me in (0, 8, 12) and not fl & 1 and at + 30 + fn2 + ex2 + cs <= os.path.getsize(path):   # mut:zippre/if False:/'; check "mutation zippre is a real change that parses" $?
mrun zippre "$F/prefirst.zip"; red zip-preamble-entry 0 ""; check "MUTATION preamble local-header check removed: the hidden first entry is not refused (rc 0)" $?
zmut zipempty 's/if eocd > 0:   # mut:zipempty/if False:/'; check "mutation zipempty is a real change that parses" $?
mrun zipempty "$F/emptycd.zip"; red zip-empty-cd 0 ""; check "MUTATION empty-central-directory refusal removed: the orphan entry is not refused (rc 0)" $?
zmut zipeocd 's/\[0\] == len(tail):   # mut:zipeocd/[0] <= len(tail):   # mut:zipeocd/'; check "mutation zipeocd is a real change that parses" $?
mrun zipeocd "$F/trail.zip"; red zip-trailing 0 ""; check "MUTATION end-record-ends-the-file check relaxed: trailing bytes are not refused (rc 0)" $?
zmut zipslack 's/if not d.eof or d.unused_data:   # mut:zipslack/if False:/'; check "mutation zipslack is a real change that parses" $?
mrun zipslack "$F/slack.zip"; red zip-slack 0 ""; check "MUTATION stream slack check removed: the slack is not refused (rc 0)" $?

# 7. (p691 round 3) the LOCAL header must agree with the central directory: method/flags, and crc/sizes (no data descriptor)
python3 -I - "$F" "$AK" <<'ZIPS3'
import sys, io, struct, zipfile
d, ak = sys.argv[1], sys.argv[2]
key = ("KEY=%s\n" % ak).encode()
for tag, data in (("", b"no secret here\n"), ("key", key)):
    b = io.BytesIO()
    with zipfile.ZipFile(b, "w", zipfile.ZIP_STORED) as z: z.writestr("m.txt", data)
    z = bytearray(b.getvalue())
    m = bytearray(z); struct.pack_into("<H", m, 8, 8)    # local method says deflate, the central directory says stored
    open(d + "/lmeth%s.zip" % tag, "wb").write(bytes(m))
    c = bytearray(z); struct.pack_into("<I", c, 14, 0x12345678)   # local crc differs from the central directory
    open(d + "/lcrc%s.zip" % tag, "wb").write(bytes(c))
ZIPS3
run "$F/lmeth.zip"; rc_is 2 && err_has "disagrees with the central directory (flags or method)"; check "a zip whose local method is deflate and central method stored is REFUSED (rc 2)" $?
run "$F/lmethkey.zip"; rc_is 1 && err_has "rule=aws-access-token"; check "a key in that mismatched entry is a FINDING (rc 1)" $?
run "$F/lcrc.zip"; rc_is 2 && err_has "disagrees with the central directory (crc or sizes)"; check "a zip whose local crc differs from the central directory is REFUSED (rc 2)" $?
run "$F/lcrckey.zip"; rc_is 1 && err_has "rule=aws-access-token"; check "a key in the crc-mismatched entry is a FINDING (rc 1)" $?
zmut zipcmpmeth 's/if lflag != i.flag_bits or lmeth != i.compress_type:   # mut:zipcmpmeth/if False:/'; check "mutation zipcmpmeth is a real change that parses" $?
mrun zipcmpmeth "$F/lmeth.zip"; red zip-local-method 0 ""; check "MUTATION local/central method comparison removed: the mismatch is not refused (rc 0)" $?
zmut zipcmpsize 's/if not (i.flag_bits & 0x8) and (lcrc, lcs, lus) != (i.CRC, i.compress_size, i.file_size):   # mut:zipcmpsize/if False:/'; check "mutation zipcmpsize is a real change that parses" $?
mrun zipcmpsize "$F/lcrc.zip"; red zip-local-crc 0 ""; check "MUTATION local/central crc and size comparison removed: the mismatch is not refused (rc 0)" $?

# 8. (p730) the password rule has two capture groups and `secretGroup = 0`: the reported Secret is the VALUE only because gitleaks 8.21.2 falls back to the first non-empty group
PWV="$(python3 -I -c 'import secrets,string; a=string.ascii_letters+string.digits; print("".join(secrets.choice(a) for _ in range(14)))')"
printf 'run --password %s\nk:<password>%s</password>\n' "$PWV" "$PWV" > "$F/grp.txt"
grpchk() {   # grpchk CONFIG: both lines reported, each Secret == the runtime value exactly, Entropy == the value's Shannon entropy; prints OK or a one-line reason (values withheld)
  gitleaks detect --no-git --no-banner -c "$1" -s "$F/grp.txt" --report-format json --report-path "$T/grp.json" >/dev/null 2>&1; [[ $? == 1 ]] || { echo "gitleaks rc not 1"; return 1; }
  python3 -I - "$T/grp.json" "$PWV" <<'GRPCHK'
import json, math, sys
try: fs = json.load(open(sys.argv[1]))
except Exception: print("report does not parse"); sys.exit(1)
v = sys.argv[2]
h = -sum(v.count(c) / len(v) * math.log2(v.count(c) / len(v)) for c in set(v))
if sorted(f.get("StartLine") for f in fs) != [1, 2] or any(f.get("RuleID") != "prod-password-argument" for f in fs): print("findings are not exactly one per line of the rule"); sys.exit(1)
if any(f.get("Secret") != v for f in fs): print("a Secret is not exactly the value"); sys.exit(1)
if any(abs(f.get("Entropy", -1) - h) > 1e-4 for f in fs): print("an Entropy is not the value's"); sys.exit(1)
print("OK")
GRPCHK
}
[[ "$(grpchk "$ROOT/.gitleaks.toml")" == OK ]] && _rc=0 || _rc=1; check "password rule: --password V and k:<password>V</password> each report Secret == V exactly, Entropy == the value's (first non-empty group, gitleaks 8.21.2)" "$_rc"
sed 's/^secretGroup = 0 /secretGroup = 2 /' "$ROOT/.gitleaks.toml" > "$T/sg2.toml"
! cmp -s "$ROOT/.gitleaks.toml" "$T/sg2.toml"; check "mutation secretGroup=2 is a real change" $?
gitleaks detect --no-git --no-banner -c "$T/sg2.toml" -s "$F/grp.txt" >/dev/null 2>&1; [[ $? == 1 ]] && _rc=0 || _rc=1; check "mutant config parses and still finds (rc 1, not a crash)" "$_rc"
gm="$(grpchk "$T/sg2.toml")"; [[ "$gm" == "findings are not exactly one per line of the rule" ]] && echo "MUTATION-RED: secret-group"; [[ "$gm" == "findings are not exactly one per line of the rule" ]]; check "MUTATION secretGroup=2: the <password> element's finding is lost (exactly 'findings are not exactly one per line of the rule')" $?

echo "artifact-secret-scan-failopen-selftest: $n ok, $fail failed"
[[ $fail == 0 ]]
