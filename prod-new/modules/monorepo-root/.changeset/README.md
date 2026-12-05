# Changesets

A change to a workspace package that ships (anything under the package directory except docs and tests) comes with a changeset: one markdown file in this directory.
The format is the one `@changesets/cli` reads, so the tool can be adopted later without rewriting
files. This repository does not depend on it: `scripts/changeset-check.mjs` (node standard library only)
is the gate, run by `make changeset-check` and by the root CI job on a pull request.

## File format

The file name is free (`brave-lions-sing.md`); `README.md` is not a changeset.

```md
---
"@scope/ui": minor
"@scope/tokens": patch
---

One or more lines saying what changed for a consumer of the package.
```

- The frontmatter lists each package once, as `"name": patch|minor|major` (quotes optional).
- A package name must be a workspace package (a `package.json` under a `pnpm-workspace.yaml` glob).
- The summary after the frontmatter is not empty.

## What the check fails on

- a workspace package with a changed file under its directory and no changeset naming it. Every path counts
  (`package.json`, `src/`, config, assets) EXCEPT, by an explicit list: `*.md`, anything under the package's top-level `docs/`, `doc/`,
  `test/`, `tests/` or `__tests__/` (a `src/test/` directory ships), and `*.test.*` / `*.spec.*` files. A file moved out of a package counts as a
  change to it (renames are not detected, both paths are listed). Packages listed in `config.json` `ignore`, and
  packages with `"private": true` in their `package.json` (never published), are exempt;
- a changeset naming an unknown package, an invalid bump kind, a malformed or duplicated
  frontmatter entry, or an empty summary.

## How the CI step reads the change

The root job checks out the pull request's merge commit at depth 2 and runs `make changeset-check BASE='HEAD^1'`:
the merge commit's first parent is the base tip, so `HEAD^1...HEAD` is exactly the PR's change. `BASE` reaches the
script through the environment (`CHANGESET_BASE`), never a shell line, and must be a plain git ref (no leading `-`,
no `..`, no shell characters); git runs as argv after `--end-of-options`. Anything else exits 2.
