# 2026-12-13 make doctor

Pushes from a Mac were blocked repeatedly by environment gaps found one at a time (PyYAML missing and `PYTHONPATH` ignored by
`python3 -I`; no shellcheck/actionlint/strace; BSD userland; idle ssh dropping long guard pushes; hooks not installed).
`make doctor` (`scripts/doctor.sh`) is the read-only report: one line per item, OK / MISSING / WARN, plus the exact fix command.
Required (exit 1 when MISSING): python3 + PyYAML under `-I`, shellcheck, actionlint and gitleaks at the CI pins (read from
`.github/workflows/pr.yaml`), go >= `prod-new/template/go.mod`, hooks. Informational: docker, strace, BSD/GNU, gh auth, ssh keepalive.
Selftest: `scripts/tests/doctor-selftest.sh` (fake PATH, each item present and missing). Mutants run via `DOCTOR_SCRIPT=<copy>`, all RED:
drop `-I` from the PyYAML probe; exit 0 on missing; skip the gitleaks version compare; hooks always OK; strace as required; skip the go compare.
