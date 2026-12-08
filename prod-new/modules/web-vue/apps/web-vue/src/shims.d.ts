// The bundler owns stylesheet files; TypeScript only needs to know these specifiers exist (noUncheckedSideEffectImports).
// The generated theme stylesheet is `packages/theme/dist/theme.css`, built by that package's `build` script; the component
// stylesheets are the design-system ui package's `./css/<Name>` export.
declare module '*.css';
declare module '@ds-scope/theme/css';
declare module '@ds-scope/ui/css/*';
