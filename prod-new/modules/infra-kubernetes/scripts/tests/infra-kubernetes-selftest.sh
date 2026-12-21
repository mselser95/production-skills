#!/usr/bin/env bash
# infra-kubernetes-selftest.sh: hermetic selftest of infra-kubernetes-check.sh against the
# REAL deploy/k8s tree. One mutation per rule; each runs on a scratch copy and must go RED
# with the expected message, and the SAME scenario on an unmutated copy must be GREEN first
# (so a RED can never come from a broken copy). A mutation that changes nothing is a failure.
# Final line: `N ok, M failed`. Exit 1 if any failed.
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"
script="$here/../infra-kubernetes-check.sh"
real="$(cd "$here/../../deploy/k8s" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export TMPDIR="$tmp"
ok=0; bad=0

# The vendored schemas are SYMLINKED (read-only by convention), everything else is copied; a mutant that
# edits a schema first calls detach_schemas so it never writes through the link into the real tree.
fresh() {
  local d e; d="$(mktemp -d "$tmp/c.XXXXXX")"
  for e in "$real"/* "$real"/.[!.]*; do
    case "${e##*/}" in schemas|out|out2|out3|.placeholder-data|.trivy-cache) ;; *) cp -R "$e" "$d/" ;; esac
  done
  mkdir "$d/schemas"; cp "$real/schemas/schemas.sha256" "$d/schemas/"
  ln -s "$real/schemas/v1.36.0-standalone-strict" "$d/schemas/v1.36.0-standalone-strict"
  echo "$d"
}
detach_schemas() { local l=schemas/v1.36.0-standalone-strict; rm -f "$l"; cp -R "$real/$l" "$l"; }
sedf() { sed "$2" "$1" > "$1.new" && mv "$1.new" "$1"; }   # sedf file expr

# mut <name> <expected-substring> <env-assignments|-> <mutation-function>
mut() {
  local name="$1" want="$2" envs="$3" fn="$4" a b out rc
  local -a e=(); [[ $envs == - ]] || e=(env "$envs")
  a="$(fresh)"
  out="$(bash "$script" "$a" 2>&1)"; rc=$?   # the control never carries the env override
  if ((rc != 0)); then echo "FAIL $name: control is not green (rc=$rc)"; echo "$out" | tail -n 3 | sed 's/^/     | /'; bad=$((bad + 1)); return; fi
  b="$(fresh)"
  (cd "$b" && "$fn")
  if [[ $envs == - ]] && diff -rq "$a" "$b" >/dev/null; then
    echo "FAIL $name: the mutation changed nothing"; bad=$((bad + 1)); return; fi
  out="$(${e[@]+"${e[@]}"} bash "$script" "$b" 2>&1)"; rc=$?
  if ((rc == 1)) && [[ $out == *"$want"* ]]; then echo "ok   $name (control GREEN, mutant RED)"; ok=$((ok + 1))
  echo "MUTATION-RED: $name"
  else echo "FAIL $name: rc=$rc, wanted RED with '$want'"; echo "$out" | tail -n 3 | sed 's/^/     | /'; bad=$((bad + 1)); fi
}

noop() { :; }
c=$(fresh); out="$(bash "$script" "$c" 2>&1)"; rc=$?
if ((rc == 0)) && [[ $out == "OK infra-kubernetes-check" ]]; then echo "ok   real tree is green"; ok=$((ok + 1)); else echo "FAIL real tree: $out"; bad=$((bad + 1)); fi

