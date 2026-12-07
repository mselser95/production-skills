# unit.mk -- this unit's targets: restore, format, build, test, test-architecture, mutate, audit, relock, repin, image.
# Each prints ONE final line `<target>: ok`, which a failing target never prints.
.PHONY: restore format build test test-architecture canary mutate audit relock repin image
.NOTPARALLEL:

SLN := Svc.slnx
IMAGE ?= svc:dev

# Locked mode is also on in Directory.Build.props: a drifted lock file fails the restore.
restore:
	$(IN) dotnet restore $(SLN) --locked-mode
	$(IN) dotnet tool restore
	@echo "restore: ok (locked mode)"

format:
	$(IN) dotnet format $(SLN) --verify-no-changes --no-restore
	@echo "format: ok"

build:
	$(IN) dotnet build $(SLN) -c Release --no-restore -warnaserror
	@echo "build: ok (warnings are errors)"

# The verdict is not the console: the parent (this recipe, on the host) reads the TRX report the run wrote, requires every test
# the sources declare to be in it, passed, none skipped (rule `results`), and the run's own exit status must have been 0.
# The TRX is written by the vstest host inside the container, the same process tree as the tests: it is NOT sealed. The parent
# therefore cross-checks it against the console summary it captured itself (this pipe) and the exit status (pipefail), and the
# run mounts src/ and the build output READ-ONLY (IN_DOTNET_RO_BUILD) so a test cannot write what a later lane builds or imports.
test:
	rm -rf .cache/results; mkdir -p .cache/results
	set -o pipefail; IN_DOTNET_RO_BUILD=1 $(IN) dotnet test $(SLN) -c Release --no-build --no-restore --logger "trx;LogFileName=results.trx" --results-directory .cache/results | tee .cache/results/console.txt
	$(UNIT_DIR)gates/unit-check.sh --only results --trx .cache/results/results.trx --console .cache/results/console.txt
	@echo "test: ok"

test-architecture:
	IN_DOTNET_RO_BUILD=1 $(IN) dotnet test tests/Svc.Tests/Svc.Tests.csproj -c Release --no-build --no-restore --filter "FullyQualifiedName~Svc.Tests.Architecture"
	@echo "test-architecture: ok"

# The canary: the suite is run on a private copy whose core carries one pinned breaking edit and must FAIL.
canary:
	$(IN) bash gates/canary.sh
	@echo "canary: ok"

# Mutation testing of the two zones that hold decisions; each run breaks below its threshold.
mutate:
	$(IN) sh -c 'cd tests/Svc.Tests && dotnet tool run dotnet-stryker -f stryker-core.json && dotnet tool run dotnet-stryker -f stryker-orchestration.json'
	@echo "mutate: ok (stryker break thresholds held)"

audit:
	$(IN) gates/audit.sh
	@echo "audit: ok"

# The ONLY target allowed to rewrite lock files: after a deliberate dependency change.
relock:
	$(IN) dotnet restore $(SLN) -p:RestoreLockedMode=false --force-evaluate
	@echo "relock: ok (commit the packages.lock.json files)"

# After a deliberate change to pinned infrastructure (Makefile, Dockerfile, workflow, gates, props, configs):
# recompute the pins in gates/unit-check.sh and print every pin that moved, so the reviewer sees them.
repin:
	$(UNIT_DIR)gates/unit-check.sh --repin
	@echo "repin: ok (review the pin diff above and commit gates/unit-check.sh)"

image:
	docker build --build-arg SDK_IMAGE="$$(sed -n 's/^SDK_IMAGE=//p' image.lock)" --build-arg RUNTIME_IMAGE="$$(sed -n 's/^RUNTIME_IMAGE=//p' image.lock)" -t $(IMAGE) .
	@echo "image: ok"
