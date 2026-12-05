# Stack expansion — implementer brief (shared by the 10 module tasks)

You build ONE prod-new module from its research note, `notes/research/<id>.md` in the goal worktree. Also read
`notes/research/BRIEF.md`, which holds the taxonomy, and `notes/brief-machine-rules.md`.

## Write-mask (hard)

ONLY `prod-new/modules/<id>/**` in your own worktree. Do NOT edit the shared registry: monorepo_check.py, the CI
matrix, monorepo-ci.yml, assemble.py, SKILL.md, benchmarks/selftest-weights.tsv, other selftests or the Makefile.
One wiring task does those afterwards, from `notes/research/WIRING-MAP.md`. In your hand-back, say what the wiring
must register for your module: kind, language, path, make targets, and the weight row for your selftest with its
measured seconds.

## Shape (copy from origin/master: prod-new/modules/db-postgres, or service-python for service-node)

- **module.json:** `source "."`, placement, and `units: [{id, kind, language, path}]` exactly as in BRIEF.md's table.
  service-node is a template service like service-python, with SERVICE/OWNER slots.
- **The unit dir:** a Makefile with `check-fast`, `verify` and `test`. Each must work with no cloud account and no
  network beyond pulling pinned images. Each runs its tools in pinned containers, never assuming host installs.
- **Pinning:** versions pinned exactly. Images go in an `image.lock` by digest: RESOLVE the digest yourself with
  `docker buildx imagetools inspect` or `docker pull` + `docker inspect`; never invent one. The minimum release age
  is 7 days, so never pin a release younger than that.
- **Secure defaults:** follow the research note.
- **Stateful modules:** an exporter, `required-metrics.txt`, alert rules plus a promtool rule test, and RUNBOOK.md.
- **Static check:** `scripts/<id>-check.sh`. It is hermetic, needs no docker and runs in seconds. It checks the
  module's own invariants: pins, secure settings present, no secrets in tree, config keys.
- **Selftest:** `prod-new/modules/<id>/scripts/tests/<id>-selftest.sh`. It is hermetic and drives the check against
  the real module files plus fixtures, with ONE MUTATION PER RULE, each RED with a green control. If the module
  ships a live test (a real container up, a real client round-trip, the real linter over the files), add it as
  `scripts/<id>-live.sh`. It is NOT in the hermetic selftest; run it yourself once and report.

## Verify (all in containers, never on the host)

- The tool images run `--rm --init --cpus 1 --pids-limit 800 --user` non-root where the image allows, under `timeout`.
- Run (a) your hermetic selftest in ps-ci:26.04 (`-u 1000`), and (b) the tech's REAL validators and linters over
  your files in their pinned images. Examples: `terraform fmt -check`/`validate`/`test`, tflint, trivy config,
  kubeconform, kube-linter, conftest verify, ansible-lint, molecule if it fits, `nats-server -t`, promtool check
  rules/test rules, mongod/redis/memcached/kafka actually starting with your config, tsc/eslint/tests for node.
- Report each command and its result.
- Clone your worktree into scratch with `git bundle` plus `git diff --binary` (staged). NEVER tar from macOS
  (AppleDouble files).
- Your scratch is `$CLAUDE_JOB_DIR/tmp/m-<id>/`. Remove it, your containers and any image over 500 MB you pulled,
  at the end.
- Facts the research marked UNVERIFIED: verify them by running the tool, or keep them out of the module.

## Commit discipline

Use `git add --` for your files. No commit, no push. HARD CAP 60 tool calls. Hand back ONCE, ≤ 15 lines:
- the files;
- each gate and its result;
- the mutations RED/total;
- the live run;
- the wiring needs;
- NOT VALIDATED;
- `git status --porcelain`;
- that nothing is left behind.

## Lessons from the first 6 Opus reviews (all NO-OK) — apply BEFORE handing back
- Check EFFECTIVE values, not line or token presence. Duplicate keys, a later override, a replace() before a regex, or
  a token elsewhere in the file all dodged checks.
- ALLOWLISTS, not denylists, for roles, actions, principals, volume types and hashes. Normalise forms before matching:
  case, string vs list vs dict, NotX, globs.
