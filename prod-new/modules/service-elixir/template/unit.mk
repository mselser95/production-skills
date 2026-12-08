# unit.mk -- this unit's lane and tool targets. The entry points production.yaml names (`check-fast`,
# `verify`) are in the Makefile that includes this file. Each target prints ONE final line
# `<target>: ok`, which a failing target never prints. No recipe line starts with `-` or ends in `|| true`.
.PHONY: fmt fmt-check compile lock-check architecture test sbom audit lock-write offline-test image deps
.NOTPARALLEL:

OFFLINE := ELIXIR_OFFLINE=1
TESTENV := MIX_ENV=test

# The ONLY online step before check-fast: installs Hex and rebar3 (checked against image.lock), fetches every locked
# package and compiles the dependencies. It runs no contributor test. check-fast then runs offline.
deps:
	$(IN) sh gates/deps.sh
	@echo "deps: ok"

fmt:
	$(IN) mix format
	@echo "fmt: ok"

fmt-check:
	$(OFFLINE) $(TESTENV) $(IN) mix format --check-formatted
	@echo "fmt-check: ok"

# a compile warning is a failed build (also set in mix.exs elixirc_options); --force recompiles every file
compile:
	$(OFFLINE) $(TESTENV) $(IN) mix compile --force --warnings-as-errors
	@echo "compile: ok"

# mix.lock agrees with mix.exs: a dependency edited without re-locking, or a lock that would change, fails
lock-check:
	$(OFFLINE) $(TESTENV) $(IN) mix deps.get --check-locked
	@echo "lock-check: ok"

# the architecture rules read the compiled modules; the cycle check is mix's own xref
architecture:
	$(OFFLINE) $(TESTENV) $(IN) mix xref graph --format cycles --fail-above 0
	$(OFFLINE) $(TESTENV) $(IN) mix test test/architecture
	@echo "architecture: ok"

# every unit and property test. A suite that ran nothing, or skipped, excluded or set aside a test, is refused: the
# verdict is the runner's own summary line, read once the runner exited 0.
test:
	@out="$$(mktemp)" && $(OFFLINE) $(TESTENV) $(IN) mix test --warnings-as-errors >"$$out" 2>&1; rc=$$?; cat "$$out"; \
	  if [ $$rc -eq 0 ] && ! grep -Eq '^Result: [1-9][0-9]* passed \([0-9]+ properties, [0-9]+ tests\)$$' "$$out"; then echo "test: the runner's summary is not 'N passed' with nothing skipped or excluded" >&2; rc=1; fi; \
	  rm -f "$$out"; exit $$rc
	@echo "test: ok"

# SBOM (CycloneDX JSON) of the locked dependencies, written to bom.json (git-ignored); offline, no vendor terms
sbom:
	$(OFFLINE) $(IN) mix sbom.cyclonedx --output bom.json
	@echo "sbom: ok"

# Re-resolve and rewrite mix.lock. The ONLY target allowed to change it; review the diff like code. Needs the network.
lock-write:
	$(IN) sh -c 'mix deps.unlock --all && mix deps.get'
	@echo "lock-write: ok"

# Offline proof: with the dependencies already cached from the lock, the whole check runs with no network at all.
offline-test:
	$(OFFLINE) $(TESTENV) $(IN) sh -c 'mix format --check-formatted && mix compile --force --warnings-as-errors && mix test --warnings-as-errors'
	@echo "offline-test: ok"

# The dependency audit: osv-scanner reads mix.lock (network; fails closed).
audit:
	docker run --rm --cpus 1 --memory 1g -v "$(abspath $(UNIT_DIR)):/src:ro" "$$(sed -n 's/^OSV_IMAGE=//p' $(UNIT_DIR)image.lock)" scan source --lockfile=/src/mix.lock
	@echo "audit: ok"

image:
	docker build --build-arg ELIXIR_IMAGE="$$(sed -n 's/^ELIXIR_IMAGE=//p' $(UNIT_DIR)image.lock)" --build-arg RUNTIME_IMAGE="$$(sed -n 's/^RUNTIME_IMAGE=//p' $(UNIT_DIR)image.lock)" -t <SERVICE>:dev $(UNIT_DIR)
	@echo "image: ok"
