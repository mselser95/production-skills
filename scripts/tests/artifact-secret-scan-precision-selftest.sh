#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan-precision-selftest.sh -- the third part of artifact-secret-scan-selftest.sh (split so each file stays inside the 60 s budget): section 8 (precision:
# each tightened rule has a must-not-flag decoy, a still-flags control and a mutation) through 8g (8i and 8j are artifact-secret-scan-recall2-selftest.sh). Same helpers (scripts/tests/lib/artifact-secret-scan-*.sh).
# EVERY secret-shaped value is built at run time. gitleaks absent: SKIP locally; REQUIRE_GITLEAKS=1 makes it a FAIL.
# shellcheck source-path=SCRIPTDIR
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$here/../.."
# shellcheck source=lib/artifact-secret-scan-base.sh
. "$here/lib/artifact-secret-scan-base.sh"
# shellcheck source=lib/artifact-secret-scan-recall.sh
. "$here/lib/artifact-secret-scan-recall.sh"
# 8. precision (p374, own synthetic decoys only): each tightened rule has a must-not-flag case, a still-flags control, and a mutation that restores the
# old over-firing (RED = the decoy flags again). Fixtures are built at runtime; values are placeholders, documented samples, digests and ids.
# shellcheck source=lib/artifact-secret-scan-prec.sh
# shellcheck source=lib/artifact-secret-scan-prec.sh
. "$here/lib/artifact-secret-scan-prec.sh"
# 8a. password assignment: code naming a value, a path and placeholder prose are not literals. (A UUID, a 32/40/64-hex digest, a dotted/snake passphrase in
# an env/JSON/YAML value and a value that merely CONTAINS a placeholder word are literals: see 8h.)
pf pw1 'password = config.db_password'; pf pw2 'password: ./secrets/prod-db-9f3a/pw-x7Kq'; pf pw4 'password: "Enter_your_new_pw_here"'
pf pw5 'password = args.dbPassword'; pf pw7 'password: /run/secrets/db_password.txt'
for f in pw1 pw2 pw4 pw5 pw7; do clean_f $f "precision: password decoy $f (attribute reference in code, path, placeholder prose) is not a literal password (rc 0)"; done
pf pwreal "password: $(rnd 20)"; flags_f pwreal prod-password-assignment "control: a random 20-character password is still flagged"
cfgmut pw; check "mutation helper: password allowlists inert" $?
cfg_flags pw pw1 "MUTATION password allowlists inert: the attribute-reference decoy flags again"
cfg_flags pw pw2 "MUTATION password allowlists inert: the path decoy flags again"
cfg_flags pw pw4 "MUTATION password allowlists inert: the placeholder-prose decoy flags again"
cfg_flags pw pw7 "MUTATION password allowlists inert: the secrets-file path decoy flags again"
# 8b. URL query: there is NO asset-URL exemption (p424 round 11): a hex under `key` on a css URL is flagged by the hex rule, whatever its length
pf q1 "https://cdn.example.com/app.css?key=$SHA1"; pf q2 "https://cdn.example.com/app.css?key=$SHA256"
flags_f q1 prod-url-query-credential-hex "p424 round 11: app.css?key=<40-hex> is flagged by the hex rule (no asset exemption)"; flags_f q2 prod-url-query-credential-hex "p424 round 11: app.css?key=<64-hex sha-256> is flagged by the hex rule (no asset exemption)"
pf qreal "https://cdn.example.com/a.js?api_key=$(rnd 32)"; flags_f qreal prod-url-query-credential "control: a random 32-character ?api_key= is still flagged"
# 8c. hosted-RPC path: a placeholder segment is not an issued key
pf r1 'https://eth-mainnet.g.alchemy.com/v2/YOUR_ALCHEMY_API_KEY_HERE_PLEASE'
clean_f r1 "precision: an RPC URL carrying a YOUR_..._KEY_HERE placeholder is not a key (rc 0)"
pf rreal "https://eth-mainnet.g.alchemy.com/v2/$(rnd 32)"; flags_f rreal prod-url-rpc-path-key "control: a random RPC path key is still flagged"
cfgmut r "'''^(?:(?:[A-Z]{2,8}|[a-z]{2,8})[_-])*(?i:your|here|placeholder|replace|insert|example)(?:[_-](?:[A-Z]{2,8}|[a-z]{2,8}))*\$'''" "'''^NEVER\$'''"; check "mutation helper: placeholder allowlist inert" $?
cfg_flags r r1 "MUTATION placeholder allowlist inert: the placeholder RPC URL flags again"
# 8d. hex private key: a hash / id / fingerprint of a key is public, the key itself is not
pf h1 "deploy_pk_hash = $SHA256"; pf h2 "master_key_id = \"0x$SHA256\""
flags_f h1 prod-hex-key-line "p424: <key>_hash = <sha-256> is flagged by the line rule (a digest-named value on a key-like line is how a key is dressed up)"; flags_f h2 prod-hex-key-line "p424: <key>_id = <64-hex> is flagged by the line rule"
pf hreal "deploy_pk = $(rndset 'a-f0-9' 64)"; flags_f hreal prod-hex-private-key "control: deploy_pk = <random 64-hex> is still flagged"
cfgnever h 'sha-?(?:1|256)|digest'; check "mutation helper: key-descriptor allowlist inert" $?
cfg_flags h h1 "MUTATION key-descriptor allowlist inert: the _hash decoy flags again"
cfg_flags h h2 "MUTATION key-descriptor allowlist inert: the _id decoy flags again"
# 8e. AWS: the documented EXAMPLE sample key is not an issued key
pf a1 'amazon secret name: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"'
clean_f a1 "precision: the AWS-documented EXAMPLEKEY sample next to an amazon keyword is not a key (rc 0)"
pf areal "aws_secret_access_key = $(rndset 'A-Za-z0-9/+' 40)"; flags_f areal prod-aws-secret-near-keyword "control: a random aws_secret_access_key is still flagged"
cfgmut a "regexes = ['''(?i)example''']" "regexes = ['''^NEVER\$''']"; check "mutation helper: EXAMPLE allowlist inert" $?
cfg_flags a a1 "MUTATION EXAMPLE allowlist inert: the documented sample flags again"
# 8f. db URL: a password that IS a placeholder is not a credential (a password merely containing the word is: 8h)
pf d1 'postgres://user:your_password@db.example.com/app'; pf d2 'mysql://root:hunter2@mysql:3306/db'
clean_f d1 "precision: a connection-string password that is the placeholder your_password is not a credential (rc 0)"; clean_f d2 "precision: the canonical fake password hunter2 is not a credential (rc 0)"
cfgnever d '://[^:/@]+:(?:password'; check "mutation helper: db placeholder allowlist inert" $?
cfg_flags d d1 "MUTATION db placeholder allowlist inert: your_password flags again"
cfg_flags d d2 "MUTATION db placeholder allowlist inert: hunter2 flags again"
# 8h. p374 review: the precision tightening must not suppress a REAL secret. Each case is a secret built at run time (entropy-checked hex, urandom words) that
# the first tightening let through UNDETECTED by every prod- rule (reproduced before the fix); each is flagged now, and the mutation that restores the
# old allowlist makes it undetected again (RED). An allowlist is anchored to what the value IS, never to a word elsewhere on the line or inside the value.
# 8h-1 (HIGH): a descriptor word elsewhere on the line (address:, a neighbouring JSON field, a trailing comment) does not hide a private key
pf b1 "{\"address\":\"0x$(hexe 40)\",\"privateKey\":\"$H64\"}"; pf b1b "PRIVATE_KEY=$H64 # address: 0x$(hexe 40)"; pf b1c "{\"id\": 7, \"hash\": \"x\", \"deployer.pk\": \"0x$H64b\"}"
for f in b1 b1b b1c; do flags_f $f prod-hex-private-key "review 1+5: a private key beside an address/id/hash descriptor ($f) is still flagged"; done
cfgrev hexline; check "mutation helper: line-scoped descriptor allowlist restored" $?
for f in b1 b1b b1c; do cfg_norule hexline $f prod-hex-private-key "MUTATION line-scoped descriptor allowlist restored on the old rule: the old rule misses $f, the line rule still flags it"; done
# 8h-2: a secret that merely CONTAINS example / placeholder / password is a secret
pf b2a "DB=postgres://app:Xk$(rnd 8)-example-9f@db.internal.corp/app"; pf b2b "DB=postgres://app:$(rnd 6)placeholder$(rnd 6)@db.internal.corp/app"; pf b2c "DB=postgres://app:Xk$(rnd 8)_password_9f@db.internal.corp/app"
pf b2d "password = \"$(rnd 8)example$(rnd 8)\""; pf b2e "DB_PASSWORD=$(rnd 8)Password$(rnd 8)"
for f in b2a b2b b2c; do flags_f $f prod-db-url-password "review 2: a connection-string password containing a placeholder word ($f) is still flagged"; done
for f in b2d b2e; do flags_f $f prod-password-assignment "review 2: a password containing a placeholder word ($f) is still flagged"; done
cfgrev dbstop; cfgrev pwstop; check "mutation helpers: stopwords restored" $?
for f in b2a b2b b2c; do cfg_clean dbstop $f "MUTATION db stopwords restored: the password ($f) goes undetected"; done
for f in b2d b2e; do cfg_clean pwstop $f "MUTATION password stopwords restored: the password ($f) goes undetected"; done
# 8h-3: a UUID, a hex digest, a dotted/snake passphrase in an env/JSON/YAML value and a slash-led token are passwords
pf b3a "PASSWORD=$UUID2"; pf b3b "password: $H40"; pf b3b2 "password: $H64"
pf b3c "passphrase: $PP"; pf b3c2 "PASSWORD=$PP"; pf b3c3 "{\"password\": \"$PQ\"}"; pf b3d "DB_PASSWORD=/$(rnd 9)/$(rnd 9)"
for f in b3a b3b b3b2 b3c b3c2 b3c3 b3d; do flags_f $f prod-password-assignment "review 3: a literal password ($f: UUID, hex, passphrase, slash-led token) is still flagged"; done
cfgrev pwhex; cfgrev pwident; cfgrev pwpath; check "mutation helpers: password exclusions restored" $?
for f in b3a b3b b3b2; do cfg_clean pwhex $f "MUTATION UUID/hex exclusion restored: the password ($f) goes undetected"; done
for f in b3c b3c2 b3c3; do cfg_clean pwident $f "MUTATION identifier exclusion restored: the passphrase ($f) goes undetected"; done
cfg_clean pwpath b3d "MUTATION bare-slash path exclusion restored: the slash-led password goes undetected"
# 8h-4: a hex value under a credential-named query parameter is a credential
for k in api_key token access_token secret sig; do pf "b4-$k" "U=https://cdn.corp.net/x?$k=$H64"; pf "b4-$k-40" "U=https://cdn.corp.net/x?$k=$H40"; done
pf b4two "U=https://cdn.corp.net/a.js?token=$H40&key=$(hexe 40)"
for f in b4-api_key b4-token b4-access_token b4-secret b4-sig b4-api_key-40 b4-token-40 b4-access_token-40 b4-secret-40 b4-sig-40 b4two; do flags_f $f prod-url-query-credential "review 4: a hex value under a credential parameter ($f) is still flagged"; done
cfgrev urlhex; check "mutation helper: URL hex exclusion restored" $?
# p424: the pure-hex variant (prod-url-query-credential-hex) also flags a 32+ hex value; this mutation proves rule 1's exclusion on its own, so that rule is dropped from the mutated config
python3 -I - "$T/cfg-urlhex.toml" <<'PY2'
import re,sys
s=open(sys.argv[1]).read()
parts=re.split(r'(?m)^(?=\[\[rules\]\]$)',s)
out=[x for x in parts if not re.search(r'(?m)^id = "prod-url-query-credential-hex"$',x)]
assert len(out)==len(parts)-1
open(sys.argv[1],'w').write("".join(out))
PY2
check "mutation helper: the hex variant is dropped from the URL hex mutation" $?
for f in b4-token b4-sig b4-secret-40 b4-access_token-40; do cfg_clean urlhex $f "MUTATION URL hex exclusion restored: the credential ($f) goes undetected"; done
cfg_norule urlhex b4-api_key prod-url-query-credential "MUTATION URL hex exclusion restored: the URL rule misses b4-api_key, the line rule (a key-like word and a 64-hex) still flags it"
# 8g. PEM header: a certificate and a PGP public key are public by design (RFC 5280, RFC 4880); a PRIVATE KEY header still fails
printf -- '-----BEGIN CERTIFICATE-----\nMIIBszCCAVmgAwIBAgIUQ0\n-----END CERTIFICATE-----\n' > "$V/cert.pem"
printf -- '-----BEGIN PGP PUBLIC KEY BLOCK-----\nmQENBF\n-----END PGP PUBLIC KEY BLOCK-----\n' > "$V/pub.asc"
printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk\n' > "$V/priv.key"
clean_f cert.pem "precision: a CERTIFICATE block is public and passes (rc 0)"; clean_f pub.asc "precision: a PGP PUBLIC KEY block is public and passes (rc 0)"
run "$V/priv.key"; rc_is 1 && err_has 'rule=pem-block'; check "control: a PRIVATE KEY header still fails (rule=pem-block)" $?
mut pem 's/BEGIN \[A-Z \]\*PRIVATE KEY/BEGIN [A-Z ]*(PRIVATE KEY|CERTIFICATE|PGP)/'; check "mutation pem is a real change" $?
mrun pem "$V/cert.pem"; rc_is 1; check "MUTATION old header pattern: the certificate flags again" $?
mrun pem "$V/pub.asc"; rc_is 1; check "MUTATION old header pattern: the PGP public key flags again" $?


# 8i onward (the p374 review round 2 allowlist bypasses, 8j recall rules): artifact-secret-scan-recall2-selftest.sh (split for the 60 s budget)
# 9 onward (fail-closed inputs, archives, p410 recall rules, whole-scan cap): artifact-secret-scan-slow-selftest.sh and artifact-secret-scan-caps-selftest.sh (split for the 60 s budget)
echo "artifact-secret-scan-precision-selftest: $n ok, $fail failed"
[[ $fail == 0 ]]
