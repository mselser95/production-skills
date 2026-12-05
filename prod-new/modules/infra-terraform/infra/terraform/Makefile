# infra/terraform: every tool runs in a pinned container (image.lock), never from the host.
# TF_BIN=tofu (default, OpenTofu, MPL 2.0) or terraform (BSL 1.1); the HCL is the same for both.
SHELL := /bin/bash
TF_BIN ?= tofu
lock = $(shell sed -n 's/^$(1) = //p' image.lock)
ifeq ($(TF_BIN),tofu)
TF_IMAGE := $(call lock,tofu.image)
else
TF_IMAGE := $(call lock,terraform.image)
endif
TFLINT_IMAGE   := $(call lock,tflint.image)
TRIVY_IMAGE    := $(call lock,trivy.image)
DOCS_IMAGE     := $(call lock,terraform_docs.image)
CONFTEST_IMAGE := $(call lock,conftest.image)

ENVS := example bootstrap
MODULES := sqs-queue state-backend

# Writes only .cache/ and .terraform/ dirs. The provider download (registry) happens on first init and is verified
# against .terraform.lock.hcl. Nothing here needs a cloud account.
DOCKER = docker run --rm --init --cpus 1 --pids-limit 800 --user $$(id -u):$$(id -g) \
  -e HOME=/tmp -e TF_PLUGIN_CACHE_DIR=/work/.cache/plugins -e TF_IN_AUTOMATION=1 \
  -e AWS_EC2_METADATA_DISABLED=true -v "$(CURDIR)":/work -w /work
TF = $(DOCKER) --entrypoint $(TF_BIN) $(TF_IMAGE)
T = timeout 600

.PHONY: check-fast verify test validate lint trivy docs conftest plan-json init
check-fast: ## static invariants (hermetic) + fmt
	bash ../../scripts/infra-terraform-check.sh
	@mkdir -p .cache/plugins
	$(T) $(TF) fmt -check -recursive -diff

init:
	@mkdir -p .cache/plugins
	@for e in $(ENVS); do $(T) $(TF) -chdir=envs/$$e init -backend=false -input=false -lockfile=readonly >/dev/null || exit 1; done

validate: init
	@for e in $(ENVS); do $(T) $(TF) -chdir=envs/$$e validate || exit 1; done

lint:
	@mkdir -p .cache/tflint
	$(T) $(DOCKER) -e GITHUB_TOKEN -e TFLINT_PLUGIN_DIR=/work/.cache/tflint $(TFLINT_IMAGE) --init --config=/work/.tflint.hcl
	$(T) $(DOCKER) -e GITHUB_TOKEN -e TFLINT_PLUGIN_DIR=/work/.cache/tflint $(TFLINT_IMAGE) --recursive --config=/work/.tflint.hcl

trivy:
	@mkdir -p .cache/trivy
	$(T) $(DOCKER) -e TRIVY_CACHE_DIR=/work/.cache/trivy $(TRIVY_IMAGE) config --config .trivy.yaml .

docs:
	@for d in modules/*; do $(T) $(DOCKER) $(DOCS_IMAGE) --config /work/.terraform-docs.yml --output-check $$d || exit 1; done

plan-json: ## offline plan (no API call, no backend) rendered as JSON for conftest. The provider insists on SOME credential
	## source even with every skip flag, so it gets the literal placeholder `offline`; no request is ever signed or sent.
	@mkdir -p .cache/plugins
	$(T) $(DOCKER) -e AWS_ACCESS_KEY_ID=offline -e AWS_SECRET_ACCESS_KEY=offline --entrypoint sh $(TF_IMAGE) -c 'mkdir /tmp/w && cp -R envs modules /tmp/w/ && cd /tmp/w/envs/example && rm -rf .terraform backend.tf && $(TF_BIN) init -input=false -lockfile=readonly >&2 && $(TF_BIN) plan -refresh=false -lock=false -input=false -var offline=true -out=/tmp/p.tfplan >&2 && $(TF_BIN) show -json /tmp/p.tfplan' > .cache/plan.json
	@test -s .cache/plan.json

conftest: plan-json
	$(T) $(DOCKER) $(CONFTEST_IMAGE) verify -p policy
	$(T) $(DOCKER) $(CONFTEST_IMAGE) test -p policy .cache/plan.json

verify: check-fast validate lint trivy docs conftest ## all real validators over the files

test: init ## module tests with mock_provider: no credentials, then the hermetic selftest
	@for m in $(MODULES); do cp envs/example/.terraform.lock.hcl modules/$$m/ && $(T) $(TF) -chdir=modules/$$m init -backend=false -input=false -lockfile=readonly >/dev/null && $(T) $(TF) -chdir=modules/$$m test; rc=$$?; /bin/rm -f modules/$$m/errored_test.tfstate; [ $$rc = 0 ] || exit 1; done
	bash ../../scripts/tests/infra-terraform-selftest.sh
