#!/usr/bin/env bash
# infra-kubernetes-check.sh [deploy/k8s dir]: the static, hermetic invariants of the unit.
# No docker, no network, seconds. The real linters run in `make check-fast`; this guards
# what they cannot see: the pins, the vendored schemas, the lint config, the policy tests.
# Env: K8S_TODAY=YYYY-MM-DD overrides today (tests). Exit 1 on any FAIL.
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"
k="${1:-$here/../deploy/k8s}"
[[ -d $k ]] || { echo "FAIL usage: no such directory: $k"; exit 2; }
k="$(cd "$k" && pwd)"
fails=0
fail() { echo "FAIL $1"; fails=$((fails + 1)); }

# R1 tools.lock: five tools, every image tag@sha256:<64 hex>, never latest.
lock="$k/tools.lock"
if [[ -f $lock ]]; then
  for key in KUSTOMIZE KUBECONFORM KUBE_LINTER CONFTEST TRIVY; do
    line="$(grep -E "^${key}_IMAGE = " "$lock" || true)"
    if [[ -z $line ]]; then fail "tools-lock: ${key}_IMAGE missing"
    elif [[ ! $line =~ :[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$ ]]; then fail "tools-lock: ${key}_IMAGE is not tag@sha256:<64 hex>"
    elif [[ $line == *:latest@* ]]; then fail "tools-lock: ${key}_IMAGE uses latest"; fi
  done
else fail "tools-lock: tools.lock missing"; fi

# R2 K8S_VERSION: well formed, EOL more than 60 days away.
ver=""; eol=""
if [[ -f $k/K8S_VERSION ]]; then
  ver="$(sed -n 's/^version = //p' "$k/K8S_VERSION")"; eol="$(sed -n 's/^eol = //p' "$k/K8S_VERSION")"
fi
if [[ ! $ver =~ ^1\.[0-9]+\.[0-9]+$ ]]; then fail "k8s-version: version is not 1.N.P (got '$ver')"
elif [[ ! $eol =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then fail "k8s-version: eol is not YYYY-MM-DD (got '$eol')"
else
  today="${K8S_TODAY:-$(date -u +%F)}"
  limit="$(date -u -d "$today + 60 days" +%F 2>/dev/null || date -u -j -v+60d -f %F "$today" +%F 2>/dev/null)"
  [[ $eol > $limit ]] || fail "k8s-eol: Kubernetes $ver reaches EOL $eol, within 60 days of $today: bump version, schemas and eol"
fi
minor="${ver%.*}"

# R3 Makefile: strict schemas from the one version file, no missing-schema escape, no network.
mk="$k/Makefile"
if [[ -f $mk ]]; then
  grep -qE '(^|[[:space:]])-strict([[:space:]]|$)' "$mk" || fail "kubeconform: -strict missing in Makefile"
  grep -q -- '-ignore-missing-schemas' "$mk" && fail "kubeconform: -ignore-missing-schemas present (an unknown kind would pass)"
  grep -q -- '-kubernetes-version $(K8S_VERSION)' "$mk" || fail "kubeconform: -kubernetes-version is not fed from K8S_VERSION"
  grep -qE '1\.[0-9]{2}\.[0-9]' "$mk" && fail "k8s-version: literal version in Makefile (drift risk)"
  grep -q -- '--network none' "$mk" || fail "containers: --network none missing in Makefile"
else fail "makefile: Makefile missing"; fi

# R4 vendored schemas: directory for the minor, every file listed in schemas.sha256, hashes verify.
sd="$k/schemas/v${ver}-standalone-strict"
if [[ -d $sd && -f $k/schemas/schemas.sha256 ]]; then
  listed="$(awk '{print $2}' "$k/schemas/schemas.sha256" | sort)"
  present="$(cd "$k/schemas" && ls -1 "v${ver}-standalone-strict"/*.json 2>/dev/null | sort)"
  [[ $listed == "$present" ]] || fail "schemas: files on disk and schemas.sha256 differ"
  if command -v sha256sum >/dev/null 2>&1; then v=(sha256sum -c --quiet); else v=(shasum -a 256 -c --quiet); fi
  (cd "$k/schemas" && "${v[@]}" schemas.sha256 >/dev/null 2>&1) || fail "schemas: sha256 mismatch (a vendored schema changed)"
else fail "schemas: schemas/v${ver}-standalone-strict or schemas.sha256 missing"; fi

# R5 kube-linter config: all builtin checks on; every exclude has a written reason.
kl="$k/.kube-linter.yaml"
if [[ -f $kl ]]; then
  grep -qE '^[[:space:]]+addAllBuiltIn: true' "$kl" || fail "kube-linter: addAllBuiltIn is not true"
  while IFS= read -r id; do
    grep -qE "^# ${id}: .{8,}" "$kl" || fail "kube-linter: exclude '$id' has no '# $id: <reason>' line"
  done < <(sed -n 's/^[[:space:]]*- \([a-z0-9-]*\)[[:space:]]*$/\1/p' "$kl")
else fail "kube-linter: .kube-linter.yaml missing"; fi

# R6 every rego rule file has its _test.rego beside it.
while IFS= read -r f; do
  [[ $f == *_test.rego ]] && continue
  [[ -f ${f%.rego}_test.rego ]] || fail "policy-test: ${f#"$k"/} has no $(basename "${f%.rego}")_test.rego beside it"
done < <(find "$k/policy" -name '*.rego' 2>/dev/null | sort)
[[ -n $(find "$k/policy" -name '*.rego' 2>/dev/null) ]] || fail "policy-test: no rego policies"

# R7 no secrets in tree: no Secret objects, no key material.
if grep -rEq '^kind:[[:space:]]*Secret[[:space:]]*$' "$k/base" "$k/overlays" 2>/dev/null; then fail "secrets: a Secret object is in base/ or overlays/"; fi
if grep -rEIl -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'AKIA[0-9A-Z]{16}' "$k" --exclude-dir=schemas --exclude-dir=out --exclude-dir=policy >/dev/null 2>&1; then fail "secrets: key material in tree"; fi

# R8 overlays: dev and prod, images by digest never tag, PSS version label == the minor.
for env in dev prod; do [[ -d $k/overlays/$env ]] || fail "overlay: overlays/$env/kustomization.yaml missing"; done
for o in "$k"/overlays/*/; do
  o="${o%/}"; env="${o##*/}"
  [[ -f $o/kustomization.yaml ]] || { fail "overlay: overlays/$env/kustomization.yaml missing"; continue; }
  grep -qE '^[[:space:]]+digest: sha256:[0-9a-f]{64}$' "$o/kustomization.yaml" || fail "overlay: $env sets no image digest"
  grep -qE '^[[:space:]]+newTag:' "$o/kustomization.yaml" && fail "overlay: $env pins an image by tag (newTag)"
  for f in namespace.yaml default-deny.yaml; do
    [[ -f $o/$f ]] || fail "overlay: $env lacks $f"
    grep -qE "^[[:space:]]+- $f\$" "$o/kustomization.yaml" || fail "overlay: $env does not list $f"
  done
  if [[ -f $o/namespace.yaml && -n $minor ]]; then
    grep -qE "enforce-version: v${minor}\$" "$o/namespace.yaml" || fail "overlay: $env enforce-version is not v$minor"
  fi
done

# R9 each base lists only files that exist, and lists every yaml beside it.
for b in "$k"/base/*/; do
  [[ -f ${b}kustomization.yaml ]] || { fail "base: ${b#"$k"/} has no kustomization.yaml"; continue; }
  while IFS= read -r r; do [[ -f ${b}$r ]] || fail "base: ${b#"$k"/}kustomization.yaml lists missing $r"; done \
    < <(sed -n 's/^[[:space:]]*- \([A-Za-z0-9._-]*\.yaml\)[[:space:]]*$/\1/p' "${b}kustomization.yaml")
  for y in "$b"*.yaml; do
    [[ ${y##*/} == kustomization.yaml ]] && continue
    grep -qE "^[[:space:]]*- ${y##*/}\$" "${b}kustomization.yaml" || fail "base: ${y#"$k"/} is not in its kustomization.yaml (never built)"
  done
done

if ((fails)); then echo "FAIL infra-kubernetes-check: $fails"; exit 1; fi
echo "OK infra-kubernetes-check"
