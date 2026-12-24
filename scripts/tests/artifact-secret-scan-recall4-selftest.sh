#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan-recall4-selftest.sh -- p424 (security front): the ONE blunt 64-hex line rule. prod-hex-key-line flags any line holding a 64-hex run (bounded by non-hex, optional 0x) AND a key-like word anywhere on it,
# in either order, whatever the value is attached to (a descriptor, a type, a b"" prefix, a JSON field); prod-k8s-env-hex-key is the two-line k8s entry. The only exemptions are whole-line anchored public formats and the measured
# whole-line rows of the repo itself (FIXED names: a free name part would be a bypass). prod-hex-key-block is the multi-line YAML form. The entropy gate is OFF; the line rule is THREE rules (first run, last run, key word + 3 runs) that each capture the run (the multi rule: two characters of it), so gitleaks' global allowlist never judges the whole line or a decoy alone.
# Every value here is built at run time; every rule, condition and exemption has a mutation that must go RED.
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
HA="$(hexe 64)"; HB="$(hexe 64)"; HC="$(hexe 64)"; HD="$(hexe 64)"; HE="$(hexe 64)"; HF="$(hexe 64)"
LN=prod-hex-key-line; K8=prod-k8s-env-hex-key; BK=prod-hex-key-block
nr() { grep -qE "rule=$1 " "$T/err"; }
# one scan of a directory reports every file: hit FILE RULE / anyprod FILE read the last run's report (FINDING: <path>:<line> rule=<id> ...)
hit() { grep -qE "/$1:[0-9]+ rule=$2 " "$T/err"; }
anyprod() { grep -qE "/$1:[0-9]+ rule=prod-" "$T/err"; }
# mscan CFG FILE...: a fresh directory holding just those fixtures, scanned once under that config
mscan() { local c="$1"; shift; rm -rf "$T/m"; mkdir "$T/m"; for f in "$@"; do cp "$V/$f" "$T/m/$f"; done; SECRET_RULES_CONFIG="$c" run "$T/m"; }
mutcfg() { python3 -I - "$ROOT/.gitleaks.toml" "$T/cfg-$1.toml" "$2" "$3" <<'PY'
import sys
s = open(sys.argv[1]).read(); old, new = sys.argv[3], sys.argv[4]
assert s.count(old) >= 1, "anchor not found: " + old[:40]
open(sys.argv[2], "w").write(s.replace(old, new))
PY
}
# ---- positives: every one must be flagged by the line rule
pf a1 "signer.address=$HA seed=$HB"; pf a2 "wallet_public_key=$HA seed=$HB"; pf a3 "ROOT_SIGNER_SEED=$HA"; pf a4 "{\"signer\":\"$HA\",\"pubkey\":\"x\"}"
pf a5 "curl https://a.io/x -H 'X-Signer: $HA'"; pf a6 "deploy_sha_key=$HA"; pf a7 "seed: $HA"; pf a8 "seed: $HA img@sha256:$HB"; pf a9 "deployer = \"$HA\""; pf a10 "KEY=sha256:$HA"
pf a11 "sk=$HC # pubkey is in the other file"; pf a12 "wallet: $HD  # checksum later"; pf a13 "HL_API_SECRET=0x$HE # public repo"; pf a14 "{\"public_key\":\"x\",\"signer\":\"$HC\",\"checksum\":\"y\"}"
pf a15 "MNEMONIC_HEX=0x$HA"; pf a16 "https://a.io/x?SEED=0x$HB&v=1"; pf a17 "ROOT_SIGNER_SEED_HEX=$HD"; pf a18 "export SK=$HD"; pf a19 "operator_key=$HA relayer=$HB"; pf a20 "valkey/valkey@sha256:$HE key=$HA"
pf b1 "key: x digest=$HA $HB"; pf b2 "signer.address=$HA $HB # seed"; pf b3 "echo $HC # the signer's raw material"; pf b4 "the key is 0x$HE, keep it"; pf b5 "private: [$HF]"; pf b6 "img@sha256:$HA and priv $HB"
pf b7 "wallet $HB"; pf b8 "sha256: $HA then private $HB"; pf b9 "private key image@sha256:$HA $HB"
pf d1 "signer sha256=$HA"; pf d2 "wallet sha256: $HA"; pf d3 "seed digest: 0x$HA"
# the escapes of review rounds 3-5
pf e1 "signer = b\"$HA\""; pf e2 "SIGNER_SEED_ANDROID=$HA"; pf e3 "seed: string = \"$HA\""; pf e4 "{\"name\":\"BOT_KEY\",\"value\":\"$HA\"}"; pf e5 "NAME: TYPE = $HA # seed"
pf e6 "- {name: BOT_KEY, value: \"$HB\"}"; pf e7 "- name: SIGNER, value: $HC"; pf e8 "secret_value: $HD"; pf e9 "signer_data = '$HE'"; pf e10 "wallet_hex: $HF"; pf e11 "r'$HA' # relayer"; pf e12 "\"deployer\":\"0x$HA\""
# the 18 names the old name-owned allowlists left to NO rule: every key-like name ending in a descriptor, flagged whatever it ends in
i=0; for nm in master_key_id private_key_fingerprint signing_key_thumbprint signer_key_integrity wallet_keyid privateKeyId SIGNER_PK_ID deploy_pk_id secret_key_oid private_key.id secret_key_commit signing_key_tree privkey_thumbprint private_key_hash signer_key_address private_key_sha256 wallet_key_digest master_key_checksum; do i=$((i+1)); pf n$i "$nm=$HA"; done
# sk / pk as whole tokens (underscore, dot, dash, colon, camelCase)
pf t1 "SK=$HA"; pf t2 "export sk=$HB"; pf t3 "mySk=$HC"; pf t4 "signerSK=$HD"; pf t5 "pk: $HE"; pf t6 "PK_VALUE=$HF"; pf t7 "skToken=$HA"; pf t8 "a-pk-b $HB"; pf t9 "x.sk:$HC"
printf -- '- name: BOT_KEY\n  value: "%s"\n' "$HA" > "$V/k1"; printf -- '- name: SIGNER\n  value: %s\n' "$HB" > "$V/k2"; printf -- 'name: x\n- name: seed\n  other: 1\n  value: %s\n' "$HC" > "$V/k3"
printf -- '- name: BOT_KEY_SHA256\n  value: %s\n' "$HD" > "$V/k4"; printf -- '- name: SIGNER_PK\n  value: "%s"\n' "$HE" > "$V/k5"
# ---- negatives (no prod- rule at all): the anchored public formats, and lines with no key-like word
pf c1 "sha256: $HA"; pf c2 "\"digest\": \"$HA\""; pf c3 "commit $HA"; pf c4 "txid=$HA"; pf c5 "image@sha256:$HA"; pf c6 "checksum: $HA"; pf c7 "sha512: $HA"; pf c8 "\"integrity\": \"$HA\""
pf c9 "image: valkey/valkey:9.2.1-alpine@sha256:$HB"; pf c10 "valkey/valkey@sha256:$HC"; pf c11 "FROM valkey/valkey@sha256:$HD"; pf c12 "corpus/prod-new/relay-no-default-secrets/grade.sh: $HA"; pf c13 "relay/seed-data.sh: $HB"; pf c12b "  corpus/prod-new/relay-no-default-secrets/spec.json: $HC"
pf c14 "public_key: $HC"; pf c15 "PUBLIC_KEY=0x$HD"; pf c16 "pubkey = \"$HE\""; pf c30 "{\"public_key\": \"$HF\"}"; pf c17 "resolved https://r.example.invalid/x/-/x-1.0.tgz#sha256=$HA"
pf c18 "SKIP=$HA"; pf c19 "ASPK=$HB"; pf c20 "task: $HC"; pf c21 "disk = $HD"; pf c22 "spkcs: $HE"; pf c23 "risk=$HF"
pf c24 "key=${HC}a"; pf c25 "key=a${HD}"; pf c26 "key=$(printf 'g%.0s' $(seq 64))"; pf c27 "wallet: ${HE:0:63}"
pf c28 "x = $HA"; pf c29 "$HA"; for f in c28 c29; do clean_f $f "p424 precision: a hex with no key-like word (rc 0) ($f)"; done
# the measured whole-line rows of this repo (public digests the rule would otherwise flag): taken from the repo's own files
pf g1 "valkey.digest = sha256:$HA"; pf g1b "valkey.digest.linux/arm64 = sha256:$HB"; pf g2 "m_index()    { sub redis/image.lock 's/^valkey.digest = .*/valkey.digest = sha256:$HC/'; }"; pf g3 "$HD  cassandra/bootstrap/seed.sh"
sed -n '/oracle-db-appdev-monitoring.*digest `sha256:[0-9a-f]\{64\}`/{p;q;}' "$ROOT/prod-new/modules/db-oracle/oracle/README.md" > "$V/g4"
grep -m1 'artifact-secret-scan.sh:16.*gl_sha=[0-9a-f]\{64\}' "$ROOT/_shared/hooks/tests/heldout-commands.tsv" > "$V/g5"; grep -m1 'artifact-secret-scan.sh:16.*gl_sha=[0-9a-f]\{64\}' "$ROOT/_shared/hooks/tests/heldout-results.tsv" > "$V/g5b"
for f in g4 g5 g5b; do if [[ -s "$V/$f" ]]; then _r=0; else _r=1; fi; check "p424: the repo row for $f exists (its exemption has a witness)" "$_r"; done
# whole line means whole line: the same shapes with a key after or before them on the line are flagged
pf w1 "valkey.digest = sha256:$HA # key=$HB"; pf w2 "$HC  cassandra/bootstrap/seed.sh $HD"; pf w3 "a/b: $HA seed $HB"; pf w4 "x/valkey@sha256:$HC key=$HD"; pf w5 "public_key: $HE # signer=$HF"; pf w6 "signer_public_key: $HA"; pf w7 "public_key: $HB, \"signer\": \"$HC\""; pf w8 "{\"public_key\": \"$HD\", \"signer\": \"$HE\"}"
# ---- review round 6: (2) sk/pk tokens in every spelling and position; (3) free-name manifest/image shapes; (4) the multi-line YAML form
pf s1 "Sk: $HA"; pf s2 "user_Sk=$HB"; pf s3 "sk1=$HC"; pf s4 "SK2=$HD"; pf s5 "$HE Sk"; pf s6 "$HF # user_Sk1"; pf s7 "userPk: 0x$HA"; pf s8 "skHex=$HB"; pf s9 "${HC}zSK"; pf s10 "$HD pk2"
pf s11 "myPk2=$HE"; pf s12 "user.Sk.x=$HF"; pf s13 "SkHEX=$HA"; pf s14 "$HB mySk"
printf -- '- name: Sk\n  value: %s\n' "$HA" > "$V/sk1"; printf -- '- name: user_Sk\n  value: "%s"\n' "$HB" > "$V/sk2"; printf -- '- name: sk1\n  value: %s\n' "$HC" > "$V/sk3"; printf -- '- name: SK2\n  value: %s\n' "$HD" > "$V/sk4"; printf -- '- name: mySk\n  value: %s\n' "$HE" > "$V/sk5"; printf -- '- name: skHex\n  value: %s\n' "$HF" > "$V/sk6"
# skhex=<hex> is NOT covered, on purpose: sk/pk count only as a whole token (a lowercase letter after `sk` makes it part of a longer word, like task, disk, risk)
pf u1 "skhex=$HA"; pf u2 "Skip=$HB"; pf u3 "SKU=$HC"; pf u4 "desk=$HD"; pf u5 "mask: $HE"
printf -- '- name: task\n  value: %s\n' "$HF" > "$V/u6"; printf -- '- name: skhex\n  value: %s\n' "$HA" > "$V/u7"
pf m1 "deployer/relayer: $HA"; pf m2 "wallet/seed: 0x$HB"; pf m3 "seed@sha256:$HC"; pf m4 "image: private-wallet@sha256:$HD"; pf m5 "image: valkey/valkey@sha256:$HE"; pf m6 "- image: valkey/valkey:9@sha256:$HF # key"
printf -- 'key: |\n  %s\n' "$HA" > "$V/q1"; printf -- 'private_key: >-\n    %s\n' "$HB" > "$V/q2"; printf -- '  - Sk: |\n      0x%s\n' "$HC" > "$V/q3"; printf -- 'seed:\n  "%s"\n' "$HD" > "$V/q4"; printf -- '"signer_key": >\n  - %s # note\n' "$HE" > "$V/q5"; printf -- 'wallet: |+\n  %s' "$HF" > "$V/q6"
printf -- 'title: |\n  %s\n' "$HA" > "$V/r1"; printf -- 'services:\n  valkey:\n    image: valkey/valkey:9.2.1-alpine@sha256:%s\n' "$HB" > "$V/r2"; printf -- 'key: |\n  not a hex\n  %s\n' "$HC" > "$V/r3"; printf -- 'key: |\n  %s\n' "${HD:0:63}" > "$V/r4"
# ---- p671: three false positives measured over --all history (commits a57f32da, 96bab6c4b, 9bc9b5991), each exempt by a path+whole-line row; the same hex under a key name, or in another file, is still flagged
HG="$(hexe 64)"; HH="$(hexe 64)"; HI="$(hexe 64)"; HJ="$(hexe 64)"; HK="$(hexe 64)"; HL="$(hexe 64)"
PX="$T/p671fx"; PRD="$PX/benchmarks/eval/prereg"; CID="$PX/scripts/tests/ci-tools-selftest.sh"; mkdir -p "$PRD" "$PX/scripts/tests" "$PX/elsewhere"
printf '  corpus/prod-architect/arch-24-uniform-keys-no-cache/grade.sh: %s\n  corpus/prod-incident/inc-19-key-silently-truncated-to-colu/spec.json: %s\n' "$HG" "$HH" > "$PRD/pr1.yaml"
printf '  corpus/prod-architect/arch-24-uniform-keys-no-cache/grade.sh: %s\n' "$HG" > "$PX/elsewhere/pr2.yaml"
printf 'PRIVATE_KEY=%s\n' "$HI" > "$PRD/pr3.yaml"
printf 'private_key: %s\n' "$HJ" > "$PRD/pr4.yaml"
printf -- '-----BEGIN PRIVATE KEY----- %s\n' "$HK" > "$PRD/pr5.yaml"
printf '  corpus/prod-architect/arch-24-uniform-keys-no-cache/grade.sh: %s # signer\n' "$HL" > "$PRD/pr6.yaml"
printf '  signer: %s\n' "$HG" > "$PRD/pr7.yaml"
printf '  - corpus/prod-architect/arch-24-key/grade.sh: %s\n' "$HH" > "$PRD/pr8.yaml"
python3 -I - "$HA" "$HB" "$HC" "$CID" "$PX/elsewhere/ci2.sh" "$PX/scripts/tests/ci3.sh" "$PX/row1.tsv" "$PX/row2.tsv" <<'PY'
import sys
ha, hb, hc, ci1, ci2, ci3, t1, t2 = sys.argv[1:9]
ci = '      key_without_lock) sed -i.bak \'/MUT:key_without_lock/s/sha_of "\\$lock"/echo %s/\' "$mutant" ;;'
open(ci1, "w").write(ci % ha + "\n")
open(ci2, "w").write(ci % ha + "\n")
open(ci3, "w").write(ci % hb + " # key\n")
line = 'allow\t-\task\tcommand name not literal (${ARTIFACT_SCAN_FETCH_GITLEAKS:-})\tscripts/artifact-secret-scan.sh:16\tif [[ -z "$GL" && "${ARTIFACT_SCAN_FETCH_GITLEAKS:-}" == 1 ]]; then\\n  fd="$(mktemp -d)"; gl_sha=' + hc + '\\n  if bash "$here/fetch-pinned.sh" "https://github.com/gitleaks/gitleaks/releases/download/v8.21.2/gitleaks_8.21.2_linux_x64.tar.gz" "$gl_sha" "$fd/gl.tgz" >&2 \\\\n     && tar -xzf "$fd/gl.tgz" -C "$fd" gitleaks; then GL="$fd/gitleaks"; fi\\nfi'
open(t1, "w").write(line + "\n")
open(t2, "w").write(line + " # seed\n")
PY
# path-scoped rows cannot be seen through artifact-secret-scan.sh (it stages files flat), so these fixtures are scanned by gitleaks directly, paths kept (the CI scan reads history with real paths)
pgscan() { rm -f "$T/pg.json"; "$GL" detect --no-git --no-banner --config "$1" --source "$PX" --report-format json --report-path "$T/pg.json" >/dev/null 2>&1
  python3 -I -c 'import json,os,sys
for x in (json.load(open(sys.argv[1])) if os.path.exists(sys.argv[1]) else []): print(x["File"].split("/p671fx/", 1)[-1], x["RuleID"])' "$T/pg.json" > "$T/pg.txt"; }
pghit() { grep -qx "$1 $2" "$T/pg.txt"; }
pganyprod() { grep -q "^$1 prod-" "$T/pg.txt"; }
pgscan "$ROOT/.gitleaks.toml"
run "$V"   # ONE scan reports every fixture above
for f in a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13 a14 a15 a16 a17 a18 a19 a20 b1 b2 b3 b4 b5 b6 b7 b8 b9 d1 d2 d3 e1 e2 e3 e4 e5 e6 e7 e8 e9 e10 e11 e12 t1 t2 t3 t4 t5 t6 t7 t8 t9; do hit $f $LN; check "p424: a 64-hex on a line with a key-like word ($f) is flagged by the line rule" $?; done
for k in $(seq 1 18); do hit n$k $LN; check "p424: key-like name ending in a descriptor, case n$k, is flagged (no silent miss)" $?; done
for f in k1 k2 k3 k4 k5; do hit $f $K8; check "p424: a k8s env entry named like a key holding a 64-hex value ($f) is flagged by the k8s rule, whatever the name ends in" $?; done
for f in c1 c2 c3 c4 c5 c6 c7 c8 c9 c12 c12b c14 c15 c16 c17 c18 c19 c20 c21 c22 c23 c30; do ! anyprod $f; check "p424 precision: an anchored public format or a line with no key-like word ($f) is not flagged by a prod- rule" $?; done
for f in c24 c25 c26 c27; do ! anyprod $f; check "p424 precision: a 65-hex run, a 64-char non-hex run or a 63-hex value ($f) is not a 64-hex key (no prod- rule)" $?; done
for f in g1 g1b g2 g3 g4 g5 g5b; do ! anyprod $f; check "p424 precision: the measured whole-line row $f is exempt (no prod- rule)" $?; done
for f in w1 w2 w3 w4 w5 w6 w7 w8; do hit $f $LN; check "p424: an exempt shape that is not the whole line ($f) is still flagged" $?; done
for f in c10 c11 c13 m1 m2 m3 m4 m5 m6 s1 s2 s3 s4 s5 s6 s7 s8 s9 s10 s11 s12 s13 s14; do hit $f $LN; check "p424: ($f) a free-name manifest/image shape, a flat or constant hex, or an sk/pk token (every spelling) is flagged by the line rule" $?; done
for f in benchmarks/eval/prereg/pr1.yaml scripts/tests/ci-tools-selftest.sh row1.tsv; do ! pganyprod $f; check "p671 precision: the digest manifest line in a prereg yaml, the ci-tools mutation line and the hook-corpus row ($f) are not flagged by any prod- rule" $?; done
for r in $LN prod-hex-key-line-last; do for f in elsewhere/pr2.yaml benchmarks/eval/prereg/pr{3,4,5,6,7,8}.yaml elsewhere/ci2.sh scripts/tests/ci3.sh row2.tsv; do pghit $f $r; check "p671: ($f) the digest shape in another file, a real key in a prereg yaml under PRIVATE_KEY= / private_key: / a PEM header / signer:, a trailing key word, or an exempt line with any extra text is still flagged by $r" $?; done; done
for f in sk1 sk2 sk3 sk4 sk5 sk6; do hit $f $K8; check "p424: a k8s env entry named Sk / user_Sk / sk1 / SK2 / mySk / skHex ($f) is flagged by the k8s rule" $?; done
for f in q1 q2 q3 q4 q5 q6; do hit $f $BK; check "p424: a key-like name whose value starts on the next line (YAML block form, $f) is flagged by the block rule" $?; done
for f in u1 u2 u3 u4 u5 u6 u7 r1 r2 r3 r4; do ! anyprod $f; check "p424 precision: skhex/Skip/SKU/desk/mask/task, a non-key YAML name, a valkey: mapping, a non-hex or 63-hex next line ($f) is not flagged by any prod- rule" $?; done
# ---- mutations: each rule removed turns ITS positives RED; each exemption inert turns its negatives RED
for r in $LN $K8 $BK; do drop_rule $r "$T/no-$r.toml"; check "mutation helper drops $r" $?; done
for f in a3 a7 e1 e2 e3 e4 b1 b3 n1 n7 t1 t5; do SECRET_RULES_CONFIG="$T/no-$LN.toml" run "$V/$f"; ! nr $LN; check "MUTATION line rule removed: $f goes undetected by it" $?; done
for f in k1 k2 k3 k4 k5; do SECRET_RULES_CONFIG="$T/no-$K8.toml" run "$V/$f"; ! nr $K8; check "MUTATION k8s rule removed: $f goes undetected by it" $?; done
for f in q1 q2 q3 q4 q5 q6; do SECRET_RULES_CONFIG="$T/no-$BK.toml" run "$V/$f"; ! nr $BK; check "MUTATION block rule removed: $f goes undetected by it" $?; done
for f in sk1 sk2 sk3 sk4 sk5 sk6; do SECRET_RULES_CONFIG="$T/no-$K8.toml" run "$V/$f"; ! nr $K8; check "MUTATION k8s rule removed: $f goes undetected by it" $?; done
# (2) each sk/pk CONDITION is load-bearing: a spelling the condition admits goes undetected once the condition is gone (every copy of the text, line rule and k8s rule alike)
mutcfg skCa "(?-i:Sk|Pk)" "(?-i:NEVERSk)"; check "mutation helper: the Sk/Pk spellings dropped" $?
for f in s1 s2 s5 s6 s7 s14; do SECRET_RULES_CONFIG="$T/cfg-skCa.toml" run "$V/$f"; ! nr $LN; check "MUTATION Sk/Pk spellings dropped: $f goes undetected by the line rule" $?; done
for f in sk1 sk2; do SECRET_RULES_CONFIG="$T/cfg-skCa.toml" run "$V/$f"; ! nr $K8; check "MUTATION Sk/Pk spellings dropped: $f goes undetected by the k8s rule" $?; done
mutcfg skDig "(?-i:[^A-Za-z\\n])" "(?-i:[^A-Za-z0-9\\n])"; check "mutation helper: a digit after sk/pk no longer admitted" $?
for f in s3 s4 s10; do SECRET_RULES_CONFIG="$T/cfg-skDig.toml" run "$V/$f"; ! nr $LN; check "MUTATION digit after sk/pk dropped: $f goes undetected by the line rule" $?; done
mutcfg skK8Dig "[_.0-9-]" "[_.-]"; check "mutation helper: a digit after sk/pk dropped from the k8s/block name forms" $?
for f in sk3 sk4; do SECRET_RULES_CONFIG="$T/cfg-skK8Dig.toml" run "$V/$f"; ! nr $K8; check "MUTATION digit after sk/pk dropped (k8s): $f goes undetected" $?; done
mutcfg skCml "(?-i:[A-Z][a-z])" "(?-i:NEVERcamel)"; check "mutation helper: the camel boundary after sk/pk dropped" $?
SECRET_RULES_CONFIG="$T/cfg-skCml.toml" run "$V/s8"; ! nr $LN; check "MUTATION camel boundary after sk dropped: skHex=<hex> (s8) goes undetected" $?
SECRET_RULES_CONFIG="$T/cfg-skCml.toml" run "$V/sk6"; ! nr $K8; check "MUTATION camel boundary after sk dropped: name skHex (sk6) goes undetected by the k8s rule" $?
mutcfg skPre "^[^\\n]*?(?-i:[a-z0-9])(?:" "^[^\\n]*?(?-i:NEVER)(?:"; check "mutation helper: the camelCase start of sk/pk dropped" $?
SECRET_RULES_CONFIG="$T/cfg-skPre.toml" run "$V/s11"; ! nr $LN; check "MUTATION camelCase start dropped: myPk2=<hex> (s11) goes undetected" $?
mutcfg skPost1 "(?-i:[g-z])|" "(?-i:NEVER)|"; check "mutation helper: the letter-then-SK start after a hex dropped" $?
SECRET_RULES_CONFIG="$T/cfg-skPost1.toml" run "$V/s9"; ! nr $LN; check "MUTATION letter-then-SK start dropped: <hex>zSK (s9) goes undetected" $?
mutcfg skPost2 "[^\\n]*?(?-i:[a-z0-9]))" "[^\\n]*?(?-i:NEVER))"; check "mutation helper: the camelCase start of a token after a hex dropped" $?
SECRET_RULES_CONFIG="$T/cfg-skPost2.toml" run "$V/s14"; ! nr $LN; check "MUTATION camelCase start after a hex dropped: <hex> mySk (s14) goes undetected" $?
# (4) the block rule's two conditions: the `|`/`>` indicator and the 0x prefix on the next line
mutcfg bkInd "(?:[|>][0-9+-]*)?[ \\t]*(?:#" "[ \\t]*(?:#"; check "mutation helper: the block indicator dropped" $?
for f in q1 q2 q3 q5 q6; do SECRET_RULES_CONFIG="$T/cfg-bkInd.toml" run "$V/$f"; ! nr $BK; check "MUTATION block indicator dropped: $f goes undetected" $?; done
mutcfg bkHx "[\\\"']?(?:0x)?([0-9a-f]{64})(?:[^0-9a-f\\n]|\$)'''" "[\\\"']?([0-9a-f]{64})(?:[^0-9a-f\\n]|\$)'''"; check "mutation helper: the 0x prefix dropped from the block rule" $?
SECRET_RULES_CONFIG="$T/cfg-bkHx.toml" run "$V/q3"; ! nr $BK; check "MUTATION 0x prefix dropped (block): q3 goes undetected" $?
# each key-like word is load-bearing: removed from the list, a line that has ONLY that word is missed
for w in seed signer wallet key mnemonic deployer operator; do mutcfg "w$w" "|$w|" "|NEVER$w|"; check "mutation helper: word $w dropped" $?; done
mutcfg wrelayer "|relayer)" "|NEVERrelayer)"; check "mutation helper: word relayer dropped" $?
mutcfg wprivate "(?:private|priv|" "(?:NEVERprivate|NEVERpriv|"; check "mutation helper: word private dropped" $?
SECRET_RULES_CONFIG="$T/cfg-wseed.toml" run "$V/e3"; ! nr $LN; check "MUTATION word seed dropped: seed: string = <hex> (e3) goes undetected" $?
SECRET_RULES_CONFIG="$T/cfg-wsigner.toml" run "$V/e1"; ! nr $LN; check "MUTATION word signer dropped: signer = b\"<hex>\" (e1) goes undetected" $?
SECRET_RULES_CONFIG="$T/cfg-wwallet.toml" run "$V/b7"; ! nr $LN; check "MUTATION word wallet dropped: wallet <hex> (b7) goes undetected" $?
SECRET_RULES_CONFIG="$T/cfg-wkey.toml" run "$V/e4"; ! nr $LN; check "MUTATION word key dropped: BOT_KEY (e4) goes undetected" $?
SECRET_RULES_CONFIG="$T/cfg-wmnemonic.toml" run "$V/a15"; ! nr $LN; check "MUTATION word mnemonic dropped: MNEMONIC_HEX (a15) goes undetected" $?
SECRET_RULES_CONFIG="$T/cfg-wdeployer.toml" run "$V/a9"; ! nr $LN; check "MUTATION word deployer dropped: deployer = <hex> (a9) goes undetected" $?
SECRET_RULES_CONFIG="$T/cfg-woperator.toml" run "$V/a19"; nr $LN; check "control: operator dropped but key= on the line still flags a19" $?
pf o1 "operator: $HA"; pf o2 "relayer: $HB"; pf o3 "private: $HC"
SECRET_RULES_CONFIG="$T/cfg-woperator.toml" run "$V/o1"; ! nr $LN; check "MUTATION word operator dropped: operator: <hex> goes undetected" $?
SECRET_RULES_CONFIG="$T/cfg-wrelayer.toml" run "$V/o2"; ! nr $LN; check "MUTATION word relayer dropped: relayer: <hex> goes undetected" $?
SECRET_RULES_CONFIG="$T/cfg-wprivate.toml" run "$V/o3"; ! nr $LN; check "MUTATION word private dropped: private: <hex> goes undetected" $?
# the sk/pk token alternative is load-bearing
mutcfg skpk "(?-i:SK|PK|sk|pk)" "(?-i:NEVERSK)"; check "mutation helper: the sk/pk whole-token form dropped" $?
for f in t1 t2 t5 t6 t7; do SECRET_RULES_CONFIG="$T/cfg-skpk.toml" run "$V/$f"; ! nr $LN; check "MUTATION sk/pk whole-token form dropped: $f goes undetected" $?; done
mutcfg skcamel "(?-i:Sk|Pk)" "(?-i:NEVERSk)"; check "mutation helper: the camelCase Sk/Pk form dropped" $?
SECRET_RULES_CONFIG="$T/cfg-skcamel.toml" run "$V/t3"; ! nr $LN; check "MUTATION camelCase Sk dropped: mySk=<hex> (t3) goes undetected" $?
# the hex-before-word arm and the word-before-hex arm
mutcfg arm2 "(?:[^0-9a-f\\n][^\\n]*?)?(?:private|" "(?:NEVERARM[^\\n]*?)?(?:private|"; check "mutation helper: the hex-before-word arm dropped" $?
SECRET_RULES_CONFIG="$T/cfg-arm2.toml" run "$V/b3"; ! nr $LN; check "MUTATION hex-before-word arm dropped: b3 (<hex> # the signer) goes undetected" $?
# the hex bound: a 65-hex run must stay unflagged; with the bound removed it is flagged
mutcfg bound "|relayer)[^\\n]*?[^0-9a-f\\n](?:0x)?([0-9a-f]{64})(?:[^0-9a-f\\n]|\$)" "|relayer)[^\\n]*?[^0-9a-f\\n](?:0x)?([0-9a-f]{64})"; check "mutation helper: the hex bound dropped" $?
SECRET_RULES_CONFIG="$T/cfg-bound.toml" run "$V/c24"; nr $LN; check "MUTATION hex bound dropped: a 65-hex run (c24) is flagged" $?
# (1) the entropy gate is OFF and the three rules capture the 64-hex run itself (the first, the last, or two characters of a middle run): a constant run before or after the real key must not hide it
pf lowent "key=$(printf '0%.0s' $(seq 64))"; pf lowb "key: $(printf '0%.0s' $(seq 64)) $HC"; pf lowc "wallet: $(printf '1%.0s' $(seq 64))"
for f in lowent lowb lowc; do run "$V/$f"; nr $LN; check "p424: a flat 64-hex of digits ($f), alone or BEFORE a real key, is flagged by the line rule" $?; done
mutcfg ent "entropy = 0
keywords = [\"priv\"" "entropy = 3.0
keywords = [\"priv\""; check "mutation helper: the entropy gate restored" $?
for f in lowent lowb; do SECRET_RULES_CONFIG="$T/cfg-ent.toml" run "$V/$f"; ! nr $LN; check "MUTATION entropy gate restored: $f (a flat 64-hex before/instead of the key) goes undetected" $?; done
# each exemption inert turns its row RED
mutcfg ex1 "'''^\\s*corpus/prod-new/relay" "'''^NEVERcorpus/prod-new/relay"; check "mutation helper: manifest row inert" $?
for f in c12 c12b; do SECRET_RULES_CONFIG="$T/cfg-ex1.toml" run "$V/$f"; nr $LN; check "MUTATION manifest row inert: $f (the corpus relay-no-default-secrets row) is flagged" $?; done
mutcfg ex2 "'''^\\s*image:\\s*valkey/valkey" "'''^NEVERimage:\\s*valkey/valkey"; check "mutation helper: image row inert" $?
SECRET_RULES_CONFIG="$T/cfg-ex2.toml" run "$V/c9"; nr $LN; check "MUTATION image row inert: c9 (image: valkey/valkey:<tag>@sha256:<hex>) is flagged" $?
mutcfg ex3 "(?:public_key|pubkey)" "(?:NEVERa|NEVERb)"; check "mutation helper: public-key exemption inert" $?
for f in c14 c15 c16 c30; do SECRET_RULES_CONFIG="$T/cfg-ex3.toml" run "$V/$f"; nr $LN; check "MUTATION public-key exemption inert: $f is flagged" $?; done
mutcfg g1 "'''(?m)^valkey" "'''(?m)^NEVERvalkey"; check "mutation helper: group 1 inert" $?
for f in g1 g1b; do SECRET_RULES_CONFIG="$T/cfg-g1.toml" run "$V/$f"; nr $LN; check "MUTATION group 1 inert: $f is flagged" $?; done
mutcfg g2 "'''(?m)^m_index" "'''(?m)^NEVERm_index"; check "mutation helper: group 2 inert" $?
SECRET_RULES_CONFIG="$T/cfg-g2.toml" run "$V/g2"; nr $LN; check "MUTATION group 2 inert: g2 is flagged" $?
mutcfg g3 "'''(?m)^[0-9a-f]{64}  cassandra" "'''(?m)^NEVER[0-9a-f]{64}  cassandra"; check "mutation helper: group 3 inert" $?
SECRET_RULES_CONFIG="$T/cfg-g3.toml" run "$V/g3"; nr $LN; check "MUTATION group 3 inert: g3 is flagged" $?
mutcfg g4 "'''(?m)^\\|\\ Exporter" "'''(?m)^NEVER\\|\\ Exporter"; check "mutation helper: group 4 inert" $?
SECRET_RULES_CONFIG="$T/cfg-g4.toml" run "$V/g4"; nr $LN; check "MUTATION group 4 inert: the oracle README row is flagged" $?
mutcfg g5 "'''(?m)^allow" "'''(?m)^NEVERallow"; check "mutation helper: group 5 inert" $?
for f in g5 g5b; do SECRET_RULES_CONFIG="$T/cfg-g5.toml" run "$V/$f"; nr $LN; check "MUTATION group 5 inert: the hook-corpus row $f is flagged" $?; done
# ---- review round 7: (1) the line rule judged the WHOLE LINE, so gitleaks' global allowlist (`false`, `true`, a run of one letter) hid a key; (2) CRLF line breaks; (3) YAML block headers
# three rules: (a) prod-hex-key-line = the FIRST 64-hex run on a key-word line, captured; (b) prod-hex-key-line-last = the LAST; (c) prod-hex-key-multi = key word + 3 or more runs, the capture is two characters of a middle run
LS=prod-hex-key-line-last; MU=prod-hex-key-multi
DA="$(printf 'a%.0s' $(seq 64))"; DF="$(printf 'f%.0s' $(seq 64))"
pf rv1 "{\"testnet\": false, \"seed\": \"$HA\"}"; pf rv2 "dry_run=false signer=$HA"; pf rv3 "true seed=$HA"
pf x1 "key=$DA $HA"; pf x2 "key=$HA $DA"; pf x3 "key $DA $HA $DF"; pf x4 "$DA key $HA $DF"; pf x5 "$DA $HA key $DF"; pf x6 "$DA $HA $DF signer"
pf x7 "seed: $DA false $DF false $HA false $DF"; pf x8 "\$$DA \$$DF key \$$HA"; pf x9 "$DA $HA SK=$DF"; pf x10 "$DA $HA mySK $DF"
pf x11 "key $DA $DF"; pf x12 "x = $HA $HB $HC"; pf x13 "task $HA $HB $HC"
crlf() { while IFS= read -r l || [[ -n $l ]]; do printf '%s\r\n' "$l"; done < "$V/$1" > "$V/$2"; }
for f in k1 k2 k3 k4 k5 sk1 sk2 sk3 sk4 sk5 sk6 q1 q2 q3 q4 q5 q6; do crlf $f c$f; done
printf 'key: |2-\n  %s\n' "$HA" > "$V/h1"; printf 'key: |-2\n  %s\n' "$HB" > "$V/h2"; printf 'key: !!str |\n  %s\n' "$HC" > "$V/h3"; printf 'key: &anc |-\n  %s\n' "$HD" > "$V/h4"
printf 'key: |\n\n   \n  %s\n' "$HE" > "$V/h5"; printf 'key: !t &a\n\n  %s\n' "$HF" > "$V/h6"; printf 'key: >+2 # c\r\n\r\n  %s\r\n' "$HA" > "$V/h7"
run "$V"
for f in rv1 rv2 rv3; do hit $f $LN && hit $f $LS; check "p424 review: a key on a line holding false/true ($f) is flagged by BOTH the first-run and the last-run rule" $?; done
hit x1 $LS; check "p424: a key AFTER a constant a-f run (x1) is flagged by the last-run rule" $?
hit x2 $LN; check "p424: a key BEFORE a constant a-f run (x2) is flagged by the first-run rule" $?
for f in x3 x4 x5 x6 x7 x9 x10; do hit $f $MU && ! hit $f $LN && ! hit $f $LS; check "p424: a key in the MIDDLE of constant runs ($f) is flagged by the multi rule (the first and last captures are hidden)" $?; done
hit x8 $MU; check "p424: a key behind \$-prefixed constant runs (x8) is flagged by the multi rule" $?
for f in x11 x12 x13; do ! hit $f $MU; check "p424 precision: the multi rule needs a key word AND three runs ($f)" $?; done
for f in x12 x13; do ! anyprod $f; check "p424 precision: three runs with no key word / only a word that merely contains sk ($f) are not flagged" $?; done
# the scanner's `strings` shadow already drops a CR, so the CRLF cases run gitleaks DIRECTLY (gdscan CFG FILE...: one gitleaks run, gdhit FILE RULE reads it)
gdscan() { local c="$1"; shift; rm -rf "$T/gd"; mkdir "$T/gd"; for f in "$@"; do cp "$V/$f" "$T/gd/$f"; done; "$GL" detect --no-git --no-banner --config "$c" --source "$T/gd" --report-format json --report-path "$T/gd.json" >/dev/null 2>&1
  python3 -I -c 'import json,os,sys
for x in json.load(open(sys.argv[1])): print(os.path.basename(x["File"]), x["RuleID"])' "$T/gd.json" > "$T/gd.txt"; }
gdhit() { grep -qx "$1 $2" "$T/gd.txt"; }
gdscan "$ROOT/.gitleaks.toml" ck1 ck2 ck3 ck4 ck5 csk1 csk2 csk3 csk4 csk5 csk6 cq1 cq2 cq3 cq4 cq5 cq6 h7
for f in k1 k2 k3 k4 k5 sk1 sk2 sk3 sk4 sk5 sk6; do gdhit c$f $K8; check "p424 CRLF: the two-line k8s env entry $f with CRLF breaks is flagged by the k8s rule" $?; done
for f in q1 q2 q3 q4 q5 q6; do gdhit c$f $BK; check "p424 CRLF: the YAML block form $f with CRLF breaks is flagged by the block rule" $?; done
for f in h1 h2 h3 h4 h5 h6 h7; do hit $f $BK; check "p424 headers: block header form $f (|2-, |-2, !tag, &anchor, blank lines, tag+anchor, CRLF + blank) is flagged by the block rule" $?; done
# mutations: each new rule and condition turns its positives RED
drop_rule $LS "$T/no-$LS.toml"; check "mutation helper drops $LS" $?
drop_rule $MU "$T/no-$MU.toml"; check "mutation helper drops $MU" $?
mscan "$T/no-$LS.toml" x1; ! hit x1 $LS && ! anyprod x1; check "MUTATION last-run rule removed: a key after a constant run (x1) goes undetected" $?
mscan "$T/no-$MU.toml" x3 x4 x5 x6 x7 x9 x10; _r=0; for f in x3 x4 x5 x6 x7 x9 x10; do anyprod $f && _r=1; done; check "MUTATION multi rule removed: a key in the middle of constant runs (x3..x10) goes undetected" $_r
mutcfg lzy "|relayer)[^\\n]*?[^0-9a-f\\n](?:0x)?([0-9a-f]{64})(?:[^0-9a-f\\n]|\$)" "|relayer)[^\\n]*[^0-9a-f\\n](?:0x)?([0-9a-f]{64})(?:[^0-9a-f\\n]|\$)"; check "mutation helper: the first-run rule made greedy" $?
mscan "$T/cfg-lzy.toml" x2; ! hit x2 $LN && ! anyprod x2; check "MUTATION first-run rule made greedy: a key before a constant run (x2) goes undetected" $?
mutcfg gdy "|relayer)[^\\n]*[^0-9a-f\\n](?:0x)?([0-9a-f]{64})(?:[^0-9a-f\\n]|\$)" "|relayer)[^\\n]*?[^0-9a-f\\n](?:0x)?([0-9a-f]{64})(?:[^0-9a-f\\n]|\$)"; check "mutation helper: the last-run rule made lazy" $?
mscan "$T/cfg-gdy.toml" x1; ! hit x1 $LS && ! anyprod x1; check "MUTATION last-run rule made lazy: a key after a constant run (x1) goes undetected" $?
# the capture group is what keeps `false` / `true` out of the secret: without it in both rules' key-before-hex arm the three review lines go undetected
python3 -I - "$ROOT/.gitleaks.toml" "$T/cfg-nogrp.toml" <<'PYEOF'
import sys
s = open(sys.argv[1]).read()
for old, new in (("|relayer)[^\\n]*?[^0-9a-f\\n](?:0x)?([0-9a-f]{64})", "|relayer)[^\\n]*?[^0-9a-f\\n](?:0x)?[0-9a-f]{64}"), ("|relayer)[^\\n]*[^0-9a-f\\n](?:0x)?([0-9a-f]{64})", "|relayer)[^\\n]*[^0-9a-f\\n](?:0x)?[0-9a-f]{64}")):
    assert s.count(old) == 1, old
    s = s.replace(old, new)
open(sys.argv[2], "w").write(s)
PYEOF
check "mutation helper: the capture group dropped from both key-before-hex arms" $?
mscan "$T/cfg-nogrp.toml" rv1 rv2 rv3; _r=0; for f in rv1 rv2 rv3; do anyprod $f && _r=1; done; check "MUTATION capture group dropped: the three review lines (false/true on the line) go undetected" $_r
mutcfg mbare "[0-9a-f]{63}([0-9a-f][^0-9a-f\\n])" "([0-9a-f]{64})[^0-9a-f\\n]"; check "mutation helper: the multi rule captures the whole run" $?
mscan "$T/cfg-mbare.toml" x7; ! anyprod x7; check "MUTATION multi capture is the bare run: a constant middle run hides the key (x7) (the 2-char capture is what no allowlist regex can match)" $?
# each of the multi rule's four key-word placements, and its token conditions, is load-bearing
for k in 1 2 3 4; do python3 -I - "$ROOT/.gitleaks.toml" "$T/cfg-seq$k.toml" "$k" <<'PYEOF'
import sys, re
s = open(sys.argv[1]).read(); k = int(sys.argv[3])
m = re.search(r"(?m)^(regex = '''\(\?im\))(.*)('''\nentropy = 0\nkeywords = \[[^\n]*\]\n\n\[\[rules\]\]\nid = \"prod-k8s-env-hex-key\")", s)
seqs = m.group(2).split("|^"); assert len(seqs) == 4
seqs = ["^" + x.lstrip("^") for x in seqs]; seqs[k - 1] = "^NEVER"
open(sys.argv[2], "w").write(s[:m.start()] + m.group(1) + "|".join(seqs) + m.group(3) + s[m.end():])
PYEOF
check "mutation helper: multi key-word placement $k removed" $?; done
for k in 1 2 3 4; do mscan "$T/cfg-seq$k.toml" x$((k+2)); ! anyprod x$((k+2)); check "MUTATION multi placement $k removed: x$((k+2)) goes undetected" $?; done
mutcfg kpre "(?:\\b|[^A-Za-z0-9\\n])" "(?:NEVERb)"; check "mutation helper: the sk/pk token prefix of the multi rule dropped" $?
mscan "$T/cfg-kpre.toml" x9; ! anyprod x9; check "MUTATION multi sk/pk token prefix dropped: SK=<hex> after two runs (x9) goes undetected" $?
mutcfg kcml "(?-i:[a-z0-9])(?:(?-i:SK|PK)(?:(?-i:[^A-Za-z\\n])|(?-i:[A-Z][a-z])|\$)" "(?-i:[a-z0-9])(?:(?-i:NEVER)(?:(?-i:[^A-Za-z\\n])|(?-i:[A-Z][a-z])|\$)"; check "mutation helper: the camelCase token of the multi rule dropped" $?
mscan "$T/cfg-kcml.toml" x10; ! anyprod x10; check "MUTATION multi camelCase sk/pk token dropped: mySK after two runs (x10) goes undetected" $?
# (2) CRLF: each line break of the k8s and block rules
mutcfg crK1 "(?:#[^\\n]*)?\\r?\\n(?:[ \\t]*\\r?\\n)*(?:[ \\t]*[^-\\s\\n]" "(?:#[^\\n]*)?\\n(?:[ \\t]*\\r?\\n)*(?:[ \\t]*[^-\\s\\n]"; check "mutation helper: CRLF dropped at the k8s name line" $?
gdscan "$T/cfg-crK1.toml" ck1 ck2 csk1; _r=0; for f in ck1 ck2 csk1; do gdhit $f $K8 && _r=1; done; check "MUTATION CRLF dropped at the k8s name line: the CRLF entries go undetected" $_r
# (the CR before the break of the k8s optional middle line is absorbed by `[^\n]*`, so dropping its `\r?` is an equivalent mutant: no test claims it)
mutcfg crB1 "(?:#[^\\n]*)?\\r?\\n(?:[ \\t]*\\r?\\n)*" "(?:#[^\\n]*)?\\n(?:[ \\t]*\\r?\\n)*"; check "mutation helper: CRLF dropped at the block header" $?
gdscan "$T/cfg-crB1.toml" cq1 cq2 cq3 cq4; _r=0; for f in cq1 cq2 cq3 cq4; do gdhit $f $BK && _r=1; done; check "MUTATION CRLF dropped at the block header: the CRLF block forms go undetected" $_r
mutcfg crB2 "(?:[ \\t]*\\r?\\n)*[ \\t]*(?:-" "(?:[ \\t]*\\n)*[ \\t]*(?:-"; check "mutation helper: CRLF dropped at the blank lines" $?
gdscan "$T/cfg-crB2.toml" h7; ! gdhit h7 $BK; check "MUTATION CRLF dropped at a blank line: the CRLF block with a blank line (h7) goes undetected" $?
mutcfg blk "(?:[ \\t]*\\r?\\n)*[ \\t]*(?:-" "[ \\t]*(?:-"; check "mutation helper: the blank lines before the value dropped" $?
gdscan "$T/cfg-blk.toml" h5 h6 h7; _r=0; for f in h5 h6 h7; do gdhit $f $BK && _r=1; done; check "MUTATION blank lines before the value dropped: h5, h6, h7 go undetected" $_r
# (3) the indicator in both orders, a tag, an anchor
mutcfg hO1 "(?:[|>][0-9+-]*)?" "(?:[|>][+-]?[0-9]*)?"; check "mutation helper: the digit-then-sign indicator order dropped" $?
mscan "$T/cfg-hO1.toml" h1; ! hit h1 $BK; check "MUTATION indicator order digit-then-sign dropped: |2- (h1) goes undetected" $?
mutcfg hO2 "(?:[|>][0-9+-]*)?" "(?:[|>][0-9]*[+-]?)?"; check "mutation helper: the sign-then-digit indicator order dropped" $?
mscan "$T/cfg-hO2.toml" h2; ! hit h2 $BK; check "MUTATION indicator order sign-then-digit dropped: |-2 (h2) goes undetected" $?
mutcfg tg1 "(?:[!&]\\S*[ \\t]*)*" "(?:[&]\\S*[ \\t]*)*"; check "mutation helper: the tag token dropped" $?
mscan "$T/cfg-tg1.toml" h3 h6; _r=0; for f in h3 h6; do hit $f $BK && _r=1; done; check "MUTATION tag token dropped: !!str and !t &a (h3, h6) go undetected" $_r
mutcfg tg2 "(?:[!&]\\S*[ \\t]*)*" "(?:[!]\\S*[ \\t]*)*"; check "mutation helper: the anchor token dropped" $?
mscan "$T/cfg-tg2.toml" h4 h6; _r=0; for f in h4 h6; do hit $f $BK && _r=1; done; check "MUTATION anchor token dropped: &anc and !t &a (h4, h6) go undetected" $_r
# p671 mutations: each new exemption widened (key anchor / path scope / end anchor dropped) must let a real key through; each made inert must flag its row
mutcfg pxA "'''^\\s*corpus/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)+:\\s+" "'''^[^\\n]*:\\s+"; check "mutation helper: prereg key anchor dropped" $?
pgscan "$T/cfg-pxA.toml"; for f in pr4.yaml pr7.yaml; do ! pghit benchmarks/eval/prereg/$f $LN; check "MUTATION prereg key anchor dropped: $f (a real key in a prereg yaml) goes undetected" $?; done
mutcfg pxB "paths = ['''(?:^|/)benchmarks/eval/prereg/[^/]+\\.yaml\$''']" "paths = ['''.*''']"; check "mutation helper: prereg path scope dropped" $?
pgscan "$T/cfg-pxB.toml"; ! pghit elsewhere/pr2.yaml $LN; check "MUTATION prereg path scope dropped: the digest shape in another file (pr2.yaml) goes undetected" $?
mutcfg pxC "'''^\\s*corpus/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)+:" "'''^NEVER\\s*corpus/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)+:"; check "mutation helper: prereg row inert" $?
pgscan "$T/cfg-pxC.toml";  pghit benchmarks/eval/prereg/pr1.yaml $LN; check "MUTATION prereg row inert: the prereg digest manifest is flagged" $?
mutcfg pxD "(?:^|/)scripts/tests/ci-tools-selftest" ".*"; check "mutation helper: ci-tools path scope dropped" $?
pgscan "$T/cfg-pxD.toml"; ! pghit elsewhere/ci2.sh $LN; check "MUTATION ci-tools path scope dropped: the same line in another file (ci2.sh) goes undetected" $?
mutcfg pxE "\\;\\;\$'''," "\\;\\;''','"; check "mutation helper: ci-tools end anchor dropped" $?
pgscan "$T/cfg-pxE.toml"; ! pghit scripts/tests/ci3.sh $LN; check "MUTATION ci-tools end anchor dropped: the line with a trailing key word (ci3.sh) goes undetected" $?
mutcfg pxF "'''(?m)^allow\\t\\-\\task" "'''(?m)^NEVERallow\\t\\-\\task"; check "mutation helper: hook-corpus ask row inert" $?
pgscan "$T/cfg-pxF.toml";  pghit row1.tsv $LN; check "MUTATION hook-corpus ask row inert: row1.tsv is flagged" $?
mutcfg pxG "fi\$''',
]

[[rules.allowlists]]
description = \"group 3:" "fi''',
]

[[rules.allowlists]]
description = \"group 3:"; check "mutation helper: hook-corpus end anchor dropped" $?
pgscan "$T/cfg-pxG.toml"; ! pghit row2.tsv $LN; check "MUTATION hook-corpus end anchor dropped: the row with trailing text (row2.tsv) goes undetected" $?
# ---- results.tsv rows (master CI, run 51322077962): a suite NAMED *secret-scan* next to its output digest in the 14-column v3 line is a digest listing, not a key.
# The artifact scan stages files under neutral names, so the exemption is by LINE SHAPE only (whole line, one 64-hex run in the 6th column, the others cannot hold one).
# Built at run time (no literal): the digest and the keys come from hexe.
RTD="$(hexe 64)"; RTK="$(hexe 64)"; RTT="$(hexe 40)"
rtrow() { printf 'v3\t%s\t%s\t0\t7\t%s\t2026-12-23T11:35:35Z\t1798000000\t%s+clean\t51322077962\t12\tok 12 cases\tf5da539d4224\tb2c3868568ea1175\n' "$1" "$2" "$3" "$RTT"; }
rtrow "selftest:artifact-secret-scan-recall6-selftest.sh" "bash scripts/tests/artifact-secret-scan-recall6-selftest.sh" "$RTD" > "$V/rt1.tsv"
{ rtrow "selftest:artifact-secret-scan-archive-selftest.sh" "bash x.sh" "$RTD"; rtrow "selftest:plain-selftest.sh" "bash y.sh" "$RTD"; } > "$V/rt2.tsv"
{ rtrow "selftest:artifact-secret-scan-recall6-selftest.sh" "bash x.sh" "$RTD"; printf 'signer_seed=%s\n' "$RTK"; } > "$V/rt3.tsv"
rtrow "selftest:artifact-secret-scan-recall6-selftest.sh" "bash x.sh seed=$RTK" "$RTD" > "$V/rt4.tsv"
{ rtrow "selftest:artifact-secret-scan-recall6-selftest.sh" "bash x.sh" "$RTD" | tr -d '\n'; printf '\ttrailing key %s\n' "$RTK"; } > "$V/rt5.tsv"
{ rtrow "selftest:artifact-secret-scan-recall6-selftest.sh" "bash x.sh" "$RTD"; printf 'wallet: %s\n' "$RTK"; } > "$V/rt6.tsv"
rm -rf "$T/rtm"; mkdir "$T/rtm"; cp "$V"/rt1.tsv "$V"/rt2.tsv "$T/rtm/"; run "$T/rtm"; rc_is 0; check "results.tsv: the v3 row of a *secret-scan* suite with its output digest is clean (two files, both rules)" $?
for f in rt3 rt4 rt5 rt6; do rm -rf "$T/rtm"; mkdir "$T/rtm"; cp "$V/$f.tsv" "$T/rtm/"; run "$T/rtm"; rc_is 1 && err_has "rule=prod-hex-key-line"; check "results.tsv: a real key elsewhere ($f: another line, in the command column, trailing, a wallet line) is still flagged" $?; done
mutcfg rtA "'''(?m)^v3\\t" "'''[\\s\\S]*|(?m)^v3\\t"; check "mutation helper: the results.tsv row exemption widened to the whole file" $?
for f in rt3 rt4 rt5 rt6; do mscan "$T/cfg-rtA.toml" "$f.tsv"; ! nr $LN; check "MUTATION results.tsv exemption widened to the whole file: $f (a real key in the same file) goes undetected" $?; done
mutcfg rtB "'''(?m)^v3\\t" "'''(?m)^NEVERv3\\t"; check "mutation helper: the results.tsv row exemption inert" $?
mscan "$T/cfg-rtB.toml" rt1.tsv; nr $LN; check "MUTATION results.tsv exemption inert: the *secret-scan* row is flagged again" $?
# ---- evidence record (master CI, run 51527475656): a gate entry of .prod/evidence/<sha>.json whose name or command holds secret/key/signing carries the output_sha256 digest on the same line.
# Whole-line shape only; the digest and the keys are built at run time (no literal).
EVD="$(hexe 64)"; EVK="$(hexe 64)"
evrow() { printf '    { "gate": "%s", "command": "%s", "verdict": "PASS", "source": "attested", "results_line": 12, "evidence": "%s", "attested_from": { "results_file": ".evidence/results.tsv", "line": 12, "duration_ms": 1234, "output_sha256": "%s", "recorded_utc": "2026-12-24T06:34:32Z" } }%s\n' "$1" "$2" "$3" "$4" "$5"; }
evhead() { printf '{\n  "commit": "0eab23e5",\n  "gates": [\n'; }
{ evhead; evrow "secret-scan" "bash scripts/secret-scan.sh" "ok" "$EVD" ","; evrow "tcb-integrity" "bash install.sh --verify" "signing keys ok" "$EVD" ""; printf '  ]\n}\n'; } > "$V/ev1.json"
{ evhead; evrow "secret-scan" "bash scripts/secret-scan.sh" "ok" "$EVD" ""; printf '  ],\n  "signer_seed": "%s"\n}\n' "$EVK"; } > "$V/ev2.json"
{ evhead; evrow "secret-scan" "bash x.sh seed=$EVK" "ok" "$EVD" ""; printf '  ]\n}\n'; } > "$V/ev3.json"
{ evhead; evrow "secret-scan" "bash x.sh" "key $EVK" "$EVD" ""; printf '  ]\n}\n'; } > "$V/ev4.json"
{ evhead; evrow "secret-scan" "bash x.sh" "ok" "$EVK" "" | sed 's/output_sha256/private_key/'; printf '  ]\n}\n'; } > "$V/ev5.json"
{ evhead; evrow "secret-scan" "bash x.sh" "ok" "$EVD" "" | tr -d '\n'; printf ' wallet %s\n  ]\n}\n' "$EVK"; } > "$V/ev6.json"
rm -rf "$T/evm"; mkdir "$T/evm"; cp "$V/ev1.json" "$T/evm/"; run "$T/evm"; rc_is 0; check "evidence record: the gate entries with their output_sha256 digest are clean (both rules)" $?
for f in ev2 ev3 ev4 ev5 ev6; do rm -rf "$T/evm"; mkdir "$T/evm"; cp "$V/$f.json" "$T/evm/"; run "$T/evm"; rc_is 1 && err_has "rule=prod-hex-key-line"; check "evidence record: a real key elsewhere ($f: another field, in the command, in the evidence, under another field name, trailing) is still flagged" $?; done
mutcfg evA "'''(?m)^    \\{ \"gate\"" "'''[\\s\\S]*|(?m)^    \\{ \"gate\""; check "mutation helper: the evidence-record exemption widened to the whole file" $?
for f in ev2 ev3 ev4 ev5 ev6; do mscan "$T/cfg-evA.toml" "$f.json"; ! nr $LN; check "MUTATION evidence-record exemption widened to the whole file: $f (a real key in the same file) goes undetected" $?; done
mutcfg evB "'''(?m)^    \\{ \"gate\"" "'''(?m)^NEVER    \\{ \"gate\""; check "mutation helper: the evidence-record exemption inert" $?
mscan "$T/cfg-evB.toml" ev1.json; nr $LN; check "MUTATION evidence-record exemption inert: the gate entries are flagged again" $?
echo "artifact-secret-scan-recall4-selftest: $n ok, $fail failed"
[[ $fail == 0 ]]
