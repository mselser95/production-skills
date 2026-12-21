#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan-slow-selftest.sh -- the second part of artifact-secret-scan-selftest.sh (split so each file stays inside the 60 s budget): sections 9a-9b, 9d-9e and 10 (9c, the archive formats, is artifact-secret-scan-archive-selftest.sh; the linear-time bounds and the whole-scan caps are artifact-secret-scan-caps-selftest.sh)
# (fail-closed inputs and archives, p410 wrapped base64, whole-scan cap). Same helpers (scripts/tests/lib/artifact-secret-scan-*.sh).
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
tok="gh""p_$(rnd 36)"

# 9. fail-closed inputs and archives (p374 validator round 2). Every case reports clean / rc 0 on the pre-fix scanner; each fix has a mutation.
# 9a. a literal path with a space is ONE path (it used to be word-split into two non-files: "no file matched", rc 0)
SP="$T/zzsp dir"; mkdir -p "$SP"; printf 'KEY=%s\n' "$AK" > "$SP/my file.env"
run "$SP/my file.env"; rc_is 1 && err_has "FINDING: $SP/my file.env:1 rule=aws-access-token"; check "a literal path containing a space is scanned as one file (rc 1, reported under its name)" $?
mut split 's/^  if \[\[ -e "\$p" .*# mut:split$/  cands=($p)/'; check "mutation split is a real change" $?
mrun split "$SP/my file.env"; ! rc_is 1; check "MUTATION word-splitting restored: the spaced path is not scanned, the secret is not reported (rc 2 via the empty refusal)" $?
# 9b. a directory is scanned recursively; a path that matches nothing is exit 2 unless the empty upload is explicit; a broken link is refused
mkdir -p "$SP/sub/deeper"; printf 'KEY=%s\n' "$AK" > "$SP/sub/deeper/.hidden.env"
run "$SP/sub"; rc_is 1 && err_has "rule=aws-access-token"; check "a directory PATH is scanned recursively, hidden files included (rc 1)" $?
mkdir "$T/emptyd"; run "$T/emptyd"; rc_is 0 && err_has "is empty, so the upload publishes nothing"; check "an empty directory given literally is scanned as nothing: exit 0 with a note (the upload publishes nothing for it)" $?
run "$T/does not exist"; rc_is 0 && err_has "does not exist, so the upload publishes nothing"; check "a LITERAL missing path is scanned as nothing: exit 0 with a note (an absent file is not uploaded)" $?
run "$T/emptyd" "$U/.evidence/results.tsv"; rc_is 0 && err_has "is empty"; check "an empty directory given literally beside a real file is exit 0 with a note" $?
run "$T/nope*.zz"; rc_is 0; check "a glob matching nothing is exit 0 (no env flag)" $?
run "$U/.evidence/results.tsv" "$T/nope*.zz"; rc_is 0; check "a glob matching nothing beside a real file is exit 0" $?
run "$U/.evidence/results.tsv" "$T/does not exist"; rc_is 0 && err_has "does not exist"; check "a literal missing path beside a clean real file is exit 0 with a note" $?
printf 'T=%s\n' "$tok" > "$U/.evidence/lm.log"; run "$U/.evidence/lm.log" "$T/does not exist"; rc_is 1 && err_has "FINDING"; check "a literal missing path never hides a finding in the real file beside it (rc 1)" $?
printf 'T=%s\n' "$tok" > "$U/.evidence/g1.log"; run "$U/.evidence/g*.log" "$T/nope*.zz"; rc_is 1 && err_has "FINDING"; check "a glob matching a file with a secret is exit 1" $?
mut literal 's/|| echo \(.*\) >&2   # mut:literal$/|| { echo \1 >\&2; exit 2; }/'; check "mutation literal is a real change" $?
mrun literal "$T/does not exist"; rc_is 2; check "MUTATION literal-missing refused again: a missing literal path is exit 2 (the workflow's optional .evidence files would fail every passing run)" $?
mut emptydir 's/|| echo \(.*\) >&2   # mut:emptydir$/|| { echo \1 >\&2; exit 2; }/'; check "mutation emptydir is a real change" $?
mrun emptydir "$T/emptyd"; rc_is 2; check "MUTATION empty literal dir refused again: exit 2 (RED against the contract)" $?
mut empty 's/^if \[\[ \$n == 0 \]\]; then.*# mut:empty$/if false; then :; fi/'; check "mutation empty is a real change" $?
mrun empty "$T/nope*.zz"; rc_is 2; check "MUTATION no-file exit removed: a glob-only run no longer exits 0 cleanly (rc != 0)" $?
ln -s "$T/nowhere" "$T/dangling"; run "$T/dangling"; rc_is 2 && err_has "neither a file nor a directory"; check "a broken symlink is refused (exit 2)" $?
mut special 's/; exit 2   # mut:special$/; true/'; check "mutation special is a real change" $?
mrun special "$T/dangling" "$U/.evidence/results.tsv"; rc_is 0; check "MUTATION broken-link refusal removed: the dangling link is silently skipped (rc 0)" $?
# 9d. base64 inside a file with a NUL is decoded too; a file over the shadow cap is partially scanned: refused unless accepted explicitly
BN="$T/bn.bin"; { printf 'BIN\0\0\0\0header\n'; printf 'AWS_ACCESS_KEY_ID=%s\n' "$AK" | base64 | tr -d '\n'; printf '\n\0\0tail\n'; } > "$BN"
run "$BN"; rc_is 1 && err_has "rule=aws-access-token"; check "base64 inside a binary file (NUL in the first bytes) is decoded and its secret found (rc 1)" $?
mut binb64 's/^    if DO_B64:   # mut:binb64$/    if DO_B64 and not binary:/'; check "mutation binb64 is a real change" $?
mrun binb64 "$BN"; rc_is 0; check "MUTATION binary skip restored: the base64 secret in a binary file goes undetected (rc 0)" $?
for _ in 1 2 3 4 5 6; do printf 'padding padding padding padding padding padding padding padding\n'; done > "$T/big.txt"
ARTIFACT_SCAN_SHADOW_MAX=100 run "$T/big.txt"; rc_is 2 && err_has "only partially scanned"; check "a file over ARTIFACT_SCAN_SHADOW_MAX is partially scanned: exit 2" $?
ARTIFACT_SCAN_SHADOW_MAX=100 ARTIFACT_SCAN_ALLOW_PARTIAL=1 run "$T/big.txt"; rc_is 0; check "a partial scan is accepted only with ARTIFACT_SCAN_ALLOW_PARTIAL=1" $?
mut partial 's/if os.environ.get("ARTIFACT_SCAN_ALLOW_PARTIAL") == "1":   # mut:partial/if True:/'; check "mutation partial is a real change" $?
ARTIFACT_SCAN_SHADOW_MAX=100 mrun partial "$T/big.txt"; rc_is 0; check "MUTATION partial refusal removed: an over-cap file reports clean (rc 0)" $?
# 9e. a grep error is an error (`grep | cut` used to swallow it): a grep shim that fails with 2
mkdir -p "$T/shim"; printf '#!/bin/sh\nexit 2\n' > "$T/shim/grep"; chmod +x "$T/shim/grep"
PATH="$T/shim:$PATH" run "$U/.evidence/results.tsv"; rc_is 2 && err_has "env-dump grep failed"; check "a failing env-dump grep exits 2 (fail closed)" $?
mut grep 's/^  if \[\[ "\$grc" != 0 .*# mut:grep$/  :/'; check "mutation grep is a real change" $?
PATH="$T/shim:$PATH" mrun grep "$U/.evidence/results.tsv"; rc_is 0; check "MUTATION grep status unchecked: a failing grep reports clean (rc 0)" $?

