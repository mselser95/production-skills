# unit.mk -- this unit's lane and tool targets: lint, fmt, typecheck, test, architecture,
# native-run, audit. The entry points production.yaml's consumers use (`check-fast`, `verify`, `test`)
# are in the Makefile that includes this file. Each target prints ONE final line `<target>: ok`,
# which a failing target never prints. No recipe line starts with `-` or ends in `|| true`.
.PHONY: lint fmt typecheck test test-unit test-contract test-architecture architecture \
        native-run audit live lock-check test-lanes-cover
.NOTPARALLEL:

INSTALL := pnpm install --frozen-lockfile --ignore-scripts --ignore-pnpmfile --reporter=silent

lint:
	$(IN) sh -c '$(INSTALL) && pnpm run lint && pnpm run format:check'
	@echo "lint: ok"

fmt:
	IN_NODE_WRITABLE=1 IN_NODE_WRITEBACK='src tests' $(IN) sh -c '$(INSTALL) && pnpm exec eslint . --fix && pnpm run format'

typecheck:
	$(IN) sh -c '$(INSTALL) && pnpm run typecheck'
	@echo "typecheck: ok (tsc 7 --noEmit)"

test:
	$(IN) sh -c '$(INSTALL) && pnpm run test'
	@echo "test: ok"

test-unit:
	$(IN) sh -c '$(INSTALL) && pnpm exec vitest run tests/unit'
	@echo "test-unit: ok"

test-contract:
	$(IN) sh -c '$(INSTALL) && pnpm exec vitest run tests/contract'
	@echo "test-contract: ok"

test-architecture:
	$(IN) sh -c '$(INSTALL) && pnpm exec vitest run tests/architecture'
	@echo "test-architecture: ok"

architecture:
	$(IN) sh -c '$(INSTALL) && pnpm run architecture'
	@echo "architecture: ok"

# Node itself (not tsc, not vitest) must accept every source file: type stripping rejects enums,
# parameter properties and namespaces that tsc alone would let through.
native-run:
	$(IN) sh -c '$(INSTALL) && node gates/native-run.mjs'
	@echo "native-run: ok"

# The lock is current: a frozen install fails on any drift between package.json and pnpm-lock.yaml
# (pnpm never re-resolves with --frozen-lockfile), and the Dockerfile must install from the same lock.
# pnpm TRUSTS the lockfile's transitive edges (pino -> atomic-sleep can be rewritten to another package) and
# never re-checks release age, so gates/lock-verify.py proves every locked name@version, edge, integrity and
# publish time against the registry's own manifests (network; fails closed; no re-resolution, no drift).
lock-check:
	$(IN) sh -c 'pnpm install --frozen-lockfile --ignore-scripts --ignore-pnpmfile --reporter=silent'
	python3 -I -B $(UNIT_DIR)gates/lock-verify.py $(UNIT_DIR)pnpm-lock.yaml $(UNIT_DIR)pnpm-workspace.yaml
	@grep -q -- '--frozen-lockfile' $(UNIT_DIR)Dockerfile
	@echo "lock-check: ok"

# Every test file is in a lane directory (tests/unit, tests/contract, tests/architecture).
test-lanes-cover:
	$(UNIT_DIR)gates/lanes-cover.sh
	@echo "test-lanes-cover: ok"

# The dependency audit: osv-scanner reads pnpm-lock.yaml (network; fails closed).
audit:
	$(UNIT_DIR)gates/audit.sh
	@echo "audit: ok"

# A real process and socket in the pinned image: health, readiness, a write, metrics, SIGTERM drain.
live:
	$(IN) sh -c '$(INSTALL) --prod && node gates/live.mjs'
	@echo "live: ok"
