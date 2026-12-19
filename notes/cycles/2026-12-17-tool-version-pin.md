# 2026-12-17 -- tool version pin (p376)

FINDING: secret-rules-selftest gave different verdicts with brew gitleaks 8.30.1 and the CI pin 8.21.2 (8.30.1 decodes base64 by default and
has a broader generic-api-key rule): mutants survived locally and an author saw a false green. Any suite that runs whatever version of a
tool is on PATH is non-deterministic.

## What landed
- `scripts/pinned-tool.sh <gitleaks|actionlint|shellcheck>`: prints a binary AT the pin (benchmarks/tool-pins.tsv), searching an override env var
  (`$GITLEAKS`, ...), every PATH dir, GOPATH/bin, `$PINNED_TOOLS_DIR`. rc 2 = present but wrong version (loud: pin, found, how to get it), rc 3 = absent.
  Never another version. A `go install` build (no ldflags) is read from its build info.
- `scripts/pinned-tool-lint.sh` (gate `pinned-tool-lint`, `benchmarks/pinned-tool-allow.tsv`, selftest `pinned-tool-lint-selftest.sh`, 125 cases):
  a bare-name call of a pinned tool in scripts/ or the Makefile is RED unless an allowlist row explains it; a stale row is RED. prod-new/** is not scanned.
- `shellcheck` 0.10.0 added to tool-pins.tsv + a detector (pr.yaml `ver=v0.10.0`); it had a CI pin but no row.

## Existing suites edited (resolution only, no assertion changed) -- for the owners
- `scripts/tests/secret-rules-selftest.sh`: gitleaks via the helper (absent -> the existing SKIP/REQUIRE_GITLEAKS; wrong version -> FAIL).
- `scripts/tests/monorepo-root-ci-selftest.sh`: actionlint via the helper (wrong version -> exit 1; absent -> the existing SKIP).
- `scripts/tests/service-python-gates-selftest.sh`: actionlint via the helper (wrong version -> one FAIL; absent -> the existing skip).
- `Makefile` target `actionlint`: resolves through the helper (the `actionlint@v1.7.12` hint text kept for tool-pins-check).

## Left on the allowlist, with reasons
- shellcheck callers (lint-parallel + its selftest's fake, doctor, prepush-guard): their verdicts are version-keyed or presence probes, and the CI pin 0.10.0 is
  not installable on a dev machine (brew has 0.11.0). Follow-up: a local pinned shellcheck, then move them.
- `scripts/artifact-secret-scan.sh` and its selftest: another branch owns them; migrate to the helper there (their `GL=` line is the same bug).
- doctor.sh: diagnostic, compares versions on purpose.
