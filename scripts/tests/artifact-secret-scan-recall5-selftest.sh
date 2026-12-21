#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan-recall5-selftest.sh -- p424 (security front), review round 8, split from recall4 to keep that suite under 40 s. (1) prod-hex-key-block captures ONLY the 64-hex run, so gitleaks' unanchored `true|false|null` allowlist cannot
# hide `true_key:` / `signer_false:` / a `# testnet: false` comment; (2) prod-k8s-env-hex-key has the block rule's YAML grammar (comment after the name, tag, anchor, `|`/`>` indicator in either digit/sign order, blank lines);
# (3) the ACCEPTED RESIDUAL: a run of one repeated letter a-f is dropped by the letters-only allowlist (pinned so a change is visible). Every value is built at run time; every condition has a mutation that must go RED.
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
DA="$(printf 'a%.0s' $(seq 64))"; DF="$(printf 'f%.0s' $(seq 64))"
K8=prod-k8s-env-hex-key; BK=prod-hex-key-block
hit() { grep -qE "/$1:[0-9]+ rule=$2 " "$T/err"; }
anyprod() { grep -qE "/$1:[0-9]+ rule=prod-" "$T/err"; }
mscan() { local c="$1"; shift; rm -rf "$T/m"; mkdir "$T/m"; for f in "$@"; do cp "$V/$f" "$T/m/$f"; done; SECRET_RULES_CONFIG="$c" run "$T/m"; }
mutcfg() { python3 -I - "$ROOT/.gitleaks.toml" "$T/cfg-$1.toml" "$2" "$3" <<'PY'
import sys
s = open(sys.argv[1]).read(); old, new = sys.argv[3], sys.argv[4]
assert s.count(old) >= 1, "anchor not found: " + old[:40]
open(sys.argv[2], "w").write(s.replace(old, new))
PY
}
gdscan() { local c="$1"; shift; rm -rf "$T/gd"; mkdir "$T/gd"; for f in "$@"; do cp "$V/$f" "$T/gd/$f"; done; "$GL" detect --no-git --no-banner --config "$c" --source "$T/gd" --report-format json --report-path "$T/gd.json" >/dev/null 2>&1
  python3 -I -c 'import json,os,sys
for x in json.load(open(sys.argv[1])): print(os.path.basename(x["File"]), x["RuleID"])' "$T/gd.json" > "$T/gd.txt"; }
gdhit() { grep -qx "$1 $2" "$T/gd.txt"; }
# ---- review round 8: (1) the block rule captures ONLY the run (gitleaks' unanchored `true|false|null` allowlist hid `true_key:` / `signer_false:` / `# testnet: false`); (2) the k8s rule has the block rule's YAML grammar; (3) accepted residual
printf 'true_key: |\n  %s\n' "$HA" > "$V/bt1"; printf 'signer_false:\n  %s\n' "$HB" > "$V/bt2"; printf 'key: | # testnet: false\n  %s\n' "$HC" > "$V/bt3"
printf -- '- name: BOT_KEY # note\n  value: %s\n' "$HA" > "$V/m1"; printf -- '- name: BOT_KEY\n  value: !!str "%s"\n' "$HB" > "$V/m2"; printf -- '- name: BOT_KEY\n  value: &anc %s\n' "$HC" > "$V/m3"
printf -- '- name: BOT_KEY\n  value: |\n    %s\n' "$HD" > "$V/m4"; printf -- '- name: BOT_KEY\n  value: >-\n    %s\n' "$HE" > "$V/m5"; printf -- '- name: BOT_KEY\n  value: |2-\n    %s\n' "$HF" > "$V/m6"
printf -- '- name: BOT_KEY\n  value: |-2\n    %s\n' "$HA" > "$V/m7"; printf -- '- name: BOT_KEY\n\n  value: %s\n' "$HB" > "$V/m8"; printf -- '- name: BOT_KEY\n  value: | # c\n\n    %s\n' "$HC" > "$V/m9"
# the accepted residual: ONE repeated letter a-f for the whole run is dropped by the global letters-only allowlist (it cannot be a random key)
printf 'key: |\n  %s\n' "$DA" > "$V/r1"; printf 'key=%s\n' "$DF" > "$V/r2"
run "$V"
for f in bt1 bt2 bt3; do hit $f $BK; check "p424 round 8: $f (true_key / signer_false / a trailing false comment) is flagged by the block rule" $?; done
for f in m1 m2 m3 m4 m5 m6 m7 m8 m9; do hit $f $K8; check "p424 round 8: the k8s env entry $f (comment, tag, anchor, block indicator, blank lines) is flagged by the k8s rule" $?; done
for f in r1 r2; do ! anyprod $f; check "p424 ACCEPTED RESIDUAL: a 64-char run of ONE repeated letter ($f) is dropped by the allowlist; changing this must be a decision" $?; done
mutcfg bkGrp "(?:0x)?([0-9a-f]{64})(?:[^0-9a-f\\n]|\$)'''
secretGroup = 1
" "(?:0x)?[0-9a-f]{64}(?:[^0-9a-f\\n]|\$)'''
"; check "mutation helper: the block rule captures the whole match" $?
mscan "$T/cfg-bkGrp.toml" bt1 bt2 bt3; _r=0; for f in bt1 bt2 bt3; do hit $f $BK && _r=1; done; check "MUTATION block group dropped: true_key, signer_false and a false comment (bt1-3) go undetected" $_r
mutcfg kCm "[ \\t]*(?:#[^\\n]*)?\\r?\\n(?:[ \\t]*\\r?\\n)*(?:[ \\t]*[^-\\s\\n]" "[ \\t]*\\r?\\n(?:[ \\t]*\\r?\\n)*(?:[ \\t]*[^-\\s\\n]"; check "mutation helper: the comment after the k8s name dropped" $?
mscan "$T/cfg-kCm.toml" m1; ! hit m1 $K8; check "MUTATION comment after the k8s name dropped: m1 goes undetected" $?
mutcfg kBn "(?:[ \\t]*\\r?\\n)*(?:[ \\t]*[^-\\s\\n]" "(?:[ \\t]*[^-\\s\\n]"; check "mutation helper: blank lines after the k8s name dropped" $?
gdscan "$T/cfg-kBn.toml" m8; ! gdhit m8 $K8; check "MUTATION blank lines after the k8s name dropped: m8 goes undetected" $?
mutcfg kTg "value:[ \\t]*(?:[!&]\\S*[ \\t]*)*" "value:[ \\t]*(?:[&]\\S*[ \\t]*)*"; check "mutation helper: the k8s tag token dropped" $?
mscan "$T/cfg-kTg.toml" m2; ! hit m2 $K8; check "MUTATION tag dropped (k8s): !!str (m2) goes undetected" $?
mutcfg kAn "value:[ \\t]*(?:[!&]\\S*[ \\t]*)*" "value:[ \\t]*(?:[!]\\S*[ \\t]*)*"; check "mutation helper: the k8s anchor token dropped" $?
mscan "$T/cfg-kAn.toml" m3; ! hit m3 $K8; check "MUTATION anchor dropped (k8s): &anc (m3) goes undetected" $?
mutcfg kIn "(?:(?:[|>][0-9+-]*)?[ \\t]*" "(?:[ \\t]*"; check "mutation helper: the k8s block indicator dropped" $?
mscan "$T/cfg-kIn.toml" m4 m5 m6 m7; _r=0; for f in m4 m5 m6 m7; do hit $f $K8 && _r=1; done; check "MUTATION block indicator dropped (k8s): | >- |2- |-2 (m4-m7) go undetected" $_r
mutcfg kGt "(?:(?:[|>][0-9+-]*)?" "(?:(?:[|][0-9+-]*)?"; check "mutation helper: the k8s > indicator dropped" $?
mscan "$T/cfg-kGt.toml" m5; ! hit m5 $K8; check "MUTATION > dropped (k8s): >- (m5) goes undetected" $?
mutcfg kSg "(?:(?:[|>][0-9+-]*)?" "(?:(?:[|>][0-9+]*)?"; check "mutation helper: the - sign of the k8s indicator dropped" $?
mscan "$T/cfg-kSg.toml" m5; ! hit m5 $K8; check "MUTATION - sign dropped (k8s): >- (m5) goes undetected" $?
mutcfg kO1 "(?:(?:[|>][0-9+-]*)?" "(?:(?:[|>][+-]?[0-9]*)?"; check "mutation helper: the k8s digit-then-sign order dropped" $?
mscan "$T/cfg-kO1.toml" m6; ! hit m6 $K8; check "MUTATION digit-then-sign dropped (k8s): |2- (m6) goes undetected" $?
mutcfg kO2 "(?:(?:[|>][0-9+-]*)?" "(?:(?:[|>][0-9]*[+-]?)?"; check "mutation helper: the k8s sign-then-digit order dropped" $?
mscan "$T/cfg-kO2.toml" m7; ! hit m7 $K8; check "MUTATION sign-then-digit dropped (k8s): |-2 (m7) goes undetected" $?
mutcfg kBv "\\r?\\n(?:[ \\t]*\\r?\\n)*[ \\t]*)?[\\\"']?(?:0x)?([0-9a-f]{64})\\b" "\\r?\\n[ \\t]*)?[\\\"']?(?:0x)?([0-9a-f]{64})\\b"; check "mutation helper: blank lines after the k8s value dropped" $?
gdscan "$T/cfg-kBv.toml" m9; ! gdhit m9 $K8; check "MUTATION blank lines after value dropped (k8s): m9 goes undetected" $?
# gitleaks pin check (scripts/tests/lib/gitleaks-pin-check.sh, sourced by the shared prelude): a gitleaks that is not the repo pin is exit 2 before any case runs
PC="$T/pincheck"; mkdir "$PC"
printf '#!/bin/sh\necho 8.30.1\n' > "$PC/gl-wrong"; printf '#!/bin/sh\nexit 0\n' > "$PC/gl-silent"; chmod +x "$PC/gl-wrong" "$PC/gl-silent"
GITLEAKS="$PC/gl-wrong" bash "$here/artifact-secret-scan-recall6-selftest.sh" >"$PC/o" 2>"$PC/e"; wrc=$?
[[ $wrc == 2 ]] && grep -qF "wrong gitleaks 8.30.1 at $PC/gl-wrong; this suite needs " "$PC/e" && grep -qF "(see fetch-pinned)" "$PC/e"; check "a stub gitleaks reporting 8.30.1 makes a suite exit 2 with the wrong-gitleaks message" $?
GITLEAKS="$PC/gl-silent" bash "$here/artifact-secret-scan-recall6-selftest.sh" >"$PC/o" 2>"$PC/e"; wrc=$?
[[ $wrc == 2 ]] && grep -qF "cannot determine the gitleaks version" "$PC/e"; check "a gitleaks whose version cannot be determined is refused (exit 2)" $?
pcdrive() { bash -c 'ROOT="$1"; GL="$2"; . "$3"' _ "$ROOT" "$1" "$2" >/dev/null 2>&1; }
pcdrive "$GL" "$here/lib/gitleaks-pin-check.sh"; check "the resolved (pinned) gitleaks passes the check" $?
pcdrive "$PC/gl-wrong" "$here/lib/gitleaks-pin-check.sh"; [[ $? == 2 ]]; check "the check itself exits 2 for the 8.30.1 stub" $?
# shellcheck disable=SC2016 # the pattern is a literal sed regex
sed 's/^if \[\[ "\$_glpin_ver" != "\$_glpin_pin" \]\]; then$/if false; then/' "$here/lib/gitleaks-pin-check.sh" > "$PC/mut-nover.sh"; ! cmp -s "$PC/mut-nover.sh" "$here/lib/gitleaks-pin-check.sh"; check "mutation helper: the version comparison removed from the check" $?
pcdrive "$PC/gl-wrong" "$PC/mut-nover.sh"; [[ $? != 2 ]]; check "MUTATION version comparison removed: the 8.30.1 stub is no longer refused (RED)" $?
for _f in "$here"/artifact-secret-scan*-selftest.sh; do grep -q 'lib/artifact-secret-scan-base.sh' "$_f" || { echo "no prelude: $_f" >&2; false; }; done; check "every artifact-secret-scan*-selftest.sh sources the shared prelude (and so the pin check)" $?
grep -q 'gitleaks-pin-check.sh' "$here/lib/artifact-secret-scan-base.sh"; check "the shared prelude sources the pin check" $?
echo "artifact-secret-scan-recall5-selftest: $n ok, $fail failed"
[[ $fail == 0 ]]