m_tag_only()      { sedf tools.lock '/^KUBECONFORM_IMAGE/s/@sha256:[0-9a-f]*//'; }
m_latest()        { sedf tools.lock '/^CONFTEST_IMAGE/s/:v0.71.1@/:latest@/'; }
m_key_missing()   { sedf tools.lock '/^TRIVY_IMAGE/d'; }
m_short_digest()  { sedf tools.lock '/^KUBE_LINTER_IMAGE/s/[0-9a-f]\{4\}$//'; }
m_bad_version()   { sedf K8S_VERSION 's/^version = .*/version = 1.36/'; }
m_ignore_missing(){ sedf Makefile 's/-strict -summary/-strict -ignore-missing-schemas -summary/'; }
m_no_strict()     { sedf Makefile 's/-strict -summary/-summary/'; }
m_literal_ver()   { sedf Makefile 's/-kubernetes-version \$(K8S_VERSION)/-kubernetes-version 1.36.0/'; }
m_network()       { sedf Makefile 's/ --network none//'; }
m_schema_byte()   { detach_schemas; printf ' ' >> schemas/v1.36.0-standalone-strict/service-v1.json; }
m_unlisted()      { detach_schemas; cp schemas/v1.36.0-standalone-strict/service-v1.json schemas/v1.36.0-standalone-strict/extra-v1.json; }
m_unhashed()      { sedf schemas/schemas.sha256 '/service-v1.json/d'; }
m_no_schemas()    { rm -rf schemas/v1.36.0-standalone-strict; }
m_not_all_builtin(){ sedf .kube-linter.yaml 's/addAllBuiltIn: true/addAllBuiltIn: false/'; }
m_exclude_no_reason(){ sedf .kube-linter.yaml 's/^    - schema-validation$/    - schema-validation\n    - no-read-only-root-fs/'; }
m_rego_untested() { rm policy/bases/bases_test.rego; }
m_secret()        { printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: s\n' > base/example/secret.yaml; }
m_key_material()  { printf -- '-----BEGIN %s PRIVATE KEY-----\n' RSA > base/example/note.txt; }
m_newtag()        { sedf overlays/prod/kustomization.yaml 's/^    digest: .*/    newTag: v1/'; }
m_no_digest()     { sedf overlays/dev/kustomization.yaml '/^    digest:/d'; }
m_pss_version()   { sedf overlays/prod/namespace.yaml 's/enforce-version: v1.36/enforce-version: v1.35/'; }
m_orphan_yaml()   { cp base/example/pdb.yaml base/example/orphan.yaml; }
m_missing_file()  { rm base/example/hpa.yaml; }
m_staging_overlay() { cp -R overlays/dev overlays/staging; rm overlays/staging/namespace.yaml; }
m_no_prod()       { rm -rf overlays/prod; }
m_no_default_deny_listed() { sedf overlays/dev/kustomization.yaml '/- default-deny.yaml/d'; }

mut "tools.lock: tag without digest"        "tools-lock: KUBECONFORM_IMAGE"  - m_tag_only
mut "tools.lock: latest tag"                "tools-lock: CONFTEST_IMAGE uses latest" - m_latest
mut "tools.lock: tool missing"              "tools-lock: TRIVY_IMAGE missing" - m_key_missing
mut "tools.lock: truncated digest"          "tools-lock: KUBE_LINTER_IMAGE"  - m_short_digest
mut "K8S_VERSION: malformed"                "k8s-version: version"           - m_bad_version
mut "K8S_VERSION: EOL within 60 days"       "k8s-eol:"  K8S_TODAY=2027-05-15 noop
mut "Makefile: -ignore-missing-schemas"     "kubeconform: -ignore-missing-schemas" - m_ignore_missing
mut "Makefile: -strict dropped"             "kubeconform: -strict missing"   - m_no_strict
mut "Makefile: literal version"             "kubeconform: -kubernetes-version is not fed" - m_literal_ver
mut "Makefile: --network none dropped"      "containers: --network none"     - m_network
mut "schemas: one byte changed"             "schemas: sha256 mismatch"       - m_schema_byte
mut "schemas: file not hashed"              "schemas: files on disk and schemas.sha256 differ" - m_unhashed
mut "schemas: unlisted extra file"          "schemas: files on disk"         - m_unlisted
mut "schemas: directory missing"            "schemas: schemas/v1.36.0"       - m_no_schemas
mut "kube-linter: not all builtin"          "kube-linter: addAllBuiltIn"     - m_not_all_builtin
mut "kube-linter: exclude without reason"   "kube-linter: exclude 'no-read-only-root-fs'" - m_exclude_no_reason
mut "policy: rego without its test"         "policy-test: policy/bases/bases.rego" - m_rego_untested
mut "secrets: Secret object"                "secrets: a Secret object"       - m_secret
mut "secrets: key material"                 "secrets: key material"          - m_key_material
mut "overlay: image by tag"                 "overlay: prod pins an image by tag" - m_newtag
mut "overlay: no digest"                    "overlay: dev sets no image digest" - m_no_digest
mut "overlay: PSS version != minor"         "overlay: prod enforce-version"  - m_pss_version
mut "overlay: default-deny not listed"      "overlay: dev does not list default-deny.yaml" - m_no_default_deny_listed
mut "overlay: extra overlay without namespace.yaml" "overlay: staging lacks namespace.yaml" - m_staging_overlay
mut "overlay: prod missing"                 "overlay: overlays/prod/kustomization.yaml missing" - m_no_prod
mut "base: yaml never built"                "never built"                    - m_orphan_yaml
mut "base: listed file missing"             "lists missing hpa.yaml"         - m_missing_file

echo "$ok ok, $bad failed"
((bad == 0))
