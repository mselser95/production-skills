# Research: infra-kubernetes (unit kind infra, language kubernetes, path deploy/k8s)

Date 2026-12-04. Fetched = read this session; UNVERIFIED = from memory or not reachable.

## 1. Sources
- https://kubernetes.io/releases/ (fetched): supported minors and EOL. Took the version pin.
- https://kubernetes.io/docs/concepts/security/pod-security-standards/ (fetched, first 100k chars only; the Restricted
  section was cut off): Restricted = Baseline plus volume allowlist (no hostPath), allowPrivilegeEscalation=false,
  runAsNonRoot=true, runAsUser != 0, seccompProfile RuntimeDefault|Localhost, capabilities.drop ALL (add only
  NET_BIND_SERVICE). Field list is UNVERIFIED against the page text; matches known docs.
- https://kubernetes.io/docs/concepts/security/security-checklist/ (fetched, first 100k chars): default-deny network
  policy per namespace, ingress+egress policies on all workloads, filter 169.254.169.254, PSS enforced in every
  namespace, memory limit >= request, seccomp on, RBAC least privilege. Took the checklist as the gate rubric.
- https://github.com/yannh/kubeconform README (fetched): `-strict`, `-schema-location` (repeatable, local paths ok,
  templated), `-ignore-missing-schemas`, `-kubernetes-version`, `-summary`, `-cache`. Default schemas come from
  yannh/kubernetes-json-schema, layout `v<ver>-standalone-strict/<kind>-<apiversion>.json`. CRDs: datreeio/CRDs-catalog.
- GitHub release APIs (fetched) for tool versions, below.
- NOT fetched (UNVERIFIED, cited from memory): NSA/CISA Kubernetes Hardening Guide v1.2 (Aug 2022); CIS Kubernetes
  Benchmark (cluster-level, mostly out of scope for manifests; section 5 "Policies" maps to manifests); OWASP Kubernetes
  Top 10 (2022: K01 insecure workload configs, K02 supply chain, K03 overly permissive RBAC, K04 policy enforcement,
  K05 logging, K06 broken auth, K07 network segmentation, K08 secrets, K09 misconfigured cluster components,
  K10 outdated components); k8s docs "Configuration best practices" (labels, no naked Pods, explicit Service/probes).
  The gates below should cite these ids in their message text; verify each URL before the module ships.
- Kyverno docs host did not resolve from the fetcher (docs.kyverno.io ENOTFOUND). CLI usage UNVERIFIED.

## 2. Pinned versions
| thing | version | date | note |
|---|---|---|---|
| Kubernetes target | **1.36** (1.36.7) | patch 2026-11-25 | EOL 2027-06-28 (~7 months). 1.37.3 EOL 2027-10-28; 1.35.11 EOL 2027-02-28 |
| kustomize | v5.8.3 | 2026-10-08 | kubectl-bundled version differs; use standalone binary |
| kubeconform | v0.8.0 | 2026-06-04 | static Go binary, linux amd64/arm64 assets + CHECKSUMS |
| kube-linter | v0.8.3 | 2026-03-10 | |
| trivy | v0.77.0 | 2026-12-01 | image `ghcr.io/aquasecurity/trivy`; use `trivy config` (misconfig); minimum-release-age rule: 0.77.0 is 3 days old, pin v0.71.1 (2026-10-06) instead |
| conftest | v0.71.1 | 2026-10-06 | (conftest, OPA/Rego) |
| kyverno CLI | v1.20.0 | 2026-11-12 | optional |
| kube-score | v1.20.0 | 2025-04-28 | stale, 7 months no release |
| polaris | v10.2.7 | 2026-11-25 | |
| kind | v0.33.0 | 2026-08-26 | default node image kindest/node:v1.37.0@sha256:a1ed56cf...80ae5 (digest fetched); for 1.36 use kindest/node:v1.36.x, digest: to be pinned |

Pin choice: target 1.36 not 1.37: 1.37 is the newest and cluster providers lag; 1.36 gives the longest support among
minors that managed clouds commonly offer. Record the minor in `deploy/k8s/K8S_VERSION` and feed it to kubeconform
(`-kubernetes-version 1.36.0`) and kind. Rule: gate fails when EOL date is within 60 days (lookup is NOT provable
offline; keep EOL date in a pinned file and compare against `date`).
Container images: tool binaries are downloaded by version+sha256 from the CHECKSUMS asset (kubeconform) or run via
official images pinned by digest: digest: to be pinned for every image.

