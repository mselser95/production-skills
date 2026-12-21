#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan-recall3-selftest.sh -- p424 (security front): one recall rule the probe found missing, a credential in the userinfo of ANY URL (prod-url-userinfo-credential). The 64-hex rules are in artifact-secret-scan-recall4-selftest.sh. Each rule has generated positives, placeholder / digest / tx-hash / commit-sha decoys that must stay clean,
# and a rule-removed mutation that must turn its positives RED. Same helpers as the other artifact-secret-scan selftests (scripts/tests/lib/artifact-secret-scan-*.sh).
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
# 9. credentials in URL userinfo: any scheme, 12+ high-entropy characters
pwu() { python3 -I -c '
import secrets, math, string
a = string.ascii_letters + string.digits
while True:
    s = "".join(secrets.choice(a) for _ in range(20))
    if -sum(s.count(c) / 20 * math.log2(s.count(c) / 20) for c in set(s)) >= 3.5: print(s); break'; }   # a premise, not a retry: the rule gates on entropy
pf u1 "REGISTRY=https://deploy:$(pwu)@registry.example.invalid/v2/"; pf u2 "git clone ssh+git://ci:$(pwu)@git.example.invalid/org/repo.git"; pf u3 "FEED=ftp://svc:$(pwu)@ftp.example.invalid/pub"
pf u4 "{\"proxy\": \"http://user:$(pwu)@proxy.example.invalid:3128\"}"
pf u5 "CACHE=redis://:$(pwu)@cache.example.invalid:6379"; pf u6 "curl https://:$(pwu)@api.example.invalid/x"
for f in u1 u2 u3 u4 u5 u6; do flags_f $f prod-url-userinfo-credential "p424: a password in URL userinfo ($f: https, ssh+git, ftp, JSON proxy, empty-user redis and https) is flagged"; done
pf ud1 'REGISTRY=https://user:pass@registry.example.invalid/v2/'; pf ud2 'REGISTRY=https://deploy:<password>@registry.example.invalid/v2/'; pf ud3 'REGISTRY=https://deploy:${REGISTRY_PASSWORD}@registry.example.invalid/'
pf ud4 'REGISTRY=https://deploy:$REGISTRY_PASSWORD@registry.example.invalid/'; pf ud5 "REGISTRY=https://deploy:$(printf 'x%.0s' $(seq 16))@registry.example.invalid/"; pf ud6 "REGISTRY=https://deploy:$(printf '*%.0s' $(seq 16))@registry.example.invalid/"
pf ud7 'REGISTRY=https://deploy:changeme@registry.example.invalid/'; pf ud10 'CACHE=redis://:changeme@cache.example.invalid:6379'; pf ud11 'CACHE=https://:${TOKEN}@cache.example.invalid/'; pf ud8 'see https://example.invalid/a:b/c@d for the docs'; pf ud9 'mail me at user:abc@example.invalid'
for f in ud1 ud2 ud3 ud4 ud5 ud6 ud7 ud8 ud9 ud10 ud11; do clean_f $f "p424 precision: a URL-userinfo placeholder, mask, reference or non-URL ($f) is not a credential (rc 0)"; done
drop_rule prod-url-userinfo-credential "$T/no-uu.toml"; check "mutation helper drops the userinfo rule" $?
for f in u1 u2 u3 u4 u5 u6; do SECRET_RULES_CONFIG="$T/no-uu.toml" run "$V/$f"; ! err_has 'rule=prod-url-userinfo'; check "MUTATION userinfo rule removed: $f goes undetected by it" $?; done

echo "artifact-secret-scan-recall3-selftest: $n ok, $fail failed"
[[ $fail == 0 ]]
