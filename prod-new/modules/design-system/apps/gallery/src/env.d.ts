// The one bundler feature the app uses beyond plain imports: a glob import (see src/discover.ts), declared here with only the shape this app uses.
interface ImportMeta {
  glob<M = unknown>(pattern: string, options: { readonly eager: true }): Record<string, M>;
}
