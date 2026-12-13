# Security front: keep pinned dependencies updated (Dependabot)

## Why

The template pins every GitHub Action to a commit SHA and every container image
to a digest (security-actions-pinning.md, security-image-pinning.md). Both pins
are immutable on purpose, so nothing moves them: without an update mechanism
the security fix in the next release never reaches the repo, and the pin
becomes a way to stay on a vulnerable version for good. Go modules and npm
packages have the same shape through their lock files. An update bot turns
"pinned and forgotten" into "pinned and reviewed": each bump is a pull request
that CI gates.

## How Dependabot version updates works (own words)

Config is one file, `.github/dependabot.yml`, `version: 2`, with an `updates`
list. One entry is one (ecosystem, directory) pair; an ecosystem or directory
not listed is never touched.

- `package-ecosystem`: `gomod` (go.mod/go.sum), `npm` (package.json and the
  npm/pnpm/yarn lock file), `docker` (Dockerfile `FROM`), `github-actions`
  (workflow `uses:`). Compose files are a separate ecosystem, `docker-compose`.
- `directory` is where the manifest lives; for `github-actions` it is always
  `/` and Dependabot reads `.github/workflows`. `directories:` takes a list and
  globs (`/*`, `/**/*`) so one entry covers a monorepo's packages.
- `schedule.interval: weekly` (day and time optional) batches the noise.
- `labels:` adds labels to its pull requests; a label must already exist in the
  repository or Dependabot cannot apply it, so create `dependencies`, `go`,
  `docker`, `github-actions` once.
- `groups:` merges several updates into one pull request, by `patterns` (name
  globs) and `update-types` (`major`, `minor`, `patch`); one PR per group per
  run, so a week of action bumps is one review.
- `cooldown:` (`default-days`, and per-semver `semver-major-days` etc.) makes
  Dependabot wait that many days after a release before proposing it. That is a
  supply-chain control: a hijacked release is usually noticed and yanked within
  days, and a cooldown means we do not take it on day zero. Security updates
  (advisory-driven) bypass the cooldown.

SHA-pinned actions: Dependabot recognises `uses: owner/repo@<40-hex> # v4.1.0`,
looks up the newest release, writes the new commit SHA and rewrites the
trailing `# vX.Y.Z` comment to match. The comment is therefore not decoration:
it is what Dependabot reads to know which release the SHA is. Keep it.
Digest-pinned images: a `FROM golang:1.26@sha256:<digest>` line is updated the
same way, both the tag and the digest, from the registry. A bare
`FROM x@sha256:...` with no tag has no version to compare, so keep the tag
before the `@` (image-pinned-fitness allows it).

## What was done

- `prod-new/template/.github/dependabot.yml`: gomod `/`, docker `/docker`,
  github-actions `/`; weekly; 7-day cooldown; grouped (go minor+patch, all
  images, all actions); labels. `template-crud` overlays the template, so crud
  repos inherit it (its go.mod only gains pgx).
- `scripts/dependabot-coverage-fitness.sh` (+ selftest, `make
  dependabot-coverage-fitness`, in `check-fast`): detects go.mod, package.json,
  Dockerfile(.*), `.github/workflows` from the files and FAILs for any
  (ecosystem, directory) with no matching `updates` entry. The future
  `web/package.json`, or a Dockerfile in a new directory, FAILs until an entry
  is added in the same change.

## Not done / limits

- The check validates against SchemaStore's schema (not GitHub's own parser) and
  reads coverage; it does not check that the labels exist. Flow-style mappings
  are refused.
- `prod-new/modules/monorepo-root` (the npm/pnpm monorepo) owns manifests but
  gets no dependabot.yml: monorepo-assembly-selftest pins its root `.github`
  to exactly the CI workflows, and an existing test is not edited from here.
  Needs a follow-up that changes that test and the module together (npm
  `directories: ["/", "/apps/*", "/packages/*"]`, noting its pnpm catalog and
  `minimumReleaseAge` policy already act as a cooldown).
- `prod-new/template-crud/Makefile` replaces the template Makefile and its
  `check-fast` lacks `actions-pinned-fitness` and `workflow-permissions-fitness`
  (found while wiring this): a separate gap.
- Re-fetched 2026-12-12 (p60): GitHub's Dependabot options reference
  (https://docs.github.com/en/code-security/dependabot/working-with-dependabot/dependabot-options-reference)
  and the SchemaStore schema (https://json.schemastore.org/dependabot-2.0.json,
  draft-07, vendored as `prod-new/template/scripts/dependabot-2.0.schema.json`).
  The vended `dependabot.yml` validates against it: no key was wrong
  (`cooldown.default-days`, `groups.*.patterns|update-types`, `labels`,
  `schedule.interval: weekly`, `package-ecosystem: gomod|docker|github-actions`
  are all in both). Corrections to this note: the docs say `default-days` is the
  default for dependencies without specific rules and "if not specified,
  Dependabot applies a default cooldown of 3 days" (so omitting it is not "no
  cooldown"); `cooldown` is for version updates only, not security updates (the
  earlier "bypass" wording was the same fact); `interval` also takes `daily`,
  `monthly`, `quarterly`, `semiannually`, `yearly`, `cron`.
- Validation: `scripts/dependabot-coverage-fitness.sh` now runs
  `scripts/dependabot-schema-validate.py` against the vendored schema, offline
  (python3 stdlib: a documented subset YAML reader and draft-07 subset
  validator that refuse any construct or keyword they do not know). Unknown key,
  bad enum, bad type, wrong `version` FAIL; proven by
  `scripts/tests/dependabot-schema-selftest.sh`. Not GitHub's server-side check.
- This repo (production-skills): no `.github/dependabot.yml`; `.github/` holds
  workflows only. Left as is, by instruction.