- Every live "refused" probe needs a CONTROL that shows the same probe SUCCEEDS when the setting is relaxed.
  Otherwise the probe may pass for an unrelated reason (OpenSSL defaults, a missing client cert, a substring match).
- A gate over a hand-kept list must also fail on an EMPTY or drifting list (overlays, queries, ring members).
- Least privilege for the app identity, proven live: it cannot administer, delete or escalate.
- The selftest must stay under 15 s at --cpus 1. Do not copy the whole tree per mutant; share one control and swap
  only the mutated file.
- Run the CI-pinned gitleaks before handing back. Never put a fake key literal in the tree; build it at run time.
- NEVER `rm` anything outside your own scratch subdir `$CLAUDE_JOB_DIR/tmp/m-<id>/`. The job tmp root is SHARED: it holds the
  pinned gitleaks and the train script. A blanket rm of it was attempted on 2026-12-04 (refused). If a removal is
  refused, report it; do not retry or work around it.
- A section-filter env var (X_ONLY=<rule>) that speeds up the selftest MUST exit 2 on an unknown value, and the
  Makefile must `unexport` it: SQS and Redis both shipped a typo-runs-zero-rules vacuous green (2026-12-04).
- Live servers: a 0600 secret owned by the generating uid is unreadable by a container running as another uid on a
  Linux host; Docker Desktop hides it. Prove readability as the container uid.
- A security-relevant config the tech parses itself (NATS conf, HCL, ACL files) is never validated by OUR re-parse of
  hand-written text: a grammar differential (NATS `#` inside a bare word, 2026-12-04) beats it. Generate it from
  structured data in one canonical form and byte-compare, or ask the tech itself for the effective result.
- Never build `sh -c` strings from repo data (package.json fields, yaml values): validate against a strict regex and
  pass argv. node (packageManager) and kafka (topics -> sh -s as admin) both did it (2026-12-04).
- No shared caches across gate runs (package stores, build caches) unless the writer runs zero repo-controlled code;
  the node store cache took 4 Opus rounds and was removed.
- Pin the RUN SURFACE too, not just the config file: compose entrypoint/command/volumes/environment/env_file can override
  any config at start (Kafka --override, 2026-12-04). Compare each service dict by value against a pinned one.
- Secrets and private keys are written 0600 in a 0700 dir (umask 077), and the container runs as the uid that wrote them
  (compose user from <MOD>_UID/<MOD>_GID). kafka init.sh (umask 022), memcached tls-init (chmod 0644 *.key) and nats
  gen-auth (auth.conf 0644) all shipped world-readable secrets (2026-12-04, flagged after commit).
- A security assertion in a test is EQUALITY with the full expected value (the whole statement set, ACL list, user set),
  never "does not equal *" or "contains": an object principal {AWS:"*"} slipped a != "*" test (terraform, 2026-12-05).
- An exemption from a root rule moves the WHOLE file class to the narrower gate: when a unit keeps its own package.json/lockfile/workspace,
  every channel pnpm reads (package.json pnpm.*, resolutions, lockfile tarball/git resolutions, .npmrc, pnpmfile) needs the root-equivalent parse at the unit (node wiring, 2026-12-05).
- A local gate must use CI's PINNED tool version, not the container image's: ps-ci:26.04 ships shellcheck 0.9.0, CI pins v0.10.0,
  so SC2319 passed 3 trains and failed CI on PR #72 (2026-12-05). train-run.sh now installs the version read from pr.yaml.
- A new selftest must end with a summary line "<N> ok" (or "<N> case"): mutation-baseline counts cases with grep -oE "[0-9]+ (ok|case)" and
  needs a baseline row per suite (`--write`). 4 of the new suites lacked it; CI attest went red only at merge time (2026-12-05).
- Never dodge a repo scanner or guard (a computed key, a name built in parts, JSON.parse to hide a type error). A false positive is fixed in
  the rule with its own mutants; hostile test input goes where the repo already puts it (e.g. test/*-types.test.tsx). (2026-12-05, Num/Divider)
