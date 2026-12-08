// The architecture gate: the dependency direction of src/. `pnpm run architecture` and
// tests/architecture/boundaries.test.ts both run it. A violation exits non-zero.
/** @type {import('dependency-cruiser').IConfiguration} */
module.exports = {
  forbidden: [
    {
      name: "domain-is-pure",
      comment: "domain imports only domain: no node: module, no package, no other layer",
      severity: "error",
      from: { path: "^src/domain/" },
      to: { pathNot: "^src/domain/" },
    },
    {
      name: "app-imports-domain-only",
      comment: "app imports domain and itself, never an adapter, platform or a package",
      severity: "error",
      from: { path: "^src/app/" },
      to: { pathNot: "^src/(domain|app)/" },
    },
    {
      name: "adapters-do-not-meet",
      comment: "an inbound adapter never imports an outbound adapter, or the other way round",
      severity: "error",
      from: { path: "^src/adapters/inbound/" },
      to: { path: "^src/adapters/outbound/" },
    },
    {
      name: "outbound-not-to-inbound",
      severity: "error",
      from: { path: "^src/adapters/outbound/" },
      to: { path: "^src/adapters/inbound/" },
    },
    {
      name: "adapters-not-to-platform-or-main",
      comment: "adapters depend on app and domain; the composition root wires platform in",
      severity: "error",
      from: { path: "^src/adapters/" },
      to: { path: "^src/(platform/|main\\.ts)" },
    },
    {
      name: "platform-not-to-app-or-adapters",
      severity: "error",
      from: { path: "^src/platform/" },
      to: { path: "^src/(app|adapters)/|^src/main\\.ts" },
    },
    {
      name: "nothing-imports-main",
      severity: "error",
      from: {},
      to: { path: "^src/main\\.ts$" },
    },
    {
      name: "src-not-to-tests",
      comment:
        "production code never imports test support (the lenient `replay` fold lives there, recovery is `recover`)",
      severity: "error",
      from: { path: "^src/" },
      to: { path: "^tests/" },
    },
    { name: "no-circular", severity: "error", from: {}, to: { circular: true } },
    {
      name: "no-orphans",
      severity: "error",
      from: { orphan: true, pathNot: "^src/main\\.ts$" },
      to: {},
    },
    {
      name: "not-to-dev-dep",
      comment: "src/ never imports a devDependency",
      severity: "error",
      from: { path: "^src/" },
      to: { dependencyTypes: ["npm-dev"] },
    },
  ],
  options: {
    doNotFollow: { path: "node_modules" },
    tsPreCompilationDeps: true,
    tsConfig: { fileName: "tsconfig.json" },
    enhancedResolveOptions: {
      exportsFields: ["exports"],
      conditionNames: ["import", "require", "node", "default"],
    },
  },
};
