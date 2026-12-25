#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# secret-rules-selftest.sh -- the custom gitleaks rules (.gitleaks.toml, vended byte-identical to the
# template) must flag a credential in a URL query string and a 64-hex private key assigned to a key-like
# name, and must NOT flag sha256 digests, git object ids, pinned action SHAs or a public key.
# EVERY secret-shaped value is generated here at run time from /dev/urandom: no such literal is committed,
# so the repo's own scan stays clean. Each rule is also mutated in-test (rule removed -> its shape goes
# undetected; name guard removed -> the digest case is flagged), which is what proves the cases are live.
# gitleaks absent: SKIP locally (the selftest shards do not install it); REQUIRE_GITLEAKS=1 turns that
# into a FAIL, and the `fast` job of pr.yaml, which has the pinned binary, sets it.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$here/../.."
CFG="${SECRET_RULES_CONFIG:-$ROOT/.gitleaks.toml}"
TPL="$ROOT/prod-new/template/.gitleaks.toml"
GL="${GITLEAKS:-$(command -v gitleaks || true)}"
[[ -z "$GL" && -x "$(go env GOPATH 2>/dev/null)/bin/gitleaks" ]] && GL="$(go env GOPATH)/bin/gitleaks"
if [[ -z "$GL" ]]; then
  if [[ "${REQUIRE_GITLEAKS:-}" == 1 ]]; then echo "FAIL: gitleaks not found and REQUIRE_GITLEAKS=1" >&2; exit 1; fi
  echo "SKIP: gitleaks not installed (REQUIRE_GITLEAKS=1 makes this a failure)"; exit 0
fi
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
n=0; fail=0
rc_is() { [[ "$(cat "$T/rc")" == "$1" ]]; }
ids_has() { [[ " $ids" == *" $1 "* ]]; }
check() { n=$((n+1)); if [[ "$2" != 0 ]]; then echo "FAIL: $1" >&2; fail=$((fail+1)); fi; }

# 2N hex chars: a random permutation of all 16 hex digits, repeated. Fresh each call, but its Shannon entropy is always ~4.0 bits, above every rule's floor
# (a pure random draw of 40 hex fell under gentle floors ~5% of the time and 64 hex ~0.02%: the p689 flake of master e9afe411).
hex()  { python3 -I -c 'import random,sys; r=random.SystemRandom(); a=list("0123456789abcdef"); r.shuffle(a); n=2*int(sys.argv[1]); sys.stdout.write((("".join(a))*(n//16+1))[:n])' "$1"; }
b64()  { python3 -I -c 'import base64,os,sys; sys.stdout.write(base64.urlsafe_b64encode(os.urandom(30)).decode().rstrip("="))'; }

# scan CONFIG DIR -> prints the RuleIDs reported, rc 0 always
scan() { "$GL" detect --no-git --no-banner --redact --config "$1" --source "$2" --report-format json --report-path "$T/r.json" --exit-code 1 >/dev/null 2>&1
         echo $? > "$T/rc"; grep -o '"RuleID": *"[^"]*"' "$T/r.json" 2>/dev/null | sed 's/.*: *"//; s/"$//' | sort -u | tr '\n' ' '; }
fixture() { local d; d="$(mktemp -d "$T/f.XXXXXX")"; printf '%s\n' "$2" > "$d/$1"; echo "$d"; }
expect_hit() { # name file line rule [config]
  local d ids rc; d="$(fixture "$2" "$3")"; ids="$(scan "${5:-$CFG}" "$d")"; rc="$(cat "$T/rc")"
  [[ "$rc" == 1 && " $ids" == *" $4 "* ]]; check "$1 -> $4 (rc=1)" $?
}
expect_clean() { # name file line [config]
  local d ids rc; d="$(fixture "$2" "$3")"; ids="$(scan "${4:-$CFG}" "$d")"; rc="$(cat "$T/rc")"
  [[ "$rc" == 0 ]]; check "$1 is not flagged (rc=0, got: ${ids:-none})" $?
}

expect_no_rule() { # name file line rule
  local d ids; d="$(fixture "$2" "$3")"; ids="$(scan "$CFG" "$d")"
  [[ " $ids" != *" $4 "* ]]; check "$1 is not flagged by $4 (got: ${ids:-none})" $?
}

