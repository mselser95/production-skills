// A component imports its own stylesheet for the side effect; the bundler owns the file, TypeScript only needs to
// know the specifier is allowed (noUncheckedSideEffectImports).
declare module '*.css';
