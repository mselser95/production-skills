# Running the design system in a real layout engine — options (research, 2026-11-29)

Decision: option B (a gallery app on the existing browser tier). Zero new dependencies, same pinned image.

- A. Story tool with stories as tests (plan T32): versions 10.6.9 are 4 days old (minimumReleaseAge refuses them);
  pins @vitest/spy/expect 3.2.4 beside the workspace's vitest 5 (cannot be unified without overrides); its docgen
  plugin's peer range excludes TypeScript 7.0.x; ~100+ transitive deps; needs a build script allow-list entry; the
  root forbids an `e2e` tier on a non-app unit. Revisit after its next major is stable and a TS 7 docgen exists.
- C. The unit test runner's browser mode: needs @vitest/browser-playwright + a `playwright` pin; attaching to the
  pinned image via wsEndpoint is undocumented for this case; the shared guards (overflow, scan, console/request)
  would have to be rebuilt; root forbids the tier on a package.
- B. Gallery app (kind `app`) in the design-system module rendering every row of every component, checked by the
  SAME runner/image/shared fixture. Needs: the generic part of `apps/web/e2e/support` (a11y.ts, a11y-policy.ts,
  overflow.ts, guard-policy.ts, guard-reporter.ts, preflight.ts, most of fixtures.ts ≈ 400 lines) extracted to a
  shared workspace package (web keeps fake-api, recorded, protocol, flow-coverage, constants); design-system
  module.json placement for `apps/*` and mixed unit kinds; a second runner-image file (same digest; add a drift
  check). First checks: focus ring visible (mutant: outline none on Switch), RTL mirroring of the Switch thumb
  (mutant: inset-inline-start → left), target size ≥ 24×24 (mutant: control height token 16).
- Not verified: wsEndpoint with the pinned image for A/C; story tool on TS 7 at run time; CI minutes of the tier.