K="$(hex 32)"; V="$(b64)"; D="$(hex 32)"; G="$(hex 20)"
# ---- detected
expect_hit url-api_key   app.env  "API=https://rpc.example.invalid/v2/path?api_key=$V"       prod-url-query-credential
expect_hit url-token     app.yaml "endpoint: \"https://host.example.invalid/ws?foo=1&token=$V\"" prod-url-query-credential
expect_hit url-sig       app.env  "U=https://h.example.invalid/x?sig=$V"                     prod-url-query-credential
expect_hit url-signature app.env  "U=https://h.example.invalid/x?a=1&signature=$V"           prod-url-query-credential
expect_hit url-rpc-path  app.env  "RPC=https://eth-mainnet.g.alchemy.com/v2/$V"              prod-url-rpc-path-key
expect_hit hex-signer-pk app.env  "SIGNER_PK=$K"                                             prod-hex-private-key
expect_hit hex-bare-pk   app.env  "PK=$K"                                                    prod-hex-private-key
expect_hit url-key       app.env  "RPC_URL=https://x.example.invalid/?key=$V"                prod-url-query-credential
expect_hit hex-0x        app.env  "PRIVATE_KEY=0x$K"                                         prod-hex-private-key
expect_hit hex-bare      app.env  "DEPLOYER_PRIVATE_KEY=\"$K\""                              prod-hex-private-key
expect_hit hex-signing   cfg.yaml "signing_key: $K"                                          prod-hex-private-key
expect_hit hex-pk-dot    cfg.json "{\"deployer.pk\": \"0x$K\"}"                              prod-hex-private-key
expect_hit hex-go-const  k.go     "const walletKey = \"0x$K\""                               prod-hex-private-key
# the descriptor allowlist is anchored to the name directly before the value and is match-scoped: a descriptor word elsewhere on the line hides nothing
expect_hit hex-json-address k.json "{\"address\":\"0x$G\",\"privateKey\":\"$K\"}"          prod-hex-private-key
expect_hit hex-json-id      k.json "{\"id\":1,\"hash\":\"x\",\"PRIVATE_KEY\":\"0x$K\"}"      prod-hex-private-key
expect_hit hex-comment-addr app.env "PRIVATE_KEY=$K # address: 0x$G"                                prod-hex-private-key
# ---- NOT flagged: digests, git ids, our pinned action SHAs, public key, placeholders
expect_clean img-digest   Dockerfile "FROM golang:1.22@sha256:$D"
expect_clean sha256-line  lock.txt   "sha256: $D"
expect_clean integrity    lock.json  "\"integrity\": \"$D\""
expect_clean git-sha-40   w.yaml     "      - uses: actions/checkout@$G # v4"
# key-NAMED digests: gitleaks' own generic-api-key may still speak; the custom rule must not
expect_no_rule keyname-sha256 n.txt  "private_key_sha256: $D" prod-hex-private-key
expect_no_rule keyname-digest n.txt  "signing_key_digest: $D" prod-hex-private-key
expect_clean commit-64    n.txt      "commit: $D"
expect_clean pubkey       app.env    "PUBLIC_KEY=0x$D"
expect_clean bare-64hex   n.txt      "tx 0x$D mined"
expect_clean rpc-no-key   app.env    "RPC=https://eth-mainnet.g.alchemy.com/v2/"
expect_clean url-page     app.env    "U=https://host.example.invalid/list?page=2&limit=100"
expect_clean url-placeholder app.env "U=https://host.example.invalid/x?token=<YOUR_TOKEN_HERE_REPLACE_ME>"
expect_clean url-lowentropy  app.env "U=https://host.example.invalid/x?api_key=aaaaaaaaaaaaaaaaaaaaaaaaaaaa"
# p424: a pure 32-hex value under a credential name is flagged WHATEVER its entropy (rule prod-url-query-credential-hex; the entropy floor of rule 1 missed ~14% of random ones)
LO="$(python3 -I -c 'import random,sys; r=random.SystemRandom(); a=r.sample("0123456789abcdef",6); sys.stdout.write("".join(r.choice(a) for _ in range(32)))')"
for pn in access_token token apikey api_key; do
  expect_hit "url-hex32-lowent-$pn" app.env "U=https://api.example.invalid/v1/items?$pn=$LO" prod-url-query-credential-hex