# 10. recall rules, validator round 2 (each: must-flag at run time, and a mutation restoring the old shape leaves it undetected)
pf ahm1 "Authorization: Bearer $(rndset 'A-Z' 8)$(rndset 'a-z' 8)$(rndset 'A-Za-z' 24)"; pf ahm2 "x-api-key: $(rndset 'A-Za-z' 40)"; pf ahm3 "Authorization: Basic $(rndset 'a-z' 30)"
for f in ahm1 ahm2 ahm3; do flags_f $f prod-auth-header-credential "recall: a random letters-only header credential ($f; mixed case, or Basic) is flagged"; done
cfgmut ahold "'''^(?i:(?:[a-z]+[_.-])*(?:your" "'''^[A-Za-z._~+/=-]+\$''', '''^(?i:(?:[a-z]+[_.-])*(?:your"; check "mutation helper: letters-only exemption restored" $?
for f in ahm1 ahm2; do cfg_clean ahold $f "MUTATION letters-only exemption restored: $f (random mixed-case letters) goes undetected"; done
pf pm1 "MY_DB_PASS=$(rnd 28)"; pf pm2 "APP_SMTP_PW=$(rnd 28)"; pf pm3 "my_app_smtp_pwd: $(rnd 28)"
for f in pm1 pm2 pm3; do flags_f $f prod-password-assignment "recall: a password under a multi-segment short name ($f) is flagged"; done
cfgmut pn2 '(?:[a-z0-9]+[_.-])+(?:pass|pwd|pw)' '[a-z0-9]+[_.-](?:pass|pwd|pw)'; check "mutation helper: one-segment short names restored" $?
for f in pm1 pm2 pm3; do cfg_clean pn2 $f "MUTATION one-segment short names restored: $f goes undetected"; done
pf cl1 "mongosh --host db -u app -p $(rnd 28) --authenticationDatabase admin"; pf cl2 "redis-cli -h cache -a $(rnd 28) ping"; pf cl3 "redis-cli --pass $(rnd 28) info"
for f in cl1 cl2 cl3; do flags_f $f prod-password-argument "recall: the client's own password flag ($f: mongosh -p <pw>, redis-cli -a / --pass) is flagged"; done
pf cln1 'psql -h db.internal -p 5432 -U app'; pf cln2 "psql -h db -p$(rnd 28)"; pf cln3 'mysql -P 3306 -h db'
for f in cln1 cln2 cln3; do clean_f $f "precision: psql -p is the PORT and mysql -P is the port, never a password ($f) (rc 0)"; done
cfgmut cl_ps '(?:mysql|mysqldump|mysqladmin|mariadb)\b[^\n]{0,80}?\s(?-i:-p)' '(?:mysql|mysqldump|mysqladmin|mariadb|psql)\b[^\n]{0,80}?\s(?-i:-p)'; check "mutation helper: psql back in the -p branch" $?
cfg_flags cl_ps cln2 "MUTATION psql in the glued -p branch: psql -p <value> (a port position) flags again"
cfgmut cl_mo '|\bmongosh?\b[^\n]{0,80}?\s(?-i:-p)\s+\\?["'"'"']?' ''; check "mutation helper: mongosh branch dropped" $?
cfg_clean cl_mo cl1 "MUTATION mongosh branch dropped: mongosh -p <pw> goes undetected"
cfgmut cl_re '|\bredis-cli\b[^\n]{0,80}?\s(?:(?-i:-a)|--pass)\s+\\?["'"'"']?' ''; check "mutation helper: redis-cli branch dropped" $?
cfg_clean cl_re cl2 "MUTATION redis-cli branch dropped: redis-cli -a <pw> goes undetected"
pf tm1 "dump=\$(mysql -u root -p$(rnd 28))"; pf tm2 "mysqldump -u root -p$(rnd 28)|gzip > out.gz"; pf tm3 "run --password $(rnd 28);"; pf tm4 "mongosh -u a -p $(rnd 28),"; pf tm5 "redis-cli -a $(rnd 28)>out"
for f in tm1 tm2 tm3 tm4 tm5; do flags_f $f prod-password-argument "recall: a password argument followed by ) | ; , or > ($f) is flagged"; done
cfgmut tm '$]{6,})'"'''" '$]{6,})(?:\\?["'"'"']|[\s<]|$)'"'''"; check "mutation helper: required terminator restored" $?
for f in tm1 tm2 tm3 tm4 tm5; do cfg_clean tm $f "MUTATION required terminator restored: $f goes undetected"; done
# 10. recall gaps measured on the artifacts corpus (p410): a base64 file WRAPPED at a fixed width (a secret straddles the line breaks, so the per-line decode
# of a 76-char line cut it in two), and a zip entry's EXTRA field / COMMENT (the strings of the raw container glue the next record's "PK" onto the value).
# Each is reproduced MISSED on the scanner before the fix (ec4c6b2a); the fixtures are built here at run time.
WB="$T/wrapb64"; mkdir -p "$WB"
GW="ghp_$(rnd 36)"
wrapped() { python3 -I - "$1" "$2" "$3" "$4" <<'PY'
import sys, base64
out, secret, width, mode = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
bpl = width * 3 // 4   # bytes per wrapped line: the value starts 6 bytes before the first line break, so the head of it is too short for any rule on its own
text = "#" * (bpl - 13) + "\nTOKEN=%s\nREGION=eu-west-1\nPORT=8080\n" % secret + ("PAD=1\n" * 30 if mode in ("title", "garbmid") else "")
b = base64.b64encode(text.encode()).decode()
lines = [b[i:i + width] for i in range(0, len(b), width)]
if mode == "indent":
    body = "data:\n  config: |\n" + "".join("    " + l + "\n" for l in lines)
elif mode == "crlf":
    body = "".join(l + "\r\n" for l in lines)
elif mode == "data":
    body = "data:text/plain;base64," + "\n".join(lines) + "\n"
elif mode == "title":
    body = "\n".join(lines[:2] + ["Deployment-notes-for-prod"] + lines[2:]) + "\n"
elif mode in ("garbpre", "garbmid", "garbsplit"):   # one equal-width line of random base64 (decodes to binary) before / after the secret's lines / between its two halves
    import random
    g = "".join(random.Random(4101).choice("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789") for _ in range(width))
    at = {"garbpre": 0, "garbmid": 4, "garbsplit": 1}[mode]
    body = "\n".join(lines[:at] + [g] + lines[at:]) + "\n"
elif mode == "header":
    body = "# encoded config\n" + "\n".join(lines) + "\n"
else:
    body = "\n".join(lines) + "\n"
open(out, "w").write(body)
PY
}
wrapped "$WB/w76.txt" "$GW" 76 header; wrapped "$WB/w64.txt" "$GW" 64 plain; wrapped "$WB/w60i.yaml" "$GW" 60 indent; wrapped "$WB/w76c.txt" "$GW" 76 crlf
# a data: URI prefix on the first line, and a non-base64 line (a title) inside the block: each run of equal-width lines is joined and decoded on its own
wrapped "$WB/w76d.txt" "$GW" 76 data; wrapped "$WB/w64t.txt" "$GW" 64 title
wrapped "$WB/w64gp.txt" "$GW" 64 garbpre; wrapped "$WB/w64gm.txt" "$GW" 64 garbmid; wrapped "$WB/w64gs.txt" "$GW" 64 garbsplit
for x in w76.txt w64.txt w60i.yaml w76c.txt w76d.txt w64t.txt w64gp.txt w64gm.txt; do run "$WB/$x"; rc_is 1 && err_has 'shadow=b64'; check "a secret in a WRAPPED base64 block ($x: width 76/64/60, header, indent, CRLF) is found in the decoded shadow" $?; done
run "$WB/w64gs.txt"; rc_is 0; check "ACCEPTED MISS: a garbage equal-width line that splits the secret itself between two lines (w64gs.txt) is not reassembled (rc 0): each half is joined on its own" $?
mut b64whole 's/^                    if not ok\[k\]:/                    if True:/'; check "mutation b64whole is a real change" $?
for x in w64gp.txt w64gm.txt; do mrun b64whole "$WB/$x"; rc_is 0; check "MUTATION a block that fails to decode whole falls back to per-line for ALL its lines: $x goes undetected (the wrapped secret is never joined)" $?; done
mut wrap 's/^    if len({len(l) for l in ls\[:-1\]}) == 1 .*# mut:wrap$/    if False:/'; check "mutation wrap is a real change" $?
for x in w76.txt w64.txt w60i.yaml w76c.txt; do mrun wrap "$WB/$x"; rc_is 0; check "MUTATION wrapped-block joining disabled: $x goes undetected (the per-line decode cuts the secret)" $?; done
mut wrapdata 's/(?:data:\[^,\\n\]\*;base64,)?//'; check "mutation wrapdata is a real change" $?
mrun wrapdata "$WB/w76d.txt"; rc_is 0; check "MUTATION the data: URI prefix is no longer dropped: w76d.txt goes undetected (the prefix stops the join)" $?
mut wraprun 's/if d is None and len(gs) >= 3 and/if False and/;s/d = _join(gs\[k:e\]) if e - k >= 2 else None/d = None/;s/if d is None and e - k >= 3 and/if False and/'; check "mutation wraprun is a real change" $?
mrun wraprun "$WB/w64t.txt"; rc_is 0; check "MUTATION the equal-width run is joined neither without its odd last line nor by the decodable-run segmentation: w64t.txt goes undetected" $?
head -c 400 /dev/urandom | base64 > "$WB/noise.b64"; printf '%s\n%s\n' "$(rndset 'A-Za-z0-9' 70)" "$(rndset 'A-Za-z0-9' 70)" > "$WB/words.txt"
run "$WB/noise.b64" "$WB/words.txt"; rc_is 0; check "wrapped random binary base64 and two long alphanumeric lines pass" $?
ZM="$T/zipmeta"; mkdir -p "$ZM"
python3 -I - "$ZM" "AKIA$(rndset 'A-Z2-7' 16)" <<'PY'
import sys, zipfile, struct, os
d, ak = sys.argv[1], sys.argv[2]
def mk(name, extra=b"", comment=b"", zcomment=b""):
    zi = zipfile.ZipInfo("notes.txt", (1980, 1, 1, 0, 0, 0)); zi.compress_type = zipfile.ZIP_DEFLATED
    zi.extra, zi.comment = extra, comment
    with zipfile.ZipFile(os.path.join(d, name), "w") as z:
        z.writestr(zi, b"deploy notes\nnothing here\n"); z.comment = zcomment
nv = ("s3_user=" + ak).encode()
mk("extra.zip", extra=struct.pack("<HH", 0xCAFE, len(nv)) + nv)
mk("comment.zip", comment=nv)
mk("benign.zip", extra=struct.pack("<HHBI", 0x5455, 5, 1, 12345678), comment=b"release notes")
PY
for x in extra.zip comment.zip; do run "$ZM/$x"; rc_is 1 && err_has 'rule=aws-access-token' && err_has 'zip extra/comment'; check "a secret in a zip entry's $x field is found and named by entry" $?; done
run "$ZM/benign.zip"; rc_is 0; check "a zip with a timestamp extra field and a plain comment passes" $?
mut zipmeta 's/^    body = b"\\n".join(.*# mut:zipmeta$/    body = b""/'; check "mutation zipmeta is a real change" $?
for x in extra.zip comment.zip; do mrun zipmeta "$ZM/$x"; rc_is 0; check "MUTATION zip extra/comment staging disabled: $x goes undetected (the raw container's strings glue PK onto the value)" $?; done
echo "artifact-secret-scan-slow-selftest: $n ok, $fail failed"
[[ $fail == 0 ]]
