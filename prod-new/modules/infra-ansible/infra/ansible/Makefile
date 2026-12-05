# Gate entry points for the Ansible unit. Every tool runs in the pinned control image (`make image`);
# the host needs docker and bash only. Run from this directory or with `make -C infra/ansible`.
SHELL := /usr/bin/env bash
UNIT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
IMAGE := infra-ansible-tools:local
SCRIPTS := $(firstword $(wildcard $(UNIT)/../../scripts $(UNIT)/../scripts))
# Read-only mount, non-root, bounded: the lint lanes never write into the tree.
RUN := docker run --rm --init --cpus 1 --memory 1g --pids-limit 800 -v "$(UNIT)":/work:ro \
	-e ANSIBLE_CONFIG=/work/ansible.cfg -w /work $(IMAGE)
# The idempotence run must be root inside a throwaway container (it edits /etc), with a minimal capability set.
RUN_ROOT := docker run --rm --init --cpus 1 --memory 1g --pids-limit 800 --user 0 --cap-drop ALL \
	--cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER --cap-add SETUID --cap-add SETGID --cap-add KILL \
	--cap-add AUDIT_WRITE -v "$(UNIT)":/work:ro -e ANSIBLE_CONFIG=/work/ansible.cfg -w /work $(IMAGE)
ENVS := dev staging prod ci

.PHONY: image static yamllint lint syntax inventories lock-check check-fast verify test
.DEFAULT_GOAL := check-fast

image:
	docker build -q -t $(IMAGE) "$(UNIT)"

static:
	bash "$(SCRIPTS)/infra-ansible-check.sh" "$(UNIT)"

yamllint: image
	$(RUN) yamllint -s .

lint: image
	$(RUN) ansible-lint

syntax: image
	@$(RUN) bash -c 'for e in $(ENVS); do ansible-playbook --syntax-check -i inventories/$$e playbooks/site.yml >/dev/null || exit 1; done'
	@echo "syntax-check: ok ($(ENVS))"

check-fast: static yamllint lint syntax
	@echo "check-fast: ok (static, yamllint, ansible-lint production, syntax-check)"

inventories: image
	@$(RUN) bash -c 'for e in $(ENVS); do ansible-inventory -i inventories/$$e --list >/dev/null || exit 1; done'
	@echo "inventories: ok ($(ENVS))"

# uv.lock must match pyproject.toml: `uv lock --check` inside the image's uv.
lock-check: image
	docker run --rm --init --cpus 1 --memory 1g -v "$(UNIT)":/src:ro -w /tmp --entrypoint bash $(IMAGE) \
		-c 'cp /src/pyproject.toml /src/uv.lock . && uv lock --check'

verify: check-fast inventories lock-check
	@echo "verify: ok (check-fast, inventories, lock-check)"

test: image
	$(RUN_ROOT) bash ci/idempotence.sh run playbooks/site.yml inventories/ci
