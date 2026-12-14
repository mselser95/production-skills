# Security front: dependency confusion in the generated pnpm workspaces

## Why (research, own words)

An integrity hash proves that the bytes are the ones locked; it says nothing about which registry answered the lookup. If an
internal name (`@org/ui`) is ever resolved by a registry lookup instead of the workspace link, the answer can be a same-named
package an attacker published. Three things make that lookup possible: an unscoped internal name nobody reserved, a dependency
written as a semver range (pnpm links a workspace package for a range only when `linkWorkspacePackages` is on and the range matches),
and a scope with no registry pin. The `workspace:` protocol removes the first fallback (pnpm refuses to resolve anything but a local
package), a scope plus an `@scope:registry=` pin removes the second, and `onlyBuiltDependencies` (empty by default) keeps any install
script from running even if a wrong package does arrive.

- pnpm, "Workspace protocol" (workspaces page) and the settings `linkWorkspacePackages`, `resolutionMode`, `onlyBuiltDependencies`.
- pnpm, ".npmrc" page: `<scope>:registry`; committed registry URLs do not expand `${...}` since 10.34.2.
- npm docs, "About scopes" (scoped names keep an organisation's packages in its own namespace).

Honest limit: the repository files cannot prove the scope is reserved on a registry, only that every reference is pinned and workspace-only.

## What was done

`prod-new/modules/monorepo-root/scripts/monorepo_check.py`, `check_internal_scope` (runs in `make check-fast` through `settings-check`):
rules `scope-unscoped`, `scope-mixed`, `internal-dep-range`, `workspace-dangling`, `scope-pin`, `install-script`. The `design-system` module (required by
every other scope-carrying module) places the root `.npmrc`. Cases and the mutation of the workspace-protocol rule: `scripts/tests/monorepo-assembly-selftest.sh`.
