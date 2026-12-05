# deploy/k8s

Kustomize base + overlays (`dev`, `prod`) for Kubernetes 1.36, gated offline. One example
service, `base/example`, hardened to the Pod Security Standards *restricted* profile.

```
make check-fast   # static -> kustomize build -> kubeconform -> kube-linter -> conftest -> trivy
make test         # conftest verify: the rego rule tests
make verify       # check-fast + test
```

Every tool runs in the image pinned by digest in `tools.lock` (`--network none`, non-root,
1 cpu). The only network use is pulling those images once.

## Gates, in order

| gate | what it proves | notes |
|---|---|---|
| static (`scripts/infra-kubernetes-check.sh`) | pins, vendored schemas, lint config, policy tests, no secrets | hermetic, seconds |
| `kustomize build overlays/<env>` | refs and patches resolve | output in `out/` (ignored) |
| `kubeconform -strict` | schema validity; unknown field, wrong type | schemas vendored in `schemas/`, sha256-listed; no missing-schema escape: a kind without a schema fails |
| `kube-linter` | all builtin checks minus the justified excludes in `.kube-linter.yaml` | its own `schema-validation` check downloads schemas, so it is excluded: kubeconform owns that |
| `conftest` | `policy/workload`: digest (the all-zero placeholder only while `example` is the sole base), PSS restricted fields incl. the volume-type allowlist and hostPort, every namespace of a rendered object has a Namespace with PSS labels and a default-deny, default-deny, PDB, HPA, Service selector, metadata egress, RBAC, inline secrets. `policy/bases`: one base per service unit of `repo.yaml`, both directions | `conftest verify` tests every rule both ways |
| `trivy config` | HIGH/CRITICAL misconfigurations on the rendered output | offline: `--skip-check-update` uses the checks embedded in the binary |

## Layout

- `base/<unit>/`: one per service unit of `repo.yaml`. `base/example` is the template and is
  allowed only while `repo.yaml` has no service unit: copy it to `base/<unit-id>`, rename every `example`, delete it. Nested bases are refused. Add one egress rule
  to its `networkpolicy.yaml` per `depends_on` entry.
- `overlays/<env>/`: `namespace.yaml` (PSS labels), `default-deny.yaml`, the image digest and
  the replica patches. The all-zero digest is a PLACEHOLDER: the release pipeline writes the
  real one; never a tag.
- `K8S_VERSION`: the one place the minor lives (kubeconform, schema dir, PSS label). The check
  fails when EOL is within 60 days.

## HOW TO BUMP Kubernetes

1. Edit `K8S_VERSION` (`version`, `eol`).
2. Vendor `v<version>-standalone-strict/<kind>-<apiversion>.json` from
   `yannh/kubernetes-json-schema` for the kinds in use, regenerate `schemas/schemas.sha256`
   (`shasum -a 256 v<version>-standalone-strict/*.json`), delete the old directory.
3. Change `pod-security.kubernetes.io/*-version` in each `overlays/*/namespace.yaml` to `v<minor>`.
4. `make verify`.

## HOW TO BUMP a tool

Resolve the new tag's index digest with `docker buildx imagetools inspect <image>:<tag>`, write
`tag@sha256:...` in `tools.lock`. Only releases at least 7 days old.

## Optional: kind smoke (not a gate)

`scripts/infra-kubernetes-live.sh kind` creates a kind cluster on `kindest/node:v<version>` and
server-side dry-runs the dev overlay, which runs real PSS admission. It needs `kind` and
`kubectl`, pulls a ~1 GB node image and does not fit a 2 minute budget on a cold cache, so it
is not in `make verify`. The other arguments of that script prove each gate RED on one mutation.

## Not provable here

CNI enforcement of NetworkPolicy, real PSS admission on the target cluster, HPA under load,
PDB behaviour in a drain, ingress/LB, RBAC on the real cluster, image signature checks at
admission, GitOps reconcile (Flux or Argo CD consume `overlays/<env>` directly; no GitOps
objects are shipped).
