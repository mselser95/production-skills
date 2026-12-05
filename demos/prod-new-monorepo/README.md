# prod-new-monorepo demo

An in-tree end-to-end demo that the phase-1 stack works when assembled. `run-demo.sh` builds a repository from
the prod-new modules `monorepo-root`, `design-system`, `web-react` and `service-go` with `scripts/assemble.py`
(into `${TMPDIR:-/tmp}/prod-new-monorepo-demo`, never inside this repo), stamps the scaffold provenance
(`prod-new/SKILL.md` step 4), commits it, installs it, and runs the GENERATED repo's own gate:
`make settings-check`, `make verify` (every unit's typecheck and test, and the Go service's own `make verify`),
`make changeset-check`, the web app's `flows:check`, `make lock-check`. The last line is `VERDICT: FAIL 0 ...`
and the exit code is 0 only then.

## What it proves

- The four modules assemble into one tree with no slot left over, and the generated repo gates itself.
- Each gate batch 5 added is live in the generated repo and can go RED. Four controls, each run on the generated
  tree: the gate is run GREEN first, then one mutation is applied (and asserted to have changed the tree), then the
  gate must go RED. The demo exits 1 and prints `GATE RED: <gate>`.

| `PNM_CONTROL=` | Mutation on the generated tree | Gate that must go RED |
|----------------|--------------------------------|-----------------------|
| `story-coverage` | delete `packages/ui/test/rows/Badge.rows.tsx` | ui `test/story-coverage.test.ts` |
| `foundations-contrast` | point `color.border.strong` at a near-white step | tokens `test/contrast.test.ts` |
| `spec-flows` | rename spec flow F1 to F99 (not in `e2e/flows.yaml`) | web `flows:check` |
| `changeset` | commit a `packages/format/src` change with no `.changeset` | `make changeset-check BASE=main` |

## How to run

Needs bash, python3 with PyYAML, git, make, a C compiler (the Go `-race` gate needs cgo), node 26 with pnpm 10.34.3,
Go 1.26.6 and golangci-lint v2.12.2 (the versions the generated repo's CI pins). `Dockerfile` here builds exactly that
(digest-pinned bases, apt packages pinned by version, no `latest`; a retired apt version fails the build and the pin is bumped). Run it in a container, not on a host:

    docker build -t pnm-demo:1 demos/prod-new-monorepo
    docker run --rm --init --cpus 2 --memory 6g --pids-limit 4000 -u 1000 -e HOME=/tmp -e TMPDIR=/tmp \
      -v "$PWD:/src:ro" pnm-demo:1 bash /src/demos/prod-new-monorepo/run-demo.sh
    PNM_CONTROL=changeset ...   # one control: exits 1

`demos/validate-demo.sh` clones a PUBLIC repo by name and runs `./run-demo.sh` from that clone's root; its
`--local <dir>` mode validates this in-tree demo instead (the clean-clone rule becomes a copy of the tree). Its header declares the four controls
in the form `validate-demo.sh` reads. `PNM_KEEP=1` leaves the scratch; `teardown.sh` removes it (only that literal
path, only when it holds the sentinel run-demo.sh wrote).

Time (2 CPUs): the install is about 10 s; a control about 30 s each (install included); the full gate is dominated
by the Go service's `make verify` (about 2 minutes).

## What it does NOT prove

- It is NOT hermetic: `pnpm install` and `go mod download` use the network, and golangci-lint and the image are
  fetched beforehand.
- It does not run the browser tier (`make e2e`, Playwright, the runner image), CI workflows, the Dockerfile, or
  anything that needs a database or a registry login.
- Controls run the one gate they name, not the whole `make verify`; they prove that gate can fail, not that no
  other gate is red.
- One slot set (`demo-repo`, `@demo`, `orders`); other languages and layouts are not assembled.
