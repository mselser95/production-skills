#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan-recall2-selftest.sh -- the sixth part of artifact-secret-scan-selftest.sh (split so each file stays inside the 60 s budget): sections 8i (p374 review round 2: five more allowlist bypasses) and 8j (p374 recall rules). The earlier precision sections 8-8h are artifact-secret-scan-precision-selftest.sh. Same helpers (scripts/tests/lib/artifact-secret-scan-*.sh).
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
# 8i. p374 review round 2: five more bypasses of the tightened allowlists, each reproduced UNDETECTED by every prod- rule before the fix. Every case is a
# secret built at run time; each is flagged now, and the mutation that restores the old allowlist (an EXTRA allowlist with the old regex) hides it again (RED).
# name<TAB>rule<TAB>regexTarget<TAB>the regex the first tightening shipped (restored by a mutation as an EXTRA allowlist)
cat > "$T/old.tsv" <<'TSV'
pwidval	prod-password-assignment	match	^(?-i:[a-z][a-z0-9_.-]*)\s(?::=|=>|=)\s+(?:[a-z]+(?:_[a-z]+)+|[a-z]+(?:[A-Z][a-z]+)+|[A-Z][a-z]+(?:[A-Z][a-z]+)+)$
urljson	prod-url-query-credential	match	(?i)^https?://[^\s'"`<>?&=]+\.(?:js|mjs|css|map|woff2?|ttf|otf|eot|png|jpe?g|gif|svg|ico|webp|avif|wasm|json)\?key=(?:0x)?(?:[0-9a-f]{32}|[0-9a-f]{40}|[0-9a-f]{64})(?:[^A-Za-z0-9_\-+/%.~])?$
urljson	prod-url-query-credential-hex	match	(?i)^https?://[^\s'"`<>?&=]+\.(?:js|mjs|css|map|woff2?|ttf|otf|eot|png|jpe?g|gif|svg|ico|webp|avif|wasm|json)\?key=(?:0x)?(?:[0-9a-f]{32}|[0-9a-f]{40}|[0-9a-f]{64})(?:[^A-Za-z0-9_\-+/%.~])?$
hexid	prod-hex-private-key	match	(?i)(?:sha-?(?:1|256)|digest|checksum|hash|fingerprint|thumbprint|integrity|commit|oid|keyid|address|addr|(?:^|[_.-])(?:id|tree)|(?-i:[a-z]Id))["']?\s*[:=]+\s*["']?(?:0x)?[0-9a-f]{64}$
pwext	prod-password-assignment	secret	(?i)^[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*\.(?:pem|key|txt|json|ya?ml|xml|env|conf|cfg|ini|pw|pass|secret|crt|p12|pfx|jks)$
pwplace	prod-password-assignment	secret	(?i)^(?:your|enter|replace|insert|placeholder|sample|dummy|fake)(?:$|[_-])|[_-]here$
pwref	prod-password-assignment	match	(?i)[:=]\s*(?:\\?["'])?(?:os\.(?:environ|getenv)|getenv|getpass|process\.env|secrets?\.|vault:|op:|ref:|(?:self|this|ctx|var|data|local|config|settings|args|params|request|input|env)\.)
dbloop	prod-db-url-password	match	(?i)@(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]|host\.docker\.internal)(?:[:/]|$)
dbword	prod-db-url-password	match	(?i)://[^:/@]+:(?:password|passwd|pass|pwd|secret|changeme|change-me|change_me|example|test|testing|admin|root|user|postgres|guest|demo|redacted|hidden|masked|dummy|placeholder|yourpassword|your-password|your_password|my-?pass(?:word)?|s3cret|x{3,}|\*{3,})@
dbbrack	prod-db-url-password	match	://[^:/@]+:\[[^\]]*\]@
rpcph	prod-url-rpc-path-key	secret	(?i)(?:^|[_-])(?:your|my|here|placeholder|replace|insert|example|api|key|token|xxx+)(?:$|[_-])
TSV
cfgadd() { python3 -I - "$ROOT/.gitleaks.toml" "$T/cfg-$1.toml" "$T/old.tsv" "$1" <<'PY'
# appends ONE pre-review allowlist (name, rule, target, regex from the tsv) to its rule: OR semantics, an extra allowlist only suppresses more
import sys, re
src, dst, tsv, name = sys.argv[1:5]
s = open(src).read()
rows = [l.rstrip("\n").split("\t") for l in open(tsv)]
sel = [(r[1], r[2], r[3]) for r in rows if r[0] == name]
assert sel, "no row"
parts = re.split(r'(?m)^(?=\[\[rules\]\]$)', s)
for rid, tgt, rx in sel:  # a name may list one row per rule it touches (urljson: rule 1 and rule 1a)
    hit = [i for i, p in enumerate(parts) if re.search(r'(?m)^id = "%s"$' % re.escape(rid), p)]
    assert len(hit) == 1, "rule not found"
    parts[hit[0]] = parts[hit[0]].rstrip("\n") + "\n\n[[rules.allowlists]]\ndescription = \"pre-review allowlist restored by a mutation\"\nregexTarget = \"" + tgt + "\"\nregexes = ['''" + rx + "''']\n"
open(dst, "w").write("".join(parts))
PY
}
for m in pwidval urljson hexid pwext pwplace pwref dbloop dbword dbbrack rpcph; do cfgadd $m; check "mutation helper: old allowlist $m restorable" $?; done
# 1. an identifier-shaped value in code spacing is a passphrase, not a reference
pf n1 "password = $PQ"; pf n1b "password := $PQ"; pf n1c "passwd => ${PQ//_/.}"
for f in n1 n1b n1c; do flags_f $f prod-password-assignment "review 2.1: a passphrase-shaped password with spaces around the assignment ($f) is still flagged"; done
for f in n1 n1b; do cfg_clean pwidval $f "MUTATION identifier-in-code exemption restored: the passphrase ($f) goes undetected"; done
# 2. a hex under ?key= on a .json URL is a key; a static asset's cache-buster still is not (8b)
pf n2 "U=https://api.example.net/v1/data.json?key=$H40"; flags_f n2 prod-url-query-credential "review 2.2: a 40-hex ?key= on a .json URL is still flagged"
cfg_clean urljson n2 "MUTATION .json in the asset list: the .json ?key= credential goes undetected"
# 3. a descriptor must start a name word: ANDROID holds `oid`, VALID holds `id`
pf n3 "SIGNING_KEY_ANDROID=$H64"; pf n3b "SIGNER_PK_VOID=$H64b"; pf n3c "{signerKey_Android: $H64}"
for f in n3 n3b n3c; do flags_f $f prod-hex-private-key "review 2.3: a private key whose name merely CONTAINS a descriptor-looking word (ANDROID holds oid, VOID holds oid) ($f) is still flagged"; done
for f in n3 n3b; do cfg_norule hexid $f prod-hex-private-key "MUTATION unanchored descriptor restored on the old rule: the old rule misses $f, the line rule still flags it"; done
pf n3d "deploy_pkHash = $SHA256"; pf n3e "signerKeyId: "0x$SHA256""
flags_f n3d prod-hex-key-line "p424: a camelCase <key>Hash = <sha-256> is flagged by the line rule"; flags_f n3e prod-hex-key-line "p424: a camelCase <key>Id = <64-hex> is flagged by the line rule"
pf n3f "signerKeyHash = $SHA256"; pf n3g "deployPkSha256: $SHA256"; pf n3h "walletKeyFingerprint = $SHA256"
for f in n3f n3g n3h; do flags_f $f prod-hex-key-line "p424: a camelCase key-like name ending in a descriptor ($f) is flagged by the line rule"; done
# 4. a bare file name or a word that merely starts/ends like a placeholder is a literal
pf n4a "password: $(rnd 28).pw"; pf n4b "password: $(rnd 28).secret"; pf n4c "password: your_$(rnd 28)"; pf n4d "password: $(rnd 28)_here"; pf n4e "password: Enter-$(rnd 28)"
for f in n4a n4b n4c n4d n4e; do flags_f $f prod-password-assignment "review 2.4: a literal password ($f: bare .pw/.secret name, your_<random>, Enter-<random>, <random>_here) is still flagged"; done
for f in n4a n4b; do cfg_clean pwext $f "MUTATION bare file-extension exemption restored: the password ($f) goes undetected"; done
for f in n4c n4d n4e; do cfg_clean pwplace $f "MUTATION loose placeholder exemption restored: the password ($f) goes undetected"; done
pf n4f 'password: YOUR_PASSWORD_HERE'; clean_f n4f "precision: YOUR_PASSWORD_HERE (whole alphabetic words) is a placeholder (rc 0)"
# 5. a quoted or random-tailed `config.<x>` is a literal; only an unquoted credential-named path is a reference
pf n5 "password: config.$(rnd 28)"; pf n5b "password = config.$(rnd 28)"; pf n5c "password = secrets.$(rnd 28)"; pf n5d "password = os.environ$(rnd 28)"
for f in n5 n5b n5c n5d; do flags_f $f prod-password-assignment "review 2.5: a quoted or random-tailed reference-looking password ($f) is still flagged"; done
for f in n5 n5b n5c n5d; do cfg_clean pwref $f "MUTATION loose reference prefix restored: the password ($f) goes undetected"; done
pf n5e 'password = self.db_password'; clean_f n5e "precision: an unquoted attribute path ending in a credential word (self.db_password) is a reference (rc 0)"
# a. a localhost host is not a credential-free host: a real password over a tunnel, and a second @ that hides a host behind a loopback prefix
pf n6 "DB=postgres://app:$(rnd 28)@localhost:5432/app"; pf n6b "DB=postgres://svc:$(rnd 28)@localhost:x@evil.example.com/app"
for f in n6 n6b; do flags_f $f prod-db-url-password "review 2.a: a real password in a connection string to localhost ($f, also with a second @) is still flagged"; done
for f in n6 n6b; do cfg_clean dbloop $f "MUTATION loopback exemption restored: the password ($f) goes undetected"; done
# b. the placeholder list is exact and short: admin / postgres are real passwords, and so is a bracketed random value
W1="adm""in"; W2="post""gres"   # assembled at run time: the repo's own scan flags these as real passwords now
pf n7a "DB=postgres://app:$W1@db.corp.example.net/app"; pf n7b "DB=postgres://app:$W2@db.corp.example.net/app"; pf n7c "DB=postgres://app:[$(rnd 28)]@db.corp.example.net/app"
for f in n7a n7b n7c; do flags_f $f prod-db-url-password "review 2.b: a connection-string password $f (admin, postgres, [random]) is still flagged"; done
for f in n7a n7b; do cfg_clean dbword $f "MUTATION wide placeholder word list restored: the password ($f) goes undetected"; done
cfg_clean dbbrack n7c "MUTATION bracket exemption restored: the bracketed password goes undetected"
# c. an RPC key that starts with api- / key_ or holds -key- is a key
pf n8a "RPC=https://eth-mainnet.g.alchemy.com/v2/api-$(rnd 28)"; pf n8b "RPC=https://eth-mainnet.g.alchemy.com/v2/key_$(rnd 28)"; pf n8c "RPC=https://eth-mainnet.g.alchemy.com/v2/$(rnd 12)-key-$(rnd 12)"
for f in n8a n8b n8c; do flags_f $f prod-url-rpc-path-key "review 2.c: an RPC key with an api-/key_/-key- segment ($f) is still flagged"; done
for f in n8a n8b n8c; do cfg_clean rpcph $f "MUTATION loose placeholder segments restored: the RPC key ($f) goes undetected"; done

# 8j. p374 recall (held-out authtoken 64.9 %, password 79.4 %; the allowlists were NOT the cause: reverting all of them changes nothing). New rules from OFFICIAL formats
# (RFC 6750 / RFC 7617 `Authorization: Bearer|Basic`, the vendors' documented prefixes) with own synthetic positives, decoys and a rule-removed mutation each.
RA="$(rnd 40)"
pf m1 "Authorization: Bearer $RA"; pf m2 "{\"Authorization\":\"Bearer $(rnd 36)\"}"; pf m3 "x-api-key: $(rnd 32)"; pf m4 "curl -H 'X-Auth-Token: $(rnd 40)' https://svc.example.invalid/v1"
for f in m1 m2 m3 m4; do flags_f $f prod-auth-header-credential "recall: a credential in an auth header ($f: Bearer, JSON, x-api-key, X-Auth-Token) is flagged"; done
pf md1 'Authorization: Bearer <token>'; pf md2 'Authorization: Bearer ${API_TOKEN}'; pf md3 'Authorization: Bearer YOUR_PRIVATE_API_TOKEN_HERE'; pf md4 'Authorization: Bearer token'; pf md5 'Authorization: Basic dXNlcjpwYXNz'
for f in md1 md2 md3 md4 md5; do clean_f $f "precision: an auth header with a placeholder, reference or short sample ($f) is not a credential (rc 0)"; done
drop_rule prod-auth-header-credential "$T/no-ah.toml"; check "mutation helper drops the auth-header rule" $?
for f in m1 m2 m3 m4; do SECRET_RULES_CONFIG="$T/no-ah.toml" run "$V/$f"; ! err_has 'rule=prod-auth-header'; check "MUTATION auth-header rule removed: $f goes undetected by it" $?; done
pf v1 "ANTHROPIC_API_KEY=sk-ant-api03-$(rndset 'A-Za-z0-9_-' 93)AA"; pf v2 "WEBHOOK_SECRET=whsec_$(rnd 40)"; pf v3 "k = \"sk-$(rnd 48)\""
for f in v1 v2 v3; do flags_f $f prod-vendor-token-prefix "recall: a vendor token with a documented prefix ($f: Anthropic, Stripe webhook, legacy OpenAI) is flagged"; done
pf vd1 'export KEY=sk-ant-api03-your-key-goes-here'; pf vd2 "WH=whsec_$(printf 'x%.0s' $(seq 40))"; pf vd3 "see sk-$(printf 'a%.0s' $(seq 48))"
for f in vd1 vd2 vd3; do clean_f $f "precision: a doc placeholder with a vendor prefix ($f) is not a credential (rc 0)"; done
drop_rule prod-vendor-token-prefix "$T/no-vt.toml"; check "mutation helper drops the vendor-prefix rule" $?
for f in v1 v2 v3; do SECRET_RULES_CONFIG="$T/no-vt.toml" run "$V/$f"; ! err_has 'rule=prod-vendor-token'; check "MUTATION vendor-prefix rule removed: $f goes undetected by it" $?; done
# pn4: the rule gates on 3.2 bits per character and a 13-character random value lands under it about one run in four (a flake in the full selftest); the premise is 12 DISTINCT characters (the $ makes 13 distinct, 3.7 bits), drawn from the system CSPRNG
PN4="$(python3 -I -c 'import secrets,string;print("".join(secrets.SystemRandom().sample(string.ascii_letters+string.digits,12)))')"
pf pn1 "DB_PASS=$(rnd 28)"; pf pn2 "db_pw: $(rnd 28)"; pf pn3 "app.db_pwd = $(rnd 28)"; pf pn4 "password=${PN4:0:6}\$${PN4:6}"; pf pn5 "smtp.pass: $(rnd 28)"
for f in pn1 pn2 pn3 pn4 pn5; do flags_f $f prod-password-assignment "recall: a password under a short name or with a dollar sign ($f) is flagged"; done
pf pnd1 'pass: true'; pf pnd2 'pass: $DB_PASS_VALUE'; pf pnd3 'PWD=/home/runner/work/repo/repo'; pf pnd4 'DB_PASS=${DB_PASS_FROM_VAULT}'
for f in pnd1 pnd2 pnd3 pnd4; do clean_f $f "precision: a boolean, a variable reference or the shell's PWD after a short password name ($f) is not a password (rc 0)"; done
cfgmut pn '|(?:[a-z0-9]+[_.-])+(?:pass|pwd|pw))' ')'; check "mutation helper: short password names inert" $?
for f in pn1 pn2 pn3 pn5; do cfg_clean pn $f "MUTATION short password names removed: $f goes undetected"; done
pf pa1 "psql --password $(rnd 28) -h db"; pf pa2 "mysql -u root -p$(rnd 28) app"; pf pa3 "<password>$(rnd 28)</password>"; pf pa4 "run --passwd=$(rnd 28)"
for f in pa1 pa2 pa3 pa4; do flags_f $f prod-password-argument "recall: a password as a flag, a glued -p or an XML element ($f) is flagged"; done
pf pad1 'run --password YOUR_PASSWORD_HERE'; pf pad2 'run --password-file /run/secrets/db'; pf pad3 '<password>changeme</password>'
for f in pad1 pad2 pad3; do clean_f $f "precision: a placeholder, a password FILE flag or changeme after a password argument ($f) is not a credential (rc 0)"; done
drop_rule prod-password-argument "$T/no-pa.toml"; check "mutation helper drops the password-argument rule" $?
for f in pa1 pa2 pa3 pa4; do SECRET_RULES_CONFIG="$T/no-pa.toml" run "$V/$f"; ! err_has 'rule=prod-password-argument'; check "MUTATION password-argument rule removed: $f goes undetected by it" $?; done

pf md6 'authorization: enabledauthorization'; clean_f md6 "precision: a header-shaped config line whose value is letters only (joined words, a shadow of two adjacent quoted strings) is not a credential (rc 0)"
cfgnever ah2 '[a-z]{20,}|[A-Z]{20,}'; check "mutation helper: single-case header value allowlist inert" $?
cfg_flags ah2 md6 "MUTATION single-case header value allowlist inert: the joined-words decoy flags again"
cfgnever ah3 'redacted)(?:'; check "mutation helper: header placeholder allowlist inert" $?
cfg_flags ah3 md3 "MUTATION header placeholder allowlist inert: the YOUR_..._TOKEN_HERE decoy flags again"
pf pd1 "password: users.d/10-users.xml"; clean_f pd1 "precision: a conf.d path after a password name (prose naming a file) is not a password (rc 0)"
cfgnever pd '^[a-z0-9_-]+\.d/'; check "mutation helper: conf.d path allowlist inert" $?
cfg_flags pd pd1 "MUTATION conf.d path allowlist inert: the users.d/ decoy flags again"

echo "artifact-secret-scan-recall2-selftest: $n ok, $fail failed"
[[ $fail == 0 ]]
