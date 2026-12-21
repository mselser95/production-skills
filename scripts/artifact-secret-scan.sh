#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan.sh PATH... -- scan EXACTLY the files a CI upload-artifact step will publish, before it does.
# The repo is public, so every run artifact is downloadable by anyone (selftest shard evidence, fast-lines,
# .prod/evidence/*.json). The PATHs are the same lines the upload step lists (globs expand here, hidden files included).
# It runs the pinned gitleaks (the repo's .gitleaks.toml on top of the defaults) over a copy of exactly those files, then a
# grep for env-dump residue: a runner token name or value (GITHUB_TOKEN, ACTIONS_RUNTIME_TOKEN, ghs_/ghp_ values) and a
# PEM block header. NEVER prints a matched value: only file, line and rule.
# exit 0 clean (or nothing matched a PATH), 1 finding, 2 cannot scan (no gitleaks): fail closed, the upload step is gated on it.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$here/.."
CFG="${SECRET_RULES_CONFIG:-$ROOT/.gitleaks.toml}"
# the PINNED gitleaks only (scripts/pinned-tool.sh: a host binary at another version is refused, never used); rc 3 = none at all
GL=$(bash "$here/pinned-tool.sh" gitleaks 2>"${TMPDIR:-/tmp}/.ass-pin.$$"); pin_rc=$?
[[ $pin_rc -eq 0 ]] || { GL=""; cat "${TMPDIR:-/tmp}/.ass-pin.$$" >&2; }; rm -f "${TMPDIR:-/tmp}/.ass-pin.$$"
if [[ -z "$GL" && $pin_rc -eq 3 && "${ARTIFACT_SCAN_FETCH_GITLEAKS:-}" == 1 ]]; then
  # a job with no Go and no tool cache (attest): fetch the pinned release, sha256 checked BEFORE it is unpacked (same pin as pr.yaml).
  fd="$(mktemp -d)"; gl_sha=5bc41815076e6ed6ef8fbecc9d9b75bcae31f39029ceb55da08086315316e3ba
  if bash "$here/fetch-pinned.sh" "https://github.com/gitleaks/gitleaks/releases/download/v8.21.2/gitleaks_8.21.2_linux_x64.tar.gz" "$gl_sha" "$fd/gl.tgz" >&2 \
     && tar -xzf "$fd/gl.tgz" -C "$fd" gitleaks; then GL="$fd/gitleaks"; fi
fi
if [[ -z "$GL" || ! -x "$GL" ]]; then echo "artifact-secret-scan: gitleaks not found (fail closed)" >&2; exit 2; fi
[[ $# -gt 0 ]] || { echo "usage: artifact-secret-scan.sh PATH..." >&2; exit 2; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir "$T/up"
shopt -s nullglob dotglob
n=0
for p in "$@"; do
  for f in $p; do
    [[ -f "$f" ]] || continue
    n=$((n+1)); mkdir "$T/up/$n"; cp -- "$f" "$T/up/$n/$(basename "$f")"
    printf '%s\n' "$n	$f" >> "$T/map"
  done
done
if [[ $n == 0 ]]; then echo "artifact-secret-scan: no file matched; nothing to scan"; exit 0; fi
orig() { awk -F'\t' -v k="$1" '$1==k{print $2}' "$T/map"; }

fail=0
"$GL" detect --no-git --no-banner --redact --config "$CFG" --source "$T/up" --report-format json --report-path "$T/r.json" --exit-code 1 >/dev/null 2>&1
rc=$?
if [[ $rc == 1 ]]; then
  fail=1
  python3 -I - "$T/r.json" "$T/up" <<'PY' > "$T/hits"
import json, sys, os
for r in json.load(open(sys.argv[1])):
    rel = os.path.relpath(r["File"], sys.argv[2]).split(os.sep)[0]
    print("%s\t%s\t%s" % (rel, r.get("StartLine"), r.get("RuleID")))
PY
  while IFS=$'\t' read -r k line rule; do
    echo "FINDING: $(orig "$k"):$line rule=$rule (gitleaks)" >&2
  done < "$T/hits"
elif [[ $rc != 0 ]]; then
  echo "artifact-secret-scan: gitleaks failed to run (rc=$rc): fail closed" >&2; exit 2
fi

# env-dump residue. -a: a binary file is scanned too. Output carries the line number only, never the match.
declare -a pats=(
  'GITHUB_TOKEN|ACTIONS_RUNTIME_TOKEN|ACTIONS_ID_TOKEN_REQUEST|ACTIONS_CACHE_URL'
  '(^|[^A-Za-z0-9])gh[pousr]_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{16,}'
  '-----BEGIN [A-Z ]*(PRIVATE KEY|CERTIFICATE|PGP)'
)
names=(env-dump-token-name github-token-value pem-block)
for i in "${!pats[@]}"; do
  for d in "$T/up"/*/; do
    k="$(basename "$d")"
    for f in "$d"*; do
      while IFS=: read -r line _; do
        [[ -n "$line" ]] || continue
        fail=1; echo "FINDING: $(orig "$k"):$line rule=${names[$i]} (grep)" >&2
      done < <(grep -anE -e "${pats[$i]}" -- "$f" | cut -d: -f1 | sed 's/$/:/')
    done
  done
done
if [[ $fail != 0 ]]; then echo "artifact-secret-scan: FAIL, the upload would publish a secret (values withheld)" >&2; exit 1; fi
echo "artifact-secret-scan: $n file(s) clean"
