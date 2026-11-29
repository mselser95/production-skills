// The build-time variables the app reads: EXACTLY the names on `ENV_NAMES` in test/support/rules.ts (a test compares the two). Anything else on `import.meta.env` is not declared, so it does not type-check.
interface ImportMetaEnv {
  readonly VITE_API_BASE_URL?: string | undefined;
}
interface ImportMeta {
  readonly env: ImportMetaEnv;
}