done
expect_hit url-hex32-beside-param app.yaml "endpoint: \"https://h.example.invalid/ws?foo=1&token=$LO&x=2\"" prod-url-query-credential-hex
# ...and the neighbours stay clean: a short hex, a version/cache-bust hash on a static asset, a placeholder, a page number
expect_clean url-hex31-lowent app.env "U=https://api.example.invalid/v1/items?token=${LO:0:31}"
expect_clean url-asset-v-hash app.env "U=https://cdn.example.invalid/static/app.js?v=$LO"
expect_hit url-asset-key-hash app.env "U=https://cdn.example.invalid/static/app.css?key=${LO}${LO:0:8}" prod-url-query-credential-hex
expect_clean url-token-placeholder-b app.env "U=https://api.example.invalid/v1/items?token=<TOKEN>&page=2"

# ---- the config the template vends is the same bytes, and the template itself scans clean under it
cmp -s "$CFG" "$TPL"; check "prod-new/template/.gitleaks.toml is byte-identical to the root config" $?
ids="$(scan "$TPL" "$ROOT/prod-new/template")"; rc_is 0; check "template tree scans clean under its own config (got: ${ids:-none})" $?

# ---- in-test mutations: a case that cannot go red is not a case
drop_rule() { python3 -I - "$CFG" "$1" "$2" <<'PY'
import re,sys
s=open(sys.argv[1]).read(); rid=sys.argv[2]
# remove the [[rules]] table whose id is rid (and its allowlist subtable)
parts=re.split(r'(?m)^(?=\[\[rules\]\]$)',s)
out=[p for p in parts if not re.search(r'(?m)^id = "%s"$'%re.escape(rid),p)]
assert len(out)==len(parts)-1,"rule not found"
open(sys.argv[2+1],'w').write("".join(out))
PY
}
drop_rule prod-url-query-credential "$T/no-url.toml"; check "mutation helper drops the url rule" $?
drop_rule prod-hex-private-key "$T/no-hex.toml";      check "mutation helper drops the hex rule" $?
d="$(fixture app.env "RPC_URL=https://x.example.invalid/?sig=$V")"; ids="$(scan "$T/no-url.toml" "$d")"
_mf=$fail
rc_is 0; check "MUTATION url rule removed: the URL-key fixture goes undetected" $?
[[ $fail == "$_mf" ]] && echo "MUTATION-RED: url-rule-removed"
CFG="$T/no-hex.toml" drop_rule prod-hex-key-line "$T/no-hex2.toml"; check "mutation helper drops the hex-key-line rule too" $?
CFG="$T/no-hex2.toml" drop_rule prod-hex-key-line-last "$T/no-hex3.toml"; check "mutation helper drops the hex-key-line-last rule too" $?
d="$(fixture app.env "SIGNER_PK=$K")"; ids="$(scan "$T/no-hex3.toml" "$d")"
_mf=$fail
rc_is 0; check "MUTATION hex rule removed: the hex-key fixture goes undetected" $?
[[ $fail == "$_mf" ]] && echo "MUTATION-RED: hex-rule-removed"
drop_rule prod-url-rpc-path-key "$T/no-path.toml"; check "mutation helper drops the rpc-path rule" $?
d="$(fixture app.env "RPC=https://eth-mainnet.g.alchemy.com/v2/$V")"; ids="$(scan "$T/no-path.toml" "$d")"
_mf=$fail
rc_is 0; check "MUTATION rpc-path rule removed: the RPC-path-key fixture goes undetected" $?
[[ $fail == "$_mf" ]] && echo "MUTATION-RED: rpc-path-rule-removed"
# widen the hex rule to ANY 64 hex (drop the name requirement and the allowlist): a digest must now be flagged
python3 -I - "$CFG" "$T/wide.toml" <<'PY'
import re,sys
s=open(sys.argv[1]).read()
s=re.sub(r"(?m)^(id = \"prod-hex-private-key\"\n(?:.*\n)*?)regex = .*$", lambda m: m.group(1)+"regex = '''([0-9a-f]{40,64})'''", s, count=1)
s=re.sub(r'(?s)\[\[rules\.allowlists\]\]\ndescription = "digests are not keys.*?(?=# 3\. )','',s,count=1)   # the descriptor allowlist is a guard too
s=re.sub(r'(?m)^keywords = \["priv".*\n','',s)   # the keyword prefilter is a name guard too
open(sys.argv[2],'w').write(s)
PY
d="$(fixture lock.txt "tx 0x$D mined")"; ids="$(scan "$T/wide.toml" "$d")"
_mf=$fail
rc_is 1 && ids_has prod-hex-private-key; check "MUTATION hex rule widened to any 64-hex: the digest case goes RED" $?
[[ $fail == "$_mf" ]] && echo "MUTATION-RED: hex-rule-widened-64"
d="$(fixture w.yaml "      - uses: actions/checkout@$G # v4")"; ids="$(scan "$T/wide.toml" "$d")"
_mf=$fail
rc_is 1 && ids_has prod-hex-private-key; check "MUTATION hex rule widened to 40-64 hex: a pinned action git SHA goes RED" $?
[[ $fail == "$_mf" ]] && echo "MUTATION-RED: hex-rule-widened-40-64"
# the allowlist is load-bearing too: without it a key-NAMED digest is flagged
python3 -I - "$CFG" "$T/noallow.toml" <<'PY'
import re,sys
s=open(sys.argv[1]).read()
s,k=re.subn(r'(?s)\[\[rules\.allowlists\]\]\ndescription = "digests are not keys.*?(?=# 3\. )','',s,count=1)
assert k==1
open(sys.argv[2],'w').write(s)
PY
d="$(fixture n.txt "private_key_sha256: $D")"; ids="$(scan "$T/noallow.toml" "$d")"
_mf=$fail
rc_is 1 && ids_has prod-hex-private-key; check "MUTATION digest allowlist removed: a key-named sha256 line goes RED" $?
[[ $fail == "$_mf" ]] && echo "MUTATION-RED: digest-allowlist-removed"