## 3. Kustomize vs Helm (recommendation: Kustomize)
- Template emits `deploy/k8s/base/<service>/` plus `overlays/{dev,staging,prod}`. Reasons: (a) output is plain YAML, so
  every gate (kubeconform, kube-linter, conftest, trivy) reads `kustomize build` output with no templating layer;
  (b) overlays are patches validated by the schema, no `{{ }}` logic to unit test; (c) built into kubectl, one pinned
  binary; (d) Flux and Argo both consume it natively. Helm only wins when distributing to unknown consumers or
  consuming third-party charts; neither applies to a monorepo's own services. If a chart is needed later, run
  `helm template | same gates`.
- Layout rule: image digest set in overlay via `images:` (name + digest), never a tag. Secrets are not in the repo;
  reference an existing Secret name (external-secrets/sealed-secrets is a pointer only).

## 4. Secure defaults (per-workload base)
Namespace: labels `pod-security.kubernetes.io/enforce=restricted`, `enforce-version=v1.36`, `audit` and `warn` = restricted.
Pod spec:
- `automountServiceAccountToken: false` on pod and a dedicated ServiceAccount (also false).
- `securityContext` pod: runAsNonRoot true, runAsUser/Group fixed >= 10000, fsGroup, seccompProfile RuntimeDefault.
- container: allowPrivilegeEscalation false, readOnlyRootFilesystem true (+emptyDir /tmp), capabilities drop [ALL],
  privileged false; no hostNetwork/hostPID/hostPath.
- resources: requests cpu+memory, memory limit == request (checklist), CPU limit optional (avoid throttling).
- probes: startupProbe (slow boot), readinessProbe, livenessProbe on distinct endpoints; liveness must not check deps.
- PodDisruptionBudget (maxUnavailable 1 or minAvailable), replicas >= 2 in prod, topologySpreadConstraints over
  `topology.kubernetes.io/zone` and `kubernetes.io/hostname` (whenUnsatisfiable ScheduleAnyway on hostname).
- HPA autoscaling/v2 (cpu or custom metric), minReplicas >= PDB-compatible value, with `behavior` for scale-down.
- NetworkPolicy: namespace-wide default-deny (ingress+egress, `podSelector: {}`), then explicit allows: DNS egress to
  kube-dns, ingress from the gateway namespace, egress to named dependencies (db/cache/broker units). Block
  169.254.169.254 (ipBlock except). Needs a CNI that enforces policy (UNVERIFIED per cluster; kind default CNI does not).
- image: `repo@sha256:...`, imagePullPolicy IfNotPresent, no `latest`. Labels app.kubernetes.io/{name,instance,part-of,version}.
- terminationGracePeriodSeconds + preStop sleep; `revisionHistoryLimit`; Deployment strategy maxUnavailable 0.

