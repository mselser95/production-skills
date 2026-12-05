# deploy/k8s: Kustomize base + overlays, gated offline. Every tool runs in the image
# pinned by digest in tools.lock; the only network use is pulling those images once.
# check-fast = static -> kustomize build -> kubeconform -> kube-linter -> conftest -> trivy
# test       = conftest verify (the rego unit tests)
# verify     = check-fast + test (kind smoke is the optional live script, see README)
.DEFAULT_GOAL := check-fast
include tools.lock

K8S_VERSION := $(shell sed -n 's/^version = //p' K8S_VERSION)
OVERLAYS    := $(notdir $(patsubst %/,%,$(dir $(wildcard overlays/*/kustomization.yaml))))
REPO_YAML   ?= $(firstword $(wildcard ../../repo.yaml) testdata/repo.yaml)
OUT         := out
UID_GID     := $(shell id -u):$(shell id -g)
CHECK       := $(firstword $(wildcard ../../scripts/infra-kubernetes-check.sh ../scripts/infra-kubernetes-check.sh))
# --network none: the gates read local files only. 1 cpu, bounded pids, non-root, auto-removed.
RUN = timeout 120 docker run --rm --init --cpus 1 --pids-limit 800 --user $(UID_GID) --network none
K8S_MOUNT = -v "$(CURDIR)":/k8s:ro

.PHONY: check-fast static build rendered schema lint policy scan test verify clean
check-fast: static build schema lint policy scan
	@echo "OK infra-kubernetes check-fast ($(OVERLAYS))"

static:
	@bash "$(CHECK)" "$(CURDIR)"

build:
	@mkdir -p $(OUT)
	@for o in $(OVERLAYS); do \
	  $(RUN) --platform linux/amd64 $(K8S_MOUNT) $(KUSTOMIZE_IMAGE) build /k8s/overlays/$$o > $(OUT)/$$o.yaml \
	    || { echo "FAIL kustomize build overlays/$$o"; exit 1; }; \
	done

# The linters exit 0 on an empty directory: refuse to run them over nothing.
rendered:
	@for o in $(OVERLAYS); do test -s $(OUT)/$$o.yaml || { echo "FAIL no rendered output for overlays/$$o (run make build)"; exit 1; }; done

# .placeholder-data/data.json (outside out/: the linters scan out/) tells the policy whether base/example is the only base (placeholder digest allowed).
	@mkdir -p .placeholder-data
	@if [ "$$(ls base)" = example ]; then echo '{"allow_placeholder_digest": true}'; else echo '{"allow_placeholder_digest": false}'; fi > .placeholder-data/data.json

# -strict: unknown fields fail. No missing-schema escape flag: a kind without a vendored schema FAILS.
schema: rendered
	@$(RUN) $(K8S_MOUNT) -v "$(CURDIR)/$(OUT)":/out:ro $(KUBECONFORM_IMAGE) -strict -summary \
	  -kubernetes-version $(K8S_VERSION) \
	  -schema-location '/k8s/schemas/{{ .NormalizedKubernetesVersion }}-standalone-strict/{{ .ResourceKind }}{{ .KindSuffix }}.json' \
	  /out

lint: rendered
	@$(RUN) $(K8S_MOUNT) -v "$(CURDIR)/$(OUT)":/out:ro $(KUBE_LINTER_IMAGE) lint --config /k8s/.kube-linter.yaml /out

policy: rendered
	@for o in $(OVERLAYS); do \
	  $(RUN) $(K8S_MOUNT) -v "$(CURDIR)/$(OUT)":/out:ro $(CONFTEST_IMAGE) test --combine \
	    --policy /k8s/policy/workload --data /k8s/.placeholder-data/data.json /out/$$o.yaml || exit 1; \
	done
	@$(RUN) $(K8S_MOUNT) -v "$(abspath $(REPO_YAML))":/repo.yaml:ro $(CONFTEST_IMAGE) test --combine \
	  --policy /k8s/policy/bases --namespace bases --data /repo.yaml $(addprefix /k8s/,$(shell find base -name kustomization.yaml | sort))

# Offline: --skip-check-update uses the checks embedded in the binary; no DB download.
scan: rendered
	@$(RUN) -e HOME=/tmp --tmpfs /tmp -v "$(CURDIR)/$(OUT)":/out:ro $(TRIVY_IMAGE) config \
	  --skip-check-update --exit-code 1 --severity HIGH,CRITICAL --quiet /out

test:
	@$(RUN) $(K8S_MOUNT) $(CONFTEST_IMAGE) verify --policy /k8s/policy/workload
	@$(RUN) $(K8S_MOUNT) $(CONFTEST_IMAGE) verify --policy /k8s/policy/bases

verify: check-fast test

clean:
	rm -rf $(OUT)