# the line-scoped descriptor allowlist (the pre-review one) restored: the JSON private key beside an address goes undetected
python3 -I - "$CFG" "$T/lineallow.toml" <<'PY'
import re,sys
s=open(sys.argv[1]).read()
s=re.sub(r'(?s)\[\[rules\.allowlists\]\]\ndescription = "digests are not keys.*?(?=# 3\. )',lambda m:'[rules.allowlist]\nregexTarget = "line"\nregexes = [\'\'\'(?i)(?:hash|fingerprint|thumbprint|keyid|[_.-]id|address|addr)["\']?\\s*[:=]\'\'\']\n\n',s,count=1)
open(sys.argv[2],'w').write(s)
PY
d="$(fixture k.json "{\"address\":\"0x$G\",\"privateKey\":\"$K\"}")"; ids="$(scan "$T/lineallow.toml" "$d")"
! ids_has prod-hex-private-key; check "MUTATION line-scoped descriptor allowlist restored: the JSON private key beside an address goes undetected" $?

# p424: the hex variant is load-bearing: without it the low-entropy 32-hex values go undetected (rule 1's entropy floor drops them)
drop_rule prod-url-query-credential-hex "$T/no-urlhex.toml"; check "mutation helper drops the url hex rule" $?
for pn in access_token token apikey api_key; do
  d="$(fixture app.env "U=https://api.example.invalid/v1/items?$pn=$LO")"; ids="$(scan "$T/no-urlhex.toml" "$d")"
  rc_is 0; check "MUTATION url hex rule removed: a low-entropy 32-hex ?$pn= goes undetected" $?
done

# p689: the prereg manifest exemption of the DEFAULT generic-api-key rule (`  corpus/<path>: <64 hex>` in benchmarks/eval/prereg/*.yaml, whole line). Scanned with the
# fixture as the scan root and `--source .`, so the path the rule's `paths` sees is the repo-relative `benchmarks/eval/prereg/x.yaml` a repo scan reports.
PH="$(hex 32)"
pr_scan() { # config dir -> prints RuleIDs; rc in $T/rc
  ( cd "$2" && "$GL" detect --no-git --no-banner --redact --config "$1" --source . --report-format json --report-path "$T/r.json" --exit-code 1 >/dev/null 2>&1; echo $? > "$T/rc" )
  grep -o '"RuleID": *"[^"]*"' "$T/r.json" 2>/dev/null | sed 's/.*: *"//; s/"$//' | sort -u | tr '\n' ' '; }
