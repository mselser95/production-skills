// The design system's neutral token export (`@ds-scope/tokens/json` = dist/tokens.json, written by `pnpm --filter @ds-scope/tokens run build`): values by dotted path,
// shared ones and one table per theme. Declared here so the type check does not need the build output; `test/tokens.test.ts` proves every path this app reads exists in the real file.
declare module '@ds-scope/tokens/json' {
  const tokens: {
    readonly shared: Readonly<Record<string, string>>;
    readonly themes: { readonly light: Readonly<Record<string, string>>; readonly dark: Readonly<Record<string, string>> };
  };
  export default tokens;
}