## 5. Gate selection
Order inside `make check-fast` (all offline, under 30 s):
1. `kustomize build overlays/<env>` for every overlay; exit non-zero; output kept in a tmp dir. Catches broken refs/patches.
2. **kubeconform** `-strict -summary -kubernetes-version 1.36.0 -schema-location <vendored dir> -schema-location
   <vendored crd dir>`; NOT `-ignore-missing-schemas` (that makes an unknown kind pass vacuously; if a CRD is used it
   must be vendored). Offline: vendor `v1.36.0-standalone-strict` from yannh/kubernetes-json-schema into
   `deploy/k8s/schemas/` with a sha256 manifest checked by the gate (the schema repo is a third-party mirror;
   alternative is generating from `kubectl`'s openapi, UNVERIFIED). Caught: unknown field, wrong type, typo'd key.
3. **kube-linter** v0.8.3 (pick). Reasons: one static binary, offline, active, config in YAML, builtin checks cover
   run-as-non-root, read-only-root-fs, drop-net-raw/ALL caps, no-latest, requests/limits, liveness/readiness, PDB,
   default-deny-network-policy-absent (`no-network-policy`), host-network, service-account token, with custom check
   support. Config `.kube-linter.yaml` with `addAllBuiltIn: true` and an explicit, justified exclude list.
   Rejected: kube-score (no release since 2025-04, fewer checks, no custom checks); Polaris (v10.2.7 is fine and has
   good exemptions, but doubles kube-linter's coverage and ships a dashboard we do not need; keep as optional).
4. **conftest** v0.71.1 with Rego policies in `deploy/k8s/policy/` for rules kube-linter cannot express: image must be
   `@sha256:`; namespace has PSS restricted labels; every workload namespace has a default-deny NetworkPolicy; every
   Deployment has an HPA or an explicit `# no-hpa:` annotation; PDB exists when replicas > 1; no Secret with inline
   `data`; each base corresponds to a unit in repo.yaml. Policy unit tests via `conftest verify` (rego `_test`).
   Kyverno CLI: not chosen as the primary because CEL/Rego duplicates; pick conftest (one pinned binary, `verify` for
   tests). Kyverno only if the target clusters run Kyverno admission and we want identical policies (then add
   `kyverno apply`; UNVERIFIED flags).
5. **trivy config** (pinned, v0.71.1 given release-age rule) on the rendered output: HIGH,CRITICAL, `--exit-code 1`,
   `--skip-check-update` / vendored checks bundle for offline (offline bundle path UNVERIFIED; first run downloads the
   checks OCI bundle, so pin and cache it or move to the slower tier).
6. Optional **kind smoke** (slow tier, `make verify`, not check-fast): `kind create cluster --image kindest/node:v1.36.x@sha256`
   then `kubectl apply --dry-run=server` of each overlay, plus a real apply of dev overlay in a PSS-restricted namespace
   and `kubectl rollout status --timeout=60s`. Needs docker-in-docker or host socket: feasible in about 60-90 s with a
   pre-pulled node image, but it is NOT hermetic (pulls ~1 GB) and breaks the 2-min budget on a cold cache. The
   server-side dry-run alone proves PSS admission rejects a bad pod, which is the valuable part.
7. Not gates, pointers: GitOps (Flux vs Argo CD): either consumes `overlays/<env>` directly; Flux (Kustomization CRD,
   no UI, pull-based, smaller footprint) is the natural fit to Kustomize, Argo adds a UI and ApplicationSets. Template
   emits no GitOps objects; document as a follow-up.

## 6. Standards -> implication
- NSA/CISA hardening guide: non-root, immutable fs, network segmentation, resource limits, secrets handling -> sections 4/5.
- CIS Benchmark section 5 (policies): maps to PSS restricted + default-deny + no default SA; control-plane sections are
  cluster-operator, out of scope (see section 8).
- OWASP K8s Top 10: K01 (workload config) -> kube-linter/conftest; K02 (supply chain) -> digest pin; K03 RBAC -> a
  conftest rule: no ClusterRole with `*`, no cluster-admin binding; K07 -> NetworkPolicy; K08 -> no inline secrets.
- Config best practices / Security checklist (fetched, above) -> rubric.

## 7. Tie to service units
repo.yaml units (kind service, optional `port`, `health_path`, `depends_on`) generate one base per service:
`deploy/k8s/base/<unit>/{kustomization,deployment,service,serviceaccount,pdb,hpa,networkpolicy}.yaml`. `depends_on`
becomes explicit egress NetworkPolicy rules; `health_path` feeds the probes; a unit of kind database/cache/broker
gets only the egress allow target, not a Deployment (stateful ones are managed outside; StatefulSet template is a
non-goal). Gate: conftest rule "every service unit has a base and every base has a unit" (both directions).

## 8. Proposed layout (file : gate : mutation -> RED)
- deploy/k8s/K8S_VERSION : drift gate vs kubeconform arg and kind image : change minor in one place only.
- deploy/k8s/base/<svc>/deployment.yaml : kubeconform, kube-linter, conftest, trivy : delete readOnlyRootFilesystem; use tag; add `foo:` field (strict).
- base/<svc>/service.yaml : kubeconform, conftest(selector matches pod labels) : mismatch selector label.
- base/<svc>/serviceaccount.yaml : kube-linter : automount true.
- base/<svc>/pdb.yaml : conftest : delete file with replicas 3.
- base/<svc>/hpa.yaml : kubeconform, conftest : minReplicas 0 / delete.
- base/<svc>/networkpolicy.yaml : conftest : remove DNS allow or egress allow for a depends_on.
- base/namespace.yaml (+default-deny NetworkPolicy) : conftest : drop `enforce=restricted` label; drop default-deny.
- overlays/<env>/kustomization.yaml : kustomize build, conftest digest rule : replica patch referencing a missing target; tag instead of digest.
- schemas/ + schemas.sha256 : checksum gate : edit one schema byte.
- policy/*.rego + policy/*_test.rego : `conftest verify` : invert a rule; the test must go RED.
- .kube-linter.yaml : self-test: exclude list may only contain ids with a written reason : add an unjustified exclude.
- scripts/k8s-check.sh and scripts/tests/k8s-selftest.sh : each gate mutated on a copy of the tree, assert non-zero.
- tools.lock (versions + sha256 of binaries or image digests) : lock gate : stale digest/unpinned version.

## 9. NOT provable locally
- Real CNI enforcement of NetworkPolicy, real PSS admission on the target cluster version (kind approximates it),
  HPA behaviour under load (needs metrics-server), PDB behaviour in node drains, cloud LB/ingress, RBAC on the
  real cluster, secrets backend, CIS control-plane/kubelet checks (kube-bench needs the nodes), image signature
  verification at admission, GitOps reconcile. Trivy checks bundle offline use and conftest/kyverno flags UNVERIFIED.