pr_fixture() { # relpath line -> dir
  local d; d="$(mktemp -d "$T/p.XXXXXX")"; mkdir -p "$d/$(dirname "$1")"; printf '%s\n' "$2" > "$d/$1"; echo "$d"; }
PRE=benchmarks/eval/prereg/x.yaml
d="$(pr_fixture $PRE "  corpus/prod-implement/t/hidden/test_keyed.py: $PH")"; ids="$(pr_scan "$CFG" "$d")"
rc_is 0; check "p689 the prereg line (real test_keyed.py name, 64 hex) is not flagged (rc=0, got: ${ids:-none})" $?
d="$(pr_fixture $PRE "  api_key: $PH")"; ids="$(pr_scan "$CFG" "$d")"
rc_is 1 && [[ -n "$ids" ]]; check "p689 the same hex under api_key: in the same yaml is STILL flagged (rc=1, got: ${ids:-none})" $?
d="$(pr_fixture benchmarks/eval/other/x.yaml "  corpus/prod-implement/t/hidden/test_keyed.py: $PH")"; ids="$(pr_scan "$CFG" "$d")"
rc_is 1 && [[ -n "$ids" ]]; check "p689 the same line outside benchmarks/eval/prereg/*.yaml is still flagged (rc=1, got: ${ids:-none})" $?
d="$(pr_fixture $PRE " corpus/prod-implement/t/hidden/test_keyed.py: $PH")"; ids="$(pr_scan "$CFG" "$d")"
rc_is 1 && ids_has generic-api-key; check "p689 a one-space-indented digest line (not the exact shape) is flagged by generic-api-key (got: ${ids:-none})" $?
d="$(pr_fixture $PRE "  corpus/prod-implement/t/hidden/test_keyed.py: ${PH}0")"; ids="$(pr_scan "$CFG" "$d")"
rc_is 1 && ids_has generic-api-key; check "p689 a 65-hex value is flagged by generic-api-key (got: ${ids:-none})" $?
# the template's copy is the same file, so the exemption is proven for both
cmp -s "$CFG" "$TPL" || [[ "$CFG" != "$ROOT/.gitleaks.toml" ]]; check "p689 root and template .gitleaks.toml are identical" $?
# MUTATION: the line anchors dropped (the exemption widened to any line containing the shape): the one-space line goes undetected
python3 -I - "$CFG" "$T/wide.toml" <<'PY'
import re,sys
s=open(sys.argv[1]).read()
t,k=re.subn(r"(?m)^regexes = \['''\^\\n\?\[ \]\{2\}(corpus/.*?)\$'''\]$", lambda m:"regexes = ['''"+m.group(1)+"''']", s)
assert k==1,"anchored prereg regex not found"
open(sys.argv[2],'w').write(t)
PY
check "p689 mutation helper drops the line anchors" $?
d="$(pr_fixture $PRE " corpus/prod-implement/t/hidden/test_keyed.py: $PH")"; ids="$(pr_scan "$T/wide.toml" "$d")"
_mf=$fail
rc_is 0; check "MUTATION p689 line anchors dropped: the one-space digest line goes undetected" $?
[[ $fail == "$_mf" ]] && echo "MUTATION-RED: prereg-allowlist-widened"
# MUTATION: the allowlist removed altogether: the prereg line is flagged again (the exemption is what keeps it clean)
python3 -I - "$CFG" "$T/noallow.toml" <<'PY'
import re,sys
s=open(sys.argv[1]).read()
t,k=re.subn(r'(?s)\[\[rules\]\]\nid = "generic-api-key"\n.*?(?=\n# 1\. )','',s,count=1)
assert k==1,"generic-api-key override not found"
open(sys.argv[2],'w').write(t)
PY
check "p689 mutation helper drops the prereg allowlist" $?
d="$(pr_fixture $PRE "  corpus/prod-implement/t/hidden/test_keyed.py: $PH")"; ids="$(pr_scan "$T/noallow.toml" "$d")"
_mf=$fail
rc_is 1 && ids_has generic-api-key; check "MUTATION p689 allowlist removed: the prereg line is flagged by generic-api-key" $?
[[ $fail == "$_mf" ]] && echo "MUTATION-RED: prereg-allowlist-removed"

echo "secret-rules-selftest: $n ok, $fail failed"
[[ $fail == 0 ]]
