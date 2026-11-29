import type { Plugin } from 'vite';

// The rows files of the ui package (`packages/ui/test/rows/*.rows.tsx`) are the catalogue of states the package maintains. They are test files, and the
// package's test tree (`packages/<name>/test/`) is not browser code: its helpers pull in the unit test runner and a DOM testing library. This plugin keeps
// all of that out of the gallery's bundle, with three rules:
//   1. ONE helper is provided, and only to a rows file: `declareCallbacks` from `test/support/rendered.ts`, an identity function whose only job is a compile-time
//      check. It is inert for rendering, so it is STUBBED (answered here with the identity function).
//   2. Every other import of a file in a package's test tree, from a rows file or from anything the test tree itself imports, FAILS THE BUILD, naming the file and the
//      import. That covers `test/support/form.ts` (`inputOf`, `descriptionOf`: they read a rendered element for an assertion, which a rows file does not need and
//      the gallery does not do: REFUSED), `test/support/a11y.ts` (`roleOf`, `expectAccessibleName`: the testing library and the test runner: REFUSED), the rest of
//      `test/support/rendered.ts` (the render and click probes: REFUSED, a rows file takes only the one stubbed value), `test/roles.ts`, `test/css.ts`, fixtures
//      and sibling rows files. Type-only imports are erased before resolution and never reach this rule.
//   3. Imports from a package's `src/` (the public code) and from node_modules are allowed.
// Rule 2 is the plugin's resolve step. The bundle check does not depend on it: whatever the route, a built bundle that contains a module of the test tree, of the unit
// test runner or of the testing library fails the build (`generateBundle`), so a leak through `src/` or through an alias is caught as well.
const STUB_ID = '\0ds-gallery-rows-support';

/** A module of a package's test tree: `.../packages/<name>/test/...`. */
export const inTestTree = (path: string): boolean => /[\\/]packages[\\/][^\\/]+[\\/]test[\\/]/.test(path.replace(/[?#].*$/, ''));
const isRowsFile = (path: string): boolean => /[\\/]test[\\/]rows[\\/][^\\/]+\.rows\.tsx$/.test(path.replace(/[?#].*$/, ''));
const isRenderedHelper = (path: string): boolean => /[\\/]test[\\/]support[\\/]rendered\.ts$/.test(path.replace(/[?#].*$/, ''));

/** The unit test runner and its helpers, the DOM testing library and the DOM emulations: never in a browser bundle. */
const TEST_TOOLING = /[\\/]node_modules[\\/](?:\.pnpm[\\/][^\\/]+[\\/]node_modules[\\/])?(?:vitest|@vitest|@testing-library|jsdom|happy-dom|chai)[\\/]/;

/** Which of these module ids a browser bundle must not contain: the test tooling, and any file of a package's test tree other than a rows file itself (the catalogue the gallery renders). */
export const forbiddenModules = (ids: readonly string[]): string[] => ids.filter((id) => !id.startsWith('\0') && (TEST_TOOLING.test(id) || (inTestTree(id) && !isRowsFile(id))));

interface ChunkLike {
  readonly type: string;
  readonly fileName?: string;
  readonly moduleIds?: readonly string[];
  readonly modules?: Readonly<Record<string, unknown>>;
}

/** The module ids of every chunk of a built bundle (the bundler's own list, not a scan of minified text). */
export const bundleModuleIds = (bundle: Readonly<Record<string, ChunkLike>>): string[] =>
  Object.values(bundle)
    .filter((c) => c.type === 'chunk')
    .flatMap((c) => [...(c.moduleIds ?? Object.keys(c.modules ?? {}))]);

export function rowsSupportStub(): Plugin[] {
  const stub: Plugin = {
    name: 'ds-gallery-rows-support-stub',
    enforce: 'pre',
    async resolveId(source, importer, options) {
      if (importer === undefined || importer.startsWith('\0') || !inTestTree(importer)) return null;
      const resolved = await this.resolve(source, importer, { ...options, skipSelf: true });
      if (resolved === null || resolved.external === true || !inTestTree(resolved.id)) return null;
      if (isRowsFile(importer) && isRenderedHelper(resolved.id)) return STUB_ID;
      const from = importer.slice(importer.search(/[^\\/]+$/));
      return this.error(
        `gallery: ${from} imports '${source}' (${resolved.id.replace(/[?#].*$/, '')}), a file of the package's test tree, which is not browser code (it pulls in the unit test runner or the testing library). ` +
          `A rows file may take only \`declareCallbacks\` from the test support's rendered.ts (stubbed, see apps/gallery/rows-support-stub.ts); anything it needs to render belongs in the package's src/.`,
      );
    },
    load(id) {
      return id === STUB_ID ? 'export const declareCallbacks = () => (names) => names;' : null;
    },
    generateBundle(_options, bundle) {
      const leaked = forbiddenModules(bundleModuleIds(bundle as unknown as Record<string, ChunkLike>));
      if (leaked.length > 0) this.error(`gallery: the bundle contains ${leaked.length} module(s) that are not browser code: ${leaked.slice(0, 3).join(', ')}`);
    },
  };
  // A second plugin, after the bundler's own transforms (a rows file is JavaScript by then, which `this.parse` reads): the one stubbed helper may be imported ONLY as
  // `import { declareCallbacks } from ...`. A namespace import or a default import of it would take other members that are merely `undefined` at run time (the bundler
  // warns, it does not fail), and an export-from would re-export them: those are refused here, from the syntax tree, not from the text.
  const shape: Plugin = {
    name: 'ds-gallery-rows-support-shape',
    enforce: 'post',
    async transform(code, id) {
      if (!isRowsFile(id)) return null;
      const ast = this.parse(code) as unknown as { body: readonly AstNode[] };
      for (const node of ast.body) {
        const source = node.source?.value;
        if (typeof source !== 'string' || !/support[\\/]rendered\.ts$/.test(source)) continue;
        const resolved = await this.resolve(source, id, { skipSelf: true });
        if (resolved !== null && resolved.id !== STUB_ID) continue;
        const only = node.type === 'ImportDeclaration' && (node.specifiers ?? []).every((sp) => sp.type === 'ImportSpecifier' && sp.imported?.name === 'declareCallbacks');
        if (!only) {
          const taken = node.type !== 'ImportDeclaration' ? 'an export-from' : (node.specifiers ?? []).map((sp) => (sp.type === 'ImportSpecifier' ? (sp.imported?.name ?? '?') : sp.type === 'ImportNamespaceSpecifier' ? 'a namespace import (*)' : 'a default import')).join(', ') || 'an export-from';
          this.error(`gallery: ${id.slice(id.search(/[^\\/]+$/))} takes ${taken} from '${source}', and the rows support provides only the named value \`declareCallbacks\``);
        }
      }
      return null;
    },
  };
  return [stub, shape];
}

interface AstNode {
  readonly type: string;
  readonly source?: { readonly value?: unknown };
  readonly specifiers?: readonly { readonly type: string; readonly imported?: { readonly name?: string } }[];
}
