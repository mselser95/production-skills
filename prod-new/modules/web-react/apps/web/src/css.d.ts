// The bundler owns stylesheet files; TypeScript only needs to know these specifiers exist (noUncheckedSideEffectImports).
// The second line is the generated theme stylesheet, `packages/theme/dist/theme.css`, built by that package's `build` script.
declare module '*.css';
declare module '@ds-scope/theme/css';
