#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# precision-section helpers (V, cfgmut/cfgrev/cfgnever, pf, clean_f/flags_f/cfg_flags/noprod_f, digests). Sourced (never run) by artifact-secret-scan-selftest.sh and artifact-secret-scan-slow-selftest.sh; the lines are moved unchanged from the single selftest.
# shellcheck disable=SC2034 # the variables here are the sourcing selftests' (and read by them), not this file's
V="$T/prec"; mkdir -p "$V"
cfgmut() { python3 -I - "$ROOT/.gitleaks.toml" "$T/cfg-$1.toml" "${@:2}" <<'PY'
import sys, re
src, dst = sys.argv[1:3]
s = open(src).read()
if len(sys.argv) == 3:   # the password rule's allowlists block: its regexes become a never-matching one
    s, k = re.subn(r'(?s)(description = "a filesystem path with a real prefix[^\n]*\nregexTarget = "secret"\nregexes = \[).*$', lambda m: m.group(1) + "'''^NEVER$''']\n", s)
    s, k2 = re.subn(r"(?m)^  '''\[:=\]\\s\*\(\?:self\|this.*$", "  '''^NEVER$''',", s); k += k2 - 1
else:
    k = s.count(sys.argv[3]); s = s.replace(sys.argv[3], sys.argv[4])
assert k == 1, "anchor not found exactly once"
open(dst, "w").write(s)
PY
}
cfgrev() { python3 -I - "$ROOT/.gitleaks.toml" "$T/cfg-$1.toml" "$1" <<'PY'
# restores ONE pre-review allowlist into a copy of the config (the mutation that reverts a fix); OR semantics: an extra allowlist only suppresses more
import sys, re
src, dst, name = sys.argv[1:4]
s = open(src).read()
OLD = {
 "hexline": ("prod-hex-private-key", 'regexTarget = "line"\nregexes = [\'\'\'(?i)(?:hash|fingerprint|thumbprint|keyid|[_.-]id|address|addr)["\']?\\s*[:=]\'\'\']\n'),
 "dbstop": ("prod-db-url-password", 'stopwords = ["hunter", "realsecret", "s3cretpw", "example", "placeholder", "password"]\nregexTarget = "match"\n'),
 "pwstop": ("prod-password-assignment", 'stopwords = ["password", "changeme", "example", "hunter", "abcdefg", "users.d/"]\nregexTarget = "match"\n'),
 "pwhex": ("prod-password-assignment", 'regexTarget = "secret"\nregexes = [\'\'\'^(?i:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|[0-9a-f]{32}|[0-9a-f]{40}|[0-9a-f]{64})$\'\'\']\n'),
 "pwident": ("prod-password-assignment", 'regexTarget = "secret"\nregexes = [\'\'\'^(?:[a-z]+(?:[_.][a-z]+)+|[a-z]+(?:[A-Z][a-z]+)+|[A-Z][a-z]+(?:[A-Z][a-z]+)+)$\'\'\']\n'),
 "pwpath": ("prod-password-assignment", 'regexTarget = "secret"\nregexes = [\'\'\'^(?:\\.{0,2}/|https?://)[A-Za-z0-9_./:@%+=~-]+$\'\'\']\n'),
 "urlhex": ("prod-url-query-credential", 'regexTarget = "secret"\nregexes = [\'\'\'^(?i:[0-9a-f]{40}|[0-9a-f]{64})$\'\'\']\n'),
}
rid, body = OLD[name]
parts = re.split(r'(?m)^(?=\[\[rules\]\]$)', s)
hit = [i for i, p in enumerate(parts) if re.search(r'(?m)^id = "%s"$' % re.escape(rid), p)]
assert len(hit) == 1, "rule not found"
parts[hit[0]] = parts[hit[0]].rstrip("\n") + "\n\n[[rules.allowlists]]\ndescription = \"pre-review allowlist restored by a mutation\"\n" + body
open(dst, "w").write("".join(parts))
PY
}
cfgnever() { python3 -I - "$ROOT/.gitleaks.toml" "$T/cfg-$1.toml" "$2" <<'PY'
# the ONE regex literal on the line holding MARKER becomes never-matching (marker must hit exactly one line)
import sys, re
src, dst, mark = sys.argv[1:4]
ls = open(src).read().split("\n"); hits = [i for i, l in enumerate(ls) if mark in l and "'''" in l]
assert len(hits) == 1, "marker must hit exactly one regex line, got %d" % len(hits)
ls[hits[0]] = re.sub(r"'''.*?'''", "'''^NEVER$'''", ls[hits[0]], count=1)
open(dst, "w").write("\n".join(ls))
PY
}
pf() { printf '%s\n' "$2" > "$V/$1"; }
clean_f() { run "$V/$1"; rc_is 0; check "$2" $?; }
flags_f() { run "$V/$1"; rc_is 1 && err_has "rule=$2"; check "$3" $?; }
cfg_flags() { SECRET_RULES_CONFIG="$T/cfg-$1.toml" run "$V/$2"; rc_is 1 && err_has 'rule=prod-'; check "$3" $?; }
# a bare digest may still trip gitleaks' DEFAULT generic-api-key (not ours to tighten): the decoy must clear every prod- rule
noprod_f() { run "$V/$1"; ! err_has 'rule=prod-'; check "$2" $?; }
SHA1="4b825dc6""42cb6eb9a060e54bf8d69288fbee4904"; SHA256="e3b0c442""98fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
UUID="550e8400-e29b-41d4-a716-446655440000"
# 8h helpers and values (moved from the 8h section so the slow selftest shares them)
hexe() { python3 -I -c '
import secrets, math, sys
n = int(sys.argv[1])
while True:
    s = secrets.token_hex(n // 2)
    if -sum(s.count(c) / n * math.log2(s.count(c) / n) for c in set(s)) >= 3.7: print(s); break' "$1"; }   # a premise, not a retry: the rules gate on entropy
# cfg_norule NAME FILE RULE MSG: under the mutated config RULE no longer flags FILE, and the blunt line rule still does (no rule delegates to another)
cfg_norule() { SECRET_RULES_CONFIG="$T/cfg-$1.toml" run "$V/$2"; ! grep -qE "/$2:[0-9]+ rule=$3 " "$T/err" && grep -qE "/$2:[0-9]+ rule=prod-hex-key-line " "$T/err"; check "$4" $?; }
cfg_clean() { SECRET_RULES_CONFIG="$T/cfg-$1.toml" run "$V/$2"; ! err_has 'rule=prod-'; check "$3" $?; }
H64="$(hexe 64)"; H40="$(hexe 40)"; H64b="$(hexe 64)"; UUID2="$(python3 -I -c 'import uuid; print(uuid.uuid4())')"
PP="correct.horse"".battery"; PQ="correct_horse""_battery"   # a passphrase shape, assembled at run time
