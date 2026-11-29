// The only build-time variable the app reads. Anything else on `import.meta.env` is not declared, so it does not type-check.
interface ImportMetaEnv {
  readonly VITE_API_BASE_URL?: string | undefined;
}
interface ImportMeta {
  readonly env: ImportMetaEnv;
}
