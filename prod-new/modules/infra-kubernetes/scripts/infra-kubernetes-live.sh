#!/usr/bin/env bash
# infra-kubernetes-live.sh <mutation|kind>: NOT part of the hermetic selftest.
# Runs the REAL pinned tools (docker) over a scratch copy of deploy/k8s with ONE mutation and
# requires the matching gate to go RED, after a green control build of the same copy.
#   readonly-fs    kube-linter  : readOnlyRootFilesystem removed
#   unknown-field  kubeconform  : a typo'd field under the container (-strict)
#   no-digest      conftest     : the overlay image loses its digest
#   no-default-deny conftest    : default-deny.yaml removed from an overlay
#   ghost-base     conftest     : a base with no service unit in repo.yaml
#   staging-overlay conftest    : an overlay whose namespace has no Namespace object nor default-deny
#   nested-base    conftest     : base/example/ghost/kustomization.yaml
#   privileged     trivy+conftest: a privileged container
#   kind           OPTIONAL smoke (needs kind + kubectl on PATH; ~1 GB node image; see README)
# Prints one line: RED <name> | GREEN <name> (mutant not caught) | ERROR <name>.
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"
real="$(cd "$here/../deploy/k8s" && pwd)"
name="${1:?usage: infra-kubernetes-live.sh <mutation|kind>}"

if [[ $name == kind ]]; then
  command -v kind >/dev/null && command -v kubectl >/dev/null || { echo "ERROR kind: kind and kubectl are required on PATH"; exit 2; }
  ver="$(sed -n 's/^version = //p' "$real/K8S_VERSION")"
  cl="infra-k8s-smoke-$$"; trap 'kind delete cluster --name "$cl" >/dev/null 2>&1' EXIT
  # Pin the node image digest yourself: kindest/node:v${ver} (see kind release notes for the digest).
  kind create cluster --name "$cl" --image "kindest/node:v${ver}" --wait 90s || { echo "ERROR kind: create failed"; exit 2; }
  (cd "$real" && make build >/dev/null) || exit 2
  kubectl apply --dry-run=server -f "$real/out/dev.yaml" && echo "OK kind: server-side dry-run of the dev overlay (PSS admission ran)"
  exit $?
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/infra-kubernetes-live.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
d="$tmp/k8s"; mkdir -p "$d"; (cd "$real" && tar cf - --exclude=out .) | (cd "$d" && tar xf -)
sedf() { sed "$2" "$1" > "$1.new" && mv "$1.new" "$1"; }
case "$name" in
  readonly-fs)     gate=lint;   sedf "$d/base/example/deployment.yaml" '/readOnlyRootFilesystem/d' ;;
  unknown-field)   gate=schema; sedf "$d/base/example/deployment.yaml" 's/^          imagePullPolicy: IfNotPresent/          imagePullPolicy: IfNotPresent\n          foo: bar/' ;;
  no-digest)       gate=policy; sedf "$d/overlays/dev/kustomization.yaml" '/^    digest:/d' ;;
  no-default-deny) gate=policy; sedf "$d/overlays/dev/kustomization.yaml" '/- default-deny.yaml/d' ;;
  ghost-base)      gate=policy; cp -R "$d/base/example" "$d/base/ghost" ;;
  staging-overlay) gate=policy; cp -R "$d/overlays/dev" "$d/overlays/staging"; rm "$d/overlays/staging/namespace.yaml" "$d/overlays/staging/default-deny.yaml"
                   printf 'apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: example-staging
resources:
  - ../../base/example
images:
  - name: example
    newName: registry.example.com/example
    digest: sha256:1111111111111111111111111111111111111111111111111111111111111111
' > "$d/overlays/staging/kustomization.yaml" ;;
  nested-base)     gate=policy; mkdir "$d/base/example/ghost"; cp "$d/base/example/kustomization.yaml" "$d/base/example/ghost/" ;;
  privileged)      gate=scan;   sedf "$d/base/example/deployment.yaml" 's/privileged: false/privileged: true/' ;;
  *) echo "ERROR $name: unknown mutation"; exit 2 ;;
esac
# the control: the mutated tree must still RENDER; a failed render would make every gate vacuous
(cd "$d" && make build >"$tmp/build.log" 2>&1) || { [[ $gate == schema ]] || { echo "ERROR $name (render failed)"; tail -n 3 "$tmp/build.log"; exit 2; }; }
case "$gate" in
  lint) mark='\(check: ' ;; schema) mark='Invalid: [1-9]|Errors: [1-9]' ;; policy) mark='FAIL.* - ' ;; scan) mark='Failures: [1-9]' ;;
esac
if (cd "$d" && make "$gate" >"$tmp/log" 2>&1); then echo "GREEN $name (gate '$gate' did not catch it)"; exit 1
elif grep -qE "$mark" "$tmp/log"; then echo "RED $name (gate '$gate')"
else echo "ERROR $name (gate '$gate' failed without its own finding)"; tail -n 5 "$tmp/log"; exit 2; fi
